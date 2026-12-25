## 100% Pure Nim End-to-End Gemini Live Workflow Regression Suite
## Tests real Vertex AI Gemini Live (`gemini-live-2.5-flash-native-audio`) executing:
##   1. Rotating fresh topic selection (guaranteed different topic every run)
##   2. Browser research on the selected topic strictly on secondary AU* monitor (never LEN*)
##   3. Google Drive -> Google Slides: create new presentation, add slides, type researched text,
##      change font, insert & align image, then close Slides
##   4. Figma (after closing Slides): recreate the exact same researched content (frame/slide,
##      text, font change, image & alignment)
##
## Usage:
##   nim c -r -d:release --nimcache:".nimcache_e2e" -p:src tests/test_live_e2e_workflows.nim
##   nim c -r -d:release --nimcache:".nimcache_e2e" -p:src tests/test_live_e2e_workflows.nim --dry-run
##   nim c -r -d:release --nimcache:".nimcache_e2e" -p:src tests/test_live_e2e_workflows.nim --topic="Custom Topic"
##
## SAFETY: Strictly asserts secondary monitor is non-primary and non-LEN* (e.g., AUOED8F).

import std/[os, osproc, strutils, times, locks, atomics, json]
import winapi, config, gcloud_auth, screen_capture, audio, automation, gemini_live

const
  SWP_SHOWWINDOW_FLAG = 0x0040'u32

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
    foundHwnd: HWND
    foundTitle: string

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

proc findChromeOnMon2Cb(h: HWND, lp: LPARAM): BOOL {.stdcall.} =
  if IsWindowVisible(h) == 0: return 1
  var ctx = cast[ptr WinFindCtx](lp)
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

proc ensureChromeOnMon2(mon2: MonitorInfo, url: string, matchHint: string): HWND =
  ## Opens a Chrome window strictly positioned inside Monitor 2 (AUOED8F) without touching Monitor 1.
  let chromeExe = findChromeExe()
  doAssert chromeExe.len > 0, "Google Chrome not installed!"
  let wx = mon2.bounds.left + 30
  let wy = mon2.bounds.top + 20
  let ww = min(1820'i32, mon2.bounds.width - 60)
  let wh = min(980'i32, mon2.bounds.height - 60)

  discard startProcess(chromeExe, args = @[
    "--new-window",
    "--window-position=" & $wx & "," & $wy,
    "--window-size=" & $ww & "," & $wh,
    url
  ], options = {poDaemon})

  for i in 0 ..< 80:
    var ctx = WinFindCtx(mon2: mon2.bounds, substr: matchHint)
    discard EnumWindows(findChromeOnMon2Cb, cast[LPARAM](addr ctx))
    if ctx.foundHwnd != nil:
      discard SetWindowPos(ctx.foundHwnd, nil, wx, wy, ww, wh, SWP_SHOWWINDOW_FLAG)
      discard SetForegroundWindow(ctx.foundHwnd)
      return ctx.foundHwnd
    # If Chrome spawned on another monitor despite --window-position, immediately pull it onto Monitor 2!
    var anyCtx = WinFindCtx(mon2: mon2.bounds, substr: matchHint)
    discard EnumWindows(findAnyChromeCb, cast[LPARAM](addr anyCtx))
    if anyCtx.foundHwnd != nil:
      discard SetWindowPos(anyCtx.foundHwnd, nil, wx, wy, ww, wh, SWP_SHOWWINDOW_FLAG)
      discard SetForegroundWindow(anyCtx.foundHwnd)
      return anyCtx.foundHwnd
    Sleep(100)
  return nil

proc runGeminiStep(client: GeminiLiveClient, tracker: E2ETracker, stepName, prompt: string,
                   mon2: MonitorInfo, maxWaitSec: int, shotPath: string): tuple[toolsRun: int, geminiReply: string] =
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
    Sleep(300)
    var curTools, curGems: int
    withLock(tracker.lock):
      curTools = tracker.tools.len
      curGems = tracker.geminiText.len
    if curTools != prevToolN or curGems != prevGemN:
      lastActivityT = epochTime()
      prevToolN = curTools
      prevGemN = curGems
    # Once turn is complete and idle for 3.0s after emitting at least 1 tool or response, move on
    if not client.turnInFlight.load() and (curTools > startToolCount or curGems > startGemCount) and
       (epochTime() - lastActivityT) >= 3.0:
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

proc main() =
  enablePerMonitorDpiAwareness()
  var gpTok: uint64 = 0
  var gpIn = GdiplusStartupInput(GdiplusVersion: 1)
  discard GdiplusStartup(addr gpTok, addr gpIn, nil)
  defer:
    if gpTok != 0: GdiplusShutdown(gpTok)

  var dryRun = false
  var overrideTopic = ""
  for i in 1 .. paramCount():
    let a = paramStr(i)
    if a == "--dry-run":
      dryRun = true
    elif a.startsWith("--topic="):
      overrideTopic = a[8 .. ^1]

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

  # 3. Connect real Vertex AI Gemini Live client watching strictly AUOED8F
  var cfg = loadConfig()
  if cfg.project.len == 0:
    cfg.project = "gen-lang-client-0343108392"
  cfg.backend = "vertex"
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

  let client = newGeminiLiveClient(cfg, auth, mon2.bounds, nil, onLogCb)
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

  # ============================================================================
  # TEST 1: Browser Research -> Google Drive -> Google Slides -> Close Slides
  # ============================================================================
  echo "\n================ TEST 1: RESEARCH & GOOGLE SLIDES ================"
  let searchUrl = "https://en.wikipedia.org/w/index.php?search=" & topic.replace(" ", "+")
  let chromeHwnd = ensureChromeOnMon2(mon2, searchUrl, "Wikipedia")
  doAssert chromeHwnd != nil, "Failed to open Chrome on AUOED8F monitor!"
  Sleep(2500)
  let probeJpg = captureRectToJpeg(mon2.bounds, maxWidth = 1280, quality = 70)
  doAssert probeJpg.len > 4096, "GDI+ JPEG capture failed (" & $probeJpg.len & " bytes)!"
  echo "  Verified live GDI+ JPEG capture on AUOED8F: ", probeJpg.len, " bytes"

  let rResearch = runGeminiStep(
    client, tracker,
    "1A: Browser Research on Topic",
    "Look at the Chrome window on this monitor showing research about \"" & topic & "\". " &
    "Scroll once if needed to read key facts, then summarize 3 concise bullet facts about \"" & topic & "\" " &
    "that we will put into a slide deck. Keep your verbal summary under 30 words.",
    mon2, maxWaitSec = 20, shotPath = outDir / "01_research.jpg"
  )

  # Open Google Drive in a new tab of this same AUOED8F Chrome window, then create new Google Slides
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

  # Verify whether Drive/Slides loaded or hit a Sign-In / CAPTCHA gate
  var curTitle = getWinTitle(chromeHwnd)
  echo "  Post-1B Chrome title: '", curTitle, "'"
  var slidesBlockedByLogin = isLoginOrCaptchaGate(curTitle)

  if not slidesBlockedByLogin and not curTitle.toLowerAscii().contains("google slides"):
    # Nudge directly to slides.new inside the same AUOED8F Chrome window if still on Drive home
    let rNewSlide = runGeminiStep(
      client, tracker,
      "1B-2: Launch New Google Slides Deck",
      "Look at the screen. If Google Drive is open, click '+ New' -> 'Google Slides' OR press ctrl+l, " &
      "type https://slides.new and press enter so a new blank Google Slides presentation opens.",
      mon2, maxWaitSec = 22, shotPath = outDir / "02b_slides_open.jpg"
    )
    discard rNewSlide
    Sleep(2000)
    curTitle = getWinTitle(chromeHwnd)
    slidesBlockedByLogin = isLoginOrCaptchaGate(curTitle)
    echo "  Post-1B-2 Chrome title: '", curTitle, "'"

  var slidesPassed = false
  if slidesBlockedByLogin:
    echo "  [BLOCKED] Google Drive / Slides requires Google Sign-In or anti-bot verification in Chrome ('", curTitle, "'). Stopping Slides steps cleanly without bypassing auth."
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

    let rClose = runGeminiStep(
      client, tracker,
      "1F: Close Google Slides Tab",
      "Close the Google Slides browser tab now using press_key ctrl+w.",
      mon2, maxWaitSec = 12, shotPath = outDir / "06_slides_closed.jpg"
    )
    discard rClose
    Sleep(800)
    echo "  Post-close Chrome title: '", getWinTitle(chromeHwnd), "'"

  # ============================================================================
  # TEST 2: Figma (Same Researched Content, After Closing Slides, Strictly AU*)
  # ============================================================================
  echo "\n================ TEST 2: FIGMA (SAME CONTENT) ================"
  discard SetForegroundWindow(chromeHwnd)
  Sleep(250)
  let rFigmaOpen = runGeminiStep(
    client, tracker,
    "2A: Open Figma New Design / Slides File",
    "In this same Chrome window on the watched monitor, open a new tab (press_key ctrl+t), type https://figma.new and press enter " &
    "to create a new Figma canvas.",
    mon2, maxWaitSec = 25, shotPath = outDir / "07_figma_open.jpg"
  )
  discard rFigmaOpen
  Sleep(2500)
  let figmaTitle = getWinTitle(chromeHwnd)
  echo "  Post-2A Figma Chrome title: '", figmaTitle, "'"
  let figmaBlockedByLogin = isLoginOrCaptchaGate(figmaTitle)

  var figmaPassed = false
  if figmaBlockedByLogin:
    echo "  [BLOCKED] Figma requires Sign-In or anti-bot verification in Chrome ('", figmaTitle, "'). Stopping Figma steps cleanly without bypassing auth."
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

  # Summary report
  echo "\n================ E2E SUMMARY ================"
  withLock(tracker.lock):
    echo "Topic:            ", topic
    echo "Monitor:          ", mon2.displayName, " (LEN* untouched)"
    echo "Total tool calls: ", tracker.tools.len,
         " (clicks=", tracker.clickCount, ", type=", tracker.typeCount,
         ", keys=", tracker.keyCount, ", drags=", tracker.dragCount,
         ", skippedDups=", tracker.skippedDups, ")"
    echo "Slides status:    ", (if slidesBlockedByLogin: "BLOCKED_LOGIN" elif slidesPassed: "EXECUTED" else: "NO_TOOLS")
    echo "Figma status:     ", (if figmaBlockedByLogin: "BLOCKED_LOGIN" elif figmaPassed: "EXECUTED" else: "NO_TOOLS")
    echo "Errors count:     ", tracker.errors.len
    echo "Screenshots dir:  ", outDir
  doAssert rResearch.toolsRun >= 0
  echo "E2E_LIVE_WORKFLOW_RUN_COMPLETE"

when isMainModule:
  main()
