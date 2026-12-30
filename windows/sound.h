// Sound devices on Windows. The buffer, the packets and who plays are in core/sound.blood.
#include <initguid.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <endpointvolume.h>
#define SOUND_PORT 47801
#define SOUND_MAGIC 0x3141534D
typedef struct { uint32_t magic, kind, a, b, c, d, e; } Control;   // kind 2: volume keys, then where sound plays or a menu choice
static SOCKET sound_sock; static struct sockaddr_in sound_to; static HANDLE sound_wake;
static volatile LONG side = 1, muted; static volatile DWORD peer_at; static volatile uint32_t vol_up, vol_down, vol_mute;
static void pointer_side(int s) { if (side != s) { side = s; if (sound_wake) SetEvent(sound_wake); } }
static int sound_side(void) { return (int)bl_sound_side(cfg.enabled, cfg.sound, side, peer_at ? since(peer_at) : 1 << 30); }
static void volume_key(DWORD vk) { if (vk == VK_VOLUME_UP) vol_up++; else if (vk == VK_VOLUME_DOWN) vol_down++; else vol_mute++; SetEvent(sound_wake); }
static SOCKET open_socket(void) {
  SOCKET s = socket(AF_INET, SOCK_DGRAM, 0); struct sockaddr_in me = {AF_INET}; bind(s, (void *)&me, sizeof me);
  DWORD off = 0, got; WSAIoctl(s, 0x9800000C, &off, 4, 0, 0, &got, 0, 0); return s;   // ignore "port unreachable"
}

// ---- capture everything this PC plays except ourselves. Works while the speakers are muted.
typedef struct { DWORD type, pid, mode; } ActParams;            // AUDIOCLIENT_ACTIVATION_PARAMS
DEFINE_GUID(IID_Handler, 0x41D949AB, 0x9862, 0x444A, 0x80, 0xF6, 0xC2, 0x61, 0x33, 0x4D, 0xA5, 0xEB);
DEFINE_GUID(IID_Agile, 0x94EA2B94, 0xE9CC, 0x49E0, 0xC0, 0xFF, 0xEE, 0x64, 0xCA, 0x8F, 0x5B, 0x90);
DEFINE_GUID(IID_Client, 0x1CB9AD4C, 0xDBFA, 0x4C32, 0xB1, 0x78, 0xC2, 0xF5, 0x68, 0xA7, 0x03, 0xB2);
DEFINE_GUID(IID_Capture, 0xC8ADBD64, 0xE71E, 0x48A0, 0xA4, 0xDE, 0x18, 0x5C, 0x39, 0x5C, 0xD3, 0x17);
DEFINE_GUID(IID_Render, 0xF294ACFC, 0x3146, 0x4483, 0xA7, 0xBF, 0xAD, 0xDC, 0xA7, 0xC2, 0x60, 0xE2);
DEFINE_GUID(IID_Enum, 0xA95664D2, 0x9614, 0x4F35, 0xA7, 0x46, 0xDE, 0x8D, 0xB6, 0x36, 0x17, 0xE6);
DEFINE_GUID(CLSID_Enum, 0xBCDE0395, 0xE52F, 0x467C, 0x8E, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E);
DEFINE_GUID(IID_Volume, 0x5CDF2C82, 0x841E, 0x4546, 0x97, 0x22, 0x0C, 0xF7, 0x40, 0x78, 0x22, 0x9A);
struct OpVtbl; typedef struct { struct OpVtbl *v; } Op;
struct OpVtbl { void *q, *a; ULONG (WINAPI *Release)(Op *); HRESULT (WINAPI *Get)(Op *, HRESULT *, IUnknown **); };
typedef struct { void **v; HANDLE done; } Handler;
static HRESULT WINAPI hQ(Handler *t, REFIID i, void **o) { if (IsEqualGUID(i, &IID_IUnknown) || IsEqualGUID(i, &IID_Handler) || IsEqualGUID(i, &IID_Agile)) { *o = t; return S_OK; } *o = 0; return E_NOINTERFACE; }
static ULONG WINAPI hR(Handler *t) { return 1; }
static HRESULT WINAPI hDone(Handler *t, Op *o) { SetEvent(t->done); return S_OK; }
static void *hV[] = { hQ, hR, hR, hDone };
static const WAVEFORMATEX WF = { WAVE_FORMAT_PCM, 2, 48000, 192000, 4, 16, 0 };

static IAudioClient *openCapture(HANDLE ev, IAudioCaptureClient **cap) {
  static HRESULT (WINAPI *act)(LPCWSTR, REFIID, PROPVARIANT *, void *, Op **);
  if (!act) act = (void *)GetProcAddress(LoadLibraryA("mmdevapi.dll"), "ActivateAudioInterfaceAsync");
  static Handler h = { hV }; if (!h.done) h.done = CreateEvent(0, 0, 0, 0);
  ActParams a = { 1, GetCurrentProcessId(), 1 }; PROPVARIANT pv = { 0 }; pv.vt = VT_BLOB; pv.blob.cbSize = sizeof a; pv.blob.pBlobData = (void *)&a;
  Op *op = 0; HRESULT hr, r2 = E_FAIL; IAudioClient *c = 0;
  hr = act ? act(L"VAD\\Process_Loopback", &IID_Client, &pv, &h, &op) : E_NOTIMPL;
  if (SUCCEEDED(hr)) { WaitForSingleObject(h.done, 3000); hr = op->v->Get(op, &r2, (IUnknown **)&c); if (SUCCEEDED(hr)) hr = r2; op->v->Release(op); }
  if (SUCCEEDED(hr)) hr = c->lpVtbl->Initialize(c, AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK, 200000, 0, &WF, 0);
  if (SUCCEEDED(hr)) hr = c->lpVtbl->SetEventHandle(c, ev);
  if (SUCCEEDED(hr)) hr = c->lpVtbl->GetService(c, &IID_Capture, (void **)cap);
  if (SUCCEEDED(hr)) hr = c->lpVtbl->Start(c);
  if (FAILED(hr)) { say("sound capture failed %08lx", hr); if (c) c->lpVtbl->Release(c); return 0; }
  return c;
}

static IMMDevice *defaultOut(void) {
  static __declspec(thread) IMMDeviceEnumerator *e; IMMDevice *d = 0;
  if (!e) CoCreateInstance(&CLSID_Enum, 0, CLSCTX_ALL, &IID_Enum, (void **)&e);
  if (e) e->lpVtbl->GetDefaultAudioEndpoint(e, eRender, eConsole, &d);
  return d;
}

// ---- the PC's own speakers: silent while its sound plays on the Mac
static IAudioEndpointVolume *mv; static wchar_t mid[256];
static void unmute(void) {
  if (mv) { mv->lpVtbl->SetMute(mv, FALSE, 0); mv->lpVtbl->Release(mv); mv = 0; }
  if (muted) { muted = 0; put("muted", 0); }
}
static void mute(void) {                                        // also called every half second: follows a new default device
  IMMDevice *d = defaultOut(); wchar_t *id = 0; if (!d) return;
  d->lpVtbl->GetId(d, &id);
  if (!muted || (id && wcscmp(id, mid))) {
    if (mv) { mv->lpVtbl->SetMute(mv, FALSE, 0); mv->lpVtbl->Release(mv); mv = 0; }
    wcsncpy(mid, id ? id : L"", 255); BOOL was = 0;
    if (SUCCEEDED(d->lpVtbl->Activate(d, &IID_Volume, CLSCTX_ALL, 0, (void **)&mv))) {
      mv->lpVtbl->GetMute(mv, &was);
      if (was) { mv->lpVtbl->Release(mv); mv = 0; }             // he muted it himself: not ours to undo
      else { put("muted", 1); mv->lpVtbl->SetMute(mv, TRUE, 0); }
    }
    muted = 1;
  } else if (mv) { BOOL m = 1; mv->lpVtbl->GetMute(mv, &m); if (!m) mv->lpVtbl->SetMute(mv, TRUE, 0); }
  CoTaskMemFree(id); d->lpVtbl->Release(d);
}


static CRITICAL_SECTION jitter_cs; static core_Jitter jitter; static int16_t ring[192000]; static uint8_t store[988 * 4]; static core_Packer pack;

static DWORD WINAPI capture(void *_) {
  CoInitializeEx(0, COINIT_MULTITHREADED); HANDLE ev = CreateEvent(0, 0, 0, 0); SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_TIME_CRITICAL);
  if (get("muted", 0)) { IMMDevice *d = defaultOut(); if (d && SUCCEEDED(d->lpVtbl->Activate(d, &IID_Volume, CLSCTX_ALL, 0, (void **)&mv))) { muted = 1; unmute(); } }  // we died while muted
  static int16_t silence[9600];
  for (;;) {
    if (sound_side() != 2) { Sleep(30); continue; }
    IAudioCaptureClient *cap; IAudioClient *c = openCapture(ev, &cap); if (!c) { Sleep(3000); continue; }
    mute(); memset(store, 0, sizeof store); pack = (core_Packer){0, 0, GetTickCount(), 0, 40}; say("sound: PC to Mac");
    DWORD chk = GetTickCount(); HRESULT hr = S_OK;
    while (sound_side() == 2 && SUCCEEDED(hr)) {
      WaitForSingleObject(ev, 100); UINT32 n = 0;
      while (SUCCEEDED(hr = cap->lpVtbl->GetNextPacketSize(cap, &n)) && n) {
        BYTE *d; DWORD fl; if (FAILED(hr = cap->lpVtbl->GetBuffer(cap, &d, &n, &fl, 0, 0))) break;
        const int16_t *pcm = (fl & AUDCLNT_BUFFERFLAGS_SILENT) && n <= 4800 ? silence : (int16_t *)d; uint64_t used = 0; int k;
        while ((k = bl_sound_pack(&pack, store, sizeof store, pcm, (size_t)n * 2, &used)) != -1) {
          if (k < 0) continue;
          const uint8_t *a = store + k * 988, *b = store + (k + 1) % 4 * 988;
          sendto(sound_sock, (char *)a, 988, 0, (void *)&sound_to, sizeof sound_to);
          if (*(uint32_t *)b == SOUND_MAGIC) sendto(sound_sock, (char *)b, 988, 0, (void *)&sound_to, sizeof sound_to);
        }
        cap->lpVtbl->ReleaseBuffer(cap, n);
      }
      if (since(chk) > 500) { chk = GetTickCount(); mute(); }
    }
    c->lpVtbl->Stop(c); cap->lpVtbl->Release(cap); c->lpVtbl->Release(c); unmute(); say("sound: PC on its own speakers");
  }
}

static volatile DWORD heard_at;
static DWORD WINAPI playback(void *_) {
  static const WAVEFORMATEX F = {WAVE_FORMAT_IEEE_FLOAT, 2, 48000, 384000, 8, 32, 0};
  CoInitializeEx(0, COINIT_MULTITHREADED); HANDLE ev = CreateEvent(0, 0, 0, 0); SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_TIME_CRITICAL);
  for (;;) {
    if (sound_side() != 1 || !heard_at || since(heard_at) > 1000) { Sleep(20); continue; }
    IMMDevice *d = defaultOut(); IAudioClient *c = 0; IAudioRenderClient *r = 0; UINT32 size = 0, pad; HRESULT hr = d ? S_OK : E_FAIL;
    if (d) hr = d->lpVtbl->Activate(d, &IID_Client, CLSCTX_ALL, 0, (void **)&c);
    if (SUCCEEDED(hr)) hr = c->lpVtbl->Initialize(c, AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_EVENTCALLBACK | 0x80000000 | 0x08000000, 200000, 0, &F, 0);  // convert, good quality
    if (SUCCEEDED(hr)) hr = c->lpVtbl->SetEventHandle(c, ev);
    if (SUCCEEDED(hr)) hr = c->lpVtbl->GetBufferSize(c, &size);
    if (SUCCEEDED(hr)) hr = c->lpVtbl->GetService(c, &IID_Render, (void **)&r);
    if (SUCCEEDED(hr)) hr = c->lpVtbl->Start(c);
    if (SUCCEEDED(hr)) say("sound: Mac to PC"); else say("sound output failed %08lx", hr);
    wchar_t *id = 0, *now = 0; if (d) d->lpVtbl->GetId(d, &id); DWORD chk = GetTickCount(); uint32_t gaps = jitter.gaps; jitter.peak = 0;
    while (SUCCEEDED(hr) && sound_side() == 1 && since(heard_at) < 5000) {
      WaitForSingleObject(ev, 100); BYTE *b;
      if (FAILED(hr = c->lpVtbl->GetCurrentPadding(c, &pad))) break;
      if (size - pad && SUCCEEDED(hr = r->lpVtbl->GetBuffer(r, size - pad, &b))) {
        EnterCriticalSection(&jitter_cs); bl_sound_out(&jitter, ring, 192000, (float *)b, (size_t)(size - pad) * 2); LeaveCriticalSection(&jitter_cs);
        hr = r->lpVtbl->ReleaseBuffer(r, size - pad, 0);
      }
      if (since(chk) > 700) { chk = GetTickCount(); IMMDevice *e = defaultOut(); if (e) { e->lpVtbl->GetId(e, &now); int same = id && now && !wcscmp(id, now); CoTaskMemFree(now); e->lpVtbl->Release(e); if (!same) break; } }
    }
    say("sound: Mac to PC ended, %u gaps, buffer %.0f ms, peak %u%%", jitter.gaps - gaps, jitter.target / 48, jitter.peak * 100 / 32768);
    if (c) { c->lpVtbl->Stop(c); c->lpVtbl->Release(c); } if (r) r->lpVtbl->Release(r); if (d) d->lpVtbl->Release(d); CoTaskMemFree(id);
    if (FAILED(hr)) Sleep(1000);
  }
}

static DWORD WINAPI control(void *_) {
  for (;;) {
    Control c = {SOUND_MAGIC, 2, vol_up, vol_down, vol_mute, sound_side(), cfg.enabled | cfg.sound << 8};
    if (sound_to.sin_addr.s_addr) sendto(sound_sock, (char *)&c, sizeof c, 0, (void *)&sound_to, sizeof sound_to);
    WaitForSingleObject(sound_wake, 250);
  }
}
static void tap(WORD vk) { INPUT i[2] = {{INPUT_KEYBOARD}, {INPUT_KEYBOARD}}; i[0].ki.wVk = i[1].ki.wVk = vk; i[1].ki.dwFlags = KEYEVENTF_KEYUP; SendInput(2, i, sizeof *i); }
static DWORD WINAPI sound_listen(void *_) {
  static uint8_t b[2048]; Control was = {0}, *c = (Control *)b;
  for (;;) {
    struct sockaddr_in f; int fl = sizeof f, n = recvfrom(sound_sock, (char *)b, sizeof b, 0, (void *)&f, &fl);
    if (n < 0) { Sleep(20); continue; }
    if (n < (int)sizeof *c || f.sin_addr.s_addr != sound_to.sin_addr.s_addr) continue;
    EnterCriticalSection(&jitter_cs); int ok = bl_sound_in(&jitter, ring, 192000, b, n, now_ms()); LeaveCriticalSection(&jitter_cs);
    if (ok) { heard_at = GetTickCount() | 1; continue; }
    if (c->magic != SOUND_MAGIC || c->kind != 2) continue;
    peer_at = GetTickCount() | 1;
    if (was.magic) {
      for (; was.a != c->a && c->a - was.a < 50; was.a++) tap(VK_VOLUME_UP);
      for (; was.b != c->b && c->b - was.b < 50; was.b++) tap(VK_VOLUME_DOWN);
      if (was.c != c->c) tap(VK_VOLUME_MUTE);
      if (was.d != c->d) {                          // something was chosen in the Mac's menu
        int k = c->e >> 8 & 0xFF, v = c->e & 0xFF;
        if (k == 1) put("enabled", !!v);
        if (k == 2 && v < 4) put("audio", v);
        PostMessage(win, WM_TIMER, 1, 0);
      }
    }
    was = *c;
  }
}
static void sound_start(void) {
  InitializeCriticalSection(&jitter_cs); jitter.target = 2880; sound_sock = open_socket(); int big = 1 << 18; setsockopt(sound_sock, SOL_SOCKET, SO_RCVBUF, (char *)&big, sizeof big);
  sound_wake = CreateEvent(0, 0, 0, 0); CreateThread(0, 0, sound_listen, 0, 0, 0); CreateThread(0, 0, control, 0, 0, 0); CreateThread(0, 0, capture, 0, 0, 0); CreateThread(0, 0, playback, 0, 0, 0);
}
static void sound_stop(void) { CoInitializeEx(0, COINIT_MULTITHREADED); unmute(); }
