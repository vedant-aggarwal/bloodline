// Bloodline on Windows. This file only talks to Windows: hooks, the tray, sockets, drawing on
// screen. Every decision is made in core/*.blood, through the bl_* functions.
// Keys are forwarded only while the pointer is on the Mac. Nothing typed is ever logged.
#define _CRT_SECURE_NO_WARNINGS
#define _WINSOCK_DEPRECATED_NO_WARNINGS
#include <winsock2.h>
#include <windows.h>
#include <shellapi.h>
#include <shellscalingapi.h>
#include <dwmapi.h>
#include <mmsystem.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <time.h>
#include "core.h"

#define PORT       47800
#define TO_MAC     0x3248534D
#define TO_PC      0x3152534D
#define LOST_MS    700              // no answer for this long while on the Mac: come back
#define SPACING    3                // ms between packets
#define WM_ENTER   (WM_APP + 1)
#define WM_LEAVE   (WM_APP + 2)     // wParam 0 pushed back, 1 connection lost, 2 asked to
#define WM_TRAY    (WM_APP + 3)
#define WM_PREVIEW (WM_APP + 4)     // the settings window asks to see the edge
#define KEYS       "bloodline"

static struct { int enabled, keyboard, push, animation, mac_in, trackpad, sound, mac_order; uint32_t tint; char mac[64]; } cfg;
static char dir[MAX_PATH], ini[MAX_PATH];
static int test_mode;               // act on made-up input instead of real input
static HWND win; static HINSTANCE inst; static HHOOK mouse_hook, key_hook;

// Signed: another thread may have stamped t a moment after we read the clock.
static int since(DWORD t) { return (int)(GetTickCount() - t); }
static int64_t now_ms(void) { return (int64_t)GetTickCount64(); }

static void say(const char *f, ...) {
  char p[MAX_PATH + 16], b[32]; snprintf(p, sizeof p, "%slog.txt", dir);
  FILE *o = fopen(p, "a"); if (!o) return;
  fseek(o, 0, SEEK_END); if (ftell(o) > 1000000) { fclose(o); o = fopen(p, "w"); if (!o) return; }
  time_t n = time(0); strftime(b, sizeof b, "%d %b %H:%M:%S ", localtime(&n)); fputs(b, o);
  va_list a; va_start(a, f); vfprintf(o, f, a); va_end(a); fputc('\n', o); fclose(o);
}
static int get(const char *k, int d) { return GetPrivateProfileIntA(KEYS, k, d, ini); }
static void put(const char *k, int v) { char b[16]; snprintf(b, sizeof b, "%d", v); WritePrivateProfileStringA(KEYS, k, b, ini); }

// ---- the link to the Mac
static CRITICAL_SECTION cs;
static core_Sender out;             // guarded by cs
static SOCKET sock; static struct sockaddr_in mac;
static volatile LONG active, mac_ready, seen, rtt_now, rtt_max, rtt_sum, rtt_n;
static volatile DWORD last_ack, entered_at, left_at;
static float leave_x; static HANDLE wake;

#include "motion.h"
#include "sound.h"

static int allowed_address(const char *a) {      // keystrokes travel here, so only over an encrypted network
  uint32_t ip = ntohl(inet_addr(a));
  return (ip >> 22) == (0x64400000u >> 22) || (get("lan", 0) && ip != 0xFFFFFFFF && ip != 0);
}

static void load(void) {
  static FILETIME last; static int once; WIN32_FILE_ATTRIBUTE_DATA a = {0};
  GetFileAttributesExA(ini, GetFileExInfoStandard, &a);
  if (once && !CompareFileTime(&last, &a.ftLastWriteTime)) return;
  once = 1; last = a.ftLastWriteTime;
  cfg.enabled = get("enabled", 1); cfg.keyboard = get("keyboard", 1); cfg.push = get("push", 200); cfg.animation = get("animation", 1);
  cfg.mac_in = get("macin", 1); cfg.trackpad = get("revspeed", 50); cfg.sound = get("audio", 0) & 3; cfg.mac_order = get("macmods", 0);
  cfg.tint = get("red", 0) ? 0xC8102E : 0x8C8C8C;
  GetPrivateProfileStringA(KEYS, "mac", "", cfg.mac, sizeof cfg.mac, ini);
  int ok = allowed_address(cfg.mac);
  EnterCriticalSection(&cs);
  mac.sin_addr.s_addr = sound_to.sin_addr.s_addr = ok ? inet_addr(cfg.mac) : 0;
  out.speed = get("speed", 50) / 100.f; out.scroll = get("scroll", 50) / 100.f; out.push = cfg.push / 2.f;
  out.flags = (cfg.mac_order ? 1 : 0) | (get("reverse", 0) ? 2 : 0) | (cfg.animation ? 4 : 0) | (cfg.keyboard ? 16 : 0);
  LeaveCriticalSection(&cs);
  if (sound_wake) SetEvent(sound_wake);
  if (!cfg.enabled && active) PostMessage(win, WM_LEAVE, 2, 0);
}

// Games hide or fence in the pointer. Leave them alone.
static int fenced(void) {
  RECT r; GetClipCursor(&r);
  return r.right - r.left < GetSystemMetrics(SM_CXVIRTUALSCREEN) || r.bottom - r.top < GetSystemMetrics(SM_CYVIRTUALSCREEN);
}
static int pointer_free(void) { CURSORINFO c = {sizeof c}; return GetCursorInfo(&c) && (c.flags & CURSOR_SHOWING) && !fenced(); }
static int can_arrive(void) {
  if (fenced()) return 0;
  CURSORINFO i = {sizeof i}; if (!GetCursorInfo(&i) || (i.flags & CURSOR_SHOWING)) return 1;
  RECT w; HWND f = GetForegroundWindow(); MONITORINFO m = {sizeof m};
  if (!f || !GetWindowRect(f, &w) || !GetMonitorInfoA(MonitorFromWindow(f, MONITOR_DEFAULTTONEAREST), &m)) return 1;
  return !EqualRect(&w, &m.rcMonitor);
}

// ---- this PC's mouse and keyboard
static core_Push edge; static int edge_ok; static uint16_t held; static uint8_t on_pc[512], on_mac[512];

static void button(uint16_t bit, int down) {
  held = down ? held | bit : held & ~bit;
  if (!active) return;
  EnterCriticalSection(&cs); bl_send_button(&out, bit, down); LeaveCriticalSection(&cs); SetEvent(wake);
}
static void cross(LONG x, int width) {
  EnterCriticalSection(&cs); bl_send_begin(&out, (float)x / width); LeaveCriticalSection(&cs);
  memset(on_mac, 0, sizeof on_mac); edge.over = 0; rtt_max = rtt_sum = rtt_n = 0;
  last_ack = entered_at = GetTickCount(); active = 1; pointer_side(2);
  if (cfg.animation) swell_cross(0, x);
  PostMessage(win, WM_ENTER, 0, 0); SetEvent(wake);
}
static LRESULT CALLBACK on_mouse(int code, WPARAM w, LPARAM l) {
  MSLLHOOKSTRUCT *e = (void *)l;
  // Clicks made by software, remote tools for example, are for this PC.
  if (code != HC_ACTION || !!(e->flags & LLMHF_INJECTED) != test_mode) return CallNextHookEx(mouse_hook, code, w, l);
  int swallow = active;
  switch (w) {
  case WM_MOUSEMOVE:
    if (active) {
      POINT p; GetCursorPos(&p); int dx = e->pt.x - p.x, dy = e->pt.y - p.y;
      if (abs(dx) > 900 || abs(dy) > 900) break;   // something else moved the pointer, not a hand
      EnterCriticalSection(&cs); bl_send_move(&out, dx, dy); LeaveCriticalSection(&cs); SetEvent(wake);
    } else {
      int width = GetSystemMetrics(SM_CXSCREEN), beyond = e->pt.y - (GetSystemMetrics(SM_CYSCREEN) - 1);
      if (beyond <= 0 || e->pt.x < 0 || e->pt.x >= width || held) { if (beyond < 0) edge.over = 0; break; }
      if (edge.over == 0) edge_ok = cfg.enabled && mac_ready && since(last_ack) < 2500 && pointer_free();
      double p = bl_push(&edge, beyond, now_ms(), cfg.push);
      if (!edge_ok) break;
      if (p >= 1) { cross(e->pt.x, width); swallow = 1; } else if (cfg.animation) swell_push(p, e->pt.x);
    }
    break;
  case WM_LBUTTONDOWN: button(1, 1); break;  case WM_LBUTTONUP: button(1, 0); break;
  case WM_RBUTTONDOWN: button(2, 1); break;  case WM_RBUTTONUP: button(2, 0); break;
  case WM_MBUTTONDOWN: button(4, 1); break;  case WM_MBUTTONUP: button(4, 0); break;
  case WM_XBUTTONDOWN: button(HIWORD(e->mouseData) == 1 ? 8 : 16, 1); break;
  case WM_XBUTTONUP:   button(HIWORD(e->mouseData) == 1 ? 8 : 16, 0); break;
  case WM_MOUSEWHEEL: case WM_MOUSEHWHEEL: {
    int d = (short)HIWORD(e->mouseData); if (!active) break;
    EnterCriticalSection(&cs); bl_send_wheel(&out, w == WM_MOUSEWHEEL ? d : 0, w == WM_MOUSEWHEEL ? 0 : d); LeaveCriticalSection(&cs); SetEvent(wake); }
  }
  return swallow ? 1 : CallNextHookEx(mouse_hook, code, w, l);
}

// Volume, media, Print Screen, Pause and Num Lock stay with the PC.
static int mac_key(int sc, int ext) {
  if (ext) return sc == 0x1C || sc == 0x1D || sc == 0x35 || sc == 0x36 || sc == 0x38 || (sc >= 0x47 && sc <= 0x53) || (sc >= 0x5B && sc <= 0x5D);
  return (sc >= 1 && sc <= 0x44) || (sc >= 0x47 && sc <= 0x53) || (sc >= 0x56 && sc <= 0x58);
}
#define EITHER(k) (on_mac[k] | on_mac[(k) | 256] | on_pc[k] | on_pc[(k) | 256])
static LRESULT CALLBACK on_key(int code, WPARAM w, LPARAM l) {
  KBDLLHOOKSTRUCT *e = (void *)l;
  if (code != HC_ACTION || !!(e->flags & LLKHF_INJECTED) != test_mode || e->scanCode > 0xFF) return CallNextHookEx(key_hook, code, w, l);
  int ext = e->flags & LLKHF_EXTENDED ? 1 : 0, down = !(e->flags & LLKHF_UP), k = e->scanCode | ext << 8, to_mac;
  if (e->vkCode >= VK_VOLUME_MUTE && e->vkCode <= VK_VOLUME_UP && sound_side() == 2) { if (down) volume_key(e->vkCode); return 1; }
  // A key is released on the machine it was pressed on, or it would stay stuck there.
  if (down) { to_mac = active && cfg.keyboard && mac_key(e->scanCode, ext) && !on_pc[k]; if (to_mac) on_mac[k] = 1; else on_pc[k] = 1; }
  else { to_mac = on_mac[k] && !on_pc[k]; on_mac[k] = on_pc[k] = 0; if (to_mac && !active) return 1; }
  if (!to_mac) return CallNextHookEx(key_hook, code, w, l);
  if (down && e->vkCode == 'M' && EITHER(0x1D) && EITHER(0x38)) { PostMessage(win, WM_LEAVE, 2, 0); return 1; }
  EnterCriticalSection(&cs); bl_send_key(&out, (uint16_t)(k | (down ? 0x8000 : 0))); LeaveCriticalSection(&cs); SetEvent(wake);
  return 1;
}

// ---- the Mac's trackpad and keyboard, arriving here
static core_Receiver in; static core_Pointer ptr; static DWORD in_at; static uint16_t in_mask; static uint8_t in_down[512];
static core_Screen screens[16]; static size_t screen_n;

static BOOL CALLBACK add_screen(HMONITOR m, HDC d, LPRECT r, LPARAM l) {
  MONITORINFO i = {sizeof i}; UINT x = 96, y; if (screen_n == 16 || !GetMonitorInfoA(m, &i)) return TRUE;
  GetDpiForMonitor(m, MDT_EFFECTIVE_DPI, &x, &y);
  screens[screen_n++] = (core_Screen){i.rcMonitor.left, i.rcMonitor.top, i.rcMonitor.right, i.rcMonitor.bottom, x / 96., i.dwFlags & MONITORINFOF_PRIMARY};
  return TRUE;
}
static void mouse_event_(DWORD flags, int data, int dx, int dy) {
  INPUT i = {INPUT_MOUSE}; i.mi.dwFlags = flags; i.mi.mouseData = data; i.mi.dx = dx; i.mi.dy = dy; SendInput(1, &i, sizeof i);
}
static void place(void) {
  int vx = GetSystemMetrics(SM_XVIRTUALSCREEN), vy = GetSystemMetrics(SM_YVIRTUALSCREEN), vw = GetSystemMetrics(SM_CXVIRTUALSCREEN), vh = GetSystemMetrics(SM_CYVIRTUALSCREEN);
  mouse_event_(MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK, 0, (int)ceil((floor(ptr.x) - vx) * 65536 / vw), (int)ceil((floor(ptr.y) - vy) * 65536 / vh));
}
static void press(uint16_t m) {
  static const DWORD dn[] = {MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_XDOWN, MOUSEEVENTF_XDOWN};
  for (int b = 0; b < 5; b++) if ((m ^ in_mask) & (1 << b)) mouse_event_(m & (1 << b) ? dn[b] : dn[b] << 1, b == 3 ? XBUTTON1 : b == 4 ? XBUTTON2 : 0, 0, 0);
  in_mask = m;
}
static void type(uint16_t k) {
  int c = k & 0x1FF, down = k >> 15; INPUT i = {INPUT_KEYBOARD};
  i.ki.wScan = c & 0xFF; i.ki.dwFlags = KEYEVENTF_SCANCODE | (c & 0x100 ? KEYEVENTF_EXTENDEDKEY : 0) | (down ? 0 : KEYEVENTF_KEYUP);
  in_down[c] = (uint8_t)down; SendInput(1, &i, sizeof i);
}
static int guest;                   // the Mac is driving
static void let_go(void) {
  if (in_mask) press(0);
  for (int c = 0; c < 512; c++) if (in_down[c]) type((uint16_t)c);
  if (guest) { guest = 0; pointer_side(2); say("Mac let go of the PC"); }
}
static void arrive(const uint8_t *b, size_t n) {
  core_Input e; int quiet = since(in_at) > 100;
  if (!bl_receive(&in, b, n, TO_PC, now_ms(), &e)) return;
  in_at = GetTickCount();
  if (!e.active || active || !cfg.mac_in || !cfg.enabled) { let_go(); ptr.leave = e.active; }
  else {
    int width = GetSystemMetrics(SM_CXSCREEN), height = GetSystemMetrics(SM_CYSCREEN); POINT p;
    if (e.fresh || !guest) {
      let_go(); screen_n = 0; EnumDisplayMonitors(0, 0, add_screen, 0);
      ptr = (core_Pointer){e.entry_x * (width - 1), height - 12}; guest = 1; pointer_side(1); place();
      SetThreadExecutionState(ES_DISPLAY_REQUIRED);
      if (cfg.animation) swell_cross(1, ptr.x);
      say("Mac took over the PC");
    } else if (quiet && GetCursorPos(&p) && (p.x != (LONG)floor(ptr.x) || p.y != (LONG)floor(ptr.y))) { ptr.x = p.x; ptr.y = p.y; }  // his own mouse moved it
    if (e.dx || e.dy) {
      uint32_t was = ptr.leave; core_Rules r = {cfg.trackpad / 50., cfg.push, 1, !in_mask};
      double push = bl_pointer_move(&ptr, screens, screen_n, e.dx, e.dy, &r, now_ms()); place();
      if (cfg.animation && ptr.leave && !was) swell_cross(0, ptr.x); else if (cfg.animation && push > 0 && !ptr.leave) swell_push(push, ptr.x);
    }
    for (uint32_t i = 0; i < e.button_count; i++) press(e.buttons[i]);
    for (uint32_t i = 0; i < e.key_count; i++) type(e.keys[i]);
    if (e.dv) mouse_event_(MOUSEEVENTF_WHEEL, e.dv, 0, 0);
    if (e.dh) mouse_event_(MOUSEEVENTF_HWHEEL, e.dh, 0, 0);
  }
  uint8_t a[28]; core_Ack k = {e.session, e.seq, e.t, 1, ptr.leave, ptr.leave_x};
  sendto(sock, (char *)a, (int)bl_ack_write(&k, TO_PC, a, sizeof a), 0, (void *)&mac, sizeof mac);
}

static DWORD WINAPI sender(void *_) {
  for (;;) {
    WaitForSingleObject(wake, active || since(left_at) < 100 ? 15 : 1000);
    if (active && since(last_ack) > LOST_MS) PostMessage(win, WM_LEAVE, 1, 0);
    int open = cfg.enabled && cfg.mac_in && can_arrive(); uint8_t b[112];
    EnterCriticalSection(&cs);
    out.flags = open ? out.flags | 8 : out.flags & ~8; out.active = active;
    int n = (int)bl_send_packet(&out, TO_MAC, GetTickCount(), b, sizeof b);
    LeaveCriticalSection(&cs);
    if (mac.sin_addr.s_addr) sendto(sock, (char *)b, n, 0, (void *)&mac, sizeof mac);
    Sleep(SPACING);
  }
}
static DWORD WINAPI receiver(void *_) {
  for (;;) {
    uint8_t b[256]; struct sockaddr_in f; int fl = sizeof f; core_Ack a;
    int n = recvfrom(sock, (char *)b, sizeof b, 0, (void *)&f, &fl);
    if (guest && since(in_at) > 1000) let_go();                       // the Mac vanished
    if (n < 0) { if (WSAGetLastError() != WSAETIMEDOUT) Sleep(50); continue; }
    if (f.sin_addr.s_addr != mac.sin_addr.s_addr) continue;
    if (!bl_ack_read(b, n, TO_MAC, &a)) { arrive(b, n); continue; }
    if (!seen || mac_ready != (LONG)a.ready) say("Mac %s", a.ready ? "ready" : "reachable, but Accessibility is not allowed");
    seen = 1; mac_ready = a.ready; last_ack = GetTickCount(); rtt_now = last_ack - a.t;
    if (!active || a.session != out.session) continue;
    rtt_sum += rtt_now; rtt_n++; if (rtt_now > rtt_max) rtt_max = rtt_now;
    if (a.leave) { leave_x = a.leave_x; PostMessage(win, WM_LEAVE, 0, 0); }
  }
}

// ---- tray and window
static NOTIFYICONDATAA tray; static UINT taskbar_msg; static BOOL (WINAPI *show_cursor)(BOOL);

static void settings(void) {
  char p[MAX_PATH + 40]; snprintf(p, sizeof p, "%ssettings\\BloodlineSettings.exe", dir);
  if (GetFileAttributesA(p) == INVALID_FILE_ATTRIBUTES) ShellExecuteA(0, "open", "notepad.exe", ini, 0, SW_SHOWNORMAL); else ShellExecuteA(0, "open", p, 0, 0, SW_SHOWNORMAL);
}
static int starts_with_windows(int set) {     // -1 asks, 0 and 1 change it
  HKEY k; char v[MAX_PATH + 24]; if (RegOpenKeyExA(HKEY_CURRENT_USER, "Software\\Microsoft\\Windows\\CurrentVersion\\Run", 0, KEY_READ | KEY_WRITE, &k)) return 0;
  if (set == 0) RegDeleteValueA(k, "Bloodline");
  if (set == 1) { snprintf(v, sizeof v, "\"%sBloodline.exe\"", dir); RegSetValueExA(k, "Bloodline", 0, REG_SZ, (BYTE *)v, (DWORD)strlen(v) + 1); }
  int is = RegQueryValueExA(k, "Bloodline", 0, 0, 0, 0) == ERROR_SUCCESS; RegCloseKey(k); return is;
}
static void menu(HWND h) {
  static const struct { int id; const char *text; } sound[] = {{0, "Sound: each on its own"}, {1, "Sound: this PC"}, {2, "Sound: the Mac"}, {3, "Sound: wherever the pointer is"}};
  HMENU u = CreatePopupMenu(); POINT p; GetCursorPos(&p);
  AppendMenuA(u, 0, 1, "Settings"); AppendMenuA(u, cfg.enabled ? 0 : MF_CHECKED, 2, "Pause"); AppendMenuA(u, get("red", 0) ? MF_CHECKED : 0, 4, "Blood red edge");
  AppendMenuA(u, starts_with_windows(-1) ? MF_CHECKED : 0, 5, "Start with Windows"); AppendMenuA(u, MF_SEPARATOR, 0, 0);
  for (int i = 0; i < 4; i++) AppendMenuA(u, cfg.sound == sound[i].id ? MF_CHECKED : 0, 10 + sound[i].id, sound[i].text);
  AppendMenuA(u, MF_SEPARATOR, 0, 0); AppendMenuA(u, 0, 3, "Quit");
  SetForegroundWindow(h); int c = TrackPopupMenu(u, TPM_RETURNCMD | TPM_RIGHTBUTTON, p.x, p.y, 0, h, 0); DestroyMenu(u);
  if (c == 1) settings();
  if (c == 2) put("enabled", !cfg.enabled);
  if (c == 4) { put("red", !get("red", 0)); load(); swell_preview(); }
  if (c == 5) starts_with_windows(!starts_with_windows(-1));
  if (c >= 10) put("audio", c - 10);
  if (c == 3) { SendMessage(h, WM_LEAVE, 2, 0); PostMessage(h, WM_CLOSE, 0, 0); }
  load();
}
static LRESULT CALLBACK proc(HWND h, UINT m, WPARAM w, LPARAM l) {
  int width = GetSystemMetrics(SM_CXSCREEN), height = GetSystemMetrics(SM_CYSCREEN); static int ticks;
  if (m == taskbar_msg && m) { Shell_NotifyIconA(NIM_ADD, &tray); return 0; }
  switch (m) {
  // The pointer stays where it is, only hidden. Moving it here makes the next movement look like a huge jump.
  case WM_ENTER: if (active && show_cursor) show_cursor(FALSE); return 0;
  case WM_HOTKEY: if (w == 2) { menu(h); return 0; }
    w = 2;  // and leave
  case WM_LEAVE:
    if (!active) return 0;
    if (w) leave_x = out.entry_x;
    active = 0; pointer_side(1); left_at = GetTickCount(); SetEvent(wake);
    SetCursorPos((int)(leave_x * (width - 1)), height - 12); if (show_cursor) show_cursor(TRUE);
    if (cfg.animation) swell_cross(1, leave_x * (width - 1));
    say("back after %dms%s, delay avg %ld ms, worst %ld ms", since(entered_at), w == 1 ? " (connection lost)" : "", rtt_n ? rtt_sum / rtt_n : -1, rtt_max);
    return 0;
  case WM_PREVIEW: swell_preview(); return 0;
  case WM_TIMER: {
    load(); if (swell_stats[0]) { say("%s", swell_stats); swell_stats[0] = 0; }
    if (active) { HDESK d = OpenInputDesktop(0, 0, GENERIC_READ); if (d) CloseDesktop(d); else PostMessage(h, WM_LEAVE, 2, 0); }  // PC got locked
    char t[128]; int up = seen && since(last_ack) < 3000;
    if (!cfg.mac[0]) strcpy(t, "Add your Mac's address in Settings"); else if (!mac.sin_addr.s_addr) strcpy(t, "Use the Mac's Tailscale address (100.x.x.x)");
    else if (!up) strcpy(t, "Mac not reachable"); else if (!mac_ready) strcpy(t, "Allow Bloodline in Accessibility on the Mac");
    else if (!cfg.enabled) strcpy(t, "Paused"); else snprintf(t, sizeof t, "Connected, %ld ms", rtt_now);
    SetWindowTextA(h, t);                           // the settings window reads this
    if (!(ticks % 4)) { snprintf(tray.szTip, sizeof tray.szTip, "Bloodline: %s", t); Shell_NotifyIconA(NIM_MODIFY, &tray); }
    if (++ticks % 120 == 0 && !active) {            // Windows can drop a hook silently, for example after sleep
      UnhookWindowsHookEx(mouse_hook); mouse_hook = SetWindowsHookExA(WH_MOUSE_LL, on_mouse, inst, 0);
      UnhookWindowsHookEx(key_hook); key_hook = SetWindowsHookExA(WH_KEYBOARD_LL, on_key, inst, 0);
    }
    return 0; }
  case WM_TRAY: if (l == WM_LBUTTONUP) settings(); if (l == WM_RBUTTONUP) menu(h); return 0;
  case WM_CLOSE: Shell_NotifyIconA(NIM_DELETE, &tray); PostQuitMessage(0); return 0;
  }
  return DefWindowProcA(h, m, w, l);
}

int WINAPI WinMain(HINSTANCE h, HINSTANCE prev, LPSTR cmd, int show) {
  test_mode = strstr(cmd, "--test") != 0; inst = h;
  CreateMutexA(0, 0, "bloodline"); if (GetLastError() == ERROR_ALREADY_EXISTS) return 1;
  SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
  SetPriorityClass(GetCurrentProcess(), HIGH_PRIORITY_CLASS); timeBeginPeriod(1);
  GetModuleFileNameA(0, dir, MAX_PATH); strrchr(dir, '\\')[1] = 0; snprintf(ini, sizeof ini, "%.240ssettings.ini", dir);
  if (GetFileAttributesA(ini) == INVALID_FILE_ATTRIBUTES) {
    FILE *f = fopen(ini, "w");
    if (f) { fputs("[bloodline]\n; The Mac's Tailscale address, it starts with 100.\nmac=\n; How hard to push before crossing, 10 to 300.\npush=200\n; Speeds in percent: your mouse on the Mac, scrolling there, the trackpad here.\nspeed=50\nscroll=50\nrevspeed=50\n; 1 or 0: keyboard follows the pointer, the Mac may drive this PC, animation, reversed scrolling,\n; and Ctrl/Win/Alt as Control/Option/Command.\nkeyboard=1\nmacin=1\nanimation=1\nreverse=0\nmacmods=0\n", f); fclose(f); }
  }
  InitializeCriticalSection(&cs); wake = CreateEvent(0, 0, 0, 0); out.session = (uint32_t)time(0);
  mac.sin_family = AF_INET; mac.sin_port = htons(PORT); sound_to = mac; sound_to.sin_port = htons(SOUND_PORT);
  // Windows shows the pointer again by itself if this process dies.
  HMODULE m = LoadLibraryA("Magnification.dll");
  if (m) { ((BOOL (WINAPI *)(void))GetProcAddress(m, "MagInitialize"))(); show_cursor = (void *)GetProcAddress(m, "MagShowSystemCursor"); }
  WSADATA wd; WSAStartup(0x202, &wd); sock = open_socket();
  DWORD wait = 500; setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, (char *)&wait, sizeof wait);
  taskbar_msg = RegisterWindowMessageA("TaskbarCreated");
  WNDCLASSA wc = {0}; wc.lpfnWndProc = proc; wc.hInstance = h; wc.lpszClassName = "Bloodline"; RegisterClassA(&wc);
  win = CreateWindowExA(0, "Bloodline", "Starting", WS_POPUP, 0, 0, 0, 0, 0, 0, h, 0); load();
  tray.cbSize = sizeof tray; tray.hWnd = win; tray.uID = 1; tray.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP; tray.uCallbackMessage = WM_TRAY;
  tray.hIcon = LoadImageA(h, MAKEINTRESOURCEA(1), IMAGE_ICON, GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), 0);
  strcpy(tray.szTip, "Bloodline"); Shell_NotifyIconA(NIM_ADD, &tray);
  swell_start(); sound_start();
  mouse_hook = SetWindowsHookExA(WH_MOUSE_LL, on_mouse, h, 0); key_hook = SetWindowsHookExA(WH_KEYBOARD_LL, on_key, h, 0);
  if (!RegisterHotKey(win, 1, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, 'M')) say("Ctrl+Alt+M is taken by another app; it still works while on the Mac");
  if (!RegisterHotKey(win, 2, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, 'B')) say("Ctrl+Alt+B is taken by another app; use the tray icon");
  SetTimer(win, 1, 500, 0);
  CreateThread(0, 0, receiver, 0, 0, 0); SetThreadPriority(CreateThread(0, 0, sender, 0, 0, 0), THREAD_PRIORITY_HIGHEST);
  say("started%s, hooks %s", test_mode ? " (test)" : "", mouse_hook && key_hook ? "ok" : "FAILED");
  MSG g; while (GetMessageA(&g, 0, 0, 0) > 0) DispatchMessageA(&g);
  cfg.enabled = 0; sound_stop(); return 0;
}
