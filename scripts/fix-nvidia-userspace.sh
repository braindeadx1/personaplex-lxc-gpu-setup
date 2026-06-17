#!/usr/bin/env bash
# Fix 1: make the container's NVIDIA *userspace* match the HOST kernel module.
#
# In an LXC the kernel module is the host's; the container must ship the exact same
# userspace version. apt tends to upgrade it (mismatch -> "NVML Driver/library version
# mismatch"). This purges apt-nvidia, installs the matching .run with --no-kernel-modules,
# and pins apt so it never reinstalls nvidia.
#
# Usage (inside the container, as root):
#   DRIVER_VERSION=580.82.07 ./scripts/fix-nvidia-userspace.sh
# If DRIVER_VERSION is unset it is read from /proc/driver/nvidia/version.
set -euo pipefail

DRIVER_VERSION="${DRIVER_VERSION:-$(grep -oE '[0-9]+\.[0-9]+\.[0-9]+' /proc/driver/nvidia/version 2>/dev/null | head -1 || true)}"
if [ -z "${DRIVER_VERSION:-}" ]; then
  echo "ERROR: set DRIVER_VERSION to the HOST driver version (see 'cat /proc/driver/nvidia/version' on the host)." >&2
  exit 1
fi
RUN="NVIDIA-Linux-x86_64-${DRIVER_VERSION}.run"
URL="https://us.download.nvidia.com/XFree86/Linux-x86_64/${DRIVER_VERSION}/${RUN}"

echo ">> Target NVIDIA userspace version: ${DRIVER_VERSION}"

echo ">> Purging any apt-installed NVIDIA packages ..."
export DEBIAN_FRONTEND=noninteractive
apt-get purge -y 'nvidia-*' 'libnvidia-*' 'xserver-xorg-video-nvidia-*' 2>/dev/null || true
apt-get autoremove -y 2>/dev/null || true

echo ">> Pinning apt so nvidia is never reinstalled from the repo ..."
cat > /etc/apt/preferences.d/no-apt-nvidia <<'EOF'
Package: nvidia-* libnvidia-* xserver-xorg-video-nvidia-*
Pin: release *
Pin-Priority: -1
EOF

echo ">> Downloading ${RUN} ..."
curl -fsSL -o "/root/${RUN}" "$URL"
chmod +x "/root/${RUN}"

echo ">> Installing userspace only (--no-kernel-modules) ..."
"/root/${RUN}" --no-kernel-modules --silent --no-questions

echo ">> Verifying ..."
nvidia-smi --query-gpu=index,name,driver_version --format=csv

echo ">> Done. driver_version above MUST equal the host (${DRIVER_VERSION})."
