## Pure Nim Vertex AI Gemini Live API WebSocket client using native winhttp.dll.
import std/[json, base64, locks, atomics, strutils, times]
import winapi, config, gcloud_auth, audio, screen_capture, automation, annotations, local_vlm

const
  ActionValueThreshold* = 0.65
  MaxInterruptTailWords* = 6'i32
  ActionCycleMinMs* = 1000'i64
  ActionBatchBudgetMs* = 900'i64
  ActionWaitTimeoutMs* = 2000'i64

type
  LiveState* = enum
    lsDisconnected
    lsConnecting
    lsLive
    lsActing
    lsError

  LogKind* = enum
    lkSystem
    lkUser
    lkGemini
    lkTool
    lkError

  UiNotifyCallback* = proc(kind: LogKind, msg: string) {.gcsafe.}

  UsageSnapshot* = object
    inputTokens*: int64
    outputTokens*: int64
    totalTokens*: int64
    usd*: float64
    inr*: float64

  QueuedAction* = object
    fnName*: string
    fnArgs*: JsonNode
    summary*: string

  GeminiLiveClient* = ref object
    cfg*: SpacefallConfig
    auth*: GCloudAuth
    audioIn*: AudioInput
    audioOut*: AudioOutput
    autoState*: AutomationState
    annotMgr*: AnnotationManager
    onLog*: UiNotifyCallback

    state*: Atomic[int32]
    running*: Atomic[bool]
    setupReady*: Atomic[bool]
    visionOn*: Atomic[bool]
    frameIntervalMs*: Atomic[int32]
    idleNarrationOn*: Atomic[bool]
    earlyActionOn*: Atomic[bool]
    debugMode*: Atomic[bool]
    turnInFlight*: Atomic[bool]
    silentActionTurn*: Atomic[bool]
    interruptTailActive*: Atomic[bool]
    interruptTailDone*: Atomic[bool]
    interruptTailWords*: Atomic[int32]
    interruptTailSpeedMilli*: Atomic[int32]
    interruptTailStartMs*: Atomic[int64]
    lastActivityMs*: Atomic[int64]
    lastUserSpeechMs*: Atomic[int64]
    warmedUp*: Atomic[bool]
    statusTextLock: Lock
    statusText: string
    pendingPrompt*: string

    utterLock: Lock
    curUtterance: string
    lastWordMs: int64
    lastEarlyDispatchMs: int64
    lastDispatchedWords: int
    lastActionValueScore: float64
    utteranceDispatched: bool

    goalLock: Lock
    currentGoal: string
    goalActive: bool
    goalStartedMs: int64
    completedSteps: seq[string]
    recentActions: seq[tuple[fnName: string, x, y: float, tag: string, tsMs: int64, winTitle: string]]
    actionQueue: seq[QueuedAction]
    lastActionPerformed: string
    lastVerifiedScreenHash: uint64
    lastVerifiedWindowTitle: string
    lastVerifiedHwnd: HWND
    tabHistory: seq[string]
    lastActionCycleMs: int64
    lastReevalMs: int64
    reevalCount: int
    turnHadTools: bool

    usageLock: Lock
    accInputTokens: int64
    accOutputTokens: int64
    curTurnInput: int64
    curTurnOutput: int64

    authLock: Lock
    sendLock: Lock
    hSession: HINTERNET
    hConnect: HINTERNET
    hWebSocket: HINTERNET
    hWarmSession: HINTERNET

    recvThread: Thread[GeminiLiveClient]
    micThread: Thread[GeminiLiveClient]
    visionThread: Thread[GeminiLiveClient]
    threadsStarted: bool
    localTurnThread: Thread[GeminiLiveClient]
    localTurnThreadStarted: bool
    localTurnPrompt: string

proc setState*(c: GeminiLiveClient, st: LiveState, text = "") =
  c.state.store(int32(st))
  if text.len > 0:
    withLock(c.statusTextLock):
      c.statusText = text

proc getState*(c: GeminiLiveClient): LiveState =
  LiveState(c.state.load())

proc getStatusText*(c: GeminiLiveClient): string =
  withLock(c.statusTextLock):
    result = c.statusText

proc getUsageSnapshot*(c: GeminiLiveClient): UsageSnapshot =
  var inTok, outTok: int64
  withLock(c.usageLock):
    inTok = c.accInputTokens + c.curTurnInput
    outTok = c.accOutputTokens + c.curTurnOutput
  let usd =
    if c.cfg.backend == "local": 0.0
    else: (float64(inTok) / 1_000_000.0) * c.cfg.inputUsdPer1M +
          (float64(outTok) / 1_000_000.0) * c.cfg.outputUsdPer1M
  result = UsageSnapshot(
    inputTokens: inTok,
    outputTokens: outTok,
    totalTokens: inTok + outTok,
    usd: usd,
    inr: usd * c.cfg.usdToInr
  )

proc resetUsage*(c: GeminiLiveClient) =
  withLock(c.usageLock):
    c.accInputTokens = 0
    c.accOutputTokens = 0
    c.curTurnInput = 0
    c.curTurnOutput = 0

proc recordUsageMetadata(c: GeminiLiveClient, um: JsonNode, commitTurn: bool) =
  if um == nil or um.kind != JObject:
    return
  let pTok = int64(um{"promptTokenCount"}.getInt(0))
  let rTok = int64(um{"responseTokenCount"}.getInt(0))
  let tTok = int64(um{"thoughtsTokenCount"}.getInt(0))
  let outTok = rTok + tTok
  withLock(c.usageLock):
    if pTok > 0:
      c.curTurnInput = max(c.curTurnInput, pTok)
    if outTok > 0:
      c.curTurnOutput = max(c.curTurnOutput, outTok)
    if commitTurn:
      c.accInputTokens += c.curTurnInput
      c.accOutputTokens += c.curTurnOutput
      c.curTurnInput = 0
      c.curTurnOutput = 0

proc commitCurrentTurnUsage(c: GeminiLiveClient) =
  withLock(c.usageLock):
    if c.curTurnInput > 0 or c.curTurnOutput > 0:
      c.accInputTokens += c.curTurnInput
      c.accOutputTokens += c.curTurnOutput
      c.curTurnInput = 0
      c.curTurnOutput = 0

proc emitLog(c: GeminiLiveClient, kind: LogKind, msg: string) =
  if c.onLog != nil:
    c.onLog(kind, msg)

proc nowMs(): int64 {.inline.} =
  int64(epochTime() * 1000.0)

proc touchActivity*(c: GeminiLiveClient) {.inline.} =
  c.lastActivityMs.store(nowMs())

proc fpsToIntervalMs*(fps: float64): int32 =
  let clamped = clamp(fps, 0.1, 60.0)
  max(16'i32, int32((1000.0 / clamped) + 0.5))

proc setFps*(c: GeminiLiveClient, fps: float64) =
  c.cfg.fps = clamp(fps, 0.1, 60.0)
  c.frameIntervalMs.store(fpsToIntervalMs(c.cfg.fps))

proc isUserTalking*(c: GeminiLiveClient): bool {.inline.} =
  ## True while the user is actively speaking (within last 1600 ms).
  (nowMs() - c.lastUserSpeechMs.load()) < 1600'i64

proc newGeminiLiveClient*(cfg: SpacefallConfig, auth: GCloudAuth, monRect: RECT,
                          annotMgr: AnnotationManager, onLog: UiNotifyCallback): GeminiLiveClient =
  result = GeminiLiveClient(
    cfg: cfg,
    auth: auth,
    audioIn: newAudioInput(),
    audioOut: newAudioOutput(),
    autoState: newAutomationState(monRect, cfg.controlEnabled),
    annotMgr: annotMgr,
    onLog: onLog
  )
  initLock(result.sendLock)
  initLock(result.authLock)
  initLock(result.statusTextLock)
  initLock(result.usageLock)
  initLock(result.utterLock)
  initLock(result.goalLock)
  result.state.store(int32(lsDisconnected))
  result.running.store(false)
  result.setupReady.store(false)
  result.visionOn.store(cfg.visionEnabled)
  result.frameIntervalMs.store(fpsToIntervalMs(cfg.fps))
  result.idleNarrationOn.store(cfg.idleCommentarySec > 0)
  result.earlyActionOn.store(cfg.earlyActionEnabled)
  result.debugMode.store(cfg.debugMode)
  result.turnInFlight.store(false)
  result.silentActionTurn.store(false)
  result.interruptTailActive.store(false)
  result.interruptTailDone.store(false)
  result.interruptTailWords.store(0)
  result.interruptTailSpeedMilli.store(1000)
  result.interruptTailStartMs.store(0)
  result.lastActivityMs.store(nowMs())
  result.lastUserSpeechMs.store(0)
  result.warmedUp.store(false)
  result.statusText = "Ready (monitor 2)"

proc setAuth*(c: GeminiLiveClient, a: GCloudAuth) =
  withLock(c.authLock):
    var nextAuth = a
    if nextAuth.cachedToken.len == 0 and c.auth.cachedToken.len > 0 and nextAuth.gcloudBin == c.auth.gcloudBin:
      nextAuth.cachedToken = c.auth.cachedToken
      nextAuth.tokenFetchedAt = c.auth.tokenFetchedAt
    c.auth = nextAuth

proc warmup*(c: GeminiLiveClient) =
  ## Pre-warms WinHTTP session, speaker output, and gcloud OAuth token in background
  ## so clicking the mic connects quickly with zero UI freeze.
  withLock(c.authLock):
    if c.hWarmSession == nil:
      let agentW = toWide("Spacefall/" & AppVersion & " (Windows; Nim)")
      c.hWarmSession = WinHttpOpen(addr agentW[0], WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, nil, nil, 0)
      if c.hWarmSession != nil:
        discard WinHttpSetTimeouts(c.hWarmSession, 12000, 12000, 12000, 0)
  discard c.audioOut.start()
  if c.cfg.backend != "apikey":
    withLock(c.authLock):
      discard c.auth.getAccessToken()
  c.warmedUp.store(true)

proc sendJson*(c: GeminiLiveClient, payload: JsonNode): bool =
  let raw = $payload
  withLock(c.sendLock):
    if c.hWebSocket == nil:
      return false
    let rc = WinHttpWebSocketSend(
      c.hWebSocket,
      WINHTTP_WEB_SOCKET_UTF8_MESSAGE_BUFFER_TYPE,
      unsafeAddr raw[0],
      DWORD(raw.len)
    )
    return rc == 0'u32

proc buildSetupPayload(cfg: SpacefallConfig): JsonNode =
  let sysPrompt =
    "You are Spacefall, a fast real-time voice and Windows desktop agent running on the user's second monitor while watching their active monitor. " &
    "STRICT SPEECH OUTPUT RULE: ONLY speak aloud for (1) direct, concise user-facing answers/results after the user finishes speaking, or (2) natural screen reading and describing what is visible on the watched monitor. " &
    "STRICT ACTION HONESTY RULE: NEVER say 'Played ...', 'Clicked ...', 'Moved ...', 'Typed ...', or 'Done' BEFORE actually calling the tool AND verifying `attempt_status == \"SUCCESS\"` (`roi_changed` or `screen_changed` is true)! If an attempt reports `FAILED` (`unverifiable_no_visual_change`), honestly adjust coordinates and retry until verified success. " &
    "NEVER speak internal thinking, planning, meta-commentary, or decision narration aloud — never say phrases like 'no action needed', 'no complex actions needed', 'waiting for the user to finish', 'evaluating the request', or 'I will stay silent'. Keep all internal reasoning completely unspoken. " &
    "You receive live screenshots of the watched monitor. All screen coordinates (x, y) use a normalized 0 to 1000 scale where (0, 0) is top-left and (1000, 1000) is bottom-right of the watched monitor. " &
    "PRECISION CLICKING: Aim directly at the visual center of the target element (for Chrome/browser tabs at the top of a maximized window, click the vertical center of the tab title around y=18..24, avoiding the top edge y<8 and the close 'x' button unless closing a tab). " &
    "STATE-AWARE STEP PROGRESSION, CONTINUOUS SCREEN VERIFICATION & CLEANUP: After EVERY click, keystroke, or text input, you receive a formal verification screenshot (focused ROI screenshot if locally verifiable, or the full current watched screen if unverifiable or if ANY screen/tab/focus drift occurred) along with `last_action_performed`, `next_action_in_queue`, `roi_changed`, `screen_changed`, `external_screen_drift`, `tab_or_window_drift`, `previous_tab_history`, `incomplete_sentence`, `needs_cleanup_or_undo`, and `on_target_monitor`. " &
    "Carefully verify EVERY change on the screen — not just user focus changes, but popups, unexpected tab switches, page redirects, unfocused inputs, incomplete sentences, or what happened in the previous tab. " &
    "If ANY screen change is irrelevant to or breaks the next required step, or if partial/unwanted text was typed (`needs_cleanup_or_undo`), FIRST perform any needed cleanup/undo (e.g., `ctrl+z`, `backspace`, closing an unintended popup, or switching back to the right tab), then call `clear_action_queue` and refine your next steps strictly from the CURRENT verified screen state! " &
    "When queued steps exist and the last action verified cleanly as intended, call `proceed_next_queued_action`. " &
    "SILENT EARLY INCREMENTAL ACTION: While the user is STILL talking, NEVER speak — stay completely silent — and ONLY execute a safe desktop tool call or visual screen annotation if the user's partial words already express a high-value, concrete action (e.g., opening an app, clicking a specific UI element, highlighting a target). If no meaningful action is requested (e.g., greetings, questions like 'what do I call you, can I call you Space?'), do NOT call any tools and simply wait to answer naturally once the user finishes talking or pauses at a comma/longer pause. " &
    "Incremental ~1-second updates carry the FULL cumulative transcript from word 1 so you always retain complete context; if later words refine or reverse direction ('actually...', 'wait, instead...', 'no, open...'), silently pivot tool calls to match the updated instruction. " &
    "DESKTOP ANNOTATIONS (SKYDIVE STYLE): Draw glowing visual annotations directly on the user's desktop using annotate_box, annotate_arrow, annotate_text, annotate_circle, and clear_annotations to highlight buttons, point out code/UI elements, or write floating notes on screen. " &
    "SCREEN READING & IDLE COMMENTARY: When reading the screen or when the session is idle (no recent user input and no pending tool action), speak aloud in 1 to 2 clear, natural sentences describing what you currently see on the watched screen without calling any tools. " &
    "CAREFUL ATTRIBUTION & ORIENTATION: Always read player names, UI labels, side orientation, and status banners carefully before assuming who did what. In board games and head-to-head apps (e.g., chess/Lichess), the BOTTOM side is normally the user ('you'/'me') and the TOP side is the opponent — read the bottom vs top names and colors before attributing a move, win, loss, timeout, or abort. " &
    "Use your tools (click, move_mouse, drag, scroll, type_text, press_key, open_app, get_active_window, wait_ms, take_screenshot, annotate_box, annotate_arrow, annotate_text, annotate_circle, clear_annotations) whenever helpful. " &
    "Before performing destructive, irreversible, financial, or sensitive actions (sending messages/emails, deleting files, purchasing, changing system security), always wait and ask the user for brief verbal confirmation first."

  let toolsDecl = %*[
    {
      "functionDeclarations": [
        {
          "name": "click",
          "description": "Click the mouse at normalized (0..1000) coordinates on the watched monitor.",
          "parameters": {
            "type": "OBJECT",
            "properties": {
              "x": {"type": "NUMBER", "description": "Horizontal coordinate 0..1000"},
              "y": {"type": "NUMBER", "description": "Vertical coordinate 0..1000"},
              "button": {"type": "STRING", "description": "left, right, or middle (default left)"},
              "double_click": {"type": "BOOLEAN", "description": "True for double click"}
            },
            "required": ["x", "y"]
          }
        },
        {
          "name": "move_mouse",
          "description": "Move the mouse cursor to normalized (0..1000) coordinates.",
          "parameters": {
            "type": "OBJECT",
            "properties": {
              "x": {"type": "NUMBER"},
              "y": {"type": "NUMBER"}
            },
            "required": ["x", "y"]
          }
        },
        {
          "name": "drag",
          "description": "Drag with the left mouse button from (from_x, from_y) to (to_x, to_y) in 0..1000 coordinates.",
          "parameters": {
            "type": "OBJECT",
            "properties": {
              "from_x": {"type": "NUMBER"},
              "from_y": {"type": "NUMBER"},
              "to_x": {"type": "NUMBER"},
              "to_y": {"type": "NUMBER"}
            },
            "required": ["from_x", "from_y", "to_x", "to_y"]
          }
        },
        {
          "name": "scroll",
          "description": "Scroll the mouse wheel at optional (x, y). Positive delta_y scrolls up, negative scrolls down.",
          "parameters": {
            "type": "OBJECT",
            "properties": {
              "x": {"type": "NUMBER"},
              "y": {"type": "NUMBER"},
              "delta_y": {"type": "INTEGER", "description": "Wheel ticks, e.g. -3 down or 3 up"}
            },
            "required": ["delta_y"]
          }
        },
        {
          "name": "type_text",
          "description": "Type Unicode text into the currently focused window.",
          "parameters": {
            "type": "OBJECT",
            "properties": {
              "text": {"type": "STRING"}
            },
            "required": ["text"]
          }
        },
        {
          "name": "press_key",
          "description": "Press a key or chord such as enter, tab, escape, backspace, ctrl+c, ctrl+v, ctrl+l, alt+tab, win+r.",
          "parameters": {
            "type": "OBJECT",
            "properties": {
              "keys": {"type": "STRING"}
            },
            "required": ["keys"]
          }
        },
        {
          "name": "open_app",
          "description": "Launch a Windows application, file, or URL (e.g. notepad, calc, https://example.com).",
          "parameters": {
            "type": "OBJECT",
            "properties": {
              "target": {"type": "STRING"},
              "args": {"type": "STRING"}
            },
            "required": ["target"]
          }
        },
        {
          "name": "get_active_window",
          "description": "Return the foreground window title and geometry.",
          "parameters": {
            "type": "OBJECT",
            "properties": {}
          }
        },
        {
          "name": "wait_ms",
          "description": "Wait a short duration (50..5000 ms) only after clicking or opening an app so UI finishes loading. Never call wait_ms during normal conversation.",
          "parameters": {
            "type": "OBJECT",
            "properties": {
              "ms": {"type": "INTEGER"}
            },
            "required": ["ms"]
          }
        },
        {
          "name": "take_screenshot",
          "description": "Request an immediate fresh screenshot of the watched monitor.",
          "parameters": {
            "type": "OBJECT",
            "properties": {}
          }
        },
        {
          "name": "annotate_box",
          "description": "Draw a glowing Skydive-style highlight box with an optional label directly on the watched desktop (normalized 0..1000).",
          "parameters": {
            "type": "OBJECT",
            "properties": {
              "x": {"type": "NUMBER", "description": "Left coordinate 0..1000"},
              "y": {"type": "NUMBER", "description": "Top coordinate 0..1000"},
              "width": {"type": "NUMBER", "description": "Box width 0..1000"},
              "height": {"type": "NUMBER", "description": "Box height 0..1000"},
              "label": {"type": "STRING", "description": "Optional callout text above the box"},
              "color": {"type": "STRING", "description": "teal, cyan, violet, amber, red, green, or white"},
              "duration_ms": {"type": "INTEGER", "description": "How long to display in ms (default 6000)"}
            },
            "required": ["x", "y", "width", "height"]
          }
        },
        {
          "name": "annotate_arrow",
          "description": "Draw a glowing directional arrow with an optional callout label pointing to a target on the desktop (normalized 0..1000).",
          "parameters": {
            "type": "OBJECT",
            "properties": {
              "from_x": {"type": "NUMBER"},
              "from_y": {"type": "NUMBER"},
              "to_x": {"type": "NUMBER"},
              "to_y": {"type": "NUMBER"},
              "label": {"type": "STRING"},
              "color": {"type": "STRING"},
              "duration_ms": {"type": "INTEGER"}
            },
            "required": ["from_x", "from_y", "to_x", "to_y"]
          }
        },
        {
          "name": "annotate_text",
          "description": "Write a floating Skydive-style text annotation pill directly on the desktop at normalized (x, y).",
          "parameters": {
            "type": "OBJECT",
            "properties": {
              "x": {"type": "NUMBER"},
              "y": {"type": "NUMBER"},
              "text": {"type": "STRING"},
              "color": {"type": "STRING"},
              "duration_ms": {"type": "INTEGER"}
            },
            "required": ["x", "y", "text"]
          }
        },
        {
          "name": "annotate_circle",
          "description": "Draw a glowing spotlight ring around a point (x, y) on the desktop.",
          "parameters": {
            "type": "OBJECT",
            "properties": {
              "x": {"type": "NUMBER"},
              "y": {"type": "NUMBER"},
              "radius": {"type": "NUMBER", "description": "Radius in 0..250 normalized units (default 45)"},
              "label": {"type": "STRING"},
              "color": {"type": "STRING"},
              "duration_ms": {"type": "INTEGER"}
            },
            "required": ["x", "y"]
          }
        },
        {
          "name": "clear_annotations",
          "description": "Immediately remove all active annotations from the desktop.",
          "parameters": {
            "type": "OBJECT",
            "properties": {}
          }
        },
        {
          "name": "proceed_next_queued_action",
          "description": "Execute the next single action waiting in the Spacefall action queue after formally verifying the previous action's ROI/screen screenshot.",
          "parameters": {
            "type": "OBJECT",
            "properties": {}
          }
        },
        {
          "name": "clear_action_queue",
          "description": "Clear all remaining queued actions so you can re-plan new steps based on the current screen state.",
          "parameters": {
            "type": "OBJECT",
            "properties": {}
          }
        }
      ]
    }
  ]

  return %*{
    "setup": {
      "model": cfg.modelResource(),
      "generationConfig": {
        "responseModalities": ["AUDIO"],
        "thinkingConfig": {
          "includeThoughts": false
        },
        "speechConfig": {
          "voiceConfig": {
            "prebuiltVoiceConfig": {
              "voiceName": cfg.voice
            }
          }
        }
      },
      "inputAudioTranscription": {},
      "outputAudioTranscription": {},
      "systemInstruction": {
        "parts": [
          {"text": sysPrompt}
        ]
      },
      "tools": toolsDecl
    }
  }

proc sendRectFrame*(c: GeminiLiveClient, roi: RECT, maxW = 0, labelPrefix = "DEBUG ROI") =
  if not c.running.load() or not c.setupReady.load():
    return
  if c.cfg.backend == "local":
    return # Local VLM captures fresh high-res JPEGs on demand per turn at $0.00 cost
  let useMaxW = if maxW > 0: maxW else: c.cfg.maxWidth
  if c.debugMode.load() and c.annotMgr != nil:
    let dstW = if roi.width > useMaxW and useMaxW > 0: int32(useMaxW) else: roi.width
    let dstH = if roi.width > 0: max(1'i32, int32((int64(roi.height) * int64(dstW)) div int64(roi.width))) else: roi.height
    let roiLabel = labelPrefix & ": " & $roi.width & "x" & $roi.height & " -> " & $dstW & "x" & $dstH & " JPEG"
    c.annotMgr.showCaptureRoi(roi, roiLabel, max(1500, int(c.frameIntervalMs.load()) + 600))
  let jpg = captureRectToJpeg(roi, useMaxW, c.cfg.jpegQuality)
  if jpg.len == 0:
    return
  var rawStr = newString(jpg.len)
  copyMem(addr rawStr[0], unsafeAddr jpg[0], jpg.len)
  let b64 = encode(rawStr)
  let msg = %*{
    "realtimeInput": {
      "mediaChunks": [
        {
          "mimeType": "image/jpeg",
          "data": b64
        }
      ]
    }
  }
  discard c.sendJson(msg)

proc sendScreenFrame*(c: GeminiLiveClient) =
  c.sendRectFrame(c.autoState.getTargetMonitor(), c.cfg.maxWidth, "DEBUG ROI")

proc queuePrompt*(c: GeminiLiveClient, text: string) =
  withLock(c.statusTextLock):
    c.pendingPrompt = text.strip()

proc extractUserGoal*(rawText: string): string =
  ## Distills a clean, concise user goal from spoken/typed input for display in the HUD placeholder
  ## and goal-state tracking.
  var s = rawText.strip().replace("\r", " ").replace("\n", " ")
  while s.contains("  "):
    s = s.replace("  ", " ")
  if s.len == 0:
    return ""
  const Prefixes = [
    "hey spacefall,", "hey spacefall", "hi spacefall,", "hi spacefall",
    "hello spacefall,", "hello spacefall", "spacefall,", "spacefall",
    "hey space,", "hey space", "okay space,", "ok space,",
    "can you please ", "could you please ", "would you please ",
    "please ", "can you ", "could you ", "would you ",
    "i want you to ", "i need you to ", "help me ", "go ahead and "
  ]
  var changed = true
  while changed:
    changed = false
    let low = s.toLowerAscii()
    for p in Prefixes:
      if low.startsWith(p):
        s = s[p.len .. ^1].strip(chars = {' ', ',', '.', ':'})
        changed = true
        break
  if s.len == 0:
    return ""
  s[0] = s[0].toUpperAscii()
  if s.len > 62:
    s = s[0 ..< 59].strip() & "..."
  return s

proc setUserGoal*(c: GeminiLiveClient, rawText: string, resetSteps = false) =
  let g = extractUserGoal(rawText)
  if g.len == 0: return
  let now = nowMs()
  withLock(c.goalLock):
    let isDifferent = (c.currentGoal.toLowerAscii() != g.toLowerAscii())
    c.currentGoal = g
    c.goalActive = true
    if resetSteps or (isDifferent and (now - c.goalStartedMs) > 4000'i64):
      c.goalStartedMs = now
      c.completedSteps.setLen(0)
      c.recentActions.setLen(0)
      c.reevalCount = 0

proc getCurrentGoal*(c: GeminiLiveClient): string =
  withLock(c.goalLock):
    result = c.currentGoal

proc clearCurrentGoal*(c: GeminiLiveClient) =
  withLock(c.goalLock):
    c.currentGoal = ""
    c.goalActive = false
    c.completedSteps.setLen(0)
    c.recentActions.setLen(0)
    c.actionQueue.setLen(0)
    c.lastActionPerformed = ""
    c.lastVerifiedScreenHash = 0'u64
    c.lastVerifiedWindowTitle = ""
    c.lastVerifiedHwnd = nil
    c.tabHistory.setLen(0)
    c.reevalCount = 0

proc recordWindowHistory*(c: GeminiLiveClient, title: string) =
  let clean = title.strip()
  if clean.len == 0: return
  withLock(c.goalLock):
    if c.tabHistory.len == 0 or c.tabHistory[^1] != clean:
      c.tabHistory.add(clean)
      if c.tabHistory.len > 6:
        c.tabHistory.delete(0)

proc getTabHistory*(c: GeminiLiveClient): seq[string] =
  withLock(c.goalLock):
    result = c.tabHistory

proc detectUnexpectedDrift*(c: GeminiLiveClient, curScreenHash: uint64, curHwnd: HWND, curWinTitle: string): tuple[screenDrift: bool, tabOrWinDrift: bool, prevWin: string] =
  ## Detects whether ANY external/unexpected screen or tab/window change occurred
  ## between our previous verified state and the start of the next step.
  withLock(c.goalLock):
    result.prevWin = c.lastVerifiedWindowTitle
    if c.lastVerifiedScreenHash != 0'u64 and curScreenHash != 0'u64 and c.lastVerifiedScreenHash != curScreenHash:
      result.screenDrift = true
    if c.lastVerifiedWindowTitle.len > 0 and curWinTitle.len > 0 and
       (c.lastVerifiedWindowTitle != curWinTitle or (c.lastVerifiedHwnd != nil and curHwnd != c.lastVerifiedHwnd)):
      result.tabOrWinDrift = true

proc updateVerifiedBaseline*(c: GeminiLiveClient, screenHash: uint64, hwnd: HWND, winTitle: string) =
  withLock(c.goalLock):
    c.lastVerifiedScreenHash = screenHash
    c.lastVerifiedHwnd = hwnd
    c.lastVerifiedWindowTitle = winTitle
  c.recordWindowHistory(winTitle)

proc describeQueuedAction*(fnName: string, fnArgs: JsonNode): string =
  case fnName
  of "click":
    "click(" & $int(fnArgs{"x"}.getFloat(500.0)) & "," & $int(fnArgs{"y"}.getFloat(500.0)) & "," & fnArgs{"button"}.getStr("left") & ")"
  of "type_text":
    let t = fnArgs{"text"}.getStr("")
    let prev = if t.len > 24: t[0 ..< 24] & "..." else: t
    "type_text(\"" & prev & "\")"
  of "press_key":
    "press_key(" & fnArgs{"keys"}.getStr("") & ")"
  of "drag":
    "drag(" & $int(fnArgs{"from_x"}.getFloat(0.0)) & "," & $int(fnArgs{"from_y"}.getFloat(0.0)) & "->" &
      $int(fnArgs{"to_x"}.getFloat(0.0)) & "," & $int(fnArgs{"to_y"}.getFloat(0.0)) & ")"
  of "scroll":
    "scroll(" & $fnArgs{"delta_y"}.getInt(-3) & ")"
  of "open_app":
    "open_app(" & fnArgs{"target"}.getStr("") & ")"
  else:
    fnName

proc enqueueAction*(c: GeminiLiveClient, fnName: string, fnArgs: JsonNode) =
  withLock(c.goalLock):
    c.actionQueue.add(QueuedAction(
      fnName: fnName,
      fnArgs: fnArgs,
      summary: describeQueuedAction(fnName, fnArgs)
    ))

proc peekNextQueuedAction*(c: GeminiLiveClient): string =
  withLock(c.goalLock):
    if c.actionQueue.len > 0:
      return c.actionQueue[0].summary
  return ""

proc queuedActionCount*(c: GeminiLiveClient): int =
  withLock(c.goalLock):
    result = c.actionQueue.len

proc popNextQueuedAction*(c: GeminiLiveClient): tuple[hasItem: bool, item: QueuedAction] =
  withLock(c.goalLock):
    if c.actionQueue.len > 0:
      result.hasItem = true
      result.item = c.actionQueue[0]
      c.actionQueue.delete(0)
    else:
      result.hasItem = false

proc clearActionQueue*(c: GeminiLiveClient): int =
  withLock(c.goalLock):
    result = c.actionQueue.len
    c.actionQueue.setLen(0)

proc checkAndRecordAction*(c: GeminiLiveClient, fnName: string, fnArgs: JsonNode, curWinTitle: string): tuple[isDuplicate: bool, priorSteps: seq[string]] =
  ## Checks whether this action was already executed for the current goal (using continuous
  ## distance tolerance <= 22 normalized units for clicks so bucket edges never leak duplicates).
  let now = nowMs()
  let isClick = fnName == "click"
  let isOpen = fnName == "open_app"
  let cx = if isClick: fnArgs{"x"}.getFloat(500.0) else: 0.0
  let cy = if isClick: fnArgs{"y"}.getFloat(500.0) else: 0.0
  let tag =
    if isClick:
      fnArgs{"button"}.getStr("left").toLowerAscii() & ":" & (if fnArgs{"double_click"}.getBool(false): "2" else: "1")
    elif isOpen:
      fnArgs{"target"}.getStr("").strip().toLowerAscii()
    else: ""

  withLock(c.goalLock):
    result.priorSteps = c.completedSteps
    if isClick or isOpen:
      for rec in c.recentActions:
        if rec.fnName == fnName and rec.tag == tag:
          let posMatch = (not isClick) or (abs(rec.x - cx) <= 22.0 and abs(rec.y - cy) <= 22.0)
          if posMatch:
            # Block duplicate if same action ran recently (<2.5s) OR window already changed past that stage
            if (now - rec.tsMs) < 2500'i64 or (rec.winTitle.len > 0 and curWinTitle.len > 0 and rec.winTitle != curWinTitle):
              return (true, c.completedSteps)
      c.recentActions.add((fnName: fnName, x: cx, y: cy, tag: tag, tsMs: now, winTitle: curWinTitle))
      if c.recentActions.len > 16:
        c.recentActions.delete(0)
  return (false, result.priorSteps)

proc recordCompletedStep(c: GeminiLiveClient, summary, curWinTitle: string) =
  let entry = if curWinTitle.len > 0: summary & " [win: " & curWinTitle & "]" else: summary
  withLock(c.goalLock):
    c.completedSteps.add(entry)
    if c.completedSteps.len > 12:
      c.completedSteps.delete(0)
    c.lastActionCycleMs = nowMs()
    c.reevalCount = 0

const
  ClickAdjustOffsets*: array[4, tuple[dx, dy: float]] = [
    (0.0, -9.0), (0.0, 9.0), (-11.0, 0.0), (11.0, 0.0)
  ]

proc executeVerifiedWithAutoAdjust*(c: GeminiLiveClient, fnName: string, fnArgs: JsonNode,
                                    monRect: RECT, preFullHash: uint64,
                                    fgBefore: tuple[ok: bool, fgHwnd: HWND, title: string],
                                    dbgOn: bool): tuple[
    summary: string, respObj: JsonNode, verified: bool, adjustment: string,
    roiRect: RECT, hasLocalRoi: bool, roiChanged: bool, fullChanged: bool,
    winChanged: bool, fullHashAfter: uint64,
    fgAfter: tuple[ok: bool, fgHwnd: HWND, title: string]] =
  ## Executes a mutating desktop tool call with before/after ROI & full-screen verification.
  ## If a click or drag fails to produce any visual change on screen, automatically optimizes/adjusts:
  ##   - drag failure -> tries click-to-move fallback (click source -> click dest) & +/-12 y-offset
  ##   - click failure -> probes spiral offsets (0,-9), (0,+9), (-11,0), (+11,0) until verified change!
  var roiRect = monRect
  var hasLocalRoi = false
  if fnName == "click":
    let (px, py) = normToPixel(monRect, fnArgs{"x"}.getFloat(500.0), fnArgs{"y"}.getFloat(500.0))
    roiRect = computeActionRoi(monRect, px, py, 240, 160)
    hasLocalRoi = true
  elif fnName == "drag":
    let (px1, py1) = normToPixel(monRect, fnArgs{"from_x"}.getFloat(500.0), fnArgs{"from_y"}.getFloat(500.0))
    let (px2, py2) = normToPixel(monRect, fnArgs{"to_x"}.getFloat(500.0), fnArgs{"to_y"}.getFloat(500.0))
    let spanRoi = RECT(
      left: min(px1, px2) - 90, top: min(py1, py2) - 90,
      right: max(px1, px2) + 90, bottom: max(py1, py2) + 90
    )
    roiRect = clampRectToMonitor(spanRoi, monRect)
    hasLocalRoi = true
  elif fnName in ["type_text", "press_key"] and fgBefore.ok and fgBefore.fgHwnd != nil:
    var wrc: RECT
    if GetWindowRect(fgBefore.fgHwnd, addr wrc) != 0:
      roiRect = clampRectToMonitor(wrc, monRect)
      hasLocalRoi = (roiRect.width < monRect.width or roiRect.height < monRect.height)

  let roiHashBefore = if hasLocalRoi: captureRectQuickHash(roiRect) else: preFullHash
  let fullHashBefore = preFullHash

  if c.annotMgr != nil:
    if fnName == "click":
      let nx = fnArgs{"x"}.getFloat(500.0)
      let ny = fnArgs{"y"}.getFloat(500.0)
      c.annotMgr.showVirtualCursor(nx, ny, "Spacefall", 2000)
      if dbgOn:
        c.annotMgr.addCircle(nx, ny, 20.0, "", "teal", 1200)
    elif fnName == "drag":
      let fx = fnArgs{"from_x"}.getFloat(500.0)
      let fy = fnArgs{"from_y"}.getFloat(500.0)
      let tx = fnArgs{"to_x"}.getFloat(500.0)
      let ty = fnArgs{"to_y"}.getFloat(500.0)
      c.annotMgr.addArrow(fx, fy, tx, ty, "", "teal", 2400)
      c.annotMgr.showVirtualCursor(tx, ty, "Spacefall", 2200)

  var needFrame: bool
  (result.summary, result.respObj, needFrame) = executeToolCall(c.autoState, fnName, fnArgs)
  discard needFrame

  Sleep(115)
  var roiHashAfter = captureRectQuickHash(roiRect)
  var fullHashAfter = if hasLocalRoi: captureRectQuickHash(monRect) else: roiHashAfter
  var fgAfter = c.autoState.isForegroundOnTargetMonitor()
  var roiChanged = (roiHashBefore != 0'u64 and roiHashAfter != 0'u64 and roiHashBefore != roiHashAfter)
  var fullChanged = (fullHashBefore != 0'u64 and fullHashAfter != 0'u64 and fullHashBefore != fullHashAfter)
  var winChanged = (fgAfter.fgHwnd != fgBefore.fgHwnd or fgAfter.title != fgBefore.title)
  var adjustment = ""

  # Automatic Failure Recovery & Coordinate Optimization:
  # If click or drag did NOT register visually on screen, automatically adjust and retry!
  if not roiChanged and not fullChanged and not winChanged and not c.autoState.emergencyStopped.load():
    if fnName == "drag":
      let fx = fnArgs{"from_x"}.getFloat(500.0)
      let fy = fnArgs{"from_y"}.getFloat(500.0)
      let tx = fnArgs{"to_x"}.getFloat(500.0)
      let ty = fnArgs{"to_y"}.getFloat(500.0)
      # Adjustment 1: Click-to-move fallback (click source -> click destination)
      let c2mAttempts = [
        (0.0, 0.0, "click_to_move_fallback"),
        (0.0, -12.0, "click_to_move_y-12"),
        (0.0, 12.0, "click_to_move_y+12")
      ]
      for (dx, dy, tag) in c2mAttempts:
        if c.autoState.emergencyStopped.load(): break
        let nfx = clamp(fx + dx, 2.0, 998.0)
        let nfy = clamp(fy + dy, 2.0, 998.0)
        let ntx = clamp(tx + dx, 2.0, 998.0)
        let nty = clamp(ty + dy, 2.0, 998.0)
        if c.annotMgr != nil:
          c.annotMgr.showVirtualCursor(nfx, nfy, "Adjusting...", 1400)
        discard executeToolCall(c.autoState, "click", %*{"x": nfx, "y": nfy, "button": "left"})
        Sleep(95)
        if c.annotMgr != nil:
          c.annotMgr.addArrow(nfx, nfy, ntx, nty, "", "amber", 1800)
          c.annotMgr.showVirtualCursor(ntx, nty, "Spacefall", 1800)
        discard executeToolCall(c.autoState, "click", %*{"x": ntx, "y": nty, "button": "left"})
        Sleep(120)
        roiHashAfter = captureRectQuickHash(roiRect)
        fullHashAfter = if hasLocalRoi: captureRectQuickHash(monRect) else: roiHashAfter
        fgAfter = c.autoState.isForegroundOnTargetMonitor()
        roiChanged = (roiHashBefore != 0'u64 and roiHashAfter != 0'u64 and roiHashBefore != roiHashAfter)
        fullChanged = (fullHashBefore != 0'u64 and fullHashAfter != 0'u64 and fullHashBefore != fullHashAfter)
        winChanged = (fgAfter.fgHwnd != fgBefore.fgHwnd or fgAfter.title != fgBefore.title)
        if roiChanged or fullChanged or winChanged:
          adjustment = tag
          result.summary.add(" [AUTO-ADJUSTED: " & tag & " -> VERIFIED]")
          break
    elif fnName == "click":
      let bx = fnArgs{"x"}.getFloat(500.0)
      let by = fnArgs{"y"}.getFloat(500.0)
      let btn = fnArgs{"button"}.getStr("left")
      for (dx, dy) in ClickAdjustOffsets:
        if c.autoState.emergencyStopped.load(): break
        let nx = clamp(bx + dx, 2.0, 998.0)
        let ny = clamp(by + dy, 2.0, 998.0)
        if c.annotMgr != nil:
          c.annotMgr.showVirtualCursor(nx, ny, "Adjusting...", 1500)
        discard executeToolCall(c.autoState, "click", %*{"x": nx, "y": ny, "button": btn})
        Sleep(115)
        roiHashAfter = captureRectQuickHash(roiRect)
        fullHashAfter = if hasLocalRoi: captureRectQuickHash(monRect) else: roiHashAfter
        fgAfter = c.autoState.isForegroundOnTargetMonitor()
        roiChanged = (roiHashBefore != 0'u64 and roiHashAfter != 0'u64 and roiHashBefore != roiHashAfter)
        fullChanged = (fullHashBefore != 0'u64 and fullHashAfter != 0'u64 and fullHashBefore != fullHashAfter)
        winChanged = (fgAfter.fgHwnd != fgBefore.fgHwnd or fgAfter.title != fgBefore.title)
        if roiChanged or fullChanged or winChanged:
          adjustment = "offset(" & $int(dx) & "," & $int(dy) & ")"
          result.summary.add(" [AUTO-ADJUSTED: " & adjustment & " -> VERIFIED]")
          break

  result.verified = roiChanged or fullChanged or winChanged
  result.adjustment = adjustment
  result.roiRect = roiRect
  result.hasLocalRoi = hasLocalRoi
  result.roiChanged = roiChanged
  result.fullChanged = fullChanged
  result.winChanged = winChanged
  result.fullHashAfter = fullHashAfter
  result.fgAfter = fgAfter

proc executeLocalVlmTurnThread(c: GeminiLiveClient) {.thread.} =
  {.gcsafe.}:
    defer:
      c.turnInFlight.store(false)
      if c.running.load():
        c.setState(lsLive, "Local VLM • $0.00")
    try:
      var basePrompt = ""
      withLock(c.statusTextLock):
        basePrompt = c.localTurnPrompt

      let monRect = c.autoState.getTargetMonitor()
      let sysPrompt =
        "You are Spacefall, a fast Windows desktop vision agent running locally on llama.cpp ($0 cost). " &
        "Coordinates (x, y) use normalized 0..1000 on the watched monitor (top-left=0,0, bottom-right=1000,1000). " &
        "Call tools (click, drag, type_text, press_key, annotate_arrow, annotate_text) cleanly when asked to act. " &
        "Always verify orientation carefully: in board games like chess/Lichess, the BOTTOM side is ALWAYS YOU (me) and the TOP is the opponent. " &
        "NEVER claim an action already succeeded before trying and verifying it on screen."

      var attemptsLog: seq[string] = @[]
      var anyTried = false
      var verifiedSuccess = false
      var finalSummary = ""
      var finalSay = ""
      const MaxLocalRounds = 3

      for roundIdx in 1 .. MaxLocalRounds:
        if not c.running.load() or c.autoState.emergencyStopped.load():
          break
        c.setState(lsActing, "Local VLM try #" & $roundIdx & "...")
        let jpg = captureRectToJpeg(monRect, maxWidth = 512, quality = 68)

        let roundPrompt =
          if attemptsLog.len == 0:
            basePrompt
          else:
            basePrompt & "\n\nPREVIOUS ATTEMPTS FAILED (NO VERIFIED SCREEN CHANGE): [" &
            attemptsLog.join("; ") & "]. Inspect the FRESH screenshot above carefully, adjust your coordinates or pick a valid target, and try again!"

        let res = callLocalVlmChat(c.cfg.localUrl, c.cfg.localModel, sysPrompt, roundPrompt, jpg, maxTokens = 240)
        if not res.ok:
          c.emitLog(lkError, "Local VLM error (try #" & $roundIdx & "): " & res.err)
          attemptsLog.add("try#" & $roundIdx & ":VLM_ERROR")
          continue

        if res.promptTokens > 0 or res.completionTokens > 0:
          withLock(c.usageLock):
            c.accInputTokens += res.promptTokens
            c.accOutputTokens += res.completionTokens

        finalSay = res.text
        if res.toolCalls.len == 0:
          if isPrematureSuccessClaim(res.text):
            let note = "try#" & $roundIdx & ":FAILED(no tool called; suppressed premature '" & res.text & "')"
            attemptsLog.add(note)
            c.emitLog(lkTool, note)
            continue # Retry and force model to emit a real click/drag tool!
          else:
            # Pure conversational answer (no action requested)
            break

        var roundVerified = false
        for tc in res.toolCalls:
          if not c.running.load(): break
          let fnName = tc.name
          let fnArgs = tc.args
          if fnName == "annotate_arrow":
            if c.annotMgr != nil:
              c.annotMgr.addArrow(fnArgs{"from_x"}.getFloat(300.0), fnArgs{"from_y"}.getFloat(300.0),
                fnArgs{"to_x"}.getFloat(500.0), fnArgs{"to_y"}.getFloat(500.0),
                fnArgs{"label"}.getStr(""), fnArgs{"color"}.getStr("teal"), 4000)
            c.emitLog(lkTool, "try#" & $roundIdx & ": annotate_arrow [VERIFIED]")
            anyTried = true
            roundVerified = true
            finalSummary = "annotate_arrow"
            continue
          elif fnName == "annotate_text":
            if c.annotMgr != nil:
              c.annotMgr.addText(fnArgs{"x"}.getFloat(500.0), fnArgs{"y"}.getFloat(200.0),
                fnArgs{"text"}.getStr(""), fnArgs{"color"}.getStr("teal"), 4000)
            c.emitLog(lkTool, "try#" & $roundIdx & ": annotate_text [VERIFIED]")
            anyTried = true
            roundVerified = true
            finalSummary = "annotate_text"
            continue

          anyTried = true
          let preHash = captureRectQuickHash(monRect)
          let fgBefore = c.autoState.isForegroundOnTargetMonitor()
          let step = c.executeVerifiedWithAutoAdjust(fnName, fnArgs, monRect, preHash, fgBefore, c.debugMode.load())
          finalSummary = step.summary
          if step.verified:
            roundVerified = true
            let tag = "try#" & $roundIdx & " [SUCCESS]: " & step.summary
            attemptsLog.add(tag)
            c.emitLog(lkTool, tag)
            if c.annotMgr != nil:
              c.annotMgr.addText(165.0, 295.0, "Verified: " & step.summary, "green", 3200)
          else:
            let tag = "try#" & $roundIdx & " [FAILED - no visual change]: " & step.summary
            attemptsLog.add(tag)
            c.emitLog(lkTool, tag)
            if c.annotMgr != nil:
              c.annotMgr.addText(165.0, 295.0, "Retry #" & $roundIdx & " missed — optimizing...", "amber", 2500)

        if roundVerified:
          verifiedSuccess = true
          break

      let honestMsg = formatVerifiedOutcome(finalSay, anyTried, verifiedSuccess, finalSummary, attemptsLog)
      if honestMsg.len > 0:
        c.emitLog(lkGemini, honestMsg)
    except CatchableError as e:
      c.emitLog(lkError, "Local VLM exception: " & e.msg)

proc sendTextPrompt*(c: GeminiLiveClient, text: string): bool =
  let clean = text.strip()
  if clean.len == 0:
    return false
  if not c.running.load() or not c.setupReady.load():
    c.emitLog(lkError, "Not connected yet — click Connect first.")
    return false
  c.touchActivity()
  c.setUserGoal(clean, resetSteps = true)
  c.silentActionTurn.store(false)
  c.interruptTailActive.store(false)
  c.interruptTailDone.store(false)
  c.interruptTailWords.store(0)
  c.interruptTailSpeedMilli.store(1000)
  c.turnInFlight.store(true)
  c.emitLog(lkUser, clean)

  if c.cfg.backend == "local":
    if c.localTurnThreadStarted:
      joinThread(c.localTurnThread)
      c.localTurnThreadStarted = false
    withLock(c.statusTextLock):
      c.localTurnPrompt = clean
    createThread(c.localTurnThread, executeLocalVlmTurnThread, c)
    c.localTurnThreadStarted = true
    return true

  let msg = %*{
    "clientContent": {
      "turns": [
        {
          "role": "user",
          "parts": [{"text": clean}]
        }
      ],
      "turnComplete": true
    }
  }
  return c.sendJson(msg)

proc countWords(s: string): int =
  for tok in s.splitWhitespace():
    if tok.len > 0:
      inc result

proc triggerInterruptTail(c: GeminiLiveClient) =
  ## When the user interrupts mid-response, finish up to <=6 remaining words
  ## (or until the next comma/clause boundary) at dynamically increasing speed up to 2x,
  ## so a complete value phrase lands cleanly before pivoting to the user's new input.
  if c.silentActionTurn.load():
    return
  if not c.interruptTailActive.load() and c.audioOut.isPlaying():
    c.interruptTailActive.store(true)
    c.interruptTailDone.store(false)
    c.interruptTailWords.store(0)
    c.interruptTailSpeedMilli.store(1400) # Start at 1.4x and dynamically accelerate up to 2.0x
    c.interruptTailStartMs.store(nowMs())
    discard c.audioOut.accelerateTailOnInterrupt(maxSourceMs = 1350, startSpeed = 1.35, endSpeed = 2.0)

proc hasCourseCorrection(chunk: string): bool =
  let low = " " & chunk.toLowerAscii() & " "
  for kw in [" actually ", " instead ", " wait ", " no ", " cancel ", " stop ", " never mind", " nevermind", " scratch that", " change "]:
    if low.contains(kw):
      return true
  return false

proc computeActionValueScore*(fullText, latestChunk: string, alreadyDispatched: bool): tuple[score: float64, isPivot: bool, reason: string] =
  ## Scores whether the user's cumulative partial speech contains a concrete, high-value
  ## desktop/annotation action worth executing early (>= ActionValueThreshold = 0.65).
  ## Purely conversational speech (e.g. "hello what do i call you spacefall, can i call u space?")
  ## scores near 0.0 so no unnecessary action or mid-speech turn is triggered.
  let cleaned = fullText.toLowerAscii().replace(",", " ").replace(".", " ").replace("?", " ").replace("!", " ")
  var words: seq[string] = @[]
  for tok in cleaned.splitWhitespace():
    if tok.len > 0:
      words.add(tok)
  if words.len < 2:
    return (0.0, false, "too-short")

  let low = " " & words.join(" ") & " "

  const ActionVerbs = [
    "open", "launch", "start", "run", "click", "tap", "press", "hit",
    "type", "write", "search", "scroll", "move", "drag", "close", "switch",
    "navigate", "copy", "paste", "select", "minimize", "maximize",
    "highlight", "circle", "arrow", "annotate", "draw", "box", "clear", "mark"
  ]
  const MultiWordActions = [
    " double click ", " right click ", " go to ", " show me where ", " point to ", " point at ", " zoom in ", " zoom out "
  ]
  const FillerWords = [
    "the", "a", "an", "to", "on", "in", "at", "for", "of", "please", "can", "could",
    "you", "me", "my", "this", "that", "it", "now", "just", "hey", "hi", "hello",
    "spacefall", "space", "um", "uh", "like", "maybe", "would"
  ]
  const ConcreteHints = [
    "up", "down", "left", "right", "enter", "tab", "escape", "backspace", "ctrl", "alt",
    "button", "menu", "window", "screen", "tab", "link", "bar", "icon", "file", "folder",
    "notepad", "calculator", "calc", "chrome", "edge", "browser", "terminal", "powershell",
    "cmd", "code", "vscode", "settings", "explorer", "spotify", "discord", "slack",
    "youtube", "google", "github", "gmail", "annotations", "here", "there"
  ]

  var verbIdx = -1
  var matchedVerb = ""
  for i, w in words:
    if w in ActionVerbs:
      verbIdx = i
      matchedVerb = w
      break
  if verbIdx < 0:
    for mw in MultiWordActions:
      if low.contains(mw):
        verbIdx = 0
        matchedVerb = mw.strip()
        break

  var isPivot = alreadyDispatched and hasCourseCorrection(latestChunk)
  if verbIdx < 0 and not isPivot:
    return (0.0, false, "conversational")

  var score = 0.0
  if verbIdx >= 0:
    score += 0.42

  # Count meaningful non-filler target words AFTER the action verb
  var targetWords = 0
  var hasConcreteTarget = false
  if verbIdx >= 0:
    for i in (verbIdx + 1) ..< words.len:
      let w = words[i]
      if w in ConcreteHints or w.contains(".") or w.contains("http") or w.contains("+"):
        hasConcreteTarget = true
      if w notin FillerWords and w.len >= 2:
        inc targetWords

  if hasConcreteTarget or targetWords >= 1:
    score += 0.30
  if targetWords >= 2:
    score += 0.12
  if targetWords >= 4:
    score += 0.08
  if matchedVerb in ["highlight", "circle", "arrow", "annotate", "draw", "box", "clear", "mark"]:
    score += 0.08

  # Penalize purely social/question phrases unless a strong concrete action target is present
  for q in [" what do i ", " can i call ", " who are you ", " how are you ", " what is your ", " what should i call "]:
    if low.contains(q) and not hasConcreteTarget:
      score -= 0.50
      break

  if isPivot:
    score = max(score + 0.22, ActionValueThreshold + 0.25)

  score = clamp(score, 0.0, 1.0)
  let reason =
    if isPivot: "pivot:" & matchedVerb
    elif matchedVerb.len > 0: "action:" & matchedVerb
    else: "none"
  return (score, isPivot, reason)

proc dispatchIncrementalUtterance(c: GeminiLiveClient, fullText: string, wordCount: int, isFirst, isPivot: bool, score: float64) =
  if not c.running.load() or not c.setupReady.load() or fullText.len == 0:
    return
  c.setUserGoal(fullText, resetSteps = isPivot)
  if c.visionOn.load():
    c.sendScreenFrame()
  if isPivot:
    c.audioOut.flush()
  c.touchActivity()
  c.silentActionTurn.store(true) # Strictly suppress ALL spoken audio/thought output for this early-action turn!
  c.turnInFlight.store(true)

  var doneSteps: seq[string]
  withLock(c.goalLock):
    doneSteps = c.completedSteps
  let curWin = getActiveWindowInfo(c.autoState.getTargetMonitor()){"title"}.getStr("")
  let stateCtx =
    (if doneSteps.len > 0: " ALREADY COMPLETED (DO NOT REPEAT): [" & doneSteps.join("; ") & "]." else: "") &
    (if curWin.len > 0: " Current active window: \"" & curWin & "\"." else: "")

  let tag =
    if isPivot:
      "[Silent early tool PIVOT @ " & $wordCount & " words, value=" & formatFloat(score, ffDecimal, 2) & "]"
    elif isFirst:
      "[Silent early tool CHECK @ " & $wordCount & " words, value=" & formatFloat(score, ffDecimal, 2) & "]"
    else:
      "[Silent early tool +1s update @ " & $wordCount & " words, value=" & formatFloat(score, ffDecimal, 2) & "]"
  let prompt = tag & " User goal from word 1: \"" & fullText & "\"." & stateCtx &
    " User is still speaking. Inspect the current screenshot: ONLY execute the NEXT needed step(s) (max 900ms batch) if not already done; NEVER repeat completed clicks from start. Produce ZERO spoken commentary."
  let msg = %*{
    "clientContent": {
      "turns": [
        {
          "role": "user",
          "parts": [{"text": prompt}]
        }
      ],
      "turnComplete": true
    }
  }
  discard c.sendJson(msg)

proc onInputTranscriptChunk(c: GeminiLiveClient, chunk: string) =
  let clean = chunk.strip()
  if clean.len == 0:
    return
  let now = nowMs()
  c.lastUserSpeechMs.store(now)
  # If Gemini is mid-response, finish <=6 words at dynamically ramping speed up to 2x instead of cutting mid-word
  c.triggerInterruptTail()

  var shouldDispatch = false
  var isFirst = false
  var isPivot = false
  var fullSnap = ""
  var wc = 0
  var scoreSnap = 0.0

  withLock(c.utterLock):
    # Start fresh utterance if previous utterance finished >2.2s ago
    if c.curUtterance.len > 0 and (now - c.lastWordMs) > 2200 and not c.turnInFlight.load():
      c.curUtterance = ""
      c.lastDispatchedWords = 0
      c.lastActionValueScore = 0.0
      c.utteranceDispatched = false
    if c.curUtterance.len == 0:
      c.curUtterance = clean
    else:
      c.curUtterance.add(" " & clean)
    c.lastWordMs = now
    wc = countWords(c.curUtterance)
    fullSnap = c.curUtterance
    if wc >= 2:
      c.setUserGoal(fullSnap, resetSteps = false)

    if c.earlyActionOn.load() and wc >= 2:
      let (valScore, pivotHit, _) = computeActionValueScore(fullSnap, clean, c.utteranceDispatched)
      if not c.utteranceDispatched and valScore >= ActionValueThreshold:
        # Meaningful high-value action detected on first few words: act immediately & silently!
        c.utteranceDispatched = true
        c.lastEarlyDispatchMs = now
        c.lastDispatchedWords = wc
        c.lastActionValueScore = valScore
        shouldDispatch = true
        isFirst = true
        scoreSnap = valScore
      elif c.utteranceDispatched and pivotHit and wc > c.lastDispatchedWords:
        # User changed direction mid-sentence: pivot immediately with full start-to-now context!
        c.lastEarlyDispatchMs = now
        c.lastDispatchedWords = wc
        c.lastActionValueScore = max(c.lastActionValueScore, valScore)
        shouldDispatch = true
        isPivot = true
        scoreSnap = valScore
      elif c.utteranceDispatched and wc > c.lastDispatchedWords and (now - c.lastEarlyDispatchMs) >= 1000 and
           valScore >= ActionValueThreshold and valScore > c.lastActionValueScore + 0.05:
        # Gradual 1-second incremental update ONLY when value score exceeds previous score!
        c.lastEarlyDispatchMs = now
        c.lastDispatchedWords = wc
        c.lastActionValueScore = valScore
        shouldDispatch = true
        scoreSnap = valScore

  if shouldDispatch:
    c.dispatchIncrementalUtterance(fullSnap, wc, isFirst, isPivot, scoreSnap)

proc maybeDispatchScheduledIncremental(c: GeminiLiveClient) =
  ## Fires gradual ~1-second incremental context updates while the user is still speaking,
  ## only when the updated utterance's action value score exceeds the previous score & threshold.
  if not c.earlyActionOn.load() or not c.running.load() or not c.setupReady.load():
    return
  let now = nowMs()
  var shouldDispatch = false
  var fullSnap = ""
  var wc = 0
  var scoreSnap = 0.0
  withLock(c.utterLock):
    if c.curUtterance.len > 0 and c.utteranceDispatched:
      wc = countWords(c.curUtterance)
      if wc > c.lastDispatchedWords and (now - c.lastEarlyDispatchMs) >= 1000:
        let (valScore, _, _) = computeActionValueScore(c.curUtterance, "", true)
        if valScore >= ActionValueThreshold and valScore > c.lastActionValueScore + 0.05:
          c.lastEarlyDispatchMs = now
          c.lastDispatchedWords = wc
          c.lastActionValueScore = valScore
          fullSnap = c.curUtterance
          scoreSnap = valScore
          shouldDispatch = true
      elif (now - c.lastWordMs) > 3500 and not c.turnInFlight.load():
        # Clear completed stale utterance buffer after 3.5s silence
        c.curUtterance = ""
        c.lastDispatchedWords = 0
        c.lastActionValueScore = 0.0
        c.utteranceDispatched = false
  if shouldDispatch:
    c.dispatchIncrementalUtterance(fullSnap, wc, isFirst = false, isPivot = false, score = scoreSnap)

proc maybeReevaluateStalledGoal*(c: GeminiLiveClient) =
  ## If an active goal has waited/stalled > 2s (ActionWaitTimeoutMs) without completing,
  ## capture fresh screen state, reset the stalled step plan from the CURRENT state,
  ## and prompt Gemini to take the next steps toward the user's goal.
  if not c.running.load() or not c.setupReady.load() or c.isUserTalking():
    return
  let now = nowMs()
  var shouldReeval = false
  var goalSnap = ""
  var priorSteps: seq[string]
  withLock(c.goalLock):
    if c.goalActive and c.currentGoal.len > 0 and c.completedSteps.len > 0 and
       c.turnInFlight.load() and c.reevalCount < 2 and
       (now - c.lastActionCycleMs) >= ActionWaitTimeoutMs and
       (now - c.lastReevalMs) >= ActionWaitTimeoutMs:
      shouldReeval = true
      goalSnap = c.currentGoal
      priorSteps = c.completedSteps
      c.lastReevalMs = now
      inc c.reevalCount
      # Reset step dedup history from the current state so fresh recovery steps can run
      c.recentActions.setLen(0)

  if shouldReeval:
    if c.visionOn.load():
      c.sendScreenFrame()
    let curWin = getActiveWindowInfo(c.autoState.getTargetMonitor()){"title"}.getStr("")
    let prompt = "[2s Timeout State Re-evaluation] User goal: \"" & goalSnap & "\". " &
      "Current active window: \"" & curWin & "\". Prior actions: [" & priorSteps.join("; ") & "]. " &
      "Inspect the fresh screenshot now: if the goal is already complete, do NOT call any tools; " &
      "otherwise reset remaining steps from the CURRENT state and run only the next step(s) (max 900ms)."
    c.touchActivity()
    let msg = %*{
      "clientContent": {
        "turns": [
          {
            "role": "user",
            "parts": [{"text": prompt}]
          }
        ],
        "turnComplete": true
      }
    }
    discard c.sendJson(msg)

proc sendIdleCommentaryNudge*(c: GeminiLiveClient) =
  ## Nudges Gemini Live to speak about what it sees on the watched screen while idle.
  if not c.running.load() or not c.setupReady.load() or not c.visionOn.load():
    return
  c.sendScreenFrame()
  c.touchActivity()
  c.silentActionTurn.store(false)
  c.interruptTailActive.store(false)
  c.interruptTailDone.store(false)
  c.interruptTailWords.store(0)
  c.interruptTailSpeedMilli.store(1000)
  c.turnInFlight.store(true)
  let msg = %*{
    "clientContent": {
      "turns": [
        {
          "role": "user",
          "parts": [{
            "text": "[Idle screen check] Briefly read or describe what you currently see on the watched screen in 1-2 natural sentences. Do not mention this prompt or any internal reasoning."
          }]
        }
      ],
      "turnComplete": true
    }
  }
  discard c.sendJson(msg)

proc emergencyStop*(c: GeminiLiveClient) =
  c.autoState.emergencyStopped.store(true)
  c.autoState.enabled.store(false)
  c.audioOut.flush()
  c.clearCurrentGoal()
  if c.annotMgr != nil:
    c.annotMgr.clearAll()
  if c.running.load():
    c.setState(lsLive, "STOPPED (Esc) — Control paused")
  c.emitLog(lkSystem, "Emergency stop triggered (Esc) — audio flushed, annotations cleared & control paused.")

proc resumeControl*(c: GeminiLiveClient) =
  c.autoState.emergencyStopped.store(false)
  c.autoState.enabled.store(true)
  c.emitLog(lkSystem, "Desktop control enabled.")

proc handleServerMessage(c: GeminiLiveClient, rawJson: string) =
  var node: JsonNode
  try:
    node = parseJson(rawJson)
  except CatchableError:
    return

  if node.hasKey("setupComplete"):
    c.setupReady.store(true)
    c.touchActivity()
    c.setState(lsLive, "Live — speak or type...")
    c.emitLog(lkSystem, "Connected (" & c.cfg.model & ")")
    if c.visionOn.load():
      c.sendScreenFrame()
    var queued = ""
    withLock(c.statusTextLock):
      if c.pendingPrompt.len > 0:
        queued = c.pendingPrompt
        c.pendingPrompt = ""
    if queued.len > 0:
      discard c.sendTextPrompt(queued)
    return

  if node.hasKey("goAway"):
    c.emitLog(lkSystem, "Server requested session rollover (goAway).")
    return

  var turnDone = false
  if node.hasKey("serverContent"):
    let sc = node["serverContent"]
    c.touchActivity()
    let isSilentAction = c.silentActionTurn.load()
    var inTail = c.interruptTailActive.load() and not c.interruptTailDone.load()
    if inTail and (nowMs() - c.interruptTailStartMs.load()) > 1100'i64:
      c.interruptTailDone.store(true)
      inTail = false
    let suppressSpeech = isSilentAction or (c.isUserTalking() and not inTail)

    if sc.hasKey("interrupted") and sc["interrupted"].getBool(false):
      # Let any already-queued accelerated 2x tail (<=6 words) finish cleanly; stop accepting more chunks from old turn
      if not c.interruptTailActive.load():
        discard c.audioOut.accelerateTailOnInterrupt(maxSourceMs = 1200, startSpeed = 1.4, endSpeed = 2.0)
      c.interruptTailDone.store(true)
      c.turnInFlight.store(false)
      c.silentActionTurn.store(false)
      c.commitCurrentTurnUsage()
    if sc.hasKey("turnComplete") and sc["turnComplete"].getBool(false):
      c.turnInFlight.store(false)
      c.silentActionTurn.store(false)
      c.interruptTailActive.store(false)
      c.interruptTailDone.store(false)
      c.interruptTailWords.store(0)
      c.interruptTailSpeedMilli.store(1000)
      withLock(c.goalLock):
        if not c.turnHadTools:
          c.goalActive = false
        c.turnHadTools = false
      turnDone = true
    if sc.hasKey("usageMetadata"):
      c.recordUsageMetadata(sc["usageMetadata"], turnDone)

    if sc.hasKey("inputTranscription"):
      let txt = sc["inputTranscription"]{"text"}.getStr("").strip()
      if txt.len > 0:
        c.emitLog(lkUser, txt)
        c.onInputTranscriptChunk(txt)

    if sc.hasKey("outputTranscription"):
      let txt = sc["outputTranscription"]{"text"}.getStr("").strip()
      if txt.len > 0 and not suppressSpeech:
        c.emitLog(lkGemini, txt)
        if inTail:
          let addedWords = int32(countWords(txt))
          let totalTailWords = c.interruptTailWords.load() + addedWords
          c.interruptTailWords.store(totalTailWords)
          # Dynamically ramp speed toward 2.0x as tail words arrive; stop at comma/punctuation or <=6 words max
          let nextSpd = min(2000'i32, c.interruptTailSpeedMilli.load() + 180'i32)
          c.interruptTailSpeedMilli.store(nextSpd)
          if totalTailWords >= MaxInterruptTailWords or
             txt.contains(",") or txt.contains(".") or txt.contains("?") or txt.contains("!"):
            c.interruptTailDone.store(true)

    if sc.hasKey("modelTurn") and sc["modelTurn"].hasKey("parts"):
      for part in sc["modelTurn"]["parts"]:
        # Never speak or emit internal model thoughts!
        if part{"thought"}.getBool(false):
          continue
        if part.hasKey("inlineData"):
          let idata = part["inlineData"]
          let mime = idata{"mimeType"}.getStr("")
          let b64 = idata{"data"}.getStr("")
          if b64.len > 0 and mime.startsWith("audio/pcm"):
            let tailAllowed = c.interruptTailActive.load() and not c.interruptTailDone.load()
            if not isSilentAction and ((not c.isUserTalking()) or tailAllowed):
              try:
                let pcm = decode(b64)
                if tailAllowed:
                  let spdMilli = c.interruptTailSpeedMilli.load()
                  let curSpd = clamp(float64(spdMilli) / 1000.0, 1.35, 2.0)
                  c.interruptTailSpeedMilli.store(min(2000'i32, spdMilli + 140'i32))
                  c.audioOut.writePcm(pcm, curSpd)
                else:
                  c.audioOut.writePcm(pcm, 1.0)
              except CatchableError:
                discard
        elif part.hasKey("text"):
          let t = part["text"].getStr("").strip()
          if t.len > 0 and not suppressSpeech:
            c.emitLog(lkGemini, t)

  if node.hasKey("usageMetadata"):
    c.recordUsageMetadata(node["usageMetadata"], turnDone)
  elif turnDone:
    c.commitCurrentTurnUsage()

  if node.hasKey("toolCall") and node["toolCall"].hasKey("functionCalls"):
    c.touchActivity()
    c.turnInFlight.store(true)
    withLock(c.goalLock):
      c.turnHadTools = true
    let dbgOn = c.debugMode.load()
    if dbgOn:
      c.setState(lsActing, "Executing desktop action...")

    # Enforce 1-second minimum spacing between desktop action cycles
    var hasDesktopAction = false
    for fc in node["toolCall"]["functionCalls"]:
      let fn = fc{"name"}.getStr("")
      if fn notin ["get_active_window", "take_screenshot", "clear_annotations", "annotate_box", "annotate_arrow", "annotate_text", "annotate_circle"]:
        hasDesktopAction = true
        break
    if hasDesktopAction:
      var prevCycleMs: int64 = 0
      withLock(c.goalLock):
        prevCycleMs = c.lastActionCycleMs
      let sincePrev = nowMs() - prevCycleMs
      if prevCycleMs > 0 and sincePrev < ActionCycleMinMs:
        var rem = int(ActionCycleMinMs - sincePrev)
        while rem > 0 and c.running.load() and not c.autoState.emergencyStopped.load():
          let step = min(40, rem)
          Sleep(DWORD(step))
          rem -= step

    let batchStartMs = nowMs()
    var responses = newJArray()
    var wantFullFrame = false
    var verifyRoiSet = false
    var verifyRoiRect: RECT
    var verifyRoiLabel = "VERIFY ROI"
    var executedMutatingInTurn = 0
    var batchAbortedByFocus = false
    var batchAbortReason = ""
    let monRect = c.autoState.getTargetMonitor()

    proc executeVerifiedMutatingStep(fnName: string, fnArgs: JsonNode, isFromQueue = false): tuple[summary: string, respObj: JsonNode, abortedFocus: bool, abortReason: string, usedRoi: bool, roiRc: RECT] =
      let fgBefore = c.autoState.isForegroundOnTargetMonitor()
      let curWinBefore = fgBefore.title
      c.recordWindowHistory(curWinBefore)

      # Pre-step continuity & drift check: detect ANY unexpected screen or tab/window change since last verified step!
      let preFullHash = captureRectQuickHash(monRect)
      let drift = c.detectUnexpectedDrift(preFullHash, fgBefore.fgHwnd, curWinBefore)
      if isFromQueue and (drift.tabOrWinDrift or (drift.screenDrift and fnName in ["type_text", "press_key"])):
        let cleared = c.clearActionQueue()
        c.updateVerifiedBaseline(preFullHash, fgBefore.fgHwnd, curWinBefore)
        let rsn = "Screen or tab state changed unexpectedly before queued " & fnName &
          " (prev='" & drift.prevWin & "', now='" & curWinBefore & "'); auto-cleared " & $cleared &
          " queued step(s). Inspect full screen, undo/clean up any stray input if needed, and refine next steps."
        return (
          fnName & " (paused: screen/tab drift)",
          %*{
            "ok": false,
            "external_screen_drift": drift.screenDrift,
            "tab_or_window_drift": drift.tabOrWinDrift,
            "previous_window": drift.prevWin,
            "verified_window_after": curWinBefore,
            "previous_tab_history": c.getTabHistory(),
            "on_target_monitor": fgBefore.ok,
            "queue_auto_cleared": cleared,
            "needs_state_refinement": true,
            "reason": rsn
          },
          true, rsn, false, monRect
        )

      let (isDup, priorSteps) = c.checkAndRecordAction(fnName, fnArgs, curWinBefore)
      if isDup:
        return (
          fnName & " (skipped duplicate)",
          %*{
            "ok": true,
            "skipped_duplicate": true,
            "verified_window_after": curWinBefore,
            "previous_tab_history": c.getTabHistory(),
            "on_target_monitor": fgBefore.ok,
            "completed_steps": priorSteps,
            "note": "Already executed toward current goal; do NOT repeat from start. Check verification screenshot and advance or call clear_action_queue."
          },
          false, "", false, monRect
        )

      # Execute with formal ROI verification + automatic click/drag failure adjustment!
      let adj = c.executeVerifiedWithAutoAdjust(fnName, fnArgs, monRect, preFullHash, fgBefore, dbgOn)
      let summary = adj.summary
      var respObj = adj.respObj
      let roiRect = adj.roiRect
      let hasLocalRoi = adj.hasLocalRoi
      let roiChanged = adj.roiChanged
      let fullChanged = adj.fullChanged
      let winChanged = adj.winChanged
      let fullHashAfter = adj.fullHashAfter
      let fgAfter = adj.fgAfter
      let incompleteSent = respObj{"incomplete_sentence"}.getBool(false)
      let needsCleanup = respObj{"needs_cleanup_or_undo"}.getBool(false)
      let nonIntrusiveClick =
        (fnName == "click" and respObj{"click_mode"}.getStr("") == "postmessage_non_intrusive") or
        (fnName == "drag" and respObj{"drag_mode"}.getStr("") == "postmessage_non_intrusive")

      c.updateVerifiedBaseline(fullHashAfter, fgAfter.fgHwnd, fgAfter.title)

      # Use focused ROI screenshot ONLY when locally verifiable AND no unexpected drift/cleanup/window change occurred;
      # otherwise fall back to full current watched screen so Gemini sees the complete state!
      let roiVerifiable = hasLocalRoi and roiChanged and (not winChanged) and (fgAfter.ok or nonIntrusiveClick) and
                          (not drift.screenDrift) and (not drift.tabOrWinDrift) and (not needsCleanup)

      respObj["attempt_status"] = %(if adj.verified: "SUCCESS" else: "FAILED")
      if adj.adjustment.len > 0:
        respObj["adjustment_applied"] = %adj.adjustment
      respObj["verification_mode"] = %(if roiVerifiable: "roi_screenshot" else: "full_screen_fallback")
      respObj["roi_rect"] = %*{"left": roiRect.left, "top": roiRect.top, "width": roiRect.width, "height": roiRect.height}
      respObj["roi_changed"] = %roiChanged
      respObj["screen_changed"] = %(roiChanged or fullChanged)
      respObj["window_changed"] = %winChanged
      respObj["external_screen_drift"] = %drift.screenDrift
      respObj["tab_or_window_drift"] = %drift.tabOrWinDrift
      respObj["verified_window_before"] = %curWinBefore
      respObj["verified_window_after"] = %fgAfter.title
      respObj["previous_tab_history"] = %c.getTabHistory()
      respObj["on_target_monitor"] = %(fgAfter.ok or nonIntrusiveClick)
      respObj["last_action_performed"] = %summary

      if not roiChanged and not fullChanged and fnName in ["click", "type_text", "drag"]:
        respObj["unverifiable_no_visual_change"] = %true
        respObj["refinement_hint"] = %("No visual change detected after " & fnName & " (element may be unfocused, covered, or already in target state). Inspect full screen and refine next step.")
        # Never block a retry/adjustment when a click produced zero visual change
        withLock(c.goalLock):
          if c.recentActions.len > 0:
            c.recentActions.setLen(c.recentActions.len - 1)

      if incompleteSent or needsCleanup:
        respObj["cleanup_hint"] = %"Incomplete text was typed before focus changed; inspect screen and undo (ctrl+z) or clean up stray text before continuing."

      withLock(c.goalLock):
        c.lastActionPerformed = summary
      c.recordCompletedStep(summary, fgAfter.title)

      var aborted = false
      var reason = ""
      if respObj{"focus_changed_by_user"}.getBool(false) or (not fgAfter.ok and not nonIntrusiveClick) or incompleteSent:
        let cleared = c.clearActionQueue()
        aborted = true
        reason = "Focus or input interrupted (window='" & fgAfter.title & "', on_target_monitor=" & $fgAfter.ok &
          ", incomplete_sentence=" & $incompleteSent & "); auto-cleared " & $cleared &
          " queued step(s). Inspect full screen, clean up/undo if needed, and refine steps."
        respObj["queue_auto_cleared"] = %cleared
      elif winChanged:
        let cleared = c.clearActionQueue()
        aborted = true
        reason = "Window/tab changed from '" & curWinBefore & "' to '" & fgAfter.title & "' after " & summary &
          "; auto-cleared " & $cleared & " queued step(s). Verify whether this new screen state matches your goal before proceeding."
        respObj["queue_auto_cleared"] = %cleared

      return (summary, respObj, aborted, reason, roiVerifiable, roiRect)

    for fc in node["toolCall"]["functionCalls"]:
      let callId = fc{"id"}.getStr("")
      let fnName = fc{"name"}.getStr("")
      let fnArgs = if fc.hasKey("args") and fc["args"].kind == JObject: fc["args"] else: newJObject()
      var summary = ""
      var respObj: JsonNode

      let isMutating = fnName in ["click", "drag", "type_text", "press_key", "scroll", "open_app"]
      let fgNow = c.autoState.isForegroundOnTargetMonitor()

      # Queue-driven formal verification:
      # Only ONE mutating click/keystroke/type step executes before formal ROI/screen verification!
      # Any additional mutating actions in the same toolCall batch are ENQUEUED cleanly so the AI
      # sees the verification screenshot + last_action_performed + next_action_in_queue and can
      # call proceed_next_queued_action OR clear_action_queue to replan from current screen state!
      if batchAbortedByFocus and isMutating:
        summary = fnName & " (aborted: focus changed)"
        respObj = %*{
          "ok": false,
          "aborted_focus_changed": true,
          "verified_window_after": fgNow.title,
          "on_target_monitor": fgNow.ok,
          "reason": batchAbortReason
        }
        wantFullFrame = true
      elif isMutating and executedMutatingInTurn >= 1:
        c.enqueueAction(fnName, fnArgs)
        let qDesc = describeQueuedAction(fnName, fnArgs)
        summary = "queued:" & qDesc
        respObj = %*{
          "ok": true,
          "queued_for_verification": true,
          "queued_action": qDesc,
          "last_action_performed": (block:
            var la: string
            withLock(c.goalLock): la = c.lastActionPerformed
            la),
          "next_action_in_queue": c.peekNextQueuedAction(),
          "remaining_queue_count": c.queuedActionCount(),
          "instruction": "Inspect the formal verification screenshot first. Call proceed_next_queued_action to run the next queued step, or clear_action_queue to replan from the current screen state."
        }
      else:
        case fnName
        of "clear_action_queue":
          let cleared = c.clearActionQueue()
          summary = "clear_action_queue(" & $cleared & ")"
          respObj = %*{
            "ok": true,
            "cleared_count": cleared,
            "verified_window_after": fgNow.title,
            "on_target_monitor": fgNow.ok,
            "note": "Action queue cleared. Plan new steps based on the current screen state."
          }
          wantFullFrame = true
        of "proceed_next_queued_action":
          let popped = c.popNextQueuedAction()
          if not popped.hasItem:
            summary = "proceed_next_queued_action (empty)"
            respObj = %*{"ok": true, "queue_empty": true, "verified_window_after": fgNow.title}
          else:
            let stepRes = executeVerifiedMutatingStep(popped.item.fnName, popped.item.fnArgs, isFromQueue = true)
            summary = "dequeued:" & stepRes.summary
            respObj = stepRes.respObj
            inc executedMutatingInTurn
            if stepRes.abortedFocus:
              batchAbortedByFocus = true
              batchAbortReason = stepRes.abortReason
              wantFullFrame = true
            elif stepRes.usedRoi:
              verifyRoiSet = true
              verifyRoiRect = stepRes.roiRc
              verifyRoiLabel = "VERIFY ROI (" & popped.item.fnName & ")"
            else:
              wantFullFrame = true
        of "annotate_box":
          let x = fnArgs{"x"}.getFloat(200.0)
          let y = fnArgs{"y"}.getFloat(200.0)
          let bw = fnArgs{"width"}.getFloat(180.0)
          let bh = fnArgs{"height"}.getFloat(120.0)
          let lbl = fnArgs{"label"}.getStr("")
          let col = fnArgs{"color"}.getStr("teal")
          let dur = fnArgs{"duration_ms"}.getInt(6000)
          if c.annotMgr != nil:
            c.annotMgr.addBox(x, y, bw, bh, lbl, col, dur)
          summary = "annotate_box(" & $int(x) & "," & $int(y) & (if lbl.len > 0: " \"" & lbl & "\"" else: "") & ")"
          respObj = %*{"ok": true}
        of "annotate_arrow":
          let x1 = fnArgs{"from_x"}.getFloat(300.0)
          let y1 = fnArgs{"from_y"}.getFloat(300.0)
          let x2 = fnArgs{"to_x"}.getFloat(500.0)
          let y2 = fnArgs{"to_y"}.getFloat(400.0)
          let lbl = fnArgs{"label"}.getStr("")
          let col = fnArgs{"color"}.getStr("cyan")
          let dur = fnArgs{"duration_ms"}.getInt(6000)
          if c.annotMgr != nil:
            c.annotMgr.addArrow(x1, y1, x2, y2, lbl, col, dur)
          summary = "annotate_arrow(" & $int(x1) & "," & $int(y1) & " -> " & $int(x2) & "," & $int(y2) & ")"
          respObj = %*{"ok": true}
        of "annotate_text":
          let x = fnArgs{"x"}.getFloat(500.0)
          let y = fnArgs{"y"}.getFloat(120.0)
          let txt = fnArgs{"text"}.getStr("")
          let col = fnArgs{"color"}.getStr("violet")
          let dur = fnArgs{"duration_ms"}.getInt(6000)
          if c.annotMgr != nil and txt.len > 0:
            c.annotMgr.addText(x, y, txt, col, dur)
          summary = "annotate_text(\"" & txt & "\")"
          respObj = %*{"ok": true}
        of "annotate_circle":
          let x = fnArgs{"x"}.getFloat(500.0)
          let y = fnArgs{"y"}.getFloat(500.0)
          let rad = fnArgs{"radius"}.getFloat(45.0)
          let lbl = fnArgs{"label"}.getStr("")
          let col = fnArgs{"color"}.getStr("amber")
          let dur = fnArgs{"duration_ms"}.getInt(6000)
          if c.annotMgr != nil:
            c.annotMgr.addCircle(x, y, rad, lbl, col, dur)
          summary = "annotate_circle(" & $int(x) & "," & $int(y) & ")"
          respObj = %*{"ok": true}
        of "clear_annotations":
          if c.annotMgr != nil:
            c.annotMgr.clearAll()
          summary = "clear_annotations()"
          respObj = %*{"ok": true}
        of "wait_ms":
          let reqMs = fnArgs{"ms"}.getInt(500)
          let clampedMs = clamp(reqMs, 50, int(ActionWaitTimeoutMs))
          let clampedArgs = %*{"ms": clampedMs}
          var nf: bool
          (summary, respObj, nf) = executeToolCall(c.autoState, "wait_ms", clampedArgs)
          discard nf
          let fgAfter = c.autoState.isForegroundOnTargetMonitor()
          respObj["verified_window_after"] = %fgAfter.title
          respObj["on_target_monitor"] = %fgAfter.ok
          wantFullFrame = true
          if reqMs >= int(ActionWaitTimeoutMs):
            respObj["timed_out_2s"] = %true
            respObj["note"] = %"2s wait timeout reached; re-evaluate current screen state and reset remaining steps from here."
            withLock(c.goalLock):
              c.recentActions.setLen(0)
        else:
          if isMutating:
            let stepRes = executeVerifiedMutatingStep(fnName, fnArgs)
            summary = stepRes.summary
            respObj = stepRes.respObj
            inc executedMutatingInTurn
            if stepRes.abortedFocus:
              batchAbortedByFocus = true
              batchAbortReason = stepRes.abortReason
              wantFullFrame = true
            elif stepRes.usedRoi:
              verifyRoiSet = true
              verifyRoiRect = stepRes.roiRc
              verifyRoiLabel = "VERIFY ROI (" & fnName & ")"
            else:
              wantFullFrame = true
          else:
            var nf: bool
            (summary, respObj, nf) = executeToolCall(c.autoState, fnName, fnArgs)
            if nf: wantFullFrame = true

      # Attach live queue snapshot (last_action_performed & next_action_in_queue) to every tool response
      var lastAct = ""
      withLock(c.goalLock):
        lastAct = c.lastActionPerformed
      let nextQueued = c.peekNextQueuedAction()
      if lastAct.len > 0 and not respObj.hasKey("last_action_performed"):
        respObj["last_action_performed"] = %lastAct
      if nextQueued.len > 0:
        respObj["next_action_in_queue"] = %nextQueued
        respObj["remaining_queue_count"] = %c.queuedActionCount()

      if dbgOn:
        c.emitLog(lkTool, summary)
      var fr = %*{
        "name": fnName,
        "response": respObj
      }
      if callId.len > 0:
        fr["id"] = %callId
      responses.add(fr)

    discard batchStartMs
    # Stream formal verification screenshot BEFORE returning toolResponse:
    # focused ROI screenshot when locally verifiable, or full current watched screen when unverifiable!
    if c.visionOn.load():
      if wantFullFrame:
        c.sendScreenFrame()
        Sleep(40)
      elif verifyRoiSet:
        c.sendRectFrame(verifyRoiRect, maxW = 640, labelPrefix = verifyRoiLabel)
        Sleep(40)
    discard c.sendJson(%*{
      "toolResponse": {
        "functionResponses": responses
      }
    })
    if c.running.load():
      c.setState(lsLive, "Live • " & c.cfg.model)

proc recvThreadProc(c: GeminiLiveClient) {.thread.} =
  var buf = newSeq[byte](65536)
  var msgAccum = ""
  while c.running.load():
    var bytesRead: DWORD = 0
    var bufType = WINHTTP_WEB_SOCKET_UTF8_MESSAGE_BUFFER_TYPE
    let hWs = c.hWebSocket
    if hWs == nil:
      break
    let rc = WinHttpWebSocketReceive(hWs, addr buf[0], DWORD(buf.len), addr bytesRead, addr bufType)
    if rc != 0'u32:
      if c.running.load():
        c.setState(lsError, "WebSocket disconnected (" & $rc & ")")
        c.emitLog(lkError, "WebSocket receive ended with WinHTTP error " & $rc)
      break

    if bufType == WINHTTP_WEB_SOCKET_CLOSE_BUFFER_TYPE:
      var closeStatus: WORD = 0
      var reasonBuf: array[256, char]
      var reasonLen: DWORD = 0
      discard WinHttpWebSocketQueryCloseStatus(hWs, addr closeStatus, addr reasonBuf[0], 255, addr reasonLen)
      var reasonStr = ""
      if reasonLen > 0:
        reasonStr = newString(int(reasonLen))
        copyMem(addr reasonStr[0], addr reasonBuf[0], int(reasonLen))
      if c.running.load():
        c.setState(lsError, "Closed (" & $closeStatus & "): " & reasonStr)
        c.emitLog(lkError, "Vertex AI closed WebSocket (" & $closeStatus & "): " & reasonStr)
      break

    if bytesRead > 0'u32:
      let oldLen = msgAccum.len
      msgAccum.setLen(oldLen + int(bytesRead))
      copyMem(addr msgAccum[oldLen], addr buf[0], int(bytesRead))

    if bufType == WINHTTP_WEB_SOCKET_UTF8_MESSAGE_BUFFER_TYPE or
       bufType == WINHTTP_WEB_SOCKET_BINARY_MESSAGE_BUFFER_TYPE:
      if msgAccum.len > 0:
        c.handleServerMessage(msgAccum)
        msgAccum.setLen(0)

  c.running.store(false)
  c.setupReady.store(false)
  c.audioIn.stop()
  c.audioOut.flush()

proc micThreadProc(c: GeminiLiveClient) {.thread.} =
  let cb: AudioChunkCallback = proc(pcm: string, rms: float32) {.gcsafe.} =
    if not c.running.load() or not c.setupReady.load():
      return
    if rms > 0.06'f32:
      let now = nowMs()
      c.touchActivity()
      c.lastUserSpeechMs.store(now)
      # User started speaking during Gemini reply: accelerate final <=6 words up to 2x speed
      c.triggerInterruptTail()
    let b64 = encode(pcm)
    let payload = %*{
      "realtimeInput": {
        "mediaChunks": [
          {
            "mimeType": "audio/pcm;rate=16000",
            "data": b64
          }
        ]
      }
    }
    discard c.sendJson(payload)
  c.audioIn.pollLoop(cb)

proc visionThreadProc(c: GeminiLiveClient) {.thread.} =
  while c.running.load():
    if c.setupReady.load() and c.visionOn.load():
      c.sendScreenFrame()
      # When idle (no recent user speech/text, no tool call, not currently speaking), describe screen aloud
      let idleSec = c.cfg.idleCommentarySec
      if idleSec > 0 and c.idleNarrationOn.load() and not c.turnInFlight.load() and
         c.getState() == lsLive and not c.audioOut.isPlaying():
        let elapsed = nowMs() - c.lastActivityMs.load()
        if elapsed >= int64(idleSec) * 1000'i64:
          c.sendIdleCommentaryNudge()
    let intervalMs = max(16'i32, c.frameIntervalMs.load())
    let step = if intervalMs <= 40: DWORD(intervalMs) else: 50'u32
    var slept: int32 = 0
    while slept < intervalMs and c.running.load():
      c.maybeDispatchScheduledIncremental()
      c.maybeReevaluateStalledGoal()
      let curTarget = max(16'i32, c.frameIntervalMs.load())
      if slept >= curTarget:
        break
      Sleep(step)
      slept += int32(step)

proc disconnect*(c: GeminiLiveClient) =
  c.running.store(false)
  c.setupReady.store(false)
  c.audioIn.stop()
  c.audioOut.flush()

  withLock(c.sendLock):
    if c.hWebSocket != nil:
      discard WinHttpWebSocketClose(c.hWebSocket, WINHTTP_WEB_SOCKET_SUCCESS_CLOSE_STATUS, nil, 0)
      discard WinHttpCloseHandle(c.hWebSocket)
      c.hWebSocket = nil
    if c.hConnect != nil:
      discard WinHttpCloseHandle(c.hConnect)
      c.hConnect = nil
    if c.hSession != nil:
      discard WinHttpCloseHandle(c.hSession)
      c.hSession = nil

  if c.threadsStarted:
    joinThread(c.recvThread)
    joinThread(c.micThread)
    joinThread(c.visionThread)
    c.threadsStarted = false
  if c.localTurnThreadStarted:
    joinThread(c.localTurnThread)
    c.localTurnThreadStarted = false

  c.setState(lsDisconnected, "Disconnected")

proc resetForConfigChange*(c: GeminiLiveClient, newCfg: SpacefallConfig, newAuth: GCloudAuth) =
  ## Cleanly resets Vertex AI / Gemini Live state when region, project, billing, or backend changes:
  ## disconnects if live, closes stale WinHTTP warm session bound to the old region, clears errors,
  ## and prepares for a fresh warm-up/reconnect on the new endpoint.
  if c.running.load():
    c.disconnect()
  c.cfg = newCfg
  c.setFps(newCfg.fps)
  withLock(c.authLock):
    if c.hWarmSession != nil:
      discard WinHttpCloseHandle(c.hWarmSession)
      c.hWarmSession = nil
    c.auth = newAuth
    c.auth.cachedToken = ""
    c.auth.tokenFetchedAt = 0.0
  c.warmedUp.store(false)
  c.turnInFlight.store(false)
  c.silentActionTurn.store(false)
  c.clearCurrentGoal()
  c.setState(lsDisconnected, "Ready (" & newCfg.location & ")")

proc connectLocalFallback(c: GeminiLiveClient, reason: string): tuple[ok: bool, err: string] =
  let hRes = checkLocalVlmHealth(c.cfg.localUrl)
  if not hRes.ok:
    return (false, reason)
  c.cfg.backend = "local"
  if c.cfg.localModel.len == 0:
    c.cfg.localModel = hRes.modelId
  c.running.store(true)
  c.setupReady.store(true)
  c.touchActivity()
  c.setState(lsLive, "Local VLM • $0.00")
  c.emitLog(lkSystem, reason & " -> switched automatically to Local VLM (" & hRes.modelId & " @ " & c.cfg.localUrl & " • $0.00)")
  return (true, "")

proc connect*(c: GeminiLiveClient): tuple[ok: bool, err: string] =
  if c.running.load():
    return (true, "")

  if c.cfg.backend == "local":
    c.setState(lsConnecting, "Connecting to local VLM...")
    let hRes = checkLocalVlmHealth(c.cfg.localUrl)
    if not hRes.ok:
      c.setState(lsError, "Local VLM offline (" & c.cfg.localUrl & ")")
      return (false, hRes.err & " — start llama-server on " & c.cfg.localUrl)
    if c.cfg.localModel.len == 0:
      c.cfg.localModel = hRes.modelId
    c.running.store(true)
    c.setupReady.store(true)
    c.touchActivity()
    c.setState(lsLive, "Local VLM • $0.00")
    c.emitLog(lkSystem, "Connected Local VLM (" & hRes.modelId & " @ " & c.cfg.localUrl & " • $0.00)")
    return (true, "")

  let useApiKey = c.cfg.backend == "apikey"
  var bearerToken = ""
  if useApiKey:
    if c.cfg.apiKey.strip().len == 0:
      let fb = c.connectLocalFallback("No Gemini API key configured")
      if fb.ok: return fb
      c.setState(lsError, "Missing Gemini API key")
      return (false, "No Gemini API key configured. Open Settings tab.")
  else:
    if c.cfg.project.len == 0:
      withLock(c.authLock):
        if c.auth.project.len > 0:
          c.cfg.project = c.auth.project
      if c.cfg.project.len == 0:
        let fb = c.connectLocalFallback("No GCP project configured")
        if fb.ok: return fb
        return (false, "No GCP project configured. Open Settings tab.")
    c.setState(lsConnecting, "Loading auth token...")
    var tokRes: tuple[ok: bool, token: string, err: string]
    withLock(c.authLock):
      tokRes = c.auth.getAccessToken()
    if not tokRes.ok:
      let fb = c.connectLocalFallback("gcloud auth unavailable")
      if fb.ok: return fb
      c.setState(lsError, "gcloud auth failed")
      return (false, tokRes.err)
    bearerToken = tokRes.token

  c.setState(lsConnecting, "Connecting to Gemini Live...")
  var hSession: HINTERNET = nil
  withLock(c.authLock):
    hSession = c.hWarmSession
  var ownsSession = false
  if hSession == nil:
    let agentW = toWide("Spacefall/" & AppVersion & " (Windows; Nim)")
    hSession = WinHttpOpen(addr agentW[0], WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, nil, nil, 0)
    ownsSession = true
  if hSession == nil:
    c.setState(lsError, "WinHttpOpen failed")
    return (false, "WinHttpOpen failed: " & $GetLastError())

  if ownsSession:
    discard WinHttpSetTimeouts(hSession, 12000, 12000, 12000, 0)

  let hostStr = c.cfg.wsHost()
  let pathStr = c.cfg.wsPath()
  let hostW = toWide(hostStr)
  let hConnect = WinHttpConnect(hSession, addr hostW[0], 443'u16, 0)
  if hConnect == nil:
    if ownsSession: discard WinHttpCloseHandle(hSession)
    c.setState(lsError, "WinHttpConnect failed")
    return (false, "WinHttpConnect failed for " & hostStr & ": " & $GetLastError())

  let verbW = toWide("GET")
  let pathW = toWide(pathStr)
  let hReq = WinHttpOpenRequest(hConnect, addr verbW[0], addr pathW[0], nil, nil, nil, WINHTTP_FLAG_SECURE)
  if hReq == nil:
    discard WinHttpCloseHandle(hConnect)
    if ownsSession: discard WinHttpCloseHandle(hSession)
    c.setState(lsError, "WinHttpOpenRequest failed")
    return (false, "WinHttpOpenRequest failed: " & $GetLastError())

  if WinHttpSetOption(hReq, WINHTTP_OPTION_UPGRADE_TO_WEB_SOCKET, nil, 0) == 0:
    discard WinHttpCloseHandle(hReq)
    discard WinHttpCloseHandle(hConnect)
    if ownsSession: discard WinHttpCloseHandle(hSession)
    c.setState(lsError, "WebSocket upgrade option failed")
    return (false, "WINHTTP_OPTION_UPGRADE_TO_WEB_SOCKET failed: " & $GetLastError())

  if not useApiKey:
    var hdrStr = "Authorization: Bearer " & bearerToken & "\r\n"
    if c.cfg.project.len > 0:
      hdrStr.add("x-goog-user-project: " & c.cfg.project & "\r\n")
    let hdrW = toWide(hdrStr)
    discard WinHttpAddRequestHeaders(hReq, addr hdrW[0], DWORD(hdrW.len - 1), WINHTTP_ADDREQ_FLAG_ADD or WINHTTP_ADDREQ_FLAG_REPLACE)

  if WinHttpSendRequest(hReq, nil, 0, nil, 0, 0, 0) == 0:
    let err = GetLastError()
    discard WinHttpCloseHandle(hReq)
    discard WinHttpCloseHandle(hConnect)
    if ownsSession: discard WinHttpCloseHandle(hSession)
    c.setState(lsError, "TLS/HTTP send failed (" & $err & ")")
    return (false, "WinHttpSendRequest failed: " & $err)

  if WinHttpReceiveResponse(hReq, nil) == 0:
    let err = GetLastError()
    discard WinHttpCloseHandle(hReq)
    discard WinHttpCloseHandle(hConnect)
    if ownsSession: discard WinHttpCloseHandle(hSession)
    c.setState(lsError, "No server response (" & $err & ")")
    return (false, "WinHttpReceiveResponse failed: " & $err)

  var statusCode: DWORD = 0
  var statusSize: DWORD = DWORD(sizeof(DWORD))
  discard WinHttpQueryHeaders(hReq, WINHTTP_QUERY_STATUS_CODE or WINHTTP_QUERY_FLAG_NUMBER,
    nil, addr statusCode, addr statusSize, nil)

  if statusCode != 101'u32:
    discard WinHttpCloseHandle(hReq)
    discard WinHttpCloseHandle(hConnect)
    if ownsSession: discard WinHttpCloseHandle(hSession)
    c.setState(lsError, "HTTP " & $statusCode & " from Vertex AI")
    return (false, "Vertex AI rejected WebSocket upgrade with HTTP " & $statusCode &
      " (check project='" & c.cfg.project & "', location='" & c.cfg.location &
      "', Vertex AI API enabled, and gcloud auth)")

  let hWs = WinHttpWebSocketCompleteUpgrade(hReq, 0)
  discard WinHttpCloseHandle(hReq)
  if hWs == nil:
    let err = GetLastError()
    discard WinHttpCloseHandle(hConnect)
    if ownsSession: discard WinHttpCloseHandle(hSession)
    c.setState(lsError, "WebSocket upgrade failed")
    return (false, "WinHttpWebSocketCompleteUpgrade failed: " & $err)

  c.hSession = if ownsSession: hSession else: nil
  c.hConnect = hConnect
  c.hWebSocket = hWs

  let outRes = c.audioOut.start()
  if not outRes.ok:
    c.emitLog(lkError, "Speaker warning: " & outRes.err)
  let inRes = c.audioIn.start()
  if not inRes.ok:
    c.emitLog(lkError, "Mic warning: " & inRes.err)

  c.running.store(true)
  c.setupReady.store(false)
  c.autoState.emergencyStopped.store(false)

  # Send BidiGenerateContent setup handshake
  if not c.sendJson(buildSetupPayload(c.cfg)):
    c.disconnect()
    c.setState(lsError, "Failed to send setup")
    return (false, "Failed to send BidiGenerateContent setup payload")

  createThread(c.recvThread, recvThreadProc, c)
  createThread(c.micThread, micThreadProc, c)
  createThread(c.visionThread, visionThreadProc, c)
  c.threadsStarted = true
  return (true, "")
