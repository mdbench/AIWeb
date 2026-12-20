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

## Due-Outs

- Add Export/Import for IndexedDB Chat and Prompt Caches
- Add Optional Model Selector for Larger WebGPU Tiers

## Want to contribute?

Send me a pull request.