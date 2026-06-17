# PersonaPlex in a Proxmox LXC (GPU) — Setup & Hardening

Run **[NVIDIA PersonaPlex](https://github.com/NVIDIA/personaplex)** — a real‑time, full‑duplex
speech‑to‑speech model (Moshi 7B) — **natively inside an unprivileged Proxmox LXC container**
sharing the host GPU with your other containers.

This repo packages a reproducible install plus the three non‑obvious fixes you will hit on a
real Proxmox box:

1. **NVIDIA driver/library mismatch** after an `apt` upgrade inside the container.
2. **CUDA picking the wrong GPU** (it does *not* use `nvidia-smi` ordering by default).
3. **Browser microphone needs HTTPS** but PersonaPlex's built‑in `mkcert` auto‑cert is flaky.

> Audio is captured in the **browser** over WebRTC/WebSocket, so the container stays headless —
> no PulseAudio/Pipewire needed. That's what makes LXC a good fit.

---

## Requirements

| Item | Value |
|---|---|
| Container OS | Ubuntu 24.04 LTS |
| Python | 3.12 (via `uv`) |
| **VRAM** | **≥ 24 GB** for real‑time (~170 ms). 7B weights ≈ 16 GB; `--cpu-offload` works but kills real‑time. |
| Disk | ≥ 50 GB (model ≈ 16–20 GB) |
| Host | Proxmox VE with a working NVIDIA driver, GPU device nodes passed into the LXC |
| HF access | A HuggingFace account that has **accepted the gated license** of `nvidia/personaplex-7b-v1` + a Read token |

This guide assumes the **host driver already works** (`nvidia-smi` on the host lists your GPUs)
and the container has the GPU device nodes mounted. See
[NVIDIA GPU passthrough to LXC](https://theorangeone.net/posts/lxc-nvidia-gpu-passthrough/) if not.

---

## Architecture

```
Browser (mic/audio, WebRTC) ──HTTPS:8998──▶ LXC container (unprivileged)
                                              ├─ moshi.server  (uv venv, py3.12)
                                              └─ GPU via /dev/nvidia* device nodes
                                                 CUDA_DEVICE_ORDER=PCI_BUS_ID, CUDA_VISIBLE_DEVICES=<your 24GB GPU>
```

If the chosen GPU is shared with another container/service, use
[`scripts/personaplex-session`](scripts/personaplex-session) to free VRAM on start and release it on stop.

---

## Quick start

```bash
# 0) On the Proxmox host: confirm the host driver version (you'll match it inside the CT)
cat /proc/driver/nvidia/version    # e.g. 580.82.07

# 1) Inside the LXC container, as root:
git clone https://github.com/braindeadx1/personaplex-lxc-gpu-setup.git /opt/setup
cd /opt/setup

# 2) Make the in-container userspace driver match the HOST (see "Fix 1" below)
DRIVER_VERSION=580.82.07 ./scripts/fix-nvidia-userspace.sh

# 3) Install PersonaPlex natively
./scripts/install-personaplex.sh        # apt deps, uv, clone, venv, moshi

# 4) Configure + add your HuggingFace token
cp config.env.example /opt/personaplex/.env
$EDITOR /opt/personaplex/.env           # set CUDA_VISIBLE_DEVICES + CERT_IP
printf %s 'hf_xxx' > /root/.secrets/hf-token && chmod 600 /root/.secrets/hf-token

# 5) Install + start the service
cp systemd/personaplex.service /etc/systemd/system/
cp scripts/run.sh /opt/personaplex/run.sh && chmod +x /opt/personaplex/run.sh
systemctl daemon-reload && systemctl start personaplex

# 6) Open the Web UI (accept the self-signed cert warning)
#    https://<container-ip>:8998
```

Don't `systemctl enable` it if the GPU is shared — start/stop it on demand instead.

---

## The three fixes (why they matter)

### Fix 1 — NVIDIA userspace must match the host kernel module exactly
In an LXC the **kernel module lives on the host**; the container only ships **userspace libraries**.
If `apt` upgrades them to a newer version than the host driver you get:

```
Failed to initialize NVML: Driver/library version mismatch
```

**Do not install the NVIDIA driver from `apt` inside the container.** Instead install the matching
`.run` with `--no-kernel-modules`, and pin apt so it never "helpfully" upgrades it:

```bash
DRIVER_VERSION=$(cat /proc/driver/nvidia/version | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
./scripts/fix-nvidia-userspace.sh        # purges apt nvidia, installs matching .run, writes apt pin
```

See [`scripts/fix-nvidia-userspace.sh`](scripts/fix-nvidia-userspace.sh).

### Fix 2 — CUDA does not use `nvidia-smi` GPU ordering
By default CUDA orders devices "fastest first", so `CUDA_VISIBLE_DEVICES=0` may select the *wrong*
card (e.g. a newer 12 GB GPU instead of your 24 GB one). Always set:

```ini
CUDA_DEVICE_ORDER=PCI_BUS_ID     # now index matches `nvidia-smi`
CUDA_VISIBLE_DEVICES=0           # the index of your >=24GB GPU per nvidia-smi
```

Verify: `python -c "import torch;print(torch.cuda.get_device_name(0))"`.

### Fix 3 — HTTPS for the browser microphone
`getUserMedia` (the mic) only works in a **secure context**: HTTPS, or `http://localhost`.
PersonaPlex's built‑in `mkcert` auto‑cert often fails on a fresh container and silently falls
back to HTTP. We generate a plain **self‑signed cert** instead — `moshi.server` uses an existing
`cert.pem`/`key.pem` in the `--ssl` dir and skips mkcert. [`run.sh`](scripts/run.sh) does this
automatically. Options to reach it:

- **LAN:** open `https://<container-ip>:8998` and accept the warning, or
- **Remote/clean:** SSH‑tunnel and use `https://localhost:8998` (localhost is always "secure").

---

## Files

| Path | Purpose |
|---|---|
| [`scripts/fix-nvidia-userspace.sh`](scripts/fix-nvidia-userspace.sh) | Make container NVIDIA userspace match host (Fix 1) + apt pin |
| [`scripts/install-personaplex.sh`](scripts/install-personaplex.sh) | apt deps, `uv`, clone repo, venv, install moshi |
| [`scripts/run.sh`](scripts/run.sh) | Loads `.env`, reads HF token, makes self‑signed cert, starts server |
| [`config.env.example`](config.env.example) | Runtime config (copy to `/opt/personaplex/.env`) |
| [`systemd/personaplex.service`](systemd/personaplex.service) | systemd unit (start on demand) |
| [`scripts/personaplex-session`](scripts/personaplex-session) | **Run on the Proxmox host** — frees a shared GPU, starts/stops the service |

---

## GPU coexistence (shared GPU)

If your 24 GB GPU is already used by another container (LLM server, embeddings, image gen, …),
PersonaPlex won't fit alongside it. [`scripts/personaplex-session`](scripts/personaplex-session)
(run on the **host**) stops the configured "neighbour" container(s) to free VRAM, starts
PersonaPlex, and reverses it on `off`:

```bash
# edit the CT IDs at the top of the script first
personaplex-session on      # pause neighbours -> start PersonaPlex
personaplex-session status
personaplex-session off     # stop PersonaPlex -> resume neighbours
```

This is time‑sharing. A cleaner long‑term answer is an on‑demand wake proxy or a dedicated GPU.

---

## Tests

```bash
# GPU visible + correct card
nvidia-smi --query-gpu=index,name,driver_version --format=csv
python -c "import torch;print(torch.cuda.is_available(), torch.cuda.get_device_name(0))"

# Offline inference (no browser) — proves the full pipeline
cd /opt/personaplex && source .venv/bin/activate
export HF_TOKEN=$(cat /root/.secrets/hf-token) HF_HOME=/opt/personaplex/hf-cache
python -m moshi.offline \
  --input-wav assets/test/input_assistant.wav \
  --output-wav /tmp/out.wav --output-text /tmp/out.json \
  --voice-prompt NATF2.pt --voice-prompt-dir <extracted voices dir> \
  --text-prompt "You are a helpful assistant." --seed 42424242
# -> /tmp/out.wav + agent text, e.g. "Hello, this is Lisa. How can I help you today?"

# Web UI
curl -sk -o /dev/null -w "%{http_code}\n" https://localhost:8998/   # 200
```

Expected GPU load when serving the 7B model: **~19 GB** on the selected GPU.

---

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `Failed to initialize NVML: Driver/library version mismatch` | Fix 1 — userspace ≠ host driver. Run `fix-nvidia-userspace.sh`. |
| Model loads on the wrong/too‑small GPU | Fix 2 — set `CUDA_DEVICE_ORDER=PCI_BUS_ID`. |
| Browser shows no microphone / `getUserMedia` blocked | Fix 3 — use HTTPS or `http://localhost` via tunnel. |
| `[auto-cert] mkcert failed. Using HTTP.` | Provide your own `cert.pem`/`key.pem` (run.sh does this); `apt install libnss3-tools` if you prefer mkcert. |
| HTTP 401 downloading the model | Accept the gated license on the HF model page **and** set a valid `HF_TOKEN`. |
| `libopus` build error | `apt install libopus-dev pkg-config build-essential`. |
| `moshi.models.loaders has no attribute CheckpointInfo` | The repo's bundled moshi differs from the HF card example — download with `huggingface_hub.snapshot_download`, run via `moshi.server` / `moshi.offline`. |

---

## Known limitations

- Needs **≥24 GB VRAM** for real‑time; below that only `--cpu-offload` (degraded).
- Self‑signed HTTPS → one‑time browser warning (cert not signed by a browser‑trusted CA).
- `nvidia-container-toolkit` is unreliable on current PVE/LXC → native install is preferred over Docker here.
- Live, two‑way voice can only be exercised from a real browser with a microphone.

## References

- https://github.com/NVIDIA/personaplex · https://huggingface.co/nvidia/personaplex-7b-v1
- Paper: https://arxiv.org/abs/2602.06053 · Moshi: https://arxiv.org/abs/2410.00037

## License

MIT (this packaging/scripts). PersonaPlex itself is governed by the **NVIDIA Open Model License**;
the model weights are gated on HuggingFace.
