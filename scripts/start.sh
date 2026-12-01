#!/bin/bash
# Pod entrypoint (RunPod): SSH with key login only, optional JupyterLab, then services.sh (ComfyUI + downloads).
# Stays running until the pod is stopped.
set -u
mkdir -p /workspace/logs && : > /workspace/logs/startup.log      # fresh log each boot; services.sh appends to it
log() { echo "[krita-pod $(date +%T)] $*" | tee -a /workspace/logs/startup.log; }

# --- SSH: RunPod passes the account's public key in $PUBLIC_KEY. Passwords are switched off in the image. ---
mkdir -p /root/.ssh /run/sshd && chmod 700 /root/.ssh
[ -f /etc/ssh/ssh_host_ed25519_key ] || ssh-keygen -A -q
if [ -n "${PUBLIC_KEY:-}" ]; then
  printf '%s\n' "$PUBLIC_KEY" >> /root/.ssh/authorized_keys
  chmod 600 /root/.ssh/authorized_keys
else
  # RunPod does not always pass the account's keys to custom templates: set PUBLIC_KEY in the template's env.
  log "!! no PUBLIC_KEY - SSH will refuse every login. Put your public key in the template env as PUBLIC_KEY."
fi
/usr/sbin/sshd && log "SSH started (key login only)"

# Make the pod's basic settings visible in SSH sessions too (secrets such as CIVITAI_TOKEN are NOT written out).
printenv | grep -E '^(RUNPOD_|PATH=|CUDA|LD_LIBRARY_PATH=|PIP_CONSTRAINT=|COMFY=|KRITA_PLUGIN_VERSION=)' \
  | grep -vE '^[^=]*(SECRET|TOKEN|KEY|PASSWORD)[^=]*=' | sed -E 's/^([^=]+)=(.*)$/export \1="\2"/' > /etc/profile.d/pod-env.sh

# --- JupyterLab on 8888: reachable from outside only if the pod exposes HTTP port 8888 (off by default in the
#     template). It uses $JUPYTER_PASSWORD as its token when that is set. JUPYTER=off skips it entirely. ---
if [ "${JUPYTER:-on}" != "off" ] && command -v jupyter > /dev/null; then
  mkdir -p /workspace
  nohup jupyter lab --allow-root --no-browser --ip=0.0.0.0 --port=8888 \
    --ServerApp.root_dir=/workspace --FileContentsManager.delete_to_trash=False \
    --ServerApp.terminado_settings='{"shell_command":["/bin/bash"]}' \
    --IdentityProvider.token="${JUPYTER_PASSWORD:-}" > /var/log/jupyter.log 2>&1 &
  log "JupyterLab started on 8888"
fi

# --- ComfyUI + model downloads ---
/opt/krita/services.sh &
SVC=$!

trap 'log "pod stopping"; kill $SVC 2>/dev/null; pkill -TERM -f "main.py --listen" 2>/dev/null; pkill -TERM -f jupyter-lab 2>/dev/null; exit 0' SIGTERM SIGINT
sleep infinity &
wait $!
