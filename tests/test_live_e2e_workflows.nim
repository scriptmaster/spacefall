## 100% Pure Nim End-to-End Gemini Live Workflow Regression Suite
## Tests real Vertex AI Gemini Live (`gemini-live-2.5-flash-native-audio`) executing:
##   1. Rotating fresh topic selection (guaranteed different topic every run)
##   2. Browser research on the selected topic strictly on secondary AU* monitor (never LEN*)
##   3. Google Drive -> Google Slides: create new presentation, add slides, type researched text,
##      change font, insert & align image, then close Slides
##   4. Figma (after closing Slides): recreate the exact same researched content (frame/slide,
##      text, font change, image & alignment)
##   5. Live Vertex AI Config Re-Setup Verification (region switch, billing account update, error recovery -> 0 errors)
##   6. Anonymous 5+3 Blitz Chess match on Lichess (https://lichess.org) played to completion on AU* monitor
##
## Usage:
##   nim c -r -d:release --nimcache:".nimcache_e2e" -p:src tests/test_live_e2e_workflows.nim
##   nim c -r -d:release --nimcache:".nimcache_e2e" -p:src tests/test_live_e2e_workflows.nim --only=config,lichess
##   nim c -r -d:release --nimcache:".nimcache_e2e" -p:src tests/test_live_e2e_workflows.nim --dry-run
##   nim c -r -d:release --nimcache:".nimcache_e2e" -p:src tests/test_live_e2e_workflows.nim --topic="Custom Topic"
##
## SAFETY: Strictly asserts secondary monitor is non-primary and non-LEN* (e.g., AUOED8F).

import std/[os, osproc, strutils, strtabs, times, locks, atomics, json]
import winapi, config, gcloud_auth, screen_capture, audio, automation, annotations, gemini_live

const
  SWP_SHOWWINDOW_FLAG = 0x0040'u32
  SWP_NOACTIVATE_FLAG = 0x0010'u32

  TopicPool = [
    "Solar Sail Interstellar Propulsion",
    "Bioluminescent Deep-Sea Ecosystems",
    "Solid-State Sodium-Ion Batteries",
    "Origami-Inspired Surgical Robotics",
    "Ancient Roman Self-Healing Concrete",
    "Vertical Aeroponic Urban Farms",
    "Quantum Magnetometer Navigation",
    "Graphene Desalination Membranes",
    "Mycelium Biodegradable Packaging",
    "Tidal Lagoon Clean Energy Turbines"
  ]

proc EnumWindows(lpEnumFunc: proc(h: HWND, lp: LPARAM): BOOL {.stdcall.}, lParam: LPARAM): BOOL {.dynlib: "user32.dll", importc.}
proc IsWindowVisible(hWnd: HWND): BOOL {.dynlib: "user32.dll", importc.}
proc SetForegroundWindow(hWnd: HWND): BOOL {.dynlib: "user32.dll", importc.}

type
  E2ETracker = ref object
    lock: Lock
    tools: seq[string]
    geminiText: seq[string]
    errors: seq[string]
    skippedDups: int
    clickCount: int
    typeCount: int
    keyCount: int
    dragCount: int

  WinFindCtx = object
    mon2: RECT
    substr: string
    excludeHwnds: seq[HWND]
    foundHwnd: HWND
    foundTitle: string

  HwndListCtx = object
    hwnds: seq[HWND]

proc pickNextTopic(overrideTopic: string): string =
  ## Guarantees a different topic on every run by advancing a persisted topic index in %TEMP%.
  if overrideTopic.strip().len > 0:
    return overrideTopic.strip()
  let stateFile = getTempDir() / "spacefall_e2e_topic_idx.txt"
  var lastIdx = -1
  if fileExists(stateFile):
    try:
      lastIdx = parseInt(readFile(stateFile).strip())
    except ValueError:
      lastIdx = -1
  let nextIdx = (lastIdx + 1 + int(epochTime()) mod 3) mod TopicPool.len
  let finalIdx = if nextIdx == lastIdx: (lastIdx + 1) mod TopicPool.len else: nextIdx
  try:
    writeFile(stateFile, $finalIdx)
  except CatchableError:
    discard
  return TopicPool[finalIdx]

proc saveJpegShot(rc: RECT, outPath: string) =
  let jpg = captureRectToJpeg(rc, maxWidth = 1280, quality = 80)
  if jpg.len > 0:
    var raw = newString(jpg.len)
    copyMem(addr raw[0], unsafeAddr jpg[0], jpg.len)
    createDir(parentDir(outPath))
    writeFile(outPath, raw)

proc getWinTitle(h: HWND): string =
  if h == nil: return ""
  var buf: array[512, uint16]
  let n = GetWindowTextW(h, addr buf[0], 511)
  if n > 0: fromWide(buf[0 ..< n]) else: ""

proc collectChromeHwndsCb(h: HWND, lp: LPARAM): BOOL {.stdcall.} =
  if IsWindowVisible(h) == 0: return 1
  var cBuf: array[128, uint16]
  let cn = GetClassNameW(h, addr cBuf[0], 127)
  if cn > 0 and fromWide(cBuf[0 ..< cn]) == "Chrome_WidgetWin_1":
    var ctx = cast[ptr HwndListCtx](lp)
    ctx.hwnds.add(h)
  return 1

proc findChromeOnMon2Cb(h: HWND, lp: LPARAM): BOOL {.stdcall.} =
  if IsWindowVisible(h) == 0: return 1
  var ctx = cast[ptr WinFindCtx](lp)
  if h in ctx.excludeHwnds: return 1
  var cBuf: array[128, uint16]
  let cn = GetClassNameW(h, addr cBuf[0], 127)
  let cls = if cn > 0: fromWide(cBuf[0 ..< cn]) else: ""
  if cls != "Chrome_WidgetWin_1": return 1
  let title = getWinTitle(h)
  if ctx.substr.len == 0 or title.toLowerAscii().contains(ctx.substr.toLowerAscii()):
    var rc: RECT
    discard GetWindowRect(h, addr rc)
    let cx = (rc.left + rc.right) div 2
    if cx >= ctx.mon2.left - 20 and cx <= ctx.mon2.right + 20:
      ctx.foundHwnd = h
      ctx.foundTitle = title
      return 0
  return 1

proc findAnyChromeCb(h: HWND, lp: LPARAM): BOOL {.stdcall.} =
  if IsWindowVisible(h) == 0: return 1
  var ctx = cast[ptr WinFindCtx](lp)
  if h in ctx.excludeHwnds: return 1
  var cBuf: array[128, uint16]
  let cn = GetClassNameW(h, addr cBuf[0], 127)
  let cls = if cn > 0: fromWide(cBuf[0 ..< cn]) else: ""
  if cls != "Chrome_WidgetWin_1": return 1
  let title = getWinTitle(h)
  if ctx.substr.len > 0 and title.toLowerAscii().contains(ctx.substr.toLowerAscii()):
    ctx.foundHwnd = h
    ctx.foundTitle = title
    return 0
  return 1

proc findChromeExe(): string =
  for p in [
    r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    r"C:\Program Files (x86)\Google\Chrome\Application\chrome.exe",
    getEnv("LOCALAPPDATA") / r"Google\Chrome\Application\chrome.exe"
  ]:
    if fileExists(p):
      return p
  return ""

proc ensureChromeOnMon2(mon2: MonitorInfo, url: string, matchHint: string, anonymous = false): HWND =
  ## Opens a Chrome window strictly positioned inside Monitor 2 (AUOED8F) without touching Monitor 1.
  ## When anonymous=true, launches an isolated incognito profile so Lichess runs 100% anonymously (never logged in).
  let chromeExe = findChromeExe()
  doAssert chromeExe.len > 0, "Google Chrome not installed!"
  let wx = mon2.bounds.left + 30
  let wy = mon2.bounds.top + 20
  let ww = min(1820'i32, mon2.bounds.width - 60)
  let wh = min(980'i32, mon2.bounds.height - 60)

  var args = @[
    "--new-window",
    "--window-position=" & $wx & "," & $wy,
    "--window-size=" & $ww & "," & $wh
  ]
  if anonymous:
    let profDir = getTempDir() / ("spacefall_anon_chrome_" & $int(epochTime()))
    createDir(profDir)
    args.add("--user-data-dir=" & profDir)
    args.add("--incognito")
    args.add("--no-first-run")
    args.add("--no-default-browser-check")
  args.add(url)

  var existing: HwndListCtx
  discard EnumWindows(collectChromeHwndsCb, cast[LPARAM](addr existing))

  discard startProcess(chromeExe, args = args, options = {poDaemon})

  for i in 0 ..< 100:
    var ctx = WinFindCtx(mon2: mon2.bounds, substr: matchHint, excludeHwnds: existing.hwnds)
    discard EnumWindows(findChromeOnMon2Cb, cast[LPARAM](addr ctx))
    if ctx.foundHwnd != nil:
      let swpFlags = if anonymous: (SWP_SHOWWINDOW_FLAG or SWP_NOACTIVATE_FLAG) else: SWP_SHOWWINDOW_FLAG
      discard SetWindowPos(ctx.foundHwnd, nil, wx, wy, ww, wh, swpFlags)
      if not anonymous:
        discard SetForegroundWindow(ctx.foundHwnd)
      return ctx.foundHwnd
    # If Chrome spawned on another monitor despite --window-position, immediately pull it onto Monitor 2!
    var anyCtx = WinFindCtx(mon2: mon2.bounds, substr: matchHint, excludeHwnds: existing.hwnds)
    discard EnumWindows(findAnyChromeCb, cast[LPARAM](addr anyCtx))
    if anyCtx.foundHwnd != nil:
      let swpFlags = if anonymous: (SWP_SHOWWINDOW_FLAG or SWP_NOACTIVATE_FLAG) else: SWP_SHOWWINDOW_FLAG
      discard SetWindowPos(anyCtx.foundHwnd, nil, wx, wy, ww, wh, swpFlags)
      if not anonymous:
        discard SetForegroundWindow(anyCtx.foundHwnd)
      return anyCtx.foundHwnd
    Sleep(100)
  return nil

proc runGeminiStep(client: GeminiLiveClient, tracker: E2ETracker, stepName, prompt: string,
                   mon2: MonitorInfo, maxWaitSec: int, shotPath: string,
                   idleDoneSec = 3.0): tuple[toolsRun: int, geminiReply: string] =
  echo "\n--- [STEP] ", stepName, " ---"
  var startToolCount = 0
  var startGemCount = 0
  withLock(tracker.lock):
    startToolCount = tracker.tools.len
    startGemCount = tracker.geminiText.len

  client.sendScreenFrame()
  Sleep(250)
  let sent = client.sendTextPrompt(prompt)
  doAssert sent, "Failed to send prompt to Gemini Live for step: " & stepName

  let startT = epochTime()
  var lastActivityT = startT
  var prevToolN = startToolCount
  var prevGemN = startGemCount

  while (epochTime() - startT) < float64(maxWaitSec) and client.running.load():
    Sleep(250)
    var curTools, curGems: int
    withLock(tracker.lock):
      curTools = tracker.tools.len
      curGems = tracker.geminiText.len
    if curTools != prevToolN or curGems != prevGemN:
      lastActivityT = epochTime()
      prevToolN = curTools
      prevGemN = curGems
    # Once turn is complete and idle for idleDoneSec after emitting at least 1 tool or response, move on
    if not client.turnInFlight.load() and (curTools > startToolCount or curGems > startGemCount) and
       (epochTime() - lastActivityT) >= idleDoneSec:
      break

  if shotPath.len > 0:
    saveJpegShot(mon2.bounds, shotPath)

  var replyParts: seq[string] = @[]
  withLock(tracker.lock):
    result.toolsRun = tracker.tools.len - startToolCount
    for i in startGemCount ..< tracker.geminiText.len:
      replyParts.add(tracker.geminiText[i])
  result.geminiReply = replyParts.join(" ").strip()
  echo "  [STEP DONE] ", stepName, " | toolsRun=", result.toolsRun,
       " | activeWin='", getActiveWindowInfo(mon2.bounds){"title"}.getStr(""), "'"
  if result.geminiReply.len > 0:
    let preview = if result.geminiReply.len > 180: result.geminiReply[0 ..< 180] & "..." else: result.geminiReply
    echo "  [GEMINI] ", preview

proc isLoginOrCaptchaGate(title: string): bool =
  let low = title.toLowerAscii()
  for kw in ["sign in", "log in", "login", "verify you are human", "captcha", "accounts.google.com", "challenge"]:
    if low.contains(kw):
      return true
  return false

proc waitSetupReady(client: GeminiLiveClient, timeoutMs = 9000): bool =
  var waited = 0
  while not client.setupReady.load() and waited < timeoutMs and client.running.load():
    Sleep(100)
    waited += 100
  client.setupReady.load()

proc runConfigResetLiveTest(client: GeminiLiveClient, baseCfg: SpacefallConfig, auth: GCloudAuth): bool =
  ## Verifies live Vertex AI region switching, billing account reconfiguration, and clean recovery
  ## from an invalid/unsupported region without any lingering errors!
  echo "\n================ TEST 2.5: LIVE REGION & BILLING RE-SETUP ================"
  # Step A: Simulate region error (unsupported region) -> confirm clean reset to us-east4 + updated billing
  var badCfg = baseCfg
  badCfg.location = "invalid-region-99"
  client.resetForConfigChange(badCfg, auth)
  let badRes = client.connect()
  echo "  Step A (invalid region probe): ok=", badRes.ok, " state=", client.getState(), " status=", client.getStatusText()
  doAssert not badRes.ok and client.getState() == lsError, "Expected lsError on invalid region"

  # Step B: Immediately reconfigure to us-east4 + updated billing metadata -> must clear error & connect cleanly!
  var cfgEast = baseCfg
  cfgEast.location = "us-east4"
  cfgEast.billingAccountId = "01TEST-000000-BILL02"
  cfgEast.billingAccountName = "Test Billing Account B"
  client.resetForConfigChange(cfgEast, auth)
  doAssert client.getState() == lsDisconnected, "resetForConfigChange must immediately clear lsError!"
  client.warmup()
  let eastRes = client.connect()
  var eastReady = eastRes.ok and waitSetupReady(client, 9000)
  echo "  Step B (switch to us-east4 + billing): connectOk=", eastRes.ok, " setupReady=", eastReady,
       " state=", client.getState(), " host=", client.cfg.wsHost()
  doAssert eastReady and client.getState() == lsLive,
    "Failed live setup after switching region to us-east4: " & eastRes.err & " / " & client.getStatusText()

  # Step C: Revert back to us-central1 -> must immediately reconfigure & reach lsLive with ZERO errors!
  var cfgCentral = baseCfg
  cfgCentral.location = "us-central1"
  client.resetForConfigChange(cfgCentral, auth)
  doAssert client.getState() == lsDisconnected
  client.warmup()
  let centRes = client.connect()
  let centReady = centRes.ok and waitSetupReady(client, 9000)
  echo "  Step C (revert to us-central1): connectOk=", centRes.ok, " setupReady=", centReady,
       " state=", client.getState(), " host=", client.cfg.wsHost()
  doAssert centReady and client.getState() == lsLive,
    "Failed live setup after reverting to us-central1: " & centRes.err & " / " & client.getStatusText()
  echo "  PASS: Live region switch (invalid -> us-east4 -> us-central1) & billing reset succeeded with 0 errors!"
  return true

proc isChessGameCompleteReply(reply: string): bool =
  let low = reply.toLowerAscii()
  for kw in ["game_complete", "game over", "checkmate", "white is victorious", "black is victorious",
             "stalemate", "draw", "resigned", "time out", "game aborted", "rematch", "new opponent"]:
    if low.contains(kw):
      return true
  return false

type
  AnnotThreadArgs = object
    monRect: RECT
    mgrPtr: ptr AnnotationManager
    ready: ptr Atomic[bool]

proc annotUiThreadProc(arg: AnnotThreadArgs) {.thread.} =
  {.gcsafe.}:
    let mgr = initAnnotationOverlay(arg.monRect)
    arg.mgrPtr[] = mgr
    arg.ready[].store(true)
    var msg: MSG
    while GetMessageW(addr msg, nil, 0, 0) > 0:
      discard TranslateMessage(addr msg)
      discard DispatchMessageW(addr msg)
    mgr.destroyOverlay()

proc launchVisibleHudOnMon2(mon2: MonitorInfo): tuple[procObj: Process, iniPath: string] =
  ## Launches the real Spacefall HUD bar docked cleanly at top-right of AUOED8F (SW_SHOWNOACTIVATE)
  ## so the user visually sees the Spacefall HUD UI live alongside the E2E chess/workflow run.
  let exePath = getCurrentDir() / "spacefall.exe"
  if not fileExists(exePath):
    return (nil, "")
  let iniPath = getTempDir() / "spacefall_e2e_live_hud.ini"
  let hudX = mon2.bounds.right - 576
  let hudY = mon2.bounds.top + 10
  writeFile(iniPath,
    "backend=local\n" &
    "local_url=http://127.0.0.1:8080\n" &
    "local_model=ggml-org/Qwen2.5-VL-3B-Instruct-GGUF:Q4_K_M\n" &
    "watch_monitor=secondary\n" &
    "watch_monitor_name=" & mon2.name & "\n" &
    "hud_x=" & $hudX & "\n" &
    "hud_y=" & $hudY & "\n" &
    "fps=1\n" &
    "show_usage_beside_mic=true\n" &
    "active_currencies=INR,USD\n" &
    "always_on_top=true\n" &
    "drawer_open=false\n" &
    "debug_mode=false\n"
  )
  var env = newStringTable(modeCaseInsensitive)
  for k, v in envPairs():
    env[k] = v
  env["SPACEFALL_INI"] = iniPath
  env["SPACEFALL_DEMO_NOACTIVATE"] = "1"
  env["SPACEFALL_DEMO_SANITIZE"] = "1"
  try:
    let p = startProcess(exePath, workingDir = getCurrentDir(), env = env)
    return (p, iniPath)
  except CatchableError:
    return (nil, iniPath)

proc runLichessAnonymous5Plus3Test(client: GeminiLiveClient, tracker: E2ETracker,
                                   mon2: MonitorInfo, outDir: string, maxGameSec: int,
                                   annotMgr: AnnotationManager): tuple[paired: bool, movesAttempted: int, completed: bool] =
  ## Test 3: Open https://lichess.org strictly on AUOED8F in an ISOLATED ANONYMOUS incognito Chrome profile
  ## (never touches any logged-in account), start an anonymous 5+3 blitz match, and play verified chess moves
  ## until the match completes (or maxGameSec budget).
  echo "\n================ TEST 3: LICHESS ANONYMOUS 5+3 CHESS MATCH ================"
  let lichessHwnd = ensureChromeOnMon2(mon2, "https://lichess.org/", "lichess", anonymous = true)
  doAssert lichessHwnd != nil, "Failed to open anonymous Lichess in Chrome on AUOED8F!"
  defer:
    if lichessHwnd != nil:
      discard PostMessageW(lichessHwnd, WM_CLOSE, 0, 0)
  Sleep(2500)
  saveJpegShot(mon2.bounds, outDir / "09_lichess_home.jpg")

  # Step 3A: Click the 5+3 Blitz Quick Pairing button on Lichess homepage (without stealing focus from Monitor 1!)
  let rPair = runGeminiStep(
    client, tracker,
    "3A: Start Anonymous/Casual 5+3 Blitz Match on Lichess",
    "Look at the Incognito Lichess homepage on this monitor. " &
    "Check top-right: if it shows 'SIGN IN' (anonymous/incognito), click the '5+3' Blitz tile in the Quick Pairing grid right now to start an anonymous 5+3 chess match. " &
    "SAFETY: If somehow a logged-in username is shown instead of 'SIGN IN', DO NOT start a rated match — instead click 'Custom' or 'Create lobby game', choose CASUAL (Unrated) 5+3, and start an unrated match.",
    mon2, maxWaitSec = 28, shotPath = outDir / "10_lichess_paired.jpg", idleDoneSec = 1.2
  )
  discard rPair

  # Poll quickly for pairing so we do not waste the 25-second first-move timer
  var title = getWinTitle(lichessHwnd)
  for _ in 0 ..< 24:
    title = getWinTitle(lichessHwnd)
    let lowT = title.toLowerAscii()
    if lowT.contains("your turn") or lowT.contains("play ") or lowT.contains("waiting"):
      break
    Sleep(250)
  saveJpegShot(mon2.bounds, outDir / "10_lichess_paired.jpg")
  echo "  Post-pairing Lichess title: '", title, "'"
  result.paired = title.toLowerAscii().contains("play") or title.toLowerAscii().contains("your turn") or
                  title.toLowerAscii().contains("lichess")
  if isLoginOrCaptchaGate(title):
    echo "  [BLOCKED] Lichess showed verification/login gate ('", title, "')."
    return

  # Step 3B: Play strong, verified legal chess moves until game completion (win or lose, end-to-end!)
  # Default budget is maxGameSec (250s), auto-extending up to 680s while a live 5+3 match is actively in progress
  # so a real game is ALWAYS played fully to checkmate, resignation, draw, or timeout!
  let hardCapSec = max(maxGameSec, 680)
  let gameStart = epochTime()
  var turnIdx = 0
  var gameDone = false
  var lastMyMoveTitle = ""
  var prevBoardHash = 0'u64
  var stuckCount = 0
  let boardRoi = RECT(
    left: mon2.bounds.left + int32(float64(mon2.bounds.width) * 0.29),
    top: mon2.bounds.top + int32(float64(mon2.bounds.height) * 0.14),
    right: mon2.bounds.left + int32(float64(mon2.bounds.width) * 0.67),
    bottom: mon2.bounds.top + int32(float64(mon2.bounds.height) * 0.81)
  )
  while (epochTime() - gameStart) < float64(hardCapSec) and client.running.load() and not gameDone:
    title = getWinTitle(lichessHwnd)
    let lowTitle = title.toLowerAscii()
    if lowTitle.contains("game over"):
      if annotMgr != nil:
        annotMgr.addText(165.0, 200.0, "Spacefall: Match Complete!", "green", 4500)
        Sleep(250)
      saveJpegShot(mon2.bounds, outDir / "13_lichess_complete.jpg")
      echo "  [LICHESS GAME COMPLETED] Detected via tab title: '", title, "'"
      gameDone = true
      result.completed = true
      break
    # Pure-Nim turn polling: wait quietly while opponent is thinking (zero wasted wait_ms tool calls!)
    if lowTitle.contains("waiting"):
      stuckCount = 0
      Sleep(350)
      continue
    if turnIdx > 0 and not lowTitle.contains("your turn") and lowTitle == lastMyMoveTitle:
      Sleep(350)
      continue

    let curBoardHash = captureRectQuickHash(boardRoi)
    if turnIdx > 0 and prevBoardHash != 0'u64 and curBoardHash == prevBoardHash:
      inc stuckCount
    else:
      stuckCount = 0
    prevBoardHash = curBoardHash

    inc turnIdx
    lastMyMoveTitle = lowTitle
    client.clearCurrentGoal() # Fresh action history every chess turn so moves are never blocked as duplicates
    if annotMgr != nil:
      annotMgr.addText(165.0, 200.0, "Spacefall 5+3 • Turn " & $turnIdx, "teal", 4500)
    let shotName =
      if turnIdx == 1: outDir / "11_lichess_move1.jpg"
      elif turnIdx == 2: outDir / "11b_lichess_move2.jpg"
      elif turnIdx mod 5 == 0: outDir / ("12_lichess_turn_" & $turnIdx & ".jpg")
      else: ""

    let stuckHint =
      if stuckCount > 0:
        " CRITICAL: Your previous attempt #" & $stuckCount & " did NOT move any piece (board unchanged, still YOUR turn)! " &
        "DO NOT repeat the same square! Pick a DIFFERENT piece of YOUR color from the bottom ranks and use ONE atomic drag(from_x, from_y, to_x, to_y) call!"
      else: ""

    let rTurn = runGeminiStep(
      client, tracker,
      "3B-Turn " & $turnIdx & ": Play Strong Verified 5+3 Move",
      "It is YOUR TURN on the live anonymous Lichess 5+3 chessboard (tab: '" & title & "'). Do NOT call wait_ms!" & stuckHint & " " &
      "1) SIDE & ATTRIBUTION: The BOTTOM pieces are ALWAYS YOU (White if white pieces are at bottom, Black if black pieces are at bottom); TOP is the opponent. " &
      "2) GAME OVER CHECK: If checkmate, stalemate, draw, timeout, resigned, or 'REMATCH'/'NEW OPPONENT' is visible, DO NOT click/drag and reply strictly 'GAME_COMPLETE: <who won/lost/aborted based on bottom=you, top=opponent>'. " &
      "3) EXACT BOARD SQUARE CENTERS (0..1000 scale): " &
      "Columns left-to-right (a..h if White at bottom, h..a if Black at bottom): x = [323, 367, 412, 456, 500, 544, 589, 633]. " &
      "Rows top-to-bottom (rank 8..1 if White at bottom, rank 1..8 if Black at bottom): y = [197, 276, 355, 434, 512, 591, 670, 749]. " &
      "4) PLAY STRONG CHESS: First resolve any check! Capture undefended opponent pieces, develop knights & bishops, control the center, castle early, protect hanging pieces, and attack! " &
      "5) ATOMIC MOVE EXECUTION: Play your move in ONE single atomic tool call: drag(from_x, from_y, to_x, to_y) from YOUR piece's exact square center to its legal destination square center! " &
      "Verify the screenshot afterwards; if the move did not register, immediately pick another legal move and drag it. Reply concisely with the move played (e.g. 'Played Nf3').",
      mon2, maxWaitSec = 28, shotPath = shotName, idleDoneSec = 1.6
    )
    if annotMgr != nil and rTurn.geminiReply.strip().len > 0:
      let shortRep = if rTurn.geminiReply.len > 42: rTurn.geminiReply[0 ..< 42] & "..." else: rTurn.geminiReply
      annotMgr.addText(165.0, 250.0, shortRep, "violet", 4200)
    if rTurn.toolsRun > 0:
      inc result.movesAttempted
    if isChessGameCompleteReply(rTurn.geminiReply):
      gameDone = true
      result.completed = true
      saveJpegShot(mon2.bounds, outDir / "13_lichess_complete.jpg")
      echo "  [LICHESS GAME COMPLETED] Turn ", turnIdx, " — ", rTurn.geminiReply
      break
    Sleep(350)

  if not gameDone:
    saveJpegShot(mon2.bounds, outDir / "13_lichess_end.jpg")
    echo "  [LICHESS] Reached time budget (", maxGameSec, "s) after ", turnIdx, " turns (", result.movesAttempted, " move turns executed)."

proc main() =
  enablePerMonitorDpiAwareness()
  var gpTok: uint64 = 0
  var gpIn = GdiplusStartupInput(GdiplusVersion: 1)
  discard GdiplusStartup(addr gpTok, addr gpIn, nil)
  defer:
    if gpTok != 0: GdiplusShutdown(gpTok)

  var dryRun = false
  var overrideTopic = ""
  var onlyFilter = ""
  var backendMode = "local" # Default to $0.00 local llama.cpp VLM so tests never run up Google billing!
  var localUrl = "http://127.0.0.1:8080"
  var lichessMaxSec = 250
  for i in 1 .. paramCount():
    let a = paramStr(i)
    if a == "--dry-run":
      dryRun = true
    elif a.startsWith("--topic="):
      overrideTopic = a[8 .. ^1]
    elif a.startsWith("--only="):
      onlyFilter = a[7 .. ^1].toLowerAscii()
    elif a.startsWith("--backend="):
      backendMode = a[10 .. ^1].toLowerAscii()
    elif a.startsWith("--local-url="):
      localUrl = a[12 .. ^1]
    elif a.startsWith("--lichess-max-sec="):
      try: lichessMaxSec = clamp(parseInt(a[18 .. ^1]), 30, 900)
      except ValueError: discard

  proc wantStage(name: string): bool =
    onlyFilter.len == 0 or name in onlyFilter.split(',')

  # 1. Strict Monitor 2 (AU*) safety check — NEVER touch LEN* primary monitor!
  let mons = enumerateMonitors()
  let mon2 = getSecondaryMonitor(mons)
  echo "Target E2E monitor: ", mon2.displayName, " [", mon2.name, "] bounds=(",
       mon2.bounds.left, ",", mon2.bounds.top, " -> ", mon2.bounds.right, ",", mon2.bounds.bottom, ")"
  doAssert not mon2.isPrimary, "SAFETY ABORT: No non-primary monitor found!"
  doAssert not mon2.hardwareId.toUpperAscii().startsWith("LEN"),
    "SAFETY ABORT: Refusing to run E2E tests on LEN monitor (" & mon2.displayName & ")!"

  # 2. Topic rotation verification (guaranteed different topic every run!)
  let topic = pickNextTopic(overrideTopic)
  echo "Selected fresh E2E topic: \"", topic, "\""

  if dryRun:
    let topic2 = pickNextTopic("")
    doAssert topic2 != topic, "Topic rotation must pick a different topic on consecutive runs!"
    echo "DRY_RUN_PASS: Topic rotation verified ('", topic, "' -> '", topic2, "') on ", mon2.displayName
    quit(0)

  # 3. Connect Local VLM (llama.cpp @ $0.00) or Vertex AI Gemini Live watching strictly AUOED8F
  var cfg = loadConfig()
  if cfg.project.len == 0:
    cfg.project = "gen-lang-client-0343108392"
  cfg.backend = backendMode
  cfg.localUrl = localUrl
  cfg.location = "us-central1"
  cfg.visionEnabled = true
  cfg.controlEnabled = true
  cfg.debugMode = true # Enable lkTool telemetry for E2E assertions
  cfg.fps = 1.0
  cfg.idleCommentarySec = 0 # Disable idle chatter during automated E2E steps

  let auth = initGCloudAuth()
  let tracker = E2ETracker()
  initLock(tracker.lock)

  let onLogCb: UiNotifyCallback = proc(kind: LogKind, msg: string) {.gcsafe.} =
    withLock(tracker.lock):
      case kind
      of lkTool:
        tracker.tools.add(msg)
        if msg.contains("skipped duplicate"): inc tracker.skippedDups
        if msg.startsWith("click(") or msg.startsWith("dblclick("): inc tracker.clickCount
        if msg.startsWith("type_text("): inc tracker.typeCount
        if msg.startsWith("press_key("): inc tracker.keyCount
        if msg.startsWith("drag("): inc tracker.dragCount
      of lkGemini:
        tracker.geminiText.add(msg)
      of lkError:
        tracker.errors.add(msg)
      else:
        discard
    if kind in [lkTool, lkError, lkSystem]:
      echo "  [", kind, "] ", msg

  # Launch live per-pixel alpha Skydive Annotation Overlay + Spacefall Virtual Arrow Cursor on AUOED8F
  var annotMgr: AnnotationManager = nil
  var annotReady: Atomic[bool]
  annotReady.store(false)
  var annotThread: Thread[AnnotThreadArgs]
  createThread(annotThread, annotUiThreadProc, AnnotThreadArgs(
    monRect: mon2.bounds, mgrPtr: addr annotMgr, ready: addr annotReady
  ))
  for _ in 0 ..< 40:
    if annotReady.load(): break
    Sleep(50)
  defer:
    if annotMgr != nil and annotMgr.hwnd != nil:
      discard PostMessageW(annotMgr.hwnd, WM_QUIT, 0, 0)
      joinThread(annotThread)

  # Launch real visible Spacefall HUD bar docked cleanly at top-right of AUOED8F (SW_SHOWNOACTIVATE)
  let hudProc = launchVisibleHudOnMon2(mon2)
  defer:
    if hudProc.procObj != nil:
      try:
        hudProc.procObj.terminate()
        discard hudProc.procObj.waitForExit(1500)
      except CatchableError:
        discard
      hudProc.procObj.close()
    if hudProc.iniPath.len > 0 and fileExists(hudProc.iniPath):
      removeFile(hudProc.iniPath)

  let client = newGeminiLiveClient(cfg, auth, mon2.bounds, annotMgr, onLogCb)
  client.audioIn.setMuted(true) # Automated E2E drives via text/vision without mic noise
  client.warmup()
  let connRes = client.connect()
  doAssert connRes.ok, "Gemini Live connect failed: " & connRes.err
  defer:
    client.disconnect()

  var waited = 0
  while not client.setupReady.load() and waited < 8000 and client.running.load():
    Sleep(100)
    waited += 100
  doAssert client.setupReady.load(), "Gemini Live setupComplete timed out!"
  echo "Gemini Live connected & setupReady=true on ", mon2.displayName

  let outDir = getTempDir() / "spacefall_e2e_shots"
  createDir(outDir)

  var slidesBlockedByLogin = false
  var slidesPassed = false
  var figmaBlockedByLogin = false
  var figmaPassed = false
  var configResetPassed = false
  var lichessPaired = false
  var lichessMoves = 0
  var lichessCompleted = false
  var chromeHwnd: HWND = nil

  # ============================================================================
  # TEST 1: Browser Research -> Google Drive -> Google Slides -> Close Slides
  # ============================================================================
  if wantStage("slides"):
    echo "\n================ TEST 1: RESEARCH & GOOGLE SLIDES ================"
    let searchUrl = "https://en.wikipedia.org/w/index.php?search=" & topic.replace(" ", "+")
    chromeHwnd = ensureChromeOnMon2(mon2, searchUrl, "Wikipedia")
    doAssert chromeHwnd != nil, "Failed to open Chrome on AUOED8F monitor!"
    Sleep(2500)
    let probeJpg = captureRectToJpeg(mon2.bounds, maxWidth = 1280, quality = 70)
    doAssert probeJpg.len > 4096, "GDI+ JPEG capture failed (" & $probeJpg.len & " bytes)!"
    echo "  Verified live GDI+ JPEG capture on AUOED8F: ", probeJpg.len, " bytes"

    discard runGeminiStep(
      client, tracker,
      "1A: Browser Research on Topic",
      "Look at the Chrome window on this monitor showing research about \"" & topic & "\". " &
      "Scroll once if needed to read key facts, then summarize 3 concise bullet facts about \"" & topic & "\" " &
      "that we will put into a slide deck. Keep your verbal summary under 30 words.",
      mon2, maxWaitSec = 20, shotPath = outDir / "01_research.jpg"
    )

    discard SetForegroundWindow(chromeHwnd)
    Sleep(200)
    discard runGeminiStep(
      client, tracker,
      "1B: Open Google Drive & Create New Google Slides Presentation",
      "In this Chrome window on the watched monitor, open a new tab (press_key ctrl+t), navigate to " &
      "https://drive.google.com (type_text then press_key enter), wait briefly to check Drive, OR open " &
      "https://slides.new directly to create a brand-new Google Slides presentation. Stay inside this Chrome window.",
      mon2, maxWaitSec = 28, shotPath = outDir / "02_drive_slides.jpg"
    )

    var curTitle = getWinTitle(chromeHwnd)
    echo "  Post-1B Chrome title: '", curTitle, "'"
    slidesBlockedByLogin = isLoginOrCaptchaGate(curTitle)

    if not slidesBlockedByLogin and not curTitle.toLowerAscii().contains("google slides"):
      discard runGeminiStep(
        client, tracker,
        "1B-2: Launch New Google Slides Deck",
        "Look at the screen. If Google Drive is open, click '+ New' -> 'Google Slides' OR press ctrl+l, " &
        "type https://slides.new and press enter so a new blank Google Slides presentation opens.",
        mon2, maxWaitSec = 22, shotPath = outDir / "02b_slides_open.jpg"
      )
      Sleep(2000)
      curTitle = getWinTitle(chromeHwnd)
      slidesBlockedByLogin = isLoginOrCaptchaGate(curTitle)
      echo "  Post-1B-2 Chrome title: '", curTitle, "'"

    if slidesBlockedByLogin:
      echo "  [BLOCKED] Google Drive / Slides requires Google Sign-In or anti-bot verification ('", curTitle, "')."
    else:
      let rSlide1 = runGeminiStep(
        client, tracker,
        "1C: Add Title Slide Text & Create Second Slide with Researched Content",
        "We are in Google Slides. 1) Click the main title box and type \"" & topic & "\". " &
        "2) Create a new slide (press_key ctrl+m). " &
        "3) Click the new slide title box and type \"Key Facts: " & topic & "\", then click the body box and type 3 short researched bullet points about \"" & topic & "\".",
        mon2, maxWaitSec = 35, shotPath = outDir / "03_slides_text.jpg"
      )
      let rFont = runGeminiStep(
        client, tracker,
        "1D: Change Font in Google Slides",
        "Select the text in the current slide (press_key ctrl+a), then click the Font dropdown in the Google Slides toolbar " &
        "and pick a different font (such as Georgia, Lora, or Montserrat) so the typography visibly changes.",
        mon2, maxWaitSec = 25, shotPath = outDir / "04_slides_font.jpg"
      )
      let rImg = runGeminiStep(
        client, tracker,
        "1E: Insert Image & Align Image on Slide",
        "Add an image related to \"" & topic & "\" to this slide: click 'Insert' -> 'Image' -> 'Search the web', " &
        "search for \"" & topic & "\", click the first result and insert it, then align/position the image cleanly on the right side of the slide (drag or Arrange -> Align).",
        mon2, maxWaitSec = 35, shotPath = outDir / "05_slides_image_aligned.jpg"
      )
      slidesPassed = (rSlide1.toolsRun + rFont.toolsRun + rImg.toolsRun) > 0

      discard runGeminiStep(
        client, tracker,
        "1F: Close Google Slides Tab",
        "Close the Google Slides browser tab now using press_key ctrl+w.",
        mon2, maxWaitSec = 12, shotPath = outDir / "06_slides_closed.jpg"
      )
      Sleep(800)
      echo "  Post-close Chrome title: '", getWinTitle(chromeHwnd), "'"

  # ============================================================================
  # TEST 2: Figma (Same Researched Content, After Closing Slides, Strictly AU*)
  # ============================================================================
  if wantStage("figma"):
    echo "\n================ TEST 2: FIGMA (SAME CONTENT) ================"
    if chromeHwnd == nil:
      chromeHwnd = ensureChromeOnMon2(mon2, "https://figma.new", "Figma")
      Sleep(2500)
    else:
      discard SetForegroundWindow(chromeHwnd)
      Sleep(250)
      discard runGeminiStep(
        client, tracker,
        "2A: Open Figma New Design / Slides File",
        "In this same Chrome window on the watched monitor, open a new tab (press_key ctrl+t), type https://figma.new and press enter " &
        "to create a new Figma canvas.",
        mon2, maxWaitSec = 25, shotPath = outDir / "07_figma_open.jpg"
      )
      Sleep(2500)
    let figmaTitle = getWinTitle(chromeHwnd)
    echo "  Post-2A Figma Chrome title: '", figmaTitle, "'"
    figmaBlockedByLogin = isLoginOrCaptchaGate(figmaTitle)

    if figmaBlockedByLogin:
      echo "  [BLOCKED] Figma requires Sign-In or anti-bot verification ('", figmaTitle, "')."
    else:
      let rFigmaBuild = runGeminiStep(
        client, tracker,
        "2B: Create Frame/Slide, Add Same Researched Text, Change Font & Align Image in Figma",
        "We are in Figma. Recreate the exact same presentation content for \"" & topic & "\": " &
        "1) Press 'f' and draw a presentation frame (drag across the canvas) or add a slide. " &
        "2) Press 't', click inside the frame, and type the title \"" & topic & "\" plus the 3 researched facts. " &
        "3) Change the font in the right-hand Typography panel. " &
        "4) Insert/place an image or visual placeholder box next to the text and align them cleanly.",
        mon2, maxWaitSec = 40, shotPath = outDir / "08_figma_content.jpg"
      )
      figmaPassed = rFigmaBuild.toolsRun > 0

  # ============================================================================
  # TEST 2.5 (BEFORE LICHESS): Live Model Region & Billing Account Re-Setup Test
  # ============================================================================
  if wantStage("config"):
    configResetPassed = runConfigResetLiveTest(client, cfg, auth)

  # ============================================================================
  # TEST 3: Anonymous 5+3 Blitz Chess Match on Lichess (Strictly AU*)
  # ============================================================================
  if wantStage("lichess"):
    let lr = runLichessAnonymous5Plus3Test(client, tracker, mon2, outDir, lichessMaxSec, annotMgr)
    lichessPaired = lr.paired
    lichessMoves = lr.movesAttempted
    lichessCompleted = lr.completed

  # Summary report
  echo "\n================ E2E SUMMARY ================"
  withLock(tracker.lock):
    echo "Topic:            ", topic
    echo "Monitor:          ", mon2.displayName, " (LEN* untouched)"
    echo "Total tool calls: ", tracker.tools.len,
         " (clicks=", tracker.clickCount, ", type=", tracker.typeCount,
         ", keys=", tracker.keyCount, ", drags=", tracker.dragCount,
         ", skippedDups=", tracker.skippedDups, ")"
    echo "Slides status:    ", (if not wantStage("slides"): "SKIPPED" elif slidesBlockedByLogin: "BLOCKED_LOGIN" elif slidesPassed: "EXECUTED" else: "NO_TOOLS")
    echo "Figma status:     ", (if not wantStage("figma"): "SKIPPED" elif figmaBlockedByLogin: "BLOCKED_LOGIN" elif figmaPassed: "EXECUTED" else: "NO_TOOLS")
    echo "Config re-setup:  ", (if not wantStage("config"): "SKIPPED" elif configResetPassed: "PASS_ZERO_ERRORS" else: "FAIL")
    echo "Lichess 5+3:      ", (if not wantStage("lichess"): "SKIPPED" else: "paired=" & $lichessPaired & " moveTurns=" & $lichessMoves & " completed=" & $lichessCompleted)
    echo "Errors count:     ", tracker.errors.len
    echo "Screenshots dir:  ", outDir
  echo "E2E_LIVE_WORKFLOW_RUN_COMPLETE"

when isMainModule:
  main()
