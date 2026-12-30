// Shows the swell that core/motion.blood draws, in a click-through window at the bottom edge.
static CRITICAL_SECTION motion_cs; static core_Motion motion; static HANDLE motion_wake; static int motion_new, preview; static char swell_stats[160];
static void swell_push(double p, double x) { EnterCriticalSection(&motion_cs); bl_motion_push(&motion, p, x, now_ms()); motion_new = 1; LeaveCriticalSection(&motion_cs); SetEvent(motion_wake); }
static void swell_cross(int arriving, double x) { EnterCriticalSection(&motion_cs); bl_motion_cross(&motion, arriving, x); motion_new = 1; LeaveCriticalSection(&motion_cs); SetEvent(motion_wake); }
static void swell_preview(void) { preview = 1; SetEvent(motion_wake); }

static DWORD WINAPI swell(void *_) {
  WNDCLASSA wc = {0}; wc.lpfnWndProc = DefWindowProcA; wc.lpszClassName = "BloodlineEdge"; RegisterClassA(&wc);
  HWND w = CreateWindowExA(WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_NOACTIVATE | WS_EX_TOPMOST | WS_EX_TOOLWINDOW, "BloodlineEdge", "", WS_POPUP, 0, 0, 1, 1, 0, 0, 0, 0);
  double scale = GetDpiForSystem() / 96.; int W = (int)(330 * scale), H = (int)(42 * scale); uint32_t *px;
  BITMAPINFO bi = {{sizeof(BITMAPINFOHEADER), W, -H, 1, 32}}; HDC dc = CreateCompatibleDC(0); SelectObject(dc, CreateDIBSection(dc, &bi, 0, (void **)&px, 0, 0));
  LARGE_INTEGER f, a, b; QueryPerformanceFrequency(&f); SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST);
  for (;;) {
    MsgWaitForMultipleObjects(1, &motion_wake, 0, INFINITE, QS_ALLINPUT);
    MSG g; while (PeekMessageA(&g, 0, 0, 0, PM_REMOVE)) DispatchMessageA(&g);
    if (!motion_new && !preview) continue;
    double demo = -1, worst = 0, sum = 0, slow = 0; int n = 0; QueryPerformanceCounter(&a);
    for (;;) {
      while (PeekMessageA(&g, 0, 0, 0, PM_REMOVE)) DispatchMessageA(&g);
      QueryPerformanceCounter(&b); double dt = (double)(b.QuadPart - a.QuadPart) / f.QuadPart; a = b;
      if (n > 1) { sum += dt; if (dt > worst) worst = dt; }
      if (dt > .05) dt = .05;
      EnterCriticalSection(&motion_cs); motion_new = 0;
      if (preview) { preview = 0; demo = 0; }
      if (demo >= 0) {                              // push, go through, come back
        double was = demo, x = GetSystemMetrics(SM_CXSCREEN) / 2.; demo += dt;
        if (demo < .55) bl_motion_push(&motion, demo / .55, x, now_ms());
        if (demo >= .55 && was < .55) bl_motion_cross(&motion, 0, x);
        if (demo >= 1.5 && was < 1.5) { bl_motion_cross(&motion, 1, x); demo = -1; }
      }
      int more = bl_motion_step(&motion, dt, now_ms()); core_Motion m = motion; LeaveCriticalSection(&motion_cs);
      if (!more && demo < 0) break;
      LARGE_INTEGER c, d; QueryPerformanceCounter(&c); bl_motion_draw(m.k, scale, cfg.tint, W, px, (size_t)W * H); QueryPerformanceCounter(&d);
      double t = (double)(d.QuadPart - c.QuadPart) / f.QuadPart; if (t > slow) slow = t;
      POINT at = {(LONG)(m.x + .5) - W / 2, GetSystemMetrics(SM_CYSCREEN) - H}, z = {0, 0}; SIZE sz = {W, H}; BLENDFUNCTION bf = {AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
      UpdateLayeredWindow(w, 0, &at, &sz, dc, &z, 0, &bf, ULW_ALPHA);
      if (!n++) SetWindowPos(w, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
      DwmFlush();
    }
    ShowWindow(w, SW_HIDE);
    if (n > 3) snprintf(swell_stats, sizeof swell_stats, "edge: %d frames, %.0f fps, longest gap %.1f ms, slowest draw %.1f ms", n, (n - 2) / sum, worst * 1000, slow * 1000);
  }
}
static void swell_start(void) { InitializeCriticalSection(&motion_cs); motion_wake = CreateEvent(0, 0, 0, 0); CreateThread(0, 0, swell, 0, 0, 0); }
