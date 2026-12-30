# Bloodline

One mouse, one keyboard and one pair of speakers for a Windows PC and a Mac. Push the pointer through the edge of the screen and it carries on on the other machine.

![The pointer pushes through the bottom edge of the PC and comes out of the top of the Mac](docs/demo.gif)

The part that thinks is written in [Blood](https://github.com/anomalyco/blood) and runs unchanged on both machines. Thin shells in C (Windows) and Swift (Mac) pass input in and do what comes out.

## What it does

- **Both ways.** The PC's mouse and keyboard drive the Mac. The Mac's trackpad and keyboard drive the PC, across all of its screens.
- **Shortcuts that fit.** Ctrl+C on the PC keyboard is ⌘C on the Mac, Alt+Tab switches apps, Home goes to the start of the line. The same in the other direction.
- **Sound where you want it.** On the PC, on the Mac, each on its own, or wherever the pointer is. Volume keys follow.
- **Leaves games alone.** It does not cross while a game hides or fences the pointer.
- **Small.** The Windows app is one 133 KB file and uses about 20 MB of memory.

Over Tailscale between two different Wi-Fi networks, a round trip took about 9 ms.

## Is it safe?

Your keystrokes travel between the two machines, so read this part.

- Bloodline does not encrypt anything itself. It relies on [Tailscale](https://tailscale.com), which does, and refuses any address outside Tailscale's range. The `lan` setting turns that check off. Don't use it on a network you share.
- Each machine only listens to the one address you give it.
- Keys are captured only while the pointer is on the other machine. Nothing you type is logged.
- Blood is pre-alpha, and so is this.

## Set it up

You need Windows 10 or 11, a Mac with Apple silicon and macOS 15 or newer, and Tailscale on both.

1. **PC:** put `Bloodline.exe` in a folder of its own and start it. Right-click the tray icon, pick Settings, and fill in the Mac's Tailscale address. If Windows says `VCRUNTIME140.dll` is missing, install Microsoft's [Visual C++ runtime](https://aka.ms/vs/17/release/vc_redist.x64.exe).
2. **Mac:** build it (below), then run `mac/install.sh`. Allow Bloodline under System Settings, Privacy & Security, Accessibility.
3. **Mac:** click the drop in the menu bar, pick "PC address…", and fill in the PC's Tailscale address.

Now push the pointer down past the bottom of the PC's main screen. Push it up past the top of the Mac to go back. Ctrl+Alt+M (⌃⌥M) brings it home from anywhere.

**Controls:** right-click the tray icon on the PC, or click the drop in the Mac's menu bar, to pause sharing and choose where sound plays. Ctrl+Alt+B (⌃⌥B) opens the same controls at the pointer, handy when the notch leaves no room for the drop.

<img src="docs/panel.png" alt="The Mac control panel: sharing on or off, and where sound plays" width="290">

macOS asks for one more permission the first time you play the Mac's sound on the PC.

## Build it

**Mac**, with Blood 0.0.28 and the Xcode command line tools:

```sh
mac/build.sh        # build/Bloodline.app. Set SIGN to your certificate to keep permissions between builds.
mac/install.sh
```

**Windows.** The Blood core is compiled to Windows object files on the Mac, then linked on the PC with Visual Studio Build Tools:

```sh
windows/objects.sh  # on the Mac: writes build/obj and build/core.h
```

```bat
rem on the PC, with those two copied over: writes build\Bloodline.exe
windows\build.bat
```

`windows/settings` is an optional settings window (.NET 10). Publish it to a `settings` folder next to `Bloodline.exe`, and the tray opens it instead of Notepad.

**Tests:** `cd core && blood test`

## How it works

| File | What it decides |
|---|---|
| [`core/wire.blood`](core/wire.blood) | The packets. Each one carries running totals and the last few clicks and keys, so the next packet heals a lost one. One test throws away a third of them and checks that nothing goes missing. |
| [`core/edge.blood`](core/edge.blood) | When a push goes through, and where the pointer may go across several screens |
| [`core/keys.blood`](core/keys.blood) | Which key is which, and which shortcut means what |
| [`core/sound.blood`](core/sound.blood) | Sound packets, and the short buffer that bends its speed so two sound cards never drift apart |
| [`core/motion.blood`](core/motion.blood) | The swell at the edge of the screen |

## Known limits

- The Mac sits below the PC's main screen. Other layouts aren't there yet.
- Windows hides input from Bloodline while an app running as administrator is in front.
- macOS hides the keyboard from it while a password field has focus.
- Keys are matched by position, for a US layout.

MIT licensed.
