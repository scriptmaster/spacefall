## Spacefall — Chromeless native Windows Skydive-like voice & desktop agent in pure Nim.
import std/[os, strutils, json]
import winapi, config, gcloud_auth, screen_capture, audio, ui

proc runProbe() =
  discard SetProcessDPIAware()
  var gpToken: ULONG_PTR = 0
  var gpIn = GdiplusStartupInput(GdiplusVersion: 1)
  discard GdiplusStartup(addr gpToken, addr gpIn, nil)
  defer:
    if gpToken != 0: GdiplusShutdown(gpToken)

  let mons = enumerateMonitors()
  echo "Monitors found: ", mons.len
  for m in mons:
    echo "  [", m.index, "] displayName='", m.displayName,
      "' hardwareId='", m.hardwareId,
      "' friendlyName='", m.friendlyName,
      "' gdi='", m.name,
      "' primary=", m.isPrimary,
      " bounds=(", m.bounds.left, ",", m.bounds.top, " ", m.bounds.width, "x", m.bounds.height, ")",
      " deviceId='", m.deviceId, "'"
  let hud = getSecondaryMonitor(mons)
  let watch = getPrimaryMonitor(mons)
  echo "HUD monitor (2nd): ", hud.displayName, " (", hud.name, ") at (", hud.bounds.left, ",", hud.bounds.top, ")"
  echo "Watch monitor: ", watch.displayName, " (", watch.name, ")"

  let mics = enumerateMicrophones()
  echo "Microphones found: ", mics.len
  for m in mics:
    echo "  [", m.id, "] '", m.name, "' (ch=", m.channels, ")"

  let jpg = captureRectToJpeg(watch.bounds, 1280, 65)
  let validJpg = jpg.len > 4 and jpg[0] == 0xFF'u8 and jpg[1] == 0xD8'u8
  echo "Screen capture JPEG bytes: ", jpg.len, " validHeader=", validJpg

  var cfg = loadConfig()
  var auth = initGCloudAuth()
  if cfg.project.len == 0 and auth.project.len > 0:
    cfg.project = auth.project
  echo "gcloud bin: ", auth.gcloudBin
  echo "gcloud account: ", auth.account
  echo "project: ", cfg.project, " location: ", cfg.location, " model: ", cfg.model

  let tokRes = auth.getAccessToken()
  if not tokRes.ok:
    echo "Token error: ", tokRes.err
    return
  echo "Access token acquired (len=", tokRes.token.len, ")"

  # Test WinHTTP WebSocket upgrade + BidiGenerateContent setup handshake
  let agentW = toWide("SpacefallProbe/0.1")
  let hSession = WinHttpOpen(addr agentW[0], WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, nil, nil, 0)
  if hSession == nil:
    echo "WinHttpOpen failed: ", GetLastError()
    return
  defer: discard WinHttpCloseHandle(hSession)

  let hostStr = cfg.wsHost()
  let pathStr = cfg.wsPath()
  echo "Connecting wss://", hostStr, pathStr
  let hostW = toWide(hostStr)
  let hConnect = WinHttpConnect(hSession, addr hostW[0], 443'u16, 0)
  if hConnect == nil:
    echo "WinHttpConnect failed: ", GetLastError()
    return
  defer: discard WinHttpCloseHandle(hConnect)

  let verbW = toWide("GET")
  let pathW = toWide(pathStr)
  let hReq = WinHttpOpenRequest(hConnect, addr verbW[0], addr pathW[0], nil, nil, nil, WINHTTP_FLAG_SECURE)
  if hReq == nil:
    echo "WinHttpOpenRequest failed: ", GetLastError()
    return

  discard WinHttpSetOption(hReq, WINHTTP_OPTION_UPGRADE_TO_WEB_SOCKET, nil, 0)
  var hdrStr = "Authorization: Bearer " & tokRes.token & "\r\n"
  if cfg.project.len > 0:
    hdrStr.add("x-goog-user-project: " & cfg.project & "\r\n")
  let hdrW = toWide(hdrStr)
  discard WinHttpAddRequestHeaders(hReq, addr hdrW[0], DWORD(hdrW.len - 1), WINHTTP_ADDREQ_FLAG_ADD or WINHTTP_ADDREQ_FLAG_REPLACE)

  if WinHttpSendRequest(hReq, nil, 0, nil, 0, 0, 0) == 0 or WinHttpReceiveResponse(hReq, nil) == 0:
    echo "HTTP handshake failed, err=", GetLastError()
    discard WinHttpCloseHandle(hReq)
    return

  var statusCode: DWORD = 0
  var statusSize: DWORD = DWORD(sizeof(DWORD))
  discard WinHttpQueryHeaders(hReq, WINHTTP_QUERY_STATUS_CODE or WINHTTP_QUERY_FLAG_NUMBER, nil, addr statusCode, addr statusSize, nil)
  echo "HTTP upgrade status: ", statusCode
  if statusCode != 101'u32:
    discard WinHttpCloseHandle(hReq)
    return

  let hWs = WinHttpWebSocketCompleteUpgrade(hReq, 0)
  discard WinHttpCloseHandle(hReq)
  if hWs == nil:
    echo "WebSocketCompleteUpgrade failed: ", GetLastError()
    return
  defer:
    discard WinHttpWebSocketClose(hWs, WINHTTP_WEB_SOCKET_SUCCESS_CLOSE_STATUS, nil, 0)
    discard WinHttpCloseHandle(hWs)

  let setupJson = $(%*{
    "setup": {
      "model": cfg.modelResource(),
      "generationConfig": {
        "responseModalities": ["AUDIO"]
      }
    }
  })
  let sendRc = WinHttpWebSocketSend(hWs, WINHTTP_WEB_SOCKET_UTF8_MESSAGE_BUFFER_TYPE, unsafeAddr setupJson[0], DWORD(setupJson.len))
  echo "Sent setup frame rc=", sendRc, " model=", cfg.modelResource()

  var buf = newSeq[byte](16384)
  var bytesRead: DWORD = 0
  var bufType = WINHTTP_WEB_SOCKET_UTF8_MESSAGE_BUFFER_TYPE
  let recvRc = WinHttpWebSocketReceive(hWs, addr buf[0], DWORD(buf.len), addr bytesRead, addr bufType)
  if recvRc != 0'u32:
    echo "Receive rc=", recvRc
  elif bufType == WINHTTP_WEB_SOCKET_CLOSE_BUFFER_TYPE:
    var closeStatus: WORD = 0
    var reasonBuf: array[256, char]
    var reasonLen: DWORD = 0
    discard WinHttpWebSocketQueryCloseStatus(hWs, addr closeStatus, addr reasonBuf[0], 255, addr reasonLen)
    var reasonStr = ""
    if reasonLen > 0:
      reasonStr = newString(int(reasonLen))
      copyMem(addr reasonStr[0], addr reasonBuf[0], int(reasonLen))
    echo "Server closed WebSocket: status=", closeStatus, " reason=", reasonStr
  else:
    var resp = newString(int(bytesRead))
    if bytesRead > 0:
      copyMem(addr resp[0], addr buf[0], int(bytesRead))
    echo "Server response (bufType=", int32(bufType), "): ", resp

when isMainModule:
  var probeMode = false
  for i in 1 .. paramCount():
    if paramStr(i).toLowerAscii() == "--probe":
      probeMode = true
  if probeMode:
    runProbe()
  else:
    runSpacefallUi()
