import base64
import io
import os
import secrets
from contextlib import asynccontextmanager
from typing import Dict, List, Optional

import cv2
import numpy as np
from fastapi import Depends, FastAPI, Header, HTTPException
from PIL import Image, ImageOps
from pydantic import BaseModel, Field

API_SECRET = os.getenv("FACE_SERVICE_SECRET", "").strip()
ALLOW_DEV_FALLBACK = os.getenv("ALLOW_DEV_FALLBACK", "false").lower() == "true"
MODEL_NAME = os.getenv("INSIGHTFACE_MODEL", "buffalo_l")
DET_SIZE = int(os.getenv("INSIGHTFACE_DET_SIZE", "480"))

MIN_BLUR_VARIANCE = float(os.getenv("MIN_BLUR_VARIANCE", "20.0"))
MIN_BRIGHTNESS = float(os.getenv("MIN_BRIGHTNESS", "25.0"))
MAX_BRIGHTNESS = float(os.getenv("MAX_BRIGHTNESS", "245.0"))
MIN_DET_SCORE = float(os.getenv("MIN_DET_SCORE", "0.60"))

# ArcFace buffalo_l cosine similarity thresholds (512-d L2-normalized)
COSINE_THRESHOLD = float(os.getenv("FACE_MATCH_THRESHOLD", "0.48"))
STRONG_SINGLE_THRESHOLD = float(os.getenv("FACE_STRONG_THRESHOLD", "0.52"))

_face_app = None
_provider_name = "uninitialized"


def get_face_analyzer():
    global _face_app, _provider_name
    if _face_app is not None:
        return _face_app, _provider_name
    try:
        from insightface.app import FaceAnalysis

        analyzer = FaceAnalysis(
            name=MODEL_NAME,
            providers=["CPUExecutionProvider"],
        )
        analyzer.prepare(ctx_id=-1, det_size=(DET_SIZE, DET_SIZE))
        _face_app = analyzer
        _provider_name = f"insightface-{MODEL_NAME}"
        return _face_app, _provider_name
    except Exception as exc:
        if ALLOW_DEV_FALLBACK:
            _face_app = "haar_fallback"
            _provider_name = f"opencv-haar-fallback ({type(exc).__name__})"
            return _face_app, _provider_name
        raise RuntimeError(
            f"InsightFace initialization failed and ALLOW_DEV_FALLBACK is false: {exc}"
        ) from exc


@asynccontextmanager
async def lifespan(_app: FastAPI):
    # Pre-warm InsightFace model on startup so first verification request is fast (< 500ms)
    try:
        get_face_analyzer()
    except Exception as exc:
        print(f"[startup] warning: failed to pre-warm face analyzer: {exc}")
    yield


app = FastAPI(
    title="StudioA Attendance Face Service",
    version="2.0.0",
    lifespan=lifespan,
)


def verify_secret(
    x_face_service_secret: Optional[str] = Header(default=None),
    authorization: Optional[str] = Header(default=None),
):
    if not API_SECRET:
        return
    token = (x_face_service_secret or "").strip()
    if not token and authorization and authorization.lower().startswith("bearer "):
        token = authorization[7:].strip()
    if not token or not secrets.compare_digest(token, API_SECRET):
        raise HTTPException(status_code=401, detail="Invalid or missing face service secret.")


def decode_image(b64: str) -> np.ndarray:
    """Decodes base64 JPEG/PNG and applies EXIF orientation so rotated phone photos align properly."""
    if "," in b64:
        b64 = b64.split(",", 1)[1]
    raw = base64.b64decode(b64)
    img = Image.open(io.BytesIO(raw))
    img = ImageOps.exif_transpose(img).convert("RGB")
    # Cap huge photos at 1280px max side for fast, consistent SCRFD detection
    max_side = max(img.width, img.height)
    if max_side > 1280:
        scale = 1280.0 / max_side
        img = img.resize((int(img.width * scale), int(img.height * scale)), Image.Resampling.BILINEAR)
    arr = np.array(img)
    return cv2.cvtColor(arr, cv2.COLOR_RGB2BGR)


def check_image_quality(bgr: np.ndarray, bbox: Optional[List[int]] = None) -> dict:
    gray = cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY)
    # Measure blur/lighting on the actual face ROI when available (avoids blurred background skewing score)
    roi = gray
    if bbox is not None:
        h, w = gray.shape[:2]
        x1, y1, x2, y2 = bbox
        x1, y1 = max(0, x1), max(0, y1)
        x2, y2 = min(w, x2), min(h, y2)
        if x2 - x1 >= 32 and y2 - y1 >= 32:
            roi = gray[y1:y2, x1:x2]

    blur_var = float(cv2.Laplacian(roi, cv2.CV_64F).var())
    brightness = float(np.mean(roi))
    return {
        "blur_variance": round(blur_var, 2),
        "brightness": round(brightness, 2),
        "blur_ok": blur_var >= MIN_BLUR_VARIANCE,
        "lighting_ok": MIN_BRIGHTNESS <= brightness <= MAX_BRIGHTNESS,
    }


def _normalize(vec: np.ndarray) -> np.ndarray:
    norm = float(np.linalg.norm(vec))
    return vec / norm if norm > 1e-8 else vec


def extract_face_and_embedding(bgr: np.ndarray) -> dict:
    analyzer, provider = get_face_analyzer()

    if analyzer == "haar_fallback":
        gray = cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY)
        cascade = cv2.CascadeClassifier(cv2.data.haarcascades + "haarcascade_frontalface_default.xml")
        faces = cascade.detectMultiScale(gray, scaleFactor=1.1, minNeighbors=5, minSize=(80, 80))
        if len(faces) != 1:
            return {"face_count": len(faces), "quality": check_image_quality(bgr), "embedding": None, "provider": provider}
        x, y, w, h = faces[0]
        quality = check_image_quality(bgr, [int(x), int(y), int(x + w), int(y + h)])
        crop = cv2.resize(gray[y : y + h, x : x + w], (32, 16)).astype(np.float32).flatten()
        vec = _normalize(crop).tolist()
        return {"face_count": 1, "quality": quality, "embedding": vec, "det_score": 0.9, "pose": None, "provider": provider}

    faces = analyzer.get(bgr)
    # Filter out tiny background faces so someone walking far behind doesn't break a genuine check-in
    img_min = float(min(bgr.shape[0], bgr.shape[1]))
    valid_faces = []
    for f in faces:
        score = float(getattr(f, "det_score", 0.0))
        x1, y1, x2, y2 = [float(v) for v in f.bbox]
        face_w = x2 - x1
        if score >= MIN_DET_SCORE and face_w >= img_min * 0.16:
            valid_faces.append(f)

    if len(valid_faces) != 1:
        return {
            "face_count": len(valid_faces),
            "raw_face_count": len(faces),
            "quality": check_image_quality(bgr),
            "embedding": None,
            "provider": provider,
        }

    face = valid_faces[0]
    bbox = [int(v) for v in face.bbox]
    quality = check_image_quality(bgr, bbox)

    emb = face.normed_embedding
    if emb is None:
        emb = _normalize(np.array(face.embedding, dtype=np.float32))
    else:
        emb = _normalize(np.array(emb, dtype=np.float32))

    pose = getattr(face, "pose", None)
    return {
        "face_count": 1,
        "quality": quality,
        "embedding": [float(v) for v in emb.tolist()],
        "pose": [round(float(p), 2) for p in pose.tolist()] if pose is not None else None,
        "det_score": round(float(getattr(face, "det_score", 0.0)), 4),
        "provider": provider,
    }


def cosine_similarity(a: List[float], b: List[float]) -> float:
    va = _normalize(np.array(a, dtype=np.float32))
    vb = _normalize(np.array(b, dtype=np.float32))
    if va.shape != vb.shape:
        return 0.0
    return float(np.dot(va, vb))


class EnrollRequest(BaseModel):
    straight_image_base64: str
    left_image_base64: Optional[str] = None
    right_image_base64: Optional[str] = None


class VerifyRequest(BaseModel):
    capture_image_base64: str
    reference_embedding: List[float] = Field(..., min_length=512, max_length=512)
    gallery_embeddings: Optional[Dict[str, List[float]]] = None
    challenge_type: str = "blink"
    liveness_frames_base64: Optional[List[str]] = None


@app.get("/health")
def health():
    try:
        _, provider = get_face_analyzer()
        return {
            "ok": True,
            "provider": provider,
            "det_size": DET_SIZE,
            "threshold": COSINE_THRESHOLD,
            "auth_enabled": bool(API_SECRET),
        }
    except Exception as exc:
        return {"ok": False, "error": str(exc)}


@app.post("/v1/enroll/extract", dependencies=[Depends(verify_secret)])
def enroll_extract(req: EnrollRequest):
    angles_input = [("straight", req.straight_image_base64)]
    if req.left_image_base64:
        angles_input.append(("left", req.left_image_base64))
    if req.right_image_base64:
        angles_input.append(("right", req.right_image_base64))

    results: Dict[str, dict] = {}
    angle_embeddings: Dict[str, List[float]] = {}
    weighted_vectors: List[np.ndarray] = []

    for angle, img_b64 in angles_input:
        bgr = decode_image(img_b64)
        res = extract_face_and_embedding(bgr)
        if res["face_count"] != 1:
            raise HTTPException(
                status_code=422,
                detail=f"{angle} capture must show exactly 1 clear face (found {res['face_count']}).",
            )
        if not res["quality"]["blur_ok"]:
            raise HTTPException(
                status_code=422,
                detail=f"{angle} capture is blurry ({res['quality']['blur_variance']}). Hold steady and retry.",
            )
        if not res["quality"]["lighting_ok"]:
            raise HTTPException(
                status_code=422,
                detail=f"{angle} capture lighting is too dark or bright ({res['quality']['brightness']}).",
            )
        results[angle] = {k: v for k, v in res.items() if k != "embedding"}
        vec = np.array(res["embedding"], dtype=np.float32)
        angle_embeddings[f"{angle}_embedding"] = [float(v) for v in vec.tolist()]
        # Weight frontal face 2x in the mean template so side poses help without dragging straight identity off-center
        weighted_vectors.append(vec * (2.0 if angle == "straight" else 1.0))

    mean_emb = _normalize(np.sum(weighted_vectors, axis=0))

    return {
        "embedding": [float(v) for v in mean_emb.tolist()],
        "straight_embedding": angle_embeddings.get("straight_embedding"),
        "left_embedding": angle_embeddings.get("left_embedding"),
        "right_embedding": angle_embeddings.get("right_embedding"),
        "angles": results,
        "provider": results["straight"]["provider"],
    }


@app.post("/v1/verify", dependencies=[Depends(verify_secret)])
def verify_face(req: VerifyRequest):
    bgr = decode_image(req.capture_image_base64)
    res = extract_face_and_embedding(bgr)
    if res["face_count"] != 1:
        msg = (
            "No clear face detected in frame. Center your face in good light."
            if res["face_count"] == 0
            else "Multiple faces detected. Only one person should be in front of the camera."
        )
        return {
            "verified": False,
            "reason": msg,
            "similarity_score": 0.0,
            "liveness_passed": False,
            "quality": res["quality"],
            "provider": res["provider"],
        }

    if not res["quality"]["blur_ok"]:
        return {
            "verified": False,
            "reason": "Captured frame was blurry. Hold steady for a moment and retry.",
            "similarity_score": 0.0,
            "liveness_passed": False,
            "quality": res["quality"],
            "provider": res["provider"],
        }

    if not res["quality"]["lighting_ok"]:
        return {
            "verified": False,
            "reason": "Lighting is too dark or overexposed. Move to clear even light.",
            "similarity_score": 0.0,
            "liveness_passed": False,
            "quality": res["quality"],
            "provider": res["provider"],
        }

    # Check pose is reasonably forward-facing (forgiving enough for real handheld use)
    pose = res.get("pose")
    if pose and len(pose) >= 2:
        pitch, yaw = abs(pose[0]), abs(pose[1])
        if yaw > 30.0 or pitch > 25.0:
            return {
                "verified": False,
                "reason": "Please look straight at the camera.",
                "similarity_score": 0.0,
                "liveness_passed": False,
                "quality": res["quality"],
                "provider": res["provider"],
            }

    cap_emb = res["embedding"]
    scores: Dict[str, float] = {
        "mean": cosine_similarity(cap_emb, req.reference_embedding),
    }

    if req.gallery_embeddings:
        for name, ref_vec in req.gallery_embeddings.items():
            if isinstance(ref_vec, list) and len(ref_vec) == 512:
                scores[name] = cosine_similarity(cap_emb, ref_vec)

    best_score = max(scores.values())
    mean_score = scores["mean"]
    # Blend best pose score with mean score so natural glasses/angle shifts match effortlessly
    final_score = max(mean_score, best_score) if best_score >= STRONG_SINGLE_THRESHOLD else mean_score

    # Lightweight frame-difference liveness check when two frames are provided
    liveness_passed = True
    frame_diff = None
    if req.liveness_frames_base64 and len(req.liveness_frames_base64) >= 2:
        try:
            frame_a = decode_image(req.liveness_frames_base64[0])
            frame_b = decode_image(req.liveness_frames_base64[-1])
            if frame_a.shape != frame_b.shape:
                frame_b = cv2.resize(frame_b, (frame_a.shape[1], frame_a.shape[0]))
            frame_diff = float(np.mean(cv2.absdiff(frame_a, frame_b)))
            liveness_passed = frame_diff >= 1.2
        except Exception:
            liveness_passed = True

    verified = final_score >= COSINE_THRESHOLD and liveness_passed
    reason = None
    if not liveness_passed:
        reason = "Live motion check failed. Hold the camera naturally and try again."
    elif final_score < COSINE_THRESHOLD:
        reason = f"Face did not match ({round(final_score * 100)}% match, {round(COSINE_THRESHOLD * 100)}% required)."

    return {
        "verified": verified,
        "reason": reason,
        "similarity_score": round(final_score, 4),
        "scores": {k: round(v, 4) for k, v in scores.items()},
        "threshold": COSINE_THRESHOLD,
        "frame_diff": round(frame_diff, 3) if frame_diff is not None else None,
        "liveness_passed": liveness_passed,
        "quality": res["quality"],
        "provider": res["provider"],
    }
