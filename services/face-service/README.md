# Self-Hosted Face Verification & Liveness Service

FastAPI microservice using **InsightFace (`buffalo_l`) + ONNX Runtime** for 512-D face embedding extraction, single-face / blur / brightness quality checks, and 1:1 cosine similarity matching with Supabase `pgvector`.

## Run Locally

```bash
cd services/face-service
python -m venv .venv
.venv\Scripts\activate
pip install -r requirements.txt
uvicorn main:app --host 0.0.0.0 --port 8081
```

## Environment Variables

- `FACE_MATCH_THRESHOLD` (default `0.52` cosine similarity)
- `MIN_BLUR_VARIANCE` (default `35.0`)
- `MIN_BRIGHTNESS` / `MAX_BRIGHTNESS` (default `35.0` / `235.0`)
- `ALLOW_DEV_FALLBACK` (`false` in production; set `true` only if InsightFace weights are not downloaded yet during local testing)

## Connect to Supabase Edge Functions

Deploy this service (Docker / Cloud Run / Fly.io / VM) and set the Edge Function secret:

```bash
supabase secrets set FACE_SERVICE_URL=https://your-face-service.example.com FACE_SERVICE_SECRET=your-secret
```
