## 100% Pure-Nim Clean Studio Screenshot & Demo Video Generator for Spacefall Website.
## Renders a cosmic-slate studio canvas strictly on the secondary AU* monitor (SW_SHOWNOACTIVATE,
## NEVER touching primary LEN* monitor or stealing focus), captures all 9 sanitized PNG screenshots
## with ZERO taskbar and ZERO personal desktop details, and rebuilds web/assets/demo.mp4 via ffmpeg.
##
## Usage:
##   nim c -r -d:release --nimcache:".nimcache_tools" -p:src tools/capture_web_assets.nim

import std/[os, osproc, strutils, strtabs, times]
import winapi, screen_capture

const
  StudioClassName = "SpacefallStudioBackdropWnd"
  SW_SHOWNOACTIVATE = 4'i32
  HWND_TOP = cast[HWND](0)

  # PNG Encoder CLSID: {557CF406-1A04-11D3-9A73-0000F81EF32E}
  CLSID_PngEncoder = GUID(
    Data1: 0x557CF406'u32, Data2: 0x1A04'u16, Data3: 0x11D3'u16,
    Data4: [0x9A'u8, 0x73, 0x00, 0x00, 0xF8, 0x1E, 0xF3, 0x2E]
  )

proc GdipSaveImageToFile(image: GpImage, filename: PCWSTR, clsidEncoder: ptr GUID,
                         encoderParams: pointer): int32 {.stdcall, dynlib: "gdiplus.dll", importc.}
proc PeekMessageW(lpMsg: ptr MSG, hWnd: HWND, wMsgFilterMin, wMsgFilterMax, wRemoveMsg: UINT): BOOL {.stdcall, dynlib: "user32.dll", importc.}
const PM_REMOVE = 1'u32

proc paintStudioBackdrop(hdc: HDC, w, h: int32) =
  let memDC = CreateCompatibleDC(hdc)
  let bmp = CreateCompatibleBitmap(hdc, w, h)
  let oldBmp = SelectObject(memDC, bmp)
  defer:
    discard SelectObject(memDC, oldBmp)
    discard DeleteObject(bmp)
    discard DeleteDC(memDC)

  var g: GpGraphics = nil
  if GdipCreateFromHDC(memDC, addr g) != 0 or g == nil:
    return
  defer: discard GdipDeleteGraphics(g)
  discard GdipSetSmoothingMode(g, SmoothingModeAntiAlias)

  # Deep Spacefall cosmic midnight base
  discard GdipGraphicsClear(g, ARGB(255, 8, 11, 18))

  # Smooth multi-step radial glows (silky gradient with zero harsh circle seams)
  proc softGlow(cx, cy, maxR: cfloat, rCol, gCol, bCol: uint8, steps: int = 18) =
    for i in countdown(steps, 1):
      let frac = cfloat(i) / cfloat(steps)
      let rad = maxR * frac
      let alpha = uint8(max(1, int(3.0 * (1.0 - frac * 0.65))))
      var br: GpSolidFill = nil
      if GdipCreateSolidFill(ARGB(alpha, rCol, gCol, bCol), addr br) == 0 and br != nil:
        discard GdipFillEllipse(g, br, cx - rad, cy - rad, rad * 2.0, rad * 2.0)
        discard GdipDeleteBrush(br)

  softGlow(cfloat(w) * 0.18, cfloat(h) * 0.14, 520.0, 45'u8, 212'u8, 191'u8)
  softGlow(cfloat(w) * 0.84, cfloat(h) * 0.22, 540.0, 139'u8, 92'u8, 246'u8)
  softGlow(cfloat(w) * 0.50, cfloat(h) * 0.85, 580.0, 56'u8, 189'u8, 248'u8)

  # Subtle 48px architectural grid
  var pen: GpPen = nil
  if GdipCreatePen1(ARGB(18, 148, 163, 184), 1.0, UnitPixel, addr pen) == 0 and pen != nil:
    var x = 0'i32
    while x < w:
      discard GdipDrawLine(g, pen, cfloat(x), 0.0, cfloat(x), cfloat(h))
      x += 48
    var y = 0'i32
    while y < h:
      discard GdipDrawLine(g, pen, 0.0, cfloat(y), cfloat(w), cfloat(y))
      y += 48
    discard GdipDeletePen(pen)

  discard BitBlt(hdc, 0, 0, w, h, memDC, 0, 0, SRCCOPY)

proc studioWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_ERASEBKGND:
    return 1
  of WM_PAINT:
    var ps: PAINTSTRUCT
    let hdc = BeginPaint(hwnd, addr ps)
    var rc: RECT
    discard GetClientRect(hwnd, addr rc)
    paintStudioBackdrop(hdc, rc.width, rc.height)
    discard EndPaint(hwnd, addr ps)
    return 0
  else:
    return DefWindowProcW(hwnd, msg, wParam, lParam)

proc pumpMsgs(ms: int) =
  let deadline = epochTime() + float64(ms) / 1000.0
  var msg: MSG
  while epochTime() < deadline:
    while PeekMessageW(addr msg, nil, 0, 0, PM_REMOVE) != 0:
      discard TranslateMessage(addr msg)
      discard DispatchMessageW(addr msg)
    Sleep(10)

proc saveRectPng(rc: RECT, outPath: string): bool =
  let w = rc.width
  let h = rc.height
  if w <= 0 or h <= 0: return false
  let screenDC = GetDC(nil)
  if screenDC == nil: return false
  defer: discard ReleaseDC(nil, screenDC)
  let memDC = CreateCompatibleDC(screenDC)
  let hBmp = CreateCompatibleBitmap(screenDC, w, h)
  let oldBmp = SelectObject(memDC, hBmp)
  defer:
    discard SelectObject(memDC, oldBmp)
    discard DeleteObject(hBmp)
    discard DeleteDC(memDC)

  discard BitBlt(memDC, 0, 0, w, h, screenDC, rc.left, rc.top, SRCCOPY)
  var gpBmp: GpBitmap = nil
  if GdipCreateBitmapFromHBITMAP(hBmp, nil, addr gpBmp) != 0 or gpBmp == nil:
    return false
  defer: discard GdipDisposeImage(gpBmp)

  createDir(parentDir(outPath))
  let pathW = toWide(outPath)
  var enc = CLSID_PngEncoder
  result = GdipSaveImageToFile(gpBmp, addr pathW[0], addr enc, nil) == 0

proc writeDemoIni(path: string, monName: string, hudX, hudY: int32,
                  showBadge: bool, activeCurrs: string) =
  let content =
    "backend=vertex\n" &
    "project=my-gcp-project\n" &
    "location=us-central1\n" &
    "billing_account_id=012345-ABCDEF-678901\n" &
    "billing_account_name=Primary Billing\n" &
    "organization_id=\n" &
    "watch_monitor=secondary\n" &
    "watch_monitor_name=" & monName & "\n" &
    "hud_x=" & $hudX & "\n" &
    "hud_y=" & $hudY & "\n" &
    "fps=1\n" &
    "show_usage_beside_mic=" & (if showBadge: "true" else: "false") & "\n" &
    "active_currencies=" & activeCurrs & "\n" &
    "recent_currencies=INR,USD,EUR,GBP,JPY\n" &
    "vision_enabled=true\n" &
    "control_enabled=true\n" &
    "early_action_enabled=true\n" &
    "debug_mode=false\n" &
    "drawer_open=false\n" &
    "always_on_top=true\n"
  writeFile(path, content)

proc buildEnv(extra: openArray[(string, string)]): StringTableRef =
  result = newStringTable(modeCaseInsensitive)
  for k, v in envPairs():
    result[k] = v
  for (k, v) in extra:
    result[k] = v

proc captureSpacefallShot(mon2: MonitorInfo, iniPath, outPath: string,
                          hudX, hudY: int32, cropRect: RECT,
                          showBadge: bool, activeCurrs: string,
                          demoTab = "", demoAnnots = false, demoMarching = false,
                          waitMs = 1300) =
  writeDemoIni(iniPath, mon2.name, hudX, hudY, showBadge, activeCurrs)
  var extras = @[
    ("SPACEFALL_INI", iniPath),
    ("SPACEFALL_DEMO_SANITIZE", "1"),
    ("SPACEFALL_DEMO_NOACTIVATE", "1")
  ]
  if demoTab.len > 0: extras.add(("SPACEFALL_DEMO_TAB", demoTab))
  if demoAnnots: extras.add(("SPACEFALL_DEMO_ANNOTATIONS", "1"))
  if demoMarching: extras.add(("SPACEFALL_DEMO_MARCHING", "1"))

  let env = buildEnv(extras)
  let p = startProcess(getCurrentDir() / "spacefall.exe", workingDir = getCurrentDir(), env = env)
  defer:
    try:
      p.terminate()
      discard p.waitForExit(1500)
    except CatchableError:
      discard
    p.close()

  pumpMsgs(waitMs)
  doAssert saveRectPng(cropRect, outPath), "Failed to save PNG: " & outPath
  echo "  Captured ", extractFilename(outPath), " (", cropRect.width, "x", cropRect.height, ")"

proc main() =
  discard SetProcessDPIAware()
  var gpTok: uint64 = 0
  var gpIn = GdiplusStartupInput(GdiplusVersion: 1)
  discard GdiplusStartup(addr gpTok, addr gpIn, nil)
  defer:
    if gpTok != 0: GdiplusShutdown(gpTok)

  let mons = enumerateMonitors()
  let mon2 = getSecondaryMonitor(mons)
  echo "Studio capture monitor: ", mon2.displayName, " [", mon2.name, "] bounds=(",
       mon2.bounds.left, ",", mon2.bounds.top, " -> ", mon2.bounds.right, ",", mon2.bounds.bottom, ")"
  doAssert not mon2.isPrimary, "SAFETY ABORT: No non-primary monitor!"
  doAssert not mon2.hardwareId.toUpperAscii().startsWith("LEN"),
    "SAFETY ABORT: Refusing to capture on LEN primary monitor!"

  # Create full-monitor studio backdrop strictly on AUOED8F (covers secondary taskbar, NOACTIVATE)
  let hInst = GetModuleHandleW(nil)
  let clsW = toWide(StudioClassName)
  var wc: WNDCLASSEXW
  zeroMem(addr wc, sizeof(wc))
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.style = CS_HREDRAW or CS_VREDRAW
  wc.lpfnWndProc = studioWndProc
  wc.hInstance = hInst
  wc.hCursor = LoadCursorW(nil, IDC_ARROW)
  wc.lpszClassName = addr clsW[0]
  discard RegisterClassExW(addr wc)

  let titleW = toWide("Spacefall Studio Canvas")
  let hBg = CreateWindowExW(
    WS_EX_TOOLWINDOW or WS_EX_NOACTIVATE,
    addr clsW[0], addr titleW[0],
    WS_POPUP,
    mon2.bounds.left, mon2.bounds.top, mon2.bounds.width, mon2.bounds.height,
    nil, nil, hInst, nil
  )
  doAssert hBg != nil, "Failed to create studio backdrop window!"
  defer: discard DestroyWindow(hBg)

  discard SetWindowPos(hBg, HWND_TOP, mon2.bounds.left, mon2.bounds.top,
                       mon2.bounds.width, mon2.bounds.height,
                       SWP_NOACTIVATE or SWP_SHOWWINDOW)
  discard ShowWindow(hBg, SW_SHOWNOACTIVATE)
  discard UpdateWindow(hBg)
  pumpMsgs(350)

  let assetsDir = getCurrentDir() / "web" / "assets"
  let iniPath = getTempDir() / "spacefall_studio_demo.ini"
  defer:
    if fileExists(iniPath): removeFile(iniPath)

  let cx = mon2.bounds.left + (mon2.bounds.width - 560) div 2
  let barY = mon2.bounds.top + 86
  let barCrop = RECT(left: cx - 100, top: barY - 62, right: cx + 660, bottom: barY + 116)
  let drawerY = mon2.bounds.top + 80
  let drawerCrop = RECT(left: cx - 80, top: drawerY - 46, right: cx + 640, bottom: drawerY + 494)

  # 1. Minimal HUD (collapsed, no badge)
  captureSpacefallShot(mon2, iniPath, assetsDir / "shot-01-hud-minimal.png",
    cx, barY, barCrop, showBadge = false, activeCurrs = "INR,USD")

  # 2. 2-Currency subtle badge
  captureSpacefallShot(mon2, iniPath, assetsDir / "shot-02-badge-2cur.png",
    cx, barY, barCrop, showBadge = true, activeCurrs = "INR,USD")

  # 3. 1-Currency subtle badge
  captureSpacefallShot(mon2, iniPath, assetsDir / "shot-03-badge-1cur.png",
    cx, barY, barCrop, showBadge = true, activeCurrs = "INR")

  # 4. 0-Currency tokens-only badge
  captureSpacefallShot(mon2, iniPath, assetsDir / "shot-08-badge-0cur.png",
    cx, barY, barCrop, showBadge = true, activeCurrs = "")

  # 5. Red marching-ants monitor switch (strictly top 520px over studio backdrop — ZERO taskbar!)
  let antsY = mon2.bounds.top + 120
  let antsCrop = RECT(left: mon2.bounds.left, top: mon2.bounds.top,
                      right: mon2.bounds.right, bottom: mon2.bounds.top + 520)
  captureSpacefallShot(mon2, iniPath, assetsDir / "shot-04-marching-ants.png",
    cx, antsY, antsCrop, showBadge = false, activeCurrs = "INR,USD",
    demoMarching = true, waitMs = 1100)

  # 6. Activity tab drawer open
  captureSpacefallShot(mon2, iniPath, assetsDir / "shot-05-drawer-open.png",
    cx, drawerY, drawerCrop, showBadge = true, activeCurrs = "INR,USD",
    demoTab = "activity", waitMs = 1300)

  # 7. Settings tab drawer open (copy to both shot-06-settings-tab.png and shot-06-settings-dialog.png)
  captureSpacefallShot(mon2, iniPath, assetsDir / "shot-06-settings-tab.png",
    cx, drawerY, drawerCrop, showBadge = true, activeCurrs = "INR,USD",
    demoTab = "settings", waitMs = 1400)
  copyFile(assetsDir / "shot-06-settings-tab.png", assetsDir / "shot-06-settings-dialog.png")

  # 8. Live Skydive desktop annotations (strictly 1920x960 studio canvas — ZERO taskbar!)
  let annotCrop = RECT(left: mon2.bounds.left, top: mon2.bounds.top,
                       right: mon2.bounds.right, bottom: mon2.bounds.top + 960)
  captureSpacefallShot(mon2, iniPath, assetsDir / "shot-09-annotations.png",
    cx, mon2.bounds.top + 28, annotCrop, showBadge = true, activeCurrs = "INR,USD",
    demoAnnots = true, waitMs = 1400)

  # 9. Brand-new Custom GDI+ Chromeless Installer (sanitized C:\Users\alex\... path!)
  let instX = mon2.bounds.left + (mon2.bounds.width - 540) div 2
  let instY = mon2.bounds.top + (mon2.bounds.height - 344) div 2
  let instCrop = RECT(left: instX - 72, top: instY - 56, right: instX + 540 + 72, bottom: instY + 344 + 56)
  let instExe = getCurrentDir() / "dist" / "spacefall-setup.exe"
  let pInst = startProcess(instExe, args = @[
    "--preview-dir=C:\\Users\\alex\\AppData\\Local\\Programs\\Spacefall",
    "--pos=" & $instX & "," & $instY,
    "--no-activate"
  ])
  pumpMsgs(1200)
  doAssert saveRectPng(instCrop, assetsDir / "shot-07-installer.png"), "Failed to save shot-07-installer.png"
  echo "  Captured shot-07-installer.png (", instCrop.width, "x", instCrop.height, ")"
  try:
    pInst.terminate()
    discard pInst.waitForExit(1500)
  except CatchableError:
    discard
  pInst.close()

  # 10. Rebuild clean studio demo.mp4 matching exact chapter timestamps (ZERO taskbar/personal desktop!)
  let ffList = getTempDir() / "spacefall_demo_concat.txt"
  let shots = [
    ("shot-01-hud-minimal.png", "2.3"),
    ("shot-04-marching-ants.png", "2.7"),
    ("shot-09-annotations.png", "2.8"),
    ("shot-02-badge-2cur.png", "2.0"),
    ("shot-03-badge-1cur.png", "1.8"),
    ("shot-08-badge-0cur.png", "1.8"),
    ("shot-05-drawer-open.png", "2.3"),
    ("shot-06-settings-tab.png", "2.6"),
    ("shot-07-installer.png", "2.7")
  ]
  var listTxt = ""
  for (fn, dur) in shots:
    let p = (assetsDir / fn).replace("\\", "/")
    listTxt.add("file '" & p & "'\nduration " & dur & "\n")
  listTxt.add("file '" & (assetsDir / shots[^1][0]).replace("\\", "/") & "'\n")
  writeFile(ffList, listTxt)
  defer:
    if fileExists(ffList): removeFile(ffList)

  let demoOut = assetsDir / "demo.mp4"
  let ffCmd = "ffmpeg -y -f concat -safe 0 -i \"" & ffList &
    "\" -vf \"scale=1280:720:force_original_aspect_ratio=decrease,pad=1280:720:(ow-iw)/2:(oh-ih)/2:color=#080b12,fps=30,format=yuv420p\" " &
    "-c:v libx264 -preset fast -crf 20 -movflags +faststart \"" & demoOut & "\""
  let ffRes = execCmdEx(ffCmd)
  if ffRes.exitCode == 0:
    echo "  Rebuilt clean studio demo.mp4 (", getFileSize(demoOut), " bytes)"
  else:
    echo "  [WARN] ffmpeg exit=", ffRes.exitCode, " -> ", ffRes.output[0 ..< min(300, ffRes.output.len)]

  echo "CAPTURE_WEB_ASSETS_DONE"

when isMainModule:
  main()
