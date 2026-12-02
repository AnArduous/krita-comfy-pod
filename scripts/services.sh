#!/bin/bash
# Starts ComfyUI on 127.0.0.1:8188 (reachable only through an SSH tunnel) and, at the same time, downloads:
#   - the Krita plugin's SDXL models (ControlNets, IP-Adapter, inpaint, upscalers, preprocessors) from Hugging Face
#   - any checkpoints listed in $CIVITAI_FILES, using $CIVITAI_TOKEN
#   - insightface's buffalo_l face models, for the plugin's "Face" control (loaded once on the CPU as a check)
# ComfyUI picks up new model files without a restart. Safe to run again (finished downloads are skipped).
# On Vast.ai, run this as the instance's on-start script.
#
# Settings (environment variables, set in the pod template):
#   CIVITAI_FILES  space-separated  versionId:fileId:filename.safetensors  (Civitai "download" ids)
#   CIVITAI_TOKEN  Civitai API key - best from a provider secret, never typed into a file
#   COMFY_ARGS     extra ComfyUI arguments (optional)
set -u
COMFY=${COMFY:-/opt/comfyui-baked}
W=/workspace; L=$W/logs
mkdir -p "$W" "$L"
log() { echo "[krita-pod $(date +%T)] $*" | tee -a "$L/startup.log"; }
T0=$(date +%s)

# Short paths under /workspace (they also work when a volume is mounted there).
[ -e "$W/ComfyUI" ] || ln -s "$COMFY" "$W/ComfyUI"
[ -e "$W/models" ] || ln -s /opt/models "$W/models"
CK=$COMFY/models/checkpoints
mkdir -p "$CK" "$COMFY/models/loras"

log "downloads started: plugin models + face models + $(echo ${CIVITAI_FILES:-} | wc -w) checkpoint(s)"
rm -f "$L/.plugin_models_ok" "$L/.face_models_ok"
( python3 /opt/krita-ai-diffusion/scripts/download_models.py --sdxl --controlnet --upscalers --prefetch -j 8 "$COMFY" \
    && touch "$L/.plugin_models_ok" ) > "$L/plugin_models.log" 2>&1 &
PIDS=("$!")
# Same folder and model name the IP-Adapter node pack uses (models/insightface, buffalo_l); loading it once proves
# the download and the CPU runtime both work.
( python3 -c "from insightface.app import FaceAnalysis; FaceAnalysis(name='buffalo_l', root='$COMFY/models/insightface', providers=['CPUExecutionProvider']).prepare(ctx_id=-1, det_size=(640, 640))" \
    && touch "$L/.face_models_ok" ) > "$L/face_models.log" 2>&1 &
PIDS+=("$!")
for spec in ${CIVITAI_FILES:-}; do
  IFS=: read -r v f name <<< "$spec"
  [ -n "${name:-}" ] || { log "!! bad CIVITAI_FILES entry '$spec' (want versionId:fileId:name)"; continue; }
  /opt/krita/civitai-get.sh "$v" "$f" "$CK/$name" > "$L/civitai_${name%.*}.log" 2>&1 &
  PIDS+=("$!")
done

log "starting ComfyUI on 127.0.0.1:8188"
cd "$COMFY"
nohup python3 main.py --listen 127.0.0.1 --port 8188 ${COMFY_ARGS:-} > "$L/comfyui.log" 2>&1 &
for i in $(seq 1 90); do curl -s -o /dev/null http://127.0.0.1:8188/system_stats && break; sleep 2; done
if curl -s -o /dev/null http://127.0.0.1:8188/system_stats; then
  log "ComfyUI is up after $(( $(date +%s) - T0 )) s ($(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader 2>/dev/null | head -n 1))"
else
  log "!! ComfyUI did not answer - see $L/comfyui.log"
fi
grep -q "IMPORT FAILED" "$L/comfyui.log" && log "!! a node pack failed to import - see $L/comfyui.log"

for p in "${PIDS[@]}"; do wait "$p"; done
[ -f "$L/.plugin_models_ok" ] && log "plugin models: ok" || log "!! plugin models: see $L/plugin_models.log"
[ -f "$L/.face_models_ok" ] && log "face models (insightface buffalo_l): ok" || log "!! face models: see $L/face_models.log"
for spec in ${CIVITAI_FILES:-}; do
  name=${spec##*:}
  [ -s "$CK/$name" ] && log "checkpoint ok: $name ($(du -h "$CK/$name" | cut -f1))" || log "!! checkpoint missing: $name - see $L/civitai_${name%.*}.log"
done
# Positive check: ComfyUI must be listening on 127.0.0.1:8188 and on nothing wider.
LISTEN=$(ss -ltnH 2>/dev/null | awk '{print $4}' | grep ':8188$' | sort -u | tr '\n' ' ')
case "$LISTEN" in
  "127.0.0.1:8188 ") log "8188 is localhost-only" ;;
  "")                log "!! nothing listens on 8188 (or ss is missing)" ;;
  *)                 log "!! 8188 listens on: $LISTEN- expected 127.0.0.1 only" ;;
esac
df -h / | tail -n 1 | awk '{print "[krita-pod] disk: " $3 " used, " $4 " free"}' | tee -a "$L/startup.log"

if [ -n "${RUNPOD_PUBLIC_IP:-}" ] && [ -n "${RUNPOD_TCP_PORT_22:-}" ]; then
  log "tunnel (PowerShell): ssh -N -L 8188:127.0.0.1:8188 root@$RUNPOD_PUBLIC_IP -p $RUNPOD_TCP_PORT_22 -i \$HOME\\.ssh\\id_ed25519"
fi
PROBLEMS=$(grep -c '\] !!' "$L/startup.log")
if [ "$PROBLEMS" -eq 0 ]; then
  log "KRITA_POD_READY after $(( $(date +%s) - T0 )) s - connect Krita to http://127.0.0.1:8188 through the tunnel"
  touch "$L/READY"
else
  log "KRITA_POD_NOT_READY after $(( $(date +%s) - T0 )) s - $PROBLEMS problem line(s) marked !! above"
fi
