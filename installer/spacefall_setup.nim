## Spacefall Native Windows Installer & Uninstaller (Custom GDI+ Chromeless UI).
## Branding, version, and hero tagline are sourced at compile time from spacefall.yaml via src/brand.nim.
import std/[os, strutils, math]
import ../src/winapi
import ../src/brand

const
  EmbeddedAppExe = staticRead("../spacefall.exe")
  EmbeddedReadme = staticRead("../README.md")
  AppVersion = BrandVersion
  UninstallSubKey = r"Software\Microsoft\Windows\CurrentVersion\Uninstall\Spacefall"
  SetupClassName = "SpacefallCustomGdipInstaller"

  WinW = 540'i32
  WinH = 344'i32
  SW_SHOWNOACTIVATE = 4'i32
  WM_NCLBUTTONDOWN = 0x00A1'u32
  HTCAPTION_VAL = 2'u64
  SM_CXSCREEN_VAL = 0'i32
  SM_CYSCREEN_VAL = 1'i32

  HKEY_CURRENT_USER = cast[HANDLE](0x80000001'u64)
  KEY_WRITE = 0x20006'u32
  REG_SZ = 1'u32
  CLSCTX_INPROC_SERVER = 1'u32
  COINIT_APARTMENTTHREADED = 2'u32
  IdDirEdit = 5001'i32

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
  localApp / "Programs" / BrandName

proc startMenuShortcutPath(): string =
  let appData = getEnv("APPDATA", getHomeDir() / "AppData" / "Roaming")
  appData / "Microsoft" / "Windows" / "Start Menu" / "Programs" / (BrandName & ".lnk")

proc desktopShortcutPath(): string =
  getHomeDir() / "Desktop" / (BrandName & ".lnk")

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
    regSetStr(hKey, "DisplayName", BrandName)
    regSetStr(hKey, "DisplayVersion", AppVersion)
    regSetStr(hKey, "Publisher", BrandName)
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

    let selfExe = getAppFilename()
    let uninstPath = installDir / "uninstall.exe"
    if selfExe.toLowerAscii() != uninstPath.toLowerAscii():
      copyFile(selfExe, uninstPath)

    if mkStartMenu:
      discard createShortcut(startMenuShortcutPath(), exePath, installDir, BrandHeroTagline)
    if mkDesktop:
      discard createShortcut(desktopShortcutPath(), exePath, installDir, BrandHeroTagline)

    registerUninstallEntry(installDir)

    if launchAfter:
      let verbW = toWide("open")
      let exeW = toWide(exePath)
      let dirW = toWide(installDir)
      discard ShellExecuteW(nil, addr verbW[0], addr exeW[0], nil, addr dirW[0], SW_SHOWNORMAL)

    return (true, "Installed " & BrandName & " v" & AppVersion & " successfully.")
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
    return (true, "Uninstalled " & BrandName & " cleanly.")
  except CatchableError as e:
    return (false, "Uninstall failed: " & e.msg)

# ---- Custom GDI+ Chromeless Dark Rounded Installer UI ----

type
  HitId = enum
    hitNone, hitCloseX, hitChkStart, hitChkDesktop, hitChkLaunch,
    hitBtnInstall, hitBtnUninstall, hitBtnClose

  HitBox = object
    id: HitId
    rc: RECT

  SetupUi = ref object
    hwnd: HWND
    hDirEdit: HWND
    hEditFont: HFONT
    hEditBrush: HBRUSH
    gpToken: uint64
    chkStartMenu: bool
    chkDesktop: bool
    chkLaunch: bool
    statusText: string
    statusOk: bool
    statusErr: bool
    hovered: HitId
    boxes: seq[HitBox]
    previewDir: string
    startX, startY: int32
    hasCustomPos: bool
    noActivate: bool

var gSetup: SetupUi

proc addRoundRectPath(path: GpPath, x, y, w, h, r: cfloat) =
  let d = min(r * 2.0'f32, min(w, h))
  discard GdipAddPathArc(path, x, y, d, d, 180.0, 90.0)
  discard GdipAddPathArc(path, x + w - d, y, d, d, 270.0, 90.0)
  discard GdipAddPathArc(path, x + w - d, y + h - d, d, d, 0.0, 90.0)
  discard GdipAddPathArc(path, x, y + h - d, d, d, 90.0, 90.0)
  discard GdipClosePathFigure(path)

proc fillRoundRect(g: GpGraphics, x, y, w, h, r: cfloat, col: uint32) =
  var path: GpPath = nil
  if GdipCreatePath(0, addr path) == 0 and path != nil:
    addRoundRectPath(path, x, y, w, h, r)
    var br: GpSolidFill = nil
    if GdipCreateSolidFill(col, addr br) == 0 and br != nil:
      discard GdipFillPath(g, br, path)
      discard GdipDeleteBrush(br)
    discard GdipDeletePath(path)

proc strokeRoundRect(g: GpGraphics, x, y, w, h, r: cfloat, col: uint32, width: cfloat = 1.0) =
  var path: GpPath = nil
  if GdipCreatePath(0, addr path) == 0 and path != nil:
    addRoundRectPath(path, x, y, w, h, r)
    var pen: GpPen = nil
    if GdipCreatePen1(col, width, UnitPixel, addr pen) == 0 and pen != nil:
      discard GdipDrawPath(g, pen, path)
      discard GdipDeletePen(pen)
    discard GdipDeletePath(path)

proc fillCircle(g: GpGraphics, cx, cy, r: cfloat, col: uint32) =
  var br: GpSolidFill = nil
  if GdipCreateSolidFill(col, addr br) == 0 and br != nil:
    discard GdipFillEllipse(g, br, cx - r, cy - r, r * 2.0, r * 2.0)
    discard GdipDeleteBrush(br)

proc strokeCircle(g: GpGraphics, cx, cy, r: cfloat, col: uint32, width: cfloat = 1.5) =
  var pen: GpPen = nil
  if GdipCreatePen1(col, width, UnitPixel, addr pen) == 0 and pen != nil:
    discard GdipDrawEllipse(g, pen, cx - r, cy - r, r * 2.0, r * 2.0)
    discard GdipDeletePen(pen)

proc drawTextGdip(g: GpGraphics, text: string, x, y, w, h, size: cfloat, col: uint32,
                  bold = false, hAlign = StringAlignmentNear, vAlign = StringAlignmentCenter) =
  if text.len == 0: return
  let fnW = toWide("Segoe UI")
  var fam: GpFontFamily = nil
  if GdipCreateFontFamilyFromName(addr fnW[0], nil, addr fam) != 0 or fam == nil:
    return
  defer: discard GdipDeleteFontFamily(fam)
  let style = if bold: FontStyleBold else: FontStyleRegular
  var fnt: GpFont = nil
  if GdipCreateFont(fam, size, style, UnitPixel, addr fnt) != 0 or fnt == nil:
    return
  defer: discard GdipDeleteFont(fnt)
  var fmt: GpStringFormat = nil
  if GdipCreateStringFormat(0, 0, addr fmt) != 0 or fmt == nil:
    return
  defer: discard GdipDeleteStringFormat(fmt)
  discard GdipSetStringFormatAlign(fmt, hAlign)
  discard GdipSetStringFormatLineAlign(fmt, vAlign)
  discard GdipSetStringFormatTrimming(fmt, StringTrimmingEllipsisCharacter)
  var br: GpSolidFill = nil
  if GdipCreateSolidFill(col, addr br) == 0 and br != nil:
    var rc = RectF(X: x, Y: y, Width: w, Height: h)
    let txtW = toWide(text)
    discard GdipDrawString(g, addr txtW[0], INT(txtW.len - 1), fnt, addr rc, fmt, br)
    discard GdipDeleteBrush(br)

proc drawSpacefallOrb(g: GpGraphics, cx, cy, r: cfloat) =
  # Soft ambient halo
  fillCircle(g, cx, cy, r + 4.0, ARGB(36, 45, 212, 191))
  fillCircle(g, cx, cy, r, ARGB(255, 19, 27, 46))
  strokeCircle(g, cx, cy, r, ARGB(255, 45, 212, 191), 2.0)
  # Inner orbital arc (violet/cyan accent matching Spacefall emblem)
  var arcPen: GpPen = nil
  if GdipCreatePen1(ARGB(235, 167, 139, 250), 1.8'f32, UnitPixel, addr arcPen) == 0 and arcPen != nil:
    let ir = r * 0.62'f32
    discard GdipDrawArc(g, arcPen, cx - ir, cy - ir, ir * 2.0, ir * 2.0, 205.0, 215.0)
    discard GdipDeletePen(arcPen)
  # Bright center core
  fillCircle(g, cx, cy, r * 0.25'f32, ARGB(255, 94, 234, 212))
  fillCircle(g, cx - r * 0.36'f32, cy - r * 0.34'f32, 2.2'f32, ARGB(255, 224, 242, 254))

proc drawTogglePill(g: GpGraphics, rc: RECT, label: string, checked, hovered: bool) =
  let x = cfloat(rc.left)
  let y = cfloat(rc.top)
  let w = cfloat(rc.right - rc.left)
  let h = cfloat(rc.bottom - rc.top)
  let bg =
    if checked:
      if hovered: ARGB(255, 21, 52, 58) else: ARGB(255, 17, 42, 48)
    else:
      if hovered: ARGB(255, 26, 34, 52) else: ARGB(255, 19, 25, 40)
  let border =
    if checked: ARGB(210, 45, 212, 191)
    elif hovered: ARGB(160, 108, 130, 170)
    else: ARGB(110, 58, 72, 106)
  fillRoundRect(g, x, y, w, h, 14.0, bg)
  strokeRoundRect(g, x, y, w, h, 14.0, border, 1.1)

  # Circular check indicator on left
  let cx = x + 16.0
  let cy = y + h * 0.5
  if checked:
    fillCircle(g, cx, cy, 7.0, ARGB(255, 45, 212, 191))
    var pen: GpPen = nil
    if GdipCreatePen1(ARGB(255, 7, 19, 20), 1.9'f32, UnitPixel, addr pen) == 0 and pen != nil:
      discard GdipDrawLine(g, pen, cx - 3.2, cy + 0.2, cx - 0.8, cy + 2.7)
      discard GdipDrawLine(g, pen, cx - 0.8, cy + 2.7, cx + 3.6, cy - 2.6)
      discard GdipDeletePen(pen)
  else:
    strokeCircle(g, cx, cy, 6.5, ARGB(180, 110, 128, 162), 1.4)

  let txtCol = if checked: ARGB(255, 232, 246, 255) else: ARGB(255, 172, 188, 216)
  drawTextGdip(g, label, x + 29.0, y, w - 36.0, h, 12.0, txtCol)

proc drawActionPill(g: GpGraphics, rc: RECT, label: string, primary, hovered: bool) =
  let x = cfloat(rc.left)
  let y = cfloat(rc.top)
  let w = cfloat(rc.right - rc.left)
  let h = cfloat(rc.bottom - rc.top)
  let r = h * 0.5
  if primary:
    let bg = if hovered: ARGB(255, 56, 226, 204) else: ARGB(255, 36, 196, 176)
    fillRoundRect(g, x, y, w, h, r, bg)
    strokeRoundRect(g, x, y, w, h, r, ARGB(140, 153, 246, 228), 1.0)
    drawTextGdip(g, label, x, y, w, h, 13.0, ARGB(255, 5, 20, 20), bold = true, hAlign = StringAlignmentCenter)
  else:
    let bg = if hovered: ARGB(255, 30, 40, 62) else: ARGB(255, 20, 27, 44)
    let brd = if hovered: ARGB(190, 94, 234, 212) else: ARGB(125, 62, 78, 112)
    fillRoundRect(g, x, y, w, h, r, bg)
    strokeRoundRect(g, x, y, w, h, r, brd, 1.1)
    drawTextGdip(g, label, x, y, w, h, 12.5, ARGB(255, 214, 226, 248), bold = false, hAlign = StringAlignmentCenter)

proc buildHitBoxes(ui: SetupUi) =
  ui.boxes = @[
    HitBox(id: hitCloseX, rc: RECT(left: WinW - 44, top: 16, right: WinW - 16, bottom: 44)),
    HitBox(id: hitChkStart, rc: RECT(left: 24, top: 186, right: 262, bottom: 218)),
    HitBox(id: hitChkDesktop, rc: RECT(left: 274, top: 186, right: WinW - 24, bottom: 218)),
    HitBox(id: hitChkLaunch, rc: RECT(left: 24, top: 226, right: 296, bottom: 258)),
    HitBox(id: hitBtnInstall, rc: RECT(left: 24, top: WinH - 54, right: 184, bottom: WinH - 18)),
    HitBox(id: hitBtnUninstall, rc: RECT(left: 196, top: WinH - 54, right: 316, bottom: WinH - 18)),
    HitBox(id: hitBtnClose, rc: RECT(left: WinW - 116, top: WinH - 54, right: WinW - 24, bottom: WinH - 18))
  ]

proc findBox(ui: SetupUi, id: HitId): RECT =
  for b in ui.boxes:
    if b.id == id: return b.rc
  RECT()

proc hitTest(ui: SetupUi, x, y: int32): HitId =
  for b in ui.boxes:
    if x >= b.rc.left and x <= b.rc.right and y >= b.rc.top and y <= b.rc.bottom:
      return b.id
  hitNone

proc getEditText(h: HWND): string =
  let n = GetWindowTextLengthW(h)
  if n <= 0: return ""
  var buf = newSeq[uint16](n + 2)
  let got = GetWindowTextW(h, addr buf[0], n + 1)
  if got > 0: fromWide(buf[0 ..< got]).strip() else: ""

proc paintSetup(ui: SetupUi, hdc: HDC) =
  let memDC = CreateCompatibleDC(hdc)
  let bmp = CreateCompatibleBitmap(hdc, WinW, WinH)
  let oldBmp = SelectObject(memDC, bmp)
  defer:
    discard SelectObject(memDC, oldBmp)
    discard DeleteObject(bmp)
    discard DeleteDC(memDC)

  var g: GpGraphics = nil
  if GdipCreateFromHDC(memDC, addr g) != 0 or g == nil:
    return
  defer: discard GdipDeleteGraphics(g)

  discard GdipSetSmoothingMode(g, SmoothingModeAntiAlias)
  discard GdipSetTextRenderingHint(g, TextRenderingHintClearTypeGridFit)

  # Deep cosmic-slate surface matching Spacefall HUD & website
  discard GdipGraphicsClear(g, ARGB(255, 13, 17, 28))
  # Subtle ambient corner glow behind orb
  fillCircle(g, 48.0, 44.0, 64.0, ARGB(18, 45, 212, 191))
  fillCircle(g, cfloat(WinW - 30), 20.0, 74.0, ARGB(14, 167, 139, 250))

  # Outer rounded glass border
  strokeRoundRect(g, 0.5, 0.5, cfloat(WinW - 1), cfloat(WinH - 1), 16.0, ARGB(175, 58, 76, 114), 1.2)

  # Header: Orbital Emblem + Brand Name + Version Pill + Circular Close Button
  drawSpacefallOrb(g, 44.0, 44.0, 18.0)
  drawTextGdip(g, BrandName, 74.0, 22.0, 140.0, 28.0, 20.0, ARGB(255, 240, 246, 255), bold = true)

  # Version pill badge next to BrandName
  fillRoundRect(g, 176.0, 26.0, 56.0, 20.0, 10.0, ARGB(255, 18, 44, 52))
  strokeRoundRect(g, 176.0, 26.0, 56.0, 20.0, 10.0, ARGB(160, 45, 212, 191), 1.0)
  drawTextGdip(g, "v" & AppVersion, 176.0, 26.0, 56.0, 20.0, 10.5, ARGB(255, 153, 246, 228), bold = true, hAlign = StringAlignmentCenter)

  # Exact Hero Tagline sourced directly from spacefall.yaml (matches website hero!)
  drawTextGdip(g, BrandHeroTaglineLine1, 74.0, 52.0, cfloat(WinW - 124), 20.0, 13.0, ARGB(255, 196, 212, 238), bold = true)
  drawTextGdip(g, BrandHeroTaglineLine2, 74.0, 71.0, cfloat(WinW - 124), 19.0, 12.5, ARGB(255, 140, 160, 194))

  # Circular close (X) button top-right
  let xRc = ui.findBox(hitCloseX)
  let xCx = cfloat(xRc.left + xRc.right) * 0.5
  let xCy = cfloat(xRc.top + xRc.bottom) * 0.5
  let xBg = if ui.hovered == hitCloseX: ARGB(255, 66, 28, 42) else: ARGB(255, 22, 29, 46)
  let xBrd = if ui.hovered == hitCloseX: ARGB(220, 251, 113, 133) else: ARGB(110, 62, 78, 112)
  fillCircle(g, xCx, xCy, 13.0, xBg)
  strokeCircle(g, xCx, xCy, 13.0, xBrd, 1.0)
  drawTextGdip(g, "×", cfloat(xRc.left), cfloat(xRc.top) - 1.0, cfloat(xRc.right - xRc.left), cfloat(xRc.bottom - xRc.top),
    16.0, if ui.hovered == hitCloseX: ARGB(255, 254, 205, 211) else: ARGB(255, 168, 184, 212),
    hAlign = StringAlignmentCenter)

  # Subtle divider
  var divPen: GpPen = nil
  if GdipCreatePen1(ARGB(85, 58, 74, 108), 1.0, UnitPixel, addr divPen) == 0 and divPen != nil:
    discard GdipDrawLine(g, divPen, 24.0, 104.0, cfloat(WinW - 24), 104.0)
    discard GdipDeletePen(divPen)

  # Install folder label + rounded container around borderless Edit control
  drawTextGdip(g, "INSTALL LOCATION", 26.0, 116.0, 180.0, 16.0, 9.5, ARGB(255, 122, 140, 174), bold = true)
  fillRoundRect(g, 24.0, 136.0, cfloat(WinW - 48), 36.0, 12.0, ARGB(255, 19, 25, 40))
  strokeRoundRect(g, 24.0, 136.0, cfloat(WinW - 48), 36.0, 12.0, ARGB(155, 58, 76, 112), 1.1)

  # Custom GDI+ rounded toggle pills
  drawTogglePill(g, ui.findBox(hitChkStart), "Start Menu shortcut", ui.chkStartMenu, ui.hovered == hitChkStart)
  drawTogglePill(g, ui.findBox(hitChkDesktop), "Desktop shortcut", ui.chkDesktop, ui.hovered == hitChkDesktop)
  drawTogglePill(g, ui.findBox(hitChkLaunch), "Launch " & BrandName & " after install", ui.chkLaunch, ui.hovered == hitChkLaunch)

  # Inline status line
  let stCol =
    if ui.statusErr: ARGB(255, 251, 113, 133)
    elif ui.statusOk: ARGB(255, 94, 234, 212)
    else: ARGB(255, 134, 152, 184)
  drawTextGdip(g, ui.statusText, 26.0, 264.0, cfloat(WinW - 52), 20.0, 11.5, stCol)

  # Bottom rounded pill action buttons
  drawActionPill(g, ui.findBox(hitBtnInstall), "Install", primary = true, hovered = (ui.hovered == hitBtnInstall))
  drawActionPill(g, ui.findBox(hitBtnUninstall), "Uninstall", primary = false, hovered = (ui.hovered == hitBtnUninstall))
  drawActionPill(g, ui.findBox(hitBtnClose), "Close", primary = false, hovered = (ui.hovered == hitBtnClose))

  discard BitBlt(hdc, 0, 0, WinW, WinH, memDC, 0, 0, SRCCOPY)

proc setupWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if gSetup == nil:
    return DefWindowProcW(hwnd, msg, wParam, lParam)
  case msg
  of WM_ERASEBKGND:
    return 1
  of WM_PAINT:
    var ps: PAINTSTRUCT
    let hdc = BeginPaint(hwnd, addr ps)
    paintSetup(gSetup, hdc)
    discard EndPaint(hwnd, addr ps)
    return 0
  of WM_CTLCOLOREDIT:
    let dc = cast[HDC](wParam)
    discard SetTextColor(dc, RGB(232, 240, 255))
    discard SetBkColor(dc, RGB(19, 25, 40))
    return cast[LRESULT](gSetup.hEditBrush)
  of WM_MOUSEMOVE:
    let mx = int32(int16(lParam and 0xFFFF))
    let my = int32(int16((lParam shr 16) and 0xFFFF))
    let nh = gSetup.hitTest(mx, my)
    if nh != gSetup.hovered:
      gSetup.hovered = nh
      discard InvalidateRect(hwnd, nil, 0)
    return 0
  of WM_LBUTTONDOWN:
    let mx = int32(int16(lParam and 0xFFFF))
    let my = int32(int16((lParam shr 16) and 0xFFFF))
    let hit = gSetup.hitTest(mx, my)
    case hit
    of hitCloseX, hitBtnClose:
      discard DestroyWindow(hwnd)
    of hitChkStart:
      gSetup.chkStartMenu = not gSetup.chkStartMenu
      discard InvalidateRect(hwnd, nil, 0)
    of hitChkDesktop:
      gSetup.chkDesktop = not gSetup.chkDesktop
      discard InvalidateRect(hwnd, nil, 0)
    of hitChkLaunch:
      gSetup.chkLaunch = not gSetup.chkLaunch
      discard InvalidateRect(hwnd, nil, 0)
    of hitBtnInstall:
      let dir = getEditText(gSetup.hDirEdit)
      let res = doInstall(dir, gSetup.chkStartMenu, gSetup.chkDesktop, gSetup.chkLaunch)
      gSetup.statusText = res.msg
      gSetup.statusOk = res.ok
      gSetup.statusErr = not res.ok
      discard InvalidateRect(hwnd, nil, 0)
      if res.ok and gSetup.chkLaunch:
        Sleep(500)
        discard DestroyWindow(hwnd)
    of hitBtnUninstall:
      let dir = getEditText(gSetup.hDirEdit)
      let res = doUninstall(dir)
      gSetup.statusText = res.msg
      gSetup.statusOk = res.ok
      gSetup.statusErr = not res.ok
      discard InvalidateRect(hwnd, nil, 0)
    of hitNone:
      # Drag the chromeless window from any non-button area
      discard ReleaseCapture()
      discard SendMessageW(hwnd, WM_NCLBUTTONDOWN, WPARAM(HTCAPTION_VAL), 0)
    return 0
  of WM_KEYDOWN:
    if wParam == uint64(VK_ESCAPE):
      discard DestroyWindow(hwnd)
      return 0
    return DefWindowProcW(hwnd, msg, wParam, lParam)
  of WM_CLOSE:
    discard DestroyWindow(hwnd)
    return 0
  of WM_DESTROY:
    PostQuitMessage(0)
    return 0
  else:
    return DefWindowProcW(hwnd, msg, wParam, lParam)

proc runGuiSetup(previewDir: string, startX, startY: int32, hasCustomPos, noActivate: bool) =
  discard SetProcessDPIAware()
  let ui = SetupUi(
    chkStartMenu: true,
    chkDesktop: false,
    chkLaunch: true,
    statusText: "Ready to install.",
    previewDir: previewDir,
    startX: startX,
    startY: startY,
    hasCustomPos: hasCustomPos,
    noActivate: noActivate
  )
  ui.buildHitBoxes()
  gSetup = ui

  var gpIn = GdiplusStartupInput(GdiplusVersion: 1)
  discard GdiplusStartup(addr ui.gpToken, addr gpIn, nil)
  defer:
    if ui.gpToken != 0: GdiplusShutdown(ui.gpToken)

  ui.hEditBrush = CreateSolidBrush(RGB(19, 25, 40))
  let hInst = GetModuleHandleW(nil)
  let clsW = toWide(SetupClassName)
  var wc: WNDCLASSEXW
  zeroMem(addr wc, sizeof(wc))
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.style = CS_HREDRAW or CS_VREDRAW
  wc.lpfnWndProc = setupWndProc
  wc.hInstance = hInst
  wc.hCursor = LoadCursorW(nil, IDC_ARROW)
  wc.lpszClassName = addr clsW[0]
  discard RegisterClassExW(addr wc)

  let wx = if hasCustomPos: startX else: (GetSystemMetrics(SM_CXSCREEN_VAL) - WinW) div 2
  let wy = if hasCustomPos: startY else: (GetSystemMetrics(SM_CYSCREEN_VAL) - WinH) div 2

  let titleW = toWide(BrandName & " Setup")
  let exStyle = if noActivate: (WS_EX_APPWINDOW or WS_EX_NOACTIVATE) else: WS_EX_APPWINDOW
  ui.hwnd = CreateWindowExW(
    exStyle,
    addr clsW[0],
    addr titleW[0],
    WS_POPUP or WS_CLIPCHILDREN,
    wx, wy, WinW, WinH,
    nil, nil, hInst, nil
  )
  if ui.hwnd == nil:
    return

  var darkMode: BOOL = 1
  discard DwmSetWindowAttribute(ui.hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, addr darkMode, DWORD(sizeof(darkMode)))
  var cornerPref: DWORD = DWMWCP_ROUND
  discard DwmSetWindowAttribute(ui.hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, addr cornerPref, DWORD(sizeof(cornerPref)))

  let fontW = toWide("Segoe UI")
  ui.hEditFont = CreateFontW(-14, 0, 0, 0, FW_NORMAL, 0, 0, 0,
    DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, addr fontW[0])

  let initDir = if previewDir.len > 0: previewDir else: defaultInstallDir()
  let editClsW = toWide("EDIT")
  let initDirW = toWide(initDir)
  ui.hDirEdit = CreateWindowExW(
    0, addr editClsW[0], addr initDirW[0],
    WS_CHILD or WS_VISIBLE or ES_AUTOHSCROLL or WS_TABSTOP,
    36, 145, WinW - 72, 20,
    ui.hwnd, cast[HMENU](IdDirEdit), hInst, nil
  )
  if ui.hDirEdit != nil:
    discard SendMessageW(ui.hDirEdit, WM_SETFONT, cast[WPARAM](ui.hEditFont), 1)

  discard ShowWindow(ui.hwnd, if noActivate: SW_SHOWNOACTIVATE else: SW_SHOW)
  discard UpdateWindow(ui.hwnd)

  var msg: MSG
  while GetMessageW(addr msg, nil, 0, 0) > 0:
    discard TranslateMessage(addr msg)
    discard DispatchMessageW(addr msg)

proc main() =
  discard CoInitializeEx(nil, COINIT_APARTMENTTHREADED)
  defer: CoUninitialize()

  var silent = false
  var uninstall = false
  var launchAfter = true
  var targetDir = defaultInstallDir()
  var previewDir = getEnv("SPACEFALL_INSTALL_PREVIEW_DIR", "")
  var startX: int32 = 0
  var startY: int32 = 0
  var hasCustomPos = false
  var noActivate = false

  for i in 1 .. paramCount():
    let a = paramStr(i)
    let low = a.toLowerAscii()
    if low in ["/s", "--silent", "-s"]:
      silent = true
    elif low in ["--uninstall", "/uninstall", "-u"]:
      uninstall = true
    elif low in ["--no-launch"]:
      launchAfter = false
    elif low == "--no-activate":
      noActivate = true
    elif low.startsWith("--dir="):
      targetDir = a[6..^1].strip(chars = {'"', ' '})
    elif low.startsWith("--preview-dir="):
      previewDir = a[14..^1].strip(chars = {'"', ' '})
    elif low.startsWith("--pos="):
      let parts = a[6..^1].split(',')
      if parts.len == 2:
        try:
          startX = int32(parseInt(parts[0]))
          startY = int32(parseInt(parts[1]))
          hasCustomPos = true
        except ValueError:
          discard

  if silent:
    let res =
      if uninstall: doUninstall(targetDir)
      else: doInstall(targetDir, mkStartMenu = true, mkDesktop = false, launchAfter = launchAfter)
    quit(if res.ok: 0 else: 1)

  if uninstall:
    let res = doUninstall(targetDir)
    let msgW = toWide(res.msg)
    let capW = toWide(BrandName & " Uninstall")
    discard MessageBoxW(nil, addr msgW[0], addr capW[0], MB_OK or (if res.ok: MB_ICONINFORMATION else: MB_ICONERROR))
    quit(if res.ok: 0 else: 1)

  runGuiSetup(previewDir, startX, startY, hasCustomPos, noActivate)

when isMainModule:
  main()
