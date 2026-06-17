#!/usr/bin/env bash
# Install PersonaPlex natively into /opt/personaplex (uv venv, Python 3.12).
# Run inside the container, as root, AFTER fix-nvidia-userspace.sh.
set -euo pipefail

APP_DIR=/opt/personaplex
REPO=https://github.com/NVIDIA/personaplex.git

echo ">> System dependencies ..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq build-essential pkg-config libopus-dev git curl ca-certificates \
                       openssl libnss3-tools

echo ">> Installing uv (Astral) ..."
if ! command -v uv >/dev/null 2>&1; then
  curl -LsSf https://astral.sh/uv/install.sh | sh
fi
export PATH="$HOME/.local/bin:$PATH"

echo ">> Cloning PersonaPlex ..."
if [ ! -d "$APP_DIR/.git" ]; then
  git clone --depth 1 "$REPO" "$APP_DIR"
fi
cd "$APP_DIR"

echo ">> Creating venv (Python 3.12) and installing moshi ..."
uv venv .venv --python 3.12
uv pip install --python .venv ./moshi

echo ">> Verifying torch + CUDA ..."
.venv/bin/python - <<'PY'
import torch
print("torch", torch.__version__, "cuda_available", torch.cuda.is_available())
if torch.cuda.is_available():
    print("device 0:", torch.cuda.get_device_name(0))
PY

mkdir -p /root/.secrets "$APP_DIR/ssl" "$APP_DIR/hf-cache"
echo ">> Done. Next: copy config.env.example -> $APP_DIR/.env, set /root/.secrets/hf-token,"
echo "   install systemd unit + run.sh, then 'systemctl start personaplex'."
