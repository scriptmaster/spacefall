## Pure Nim Google Cloud (gcloud) authentication, organization, billing account,
## project discovery, and browser OAuth callback helper.
import std/[os, osproc, strutils, times, net]

type
  GCloudOrg* = object
    id*: string
    name*: string

  GCloudBillingAccount* = object
    id*: string
    name*: string
    open*: bool

  GCloudProject* = object
    id*: string
    name*: string

  GCloudAuth* = object
    gcloudBin*: string
    account*: string
    project*: string
    cachedToken*: string
    tokenFetchedAt*: float

proc findGCloudBin*(): string =
  let onPath = findExe("gcloud.cmd")
  if onPath.len > 0:
    return onPath
  let onPath2 = findExe("gcloud")
  if onPath2.len > 0:
    return onPath2

  let localApp = getEnv("LOCALAPPDATA", "")
  let candidates = [
    localApp / "Google" / "Cloud SDK" / "google-cloud-sdk" / "bin" / "gcloud.cmd",
    r"C:\Programs\gcloud_sdk\google-cloud-sdk\bin\gcloud.cmd",
    r"C:\Program Files (x86)\Google\Cloud SDK\google-cloud-sdk\bin\gcloud.cmd",
    r"C:\Program Files\Google\Cloud SDK\google-cloud-sdk\bin\gcloud.cmd"
  ]
  for c in candidates:
    if c.len > 0 and fileExists(c):
      return c
  return ""

proc runGCloud*(bin: string, args: openArray[string]): tuple[ok: bool, output: string] =
  if bin.len == 0:
    return (false, "gcloud CLI not found in PATH or standard install folders")
  try:
    var cmdParts: seq[string] = @[quoteShell(bin)]
    for a in args:
      cmdParts.add(quoteShell(a))
    let (outp, code) = execCmdEx(cmdParts.join(" "), options = {poUsePath, poStdErrToStdOut, poDaemon})
    if code == 0:
      return (true, outp.strip())
    else:
      return (false, outp.strip())
  except CatchableError as e:
    return (false, e.msg)

proc runShellCmd*(command: string): tuple[ok: bool, output: string] =
  ## Runs an arbitrary command string cleanly without flashing a console window.
  let clean = command.strip()
  if clean.len == 0:
    return (false, "Empty command")
  try:
    let (outp, code) = execCmdEx("cmd.exe /C " & clean, options = {poUsePath, poStdErrToStdOut, poDaemon})
    return (code == 0, outp.strip())
  except CatchableError as e:
    return (false, e.msg)

proc initGCloudAuth*(): GCloudAuth =
  result.gcloudBin = findGCloudBin()
  if result.gcloudBin.len == 0:
    return
  let projRes = runGCloud(result.gcloudBin, ["config", "get-value", "project"])
  if projRes.ok:
    let lines = projRes.output.splitLines()
    if lines.len > 0:
      let p = lines[^1].strip()
      if p.len > 0 and p != "(unset)":
        result.project = p
  let acctRes = runGCloud(result.gcloudBin, ["config", "get-value", "account"])
  if acctRes.ok:
    let lines = acctRes.output.splitLines()
    if lines.len > 0:
      let a = lines[^1].strip()
      if a.len > 0 and a != "(unset)":
        result.account = a

proc listOrganizations*(bin: string): seq[GCloudOrg] =
  result = @[]
  let res = runGCloud(bin, ["organizations", "list", "--format=value(ID,DISPLAY_NAME)"])
  if not res.ok:
    return
  for raw in res.output.splitLines():
    let line = raw.strip()
    if line.len == 0: continue
    let parts = line.split('\t')
    if parts.len >= 2:
      result.add(GCloudOrg(id: parts[0].strip(), name: parts[1].strip()))
    elif parts.len == 1 and parts[0].strip().len > 0:
      result.add(GCloudOrg(id: parts[0].strip(), name: parts[0].strip()))

proc listBillingAccounts*(bin: string): seq[GCloudBillingAccount] =
  result = @[]
  let res = runGCloud(bin, ["billing", "accounts", "list", "--format=value(name,displayName,open)"])
  if not res.ok:
    return
  for raw in res.output.splitLines():
    let line = raw.strip()
    if line.len == 0: continue
    let parts = line.split('\t')
    if parts.len >= 2:
      var id = parts[0].strip()
      if id.startsWith("billingAccounts/"):
        id = id[16 .. ^1]
      let name = parts[1].strip()
      let isOpen = if parts.len >= 3: parts[2].strip().toLowerAscii() == "true" else: true
      result.add(GCloudBillingAccount(id: id, name: name, open: isOpen))

proc listProjects*(bin: string): seq[GCloudProject] =
  result = @[]
  let res = runGCloud(bin, ["projects", "list", "--format=value(projectId,name)"])
  if not res.ok:
    return
  for raw in res.output.splitLines():
    let line = raw.strip()
    if line.len == 0: continue
    let parts = line.split('\t')
    if parts.len >= 1:
      let pid = parts[0].strip()
      let pname = if parts.len >= 2: parts[1].strip() else: pid
      if pid.len > 0:
        result.add(GCloudProject(id: pid, name: pname))

proc getProjectBillingAccount*(bin, project: string): string =
  if bin.len == 0 or project.len == 0:
    return ""
  let res = runGCloud(bin, ["billing", "projects", "describe", project, "--format=value(billingAccountName)"])
  if not res.ok:
    return ""
  for raw in res.output.splitLines():
    let s = raw.strip()
    if s.startsWith("billingAccounts/"):
      return s[16 .. ^1]
    elif s.len > 6 and s.contains('-'):
      return s
  return ""

proc signInWithGoogleBrowser*(bin: string): tuple[ok: bool, output: string] =
  ## Runs Google browser sign-in with local loopback redirect callback via gcloud.
  if bin.len == 0:
    return (false, "gcloud CLI not found. Install Google Cloud SDK or paste a Gemini API key.")
  return runGCloud(bin, ["auth", "login", "--launch-browser", "--update-adc"])

proc listenOAuthCallbackOnce*(port: uint16, timeoutMs = 120000): tuple[ok: bool, code: string, err: string] =
  ## Native pure-Nim HTTP loopback listener for receiving OAuth `?code=...` redirects on 127.0.0.1.
  try:
    let srv = newSocket()
    defer: srv.close()
    srv.setSockOpt(OptReuseAddr, true)
    srv.bindAddr(Port(port), "127.0.0.1")
    srv.listen()
    var client: Socket
    var addrStr = ""
    srv.acceptAddr(client, addrStr)
    defer: client.close()
    let reqLine = client.recvLine(timeout = timeoutMs)
    var authCode = ""
    let qIdx = reqLine.find("?code=")
    if qIdx >= 0:
      let rest = reqLine[qIdx + 6 .. ^1]
      var endIdx = rest.len
      for ch in ['&', ' ']:
        let p = rest.find(ch)
        if p >= 0 and p < endIdx: endIdx = p
      authCode = rest[0 ..< endIdx]
    let body = "<html><body style='background:#0e121c;color:#e6eeff;font-family:Segoe UI,sans-serif;text-align:center;padding:60px'><h2>Signed in to Spacefall</h2><p>Callback received. You can close this browser tab.</p></body></html>"
    let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: " & $body.len & "\r\nConnection: close\r\n\r\n" & body
    client.send(resp)
    if authCode.len > 0:
      return (true, authCode, "")
    return (false, "", "No authorization code in callback: " & reqLine)
  except CatchableError as e:
    return (false, "", e.msg)

proc getAccessToken*(auth: var GCloudAuth, forceRefresh = false): tuple[ok: bool, token: string, err: string] =
  let now = epochTime()
  if not forceRefresh and auth.cachedToken.len > 0 and (now - auth.tokenFetchedAt) < 2700.0:
    return (true, auth.cachedToken, "")

  if auth.gcloudBin.len == 0:
    auth.gcloudBin = findGCloudBin()
  if auth.gcloudBin.len == 0:
    return (false, "", "gcloud CLI not found. Install Google Cloud SDK and run `gcloud auth login`.")

  var res = runGCloud(auth.gcloudBin, ["auth", "print-access-token"])
  if not res.ok:
    res = runGCloud(auth.gcloudBin, ["auth", "application-default", "print-access-token"])
  if not res.ok:
    return (false, "", "gcloud token error: " & res.output)

  let lines = res.output.splitLines()
  var tok = ""
  for i in countdown(lines.high, 0):
    let candidate = lines[i].strip()
    if candidate.len > 20 and not candidate.contains(' '):
      tok = candidate
      break
  if tok.len == 0:
    return (false, "", "Unexpected gcloud token output: " & res.output)

  auth.cachedToken = tok
  auth.tokenFetchedAt = now
  return (true, tok, "")
