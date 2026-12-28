FROM python:3.11-slim

WORKDIR /app

# Runtime libs required by OpenCV + InsightFace C++ extensions
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    libgl1 \
    libglib2.0-0 \
    libgomp1 \
    && rm -rf /var/lib/apt/lists/*

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Pre-download InsightFace buffalo_l weights at image build time
# so Railway container startup and first face verification are fast (< 1s)
ENV INSIGHTFACE_MODEL=buffalo_l
RUN python -c "from insightface.app import FaceAnalysis; app = FaceAnalysis(name='buffalo_l', providers=['CPUExecutionProvider']); app.prepare(ctx_id=-1, det_size=(480, 480))"

COPY main.py .

EXPOSE 8081
# Honor Railway's injected $PORT variable (falls back to 8081 locally)
CMD ["sh", "-c", "uvicorn main:app --host 0.0.0.0 --port ${PORT:-8081}"]
