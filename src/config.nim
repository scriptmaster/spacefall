## Configuration loader/saver for Spacefall (Vertex AI & Gemini Live API).
import std/[os, strutils, parseopt]

type
  SpacefallConfig* = object
    backend*: string            ## "vertex" (gcloud OAuth) or "apikey" (AI Studio key)
    project*: string
    location*: string
    apiVersion*: string
    model*: string
    voice*: string
    organizationId*: string
    billingAccountId*: string
    billingAccountName*: string
    apiKey*: string
    watchMonitor*: string       ## "primary" or "secondary"
    controlEnabled*: bool
    visionEnabled*: bool
    fps*: float64               ## 0.2, 1.0, 4.0, 30.0, 60.0
    idleCommentarySec*: int     ## Seconds of idle before narrating the watched screen (0 = off)
    jpegQuality*: int
    maxWidth*: int
    alwaysOnTop*: bool
    windowAlpha*: uint8
    inputUsdPer1M*: float64
    outputUsdPer1M*: float64
    usdToInr*: float64
    showUsageBesideMic*: bool

proc defaultConfig*(): SpacefallConfig =
  SpacefallConfig(
    backend: "vertex",
    project: "",
    location: "us-central1",
    apiVersion: "v1beta1",
    model: "gemini-live-2.5-flash-native-audio",
    voice: "Aoede",
    organizationId: "",
    billingAccountId: "",
    billingAccountName: "",
    apiKey: "",
    watchMonitor: "primary",
    controlEnabled: true,
    visionEnabled: true,
    fps: 1.0,
    idleCommentarySec: 12,
    jpegQuality: 65,
    maxWidth: 1280,
    alwaysOnTop: true,
    windowAlpha: 245'u8,
    inputUsdPer1M: 0.50,
    outputUsdPer1M: 2.00,
    usdToInr: 86.0,
    showUsageBesideMic: false
  )

proc configPath*(): string =
  let exeDir = getAppDir()
  let besideExe = exeDir / "spacefall.ini"
  if fileExists(besideExe):
    return besideExe
  let inCwd = getCurrentDir() / "spacefall.ini"
  if fileExists(inCwd):
    return inCwd
  return besideExe

proc formatFps*(fps: float64): string =
  if fps < 0.99:
    formatFloat(fps, ffDecimal, 1)
  else:
    $int(fps + 0.5)

proc saveConfig*(cfg: SpacefallConfig, path = "") =
  let target = if path.len > 0: path else: configPath()
  let content = """# Spacefall configuration (Vertex AI / Gemini Live API)
backend=$1
project=$2
location=$3
api_version=$4
model=$5
voice=$6
organization_id=$7
billing_account_id=$8
billing_account_name=$9
api_key=$10
watch_monitor=$11
control_enabled=$12
vision_enabled=$13
fps=$14
idle_commentary_sec=$15
jpeg_quality=$16
max_width=$17
always_on_top=$18
input_usd_per_1m=$19
output_usd_per_1m=$20
usd_to_inr=$21
show_usage_beside_mic=$22
""" % [
    cfg.backend,
    cfg.project,
    cfg.location,
    cfg.apiVersion,
    cfg.model,
    cfg.voice,
    cfg.organizationId,
    cfg.billingAccountId,
    cfg.billingAccountName,
    cfg.apiKey,
    cfg.watchMonitor,
    $cfg.controlEnabled,
    $cfg.visionEnabled,
    formatFps(cfg.fps),
    $cfg.idleCommentarySec,
    $cfg.jpegQuality,
    $cfg.maxWidth,
    $cfg.alwaysOnTop,
    formatFloat(cfg.inputUsdPer1M, ffDecimal, 2),
    formatFloat(cfg.outputUsdPer1M, ffDecimal, 2),
    formatFloat(cfg.usdToInr, ffDecimal, 1),
    $cfg.showUsageBesideMic
  ]
  try:
    writeFile(target, content)
  except IOError:
    discard

proc loadConfig*(): SpacefallConfig =
  result = defaultConfig()
  let path = configPath()
  if fileExists(path):
    try:
      for rawLine in lines(path):
        let line = rawLine.strip()
        if line.len == 0 or line.startsWith("#") or line.startsWith(";"):
          continue
        let eqIdx = line.find('=')
        if eqIdx <= 0:
          continue
        let k = line[0 ..< eqIdx].strip().toLowerAscii()
        let v = line[eqIdx + 1 .. ^1].strip()
        case k
        of "backend": result.backend = v.toLowerAscii()
        of "project": result.project = v
        of "location": result.location = v
        of "api_version": result.apiVersion = v
        of "model": result.model = v
        of "voice": result.voice = v
        of "organization_id": result.organizationId = v
        of "billing_account_id": result.billingAccountId = v
        of "billing_account_name": result.billingAccountName = v
        of "api_key": result.apiKey = v
        of "watch_monitor": result.watchMonitor = v.toLowerAscii()
        of "control_enabled": result.controlEnabled = v.toLowerAscii() in ["true", "1", "yes"]
        of "vision_enabled": result.visionEnabled = v.toLowerAscii() in ["true", "1", "yes"]
        of "fps":
          try: result.fps = clamp(parseFloat(v), 0.1, 60.0)
          except ValueError: discard
        of "idle_commentary_sec":
          try: result.idleCommentarySec = clamp(parseInt(v), 0, 300)
          except ValueError: discard
        of "jpeg_quality":
          try: result.jpegQuality = clamp(parseInt(v), 25, 95)
          except ValueError: discard
        of "max_width":
          try: result.maxWidth = clamp(parseInt(v), 640, 1920)
          except ValueError: discard
        of "always_on_top": result.alwaysOnTop = v.toLowerAscii() in ["true", "1", "yes"]
        of "input_usd_per_1m":
          try: result.inputUsdPer1M = parseFloat(v)
          except ValueError: discard
        of "output_usd_per_1m":
          try: result.outputUsdPer1M = parseFloat(v)
          except ValueError: discard
        of "usd_to_inr":
          try: result.usdToInr = parseFloat(v)
          except ValueError: discard
        of "show_usage_beside_mic":
          result.showUsageBesideMic = v.toLowerAscii() in ["true", "1", "yes"]
        else: discard
    except IOError:
      discard

  # Environment overrides
  let envProj = getEnv("GOOGLE_CLOUD_PROJECT", getEnv("GCP_PROJECT", ""))
  if envProj.len > 0: result.project = envProj
  let envLoc = getEnv("VERTEX_LOCATION", "")
  if envLoc.len > 0: result.location = envLoc
  let envModel = getEnv("GEMINI_LIVE_MODEL", "")
  if envModel.len > 0: result.model = envModel
  let envKey = getEnv("GEMINI_API_KEY", "")
  if envKey.len > 0 and result.apiKey.len == 0: result.apiKey = envKey

  # CLI flag overrides
  for kind, key, val in getopt():
    if kind in {cmdLongOption, cmdShortOption}:
      case key.toLowerAscii()
      of "backend", "b": result.backend = val.toLowerAscii()
      of "project", "p": result.project = val
      of "location", "l": result.location = val
      of "model", "m": result.model = val
      of "voice", "v": result.voice = val
      of "api-version": result.apiVersion = val
      of "api-key": result.apiKey = val
      of "watch": result.watchMonitor = val.toLowerAscii()
      of "fps":
        try: result.fps = clamp(parseFloat(val), 0.1, 60.0)
        except ValueError: discard
      else: discard

proc needsOnboarding*(cfg: SpacefallConfig): bool =
  ## True when no billing account (for Vertex AI) and no API key has been configured yet.
  if cfg.backend == "apikey":
    return cfg.apiKey.strip().len == 0
  else:
    return cfg.billingAccountId.strip().len == 0 and cfg.apiKey.strip().len == 0

proc wsHost*(cfg: SpacefallConfig): string =
  if cfg.backend == "apikey" or cfg.backend == "gemini":
    "generativelanguage.googleapis.com"
  elif cfg.location.toLowerAscii() == "global":
    "aiplatform.googleapis.com"
  else:
    cfg.location & "-aiplatform.googleapis.com"

proc wsPath*(cfg: SpacefallConfig): string =
  if cfg.backend == "apikey":
    "/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=" & cfg.apiKey
  elif cfg.backend == "gemini":
    "/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
  else:
    "/ws/google.cloud.aiplatform." & cfg.apiVersion & ".LlmBidiService/BidiGenerateContent"

proc modelResource*(cfg: SpacefallConfig): string =
  if cfg.backend == "apikey" or cfg.backend == "gemini":
    if cfg.model.startsWith("models/"): cfg.model else: "models/" & cfg.model
  else:
    "projects/" & cfg.project & "/locations/" & cfg.location &
      "/publishers/google/models/" & cfg.model
