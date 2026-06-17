#!/usr/bin/env bash
# PersonaPlex server launcher (moshi.server), reproducible.
# Loads /opt/personaplex/.env, injects the HF token, ensures a self-signed cert,
# then starts the server. Used by personaplex.service.
set -euo pipefail

APP_DIR=/opt/personaplex
cd "$APP_DIR"

# --- config ---
set -a
# shellcheck disable=SC1091
source "$APP_DIR/.env"
set +a

# --- HuggingFace token (gated model nvidia/personaplex-7b-v1) ---
if [ -f /root/.secrets/hf-token ]; then
  HF_TOKEN="$(tr -d ' \t\r\n' < /root/.secrets/hf-token)"
  export HF_TOKEN HUGGING_FACE_HUB_TOKEN="$HF_TOKEN"
else
  echo "WARN: /root/.secrets/hf-token missing — gated model download will 401." >&2
fi

mkdir -p "$SSL_DIR" "$HF_HOME"

# --- self-signed cert (Fix 3) ---
# moshi.server uses an existing cert.pem/key.pem and skips its flaky mkcert path.
# Browser microphone (getUserMedia) requires HTTPS or http://localhost.
if [ ! -f "$SSL_DIR/cert.pem" ] || [ ! -f "$SSL_DIR/key.pem" ]; then
  echo "Generating self-signed certificate in $SSL_DIR ..."
  openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$SSL_DIR/key.pem" -out "$SSL_DIR/cert.pem" -days 3650 \
    -subj "/CN=personaplex" \
    -addext "subjectAltName=DNS:localhost,IP:${CERT_IP:-127.0.0.1},IP:127.0.0.1"
fi

echo "Starting PersonaPlex on https://${HOST}:${PORT} (GPU index ${CUDA_VISIBLE_DEVICES})"
exec "$APP_DIR/.venv/bin/python" -m moshi.server \
  --host "$HOST" --port "$PORT" --ssl "$SSL_DIR"
