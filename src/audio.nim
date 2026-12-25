## Pure Nim WinMM real-time bidirectional PCM audio (16kHz mic in, 24kHz speaker out).
import std/[locks, math, atomics, strutils]
import winapi

const
  MicSampleRate* = 16000'u32
  MicChannels* = 1'u16
  MicBitsPerSample* = 16'u16
  MicChunkMs* = 100
  MicChunkBytes* = int((MicSampleRate * MicChannels * (MicBitsPerSample div 8)) * MicChunkMs div 1000) # 3200 bytes
  MicNumBuffers = 6

  OutSampleRate* = 24000'u32
  OutChannels* = 1'u16
  OutBitsPerSample* = 16'u16

type
  MicDevice* = object
    id*: UINT
    name*: string
    channels*: int

  AudioChunkCallback* = proc(pcm: string, rms: float32) {.gcsafe.}

  AudioInput* = ref object
    hWaveIn: HWAVEIN
    hEvent: HANDLE
    deviceId: Atomic[uint32]
    switchPending: Atomic[bool]
    running: Atomic[bool]
    muted: Atomic[bool]
    level: Atomic[int32]  # 0..1000
    hdrs: array[MicNumBuffers, WAVEHDR]
    bufs: array[MicNumBuffers, seq[byte]]

  OutBlock = ref object
    hdr: WAVEHDR
    data: seq[byte]

  AudioOutput* = ref object
    hWaveOut: HWAVEOUT
    lock: Lock
    activeBlocks: seq[OutBlock]
    level: Atomic[int32] # 0..1000
    opened: bool

proc computeRmsLevel*(data: pointer, byteLen: int): float32 =
  if data == nil or byteLen < 2:
    return 0.0'f32
  let samples = cast[ptr UncheckedArray[int16]](data)
  let count = byteLen div 2
  var sumSq: float64 = 0.0
  for i in 0 ..< count:
    let s = float64(samples[i]) / 32768.0
    sumSq += s * s
  let rms = sqrt(sumSq / float64(count))
  # Scale gently for visual responsiveness
  return min(1.0'f32, float32(rms * 4.5))

proc enumerateMicrophones*(): seq[MicDevice] =
  result = @[]
  let count = waveInGetNumDevs()
  for i in 0'u32 ..< count:
    var caps: WAVEINCAPSW
    zeroMem(addr caps, sizeof(caps))
    if waveInGetDevCapsW(ULONG_PTR(i), addr caps, UINT(sizeof(WAVEINCAPSW))) == MMSYSERR_NOERROR:
      let nm = fromWide(caps.szPname).strip()
      result.add(MicDevice(
        id: i,
        name: if nm.len > 0: nm else: "Microphone " & $(i + 1),
        channels: int(caps.wChannels)
      ))

proc newAudioInput*(): AudioInput =
  result = AudioInput()
  result.deviceId.store(WAVE_MAPPER)
  result.switchPending.store(false)
  result.running.store(false)
  result.muted.store(false)
  result.level.store(0)

proc getDeviceId*(a: AudioInput): UINT =
  a.deviceId.load()

proc getCurrentMicName*(a: AudioInput, mics: seq[MicDevice]): string =
  let id = a.deviceId.load()
  if id == WAVE_MAPPER:
    if mics.len > 0:
      return "Default (" & mics[0].name & ")"
    return "System Default"
  for m in mics:
    if m.id == id:
      return m.name
  return "System Default"

proc selectDevice*(a: AudioInput, devId: UINT) =
  a.deviceId.store(devId)
  if a.running.load():
    a.switchPending.store(true)
    if a.hEvent != nil:
      discard SetEvent(a.hEvent)

proc setMuted*(a: AudioInput, m: bool) =
  a.muted.store(m)
  if m:
    a.level.store(0)

proc isMuted*(a: AudioInput): bool =
  a.muted.load()

proc getLevel*(a: AudioInput): float32 =
  float32(a.level.load()) / 1000.0'f32

proc openDeviceLocked(a: AudioInput, devId: UINT): tuple[ok: bool, err: string] =
  var wfx = WAVEFORMATEX(
    wFormatTag: WAVE_FORMAT_PCM,
    nChannels: MicChannels,
    nSamplesPerSec: MicSampleRate,
    wBitsPerSample: MicBitsPerSample,
    nBlockAlign: MicChannels * (MicBitsPerSample div 8),
    nAvgBytesPerSec: MicSampleRate * MicChannels * (MicBitsPerSample div 8),
    cbSize: 0
  )

  let rc = waveInOpen(
    addr a.hWaveIn,
    devId,
    addr wfx,
    cast[DWORD_PTR](a.hEvent),
    0,
    CALLBACK_EVENT
  )
  if rc != MMSYSERR_NOERROR:
    a.hWaveIn = nil
    return (false, "waveInOpen failed with code " & $rc)

  for i in 0 ..< MicNumBuffers:
    a.bufs[i] = newSeq[byte](MicChunkBytes)
    zeroMem(addr a.hdrs[i], sizeof(WAVEHDR))
    a.hdrs[i].lpData = addr a.bufs[i][0]
    a.hdrs[i].dwBufferLength = DWORD(MicChunkBytes)
    discard waveInPrepareHeader(a.hWaveIn, addr a.hdrs[i], UINT(sizeof(WAVEHDR)))
    discard waveInAddBuffer(a.hWaveIn, addr a.hdrs[i], UINT(sizeof(WAVEHDR)))

  let startRc = waveInStart(a.hWaveIn)
  if startRc != MMSYSERR_NOERROR:
    discard waveInClose(a.hWaveIn)
    a.hWaveIn = nil
    return (false, "waveInStart failed with code " & $startRc)
  return (true, "")

proc closeDeviceOnly(a: AudioInput) =
  if a.hWaveIn != nil:
    discard waveInStop(a.hWaveIn)
    discard waveInReset(a.hWaveIn)
    for i in 0 ..< MicNumBuffers:
      discard waveInUnprepareHeader(a.hWaveIn, addr a.hdrs[i], UINT(sizeof(WAVEHDR)))
    discard waveInClose(a.hWaveIn)
    a.hWaveIn = nil

proc start*(a: AudioInput): tuple[ok: bool, err: string] =
  if a.running.load():
    return (true, "")
  a.hEvent = CreateEventW(nil, 0, 0, nil)
  if a.hEvent == nil:
    return (false, "Failed to create audio input event")

  a.switchPending.store(false)
  let openRes = a.openDeviceLocked(a.deviceId.load())
  if not openRes.ok:
    discard CloseHandle(a.hEvent)
    a.hEvent = nil
    return openRes

  a.running.store(true)
  return (true, "")

proc pollLoop*(a: AudioInput, onChunk: AudioChunkCallback) =
  ## Blocking loop meant to run on a dedicated audio capture thread.
  while a.running.load():
    discard WaitForSingleObject(a.hEvent, 120)
    if not a.running.load():
      break
    if a.switchPending.exchange(false):
      a.closeDeviceOnly()
      discard a.openDeviceLocked(a.deviceId.load())
      continue
    if a.hWaveIn == nil:
      continue
    for i in 0 ..< MicNumBuffers:
      if (a.hdrs[i].dwFlags and WHDR_DONE) != 0:
        let recorded = int(a.hdrs[i].dwBytesRecorded)
        if recorded > 0 and not a.muted.load():
          let lvl = computeRmsLevel(addr a.bufs[i][0], recorded)
          a.level.store(int32(lvl * 1000.0'f32))
          var pcm = newString(recorded)
          copyMem(addr pcm[0], addr a.bufs[i][0], recorded)
          if onChunk != nil:
            onChunk(pcm, lvl)
        elif a.muted.load():
          a.level.store(0)

        a.hdrs[i].dwBytesRecorded = 0
        a.hdrs[i].dwFlags = a.hdrs[i].dwFlags and (not WHDR_DONE)
        if a.running.load() and a.hWaveIn != nil:
          discard waveInAddBuffer(a.hWaveIn, addr a.hdrs[i], UINT(sizeof(WAVEHDR)))

proc stop*(a: AudioInput) =
  if not a.running.exchange(false):
    return
  if a.hEvent != nil:
    discard SetEvent(a.hEvent)
  a.closeDeviceOnly()
  if a.hEvent != nil:
    discard CloseHandle(a.hEvent)
    a.hEvent = nil
  a.level.store(0)

# ---- Speaker Output (24kHz 16-bit PCM Mono) ----

proc newAudioOutput*(): AudioOutput =
  result = AudioOutput()
  initLock(result.lock)
  result.level.store(0)

proc getLevel*(o: AudioOutput): float32 =
  float32(o.level.load()) / 1000.0'f32

proc isPlaying*(o: AudioOutput): bool =
  withLock(o.lock):
    for blk in o.activeBlocks:
      if (blk.hdr.dwFlags and WHDR_DONE) == 0:
        return true
  return false

proc start*(o: AudioOutput): tuple[ok: bool, err: string] =
  withLock(o.lock):
    if o.opened:
      return (true, "")
    var wfx = WAVEFORMATEX(
      wFormatTag: WAVE_FORMAT_PCM,
      nChannels: OutChannels,
      nSamplesPerSec: OutSampleRate,
      wBitsPerSample: OutBitsPerSample,
      nBlockAlign: OutChannels * (OutBitsPerSample div 8),
      nAvgBytesPerSec: OutSampleRate * OutChannels * (OutBitsPerSample div 8),
      cbSize: 0
    )
    let rc = waveOutOpen(addr o.hWaveOut, WAVE_MAPPER, addr wfx, 0, 0, CALLBACK_NULL)
    if rc != MMSYSERR_NOERROR:
      return (false, "waveOutOpen failed with code " & $rc)
    o.opened = true
    return (true, "")

proc reclaimFinishedLocked(o: AudioOutput) =
  var i = 0
  var anyActive = false
  while i < o.activeBlocks.len:
    let blk = o.activeBlocks[i]
    if (blk.hdr.dwFlags and WHDR_DONE) != 0:
      discard waveOutUnprepareHeader(o.hWaveOut, addr blk.hdr, UINT(sizeof(WAVEHDR)))
      o.activeBlocks.delete(i)
    else:
      anyActive = true
      inc i
  if not anyActive:
    o.level.store(0)

proc timeScalePcm16Dynamic*(pcm: string, startSpeed, endSpeed: float64, fadeOutTail = false): string =
  ## Pitch-preserving WSOLA (Waveform Similarity Overlap-Add) dynamic time-stretcher
  ## for 24 kHz mono 16-bit PCM. Smoothly ramps playback speed from startSpeed to endSpeed
  ## (e.g., 1.35x -> 2.0x) without chipmunk pitch distortion.
  let nIn = pcm.len div 2
  if nIn < 1200 or (startSpeed <= 1.03 and endSpeed <= 1.03):
    return pcm

  let sp0 = clamp(startSpeed, 1.0, 2.5)
  let sp1 = clamp(endSpeed, 1.0, 2.5)
  let src = cast[ptr UncheckedArray[int16]](unsafeAddr pcm[0])

  const
    WinLen = 600       # 25 ms window at 24 kHz
    SynHop = 300       # 12.5 ms 50% Hann overlap
    SearchRad = 96     # +/- 4 ms correlation search radius
    CorrLen = 180      # 7.5 ms similarity match region

  var hann: array[WinLen, float32]
  for k in 0 ..< WinLen:
    hann[k] = float32(0.5 * (1.0 - cos(2.0 * PI * float64(k) / float64(WinLen))))

  let avgSpd = max(1.0, (sp0 + sp1) * 0.5)
  let estOut = int(float64(nIn) / avgSpd) + WinLen * 2
  var acc = newSeq[float32](estOut)
  var wsum = newSeq[float32](estOut)

  var inPos: float64 = 0.0
  var outPos: int = 0
  var lastBestIn: int = 0
  var firstGrain = true

  while int(inPos) + WinLen <= nIn:
    let progress = clamp(inPos / float64(max(1, nIn - WinLen)), 0.0, 1.0)
    let curSpd = sp0 + (sp1 - sp0) * progress
    var bestPos = int(inPos)

    if not firstGrain:
      let naturalRef = lastBestIn + SynHop
      if naturalRef + CorrLen < nIn:
        let lo = max(0, bestPos - SearchRad)
        let hi = min(nIn - WinLen, bestPos + SearchRad)
        var bestScore = -1.0e30
        var cand = lo
        while cand <= hi:
          var dot = 0.0
          var normA = 1.0
          var normB = 1.0
          var j = 0
          while j < CorrLen:
            let a = float64(src[naturalRef + j])
            let b = float64(src[cand + j])
            dot += a * b
            normA += a * a
            normB += b * b
            j += 3
          let score = dot / sqrt(normA * normB)
          if score > bestScore:
            bestScore = score
            bestPos = cand
          cand += 4

    firstGrain = false
    lastBestIn = bestPos

    if outPos + WinLen > acc.len:
      let newCap = max(acc.len * 2, outPos + WinLen + 1024)
      acc.setLen(newCap)
      wsum.setLen(newCap)

    for k in 0 ..< WinLen:
      let w = hann[k]
      acc[outPos + k] += float32(src[bestPos + k]) * w
      wsum[outPos + k] += w

    outPos += SynHop
    inPos += float64(SynHop) * curSpd

  let totalOut = min(acc.len, outPos + SynHop)
  if totalOut <= 0:
    return ""

  result = newString(totalOut * 2)
  let dst = cast[ptr UncheckedArray[int16]](addr result[0])
  let fadeSamples = if fadeOutTail: min(288, totalOut div 4) else: 0 # 12 ms smooth end fade
  for i in 0 ..< totalOut:
    var v = if wsum[i] > 0.001'f32: acc[i] / wsum[i] else: acc[i]
    if fadeSamples > 0 and i >= totalOut - fadeSamples:
      let t = float32(totalOut - i) / float32(fadeSamples)
      v *= t
    let clamped = int32(clamp(v, -32767.0'f32, 32767.0'f32))
    dst[i] = int16(clamped)

proc writePcmLocked(o: AudioOutput, pcm: string) =
  if pcm.len < 2 or not o.opened or o.hWaveOut == nil:
    return
  let blk = OutBlock()
  blk.data = newSeq[byte](pcm.len)
  copyMem(addr blk.data[0], unsafeAddr pcm[0], pcm.len)
  zeroMem(addr blk.hdr, sizeof(WAVEHDR))
  blk.hdr.lpData = addr blk.data[0]
  blk.hdr.dwBufferLength = DWORD(blk.data.len)

  let lvl = computeRmsLevel(addr blk.data[0], blk.data.len)
  o.level.store(int32(lvl * 1000.0'f32))

  if waveOutPrepareHeader(o.hWaveOut, addr blk.hdr, UINT(sizeof(WAVEHDR))) == MMSYSERR_NOERROR:
    if waveOutWrite(o.hWaveOut, addr blk.hdr, UINT(sizeof(WAVEHDR))) == MMSYSERR_NOERROR:
      o.activeBlocks.add(blk)

proc writePcm*(o: AudioOutput, pcm: string, speed: float64 = 1.0) =
  if pcm.len < 2:
    return
  let outPcm =
    if speed > 1.05:
      timeScalePcm16Dynamic(pcm, speed, min(2.15, speed + 0.15), fadeOutTail = false)
    else:
      pcm
  if outPcm.len < 2:
    return
  withLock(o.lock):
    if not o.opened or o.hWaveOut == nil:
      return
    o.reclaimFinishedLocked()
    o.writePcmLocked(outPcm)

proc accelerateTailOnInterrupt*(o: AudioOutput, maxSourceMs = 1350, startSpeed = 1.35, endSpeed = 2.0): bool =
  ## On user interruption, takes any unplayed queued speech tail (clamped to <= maxSourceMs,
  ## ~<=6 words), dynamically speeds it up (startSpeed -> endSpeed, e.g. 1.35x -> 2.0x)
  ## with pitch preservation so the final value words finish crisply instead of cutting mid-word.
  withLock(o.lock):
    if not o.opened or o.hWaveOut == nil:
      return false
    o.reclaimFinishedLocked()
    if o.activeBlocks.len == 0:
      return false

    let maxBytes = (maxSourceMs * int(OutSampleRate) div 1000) * 2
    var tail = newStringOfCap(min(maxBytes, 65536))
    for idx, blk in o.activeBlocks:
      if (blk.hdr.dwFlags and WHDR_DONE) != 0 or blk.data.len < 2:
        continue
      # For the currently playing first block, take its trailing half so we don't replay what was heard
      let startOff = if idx == 0: (blk.data.len div 2) and (not 1) else: 0
      let avail = blk.data.len - startOff
      if avail <= 2:
        continue
      let take = min(avail, maxBytes - tail.len) and (not 1)
      if take > 0:
        let oldLen = tail.len
        tail.setLen(oldLen + take)
        copyMem(addr tail[oldLen], addr blk.data[startOff], take)
      if tail.len >= maxBytes:
        break

    discard waveOutReset(o.hWaveOut)
    for blk in o.activeBlocks:
      discard waveOutUnprepareHeader(o.hWaveOut, addr blk.hdr, UINT(sizeof(WAVEHDR)))
    o.activeBlocks.setLen(0)
    o.level.store(0)

    if tail.len >= 4800: # >= 100 ms of unplayed tail worth finishing briskly
      let fastTail = timeScalePcm16Dynamic(tail, startSpeed, endSpeed, fadeOutTail = true)
      if fastTail.len >= 2:
        o.writePcmLocked(fastTail)
        return true
    return false

proc flush*(o: AudioOutput) =
  ## Immediately stops and clears queued speaker audio (barge-in / Esc).
  withLock(o.lock):
    if not o.opened or o.hWaveOut == nil:
      return
    discard waveOutReset(o.hWaveOut)
    for blk in o.activeBlocks:
      discard waveOutUnprepareHeader(o.hWaveOut, addr blk.hdr, UINT(sizeof(WAVEHDR)))
    o.activeBlocks.setLen(0)
    o.level.store(0)

proc stop*(o: AudioOutput) =
  o.flush()
  withLock(o.lock):
    if o.opened and o.hWaveOut != nil:
      discard waveOutClose(o.hWaveOut)
      o.hWaveOut = nil
      o.opened = false
