using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

internal static class AstralisShell {
    [DllImport("user32.dll")]
    static extern bool SetProcessDpiAwarenessContext(IntPtr dpiContext);

    [STAThread]
    static void Main(string[] args) {
        try { SetProcessDpiAwarenessContext(new IntPtr(-4)); } catch { }
        string healthCheckPath = null;
        string updateFailedPath = null;
        if (args != null) {
            foreach (string a in args) {
                if (a != null && a.StartsWith("--post-update-check=")) {
                    healthCheckPath = a.Substring("--post-update-check=".Length).Trim().Trim('"');
                } else if (a != null && a.StartsWith("--update-failed=")) {
                    updateFailedPath = a.Substring("--update-failed=".Length).Trim().Trim('"');
                }
            }
        }
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        if (!string.IsNullOrEmpty(updateFailedPath) && string.IsNullOrEmpty(healthCheckPath)) {
            try {
                string msg = "上一次自动更新未完成，已恢复原版本。";
                if (File.Exists(updateFailedPath)) {
                    string raw = File.ReadAllText(updateFailedPath, System.Text.Encoding.UTF8);
                    var serializer = new System.Web.Script.Serialization.JavaScriptSerializer { MaxJsonLength = 65536 };
                    var dict = serializer.DeserializeObject(raw) as System.Collections.Generic.Dictionary<string, object>;
                    object mVal;
                    if (dict != null && dict.TryGetValue("message", out mVal) && mVal is string && !string.IsNullOrEmpty((string)mVal)) {
                        msg = (string)mVal;
                    }
                }
                MessageBox.Show(msg, "星澜 · Astralis 更新提示", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            } catch { }
        }
        Application.Run(new ShellForm(healthCheckPath));
    }

    sealed class JobGuard : IDisposable {
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        static extern IntPtr CreateJobObject(IntPtr lpJobAttributes, string lpName);
        [DllImport("kernel32.dll")]
        static extern bool SetInformationJobObject(IntPtr hJob, int infoType, IntPtr lpJobObjectInfo, uint cbJobObjectInfoLength);
        [DllImport("kernel32.dll")]
        static extern bool AssignProcessToJobObject(IntPtr hJob, IntPtr hProcess);
        [DllImport("kernel32.dll")]
        static extern bool CloseHandle(IntPtr hObject);

        [StructLayout(LayoutKind.Sequential)]
        struct IO_COUNTERS { public ulong ReadOps, WriteOps, OtherOps, ReadBytes, WriteBytes, OtherBytes; }
        [StructLayout(LayoutKind.Sequential)]
        struct JOBOBJECT_BASIC_LIMIT_INFORMATION {
            public long PerProcessUserTimeLimit, PerJobUserTimeLimit;
            public uint LimitFlags;
            public UIntPtr MinimumWorkingSetSize, MaximumWorkingSetSize;
            public uint ActiveProcessLimit;
            public UIntPtr Affinity;
            public uint PriorityClass, SchedulingClass;
        }
        [StructLayout(LayoutKind.Sequential)]
        struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION {
            public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
            public IO_COUNTERS IoInfo;
            public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed;
        }

        IntPtr _handle;
        public JobGuard() {
            _handle = CreateJobObject(IntPtr.Zero, null);
            if (_handle == IntPtr.Zero) return;
            var info = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION();
            // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE (0x2000) | JOB_OBJECT_LIMIT_SILENT_BREAKAWAY_OK (0x1000)
            // Keep child engine tied to shell lifetime while letting detached updater.exe survive shell exit.
            info.BasicLimitInformation.LimitFlags = 0x2000 | 0x1000;
            int size = Marshal.SizeOf(typeof(JOBOBJECT_EXTENDED_LIMIT_INFORMATION));
            IntPtr ptr = Marshal.AllocHGlobal(size);
            try {
                Marshal.StructureToPtr(info, ptr, false);
                SetInformationJobObject(_handle, 9, ptr, (uint)size);
            } finally {
                Marshal.FreeHGlobal(ptr);
            }
        }
        public void Assign(Process p) {
            if (_handle != IntPtr.Zero && p != null && !p.HasExited) {
                try { AssignProcessToJobObject(_handle, p.Handle); } catch { }
            }
        }
        public void Dispose() {
            if (_handle != IntPtr.Zero) { CloseHandle(_handle); _handle = IntPtr.Zero; }
        }
    }

    sealed class ShellForm : Form {
        [DllImport("dwmapi.dll")]
        static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

        readonly WebView2 _view = new WebView2 { Dock = DockStyle.Fill, DefaultBackgroundColor = Color.FromArgb(4, 11, 24) };
        readonly JobGuard _job = new JobGuard();
        readonly string _healthCheckPath;
        Process _engine;
        int _port;
        string _token;
        bool _closing;
        bool _engineExitedForUpdate;
        TaskCompletionSource<bool> _healthReadyTcs;

        public ShellForm(string healthCheckPath) {
            _healthCheckPath = healthCheckPath;
            Text = "星澜 · Astralis";
            Width = 1380;
            Height = 860;
            MinimumSize = new Size(920, 620);
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Color.FromArgb(4, 11, 24);
            if (!string.IsNullOrEmpty(_healthCheckPath)) {
                ShowInTaskbar = false;
                Opacity = 0;
            }
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }
            Controls.Add(_view);
            HandleCreated += (s, e) => EnableDarkTitleBar();
            Shown += async (s, e) => await BootAsync();
            FormClosing += (s, e) => ShutdownEngine();
        }

        void EnableDarkTitleBar() {
            try {
                int dark = 1;
                DwmSetWindowAttribute(Handle, 20, ref dark, sizeof(int));
            } catch { }
        }

        static int FindFreePort() {
            var listener = new TcpListener(IPAddress.Loopback, 0);
            listener.Start();
            int port = ((IPEndPoint)listener.LocalEndpoint).Port;
            listener.Stop();
            return port;
        }

        static string NewToken() {
            byte[] buf = new byte[24];
            using (var rng = RandomNumberGenerator.Create()) rng.GetBytes(buf);
            var chars = new char[buf.Length * 2];
            const string hex = "0123456789abcdef";
            for (int i = 0; i < buf.Length; i++) {
                chars[i * 2] = hex[buf[i] >> 4];
                chars[i * 2 + 1] = hex[buf[i] & 0xF];
            }
            return new string(chars);
        }

        async Task BootAsync() {
            try {
                string baseDir = AppDomain.CurrentDomain.BaseDirectory;
                string engineExe = Path.Combine(baseDir, "companion.exe");
                string webDir = Path.Combine(baseDir, "web_ui");
                if (!File.Exists(engineExe)) {
                    MessageBox.Show("未找到后端引擎 companion.exe。", "星澜 · Astralis", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    Close();
                    return;
                }
                if (!Directory.Exists(webDir)) {
                    MessageBox.Show("未找到前端资源目录 web_ui。", "星澜 · Astralis", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    Close();
                    return;
                }

                _port = FindFreePort();
                _token = NewToken();

                int shellPid = Process.GetCurrentProcess().Id;
                var psi = new ProcessStartInfo {
                    FileName = engineExe,
                    Arguments = "--web-engine --port=" + _port + " --token=" + _token + " --shell-pid=" + shellPid,
                    WorkingDirectory = baseDir,
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    WindowStyle = ProcessWindowStyle.Hidden
                };
                _engine = Process.Start(psi);
                _engine.EnableRaisingEvents = true;
                _engine.Exited += (s, e) => {
                    try {
                        if (_engine.ExitCode == 42) {
                            _engineExitedForUpdate = true;
                            if (!IsDisposed && IsHandleCreated) {
                                BeginInvoke(new Action(() => { _closing = true; Close(); }));
                            }
                        }
                    } catch { }
                };
                _job.Assign(_engine);

                // Poll engine health and capture version/build/schema metadata
                bool ready = false;
                string healthBody = "";
                for (int i = 0; i < 60 && !_closing; i++) {
                    if (_engine.HasExited) break;
                    try {
                        var req = (HttpWebRequest)WebRequest.Create("http://127.0.0.1:" + _port + "/api/health");
                        req.Timeout = 400;
                        using (var res = (HttpWebResponse)await req.GetResponseAsync()) {
                            if (res.StatusCode == HttpStatusCode.OK) {
                                using (var sr = new StreamReader(res.GetResponseStream(), System.Text.Encoding.UTF8)) {
                                    healthBody = await sr.ReadToEndAsync();
                                }
                                ready = true;
                                break;
                            }
                        }
                    } catch { }
                    if (!ready) await Task.Delay(250);
                }
                if (!ready && _engine.HasExited && _engine.ExitCode == 20) {
                    // The desktop handles PIN unlock and explicit legacy migration.
                    Process.Start(new ProcessStartInfo { FileName = engineExe, WorkingDirectory = baseDir, UseShellExecute = false });
                    Close();
                    return;
                }
                if (!ready) {
                    if (!string.IsNullOrEmpty(_healthCheckPath)) {
                        Environment.ExitCode = 21;
                    } else {
                        MessageBox.Show("本地数据引擎启动超时。请检查是否已有另一个「星澜 · Astralis」窗口在运行。", "星澜 · Astralis", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    }
                    Close();
                    return;
                }

                // Initialize hardware-accelerated WebView2 with autoplay enabled
                string portableRoot = File.Exists(Path.Combine(baseDir, "portable.flag")) ? baseDir : Path.GetDirectoryName(baseDir.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
                string userData = portableRoot != null && File.Exists(Path.Combine(portableRoot, "portable.flag"))
                    ? Path.Combine(portableRoot, "userdata", "global", "WebView2Astralis")
                    : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "AICompanion", "WebView2Astralis");
                var opts = new CoreWebView2EnvironmentOptions("--autoplay-policy=no-user-gesture-required --enable-features=HardwareMediaDecoding");
                var env = await CoreWebView2Environment.CreateAsync(null, userData, opts);
                await _view.EnsureCoreWebView2Async(env);
                var core = _view.CoreWebView2;
                core.Settings.AreDevToolsEnabled = false;
                // The page handles application menus. Suppress only the WebView's
                // own browser menu so right-click events remain available.
                core.Settings.AreDefaultContextMenusEnabled = true;
                core.ContextMenuRequested += (s, e) => { e.Handled = true; };
                core.Settings.IsStatusBarEnabled = false;
                core.Settings.AreBrowserAcceleratorKeysEnabled = false;
                core.SetVirtualHostNameToFolderMapping("astralis.app", webDir, CoreWebView2HostResourceAccessKind.Allow);
                core.WebMessageReceived += (s, e) => {
                    try {
                        string msg = e.TryGetWebMessageAsString();
                        if (string.IsNullOrEmpty(msg)) return;
                        if (msg.IndexOf("astralis_exit_for_update", StringComparison.Ordinal) >= 0) {
                            _engineExitedForUpdate = true;
                            _closing = true;
                            Close();
                            return;
                        }
                        if (_healthReadyTcs != null) {
                            if (msg.IndexOf("astralis_ready", StringComparison.Ordinal) >= 0 &&
                                msg.IndexOf("\"ok\":true", StringComparison.Ordinal) >= 0) {
                                _healthReadyTcs.TrySetResult(true);
                            } else if (msg.IndexOf("astralis_error", StringComparison.Ordinal) >= 0) {
                                _healthReadyTcs.TrySetResult(false);
                            }
                        }
                    } catch { }
                };
                if (!string.IsNullOrEmpty(_healthCheckPath)) {
                    _healthReadyTcs = new TaskCompletionSource<bool>();
                    core.NavigationCompleted += (s, e) => {
                        if (!e.IsSuccess && _healthReadyTcs != null) {
                            _healthReadyTcs.TrySetResult(false);
                        }
                    };
                    core.Navigate("https://astralis.app/index.html?api=" + Uri.EscapeDataString("http://127.0.0.1:" + _port) + "&token=" + _token + "&healthcheck=1");
                    var finished = await Task.WhenAny(_healthReadyTcs.Task, Task.Delay(15000));
                    bool pageOk = finished == _healthReadyTcs.Task && _healthReadyTcs.Task.Result;
                    if (!pageOk) {
                        Environment.ExitCode = 23;
                        Close();
                        return;
                    }
                    string tmp = _healthCheckPath + ".tmp";
                    Directory.CreateDirectory(Path.GetDirectoryName(_healthCheckPath));
                    var vm = System.Text.RegularExpressions.Regex.Match(healthBody, "\"version\"\\s*:\\s*\"([^\"]+)\"");
                    var bm = System.Text.RegularExpressions.Regex.Match(healthBody, "\"build\"\\s*:\\s*(\\d+)");
                    var sm = System.Text.RegularExpressions.Regex.Match(healthBody, "\"schemaVersion\"\\s*:\\s*(\\d+)");
                    bool allCompat = System.Text.RegularExpressions.Regex.IsMatch(healthBody, "\"allProfilesCompatible\"\\s*:\\s*true\\b");
                    string hVer = vm.Success ? vm.Groups[1].Value : "";
                    string hBuild = bm.Success ? bm.Groups[1].Value : "0";
                    string hSchema = sm.Success ? sm.Groups[1].Value : "0";
                    File.WriteAllText(
                        tmp,
                        "{\"ok\":true,\"shell\":\"Astralis.exe\",\"pid\":" + shellPid
                            + ",\"version\":\"" + hVer + "\""
                            + ",\"build\":" + hBuild
                            + ",\"schemaVersion\":" + hSchema
                            + ",\"allProfilesCompatible\":" + (allCompat ? "true" : "false")
                            + ",\"pageReady\":true}",
                        new System.Text.UTF8Encoding(false)
                    );
                    if (File.Exists(_healthCheckPath)) File.Delete(_healthCheckPath);
                    File.Move(tmp, _healthCheckPath);
                    Environment.ExitCode = allCompat ? 0 : 21;
                    Close();
                    return;
                }
                core.Navigate("https://astralis.app/index.html?api=" + Uri.EscapeDataString("http://127.0.0.1:" + _port) + "&token=" + _token);
            } catch (Exception ex) {
                if (!string.IsNullOrEmpty(_healthCheckPath)) {
                    Environment.ExitCode = 22;
                } else {
                    MessageBox.Show("启动失败：" + ex.Message, "星澜 · Astralis", MessageBoxButtons.OK, MessageBoxIcon.Error);
                }
                Close();
            }
        }

        void ShutdownEngine() {
            _closing = true;
            if (_engineExitedForUpdate) {
                try {
                    if (_engine != null && !_engine.HasExited) {
                        _engine.WaitForExit(1500);
                    }
                } catch { }
                _job.Dispose();
                return;
            }
            try {
                if (_port > 0 && _token != null) {
                    var req = (HttpWebRequest)WebRequest.Create("http://127.0.0.1:" + _port + "/api/shutdown");
                    req.Method = "POST";
                    req.Timeout = 400;
                    req.Headers["X-Astralis-Token"] = _token;
                    req.ContentLength = 0;
                    using (req.GetResponse()) { }
                }
            } catch { }
            try {
                if (_engine != null && !_engine.HasExited) {
                    if (!_engine.WaitForExit(500)) _engine.Kill();
                }
            } catch { }
            _job.Dispose();
        }
    }
}
