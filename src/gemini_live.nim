## Pure Nim Vertex AI Gemini Live API WebSocket client using native winhttp.dll.
import std/[json, base64, locks, atomics, strutils, times]
import winapi, config, gcloud_auth, audio, screen_capture, automation, annotations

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
    turnInFlight*: Atomic[bool]
    silentActionTurn*: Atomic[bool]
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
    utteranceDispatched: bool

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
  let usd = (float64(inTok) / 1_000_000.0) * c.cfg.inputUsdPer1M +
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
  result.state.store(int32(lsDisconnected))
  result.running.store(false)
  result.setupReady.store(false)
  result.visionOn.store(cfg.visionEnabled)
  result.frameIntervalMs.store(fpsToIntervalMs(cfg.fps))
  result.idleNarrationOn.store(cfg.idleCommentarySec > 0)
  result.earlyActionOn.store(cfg.earlyActionEnabled)
  result.turnInFlight.store(false)
  result.silentActionTurn.store(false)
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
    "NEVER speak internal thinking, planning, meta-commentary, or decision narration aloud — never say phrases like 'no action needed', 'no complex actions needed', 'waiting for the user to finish', 'evaluating the request', or 'I will stay silent'. Keep all internal reasoning completely unspoken. " &
    "You receive live screenshots of the watched monitor. All screen coordinates (x, y) use a normalized 0 to 1000 scale where (0, 0) is top-left and (1000, 1000) is bottom-right of the watched monitor. " &
    "SILENT EARLY INCREMENTAL ACTION: While the user is STILL talking, NEVER speak — stay completely silent — and ONLY execute safe desktop tool calls or draw visual screen annotations immediately when the user's intent is actionable from their first 2 to 3 words. " &
    "Incremental ~1-second updates carry the FULL cumulative transcript from word 1 so you always retain complete context; if later words refine or reverse direction ('actually...', 'wait, instead...', 'no, open...'), silently pivot tool calls to match the updated instruction. Wait until the user finishes talking before speaking any reply. " &
    "DESKTOP ANNOTATIONS (SKYDIVE STYLE): Draw glowing visual annotations directly on the user's desktop using annotate_box, annotate_arrow, annotate_text, annotate_circle, and clear_annotations to highlight buttons, point out code/UI elements, or write floating notes on screen. " &
    "SCREEN READING & IDLE COMMENTARY: When reading the screen or when the session is idle (no recent user input and no pending tool action), speak aloud in 1 to 2 clear, natural sentences describing what you currently see on the watched screen without calling any tools. " &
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

proc sendScreenFrame*(c: GeminiLiveClient) =
  if not c.running.load() or not c.setupReady.load():
    return
  let jpg = captureRectToJpeg(c.autoState.targetMonitor, c.cfg.maxWidth, c.cfg.jpegQuality)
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

proc queuePrompt*(c: GeminiLiveClient, text: string) =
  withLock(c.statusTextLock):
    c.pendingPrompt = text.strip()

proc sendTextPrompt*(c: GeminiLiveClient, text: string): bool =
  let clean = text.strip()
  if clean.len == 0:
    return false
  if not c.running.load() or not c.setupReady.load():
    c.emitLog(lkError, "Not connected yet — click Connect first.")
    return false
  c.touchActivity()
  c.silentActionTurn.store(false)
  c.turnInFlight.store(true)
  c.emitLog(lkUser, clean)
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

proc hasCourseCorrection(chunk: string): bool =
  let low = " " & chunk.toLowerAscii() & " "
  for kw in [" actually ", " instead ", " wait ", " no ", " cancel ", " stop ", " never mind", " nevermind", " scratch that", " change "]:
    if low.contains(kw):
      return true
  return false

proc hasActionIntent(text: string): bool =
  ## Only trigger silent mid-speech early action turns when the user's partial words
  ## signal an actual desktop/annotation action (not purely conversational speech).
  let low = " " & text.toLowerAscii() & " "
  for kw in [
    " open ", " launch ", " start ", " run ", " click ", " double click ", " right click ",
    " tap ", " press ", " hit ", " type ", " write ", " enter ", " search ", " scroll ",
    " move ", " drag ", " close ", " switch ", " go to ", " navigate ", " copy ", " paste ",
    " select ", " minimize ", " maximize ", " highlight ", " circle ", " arrow ", " point ",
    " annotate ", " draw ", " box ", " clear ", " mark ", " show me where "
  ]:
    if low.contains(kw):
      return true
  return false

proc dispatchIncrementalUtterance(c: GeminiLiveClient, fullText: string, wordCount: int, isFirst, isPivot: bool) =
  if not c.running.load() or not c.setupReady.load() or fullText.len == 0:
    return
  if c.visionOn.load():
    c.sendScreenFrame()
  c.audioOut.flush()
  c.touchActivity()
  c.silentActionTurn.store(true) # Strictly suppress ALL spoken audio/thought output for this early-action turn!
  c.turnInFlight.store(true)
  let tag =
    if isPivot:
      "[Silent early tool PIVOT @ " & $wordCount & " words]"
    elif isFirst:
      "[Silent early tool CHECK @ " & $wordCount & " words]"
    else:
      "[Silent early tool +1s update @ " & $wordCount & " words]"
  let prompt = tag & " Cumulative user speech from word 1: \"" & fullText & "\" — " &
    "User is still speaking. Tool calls ONLY. Produce ZERO spoken commentary and NEVER narrate thoughts or say no action is needed."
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
  c.audioOut.flush() # Never talk over the user while they are speaking
  var shouldDispatch = false
  var isFirst = false
  var isPivot = false
  var fullSnap = ""
  var wc = 0

  withLock(c.utterLock):
    # Start fresh utterance if previous utterance finished >2.2s ago
    if c.curUtterance.len > 0 and (now - c.lastWordMs) > 2200 and not c.turnInFlight.load():
      c.curUtterance = ""
      c.lastDispatchedWords = 0
      c.utteranceDispatched = false
    if c.curUtterance.len == 0:
      c.curUtterance = clean
    else:
      c.curUtterance.add(" " & clean)
    c.lastWordMs = now
    wc = countWords(c.curUtterance)
    fullSnap = c.curUtterance

    if c.earlyActionOn.load() and wc >= 2:
      if not c.utteranceDispatched and hasActionIntent(fullSnap):
        # First 2-3 actionable words detected: act immediately & silently!
        c.utteranceDispatched = true
        c.lastEarlyDispatchMs = now
        c.lastDispatchedWords = wc
        shouldDispatch = true
        isFirst = true
      elif c.utteranceDispatched and hasCourseCorrection(clean) and wc > c.lastDispatchedWords:
        # User changed direction mid-sentence: pivot immediately with full start-to-now context!
        c.lastEarlyDispatchMs = now
        c.lastDispatchedWords = wc
        shouldDispatch = true
        isPivot = true
      elif c.utteranceDispatched and wc > c.lastDispatchedWords and (now - c.lastEarlyDispatchMs) >= 1000:
        # Gradual 1-second incremental update with full words from start
        c.lastEarlyDispatchMs = now
        c.lastDispatchedWords = wc
        shouldDispatch = true

  if shouldDispatch:
    c.dispatchIncrementalUtterance(fullSnap, wc, isFirst, isPivot)

proc maybeDispatchScheduledIncremental(c: GeminiLiveClient) =
  ## Fires gradual ~1-second incremental context updates while the user is still speaking.
  if not c.earlyActionOn.load() or not c.running.load() or not c.setupReady.load():
    return
  let now = nowMs()
  var shouldDispatch = false
  var fullSnap = ""
  var wc = 0
  withLock(c.utterLock):
    if c.curUtterance.len > 0 and c.utteranceDispatched:
      wc = countWords(c.curUtterance)
      if wc > c.lastDispatchedWords and (now - c.lastEarlyDispatchMs) >= 1000:
        c.lastEarlyDispatchMs = now
        c.lastDispatchedWords = wc
        fullSnap = c.curUtterance
        shouldDispatch = true
      elif (now - c.lastWordMs) > 3500 and not c.turnInFlight.load():
        # Clear completed stale utterance buffer after 3.5s silence
        c.curUtterance = ""
        c.lastDispatchedWords = 0
        c.utteranceDispatched = false
  if shouldDispatch:
    c.dispatchIncrementalUtterance(fullSnap, wc, isFirst = false, isPivot = false)

proc sendIdleCommentaryNudge*(c: GeminiLiveClient) =
  ## Nudges Gemini Live to speak about what it sees on the watched screen while idle.
  if not c.running.load() or not c.setupReady.load() or not c.visionOn.load():
    return
  c.sendScreenFrame()
  c.touchActivity()
  c.silentActionTurn.store(false)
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
    let suppressSpeech = c.silentActionTurn.load() or c.isUserTalking()
    if sc.hasKey("interrupted") and sc["interrupted"].getBool(false):
      c.audioOut.flush()
      c.turnInFlight.store(false)
      c.silentActionTurn.store(false)
      c.commitCurrentTurnUsage()
    if sc.hasKey("turnComplete") and sc["turnComplete"].getBool(false):
      c.turnInFlight.store(false)
      c.silentActionTurn.store(false)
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
            if not suppressSpeech:
              try:
                let pcm = decode(b64)
                c.audioOut.writePcm(pcm)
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
    c.setState(lsActing, "Executing desktop action...")
    var responses = newJArray()
    var wantFrame = false
    for fc in node["toolCall"]["functionCalls"]:
      let callId = fc{"id"}.getStr("")
      let fnName = fc{"name"}.getStr("")
      let fnArgs = if fc.hasKey("args") and fc["args"].kind == JObject: fc["args"] else: newJObject()
      var summary = ""
      var respObj: JsonNode
      var needFrame = false

      case fnName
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
      else:
        if fnName == "click" and c.annotMgr != nil:
          c.annotMgr.addCircle(fnArgs{"x"}.getFloat(500.0), fnArgs{"y"}.getFloat(500.0), 22.0, "", "teal", 1200)
        (summary, respObj, needFrame) = executeToolCall(c.autoState, fnName, fnArgs)

      c.emitLog(lkTool, summary)
      if needFrame:
        wantFrame = true
      var fr = %*{
        "name": fnName,
        "response": respObj
      }
      if callId.len > 0:
        fr["id"] = %callId
      responses.add(fr)

    discard c.sendJson(%*{
      "toolResponse": {
        "functionResponses": responses
      }
    })
    if wantFrame and c.visionOn.load():
      c.sendScreenFrame()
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
      # User is talking: immediately silence any ongoing Gemini speech without interrupting tool execution
      if c.audioOut.isPlaying():
        c.audioOut.flush()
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

  c.setState(lsDisconnected, "Disconnected")

proc connect*(c: GeminiLiveClient): tuple[ok: bool, err: string] =
  if c.running.load():
    return (true, "")

  let useApiKey = c.cfg.backend == "apikey"
  var bearerToken = ""
  if useApiKey:
    if c.cfg.apiKey.strip().len == 0:
      c.setState(lsError, "Missing Gemini API key")
      return (false, "No Gemini API key configured. Open Settings tab.")
  else:
    if c.cfg.project.len == 0:
      withLock(c.authLock):
        if c.auth.project.len > 0:
          c.cfg.project = c.auth.project
      if c.cfg.project.len == 0:
        return (false, "No GCP project configured. Open Settings tab.")
    c.setState(lsConnecting, "Loading auth token...")
    var tokRes: tuple[ok: bool, token: string, err: string]
    withLock(c.authLock):
      tokRes = c.auth.getAccessToken()
    if not tokRes.ok:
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
