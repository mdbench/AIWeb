# AIWeb

AIWeb is a lightweight, deployable web application that runs an offline-capable AI assistant directly in the browser using WebGPU.

---

![AIWeb](https://raw.githubusercontent.com/mdbench/AIWeb/master/demo.png)

---

## Functionality

AIWeb is built as a single-file, offline-capable HTML/CSS/JavaScript application that persists data locally in IndexedDB (`AIWeb`). Key capabilities include:

- **Local WebGPU Inference:** Auto-loads `Qwen2.5-0.5B-Instruct-q4f16_1-MLC` via WebLLM on boot and caches model weights in browser Cache Storage for offline use.
- **IndexedDB Script & Prompt Caching:** Stores remote CDN ESM modules in a `scripts` object store so subsequent loads resolve from IndexedDB as a local network cache, and serves previously asked queries directly from the `prompts` cache.
- **Turn Management (Redo & Delete):** Regenerating a response removes the old turn, re-saves the original question directly above the new reply with ordered timestamps, streams live with auto-scroll, and overwrites both records in IndexedDB. Deleting a response removes both the paired question and answer from the `chat` store and clears its cached `prompts` entry.
- **Markdown Rendering & Live Code Preview:** Formats streamed responses in real time with Markdown and fenced code blocks that include toggleable **Code** and sandboxed **Preview** tabs for HTML, SVG, and Markdown.
- **Live Search, Console & Telemetry:** Search and re-serve cached queries from the toolbar, monitor real-time CPU activity, JS heap memory, tokens/sec, and filterable logs in the collapsible console, and adjust generation parameters (`Temp`, `Max Tok`, `Top P`, `Rep`).
- **Settings, Shortcuts & Wipe Controls:** Toggle light/dark mode, view keyboard shortcuts (`Enter`, `Shift + Enter`, `Ctrl + .`, `Ctrl + L`, `Ctrl + K`), inspect live IndexedDB store counts, and individually wipe the `chat`, `prompts`, or `scripts` tables behind confirmation prompts.

## Docker & Portainer Release Deployment

GitHub Actions builds the coterminal image (`scripts/build_aiweb.sh`), exports it with `docker save` as `aiweb-coterminal-3013.tar` (plus `aiweb-coterminal-3013.tar.sha256`), and attaches it to a **GitHub Release** on port `3013`.

### How Coterminal Mode Works

The Docker build injects a hybrid runtime into `AIWeb.html` backed by a FastAPI proxy (`/api/chat`, `/api/coterminal`, and `/api/health`) and an Ollama sidecar, letting you choose between three execution modes in the toolbar:

- **Coterminal (Draft→Verify):** Leverages both the user's device and the backend Ollama server to accelerate generation and produce a single unified response:
  1. **Phase 1 (Local Frontend Draft):** The browser's local WebGPU model (`Qwen2.5-0.5B-Instruct-q4f16_1-MLC`) immediately generates the opening seed tokens (16–40 tokens) on the user's device with zero network latency.
  2. **Phase 2 (Backend Ollama Continuation):** The prompt plus those pre-computed seed tokens are handed off to `/api/coterminal` on the FastAPI backend. Ollama (kept warm in memory via `keep_alive: "10m"`) continues seamlessly from the frontend draft, delivering the larger model's quality without paying the full cold-start prefill/decode cost.
  - If a client device lacks WebGPU, it automatically skips Phase 1 and offloads straight to Ollama on the backend.
- **Backend Only (Ollama):** Sends prompts exclusively to the server-side Ollama container via `/api/chat` so heavy models run on the host without taxing the client device.
- **Frontend Only (WebGPU/WASM):** Runs entirely in the browser using IndexedDB-cached scripts and local model weights, preserving full offline capability.

All modes continue to use the existing `AIWeb` IndexedDB storage (`chat`, `prompts`, `settings`, `stats`, and `scripts`) and cache completed responses for instant replay.

### Memory & Hardware Specs

Memory needs depend on whether the backend model runs on **GPU VRAM** or **system RAM (CPU-only)**, plus overhead for the OS, Docker/Portainer (~1.5–2 GB), and the browser tab running the 0.5B frontend (~0.8–1.2 GB if opened on the same host).

| Host Memory / Tier | Recommended Backend Model (Q4_K_M) | Approx. Model Weights | Notes |
| :--- | :--- | :--- | :--- |
| **8 GB Total RAM** (Tight floor) | `qwen2.5:3b` or `qwen2.5-coder:3b` | ~1.9 GB | Safest comfortable fit on 8 GB hosts; `qwen2.5:7b` risks swap thrashing or OOM kills unless running headless with reduced context (`num_ctx` 2048–4096). |
| **12 GB Total RAM / VRAM** (Comfortable) | `qwen2.5:7b`, `qwen2.5-coder:7b`, or `deepseek-r1:8b` | ~4.7–5.2 GB | Leaves ~3–4 GB of headroom for Docker, Portainer, KV cache, and the coterminal browser frontend. With a dedicated 12 GB GPU, `qwen2.5:7b-instruct-q5_K_M`/`q6_K` or short-context `deepseek-r1:14b` also fit. |
| **16–32 GB RAM** (or **8–16 GB VRAM**) | `qwen2.5:7b`–`qwen2.5:14b` | ~4.7–9.3 GB | Sweet spot for snappy 7B–8B streaming with larger context windows; 16 GB VRAM + 32 GB RAM is ideal for 14B models. |
| **64 GB+ RAM** (or **24–32 GB+ VRAM**) | `qwen2.5-coder:32b` | ~20 GB | Full 32B class resident in memory with context headroom. |

### Import & Deploy Process

1. Go to the repository's **Releases** page and download `aiweb-coterminal-3013.tar` (and optionally verify with `sha256sum -c aiweb-coterminal-3013.tar.sha256`).
2. In **Portainer**, navigate to **Images → Import**, upload `aiweb-coterminal-3013.tar`, and confirm it loads as `aiweb-coterminal:latest`.
3. In **Portainer**, navigate to **Stacks → Add stack**, name the stack `aiweb-coterminal`, and paste the YAML below.
4. The stack spins up an `ollama` sidecar, pulls `qwen2.5:7b` on first boot via `ollama-init`, and serves AIWeb on `http://<your-host>:3013`. (On an 8 GB host, change `ollama pull qwen2.5:7b` to `qwen2.5:3b`.)

### Portainer Stack YAML (`docker-compose.yml`)

```yaml
services:
  ollama:
    image: ollama/ollama:latest
    container_name: aiweb-ollama
    restart: unless-stopped
    volumes:
      - ollama_data:/root/.ollama
    ports:
      - "11434:11434"
    # Uncomment if your Portainer host has an NVIDIA GPU + nvidia-container-toolkit
    # deploy:
    #   resources:
    #     reservations:
    #       devices:
    #         - driver: nvidia
    #           count: all
    #           capabilities: [gpu]

  ollama-init:
    image: ollama/ollama:latest
    container_name: aiweb-ollama-init
    depends_on:
      - ollama
    environment:
      - OLLAMA_HOST=http://ollama:11434
    entrypoint: ["/bin/sh", "-c"]
    command:
      - |
        echo "Waiting for Ollama..."
        until ollama list >/dev/null 2>&1; do sleep 2; done
        ollama pull qwen2.5:7b
        echo "Model ready."
    restart: "no"

  aiweb-coterminal:
    image: aiweb-coterminal:latest
    pull_policy: never
    container_name: aiweb-coterminal
    restart: unless-stopped
    depends_on:
      - ollama
    ports:
      - "3013:3013"
    environment:
      - UPSTREAM_API_TYPE=ollama
      - UPSTREAM_LLM_URL=http://ollama:11434

volumes:
  ollama_data:
```

## Due-Outs

- Add Export/Import for IndexedDB Chat and Prompt Caches
- Add Optional Model Selector for Larger WebGPU Tiers

## Want to contribute?

Send me a pull request.