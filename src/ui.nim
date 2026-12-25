## Minimal single-bar chromeless Spacefall HUD (Icon + Textbox + Mic) with custom GDI+
## rounded tabbed drawer: ( Activity ) ( Settings ) — 100% pure Nim + Native Win32 API.
import std/[locks, math, strutils, atomics, times, os]
import winapi, config, brand, gcloud_auth, screen_capture, audio, automation, gemini_live, annotations

const
  WindowClassName = "SpacefallChromelessHUD"
  OverlayClassName = "SpacefallMonitorBorderOverlay"
  BarWidth* = 560'i32
  BarHeight* = 54'i32
  DrawerHeight* = 392'i32
  TimerAnimId = 1'u64
  TimerOverlayId = 2'u64
  TimerBillingId = 3'u64
  OverlayDurationMs = 3000'i64
  HotkeyStopId = 101'i32
  HotkeyMicId = 102'i32
  HotkeyMonId = 103'i32
  EditInputId = 201'i32
  EditSettingsId = 202'i32
  WM_APP_UPDATE* = WM_USER + 10
  WM_APP_ONBOARD* = WM_USER + 11
  WM_APP_SETTINGS_LOADED* = WM_USER + 12
  WM_APP_DEMO_ANNOTATE* = WM_USER + 13

  # Context menu command IDs
  MenuConnect = 1001'u64
  MenuMic = 1002'u64
  MenuVision = 1003'u64
  MenuControl = 1004'u64
  MenuIdleSpeak = 1005'u64
  MenuEarlyAction = 1014'u64
  MenuClearAnnots = 1015'u64
  MenuDebugMode = 1016'u64
  MenuWatchMonBase = 2000'u64
  MenuMicDefault = 2999'u64
  MenuMicBase = 3000'u64
  MenuFpsBase = 3500'u64
  MenuCurrBase = 3600'u64
  MenuToggleUsageBadge = 1011'u64
  MenuResetUsage = 1012'u64
  MenuChangeBilling = 1013'u64
  MenuDrawer = 1007'u64
  MenuPin = 1008'u64
  MenuStop = 1009'u64
  MenuExit = 1010'u64

  # Inline picker popup menu bases inside Settings tab
  PickOrgBase = 5000'u64
  PickBillBase = 5200'u64
  PickProjBase = 5400'u64
  PickRegionBase = 5800'u64

  FpsPresets* = [0.2, 1.0, 4.0, 30.0, 60.0]
  RegionPresets* = ["us-central1", "us-east4", "europe-west4", "asia-southeast1", "global"]

type
  DrawerTab = enum
    dtActivity
    dtSettings

  UiElemId = enum
    elNone
    elIcon
    elUsageBadge
    elMic
    elTabActivity
    elTabSettings
    elCircleConnect
    elCirclePin
    elCircleCollapse
    # Activity tab pills
    elActVision
    elActControl
    elActEarly
    elActFps
    elActMonitor
    elActStop
    # Settings tab custom rounded controls
    elSetSignIn
    elSetRefresh
    elSetModeVertex
    elSetModeApiKey
    elSetModeLocal
    elSetOrg
    elSetBilling
    elSetProject
    elSetRegion
    elSetMic
    elSetRunCmd
    elSetSave

  HitElem = object
    id: UiElemId
    rect: RECT

  LogEntry = object
    kind: LogKind
    text: string
    ts: string

  AppUi* = ref object
    hwnd*: HWND
    hEdit*: HWND
    hSettingsEdit*: HWND
    hEditFont*: HFONT
    hSmallEditFont*: HFONT
    hEditBrush*: HBRUSH
    hSetEditBrush*: HBRUSH
    hAppIcon*: HICON
    hOverlay*: HWND
    overlayPhase*: int32
    overlayEndMs*: int64
    monitorNoticeUntilMs*: int64
    monitorNoticeText*: string
    origEditProc*: WNDPROC
    gpToken*: ULONG_PTR

    cfg*: SpacefallConfig
    auth*: GCloudAuth
    monitors*: seq[MonitorInfo]
    hudMonitor*: MonitorInfo
    watchMonitor*: MonitorInfo
    annotMgr*: AnnotationManager
    client*: GeminiLiveClient

    alwaysOnTop*: bool
    drawerOpen*: bool
    activeTab*: DrawerTab
    showUsageBadge*: bool
    billingSnapshot*: UsageSnapshot
    mics*: seq[MicDevice]

    hovered*: UiElemId
    hitElems*: seq[HitElem]
    iconRect*: RECT
    micRect*: RECT
    animPhase*: float32
    scrollOffset*: int
    connecting*: Atomic[bool]
    disconnecting*: Atomic[bool]

    # Icon drag vs click tracking
    draggingIcon*: bool
    dragStartPt*: POINT

    logLock*: Lock
    logs*: seq[LogEntry]
    lastCue*: string
    lastToolCue*: string
    lastErrCue*: string
    lastUserText*: string
    lastUserTextUntilMs*: int64

    # Settings tab async gcloud discovery & command execution
    settingsLock*: Lock
    orgs*: seq[GCloudOrg]
    billings*: seq[GCloudBillingAccount]
    projects*: seq[GCloudProject]
    settingsStatus*: string
    settingsCmdOut*: string
    settingsPendingCmd*: string
    settingsLoaded*: bool
    settingsBusy*: Atomic[bool]
    settingsWorkerMode*: int32 ## 0=refresh, 1=signin, 2=runcmd
    settingsThread*: Thread[AppUi]
    settingsThreadActive*: bool

    # Draft settings state while editing inside Settings tab
    draftBackend*: string
    draftOrgId*: string
    draftOrgLabel*: string
    draftBillId*: string
    draftBillName*: string
    draftProject*: string
    draftLocation*: string
    draftApiKey*: string
    draftCmd*: string

    authLock*: Lock
    authInitThread*: Thread[AppUi]
    authInitActive*: bool
    connectThread*: Thread[AppUi]
    connectThreadActive*: bool
    disconnectThread*: Thread[AppUi]
    disconnectThreadActive*: bool

var gApp*: AppUi

# ---- GDI+ Drawing Helpers ----

proc addRoundedRect(path: GpPath, x, y, w, h, r: cfloat) =
  let rr = min(r, min(w, h) * 0.5'f32)
  let d = rr * 2.0'f32
  discard GdipAddPathArc(path, x, y, d, d, 180.0, 90.0)
  discard GdipAddPathArc(path, x + w - d, y, d, d, 270.0, 90.0)
  discard GdipAddPathArc(path, x + w - d, y + h - d, d, d, 0.0, 90.0)
  discard GdipAddPathArc(path, x, y + h - d, d, d, 90.0, 90.0)
  discard GdipClosePathFigure(path)

proc fillRoundRect(g: GpGraphics, x, y, w, h, r: cfloat, color: uint32) =
  var path: GpPath = nil
  var brush: GpSolidFill = nil
  if GdipCreatePath(0, addr path) == 0 and path != nil:
    addRoundedRect(path, x, y, w, h, r)
    if GdipCreateSolidFill(color, addr brush) == 0 and brush != nil:
      discard GdipFillPath(g, brush, path)
      discard GdipDeleteBrush(brush)
    discard GdipDeletePath(path)

proc strokeRoundRect(g: GpGraphics, x, y, w, h, r: cfloat, color: uint32, width: cfloat = 1.0'f32) =
  var path: GpPath = nil
  var pen: GpPen = nil
  if GdipCreatePath(0, addr path) == 0 and path != nil:
    addRoundedRect(path, x, y, w, h, r)
    if GdipCreatePen1(color, width, UnitPixel, addr pen) == 0 and pen != nil:
      discard GdipDrawPath(g, pen, path)
      discard GdipDeletePen(pen)
    discard GdipDeletePath(path)

proc fillCircle(g: GpGraphics, cx, cy, r: cfloat, color: uint32) =
  var brush: GpSolidFill = nil
  if GdipCreateSolidFill(color, addr brush) == 0 and brush != nil:
    discard GdipFillEllipse(g, brush, cx - r, cy - r, r * 2.0, r * 2.0)
    discard GdipDeleteBrush(brush)

proc strokeCircle(g: GpGraphics, cx, cy, r: cfloat, color: uint32, width: cfloat = 1.0'f32) =
  var pen: GpPen = nil
  if GdipCreatePen1(color, width, UnitPixel, addr pen) == 0 and pen != nil:
    discard GdipDrawEllipse(g, pen, cx - r, cy - r, r * 2.0, r * 2.0)
    discard GdipDeletePen(pen)

proc drawTextGdip(g: GpGraphics, text: string, x, y, w, h: cfloat,
                  size: cfloat, color: uint32, bold = false,
                  hAlign = StringAlignmentNear, vAlign = StringAlignmentCenter) =
  if text.len == 0:
    return
  let fnW = toWide("Segoe UI")
  var fam: GpFontFamily = nil
  if GdipCreateFontFamilyFromName(addr fnW[0], nil, addr fam) != 0 or fam == nil:
    return
  defer: discard GdipDeleteFontFamily(fam)

  var fnt: GpFont = nil
  let style = if bold: FontStyleBold else: FontStyleRegular
  if GdipCreateFont(fam, size, style, UnitPixel, addr fnt) != 0 or fnt == nil:
    return
  defer: discard GdipDeleteFont(fnt)

  var fmt: GpStringFormat = nil
  if GdipCreateStringFormat(0, 0, addr fmt) != 0 or fmt == nil:
    return
  defer: discard GdipDeleteStringFormat(fmt)

  discard GdipSetStringFormatAlign(fmt, hAlign)
  discard GdipSetStringFormatLineAlign(fmt, vAlign)
  discard GdipSetStringFormatTrimming(fmt, StringTrimmingEllipsisCharacter)

  var brush: GpSolidFill = nil
  if GdipCreateSolidFill(color, addr brush) == 0 and brush != nil:
    let txtW = toWide(text)
    var rc = RectF(X: x, Y: y, Width: w, Height: h)
    discard GdipDrawString(g, addr txtW[0], INT(txtW.len - 1), fnt, addr rc, fmt, brush)
    discard GdipDeleteBrush(brush)

# ---- Spacefall Vector Emblem & Mic Icon & Circle Tool Icons ----

proc drawSpacefallIcon(g: GpGraphics, cx, cy, radius: cfloat, accent: uint32, pulse: cfloat, hovered: bool) =
  let haloR = radius + 3.0'f32 + pulse * 3.5'f32
  let haloAlpha = if hovered: 0x44000000'u32 else: 0x2A000000'u32
  fillCircle(g, cx, cy, haloR, (accent and 0x00FFFFFF'u32) or haloAlpha)
  fillCircle(g, cx, cy, radius, ARGB(255, 18, 23, 36))
  strokeCircle(g, cx, cy, radius - 1.0, accent, 2.0'f32)

  var arcPen: GpPen = nil
  if GdipCreatePen1(ARGB(235, 224, 242, 254), 1.7'f32, UnitPixel, addr arcPen) == 0:
    let ir = radius * 0.56'f32
    discard GdipDrawArc(g, arcPen, cx - ir, cy - ir, ir * 2.0, ir * 2.0, 210.0, 210.0)
    discard GdipDeletePen(arcPen)

  let coreR = 3.6'f32 + pulse * 1.4'f32
  fillCircle(g, cx, cy, coreR, accent)
  fillCircle(g, cx + radius * 0.42'f32, cy - radius * 0.42'f32, 1.6, ARGB(255, 255, 255, 255))

proc drawMicIcon(g: GpGraphics, cx, cy: cfloat, live, muted, loading, hovered: bool, micLevel, animPhase: float32) =
  let btnR = 17.0'f32
  let bgColor =
    if loading:
      ARGB(255, 68, 52, 18)
    elif live and not muted:
      if hovered: ARGB(255, 20, 184, 166) else: ARGB(255, 13, 148, 136)
    elif live and muted:
      if hovered: ARGB(255, 136, 19, 55) else: ARGB(255, 88, 20, 42)
    else:
      if hovered: ARGB(255, 34, 42, 62) else: ARGB(255, 22, 28, 42)

  if live and not muted and micLevel > 0.03'f32:
    fillCircle(g, cx, cy, btnR + 2.0'f32 + micLevel * 6.0'f32, ARGB(70, 45, 212, 191))

  fillCircle(g, cx, cy, btnR, bgColor)

  # Smooth animated loading spinner arc around the mic button while connecting
  if loading:
    var spinPen: GpPen = nil
    if GdipCreatePen1(ARGB(255, 250, 204, 21), 2.4'f32, UnitPixel, addr spinPen) == 0:
      let startDeg = (animPhase * 95.0'f32) mod 360.0'f32
      discard GdipDrawArc(g, spinPen, cx - btnR + 1.5, cy - btnR + 1.5, (btnR - 1.5) * 2.0, (btnR - 1.5) * 2.0, startDeg, 125.0)
      discard GdipDeletePen(spinPen)

  let strokeCol =
    if loading: ARGB(255, 254, 240, 138)
    elif live and not muted: ARGB(255, 255, 255, 255)
    elif live and muted: ARGB(255, 253, 164, 175)
    elif hovered: ARGB(255, 240, 246, 255)
    else: ARGB(255, 176, 190, 214)

  fillRoundRect(g, cx - 3.3, cy - 8.5, 6.6, 11.0, 3.2, strokeCol)
  var pen: GpPen = nil
  if GdipCreatePen1(strokeCol, 1.7'f32, UnitPixel, addr pen) == 0:
    discard GdipDrawArc(g, pen, cx - 6.2, cy - 6.5, 12.4, 11.5, 0.0, 180.0)
    discard GdipDrawLine(g, pen, cx, cy + 5.0, cx, cy + 8.6)
    discard GdipDrawLine(g, pen, cx - 3.8, cy + 8.6, cx + 3.8, cy + 8.6)
    discard GdipDeletePen(pen)

  if live and muted and not loading:
    var slashPen: GpPen = nil
    if GdipCreatePen1(ARGB(255, 251, 113, 133), 2.0'f32, UnitPixel, addr slashPen) == 0:
      discard GdipDrawLine(g, slashPen, cx - 8.0, cy - 8.0, cx + 8.0, cy + 8.0)
      discard GdipDeletePen(slashPen)

proc drawCircleBtn(g: GpGraphics, rc: RECT, active, danger, hovered: bool, glyph: string) =
  let cx = cfloat(rc.left + rc.right) * 0.5'f32
  let cy = cfloat(rc.top + rc.bottom) * 0.5'f32
  let r = cfloat(rc.right - rc.left) * 0.5'f32
  var bg = if hovered: ARGB(255, 34, 44, 66) else: ARGB(255, 21, 28, 44)
  var border = if hovered: ARGB(255, 90, 112, 154) else: ARGB(255, 44, 56, 82)
  var fg = if hovered: ARGB(255, 242, 248, 255) else: ARGB(255, 168, 184, 214)
  if danger:
    bg = if hovered: ARGB(255, 185, 24, 64) else: ARGB(255, 108, 22, 46)
    border = ARGB(255, 244, 63, 94)
    fg = ARGB(255, 255, 232, 238)
  elif active:
    bg = if hovered: ARGB(255, 24, 88, 92) else: ARGB(255, 17, 66, 72)
    border = ARGB(255, 45, 212, 191)
    fg = ARGB(255, 198, 250, 244)

  fillCircle(g, cx, cy, r, bg)
  strokeCircle(g, cx, cy, r - 0.5, border, 1.0)
  drawTextGdip(g, glyph, cfloat(rc.left), cfloat(rc.top), cfloat(rc.right - rc.left),
    cfloat(rc.bottom - rc.top), 12.0, fg, bold = true, hAlign = StringAlignmentCenter)

proc drawPillBtn(g: GpGraphics, rc: RECT, label: string, active = false, primary = false,
                 danger = false, hovered = false, accentColor: uint32 = ARGB(255, 45, 212, 191)) =
  let x = cfloat(rc.left)
  let y = cfloat(rc.top)
  let w = cfloat(rc.right - rc.left)
  let h = cfloat(rc.bottom - rc.top)
  let rad = h * 0.5'f32

  var bg = if hovered: ARGB(255, 32, 42, 64) else: ARGB(255, 21, 27, 42)
  var border = if hovered: ARGB(255, 84, 104, 146) else: ARGB(255, 44, 56, 82)
  var fg = if hovered: ARGB(255, 242, 248, 255) else: ARGB(255, 178, 192, 218)

  if primary:
    bg = if hovered: ARGB(255, 24, 196, 176) else: ARGB(255, 14, 152, 138)
    border = ARGB(255, 94, 234, 212)
    fg = ARGB(255, 255, 255, 255)
  elif danger:
    bg = if hovered: ARGB(255, 190, 24, 66) else: ARGB(255, 112, 24, 48)
    border = ARGB(255, 244, 63, 94)
    fg = ARGB(255, 255, 232, 238)
  elif active:
    bg = if hovered: ARGB(255, 28, 46, 70) else: ARGB(255, 22, 36, 56)
    border = accentColor
    fg = ARGB(255, 232, 246, 255)

  fillRoundRect(g, x, y, w, h, rad, bg)
  strokeRoundRect(g, x, y, w, h, rad, border, 1.0)
  drawTextGdip(g, label, x + 6.0, y, w - 12.0, h, 11.0, fg, bold = (primary or active or danger),
    hAlign = StringAlignmentCenter)

proc drawSelectorRow(g: GpGraphics, rc: RECT, title, value: string, hovered: bool, labelW: cfloat = 102.0) =
  let x = cfloat(rc.left)
  let y = cfloat(rc.top)
  let w = cfloat(rc.right - rc.left)
  let h = cfloat(rc.bottom - rc.top)
  let bg = if hovered: ARGB(255, 26, 34, 52) else: ARGB(255, 19, 25, 40)
  let border = if hovered: ARGB(255, 45, 212, 191) else: ARGB(255, 42, 54, 80)
  fillRoundRect(g, x, y, w, h, 12.0, bg)
  strokeRoundRect(g, x, y, w, h, 12.0, border, 1.0)
  drawTextGdip(g, title, x + 12.0, y, labelW, h, 10.5, ARGB(255, 132, 148, 180), bold = true)
  drawTextGdip(g, value, x + 12.0 + labelW, y, max(20.0'f32, w - 36.0 - labelW), h, 11.5, ARGB(255, 234, 242, 255))
  drawTextGdip(g, "v", x + w - 24.0, y, 16.0, h, 10.5, ARGB(255, 120, 140, 176), bold = true, hAlign = StringAlignmentCenter)

proc createAppWindowIcon(): HICON =
  let sz = 32'i32
  let hScreenDC = GetDC(nil)
  if hScreenDC == nil: return nil
  defer: discard ReleaseDC(nil, hScreenDC)
  let hMemDC = CreateCompatibleDC(hScreenDC)
  let hColorBmp = CreateCompatibleBitmap(hScreenDC, sz, sz)
  let hMaskBmp = CreateCompatibleBitmap(hScreenDC, sz, sz)
  let oldBmp = SelectObject(hMemDC, hColorBmp)
  var g: GpGraphics = nil
  if GdipCreateFromHDC(hMemDC, addr g) == 0 and g != nil:
    discard GdipSetSmoothingMode(g, SmoothingModeAntiAlias)
    discard GdipGraphicsClear(g, ARGB(255, 12, 16, 26))
    drawSpacefallIcon(g, 16.0, 16.0, 13.0, ARGB(255, 45, 212, 191), 0.2, false)
    discard GdipDeleteGraphics(g)
  discard SelectObject(hMemDC, oldBmp)
  discard DeleteDC(hMemDC)
  var ii: ICONINFO
  ii.fIcon = 1
  ii.hbmMask = hMaskBmp
  ii.hbmColor = hColorBmp
  result = CreateIconIndirect(addr ii)
  discard DeleteObject(hColorBmp)
  discard DeleteObject(hMaskBmp)

# ---- Logging & Monitor Helpers ----

proc pad2(v: uint16): string {.inline.} =
  if v < 10'u16: "0" & $v else: $v

proc uiNowMs(): int64 {.inline.} =
  int64(epochTime() * 1000.0)

proc watchMonitorFullName(app: AppUi): string {.inline.} =
  if app.watchMonitor.displayName.len > 0: app.watchMonitor.displayName
  else: app.watchMonitor.name

proc updateWindowTitle(app: AppUi) =
  if app.hwnd == nil: return
  let monTitle = app.watchMonitorFullName()
  let titleW = toWide("Spacefall — " & monTitle & " (" & app.watchMonitor.name & ")")
  discard SetWindowTextW(app.hwnd, addr titleW[0])

proc appendLog*(app: AppUi, kind: LogKind, msg: string) {.gcsafe.} =
  var st: SYSTEMTIME
  GetLocalTime(addr st)
  let stamp = pad2(st.wHour) & ":" & pad2(st.wMinute) & ":" & pad2(st.wSecond)
  withLock(app.logLock):
    if (kind == lkGemini or kind == lkUser) and app.logs.len > 0 and app.logs[^1].kind == kind and app.logs[^1].text.len < 200:
      let prev = app.logs[^1].text
      if not prev.endsWith(".") and not prev.endsWith("!") and not prev.endsWith("?"):
        let sep = if prev.endsWith(" ") or msg.startsWith(" "): "" else: " "
        app.logs[^1].text = prev & sep & msg
      else:
        app.logs.add(LogEntry(kind: kind, text: msg, ts: stamp))
    else:
      app.logs.add(LogEntry(kind: kind, text: msg, ts: stamp))
    if app.logs.len > 120:
      app.logs.delete(0)
    app.scrollOffset = 0
    case kind
    of lkError:
      app.lastCue = "Error: " & msg
      app.lastErrCue = "Error: " & msg
    of lkTool:
      app.lastToolCue = "Action: " & msg
      if app.client != nil and app.client.debugMode.load():
        app.lastCue = app.lastToolCue
    of lkGemini:
      app.lastCue = msg
    of lkSystem:
      app.lastCue = msg
    of lkUser:
      # Show what the user is talking or typing cleanly in the HUD bar placeholder
      let merged = if app.logs.len > 0 and app.logs[^1].kind == lkUser: app.logs[^1].text else: msg
      app.lastUserText = if merged.len > 72: "..." & merged[merged.len - 69 .. ^1] else: merged
      app.lastUserTextUntilMs = uiNowMs() + 4500'i64
  if app.hwnd != nil:
    discard PostMessageW(app.hwnd, WM_APP_UPDATE, 0, 0)

# ---- Marching Ants Red Monitor Border Overlay ----

proc drawMarchingAntsBorder(hdc: HDC, w, h, phase: int32) =
  let keyBrush = CreateSolidBrush(RGB(1, 0, 1))
  let redBrush = CreateSolidBrush(RGB(255, 34, 56))
  let brightBrush = CreateSolidBrush(RGB(255, 160, 170))
  defer:
    discard DeleteObject(keyBrush)
    discard DeleteObject(redBrush)
    discard DeleteObject(brightBrush)

  var fullRc = RECT(left: 0, top: 0, right: w, bottom: h)
  discard FillRect(hdc, addr fullRc, keyBrush)

  const
    Border = 6'i32
    Dash = 28'i32
    Gap = 16'i32
    Period = Dash + Gap

  proc drawDashRect(x1, y1, x2, y2: int32, horiz: bool) =
    var r = RECT(left: max(0'i32, x1), top: max(0'i32, y1), right: min(w, x2), bottom: min(h, y2))
    if r.right > r.left and r.bottom > r.top:
      discard FillRect(hdc, addr r, redBrush)
      var hi = r
      if horiz: hi.bottom = min(r.bottom, r.top + 1)
      else: hi.right = min(r.right, r.left + 1)
      discard FillRect(hdc, addr hi, brightBrush)

  let offTop = ((phase mod Period) + Period) mod Period
  var x = offTop - Period
  while x < w:
    drawDashRect(x, 0, x + Dash, Border, true)
    x += Period

  let offRight = (((phase - w) mod Period) + Period) mod Period
  var y = offRight - Period
  while y < h:
    drawDashRect(w - Border, y, w, y + Dash, false)
    y += Period

  let offBottom = (((phase - (w + h)) mod Period) + Period) mod Period
  var bx = w - offBottom + Period
  while bx > -Period:
    drawDashRect(bx - Dash, h - Border, bx, h, true)
    bx -= Period

  let offLeft = (((phase - (w * 2 + h)) mod Period) + Period) mod Period
  var by = h - offLeft + Period
  while by > -Period:
    drawDashRect(0, by - Dash, Border, by, false)
    by -= Period

proc overlayWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_ERASEBKGND: return 1
  of WM_TIMER:
    if wParam == TimerOverlayId and gApp != nil:
      gApp.overlayPhase = (gApp.overlayPhase + 4) mod 4400
      if uiNowMs() >= gApp.overlayEndMs:
        discard KillTimer(hwnd, TimerOverlayId)
        discard DestroyWindow(hwnd)
        if gApp.hOverlay == hwnd: gApp.hOverlay = nil
        return 0
      discard InvalidateRect(hwnd, nil, 0)
    return 0
  of WM_PAINT:
    var ps: PAINTSTRUCT
    let hdc = BeginPaint(hwnd, addr ps)
    var rc: RECT
    discard GetClientRect(hwnd, addr rc)
    let memDC = CreateCompatibleDC(hdc)
    let memBmp = CreateCompatibleBitmap(hdc, rc.width, rc.height)
    let oldBmp = SelectObject(memDC, memBmp)
    let phase = if gApp != nil: gApp.overlayPhase else: 0'i32
    drawMarchingAntsBorder(memDC, rc.width, rc.height, phase)
    discard BitBlt(hdc, 0, 0, rc.width, rc.height, memDC, 0, 0, SRCCOPY)
    discard SelectObject(memDC, oldBmp)
    discard DeleteObject(memBmp)
    discard DeleteDC(memDC)
    discard EndPaint(hwnd, addr ps)
    return 0
  of WM_DESTROY:
    if gApp != nil and gApp.hOverlay == hwnd: gApp.hOverlay = nil
    return 0
  else:
    return DefWindowProcW(hwnd, msg, wParam, lParam)

proc showMonitorHighlight*(app: AppUi, mon: MonitorInfo) =
  if app.hOverlay != nil:
    discard KillTimer(app.hOverlay, TimerOverlayId)
    discard DestroyWindow(app.hOverlay)
    app.hOverlay = nil

  let hInst = GetModuleHandleW(nil)
  let clsW = toWide(OverlayClassName)
  let titleW = toWide("Spacefall Monitor Highlight")
  let rc = mon.bounds

  app.overlayPhase = 0
  app.overlayEndMs = uiNowMs() + OverlayDurationMs
  app.hOverlay = CreateWindowExW(
    WS_EX_TOPMOST or WS_EX_TOOLWINDOW or WS_EX_NOACTIVATE or WS_EX_TRANSPARENT or WS_EX_LAYERED,
    addr clsW[0], addr titleW[0], WS_POPUP or WS_VISIBLE,
    rc.left, rc.top, rc.width, rc.height, nil, nil, hInst, nil
  )
  if app.hOverlay != nil:
    discard SetLayeredWindowAttributes(app.hOverlay, RGB(1, 0, 1), 0, LWA_COLORKEY)
    discard SetWindowPos(app.hOverlay, HWND_TOPMOST, rc.left, rc.top, rc.width, rc.height, SWP_NOACTIVATE or SWP_SHOWWINDOW)
    discard SetTimer(app.hOverlay, TimerOverlayId, 33, nil)
    discard InvalidateRect(app.hOverlay, nil, 0)

# ---- Persistence & Settings Draft Sync ----

proc getEditText(h: HWND): string =
  if h == nil: return ""
  let n = GetWindowTextLengthW(h)
  if n <= 0: return ""
  var buf = newSeq[uint16](n + 2)
  let got = GetWindowTextW(h, addr buf[0], n + 1)
  if got > 0: fromWide(buf[0 ..< got]).strip() else: ""

proc setEditText(h: HWND, s: string) =
  if h == nil: return
  let w = toWide(s)
  discard SetWindowTextW(h, addr w[0])

proc persistHudState(app: AppUi) =
  if app.hwnd != nil:
    var rc: RECT
    if GetWindowRect(app.hwnd, addr rc) != 0:
      app.cfg.hudX = rc.left
      app.cfg.hudY = rc.top
  app.cfg.alwaysOnTop = app.alwaysOnTop
  app.cfg.drawerOpen = app.drawerOpen
  app.cfg.showUsageBesideMic = app.showUsageBadge
  if app.client != nil:
    app.cfg.micMuted = app.client.audioIn.isMuted()
    app.cfg.visionEnabled = app.client.visionOn.load()
    app.cfg.controlEnabled = app.client.autoState.enabled.load()
    app.cfg.earlyActionEnabled = app.client.earlyActionOn.load()
    app.cfg.debugMode = app.client.debugMode.load()
  saveConfig(app.cfg)

proc buildDraftCommand(app: AppUi): string =
  var parts: seq[string] = @[]
  if app.draftProject.len > 0:
    parts.add("gcloud config set project " & app.draftProject)
  if app.draftLocation.len > 0 and app.draftLocation != "global":
    parts.add("gcloud config set ai/region " & app.draftLocation)
  if app.draftProject.len > 0 and app.draftBillId.len > 0:
    parts.add("gcloud billing projects link " & app.draftProject & " --billing-account=" & app.draftBillId)
  if app.draftProject.len > 0:
    parts.add("gcloud services enable aiplatform.googleapis.com --project=" & app.draftProject)
  if parts.len == 0:
    return "gcloud auth login --launch-browser"
  return parts.join(" && ")

proc syncSettingsEditBox(app: AppUi) =
  if app.hSettingsEdit == nil: return
  if app.draftBackend == "apikey":
    setEditText(app.hSettingsEdit, app.draftApiKey)
  elif app.draftBackend == "local":
    setEditText(app.hSettingsEdit, app.cfg.localUrl)
  else:
    setEditText(app.hSettingsEdit, app.draftCmd)

proc initDraftFromConfig(app: AppUi) =
  app.draftBackend =
    if app.cfg.backend == "apikey": "apikey"
    elif app.cfg.backend == "local": "local"
    else: "vertex"
  app.draftOrgId = app.cfg.organizationId
  app.draftOrgLabel = if app.cfg.organizationId.len > 0: app.cfg.organizationId else: "(Personal / No Organization)"
  app.draftBillId = app.cfg.billingAccountId
  app.draftBillName = app.cfg.billingAccountName
  app.draftProject = app.cfg.project
  app.draftLocation = if app.cfg.location.len > 0: app.cfg.location else: "us-central1"
  app.draftApiKey = app.cfg.apiKey
  app.draftCmd = app.buildDraftCommand()
  app.syncSettingsEditBox()

proc settingsWorkerProc(app: AppUi) {.thread.} =
  let mode = app.settingsWorkerMode
  if mode == 1:
    let bin = findGCloudBin()
    let signRes = signInWithGoogleBrowser(bin)
    withLock(app.settingsLock):
      app.settingsCmdOut = signRes.output
      app.settingsStatus = if signRes.ok: "Signed in — loading accounts..." else: "Sign-in failed: " & signRes.output
    if app.hwnd != nil:
      discard PostMessageW(app.hwnd, WM_APP_SETTINGS_LOADED, 0, 0)

  if mode == 0 or mode == 1:
    let a = initGCloudAuth()
    let orgs = listOrganizations(a.gcloudBin)
    let bills = listBillingAccounts(a.gcloudBin)
    let projs = listProjects(a.gcloudBin)
    withLock(app.authLock):
      app.auth = a
    withLock(app.settingsLock):
      app.orgs = orgs
      app.billings = bills
      app.projects = projs
      app.settingsLoaded = true
      if a.account.len > 0:
        app.settingsStatus = a.account & "  (" & $bills.len & " billing, " & $projs.len & " projects)"
      elif a.gcloudBin.len == 0:
        app.settingsStatus = "gcloud not found — switch to API Key mode"
      else:
        app.settingsStatus = "Click 'Sign in with Google' or switch to API Key"
    app.settingsBusy.store(false)
    if app.hwnd != nil:
      discard PostMessageW(app.hwnd, WM_APP_SETTINGS_LOADED, 1, 0)
  elif mode == 2:
    var cmd = ""
    withLock(app.settingsLock):
      cmd = app.settingsPendingCmd
    let res = runShellCmd(cmd)
    let refreshedAuth = initGCloudAuth()
    withLock(app.authLock):
      app.auth = refreshedAuth
    withLock(app.settingsLock):
      let pfx = if res.ok: "[OK] " else: "[ERR] "
      app.settingsCmdOut = pfx & res.output
    app.settingsBusy.store(false)
    if app.hwnd != nil:
      discard PostMessageW(app.hwnd, WM_APP_SETTINGS_LOADED, 2, 0)
  elif mode == 3:
    # Background Vertex AI re-warmup after region/project/billing change
    if app.client != nil:
      app.client.warmup()
    app.settingsBusy.store(false)
    if app.hwnd != nil:
      discard PostMessageW(app.hwnd, WM_APP_UPDATE, 0, 0)

proc startSettingsWorker(app: AppUi, mode: int32) =
  if app.settingsBusy.load(): return
  if app.settingsThreadActive:
    joinThread(app.settingsThread)
    app.settingsThreadActive = false
  app.settingsBusy.store(true)
  app.settingsWorkerMode = mode
  withLock(app.settingsLock):
    if mode == 0: app.settingsStatus = "Refreshing Google Cloud orgs, billing & projects..."
    elif mode == 1: app.settingsStatus = "Opening browser for Google Sign-In callback..."
    elif mode == 2: app.settingsCmdOut = "Running setup command..."
  createThread(app.settingsThread, settingsWorkerProc, app)
  app.settingsThreadActive = true
  discard InvalidateRect(app.hwnd, nil, 0)

proc startConnect*(app: AppUi)

proc applyDraftSettings(app: AppUi, preserveCmdOut = false) =
  if app.hSettingsEdit != nil:
    let boxVal = getEditText(app.hSettingsEdit)
    if app.draftBackend == "apikey":
      app.draftApiKey = boxVal
    elif app.draftBackend == "local":
      if boxVal.len > 0: app.cfg.localUrl = boxVal
    else:
      app.draftCmd = boxVal

  app.cfg.backend = app.draftBackend
  app.cfg.organizationId = app.draftOrgId
  app.cfg.billingAccountId = app.draftBillId
  app.cfg.billingAccountName = app.draftBillName
  app.cfg.project = app.draftProject
  app.cfg.location = if app.draftLocation.len > 0: app.draftLocation else: "us-central1"
  app.cfg.apiKey = app.draftApiKey
  if app.cfg.backend == "apikey" and app.cfg.model == "gemini-live-2.5-flash-native-audio":
    app.cfg.model = "gemini-2.5-flash-native-audio-preview-12-2025"
  elif app.cfg.backend == "vertex" and app.cfg.model == "gemini-2.5-flash-native-audio-preview-12-2025":
    app.cfg.model = "gemini-live-2.5-flash-native-audio"

  app.persistHudState()

  # Clear any stale error cue from a previously failing region/config immediately
  withLock(app.logLock):
    app.lastErrCue = ""
    app.lastCue = ""

  var wasLive = false
  if app.client != nil:
    wasLive = app.client.running.load()
    var curAuth: GCloudAuth
    withLock(app.authLock):
      curAuth = app.auth
    app.client.resetForConfigChange(app.cfg, curAuth)

  if not preserveCmdOut:
    withLock(app.settingsLock):
      if app.cfg.backend == "local":
        app.settingsCmdOut = "Saved Local VLM (" & app.cfg.localUrl & " • $0.00 billing)"
      else:
        app.settingsCmdOut = "Saved & reset (" & app.cfg.location & ")"
  app.appendLog(lkSystem, "Backend configured (" &
    (if app.cfg.backend == "local": "Local VLM " & app.cfg.localUrl & " • $0.00"
     elif app.cfg.backend == "apikey": "API Key"
     else: app.cfg.project & " / " & app.cfg.location) & ")")

  if wasLive:
    app.startConnect()
  else:
    app.startSettingsWorker(3)

  discard InvalidateRect(app.hwnd, nil, 0)
  if app.hEdit != nil:
    discard InvalidateRect(app.hEdit, nil, 1)

# ---- Monitor Switching & Placeholder ----

proc selectWatchMonitor*(app: AppUi, idx: int) =
  if app.monitors.len == 0: return
  let clamped = ((idx mod app.monitors.len) + app.monitors.len) mod app.monitors.len
  app.watchMonitor = app.monitors[clamped]
  app.client.autoState.setTargetMonitor(app.watchMonitor.bounds)
  if app.annotMgr != nil:
    app.annotMgr.setMonitorRect(app.watchMonitor.bounds)
  app.cfg.watchMonitor = if app.watchMonitor.isPrimary: "primary" else: "secondary"
  app.cfg.watchMonitorName =
    if app.watchMonitor.hardwareId.len > 0: app.watchMonitor.hardwareId
    else: app.watchMonitor.name
  app.persistHudState()
  let fullName = app.watchMonitorFullName()
  app.updateWindowTitle()
  app.monitorNoticeText = "Watching " & fullName & " (" & $app.watchMonitor.bounds.width & "x" & $app.watchMonitor.bounds.height & ")"
  app.monitorNoticeUntilMs = uiNowMs() + OverlayDurationMs
  app.showMonitorHighlight(app.watchMonitor)
  app.appendLog(lkSystem, "Watching " & fullName & " [" & app.watchMonitor.name & "]")
  if app.client.running.load() and app.client.setupReady.load() and app.client.visionOn.load():
    app.client.sendScreenFrame()
  discard InvalidateRect(app.hwnd, nil, 0)
  if app.hEdit != nil:
    discard InvalidateRect(app.hEdit, nil, 1)

proc switchWatchMonitor*(app: AppUi) =
  if app.monitors.len <= 1:
    app.showMonitorHighlight(app.watchMonitor)
    return
  var curIdx = 0
  for i, m in app.monitors:
    if m.name == app.watchMonitor.name:
      curIdx = i
      break
  app.selectWatchMonitor(curIdx + 1)

proc drawUsageThin(g: GpGraphics, text: string, x, y, w, h, size: cfloat, color: uint32) =
  ## Thin, small, subtly greyed-out secondary typography for stacked currency & token counts.
  if text.len == 0: return
  var fam: GpFontFamily = nil
  let lightW = toWide("Segoe UI Light")
  if GdipCreateFontFamilyFromName(addr lightW[0], nil, addr fam) != 0 or fam == nil:
    let fbW = toWide("Segoe UI")
    if GdipCreateFontFamilyFromName(addr fbW[0], nil, addr fam) != 0 or fam == nil:
      return
  defer: discard GdipDeleteFontFamily(fam)

  var fnt: GpFont = nil
  if GdipCreateFont(fam, size, FontStyleRegular, UnitPixel, addr fnt) != 0 or fnt == nil:
    return
  defer: discard GdipDeleteFont(fnt)

  var fmt: GpStringFormat = nil
  if GdipCreateStringFormat(0, 0, addr fmt) != 0 or fmt == nil:
    return
  defer: discard GdipDeleteStringFormat(fmt)
  discard GdipSetStringFormatAlign(fmt, StringAlignmentCenter)
  discard GdipSetStringFormatLineAlign(fmt, StringAlignmentCenter)
  discard GdipSetStringFormatFlags(fmt, 0x00005000'i32) # NoWrap | NoClip

  var brush: GpSolidFill = nil
  if GdipCreateSolidFill(color, addr brush) == 0 and brush != nil:
    let txtW = toWide(text)
    var rc = RectF(X: x, Y: y, Width: w, Height: h)
    discard GdipDrawString(g, addr txtW[0], INT(txtW.len - 1), fnt, addr rc, fmt, brush)
    discard GdipDeleteBrush(brush)

proc formatHudPlaceholder*(monName: string, st: LiveState, debugMode: bool,
                           connecting, disconnecting, micMuted: bool,
                           statusText, monitorNotice, goalText, toolCue, errCue: string): string =
  ## Formats the HUD textbox placeholder.
  ## Unless debugMode is ON, never shows internal tool progress (take_screenshot, click, Acting...)
  ## — shows the user's current goal (Goal: ...) instead of raw mid-speech text or monitor/mic clutter.
  if monitorNotice.len > 0:
    return monitorNotice
  if disconnecting:
    return "Disconnecting..."
  if connecting or st == lsConnecting:
    if statusText.len > 0:
      if statusText.startsWith("Loading") or statusText.startsWith("Connecting"):
        return statusText
      return "Loading: " & statusText
    return "Loading Gemini Live..."
  if st == lsError:
    if errCue.len > 0: return errCue
    return "Connection error — click icon to retry"
  if debugMode and st == lsActing:
    if toolCue.len > 0: return toolCue
    return "Acting on " & monName & "..."
  if goalText.len > 0:
    return "Goal: " & goalText
  case st
  of lsLive, lsActing:
    if micMuted: return "Live (muted) — type a goal..."
    else: return "Listening — speak or type a goal..."
  else:
    return "Ask Spacefall..."

proc getPlaceholderCue(app: AppUi): string =
  let monName = app.watchMonitorFullName()
  let now = uiNowMs()
  let monNotice = if app.monitorNoticeText.len > 0 and now < app.monitorNoticeUntilMs: app.monitorNoticeText else: ""
  let st = if app.client != nil: app.client.getState() else: lsDisconnected
  let dbgOn = app.client != nil and app.client.debugMode.load()
  let stTxt = if app.client != nil: app.client.getStatusText() else: ""
  let muted = app.client != nil and app.client.audioIn.isMuted()
  let goalTxt = if app.client != nil: app.client.getCurrentGoal() else: ""
  var tCue, eCue: string
  withLock(app.logLock):
    tCue = app.lastToolCue
    eCue = app.lastErrCue
  formatHudPlaceholder(
    monName, st, dbgOn,
    app.connecting.load(), app.disconnecting.load(), muted,
    stTxt, monNotice, goalTxt, tCue, eCue
  )

# ---- Background Connect & Auth Workers ----

proc connectWorker(app: AppUi) {.thread.} =
  # Run connection strictly off the UI thread so clicking mic never freezes the UI
  let res = app.client.connect()
  app.connecting.store(false)
  if not res.ok:
    app.appendLog(lkError, res.err)
  if app.hwnd != nil:
    discard PostMessageW(app.hwnd, WM_APP_UPDATE, 0, 0)

proc disconnectWorker(app: AppUi) {.thread.} =
  app.client.disconnect()
  app.disconnecting.store(false)
  app.appendLog(lkSystem, "Disconnected.")
  if app.hwnd != nil:
    discard PostMessageW(app.hwnd, WM_APP_UPDATE, 0, 0)

proc startConnect*(app: AppUi) =
  if app.connecting.load() or app.disconnecting.load() or (app.client != nil and app.client.running.load()):
    return
  if app.connectThreadActive:
    joinThread(app.connectThread)
    app.connectThreadActive = false
  app.connecting.store(true)
  app.client.setState(lsConnecting, "Connecting...")
  app.appendLog(lkSystem, "Loading Gemini Live (" & app.cfg.project & ")...")
  createThread(app.connectThread, connectWorker, app)
  app.connectThreadActive = true
  if app.hwnd != nil:
    discard InvalidateRect(app.hwnd, nil, 0)
  if app.hEdit != nil:
    discard InvalidateRect(app.hEdit, nil, 1)

proc startDisconnect*(app: AppUi) =
  if app.disconnecting.load(): return
  if app.disconnectThreadActive:
    joinThread(app.disconnectThread)
    app.disconnectThreadActive = false
  app.disconnecting.store(true)
  createThread(app.disconnectThread, disconnectWorker, app)
  app.disconnectThreadActive = true
  if app.hwnd != nil:
    discard InvalidateRect(app.hwnd, nil, 0)

proc toggleConnect*(app: AppUi) =
  if app.connecting.load() or app.disconnecting.load(): return
  if app.client != nil and app.client.running.load():
    app.startDisconnect()
  else:
    app.startConnect()

proc authInitWorker(app: AppUi) {.thread.} =
  let a = initGCloudAuth()
  withLock(app.authLock):
    app.auth = a
    if app.cfg.project.len == 0 and a.project.len > 0:
      app.cfg.project = a.project
  if app.client != nil:
    app.client.setAuth(a)
    if app.client.cfg.project.len == 0 and a.project.len > 0:
      app.client.cfg.project = a.project
    # Pre-warm OAuth token, WinHTTP session, and speaker output in background!
    app.client.warmup()
  if a.account.len > 0:
    app.appendLog(lkSystem, "Warmed up: " & a.account & " (" & app.cfg.project & ")")
  elif a.gcloudBin.len == 0:
    app.appendLog(lkError, "gcloud CLI not found in PATH.")
  if app.hwnd != nil:
    discard PostMessageW(app.hwnd, WM_APP_UPDATE, 0, 0)

proc submitInputText*(app: AppUi) =
  if app.hEdit == nil: return
  let txt = getEditText(app.hEdit)
  if txt.len > 0:
    setEditText(app.hEdit, "")
    if app.client != nil:
      app.client.setUserGoal(txt, resetSteps = true)
    if app.client.running.load() and app.client.setupReady.load():
      discard app.client.sendTextPrompt(txt)
    else:
      app.client.queuePrompt(txt)
      app.startConnect()
    if app.hEdit != nil:
      discard InvalidateRect(app.hEdit, nil, 1)

# ---- Billing, Currencies & Layout ----

proc ptInRect(r: RECT, x, y: int32): bool {.inline.} =
  x >= r.left and x <= r.right and y >= r.top and y <= r.bottom

proc formatCompactTokens(t: int64): string =
  if t >= 1_000_000: formatFloat(float64(t) / 1_000_000.0, ffDecimal, 2) & "M"
  elif t >= 1000: formatFloat(float64(t) / 1000.0, ffDecimal, 1) & "k"
  else: $t

proc refreshBillingSnapshot(app: AppUi) =
  if app.client != nil:
    app.billingSnapshot = app.client.getUsageSnapshot()

proc usageBadgeWidth(app: AppUi): int32 =
  if not app.showUsageBadge: return 0'i32
  let tokStr = formatCompactTokens(app.billingSnapshot.totalTokens) & "t"
  var maxLen = tokStr.len
  for code in app.cfg.activeCurrencies:
    let c = findCurrency(code)
    let rate = if c.code == "INR": app.cfg.usdToInr else: c.perUsd
    let val = app.billingSnapshot.usd * rate
    let decs = if c.decimals >= 3 and val >= 0.10: 2 else: c.decimals
    let glyphs = c.symbol.len + formatFloat(val, ffDecimal, decs).len
    if glyphs > maxLen: maxLen = glyphs
  return clamp(int32(maxLen * 6 + 10), 40'i32, 72'i32)

proc toggleCurrencySelection(app: AppUi, code: string) =
  let up = code.toUpperAscii()
  var idx = -1
  for i, c in app.cfg.activeCurrencies:
    if c == up:
      idx = i
      break
  if idx >= 0:
    app.cfg.activeCurrencies.delete(idx)
  else:
    if app.cfg.activeCurrencies.len >= 2:
      app.cfg.activeCurrencies.delete(0)
    app.cfg.activeCurrencies.add(up)

  var rIdx = -1
  for i, c in app.cfg.recentCurrencies:
    if c == up:
      rIdx = i
      break
  if rIdx >= 0: app.cfg.recentCurrencies.delete(rIdx)
  app.cfg.recentCurrencies.insert(up, 0)
  if app.cfg.recentCurrencies.len > 6:
    app.cfg.recentCurrencies.setLen(6)
  saveConfig(app.cfg)

proc updateLayout*(app: AppUi, w, h: int32) =
  app.iconRect = RECT(left: 10, top: 10, right: 44, bottom: 44)
  app.micRect = RECT(left: w - 46, top: 10, right: w - 10, bottom: 44)
  app.hitElems.setLen(0)
  app.hitElems.add(HitElem(id: elIcon, rect: app.iconRect))
  app.hitElems.add(HitElem(id: elMic, rect: app.micRect))

  if app.showUsageBadge:
    let bw = app.usageBadgeWidth()
    let bx = w - 49 - bw
    app.hitElems.add(HitElem(id: elUsageBadge, rect: RECT(left: bx, top: 5, right: bx + bw, bottom: BarHeight - 5)))

  if app.hEdit != nil:
    let editX = 56'i32
    let usageReserve = if app.showUsageBadge: app.usageBadgeWidth() + 6'i32 else: 0'i32
    let editW = max(80'i32, w - 56 - 56 - usageReserve)
    discard MoveWindow(app.hEdit, editX, 16, editW, 24, 1)

  if app.drawerOpen and h > BarHeight + 30:
    # Segmented tab pills: ( Activity ) ( Settings )
    app.hitElems.add(HitElem(id: elTabActivity, rect: RECT(left: 18, top: 64, right: 118, bottom: 92)))
    app.hitElems.add(HitElem(id: elTabSettings, rect: RECT(left: 122, top: 64, right: 222, bottom: 92)))

    # Right-side circle buttons on tab header
    app.hitElems.add(HitElem(id: elCircleConnect, rect: RECT(left: w - 114, top: 64, right: w - 86, bottom: 92)))
    app.hitElems.add(HitElem(id: elCirclePin, rect: RECT(left: w - 80, top: 64, right: w - 52, bottom: 92)))
    app.hitElems.add(HitElem(id: elCircleCollapse, rect: RECT(left: w - 46, top: 64, right: w - 18, bottom: 92)))

    if app.activeTab == dtActivity:
      # Rounded quick-action pills + Stop circle
      app.hitElems.add(HitElem(id: elActVision, rect: RECT(left: 18, top: 104, right: 104, bottom: 132)))
      app.hitElems.add(HitElem(id: elActControl, rect: RECT(left: 110, top: 104, right: 204, bottom: 132)))
      app.hitElems.add(HitElem(id: elActEarly, rect: RECT(left: 210, top: 104, right: 300, bottom: 132)))
      app.hitElems.add(HitElem(id: elActFps, rect: RECT(left: 306, top: 104, right: 382, bottom: 132)))
      app.hitElems.add(HitElem(id: elActMonitor, rect: RECT(left: 388, top: 104, right: 498, bottom: 132)))
      app.hitElems.add(HitElem(id: elActStop, rect: RECT(left: w - 54, top: 104, right: w - 18, bottom: 132)))
      if app.hSettingsEdit != nil:
        discard ShowWindow(app.hSettingsEdit, 0) # SW_HIDE
    else:
      # Settings tab custom rounded controls
      app.hitElems.add(HitElem(id: elSetSignIn, rect: RECT(left: w - 186, top: 102, right: w - 54, bottom: 130)))
      app.hitElems.add(HitElem(id: elSetRefresh, rect: RECT(left: w - 46, top: 102, right: w - 18, bottom: 130)))

      # Auth Mode segmented pills (3 pills: Vertex AI | API Key | Local VLM $0)
      app.hitElems.add(HitElem(id: elSetModeVertex, rect: RECT(left: 18, top: 138, right: 196, bottom: 166)))
      app.hitElems.add(HitElem(id: elSetModeApiKey, rect: RECT(left: 202, top: 138, right: 356, bottom: 166)))
      app.hitElems.add(HitElem(id: elSetModeLocal, rect: RECT(left: 362, top: 138, right: w - 18, bottom: 166)))

      # Rounded selector cards
      app.hitElems.add(HitElem(id: elSetOrg, rect: RECT(left: 18, top: 174, right: w - 18, bottom: 204)))
      app.hitElems.add(HitElem(id: elSetBilling, rect: RECT(left: 18, top: 210, right: w - 18, bottom: 240)))
      app.hitElems.add(HitElem(id: elSetProject, rect: RECT(left: 18, top: 246, right: 374, bottom: 276)))
      app.hitElems.add(HitElem(id: elSetRegion, rect: RECT(left: 382, top: 246, right: w - 18, bottom: 276)))
      app.hitElems.add(HitElem(id: elSetMic, rect: RECT(left: 18, top: 282, right: w - 18, bottom: 312)))

      # Inline dark rounded input (Setup Command or API Key) + Run pill
      app.hitElems.add(HitElem(id: elSetRunCmd, rect: RECT(left: w - 90, top: 320, right: w - 18, bottom: 348)))
      if app.hSettingsEdit != nil:
        discard ShowWindow(app.hSettingsEdit, SW_SHOW)
        let editRight = if app.draftBackend == "apikey": w - 28 else: w - 98
        discard MoveWindow(app.hSettingsEdit, 28, 325, max(120'i32, editRight - 28), 20, 1)

      # Bottom Save pill
      app.hitElems.add(HitElem(id: elSetSave, rect: RECT(left: w - 138, top: h - 42, right: w - 18, bottom: h - 12)))
  else:
    if app.hSettingsEdit != nil:
      discard ShowWindow(app.hSettingsEdit, 0) # SW_HIDE

proc openDrawerToTab*(app: AppUi, tab: DrawerTab) =
  let wasOpen = app.drawerOpen
  app.drawerOpen = true
  app.activeTab = tab
  if tab == dtSettings:
    app.initDraftFromConfig()
    if not app.settingsLoaded and not app.settingsBusy.load() and getEnv("SPACEFALL_DEMO_SANITIZE") != "1":
      app.startSettingsWorker(0)
  if not wasOpen:
    var rc: RECT
    discard GetWindowRect(app.hwnd, addr rc)
    discard MoveWindow(app.hwnd, rc.left, rc.top, BarWidth, BarHeight + DrawerHeight, 1)
  var cr: RECT
  discard GetClientRect(app.hwnd, addr cr)
  app.updateLayout(cr.width, cr.height)
  app.persistHudState()
  discard InvalidateRect(app.hwnd, nil, 0)

proc toggleDrawer*(app: AppUi) =
  if app.drawerOpen:
    app.drawerOpen = false
    var rc: RECT
    discard GetWindowRect(app.hwnd, addr rc)
    discard MoveWindow(app.hwnd, rc.left, rc.top, BarWidth, BarHeight, 1)
    var cr: RECT
    discard GetClientRect(app.hwnd, addr cr)
    app.updateLayout(cr.width, cr.height)
    app.persistHudState()
    discard InvalidateRect(app.hwnd, nil, 0)
  else:
    app.openDrawerToTab(dtActivity)

proc openAccountSettings*(app: AppUi) =
  app.openDrawerToTab(dtSettings)

# ---- Painting (Minimal Bar + Custom GDI+ Rounded Tabbed Drawer) ----

proc findElemRect(app: AppUi, id: UiElemId): RECT =
  for e in app.hitElems:
    if e.id == id: return e.rect
  return RECT()

proc paintWindow*(app: AppUi, hdc: HDC, w, h: int32) =
  let memDC = CreateCompatibleDC(hdc)
  let memBmp = CreateCompatibleBitmap(hdc, w, h)
  let oldBmp = SelectObject(memDC, memBmp)
  defer:
    discard SelectObject(memDC, oldBmp)
    discard DeleteObject(memBmp)
    discard DeleteDC(memDC)

  var g: GpGraphics = nil
  if GdipCreateFromHDC(memDC, addr g) != 0 or g == nil:
    return
  defer: discard GdipDeleteGraphics(g)

  discard GdipSetSmoothingMode(g, SmoothingModeAntiAlias)
  discard GdipSetTextRenderingHint(g, TextRenderingHintClearTypeGridFit)

  # Deep obsidian glass surface
  discard GdipGraphicsClear(g, ARGB(255, 14, 18, 28))

  let st = if app.client != nil: app.client.getState() else: lsDisconnected
  let micLvl = if app.client != nil: app.client.audioIn.getLevel() else: 0.0'f32
  let outLvl = if app.client != nil: app.client.audioOut.getLevel() else: 0.0'f32
  let speaking = outLvl > 0.02'f32
  let isLive = app.client != nil and app.client.running.load()
  let micMuted = app.client != nil and app.client.audioIn.isMuted()

  let accent =
    if st == lsActing: ARGB(255, 251, 146, 60)
    elif speaking: ARGB(255, 167, 139, 250)
    elif isLive: ARGB(255, 45, 212, 191)
    elif app.connecting.load() or st == lsConnecting: ARGB(255, 250, 204, 21)
    elif st == lsError: ARGB(255, 244, 63, 94)
    else: ARGB(255, 99, 102, 241)

  # Full rounded outer rim
  let rimColor = if isLive: (accent and 0x00FFFFFF'u32) or 0x88000000'u32 else: ARGB(150, 48, 58, 84)
  strokeRoundRect(g, 0.5, 0.5, cfloat(w) - 1.0, cfloat(h) - 1.0, 12.0, rimColor, 1.0)

  # 1. Top Single Bar: Spacefall Icon + Textbox + Optional Stacked Usage + Mic Circle
  let pulse =
    if isLive or app.connecting.load(): max(max(micLvl, outLvl), (sin(app.animPhase) + 1.0'f32) * 0.25'f32)
    else: (sin(app.animPhase * 0.5'f32) + 1.0'f32) * 0.12'f32
  drawSpacefallIcon(g, 27.0, 27.0, 14.0, accent, pulse, app.hovered == elIcon)

  if app.showUsageBadge:
    let tokTxt = formatCompactTokens(app.billingSnapshot.totalTokens) & "t"
    let nCur = min(2, app.cfg.activeCurrencies.len)
    let badgeW = cfloat(app.usageBadgeWidth())
    let badgeX = cfloat(w - 49) - badgeW
    let marginY = 5.0'f32
    let badgeH = cfloat(BarHeight) - marginY * 2.0'f32
    let padX = 2.0'f32
    let innerW = max(10.0'f32, badgeW - padX * 2.0'f32)
    let hoveredBadge = (app.hovered == elUsageBadge)
    let bgBadge = if hoveredBadge: ARGB(220, 26, 33, 50) else: ARGB(155, 17, 22, 34)
    let rimBadge = if hoveredBadge: ARGB(175, 148, 163, 184) else: ARGB(75, 58, 72, 102)
    fillRoundRect(g, badgeX, marginY, badgeW, badgeH, 6.0, bgBadge)
    strokeRoundRect(g, badgeX, marginY, badgeW, badgeH, 6.0, rimBadge, 1.0)

    let curCol1 = ARGB(205, 150, 164, 188) # Subtly greyed-out thin secondary info
    let curCol2 = ARGB(185, 138, 152, 176)
    let tokCol  = ARGB(175, 126, 140, 164)

    if nCur == 0:
      drawUsageThin(g, tokTxt, badgeX + padX, marginY + 3.0, innerW, badgeH - 6.0, 14.0, curCol1)
    elif nCur == 1:
      let rowH = (badgeH - 4.0) * 0.5'f32
      let c0 = formatCurrencyAmount(app.cfg, app.cfg.activeCurrencies[0], app.billingSnapshot.usd)
      drawUsageThin(g, c0, badgeX + padX, marginY + 2.0, innerW, rowH, 11.5, curCol1)
      drawUsageThin(g, tokTxt, badgeX + padX, marginY + 2.0 + rowH, innerW, rowH, 10.5, tokCol)
    else:
      let rowH = (badgeH - 4.0) / 3.0'f32
      let c0 = formatCurrencyAmount(app.cfg, app.cfg.activeCurrencies[0], app.billingSnapshot.usd)
      let c1 = formatCurrencyAmount(app.cfg, app.cfg.activeCurrencies[1], app.billingSnapshot.usd)
      drawUsageThin(g, c0, badgeX + padX, marginY + 2.0, innerW, rowH, 10.5, curCol1)
      drawUsageThin(g, c1, badgeX + padX, marginY + 2.0 + rowH, innerW, rowH, 10.5, curCol2)
      drawUsageThin(g, tokTxt, badgeX + padX, marginY + 2.0 + rowH * 2.0, innerW, rowH, 10.0, tokCol)

  drawMicIcon(g, cfloat(w - 28), 27.0, isLive, micMuted, app.connecting.load() or st == lsConnecting,
    app.hovered == elMic, micLvl, app.animPhase)

  # 2. Expanded Custom GDI+ Tabbed Drawer: ( Activity )  ( Settings )
  if app.drawerOpen and h > BarHeight + 30:
    var divPen: GpPen = nil
    if GdipCreatePen1(ARGB(90, 56, 70, 100), 1.0, UnitPixel, addr divPen) == 0:
      discard GdipDrawLine(g, divPen, 16.0, cfloat(BarHeight), cfloat(w - 16), cfloat(BarHeight))
      discard GdipDeletePen(divPen)

    # Outer pill track around ( Activity ) ( Settings )
    fillRoundRect(g, 16.0, 62.0, 208.0, 32.0, 16.0, ARGB(255, 11, 15, 24))
    strokeRoundRect(g, 16.0, 62.0, 208.0, 32.0, 16.0, ARGB(130, 44, 56, 84), 1.0)

    drawPillBtn(g, app.findElemRect(elTabActivity), "Activity",
      active = (app.activeTab == dtActivity), hovered = (app.hovered == elTabActivity))
    drawPillBtn(g, app.findElemRect(elTabSettings), "Settings",
      active = (app.activeTab == dtSettings), hovered = (app.hovered == elTabSettings),
      accentColor = ARGB(255, 167, 139, 250))

    # Top-right circle buttons: Connect, Pin, Collapse
    drawCircleBtn(g, app.findElemRect(elCircleConnect), active = isLive, danger = false,
      hovered = (app.hovered == elCircleConnect), glyph = if isLive: "●" else: "▶")
    drawCircleBtn(g, app.findElemRect(elCirclePin), active = app.alwaysOnTop, danger = false,
      hovered = (app.hovered == elCirclePin), glyph = "P")
    drawCircleBtn(g, app.findElemRect(elCircleCollapse), active = false, danger = false,
      hovered = (app.hovered == elCircleCollapse), glyph = "^")

    if app.activeTab == dtActivity:
      # Custom rounded quick-control pills
      let visOn = app.client != nil and app.client.visionOn.load()
      let ctrlOn = app.client != nil and app.client.autoState.enabled.load() and not app.client.autoState.emergencyStopped.load()
      let earlyOn = app.client != nil and app.client.earlyActionOn.load()

      drawPillBtn(g, app.findElemRect(elActVision), if visOn: "Vision ON" else: "Vision OFF",
        active = visOn, hovered = (app.hovered == elActVision))
      drawPillBtn(g, app.findElemRect(elActControl), if ctrlOn: "Control ON" else: "View Only",
        active = ctrlOn, hovered = (app.hovered == elActControl), accentColor = ARGB(255, 251, 146, 60))
      drawPillBtn(g, app.findElemRect(elActEarly), if earlyOn: "Early 2-3w" else: "Early OFF",
        active = earlyOn, hovered = (app.hovered == elActEarly), accentColor = ARGB(255, 167, 139, 250))
      drawPillBtn(g, app.findElemRect(elActFps), formatFps(app.cfg.fps) & " fps",
        active = true, hovered = (app.hovered == elActFps), accentColor = ARGB(255, 56, 189, 248))
      let monShort =
        if getEnv("SPACEFALL_DEMO_SANITIZE") == "1": "Monitor 2"
        elif app.watchMonitor.hardwareId.len > 0: app.watchMonitor.hardwareId
        else: app.watchMonitor.name
      drawPillBtn(g, app.findElemRect(elActMonitor), monShort,
        active = true, hovered = (app.hovered == elActMonitor), accentColor = ARGB(255, 45, 212, 191))
      drawCircleBtn(g, app.findElemRect(elActStop), active = false, danger = true,
        hovered = (app.hovered == elActStop), glyph = "■")

      # Rounded dark glass Activity feed card
      let feedTop = 142.0'f32
      let feedH = cfloat(h - 158)
      fillRoundRect(g, 18.0, feedTop, cfloat(w - 36), feedH, 14.0, ARGB(255, 10, 14, 23))
      strokeRoundRect(g, 18.0, feedTop, cfloat(w - 36), feedH, 14.0, ARGB(130, 40, 52, 78), 1.0)

      var items: seq[LogEntry]
      withLock(app.logLock):
        items = app.logs

      let rowH = 38.0'f32
      let maxVis = max(1, int((feedH - 16.0) / rowH))
      let endIdx = max(0, items.len - app.scrollOffset)
      let startIdx = max(0, endIdx - maxVis)

      if items.len == 0:
        drawTextGdip(g, "No activity yet — click the orb or mic to go live.",
          32.0, feedTop + 20.0, cfloat(w - 64), feedH - 40.0, 12.0, ARGB(255, 104, 120, 148),
          hAlign = StringAlignmentCenter, vAlign = StringAlignmentCenter)
      else:
        var y = feedTop + 10.0'f32
        for i in startIdx ..< endIdx:
          let e = items[i]
          let (tag, bgTag, fgTag, txtCol) = case e.kind
            of lkUser: ("YOU", ARGB(255, 18, 46, 68), ARGB(255, 56, 189, 248), ARGB(255, 228, 236, 248))
            of lkGemini: ("AI", ARGB(255, 38, 28, 68), ARGB(255, 167, 139, 250), ARGB(255, 242, 246, 255))
            of lkTool: ("ACT", ARGB(255, 62, 34, 18), ARGB(255, 251, 146, 60), ARGB(255, 254, 215, 170))
            of lkError: ("ERR", ARGB(255, 68, 18, 34), ARGB(255, 251, 113, 133), ARGB(255, 254, 205, 211))
            of lkSystem: ("SYS", ARGB(255, 24, 32, 48), ARGB(255, 148, 163, 184), ARGB(255, 166, 180, 204))
          fillRoundRect(g, 28.0, y + 3.0, 42.0, 18.0, 9.0, bgTag)
          drawTextGdip(g, tag, 28.0, y + 3.0, 42.0, 18.0, 9.5, fgTag, bold = true, hAlign = StringAlignmentCenter)
          drawTextGdip(g, e.ts, 76.0, y + 3.0, 56.0, 18.0, 9.5, ARGB(255, 96, 112, 140))
          drawTextGdip(g, e.text, 28.0, y + 20.0, cfloat(w - 56), 18.0, 11.5, txtCol)
          y += rowH

    else:
      # ---- Custom GDI+ Settings Tab (Full Rounded Rectangles, Pill & Circle Buttons) ----
      var stLine, cmdOut: string
      withLock(app.settingsLock):
        stLine = app.settingsStatus
        cmdOut = app.settingsCmdOut
      if getEnv("SPACEFALL_DEMO_SANITIZE") == "1":
        stLine = "Google: alex@example.com"
      elif stLine.len == 0:
        withLock(app.authLock):
          stLine = if app.auth.account.len > 0: "Google: " & app.auth.account else: "Sign in with Google or paste an API key"

      drawTextGdip(g, stLine, 20.0, 102.0, cfloat(w - 214), 28.0, 11.5, ARGB(255, 180, 198, 226))
      drawPillBtn(g, app.findElemRect(elSetSignIn),
        if app.settingsBusy.load(): "Working..." else: "Sign in Google",
        primary = true, hovered = (app.hovered == elSetSignIn))
      drawCircleBtn(g, app.findElemRect(elSetRefresh), active = false, danger = false,
        hovered = (app.hovered == elSetRefresh), glyph = "↻")

      # Auth Mode Segmented Pills
      drawPillBtn(g, app.findElemRect(elSetModeVertex), "Google Cloud / Vertex",
        active = (app.draftBackend == "vertex"), hovered = (app.hovered == elSetModeVertex))
      drawPillBtn(g, app.findElemRect(elSetModeApiKey), "Gemini API Key",
        active = (app.draftBackend == "apikey"), hovered = (app.hovered == elSetModeApiKey),
        accentColor = ARGB(255, 167, 139, 250))
      drawPillBtn(g, app.findElemRect(elSetModeLocal), "Local VLM ($0)",
        active = (app.draftBackend == "local"), hovered = (app.hovered == elSetModeLocal),
        accentColor = ARGB(255, 52, 211, 153))

      # Rounded Selector Rows
      drawSelectorRow(g, app.findElemRect(elSetOrg), "Organization", app.draftOrgLabel, app.hovered == elSetOrg)
      let billVal =
        if app.draftBillName.len > 0: app.draftBillName & " (" & app.draftBillId & ")"
        elif app.draftBillId.len > 0: app.draftBillId
        else: "(Select Billing Account)"
      drawSelectorRow(g, app.findElemRect(elSetBilling), "Billing Acct", billVal, app.hovered == elSetBilling)
      let projVal = if app.draftProject.len > 0: app.draftProject else: "(Select GCP Project)"
      drawSelectorRow(g, app.findElemRect(elSetProject), "Project ID", projVal, app.hovered == elSetProject)
      drawSelectorRow(g, app.findElemRect(elSetRegion), "Region", app.draftLocation, app.hovered == elSetRegion, labelW = 50.0)
      let micLabel =
        if getEnv("SPACEFALL_DEMO_SANITIZE") == "1": "Studio USB Mic"
        else: app.client.audioIn.getCurrentMicName(app.mics)
      drawSelectorRow(g, app.findElemRect(elSetMic), "Microphone", micLabel, app.hovered == elSetMic)

      # Inline rounded container for Setup Command or API Key Edit box
      let inputRight = if app.draftBackend == "apikey": cfloat(w - 18) else: cfloat(w - 96)
      fillRoundRect(g, 18.0, 320.0, inputRight - 18.0, 28.0, 12.0, ARGB(255, 19, 25, 40))
      strokeRoundRect(g, 18.0, 320.0, inputRight - 18.0, 28.0, 12.0, ARGB(255, 52, 66, 98), 1.0)
      if app.draftBackend != "apikey":
        drawPillBtn(g, app.findElemRect(elSetRunCmd), "Run", active = true,
          hovered = (app.hovered == elSetRunCmd), accentColor = ARGB(255, 251, 146, 60))

      # Compact rounded status/output card
      fillRoundRect(g, 18.0, 356.0, cfloat(w - 36), 42.0, 11.0, ARGB(255, 10, 14, 23))
      strokeRoundRect(g, 18.0, 356.0, cfloat(w - 36), 42.0, 11.0, ARGB(110, 40, 52, 78), 1.0)
      let outShown =
        if cmdOut.len > 0: cmdOut.replace("\r\n", " | ").replace("\n", " | ")
        elif app.draftBackend == "local": "Local llama.cpp VLM ($0 cost): enter endpoint URL above (e.g. http://127.0.0.1:8080) and Save & Apply."
        elif app.draftBackend == "apikey": "Paste your Gemini API key above, then click Save & Apply."
        else: "Click any rounded card to choose Billing/Project/Mic, Run command, then Save."
      drawTextGdip(g, outShown, 28.0, 358.0, cfloat(w - 56), 38.0, 10.5, ARGB(255, 152, 170, 200))

      # Footer: clean product version + rounded Save & Apply pill (no internal technical paths)
      drawTextGdip(g, BrandName & "  •  v" & BrandVersion,
        20.0, cfloat(h - 40), cfloat(w - 166), 26.0, 10.5, ARGB(255, 106, 122, 152))
      drawPillBtn(g, app.findElemRect(elSetSave), "Save & Apply", primary = true,
        hovered = (app.hovered == elSetSave))

  discard BitBlt(hdc, 0, 0, w, h, memDC, 0, 0, SRCCOPY)

# ---- Subclassed Borderless Edit Control ----

proc editSubclassProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if msg == WM_KEYDOWN:
    if wParam == uint64(VK_RETURN):
      if gApp != nil: gApp.submitInputText()
      return 0
    elif wParam == uint64(VK_ESCAPE):
      if gApp != nil and gApp.client != nil: gApp.client.emergencyStop()
      return 0
  elif msg == WM_CHAR and wParam == uint64(VK_RETURN):
    return 0
  elif msg == WM_RBUTTONUP:
    if gApp != nil and gApp.hwnd != nil:
      discard PostMessageW(gApp.hwnd, WM_RBUTTONUP, wParam, lParam)
    return 0

  let res =
    if gApp != nil and gApp.origEditProc != nil:
      CallWindowProcW(gApp.origEditProc, hwnd, msg, wParam, lParam)
    else:
      DefWindowProcW(hwnd, msg, wParam, lParam)

  if msg == WM_PAINT and gApp != nil and GetWindowTextLengthW(hwnd) == 0:
    let hdc = GetDC(hwnd)
    if hdc != nil:
      var rc: RECT
      discard GetClientRect(hwnd, addr rc)
      let oldFont = SelectObject(hdc, gApp.hEditFont)
      discard SetBkMode(hdc, TRANSPARENT)
      discard SetTextColor(hdc, RGB(112, 128, 158))
      let cueW = toWide(gApp.getPlaceholderCue())
      discard DrawTextW(hdc, addr cueW[0], INT(cueW.len - 1), addr rc, DT_LEFT or DT_VCENTER or DT_SINGLELINE)
      discard SelectObject(hdc, oldFont)
      discard ReleaseDC(hwnd, hdc)
  return res

# ---- Settings Inline Popup Pickers (Triggered by Clicking Rounded Selector Cards) ----

proc showSettingsPicker(app: AppUi, which: UiElemId) =
  let hMenu = CreatePopupMenu()
  if hMenu == nil: return
  defer: discard DestroyMenu(hMenu)

  proc addOpt(id: uint64, label: string, checked = false) =
    let w = toWide(label)
    discard AppendMenuW(hMenu, MF_STRING or (if checked: MF_CHECKED else: 0'u32), id, addr w[0])

  case which
  of elSetOrg:
    addOpt(PickOrgBase, "(Personal / No Organization)", app.draftOrgId.len == 0)
    withLock(app.settingsLock):
      for i, o in app.orgs:
        addOpt(PickOrgBase + uint64(i + 1), o.name & " (" & o.id & ")", o.id == app.draftOrgId)
  of elSetBilling:
    var count = 0
    withLock(app.settingsLock):
      count = app.billings.len
      for i, b in app.billings:
        let tag = if b.open: " [OPEN]" else: " [CLOSED]"
        addOpt(PickBillBase + uint64(i), b.name & " (" & b.id & ")" & tag, b.id == app.draftBillId)
    if count == 0:
      addOpt(0, "(No billing accounts found — click Sign in Google or Refresh)")
  of elSetProject:
    var count = 0
    withLock(app.settingsLock):
      count = app.projects.len
      for i, p in app.projects:
        addOpt(PickProjBase + uint64(i), p.id & " — " & p.name, p.id == app.draftProject)
    if count == 0:
      addOpt(0, "(No projects loaded — click Refresh)")
  of elSetRegion:
    for i, r in RegionPresets:
      addOpt(PickRegionBase + uint64(i), r, r == app.draftLocation)
  of elSetMic:
    app.mics = enumerateMicrophones()
    let curId = app.client.audioIn.getDeviceId()
    let defLbl = if app.mics.len > 0: "System Default (" & app.mics[0].name & ")" else: "System Default"
    addOpt(MenuMicDefault, defLbl, curId == WAVE_MAPPER)
    for i, m in app.mics:
      addOpt(MenuMicBase + uint64(i), m.name, curId == m.id)
  else:
    return

  var pt: POINT
  discard GetCursorPos(addr pt)
  discard SetForegroundWindow(app.hwnd)
  let cmd = uint64(TrackPopupMenu(hMenu, TPM_RIGHTBUTTON or TPM_RETURNCMD or TPM_NONOTIFY, pt.x, pt.y, 0, app.hwnd, nil))
  if cmd == 0: return

  if cmd == PickOrgBase:
    app.draftOrgId = ""
    app.draftOrgLabel = "(Personal / No Organization)"
  elif cmd > PickOrgBase and cmd < PickBillBase:
    let idx = int(cmd - PickOrgBase - 1)
    withLock(app.settingsLock):
      if idx >= 0 and idx < app.orgs.len:
        app.draftOrgId = app.orgs[idx].id
        app.draftOrgLabel = app.orgs[idx].name & " (" & app.orgs[idx].id & ")"
  elif cmd >= PickBillBase and cmd < PickProjBase:
    let idx = int(cmd - PickBillBase)
    withLock(app.settingsLock):
      if idx >= 0 and idx < app.billings.len:
        app.draftBillId = app.billings[idx].id
        app.draftBillName = app.billings[idx].name
    app.draftCmd = app.buildDraftCommand()
    app.syncSettingsEditBox()
  elif cmd >= PickProjBase and cmd < PickRegionBase:
    let idx = int(cmd - PickProjBase)
    withLock(app.settingsLock):
      if idx >= 0 and idx < app.projects.len:
        app.draftProject = app.projects[idx].id
    app.draftCmd = app.buildDraftCommand()
    app.syncSettingsEditBox()
  elif cmd >= PickRegionBase and cmd < PickRegionBase + uint64(RegionPresets.len):
    app.draftLocation = RegionPresets[int(cmd - PickRegionBase)]
    app.draftCmd = app.buildDraftCommand()
    app.syncSettingsEditBox()
  elif cmd == MenuMicDefault:
    app.client.audioIn.selectDevice(WAVE_MAPPER)
    app.cfg.micName = ""
    app.persistHudState()
  elif cmd >= MenuMicBase and cmd < MenuMicBase + uint64(app.mics.len):
    let chosen = app.mics[int(cmd - MenuMicBase)]
    app.client.audioIn.selectDevice(chosen.id)
    app.cfg.micName = chosen.name
    app.persistHudState()

  discard InvalidateRect(app.hwnd, nil, 0)

# ---- Right-Click Context Menu ----

proc showContextMenu(app: AppUi) =
  let hMenu = CreatePopupMenu()
  if hMenu == nil: return
  defer: discard DestroyMenu(hMenu)

  app.mics = enumerateMicrophones()
  app.refreshBillingSnapshot()
  if app.showUsageBadge:
    discard InvalidateRect(app.hwnd, nil, 0)

  let isLive = app.client != nil and app.client.running.load()
  let micMuted = app.client != nil and app.client.audioIn.isMuted()
  let visOn = app.client != nil and app.client.visionOn.load()
  let ctrlOn = app.client != nil and app.client.autoState.enabled.load() and not app.client.autoState.emergencyStopped.load()
  let idleOn = app.client != nil and app.client.idleNarrationOn.load()
  let earlyOn = app.client != nil and app.client.earlyActionOn.load()

  proc addItem(menu: HMENU, id: uint64, label: string, checked = false, disabled = false) =
    let w = toWide(label)
    var flags = MF_STRING
    if checked: flags = flags or MF_CHECKED
    if disabled: flags = flags or MF_GRAYED or MF_DISABLED
    discard AppendMenuW(menu, flags, id, addr w[0])

  addItem(hMenu, MenuConnect, if isLive: "Disconnect Live" else: "Connect Gemini Live")
  addItem(hMenu, MenuMic, if micMuted: "Unmute Mic (Ctrl+Alt+Space)" else: "Mute Mic (Ctrl+Alt+Space)", not micMuted)
  discard AppendMenuW(hMenu, MF_SEPARATOR, 0, nil)
  addItem(hMenu, MenuVision, "Screen Vision", visOn)

  let hFpsSub = CreatePopupMenu()
  if hFpsSub != nil:
    for i, f in FpsPresets:
      let lbl =
        if f < 0.99: formatFps(f) & " fps (1 frame / 5s)"
        elif abs(f - 1.0) < 0.01: "1 fps (Default)"
        else: formatFps(f) & " fps"
      addItem(hFpsSub, MenuFpsBase + uint64(i), lbl, abs(app.cfg.fps - f) < 0.05)
    let fpsW = toWide("Broadcast FPS: " & formatFps(app.cfg.fps) & " fps")
    discard AppendMenuW(hMenu, MF_POPUP or MF_STRING, cast[uint64](hFpsSub), addr fpsW[0])

  addItem(hMenu, MenuControl, "Desktop Control (Click / Type)", ctrlOn)
  addItem(hMenu, MenuIdleSpeak, "Idle Screen Commentary", idleOn)
  addItem(hMenu, MenuEarlyAction, "Early Action (2-3 Words / 1s)", earlyOn)
  let dbgOn = app.client != nil and app.client.debugMode.load()
  addItem(hMenu, MenuDebugMode, "Debug Mode (Show Capture ROI & Actions)", dbgOn)
  addItem(hMenu, MenuClearAnnots, "Clear Desktop Annotations")

  # Microphone submenu directly above Watch monitor list
  let hMicSub = CreatePopupMenu()
  if hMicSub != nil:
    let curDevId = app.client.audioIn.getDeviceId()
    let defLbl = if app.mics.len > 0: "System Default (" & app.mics[0].name & ")" else: "System Default"
    addItem(hMicSub, MenuMicDefault, defLbl, curDevId == WAVE_MAPPER)
    if app.mics.len > 0:
      discard AppendMenuW(hMicSub, MF_SEPARATOR, 0, nil)
      for i, m in app.mics:
        addItem(hMicSub, MenuMicBase + uint64(i), m.name, curDevId == m.id)
    let curMicW = toWide("Microphone: " & app.client.audioIn.getCurrentMicName(app.mics))
    discard AppendMenuW(hMenu, MF_POPUP or MF_STRING, cast[uint64](hMicSub), addr curMicW[0])

  discard AppendMenuW(hMenu, MF_SEPARATOR, 0, nil)
  for i, m in app.monitors:
    let primaryTag = if m.isPrimary: " [Primary]" else: ""
    let label = "Watch: " & m.displayName & " (" & $m.bounds.width & "x" & $m.bounds.height & ")" & primaryTag
    addItem(hMenu, MenuWatchMonBase + uint64(i), label, m.name == app.watchMonitor.name)

  # Billing submenu with Currencies -> Recent + Other currencies
  discard AppendMenuW(hMenu, MF_SEPARATOR, 0, nil)
  let hBillSub = CreatePopupMenu()
  if hBillSub != nil:
    let snap = app.billingSnapshot
    let acctDisp =
      if app.cfg.backend == "apikey": "Mode: Gemini API Key"
      elif app.cfg.billingAccountName.len > 0: "Account: " & app.cfg.billingAccountName & " (" & app.cfg.billingAccountId & ")"
      elif app.cfg.billingAccountId.len > 0: "Account: " & app.cfg.billingAccountId
      else: "Account: Not configured"
    addItem(hBillSub, 0, acctDisp, disabled = true)
    addItem(hBillSub, 0, "Tokens: " & $snap.totalTokens & "  (In: " & $snap.inputTokens & " / Out: " & $snap.outputTokens & ")", disabled = true)

    var costParts: seq[string] = @[]
    for code in app.cfg.activeCurrencies:
      costParts.add(code & " " & formatCurrencyAmount(app.cfg, code, snap.usd))
    if costParts.len == 0:
      costParts.add("No currency selected (tokens only)")
    addItem(hBillSub, 0, "Est. Cost: " & costParts.join("  |  "), disabled = true)
    addItem(hBillSub, 0, "Rate: $" & formatFloat(app.cfg.inputUsdPer1M, ffDecimal, 2) & "/1M in, $" &
      formatFloat(app.cfg.outputUsdPer1M, ffDecimal, 2) & "/1M out", disabled = true)
    discard AppendMenuW(hBillSub, MF_SEPARATOR, 0, nil)

    let hCurrSub = CreatePopupMenu()
    if hCurrSub != nil:
      for rCode in app.cfg.recentCurrencies:
        for idx, cd in AllCurrencies:
          if cd.code == rCode:
            addItem(hCurrSub, MenuCurrBase + uint64(idx), cd.code & " (" & cd.symbol.strip() & ") — " & cd.name, cd.code in app.cfg.activeCurrencies)
            break
      discard AppendMenuW(hCurrSub, MF_SEPARATOR, 0, nil)
      let hOtherCurr = CreatePopupMenu()
      if hOtherCurr != nil:
        for idx, cd in AllCurrencies:
          if cd.code notin app.cfg.recentCurrencies:
            addItem(hOtherCurr, MenuCurrBase + uint64(idx), cd.code & " (" & cd.symbol.strip() & ") — " & cd.name, cd.code in app.cfg.activeCurrencies)
        let otherW = toWide("Other currencies")
        discard AppendMenuW(hCurrSub, MF_POPUP or MF_STRING, cast[uint64](hOtherCurr), addr otherW[0])
      let currLabel = "Currencies (" & $app.cfg.activeCurrencies.len & "/2): " &
                      (if app.cfg.activeCurrencies.len > 0: app.cfg.activeCurrencies.join(", ") else: "None")
      let currW = toWide(currLabel)
      discard AppendMenuW(hBillSub, MF_POPUP or MF_STRING, cast[uint64](hCurrSub), addr currW[0])

    addItem(hBillSub, MenuChangeBilling, "Change Billing Account / Setup...")
    addItem(hBillSub, MenuToggleUsageBadge, "Show Usage Beside Mic", app.showUsageBadge)
    addItem(hBillSub, MenuResetUsage, "Reset Session Usage")

    var billTitle = "Billing: " & formatCompactTokens(snap.totalTokens) & " tok"
    for code in app.cfg.activeCurrencies:
      billTitle.add(" | " & formatCurrencyAmount(app.cfg, code, snap.usd))
    let billW = toWide(billTitle)
    discard AppendMenuW(hMenu, MF_POPUP or MF_STRING, cast[uint64](hBillSub), addr billW[0])

  discard AppendMenuW(hMenu, MF_SEPARATOR, 0, nil)
  addItem(hMenu, MenuDrawer, "Show Activity / Settings Drawer", app.drawerOpen)
  addItem(hMenu, MenuPin, "Always on Top", app.alwaysOnTop)
  addItem(hMenu, MenuStop, "Emergency Stop (Ctrl+Shift+X)")
  discard AppendMenuW(hMenu, MF_SEPARATOR, 0, nil)
  addItem(hMenu, MenuExit, "Exit Spacefall")

  var pt: POINT
  discard GetCursorPos(addr pt)
  discard SetForegroundWindow(app.hwnd)
  let cmd = uint64(TrackPopupMenu(hMenu, TPM_RIGHTBUTTON or TPM_RETURNCMD or TPM_NONOTIFY, pt.x, pt.y, 0, app.hwnd, nil))

  case cmd
  of MenuConnect: app.toggleConnect()
  of MenuMic:
    let nextMuted = not app.client.audioIn.isMuted()
    app.client.audioIn.setMuted(nextMuted)
    app.persistHudState()
    app.appendLog(lkSystem, if nextMuted: "Mic muted" else: "Mic live")
  of MenuVision:
    let nextVis = not app.client.visionOn.load()
    app.client.visionOn.store(nextVis)
    app.persistHudState()
    app.appendLog(lkSystem, if nextVis: "Screen vision ON" else: "Screen vision OFF")
  of MenuControl:
    if ctrlOn:
      app.client.autoState.enabled.store(false)
      app.appendLog(lkSystem, "Desktop control paused (View-Only)")
    else:
      app.client.resumeControl()
    app.persistHudState()
  of MenuIdleSpeak:
    let nextIdle = not app.client.idleNarrationOn.load()
    app.client.idleNarrationOn.store(nextIdle)
    app.cfg.idleCommentarySec = if nextIdle: (if app.cfg.idleCommentarySec > 0: app.cfg.idleCommentarySec else: 12) else: 0
    app.persistHudState()
    app.appendLog(lkSystem, if nextIdle: "Idle screen commentary ON" else: "Idle screen commentary OFF")
  of MenuEarlyAction:
    let nextEarly = not app.client.earlyActionOn.load()
    app.client.earlyActionOn.store(nextEarly)
    app.persistHudState()
    app.appendLog(lkSystem, if nextEarly: "Early incremental action ON (2-3 words / 1s)" else: "Early incremental action OFF")
  of MenuDebugMode:
    let nextDbg = not app.client.debugMode.load()
    app.client.debugMode.store(nextDbg)
    app.cfg.debugMode = nextDbg
    app.persistHudState()
    if nextDbg:
      let roi = app.watchMonitor.bounds
      let dstW = if roi.width > app.cfg.maxWidth and app.cfg.maxWidth > 0: int32(app.cfg.maxWidth) else: roi.width
      let dstH = if roi.width > 0: max(1'i32, int32((int64(roi.height) * int64(dstW)) div int64(roi.width))) else: roi.height
      if app.annotMgr != nil:
        app.annotMgr.showCaptureRoi(roi, "DEBUG ROI: " & $roi.width & "x" & $roi.height & " -> " & $dstW & "x" & $dstH & " JPEG", 4000)
      app.appendLog(lkSystem, "Debug Mode ON (showing rectangular capture ROI & tool actions)")
    else:
      if app.annotMgr != nil:
        app.annotMgr.clearCaptureRoi()
      app.appendLog(lkSystem, "Debug Mode OFF (hiding capture ROI & tool progress)")
  of MenuClearAnnots:
    if app.annotMgr != nil:
      app.annotMgr.clearAll()
      app.annotMgr.clearCaptureRoi()
    app.appendLog(lkSystem, "Desktop annotations cleared.")
  of MenuMicDefault:
    app.client.audioIn.selectDevice(WAVE_MAPPER)
    app.cfg.micName = ""
    app.persistHudState()
    app.appendLog(lkSystem, "Mic switched to " & app.client.audioIn.getCurrentMicName(app.mics))
  of MenuChangeBilling:
    app.openDrawerToTab(dtSettings)
  of MenuToggleUsageBadge:
    app.showUsageBadge = not app.showUsageBadge
    app.persistHudState()
    app.refreshBillingSnapshot()
    var rc: RECT
    discard GetClientRect(app.hwnd, addr rc)
    app.updateLayout(rc.width, rc.height)
  of MenuResetUsage:
    app.client.resetUsage()
    app.refreshBillingSnapshot()
    app.appendLog(lkSystem, "Session billing usage reset.")
  of MenuDrawer:
    app.toggleDrawer()
  of MenuPin:
    app.alwaysOnTop = not app.alwaysOnTop
    let insertAfter = if app.alwaysOnTop: HWND_TOPMOST else: HWND_NOTOPMOST
    discard SetWindowPos(app.hwnd, insertAfter, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE)
    app.persistHudState()
  of MenuStop:
    app.client.emergencyStop()
  of MenuExit:
    discard PostMessageW(app.hwnd, WM_CLOSE, 0, 0)
  else:
    if cmd >= MenuWatchMonBase and cmd < MenuWatchMonBase + uint64(app.monitors.len):
      app.selectWatchMonitor(int(cmd - MenuWatchMonBase))
    elif cmd >= MenuMicBase and cmd < MenuMicBase + uint64(app.mics.len):
      let chosen = app.mics[int(cmd - MenuMicBase)]
      app.client.audioIn.selectDevice(chosen.id)
      app.cfg.micName = chosen.name
      app.persistHudState()
      app.appendLog(lkSystem, "Mic switched to " & chosen.name)
    elif cmd >= MenuFpsBase and cmd < MenuFpsBase + uint64(FpsPresets.len):
      let chosenFps = FpsPresets[int(cmd - MenuFpsBase)]
      app.cfg.fps = chosenFps
      app.client.setFps(chosenFps)
      saveConfig(app.cfg)
      app.appendLog(lkSystem, "Broadcast FPS set to " & formatFps(chosenFps) & " fps")
    elif cmd >= MenuCurrBase and cmd < MenuCurrBase + uint64(AllCurrencies.len):
      let chosenCurr = AllCurrencies[int(cmd - MenuCurrBase)]
      app.toggleCurrencySelection(chosenCurr.code)
      var rc: RECT
      discard GetClientRect(app.hwnd, addr rc)
      app.updateLayout(rc.width, rc.height)

  discard InvalidateRect(app.hwnd, nil, 0)
  if app.hEdit != nil:
    discard InvalidateRect(app.hEdit, nil, 1)

# ---- Click Dispatch for Custom GDI+ Drawer Controls ----

proc handleElemClick(app: AppUi, id: UiElemId) =
  case id
  of elUsageBadge:
    if app.drawerOpen and app.activeTab == dtSettings:
      app.toggleDrawer()
    else:
      app.openDrawerToTab(dtSettings)
  of elTabActivity:
    app.openDrawerToTab(dtActivity)
  of elTabSettings:
    app.openDrawerToTab(dtSettings)
  of elCircleConnect:
    app.toggleConnect()
  of elCirclePin:
    app.alwaysOnTop = not app.alwaysOnTop
    let insertAfter = if app.alwaysOnTop: HWND_TOPMOST else: HWND_NOTOPMOST
    discard SetWindowPos(app.hwnd, insertAfter, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE)
    app.persistHudState()
  of elCircleCollapse:
    app.toggleDrawer()
  of elActVision:
    let nextVis = not app.client.visionOn.load()
    app.client.visionOn.store(nextVis)
    app.persistHudState()
    app.appendLog(lkSystem, if nextVis: "Screen vision ON" else: "Screen vision OFF")
  of elActControl:
    let onNow = app.client.autoState.enabled.load() and not app.client.autoState.emergencyStopped.load()
    if onNow:
      app.client.autoState.enabled.store(false)
      app.appendLog(lkSystem, "Desktop control paused (View-Only)")
    else:
      app.client.resumeControl()
    app.persistHudState()
  of elActEarly:
    let nextEarly = not app.client.earlyActionOn.load()
    app.client.earlyActionOn.store(nextEarly)
    app.persistHudState()
    app.appendLog(lkSystem, if nextEarly: "Early incremental action ON (2-3 words / 1s)" else: "Early incremental action OFF")
  of elActFps:
    var idx = 1
    for i, f in FpsPresets:
      if abs(app.cfg.fps - f) < 0.05:
        idx = (i + 1) mod FpsPresets.len
        break
    let nextFps = FpsPresets[idx]
    app.cfg.fps = nextFps
    app.client.setFps(nextFps)
    saveConfig(app.cfg)
    app.appendLog(lkSystem, "Broadcast FPS set to " & formatFps(nextFps) & " fps")
  of elActMonitor:
    app.switchWatchMonitor()
  of elActStop:
    app.client.emergencyStop()
  of elSetSignIn:
    app.startSettingsWorker(1)
  of elSetRefresh:
    app.startSettingsWorker(0)
  of elSetModeVertex:
    if app.draftBackend != "vertex":
      if app.draftBackend == "apikey": app.draftApiKey = getEditText(app.hSettingsEdit)
      elif app.draftBackend == "local": app.cfg.localUrl = getEditText(app.hSettingsEdit)
      app.draftBackend = "vertex"
      app.syncSettingsEditBox()
      var cr: RECT
      discard GetClientRect(app.hwnd, addr cr)
      app.updateLayout(cr.width, cr.height)
  of elSetModeApiKey:
    if app.draftBackend != "apikey":
      if app.draftBackend == "vertex": app.draftCmd = getEditText(app.hSettingsEdit)
      elif app.draftBackend == "local": app.cfg.localUrl = getEditText(app.hSettingsEdit)
      app.draftBackend = "apikey"
      app.syncSettingsEditBox()
      var cr: RECT
      discard GetClientRect(app.hwnd, addr cr)
      app.updateLayout(cr.width, cr.height)
  of elSetModeLocal:
    if app.draftBackend != "local":
      if app.draftBackend == "vertex": app.draftCmd = getEditText(app.hSettingsEdit)
      elif app.draftBackend == "apikey": app.draftApiKey = getEditText(app.hSettingsEdit)
      app.draftBackend = "local"
      app.syncSettingsEditBox()
      var cr: RECT
      discard GetClientRect(app.hwnd, addr cr)
      app.updateLayout(cr.width, cr.height)
  of elSetOrg, elSetBilling, elSetProject, elSetRegion, elSetMic:
    app.showSettingsPicker(id)
  of elSetRunCmd:
    let cmdStr = getEditText(app.hSettingsEdit)
    app.draftCmd = cmdStr
    withLock(app.settingsLock):
      app.settingsPendingCmd = cmdStr
    app.startSettingsWorker(2)
  of elSetSave:
    app.applyDraftSettings()
  else:
    discard
  discard InvalidateRect(app.hwnd, nil, 0)

# ---- Main Window Procedure ----

proc hitTestElem(app: AppUi, x, y: int32): UiElemId =
  for e in app.hitElems:
    if ptInRect(e.rect, x, y):
      return e.id
  return elNone

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if gApp == nil:
    return DefWindowProcW(hwnd, msg, wParam, lParam)

  case msg
  of WM_ERASEBKGND:
    return 1

  of WM_SIZE:
    var rc: RECT
    discard GetClientRect(hwnd, addr rc)
    gApp.updateLayout(rc.width, rc.height)
    discard InvalidateRect(hwnd, nil, 0)
    return 0

  of WM_NCHITTEST:
    let sx = int32(int16(lParam and 0xFFFF))
    let sy = int32(int16((lParam shr 16) and 0xFFFF))
    var pt = POINT(x: sx, y: sy)
    discard ScreenToClient(hwnd, addr pt)
    if gApp.hitTestElem(pt.x, pt.y) != elNone:
      return HTCLIENT
    if pt.y <= BarHeight:
      return HTCAPTION
    if gApp.drawerOpen and pt.y <= 98:
      return HTCAPTION
    return HTCLIENT

  of WM_MOUSEMOVE:
    let mx = int32(int16(lParam and 0xFFFF))
    let my = int32(int16((lParam shr 16) and 0xFFFF))
    if gApp.draggingIcon:
      if abs(mx - gApp.dragStartPt.x) > 4 or abs(my - gApp.dragStartPt.y) > 4:
        gApp.draggingIcon = false
        DragWindowMove(hwnd)
        return 0
    let hit = gApp.hitTestElem(mx, my)
    if hit != gApp.hovered:
      gApp.hovered = hit
      discard InvalidateRect(hwnd, nil, 0)
    discard SetCursor(LoadCursorW(nil, if hit != elNone: IDC_HAND else: IDC_ARROW))
    return 0

  of WM_LBUTTONDOWN:
    let mx = int32(int16(lParam and 0xFFFF))
    let my = int32(int16((lParam shr 16) and 0xFFFF))
    let hit = gApp.hitTestElem(mx, my)
    if hit == elIcon:
      gApp.draggingIcon = true
      gApp.dragStartPt = POINT(x: mx, y: my)
      return 0
    elif hit == elMic:
      if gApp.client.running.load():
        let nextMuted = not gApp.client.audioIn.isMuted()
        gApp.client.audioIn.setMuted(nextMuted)
        gApp.persistHudState()
        gApp.appendLog(lkSystem, if nextMuted: "Mic muted" else: "Mic live")
      else:
        gApp.client.audioIn.setMuted(false)
        gApp.startConnect()
      discard InvalidateRect(hwnd, nil, 0)
      if gApp.hEdit != nil:
        discard InvalidateRect(gApp.hEdit, nil, 1)
      return 0
    elif hit != elNone:
      gApp.handleElemClick(hit)
      return 0
    return 0

  of WM_LBUTTONUP:
    if gApp.draggingIcon:
      gApp.draggingIcon = false
      gApp.toggleConnect()
      return 0
    return 0

  of WM_LBUTTONDBLCLK:
    let mx = int32(int16(lParam and 0xFFFF))
    let my = int32(int16((lParam shr 16) and 0xFFFF))
    if ptInRect(gApp.iconRect, mx, my):
      gApp.draggingIcon = false
      gApp.toggleDrawer()
      return 0
    return 0

  of WM_MOUSEWHEEL:
    if gApp.drawerOpen and gApp.activeTab == dtActivity:
      let delta = int16((wParam shr 16) and 0xFFFF)
      withLock(gApp.logLock):
        if delta > 0:
          gApp.scrollOffset = min(max(0, gApp.logs.len - 1), gApp.scrollOffset + 2)
        else:
          gApp.scrollOffset = max(0, gApp.scrollOffset - 2)
      discard InvalidateRect(hwnd, nil, 0)
    return 0

  of WM_RBUTTONUP:
    gApp.showContextMenu()
    return 0

  of WM_CTLCOLOREDIT:
    let editDc = cast[HDC](wParam)
    let ctrlHwnd = cast[HWND](lParam)
    if ctrlHwnd == gApp.hSettingsEdit:
      discard SetTextColor(editDc, RGB(230, 240, 255))
      discard SetBkColor(editDc, RGB(19, 25, 40))
      return cast[LRESULT](gApp.hSetEditBrush)
    discard SetTextColor(editDc, RGB(240, 245, 255))
    discard SetBkColor(editDc, RGB(14, 18, 28))
    return cast[LRESULT](gApp.hEditBrush)

  of WM_TIMER:
    if wParam == TimerAnimId:
      gApp.animPhase += 0.11'f32
      if gApp.animPhase > 6.28318'f32:
        gApp.animPhase -= 6.28318'f32
      if gApp.client != nil and gApp.client.running.load() and
         gApp.client.autoState.enabled.load() and not gApp.client.autoState.emergencyStopped.load():
        if (GetAsyncKeyState(INT(VK_ESCAPE)) and 0x8000'i16) != 0 and gApp.client.getState() == lsActing:
          gApp.client.emergencyStop()
      if gApp.monitorNoticeText.len > 0 and uiNowMs() >= gApp.monitorNoticeUntilMs:
        gApp.monitorNoticeText = ""
        if gApp.hEdit != nil and GetWindowTextLengthW(gApp.hEdit) == 0:
          discard InvalidateRect(gApp.hEdit, nil, 1)
      var expiredUser = false
      withLock(gApp.logLock):
        if gApp.lastUserText.len > 0 and uiNowMs() >= gApp.lastUserTextUntilMs:
          gApp.lastUserText = ""
          expiredUser = true
      if expiredUser and gApp.hEdit != nil and GetWindowTextLengthW(gApp.hEdit) == 0:
        discard InvalidateRect(gApp.hEdit, nil, 1)
      discard InvalidateRect(hwnd, nil, 0)
    elif wParam == TimerBillingId:
      gApp.refreshBillingSnapshot()
      if gApp.showUsageBadge:
        discard InvalidateRect(hwnd, nil, 0)
    return 0

  of WM_HOTKEY:
    if int32(wParam) == HotkeyStopId:
      gApp.client.emergencyStop()
    elif int32(wParam) == HotkeyMicId:
      if gApp.client.running.load():
        let nextMuted = not gApp.client.audioIn.isMuted()
        gApp.client.audioIn.setMuted(nextMuted)
        gApp.persistHudState()
      else:
        gApp.startConnect()
    elif int32(wParam) == HotkeyMonId:
      gApp.switchWatchMonitor()
    discard InvalidateRect(hwnd, nil, 0)
    return 0

  of WM_KEYDOWN:
    if wParam == uint64(VK_ESCAPE):
      gApp.client.emergencyStop()
    return 0

  of WM_APP_UPDATE:
    discard InvalidateRect(hwnd, nil, 0)
    if gApp.hEdit != nil and GetWindowTextLengthW(gApp.hEdit) == 0:
      discard InvalidateRect(gApp.hEdit, nil, 1)
    return 0

  of WM_APP_ONBOARD:
    gApp.openDrawerToTab(dtSettings)
    return 0

  of WM_APP_DEMO_ANNOTATE:
    if gApp.annotMgr != nil:
      gApp.annotMgr.clearAll()
      gApp.annotMgr.addBox(120, 180, 310, 190, "Spacefall: Highlighted Target Region", "teal", 8000)
      gApp.annotMgr.addArrow(580, 260, 445, 275, "Click or drag directly here", "cyan", 8000)
      gApp.annotMgr.addCircle(720, 440, 52, "Active Focus Ring", "amber", 8000)
      gApp.annotMgr.addText(500, 110, "Spacefall v0.3.0 — Live Skydive Desktop Annotations", "violet", 8000)
    return 0

  of WM_APP_SETTINGS_LOADED:
    if wParam == 2'u64:
      # Setup command finished running: apply updated project/region/billing and reset Vertex AI cleanly
      gApp.applyDraftSettings(preserveCmdOut = true)
    elif wParam == 1'u64:
      # Auto-populate first open billing account & active project if draft is empty
      withLock(gApp.settingsLock):
        if gApp.draftBillId.len == 0:
          for b in gApp.billings:
            if b.open:
              gApp.draftBillId = b.id
              gApp.draftBillName = b.name
              break
          if gApp.draftBillId.len == 0 and gApp.billings.len > 0:
            gApp.draftBillId = gApp.billings[0].id
            gApp.draftBillName = gApp.billings[0].name
        if gApp.draftProject.len == 0 and gApp.auth.project.len > 0:
          gApp.draftProject = gApp.auth.project
        elif gApp.draftProject.len == 0 and gApp.projects.len > 0:
          gApp.draftProject = gApp.projects[0].id
      gApp.draftCmd = gApp.buildDraftCommand()
      gApp.syncSettingsEditBox()
    discard InvalidateRect(hwnd, nil, 0)
    return 0

  of WM_PAINT:
    var ps: PAINTSTRUCT
    let hdc = BeginPaint(hwnd, addr ps)
    var rc: RECT
    discard GetClientRect(hwnd, addr rc)
    gApp.paintWindow(hdc, rc.width, rc.height)
    discard EndPaint(hwnd, addr ps)
    return 0

  of WM_EXITSIZEMOVE:
    gApp.persistHudState()
    return 0

  of WM_CLOSE:
    gApp.persistHudState()
    discard KillTimer(hwnd, TimerAnimId)
    discard KillTimer(hwnd, TimerBillingId)
    discard UnregisterHotKey(hwnd, HotkeyStopId)
    discard UnregisterHotKey(hwnd, HotkeyMicId)
    discard UnregisterHotKey(hwnd, HotkeyMonId)
    if gApp.hOverlay != nil:
      discard KillTimer(gApp.hOverlay, TimerOverlayId)
      discard DestroyWindow(gApp.hOverlay)
      gApp.hOverlay = nil
    if gApp.annotMgr != nil:
      gApp.annotMgr.destroyOverlay()
    if gApp.client != nil:
      gApp.client.disconnect()
    if gApp.connectThreadActive:
      joinThread(gApp.connectThread)
      gApp.connectThreadActive = false
    if gApp.disconnectThreadActive:
      joinThread(gApp.disconnectThread)
      gApp.disconnectThreadActive = false
    if gApp.authInitActive:
      joinThread(gApp.authInitThread)
      gApp.authInitActive = false
    if gApp.settingsThreadActive:
      joinThread(gApp.settingsThread)
      gApp.settingsThreadActive = false
    discard DestroyWindow(hwnd)
    return 0

  of WM_DESTROY:
    PostQuitMessage(0)
    return 0

  else:
    return DefWindowProcW(hwnd, msg, wParam, lParam)

# ---- Entrypoint Runner ----

proc runSpacefallUi*() =
  enablePerMonitorDpiAwareness()

  let app = AppUi()
  gApp = app
  initLock(app.logLock)
  initLock(app.authLock)
  initLock(app.settingsLock)
  app.connecting.store(false)
  app.disconnecting.store(false)
  app.settingsBusy.store(false)
  app.activeTab = dtActivity

  var gpIn = GdiplusStartupInput(GdiplusVersion: 1)
  discard GdiplusStartup(addr app.gpToken, addr gpIn, nil)
  defer:
    if app.gpToken != 0:
      GdiplusShutdown(app.gpToken)

  app.cfg = loadConfig()
  app.auth.gcloudBin = findGCloudBin()
  app.alwaysOnTop = app.cfg.alwaysOnTop
  # Always start collapsed as the minimal single-bar HUD by default
  # (only auto-expand on first-run onboarding or when SPACEFALL_OPEN_DRAWER=1 is set).
  app.drawerOpen = (getEnv("SPACEFALL_OPEN_DRAWER", "") == "1")
  app.showUsageBadge = app.cfg.showUsageBesideMic

  app.monitors = enumerateMonitors()
  app.hudMonitor = getSecondaryMonitor(app.monitors)
  var matchedMon = false
  if app.cfg.watchMonitorName.len > 0:
    let wanted = app.cfg.watchMonitorName.toLowerAscii()
    for m in app.monitors:
      if m.hardwareId.toLowerAscii() == wanted or m.name.toLowerAscii() == wanted or m.displayName.toLowerAscii() == wanted:
        app.watchMonitor = m
        matchedMon = true
        break
  if not matchedMon:
    app.watchMonitor = if app.cfg.watchMonitor == "secondary": getSecondaryMonitor(app.monitors) else: getPrimaryMonitor(app.monitors)

  app.annotMgr = initAnnotationOverlay(app.watchMonitor.bounds)
  let onLogCb: UiNotifyCallback = proc(kind: LogKind, msg: string) {.gcsafe.} =
    app.appendLog(kind, msg)
  app.client = newGeminiLiveClient(app.cfg, app.auth, app.watchMonitor.bounds, app.annotMgr, onLogCb)

  app.mics = enumerateMicrophones()
  if app.cfg.micName.len > 0:
    for m in app.mics:
      if m.name == app.cfg.micName:
        app.client.audioIn.selectDevice(m.id)
        break
  app.client.audioIn.setMuted(app.cfg.micMuted)
  app.initDraftFromConfig()

  app.hAppIcon = createAppWindowIcon()

  let hInst = GetModuleHandleW(nil)
  let classW = toWide(WindowClassName)
  var wc: WNDCLASSEXW
  zeroMem(addr wc, sizeof(wc))
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.style = CS_HREDRAW or CS_VREDRAW or CS_DBLCLKS
  wc.lpfnWndProc = wndProc
  wc.hInstance = hInst
  wc.hIcon = app.hAppIcon
  wc.hIconSm = app.hAppIcon
  wc.hCursor = LoadCursorW(nil, IDC_ARROW)
  wc.lpszClassName = addr classW[0]
  discard RegisterClassExW(addr wc)

  let overlayClsW = toWide(OverlayClassName)
  var owc: WNDCLASSEXW
  zeroMem(addr owc, sizeof(owc))
  owc.cbSize = UINT(sizeof(WNDCLASSEXW))
  owc.style = CS_HREDRAW or CS_VREDRAW
  owc.lpfnWndProc = overlayWndProc
  owc.hInstance = hInst
  owc.lpszClassName = addr overlayClsW[0]
  discard RegisterClassExW(addr owc)

  let work = app.hudMonitor.workArea
  let vx = GetSystemMetrics(SM_XVIRTUALSCREEN)
  let vy = GetSystemMetrics(SM_YVIRTUALSCREEN)
  let vw = GetSystemMetrics(SM_CXVIRTUALSCREEN)
  let vh = GetSystemMetrics(SM_CYVIRTUALSCREEN)
  var winX = work.left + (work.width - BarWidth) div 2
  var winY = work.top + 28
  if app.cfg.hudX != UnsetPos and app.cfg.hudY != UnsetPos:
    if app.cfg.hudX >= vx - BarWidth + 80 and app.cfg.hudX <= vx + vw - 80 and
       app.cfg.hudY >= vy - 10 and app.cfg.hudY <= vy + vh - 40:
      winX = app.cfg.hudX
      winY = app.cfg.hudY
  let initH = if app.drawerOpen: BarHeight + DrawerHeight else: BarHeight
  let initMonName = app.watchMonitorFullName()
  let titleW = toWide("Spacefall — " & initMonName & " (" & app.watchMonitor.name & ")")

  let exStyle = WS_EX_APPWINDOW or WS_EX_LAYERED or (if app.alwaysOnTop: WS_EX_TOPMOST else: 0'u32)
  app.hwnd = CreateWindowExW(
    exStyle, addr classW[0], addr titleW[0],
    WS_POPUP or WS_CLIPCHILDREN or WS_VISIBLE,
    winX, winY, BarWidth, initH,
    nil, nil, hInst, nil
  )
  if app.hwnd == nil: return

  if app.hAppIcon != nil:
    discard SendMessageW(app.hwnd, WM_SETICON, ICON_SMALL, cast[LPARAM](app.hAppIcon))
    discard SendMessageW(app.hwnd, WM_SETICON, ICON_BIG, cast[LPARAM](app.hAppIcon))

  discard SetLayeredWindowAttributes(app.hwnd, 0, app.cfg.windowAlpha, LWA_ALPHA)
  var darkMode: BOOL = 1
  discard DwmSetWindowAttribute(app.hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, addr darkMode, DWORD(sizeof(darkMode)))
  var cornerPref: DWORD = DWMWCP_ROUND
  discard DwmSetWindowAttribute(app.hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, addr cornerPref, DWORD(sizeof(cornerPref)))
  var borderCol: COLORREF = RGB(48, 60, 88)
  discard DwmSetWindowAttribute(app.hwnd, DWMWA_BORDER_COLOR, addr borderCol, DWORD(sizeof(borderCol)))

  let editClassW = toWide("EDIT")
  let emptyW = toWide("")
  let fontW = toWide("Segoe UI")
  app.hEditFont = CreateFontW(-17, 0, 0, 0, FW_NORMAL, 0, 0, 0,
    DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, addr fontW[0])
  app.hSmallEditFont = CreateFontW(-13, 0, 0, 0, FW_NORMAL, 0, 0, 0,
    DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, addr fontW[0])
  app.hEditBrush = CreateSolidBrush(RGB(14, 18, 28))
  app.hSetEditBrush = CreateSolidBrush(RGB(19, 25, 40))

  app.hEdit = CreateWindowExW(
    0, addr editClassW[0], addr emptyW[0],
    WS_CHILD or WS_VISIBLE or WS_TABSTOP or ES_LEFT or ES_AUTOHSCROLL,
    56, 16, BarWidth - 112, 24,
    app.hwnd, cast[HMENU](EditInputId), hInst, nil
  )
  if app.hEdit != nil:
    discard SendMessageW(app.hEdit, WM_SETFONT, cast[WPARAM](app.hEditFont), 1)
    app.origEditProc = cast[WNDPROC](SetWindowLongPtrW(app.hEdit, GWLP_WNDPROC, cast[int64](editSubclassProc)))

  # Seamless dark borderless Edit inside Settings tab rounded pill container (hidden unless Settings tab is open)
  app.hSettingsEdit = CreateWindowExW(
    0, addr editClassW[0], addr emptyW[0],
    WS_CHILD or WS_TABSTOP or ES_LEFT or ES_AUTOHSCROLL,
    28, 325, BarWidth - 126, 20,
    app.hwnd, cast[HMENU](EditSettingsId), hInst, nil
  )
  if app.hSettingsEdit != nil:
    discard SendMessageW(app.hSettingsEdit, WM_SETFONT, cast[WPARAM](app.hSmallEditFont), 1)
    app.syncSettingsEditBox()

  discard RegisterHotKey(app.hwnd, HotkeyStopId, MOD_CONTROL or MOD_SHIFT or MOD_NOREPEAT, uint32('X'))
  discard RegisterHotKey(app.hwnd, HotkeyMicId, MOD_CONTROL or MOD_ALT or MOD_NOREPEAT, uint32(VK_SPACE))
  discard RegisterHotKey(app.hwnd, HotkeyMonId, MOD_CONTROL or MOD_ALT or MOD_NOREPEAT, uint32('M'))

  var rc: RECT
  discard GetClientRect(app.hwnd, addr rc)
  app.updateLayout(rc.width, rc.height)

  let demoNoAct = getEnv("SPACEFALL_DEMO_NOACTIVATE") == "1"
  discard ShowWindow(app.hwnd, if demoNoAct: 4'i32 else: SW_SHOW)
  discard UpdateWindow(app.hwnd)
  discard SetTimer(app.hwnd, TimerAnimId, 33, nil)
  discard SetTimer(app.hwnd, TimerBillingId, 60000, nil)

  if getEnv("SPACEFALL_DEMO_SANITIZE") != "1":
    createThread(app.authInitThread, authInitWorker, app)
    app.authInitActive = true

  # Always start with Activity/Settings drawer hidden/collapsed by default (560x54).
  # Users can open Settings anytime by clicking the tokens badge, right-clicking, or double-clicking the orb.
  let demoTab = getEnv("SPACEFALL_DEMO_TAB", "").toLowerAscii()
  if demoTab == "activity":
    app.openDrawerToTab(dtActivity)
  elif demoTab == "settings":
    app.openDrawerToTab(dtSettings)
  if getEnv("SPACEFALL_DEMO_ANNOTATIONS") == "1":
    discard PostMessageW(app.hwnd, WM_APP_DEMO_ANNOTATE, 0, 0)
  if getEnv("SPACEFALL_DEMO_MARCHING") == "1":
    app.showMonitorHighlight(app.watchMonitor)
    app.monitorNoticeText = "Watching Monitor 2 (1920x1080)"
    app.monitorNoticeUntilMs = uiNowMs() + 5000
    discard PostMessageW(app.hwnd, WM_APP_UPDATE, 0, 0)

  var msg: MSG
  while GetMessageW(addr msg, nil, 0, 0) > 0:
    discard TranslateMessage(addr msg)
    discard DispatchMessageW(addr msg)

  if app.hEditFont != nil: discard DeleteObject(app.hEditFont)
  if app.hSmallEditFont != nil: discard DeleteObject(app.hSmallEditFont)
  if app.hEditBrush != nil: discard DeleteObject(app.hEditBrush)
  if app.hSetEditBrush != nil: discard DeleteObject(app.hSetEditBrush)
  if app.hAppIcon != nil: discard DestroyIcon(app.hAppIcon)
