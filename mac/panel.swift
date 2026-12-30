// The control panel: everything in the menu bar menu, in a small window that always has room.
import SwiftUI

/// macOS greys out its own switches in a window that is never active, so on and off look the same.
struct Switch: ToggleStyle {
  func makeBody(configuration c: Configuration) -> some View {
    Button { c.isOn.toggle() } label: {
      HStack {
        c.label; Spacer()
        Capsule().fill(c.isOn ? Color(red: 0.78, green: 0.06, blue: 0.18) : Color.primary.opacity(0.2)).frame(width: 38, height: 22)
          .overlay(alignment: c.isOn ? .trailing : .leading) { Circle().fill(.white).padding(2) }
      }.contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityAddTraits(.isToggle).accessibilityValue(c.isOn ? "on" : "off")
  }
}

struct Controls: View {
  let close: () -> Void
  var body: some View {
    TimelineView(.periodic(from: .now, by: 0.3)) { _ in
      let ready = sound.online && sound.enabled
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 8) {
          Image(systemName: ready ? "drop.fill" : "drop").foregroundStyle(ready ? Color(red: 0.78, green: 0.06, blue: 0.18) : .secondary)
          Text(sound.status).font(.headline)
          Spacer()
          Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.secondary).help("Close").accessibilityLabel("Close")
        }
        row("Share with the PC", Binding(get: { sound.enabled }, set: { sound.enabled = $0; sound.choose(1, $0 ? 1 : 0) })).disabled(!sound.online)
        VStack(alignment: .leading, spacing: 6) {
          Text("Play sound on").font(.subheadline).foregroundStyle(.secondary)
          ForEach([(0, "Each on its own", "speaker.wave.2"), (2, "This Mac", "laptopcomputer"), (1, "The PC", "desktopcomputer"), (3, "Wherever the pointer is", "cursorarrow")], id: \.0) { k, name, symbol in
            Button { sound.pick(mode: k) } label: {
              HStack(spacing: 8) { Image(systemName: symbol).frame(width: 20); Text(name); Spacer(); if sound.mode == k { Image(systemName: "checkmark") } }
                .padding(.vertical, 6).padding(.horizontal, 8).contentShape(Rectangle())
                .background(sound.mode == k ? Color.primary.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
            }.buttonStyle(.plain).disabled(!ready).accessibilityAddTraits(sound.mode == k ? .isSelected : [])
          }
        }
        row("Blood red edge", Binding(get: { sound.red }, set: { _ in sound.toggleRed() }))
        HStack {
          Button("PC address…") { close(); sound.address() }
          if sound.allowed != 0 && (sound.mode == 1 || sound.mode == 3) { Button("Allow sound recording…") { sound.allow() } }
        }
      }.padding(18).frame(width: 290).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
  }
  func row(_ name: String, _ on: Binding<Bool>) -> some View {
    Toggle(name, isOn: on).toggleStyle(Switch())
  }
}

final class Panel {
  var win: NSPanel?, outside: Any?
  func toggle() { win == nil ? open() : close() }
  func close() { if let o = outside { NSEvent.removeMonitor(o) }; outside = nil; win?.orderOut(nil); win = nil }
  func open() {
    let view = NSHostingView(rootView: Controls { [weak self] in self?.close() }), size = view.fittingSize
    let w = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    w.contentView = view; w.isOpaque = false; w.backgroundColor = .clear; w.level = .popUpMenu; w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    let p = NSEvent.mouseLocation, s = (NSScreen.screens.first { $0.frame.contains(p) } ?? NSScreen.screens[0]).visibleFrame
    w.setFrameOrigin(NSPoint(x: min(max(p.x - size.width / 2, s.minX + 8), s.maxX - size.width - 8), y: min(max(p.y - size.height - 12, s.minY + 8), s.maxY - size.height - 8)))
    w.orderFrontRegardless(); win = w
    outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.close() }
  }
}
let controls = Panel()
