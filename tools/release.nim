## 100% Pure Nim GitHub Release publisher for Spacefall (uses native winhttp.dll + git credential fill).
## Usage: nim c -r -d:release --nimcache:".nimcache_rel" -p:src tools/release.nim [tag] [--relaunch]
import std/[os, osproc, strutils, json]
import winapi

proc WinHttpQueryDataAvailable(hRequest: HINTERNET, lpdwNumberOfBytesAvailable: ptr DWORD): BOOL {.dynlib: "winhttp.dll", importc.}
proc WinHttpReadData(hRequest: HINTERNET, lpBuffer: pointer, dwNumberOfBytesToRead: DWORD, lpdwNumberOfBytesRead: ptr DWORD): BOOL {.dynlib: "winhttp.dll", importc.}

proc httpReq(verb, host, path, token, contentType, body: string): tuple[code: int, resp: string] =
  let agentW = toWide("Spacefall-Release-Nim")
  let hSess = WinHttpOpen(addr agentW[0], WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, nil, nil, 0)
  doAssert hSess != nil, "WinHttpOpen failed"
  defer: discard WinHttpCloseHandle(hSess)
  discard WinHttpSetTimeouts(hSess, 15000, 15000, 30000, 60000)

  let hostW = toWide(host)
  let hConn = WinHttpConnect(hSess, addr hostW[0], 443'u16, 0)
  doAssert hConn != nil, "WinHttpConnect failed"
  defer: discard WinHttpCloseHandle(hConn)

  let verbW = toWide(verb)
  let pathW = toWide(path)
  let hReq = WinHttpOpenRequest(hConn, addr verbW[0], addr pathW[0], nil, nil, nil, WINHTTP_FLAG_SECURE)
  doAssert hReq != nil, "WinHttpOpenRequest failed"
  defer: discard WinHttpCloseHandle(hReq)

  var hdrs = "Authorization: Bearer " & token & "\r\nAccept: application/vnd.github+json\r\n"
  if contentType.len > 0:
    hdrs.add("Content-Type: " & contentType & "\r\n")
  let hdrW = toWide(hdrs)
  discard WinHttpAddRequestHeaders(hReq, addr hdrW[0], DWORD(hdrW.len - 1),
    WINHTTP_ADDREQ_FLAG_ADD or WINHTTP_ADDREQ_FLAG_REPLACE)

  let optPtr = if body.len > 0: unsafeAddr body[0] else: nil
  let optLen = DWORD(body.len)
  doAssert WinHttpSendRequest(hReq, nil, 0, optPtr, optLen, optLen, 0) != 0, "WinHttpSendRequest failed: " & $GetLastError()
  doAssert WinHttpReceiveResponse(hReq, nil) != 0, "WinHttpReceiveResponse failed: " & $GetLastError()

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
  (int(status), outBody)

proc getGithubToken(): string =
  let res = execCmdEx("git credential fill", input = "protocol=https\nhost=github.com\nusername=scriptmaster\n\n")
  for line in res.output.splitLines():
    if line.startsWith("password="):
      return line[9 .. ^1].strip()
  return ""

when isMainModule:
  var tag = "v0.3.0"
  var relaunch = false
  for i in 1 .. paramCount():
    let a = paramStr(i)
    if a == "--relaunch":
      relaunch = true
    elif a.startsWith("v"):
      tag = a

  let pushRes = execCmdEx("git push origin main")
  echo pushRes.output.strip()
  doAssert pushRes.exitCode == 0, "git push failed"

  let token = getGithubToken()
  doAssert token.len > 0, "Failed to retrieve GitHub token via git credential fill"

  var relRes = httpReq("GET", "api.github.com", "/repos/scriptmaster/spacefall/releases/tags/" & tag, token, "", "")
  if relRes.code == 404:
    let body = $(%*{
      "tag_name": tag,
      "name": "Spacefall " & tag,
      "body": "Spacefall " & tag & " release (100% pure Nim + Native Win32).",
      "draft": false,
      "prerelease": false
    })
    relRes = httpReq("POST", "api.github.com", "/repos/scriptmaster/spacefall/releases", token, "application/json; charset=utf-8", body)
  doAssert relRes.code in [200, 201], "Failed to get/create release " & tag & ": HTTP " & $relRes.code
  let rel = parseJson(relRes.resp)
  let relId = rel["id"].getInt()
  echo "Release URL: ", rel["html_url"].getStr()

  for a in rel["assets"]:
    if a["name"].getStr() == "spacefall-setup.exe":
      let assetId = a["id"].getInt()
      let delRes = httpReq("DELETE", "api.github.com", "/repos/scriptmaster/spacefall/releases/assets/" & $assetId, token, "", "")
      doAssert delRes.code in [200, 204], "Failed to delete old asset: HTTP " & $delRes.code

  let setupPath = getCurrentDir() / "dist" / "spacefall-setup.exe"
  doAssert fileExists(setupPath), "Missing installer: " & setupPath
  let assetBytes = readFile(setupPath)
  let upPath = "/repos/scriptmaster/spacefall/releases/" & $relId & "/assets?name=spacefall-setup.exe"
  let upRes = httpReq("POST", "uploads.github.com", upPath, token, "application/octet-stream", assetBytes)
  doAssert upRes.code in [200, 201], "Asset upload failed: HTTP " & $upRes.code
  let upJson = parseJson(upRes.resp)
  echo "Uploaded asset: ", upJson["name"].getStr(), " (", upJson["size"].getInt(), " bytes) -> ", upJson["browser_download_url"].getStr()

  if relaunch:
    discard startProcess(getCurrentDir() / "spacefall.exe", workingDir = getCurrentDir(), options = {poDaemon})
    echo "Relaunched Spacefall."
