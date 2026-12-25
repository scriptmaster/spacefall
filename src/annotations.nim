## Pure Nim Skydive-style transparent desktop annotation overlay (per-pixel alpha via UpdateLayeredWindow + GDI+).
## Allows Gemini Live to draw glowing boxes, arrows, circles, and floating text callouts directly on the watched monitor.
import std/[locks, math, strutils, times]
import winapi, screen_capture

const
  AnnotOverlayClassName = "SpacefallAnnotationOverlay"
  TimerAnnotId = 41'u64
  WM_ANNOT_REFRESH* = WM_USER + 41

type
  AnnotKind* = enum
    akBox
    akArrow
    akText
    akCircle
    akCursor

  AnnotItem* = object
    kind*: AnnotKind
    x1*, y1*, x2*, y2*: float   ## Normalized 0..1000 coordinates on watched monitor
    radius*: float              ## Normalized 0..1000 (for akCircle)
    text*: string
    color*: uint32              ## ARGB
    expiresAtMs*: int64

  PointF {.bycopy.} = object
    x: cfloat
    y: cfloat

  AnnotationManager* = ref object
    hwnd*: HWND
    monRect*: RECT
    lock*: Lock
    items*: seq[AnnotItem]
    debugRoiActive*: bool
    debugRoiRect*: RECT
    debugRoiLabel*: string
    debugRoiExpiresMs*: int64

var gAnnot*: AnnotationManager

proc annotNowMs(): int64 {.inline.} =
  int64(epochTime() * 1000.0)

proc parseAnnotColor*(name: string): uint32 =
  case name.strip().toLowerAscii()
  of "red", "rose", "danger": ARGB(255, 251, 72, 98)
  of "amber", "orange", "yellow": ARGB(255, 251, 168, 48)
  of "violet", "purple": ARGB(255, 167, 139, 250)
  of "blue", "sky", "cyan": ARGB(255, 56, 189, 248)
  of "green", "emerald": ARGB(255, 52, 211, 153)
  of "white": ARGB(255, 244, 248, 255)
  else: ARGB(255, 45, 212, 191) # Default luminous Spacefall teal

# ---- GDI+ Per-Pixel Alpha Drawing Helpers ----

proc addRoundRectPath(path: GpPath, x, y, w, h, r: cfloat) =
  let rr = min(r, min(w, h) * 0.5'f32)
  let d = rr * 2.0'f32
  discard GdipAddPathArc(path, x, y, d, d, 180.0, 90.0)
  discard GdipAddPathArc(path, x + w - d, y, d, d, 270.0, 90.0)
  discard GdipAddPathArc(path, x + w - d, y + h - d, d, d, 0.0, 90.0)
  discard GdipAddPathArc(path, x, y + h - d, d, d, 90.0, 90.0)
  discard GdipClosePathFigure(path)

proc fillRR(g: GpGraphics, x, y, w, h, r: cfloat, col: uint32) =
  var path: GpPath = nil
  var brush: GpSolidFill = nil
  if GdipCreatePath(0, addr path) == 0 and path != nil:
    addRoundRectPath(path, x, y, w, h, r)
    if GdipCreateSolidFill(col, addr brush) == 0 and brush != nil:
      discard GdipFillPath(g, brush, path)
      discard GdipDeleteBrush(brush)
    discard GdipDeletePath(path)

proc strokeRR(g: GpGraphics, x, y, w, h, r: cfloat, col: uint32, width: cfloat) =
  var path: GpPath = nil
  var pen: GpPen = nil
  if GdipCreatePath(0, addr path) == 0 and path != nil:
    addRoundRectPath(path, x, y, w, h, r)
    if GdipCreatePen1(col, width, UnitPixel, addr pen) == 0 and pen != nil:
      discard GdipDrawPath(g, pen, path)
      discard GdipDeletePen(pen)
    discard GdipDeletePath(path)

proc drawCalloutPill(g: GpGraphics, text: string, cx, topY: cfloat, accent: uint32, maxW: cfloat) =
  if text.len == 0: return
  let fnW = toWide("Segoe UI")
  var fam: GpFontFamily = nil
  if GdipCreateFontFamilyFromName(addr fnW[0], nil, addr fam) != 0 or fam == nil: return
  defer: discard GdipDeleteFontFamily(fam)

  var fnt: GpFont = nil
  if GdipCreateFont(fam, 15.0, FontStyleBold, UnitPixel, addr fnt) != 0 or fnt == nil: return
  defer: discard GdipDeleteFont(fnt)

  var fmt: GpStringFormat = nil
  if GdipCreateStringFormat(0, 0, addr fmt) != 0 or fmt == nil: return
  defer: discard GdipDeleteStringFormat(fmt)
  discard GdipSetStringFormatAlign(fmt, StringAlignmentCenter)
  discard GdipSetStringFormatLineAlign(fmt, StringAlignmentCenter)

  let txtW = toWide(text)
  var measureRc = RectF(X: 0, Y: 0, Width: min(460.0'f32, maxW - 32.0'f32), Height: 120.0)
  var bounds: RectF
  discard GdipMeasureString(g, addr txtW[0], INT(txtW.len - 1), fnt, addr measureRc, fmt, addr bounds, nil, nil)

  let pillW = clamp(bounds.Width + 24.0'f32, 64.0'f32, min(480.0'f32, maxW - 24.0'f32))
  let pillH = max(32.0'f32, bounds.Height + 12.0'f32)
  let px = clamp(cx - pillW * 0.5'f32, 12.0'f32, max(12.0'f32, maxW - pillW - 12.0'f32))
  let py = max(12.0'f32, topY)

  # Subtle outer glow + dark obsidian pill + crisp accent rim
  fillRR(g, px - 2.0, py - 2.0, pillW + 4.0, pillH + 4.0, 12.0, (accent and 0x00FFFFFF'u32) or 0x40000000'u32)
  fillRR(g, px, py, pillW, pillH, 10.0, ARGB(232, 12, 16, 28))
  strokeRR(g, px, py, pillW, pillH, 10.0, accent, 1.8)

  var brush: GpSolidFill = nil
  if GdipCreateSolidFill(ARGB(255, 244, 248, 255), addr brush) == 0 and brush != nil:
    var rc = RectF(X: px + 8.0, Y: py, Width: pillW - 16.0, Height: pillH)
    discard GdipDrawString(g, addr txtW[0], INT(txtW.len - 1), fnt, addr rc, fmt, brush)
    discard GdipDeleteBrush(brush)

proc renderOverlayLayered(mgr: AnnotationManager) =
  if mgr == nil or mgr.hwnd == nil: return
  let w = mgr.monRect.width
  let h = mgr.monRect.height
  if w <= 0 or h <= 0: return

  let now = annotNowMs()
  var active: seq[AnnotItem] = @[]
  var showRoi = false
  var roiRect: RECT
  var roiLabel = ""
  withLock(mgr.lock):
    var kept: seq[AnnotItem] = @[]
    for it in mgr.items:
      if it.expiresAtMs > now:
        kept.add(it)
    mgr.items = kept
    active = kept
    if mgr.debugRoiActive and mgr.debugRoiExpiresMs > now:
      showRoi = true
      roiRect = mgr.debugRoiRect
      roiLabel = mgr.debugRoiLabel
    elif mgr.debugRoiActive:
      mgr.debugRoiActive = false

  let screenDC = GetDC(nil)
  if screenDC == nil: return
  defer: discard ReleaseDC(nil, screenDC)

  let memDC = CreateCompatibleDC(screenDC)
  if memDC == nil: return
  defer: discard DeleteDC(memDC)

  var bmi: BITMAPINFO
  zeroMem(addr bmi, sizeof(bmi))
  bmi.bmiHeader.biSize = DWORD(sizeof(BITMAPINFOHEADER))
  bmi.bmiHeader.biWidth = w
  bmi.bmiHeader.biHeight = -h  # Top-down 32-bit ARGB DIB
  bmi.bmiHeader.biPlanes = 1
  bmi.bmiHeader.biBitCount = 32
  bmi.bmiHeader.biCompression = BI_RGB

  var bits: pointer = nil
  let hBmp = CreateDIBSection(screenDC, addr bmi, DIB_RGB_COLORS, addr bits, nil, 0)
  if hBmp == nil: return
  defer: discard DeleteObject(hBmp)

  let oldBmp = SelectObject(memDC, hBmp)
  defer: discard SelectObject(memDC, oldBmp)

  var g: GpGraphics = nil
  if GdipCreateFromHDC(memDC, addr g) == 0 and g != nil:
    discard GdipSetSmoothingMode(g, SmoothingModeAntiAlias)
    discard GdipSetTextRenderingHint(g, TextRenderingHintClearTypeGridFit)
    discard GdipGraphicsClear(g, 0x00000000'u32) # 100% transparent per-pixel alpha

    for it in active:
      let col = it.color
      let glowCol = (col and 0x00FFFFFF'u32) or 0x44000000'u32
      let fillTint = (col and 0x00FFFFFF'u32) or 0x20000000'u32
      let px1 = cfloat(clamp(it.x1, 0.0, 1000.0) / 1000.0 * float(w))
      let py1 = cfloat(clamp(it.y1, 0.0, 1000.0) / 1000.0 * float(h))
      let px2 = cfloat(clamp(it.x2, 0.0, 1000.0) / 1000.0 * float(w))
      let py2 = cfloat(clamp(it.y2, 0.0, 1000.0) / 1000.0 * float(h))

      case it.kind
      of akBox:
        let bw = max(20.0'f32, px2 - px1)
        let bh = max(20.0'f32, py2 - py1)
        fillRR(g, px1, py1, bw, bh, 12.0, fillTint)
        strokeRR(g, px1 - 2.0, py1 - 2.0, bw + 4.0, bh + 4.0, 14.0, glowCol, 6.0)
        strokeRR(g, px1, py1, bw, bh, 12.0, col, 2.8)
        if it.text.len > 0:
          let labelY = if py1 > 44.0'f32: py1 - 38.0'f32 else: py1 + bh + 8.0'f32
          drawCalloutPill(g, it.text, px1 + bw * 0.5'f32, labelY, col, cfloat(w))

      of akCircle:
        let r = max(14.0'f32, cfloat(it.radius / 1000.0 * float(min(w, h))))
        var bFill: GpSolidFill = nil
        if GdipCreateSolidFill(fillTint, addr bFill) == 0:
          discard GdipFillEllipse(g, bFill, px1 - r, py1 - r, r * 2.0, r * 2.0)
          discard GdipDeleteBrush(bFill)
        var pGlow, pRing: GpPen
        if GdipCreatePen1(glowCol, 7.0, UnitPixel, addr pGlow) == 0:
          discard GdipDrawEllipse(g, pGlow, px1 - r, py1 - r, r * 2.0, r * 2.0)
          discard GdipDeletePen(pGlow)
        if GdipCreatePen1(col, 3.0, UnitPixel, addr pRing) == 0:
          discard GdipDrawEllipse(g, pRing, px1 - r, py1 - r, r * 2.0, r * 2.0)
          discard GdipDeletePen(pRing)
        if it.text.len > 0:
          let labelY = if py1 - r > 44.0'f32: py1 - r - 38.0'f32 else: py1 + r + 8.0'f32
          drawCalloutPill(g, it.text, px1, labelY, col, cfloat(w))

      of akArrow:
        var pGlow, pLine: GpPen
        if GdipCreatePen1(glowCol, 8.0, UnitPixel, addr pGlow) == 0:
          discard GdipDrawLine(g, pGlow, px1, py1, px2, py2)
          discard GdipDeletePen(pGlow)
        if GdipCreatePen1(col, 3.4, UnitPixel, addr pLine) == 0:
          discard GdipDrawLine(g, pLine, px1, py1, px2, py2)
          discard GdipDeletePen(pLine)
        # Crisp triangular arrowhead at (px2, py2)
        let angle = arctan2(float(py2 - py1), float(px2 - px1))
        let headLen = 18.0
        let spread = 0.45
        var tri: array[3, PointF] = [
          PointF(x: px2, y: py2),
          PointF(x: px2 - cfloat(headLen * cos(angle - spread)), y: py2 - cfloat(headLen * sin(angle - spread))),
          PointF(x: px2 - cfloat(headLen * cos(angle + spread)), y: py2 - cfloat(headLen * sin(angle + spread)))
        ]
        var bHead: GpSolidFill = nil
        if GdipCreateSolidFill(col, addr bHead) == 0:
          discard GdipFillPolygon(g, bHead, addr tri[0], 3, 0)
          discard GdipDeleteBrush(bHead)
        if it.text.len > 0:
          drawCalloutPill(g, it.text, px1, max(12.0'f32, py1 - 38.0'f32), col, cfloat(w))

      of akText:
        drawCalloutPill(g, it.text, px1, py1, col, cfloat(w))

      of akCursor:
        # Spacefall virtual on-screen arrow cursor (shown ONLY while Spacefall is actively taking control!)
        var ptrPts: array[7, PointF] = [
          PointF(x: px1,        y: py1),
          PointF(x: px1,        y: py1 + 26.0'f32),
          PointF(x: px1 + 7.0,  y: py1 + 20.0'f32),
          PointF(x: px1 + 12.0, y: py1 + 30.0'f32),
          PointF(x: px1 + 16.5, y: py1 + 27.5'f32),
          PointF(x: px1 + 11.5, y: py1 + 18.0'f32),
          PointF(x: px1 + 20.0, y: py1 + 18.0'f32)
        ]
        # Luminous halo around tip
        var bHalo: GpSolidFill = nil
        if GdipCreateSolidFill(glowCol, addr bHalo) == 0 and bHalo != nil:
          discard GdipFillEllipse(g, bHalo, px1 - 12.0, py1 - 12.0, 24.0, 24.0)
          discard GdipDeleteBrush(bHalo)
        # Filled glowing teal pointer arrow
        var bPtr: GpSolidFill = nil
        if GdipCreateSolidFill(col, addr bPtr) == 0 and bPtr != nil:
          discard GdipFillPolygon(g, bPtr, addr ptrPts[0], 7, 0)
          discard GdipDeleteBrush(bPtr)
        # Crisp bright white outline so cursor pops on any light or dark app
        var pRim: GpPen = nil
        if GdipCreatePen1(ARGB(255, 248, 252, 255), 1.8'f32, UnitPixel, addr pRim) == 0 and pRim != nil:
          for i in 0 ..< 7:
            let nxt = (i + 1) mod 7
            discard GdipDrawLine(g, pRim, ptrPts[i].x, ptrPts[i].y, ptrPts[nxt].x, ptrPts[nxt].y)
          discard GdipDeletePen(pRim)
        if it.text.len > 0:
          drawCalloutPill(g, it.text, px1 + 66.0'f32, max(12.0'f32, py1 + 24.0'f32), col, cfloat(w))

    # Debug Mode: draw the exact rectangular screenshot capture ROI + corner brackets + badge
    if showRoi:
      let rx = clamp(cfloat(roiRect.left - mgr.monRect.left) + 3.0'f32, 3.0'f32, cfloat(w - 12))
      let ry = clamp(cfloat(roiRect.top - mgr.monRect.top) + 3.0'f32, 3.0'f32, cfloat(h - 12))
      let rw = max(24.0'f32, min(cfloat(roiRect.width) - 6.0'f32, cfloat(w) - rx - 3.0'f32))
      let rh = max(24.0'f32, min(cfloat(roiRect.height) - 6.0'f32, cfloat(h) - ry - 3.0'f32))
      let roiCol = ARGB(235, 251, 168, 48) # Crisp debug amber rectangle
      let roiGlow = ARGB(72, 251, 168, 48)
      strokeRR(g, rx, ry, rw, rh, 6.0, roiGlow, 7.0)
      strokeRR(g, rx, ry, rw, rh, 6.0, roiCol, 2.5)
      # Corner bracket accents
      let brk = 26.0'f32
      var pCorner: GpPen = nil
      if GdipCreatePen1(ARGB(255, 56, 189, 248), 4.0, UnitPixel, addr pCorner) == 0 and pCorner != nil:
        discard GdipDrawLine(g, pCorner, rx, ry, rx + brk, ry)
        discard GdipDrawLine(g, pCorner, rx, ry, rx, ry + brk)
        discard GdipDrawLine(g, pCorner, rx + rw, ry, rx + rw - brk, ry)
        discard GdipDrawLine(g, pCorner, rx + rw, ry, rx + rw, ry + brk)
        discard GdipDrawLine(g, pCorner, rx, ry + rh, rx + brk, ry + rh)
        discard GdipDrawLine(g, pCorner, rx, ry + rh, rx, ry + rh - brk)
        discard GdipDrawLine(g, pCorner, rx + rw, ry + rh, rx + rw - brk, ry + rh)
        discard GdipDrawLine(g, pCorner, rx + rw, ry + rh, rx + rw, ry + rh - brk)
        discard GdipDeletePen(pCorner)
      if roiLabel.len > 0:
        drawCalloutPill(g, roiLabel, rx + 185.0'f32, ry + 14.0'f32, roiCol, cfloat(w))

    discard GdipDeleteGraphics(g)

  var ptDst = POINT(x: mgr.monRect.left, y: mgr.monRect.top)
  var ptSrc = POINT(x: 0, y: 0)
  var sz = SIZE(cx: w, cy: h)
  var blend = BLENDFUNCTION(BlendOp: AC_SRC_OVER, BlendFlags: 0, SourceConstantAlpha: 255, AlphaFormat: AC_SRC_ALPHA)
  discard UpdateLayeredWindow(mgr.hwnd, screenDC, addr ptDst, addr sz, memDC, addr ptSrc, 0, addr blend, ULW_ALPHA)

proc annotWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_ANNOT_REFRESH:
    if gAnnot != nil:
      gAnnot.renderOverlayLayered()
    return 0
  of WM_TIMER:
    if wParam == TimerAnnotId and gAnnot != nil:
      var hasAny = false
      withLock(gAnnot.lock):
        hasAny = gAnnot.items.len > 0 or gAnnot.debugRoiActive
      if hasAny:
        gAnnot.renderOverlayLayered()
    return 0
  else:
    return DefWindowProcW(hwnd, msg, wParam, lParam)

proc initAnnotationOverlay*(monRect: RECT): AnnotationManager =
  result = AnnotationManager(monRect: monRect)
  initLock(result.lock)
  gAnnot = result

  let hInst = GetModuleHandleW(nil)
  let clsW = toWide(AnnotOverlayClassName)
  var wc: WNDCLASSEXW
  zeroMem(addr wc, sizeof(wc))
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.lpfnWndProc = annotWndProc
  wc.hInstance = hInst
  wc.lpszClassName = addr clsW[0]
  discard RegisterClassExW(addr wc)

  let titleW = toWide("Spacefall Desktop Annotations")
  result.hwnd = CreateWindowExW(
    WS_EX_TOPMOST or WS_EX_TOOLWINDOW or WS_EX_NOACTIVATE or WS_EX_TRANSPARENT or WS_EX_LAYERED,
    addr clsW[0], addr titleW[0], WS_POPUP or WS_VISIBLE,
    monRect.left, monRect.top, monRect.width, monRect.height,
    nil, nil, hInst, nil
  )
  if result.hwnd != nil:
    discard SetTimer(result.hwnd, TimerAnnotId, 250, nil)
    result.renderOverlayLayered()

proc setMonitorRect*(mgr: AnnotationManager, monRect: RECT) =
  if mgr == nil: return
  mgr.monRect = monRect
  if mgr.hwnd != nil:
    discard SetWindowPos(mgr.hwnd, HWND_TOPMOST, monRect.left, monRect.top,
      monRect.width, monRect.height, SWP_NOACTIVATE or SWP_SHOWWINDOW)
    discard PostMessageW(mgr.hwnd, WM_ANNOT_REFRESH, 0, 0)

proc addAnnotation*(mgr: AnnotationManager, item: AnnotItem) {.gcsafe.} =
  if mgr == nil: return
  withLock(mgr.lock):
    mgr.items.add(item)
    if mgr.items.len > 24:
      mgr.items.delete(0)
  if mgr.hwnd != nil:
    discard PostMessageW(mgr.hwnd, WM_ANNOT_REFRESH, 0, 0)

proc addBox*(mgr: AnnotationManager, x, y, w, h: float, label, colorName: string, durationMs = 6000) {.gcsafe.} =
  mgr.addAnnotation(AnnotItem(
    kind: akBox, x1: x, y1: y, x2: x + w, y2: y + h,
    text: label, color: parseAnnotColor(colorName),
    expiresAtMs: annotNowMs() + int64(clamp(durationMs, 800, 30000))
  ))

proc addArrow*(mgr: AnnotationManager, x1, y1, x2, y2: float, label, colorName: string, durationMs = 6000) {.gcsafe.} =
  mgr.addAnnotation(AnnotItem(
    kind: akArrow, x1: x1, y1: y1, x2: x2, y2: y2,
    text: label, color: parseAnnotColor(colorName),
    expiresAtMs: annotNowMs() + int64(clamp(durationMs, 800, 30000))
  ))

proc addText*(mgr: AnnotationManager, x, y: float, text, colorName: string, durationMs = 6000) {.gcsafe.} =
  mgr.addAnnotation(AnnotItem(
    kind: akText, x1: x, y1: y,
    text: text, color: parseAnnotColor(colorName),
    expiresAtMs: annotNowMs() + int64(clamp(durationMs, 800, 30000))
  ))

proc addCircle*(mgr: AnnotationManager, x, y, radius: float, label, colorName: string, durationMs = 6000) {.gcsafe.} =
  mgr.addAnnotation(AnnotItem(
    kind: akCircle, x1: x, y1: y, radius: clamp(radius, 12.0, 250.0),
    text: label, color: parseAnnotColor(colorName),
    expiresAtMs: annotNowMs() + int64(clamp(durationMs, 800, 30000))
  ))

proc showVirtualCursor*(mgr: AnnotationManager, x, y: float, label = "Spacefall", durationMs = 2200) {.gcsafe.} =
  ## Places Spacefall's glowing virtual on-screen arrow cursor while Spacefall is taking control
  ## (replaces any prior virtual cursor so the user always sees exactly one clean agent cursor).
  if mgr == nil: return
  let item = AnnotItem(
    kind: akCursor, x1: x, y1: y,
    text: label, color: ARGB(255, 45, 212, 191),
    expiresAtMs: annotNowMs() + int64(clamp(durationMs, 500, 12000))
  )
  withLock(mgr.lock):
    var kept: seq[AnnotItem] = @[]
    for it in mgr.items:
      if it.kind != akCursor:
        kept.add(it)
    kept.add(item)
    mgr.items = kept
  if mgr.hwnd != nil:
    discard PostMessageW(mgr.hwnd, WM_ANNOT_REFRESH, 0, 0)

proc showCaptureRoi*(mgr: AnnotationManager, roiRect: RECT, label: string, durationMs = 2500) {.gcsafe.} =
  ## Displays the exact rectangular ROI being captured for screenshots when Debug Mode is enabled.
  if mgr == nil: return
  withLock(mgr.lock):
    mgr.debugRoiActive = true
    mgr.debugRoiRect = roiRect
    mgr.debugRoiLabel = label
    mgr.debugRoiExpiresMs = annotNowMs() + int64(clamp(durationMs, 400, 15000))
  if mgr.hwnd != nil:
    discard PostMessageW(mgr.hwnd, WM_ANNOT_REFRESH, 0, 0)

proc clearCaptureRoi*(mgr: AnnotationManager) {.gcsafe.} =
  if mgr == nil: return
  withLock(mgr.lock):
    mgr.debugRoiActive = false
    mgr.debugRoiLabel = ""
  if mgr.hwnd != nil:
    discard PostMessageW(mgr.hwnd, WM_ANNOT_REFRESH, 0, 0)

proc clearAll*(mgr: AnnotationManager) {.gcsafe.} =
  if mgr == nil: return
  withLock(mgr.lock):
    mgr.items.setLen(0)
  if mgr.hwnd != nil:
    discard PostMessageW(mgr.hwnd, WM_ANNOT_REFRESH, 0, 0)

proc destroyOverlay*(mgr: AnnotationManager) =
  if mgr != nil and mgr.hwnd != nil:
    discard KillTimer(mgr.hwnd, TimerAnnotId)
    discard DestroyWindow(mgr.hwnd)
    mgr.hwnd = nil
