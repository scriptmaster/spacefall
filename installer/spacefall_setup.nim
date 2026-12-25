## 100% Pure-Nim Native Windows Installer & Uninstaller for Spacefall.
## Embeds spacefall.exe + README.md via staticRead, installs to %LOCALAPPDATA%\Programs\Spacefall,
## creates native COM .lnk shortcuts (Start Menu + Desktop), and registers Windows Uninstall entry.
import std/[os, strutils]
import ../src/winapi

const
  EmbeddedAppExe = staticRead("../spacefall.exe")
  EmbeddedReadme = staticRead("../README.md")
  AppVersion = "0.1.0"
  UninstallSubKey = r"Software\Microsoft\Windows\CurrentVersion\Uninstall\Spacefall"
  SetupClassName = "SpacefallInstallerWindow"

  HKEY_CURRENT_USER = cast[HANDLE](0x80000001'u64)
  KEY_WRITE = 0x20006'u32
  REG_SZ = 1'u32
  CLSCTX_INPROC_SERVER = 1'u32
  COINIT_APARTMENTTHREADED = 2'u32

  # {00021401-0000-0000-C000-000000000046}
  CLSID_ShellLink = GUID(
    Data1: 0x00021401'u32, Data2: 0x0000'u16, Data3: 0x0000'u16,
    Data4: [0xC0'u8, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46]
  )
  # {000214F9-0000-0000-C000-000000000046}
  IID_IShellLinkW = GUID(
    Data1: 0x000214F9'u32, Data2: 0x0000'u16, Data3: 0x0000'u16,
    Data4: [0xC0'u8, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46]
  )
  # {0000010b-0000-0000-C000-000000000046}
  IID_IPersistFile = GUID(
    Data1: 0x0000010B'u32, Data2: 0x0000'u16, Data3: 0x0000'u16,
    Data4: [0xC0'u8, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46]
  )

  IdDirEdit = 5001'i32
  IdChkStartMenu = 5002'i32
  IdChkDesktop = 5003'i32
  IdChkLaunch = 5004'i32
  IdStatus = 5005'i32
  IdBtnInstall = 5006'i32
  IdBtnUninstall = 5007'i32
  IdBtnClose = 5008'i32

{.push stdcall.}
type
  IShellLinkWVtbl = object
    QueryInterface: proc(self: pointer, riid: ptr GUID, ppv: ptr pointer): HRESULT {.stdcall.}
    AddRef: proc(self: pointer): ULONG {.stdcall.}
    Release: proc(self: pointer): ULONG {.stdcall.}
    GetPath: pointer
    GetIDList: pointer
    SetIDList: pointer
    GetDescription: pointer
    SetDescription: proc(self: pointer, pszName: PCWSTR): HRESULT {.stdcall.}
    GetWorkingDirectory: pointer
    SetWorkingDirectory: proc(self: pointer, pszDir: PCWSTR): HRESULT {.stdcall.}
    GetArguments: pointer
    SetArguments: proc(self: pointer, pszArgs: PCWSTR): HRESULT {.stdcall.}
    GetHotkey: pointer
    SetHotkey: pointer
    GetShowCmd: pointer
    SetShowCmd: pointer
    GetIconLocation: pointer
    SetIconLocation: proc(self: pointer, pszIconPath: PCWSTR, iIcon: INT): HRESULT {.stdcall.}
    SetRelativePath: pointer
    Resolve: pointer
    SetPath: proc(self: pointer, pszFile: PCWSTR): HRESULT {.stdcall.}

  IShellLinkWObj = object
    lpVtbl: ptr IShellLinkWVtbl

  IPersistFileVtbl = object
    QueryInterface: proc(self: pointer, riid: ptr GUID, ppv: ptr pointer): HRESULT {.stdcall.}
    AddRef: proc(self: pointer): ULONG {.stdcall.}
    Release: proc(self: pointer): ULONG {.stdcall.}
    GetClassID: pointer
    IsDirty: pointer
    Load: pointer
    Save: proc(self: pointer, pszFileName: PCWSTR, fRemember: BOOL): HRESULT {.stdcall.}

  IPersistFileObj = object
    lpVtbl: ptr IPersistFileVtbl

proc CoInitializeEx(pvReserved: pointer, dwCoInit: DWORD): HRESULT {.dynlib: "ole32.dll", importc.}
proc CoUninitialize() {.dynlib: "ole32.dll", importc.}
proc CoCreateInstance(rclsid: ptr GUID, pUnkOuter: pointer, dwClsContext: DWORD,
  riid: ptr GUID, ppv: ptr pointer): HRESULT {.dynlib: "ole32.dll", importc.}

proc RegCreateKeyExW(hKey: HANDLE, lpSubKey: PCWSTR, Reserved: DWORD, lpClass: PCWSTR,
  dwOptions, samDesired: DWORD, lpSecurityAttributes: pointer, phkResult: ptr HANDLE,
  lpdwDisposition: ptr DWORD): LONG {.dynlib: "advapi32.dll", importc.}
proc RegSetValueExW(hKey: HANDLE, lpValueName: PCWSTR, Reserved: DWORD, dwType: DWORD,
  lpData: pointer, cbData: DWORD): LONG {.dynlib: "advapi32.dll", importc.}
proc RegCloseKey(hKey: HANDLE): LONG {.dynlib: "advapi32.dll", importc.}
proc RegDeleteTreeW(hKey: HANDLE, lpSubKey: PCWSTR): LONG {.dynlib: "advapi32.dll", importc.}
{.pop.}

proc defaultInstallDir(): string =
  let localApp = getEnv("LOCALAPPDATA", getHomeDir() / "AppData" / "Local")
  localApp / "Programs" / "Spacefall"

proc startMenuShortcutPath(): string =
  let appData = getEnv("APPDATA", getHomeDir() / "AppData" / "Roaming")
  appData / "Microsoft" / "Windows" / "Start Menu" / "Programs" / "Spacefall.lnk"

proc desktopShortcutPath(): string =
  getHomeDir() / "Desktop" / "Spacefall.lnk"

proc createShortcut(lnkPath, targetExe, workDir, desc: string): bool =
  var psl: pointer = nil
  var clsid = CLSID_ShellLink
  var iidLink = IID_IShellLinkW
  if CoCreateInstance(addr clsid, nil, CLSCTX_INPROC_SERVER, addr iidLink, addr psl) != 0 or psl == nil:
    return false
  let sl = cast[ptr IShellLinkWObj](psl)
  defer: discard sl.lpVtbl.Release(psl)

  let tgtW = toWide(targetExe)
  let dirW = toWide(workDir)
  let descW = toWide(desc)
  discard sl.lpVtbl.SetPath(psl, addr tgtW[0])
  discard sl.lpVtbl.SetWorkingDirectory(psl, addr dirW[0])
  discard sl.lpVtbl.SetDescription(psl, addr descW[0])
  discard sl.lpVtbl.SetIconLocation(psl, addr tgtW[0], 0)

  var ppf: pointer = nil
  var iidPf = IID_IPersistFile
  if sl.lpVtbl.QueryInterface(psl, addr iidPf, addr ppf) != 0 or ppf == nil:
    return false
  let pf = cast[ptr IPersistFileObj](ppf)
  defer: discard pf.lpVtbl.Release(ppf)

  let lnkW = toWide(lnkPath)
  result = pf.lpVtbl.Save(ppf, addr lnkW[0], 1) == 0

proc regSetStr(hKey: HANDLE, name, val: string) =
  let nW = toWide(name)
  let vW = toWide(val)
  discard RegSetValueExW(hKey, addr nW[0], 0, REG_SZ, unsafeAddr vW[0], DWORD(vW.len * 2))

proc registerUninstallEntry(installDir: string) =
  let subW = toWide(UninstallSubKey)
  var hKey: HANDLE = nil
  if RegCreateKeyExW(HKEY_CURRENT_USER, addr subW[0], 0, nil, 0, KEY_WRITE, nil, addr hKey, nil) == 0 and hKey != nil:
    regSetStr(hKey, "DisplayName", "Spacefall")
    regSetStr(hKey, "DisplayVersion", AppVersion)
    regSetStr(hKey, "Publisher", "Spacefall")
    regSetStr(hKey, "InstallLocation", installDir)
    regSetStr(hKey, "DisplayIcon", installDir / "spacefall.exe")
    regSetStr(hKey, "UninstallString", "\"" & (installDir / "uninstall.exe") & "\" --uninstall")
    discard RegCloseKey(hKey)

proc doInstall(installDir: string, mkStartMenu, mkDesktop, launchAfter: bool): tuple[ok: bool, msg: string] =
  try:
    createDir(installDir)
    let exePath = installDir / "spacefall.exe"
    writeFile(exePath, EmbeddedAppExe)
    writeFile(installDir / "README.md", EmbeddedReadme)

    # Copy this installer as uninstall.exe for Apps & Features support
    let selfExe = getAppFilename()
    let uninstPath = installDir / "uninstall.exe"
    if selfExe.toLowerAscii() != uninstPath.toLowerAscii():
      copyFile(selfExe, uninstPath)

    if mkStartMenu:
      discard createShortcut(startMenuShortcutPath(), exePath, installDir, "Spacefall — Gemini Live Desktop Agent")
    if mkDesktop:
      discard createShortcut(desktopShortcutPath(), exePath, installDir, "Spacefall — Gemini Live Desktop Agent")

    registerUninstallEntry(installDir)

    if launchAfter:
      let verbW = toWide("open")
      let exeW = toWide(exePath)
      let dirW = toWide(installDir)
      discard ShellExecuteW(nil, addr verbW[0], addr exeW[0], nil, addr dirW[0], SW_SHOWNORMAL)

    return (true, "Installed Spacefall v" & AppVersion & " to " & installDir)
  except CatchableError as e:
    return (false, "Install failed: " & e.msg)

proc doUninstall(installDir: string): tuple[ok: bool, msg: string] =
  try:
    let sm = startMenuShortcutPath()
    if fileExists(sm): removeFile(sm)
    let dk = desktopShortcutPath()
    if fileExists(dk): removeFile(dk)
    let exePath = installDir / "spacefall.exe"
    if fileExists(exePath): removeFile(exePath)
    let readmePath = installDir / "README.md"
    if fileExists(readmePath): removeFile(readmePath)
    let subW = toWide(UninstallSubKey)
    discard RegDeleteTreeW(HKEY_CURRENT_USER, addr subW[0])
    return (true, "Uninstalled Spacefall from " & installDir & " (settings kept in spacefall.ini if present).")
  except CatchableError as e:
    return (false, "Uninstall failed: " & e.msg)

# ---- Minimal Dark Native Win32 Setup GUI ----

type
  SetupUi = ref object
    hwnd: HWND
    hDirEdit: HWND
    hChkStartMenu: HWND
    hChkDesktop: HWND
    hChkLaunch: HWND
    hStatus: HWND
    hFont: HFONT
    hFontBold: HFONT
    hBgBrush: HBRUSH
    hEditBrush: HBRUSH

var gSetup: SetupUi

proc getText(h: HWND): string =
  let n = GetWindowTextLengthW(h)
  if n <= 0: return ""
  var buf = newSeq[uint16](n + 2)
  let got = GetWindowTextW(h, addr buf[0], n + 1)
  if got > 0: fromWide(buf[0 ..< got]).strip() else: ""

proc isChecked(h: HWND): bool =
  SendMessageW(h, BM_GETCHECK, 0, 0) == int64(BST_CHECKED)

proc setupWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if gSetup == nil:
    return DefWindowProcW(hwnd, msg, wParam, lParam)
  case msg
  of WM_CTLCOLORSTATIC, WM_CTLCOLORDLG, WM_CTLCOLORBTN:
    let dc = cast[HDC](wParam)
    discard SetTextColor(dc, RGB(220, 230, 248))
    discard SetBkColor(dc, RGB(14, 18, 28))
    return cast[LRESULT](gSetup.hBgBrush)
  of WM_CTLCOLOREDIT:
    let dc = cast[HDC](wParam)
    discard SetTextColor(dc, RGB(240, 245, 255))
    discard SetBkColor(dc, RGB(24, 30, 46))
    return cast[LRESULT](gSetup.hEditBrush)
  of WM_COMMAND:
    let id = int32(wParam and 0xFFFF)
    case id
    of IdBtnInstall:
      let dir = getText(gSetup.hDirEdit)
      let res = doInstall(dir, isChecked(gSetup.hChkStartMenu), isChecked(gSetup.hChkDesktop), isChecked(gSetup.hChkLaunch))
      let msgW = toWide(res.msg)
      discard SetWindowTextW(gSetup.hStatus, addr msgW[0])
      if res.ok:
        let capW = toWide("Spacefall Setup")
        discard MessageBoxW(hwnd, addr msgW[0], addr capW[0], MB_OK or MB_ICONINFORMATION)
        discard DestroyWindow(hwnd)
    of IdBtnUninstall:
      let dir = getText(gSetup.hDirEdit)
      let res = doUninstall(dir)
      let msgW = toWide(res.msg)
      discard SetWindowTextW(gSetup.hStatus, addr msgW[0])
      let capW = toWide("Spacefall Uninstall")
      discard MessageBoxW(hwnd, addr msgW[0], addr capW[0], MB_OK or MB_ICONINFORMATION)
    of IdBtnClose:
      discard DestroyWindow(hwnd)
    else:
      discard
    return 0
  of WM_CLOSE:
    discard DestroyWindow(hwnd)
    return 0
  of WM_DESTROY:
    PostQuitMessage(0)
    return 0
  else:
    return DefWindowProcW(hwnd, msg, wParam, lParam)

proc runGuiSetup() =
  discard SetProcessDPIAware()
  let ui = SetupUi()
  gSetup = ui
  ui.hBgBrush = CreateSolidBrush(RGB(14, 18, 28))
  ui.hEditBrush = CreateSolidBrush(RGB(24, 30, 46))

  let hInst = GetModuleHandleW(nil)
  let clsW = toWide(SetupClassName)
  var wc: WNDCLASSEXW
  zeroMem(addr wc, sizeof(wc))
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.style = CS_HREDRAW or CS_VREDRAW
  wc.lpfnWndProc = setupWndProc
  wc.hInstance = hInst
  wc.hCursor = LoadCursorW(nil, IDC_ARROW)
  wc.hbrBackground = ui.hBgBrush
  wc.lpszClassName = addr clsW[0]
  discard RegisterClassExW(addr wc)

  let w = 500'i32
  let h = 290'i32
  let titleW = toWide("Spacefall v" & AppVersion & " — Windows Installer")
  ui.hwnd = CreateWindowExW(
    WS_EX_APPWINDOW,
    addr clsW[0],
    addr titleW[0],
    WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_CLIPCHILDREN or WS_VISIBLE,
    300, 220, w, h,
    nil, nil, hInst, nil
  )
  if ui.hwnd == nil:
    return

  var darkMode: BOOL = 1
  discard DwmSetWindowAttribute(ui.hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, addr darkMode, DWORD(sizeof(darkMode)))
  var cornerPref: DWORD = DWMWCP_ROUND
  discard DwmSetWindowAttribute(ui.hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, addr cornerPref, DWORD(sizeof(cornerPref)))

  let fontW = toWide("Segoe UI")
  ui.hFont = CreateFontW(-14, 0, 0, 0, FW_NORMAL, 0, 0, 0,
    DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, addr fontW[0])
  ui.hFontBold = CreateFontW(-17, 0, 0, 0, FW_SEMIBOLD, 0, 0, 0,
    DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, addr fontW[0])

  proc mk(cls, txt: string, style: DWORD, cx, cy, cw, ch: int32, id: int32 = 0, bold = false): HWND =
    let clsWide = toWide(cls)
    let txtWide = toWide(txt)
    result = CreateWindowExW(0, addr clsWide[0], addr txtWide[0], WS_CHILD or WS_VISIBLE or style,
      cx, cy, cw, ch, ui.hwnd, cast[HMENU](id), hInst, nil)
    if result != nil:
      discard SendMessageW(result, WM_SETFONT, cast[WPARAM](if bold: ui.hFontBold else: ui.hFont), 1)

  discard mk("STATIC", "Spacefall v" & AppVersion, SS_LEFT, 22, 16, 440, 26, bold = true)
  discard mk("STATIC", "Minimal chromeless Gemini Live voice & desktop agent (pure Nim + Win32).", SS_LEFT, 22, 44, 440, 20)
  discard mk("STATIC", "Install folder:", SS_LEFT, 22, 76, 120, 20)
  ui.hDirEdit = mk("EDIT", defaultInstallDir(), ES_AUTOHSCROLL or WS_TABSTOP or WS_BORDER, 22, 98, 440, 26, IdDirEdit)

  ui.hChkStartMenu = mk("BUTTON", "Create Start Menu shortcut", BS_AUTOCHECKBOX or WS_TABSTOP, 22, 136, 220, 22, IdChkStartMenu)
  ui.hChkDesktop = mk("BUTTON", "Create Desktop shortcut", BS_AUTOCHECKBOX or WS_TABSTOP, 250, 136, 200, 22, IdChkDesktop)
  ui.hChkLaunch = mk("BUTTON", "Launch Spacefall after installation", BS_AUTOCHECKBOX or WS_TABSTOP, 22, 164, 280, 22, IdChkLaunch)
  discard SendMessageW(ui.hChkStartMenu, BM_SETCHECK, BST_CHECKED, 0)
  discard SendMessageW(ui.hChkLaunch, BM_SETCHECK, BST_CHECKED, 0)

  ui.hStatus = mk("STATIC", "Ready to install.", SS_LEFT, 22, 194, 440, 20, IdStatus)

  discard mk("BUTTON", "Install", BS_DEFPUSHBUTTON or WS_TABSTOP, 22, 220, 120, 32, IdBtnInstall)
  discard mk("BUTTON", "Uninstall", BS_PUSHBUTTON or WS_TABSTOP, 152, 220, 100, 32, IdBtnUninstall)
  discard mk("BUTTON", "Close", BS_PUSHBUTTON or WS_TABSTOP, 382, 220, 80, 32, IdBtnClose)

  discard ShowWindow(ui.hwnd, SW_SHOW)
  discard UpdateWindow(ui.hwnd)

  var msg: MSG
  while GetMessageW(addr msg, nil, 0, 0) > 0:
    discard TranslateMessage(addr msg)
    discard DispatchMessageW(addr msg)

  discard DeleteObject(ui.hFont)
  discard DeleteObject(ui.hFontBold)
  discard DeleteObject(ui.hBgBrush)
  discard DeleteObject(ui.hEditBrush)

proc main() =
  discard CoInitializeEx(nil, COINIT_APARTMENTTHREADED)
  defer: CoUninitialize()

  var silent = false
  var uninstall = false
  var customDir = ""
  for i in 1 .. paramCount():
    let a = paramStr(i).toLowerAscii()
    if a == "--silent" or a == "/s":
      silent = true
    elif a == "--uninstall" or a == "/u":
      uninstall = true
    elif a.startsWith("--dir="):
      customDir = paramStr(i)[6 .. ^1]

  let targetDir = if customDir.len > 0: customDir else: defaultInstallDir()
  if uninstall:
    let res = doUninstall(targetDir)
    if not silent:
      let msgW = toWide(res.msg)
      let capW = toWide("Spacefall Uninstall")
      discard MessageBoxW(nil, addr msgW[0], addr capW[0], MB_OK or MB_ICONINFORMATION)
  elif silent:
    discard doInstall(targetDir, mkStartMenu = true, mkDesktop = false, launchAfter = false)
  else:
    runGuiSetup()

when isMainModule:
  main()
