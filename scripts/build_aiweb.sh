#!/usr/bin/env bash
set -euo pipefail

BUILD_DIR="./docker-build"
mkdir -p "$BUILD_DIR"

if [[ ! -f "./AIWeb.html" ]]; then
  echo "ERROR: AIWeb.html not found in repository root." >&2
  exit 1
fi

echo "[1/4] Injecting true coterminal (Frontend Draft -> Backend Ollama Continue) hooks into AIWeb.html..."

python3 - <<'PY'
from pathlib import Path

src = Path("./AIWeb.html").read_text(encoding="utf-8")

old_param_bar = '<div class="param-bar">'
new_param_bar = '''<div class="param-bar">
                    <label class="mini-param">Mode
                        <select id="engine-mode" style="background:var(--background);color:var(--text);border:1px solid var(--border);border-radius:6px;padding:2px 6px;font-size:0.7rem;">
                            <option value="coterminal" selected>Coterminal (Draft→Verify)</option>
                            <option value="backend">Backend Only (Ollama)</option>
                            <option value="frontend">Frontend Only (WebGPU/WASM)</option>
                        </select>
                    </label>
                    <label class="mini-param">Backend
                        <select id="backend-model" style="background:var(--background);color:var(--text);border:1px solid var(--border);border-radius:6px;padding:2px 6px;font-size:0.7rem;">
                            <option value="qwen2.5:7b">qwen2.5:7b</option>
                            <option value="qwen2.5:3b">qwen2.5:3b</option>
                            <option value="qwen2.5-coder:7b">qwen2.5-coder:7b</option>
                            <option value="deepseek-r1:8b">deepseek-r1:8b</option>
                        </select>
                    </label>'''

if old_param_bar in src:
    src = src.replace(old_param_bar, new_param_bar, 1)

hook_js = r'''
        // === TRUE COTERMINAL: FRONTEND DRAFT + BACKEND OLLAMA ACCELERATION ===
        app.backendUrl = window.location.origin;
        app.wasmFallbackActive = false;

        async function checkBackendHealth() {
            try {
                const res = await fetch(`${app.backendUrl}/api/health`, { method: 'GET' });
                if (!res.ok) throw new Error(`HTTP ${res.status}`);
                const data = await res.json();
                log('success', `Backend online (${data.status}) · Upstream: ${data.upstream || 'ollama'}`);
                const sel = document.getElementById('backend-model');
                if (sel && Array.isArray(data.models) && data.models.length > 0) {
                    sel.innerHTML = data.models.map(m => `<option value="${escHtml(m)}">${escHtml(m)}</option>`).join('');
                }
                return true;
            } catch (e) {
                log('warn', `Backend unreachable: ${e.message}. Falling back to frontend WebGPU/WASM.`);
                return false;
            }
        }

        async function streamFromBackend(endpoint, payload, onChunk) {
            const res = await fetch(`${app.backendUrl}${endpoint}`, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(payload)
            });
            if (!res.ok) throw new Error(`Backend ${endpoint} failed (${res.status})`);
            const reader = res.body.getReader();
            const decoder = new TextDecoder();
            let text = '';
            while (true) {
                if (app.stopRequested) {
                    try { await reader.cancel(); } catch (_) {}
                    break;
                }
                const { done, value } = await reader.read();
                if (done) break;
                const chunk = decoder.decode(value, { stream: true });
                text += chunk;
                onChunk(text, chunk);
            }
            return text;
        }

        async function runCoterminalStream(prompt, bubble, wrap, forceRegenerate = false) {
            const mode = document.getElementById('engine-mode')?.value || 'coterminal';
            if (mode === 'frontend') {
                return await runQwenStream(prompt, bubble, wrap, forceRegenerate);
            }

            const model = document.getElementById('backend-model')?.value || 'qwen2.5:7b';
            const key = `${mode}::${model}::${makeCacheKey(prompt)}`;
            if (!forceRegenerate) {
                const cached = await aiWebDB.get('prompts', key);
                if (cached?.response) {
                    wrap.dataset.text = cached.response;
                    wrap.dataset.prompt = prompt;
                    renderMarkdownInto(bubble, cached.response);
                    scrollChatToBottom();
                    log('success', `Re-served ${mode} query from IndexedDB`);
                    return cached.response;
                }
            }

            app.isGenerating = true;
            app.stopRequested = false;
            els.generateBtn.disabled = true;
            els.stopBtn.disabled = false;

            const start = Date.now();
            const maxTokens = parseInt(els.maxTokens.value, 10);
            const temperature = parseFloat(els.temperature.value);
            const topP = parseFloat(els.topP.value);

            let draftText = '';
            let draftTokens = 0;
            let fullOutput = '';

            try {
                // Backend-only mode: send straight to Ollama /api/chat
                if (mode === 'backend' || !app.engine) {
                    setStatus('loading', mode === 'backend'
                        ? `Streaming from Ollama (${model})...`
                        : `WebGPU unavailable — offloading to Ollama (${model})...`);

                    fullOutput = await streamFromBackend('/api/chat', {
                        model,
                        prompt,
                        system: app.systemPrompt,
                        temperature,
                        max_tokens: maxTokens,
                        top_p: topP
                    }, (soFar) => {
                        renderMarkdownInto(bubble, soFar);
                        scrollChatToBottom();
                    });
                } else {
                    // TRUE COTERMINAL:
                    // Phase 1: User's device (WebGPU/WASM) rapidly drafts the opening seed tokens
                    const seedBudget = Math.min(40, Math.max(16, Math.floor(maxTokens * 0.15)));
                    setStatus('loading', `Coterminal Phase 1: Local device drafting ${seedBudget} seed tokens...`);
                    const phase1Start = Date.now();

                    const draftChunks = await app.engine.chat.completions.create({
                        messages: [
                            { role: 'system', content: app.systemPrompt },
                            { role: 'user', content: prompt }
                        ],
                        temperature: Math.min(0.4, temperature),
                        max_tokens: seedBudget,
                        top_p: topP,
                        stream: true
                    });

                    for await (const c of draftChunks) {
                        if (app.stopRequested) break;
                        const d = c.choices?.[0]?.delta?.content || '';
                        if (d) {
                            draftText += d;
                            draftTokens++;
                            renderMarkdownInto(bubble, draftText);
                            scrollChatToBottom();
                        }
                    }

                    const phase1Ms = Date.now() - phase1Start;
                    log('info', `Coterminal Phase 1 done: ${draftTokens} draft tokens in ${phase1Ms}ms. Handing off to Ollama (${model})...`);

                    if (!app.stopRequested) {
                        // Phase 2: Hand prompt + frontend draft to Ollama to continue & complete seamlessly
                        setStatus('loading', `Coterminal Phase 2: Ollama (${model}) accelerating continuation...`);
                        const remainingTokens = Math.max(64, maxTokens - draftTokens);

                        const continued = await streamFromBackend('/api/coterminal', {
                            model,
                            prompt,
                            draft: draftText,
                            system: app.systemPrompt,
                            temperature,
                            max_tokens: remainingTokens,
                            top_p: topP
                        }, (soFar) => {
                            renderMarkdownInto(bubble, draftText + soFar);
                            scrollChatToBottom();
                        });

                        fullOutput = (draftText + continued).trim();
                    } else {
                        fullOutput = draftText.trim();
                    }
                }

                const output = fullOutput.trim() || '(Stopped)';
                wrap.dataset.text = output;
                wrap.dataset.prompt = prompt;
                renderMarkdownInto(bubble, output);
                scrollChatToBottom();

                await aiWebDB.put('prompts', { key, modelId: `${mode}:${model}`, prompt, response: output, timestamp: Date.now() });
                const elapsed = (Date.now() - start) / 1000;
                document.getElementById('progress-time').textContent = `${elapsed.toFixed(2)}s`;
                setStatus('ready', `${mode === 'coterminal' ? 'Coterminal' : 'Backend'} completed in ${elapsed.toFixed(2)}s`);
                return output;
            } catch (err) {
                bubble.textContent = `Error: ${err.message}`;
                setStatus('error', err.message);
                throw err;
            } finally {
                app.isGenerating = false;
                els.generateBtn.disabled = false;
                els.stopBtn.disabled = true;
            }
        }
'''

src = src.replace(
    "if (!('gpu' in navigator)) {\n                setStatus('error', 'WebGPU unavailable — Qwen2.5 0.5B WebLLM requires WebGPU.');\n                return;\n            }",
    "if (!('gpu' in navigator)) {\n                app.wasmFallbackActive = true;\n                document.getElementById('backend-value').textContent = 'Ollama (Backend)';\n                document.getElementById('stat-backend').textContent = 'Ollama (Backend)';\n                setStatus('ready', 'WebGPU unavailable — backend Ollama coterminal active.');\n                els.generateBtn.disabled = false;\n                return;\n            }"
)

src = src.replace(
    "const output = await runQwenStream(prompt, bubble, wrap, false);",
    "const output = await runCoterminalStream(prompt, bubble, wrap, false);"
)
src = src.replace(
    "const updated = await runQwenStream(prompt, bubble, wrap, true);",
    "const updated = await runCoterminalStream(prompt, bubble, wrap, true);"
)

src = src.replace(
    "await autoBootQwen();",
    "await checkBackendHealth();\n            await autoBootQwen();"
)
src = src.replace("async function init()", hook_js + "\n        async function init()")

Path("./docker-build/index.html").write_text(src, encoding="utf-8")
print("Generated ./docker-build/index.html successfully.")
PY

echo "[2/4] Writing FastAPI backend server (server.py) with /api/coterminal..."
cat > "$BUILD_DIR/server.py" <<'EOF'
import os
import json
import httpx
from fastapi import FastAPI, Request
from fastapi.responses import FileResponse, StreamingResponse, JSONResponse
from fastapi.middleware.cors import CORSMiddleware

app = FastAPI(title="AIWeb Coterminal Server")

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)

UPSTREAM_URL = os.getenv("UPSTREAM_LLM_URL", "http://ollama:11434").rstrip("/")
UPSTREAM_API_TYPE = os.getenv("UPSTREAM_API_TYPE", "ollama")

@app.get("/")
async def index():
    return FileResponse("index.html")

@app.get("/api/health")
async def health():
    models = ["qwen2.5:7b", "qwen2.5:3b", "qwen2.5-coder:7b", "deepseek-r1:8b"]
    try:
        async with httpx.AsyncClient(timeout=3.0) as client:
            if UPSTREAM_API_TYPE == "ollama":
                r = await client.get(f"{UPSTREAM_URL}/api/tags")
                if r.status_code == 200:
                    models = [m["name"] for m in r.json().get("models", [])] or models
    except Exception:
        pass
    return JSONResponse({"status": "ok", "upstream": UPSTREAM_URL, "models": models})

@app.post("/api/chat")
async def chat(req: Request):
    body = await req.json()
    model = body.get("model", "qwen2.5:7b")
    prompt = body.get("prompt", "")
    system = body.get("system", "You are a helpful assistant.")
    temperature = float(body.get("temperature", 0.3))
    max_tokens = int(body.get("max_tokens", 512))
    top_p = float(body.get("top_p", 0.9))

    async def stream_gen():
        try:
            async with httpx.AsyncClient(timeout=None) as client:
                if UPSTREAM_API_TYPE == "ollama":
                    payload = {
                        "model": model,
                        "prompt": prompt,
                        "system": system,
                        "stream": True,
                        "keep_alive": "10m",
                        "options": {
                            "temperature": temperature,
                            "top_p": top_p,
                            "num_predict": max_tokens,
                        },
                    }
                    async with client.stream("POST", f"{UPSTREAM_URL}/api/generate", json=payload) as resp:
                        async for line in resp.aiter_lines():
                            if not line:
                                continue
                            data = json.loads(line)
                            if "response" in data:
                                yield data["response"]
                else:
                    payload = {
                        "model": model,
                        "stream": True,
                        "temperature": temperature,
                        "top_p": top_p,
                        "max_tokens": max_tokens,
                        "messages": [
                            {"role": "system", "content": system},
                            {"role": "user", "content": prompt},
                        ],
                    }
                    async with client.stream("POST", f"{UPSTREAM_URL}/v1/chat/completions", json=payload) as resp:
                        async for line in resp.aiter_lines():
                            if not line.startswith("data: "):
                                continue
                            raw = line[6:].strip()
                            if raw == "[DONE]":
                                break
                            data = json.loads(raw)
                            delta = data.get("choices", [{}])[0].get("delta", {}).get("content", "")
                            if delta:
                                yield delta
        except Exception as e:
            yield f"\n[Upstream connection error at {UPSTREAM_URL}: {e}]\n"

    return StreamingResponse(stream_gen(), media_type="text/plain; charset=utf-8")

@app.post("/api/coterminal")
async def coterminal(req: Request):
    """Continues a response seamlessly from the frontend's pre-computed draft tokens."""
    body = await req.json()
    model = body.get("model", "qwen2.5:7b")
    prompt = body.get("prompt", "")
    draft = body.get("draft", "")
    system = body.get("system", "You are a helpful assistant.")
    temperature = float(body.get("temperature", 0.3))
    max_tokens = int(body.get("max_tokens", 512))
    top_p = float(body.get("top_p", 0.9))

    async def stream_gen():
        try:
            async with httpx.AsyncClient(timeout=None) as client:
                if UPSTREAM_API_TYPE == "ollama":
                    # Prime Ollama with the exact prompt + assistant draft so it continues cleanly
                    messages = [
                        {"role": "system", "content": system},
                        {"role": "user", "content": prompt},
                        {"role": "assistant", "content": draft},
                    ]
                    payload = {
                        "model": model,
                        "messages": messages,
                        "stream": True,
                        "keep_alive": "10m",
                        "options": {
                            "temperature": temperature,
                            "top_p": top_p,
                            "num_predict": max_tokens,
                        },
                    }
                    async with client.stream("POST", f"{UPSTREAM_URL}/api/chat", json=payload) as resp:
                        async for line in resp.aiter_lines():
                            if not line:
                                continue
                            data = json.loads(line)
                            chunk = data.get("message", {}).get("content", "")
                            if chunk:
                                yield chunk
                else:
                    payload = {
                        "model": model,
                        "stream": True,
                        "temperature": temperature,
                        "top_p": top_p,
                        "max_tokens": max_tokens,
                        "messages": [
                            {"role": "system", "content": system},
                            {"role": "user", "content": prompt},
                            {"role": "assistant", "content": draft},
                        ],
                    }
                    async with client.stream("POST", f"{UPSTREAM_URL}/v1/chat/completions", json=payload) as resp:
                        async for line in resp.aiter_lines():
                            if not line.startswith("data: "):
                                continue
                            raw = line[6:].strip()
                            if raw == "[DONE]":
                                break
                            data = json.loads(raw)
                            delta = data.get("choices", [{}])[0].get("delta", {}).get("content", "")
                            if delta:
                                yield delta
        except Exception as e:
            yield f"\n[Coterminal backend error at {UPSTREAM_URL}: {e}]\n"

    return StreamingResponse(stream_gen(), media_type="text/plain; charset=utf-8")
EOF

echo "[3/4] Writing requirements.txt..."
cat > "$BUILD_DIR/requirements.txt" <<'EOF'
fastapi==0.115.6
uvicorn[standard]==0.34.0
httpx==0.28.1
EOF

echo "[4/4] Writing Dockerfile (port 3013)..."
cat > "$BUILD_DIR/Dockerfile" <<'EOF'
FROM python:3.12-slim

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY server.py index.html ./

EXPOSE 3013
ENV PORT=3013
ENV UPSTREAM_LLM_URL=http://ollama:11434
ENV UPSTREAM_API_TYPE=ollama

CMD ["uvicorn", "server:app", "--host", "0.0.0.0", "--port", "3013"]
EOF

echo "Done! Docker build context ready in $BUILD_DIR (exposed on port 3013)."