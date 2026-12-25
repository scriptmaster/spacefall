# Spacefall (v0.3.0)

A minimalist, chromeless single-bar native Windows Skydive-like voice & desktop agent written **100% in Nim** using native Windows APIs (`user32`, `gdi32`, `gdiplus`, `dwmapi`, `winmm`, `winhttp`, `ole32`, `shell32`, `advapi32`, `ws2_32`) — zero Python, zero Node/Electron, zero external runtime DLLs.

Showcase & live demo: **[spacefall.emeraldai.cloud](https://spacefall.emeraldai.cloud/)**

## What's New in v0.3.0

- **Skydive-Style Desktop Annotations**: Per-pixel alpha transparent click-through overlay (`UpdateLayeredWindow` + GDI+) letting Gemini Live draw glowing target boxes (`annotate_box`), directional arrows (`annotate_arrow`), focus circles (`annotate_circle`), and floating text callout pills (`annotate_text`) directly on the watched desktop, plus automatic teal click rings and **Clear Desktop Annotations** in the right-click menu.
- **Silent-While-Talking Action Execution**: Detects active user speech (mic RMS & live transcript) and immediately suppresses/flushes verbal Gemini playback while you are still talking — never talking over you — while continuing to execute desktop tools and draw annotations in real time.
- **Zero-Freeze Mic Startup & Background Warm-Up**: Pre-warms the `gcloud` OAuth token, WinHTTP session, and speaker output in the background on startup; both connecting and disconnecting run fully off the UI thread with an animated amber loading spinner around the mic button (<5 ms UI latency).
- **Custom GDI+ Tabbed `( Activity ) ( Settings )` Drawer**: Expanded dark-glass drawer with full rounded rectangles, pill toggles, circle action buttons, and integrated Settings tab.

## Minimal Single-Bar Interface

Placed automatically at top-center of your **second monitor** (`560×54` px), featuring only three elements:

- **Left — Spacefall Icon**: Custom glowing orbital emblem (also synthesized as the native Windows `HICON`).
  - **Drag** to reposition anywhere on screen.
  - **Click** to Connect / Disconnect Gemini Live.
  - **Double-click** to toggle the optional activity drawer underneath the bar.
- **Middle — Borderless Textbox**: Seamless dark input with live status placeholder (`Ask Spacefall [LEN67DD (L24-4C)]...`). Press **`Enter`** to send (auto-connects if idle); press **`Esc`** for emergency stop.
- **Right — Mic Icon**: Click to connect with live voice or toggle microphone mute (pulses cyan when live, red slash when muted).
- **Right-click anywhere on the bar**:
  - Connect / Disconnect, Mute / Unmute Mic
  - Screen Vision, **Broadcast FPS** (`0.2`, `1`, `4`, `30`, `60` fps), Desktop Control, Idle Screen Commentary, **Early Action (2-3 Words / 1s)** incremental voice execution, **Clear Desktop Annotations**
  - **Microphone** submenu showing active microphone and all WinMM inputs (hot-swappable mid-session)
  - Direct **Watch Monitor** picker showing full hardware PnP ID + EDID friendly names (with 3-second red marching-ants monitor highlight)
  - **Billing** submenu showing tokens + currencies (refreshed per minute & on menu open), **Currencies** submenu (0–2 max, recent currencies above **Other currencies**), **Change Billing Account / Setup...**, optional condensed stacked **Show Usage Beside Mic** display, and Reset Usage
  - Activity Drawer, Always on Top, Emergency Stop, Exit

## Per-User Persistence (`%APPDATA%\Spacefall\spacefall.ini`)

All preferences are saved per Windows user in `%APPDATA%\Spacefall\spacefall.ini` (varying automatically per Windows account):
- Last **HUD** and **Settings dialog** window positions (validated against current monitors)
- Selected **watched monitor** (by hardware ID), **microphone** (by device name) + mute state, **FPS**, **currencies**, **early action**, and **billing/account** configuration.

## First-Run Onboarding & Settings Dialog

Automatically launches on startup only when no billing account or API key is configured (or anytime via **Right-Click → Billing → Change Billing Account / Setup...**):

- Sign in with Google (browser callback via `gcloud auth login --launch-browser --update-adc`) or paste a Gemini API key
- Pick Organization, Billing Account, Project ID, Region, and Live Model
- Edit and run the setup command (`gcloud config set project`, `gcloud billing projects link`, `gcloud services enable aiplatform.googleapis.com`) directly in the dialog

## Hotkeys

- `Ctrl+Alt+M` (global): Cycle watched monitor (updates title/cue and flashes a 3-second red marching-ants border around the selected monitor).
- `Ctrl+Shift+X` (global) or `Esc` while acting: Emergency stop (flushes voice playback & pauses desktop control).
- `Ctrl+Alt+Space` (global): Toggle microphone mute / start live session.

## Build from Source (Pure Nim)

```powershell
# Build Spacefall app
nim c -d:release --app:gui -o:spacefall.exe src/spacefall.nim

# Build single-file native Windows installer (embeds spacefall.exe)
nim c -d:release --app:gui -o:dist/spacefall-setup.exe installer/spacefall_setup.nim
```

Copy `spacefall.example.ini` to `spacefall.ini` (or configure through the first-run Setup dialog).
