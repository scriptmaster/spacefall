## Configuration loader/saver for Spacefall (Vertex AI & Gemini Live API).
import std/[os, strutils, parseopt]

type
  CurrencyDef* = object
    code*: string
    symbol*: string
    name*: string
    perUsd*: float64
    decimals*: int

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
    showUsageBesideMic: false,
    activeCurrencies: @["INR", "USD"],
    recentCurrencies: @["INR", "USD", "EUR", "GBP", "JPY"]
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
active_currencies=$23
recent_currencies=$24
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
    $cfg.showUsageBesideMic,
    cfg.activeCurrencies.join(","),
    cfg.recentCurrencies.join(",")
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
