// Bloodline on the Mac. This file only talks to macOS: sockets, posting and catching events.
// Every decision is made in core/*.blood, through the bl_* functions.
// Keys are taken only while the pointer is on the PC. Nothing typed is ever logged.
import AppKit
import IOKit.pwr_mgt

let toMac: UInt32 = 0x3248534D, toPC: UInt32 = 0x3152534D
let selftest = CommandLine.arguments.contains("--selftest")
setvbuf(stdout, nil, _IOLBF, 0)

func now() -> Double { ProcessInfo.processInfo.systemUptime }
func nowMs() -> Int64 { Int64(now() * 1000) }

// ---- addresses. Keystrokes travel here, so only over an encrypted network unless told otherwise.
let lan = UserDefaults.standard.bool(forKey: "lan")
func isPrivate(_ a: in_addr_t) -> Bool { UInt32(bigEndian: a) >> 22 == 0x6440_0000 >> 22 }
var pcIP: in_addr_t {
  let a = inet_addr(UserDefaults.standard.string(forKey: "pc") ?? "")
  return a != INADDR_NONE && (isPrivate(a) || lan) ? a : 0
}
func myIP() -> in_addr_t? {
  if lan { return INADDR_ANY }
  var p: UnsafeMutablePointer<ifaddrs>?; guard getifaddrs(&p) == 0 else { return nil }
  defer { freeifaddrs(p) }
  for i in sequence(first: p!, next: { $0.pointee.ifa_next }) {
    guard let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET) else { continue }
    let ip = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
    if isPrivate(ip) { return ip }
  }
  return nil
}
func openSocket(_ port: UInt16) -> Int32? {
  guard let ip = myIP() else { return nil }
  let s = socket(AF_INET, SOCK_DGRAM, 0); var a = sockaddr_in()
  a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian; a.sin_addr.s_addr = ip
  return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, 16) } } == 0 ? s : nil
}
func sendTo(_ s: Int32, _ b: UnsafeRawPointer, _ n: Int, _ to: sockaddr_in) {
  var a = to; _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(s, b, n, 0, $0, 16) } }
}
func receiveFrom(_ s: Int32, _ b: inout [UInt8], _ from: inout sockaddr_in) -> Int {
  var l: socklen_t = 16
  return withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(s, &b, b.count, 0, $0, &l) } }
}
/// C arrays reach Swift as tuples.
func list<A, T>(_ a: A, _ n: UInt32, as: T.Type) -> [T] { withUnsafeBytes(of: a) { Array($0.bindMemory(to: T.self).prefix(Int(n))) } }

var trusted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
print("started, accessibility \(trusted)")
let fd = openSocket(47800) ?? -1
if fd < 0 { print("no Tailscale address yet, retrying"); sleep(3); exit(1) }   // launchd restarts us
var tv = timeval(tv_sec: 0, tv_usec: 500_000)
setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

func screens() -> [core_Screen] {
  var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0; CGGetActiveDisplayList(16, &ids, &n)
  return ids.prefix(Int(n)).map { let r = CGDisplayBounds($0); return core_Screen(left: r.minX, top: r.minY, right: r.maxX, bottom: r.maxY, scale: 1, main: $0 == CGMainDisplayID() ? 1 : 0) }
}
var animate = true, macOrder = false, push = 100.0      // set on the PC, inside every packet

func flags(_ f: UInt32) -> CGEventFlags {
  var o: CGEventFlags = []
  for (b, m) in [(1, .maskCommand), (2, .maskShift), (4, .maskAlternate), (8, .maskControl), (16, .maskAlphaShift), (32, .maskSecondaryFn), (64, .maskNumericPad)] as [(UInt32, CGEventFlags)] where f & b != 0 { o.insert(m) }
  return o
}

// ---- the PC's mouse and keyboard, arriving here
final class Guest {
  var r = core_Receiver(), p = core_Pointer(), keys = core_ToMac(), out = core_Strokes()
  var mask: UInt16 = 0, at = 0.0, on = false, rest = (0.0, 0.0), clicks: Int64 = 1, clickAt = 0.0, clickPos = CGPoint.zero, clickButton = -1, awake: IOPMAssertionID = 0
  let src = CGEventSource(stateID: .hidSystemState)
  var pos: CGPoint { CGPoint(x: p.x, y: p.y) }

  func post(_ type: CGEventType, _ b: Int, _ dx: Double = 0, _ dy: Double = 0) {
    guard let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: pos, mouseButton: CGMouseButton(rawValue: UInt32(b))!) else { return }
    e.setIntegerValueField(.mouseEventButtonNumber, value: Int64(b))
    if type != .mouseMoved { e.setIntegerValueField(.mouseEventClickState, value: clicks) }
    e.setDoubleValueField(.mouseEventDeltaX, value: dx); e.setDoubleValueField(.mouseEventDeltaY, value: dy)
    if keys.mods != 0 { e.flags = flags(keys.mods) }
    e.post(tap: .cghidEventTap)
  }
  func press(_ m: UInt16) {
    for b in 0..<5 where (m ^ mask) & (1 << UInt16(b)) != 0 {
      let down = m & (1 << UInt16(b)) != 0
      if down {
        let same = clickButton == b && hypot(pos.x - clickPos.x, pos.y - clickPos.y) < 5 && now() - clickAt < NSEvent.doubleClickInterval
        clicks = same ? clicks + 1 : 1; clickButton = b; clickAt = now(); clickPos = pos
      }
      mask ^= 1 << UInt16(b)
      switch b {
      case 0: post(down ? .leftMouseDown : .leftMouseUp, 0)
      case 1: post(down ? .rightMouseDown : .rightMouseUp, 1)
      default: post(down ? .otherMouseDown : .otherMouseUp, b)
      }
    }
  }
  func type() {
    for s in list(out.list, out.count, as: core_Stroke.self) {
      guard let e = CGEvent(keyboardEventSource: src, virtualKey: s.code, keyDown: s.down != 0) else { continue }
      e.flags = flags(s.flags)
      if s.again != 0 { e.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
      e.post(tap: .cghidEventTap)
    }
  }
  func letGo() {
    press(0)
    repeat { bl_release_mac(&keys, &out); type() } while out.count > 0
  }

  func packet(_ b: [UInt8], _ n: Int, _ from: sockaddr_in) {
    var e = core_Input(); let quiet = now() - at > 0.1
    guard bl_receive(&r, b, n, toMac, nowMs(), &e) else { return }
    at = now(); push = Double(e.push); macOrder = e.flags & 1 != 0; animate = e.flags & 4 != 0
    host.pcSeen(from, e.flags & 8 != 0, e.flags & 16 != 0, e.active != 0)
    if quiet, let c = CGEvent(source: nil)?.location { p.x = c.x; p.y = c.y }     // the trackpad may have moved it
    if e.active != 0 && trusted {
      if e.fresh != 0 {
        let m = CGDisplayBounds(CGMainDisplayID()); letGo()
        p = core_Pointer(); p.x = m.minX + Double(e.entry_x) * (m.width - 1); p.y = m.minY + 4
        IOPMAssertionDeclareUserActivity("bloodline" as CFString, kIOPMUserActiveLocal, &awake); post(.mouseMoved, 0)
        let x = p.x; if animate { DispatchQueue.main.async { edge.cross(true, x) } }
      }
      if e.dx != 0 || e.dy != 0 {
        let was = p.leave, old = pos, x: Double; var rules = core_Rules(speed: Double(e.speed), need: push, exit_bottom: 0, can_leave: mask == 0 ? 1 : 0)
        let f = bl_pointer_move(&p, screens(), screens().count, Double(e.dx), Double(e.dy), &rules, nowMs()); x = p.x
        if animate && p.leave != 0 && was == 0 { DispatchQueue.main.async { edge.cross(false, x) } }
        else if animate && f > 0 && p.leave == 0 { DispatchQueue.main.async { edge.push(f, x) } }
        let dx = p.x - old.x, dy = p.y - old.y
        if mask & 1 != 0 { post(.leftMouseDragged, 0, dx, dy) } else if mask & 2 != 0 { post(.rightMouseDragged, 1, dx, dy) }
        else if mask != 0 { post(.otherMouseDragged, mask.trailingZeroBitCount, dx, dy) } else { post(.mouseMoved, 0, dx, dy) }
      }
      for m in list(e.buttons, e.button_count, as: UInt16.self) { press(m) }
      for k in list(e.keys, e.key_count, as: UInt16.self) {
        let held = list(keys.held, 16, as: UInt32.self)            // Ctrl+Alt+B on the PC keyboard: scancodes 1D, 38, 30
        if k == 0x8030 && (held[0] | held[8]) >> 29 & 1 != 0 && (held[1] | held[9]) >> 24 & 1 != 0 { letGo(); sound.popUp(); continue }
        bl_key_to_mac(&keys, k, macOrder, &out); type()
      }
      if e.dv != 0 || e.dh != 0 {
        let s = Double(e.scroll) * (e.flags & 2 != 0 ? -1 : 1); rest.0 += Double(e.dv) * s; rest.1 -= Double(e.dh) * s
        let v = Int32(rest.0), h = Int32(rest.1); rest.0 -= Double(v); rest.1 -= Double(h)
        if v != 0 || h != 0 { CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 2, wheel1: v, wheel2: h, wheel3: 0)?.post(tap: .cghidEventTap) }
      }
    } else { letGo() }
    if on != (e.active != 0) { on.toggle(); print(on ? "pointer arrived" : "pointer left") }
    var a = core_Ack(session: e.session, seq: e.seq, t: e.t, ready: trusted ? 1 : 0, leave: p.leave, leave_x: p.leave_x), d = [UInt8](repeating: 0, count: 28)
    let size = Int(bl_ack_write(&a, toMac, &d, 28)); sendTo(fd, d, size, from)
  }
}
let guest = Guest()

// ---- this Mac's trackpad and keyboard, driving the PC. Only hardware events, only while the pointer is there.
final class Host {
  let lock = NSRecursiveLock()
  var out = core_Sender(), keys = core_ToPc(), codes = core_Codes(), edgePush = core_Push(), tap: CFMachPort?
  var pc = sockaddr_in(), pcAt = -10.0, allowed = false, keysToo = true, pcIsHere = false
  var on = false, lastAck = 0.0, endedAt = 0.0, startedAt = 0.0, wheel = (0.0, 0.0)
  var macDown = Set<Int>(), macFlags: CGEventFlags = []          // held here before crossing
  let mods: [(CGEventFlags, UInt32)] = [(.maskCommand, 1), (.maskShift, 2), (.maskAlternate, 4), (.maskControl, 8)]
  init() { out.session = UInt32(Date().timeIntervalSince1970) }

  func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
  func pcSeen(_ a: sockaddr_in, _ ok: Bool, _ k: Bool, _ here: Bool) { locked { pc = a; pcAt = now(); allowed = ok; keysToo = k; pcIsHere = here; if here { end(nil) } } }
  func ack(_ a: core_Ack) { locked { guard on, a.session == out.session else { return }; lastAck = now(); if a.leave != 0 { end(Double(a.leave_x)) } } }
  func send() { var b = [UInt8](repeating: 0, count: 112); out.active = on ? 1 : 0; let n = bl_send_packet(&out, toPC, 0, &b, 112); sendTo(fd, b, Int(n), pc) }
  func beat() { locked {
    if on && now() - lastAck > 0.7 { print("PC stopped answering"); end(nil) }
    if on || now() - endedAt < 0.1 { send() }
  } }
  func hideCursor(_ hide: Bool) {
    // A background app may only hide the pointer after this private switch; Deskflow does the same.
    typealias Conn = @convention(c) () -> Int32
    typealias SetProp = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    let me = UnsafeMutableRawPointer(bitPattern: -2)
    if hide, let a = dlsym(me, "_CGSDefaultConnection"), let b = dlsym(me, "CGSSetConnectionProperty") {
      let c = unsafeBitCast(a, to: Conn.self)(); _ = unsafeBitCast(b, to: SetProp.self)(c, c, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }
    if hide { CGDisplayHideCursor(CGMainDisplayID()) } else { CGDisplayShowCursor(CGMainDisplayID()) }
  }
  func begin(_ at: CGPoint, _ f: CGEventFlags) {
    let r = CGDisplayBounds(CGMainDisplayID())
    bl_send_begin(&out, Float((at.x - r.minX) / r.width)); keys = core_ToPc(); wheel = (0, 0); edgePush = core_Push()
    macFlags = f; on = true; lastAck = now(); startedAt = now()
    CGAssociateMouseAndMouseCursorPosition(0); hideCursor(true)
    if animate { DispatchQueue.main.async { edge.cross(false, at.x) } }
    send(); print("Mac is driving the PC")
  }
  func end(_ at: Double?) {
    guard on else { return }
    on = false; endedAt = now(); send()
    let r = CGDisplayBounds(CGMainDisplayID()), p = CGPoint(x: r.minX + (at ?? Double(out.entry_x)) * (r.width - 1), y: r.minY + 6)
    CGWarpMouseCursorPosition(p); CGAssociateMouseAndMouseCursorPosition(1); hideCursor(false)
    if animate { DispatchQueue.main.async { edge.cross(true, p.x) } }
    print("back on the Mac after \(Int((now() - startedAt) * 1000)) ms")
  }
  func sendCodes() { for c in list(codes.list, codes.count, as: UInt16.self) { bl_send_key(&out, c); send() } }

  // Returns true to keep the event away from the Mac.
  func take(_ type: CGEventType, _ e: CGEvent) -> Bool {
    let code = Int(e.getIntegerValueField(.keyboardEventKeycode)), dx = e.getIntegerValueField(.mouseEventDeltaX), dy = e.getIntegerValueField(.mouseEventDeltaY)
    if !on {
      if type == .keyDown && code == 11 && e.flags.contains([.maskControl, .maskAlternate]) { sound.popUp(); return true }
      if type == .keyDown { macDown.insert(code) } else if type == .keyUp { macDown.remove(code) }
      guard type == .mouseMoved, allowed, !pcIsHere, now() - pcAt < 2.5 else { return false }
      let r = CGDisplayBounds(CGMainDisplayID()), p = e.location; var n: UInt32 = 0
      CGGetDisplaysWithPoint(CGPoint(x: p.x, y: r.minY - 2), 0, nil, &n)
      guard n == 0, p.x >= r.minX, p.x < r.maxX, p.y >= r.minY, p.y <= r.minY + 1, dy < 0 else { if dy > 0 || p.y > r.minY + 1 { edgePush.over = 0 }; return false }
      let f = bl_push(&edgePush, Double(-dy), nowMs(), push * 2)       // firmer: a flick to the menu bar must not cross
      if f < 1 { if animate { DispatchQueue.main.async { edge.push(f, p.x) } }; return false }
      begin(p, e.flags); return true
    }
    switch type {
    case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: bl_send_move(&out, Int32(dx), Int32(dy))
    case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
      let b = type == .leftMouseDown || type == .leftMouseUp ? 0 : type == .rightMouseDown || type == .rightMouseUp ? 1 : Int(e.getIntegerValueField(.mouseEventButtonNumber))
      guard b < 5 else { return true }
      let down = type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
      if down { bl_mods_to_pc(&keys, keys.mods, macOrder, &codes); sendCodes() }
      bl_send_button(&out, 1 << UInt16(b), down)
    case .scrollWheel:
      wheel.0 += e.getDoubleValueField(.scrollWheelEventPointDeltaAxis1) * 1.2; wheel.1 -= e.getDoubleValueField(.scrollWheelEventPointDeltaAxis2) * 1.2
      let v = Int32(wheel.0), h = Int32(wheel.1); wheel.0 -= Double(v); wheel.1 -= Double(h); bl_send_wheel(&out, v, h)
    case .keyDown, .keyUp:
      let down = type == .keyDown
      if down && code == 46 && e.flags.contains([.maskControl, .maskAlternate]) { end(nil); return true }
      if down && code == 11 && e.flags.contains([.maskControl, .maskAlternate]) {     // open the PC's menu
        bl_mods_to_pc(&keys, 0, macOrder, &codes); sendCodes()
        for c in [0x801D, 0x8038, 0x8030, 0x30, 0x38, 0x1D] as [UInt16] { bl_send_key(&out, c); send() }
        return true
      }
      if !keysToo || (!down && macDown.remove(code) != nil) { return false }
      bl_key_to_pc(&keys, UInt16(code), down, macOrder, &codes); sendCodes(); return true
    case .flagsChanged:
      if !keysToo || code == 63 { return false }
      if code == 57 { bl_send_key(&out, 0x803A); bl_send_key(&out, 0x3A); send(); return true }
      // A modifier already held when crossing is released here, where it was pressed.
      for (m, _) in mods where macFlags.contains(m) && !e.flags.contains(m) { macFlags.remove(m); return false }
      bl_mods_to_pc(&keys, mods.reduce(0) { $0 | (e.flags.contains($1.0) && !macFlags.contains($1.0) ? $1.1 : 0) }, macOrder, &codes); sendCodes(); return true
    default: return false
    }
    send(); return true
  }

  func start() {
    let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                .otherMouseDown, .otherMouseUp, .scrollWheel, .keyDown, .keyUp, .flagsChanged]
    let bits = types.reduce(CGEventMask(1 << 14)) { $0 | (1 << CGEventMask($1.rawValue)) }   // 14: volume keys
    let t = Thread {
      while !AXIsProcessTrusted() { sleep(1) }
      let cb: CGEventTapCallBack = { _, type, e, _ in
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { CGEvent.tapEnable(tap: host.tap!, enable: true); return Unmanaged.passUnretained(e) }
        // Events made by software, including the PC mouse we post ourselves, have a sender.
        let hardware = e.getIntegerValueField(.eventSourceUnixProcessID) == 0
        if selftest ? e.getIntegerValueField(.eventSourceUserData) != 0x4D53 : !hardware { return Unmanaged.passUnretained(e) }
        if type.rawValue == 14 {                     // volume keys go to whichever machine is playing
          guard sound.capturing, let n = NSEvent(cgEvent: e), n.subtype.rawValue == 8 else { return Unmanaged.passUnretained(e) }
          let k = n.data1 >> 16 & 0xFFFF; guard [0, 1, 7].contains(k) else { return Unmanaged.passUnretained(e) }
          if n.data1 >> 8 & 0xFF == 0xA { sound.volume(k) }
          return nil
        }
        return host.locked { host.take(type, e) } ? nil : Unmanaged.passUnretained(e)
      }
      self.tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: bits, callback: cb, userInfo: nil)
      guard let tap = self.tap else { print("could not listen to the trackpad"); return }
      print("listening to the trackpad and keyboard")
      CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes); CFRunLoopRun()
    }
    t.qualityOfService = .userInteractive; t.start()
    let b = Thread { while true { usleep(self.on || now() - self.endedAt < 0.2 ? 15_000 : 100_000); self.beat() } }
    b.qualityOfService = .userInteractive; b.start()
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: nil) { _ in self.locked { self.end(nil) } }
    DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: nil) { _ in self.locked { self.end(nil) } }
  }
}
let host = Host()

func listen() {
  var b = [UInt8](repeating: 0, count: 256), from = sockaddr_in(), checked = 0.0, a = core_Ack()
  while true {
    let n = receiveFrom(fd, &b, &from)
    if now() - checked > 1 { checked = now(); let t = AXIsProcessTrusted(); if t != trusted { trusted = t; print("accessibility \(t)") } }
    if now() - guest.at > 1 && guest.at > 0 { guest.letGo() }                      // the PC vanished mid-drag
    guard n > 0, pcIP != 0, from.sin_addr.s_addr == pcIP else { continue }
    if bl_ack_read(b, n, toPC, &a) { host.ack(a) } else { guest.packet(b, n, from) }
  }
}

let app = NSApplication.shared; app.setActivationPolicy(.accessory)
let edge = Edge()
let reader = Thread { listen() }
reader.qualityOfService = .userInteractive; reader.start()
host.start(); sound.start()
if selftest { Thread { runSelftest() }.start() }
let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "input")
app.run()
