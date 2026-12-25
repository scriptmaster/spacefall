## Per-Windows-user configuration loader/saver (%APPDATA%\Spacefall\spacefall.ini).
import std/[os, strutils, parseopt]

const
  AppVersion* = "0.3.0"
  UnsetPos* = -99999'i32

type
  CurrencyDef* = object
    code*: string
    symbol*: string
    name*: string
    perUsd*: float64
    decimals*: int

  SpacefallConfig* = object
    backend*: string            ## "vertex" (gcloud OAuth), "apikey" (AI Studio), or "local" (llama.cpp VLM)
    localUrl*: string           ## Local OpenAI-compatible VLM URL (default http://127.0.0.1:8080)
    localModel*: string         ## Local VLM model ID / HF GGUF repo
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
    watchMonitorName*: string   ## Exact monitor hardware/GDI identifier (e.g. LEN67DD, AUOED8F)
    micName*: string            ## Exact WinMM microphone name ("" = System Default)
    micMuted*: bool
    controlEnabled*: bool
    visionEnabled*: bool
    earlyActionEnabled*: bool   ## Act on first 2-3 words & incrementally every 1s
    debugMode*: bool            ## Show capture ROI rectangle & tool progress cues
    fps*: float64               ## 0.2, 1.0, 4.0, 30.0, 60.0
    idleCommentarySec*: int     ## Seconds of idle before narrating the watched screen (0 = off)
    jpegQuality*: int
    maxWidth*: int
    alwaysOnTop*: bool
    drawerOpen*: bool
    hudX*: int32                ## Last HUD window X position (UnsetPos = default top-center on Monitor 2)
    hudY*: int32                ## Last HUD window Y position
    settingsX*: int32           ## Last Settings dialog X position (UnsetPos = centered)
    settingsY*: int32           ## Last Settings dialog Y position
    windowAlpha*: uint8
    inputUsdPer1M*: float64
    outputUsdPer1M*: float64
    usdToInr*: float64
    showUsageBesideMic*: bool
    activeCurrencies*: seq[string]  ## 0, 1, or 2 currency codes max
    recentCurrencies*: seq[string]  ## Recently used currencies shown above "Other currencies"

const
  AllCurrencies*: array[36, CurrencyDef] = [
    CurrencyDef(code: "INR", symbol: "₹", name: "Indian Rupee", perUsd: 86.0, decimals: 2),
    CurrencyDef(code: "USD", symbol: "$", name: "US Dollar", perUsd: 1.0, decimals: 3),
    CurrencyDef(code: "EUR", symbol: "€", name: "Euro", perUsd: 0.92, decimals: 3),
    CurrencyDef(code: "GBP", symbol: "£", name: "British Pound", perUsd: 0.79, decimals: 3),
    CurrencyDef(code: "JPY", symbol: "¥", name: "Japanese Yen", perUsd: 155.0, decimals: 1),
    CurrencyDef(code: "AUD", symbol: "A$", name: "Australian Dollar", perUsd: 1.56, decimals: 2),
    CurrencyDef(code: "CAD", symbol: "C$", name: "Canadian Dollar", perUsd: 1.42, decimals: 2),
    CurrencyDef(code: "CHF", symbol: "CHF ", name: "Swiss Franc", perUsd: 0.89, decimals: 2),
    CurrencyDef(code: "CNY", symbol: "¥", name: "Chinese Yuan", perUsd: 7.28, decimals: 2),
    CurrencyDef(code: "HKD", symbol: "HK$", name: "Hong Kong Dollar", perUsd: 7.78, decimals: 2),
    CurrencyDef(code: "SGD", symbol: "S$", name: "Singapore Dollar", perUsd: 1.35, decimals: 2),
    CurrencyDef(code: "AED", symbol: "AED ", name: "UAE Dirham", perUsd: 3.67, decimals: 2),
    CurrencyDef(code: "SAR", symbol: "SAR ", name: "Saudi Riyal", perUsd: 3.75, decimals: 2),
    CurrencyDef(code: "KRW", symbol: "₩", name: "South Korean Won", perUsd: 1430.0, decimals: 0),
    CurrencyDef(code: "BRL", symbol: "R$", name: "Brazilian Real", perUsd: 6.05, decimals: 2),
    CurrencyDef(code: "MXN", symbol: "MX$", name: "Mexican Peso", perUsd: 20.2, decimals: 2),
    CurrencyDef(code: "NZD", symbol: "NZ$", name: "New Zealand Dollar", perUsd: 1.74, decimals: 2),
    CurrencyDef(code: "SEK", symbol: "kr", name: "Swedish Krona", perUsd: 10.9, decimals: 2),
    CurrencyDef(code: "NOK", symbol: "kr", name: "Norwegian Krone", perUsd: 11.2, decimals: 2),
    CurrencyDef(code: "DKK", symbol: "kr", name: "Danish Krone", perUsd: 7.05, decimals: 2),
    CurrencyDef(code: "PLN", symbol: "zł", name: "Polish Zloty", perUsd: 4.08, decimals: 2),
    CurrencyDef(code: "CZK", symbol: "Kč", name: "Czech Koruna", perUsd: 24.0, decimals: 2),
    CurrencyDef(code: "HUF", symbol: "Ft", name: "Hungarian Forint", perUsd: 392.0, decimals: 1),
    CurrencyDef(code: "TRY", symbol: "₺", name: "Turkish Lira", perUsd: 35.2, decimals: 2),
    CurrencyDef(code: "ZAR", symbol: "R", name: "South African Rand", perUsd: 18.4, decimals: 2),
    CurrencyDef(code: "THB", symbol: "฿", name: "Thai Baht", perUsd: 34.4, decimals: 2),
    CurrencyDef(code: "MYR", symbol: "RM", name: "Malaysian Ringgit", perUsd: 4.46, decimals: 2),
    CurrencyDef(code: "IDR", symbol: "Rp", name: "Indonesian Rupiah", perUsd: 16200.0, decimals: 0),
    CurrencyDef(code: "PHP", symbol: "₱", name: "Philippine Peso", perUsd: 58.5, decimals: 2),
    CurrencyDef(code: "VND", symbol: "₫", name: "Vietnamese Dong", perUsd: 25400.0, decimals: 0),
    CurrencyDef(code: "TWD", symbol: "NT$", name: "New Taiwan Dollar", perUsd: 32.6, decimals: 2),
    CurrencyDef(code: "ILS", symbol: "₪", name: "Israeli Shekel", perUsd: 3.65, decimals: 2),
    CurrencyDef(code: "PKR", symbol: "Rs", name: "Pakistani Rupee", perUsd: 278.0, decimals: 1),
    CurrencyDef(code: "BDT", symbol: "৳", name: "Bangladeshi Taka", perUsd: 120.0, decimals: 1),
    CurrencyDef(code: "LKR", symbol: "Rs", name: "Sri Lankan Rupee", perUsd: 295.0, decimals: 1),
    CurrencyDef(code: "NPR", symbol: "Rs", name: "Nepalese Rupee", perUsd: 137.0, decimals: 1)
  ]

proc findCurrency*(code: string): CurrencyDef =
  let up = code.toUpperAscii()
  for c in AllCurrencies:
    if c.code == up:
      return c
  return AllCurrencies[1] # USD fallback

proc formatCurrencyAmount*(cfg: SpacefallConfig, code: string, usdAmount: float64): string =
  let c = findCurrency(code)
  let rate = if c.code == "INR": cfg.usdToInr else: c.perUsd
  let val = usdAmount * rate
  let decs = if c.decimals >= 3 and val >= 0.10: 2 else: c.decimals
  return c.symbol & formatFloat(val, ffDecimal, decs)

proc parseCurrencyList(raw: string): seq[string] =
  result = @[]
  for part in raw.split(','):
    let code = part.strip().toUpperAscii()
    if code.len == 3 and code notin result:
      for c in AllCurrencies:
        if c.code == code:
          result.add(code)
          break

proc defaultConfig*(): SpacefallConfig =
  SpacefallConfig(
    backend: "local",
    localUrl: "http://127.0.0.1:8080",
    localModel: "ggml-org/Qwen2.5-VL-3B-Instruct-GGUF:Q4_K_M",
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
    watchMonitorName: "",
    micName: "",
    micMuted: false,
    controlEnabled: true,
    visionEnabled: true,
    earlyActionEnabled: true,
    debugMode: false,
    fps: 1.0,
    idleCommentarySec: 12,
    jpegQuality: 65,
    maxWidth: 1280,
    alwaysOnTop: true,
    drawerOpen: false,
    hudX: UnsetPos,
    hudY: UnsetPos,
    settingsX: UnsetPos,
    settingsY: UnsetPos,
    windowAlpha: 245'u8,
    inputUsdPer1M: 0.50,
    outputUsdPer1M: 2.00,
    usdToInr: 86.0,
    showUsageBesideMic: false,
    activeCurrencies: @["INR", "USD"],
    recentCurrencies: @["INR", "USD", "EUR", "GBP", "JPY"]
  )

proc userConfigPath*(): string =
  ## Per-Windows-user INI path: %APPDATA%\Spacefall\spacefall.ini
  ## Automatically varies per signed-in Windows user account.
  let overridePath = getEnv("SPACEFALL_INI", "").strip()
  if overridePath.len > 0:
    return overridePath
  let appData = getEnv("APPDATA", "").strip()
  if appData.len > 0:
    return appData / "Spacefall" / "spacefall.ini"
  let userProf = getEnv("USERPROFILE", "").strip()
  if userProf.len > 0:
    return userProf / "AppData" / "Roaming" / "Spacefall" / "spacefall.ini"
  return getAppDir() / "spacefall.ini"

proc configPath*(): string =
  ## Returns the active per-user INI path for saving.
  userConfigPath()

proc configReadPath*(): string =
  ## Reads from current Windows user's %APPDATA%\Spacefall\spacefall.ini first;
  ## if not created yet, seeds from an existing local spacefall.ini if present.
  let userIni = userConfigPath()
  if fileExists(userIni):
    return userIni
  let besideExe = getAppDir() / "spacefall.ini"
  if fileExists(besideExe):
    return besideExe
  let inCwd = getCurrentDir() / "spacefall.ini"
  if fileExists(inCwd):
    return inCwd
  return userIni

proc formatFps*(fps: float64): string =
  if fps < 0.99:
    formatFloat(fps, ffDecimal, 1)
  else:
    $int(fps + 0.5)

proc saveConfig*(cfg: SpacefallConfig, path = "") =
  let target = if path.len > 0: path else: userConfigPath()
  let content = """# Spacefall per-user configuration (v$25)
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
watch_monitor_name=$12
mic_name=$13
mic_muted=$14
control_enabled=$15
vision_enabled=$16
early_action_enabled=$17
fps=$18
idle_commentary_sec=$19
jpeg_quality=$20
max_width=$21
always_on_top=$22
drawer_open=$23
hud_x=$24
hud_y=$26
settings_x=$27
settings_y=$28
input_usd_per_1m=$29
output_usd_per_1m=$30
usd_to_inr=$31
show_usage_beside_mic=$32
active_currencies=$33
recent_currencies=$34
debug_mode=$35
local_url=$36
local_model=$37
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
    cfg.watchMonitorName,
    cfg.micName,
    $cfg.micMuted,
    $cfg.controlEnabled,
    $cfg.visionEnabled,
    $cfg.earlyActionEnabled,
    formatFps(cfg.fps),
    $cfg.idleCommentarySec,
    $cfg.jpegQuality,
    $cfg.maxWidth,
    $cfg.alwaysOnTop,
    $cfg.drawerOpen,
    $cfg.hudX,
    AppVersion,
    $cfg.hudY,
    $cfg.settingsX,
    $cfg.settingsY,
    formatFloat(cfg.inputUsdPer1M, ffDecimal, 2),
    formatFloat(cfg.outputUsdPer1M, ffDecimal, 2),
    formatFloat(cfg.usdToInr, ffDecimal, 1),
    $cfg.showUsageBesideMic,
    cfg.activeCurrencies.join(","),
    cfg.recentCurrencies.join(","),
    $cfg.debugMode,
    cfg.localUrl,
    cfg.localModel
  ]
  try:
    let parent = parentDir(target)
    if parent.len > 0:
      createDir(parent)
    writeFile(target, content)
  except CatchableError:
    # Fallback beside exe if AppData is unavailable in restricted environments
    try:
      writeFile(getAppDir() / "spacefall.ini", content)
    except CatchableError:
      discard

proc loadConfig*(): SpacefallConfig =
  result = defaultConfig()
  let path = configReadPath()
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
        of "local_url":
          if v.len > 0: result.localUrl = v
        of "local_model":
          if v.len > 0: result.localModel = v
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
        of "watch_monitor_name": result.watchMonitorName = v
        of "mic_name": result.micName = v
        of "mic_muted": result.micMuted = v.toLowerAscii() in ["true", "1", "yes"]
        of "control_enabled": result.controlEnabled = v.toLowerAscii() in ["true", "1", "yes"]
        of "vision_enabled": result.visionEnabled = v.toLowerAscii() in ["true", "1", "yes"]
        of "early_action_enabled": result.earlyActionEnabled = v.toLowerAscii() in ["true", "1", "yes"]
        of "debug_mode": result.debugMode = v.toLowerAscii() in ["true", "1", "yes"]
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
        of "drawer_open": result.drawerOpen = v.toLowerAscii() in ["true", "1", "yes"]
        of "hud_x":
          try: result.hudX = int32(parseInt(v))
          except ValueError: discard
        of "hud_y":
          try: result.hudY = int32(parseInt(v))
          except ValueError: discard
        of "settings_x":
          try: result.settingsX = int32(parseInt(v))
          except ValueError: discard
        of "settings_y":
          try: result.settingsY = int32(parseInt(v))
          except ValueError: discard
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
        of "active_currencies":
          let parsed = parseCurrencyList(v)
          result.activeCurrencies = if parsed.len > 2: parsed[0 .. 1] else: parsed
        of "recent_currencies":
          let parsed = parseCurrencyList(v)
          if parsed.len > 0:
            result.recentCurrencies = parsed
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

  # Default to Local VLM ($0) if Gemini Live / Vertex AI is not configured yet (first start or no config)
  if result.backend == "vertex" and result.project.len == 0 and result.billingAccountId.len == 0:
    result.backend = "local"
  elif result.backend == "apikey" and result.apiKey.len == 0:
    result.backend = "local"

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
  ## True when no backend is configured yet (Local VLM works out-of-the-box at $0).
  if cfg.backend == "local":
    return false
  elif cfg.backend == "apikey":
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
