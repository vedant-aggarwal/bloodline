// Sound devices and the menu bar icon. The buffer and the packets are in core/sound.blood.
import AppKit
import AudioToolbox
import CoreAudio

let soundMagic: UInt32 = 0x3141534D

/// The core's sound buffer, shared by the network thread and the sound callback.
final class Buffer {
  var j = core_Jitter(), ring = UnsafeMutablePointer<Int16>.allocate(capacity: 192_000), lock = os_unfair_lock_s(), at = -10.0
  init() { ring.initialize(repeating: 0, count: 192_000); j.target = 2880 }
  func write(_ b: UnsafePointer<UInt8>, _ n: Int) -> Bool {
    os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
    let ok = bl_sound_in(&j, ring, 192_000, b, n, nowMs()); if ok { at = now() }; return ok
  }
  func read(_ out: UnsafeMutablePointer<Float>, _ frames: Int) {
    os_unfair_lock_lock(&lock); bl_sound_out(&j, ring, 192_000, out, frames * 2); os_unfair_lock_unlock(&lock)
  }
}

func prop<T>(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector, _ start: T) -> T? {
  var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
  var v = start, n = UInt32(MemoryLayout<T>.size)
  return withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(id, &a, 0, nil, &n, $0) } == noErr ? v : nil
}
func defaultOutput() -> AudioObjectID { prop(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)) ?? 0 }
func deviceUID(_ d: AudioObjectID) -> String { (prop(d, kAudioDevicePropertyDeviceUID, "" as CFString) ?? "" as CFString) as String }

// Takes everything this Mac plays, except us, and silences it here while it runs.
final class Capture {
  var tap = AudioObjectID(0), agg = AudioObjectID(0), proc: AudioDeviceIOProcID?, dev = AudioObjectID(0)
  var rate = 48000.0, phase = 0.0, prev: (Float, Float) = (0, 0), lastCall = 0.0, began = 0.0
  var pack = core_Packer(quiet: 0, pos: 0, id: UInt32(truncatingIfNeeded: Int(now() * 1000)), fill: 0, fresh: 40), store = [UInt8](repeating: 0, count: 988 * 4), pcm: [Int16] = []
  let queue = DispatchQueue(label: "capture", qos: .userInteractive)
  func open() -> Bool {
    began = now(); lastCall = began; dev = defaultOutput(); let uid = deviceUID(dev)
    var pid = getpid(), me = AudioObjectID(0), n = UInt32(4)
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 4, &pid, &n, &me)
    let d = CATapDescription(stereoGlobalTapButExcludeProcesses: me == 0 ? [] : [me])
    d.uuid = UUID(); d.muteBehavior = .mutedWhenTapped; d.isPrivate = true; d.name = "Bloodline"
    var e = AudioHardwareCreateProcessTap(d, &tap); guard e == noErr else { print("sound tap failed \(e)"); return false }
    let desc: [String: Any] = [kAudioAggregateDeviceNameKey: "Bloodline", kAudioAggregateDeviceUIDKey: UUID().uuidString, kAudioAggregateDeviceMainSubDeviceKey: uid,
      kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceIsStackedKey: false, kAudioAggregateDeviceTapAutoStartKey: false,
      kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
      kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: d.uuid.uuidString]]]
    e = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &agg); guard e == noErr else { print("sound device failed \(e)"); close(); return false }
    rate = prop(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription())?.mSampleRate ?? 48000; if rate < 8000 { rate = 48000 }
    e = AudioDeviceCreateIOProcIDWithBlock(&proc, agg, queue) { [unowned self] _, input, _, _, _ in
      self.lastCall = now()
      let l = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
      guard let b = l.last, let p = b.mData?.assumingMemoryBound(to: Float.self), b.mNumberChannels > 0 else { return }
      let ch = Int(b.mNumberChannels), n = Int(b.mDataByteSize) / 4 / ch
      self.pcm.removeAll(keepingCapacity: true)
      for i in 0..<n { self.feed(p[i * ch], p[i * ch + (ch > 1 ? 1 : 0)]) }
      self.flush()
    }
    if e == noErr { e = AudioDeviceStart(agg, proc) }
    if e != noErr { print("sound capture failed \(e)"); close(); return false }
    print("sound: Mac to PC, \(Int(rate)) Hz"); return true
  }
  func close() {
    if agg != 0 { if let p = proc { AudioDeviceStop(agg, p); AudioDeviceDestroyIOProcID(agg, p) }; AudioHardwareDestroyAggregateDevice(agg) }
    if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
    agg = 0; tap = 0; proc = nil
  }
  func feed(_ l: Float, _ r: Float) {
    if rate == 48000 { put(l, r); return }
    let step = rate / 48000                          // 44.1 kHz and the like
    while phase < 1 { let t = Float(phase); put(prev.0 + (l - prev.0) * t, prev.1 + (r - prev.1) * t); phase += step }
    phase -= 1; prev = (l, r)
  }
  func put(_ l: Float, _ r: Float) { pcm.append(Int16(max(-1, min(1, l)) * 32767)); pcm.append(Int16(max(-1, min(1, r)) * 32767)) }
  func flush() {
    var used: UInt64 = 0
    while true {
      let k = Int(bl_sound_pack(&pack, &store, store.count, pcm, pcm.count, &used))
      if k == -1 { return }
      if k < 0 { continue }
      store.withUnsafeBytes { b in
        let next = (k + 1) % 4 * 988
        sound.send(b.baseAddress! + k * 988, 988)
        if b.loadUnaligned(fromByteOffset: next, as: UInt32.self) == soundMagic { sound.send(b.baseAddress! + next, 988) }
      }
    }
  }
}

final class Sound: NSObject, NSMenuDelegate {
  let sock = openSocket(47801) ?? -1, jit = Buffer(), work = DispatchQueue(label: "sound")
  var pc = sockaddr_in(), pcAt = -10.0, dest: UInt32 = 0, enabled = true, mode = 0, chosenAt = -10.0
  var red: Bool { UserDefaults.standard.bool(forKey: "red") }
  var up: UInt32 = 0, down: UInt32 = 0, mute: UInt32 = 0, cmdSeq = UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970)), cmd: UInt32 = 0
  var unit: AudioUnit?, cap: Capture?, allowed = 2, failedAt = -100.0, gaps: UInt32 = 0, item: NSStatusItem!
  var online: Bool { now() - pcAt < 2 }
  var capturing: Bool { cap != nil }

  func send(_ b: UnsafeRawPointer, _ n: Int) { sendTo(sock, b, n, pc) }
  func control() {
    guard online else { return }
    let d: [UInt32] = [soundMagic, 2, up, down, mute, cmdSeq, cmd | UInt32(allowed == 0 ? 1 : 0) << 16]
    send(d, 28)
  }
  func volume(_ key: Int) { if key == 0 { up &+= 1 } else if key == 1 { down &+= 1 } else { mute &+= 1 }; control() }

  // macOS asks once whether Bloodline may record system sound.
  func permission(ask: Bool) {
    guard let h = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW), let p = dlsym(h, "TCCAccessPreflight"), let q = dlsym(h, "TCCAccessRequest") else { allowed = 0; return }
    typealias Pre = @convention(c) (CFString, CFDictionary?) -> Int
    typealias Req = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    let was = allowed; allowed = unsafeBitCast(p, to: Pre.self)("kTCCServiceAudioCapture" as CFString, nil)
    if allowed != was { print("sound recording permission \(allowed == 0 ? "given" : allowed == 1 ? "refused" : "not asked yet")") }
    if ask && allowed == 2 { unsafeBitCast(q, to: Req.self)("kTCCServiceAudioCapture" as CFString, nil) { ok in print("sound recording answer \(ok)") } }
  }

  func openOutput() {
    var d = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_DefaultOutput, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
    guard let c = AudioComponentFindNext(nil, &d) else { return }
    var u: AudioUnit?; AudioComponentInstanceNew(c, &u); guard let unit = u else { return }
    var f = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
    AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, UInt32(MemoryLayout.size(ofValue: f)))
    var cb = AURenderCallbackStruct(inputProc: { ref, _, _, _, n, io in
      let j = Unmanaged<Buffer>.fromOpaque(ref).takeUnretainedValue()
      if let p = UnsafeMutableAudioBufferListPointer(io!)[0].mData?.assumingMemoryBound(to: Float.self) { j.read(p, Int(n)) }
      return noErr
    }, inputProcRefCon: Unmanaged.passUnretained(jit).toOpaque())
    AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, UInt32(MemoryLayout.size(ofValue: cb)))
    let a = AudioUnitInitialize(unit), b = AudioOutputUnitStart(unit)
    if a != noErr || b != noErr { print("sound output failed \(a) \(b)"); AudioComponentInstanceDispose(unit); failedAt = now(); return }
    self.unit = unit; gaps = jit.j.gaps; jit.j.peak = 0; print("sound: PC to Mac")
  }
  func closeOutput() {
    guard let u = unit else { return }
    AudioOutputUnitStop(u); AudioUnitUninitialize(u); AudioComponentInstanceDispose(u); unit = nil
    print("sound: PC to Mac ended, \(jit.j.gaps - gaps) gaps, buffer \(Int(jit.j.target / 48)) ms, peak \(jit.j.peak * 100 / 32768)%")
  }

  func tick() {                                      // on `work`, ten times a second
    let d = online ? dest : 0
    if d == 2 && unit == nil && now() - jit.at < 1 && now() - failedAt > 3 { openOutput() }
    if unit != nil && (d != 2 || now() - jit.at > 5) { closeOutput() }
    if let c = cap, d != 1 || c.dev != defaultOutput() || now() - c.lastCall > 2 {
      if d == 1 && now() - c.lastCall > 2 { print("sound capture went quiet"); failedAt = now() }
      c.close(); cap = nil; print("sound: Mac on its own speakers")
    }
    if d == 1 && cap == nil && now() - failedAt > 3 {
      permission(ask: true)
      if allowed == 0 { let c = Capture(); if c.open() { cap = c } else { failedAt = now() } } else { failedAt = now() }
    }
  }

  func receive() {
    var buf = [UInt8](repeating: 0, count: 2048), from = sockaddr_in(), known = false, u: UInt32 = 0, dn: UInt32 = 0, m: UInt32 = 0
    while true {
      let n = receiveFrom(sock, &buf, &from)
      guard n >= 28, pcIP != 0, from.sin_addr.s_addr == pcIP else { if n < 0 { usleep(20000) }; continue }
      if jit.write(buf, n) { continue }
      let w = buf.withUnsafeBytes { b in (0..<7).map { b.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self) } }
            guard w[0] == soundMagic, w[1] == 2 else { continue }
      pc = from; pcAt = now(); dest = w[5]
      if now() - chosenAt > 1.5 { enabled = w[6] & 1 != 0; mode = Int(w[6] >> 8 & 3) }
      if known { for (k, c) in [(0, w[2] &- u), (1, w[3] &- dn), (7, w[4] &- m)] where c > 0 && c < 50 { for _ in 0..<c { pressVolume(k) } } }
      known = true; u = w[2]; dn = w[3]; m = w[4]
      control()
    }
  }
  func pressVolume(_ key: Int) { DispatchQueue.main.async {
    for s in [0xA, 0xB] { NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: UInt(s << 8)), timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: key << 16 | s << 8, data2: -1)?.cgEvent?.post(tap: .cghidEventTap) }
  } }

  // ---- menu bar
  func choose(_ key: UInt32, _ v: Int) { cmdSeq &+= 1; cmd = key << 8 | UInt32(v); chosenAt = now(); control(); icon() }
  @objc func toggle() { enabled.toggle(); choose(1, enabled ? 1 : 0) }
  @objc func pick(_ i: NSMenuItem) { pick(mode: i.tag) }
  @objc func allow() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!) }
  @objc func toggleRed() { UserDefaults.standard.set(!red, forKey: "red"); if let s = NSScreen.screens.first { edge.cross(true, s.frame.width * 0.7) } }
  @objc func address() {
    let a = NSAlert(), t = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24)); t.placeholderString = "100.x.x.x"
    t.stringValue = UserDefaults.standard.string(forKey: "pc") ?? ""
    a.messageText = "The PC's Tailscale address"; a.informativeText = "Open Tailscale on the PC to find it. It starts with 100."; a.accessoryView = t
    a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel"); NSApp.activate(ignoringOtherApps: true); a.window.initialFirstResponder = t
    if a.runModal() == .alertFirstButtonReturn { UserDefaults.standard.set(t.stringValue.trimmingCharacters(in: .whitespaces), forKey: "pc") }
  }
  func icon() {
    let on = online && enabled
    let i = NSImage(systemSymbolName: on ? "drop.fill" : "drop", accessibilityDescription: "Bloodline")
    i?.isTemplate = true; item.button?.image = i; item.button?.appearsDisabled = !on
    item.button?.toolTip = !online ? "Bloodline: PC not reachable" : enabled ? "Bloodline: connected" : "Bloodline: paused"
  }
  func menuNeedsUpdate(_ m: NSMenu) {
    m.removeAllItems()
    let s = m.addItem(withTitle: pcIP == 0 ? "Set the PC's address below" : !online ? "PC not reachable" : enabled ? "Connected to the PC" : "Paused", action: nil, keyEquivalent: ""); s.isEnabled = false
    let t = m.addItem(withTitle: "Share with the PC", action: #selector(toggle), keyEquivalent: ""); t.target = self; t.state = enabled ? .on : .off; t.isEnabled = online
    m.addItem(.separator()); m.addItem(.sectionHeader(title: "Play sound on"))
    for (k, n, g) in [(0, "Each on its own", "speaker.wave.2"), (2, "This Mac", "laptopcomputer"), (1, "The PC", "desktopcomputer"), (3, "Wherever the pointer is", "cursorarrow")] {
      let i = m.addItem(withTitle: n, action: #selector(pick(_:)), keyEquivalent: ""); i.target = self; i.tag = k; i.state = mode == k ? .on : .off
      i.image = NSImage(systemSymbolName: g, accessibilityDescription: nil); i.isEnabled = online && enabled
    }
    m.addItem(.separator())
    let c = m.addItem(withTitle: "Blood red edge", action: #selector(toggleRed), keyEquivalent: ""); c.target = self; c.state = red ? .on : .off
    m.addItem(withTitle: "PC address…", action: #selector(address), keyEquivalent: "").target = self
    if allowed != 0 && (mode == 1 || mode == 3) { m.addItem(.separator()); let a = m.addItem(withTitle: "Allow sound recording for Bloodline…", action: #selector(allow), keyEquivalent: ""); a.target = self }
  }
  /// The control panel at the pointer, for when the menu bar has no room for the icon.
  func popUp() { DispatchQueue.main.async { controls.toggle() } }
  var status: String { pcIP == 0 ? "Set the PC's address" : !online ? "PC not reachable" : enabled ? "Connected to the PC" : "Paused" }
  func pick(mode m: Int) { mode = m; choose(2, m); if m == 1 || m == 3 { work.async { self.permission(ask: true) } } }
  func showIcon() {
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength); item.autosaveName = "Bloodline"
    let m = NSMenu(); m.autoenablesItems = false; m.delegate = self; item.menu = m; icon()
    var was = ""
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
      self.icon()
      // The menu bar hides icons without a word, and may bring them back later. The window's place tells which.
      let f = self.item.button?.window?.frame ?? .zero
      let now = f.minX > 0 && f.height > 0 ? "menu bar icon at \(Int(f.minX)), \(Int(f.width)) wide" : "menu bar icon hidden"
      if now != was { was = now; print(now) }
    }
  }
  func start() {
    var big: Int32 = 1 << 18; setsockopt(sock, SOL_SOCKET, SO_RCVBUF, &big, 4)
    let t = Thread { self.receive() }; t.qualityOfService = .userInteractive; t.start()
    work.async { self.permission(ask: false) }
    let w = Thread { while true { usleep(100_000); self.work.sync { self.tick() } } }; w.start()
    DispatchQueue.main.async { self.showIcon() }       // once the app has finished launching, or it never appears
  }
}
let sound = Sound()
