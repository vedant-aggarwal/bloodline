using System; using System.Collections.Generic; using System.IO; using System.Linq; using System.Runtime.InteropServices; using System.Text;
using System.Windows; using System.Windows.Controls; using System.Windows.Media; using System.Windows.Threading; using Microsoft.Win32;
namespace Bloodline;
public partial class App : Application { }
public partial class MainWindow : Window {
  [DllImport("kernel32", CharSet = CharSet.Unicode)] static extern int GetPrivateProfileInt(string s, string k, int d, string f);
  [DllImport("kernel32", CharSet = CharSet.Unicode)] static extern bool WritePrivateProfileString(string s, string k, string v, string f);
  [DllImport("user32", CharSet = CharSet.Unicode)] static extern IntPtr FindWindow(string c, string t);
  [DllImport("user32", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder b, int n);
  [DllImport("user32")] static extern bool PostMessage(IntPtr h, int m, IntPtr w, IntPtr l);
  const string Run = @"Software\Microsoft\Windows\CurrentVersion\Run";
  static readonly string Root = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, ".."));
  static readonly string Ini = Path.Combine(Root, "settings.ini"), Exe = Path.Combine(Root, "Bloodline.exe");
  static readonly Dictionary<string, int> Def = new() { ["enabled"] = 1, ["keyboard"] = 1, ["speed"] = 50, ["scroll"] = 50, ["push"] = 200, ["red"] = 0, ["animation"] = 1, ["reverse"] = 0, ["macmods"] = 0, ["audio"] = 0, ["macin"] = 1, ["revspeed"] = 50 };
  [DllImport("kernel32", CharSet = CharSet.Unicode)] static extern int GetPrivateProfileString(string s, string k, string d, StringBuilder b, int n, string f);
  static int Get(string k) => GetPrivateProfileInt("bloodline", k, Def[k], Ini);
  static void Set(string k, int v) => WritePrivateProfileString("bloodline", k, v.ToString(), Ini);
  static IEnumerable<T> All<T>(DependencyObject o) where T : DependencyObject =>
    LogicalTreeHelper.GetChildren(o).OfType<DependencyObject>().SelectMany(c => (c is T t ? new[] { t } : Array.Empty<T>()).Concat(All<T>(c)));
  public MainWindow() {
    InitializeComponent();
    foreach (var c in All<CheckBox>(this).Where(c => c.Tag is string)) {
      var k = (string)c.Tag; c.IsChecked = Get(k) != 0; c.Click += (_, _) => Set(k, c.IsChecked == true ? 1 : 0);
    }
    foreach (var s in All<Slider>(this).ToList()) {
      var k = (string)s.Tag; var label = ((DockPanel)s.Parent).Children.OfType<TextBlock>().Last();
      void Show() => label.Text = k == "push" ? (s.Value < 60 ? "Light" : s.Value < 160 ? "Medium" : "Firm") : $"{s.Value / 50:0.0}x";
      s.IsSnapToTickEnabled = true; s.TickFrequency = 5; s.Value = Get(k); Show(); s.ValueChanged += (_, _) => { Show(); Set(k, (int)s.Value); };
    }
    var ip = new StringBuilder(64); GetPrivateProfileString("bloodline", "mac", "", ip, 64, Ini); Mac.Text = ip.ToString();
    Mac.TextChanged += (_, _) => WritePrivateProfileString("bloodline", "mac", Mac.Text.Trim(), Ini);
    Audio.SelectedIndex = Get("audio"); Audio.SelectionChanged += (_, _) => Set("audio", Audio.SelectedIndex);
    (Get("macmods") != 0 ? MacMods : WinMods).IsChecked = true;
    MacMods.Checked += (_, _) => Set("macmods", 1); WinMods.Checked += (_, _) => Set("macmods", 0);
    using (var r = Registry.CurrentUser.OpenSubKey(Run)) Startup.IsChecked = r?.GetValue("Bloodline") != null;
    Startup.Click += (_, _) => { using var r = Registry.CurrentUser.CreateSubKey(Run); if (Startup.IsChecked == true) r.SetValue("Bloodline", $"\"{Exe}\""); else r.DeleteValue("Bloodline", false); };
    Demo.Click += (_, _) => PostMessage(FindWindow("Bloodline", null), 0x8004, 0, 0);
    void Tick() {
      var h = FindWindow("Bloodline", null); var b = new StringBuilder(128); if (h != IntPtr.Zero) GetWindowText(h, b, 128);
      var t = h == IntPtr.Zero ? "Bloodline is not running" : b.ToString(); Status.Text = t; if (!Audio.IsDropDownOpen && Audio.SelectedIndex != Get("audio")) Audio.SelectedIndex = Get("audio");
      Dot.Fill = t.StartsWith("Connected") ? Brushes.MediumSeaGreen : t == "Paused" ? Brushes.Gray : Brushes.Orange;
    }
    Tick(); var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(500) }; timer.Tick += (_, _) => Tick(); timer.Start();
  }
}
