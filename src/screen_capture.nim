## Pure Nim Win32 multi-monitor enumeration (with hardware ID & EDID friendly names)
## and GDI/GDI+ screen capture to JPEG.
import std/[strutils, tables]
import winapi

type
  MonitorInfo* = object
    index*: int
    name*: string          ## GDI device name, e.g. \\.\DISPLAY6
    hardwareId*: string    ## PnP/EDID monitor code, e.g. LEN67DD, AUOED8F
    friendlyName*: string  ## EDID friendly monitor name from DisplayConfig, e.g. LEN P27h-20
    deviceId*: string      ## Full Windows monitor DeviceID / interface path
    displayName*: string   ## Combined full human-readable name
    isPrimary*: bool
    bounds*: RECT
    workArea*: RECT

  DisplayConfigName = object
    friendlyName: string
    devicePath: string
    hardwareId: string

  EnumCtx = object
    monitors: seq[MonitorInfo]

proc extractHardwareId(deviceId: string): string =
  ## Extracts monitor PnP hardware ID (e.g. LEN67DD, AUOED8F) from
  ## `MONITOR\LEN67DD\{...}` or `\\?\DISPLAY#AUOED8F#...`.
  let up = deviceId.toUpperAscii()
  if up.startsWith("MONITOR\\"):
    let rest = deviceId[8 .. ^1]
    let slash = rest.find('\\')
    if slash > 0:
      return rest[0 ..< slash].strip()
    return rest.strip()
  let dispIdx = up.find("DISPLAY#")
  if dispIdx >= 0:
    let rest = deviceId[dispIdx + 8 .. ^1]
    let hashIdx = rest.find('#')
    if hashIdx > 0:
      return rest[0 ..< hashIdx].strip()
    return rest.strip()
  return ""

proc queryDisplayConfigNames(): Table[string, DisplayConfigName] =
  ## Queries active Win32 DisplayConfig paths to map GDI names (\\.\DISPLAY1)
  ## to EDID friendly names and monitor device paths.
  result = initTable[string, DisplayConfigName]()
  var numPaths: uint32 = 0
  var numModes: uint32 = 0
  if GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, addr numPaths, addr numModes) != 0:
    return
  if numPaths == 0 or numModes == 0:
    return

  var paths = newSeq[DISPLAYCONFIG_PATH_INFO](numPaths)
  var modes = newSeq[DISPLAYCONFIG_MODE_INFO](numModes)
  if QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, addr numPaths, addr paths[0],
                        addr numModes, addr modes[0], nil) != 0:
    return

  for i in 0 ..< int(numPaths):
    var srcName: DISPLAYCONFIG_SOURCE_DEVICE_NAME
    zeroMem(addr srcName, sizeof(srcName))
    srcName.header.`type` = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME
    srcName.header.size = uint32(sizeof(DISPLAYCONFIG_SOURCE_DEVICE_NAME))
    srcName.header.adapterId = paths[i].sourceInfo.adapterId
    srcName.header.id = paths[i].sourceInfo.id
    if DisplayConfigGetDeviceInfo(addr srcName) != 0:
      continue
    let gdiName = fromWide(srcName.viewGdiDeviceName).strip()
    if gdiName.len == 0:
      continue

    var tgtName: DISPLAYCONFIG_TARGET_DEVICE_NAME
    zeroMem(addr tgtName, sizeof(tgtName))
    tgtName.header.`type` = DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME
    tgtName.header.size = uint32(sizeof(DISPLAYCONFIG_TARGET_DEVICE_NAME))
    tgtName.header.adapterId = paths[i].targetInfo.adapterId
    tgtName.header.id = paths[i].targetInfo.id
    if DisplayConfigGetDeviceInfo(addr tgtName) == 0:
      let friendly = fromWide(tgtName.monitorFriendlyDeviceName).strip()
      let devPath = fromWide(tgtName.monitorDevicePath).strip()
      result[gdiName] = DisplayConfigName(
        friendlyName: friendly,
        devicePath: devPath,
        hardwareId: extractHardwareId(devPath)
      )

proc enrichMonitorNames(m: var MonitorInfo, cfgMap: Table[string, DisplayConfigName]) =
  # 1. EnumDisplayDevicesW for PnP DeviceID (MONITOR\LEN67DD\{...} / \\?\DISPLAY#AUOED8F#...)
  let devW = toWide(m.name)
  var dd: DISPLAY_DEVICEW
  zeroMem(addr dd, sizeof(dd))
  dd.cb = DWORD(sizeof(DISPLAY_DEVICEW))
  if EnumDisplayDevicesW(addr devW[0], 0, addr dd, 0) != 0:
    let devId = fromWide(dd.DeviceID).strip()
    if devId.len > 0:
      m.deviceId = devId
      m.hardwareId = extractHardwareId(devId)

  # 2. DisplayConfigGetDeviceInfo for EDID friendly name & fallback hardware ID
  if cfgMap.hasKey(m.name):
    let dc = cfgMap[m.name]
    if dc.friendlyName.len > 0:
      m.friendlyName = dc.friendlyName
    if m.hardwareId.len == 0 and dc.hardwareId.len > 0:
      m.hardwareId = dc.hardwareId
    if m.deviceId.len == 0 and dc.devicePath.len > 0:
      m.deviceId = dc.devicePath

  # 3. Compose full display name (e.g., "LEN67DD — ThinkVision ..." or "AUOED8F")
  if m.hardwareId.len > 0 and m.friendlyName.len > 0 and
     m.friendlyName.toLowerAscii() != m.hardwareId.toLowerAscii():
    m.displayName = m.hardwareId & " (" & m.friendlyName & ")"
  elif m.hardwareId.len > 0:
    m.displayName = m.hardwareId
  elif m.friendlyName.len > 0:
    m.displayName = m.friendlyName
  else:
    m.displayName = m.name

proc monitorEnumCb(hMon: HMONITOR, hdcMon: HDC, lprcMon: ptr RECT, dwData: LPARAM): BOOL {.stdcall.} =
  var ctx = cast[ptr EnumCtx](dwData)
  var mi: MONITORINFOEXW
  mi.cbSize = DWORD(sizeof(MONITORINFOEXW))
  if GetMonitorInfoW(hMon, addr mi) != 0:
    let info = MonitorInfo(
      index: ctx.monitors.len,
      name: fromWide(mi.szDevice),
      isPrimary: (mi.dwFlags and MONITORINFOF_PRIMARY) != 0,
      bounds: mi.rcMonitor,
      workArea: mi.rcWork
    )
    ctx.monitors.add(info)
  return 1

proc enumerateMonitors*(): seq[MonitorInfo] =
  var ctx: EnumCtx
  discard EnumDisplayMonitors(nil, nil, monitorEnumCb, cast[LPARAM](addr ctx))
  let cfgMap = queryDisplayConfigNames()
  for i in 0 ..< ctx.monitors.len:
    enrichMonitorNames(ctx.monitors[i], cfgMap)
  return ctx.monitors

proc getPrimaryMonitor*(monitors: seq[MonitorInfo]): MonitorInfo =
  for m in monitors:
    if m.isPrimary:
      return m
  if monitors.len > 0:
    return monitors[0]
  return MonitorInfo(
    index: 0,
    name: "DISPLAY",
    hardwareId: "DISPLAY",
    displayName: "DISPLAY",
    isPrimary: true,
    bounds: RECT(left: 0, top: 0, right: 1920, bottom: 1080),
    workArea: RECT(left: 0, top: 0, right: 1920, bottom: 1040)
  )

proc getSecondaryMonitor*(monitors: seq[MonitorInfo]): MonitorInfo =
  ## Returns the first non-primary monitor (the second monitor).
  ## Falls back to the primary monitor if only one display is attached.
  for m in monitors:
    if not m.isPrimary:
      return m
  return getPrimaryMonitor(monitors)

proc width*(r: RECT): int32 {.inline.} = r.right - r.left
proc height*(r: RECT): int32 {.inline.} = r.bottom - r.top

proc computeActionRoi*(monRect: RECT, px, py: int32, halfW = 240'i32, halfH = 160'i32): RECT =
  ## Computes a focused rectangular ROI centered around an action point (px, py),
  ## clamped cleanly inside `monRect` for formal post-click visual verification.
  let maxW = max(64'i32, min(halfW * 2, monRect.width))
  let maxH = max(64'i32, min(halfH * 2, monRect.height))
  let l = clamp(px - maxW div 2, monRect.left, max(monRect.left, monRect.right - maxW))
  let t = clamp(py - maxH div 2, monRect.top, max(monRect.top, monRect.bottom - maxH))
  RECT(left: l, top: t, right: l + maxW, bottom: t + maxH)

proc clampRectToMonitor*(rc, monRect: RECT): RECT =
  ## Clamps a window rect inside `monRect` for keystroke/typing window-ROI verification.
  let l = max(rc.left, monRect.left)
  let t = max(rc.top, monRect.top)
  let r = min(rc.right, monRect.right)
  let b = min(rc.bottom, monRect.bottom)
  if r - l >= 64 and b - t >= 64:
    RECT(left: l, top: t, right: r, bottom: b)
  else:
    monRect

proc captureRectQuickHash*(rc: RECT): uint64 =
  ## Fast FNV-1a pixel-sample hash of `rc` for formal before/after screen verification
  ## (detects whether a click, keystroke, or focus change visibly altered the watched screen).
  let srcW = rc.width
  let srcH = rc.height
  if srcW <= 0 or srcH <= 0: return 0'u64

  let hScreenDC = GetDC(nil)
  if hScreenDC == nil: return 0'u64
  defer: discard ReleaseDC(nil, hScreenDC)

  let hMemDC = CreateCompatibleDC(hScreenDC)
  if hMemDC == nil: return 0'u64
  defer: discard DeleteDC(hMemDC)

  var bmi: BITMAPINFO
  zeroMem(addr bmi, sizeof(bmi))
  bmi.bmiHeader.biSize = DWORD(sizeof(BITMAPINFOHEADER))
  bmi.bmiHeader.biWidth = srcW
  bmi.bmiHeader.biHeight = -srcH
  bmi.bmiHeader.biPlanes = 1
  bmi.bmiHeader.biBitCount = 32
  bmi.bmiHeader.biCompression = BI_RGB

  var bits: pointer = nil
  let hBmp = CreateDIBSection(hScreenDC, addr bmi, DIB_RGB_COLORS, addr bits, nil, 0)
  if hBmp == nil or bits == nil: return 0'u64
  defer: discard DeleteObject(hBmp)

  let hOld = SelectObject(hMemDC, hBmp)
  discard BitBlt(hMemDC, 0, 0, srcW, srcH, hScreenDC, rc.left, rc.top, SRCCOPY)
  discard SelectObject(hMemDC, hOld)

  let pix = cast[ptr UncheckedArray[uint32]](bits)
  let total = int(srcW) * int(srcH)
  let stride = max(1, total div 4096)
  var h: uint64 = 14695981039346656037'u64
  var i = 0
  while i < total:
    h = (h xor uint64(pix[i] and 0x00FFFFFF'u32)) * 1099511628211'u64
    i += stride
  return h

proc captureRectToJpeg*(rc: RECT, maxWidth = 1280, quality = 65): seq[byte] =
  ## Captures `rc` (in virtual desktop coordinates), scales to fit `maxWidth`,
  ## and encodes to JPEG bytes purely via Win32 GDI + GDI+ + COM IStream.
  let srcW = rc.width
  let srcH = rc.height
  if srcW <= 0 or srcH <= 0:
    return @[]

  let hScreenDC = GetDC(nil)
  if hScreenDC == nil:
    return @[]
  defer: discard ReleaseDC(nil, hScreenDC)

  let hMemDC = CreateCompatibleDC(hScreenDC)
  if hMemDC == nil:
    return @[]
  defer: discard DeleteDC(hMemDC)

  let hBmp = CreateCompatibleBitmap(hScreenDC, srcW, srcH)
  if hBmp == nil:
    return @[]
  defer: discard DeleteObject(hBmp)

  let hOld = SelectObject(hMemDC, hBmp)
  discard BitBlt(hMemDC, 0, 0, srcW, srcH, hScreenDC, rc.left, rc.top, SRCCOPY or CAPTUREBLT)
  discard SelectObject(hMemDC, hOld)

  var gpSrc: GpBitmap = nil
  if GdipCreateBitmapFromHBITMAP(hBmp, nil, addr gpSrc) != 0 or gpSrc == nil:
    return @[]
  defer: discard GdipDisposeImage(gpSrc)

  var targetImg: GpImage = gpSrc
  var gpScaled: GpBitmap = nil
  defer:
    if gpScaled != nil:
      discard GdipDisposeImage(gpScaled)

  if srcW > maxWidth and maxWidth > 0:
    let dstW = int32(maxWidth)
    let dstH = max(1'i32, int32((int64(srcH) * int64(dstW)) div int64(srcW)))
    if GdipCreateBitmapFromScan0(dstW, dstH, 0, PixelFormat32bppARGB, nil, addr gpScaled) == 0 and gpScaled != nil:
      var g: GpGraphics = nil
      if GdipGetImageGraphicsContext(gpScaled, addr g) == 0 and g != nil:
        discard GdipSetInterpolationMode(g, InterpolationModeHighQualityBilinear)
        discard GdipDrawImageRectI(g, gpSrc, 0, 0, dstW, dstH)
        discard GdipDeleteGraphics(g)
        targetImg = gpScaled

  var pStream: IStream = nil
  if CreateStreamOnHGlobal(nil, 1, addr pStream) != 0 or pStream == nil:
    return @[]
  let streamObj = cast[ptr IStreamObj](pStream)
  defer:
    discard streamObj.lpVtbl.Release(pStream)

  var qVal: ULONG = ULONG(clamp(quality, 10, 100))
  var encParams: EncoderParameters
  encParams.Count = 1
  encParams.Parameter[0].Guid = ENCODER_QUALITY
  encParams.Parameter[0].NumberOfValues = 1
  encParams.Parameter[0].Type = EncoderParameterValueTypeLong
  encParams.Parameter[0].Value = addr qVal

  var clsid = CLSID_JPEG_ENCODER
  if GdipSaveImageToStream(targetImg, pStream, addr clsid, addr encParams) != 0:
    return @[]

  var hMem: HGLOBAL = nil
  if GetHGlobalFromStream(pStream, addr hMem) != 0 or hMem == nil:
    return @[]

  var stat: STATSTG
  var dataLen: int = 0
  if streamObj.lpVtbl.Stat(pStream, addr stat, 1) == 0:
    dataLen = int(stat.cbSize)
  else:
    dataLen = int(GlobalSize(hMem))

  if dataLen <= 0:
    return @[]

  let pData = GlobalLock(hMem)
  if pData == nil:
    return @[]
  defer: discard GlobalUnlock(hMem)

  result = newSeq[byte](dataLen)
  copyMem(addr result[0], pData, dataLen)
