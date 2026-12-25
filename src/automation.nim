## Pure Nim Win32 desktop automation (Skydive-like computer use) with Esc safety stop.
import std/[strutils, json, atomics]
import winapi, screen_capture

type
  AutomationState* = ref object
    enabled*: Atomic[bool]
    emergencyStopped*: Atomic[bool]
    targetMonitor*: RECT

proc newAutomationState*(monRect: RECT, enabled = true): AutomationState =
  result = AutomationState(targetMonitor: monRect)
  result.enabled.store(enabled)
  result.emergencyStopped.store(false)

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
  let cx = clamp(nx, 0.0, 1000.0) / 1000.0
  let cy = clamp(ny, 0.0, 1000.0) / 1000.0
  let px = rc.left + int32(cx * float(max(1'i32, rc.width - 1)))
  let py = rc.top + int32(cy * float(max(1'i32, rc.height - 1)))
  (px, py)

proc moveCursorSmooth*(tx, ty: int32, st: AutomationState): bool =
  var cur: POINT
  discard GetCursorPos(addr cur)
  let steps = 8
  for i in 1 .. steps:
    if isEscPressed() or st.emergencyStopped.load():
      st.emergencyStopped.store(true)
      return false
    let t = float(i) / float(steps)
    let x = cur.x + int32(float(tx - cur.x) * t)
    let y = cur.y + int32(float(ty - cur.y) * t)
    discard SetCursorPos(x, y)
    Sleep(8)
  return true

proc sendMouseButton*(downFlag, upFlag: DWORD) =
  var inputs: array[2, INPUT]
  zeroMem(addr inputs[0], sizeof(inputs))
  inputs[0].`type` = INPUT_MOUSE
  inputs[0].u.mi.dwFlags = downFlag
  inputs[1].`type` = INPUT_MOUSE
  inputs[1].u.mi.dwFlags = upFlag
  discard SendInput(2, addr inputs[0], INT(sizeof(INPUT)))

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

proc typeUnicodeText*(text: string, st: AutomationState): tuple[ok: bool, err: string] =
  let wide = toWide(text)
  for i in 0 ..< (wide.len - 1): # exclude trailing null
    if isEscPressed() or st.emergencyStopped.load():
      st.emergencyStopped.store(true)
      return (false, "Typing interrupted by Esc")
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
  return (true, "")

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

proc pressKeyCombo*(combo: string, st: AutomationState): tuple[ok: bool, err: string] =
  let chk = st.checkAllowed()
  if not chk.ok:
    return chk
  let parts = combo.split('+')
  var keys: seq[tuple[vk: WORD, extended: bool]] = @[]
  for p in parts:
    let parsed = parseKeyName(p)
    if parsed.vk == 0'u16:
      return (false, "Unknown key: " & p)
    keys.add(parsed)
  for k in keys:
    sendKeyEvent(k.vk, false, k.extended)
    Sleep(15)
  for i in countdown(keys.high, 0):
    sendKeyEvent(keys[i].vk, true, keys[i].extended)
    Sleep(15)
  return (true, "")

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
  case name
  of "get_active_window":
    let info = getActiveWindowInfo(st.targetMonitor)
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
    let (px, py) = normToPixel(st.targetMonitor, nx, ny)
    if not moveCursorSmooth(px, py, st):
      return ("move_mouse interrupted", %*{"ok": false, "error": "Interrupted by Esc"}, false)
    return ("move_mouse(" & $int(nx) & ", " & $int(ny) & ")", %*{"ok": true, "pixel_x": px, "pixel_y": py}, false)

  of "click":
    let chk = st.checkAllowed()
    if not chk.ok:
      return ("click blocked: " & chk.err, %*{"ok": false, "error": chk.err}, false)
    let nx = args{"x"}.getFloat(500.0)
    let ny = args{"y"}.getFloat(500.0)
    let button = args{"button"}.getStr("left").toLowerAscii()
    let dbl = args{"double_click"}.getBool(false)
    let (px, py) = normToPixel(st.targetMonitor, nx, ny)
    if not moveCursorSmooth(px, py, st):
      return ("click interrupted", %*{"ok": false, "error": "Interrupted by Esc"}, false)
    Sleep(25)
    let (downF, upF) = case button
      of "right": (MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP)
      of "middle": (MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP)
      else: (MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP)
    sendMouseButton(downF, upF)
    if dbl:
      Sleep(60)
      sendMouseButton(downF, upF)
    Sleep(80)
    let lbl = (if dbl: "dblclick" else: "click") & "(" & $int(nx) & "," & $int(ny) & "," & button & ")"
    return (lbl, %*{"ok": true, "pixel_x": px, "pixel_y": py, "button": button}, true)

  of "drag":
    let chk = st.checkAllowed()
    if not chk.ok:
      return ("drag blocked: " & chk.err, %*{"ok": false, "error": chk.err}, false)
    let (x1, y1) = normToPixel(st.targetMonitor, args{"from_x"}.getFloat(500.0), args{"from_y"}.getFloat(500.0))
    let (x2, y2) = normToPixel(st.targetMonitor, args{"to_x"}.getFloat(500.0), args{"to_y"}.getFloat(500.0))
    if not moveCursorSmooth(x1, y1, st):
      return ("drag interrupted", %*{"ok": false, "error": "Interrupted by Esc"}, false)
    var downInp: INPUT
    zeroMem(addr downInp, sizeof(INPUT))
    downInp.`type` = INPUT_MOUSE
    downInp.u.mi.dwFlags = MOUSEEVENTF_LEFTDOWN
    discard SendInput(1, addr downInp, INT(sizeof(INPUT)))
    Sleep(40)
    let moved = moveCursorSmooth(x2, y2, st)
    var upInp: INPUT
    zeroMem(addr upInp, sizeof(INPUT))
    upInp.`type` = INPUT_MOUSE
    upInp.u.mi.dwFlags = MOUSEEVENTF_LEFTUP
    discard SendInput(1, addr upInp, INT(sizeof(INPUT)))
    if not moved:
      return ("drag interrupted", %*{"ok": false, "error": "Interrupted by Esc"}, false)
    Sleep(60)
    return ("drag(" & $x1 & "," & $y1 & " -> " & $x2 & "," & $y2 & ")", %*{"ok": true}, true)

  of "scroll":
    let chk = st.checkAllowed()
    if not chk.ok:
      return ("scroll blocked: " & chk.err, %*{"ok": false, "error": chk.err}, false)
    if args.hasKey("x") and args.hasKey("y"):
      let (px, py) = normToPixel(st.targetMonitor, args{"x"}.getFloat(500.0), args{"y"}.getFloat(500.0))
      discard SetCursorPos(px, py)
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
      return ("type_text failed: " & res.err, %*{"ok": false, "error": res.err}, false)
    let preview = if txt.len > 32: txt[0 ..< 32] & "..." else: txt
    return ("type_text(\"" & preview & "\")", %*{"ok": true, "length": txt.len}, true)

  of "press_key":
    let keys = args{"keys"}.getStr("")
    let res = pressKeyCombo(keys, st)
    if not res.ok:
      return ("press_key failed: " & res.err, %*{"ok": false, "error": res.err}, false)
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
