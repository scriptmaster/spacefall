## Pure Nim Win32 desktop automation (Skydive-like computer use) with Esc safety stop.
## Uses Per-Monitor V2 physical coordinates and atomic SendInput virtual-desktop addressing
## so clicks land pixel-accurately on any monitor (including Chrome tabs) without crossing other monitors.
import std/[strutils, json, atomics, locks, math]
import winapi, screen_capture

type
  AutomationState* = ref object
    enabled*: Atomic[bool]
    emergencyStopped*: Atomic[bool]
    monLock*: Lock
    targetMonitor*: RECT

proc enablePerMonitorDpiAwareness*() =
  ## Enables Per-Monitor V2 DPI awareness so GetMonitorInfoW, BitBlt, SendInput,
  ## and GetCursorPos all agree on exact physical pixels across mixed-DPI monitors.
  if SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) == 0:
    discard SetProcessDPIAware()

proc newAutomationState*(monRect: RECT, enabled = true): AutomationState =
  result = AutomationState(targetMonitor: monRect)
  initLock(result.monLock)
  result.enabled.store(enabled)
  result.emergencyStopped.store(false)

proc setTargetMonitor*(st: AutomationState, rc: RECT) =
  withLock(st.monLock):
    st.targetMonitor = rc

proc getTargetMonitor*(st: AutomationState): RECT =
  withLock(st.monLock):
    result = st.targetMonitor

proc isEscPressed*(): bool =
  (GetAsyncKeyState(INT(VK_ESCAPE)) and 0x8000'i16) != 0

proc checkAllowed*(st: AutomationState): tuple[ok: bool, err: string] =
  if isEscPressed():
    st.emergencyStopped.store(true)
    return (false, "Stopped by Esc key")
  if st.emergencyStopped.load():
    return (false, "Automation stopped (emergency stop active)")
  if not st.enabled.load():
    return (false, "Desktop control is currently paused (View-Only mode)")
  return (true, "")

proc normToPixel*(rc: RECT, nx, ny: float): tuple[x, y: int32] =
  ## Converts normalized 0..1000 coordinates on `rc` to exact physical desktop pixels.
  let cx = clamp(nx, 0.0, 1000.0) / 1000.0
  let cy = clamp(ny, 0.0, 1000.0) / 1000.0
  let px = rc.left + int32(round(cx * float(max(1'i32, rc.width - 1))))
  let py = rc.top + int32(round(cy * float(max(1'i32, rc.height - 1))))
  (px, py)

proc pixelToNorm*(rc: RECT, px, py: int32): tuple[nx, ny: float] =
  ## Exact inverse of normToPixel for round-trip verification & tests.
  let w = float(max(1'i32, rc.width - 1))
  let h = float(max(1'i32, rc.height - 1))
  let nx = clamp(float(px - rc.left) / w * 1000.0, 0.0, 1000.0)
  let ny = clamp(float(py - rc.top) / h * 1000.0, 0.0, 1000.0)
  (nx, ny)

proc pixelToVirtualAbs*(px, py: int32, vx, vy, vw, vh: int32): tuple[dx, dy: int32] =
  ## Maps physical virtual-desktop pixel (px, py) to Win32 SendInput MOUSEEVENTF_ABSOLUTE |
  ## MOUSEEVENTF_VIRTUALDESK coordinates [0..65535].
  ## Windows maps dx back to pixel via: vx + floor(dx * vw / 65536).
  let safeW = max(1'i32, vw)
  let safeH = max(1'i32, vh)
  let relX = clamp(px - vx, 0'i32, safeW - 1)
  let relY = clamp(py - vy, 0'i32, safeH - 1)
  let dx = clamp(int32((int64(relX) * 65536'i64) div int64(safeW)) + 1'i32, 0'i32, 65535'i32)
  let dy = clamp(int32((int64(relY) * 65536'i64) div int64(safeH)) + 1'i32, 0'i32, 65535'i32)
  (dx, dy)

proc getVirtualDesktopAbs*(px, py: int32): tuple[dx, dy: int32] =
  let vx = GetSystemMetrics(SM_XVIRTUALSCREEN)
  let vy = GetSystemMetrics(SM_YVIRTUALSCREEN)
  let vw = GetSystemMetrics(SM_CXVIRTUALSCREEN)
  let vh = GetSystemMetrics(SM_CYVIRTUALSCREEN)
  pixelToVirtualAbs(px, py, vx, vy, vw, vh)

proc ptInsideRect(rc: RECT, x, y: int32): bool {.inline.} =
  x >= rc.left and x < rc.right and y >= rc.top and y < rc.bottom

proc sendMouseAbsEvent*(px, py: int32, extraFlags: DWORD = 0'u32) =
  let (dx, dy) = getVirtualDesktopAbs(px, py)
  var inp: INPUT
  zeroMem(addr inp, sizeof(INPUT))
  inp.`type` = INPUT_MOUSE
  inp.u.mi.dx = dx
  inp.u.mi.dy = dy
  inp.u.mi.dwFlags = MOUSEEVENTF_MOVE or MOUSEEVENTF_ABSOLUTE or MOUSEEVENTF_VIRTUALDESK or extraFlags
  discard SendInput(1, addr inp, INT(sizeof(INPUT)))

proc moveCursorExact*(tx, ty: int32, st: AutomationState): bool =
  ## Moves the cursor to exact physical pixel (tx, ty).
  ## Only interpolates smoothly when the cursor is ALREADY on the target monitor so we
  ## NEVER sweep the cursor across another monitor (e.g. a game on the primary display).
  if isEscPressed() or st.emergencyStopped.load():
    st.emergencyStopped.store(true)
    return false

  let mon = st.getTargetMonitor()
  var cur: POINT
  discard GetCursorPos(addr cur)

  if ptInsideRect(mon, cur.x, cur.y):
    let steps = 5
    for i in 1 .. steps:
      if isEscPressed() or st.emergencyStopped.load():
        st.emergencyStopped.store(true)
        return false
      let t = float(i) / float(steps)
      let x = cur.x + int32(round(float(tx - cur.x) * t))
      let y = cur.y + int32(round(float(ty - cur.y) * t))
      sendMouseAbsEvent(x, y)
      Sleep(5)
  else:
    # Direct atomic jump onto target monitor — never drags across other monitors
    sendMouseAbsEvent(tx, ty)
    Sleep(8)

  # Verify exact physical arrival (handles Windows multi-monitor boundary clamping)
  var actual: POINT
  discard GetCursorPos(addr actual)
  if abs(actual.x - tx) > 1 or abs(actual.y - ty) > 1:
    discard SetCursorPos(tx, ty)
    Sleep(6)
    sendMouseAbsEvent(tx, ty)
  return true

const
  VK_LBUTTON_KEY = 0x01'u16
  VK_RBUTTON_KEY = 0x02'u16
  VK_MBUTTON_KEY = 0x04'u16
  WM_RBUTTONDOWN_MSG = 0x0204'u32
  WM_RBUTTONUP_MSG = 0x0205'u32
  WM_RBUTTONDBLCLK_MSG = 0x0206'u32
  WM_MBUTTONDOWN_MSG = 0x0207'u32
  WM_MBUTTONUP_MSG = 0x0208'u32
  WM_MBUTTONDBLCLK_MSG = 0x0209'u32
  MK_LBUTTON_FLAG = 0x0001'u64
  MK_RBUTTON_FLAG = 0x0002'u64
  MK_MBUTTON_FLAG = 0x0010'u64

proc makeLParamXY(x, y: int32): LPARAM {.inline.} =
  cast[LPARAM](((int64(y) and 0xFFFF'i64) shl 16) or (int64(x) and 0xFFFF'i64))

proc postDirectMouseClick*(px, py: int32, button: string, doubleClick = false): bool =
  ## Direct Win32 PostMessageW click fallback for when kernel anti-cheat (e.g. Riot Vanguard)
  ## or UIPI silently drops injected SendInput mouse packets.
  var pt = POINT(x: px, y: py)
  let target = WindowFromPoint(pt)
  if target == nil:
    return false
  var cpt = pt
  discard ScreenToClient(target, addr cpt)
  let lp = makeLParamXY(cpt.x, cpt.y)

  let (wmDown, wmUp, wmDbl, mkFlag) = case button
    of "right": (WM_RBUTTONDOWN_MSG, WM_RBUTTONUP_MSG, WM_RBUTTONDBLCLK_MSG, MK_RBUTTON_FLAG)
    of "middle": (WM_MBUTTONDOWN_MSG, WM_MBUTTONUP_MSG, WM_MBUTTONDBLCLK_MSG, MK_MBUTTON_FLAG)
    else: (WM_LBUTTONDOWN, WM_LBUTTONUP, WM_LBUTTONDBLCLK, MK_LBUTTON_FLAG)

  discard PostMessageW(target, WM_MOUSEMOVE, 0, lp)
  Sleep(18)
  discard PostMessageW(target, wmDown, mkFlag, lp)
  Sleep(28)
  discard PostMessageW(target, wmUp, 0, lp)
  if doubleClick:
    Sleep(45)
    discard PostMessageW(target, wmDbl, mkFlag, lp)
    Sleep(25)
    discard PostMessageW(target, wmUp, 0, lp)
  return true

proc postDirectMouseDrag*(x1, y1, x2, y2: int32): bool =
  ## Non-intrusive Win32 PostMessageW drag (and click-click fallback safe) so dragging pieces
  ## or UI elements on Monitor 2 NEVER moves the user's physical cursor off Monitor 1!
  var pt1 = POINT(x: x1, y: y1)
  let target = WindowFromPoint(pt1)
  if target == nil:
    return false
  var c1 = pt1
  var c2 = POINT(x: x2, y: y2)
  discard ScreenToClient(target, addr c1)
  discard ScreenToClient(target, addr c2)

  let lp1 = makeLParamXY(c1.x, c1.y)
  let lp2 = makeLParamXY(c2.x, c2.y)
  discard PostMessageW(target, WM_MOUSEMOVE, 0, lp1)
  Sleep(18)
  discard PostMessageW(target, WM_LBUTTONDOWN, MK_LBUTTON_FLAG, lp1)
  Sleep(30)
  for step in 1 .. 4:
    let ix = c1.x + ((c2.x - c1.x) * int32(step)) div 4
    let iy = c1.y + ((c2.y - c1.y) * int32(step)) div 4
    discard PostMessageW(target, WM_MOUSEMOVE, MK_LBUTTON_FLAG, makeLParamXY(ix, iy))
    Sleep(18)
  discard PostMessageW(target, WM_LBUTTONUP, 0, lp2)
  return true

proc sendMouseClickAt*(px, py: int32, button: string, doubleClick = false): string =
  ## Sends separate absolute-positioned SendInput down + dwell + up events so Chromium/Chrome tabs,
  ## Electron apps, and unfocused Windows controls reliably activate and register the click.
  ## Automatically detects if SendInput is silently dropped (e.g. kernel anti-cheat like Vanguard)
  ## and falls back cleanly to direct Win32 PostMessageW at exact ScreenToClient coordinates.
  let (downFlag, upFlag, vkBtn) = case button
    of "right": (MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP, VK_RBUTTON_KEY)
    of "middle": (MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP, VK_MBUTTON_KEY)
    else: (MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP, VK_LBUTTON_KEY)

  sendMouseAbsEvent(px, py, downFlag)
  Sleep(25)
  let pressed = (GetAsyncKeyState(INT(vkBtn)) and 0x8000'i16) != 0
  sendMouseAbsEvent(px, py, upFlag)

  if pressed:
    if doubleClick:
      Sleep(55)
      sendMouseAbsEvent(px, py, downFlag)
      Sleep(25)
      sendMouseAbsEvent(px, py, upFlag)
    return "sendinput"

  # SendInput mouse injection was silently dropped (e.g. Riot Vanguard / UIPI): use direct Win32 PostMessageW!
  discard postDirectMouseClick(px, py, button, doubleClick)
  return "postmessage_fallback"

proc getWindowAtPointInfo*(px, py: int32): tuple[title: string, className: string] =
  let h = WindowFromPoint(POINT(x: px, y: py))
  if h == nil:
    return ("", "")
  let root = GetAncestor(h, GA_ROOT)
  let target = if root != nil: root else: h
  var tBuf: array[512, uint16]
  let tn = GetWindowTextW(target, addr tBuf[0], 511)
  let title = if tn > 0: fromWide(tBuf[0 ..< tn]) else: ""
  var cBuf: array[256, uint16]
  let cn = GetClassNameW(target, addr cBuf[0], 255)
  let cls = if cn > 0: fromWide(cBuf[0 ..< cn]) else: ""
  (title, cls)

proc sendKeyEvent*(vk: WORD, keyUp = false, extended = false) =
  var inp: INPUT
  zeroMem(addr inp, sizeof(INPUT))
  inp.`type` = INPUT_KEYBOARD
  inp.u.ki.wVk = vk
  var flags: DWORD = 0
  if keyUp: flags = flags or KEYEVENTF_KEYUP
  if extended: flags = flags or KEYEVENTF_EXTENDEDKEY
  inp.u.ki.dwFlags = flags
  discard SendInput(1, addr inp, INT(sizeof(INPUT)))

proc isForegroundOnTargetMonitor*(st: AutomationState): tuple[ok: bool, fgHwnd: HWND, title: string] =
  ## Verifies that the current foreground window belongs to the watched monitor
  ## (prevents typing/keystrokes from ever landing in a terminal or app on another monitor).
  let fg = GetForegroundWindow()
  if fg == nil:
    return (false, nil, "")
  var buf: array[512, uint16]
  let n = GetWindowTextW(fg, addr buf[0], 511)
  let title = if n > 0: fromWide(buf[0 ..< n]) else: ""
  var rc: RECT
  if GetWindowRect(fg, addr rc) == 0:
    return (false, fg, title)
  let mon = st.getTargetMonitor()
  let cx = (rc.left + rc.right) div 2
  let cy = (rc.top + rc.bottom) div 2
  let onMon = cx >= mon.left - 32 and cx <= mon.right + 32 and
              cy >= mon.top - 32 and cy <= mon.bottom + 32
  (onMon, fg, title)

proc typeUnicodeText*(text: string, st: AutomationState): tuple[
    ok: bool, err: string, focusChanged: bool, charsTyped: int, typedPrefix: string] =
  let fgChk = st.isForegroundOnTargetMonitor()
  if not fgChk.ok:
    return (false, "Active window '" & fgChk.title & "' is not on the watched monitor (focus changed)", true, 0, "")
  let startFg = fgChk.fgHwnd
  let wide = toWide(text)
  let totalChars = wide.len - 1
  for i in 0 ..< totalChars: # exclude trailing null
    if isEscPressed() or st.emergencyStopped.load():
      st.emergencyStopped.store(true)
      let prefix = if i > 0: fromWide(wide[0 ..< i]) else: ""
      return (false, "Typing interrupted by Esc after " & $i & "/" & $totalChars & " chars", false, i, prefix)
    # Formal per-character focus guard: if user switches focus mid-typing, stop immediately!
    if GetForegroundWindow() != startFg:
      let prefix = if i > 0: fromWide(wide[0 ..< i]) else: ""
      return (false, "Typing aborted immediately after " & $i & "/" & $totalChars &
              " chars because window focus changed", true, i, prefix)
    let ch = wide[i]
    if ch == uint16('\n'):
      sendKeyEvent(VK_RETURN, false)
      sendKeyEvent(VK_RETURN, true)
      Sleep(12)
      continue
    var inputs: array[2, INPUT]
    zeroMem(addr inputs[0], sizeof(inputs))
    inputs[0].`type` = INPUT_KEYBOARD
    inputs[0].u.ki.wScan = ch
    inputs[0].u.ki.dwFlags = KEYEVENTF_UNICODE
    inputs[1].`type` = INPUT_KEYBOARD
    inputs[1].u.ki.wScan = ch
    inputs[1].u.ki.dwFlags = KEYEVENTF_UNICODE or KEYEVENTF_KEYUP
    discard SendInput(2, addr inputs[0], INT(sizeof(INPUT)))
    Sleep(6)
  return (true, "", false, totalChars, text)

proc parseKeyName*(name: string): tuple[vk: WORD, extended: bool] =
  let k = name.strip().toLowerAscii()
  case k
  of "enter", "return": (VK_RETURN, false)
  of "tab": (VK_TAB, false)
  of "esc", "escape": (VK_ESCAPE, false)
  of "space": (VK_SPACE, false)
  of "backspace", "back": (VK_BACK, false)
  of "delete", "del": (VK_DELETE, true)
  of "ctrl", "control": (VK_CONTROL, false)
  of "alt", "menu": (VK_MENU, false)
  of "shift": (VK_SHIFT, false)
  of "win", "windows", "super", "meta": (VK_LWIN, true)
  of "left": (VK_LEFT, true)
  of "right": (VK_RIGHT, true)
  of "up": (VK_UP, true)
  of "down": (VK_DOWN, true)
  of "home": (VK_HOME, true)
  of "end": (VK_END, true)
  of "pageup", "pgup": (VK_PRIOR, true)
  of "pagedown", "pgdn": (VK_NEXT, true)
  else:
    if k.len == 1:
      let ch = k[0]
      if ch >= 'a' and ch <= 'z':
        return (WORD(ord(ch) - ord('a') + 0x41), false)
      if ch >= '0' and ch <= '9':
        return (WORD(ord(ch)), false)
    if k.startsWith("f") and k.len in 2..3:
      try:
        let fn = parseInt(k[1..^1])
        if fn in 1..12:
          return (WORD(VK_F1 + uint16(fn - 1)), false)
      except ValueError:
        discard
    (0'u16, false)

proc pressKeyCombo*(combo: string, st: AutomationState): tuple[ok: bool, err: string, focusChanged: bool] =
  let chk = st.checkAllowed()
  if not chk.ok:
    return (false, chk.err, false)
  let fgChk = st.isForegroundOnTargetMonitor()
  if not fgChk.ok:
    return (false, "Active window '" & fgChk.title & "' is not on the watched monitor (focus changed)", true)
  let startFg = fgChk.fgHwnd
  let parts = combo.split('+')
  var keys: seq[tuple[vk: WORD, extended: bool]] = @[]
  for p in parts:
    let parsed = parseKeyName(p)
    if parsed.vk == 0'u16:
      return (false, "Unknown key: " & p, false)
    keys.add(parsed)
  for k in keys:
    if GetForegroundWindow() != startFg:
      for r in countdown(keys.high, 0):
        sendKeyEvent(keys[r].vk, true, keys[r].extended)
      return (false, "Key chord aborted because window focus changed", true)
    sendKeyEvent(k.vk, false, k.extended)
    Sleep(15)
  for i in countdown(keys.high, 0):
    sendKeyEvent(keys[i].vk, true, keys[i].extended)
    Sleep(15)
  return (true, "", false)

proc getActiveWindowInfo*(monRect: RECT): JsonNode =
  let fg = GetForegroundWindow()
  if fg == nil:
    return %*{"ok": true, "title": "", "hwnd": 0}
  var buf: array[512, uint16]
  let n = GetWindowTextW(fg, addr buf[0], 511)
  let title = if n > 0: fromWide(buf[0 ..< n]) else: ""
  var rc: RECT
  discard GetWindowRect(fg, addr rc)
  return %*{
    "ok": true,
    "title": title,
    "rect": {"left": rc.left, "top": rc.top, "right": rc.right, "bottom": rc.bottom},
    "watched_monitor": {
      "left": monRect.left, "top": monRect.top,
      "width": monRect.width, "height": monRect.height
    }
  }

proc executeToolCall*(st: AutomationState, name: string, args: JsonNode): tuple[summary: string, response: JsonNode, wantFreshFrame: bool] =
  ## Executes a Gemini Live tool call using native Win32 APIs.
  let mon = st.getTargetMonitor()
  case name
  of "get_active_window":
    let info = getActiveWindowInfo(mon)
    return ("get_active_window -> " & info["title"].getStr(), info, false)

  of "take_screenshot":
    return ("take_screenshot", %*{"ok": true, "status": "captured"}, true)

  of "wait_ms":
    let ms = clamp(if args.hasKey("ms"): args["ms"].getInt(500) else: 500, 50, 5000)
    var waited = 0
    while waited < ms:
      if isEscPressed() or st.emergencyStopped.load():
        st.emergencyStopped.store(true)
        return ("wait_ms stopped", %*{"ok": false, "error": "Stopped by Esc"}, false)
      Sleep(50)
      waited += 50
    return ("wait_ms(" & $ms & ")", %*{"ok": true, "waited_ms": ms}, true)

  of "move_mouse":
    let chk = st.checkAllowed()
    if not chk.ok:
      return ("move_mouse blocked: " & chk.err, %*{"ok": false, "error": chk.err}, false)
    let nx = args{"x"}.getFloat(500.0)
    let ny = args{"y"}.getFloat(500.0)
    let (px, py) = normToPixel(mon, nx, ny)
    if not moveCursorExact(px, py, st):
      return ("move_mouse interrupted", %*{"ok": false, "error": "Interrupted by Esc"}, false)
    var actual: POINT
    discard GetCursorPos(addr actual)
    return ("move_mouse(" & $int(nx) & ", " & $int(ny) & ")", %*{
      "ok": true, "pixel_x": px, "pixel_y": py,
      "actual_cursor_x": actual.x, "actual_cursor_y": actual.y
    }, false)

  of "click":
    let chk = st.checkAllowed()
    if not chk.ok:
      return ("click blocked: " & chk.err, %*{"ok": false, "error": chk.err}, false)
    let nx = args{"x"}.getFloat(500.0)
    let ny = args{"y"}.getFloat(500.0)
    let button = args{"button"}.getStr("left").toLowerAscii()
    let dbl = args{"double_click"}.getBool(false)
    let (px, py) = normToPixel(mon, nx, ny)
    let (winTitle, winCls) = getWindowAtPointInfo(px, py)
    # Non-intrusive multi-monitor protection: if the user's physical mouse cursor is currently
    # on ANOTHER monitor (e.g. playing on primary LEN* monitor), use direct Win32 PostMessageW
    # at exact ScreenToClient coordinates so we NEVER hijack their cursor or disturb Monitor 1!
    var curPt: POINT
    discard GetCursorPos(addr curPt)
    let cursorOnWatchedMon =
      curPt.x >= mon.left and curPt.x < mon.right and
      curPt.y >= mon.top and curPt.y < mon.bottom
    var clickMode = ""
    if not cursorOnWatchedMon:
      if postDirectMouseClick(px, py, button, dbl):
        clickMode = "postmessage_non_intrusive"
      else:
        clickMode = "postmessage_no_target"
    else:
      # Save user's physical cursor, perform click, then immediately restore so user moves mouse fluidly!
      if not moveCursorExact(px, py, st):
        return ("click interrupted", %*{"ok": false, "error": "Interrupted by Esc"}, false)
      Sleep(25)
      clickMode = sendMouseClickAt(px, py, button, dbl)
      Sleep(20)
      discard SetCursorPos(curPt.x, curPt.y)
    Sleep(60)
    var actual: POINT
    discard GetCursorPos(addr actual)
    let lbl = (if dbl: "dblclick" else: "click") & "(" & $int(nx) & "," & $int(ny) & "," & button & ")"
    return (lbl, %*{
      "ok": true, "pixel_x": px, "pixel_y": py,
      "actual_cursor_x": actual.x, "actual_cursor_y": actual.y,
      "clicked_window": winTitle, "clicked_class": winCls,
      "occluded_by_spacefall_hud": (winCls == "SpacefallChromelessHUD"),
      "click_mode": clickMode,
      "button": button
    }, true)

  of "drag":
    let chk = st.checkAllowed()
    if not chk.ok:
      return ("drag blocked: " & chk.err, %*{"ok": false, "error": chk.err}, false)
    let (x1, y1) = normToPixel(mon, args{"from_x"}.getFloat(500.0), args{"from_y"}.getFloat(500.0))
    let (x2, y2) = normToPixel(mon, args{"to_x"}.getFloat(500.0), args{"to_y"}.getFloat(500.0))
    var curPt: POINT
    discard GetCursorPos(addr curPt)
    let cursorOnWatchedMon =
      curPt.x >= mon.left and curPt.x < mon.right and
      curPt.y >= mon.top and curPt.y < mon.bottom
    var dragMode = "sendinput"
    if not cursorOnWatchedMon:
      discard postDirectMouseDrag(x1, y1, x2, y2)
      dragMode = "postmessage_non_intrusive"
    else:
      if not moveCursorExact(x1, y1, st):
        return ("drag interrupted", %*{"ok": false, "error": "Interrupted by Esc"}, false)
      Sleep(20)
      sendMouseAbsEvent(x1, y1, MOUSEEVENTF_LEFTDOWN)
      Sleep(35)
      let pressed = (GetAsyncKeyState(INT(VK_LBUTTON_KEY)) and 0x8000'i16) != 0
      if pressed:
        let moved = moveCursorExact(x2, y2, st)
        Sleep(25)
        sendMouseAbsEvent(x2, y2, MOUSEEVENTF_LEFTUP)
        Sleep(20)
        discard SetCursorPos(curPt.x, curPt.y)
        if not moved:
          return ("drag interrupted", %*{"ok": false, "error": "Interrupted by Esc"}, false)
      else:
        sendMouseAbsEvent(x1, y1, MOUSEEVENTF_LEFTUP)
        discard postDirectMouseDrag(x1, y1, x2, y2)
        discard SetCursorPos(curPt.x, curPt.y)
        dragMode = "postmessage_fallback"
    Sleep(65)
    return ("drag(" & $x1 & "," & $y1 & " -> " & $x2 & "," & $y2 & ")", %*{"ok": true, "drag_mode": dragMode}, true)

  of "scroll":
    let chk = st.checkAllowed()
    if not chk.ok:
      return ("scroll blocked: " & chk.err, %*{"ok": false, "error": chk.err}, false)
    if args.hasKey("x") and args.hasKey("y"):
      let (px, py) = normToPixel(mon, args{"x"}.getFloat(500.0), args{"y"}.getFloat(500.0))
      if not moveCursorExact(px, py, st):
        return ("scroll interrupted", %*{"ok": false, "error": "Interrupted by Esc"}, false)
      Sleep(20)
    let deltaY = args{"delta_y"}.getInt(-3)
    var inp: INPUT
    zeroMem(addr inp, sizeof(INPUT))
    inp.`type` = INPUT_MOUSE
    inp.u.mi.dwFlags = MOUSEEVENTF_WHEEL
    inp.u.mi.mouseData = cast[DWORD](int32(deltaY * 120))
    discard SendInput(1, addr inp, INT(sizeof(INPUT)))
    Sleep(60)
    return ("scroll(" & $deltaY & ")", %*{"ok": true, "delta_y": deltaY}, true)

  of "type_text":
    let chk = st.checkAllowed()
    if not chk.ok:
      return ("type_text blocked: " & chk.err, %*{"ok": false, "error": chk.err}, false)
    let txt = args{"text"}.getStr("")
    let res = typeUnicodeText(txt, st)
    if not res.ok:
      let incomplete = res.charsTyped > 0 and res.charsTyped < txt.len
      return ("type_text aborted: " & res.err, %*{
        "ok": false,
        "focus_changed_by_user": res.focusChanged,
        "incomplete_sentence": incomplete,
        "chars_typed": res.charsTyped,
        "expected_length": txt.len,
        "incomplete_text_typed": res.typedPrefix,
        "needs_cleanup_or_undo": incomplete,
        "error": res.err
      }, true)
    let preview = if txt.len > 32: txt[0 ..< 32] & "..." else: txt
    return ("type_text(\"" & preview & "\")", %*{
      "ok": true, "length": txt.len, "chars_typed": res.charsTyped,
      "incomplete_sentence": false
    }, true)

  of "press_key":
    let keys = args{"keys"}.getStr("")
    let res = pressKeyCombo(keys, st)
    if not res.ok:
      return ("press_key aborted: " & res.err, %*{"ok": false, "focus_changed_by_user": res.focusChanged, "error": res.err}, true)
    Sleep(60)
    return ("press_key(" & keys & ")", %*{"ok": true, "keys": keys}, true)

  of "open_app":
    let chk = st.checkAllowed()
    if not chk.ok:
      return ("open_app blocked: " & chk.err, %*{"ok": false, "error": chk.err}, false)
    let target = args{"target"}.getStr("").strip()
    let appArgs = args{"args"}.getStr("").strip()
    if target.len == 0:
      return ("open_app empty target", %*{"ok": false, "error": "Missing target"}, false)
    let verbW = toWide("open")
    let targetW = toWide(target)
    var argsW: seq[uint16]
    var pArgs: PCWSTR = nil
    if appArgs.len > 0:
      argsW = toWide(appArgs)
      pArgs = addr argsW[0]
    let res = cast[int64](ShellExecuteW(nil, addr verbW[0], addr targetW[0], pArgs, nil, SW_SHOWNORMAL))
    if res <= 32:
      return ("open_app failed(" & $res & "): " & target, %*{"ok": false, "error": "ShellExecuteW failed with code " & $res}, false)
    Sleep(300)
    return ("open_app(" & target & ")", %*{"ok": true, "target": target}, true)

  else:
    return ("unknown tool: " & name, %*{"ok": false, "error": "Unknown tool " & name}, false)
