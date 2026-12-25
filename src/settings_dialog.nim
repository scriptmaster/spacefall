## Pure Nim Native Win32 Dark Settings & Onboarding Dialog
## Handles Google Sign-In (browser callback), Organization, Billing Account,
## Project ID, API Key paste, and editable setup command execution.
import std/[strutils, locks, atomics]
import winapi, config, gcloud_auth, screen_capture

const
  SettingsClassName = "SpacefallSettingsDialog"
  DlgWidth = 620'i32
  DlgHeight = 570'i32

  IdAuthMode = 4001'i32
  IdBtnSignIn = 4002'i32
  IdBtnRefresh = 4003'i32
  IdStatusLbl = 4004'i32
  IdOrgCombo = 4005'i32
  IdBillCombo = 4006'i32
  IdProjCombo = 4007'i32
  IdLocEdit = 4008'i32
  IdModelEdit = 4009'i32
  IdApiKeyEdit = 4010'i32
  IdCmdEdit = 4011'i32
  IdBtnRunCmd = 4012'i32
  IdOutEdit = 4013'i32
  IdBtnSave = 4014'i32
  IdBtnCancel = 4015'i32

  WM_SETTINGS_REFRESHED = WM_USER + 30
  WM_SETTINGS_CMD_DONE = WM_USER + 31

type
  SettingsSavedCallback* = proc(newCfg: SpacefallConfig, newAuth: GCloudAuth) {.gcsafe.}
  SettingsMovedCallback* = proc(x, y: int32) {.gcsafe.}

  SettingsDialog* = ref object
    hwnd*: HWND
    parentHwnd*: HWND
    hFont*: HFONT
    hFontBold*: HFONT
    hBgBrush*: HBRUSH
    hEditBrush*: HBRUSH

    hAuthMode: HWND
    hBtnSignIn: HWND
    hBtnRefresh: HWND
    hStatusLbl: HWND
    hOrgCombo: HWND
    hBillCombo: HWND
    hProjCombo: HWND
    hLocEdit: HWND
    hModelEdit: HWND
    hApiKeyEdit: HWND
    hCmdEdit: HWND
    hBtnRunCmd: HWND
    hOutEdit: HWND
    hBtnSave: HWND
    hBtnCancel: HWND

    cfg*: SpacefallConfig
    auth*: GCloudAuth
    onSaved*: SettingsSavedCallback
    onMoved*: SettingsMovedCallback

    dataLock: Lock
    orgs: seq[GCloudOrg]
    billings: seq[GCloudBillingAccount]
    projects: seq[GCloudProject]
    statusMsg: string
    cmdOutput: string
    pendingCmd: string
    busy: Atomic[bool]

    workerThread: Thread[SettingsDialog]
    workerActive: bool
    workerMode: int32  ## 0=refresh, 1=signin, 2=runcmd

var gDlg*: SettingsDialog

proc getCtrlText(h: HWND): string =
  if h == nil: return ""
  let n = GetWindowTextLengthW(h)
  if n <= 0: return ""
  var buf = newSeq[uint16](n + 2)
  let got = GetWindowTextW(h, addr buf[0], n + 1)
  if got > 0: fromWide(buf[0 ..< got]).strip() else: ""

proc setCtrlText(h: HWND, s: string) =
  if h == nil: return
  let w = toWide(s)
  discard SetWindowTextW(h, addr w[0])

proc comboAdd(h: HWND, s: string) =
  if h == nil: return
  let w = toWide(s)
  discard SendMessageW(h, CB_ADDSTRING, 0, cast[LPARAM](addr w[0]))

proc comboSel(h: HWND): int =
  if h == nil: return -1
  int(SendMessageW(h, CB_GETCURSEL, 0, 0))

proc buildRecommendedCommand(dlg: SettingsDialog): string =
  let proj = getCtrlText(dlg.hProjCombo)
  var billId = ""
  let bIdx = comboSel(dlg.hBillCombo)
  withLock(dlg.dataLock):
    if bIdx >= 0 and bIdx < dlg.billings.len:
      billId = dlg.billings[bIdx].id
  var parts: seq[string] = @[]
  if proj.len > 0:
    parts.add("gcloud config set project " & proj)
  if proj.len > 0 and billId.len > 0:
    parts.add("gcloud billing projects link " & proj & " --billing-account=" & billId)
  if proj.len > 0:
    parts.add("gcloud services enable aiplatform.googleapis.com --project=" & proj)
  if parts.len == 0:
    return "gcloud auth login --launch-browser"
  return parts.join(" && ")

proc populateCombos(dlg: SettingsDialog) =
  var orgs: seq[GCloudOrg]
  var bills: seq[GCloudBillingAccount]
  var projs: seq[GCloudProject]
  var acct, stMsg: string
  withLock(dlg.dataLock):
    orgs = dlg.orgs
    bills = dlg.billings
    projs = dlg.projects
    acct = dlg.auth.account
    stMsg = dlg.statusMsg

  # Status line
  if stMsg.len > 0:
    setCtrlText(dlg.hStatusLbl, stMsg)
  elif acct.len > 0:
    setCtrlText(dlg.hStatusLbl, "Signed in: " & acct)
  else:
    setCtrlText(dlg.hStatusLbl, "Not signed in — click 'Sign in with Google' or paste a Gemini API key")

  # Organizations
  discard SendMessageW(dlg.hOrgCombo, CB_RESETCONTENT, 0, 0)
  comboAdd(dlg.hOrgCombo, "(Personal / No Organization)")
  var orgSel = 0
  for i, o in orgs:
    comboAdd(dlg.hOrgCombo, o.name & " (" & o.id & ")")
    if o.id == dlg.cfg.organizationId:
      orgSel = i + 1
  discard SendMessageW(dlg.hOrgCombo, CB_SETCURSEL, WPARAM(orgSel), 0)

  # Billing Accounts
  discard SendMessageW(dlg.hBillCombo, CB_RESETCONTENT, 0, 0)
  var billSel = -1
  var firstOpen = -1
  for i, b in bills:
    let tag = if b.open: " [OPEN]" else: " [CLOSED]"
    comboAdd(dlg.hBillCombo, b.name & " (" & b.id & ")" & tag)
    if b.id == dlg.cfg.billingAccountId:
      billSel = i
    if firstOpen < 0 and b.open:
      firstOpen = i
  if bills.len == 0:
    comboAdd(dlg.hBillCombo, "(No billing accounts found — sign in or use API Key)")
    discard SendMessageW(dlg.hBillCombo, CB_SETCURSEL, 0, 0)
  else:
    let idx = if billSel >= 0: billSel elif firstOpen >= 0: firstOpen else: 0
    discard SendMessageW(dlg.hBillCombo, CB_SETCURSEL, WPARAM(idx), 0)

  # Projects
  let prevProj = getCtrlText(dlg.hProjCombo)
  let wantedProj = if prevProj.len > 0: prevProj elif dlg.cfg.project.len > 0: dlg.cfg.project else: dlg.auth.project
  discard SendMessageW(dlg.hProjCombo, CB_RESETCONTENT, 0, 0)
  var projSel = -1
  for i, p in projs:
    comboAdd(dlg.hProjCombo, p.id)
    if p.id == wantedProj:
      projSel = i
  if projSel >= 0:
    discard SendMessageW(dlg.hProjCombo, CB_SETCURSEL, WPARAM(projSel), 0)
  elif wantedProj.len > 0:
    setCtrlText(dlg.hProjCombo, wantedProj)

  setCtrlText(dlg.hCmdEdit, dlg.buildRecommendedCommand())

proc settingsWorkerProc(dlg: SettingsDialog) {.thread.} =
  let mode = dlg.workerMode
  if mode == 1:
    # Browser Google Sign-In callback via gcloud
    let bin = findGCloudBin()
    let signRes = signInWithGoogleBrowser(bin)
    withLock(dlg.dataLock):
      dlg.cmdOutput = signRes.output
      dlg.statusMsg = if signRes.ok: "Google sign-in completed — loading accounts..." else: "Sign-in failed: " & signRes.output
    if dlg.hwnd != nil:
      discard PostMessageW(dlg.hwnd, WM_SETTINGS_CMD_DONE, 0, 0)

  if mode == 0 or mode == 1:
    let a = initGCloudAuth()
    let orgs = listOrganizations(a.gcloudBin)
    let bills = listBillingAccounts(a.gcloudBin)
    let projs = listProjects(a.gcloudBin)
    withLock(dlg.dataLock):
      dlg.auth = a
      dlg.orgs = orgs
      dlg.billings = bills
      dlg.projects = projs
      if a.account.len > 0:
        dlg.statusMsg = "Signed in: " & a.account & "  (" & $bills.len & " billing, " & $projs.len & " projects)"
      elif a.gcloudBin.len == 0:
        dlg.statusMsg = "gcloud CLI not found — paste a Gemini API key below"
      else:
        dlg.statusMsg = "Not signed in — click 'Sign in with Google' or paste an API key"
    dlg.busy.store(false)
    if dlg.hwnd != nil:
      discard PostMessageW(dlg.hwnd, WM_SETTINGS_REFRESHED, 0, 0)
  elif mode == 2:
    var cmd = ""
    withLock(dlg.dataLock):
      cmd = dlg.pendingCmd
    let res = runShellCmd(cmd)
    withLock(dlg.dataLock):
      let prefix = if res.ok: "[OK]\r\n" else: "[ERROR]\r\n"
      dlg.cmdOutput = prefix & res.output.replace("\n", "\r\n")
    dlg.busy.store(false)
    if dlg.hwnd != nil:
      discard PostMessageW(dlg.hwnd, WM_SETTINGS_CMD_DONE, 0, 0)

proc startWorker(dlg: SettingsDialog, mode: int32) =
  if dlg.busy.load():
    return
  if dlg.workerActive:
    joinThread(dlg.workerThread)
    dlg.workerActive = false
  dlg.busy.store(true)
  dlg.workerMode = mode
  discard EnableWindow(dlg.hBtnSignIn, 0)
  discard EnableWindow(dlg.hBtnRefresh, 0)
  discard EnableWindow(dlg.hBtnRunCmd, 0)
  if mode == 0:
    setCtrlText(dlg.hStatusLbl, "Loading organizations, billing accounts && projects...")
  elif mode == 1:
    setCtrlText(dlg.hStatusLbl, "Opening browser for Google Sign-In callback...")
  elif mode == 2:
    setCtrlText(dlg.hOutEdit, "Running command...")
  createThread(dlg.workerThread, settingsWorkerProc, dlg)
  dlg.workerActive = true

proc captureDialogPos(dlg: SettingsDialog) =
  if dlg.hwnd == nil: return
  var rc: RECT
  if GetWindowRect(dlg.hwnd, addr rc) != 0:
    dlg.cfg.settingsX = rc.left
    dlg.cfg.settingsY = rc.top
    if dlg.onMoved != nil:
      dlg.onMoved(rc.left, rc.top)

proc saveAndClose(dlg: SettingsDialog) =
  dlg.captureDialogPos()
  var newCfg = dlg.cfg
  let authIdx = comboSel(dlg.hAuthMode)
  newCfg.backend = if authIdx == 1: "apikey" else: "vertex"
  newCfg.project = getCtrlText(dlg.hProjCombo)
  newCfg.location = getCtrlText(dlg.hLocEdit)
  if newCfg.location.len == 0: newCfg.location = "us-central1"
  newCfg.model = getCtrlText(dlg.hModelEdit)
  if newCfg.model.len == 0:
    newCfg.model = if newCfg.backend == "apikey": "gemini-2.5-flash-native-audio-preview-12-2025" else: "gemini-live-2.5-flash-native-audio"
  newCfg.apiKey = getCtrlText(dlg.hApiKeyEdit)

  let oIdx = comboSel(dlg.hOrgCombo)
  let bIdx = comboSel(dlg.hBillCombo)
  withLock(dlg.dataLock):
    if oIdx > 0 and (oIdx - 1) < dlg.orgs.len:
      newCfg.organizationId = dlg.orgs[oIdx - 1].id
    else:
      newCfg.organizationId = ""
    if bIdx >= 0 and bIdx < dlg.billings.len:
      newCfg.billingAccountId = dlg.billings[bIdx].id
      newCfg.billingAccountName = dlg.billings[bIdx].name

  saveConfig(newCfg)
  var latestAuth: GCloudAuth
  withLock(dlg.dataLock):
    latestAuth = dlg.auth
  if dlg.onSaved != nil:
    dlg.onSaved(newCfg, latestAuth)
  discard DestroyWindow(dlg.hwnd)

proc settingsWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if gDlg == nil:
    return DefWindowProcW(hwnd, msg, wParam, lParam)

  case msg
  of WM_CTLCOLORSTATIC, WM_CTLCOLORDLG:
    let dc = cast[HDC](wParam)
    discard SetTextColor(dc, RGB(214, 224, 245))
    discard SetBkColor(dc, RGB(16, 20, 31))
    return cast[LRESULT](gDlg.hBgBrush)

  of WM_CTLCOLOREDIT, WM_CTLCOLORLISTBOX:
    let dc = cast[HDC](wParam)
    discard SetTextColor(dc, RGB(240, 245, 255))
    discard SetBkColor(dc, RGB(24, 30, 46))
    return cast[LRESULT](gDlg.hEditBrush)

  of WM_SETTINGS_REFRESHED:
    discard EnableWindow(gDlg.hBtnSignIn, 1)
    discard EnableWindow(gDlg.hBtnRefresh, 1)
    discard EnableWindow(gDlg.hBtnRunCmd, 1)
    gDlg.populateCombos()
    return 0

  of WM_SETTINGS_CMD_DONE:
    discard EnableWindow(gDlg.hBtnSignIn, 1)
    discard EnableWindow(gDlg.hBtnRefresh, 1)
    discard EnableWindow(gDlg.hBtnRunCmd, 1)
    var outText = ""
    withLock(gDlg.dataLock):
      outText = gDlg.cmdOutput
    setCtrlText(gDlg.hOutEdit, outText)
    return 0

  of WM_COMMAND:
    let ctrlId = int32(wParam and 0xFFFF)
    let notif = uint32((wParam shr 16) and 0xFFFF)
    case ctrlId
    of IdBtnSignIn:
      gDlg.startWorker(1)
    of IdBtnRefresh:
      gDlg.startWorker(0)
    of IdBtnRunCmd:
      let cmdStr = getCtrlText(gDlg.hCmdEdit)
      withLock(gDlg.dataLock):
        gDlg.pendingCmd = cmdStr
      gDlg.startWorker(2)
    of IdBtnSave:
      gDlg.saveAndClose()
    of IdBtnCancel:
      discard DestroyWindow(hwnd)
    of IdBillCombo, IdProjCombo:
      if notif == CBN_SELCHANGE:
        setCtrlText(gDlg.hCmdEdit, gDlg.buildRecommendedCommand())
    of IdAuthMode:
      if notif == CBN_SELCHANGE:
        let idx = comboSel(gDlg.hAuthMode)
        if idx == 1:
          setCtrlText(gDlg.hModelEdit, "gemini-2.5-flash-native-audio-preview-12-2025")
        else:
          setCtrlText(gDlg.hModelEdit, "gemini-live-2.5-flash-native-audio")
    else:
      discard
    return 0

  of WM_EXITSIZEMOVE:
    gDlg.captureDialogPos()
    return 0

  of WM_CLOSE:
    gDlg.captureDialogPos()
    discard DestroyWindow(hwnd)
    return 0

  of WM_DESTROY:
    if gDlg.workerActive:
      joinThread(gDlg.workerThread)
      gDlg.workerActive = false
    if gDlg.hFont != nil: discard DeleteObject(gDlg.hFont)
    if gDlg.hFontBold != nil: discard DeleteObject(gDlg.hFontBold)
    if gDlg.hBgBrush != nil: discard DeleteObject(gDlg.hBgBrush)
    if gDlg.hEditBrush != nil: discard DeleteObject(gDlg.hEditBrush)
    gDlg.hwnd = nil
    gDlg = nil
    return 0

  else:
    return DefWindowProcW(hwnd, msg, wParam, lParam)

proc openSettingsDialog*(parentHwnd: HWND, monitor: MonitorInfo, cfg: SpacefallConfig,
                         auth: GCloudAuth, hIcon: HICON, onSaved: SettingsSavedCallback,
                         onMoved: SettingsMovedCallback = nil) =
  ## Opens the native Win32 Account, Billing & Setup Dialog, restoring its last saved position.
  if gDlg != nil and gDlg.hwnd != nil:
    discard SetForegroundWindow(gDlg.hwnd)
    return

  let dlg = SettingsDialog(
    parentHwnd: parentHwnd,
    cfg: cfg,
    auth: auth,
    onSaved: onSaved,
    onMoved: onMoved
  )
  initLock(dlg.dataLock)
  dlg.busy.store(false)
  gDlg = dlg

  let hInst = GetModuleHandleW(nil)
  let clsW = toWide(SettingsClassName)
  var wc: WNDCLASSEXW
  zeroMem(addr wc, sizeof(wc))
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.style = CS_HREDRAW or CS_VREDRAW
  wc.lpfnWndProc = settingsWndProc
  wc.hInstance = hInst
  wc.hIcon = hIcon
  wc.hIconSm = hIcon
  wc.hCursor = LoadCursorW(nil, IDC_ARROW)
  dlg.hBgBrush = CreateSolidBrush(RGB(16, 20, 31))
  dlg.hEditBrush = CreateSolidBrush(RGB(24, 30, 46))
  wc.hbrBackground = dlg.hBgBrush
  wc.lpszClassName = addr clsW[0]
  discard RegisterClassExW(addr wc)

  let work = monitor.workArea
  let vx = GetSystemMetrics(SM_XVIRTUALSCREEN)
  let vy = GetSystemMetrics(SM_YVIRTUALSCREEN)
  let vw = GetSystemMetrics(SM_CXVIRTUALSCREEN)
  let vh = GetSystemMetrics(SM_CYVIRTUALSCREEN)
  var x = work.left + max(20'i32, (work.width - DlgWidth) div 2)
  var y = work.top + max(60'i32, (work.height - DlgHeight) div 2)
  if cfg.settingsX != UnsetPos and cfg.settingsY != UnsetPos:
    if cfg.settingsX >= vx - 40 and cfg.settingsX <= vx + vw - 120 and
       cfg.settingsY >= vy - 20 and cfg.settingsY <= vy + vh - 80:
      x = cfg.settingsX
      y = cfg.settingsY
  let titleW = toWide("Spacefall v" & AppVersion & " — Account, Billing & Setup")

  dlg.hwnd = CreateWindowExW(
    WS_EX_TOPMOST or WS_EX_APPWINDOW,
    addr clsW[0],
    addr titleW[0],
    WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_CLIPCHILDREN or WS_VISIBLE,
    x, y, DlgWidth, DlgHeight,
    parentHwnd, nil, hInst, nil
  )
  if dlg.hwnd == nil:
    gDlg = nil
    return

  var darkMode: BOOL = 1
  discard DwmSetWindowAttribute(dlg.hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, addr darkMode, DWORD(sizeof(darkMode)))
  var cornerPref: DWORD = DWMWCP_ROUND
  discard DwmSetWindowAttribute(dlg.hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, addr cornerPref, DWORD(sizeof(cornerPref)))

  let fontW = toWide("Segoe UI")
  dlg.hFont = CreateFontW(-14, 0, 0, 0, FW_NORMAL, 0, 0, 0,
    DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, addr fontW[0])
  dlg.hFontBold = CreateFontW(-15, 0, 0, 0, FW_SEMIBOLD, 0, 0, 0,
    DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, addr fontW[0])

  proc mkCtrl(cls, text: string, style: DWORD, cx, cy, cw, ch: int32, id: int32 = 0, exStyle: DWORD = 0, bold = false): HWND =
    let clsWide = toWide(cls)
    let txtWide = toWide(text)
    result = CreateWindowExW(exStyle, addr clsWide[0], addr txtWide[0], WS_CHILD or WS_VISIBLE or style,
      cx, cy, cw, ch, dlg.hwnd, cast[HMENU](id), hInst, nil)
    if result != nil:
      discard SendMessageW(result, WM_SETFONT, cast[WPARAM](if bold: dlg.hFontBold else: dlg.hFont), 1)

  # Header & Google Sign-In bar
  discard mkCtrl("STATIC", "Google Account && Gemini Live Setup", SS_LEFT, 20, 14, 340, 22, bold = true)
  dlg.hBtnSignIn = mkCtrl("BUTTON", "Sign in with Google", BS_PUSHBUTTON or WS_TABSTOP, 360, 12, 145, 28, IdBtnSignIn)
  dlg.hBtnRefresh = mkCtrl("BUTTON", "Refresh", BS_PUSHBUTTON or WS_TABSTOP, 513, 12, 72, 28, IdBtnRefresh)
  dlg.hStatusLbl = mkCtrl("STATIC", "Checking Google Cloud account...", SS_LEFT, 20, 44, 565, 20, IdStatusLbl)

  # Auth Mode
  discard mkCtrl("STATIC", "Auth Mode:", SS_LEFT, 20, 76, 125, 20)
  dlg.hAuthMode = mkCtrl("COMBOBOX", "", CBS_DROPDOWNLIST or CBS_HASSTRINGS or WS_TABSTOP, 150, 72, 435, 120, IdAuthMode)
  comboAdd(dlg.hAuthMode, "Google Cloud / Vertex AI (gcloud OAuth Account)")
  comboAdd(dlg.hAuthMode, "Gemini Developer API (Paste API Key directly)")
  discard SendMessageW(dlg.hAuthMode, CB_SETCURSEL, WPARAM(if cfg.backend == "apikey": 1 else: 0), 0)

  # Organization
  discard mkCtrl("STATIC", "Organization:", SS_LEFT, 20, 110, 125, 20)
  dlg.hOrgCombo = mkCtrl("COMBOBOX", "", CBS_DROPDOWNLIST or CBS_HASSTRINGS or WS_TABSTOP, 150, 106, 435, 160, IdOrgCombo)

  # Billing Account
  discard mkCtrl("STATIC", "Billing Account:", SS_LEFT, 20, 144, 125, 20)
  dlg.hBillCombo = mkCtrl("COMBOBOX", "", CBS_DROPDOWNLIST or CBS_HASSTRINGS or WS_TABSTOP, 150, 140, 435, 180, IdBillCombo)

  # Project ID + Location
  discard mkCtrl("STATIC", "Project ID:", SS_LEFT, 20, 178, 125, 20)
  dlg.hProjCombo = mkCtrl("COMBOBOX", cfg.project, CBS_DROPDOWN or CBS_HASSTRINGS or WS_TABSTOP or WS_VSCROLL, 150, 174, 275, 200, IdProjCombo)
  discard mkCtrl("STATIC", "Region:", SS_LEFT, 435, 178, 52, 20)
  dlg.hLocEdit = mkCtrl("EDIT", cfg.location, ES_AUTOHSCROLL or WS_TABSTOP or WS_BORDER, 490, 174, 95, 24, IdLocEdit)

  # Model
  discard mkCtrl("STATIC", "Live Model:", SS_LEFT, 20, 212, 125, 20)
  dlg.hModelEdit = mkCtrl("EDIT", cfg.model, ES_AUTOHSCROLL or WS_TABSTOP or WS_BORDER, 150, 208, 435, 24, IdModelEdit)

  # Gemini API Key (optional)
  discard mkCtrl("STATIC", "API Key (Optional):", SS_LEFT, 20, 246, 125, 20)
  dlg.hApiKeyEdit = mkCtrl("EDIT", cfg.apiKey, ES_AUTOHSCROLL or WS_TABSTOP or WS_BORDER, 150, 242, 435, 24, IdApiKeyEdit)

  # Editable Setup / Billing Link Command
  discard mkCtrl("STATIC", "Setup Command (link billing && enable Vertex AI):", SS_LEFT, 20, 282, 440, 20, bold = true)
  dlg.hBtnRunCmd = mkCtrl("BUTTON", "Run Command", BS_PUSHBUTTON or WS_TABSTOP, 475, 278, 110, 26, IdBtnRunCmd)
  dlg.hCmdEdit = mkCtrl("EDIT", "", ES_AUTOHSCROLL or WS_TABSTOP or WS_BORDER, 20, 308, 565, 26, IdCmdEdit)

  # Command Output Box
  dlg.hOutEdit = mkCtrl("EDIT", "Select a Billing Account & Project, optionally click 'Run Command', then 'Save & Apply'.",
    ES_MULTILINE or ES_AUTOVSCROLL or ES_READONLY or WS_VSCROLL or WS_BORDER, 20, 342, 565, 134, IdOutEdit)

  # Save / Cancel footer
  dlg.hBtnSave = mkCtrl("BUTTON", "Save && Apply", BS_DEFPUSHBUTTON or WS_TABSTOP, 385, 488, 110, 32, IdBtnSave)
  dlg.hBtnCancel = mkCtrl("BUTTON", "Cancel", BS_PUSHBUTTON or WS_TABSTOP, 505, 488, 80, 32, IdBtnCancel)

  discard ShowWindow(dlg.hwnd, SW_SHOW)
  discard UpdateWindow(dlg.hwnd)

  # Immediately load orgs, billing accounts, and projects in the background
  dlg.startWorker(0)
