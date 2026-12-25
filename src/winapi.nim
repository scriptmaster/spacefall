## Pure Nim bindings for native Windows APIs used by Spacefall:
## user32, gdi32, dwmapi, winmm, winhttp, gdiplus, ole32, shell32, kernel32.

{.push stdcall.}

type
  HANDLE* = pointer
  HWND* = pointer
  HDC* = pointer
  HBITMAP* = pointer
  HGDIOBJ* = pointer
  HBRUSH* = pointer
  HPEN* = pointer
  HFONT* = pointer
  HICON* = pointer
  HCURSOR* = pointer
  HINSTANCE* = pointer
  HMODULE* = pointer
  HMENU* = pointer
  HMONITOR* = pointer
  HGLOBAL* = pointer
  HINTERNET* = pointer
  HWAVEIN* = pointer
  HWAVEOUT* = pointer
  GpGraphics* = pointer
  GpBitmap* = pointer
  GpImage* = pointer
  GpSolidFill* = pointer
  GpBrush* = pointer
  GpPen* = pointer
  GpPath* = pointer
  GpFontFamily* = pointer
  GpFont* = pointer
  GpStringFormat* = pointer
  IStream* = pointer

  BOOL* = int32
  BYTE* = uint8
  WORD* = uint16
  DWORD* = uint32
  UINT* = uint32
  INT* = int32
  LONG* = int32
  ULONG* = uint32
  HRESULT* = int32
  LRESULT* = int64
  WPARAM* = uint64
  LPARAM* = int64
  ATOM* = uint16
  COLORREF* = uint32
  SIZE_T* = uint64
  ULONG_PTR* = uint64
  DWORD_PTR* = uint64
  PCWSTR* = ptr uint16
  PWSTR* = ptr uint16
  PCSTR* = cstring

  GUID* {.bycopy.} = object
    Data1*: uint32
    Data2*: uint16
    Data3*: uint16
    Data4*: array[8, uint8]

  POINT* {.bycopy.} = object
    x*: int32
    y*: int32

  SYSTEMTIME* {.bycopy.} = object
    wYear*: WORD
    wMonth*: WORD
    wDayOfWeek*: WORD
    wDay*: WORD
    wHour*: WORD
    wMinute*: WORD
    wSecond*: WORD
    wMilliseconds*: WORD

  SIZE* {.bycopy.} = object
    cx*: int32
    cy*: int32

  RECT* {.bycopy.} = object
    left*: int32
    top*: int32
    right*: int32
    bottom*: int32

  WNDPROC* = proc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.}

  WNDCLASSEXW* {.bycopy.} = object
    cbSize*: UINT
    style*: UINT
    lpfnWndProc*: WNDPROC
    cbClsExtra*: INT
    cbWndExtra*: INT
    hInstance*: HINSTANCE
    hIcon*: HICON
    hCursor*: HCURSOR
    hbrBackground*: HBRUSH
    lpszMenuName*: PCWSTR
    lpszClassName*: PCWSTR
    hIconSm*: HICON

  MSG* {.bycopy.} = object
    hwnd*: HWND
    message*: UINT
    wParam*: WPARAM
    lParam*: LPARAM
    time*: DWORD
    pt*: POINT

  PAINTSTRUCT* {.bycopy.} = object
    hdc*: HDC
    fErase*: BOOL
    rcPaint*: RECT
    fRestore*: BOOL
    fIncUpdate*: BOOL
    rgbReserved*: array[32, BYTE]

  ICONINFO* {.bycopy.} = object
    fIcon*: BOOL
    xHotspot*: DWORD
    yHotspot*: DWORD
    hbmMask*: HBITMAP
    hbmColor*: HBITMAP

  MONITORINFOEXW* {.bycopy.} = object
    cbSize*: DWORD
    rcMonitor*: RECT
    rcWork*: RECT
    dwFlags*: DWORD
    szDevice*: array[32, uint16]

  DISPLAY_DEVICEW* {.bycopy.} = object
    cb*: DWORD
    DeviceName*: array[32, uint16]
    DeviceString*: array[128, uint16]
    StateFlags*: DWORD
    DeviceID*: array[128, uint16]
    DeviceKey*: array[128, uint16]

  LUID* {.bycopy.} = object
    LowPart*: DWORD
    HighPart*: LONG

  DISPLAYCONFIG_RATIONAL* {.bycopy.} = object
    Numerator*: uint32
    Denominator*: uint32

  DISPLAYCONFIG_PATH_SOURCE_INFO* {.bycopy.} = object
    adapterId*: LUID
    id*: uint32
    modeInfoIdx*: uint32
    statusFlags*: uint32

  DISPLAYCONFIG_PATH_TARGET_INFO* {.bycopy.} = object
    adapterId*: LUID
    id*: uint32
    modeInfoIdx*: uint32
    outputTechnology*: uint32
    rotation*: uint32
    scaling*: uint32
    refreshRate*: DISPLAYCONFIG_RATIONAL
    scanLineOrdering*: uint32
    targetAvailable*: BOOL
    statusFlags*: uint32

  DISPLAYCONFIG_PATH_INFO* {.bycopy.} = object
    sourceInfo*: DISPLAYCONFIG_PATH_SOURCE_INFO
    targetInfo*: DISPLAYCONFIG_PATH_TARGET_INFO
    flags*: uint32

  DISPLAYCONFIG_MODE_INFO* {.bycopy.} = object
    infoType*: uint32
    id*: uint32
    adapterId*: LUID
    raw*: array[48, byte]

  DISPLAYCONFIG_DEVICE_INFO_HEADER* {.bycopy.} = object
    `type`*: int32
    size*: uint32
    adapterId*: LUID
    id*: uint32

  DISPLAYCONFIG_SOURCE_DEVICE_NAME* {.bycopy.} = object
    header*: DISPLAYCONFIG_DEVICE_INFO_HEADER
    viewGdiDeviceName*: array[32, uint16]

  DISPLAYCONFIG_TARGET_DEVICE_NAME* {.bycopy.} = object
    header*: DISPLAYCONFIG_DEVICE_INFO_HEADER
    flags*: uint32
    outputTechnology*: uint32
    edidManufactureId*: uint16
    edidProductCodeId*: uint16
    connectorInstance*: uint32
    monitorFriendlyDeviceName*: array[64, uint16]
    monitorDevicePath*: array[128, uint16]

  MONITORENUMPROC* = proc(hMon: HMONITOR, hdcMon: HDC, lprcMon: ptr RECT, dwData: LPARAM): BOOL {.stdcall.}

  BITMAPINFOHEADER* {.bycopy.} = object
    biSize*: DWORD
    biWidth*: LONG
    biHeight*: LONG
    biPlanes*: WORD
    biBitCount*: WORD
    biCompression*: DWORD
    biSizeImage*: DWORD
    biXPelsPerMeter*: LONG
    biYPelsPerMeter*: LONG
    biClrUsed*: DWORD
    biClrImportant*: DWORD

  RGBQUAD* {.bycopy.} = object
    rgbBlue*: BYTE
    rgbGreen*: BYTE
    rgbRed*: BYTE
    rgbReserved*: BYTE

  BITMAPINFO* {.bycopy.} = object
    bmiHeader*: BITMAPINFOHEADER
    bmiColors*: array[1, RGBQUAD]

  BLENDFUNCTION* {.bycopy.} = object
    BlendOp*: BYTE
    BlendFlags*: BYTE
    SourceConstantAlpha*: BYTE
    AlphaFormat*: BYTE

  # WinMM audio
  WAVEFORMATEX* {.packed, bycopy.} = object
    wFormatTag*: WORD
    nChannels*: WORD
    nSamplesPerSec*: DWORD
    nAvgBytesPerSec*: DWORD
    nBlockAlign*: WORD
    wBitsPerSample*: WORD
    cbSize*: WORD

  WAVEHDR* {.bycopy.} = object
    lpData*: pointer
    dwBufferLength*: DWORD
    dwBytesRecorded*: DWORD
    dwUser*: DWORD_PTR
    dwFlags*: DWORD
    dwLoops*: DWORD
    lpNext*: pointer
    reserved*: DWORD_PTR

  WAVEINCAPSW* {.packed, bycopy.} = object
    wMid*: WORD
    wPid*: WORD
    vDriverVersion*: UINT
    szPname*: array[32, uint16]
    dwFormats*: DWORD
    wChannels*: WORD
    wReserved1*: WORD

  # SendInput structures (x64 Windows exact layout: sizeof(INPUT) == 40)
  MOUSEINPUT* {.bycopy.} = object
    dx*: LONG
    dy*: LONG
    mouseData*: DWORD
    dwFlags*: DWORD
    time*: DWORD
    pad0: DWORD
    dwExtraInfo*: ULONG_PTR

  KEYBDINPUT* {.bycopy.} = object
    wVk*: WORD
    wScan*: WORD
    dwFlags*: DWORD
    time*: DWORD
    pad0: DWORD
    dwExtraInfo*: ULONG_PTR
    pad1: uint64

  INPUT_UNION* {.union, bycopy.} = object
    mi*: MOUSEINPUT
    ki*: KEYBDINPUT

  INPUT* {.bycopy.} = object
    `type`*: DWORD
    pad0: DWORD
    u*: INPUT_UNION

  # GDI+ structures
  GdiplusStartupInput* {.bycopy.} = object
    GdiplusVersion*: uint32
    pad0: uint32
    DebugEventCallback*: pointer
    SuppressBackgroundThread*: BOOL
    SuppressExternalCodecs*: BOOL

  RectF* {.bycopy.} = object
    X*: cfloat
    Y*: cfloat
    Width*: cfloat
    Height*: cfloat

  EncoderParameter* {.bycopy.} = object
    Guid*: GUID
    NumberOfValues*: ULONG
    Type*: ULONG
    Value*: pointer

  EncoderParameters* {.bycopy.} = object
    Count*: ULONG
    pad0: ULONG
    Parameter*: array[1, EncoderParameter]

  STATSTG* {.bycopy.} = object
    pwcsName*: PWSTR
    `type`*: DWORD
    cbSize*: uint64
    mtime*: uint64
    ctime*: uint64
    atime*: uint64
    grfMode*: DWORD
    grfLocksSupported*: DWORD
    clsid*: GUID
    grfStateBits*: DWORD
    reserved*: DWORD

  # COM IStream vtable subset for Read / Seek / Stat / Release
  IStreamVtbl* {.bycopy.} = object
    QueryInterface*: proc(self: pointer, riid: ptr GUID, ppvObject: ptr pointer): HRESULT {.stdcall, gcsafe.}
    AddRef*: proc(self: pointer): ULONG {.stdcall, gcsafe.}
    Release*: proc(self: pointer): ULONG {.stdcall, gcsafe.}
    Read*: proc(self: pointer, pv: pointer, cb: ULONG, pcbRead: ptr ULONG): HRESULT {.stdcall, gcsafe.}
    Write*: proc(self: pointer, pv: pointer, cb: ULONG, pcbWritten: ptr ULONG): HRESULT {.stdcall, gcsafe.}
    Seek*: proc(self: pointer, dlibMove: int64, dwOrigin: DWORD, plibNewPosition: ptr uint64): HRESULT {.stdcall, gcsafe.}
    SetSize*: proc(self: pointer, libNewSize: uint64): HRESULT {.stdcall, gcsafe.}
    CopyTo*: proc(self: pointer, pstm: pointer, cb: uint64, pcbRead: ptr uint64, pcbWritten: ptr uint64): HRESULT {.stdcall, gcsafe.}
    Commit*: proc(self: pointer, grfCommitFlags: DWORD): HRESULT {.stdcall, gcsafe.}
    Revert*: proc(self: pointer): HRESULT {.stdcall, gcsafe.}
    LockRegion*: proc(self: pointer, libOffset: uint64, cb: uint64, dwLockType: DWORD): HRESULT {.stdcall, gcsafe.}
    UnlockRegion*: proc(self: pointer, libOffset: uint64, cb: uint64, dwLockType: DWORD): HRESULT {.stdcall, gcsafe.}
    Stat*: proc(self: pointer, pstatstg: ptr STATSTG, grfStatFlag: DWORD): HRESULT {.stdcall, gcsafe.}

  IStreamObj* {.bycopy.} = object
    lpVtbl*: ptr IStreamVtbl

  # WinHTTP WebSocket buffer types
  WINHTTP_WEB_SOCKET_BUFFER_TYPE* = distinct int32

when defined(amd64):
  static:
    doAssert sizeof(INPUT) == 40
    doAssert sizeof(WAVEHDR) == 48
    doAssert sizeof(WAVEFORMATEX) == 18
    doAssert sizeof(WAVEINCAPSW) == 80
    doAssert sizeof(MONITORINFOEXW) == 104
    doAssert sizeof(DISPLAY_DEVICEW) == 840
    doAssert sizeof(DISPLAYCONFIG_PATH_INFO) == 72
    doAssert sizeof(DISPLAYCONFIG_MODE_INFO) == 64
    doAssert sizeof(DISPLAYCONFIG_SOURCE_DEVICE_NAME) == 84
    doAssert sizeof(DISPLAYCONFIG_TARGET_DEVICE_NAME) == 420
    doAssert sizeof(GdiplusStartupInput) == 24
    doAssert sizeof(EncoderParameters) == 40

# ---- Constants ----
const
  # Window styles
  WS_OVERLAPPED* = 0x00000000'u32
  WS_CAPTION* = 0x00C00000'u32
  WS_SYSMENU* = 0x00080000'u32
  WS_MINIMIZEBOX* = 0x00020000'u32
  WS_BORDER* = 0x00800000'u32
  WS_VSCROLL* = 0x00200000'u32
  WS_POPUP* = 0x80000000'u32
  WS_VISIBLE* = 0x10000000'u32
  WS_CLIPCHILDREN* = 0x02000000'u32
  WS_CLIPSIBLINGS* = 0x04000000'u32
  WS_CHILD* = 0x40000000'u32
  WS_TABSTOP* = 0x00010000'u32
  WS_DISABLED* = 0x08000000'u32
  ES_AUTOHSCROLL* = 0x0080'u32
  ES_AUTOVSCROLL* = 0x0040'u32
  ES_MULTILINE* = 0x0004'u32
  ES_READONLY* = 0x0800'u32
  ES_LEFT* = 0x0000'u32
  BS_PUSHBUTTON* = 0x0000'u32
  BS_DEFPUSHBUTTON* = 0x0001'u32
  BS_AUTOCHECKBOX* = 0x0003'u32
  CBS_DROPDOWN* = 0x0002'u32
  CBS_DROPDOWNLIST* = 0x0003'u32
  CBS_HASSTRINGS* = 0x0200'u32
  SS_LEFT* = 0x0000'u32
  BM_GETCHECK* = 0x00F0'u32
  BM_SETCHECK* = 0x00F1'u32
  BST_CHECKED* = 1'u64
  BST_UNCHECKED* = 0'u64
  CB_ADDSTRING* = 0x0143'u32
  CB_RESETCONTENT* = 0x014B'u32
  CB_SETCURSEL* = 0x014E'u32
  CB_GETCURSEL* = 0x0147'u32
  CBN_SELCHANGE* = 1'u32
  WM_CTLCOLORSTATIC* = 0x0138'u32
  WM_CTLCOLORBTN* = 0x0135'u32
  WM_CTLCOLORLISTBOX* = 0x0134'u32
  WM_CTLCOLORDLG* = 0x0136'u32
  WS_EX_CLIENTEDGE* = 0x00000200'u32
  MB_OK* = 0x00000000'u32
  MB_ICONINFORMATION* = 0x00000040'u32
  MB_ICONERROR* = 0x00000010'u32

  WS_EX_TOPMOST* = 0x00000008'u32
  WS_EX_TRANSPARENT* = 0x00000020'u32
  WS_EX_TOOLWINDOW* = 0x00000080'u32
  WS_EX_APPWINDOW* = 0x00040000'u32
  WS_EX_LAYERED* = 0x00080000'u32
  WS_EX_NOACTIVATE* = 0x08000000'u32

  CS_HREDRAW* = 0x0002'u32
  CS_VREDRAW* = 0x0001'u32
  CS_DBLCLKS* = 0x0008'u32

  SW_SHOW* = 5'i32
  SW_MINIMIZE* = 6'i32
  SW_RESTORE* = 9'i32
  SW_SHOWNORMAL* = 1'i32

  HWND_TOPMOST* = cast[HWND](-1)
  HWND_NOTOPMOST* = cast[HWND](-2)
  SWP_NOSIZE* = 0x0001'u32
  SWP_NOMOVE* = 0x0002'u32
  SWP_NOACTIVATE* = 0x0010'u32
  SWP_SHOWWINDOW* = 0x0040'u32

  LWA_COLORKEY* = 0x00000001'u32
  LWA_ALPHA* = 0x00000002'u32
  ULW_ALPHA* = 0x00000002'u32
  AC_SRC_OVER* = 0x00'u8
  AC_SRC_ALPHA* = 0x01'u8

  # Window messages
  WM_CREATE* = 0x0001'u32
  WM_DESTROY* = 0x0002'u32
  WM_SIZE* = 0x0005'u32
  WM_SETFOCUS* = 0x0007'u32
  WM_PAINT* = 0x000F'u32
  WM_CLOSE* = 0x0010'u32
  WM_QUIT* = 0x0012'u32
  WM_ERASEBKGND* = 0x0014'u32
  WM_SETCURSOR* = 0x0020'u32
  WM_SETFONT* = 0x0030'u32
  WM_SETICON* = 0x0080'u32
  WM_NCHITTEST* = 0x0084'u32
  WM_KEYDOWN* = 0x0100'u32
  WM_CHAR* = 0x0102'u32
  WM_COMMAND* = 0x0111'u32
  WM_TIMER* = 0x0113'u32
  WM_CTLCOLOREDIT* = 0x0133'u32
  WM_MOUSEMOVE* = 0x0200'u32
  WM_LBUTTONDOWN* = 0x0201'u32
  WM_LBUTTONUP* = 0x0202'u32
  WM_LBUTTONDBLCLK* = 0x0203'u32
  WM_RBUTTONUP* = 0x0205'u32
  WM_MOUSEWHEEL* = 0x020A'u32
  WM_MOUSELEAVE* = 0x02A3'u32
  WM_EXITSIZEMOVE* = 0x0232'u32
  WM_HOTKEY* = 0x0312'u32
  WM_USER* = 0x0400'u32

  ICON_SMALL* = 0'u64
  ICON_BIG* = 1'u64

  MF_STRING* = 0x0000'u32
  MF_GRAYED* = 0x0001'u32
  MF_DISABLED* = 0x0002'u32
  MF_CHECKED* = 0x0008'u32
  MF_POPUP* = 0x0010'u32
  MF_SEPARATOR* = 0x0800'u32
  TPM_RIGHTBUTTON* = 0x0002'u32
  TPM_RETURNCMD* = 0x0100'u32
  TPM_NONOTIFY* = 0x0080'u32

  DT_LEFT* = 0x0000'u32
  DT_VCENTER* = 0x0004'u32
  DT_SINGLELINE* = 0x0020'u32

  HTCLIENT* = 1'i64
  HTCAPTION* = 2'i64

  GWL_WNDPROC* = -4'i32
  GWLP_WNDPROC* = -4'i32

  IDC_ARROW* = cast[PCWSTR](32512)
  IDC_HAND* = cast[PCWSTR](32649)

  # Monitor & System metrics
  MONITORINFOF_PRIMARY* = 0x00000001'u32
  EDD_GET_DEVICE_INTERFACE_NAME* = 0x00000001'u32
  QDC_ONLY_ACTIVE_PATHS* = 0x00000002'u32
  DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME* = 1'i32
  DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME* = 2'i32
  SM_XVIRTUALSCREEN* = 76'i32
  SM_YVIRTUALSCREEN* = 77'i32
  SM_CXVIRTUALSCREEN* = 78'i32
  SM_CYVIRTUALSCREEN* = 79'i32

  # DWM
  DWMWA_USE_IMMERSIVE_DARK_MODE* = 20'u32
  DWMWA_WINDOW_CORNER_PREFERENCE* = 33'u32
  DWMWA_BORDER_COLOR* = 34'u32
  DWMWCP_ROUND* = 2'u32

  # GDI
  SRCCOPY* = 0x00CC0020'u32
  CAPTUREBLT* = 0x40000000'u32
  BI_RGB* = 0'u32
  DIB_RGB_COLORS* = 0'u32
  TRANSPARENT* = 1'i32
  FW_NORMAL* = 400'i32
  FW_SEMIBOLD* = 600'i32
  DEFAULT_CHARSET* = 1'u32
  OUT_DEFAULT_PRECIS* = 0'u32
  CLIP_DEFAULT_PRECIS* = 0'u32
  CLEARTYPE_QUALITY* = 5'u32
  DEFAULT_PITCH* = 0'u32

  # Hotkeys / Keys
  MOD_NONE* = 0x0000'u32
  MOD_ALT* = 0x0001'u32
  MOD_CONTROL* = 0x0002'u32
  MOD_SHIFT* = 0x0004'u32
  MOD_NOREPEAT* = 0x4000'u32

  VK_BACK* = 0x08'u16
  VK_TAB* = 0x09'u16
  VK_RETURN* = 0x0D'u16
  VK_SHIFT* = 0x10'u16
  VK_CONTROL* = 0x11'u16
  VK_MENU* = 0x12'u16 # Alt
  VK_ESCAPE* = 0x1B'u16
  VK_SPACE* = 0x20'u16
  VK_PRIOR* = 0x21'u16 # PageUp
  VK_NEXT* = 0x22'u16  # PageDown
  VK_END* = 0x23'u16
  VK_HOME* = 0x24'u16
  VK_LEFT* = 0x25'u16
  VK_UP* = 0x26'u16
  VK_RIGHT* = 0x27'u16
  VK_DOWN* = 0x28'u16
  VK_DELETE* = 0x2E'u16
  VK_LWIN* = 0x5B'u16
  VK_F1* = 0x70'u16

  GA_ROOT* = 2'u32
  DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2* = cast[HANDLE](-4)

  # SendInput flags
  INPUT_MOUSE* = 0'u32
  INPUT_KEYBOARD* = 1'u32

  MOUSEEVENTF_MOVE* = 0x0001'u32
  MOUSEEVENTF_LEFTDOWN* = 0x0002'u32
  MOUSEEVENTF_LEFTUP* = 0x0004'u32
  MOUSEEVENTF_RIGHTDOWN* = 0x0008'u32
  MOUSEEVENTF_RIGHTUP* = 0x0010'u32
  MOUSEEVENTF_MIDDLEDOWN* = 0x0020'u32
  MOUSEEVENTF_MIDDLEUP* = 0x0040'u32
  MOUSEEVENTF_WHEEL* = 0x0800'u32
  MOUSEEVENTF_ABSOLUTE* = 0x8000'u32
  MOUSEEVENTF_VIRTUALDESK* = 0x4000'u32

  KEYEVENTF_EXTENDEDKEY* = 0x0001'u32
  KEYEVENTF_KEYUP* = 0x0002'u32
  KEYEVENTF_UNICODE* = 0x0004'u32

  # WinMM
  WAVE_MAPPER* = 0xFFFFFFFF'u32
  WAVE_FORMAT_PCM* = 1'u16
  CALLBACK_EVENT* = 0x00050000'u32
  CALLBACK_NULL* = 0x00000000'u32
  WHDR_DONE* = 0x00000001'u32
  WHDR_PREPARED* = 0x00000002'u32
  MMSYSERR_NOERROR* = 0'u32

  # Kernel32 sync
  WAIT_OBJECT_0* = 0'u32
  WAIT_TIMEOUT* = 0x00000102'u32

  # WinHTTP
  WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY* = 4'u32
  WINHTTP_ACCESS_TYPE_DEFAULT_PROXY* = 0'u32
  WINHTTP_FLAG_SECURE* = 0x00800000'u32
  WINHTTP_OPTION_UPGRADE_TO_WEB_SOCKET* = 114'u32
  WINHTTP_ADDREQ_FLAG_ADD* = 0x20000000'u32
  WINHTTP_ADDREQ_FLAG_REPLACE* = 0x80000000'u32
  WINHTTP_QUERY_STATUS_CODE* = 19'u32
  WINHTTP_QUERY_FLAG_NUMBER* = 0x20000000'u32

  WINHTTP_WEB_SOCKET_BINARY_MESSAGE_BUFFER_TYPE* = WINHTTP_WEB_SOCKET_BUFFER_TYPE(0)
  WINHTTP_WEB_SOCKET_BINARY_FRAGMENT_BUFFER_TYPE* = WINHTTP_WEB_SOCKET_BUFFER_TYPE(1)
  WINHTTP_WEB_SOCKET_UTF8_MESSAGE_BUFFER_TYPE* = WINHTTP_WEB_SOCKET_BUFFER_TYPE(2)
  WINHTTP_WEB_SOCKET_UTF8_FRAGMENT_BUFFER_TYPE* = WINHTTP_WEB_SOCKET_BUFFER_TYPE(3)
  WINHTTP_WEB_SOCKET_CLOSE_BUFFER_TYPE* = WINHTTP_WEB_SOCKET_BUFFER_TYPE(4)
  WINHTTP_WEB_SOCKET_SUCCESS_CLOSE_STATUS* = 1000'u16

  # GDI+
  SmoothingModeAntiAlias* = 4'i32
  TextRenderingHintClearTypeGridFit* = 5'i32
  InterpolationModeBilinear* = 3'i32
  InterpolationModeHighQualityBilinear* = 6'i32
  UnitPixel* = 2'i32
  FontStyleRegular* = 0'i32
  FontStyleBold* = 1'i32
  StringAlignmentNear* = 0'i32
  StringAlignmentCenter* = 1'i32
  StringAlignmentFar* = 2'i32
  StringTrimmingEllipsisCharacter* = 3'i32
  PixelFormat32bppARGB* = 0x0026200A'i32
  EncoderParameterValueTypeLong* = 4'u32

  # JPEG Encoder CLSID: {557CF401-1A04-11D3-9A73-0000F81EF32E}
  CLSID_JPEG_ENCODER* = GUID(
    Data1: 0x557CF401'u32,
    Data2: 0x1A04'u16,
    Data3: 0x11D3'u16,
    Data4: [0x9A'u8, 0x73, 0x00, 0x00, 0xF8, 0x1E, 0xF3, 0x2E]
  )
  # EncoderQuality GUID: {1D5BE4B5-FA4A-452D-9CDD-5DB35105E7EB}
  ENCODER_QUALITY* = GUID(
    Data1: 0x1D5BE4B5'u32,
    Data2: 0xFA4A'u16,
    Data3: 0x452D'u16,
    Data4: [0x9C'u8, 0xDD, 0x5D, 0xB3, 0x51, 0x05, 0xE7, 0xEB]
  )

proc `==`*(a, b: WINHTTP_WEB_SOCKET_BUFFER_TYPE): bool = int32(a) == int32(b)

# ---- Helpers for UTF-16 Wide Strings ----
proc toWide*(s: string): seq[uint16] =
  ## Converts UTF-8 Nim string to null-terminated UTF-16 sequence.
  result = newSeqOfCap[uint16](s.len + 1)
  var i = 0
  while i < s.len:
    let c = uint8(s[i])
    var cp: uint32
    if c < 0x80'u8:
      cp = c
      inc i
    elif (c and 0xE0'u8) == 0xC0'u8 and i + 1 < s.len:
      cp = (uint32(c and 0x1F'u8) shl 6) or uint32(uint8(s[i + 1]) and 0x3F'u8)
      i += 2
    elif (c and 0xF0'u8) == 0xE0'u8 and i + 2 < s.len:
      cp = (uint32(c and 0x0F'u8) shl 12) or
           (uint32(uint8(s[i + 1]) and 0x3F'u8) shl 6) or
           uint32(uint8(s[i + 2]) and 0x3F'u8)
      i += 3
    elif (c and 0xF8'u8) == 0xF0'u8 and i + 3 < s.len:
      cp = (uint32(c and 0x07'u8) shl 18) or
           (uint32(uint8(s[i + 1]) and 0x3F'u8) shl 12) or
           (uint32(uint8(s[i + 2]) and 0x3F'u8) shl 6) or
           uint32(uint8(s[i + 3]) and 0x3F'u8)
      i += 4
    else:
      cp = 0xFFFD'u32
      inc i
    if cp <= 0xFFFF'u32:
      result.add(uint16(cp))
    else:
      let adj = cp - 0x10000'u32
      result.add(uint16(0xD800'u32 + (adj shr 10)))
      result.add(uint16(0xDC00'u32 + (adj and 0x3FF'u32)))
  result.add(0'u16)

proc fromWide*(buf: openArray[uint16]): string =
  ## Converts null-terminated UTF-16 buffer to UTF-8 Nim string.
  result = ""
  var i = 0
  while i < buf.len and buf[i] != 0'u16:
    let w1 = uint32(buf[i])
    inc i
    var cp = w1
    if w1 >= 0xD800'u32 and w1 <= 0xDBFF'u32 and i < buf.len:
      let w2 = uint32(buf[i])
      if w2 >= 0xDC00'u32 and w2 <= 0xDFFF'u32:
        cp = 0x10000'u32 + ((w1 - 0xD800'u32) shl 10) + (w2 - 0xDC00'u32)
        inc i
    if cp < 0x80'u32:
      result.add(chr(cp))
    elif cp < 0x800'u32:
      result.add(chr(0xC0'u32 or (cp shr 6)))
      result.add(chr(0x80'u32 or (cp and 0x3F'u32)))
    elif cp < 0x10000'u32:
      result.add(chr(0xE0'u32 or (cp shr 12)))
      result.add(chr(0x80'u32 or ((cp shr 6) and 0x3F'u32)))
      result.add(chr(0x80'u32 or (cp and 0x3F'u32)))
    else:
      result.add(chr(0xF0'u32 or (cp shr 18)))
      result.add(chr(0x80'u32 or ((cp shr 12) and 0x3F'u32)))
      result.add(chr(0x80'u32 or ((cp shr 6) and 0x3F'u32)))
      result.add(chr(0x80'u32 or (cp and 0x3F'u32)))

template wstr*(s: string): PCWSTR =
  cast[PCWSTR](unsafeAddr s[0])

proc RGB*(r, g, b: uint8): COLORREF {.inline.} =
  uint32(r) or (uint32(g) shl 8) or (uint32(b) shl 16)

proc ARGB*(a, r, g, b: uint8): uint32 {.inline.} =
  (uint32(a) shl 24) or (uint32(r) shl 16) or (uint32(g) shl 8) or uint32(b)

# ---- kernel32.dll ----
proc GetModuleHandleW*(lpModuleName: PCWSTR): HMODULE {.dynlib: "kernel32.dll", importc.}
proc GetLastError*(): DWORD {.dynlib: "kernel32.dll", importc.}
proc CreateEventW*(lpEventAttributes: pointer, bManualReset: BOOL, bInitialState: BOOL, lpName: PCWSTR): HANDLE {.dynlib: "kernel32.dll", importc.}
proc SetEvent*(hEvent: HANDLE): BOOL {.dynlib: "kernel32.dll", importc.}
proc WaitForSingleObject*(hHandle: HANDLE, dwMilliseconds: DWORD): DWORD {.dynlib: "kernel32.dll", importc.}
proc CloseHandle*(hObject: HANDLE): BOOL {.dynlib: "kernel32.dll", importc.}
proc Sleep*(dwMilliseconds: DWORD) {.dynlib: "kernel32.dll", importc.}
proc GlobalLock*(hMem: HGLOBAL): pointer {.dynlib: "kernel32.dll", importc.}
proc GlobalUnlock*(hMem: HGLOBAL): BOOL {.dynlib: "kernel32.dll", importc.}
proc GlobalSize*(hMem: HGLOBAL): SIZE_T {.dynlib: "kernel32.dll", importc.}
proc GetLocalTime*(lpSystemTime: ptr SYSTEMTIME) {.dynlib: "kernel32.dll", importc.}

# ---- user32.dll ----
proc SetProcessDPIAware*(): BOOL {.dynlib: "user32.dll", importc.}
proc SetProcessDpiAwarenessContext*(value: HANDLE): BOOL {.dynlib: "user32.dll", importc.}
proc WindowFromPoint*(Point: POINT): HWND {.dynlib: "user32.dll", importc.}
proc GetAncestor*(hwnd: HWND, gaFlags: UINT): HWND {.dynlib: "user32.dll", importc.}
proc GetClassNameW*(hWnd: HWND, lpClassName: PWSTR, nMaxCount: INT): INT {.dynlib: "user32.dll", importc.}
proc RegisterClassExW*(lpwcx: ptr WNDCLASSEXW): ATOM {.dynlib: "user32.dll", importc.}
proc CreateWindowExW*(dwExStyle: DWORD, lpClassName: PCWSTR, lpWindowName: PCWSTR,
  dwStyle: DWORD, X, Y, nWidth, nHeight: INT, hWndParent: HWND, hMenu: HMENU,
  hInstance: HINSTANCE, lpParam: pointer): HWND {.dynlib: "user32.dll", importc.}
proc ShowWindow*(hWnd: HWND, nCmdShow: INT): BOOL {.dynlib: "user32.dll", importc.}
proc UpdateWindow*(hWnd: HWND): BOOL {.dynlib: "user32.dll", importc.}
proc DestroyWindow*(hWnd: HWND): BOOL {.dynlib: "user32.dll", importc.}
proc DefWindowProcW*(hWnd: HWND, Msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.dynlib: "user32.dll", importc.}
proc CallWindowProcW*(lpPrevWndFunc: WNDPROC, hWnd: HWND, Msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.dynlib: "user32.dll", importc.}
proc SetWindowLongPtrW*(hWnd: HWND, nIndex: INT, dwNewLong: int64): int64 {.dynlib: "user32.dll", importc.}
proc GetMessageW*(lpMsg: ptr MSG, hWnd: HWND, wMsgFilterMin, wMsgFilterMax: UINT): BOOL {.dynlib: "user32.dll", importc.}
proc TranslateMessage*(lpMsg: ptr MSG): BOOL {.dynlib: "user32.dll", importc.}
proc DispatchMessageW*(lpMsg: ptr MSG): LRESULT {.dynlib: "user32.dll", importc.}
proc PostQuitMessage*(nExitCode: INT) {.dynlib: "user32.dll", importc.}
proc PostMessageW*(hWnd: HWND, Msg: UINT, wParam: WPARAM, lParam: LPARAM): BOOL {.dynlib: "user32.dll", importc.}
proc SendMessageW*(hWnd: HWND, Msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.dynlib: "user32.dll", importc.}
proc InvalidateRect*(hWnd: HWND, lpRect: ptr RECT, bErase: BOOL): BOOL {.dynlib: "user32.dll", importc.}
proc BeginPaint*(hWnd: HWND, lpPaint: ptr PAINTSTRUCT): HDC {.dynlib: "user32.dll", importc.}
proc EndPaint*(hWnd: HWND, lpPaint: ptr PAINTSTRUCT): BOOL {.dynlib: "user32.dll", importc.}
proc GetClientRect*(hWnd: HWND, lpRect: ptr RECT): BOOL {.dynlib: "user32.dll", importc.}
proc GetWindowRect*(hWnd: HWND, lpRect: ptr RECT): BOOL {.dynlib: "user32.dll", importc.}
proc SetWindowPos*(hWnd: HWND, hWndInsertAfter: HWND, X, Y, cx, cy: INT, uFlags: UINT): BOOL {.dynlib: "user32.dll", importc.}
proc MoveWindow*(hWnd: HWND, X, Y, nWidth, nHeight: INT, bRepaint: BOOL): BOOL {.dynlib: "user32.dll", importc.}
proc SetLayeredWindowAttributes*(hWnd: HWND, crKey: COLORREF, bAlpha: BYTE, dwFlags: DWORD): BOOL {.dynlib: "user32.dll", importc.}
proc UpdateLayeredWindow*(hWnd: HWND, hdcDst: HDC, pptDst: ptr POINT, psize: ptr SIZE,
  hdcSrc: HDC, pptSrc: ptr POINT, crKey: COLORREF, pblend: ptr BLENDFUNCTION, dwFlags: DWORD): BOOL {.dynlib: "user32.dll", importc.}
proc LoadCursorW*(hInstance: HINSTANCE, lpCursorName: PCWSTR): HCURSOR {.dynlib: "user32.dll", importc.}
proc SetCursor*(hCursor: HCURSOR): HCURSOR {.dynlib: "user32.dll", importc.}
proc SetTimer*(hWnd: HWND, nIDEvent: uint64, uElapse: UINT, lpTimerFunc: pointer): uint64 {.dynlib: "user32.dll", importc.}
proc KillTimer*(hWnd: HWND, uIDEvent: uint64): BOOL {.dynlib: "user32.dll", importc.}
proc SetFocus*(hWnd: HWND): HWND {.dynlib: "user32.dll", importc.}
proc GetWindowTextLengthW*(hWnd: HWND): INT {.dynlib: "user32.dll", importc.}
proc GetWindowTextW*(hWnd: HWND, lpString: PWSTR, nMaxCount: INT): INT {.dynlib: "user32.dll", importc.}
proc SetWindowTextW*(hWnd: HWND, lpString: PCWSTR): BOOL {.dynlib: "user32.dll", importc.}
proc ScreenToClient*(hWnd: HWND, lpPoint: ptr POINT): BOOL {.dynlib: "user32.dll", importc.}
proc GetCursorPos*(lpPoint: ptr POINT): BOOL {.dynlib: "user32.dll", importc.}
proc SetCursorPos*(X, Y: INT): BOOL {.dynlib: "user32.dll", importc.}
proc GetDC*(hWnd: HWND): HDC {.dynlib: "user32.dll", importc.}
proc ReleaseDC*(hWnd: HWND, hDC: HDC): INT {.dynlib: "user32.dll", importc.}
proc EnumDisplayMonitors*(hdc: HDC, lprcClip: ptr RECT, lpfnEnum: MONITORENUMPROC, dwData: LPARAM): BOOL {.dynlib: "user32.dll", importc.}
proc GetMonitorInfoW*(hMonitor: HMONITOR, lpmi: ptr MONITORINFOEXW): BOOL {.dynlib: "user32.dll", importc.}
proc EnumDisplayDevicesW*(lpDevice: PCWSTR, iDevNum: DWORD, lpDisplayDevice: ptr DISPLAY_DEVICEW, dwFlags: DWORD): BOOL {.dynlib: "user32.dll", importc.}
proc GetDisplayConfigBufferSizes*(flags: uint32, numPathArrayElements: ptr uint32, numModeInfoArrayElements: ptr uint32): LONG {.dynlib: "user32.dll", importc.}
proc QueryDisplayConfig*(flags: uint32, numPathArrayElements: ptr uint32, pathArray: ptr DISPLAYCONFIG_PATH_INFO,
  numModeInfoArrayElements: ptr uint32, modeInfoArray: ptr DISPLAYCONFIG_MODE_INFO, currentTopologyId: pointer): LONG {.dynlib: "user32.dll", importc.}
proc DisplayConfigGetDeviceInfo*(requestPacket: pointer): LONG {.dynlib: "user32.dll", importc.}
proc GetSystemMetrics*(nIndex: INT): INT {.dynlib: "user32.dll", importc.}
proc SendInput*(cInputs: UINT, pInputs: ptr INPUT, cbSize: INT): UINT {.dynlib: "user32.dll", importc.}
proc GetForegroundWindow*(): HWND {.dynlib: "user32.dll", importc.}
proc RegisterHotKey*(hWnd: HWND, id: INT, fsModifiers: UINT, vk: UINT): BOOL {.dynlib: "user32.dll", importc.}
proc UnregisterHotKey*(hWnd: HWND, id: INT): BOOL {.dynlib: "user32.dll", importc.}
proc GetAsyncKeyState*(vKey: INT): int16 {.dynlib: "user32.dll", importc.}
proc CreatePopupMenu*(): HMENU {.dynlib: "user32.dll", importc.}
proc AppendMenuW*(hMenu: HMENU, uFlags: UINT, uIDNewItem: uint64, lpNewItem: PCWSTR): BOOL {.dynlib: "user32.dll", importc.}
proc TrackPopupMenu*(hMenu: HMENU, uFlags: UINT, x, y, nReserved: INT, hWnd: HWND, prcRect: ptr RECT): BOOL {.dynlib: "user32.dll", importc.}
proc DestroyMenu*(hMenu: HMENU): BOOL {.dynlib: "user32.dll", importc.}
proc SetForegroundWindow*(hWnd: HWND): BOOL {.dynlib: "user32.dll", importc.}
proc CreateIconIndirect*(piconinfo: ptr ICONINFO): HICON {.dynlib: "user32.dll", importc.}
proc DestroyIcon*(hIcon: HICON): BOOL {.dynlib: "user32.dll", importc.}
proc DrawTextW*(hdc: HDC, lpchText: PCWSTR, cchText: INT, lprc: ptr RECT, format: UINT): INT {.dynlib: "user32.dll", importc.}
proc FillRect*(hDC: HDC, lprc: ptr RECT, hbr: HBRUSH): INT {.dynlib: "user32.dll", importc.}
proc EnableWindow*(hWnd: HWND, bEnable: BOOL): BOOL {.dynlib: "user32.dll", importc.}
proc MessageBoxW*(hWnd: HWND, lpText, lpCaption: PCWSTR, uType: UINT): INT {.dynlib: "user32.dll", importc.}
proc GetFocus*(): HWND {.dynlib: "user32.dll", importc.}
proc ReleaseCapture*(): BOOL {.dynlib: "user32.dll", importc.}
proc DragWindowMove*(hWnd: HWND) {.inline.} =
  discard ReleaseCapture()
  discard SendMessageW(hWnd, 0x00A1'u32, 2'u64, 0) # WM_NCLBUTTONDOWN + HTCAPTION

# ---- dwmapi.dll ----
proc DwmSetWindowAttribute*(hwnd: HWND, dwAttribute: DWORD, pvAttribute: pointer, cbAttribute: DWORD): HRESULT {.dynlib: "dwmapi.dll", importc.}

# ---- gdi32.dll ----
proc CreateCompatibleDC*(hdc: HDC): HDC {.dynlib: "gdi32.dll", importc.}
proc DeleteDC*(hdc: HDC): BOOL {.dynlib: "gdi32.dll", importc.}
proc CreateCompatibleBitmap*(hdc: HDC, cx, cy: INT): HBITMAP {.dynlib: "gdi32.dll", importc.}
proc CreateDIBSection*(hdc: HDC, pbmi: ptr BITMAPINFO, usage: UINT, ppvBits: ptr pointer, hSection: HANDLE, offset: DWORD): HBITMAP {.dynlib: "gdi32.dll", importc.}
proc SelectObject*(hdc: HDC, h: HGDIOBJ): HGDIOBJ {.dynlib: "gdi32.dll", importc.}
proc DeleteObject*(ho: HGDIOBJ): BOOL {.dynlib: "gdi32.dll", importc.}
proc BitBlt*(hdc: HDC, x, y, cx, cy: INT, hdcSrc: HDC, x1, y1: INT, rop: DWORD): BOOL {.dynlib: "gdi32.dll", importc.}
proc CreateSolidBrush*(color: COLORREF): HBRUSH {.dynlib: "gdi32.dll", importc.}
proc SetBkMode*(hdc: HDC, mode: INT): INT {.dynlib: "gdi32.dll", importc.}
proc SetBkColor*(hdc: HDC, color: COLORREF): COLORREF {.dynlib: "gdi32.dll", importc.}
proc SetTextColor*(hdc: HDC, color: COLORREF): COLORREF {.dynlib: "gdi32.dll", importc.}
proc CreateFontW*(cHeight, cWidth, cEscapement, cOrientation, cWeight: INT,
  bItalic, bUnderline, bStrikeOut, iCharSet, iOutPrecision, iClipPrecision,
  iQuality, iPitchAndFamily: DWORD, pszFaceName: PCWSTR): HFONT {.dynlib: "gdi32.dll", importc.}

# ---- ole32.dll ----
proc CreateStreamOnHGlobal*(hGlobal: HGLOBAL, fDeleteOnRelease: BOOL, ppstm: ptr IStream): HRESULT {.dynlib: "ole32.dll", importc.}
proc GetHGlobalFromStream*(pstm: IStream, phglobal: ptr HGLOBAL): HRESULT {.dynlib: "ole32.dll", importc.}

# ---- shell32.dll ----
proc ShellExecuteW*(hwnd: HWND, lpOperation, lpFile, lpParameters, lpDirectory: PCWSTR, nShowCmd: INT): HINSTANCE {.dynlib: "shell32.dll", importc.}

# ---- winmm.dll ----
proc waveInGetNumDevs*(): UINT {.dynlib: "winmm.dll", importc.}
proc waveInGetDevCapsW*(uDeviceID: ULONG_PTR, pwic: ptr WAVEINCAPSW, cbwic: UINT): UINT {.dynlib: "winmm.dll", importc.}
proc waveInOpen*(phwi: ptr HWAVEIN, uDeviceID: UINT, pwfx: ptr WAVEFORMATEX,
  dwCallback: DWORD_PTR, dwInstance: DWORD_PTR, fdwOpen: DWORD): UINT {.dynlib: "winmm.dll", importc.}
proc waveInPrepareHeader*(hwi: HWAVEIN, pwh: ptr WAVEHDR, cbwh: UINT): UINT {.dynlib: "winmm.dll", importc.}
proc waveInUnprepareHeader*(hwi: HWAVEIN, pwh: ptr WAVEHDR, cbwh: UINT): UINT {.dynlib: "winmm.dll", importc.}
proc waveInAddBuffer*(hwi: HWAVEIN, pwh: ptr WAVEHDR, cbwh: UINT): UINT {.dynlib: "winmm.dll", importc.}
proc waveInStart*(hwi: HWAVEIN): UINT {.dynlib: "winmm.dll", importc.}
proc waveInStop*(hwi: HWAVEIN): UINT {.dynlib: "winmm.dll", importc.}
proc waveInReset*(hwi: HWAVEIN): UINT {.dynlib: "winmm.dll", importc.}
proc waveInClose*(hwi: HWAVEIN): UINT {.dynlib: "winmm.dll", importc.}

proc waveOutOpen*(phwo: ptr HWAVEOUT, uDeviceID: UINT, pwfx: ptr WAVEFORMATEX,
  dwCallback: DWORD_PTR, dwInstance: DWORD_PTR, fdwOpen: DWORD): UINT {.dynlib: "winmm.dll", importc.}
proc waveOutPrepareHeader*(hwo: HWAVEOUT, pwh: ptr WAVEHDR, cbwh: UINT): UINT {.dynlib: "winmm.dll", importc.}
proc waveOutUnprepareHeader*(hwo: HWAVEOUT, pwh: ptr WAVEHDR, cbwh: UINT): UINT {.dynlib: "winmm.dll", importc.}
proc waveOutWrite*(hwo: HWAVEOUT, pwh: ptr WAVEHDR, cbwh: UINT): UINT {.dynlib: "winmm.dll", importc.}
proc waveOutReset*(hwo: HWAVEOUT): UINT {.dynlib: "winmm.dll", importc.}
proc waveOutClose*(hwo: HWAVEOUT): UINT {.dynlib: "winmm.dll", importc.}

# ---- winhttp.dll ----
proc WinHttpOpen*(pszAgentW: PCWSTR, dwAccessType: DWORD, pszProxyW: PCWSTR,
  pszProxyBypassW: PCWSTR, dwFlags: DWORD): HINTERNET {.dynlib: "winhttp.dll", importc.}
proc WinHttpConnect*(hSession: HINTERNET, pswzServerName: PCWSTR, nServerPort: WORD,
  dwReserved: DWORD): HINTERNET {.dynlib: "winhttp.dll", importc.}
proc WinHttpOpenRequest*(hConnect: HINTERNET, pwszVerb: PCWSTR, pwszObjectName: PCWSTR,
  pwszVersion: PCWSTR, pwszReferrer: PCWSTR, ppwszAcceptTypes: pointer,
  dwFlags: DWORD): HINTERNET {.dynlib: "winhttp.dll", importc.}
proc WinHttpSetOption*(hInternet: HINTERNET, dwOption: DWORD, lpBuffer: pointer,
  dwBufferLength: DWORD): BOOL {.dynlib: "winhttp.dll", importc.}
proc WinHttpAddRequestHeaders*(hRequest: HINTERNET, lpszHeaders: PCWSTR,
  dwHeadersLength: DWORD, dwModifiers: DWORD): BOOL {.dynlib: "winhttp.dll", importc.}
proc WinHttpSendRequest*(hRequest: HINTERNET, lpszHeaders: PCWSTR, dwHeadersLength: DWORD,
  lpOptional: pointer, dwOptionalLength: DWORD, dwTotalLength: DWORD,
  dwContext: DWORD_PTR): BOOL {.dynlib: "winhttp.dll", importc.}
proc WinHttpReceiveResponse*(hRequest: HINTERNET, lpReserved: pointer): BOOL {.dynlib: "winhttp.dll", importc.}
proc WinHttpQueryHeaders*(hRequest: HINTERNET, dwInfoLevel: DWORD, pwszName: PCWSTR,
  lpBuffer: pointer, lpdwBufferLength: ptr DWORD, lpdwIndex: ptr DWORD): BOOL {.dynlib: "winhttp.dll", importc.}
proc WinHttpSetTimeouts*(hInternet: HINTERNET, nResolveTimeout, nConnectTimeout,
  nSendTimeout, nReceiveTimeout: INT): BOOL {.dynlib: "winhttp.dll", importc.}
proc WinHttpWebSocketCompleteUpgrade*(hRequest: HINTERNET, pContext: DWORD_PTR): HINTERNET {.dynlib: "winhttp.dll", importc.}
proc WinHttpWebSocketSend*(hWebSocket: HINTERNET, eBufferType: WINHTTP_WEB_SOCKET_BUFFER_TYPE,
  pvBuffer: pointer, dwBufferLength: DWORD): DWORD {.dynlib: "winhttp.dll", importc.}
proc WinHttpWebSocketReceive*(hWebSocket: HINTERNET, pvBuffer: pointer, dwBufferLength: DWORD,
  pdwBytesRead: ptr DWORD, peBufferType: ptr WINHTTP_WEB_SOCKET_BUFFER_TYPE): DWORD {.dynlib: "winhttp.dll", importc.}
proc WinHttpWebSocketClose*(hWebSocket: HINTERNET, usStatus: WORD, pvReason: pointer,
  dwReasonLength: DWORD): DWORD {.dynlib: "winhttp.dll", importc.}
proc WinHttpWebSocketQueryCloseStatus*(hWebSocket: HINTERNET, pusStatus: ptr WORD, pvReason: pointer,
  dwReasonLength: DWORD, pdwReasonLengthConsumed: ptr DWORD): DWORD {.dynlib: "winhttp.dll", importc.}
proc WinHttpCloseHandle*(hInternet: HINTERNET): BOOL {.dynlib: "winhttp.dll", importc.}

# ---- gdiplus.dll ----
proc GdiplusStartup*(token: ptr ULONG_PTR, input: ptr GdiplusStartupInput, output: pointer): INT {.dynlib: "gdiplus.dll", importc.}
proc GdiplusShutdown*(token: ULONG_PTR) {.dynlib: "gdiplus.dll", importc.}
proc GdipCreateFromHDC*(hdc: HDC, graphics: ptr GpGraphics): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipDeleteGraphics*(graphics: GpGraphics): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipSetSmoothingMode*(graphics: GpGraphics, smoothingMode: INT): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipSetTextRenderingHint*(graphics: GpGraphics, mode: INT): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipSetInterpolationMode*(graphics: GpGraphics, interpolationMode: INT): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipGraphicsClear*(graphics: GpGraphics, color: uint32): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipCreateSolidFill*(color: uint32, brush: ptr GpSolidFill): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipDeleteBrush*(brush: GpBrush): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipCreatePen1*(color: uint32, width: cfloat, unit: INT, pen: ptr GpPen): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipDeletePen*(pen: GpPen): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipFillRectangle*(graphics: GpGraphics, brush: GpBrush, x, y, width, height: cfloat): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipDrawRectangle*(graphics: GpGraphics, pen: GpPen, x, y, width, height: cfloat): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipFillEllipse*(graphics: GpGraphics, brush: GpBrush, x, y, width, height: cfloat): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipDrawEllipse*(graphics: GpGraphics, pen: GpPen, x, y, width, height: cfloat): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipDrawLine*(graphics: GpGraphics, pen: GpPen, x1, y1, x2, y2: cfloat): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipDrawArc*(graphics: GpGraphics, pen: GpPen, x, y, width, height, startAngle, sweepAngle: cfloat): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipFillPolygon*(graphics: GpGraphics, brush: GpBrush, points: pointer, count: INT, fillMode: INT): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipCreatePath*(brushMode: INT, path: ptr GpPath): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipDeletePath*(path: GpPath): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipAddPathArc*(path: GpPath, x, y, width, height, startAngle, sweepAngle: cfloat): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipClosePathFigure*(path: GpPath): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipFillPath*(graphics: GpGraphics, brush: GpBrush, path: GpPath): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipDrawPath*(graphics: GpGraphics, pen: GpPen, path: GpPath): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipCreateFontFamilyFromName*(name: PCWSTR, fontCollection: pointer, fontFamily: ptr GpFontFamily): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipDeleteFontFamily*(fontFamily: GpFontFamily): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipCreateFont*(fontFamily: GpFontFamily, emSize: cfloat, style: INT, unit: INT, font: ptr GpFont): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipDeleteFont*(font: GpFont): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipCreateStringFormat*(formatAttributes: INT, language: WORD, format: ptr GpStringFormat): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipStringFormatGetGenericTypographic*(format: ptr GpStringFormat): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipCloneStringFormat*(format: GpStringFormat, newFormat: ptr GpStringFormat): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipDeleteStringFormat*(format: GpStringFormat): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipSetStringFormatAlign*(format: GpStringFormat, align: INT): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipSetStringFormatLineAlign*(format: GpStringFormat, align: INT): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipSetStringFormatFlags*(format: GpStringFormat, flags: INT): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipSetStringFormatTrimming*(format: GpStringFormat, trimming: INT): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipMeasureString*(graphics: GpGraphics, str: PCWSTR, length: INT, font: GpFont,
  layoutRect: ptr RectF, stringFormat: GpStringFormat, boundingBox: ptr RectF,
  codepointsFitted: ptr INT, linesFilled: ptr INT): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipDrawString*(graphics: GpGraphics, str: PCWSTR, length: INT, font: GpFont,
  layoutRect: ptr RectF, stringFormat: GpStringFormat, brush: GpBrush): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipCreateBitmapFromHBITMAP*(hbm: HBITMAP, hpal: pointer, bitmap: ptr GpBitmap): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipCreateBitmapFromScan0*(width, height, stride, format: INT, scan0: pointer, bitmap: ptr GpBitmap): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipGetImageGraphicsContext*(image: GpImage, graphics: ptr GpGraphics): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipDrawImageRectI*(graphics: GpGraphics, image: GpImage, x, y, width, height: INT): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipSaveImageToStream*(image: GpImage, stream: IStream, clsidEncoder: ptr GUID, encoderParams: ptr EncoderParameters): INT {.dynlib: "gdiplus.dll", importc.}
proc GdipDisposeImage*(image: GpImage): INT {.dynlib: "gdiplus.dll", importc.}

{.pop.}
