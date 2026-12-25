## 100% Pure-Nim Native WinHTTP Client for Local VLM Servers (llama.cpp / llama-server / Ollama / LM Studio).
## Connects to any OpenAI-compatible /v1/chat/completions endpoint with base64 JPEG vision + tool calling
## at $0.00 cloud billing cost!

import std/[strutils, json, base64]
import winapi

proc WinHttpQueryDataAvailable(hRequest: HINTERNET, lpdwNumberOfBytesAvailable: ptr DWORD): BOOL {.dynlib: "winhttp.dll", importc.}
proc WinHttpReadData(hRequest: HINTERNET, lpBuffer: pointer, dwNumberOfBytesToRead: DWORD, lpdwNumberOfBytesRead: ptr DWORD): BOOL {.dynlib: "winhttp.dll", importc.}

type
  ParsedUrl* = object
    useTls*: bool
    host*: string
    port*: uint16
    basePath*: string

  LocalToolCall* = object
    id*: string
    name*: string
    args*: JsonNode

  LocalVlmResult* = object
    ok*: bool
    err*: string
    text*: string
    toolCalls*: seq[LocalToolCall]
    promptTokens*: int64
    completionTokens*: int64

proc parseLocalUrl*(rawUrl: string): ParsedUrl =
  var s = rawUrl.strip()
  if s.len == 0: s = "http://127.0.0.1:8080"
  if s.startsWith("https://"):
    result.useTls = true
    s = s[8 .. ^1]
    result.port = 443'u16
  elif s.startsWith("http://"):
    result.useTls = false
    s = s[7 .. ^1]
    result.port = 80'u16
  else:
    result.useTls = false
    result.port = 8080'u16

  let slashIdx = s.find('/')
  var hostPort = s
  if slashIdx >= 0:
    hostPort = s[0 ..< slashIdx]
    result.basePath = s[slashIdx .. ^1].strip(leading = false, trailing = true, chars = {'/'})
  else:
    result.basePath = ""

  let colonIdx = hostPort.rfind(':')
  if colonIdx > 0:
    result.host = hostPort[0 ..< colonIdx]
    try:
      result.port = uint16(parseInt(hostPort[colonIdx + 1 .. ^1]))
    except ValueError:
      discard
  else:
    result.host = hostPort

proc localHttpRequest*(baseUrl, verb, subPath, body: string, timeoutMs = 45000'i32): tuple[ok: bool, code: int, resp: string, err: string] =
  let u = parseLocalUrl(baseUrl)
  if u.host.len == 0:
    return (false, 0, "", "Empty local VLM host URL")

  let agentW = toWide("Spacefall-LocalVLM-Nim")
  let hSess = WinHttpOpen(addr agentW[0], 1'u32, nil, nil, 0) # WINHTTP_ACCESS_TYPE_NO_PROXY = 1
  if hSess == nil:
    return (false, 0, "", "WinHttpOpen failed: " & $GetLastError())
  defer: discard WinHttpCloseHandle(hSess)
  discard WinHttpSetTimeouts(hSess, 5000, 5000, timeoutMs, timeoutMs)

  let hostW = toWide(u.host)
  let hConn = WinHttpConnect(hSess, addr hostW[0], u.port, 0)
  if hConn == nil:
    return (false, 0, "", "Cannot connect to local VLM at " & u.host & ":" & $u.port)
  defer: discard WinHttpCloseHandle(hConn)

  let fullPath = u.basePath & subPath
  let verbW = toWide(verb)
  let pathW = toWide(fullPath)
  let flags = if u.useTls: WINHTTP_FLAG_SECURE else: 0'u32
  let hReq = WinHttpOpenRequest(hConn, addr verbW[0], addr pathW[0], nil, nil, nil, flags)
  if hReq == nil:
    return (false, 0, "", "WinHttpOpenRequest failed: " & $GetLastError())
  defer: discard WinHttpCloseHandle(hReq)

  let hdrs = "Content-Type: application/json\r\nAccept: application/json\r\n"
  let hdrW = toWide(hdrs)
  discard WinHttpAddRequestHeaders(hReq, addr hdrW[0], DWORD(hdrW.len - 1),
    WINHTTP_ADDREQ_FLAG_ADD or WINHTTP_ADDREQ_FLAG_REPLACE)

  let optPtr = if body.len > 0: unsafeAddr body[0] else: nil
  let optLen = DWORD(body.len)
  if WinHttpSendRequest(hReq, nil, 0, optPtr, optLen, optLen, 0) == 0:
    return (false, 0, "", "Local VLM unreachable at " & baseUrl & " (WinHTTP " & $GetLastError() & ")")
  if WinHttpReceiveResponse(hReq, nil) == 0:
    return (false, 0, "", "Local VLM timed out or closed connection (WinHTTP " & $GetLastError() & ")")

  var status: DWORD = 0
  var sz: DWORD = DWORD(sizeof(DWORD))
  discard WinHttpQueryHeaders(hReq, WINHTTP_QUERY_STATUS_CODE or WINHTTP_QUERY_FLAG_NUMBER, nil, addr status, addr sz, nil)

  var outBody = ""
  while true:
    var avail: DWORD = 0
    if WinHttpQueryDataAvailable(hReq, addr avail) == 0 or avail == 0:
      break
    var chunk = newString(int(avail))
    var readBytes: DWORD = 0
    if WinHttpReadData(hReq, addr chunk[0], avail, addr readBytes) == 0 or readBytes == 0:
      break
    chunk.setLen(int(readBytes))
    outBody.add(chunk)

  let okCode = status >= 200 and status < 300
  (okCode, int(status), outBody, if okCode: "" else: "HTTP " & $status & " from local VLM")

proc checkLocalVlmHealth*(baseUrl: string): tuple[ok: bool, modelId: string, err: string] =
  let mRes = localHttpRequest(baseUrl, "GET", "/v1/models", "", timeoutMs = 4000)
  if mRes.ok:
    var modelName = "local-vlm"
    try:
      let j = parseJson(mRes.resp)
      if j.hasKey("data") and j["data"].kind == JArray and j["data"].len > 0:
        modelName = j["data"][0]{"id"}.getStr("local-vlm")
      elif j.hasKey("models") and j["models"].kind == JArray and j["models"].len > 0:
        modelName = j["models"][0]{"name"}.getStr("local-vlm")
    except CatchableError:
      discard
    return (true, modelName, "")

  let hRes = localHttpRequest(baseUrl, "GET", "/health", "", timeoutMs = 3000)
  if hRes.ok:
    return (true, "llama-server", "")
  return (false, "", if mRes.err.len > 0: mRes.err else: hRes.err)

proc buildLocalToolsSchema*(): JsonNode =
  %*[
    {
      "type": "function",
      "function": {
        "name": "click",
        "description": "Click the mouse at normalized (0..1000) coordinates on the watched monitor.",
        "parameters": {
          "type": "object",
          "properties": {
            "x": {"type": "number", "description": "Horizontal coordinate 0..1000"},
            "y": {"type": "number", "description": "Vertical coordinate 0..1000"},
            "button": {"type": "string", "description": "left, right, or middle"}
          },
          "required": ["x", "y"]
        }
      }
    },
    {
      "type": "function",
      "function": {
        "name": "drag",
        "description": "Drag from (from_x, from_y) to (to_x, to_y) in normalized 0..1000 coordinates.",
        "parameters": {
          "type": "object",
          "properties": {
            "from_x": {"type": "number"},
            "from_y": {"type": "number"},
            "to_x": {"type": "number"},
            "to_y": {"type": "number"}
          },
          "required": ["from_x", "from_y", "to_x", "to_y"]
        }
      }
    },
    {
      "type": "function",
      "function": {
        "name": "type_text",
        "description": "Type text into the focused window on the watched monitor.",
        "parameters": {
          "type": "object",
          "properties": {"text": {"type": "string"}},
          "required": ["text"]
        }
      }
    },
    {
      "type": "function",
      "function": {
        "name": "press_key",
        "description": "Press a key or chord (enter, tab, escape, ctrl+c, ctrl+z, etc.).",
        "parameters": {
          "type": "object",
          "properties": {"keys": {"type": "string"}},
          "required": ["keys"]
        }
      }
    },
    {
      "type": "function",
      "function": {
        "name": "annotate_arrow",
        "description": "Draw a glowing Skydive arrow annotation on screen (0..1000).",
        "parameters": {
          "type": "object",
          "properties": {
            "from_x": {"type": "number"},
            "from_y": {"type": "number"},
            "to_x": {"type": "number"},
            "to_y": {"type": "number"},
            "label": {"type": "string"},
            "color": {"type": "string"}
          },
          "required": ["from_x", "from_y", "to_x", "to_y"]
        }
      }
    },
    {
      "type": "function",
      "function": {
        "name": "annotate_text",
        "description": "Draw a floating Skydive callout pill on screen (0..1000).",
        "parameters": {
          "type": "object",
          "properties": {
            "x": {"type": "number"},
            "y": {"type": "number"},
            "text": {"type": "string"},
            "color": {"type": "string"}
          },
          "required": ["x", "y", "text"]
        }
      }
    }
  ]

proc extractFallbackJsonToolCalls(text: string): seq[LocalToolCall] =
  ## Parses fallback tool calls emitted as <tool_call>{...}</tool_call> or inline {"name": "...", "arguments": {...}}
  ## by lightweight 2B-4B VLMs when server-side tool grammar is off.
  var i = 0
  var idx = 0
  while i < text.len:
    let openB = text.find('{', i)
    if openB < 0: break
    var depth = 0
    var inStr = false
    var esc = false
    var closeB = -1
    for j in openB ..< text.len:
      let ch = text[j]
      if inStr:
        if esc: esc = false
        elif ch == '\\': esc = true
        elif ch == '"': inStr = false
      else:
        if ch == '"': inStr = true
        elif ch == '{': inc depth
        elif ch == '}':
          dec depth
          if depth == 0:
            closeB = j
            break
    if closeB < 0: break
    let slice = text[openB .. closeB]
    try:
      let obj = parseJson(slice)
      if obj.kind == JObject:
        let fn = obj{"name"}.getStr(obj{"tool"}.getStr(obj{"action"}.getStr("")))
        if fn in ["click", "drag", "type_text", "press_key", "scroll", "open_app",
                  "annotate_box", "annotate_arrow", "annotate_text", "annotate_circle", "clear_annotations"]:
          var args = newJObject()
          if obj.hasKey("arguments") and obj["arguments"].kind == JObject:
            args = obj["arguments"]
          elif obj.hasKey("args") and obj["args"].kind == JObject:
            args = obj["args"]
          else:
            for k, v in obj.pairs:
              if k notin ["name", "tool", "action"]:
                args[k] = v
          inc idx
          result.add(LocalToolCall(id: "local_tc_" & $idx, name: fn, args: args))
    except CatchableError:
      discard
    i = closeB + 1

proc isPrematureSuccessClaim*(text: string): bool =
  ## Detects claims that an action already succeeded ("Played e4", "Clicked...", "Done", etc.)
  ## so Spacefall NEVER claims success before actually trying AND visually verifying on screen.
  let low = text.strip().toLowerAscii()
  if low.len == 0: return false
  for kw in ["played ", "i played", "i have played", "moved ", "i moved", "i have moved",
             "clicked ", "i clicked", "i have clicked", "dragged ", "i dragged",
             "typed ", "i typed", "opened ", "i opened", "initiated ", "started ",
             "done.", "completed", "successfully "]:
    if low.contains(kw):
      return true
  false

proc formatVerifiedOutcome*(rawSay: string, triedAction: bool, verifiedSuccess: bool,
                            summary: string, attempts: seq[string]): string =
  ## Ensures Spacefall ONLY reports an action as completed AFTER trying AND verifying visual success.
  let cleanSay = rawSay.strip()
  if not triedAction:
    if isPrematureSuccessClaim(cleanSay):
      return "[FAILED: NOT TRIED] No desktop action was executed — suppressed premature claim (\"" & cleanSay & "\")."
    return cleanSay
  if verifiedSuccess:
    if cleanSay.len > 0:
      return "[VERIFIED SUCCESS] " & summary & " — " & cleanSay
    return "[VERIFIED SUCCESS] " & summary
  let hist = if attempts.len > 0: attempts.join(" | ") else: summary
  return "[FAILED after " & $max(1, attempts.len) & " try/tries] No verified screen change (" & hist & ")"

proc callLocalVlmChat*(baseUrl, modelName, systemPrompt, userPrompt: string,
                       jpegBytes: seq[byte], maxTokens = 220): LocalVlmResult =
  ## Sends a multimodal chat completion request (JPEG screenshot + text prompt) with
  ## llama.cpp GBNF-enforced JSON output (`response_format: {"type": "json_object"}`)
  ## so lightweight 2B-4B local VLMs ALWAYS emit valid executable desktop tool JSON at $0.00 cost.
  var userContent = newJArray()
  if jpegBytes.len > 0:
    var rawStr = newString(jpegBytes.len)
    copyMem(addr rawStr[0], unsafeAddr jpegBytes[0], jpegBytes.len)
    let b64 = encode(rawStr)
    userContent.add(%*{
      "type": "image_url",
      "image_url": {"url": "data:image/jpeg;base64," & b64}
    })
  userContent.add(%*{
    "type": "text",
    "text": userPrompt
  })

  let jsonSysPrompt = systemPrompt &
    "\n\nMANDATORY OUTPUT FORMAT: Respond with ONLY a single JSON object (no markdown, no extra text). Choose ONE tool:\n" &
    "- Click: {\"tool\":\"click\",\"x\":605,\"y\":388,\"button\":\"left\",\"say\":\"Trying click on 5+3\"}\n" &
    "- Drag / Chess Move: {\"tool\":\"drag\",\"from_x\":500,\"from_y\":670,\"to_x\":500,\"to_y\":512,\"say\":\"Trying e2 to e4\"}\n" &
    "- Type text: {\"tool\":\"type_text\",\"text\":\"hello\",\"say\":\"Trying type text\"}\n" &
    "- Press key: {\"tool\":\"press_key\",\"keys\":\"enter\",\"say\":\"Trying enter\"}\n" &
    "- Annotate arrow: {\"tool\":\"annotate_arrow\",\"from_x\":500,\"from_y\":670,\"to_x\":500,\"to_y\":512,\"label\":\"Move\",\"color\":\"teal\",\"say\":\"Annotating\"}\n" &
    "- No action / reply only: {\"tool\":\"none\",\"say\":\"Your concise answer\"}\n" &
    "STRICT HONESTY RULE: In \"say\", NEVER claim 'Played ...' or 'Done' before the action is executed and verified — state what you are trying, or emit a real click/drag tool with numeric 0..1000 coordinates."

  let payload = %*{
    "model": if modelName.len > 0: modelName else: "local-vlm",
    "temperature": 0.15,
    "max_tokens": maxTokens,
    "response_format": {"type": "json_object"},
    "messages": [
      {"role": "system", "content": jsonSysPrompt},
      {"role": "user", "content": userContent}
    ]
  }

  let res = localHttpRequest(baseUrl, "POST", "/v1/chat/completions", $payload, timeoutMs = 45000)
  if not res.ok:
    result.ok = false
    result.err = res.err
    return

  try:
    let root = parseJson(res.resp)
    if root.hasKey("usage"):
      result.promptTokens = root["usage"]{"prompt_tokens"}.getBiggestInt(0)
      result.completionTokens = root["usage"]{"completion_tokens"}.getBiggestInt(0)
    if root.hasKey("choices") and root["choices"].kind == JArray and root["choices"].len > 0:
      let msg = root["choices"][0]{"message"}
      if msg != nil and msg.kind == JObject:
        let rawContent = msg{"content"}.getStr("").strip()
        result.text = rawContent
        if msg.hasKey("tool_calls") and msg["tool_calls"].kind == JArray:
          for tc in msg["tool_calls"]:
            let cid = tc{"id"}.getStr("local_tc")
            let fnObj = tc{"function"}
            if fnObj != nil and fnObj.kind == JObject:
              let fnName = fnObj{"name"}.getStr("")
              var fnArgs = newJObject()
              if fnObj.hasKey("arguments"):
                if fnObj["arguments"].kind == JObject:
                  fnArgs = fnObj["arguments"]
                elif fnObj["arguments"].kind == JString:
                  try: fnArgs = parseJson(fnObj["arguments"].getStr("{}"))
                  except CatchableError: discard
              if fnName.len > 0:
                result.toolCalls.add(LocalToolCall(id: cid, name: fnName, args: fnArgs))
        # Parse structured JSON tool object from content (guaranteed by response_format: json_object)
        if result.toolCalls.len == 0 and rawContent.contains("{"):
          result.toolCalls = extractFallbackJsonToolCalls(rawContent)
          try:
            let obj = parseJson(rawContent)
            if obj.kind == JObject and obj.hasKey("say"):
              result.text = obj["say"].getStr(rawContent)
          except CatchableError:
            discard
    result.ok = true
  except CatchableError as e:
    result.ok = false
    result.err = "Failed to parse local VLM response: " & e.msg
