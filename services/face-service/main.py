import base64
import io
import os
from typing import List, Optional

import cv2
import numpy as np
from fastapi import FastAPI, HTTPException
from PIL import Image
from pydantic import BaseModel, Field

app = FastAPI(title="Gateway Attendance Face Verification Service", version="1.0.0")

API_SECRET = os.getenv("FACE_SERVICE_SECRET", "")
ALLOW_DEV_FALLBACK = os.getenv("ALLOW_DEV_FALLBACK", "false").lower() == "true"
MIN_BLUR_VARIANCE = float(os.getenv("MIN_BLUR_VARIANCE", "35.0"))
MIN_BRIGHTNESS = float(os.getenv("MIN_BRIGHTNESS", "35.0"))
MAX_BRIGHTNESS = float(os.getenv("MAX_BRIGHTNESS", "235.0"))
COSINE_THRESHOLD = float(os.getenv("FACE_MATCH_THRESHOLD", "0.52"))

_face_app = None
_provider_name = "uninitialized"


def get_face_analyzer():
    global _face_app, _provider_name
    if _face_app is not None:
        return _face_app, _provider_name
    try:
        from insightface.app import FaceAnalysis

        analyzer = FaceAnalysis(name=os.getenv("INSIGHTFACE_MODEL", "buffalo_l"), providers=["CPUExecutionProvider"])
        analyzer.prepare(ctx_id=-1, det_size=(640, 640))
        _face_app = analyzer
        _provider_name = "insightface-buffalo_l"
        return _face_app, _provider_name
    except Exception as exc:
        if ALLOW_DEV_FALLBACK:
            _face_app = "haar_fallback"
            _provider_name = f"opencv-haar-fallback ({type(exc).__name__})"
            return _face_app, _provider_name
        raise RuntimeError(f"InsightFace initialization failed and ALLOW_DEV_FALLBACK is false: {exc}") from exc


def decode_image(b64: str) -> np.ndarray:
    if "," in b64:
        b64 = b64.split(",", 1)[1]
    raw = base64.b64decode(b64)
    img = Image.open(io.BytesIO(raw)).convert("RGB")
    arr = np.array(img)
    return cv2.cvtColor(arr, cv2.COLOR_RGB2BGR)


def check_image_quality(bgr: np.ndarray) -> dict:
    gray = cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY)
    blur_var = float(cv2.Laplacian(gray, cv2.CV_64F).var())
    brightness = float(np.mean(gray))
    return {
        "blur_variance": round(blur_var, 2),
        "brightness": round(brightness, 2),
        "blur_ok": blur_var >= MIN_BLUR_VARIANCE,
        "lighting_ok": MIN_BRIGHTNESS <= brightness <= MAX_BRIGHTNESS,
    }


def extract_face_and_embedding(bgr: np.ndarray) -> dict:
    analyzer, provider = get_face_analyzer()
    quality = check_image_quality(bgr)

    if analyzer == "haar_fallback":
        gray = cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY)
        cascade = cv2.CascadeClassifier(cv2.data.haarcascades + "haarcascade_frontalface_default.xml")
        faces = cascade.detectMultiScale(gray, scaleFactor=1.1, minNeighbors=5, minSize=(80, 80))
        face_count = len(faces)
        if face_count != 1:
            return {"face_count": face_count, "quality": quality, "embedding": None, "provider": provider}
        x, y, w, h = faces[0]
        crop = cv2.resize(gray[y : y + h, x : x + w], (32, 16)).astype(np.float32).flatten()
        norm = np.linalg.norm(crop) or 1.0
        vec = (crop / norm).tolist()
        return {
            "face_count": 1,
            "quality": quality,
            "embedding": vec,
            "bbox": [int(x), int(y), int(w), int(h)],
            "provider": provider,
        }

    faces = analyzer.get(bgr)
    face_count = len(faces)
    if face_count != 1:
        return {"face_count": face_count, "quality": quality, "embedding": None, "provider": provider}

    face = faces[0]
    emb = face.normed_embedding
    if emb is None:
        raw_emb = face.embedding
        emb = raw_emb / (np.linalg.norm(raw_emb) + 1e-8)

    pose = getattr(face, "pose", None)
    return {
        "face_count": 1,
        "quality": quality,
        "embedding": [float(v) for v in emb.tolist()],
        "pose": [float(p) for p in pose.tolist()] if pose is not None else None,
        "det_score": float(getattr(face, "det_score", 0.0)),
        "provider": provider,
    }


def cosine_similarity(a: List[float], b: List[float]) -> float:
    va = np.array(a, dtype=np.float32)
    vb = np.array(b, dtype=np.float32)
    denom = float(np.linalg.norm(va) * np.linalg.norm(vb))
    if denom == 0:
        return 0.0
    return float(np.dot(va, vb) / denom)


class EnrollRequest(BaseModel):
    straight_image_base64: str
    left_image_base64: str
    right_image_base64: str


class VerifyRequest(BaseModel):
    capture_image_base64: str
    reference_embedding: List[float] = Field(..., min_length=512, max_length=512)
    challenge_type: str = "blink"
    liveness_frames_base64: Optional[List[str]] = None


@app.get("/health")
def health():
    try:
        _, provider = get_face_analyzer()
        return {"ok": True, "provider": provider}
    except Exception as exc:
        return {"ok": False, "error": str(exc)}


@app.post("/v1/enroll/extract")
def enroll_extract(req: EnrollRequest):
    results = {}
    embeddings = []
    for angle, img_b64 in [
        ("straight", req.straight_image_base64),
        ("left", req.left_image_base64),
        ("right", req.right_image_base64),
    ]:
        bgr = decode_image(img_b64)
        res = extract_face_and_embedding(bgr)
        if res["face_count"] != 1:
            raise HTTPException(
                status_code=422,
                detail=f"{angle} capture must contain exactly 1 face (found {res['face_count']}).",
            )
        if not res["quality"]["blur_ok"]:
            raise HTTPException(status_code=422, detail=f"{angle} capture is too blurry. Please hold steady.")
        if not res["quality"]["lighting_ok"]:
            raise HTTPException(status_code=422, detail=f"{angle} capture lighting is poor. Move to better light.")
        results[angle] = {k: v for k, v in res.items() if k != "embedding"}
        embeddings.append(np.array(res["embedding"], dtype=np.float32))

    # Mean-normalized 512-d embedding across all 3 angles
    mean_emb = np.mean(embeddings, axis=0)
    mean_emb = mean_emb / (np.linalg.norm(mean_emb) + 1e-8)

    return {
        "embedding": [float(v) for v in mean_emb.tolist()],
        "angles": results,
        "provider": results["straight"]["provider"],
    }


@app.post("/v1/verify")
def verify_face(req: VerifyRequest):
    bgr = decode_image(req.capture_image_base64)
    res = extract_face_and_embedding(bgr)
    if res["face_count"] != 1:
        return {
            "verified": False,
            "reason": f"Expected 1 face in frame, detected {res['face_count']}",
            "similarity_score": 0.0,
            "liveness_passed": False,
            "quality": res["quality"],
            "provider": res["provider"],
        }

    if not res["quality"]["blur_ok"] or not res["quality"]["lighting_ok"]:
        return {
            "verified": False,
            "reason": "Capture quality failed (blur or lighting check)",
            "similarity_score": 0.0,
            "liveness_passed": False,
            "quality": res["quality"],
            "provider": res["provider"],
        }

    score = cosine_similarity(res["embedding"], req.reference_embedding)

    # Check liveness across challenge frames if provided
    liveness_passed = True
    if req.liveness_frames_base64 and len(req.liveness_frames_base64) >= 2:
        frame_a = decode_image(req.liveness_frames_base64[0])
        frame_b = decode_image(req.liveness_frames_base64[-1])
        diff = float(np.mean(cv2.absdiff(frame_a, frame_b)))
        # Ensure live motion between frames (rejects static photo held still)
        liveness_passed = diff > 2.2

    verified = score >= COSINE_THRESHOLD and liveness_passed
    return {
        "verified": verified,
        "similarity_score": round(score, 4),
        "threshold": COSINE_THRESHOLD,
        "liveness_passed": liveness_passed,
        "quality": res["quality"],
        "provider": res["provider"],
    }
