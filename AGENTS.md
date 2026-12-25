# Spacefall Agent Guidelines

## 1. Strict Nim-Only Rule (Zero Exceptions)
- **You are a Nim-only programmer.**
- Every application source file, installer, regression test, screenshot/capture utility, diagnostic probe, build helper, and release/deployment script MUST be written **100% in Nim** (using native Win32 APIs via `src/winapi.nim` and Nim stdlib).
- **NEVER** write PowerShell (`.ps1`), Python (`.py`), C# (`Add-Type`), Node/JS scripts, batch (`.bat`), or VBScript for scripts, tests, diagnostics, or automation — write a `.nim` program and run it with `nim c -r` (with `--nimcache:".nimcache_..."` inside the workspace).
- The only non-Nim files permitted are static showcase web assets in `web/` (`index.html`, `favicon.svg`, screenshots, video) and standard docs/config (`README.md`, `AGENTS.md`, `spacefall.yaml`, `nim.cfg`, `spacefall.nimble`, `spacefall.example.ini`).

## 2. Project Architecture (Pure Nim + Native Win32)
- `spacefall.yaml` — Single source of truth for product name, version, hero tagline, YouTube hero backdrop, and 1-click social share links.
- `src/brand.nim` — Compile-time (`staticRead("../spacefall.yaml")`) and runtime YAML metadata loader shared by the app, custom GDI+ installer, and website sync tool.
- `src/spacefall.nim` — Entrypoint.
- `src/winapi.nim` — Native Win32/GDI+/WinMM/WinHTTP/DWM/DisplayConfig bindings with compile-time x64 `sizeof` assertions.
- `src/config.nim` — Per-Windows-user INI persistence (`%APPDATA%\Spacefall\spacefall.ini`, overridable via `SPACEFALL_INI`), defaulting to Local VLM (`$0`) when Gemini Live is unconfigured.
- `src/local_vlm.nim` — Native WinHTTP OpenAI-compatible Local VLM client (`llama-server` / Ollama / LM Studio) with GBNF-enforced `json_object` tool calling at `$0.00` billing.
- `src/gcloud_auth.nim` — `gcloud` OAuth token, org, billing, and project discovery (`poDaemon`, zero console flash).
- `src/screen_capture.nim` — Hardware PnP/EDID monitor enumeration (`LEN*`, `AUOED*`) and in-memory GDI+ JPEG capture.
- `src/audio.nim` — WinMM 16 kHz mic capture (hot-swappable) + 24 kHz speaker playback with pitch-preserving WSOLA dynamic speed-ramp interruption tail (`1.35x -> 2.0x`, <= 6 words / next comma).
- `src/annotations.nim` — Click-through per-pixel alpha Skydive desktop annotation overlay (`UpdateLayeredWindow` + GDI+) plus Spacefall's glowing virtual on-screen arrow cursor (`akCursor`).
- `src/automation.nim` — Per-Monitor V2 DPI-aware desktop automation with non-intrusive `PostMessageW` click/drag on Monitor 2 and fluid physical cursor save/restore.
- `src/gemini_live.nim` — Native WinHTTP Vertex AI / Gemini Live WebSocket client + automatic Local VLM fallback, background `warmup()`, `thinkingConfig.includeThoughts = false`, silent-while-talking action value scoring (`ActionValueThreshold = 0.65`), and dynamic interruption tail.
- `src/ui.nim` — Minimal `560x54` chromeless single-bar HUD (always **collapsed by default** on startup), clockwise red marching-ants monitor switch overlay, and custom GDI+ rounded `( Activity ) ( Settings )` drawer with `Vertex` / `API Key` / `Local VLM ($0)` modes.
- `installer/spacefall_setup.nim` — Single-file custom GDI+ chromeless Windows installer embedding `spacefall.exe` and `README.md`, pulling tagline/version directly from `spacefall.yaml`.
- `tests/test_click_regression.nim` — Pure-Nim offline & live Monitor 2 (`AUOED8F`) Win32, Chrome multi-tab, ROI verification, action queue, focus-guard, region-reset, drift-detection, and collapsed-startup regression suite.
- `tests/test_live_e2e_workflows.nim` — Pure-Nim end-to-end workflow test (rotating topics → Slides → Figma → Config Reset → Anonymous Incognito Lichess `5+3` on `AUOED8F`, defaulting to `$0` Local VLM).
- `tools/sync_brand.nim` — Pure-Nim `spacefall.yaml` → `web/index.html` branding, YouTube backdrop, and 1-click LinkedIn/Reddit share link sync tool.
- `tools/capture_web_assets.nim` — Pure-Nim clean studio screenshot & `demo.mp4` generator (zero taskbar, zero personal desktop info).
- `tools/release.nim` — Pure-Nim GitHub release publisher (`winhttp.dll` + `git credential fill`).

## 3. Build, Test & Release Commands (Pure Nim)
```powershell
# Build Spacefall app (release GUI)
nim c -d:release --app:gui -o:spacefall.exe src/spacefall.nim

# Build single-file native Windows installer
nim c -d:release --app:gui -o:dist/spacefall-setup.exe installer/spacefall_setup.nim

# Run offline regression tests (zero desktop interaction)
nim c -r -d:release --nimcache:".nimcache_tests" -p:src tests/test_click_regression.nim

# Run live Monitor 2 click & Chrome tab regression tests (strictly non-primary, non-LEN monitor)
nim c -r -d:release --nimcache:".nimcache_tests" -p:src tests/test_click_regression.nim --live-mon2

# Run live Gemini Live E2E Slides + Figma workflow test (rotating topic every run, strictly AU* monitor)
nim c -r -d:release --nimcache:".nimcache_e2e" -p:src tests/test_live_e2e_workflows.nim

# Publish GitHub release asset in pure Nim
nim c -r -d:release --nimcache:".nimcache_rel" -p:src tools/release.nim v0.3.0
```

## 4. Safety, Privacy & UI Invariants
- **Never touch the primary `LEN*` monitor during automated tests**: always assert `not mon.isPrimary` and `not mon.hardwareId.startsWith("LEN")`, and keep live tests strictly on the secondary monitor (`AUOED8F`).
- **Never expose personal credentials, billing IDs, emails, or tokens**: use sanitized placeholder values in screenshots and never print OAuth/GitHub tokens to logs.
- **Keep the HUD collapsed by default** (`560x54` single bar) on startup — ALWAYS hidden by default even when `drawer_open=true` or no billing account is saved.
- **Formal ROI verification & focus guard**: never blindly chain typing/keystrokes into another monitor or terminal; verify before/after ROI screenshots (or full watched screen fallback) after each step and auto-clear the action queue on unexpected focus change.
- **Never speak internal thoughts**: keep `thinkingConfig.includeThoughts = false`, skip `part["thought"] == true`, and suppress audio on silent early-action turns.
