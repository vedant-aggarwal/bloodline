// Shows the swell from core/motion.blood, hanging from the top edge.
import AppKit

final class Edge: NSObject {
  let W = 330.0, H = 90.0
  let win: NSPanel, view = NSView(), blob = CAShapeLayer()
  var link: CADisplayLink?, last = 0.0, m = core_Motion()
  override init() {
    win = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 90), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    super.init()
    win.isOpaque = false; win.backgroundColor = .clear; win.hasShadow = false; win.ignoresMouseEvents = true
    win.level = .screenSaver; win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    view.wantsLayer = true; win.contentView = view
    blob.contentsScale = NSScreen.main?.backingScaleFactor ?? 2; view.layer!.addSublayer(blob)
  }
  func push(_ f: Double, _ x: Double) { bl_motion_push(&m, f, x, nowMs()); run() }
  func cross(_ arriving: Bool, _ x: Double) { bl_motion_cross(&m, arriving, x); run() }
  func run() {
    guard link == nil else { return }
    last = 0; draw(); win.orderFrontRegardless()
    link = view.displayLink(target: self, selector: #selector(tick))
    link!.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    link!.add(to: .main, forMode: .common)
  }
  @objc func tick(_ l: CADisplayLink) {
    let dt = last == 0 ? l.duration : min(max(l.targetTimestamp - last, 0), 0.05); last = l.targetTimestamp
    if !bl_motion_step(&m, dt, nowMs()) { l.invalidate(); link = nil; win.orderOut(nil); return }
    draw()
  }
  func draw() {
    guard let s = NSScreen.screens.first else { return }
    win.setFrameOrigin(NSPoint(x: s.frame.minX + m.x - W / 2, y: s.frame.maxY - H))
    var full = 36.0                                  // under the notch, reach down past it
    if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea, m.x > l.maxX - s.frame.minX - 20, m.x < r.minX - s.frame.minX + 20 { full += s.safeAreaInsets.top }
    let path = CGMutablePath(); path.move(to: CGPoint(x: 0, y: H))
    for i in stride(from: 0.0, through: W, by: 3) { path.addLine(to: CGPoint(x: i, y: H - bl_motion_height(m.k, full, i - W / 2))) }
    path.addLine(to: CGPoint(x: W, y: H)); path.closeSubpath()
    CATransaction.begin(); CATransaction.setDisableActions(true)
    blob.fillColor = sound.red ? CGColor(red: 0.78, green: 0.06, blue: 0.18, alpha: 0.6) : CGColor(gray: 0.55, alpha: 0.52)
    blob.path = path; blob.opacity = Float(bl_motion_alpha(m.k))
    CATransaction.commit()
  }
}

// Bloodline --selftest: made-up trackpad and key events, sent through the real path to the PC.
func runSelftest() {
  let s = CGEventSource(stateID: .privateState)!; s.userData = 0x4D53
  func go(_ t: CGEventType, _ dx: Int64 = 0, _ dy: Int64 = 0) {
    let e = CGEvent(mouseEventSource: s, mouseType: t, mouseCursorPosition: CGPoint(x: 700, y: 0), mouseButton: t == .rightMouseDown || t == .rightMouseUp ? .right : .left)!
    e.setIntegerValueField(.mouseEventDeltaX, value: dx); e.setIntegerValueField(.mouseEventDeltaY, value: dy); e.post(tap: .cghidEventTap); usleep(8000)
  }
  func key(_ c: CGKeyCode, _ f: CGEventFlags = [], mod: CGKeyCode? = nil) {
    func modifier(_ m: CGKeyCode, _ down: Bool) { let e = CGEvent(keyboardEventSource: s, virtualKey: m, keyDown: down)!; e.type = .flagsChanged; e.flags = down ? f : []; e.post(tap: .cghidEventTap); usleep(20000) }
    if let m = mod { modifier(m, true) }
    for d in [true, false] { let e = CGEvent(keyboardEventSource: s, virtualKey: c, keyDown: d)!; e.flags = f; e.post(tap: .cghidEventTap); usleep(20000) }
    if let m = mod { modifier(m, false) }
  }
  sleep(4)
  for _ in 0..<60 { go(.mouseMoved, 0, -8) }
  usleep(300_000); print("selftest: crossed \(host.on)")
  guard host.on else { return }                      // never type or click on the Mac itself
  for _ in 0..<40 { go(.mouseMoved, 0, -8) }
  for t in [CGEventType.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp] { go(t) }
  key(4); key(8, .maskCommand, mod: 55); key(48, .maskCommand, mod: 55); key(123, .maskCommand, mod: 55); key(123, .maskAlternate, mod: 58); key(0)
  CGEvent(scrollWheelEvent2Source: s, units: .pixel, wheelCount: 1, wheel1: -100, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
  usleep(200_000)
  for _ in 0..<120 where host.on { go(.mouseMoved, 0, 8) }
  usleep(200_000); print("selftest: came back \(!host.on)")
}
