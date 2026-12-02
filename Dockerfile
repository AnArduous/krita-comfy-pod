# ComfyUI server for the Krita AI Diffusion plugin, for rented GPU pods.
#
# Builds on RunPod's official ComfyUI image (ComfyUI + PyTorch + CUDA already installed, pinned) and adds only what
# the Krita plugin needs, so a pod starts in minutes instead of installing for half an hour.
# Models are NOT in the image: scripts/services.sh downloads them when the pod starts.
# ComfyUI listens on 127.0.0.1 only - reach it through an SSH tunnel (see README.md).

ARG BASE_IMAGE=runpod/comfyui:3.0.0-comfyuiv0.45.0-cuda12.8
FROM ${BASE_IMAGE}

# The Krita plugin version this image follows (its node requirements and model list). Match your Krita plugin.
ARG KRITA_PLUGIN_VERSION=1.49.0

# The base image keeps ComfyUI in /opt/comfyui-baked and pins torch with a constraints file; every pip install
# below honours it, so the image's CUDA build of torch is never replaced.
ENV COMFY=/opt/comfyui-baked \
    PIP_CONSTRAINT=/opt/comfyui-runtime-constraints.txt \
    PIP_NO_CACHE_DIR=1 \
    PIP_ROOT_USER_ACTION=ignore \
    KRITA_PLUGIN_VERSION=${KRITA_PLUGIN_VERSION}

RUN apt-get update \
 && apt-get install -y --no-install-recommends aria2 iproute2 \
 && rm -rf /var/lib/apt/lists/* \
 && { command -v python > /dev/null || ln -s "$(command -v python3)" /usr/local/bin/python; } \
 && python --version

# SSH: key login only. Ubuntu reads sshd_config.d first and the first value wins, so this overrides the base
# image's "PasswordAuthentication yes".
RUN printf '%s\n' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' 'PermitRootLogin prohibit-password' \
      > /etc/ssh/sshd_config.d/00-key-only.conf

# The four node packs the plugin requires (docs.interstice.cloud/comfyui-setup), into the image's own Python.
RUN set -eux; cd "$COMFY/custom_nodes"; \
    for r in Fannovel16/comfyui_controlnet_aux cubiq/ComfyUI_IPAdapter_plus Acly/comfyui-inpaint-nodes Acly/comfyui-tooling-nodes; do \
      d="${r#*/}"; \
      git clone --depth 1 "https://github.com/$r" "$d"; \
      if [ -f "$d/requirements.txt" ]; then python3 -m pip install -r "$d/requirements.txt"; fi; \
      git -C "$d" log -1 --format="$d %h %cs" >> "$COMFY/.krita-nodes-version"; \
    done; \
    cat "$COMFY/.krita-nodes-version"

# The plugin's own model downloader, at the same version as the plugin. Its package refuses to import without the
# websockets git submodule (normally bundled in the release zip), so fetch that submodule; --list proves it imports.
RUN git clone --depth 1 --branch "v${KRITA_PLUGIN_VERSION}" https://github.com/Acly/krita-ai-diffusion /opt/krita-ai-diffusion \
 && git -C /opt/krita-ai-diffusion submodule update --init --depth 1 ai_diffusion/websockets \
 && python3 -m pip install aiohttp tqdm \
 && python3 /opt/krita-ai-diffusion/scripts/download_models.py --sdxl --controlnet --upscalers --prefetch --list /tmp/list-check \
      | tail -n 3 \
 && rm -rf /tmp/list-check

# Tools for batch scripts that run beside ComfyUI (diffusers pipelines, face/person detection, upscaling).
RUN python3 -m pip install diffusers accelerate peft ultralytics \
 && python3 -m pip install --no-deps facenet-pytorch \
 && mkdir -p /opt/models \
 && curl -fsSL -o /opt/models/face_yolov8n.pt https://huggingface.co/Bingsu/adetailer/resolve/main/face_yolov8n.pt \
 && curl -fsSL -o /opt/models/RealESRGAN_x4plus.pth https://huggingface.co/lllyasviel/Annotators/resolve/main/RealESRGAN_x4plus.pth

# Face tools for the plugin's "Face" control (IP-Adapter FaceID). insightface ships a pure-Python wheel since 1.0, so
# nothing is compiled. Installed without its dependency list so it cannot add a second onnxruntime next to one the
# image may already have; the plugin runs face analysis on the CPU, so the CPU onnxruntime is enough.
# The buffalo_l face models are fetched at pod start (scripts/services.sh).
ARG INSIGHTFACE_VERSION=2.1
RUN python3 -m pip install --no-deps "insightface==${INSIGHTFACE_VERSION}" \
 && python3 -m pip install "onnx>=1.13" scikit-image scipy tqdm requests \
 && { python3 -c "import onnxruntime" 2> /dev/null || python3 -m pip install onnxruntime; } \
 && mkdir -p "$COMFY/models/insightface" \
 && python3 -c "import cv2, onnxruntime, insightface; from insightface.app import FaceAnalysis; from insightface.utils import face_align; print('insightface', insightface.__version__, 'onnxruntime', onnxruntime.__version__, 'cv2', cv2.__version__)"

# Build-time checks: torch is still the image's CUDA build, and ComfyUI loads every node pack (CPU quick test).
RUN python3 -c "import torch, sys; print('torch', torch.__version__); sys.exit(0 if '+cu' in torch.__version__ else 'torch was replaced')" \
 && cd "$COMFY" \
 && (timeout 600 python3 main.py --cpu --quick-test-for-ci 2>&1 | tee /tmp/quicktest.log) \
 && if grep -q "IMPORT FAILED" /tmp/quicktest.log; then echo "!! a node pack failed to import"; exit 1; fi \
 && for n in comfyui_controlnet_aux ComfyUI_IPAdapter_plus comfyui-inpaint-nodes comfyui-tooling-nodes; do \
      grep -q "$n" /tmp/quicktest.log || { echo "!! $n missing from the load list"; exit 1; }; done \
 && rm -rf /tmp/quicktest.log "$COMFY/user/default/comfy.settings.json" "$COMFY/temp"

COPY scripts/ /opt/krita/
RUN chmod +x /opt/krita/*.sh

EXPOSE 22
ENTRYPOINT ["/opt/krita/start.sh"]
