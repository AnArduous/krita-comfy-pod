# krita-comfy-pod

A ready-made ComfyUI server image for the [Krita AI Diffusion](https://github.com/Acly/krita-ai-diffusion) plugin,
for rented GPU pods. Instead of installing ComfyUI and the plugin's requirements every time (30+ minutes), a pod
starts from this image and only downloads models.

- **Base:** RunPod's official ComfyUI image (`runpod/comfyui`, pinned in the `Dockerfile`): ComfyUI, PyTorch, CUDA 12.8.
- **Added:** the four node packs the plugin needs (controlnet_aux, IPAdapter_plus, inpaint-nodes, tooling-nodes),
  the plugin's model downloader (same version as the plugin, `KRITA_PLUGIN_VERSION`), aria2, and a few batch tools.
- **Not included:** any models. They download when the pod starts, in parallel, while ComfyUI is already starting.
- **Private by design:** ComfyUI listens on `127.0.0.1:8188` only, because the plugin has no password.
  You reach it through an SSH tunnel. SSH allows key login only.

The image is built by GitHub Actions (`.github/workflows/build-image.yml`) and published as
`ghcr.io/<owner>/krita-comfy-pod:latest`, plus one tag per commit.

## RunPod template

| Setting | Value |
|---|---|
| Container image | `ghcr.io/<owner>/krita-comfy-pod:latest` |
| Container disk | 60 GB (image + plugin models + checkpoints) |
| Volume disk | 0 GB (nothing kept after the pod is gone) |
| Expose TCP ports | `22` |
| Expose HTTP ports | none (add `8888` only when you need JupyterLab for file uploads) |
| Env `CIVITAI_TOKEN` | `{{ RUNPOD_SECRET_civitai_token }}` (a RunPod secret, never plain text) |
| Env `CIVITAI_FILES` | `versionId:fileId:name.safetensors` entries, space-separated |

Add your SSH **public** key in the RunPod account settings; RunPod passes it to the pod as `PUBLIC_KEY`.

The pod log ends with `KRITA_POD_READY` and prints the tunnel command for that pod.

## Connect Krita

1. In PowerShell, open the tunnel and leave the window open:

   ```powershell
   ssh -N -L 8188:127.0.0.1:8188 root@<pod IP> -p <pod SSH port> -i $HOME\.ssh\id_ed25519
   ```

2. In Krita: AI Image Generation docker → Configure → Connection → **Custom Server** → `http://127.0.0.1:8188` → Connect.

## Vast.ai

Use the image with the SSH launch mode and set the on-start script to `bash /opt/krita/services.sh`
(Vast sets up SSH itself). Set `CIVITAI_TOKEN` and `CIVITAI_FILES` as environment variables.

## Logs on the pod

`/workspace/logs/`: `startup.log`, `comfyui.log`, `plugin_models.log`, `face_models.log`, `civitai_<name>.log`, and `READY` when done.

## Updating

- **New ComfyUI:** change `BASE_IMAGE` in the `Dockerfile` to a newer `runpod/comfyui:<version>-cuda12.8` tag.
- **New Krita plugin version:** change `KRITA_PLUGIN_VERSION` to match the plugin installed in Krita.

Pushing the change rebuilds the image (about 10–20 minutes). New pods use it automatically.
