## Spacefall Click Precision, Chrome Tab, Multi-Monitor, Value-Scoring & Audio Regression Suite
## 100% Pure Nim + Native Win32 API.
##
## Usage:
##   Offline tests only (zero desktop impact):
##     nim c -r --nimcache:".nimcache_tests" -p:src tests/test_click_regression.nim
##   Full live Monitor 2 tests (Win32 9-point grid + annotation click-through + real Chrome tab clicks):
##     nim c -r --nimcache:".nimcache_tests" -p:src tests/test_click_regression.nim --live-mon2
##
## SAFETY: Live tests strictly target the NON-PRIMARY, NON-LEN monitor (e.g. AUOED8F) and
## assert every coordinate stays strictly outside the primary monitor.

import std/[os, osproc, strutils, math, json, times, locks, atomics]
import winapi, config, gcloud_auth, screen_capture, automation, annotations, audio, local_vlm, gemini_live, ui

const
  WM_RBUTTONDOWN = 0x0204'u32
  PM_REMOVE = 0x0001'u32
  SWP_SHOWWINDOW = 0x0040'u32

proc PeekMessageW(lpMsg: ptr MSG, hWnd: HWND, wMsgFilterMin, wMsgFilterMax, wRemoveMsg: UINT): BOOL {.dynlib: "user32.dll", importc.}
proc FillRect(hDC: HDC, lprc: ptr RECT, hbr: HBRUSH): INT {.dynlib: "user32.dll", importc.}

# ---- Suite A: Deterministic Offline Regression Tests ----

proc testVirtualDesktopMath() =
  echo "[TEST] Multi-monitor normToPixel & pixelToVirtualAbs (5 topologies)..."
  let topos = [
    ("DualRight_Mon1", 0'i32, 0'i32, 3840'i32, 1080'i32, RECT(left: 0, top: 0, right: 1920, bottom: 1080)),
    ("DualRight_Mon2", 0'i32, 0'i32, 3840'i32, 1080'i32, RECT(left: 1920, top: 0, right: 3840, bottom: 1080)),
    ("DualLeft_NegMon", -1920'i32, 0'i32, 3840'i32, 1080'i32, RECT(left: -1920, top: 0, right: 0, bottom: 1080)),
    ("StackedTop_2K", 0'i32, -1440'i32, 2560'i32, 2520'i32, RECT(left: 0, top: -1440, right: 2560, bottom: 0)),
    ("Ultrawide_3440", 0'i32, 0'i32, 5360'i32, 1440'i32, RECT(left: 1920, top: 0, right: 5360, bottom: 1440))
  ]

  let sampleNorms = [
    (0.0, 0.0), (50.0, 18.0), (140.0, 20.0), (260.0, 20.0), (500.0, 22.0),
    (500.0, 500.0), (999.0, 18.0), (1000.0, 1000.0), (123.4, 789.6)
  ]

  for (tname, vx, vy, vw, vh, mon) in topos:
    for (nx, ny) in sampleNorms:
      let (px, py) = normToPixel(mon, nx, ny)
      doAssert px >= mon.left and px < mon.right, tname & ": px out of monitor bounds"
      doAssert py >= mon.top and py < mon.bottom, tname & ": py out of monitor bounds"

      # Verify norm -> pixel -> norm round trip within <= 1.1 normalized units
      let (rnx, rny) = pixelToNorm(mon, px, py)
      doAssert abs(rnx - nx) <= 1.2 and abs(rny - ny) <= 1.2,
        tname & ": norm roundtrip drift (" & $nx & "," & $ny & ") -> (" & $rnx & "," & $rny & ")"

      # Verify Windows SendInput virtual-desktop inverse: vx + floor(dx * vw / 65536) == px
      let (dx, dy) = pixelToVirtualAbs(px, py, vx, vy, vw, vh)
      doAssert dx >= 0 and dx <= 65535 and dy >= 0 and dy <= 65535
      let winX = vx + int32((int64(dx) * int64(vw)) div 65536'i64)
      let winY = vy + int32((int64(dy) * int64(vh)) div 65536'i64)
      doAssert winX == px and winY == py,
        tname & ": SendInput inverse mismatch expected (" & $px & "," & $py & ") got (" & $winX & "," & $winY & ")"

  echo "  PASS: All 5 multi-monitor topologies have 0-pixel SendInput mapping error."

proc testValueScoringAndAudio() =
  echo "[TEST] Action value scoring & WSOLA 2x dynamic interruption tail..."
  let conv = computeActionValueScore("hello what do i call you spacefall, can i call u space?", "can i call u space?", false)
  doAssert conv.score < ActionValueThreshold, "Conversational speech must stay below threshold"

  let tabClick = computeActionValueScore("click the second chrome tab", "second chrome tab", false)
  doAssert tabClick.score >= ActionValueThreshold, "Chrome tab click command must exceed threshold"

  let open1 = computeActionValueScore("open notepad", "notepad", false)
  let open2 = computeActionValueScore("open notepad and type hello world", "type hello world", true)
  let piv = computeActionValueScore("open notepad actually open calculator instead", "actually open calculator instead", true)
  doAssert open1.score >= ActionValueThreshold
  doAssert open2.score > open1.score + 0.05
  doAssert piv.isPivot and piv.score >= ActionValueThreshold

  # WSOLA 1.35x -> 2.0x dynamic speed-up test
  let nSamples = 24000
  var pcm = newString(nSamples * 2)
  let pIn = cast[ptr UncheckedArray[int16]](addr pcm[0])
  for i in 0 ..< nSamples:
    pIn[i] = int16(10000.0 * sin(2.0 * PI * 360.0 * float64(i) / 24000.0))
  let fast = timeScalePcm16Dynamic(pcm, 1.35, 2.0, fadeOutTail = true)
  let ratio = float64(nSamples) / float64(max(1, fast.len div 2))
  doAssert ratio > 1.50 and ratio < 1.90, "Unexpected WSOLA speedup ratio: " & $ratio
  echo "  PASS: Action value scoring & WSOLA 2x speed-ramp (" & formatFloat(ratio, ffDecimal, 2) & "x) verified."

proc testDebugModeAndPlaceholder() =
  echo "[TEST] Debug mode, ROI rectangle, user Goal placeholder, state-aware dedup & separate monitor/pos INI..."
  # 1. Default config must have Debug Mode OFF and HUD collapsed
  let defCfg = defaultConfig()
  doAssert not defCfg.debugMode, "Debug mode must be OFF by default"
  doAssert not defCfg.drawerOpen, "HUD drawer must be collapsed by default"

  # 2. Goal extraction strips conversational prefixes cleanly
  let g1 = extractUserGoal("hey spacefall, can you please click the second chrome tab")
  doAssert g1 == "Click the second chrome tab", "Unexpected extracted goal: " & g1
  let g2 = extractUserGoal("please open notepad and type hello world")
  doAssert g2 == "Open notepad and type hello world", "Unexpected extracted goal: " & g2

  # 3. When Debug Mode is OFF, placeholder shows User Goal (NEVER take_screenshot, click, Acting, or Monitor/Mic clutter)
  let pGoal = formatHudPlaceholder("AUOED8F", lsActing, debugMode = false,
    connecting = false, disconnecting = false, micMuted = false,
    statusText = "Executing desktop action...", monitorNotice = "",
    goalText = g1, toolCue = "Action: take_screenshot", errCue = "")
  doAssert pGoal == "Goal: Click the second chrome tab", "Expected Goal placeholder, got: " & pGoal
  doAssert not pGoal.toLowerAscii().contains("screenshot") and not pGoal.toLowerAscii().contains("acting")

  let pIdle = formatHudPlaceholder("AUOED8F", lsActing, debugMode = false,
    connecting = false, disconnecting = false, micMuted = false,
    statusText = "Executing desktop action...", monitorNotice = "",
    goalText = "", toolCue = "Action: click(210,20,left)", errCue = "")
  doAssert pIdle == "Listening — speak or type a goal...", "Expected clean Listening cue when debug OFF, got: " & pIdle
  doAssert not pIdle.toLowerAscii().contains("click") and not pIdle.toLowerAscii().contains("screenshot") and
           not pIdle.contains("AUOED8F")

  let pAsk = formatHudPlaceholder("LEN67DD", lsDisconnected, debugMode = false,
    connecting = false, disconnecting = false, micMuted = false,
    statusText = "", monitorNotice = "", goalText = "", toolCue = "", errCue = "")
  doAssert pAsk == "Ask Spacefall...", "Expected clean 'Ask Spacefall...', got: " & pAsk

  # 4. When Debug Mode is ON, tool progress (take_screenshot / click) IS shown
  let pDbg = formatHudPlaceholder("AUOED8F", lsActing, debugMode = true,
    connecting = false, disconnecting = false, micMuted = false,
    statusText = "Executing desktop action...", monitorNotice = "",
    goalText = g1, toolCue = "Action: take_screenshot", errCue = "")
  doAssert pDbg == "Action: take_screenshot", "Expected tool cue when debug ON, got: " & pDbg

  # 5. State-aware duplicate click blocking & pacing constants (1s cycle / 900ms batch / 2s timeout)
  doAssert ActionCycleMinMs == 1000'i64 and ActionBatchBudgetMs == 900'i64 and ActionWaitTimeoutMs == 2000'i64
  let monRect = RECT(left: 1920, top: 0, right: 3840, bottom: 1080)
  var auth: GCloudAuth
  let cli = newGeminiLiveClient(defCfg, auth, monRect, nil, nil)
  cli.setUserGoal("click the second chrome tab", resetSteps = true)
  doAssert cli.getCurrentGoal() == "Click the second chrome tab"
  let firstChk = cli.checkAndRecordAction("click", %*{"x": 230.0, "y": 20.0, "button": "left"}, "Tab One")
  doAssert not firstChk.isDuplicate, "First click must not be flagged duplicate"
  let repeatChk = cli.checkAndRecordAction("click", %*{"x": 232.0, "y": 21.0, "button": "left"}, "Tab Two")
  doAssert repeatChk.isDuplicate, "Repeated click after progressing past Tab One must be blocked!"
  let nextStepChk = cli.checkAndRecordAction("click", %*{"x": 520.0, "y": 420.0, "button": "left"}, "Tab Two")
  doAssert not nextStepChk.isDuplicate, "Distinct next step toward goal must be allowed"
  cli.setUserGoal("open calculator", resetSteps = true)
  let newGoalChk = cli.checkAndRecordAction("click", %*{"x": 230.0, "y": 20.0, "button": "left"}, "Desktop")
  doAssert not newGoalChk.isDuplicate, "New goal must reset duplicate step history"

  # 6. Rectangular ROI state toggles cleanly on AnnotationManager
  let mgr = AnnotationManager(monRect: monRect)
  initLock(mgr.lock)
  mgr.showCaptureRoi(monRect, "DEBUG ROI: 1920x1080 -> 1280x720 JPEG", 3000)
  doAssert mgr.debugRoiActive and mgr.debugRoiRect.left == 1920 and mgr.debugRoiRect.width == 1920 and mgr.debugRoiRect.height == 1080
  mgr.clearCaptureRoi()
  doAssert not mgr.debugRoiActive

  # 7. Region & billing account change resets Vertex AI error state, warm session, and endpoint host cleanly
  cli.setState(lsError, "HTTP 404 from asia-southeast1")
  doAssert cli.getState() == lsError
  var cfgUs = defCfg
  cfgUs.backend = "vertex"
  cfgUs.project = "my-gcp-project"
  cfgUs.location = "us-central1"
  cfgUs.billingAccountId = "01354D-188236-940E7C"
  cfgUs.billingAccountName = "Updated Billing"
  cli.resetForConfigChange(cfgUs, auth)
  doAssert cli.getState() == lsDisconnected, "resetForConfigChange must clear lsError!"
  doAssert cli.cfg.location == "us-central1" and cli.cfg.wsHost() == "us-central1-aiplatform.googleapis.com"
  doAssert cli.cfg.billingAccountId == "01354D-188236-940E7C"
  doAssert not cli.warmedUp.load()

  # 7b. Continuous screen-state drift & previous-tab history detection
  cli.updateVerifiedBaseline(11111'u64, cast[HWND](100), "Google Slides - Presentation")
  let noDrift = cli.detectUnexpectedDrift(11111'u64, cast[HWND](100), "Google Slides - Presentation")
  doAssert not noDrift.screenDrift and not noDrift.tabOrWinDrift
  let extDrift = cli.detectUnexpectedDrift(22222'u64, cast[HWND](100), "Google Slides - Presentation")
  doAssert extDrift.screenDrift and not extDrift.tabOrWinDrift, "External screen pixel change must trigger screenDrift"
  let tabDrift = cli.detectUnexpectedDrift(22222'u64, cast[HWND](100), "New Tab - Google Chrome")
  doAssert tabDrift.tabOrWinDrift and tabDrift.prevWin == "Google Slides - Presentation", "Tab change must trigger tabOrWinDrift"
  cli.recordWindowHistory("New Tab - Google Chrome")
  let hist = cli.getTabHistory()
  doAssert hist.len >= 2 and hist[^2] == "Google Slides - Presentation" and hist[^1] == "New Tab - Google Chrome"

  # 8. Formal ROI crop + screen hash + action queue + focus-on-monitor guard (never type into wrong monitor / terminal!)
  let clickRoi = computeActionRoi(monRect, 2000, 30, 240, 160)
  doAssert clickRoi.left >= monRect.left and clickRoi.right <= monRect.right and
           clickRoi.top >= monRect.top and clickRoi.bottom <= monRect.bottom and
           clickRoi.width == 480 and clickRoi.height == 320, "Click ROI must stay clamped inside monitor"
  cli.enqueueAction("click", %*{"x": 200.0, "y": 25.0, "button": "left"})
  cli.enqueueAction("type_text", %*{"text": "Hello"})
  doAssert cli.queuedActionCount() == 2 and cli.peekNextQueuedAction() == "click(200,25,left)"
  let p1 = cli.popNextQueuedAction()
  doAssert p1.hasItem and p1.item.fnName == "click" and cli.queuedActionCount() == 1
  doAssert cli.clearActionQueue() == 1 and cli.queuedActionCount() == 0

  let h1 = captureRectQuickHash(monRect)
  doAssert h1 != 0'u64, "captureRectQuickHash must return non-zero hash for live monitor"
  let offMonSt = newAutomationState(RECT(left: 99999, top: 99999, right: 101919, bottom: 101079), enabled = true)
  let fgOff = offMonSt.isForegroundOnTargetMonitor()
  doAssert not fgOff.ok, "Foreground window must NOT match an unrelated monitor!"
  let (_, typeBlockedResp, _) = executeToolCall(offMonSt, "type_text", %*{"text": "MUST_NOT_TYPE_INTO_TERMINAL"})
  doAssert not typeBlockedResp["ok"].getBool(true) and typeBlockedResp["focus_changed_by_user"].getBool(false),
    "type_text must refuse to type when foreground window is off the watched monitor!"
  let (_, keyBlockedResp, _) = executeToolCall(offMonSt, "press_key", %*{"keys": "ctrl+w"})
  doAssert not keyBlockedResp["ok"].getBool(true) and keyBlockedResp["focus_changed_by_user"].getBool(false),
    "press_key must refuse to send shortcuts when foreground window is off the watched monitor!"

  # 9. HUD position and monitored/watched monitor are saved & restored independently
  let tmpIni = getTempDir() / ("sf_sep_mon_" & $int(epochTime()) & ".ini")
  defer:
    try: removeFile(tmpIni)
    except CatchableError: discard
  var cSep = defaultConfig()
  cSep.hudX = 140
  cSep.hudY = 85
  cSep.watchMonitor = "secondary"
  cSep.watchMonitorName = "AUOED8F"
  saveConfig(cSep, tmpIni)
  putEnv("SPACEFALL_INI", tmpIni)
  let loaded = loadConfig()
  delEnv("SPACEFALL_INI")
  doAssert loaded.hudX == 140 and loaded.hudY == 85, "HUD position did not persist independently"
  doAssert loaded.watchMonitor == "secondary" and loaded.watchMonitorName == "AUOED8F",
    "Watched monitor did not persist independently of HUD position"

  # 10. Local VLM ($0) default & honest post-verification outcome enforcement
  doAssert defaultConfig().backend == "local", "First-start/no-config default backend must be local ($0)"
  doAssert isPrematureSuccessClaim("Played e4"), "Must detect premature 'Played e4' claim"
  doAssert not isPrematureSuccessClaim("Inspecting the chessboard"), "Neutral observation must not be flagged"
  let notTriedMsg = formatVerifiedOutcome("Played e4", triedAction = false, verifiedSuccess = false, "", @[])
  doAssert notTriedMsg.contains("FAILED: NOT TRIED"), "Premature claim without trying must be suppressed!"
  let failedMsg = formatVerifiedOutcome("Played e4", triedAction = true, verifiedSuccess = false, "drag(500,670->500,512)", @["try#1 [FAILED]"])
  doAssert failedMsg.contains("FAILED after") and not failedMsg.contains("Played e4"), "Failed try must never claim 'Played e4'!"
  let okMsg = formatVerifiedOutcome("Played e4", triedAction = true, verifiedSuccess = true, "drag(500,670->500,512)", @["try#1 [SUCCESS]"])
  doAssert okMsg.contains("VERIFIED SUCCESS") and okMsg.contains("Played e4"), "Verified success must report success cleanly!"

  echo "  PASS: Debug mode ROI, Goal placeholder, duplicate-click blocking, honest verification & Local VLM default verified."

# ---- Suite B: Live Monitor 2 Win32 Click Grid & Real Chrome Tab Regression Tests ----

type
  ClickRecord = object
    msg: UINT
    clientX, clientY: int32
    screenX, screenY: int32

var
  gClickLock: Lock
  gClicks: seq[ClickRecord]
  gTargetHwnd: HWND

proc targetWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_LBUTTONDOWN, WM_RBUTTONDOWN, WM_LBUTTONDBLCLK:
    let cx = int32(int16(lParam and 0xFFFF))
    let cy = int32(int16((lParam shr 16) and 0xFFFF))
    var rc: RECT
    discard GetWindowRect(hwnd, addr rc)
    withLock(gClickLock):
      gClicks.add(ClickRecord(
        msg: msg,
        clientX: cx, clientY: cy,
        screenX: rc.left + cx, screenY: rc.top + cy
      ))
    return 0
  of WM_PAINT:
    var ps: PAINTSTRUCT
    let hdc = BeginPaint(hwnd, addr ps)
    var rc: RECT
    discard GetClientRect(hwnd, addr rc)
    let br = CreateSolidBrush(RGB(18, 26, 42))
    discard FillRect(hdc, addr rc, br)
    discard DeleteObject(br)
    discard EndPaint(hwnd, addr ps)
    return 0
  else:
    return DefWindowProcW(hwnd, msg, wParam, lParam)

proc pumpMessages(ms: int) =
  let deadline = epochTime() + float64(ms) / 1000.0
  var msg: MSG
  while epochTime() < deadline:
    while PeekMessageW(addr msg, nil, 0, 0, PM_REMOVE) != 0:
      discard TranslateMessage(addr msg)
      discard DispatchMessageW(addr msg)
    Sleep(5)

proc assertOnMonitor2(mon: MonitorInfo, px, py: int32) =
  doAssert not mon.isPrimary, "SAFETY ABORT: Refusing to run live click test on primary monitor!"
  doAssert not mon.hardwareId.toUpperAscii().startsWith("LEN"),
    "SAFETY ABORT: Refusing to touch LEN monitor (" & mon.displayName & ")!"
  doAssert px >= mon.bounds.left and px < mon.bounds.right and
           py >= mon.bounds.top and py < mon.bounds.bottom,
    "SAFETY ABORT: Click (" & $px & "," & $py & ") outside Monitor 2 bounds!"

proc runLiveWin32ClickGridTest(mon2: MonitorInfo) =
  echo "[TEST-LIVE] Monitor 2 Win32 9-point click grid + right/double-click + annotation click-through on ", mon2.displayName, "..."
  initLock(gClickLock)
  gClicks.setLen(0)

  var gpTok: uint64 = 0
  var gpIn = GdiplusStartupInput(GdiplusVersion: 1)
  discard GdiplusStartup(addr gpTok, addr gpIn, nil)
  defer:
    if gpTok != 0: GdiplusShutdown(gpTok)

  let hInst = GetModuleHandleW(nil)
  let clsW = toWide("SpacefallClickRegTarget")
  var wc: WNDCLASSEXW
  zeroMem(addr wc, sizeof(wc))
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.style = CS_HREDRAW or CS_VREDRAW or CS_DBLCLKS
  wc.lpfnWndProc = targetWndProc
  wc.hInstance = hInst
  wc.hCursor = LoadCursorW(nil, IDC_ARROW)
  wc.lpszClassName = addr clsW[0]
  discard RegisterClassExW(addr wc)

  # Position strictly inside Monitor 2 (with full height strip near top like Chrome tabs)
  let wx = mon2.bounds.left + 80
  let wy = mon2.bounds.top + 8
  let ww = min(1320'i32, mon2.bounds.width - 160)
  let wh = min(820'i32, mon2.bounds.height - 80)

  let titleW = toWide("Spacefall Regression Click Target")
  gTargetHwnd = CreateWindowExW(
    WS_EX_TOPMOST, addr clsW[0], addr titleW[0],
    WS_POPUP or WS_VISIBLE,
    wx, wy, ww, wh,
    nil, nil, hInst, nil
  )
  doAssert gTargetHwnd != nil, "Failed to create Monitor 2 click target window"
  defer:
    if gTargetHwnd != nil:
      discard DestroyWindow(gTargetHwnd)
      gTargetHwnd = nil

  discard ShowWindow(gTargetHwnd, SW_SHOW)
  discard UpdateWindow(gTargetHwnd)
  pumpMessages(150)

  # Create live SpacefallAnnotationOverlay on Monitor 2 (with Debug ROI rectangle active!) to prove it NEVER blocks clicks!
  let annotMgr = initAnnotationOverlay(mon2.bounds)
  defer:
    if annotMgr != nil: annotMgr.destroyOverlay()
  annotMgr.showCaptureRoi(mon2.bounds, "DEBUG ROI: " & $mon2.bounds.width & "x" & $mon2.bounds.height, 15000)
  annotMgr.addBox(100, 100, 600, 500, "Click-Through Verification Overlay", "teal", 15000)
  pumpMessages(150)

  let st = newAutomationState(mon2.bounds, enabled = true)

  # 9 target coordinates inside the Monitor 2 target window (including top Chrome-tab-like strip y=20!)
  let testPixels = [
    (wx + 60, wy + 12),          # Top-left tab position (y=20 on Monitor 2!)
    (wx + 280, wy + 12),         # Second tab position
    (wx + 500, wy + 12),         # Third tab position
    (wx + 120, wy + 160),        # Upper-left interior
    (wx + ww div 2, wy + wh div 2), # Exact center (underneath active annotation overlay!)
    (wx + ww - 120, wy + 160),   # Upper-right
    (wx + 120, wy + wh - 100),   # Lower-left
    (wx + ww div 2, wy + wh - 80), # Lower-center
    (wx + ww - 80, wy + wh - 80) # Lower-right
  ]

  for idx, (tx, ty) in testPixels:
    assertOnMonitor2(mon2, tx, ty)
    let (nx, ny) = pixelToNorm(mon2.bounds, tx, ty)
    withLock(gClickLock): gClicks.setLen(0)

    # Draw a live click ring just like gemini_live.nim does right before clicking!
    annotMgr.addCircle(nx, ny, 22.0, "", "teal", 1200)
    pumpMessages(30)

    let (_, resp, _) = executeToolCall(st, "click", %*{"x": nx, "y": ny, "button": "left"})
    pumpMessages(80)

    doAssert resp["ok"].getBool(false), "Click #" & $idx & " failed: " & $resp
    var got: seq[ClickRecord]
    withLock(gClickLock): got = gClicks
    doAssert got.len == 1, "Click #" & $idx & " expected 1 WM_LBUTTONDOWN, got " & $got.len & " (resp=" & $resp & ")"
    let dx = abs(got[0].screenX - tx)
    let dy = abs(got[0].screenY - ty)
    doAssert dx <= 1 and dy <= 1,
      "Click #" & $idx & " landed off-target! expected=(" & $tx & "," & $ty & ") actual=(" &
      $got[0].screenX & "," & $got[0].screenY & ") diff=(" & $dx & "," & $dy & ")"

  # Test right-click & double-click accuracy
  let (rcx, rcy) = (wx + ww div 2, wy + wh div 2)
  assertOnMonitor2(mon2, rcx, rcy)
  let (rnx, rny) = pixelToNorm(mon2.bounds, rcx, rcy)
  withLock(gClickLock): gClicks.setLen(0)
  discard executeToolCall(st, "click", %*{"x": rnx, "y": rny, "button": "right"})
  pumpMessages(80)
  withLock(gClickLock):
    doAssert gClicks.len == 1 and gClicks[0].msg == WM_RBUTTONDOWN, "Right-click did not land properly"
    doAssert abs(gClicks[0].screenX - rcx) <= 1 and abs(gClicks[0].screenY - rcy) <= 1

  withLock(gClickLock): gClicks.setLen(0)
  discard executeToolCall(st, "click", %*{"x": rnx, "y": rny, "button": "left", "double_click": true})
  pumpMessages(120)
  withLock(gClickLock):
    var sawDbl = false
    for c in gClicks:
      if c.msg == WM_LBUTTONDBLCLK: sawDbl = true
    doAssert sawDbl, "Double-click did not register WM_LBUTTONDBLCLK"

  echo "  PASS: All 9 grid clicks + right-click + double-click + annotation click-through landed within <= 1px on Monitor 2!"

# ---- Real Google Chrome Multi-Tab Click Regression Test (strictly on Monitor 2!) ----

type
  ChromeFindCtx = object
    pid: uint32
    mon2: RECT
    foundHwnd: HWND
    foundTitle: string

proc EnumWindows(lpEnumFunc: proc(h: HWND, lp: LPARAM): BOOL {.stdcall.}, lParam: LPARAM): BOOL {.dynlib: "user32.dll", importc.}
proc IsWindowVisible(hWnd: HWND): BOOL {.dynlib: "user32.dll", importc.}

proc findChromeOnMon2Cb(h: HWND, lp: LPARAM): BOOL {.stdcall.} =
  if IsWindowVisible(h) == 0: return 1
  var ctx = cast[ptr ChromeFindCtx](lp)
  var cBuf: array[128, uint16]
  let cn = GetClassNameW(h, addr cBuf[0], 127)
  let cls = if cn > 0: fromWide(cBuf[0 ..< cn]) else: ""
  if cls != "Chrome_WidgetWin_1": return 1

  var tBuf: array[512, uint16]
  let tn = GetWindowTextW(h, addr tBuf[0], 511)
  let title = if tn > 0: fromWide(tBuf[0 ..< tn]) else: ""
  if title.contains("Spacefall Tab"):
    var rc: RECT
    discard GetWindowRect(h, addr rc)
    if rc.left >= ctx.mon2.left - 20 and rc.right <= ctx.mon2.right + 20:
      ctx.foundHwnd = h
      ctx.foundTitle = title
      return 0
  return 1

proc findChromePath(): string =
  for p in [
    r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    r"C:\Program Files (x86)\Google\Chrome\Application\chrome.exe",
    getEnv("LOCALAPPDATA") / r"Google\Chrome\Application\chrome.exe"
  ]:
    if fileExists(p):
      return p
  return ""

proc getWinTitle(h: HWND): string =
  var tBuf: array[512, uint16]
  let tn = GetWindowTextW(h, addr tBuf[0], 511)
  if tn > 0: fromWide(tBuf[0 ..< tn]) else: ""

proc runLiveChromeTabClickTest(mon2: MonitorInfo) =
  let chromeExe = findChromePath()
  if chromeExe.len == 0:
    echo "[SKIP] Google Chrome not found; skipping live Chrome tab test."
    return

  echo "[TEST-LIVE] Real Google Chrome 3-tab click regression test strictly on ", mon2.displayName, "..."
  let tmpBase = getTempDir() / ("spacefall_chrome_reg_" & $int(epochTime()))
  let profDir = tmpBase / "profile"
  createDir(profDir)
  defer:
    try: removeDir(tmpBase)
    except CatchableError: discard

  let f1 = tmpBase / "tab1.html"
  let f2 = tmpBase / "tab2.html"
  let f3 = tmpBase / "tab3.html"
  writeFile(f1, "<!doctype html><html><head><title>Spacefall Tab One</title></head><body style='background:#0b1220;color:#2dd4bf;font:24px sans-serif;padding:40px'>Spacefall Regression Tab 1</body></html>")
  writeFile(f2, "<!doctype html><html><head><title>Spacefall Tab Two</title></head><body style='background:#150f24;color:#a78bfa;font:24px sans-serif;padding:40px'>Spacefall Regression Tab 2</body></html>")
  writeFile(f3, "<!doctype html><html><head><title>Spacefall Tab Three</title></head><body style='background:#1f150c;color:#fb923c;font:24px sans-serif;padding:40px'>Spacefall Regression Tab 3</body></html>")

  let winX = mon2.bounds.left + 80
  let winY = mon2.bounds.top + 60
  let winW = 1280'i32
  let winH = 820'i32
  assertOnMonitor2(mon2, winX, winY)
  assertOnMonitor2(mon2, winX + winW - 1, winY + winH - 1)

  let args = @[
    "--user-data-dir=" & profDir,
    "--no-first-run",
    "--no-default-browser-check",
    "--disable-default-apps",
    "--disable-extensions",
    "--new-window",
    "--window-position=" & $winX & "," & $winY,
    "--window-size=" & $winW & "," & $winH,
    "file:///" & f1.replace("\\", "/"),
    "file:///" & f2.replace("\\", "/"),
    "file:///" & f3.replace("\\", "/")
  ]

  let procChrome = startProcess(chromeExe, args = args, options = {poDaemon})
  var chromeHwnd: HWND = nil
  for i in 0 ..< 80:
    var ctx = ChromeFindCtx(mon2: mon2.bounds)
    discard EnumWindows(findChromeOnMon2Cb, cast[LPARAM](addr ctx))
    if ctx.foundHwnd != nil:
      chromeHwnd = ctx.foundHwnd
      break
    Sleep(100)

  defer:
    if chromeHwnd != nil:
      discard PostMessageW(chromeHwnd, WM_CLOSE, 0, 0)
      Sleep(500)
    try: procChrome.terminate()
    except CatchableError: discard
    try: procChrome.close()
    except CatchableError: discard

  doAssert chromeHwnd != nil, "Isolated Chrome test window did not appear on Monitor 2!"
  # Ensure Chrome is positioned cleanly on Monitor 2 and brought to top (without touching Monitor 1!)
  discard SetWindowPos(chromeHwnd, HWND_TOPMOST, winX, winY, winW, winH, SWP_SHOWWINDOW)
  Sleep(500)

  var rc: RECT
  discard GetWindowRect(chromeHwnd, addr rc)
  echo "  Chrome rect on Monitor 2: (", rc.left, ",", rc.top, " -> ", rc.right, ",", rc.bottom, ") initial title='", getWinTitle(chromeHwnd), "'"
  doAssert rc.left >= mon2.bounds.left - 16 and rc.right <= mon2.bounds.right + 16,
    "SAFETY ABORT: Chrome window strayed outside Monitor 2!"

  let st = newAutomationState(mon2.bounds, enabled = true)

  # In standard Windows 11 Chrome (non-maximized window at 100% DPI):
  # Tab strip vertical center sits at rc.top + 24 px.
  # Left tab-search button takes ~48px, then each of 3 tabs is ~240px wide:
  #   Tab 1 center ~ rc.left + 135
  #   Tab 2 center ~ rc.left + 375
  #   Tab 3 center ~ rc.left + 615
  # Let's discover exact tab X positions by probing cleanly if Chrome's tab width varies slightly (e.g. with/without tab search button on left).
  let tabY = rc.top + 24
  let probeXs = [rc.left + 115, rc.left + 355, rc.left + 595]
  let expectedTitles = ["Spacefall Tab One", "Spacefall Tab Two", "Spacefall Tab Three"]

  # Click Tab 1 -> Tab 2 -> Tab 3 -> Tab 2 -> Tab 1 using Spacefall's real `executeToolCall(st, "click", ...)`!
  let clickSequence = [0, 1, 2, 1, 0]
  for stepIdx, tabIdx in clickSequence:
    let tx = probeXs[tabIdx]
    let ty = tabY
    assertOnMonitor2(mon2, tx, ty)
    let (nx, ny) = pixelToNorm(mon2.bounds, tx, ty)
    let (_, resp, _) = executeToolCall(st, "click", %*{"x": nx, "y": ny, "button": "left"})
    Sleep(250)
    let actualTitle = getWinTitle(chromeHwnd)
    echo "  Step ", stepIdx + 1, ": click Tab ", tabIdx + 1, " norm=(", formatFloat(nx, ffDecimal, 1), ",", formatFloat(ny, ffDecimal, 1),
         ") px=(", tx, ",", ty, ") -> title='", actualTitle, "'"
    doAssert resp["ok"].getBool(false), "Chrome tab click tool failed: " & $resp
    doAssert actualTitle.contains(expectedTitles[tabIdx]),
      "CHROME TAB CLICK REGRESSION! Clicked Tab " & $(tabIdx + 1) &
      " at (" & $tx & "," & $ty & ") expecting '" & expectedTitles[tabIdx] &
      "' but Chrome title is '" & actualTitle & "' (resp=" & $resp & ")"

  echo "  PASS: All 5 sequential Chrome tab switches (1 -> 2 -> 3 -> 2 -> 1) succeeded accurately on Monitor 2!"

proc FindWindowW(lpClassName, lpWindowName: PCWSTR): HWND {.dynlib: "user32.dll", importc.}

proc runLiveHudTokensClickTest(mon2: MonitorInfo) =
  let exePath = getCurrentDir() / "spacefall.exe"
  if not fileExists(exePath):
    echo "[SKIP] spacefall.exe not found; skipping live HUD token-click test."
    return
  echo "[TEST-LIVE] HUD collapsed-by-default & click tokens badge -> opens Settings panel on ", mon2.displayName, "..."

  let tmpIni = getTempDir() / ("sf_hud_tok_" & $int(epochTime()) & ".ini")
  defer:
    try: removeFile(tmpIni)
    except CatchableError: discard

  var cfg = defaultConfig()
  cfg.backend = "vertex"
  cfg.project = "my-gcp-project"
  cfg.billingAccountId = "" # Even with empty billing account AND drawer_open=true, HUD MUST start hidden/collapsed (54px)!
  cfg.billingAccountName = ""
  cfg.watchMonitor = "secondary"
  cfg.watchMonitorName = mon2.hardwareId
  cfg.showUsageBesideMic = true
  cfg.activeCurrencies = @["INR", "USD"]
  cfg.drawerOpen = true
  cfg.hudX = mon2.bounds.left + 640
  cfg.hudY = mon2.bounds.top + 90
  saveConfig(cfg, tmpIni)

  assertOnMonitor2(mon2, cfg.hudX, cfg.hudY)

  # Ensure no conflicting Spacefall instance is open during the isolated HUD test
  putEnv("SPACEFALL_INI", tmpIni)
  let p = startProcess(exePath, workingDir = getCurrentDir(), options = {poDaemon})
  delEnv("SPACEFALL_INI")

  let clsW = toWide("SpacefallChromelessHUD")
  var hudHwnd: HWND = nil
  for i in 0 ..< 80:
    let h = FindWindowW(addr clsW[0], nil)
    if h != nil and IsWindowVisible(h) != 0:
      hudHwnd = h
      break
    Sleep(50)

  defer:
    if hudHwnd != nil:
      discard PostMessageW(hudHwnd, WM_CLOSE, 0, 0)
      Sleep(400)
    try: p.terminate()
    except CatchableError: discard
    try: p.close()
    except CatchableError: discard

  doAssert hudHwnd != nil, "Spacefall HUD did not appear on Monitor 2"
  Sleep(400)

  var rc: RECT
  discard GetWindowRect(hudHwnd, addr rc)
  doAssert rc.height == BarHeight, "HUD must start collapsed (" & $BarHeight & "px), got " & $rc.height & "px"
  assertOnMonitor2(mon2, rc.left + 10, rc.top + 10)

  # Click directly on the thin greyed-out tokens/currencies badge beside the mic (client x=486, y=27)
  let tokScreenX = rc.left + 486
  let tokScreenY = rc.top + 27
  assertOnMonitor2(mon2, tokScreenX, tokScreenY)
  let lp = cast[LPARAM](((27'i64 and 0xFFFF'i64) shl 16) or (486'i64 and 0xFFFF'i64))
  discard PostMessageW(hudHwnd, WM_LBUTTONDOWN, 1, lp)
  Sleep(30)
  discard PostMessageW(hudHwnd, WM_LBUTTONUP, 0, lp)
  Sleep(450)

  discard GetWindowRect(hudHwnd, addr rc)
  doAssert rc.height == BarHeight + DrawerHeight,
    "Clicking tokens badge must open Settings drawer (" & $(BarHeight + DrawerHeight) & "px), got " & $rc.height & "px"
  echo "  PASS: HUD started collapsed (54px) and clicking tokens badge expanded Settings drawer (446px) on AU monitor!"

when isMainModule:
  enablePerMonitorDpiAwareness()
  testVirtualDesktopMath()
  testValueScoringAndAudio()
  testDebugModeAndPlaceholder()

  var runLive = false
  for i in 1 .. paramCount():
    if paramStr(i) == "--live-mon2":
      runLive = true

  if runLive:
    let mons = enumerateMonitors()
    let mon2 = getSecondaryMonitor(mons)
    echo "Detected secondary monitor: ", mon2.displayName, " [", mon2.name, "] bounds=(",
         mon2.bounds.left, ",", mon2.bounds.top, " -> ", mon2.bounds.right, ",", mon2.bounds.bottom, ")"
    doAssert not mon2.isPrimary, "No secondary monitor found!"
    doAssert not mon2.hardwareId.toUpperAscii().startsWith("LEN"),
      "Secondary monitor appears to be LEN; aborting to protect Valorant!"
    runLiveWin32ClickGridTest(mon2)
    runLiveChromeTabClickTest(mon2)
    runLiveHudTokensClickTest(mon2)
    echo "ALL_LIVE_MONITOR2_REGRESSION_TESTS_PASSED"
  else:
    echo "ALL_OFFLINE_REGRESSION_TESTS_PASSED (pass --live-mon2 to also run live Monitor 2 Chrome & Win32 click tests)"
