using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;

internal static class AstralisUpdater {
    const long MaxExtractBytes = 2L * 1024L * 1024L * 1024L; // 2 GB zip-bomb guard
    const int MaxEntries = 5000;
    const long MinFreeSpaceFloorBytes = 64L * 1024L * 1024L; // 64 MB floor
    const string BackupMarkerName = ".astralis_backup_marker";

    static readonly HashSet<string> ForbiddenSegments = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
        "userdata", "profiles", "backups", "exports", "custom_media",
        "portable.flag", "profiles_index.json", "update_state.json", ".env"
    };

    static readonly HashSet<string> ReservedDevices = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
    };

    static readonly string[] RequiredPackageFiles = new[] {
        "Astralis.exe",
        "companion.exe",
        "updater.exe",
        "CompanionBridge.exe",
        "flutter_windows.dll",
        "sqlite3.dll",
        "data/app.so",
        "web_ui/index.html",
        "DocumentTools/DocumentTools.exe"
    };

    static readonly Regex ForbiddenSuffixRegex = new Regex(
        @"(\.sqlite3(-wal|-shm)?|\.sqlite(-wal|-shm)?|\.db(-wal|-shm)?|\.aipartner\.zip|\.key|\.pem|\.pfx|\.p12|\.b64)$",
        RegexOptions.IgnoreCase | RegexOptions.Compiled
    );

    static readonly Regex Hex64Regex = new Regex(@"^[0-9a-fA-F]{64}$", RegexOptions.Compiled);

    static string _logPath;
    static string _resultPath;

    static int Main(string[] args) {
        string fullApp = null;
        string launchExe = "companion.exe";
        bool noRelaunch = false;
        var pids = new List<int>();
        bool pidsAlreadyExited = false;
        try {
            string ownerId = null;
            string appDir = null;
            string pkgPath = null;
            string backupDir = null;
            string expectedSha256 = null;
            long expectedSize = -1;
            string expectedVersion = null;
            int expectedBuild = 0;
            int expectedSchema = 0;
            int healthTimeoutSec = 25;

            for (int i = 0; i < args.Length; i++) {
                string a = args[i];
                if (a == "--pid" && i + 1 < args.Length) {
                    int pid = int.Parse(args[++i]);
                    if (pid > 0 && !pids.Contains(pid)) pids.Add(pid);
                } else if (a == "--pids" && i + 1 < args.Length) {
                    string rawPids = args[++i];
                    foreach (string part in rawPids.Split(new[] { ',' }, StringSplitOptions.RemoveEmptyEntries)) {
                        int parsed;
                        if (int.TryParse(part.Trim(), out parsed) && parsed > 0 && !pids.Contains(parsed)) {
                            pids.Add(parsed);
                        }
                    }
                } else if (a == "--owner-id" && i + 1 < args.Length) ownerId = args[++i];
                else if (a == "--app-dir" && i + 1 < args.Length) appDir = args[++i];
                else if (a == "--pkg" && i + 1 < args.Length) pkgPath = args[++i];
                else if (a == "--backup-dir" && i + 1 < args.Length) backupDir = args[++i];
                else if (a == "--log" && i + 1 < args.Length) _logPath = args[++i];
                else if (a == "--result-file" && i + 1 < args.Length) _resultPath = args[++i];
                else if (a == "--launch-exe" && i + 1 < args.Length) launchExe = args[++i];
                else if (a == "--expected-sha256" && i + 1 < args.Length) expectedSha256 = args[++i].Trim().ToLowerInvariant();
                else if (a == "--expected-size" && i + 1 < args.Length) expectedSize = long.Parse(args[++i]);
                else if (a == "--expected-version" && i + 1 < args.Length) expectedVersion = args[++i].Trim();
                else if (a == "--expected-build" && i + 1 < args.Length) expectedBuild = int.Parse(args[++i]);
                else if (a == "--expected-schema" && i + 1 < args.Length) expectedSchema = int.Parse(args[++i]);
                else if (a == "--health-timeout-sec" && i + 1 < args.Length) healthTimeoutSec = int.Parse(args[++i]);
                else if (a == "--no-relaunch") noRelaunch = true;
            }

            if (string.IsNullOrEmpty(_resultPath) && !string.IsNullOrEmpty(_logPath)) {
                _resultPath = Path.Combine(Path.GetDirectoryName(_logPath), "last_update_result.json");
            }

            if (string.IsNullOrEmpty(appDir) || string.IsNullOrEmpty(pkgPath) || string.IsNullOrEmpty(backupDir)) {
                Log("ERROR: Missing required arguments (--app-dir, --pkg, --backup-dir).");
                return WriteResultAndReturn(2, false, "安装器参数缺失（app-dir/pkg/backup-dir）。", fullApp, launchExe, noRelaunch, false, pids, pidsAlreadyExited);
            }

            fullApp = Path.GetFullPath(appDir).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            string fullBackup = Path.GetFullPath(backupDir).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            string parentDir = Path.GetDirectoryName(fullApp);
            string fullStaging = Path.Combine(parentDir, "app_staging_" + Guid.NewGuid().ToString("N").Substring(0, 8));
            string fullFailed = Path.Combine(parentDir, "app_failed_" + DateTime.UtcNow.ToString("yyyyMMddHHmmss"));

            // P0 #3: Production contract REQUIRES both --expected-sha256 and --expected-size.
            if (string.IsNullOrEmpty(expectedSha256) || !Hex64Regex.IsMatch(expectedSha256) || expectedSize <= 0) {
                Log("ABORT: Missing or invalid mandatory --expected-sha256 / --expected-size.");
                return WriteResultAndReturn(12, false, "缺少强制的安装包校验参数（SHA-256 或大小），已拒绝安装。", fullApp, launchExe, noRelaunch, true, pids, pidsAlreadyExited);
            }

            // Hard safety invariant: NEVER touch or move any directory inside OR containing user data/reparse points.
            if (IsInsideUserData(fullApp) || IsInsideUserData(fullBackup) || IsInsideUserData(fullStaging) ||
                ContainsUserDataOrReparse(fullApp) || ContainsUserDataOrReparse(fullBackup) || ContainsUserDataOrReparse(fullStaging)) {
                Log("ABORT: Refusing to operate on or move a directory containing userdata/db/reparse data.");
                return WriteResultAndReturn(3, false, "检测到程序或备份目录包含用户数据或符号链接，已阻止更新。", fullApp, launchExe, noRelaunch, true, pids, pidsAlreadyExited);
            }

            if (!File.Exists(pkgPath)) {
                Log("ERROR: Package not found: " + pkgPath);
                return WriteResultAndReturn(4, false, "未找到已下载的更新安装包。", fullApp, launchExe, noRelaunch, true, pids, pidsAlreadyExited);
            }

            // P0 #3: Open package ONCE with FileShare.Read and hold handle through hash, pre-inspect, PID wait, and extraction (zero TOCTOU).
            using (var pkgStream = new FileStream(pkgPath, FileMode.Open, FileAccess.Read, FileShare.Read)) {
                if (pkgStream.Length != expectedSize) {
                    Log("ABORT: Package size mismatch (" + pkgStream.Length + " != " + expectedSize + ").");
                    return WriteResultAndReturn(12, false, "安装包大小与签名清单不一致，已中止安装。", fullApp, launchExe, noRelaunch, true, pids, pidsAlreadyExited);
                }
                string actualSha = ComputeStreamSha256(pkgStream);
                if (!string.Equals(actualSha, expectedSha256, StringComparison.OrdinalIgnoreCase)) {
                    Log("ABORT: Package SHA-256 mismatch (" + actualSha + " != " + expectedSha256 + ").");
                    return WriteResultAndReturn(12, false, "安装包 SHA-256 校验失败，可能被篡改或损坏。", fullApp, launchExe, noRelaunch, true, pids, pidsAlreadyExited);
                }

                // Pre-inspect archive structure & safety from the SAME open handle.
                long projectedBytes;
                try {
                    projectedBytes = InspectZipSafetyAndSize(pkgStream);
                } catch (Exception ex) {
                    Log("ABORT: Unsafe or corrupted package: " + ex.Message);
                    return WriteResultAndReturn(6, false, "安装包结构异常或包含不安全路径：" + ex.Message, fullApp, launchExe, noRelaunch, true, pids, pidsAlreadyExited);
                }

                long requiredFree = Math.Max(Math.Max(projectedBytes * 2L, expectedSize * 2L), MinFreeSpaceFloorBytes);
                string targetRoot = Path.GetPathRoot(fullApp);
                if (!string.IsNullOrEmpty(targetRoot)) {
                    try {
                        var drive = new DriveInfo(targetRoot);
                        if (drive.IsReady && drive.AvailableFreeSpace < requiredFree) {
                            Log("ABORT: Insufficient disk space on " + targetRoot + " (available=" + drive.AvailableFreeSpace + ", required=" + requiredFree + ").");
                            return WriteResultAndReturn(13, false, "目标磁盘剩余空间不足，已保留当前版本。", fullApp, launchExe, noRelaunch, true, pids, pidsAlreadyExited);
                        }
                    } catch (Exception ex) {
                        Log("Disk space check warning: " + ex.Message);
                    }
                }

                // Wait gracefully up to 15s for all target processes (never force-kill).
                if (!WaitForPidsToExit(pids, 15000)) {
                    Log("ABORT: One or more target processes did not exit within 15 seconds.");
                    // Old app is still running; do NOT relaunch a second copy.
                    return WriteResultAndReturn(5, false, "旧版本进程未能在 15 秒内退出，已取消本次更新。", fullApp, launchExe, true, false, pids, true);
                }
                pidsAlreadyExited = true;

                // Extract ZIP into same-drive staging directory from the SAME locked read handle.
                Directory.CreateDirectory(fullStaging);
                try {
                    ExtractZipSafely(pkgStream, fullStaging);
                } catch (Exception ex) {
                    Log("ABORT: Extraction failed: " + ex.Message);
                    SafeDeleteDir(fullStaging);
                    return WriteResultAndReturn(6, false, "解压安装包失败：" + ex.Message, fullApp, launchExe, noRelaunch, true, pids, pidsAlreadyExited);
                }
            }

            string stagedExe = Path.Combine(fullStaging, launchExe);
            if (!File.Exists(stagedExe)) {
                Log("ABORT: Missing executable in staging: " + launchExe);
                SafeDeleteDir(fullStaging);
                return WriteResultAndReturn(7, false, "安装包缺少主程序入口：" + launchExe, fullApp, launchExe, noRelaunch, true, pids, pidsAlreadyExited);
            }

            // Atomic swap: app/ -> app_prev/, app_staging/ -> app/
            if (Directory.Exists(fullBackup)) {
                if (!IsOwnedBackupDir(fullBackup, ownerId)) {
                    Log("ABORT: Existing backup directory is not owned by this installation: " + fullBackup);
                    SafeDeleteDir(fullStaging);
                    return WriteResultAndReturn(11, false, "检测到未知备份目录，已拒绝覆盖删除。", fullApp, launchExe, noRelaunch, true, pids, pidsAlreadyExited);
                }
                if (ContainsUserDataOrReparse(fullBackup)) {
                    Log("ABORT: Existing backup directory contains nested userdata/db/reparse point: " + fullBackup);
                    SafeDeleteDir(fullStaging);
                    return WriteResultAndReturn(3, false, "旧备份目录内存在用户数据或符号链接，已拒绝删除。", fullApp, launchExe, noRelaunch, true, pids, pidsAlreadyExited);
                }
                SafeDeleteDir(fullBackup);
            }
            bool hadPrev = Directory.Exists(fullApp);
            if (hadPrev) {
                Directory.Move(fullApp, fullBackup);
                WriteBackupMarker(fullBackup, ownerId);
            }
            try {
                Directory.Move(fullStaging, fullApp);
            } catch (Exception ex) {
                Log("ERROR: Failed moving staging into app dir: " + ex.Message);
                if (hadPrev && Directory.Exists(fullBackup) && !Directory.Exists(fullApp)) {
                    DeleteBackupMarker(fullBackup);
                    Directory.Move(fullBackup, fullApp);
                }
                SafeDeleteDir(fullStaging);
                return WriteResultAndReturn(8, false, "替换程序目录失败，已恢复旧版本：" + ex.Message, fullApp, launchExe, noRelaunch, true, pids, pidsAlreadyExited);
            }

            // Launch new version with --post-update-check=<healthFile> and validate structured health JSON (P1 #13)
            string healthFile = Path.Combine(Path.GetTempPath(), "astralis-health-" + Guid.NewGuid().ToString("N") + ".json");
            string healthReason;
            bool healthy = RunHealthCheck(
                Path.Combine(fullApp, launchExe),
                healthFile,
                healthTimeoutSec,
                expectedVersion,
                expectedBuild,
                expectedSchema,
                out healthReason
            );
            TryDeleteFile(healthFile);

            if (healthy) {
                Log("OK: Update succeeded and passed structured post-update health check.");
                WriteResultFile(true, 0, "更新成功并通过启动健康检查。", expectedVersion, expectedBuild, expectedSchema);
                if (!noRelaunch) {
                    TryStart(Path.Combine(fullApp, launchExe), "");
                }
                return 0;
            }

            // Automatic rollback on failed/incomplete health check
            Log("ROLLBACK: Health check failed (" + healthReason + "); restoring previous version.");
            try {
                if (Directory.Exists(fullApp)) {
                    Directory.Move(fullApp, fullFailed);
                }
                if (hadPrev && Directory.Exists(fullBackup)) {
                    DeleteBackupMarker(fullBackup);
                    Directory.Move(fullBackup, fullApp);
                }
            } catch (Exception ex) {
                Log("CRITICAL: Rollback move failed: " + ex.Message);
                WriteResultFile(false, 10, "新版本启动失败且自动回滚异常：" + ex.Message, expectedVersion, expectedBuild, expectedSchema);
                return 10;
            }

            Log("ROLLBACK_COMPLETE: Restored previous version safely.");
            return WriteResultAndReturn(
                9,
                false,
                "新版本启动自检未通过（" + healthReason + "），已自动回滚至旧版本。",
                fullApp,
                launchExe,
                noRelaunch,
                true,
                pids,
                pidsAlreadyExited
            );
        } catch (Exception ex) {
            Log("FATAL: " + ex);
            return WriteResultAndReturn(1, false, "更新器发生未预期异常：" + ex.Message, fullApp, launchExe, noRelaunch, true, pids, pidsAlreadyExited);
        }
    }

    static bool WaitForPidsToExit(List<int> pids, int timeoutMs) {
        if (pids == null || pids.Count == 0) return true;
        var waitSw = Stopwatch.StartNew();
        foreach (int targetPid in pids) {
            int remain = timeoutMs - (int)waitSw.ElapsedMilliseconds;
            if (remain < 0) remain = 0;
            try {
                var proc = Process.GetProcessById(targetPid);
                if (proc.HasExited) continue;
                if (remain <= 0 || !proc.WaitForExit(remain)) {
                    Log("Process " + targetPid + " still alive after " + timeoutMs + "ms wait.");
                    return false;
                }
            } catch (ArgumentException) {
                // Already exited.
            }
        }
        return true;
    }

    static int WriteResultAndReturn(
        int exitCode,
        bool ok,
        string message,
        string fullApp,
        string launchExe,
        bool noRelaunch,
        bool relaunchOnFailure,
        List<int> pids,
        bool pidsAlreadyExited
    ) {
        WriteResultFile(ok, exitCode, message, null, 0, 0);
        if (relaunchOnFailure && !noRelaunch && !string.IsNullOrEmpty(fullApp)) {
            if (!pidsAlreadyExited && pids != null && pids.Count > 0) {
                // P1 #13: On early failure, wait for old PIDs to actually exit BEFORE relaunching.
                if (!WaitForPidsToExit(pids, 15000)) {
                    string warnMsg = (message ?? "") + "（旧版本进程仍在运行，已跳过自动重启，请关闭后手动重新打开。）";
                    Log("WARN: Skipping early-failure relaunch because old process did not exit within 15s.");
                    WriteResultFile(ok, exitCode, warnMsg, null, 0, 0);
                    return exitCode;
                }
            }
            string exe = Path.Combine(fullApp, launchExe);
            if (File.Exists(exe)) {
                string args = !string.IsNullOrEmpty(_resultPath)
                    ? "--update-failed=\"" + _resultPath + "\""
                    : "";
                TryStart(exe, args);
            }
        }
        return exitCode;
    }

    static void WriteResultFile(bool ok, int exitCode, string message, string version, int build, int schema) {
        if (string.IsNullOrEmpty(_resultPath)) return;
        try {
            Directory.CreateDirectory(Path.GetDirectoryName(_resultPath));
            string safeMsg = EscapeJson(message ?? "");
            string verField = string.IsNullOrEmpty(version) ? "null" : ("\"" + EscapeJson(version) + "\"");
            string json = "{\"ok\":" + (ok ? "true" : "false")
                + ",\"exitCode\":" + exitCode
                + ",\"message\":\"" + safeMsg + "\""
                + ",\"version\":" + verField
                + ",\"build\":" + build
                + ",\"schemaVersion\":" + schema
                + ",\"timestampUtc\":\"" + DateTime.UtcNow.ToString("o") + "\"}";
            string tmp = _resultPath + ".tmp";
            File.WriteAllText(tmp, json, new UTF8Encoding(false));
            if (File.Exists(_resultPath)) File.Delete(_resultPath);
            File.Move(tmp, _resultPath);
        } catch { }
    }

    static string EscapeJson(string s) {
        return s.Replace("\\", "\\\\").Replace("\"", "\\\"").Replace("\r", " ").Replace("\n", " ");
    }

    static bool IsInsideUserData(string path) {
        if (string.IsNullOrEmpty(path)) return false;
        string[] parts = path.Split(new[] { Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar }, StringSplitOptions.RemoveEmptyEntries);
        foreach (string part in parts) {
            if (ForbiddenSegments.Contains(part)) return true;
        }
        return false;
    }

    // P1 #9: Recursive inspection covering nested databases, backups, exports, custom_media, .env, keys & reparse points.
    static bool ContainsUserDataOrReparse(string dir) {
        if (string.IsNullOrEmpty(dir) || !Directory.Exists(dir)) return false;
        try {
            var rootInfo = new DirectoryInfo(dir);
            if ((rootInfo.Attributes & FileAttributes.ReparsePoint) != 0) return true;
            var stack = new Stack<DirectoryInfo>();
            stack.Push(rootInfo);
            while (stack.Count > 0) {
                var cur = stack.Pop();
                foreach (var sub in cur.GetDirectories()) {
                    if ((sub.Attributes & FileAttributes.ReparsePoint) != 0) return true;
                    if (ForbiddenSegments.Contains(sub.Name)) return true;
                    stack.Push(sub);
                }
                foreach (var fi in cur.GetFiles()) {
                    if ((fi.Attributes & FileAttributes.ReparsePoint) != 0) return true;
                    if (ForbiddenSegments.Contains(fi.Name) ||
                        fi.Name.StartsWith(".env.", StringComparison.OrdinalIgnoreCase) ||
                        ForbiddenSuffixRegex.IsMatch(fi.Name)) {
                        return true;
                    }
                }
            }
        } catch {
            // Fail closed: if we cannot inspect safely, refuse destructive moves/deletes.
            return true;
        }
        return false;
    }

    static bool IsOwnedBackupDir(string dir, string ownerId) {
        try {
            string marker = Path.Combine(dir, BackupMarkerName);
            if (!File.Exists(marker)) return false;
            string text = File.ReadAllText(marker, Encoding.UTF8);
            if (!text.Contains("\"astralis_updater_backup\":true") && !text.Contains("\"astralis_updater_backup\": true")) {
                return false;
            }
            if (!string.IsNullOrEmpty(ownerId)) {
                return text.Contains("\"owner_id\":\"" + ownerId + "\"");
            }
            return true;
        } catch {
            return false;
        }
    }

    static void WriteBackupMarker(string dir, string ownerId) {
        try {
            string safeOwner = (ownerId ?? "").Replace("\\", "").Replace("\"", "");
            string json = "{\"astralis_updater_backup\":true,\"owner_id\":\"" + safeOwner + "\",\"created_utc\":\"" + DateTime.UtcNow.ToString("o") + "\"}";
            File.WriteAllText(Path.Combine(dir, BackupMarkerName), json, new UTF8Encoding(false));
        } catch (Exception ex) {
            Log("Marker write warning: " + ex.Message);
        }
    }

    static void DeleteBackupMarker(string dir) {
        TryDeleteFile(Path.Combine(dir, BackupMarkerName));
    }

    static string ComputeStreamSha256(Stream stream) {
        stream.Position = 0;
        using (var sha = SHA256.Create()) {
            byte[] hash = sha.ComputeHash(stream);
            var sb = new StringBuilder(64);
            foreach (byte b in hash) sb.Append(b.ToString("x2"));
            return sb.ToString();
        }
    }

    static string ValidateAndNormalizeEntryPath(string raw, bool isDir) {
        if (string.IsNullOrEmpty(raw)) throw new InvalidOperationException("Empty entry path.");
        if (raw.StartsWith("/") || raw.StartsWith("\\")) {
            throw new InvalidOperationException("Absolute path blocked: " + raw);
        }
        foreach (char ch in raw) {
            if (ch < 32 || ch == '<' || ch == '>' || ch == ':' || ch == '"' || ch == '|' || ch == '?' || ch == '*') {
                throw new InvalidOperationException("Illegal character in path: " + raw);
            }
        }
        string norm = raw.Replace('\\', '/');
        if (isDir) norm = norm.TrimEnd('/');
        if (string.IsNullOrEmpty(norm)) throw new InvalidOperationException("Invalid entry path: " + raw);

        string[] segs = norm.Split('/');
        foreach (string seg in segs) {
            if (string.IsNullOrEmpty(seg)) throw new InvalidOperationException("Empty path segment blocked: " + raw);
            if (seg == "." || seg == "..") throw new InvalidOperationException("Path traversal blocked: " + raw);
            if (seg.EndsWith(" ") || seg.EndsWith(".")) throw new InvalidOperationException("Trailing dot/space blocked: " + raw);
            string baseName = seg.Split('.')[0];
            if (ReservedDevices.Contains(baseName)) throw new InvalidOperationException("Windows reserved device name blocked: " + raw);
            if (ForbiddenSegments.Contains(seg) || seg.StartsWith(".env.", StringComparison.OrdinalIgnoreCase)) {
                throw new InvalidOperationException("Forbidden userdata/private entry: " + raw);
            }
        }
        if (ForbiddenSuffixRegex.IsMatch(norm)) {
            throw new InvalidOperationException("Forbidden database/key entry: " + raw);
        }
        return norm;
    }

    static bool IsSymlinkOrReparseEntry(ZipArchiveEntry entry) {
        int unixType = (entry.ExternalAttributes >> 16) & 0xF000;
        int winAttr = entry.ExternalAttributes & 0x0400;
        return unixType == 0xA000 || winAttr != 0;
    }

    // P1 #8: Order-independent file/directory collision tree registering ALL implicit ancestors.
    static void RegisterEntryAndAncestors(
        string norm,
        bool isDir,
        HashSet<string> seenFiles,
        HashSet<string> seenDirs,
        HashSet<string> explicitDirs
    ) {
        string[] parts = norm.Split('/');
        if (isDir) {
            if (seenFiles.Contains(norm)) throw new InvalidOperationException("File/dir collision: " + norm);
            for (int i = 0; i < parts.Length - 1; i++) {
                string anc = string.Join("/", parts, 0, i + 1);
                if (seenFiles.Contains(anc)) throw new InvalidOperationException("File collides with parent dir: " + norm);
                seenDirs.Add(anc);
            }
            if (!explicitDirs.Add(norm)) throw new InvalidOperationException("Duplicate/case-colliding dir: " + norm);
            seenDirs.Add(norm);
        } else {
            if (seenDirs.Contains(norm)) throw new InvalidOperationException("Dir/file collision: " + norm);
            if (!seenFiles.Add(norm)) throw new InvalidOperationException("Duplicate/case-colliding file: " + norm);
            for (int i = 0; i < parts.Length - 1; i++) {
                string anc = string.Join("/", parts, 0, i + 1);
                if (seenFiles.Contains(anc)) throw new InvalidOperationException("File collides with parent dir: " + norm);
                seenDirs.Add(anc);
            }
        }
    }

    static long InspectZipSafetyAndSize(Stream pkgStream) {
        pkgStream.Position = 0;
        long total = 0;
        int count = 0;
        var seenFiles = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var seenDirs = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var explicitDirs = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        using (var archive = new ZipArchive(pkgStream, ZipArchiveMode.Read, true)) {
            foreach (var entry in archive.Entries) {
                string raw = entry.FullName;
                if (string.IsNullOrEmpty(raw)) continue;
                count++;
                if (count > MaxEntries) throw new InvalidOperationException("Package exceeds max entry count.");
                if (IsSymlinkOrReparseEntry(entry)) throw new InvalidOperationException("Symlink/reparse blocked: " + raw);
                bool isDir = raw.EndsWith("/") || raw.EndsWith("\\");
                string norm = ValidateAndNormalizeEntryPath(raw, isDir);
                RegisterEntryAndAncestors(norm, isDir, seenFiles, seenDirs, explicitDirs);
                if (isDir) continue;
                total += Math.Max(0, entry.Length);
                if (total > MaxExtractBytes) throw new InvalidOperationException("Package exceeds 2 GB extract limit.");
            }
        }
        foreach (string req in RequiredPackageFiles) {
            if (!seenFiles.Contains(req)) {
                throw new InvalidOperationException("Missing required file in package: " + req);
            }
        }
        return total;
    }

    static void ExtractZipSafely(Stream pkgStream, string destDir) {
        pkgStream.Position = 0;
        string fullDest = Path.GetFullPath(destDir);
        if (!fullDest.EndsWith(Path.DirectorySeparatorChar.ToString())) {
            fullDest += Path.DirectorySeparatorChar;
        }
        long total = 0;
        int count = 0;
        var buf = new byte[65536];
        var seenFiles = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var seenDirs = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var explicitDirs = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        using (var archive = new ZipArchive(pkgStream, ZipArchiveMode.Read, true)) {
            foreach (var entry in archive.Entries) {
                string raw = entry.FullName;
                if (string.IsNullOrEmpty(raw)) continue;
                count++;
                if (count > MaxEntries) throw new InvalidOperationException("Package exceeds max entry count.");
                if (IsSymlinkOrReparseEntry(entry)) throw new InvalidOperationException("Symlink/reparse blocked: " + raw);
                bool isDir = raw.EndsWith("/") || raw.EndsWith("\\");
                string norm = ValidateAndNormalizeEntryPath(raw, isDir);
                string winRel = norm.Replace('/', Path.DirectorySeparatorChar);
                string outPath = Path.GetFullPath(Path.Combine(fullDest, winRel));
                if (!outPath.StartsWith(fullDest, StringComparison.OrdinalIgnoreCase)) {
                    throw new InvalidOperationException("Zip Slip blocked: " + raw);
                }
                RegisterEntryAndAncestors(norm, isDir, seenFiles, seenDirs, explicitDirs);
                if (isDir) {
                    Directory.CreateDirectory(outPath);
                    continue;
                }
                Directory.CreateDirectory(Path.GetDirectoryName(outPath));
                using (var es = entry.Open())
                using (var fs = new FileStream(outPath, FileMode.CreateNew, FileAccess.Write, FileShare.None)) {
                    int n;
                    while ((n = es.Read(buf, 0, buf.Length)) > 0) {
                        total += n;
                        if (total > MaxExtractBytes) {
                            throw new InvalidOperationException("Actual extracted stream exceeds 2 GB limit.");
                        }
                        fs.Write(buf, 0, n);
                    }
                }
            }
        }
    }

    static bool TryGetTopLevelBool(Dictionary<string, object> dict, string key, out bool value) {
        value = false;
        object raw;
        if (!dict.TryGetValue(key, out raw) || !(raw is bool)) return false;
        value = (bool)raw;
        return true;
    }

    static bool TryGetTopLevelString(Dictionary<string, object> dict, string key, out string value) {
        value = null;
        object raw;
        if (!dict.TryGetValue(key, out raw) || !(raw is string)) return false;
        value = (string)raw;
        return true;
    }

    static bool TryGetTopLevelInt(Dictionary<string, object> dict, string key, out int value) {
        value = -1;
        object raw;
        if (!dict.TryGetValue(key, out raw) || raw == null) return false;
        if (raw is int) { value = (int)raw; return true; }
        return false;
    }

    static bool RunHealthCheck(
        string exePath,
        string healthFile,
        int timeoutSec,
        string expectedVersion,
        int expectedBuild,
        int expectedSchema,
        out string reason
    ) {
        reason = "unknown";
        Process p = null;
        try {
            var psi = new ProcessStartInfo {
                FileName = exePath,
                Arguments = "--post-update-check=\"" + healthFile + "\"",
                WorkingDirectory = Path.GetDirectoryName(exePath),
                UseShellExecute = false,
                CreateNoWindow = true
            };
            p = Process.Start(psi);
            if (!p.WaitForExit(timeoutSec * 1000)) {
                reason = "启动自检超时";
                try { p.Kill(); } catch { }
                return false;
            }
            if (p.ExitCode != 0) {
                reason = "自检退出码异常 (" + p.ExitCode + ")";
                return false;
            }
            if (!File.Exists(healthFile)) {
                reason = "未生成健康检查报告";
                return false;
            }
            string text = File.ReadAllText(healthFile, Encoding.UTF8);
            // P1 #13: Strict top-level JSON parsing via JavaScriptSerializer (no Regex).
            var serializer = new JavaScriptSerializer { MaxJsonLength = 262144 };
            var dict = serializer.DeserializeObject(text) as Dictionary<string, object>;
            if (dict == null) {
                reason = "健康报告不是合法顶层 JSON 对象";
                return false;
            }
            bool okFlag;
            if (!TryGetTopLevelBool(dict, "ok", out okFlag) || !okFlag) {
                reason = "健康报告 ok!=true";
                return false;
            }
            if (exePath.EndsWith("Astralis.exe", StringComparison.OrdinalIgnoreCase)) {
                bool pageReady;
                if (!TryGetTopLevelBool(dict, "pageReady", out pageReady) || !pageReady) {
                    reason = "前端页面未就绪 (pageReady!=true)";
                    return false;
                }
            }
            bool allCompat;
            if (!TryGetTopLevelBool(dict, "allProfilesCompatible", out allCompat) || !allCompat) {
                reason = "存在不兼容的高版本账户数据库";
                return false;
            }
            string actualVer;
            if (!TryGetTopLevelString(dict, "version", out actualVer) || string.IsNullOrEmpty(actualVer)) {
                reason = "健康报告缺少合法 version 字段";
                return false;
            }
            int actualBuild;
            if (!TryGetTopLevelInt(dict, "build", out actualBuild) || actualBuild <= 0) {
                reason = "健康报告缺少合法 build 字段";
                return false;
            }
            int actualSchema;
            if (!TryGetTopLevelInt(dict, "schemaVersion", out actualSchema) || actualSchema <= 0) {
                reason = "健康报告缺少合法 schemaVersion 字段";
                return false;
            }
            if (!string.IsNullOrEmpty(expectedVersion) && !string.Equals(actualVer, expectedVersion, StringComparison.Ordinal)) {
                reason = "版本不匹配 (" + actualVer + " != " + expectedVersion + ")";
                return false;
            }
            if (expectedBuild > 0 && actualBuild != expectedBuild) {
                reason = "build 不匹配 (" + actualBuild + " != " + expectedBuild + ")";
                return false;
            }
            if (expectedSchema > 0 && actualSchema != expectedSchema) {
                reason = "schemaVersion 不匹配 (" + actualSchema + " != " + expectedSchema + ")";
                return false;
            }
            reason = "ok";
            return true;
        } catch (Exception ex) {
            reason = ex.Message;
            Log("Health check error: " + ex.Message);
            return false;
        }
    }

    static void TryStart(string exePath, string args) {
        try {
            Process.Start(new ProcessStartInfo {
                FileName = exePath,
                Arguments = args,
                WorkingDirectory = Path.GetDirectoryName(exePath),
                UseShellExecute = true
            });
        } catch (Exception ex) {
            Log("Start warning: " + ex.Message);
        }
    }

    static void SafeDeleteDir(string dir) {
        try {
            if (!Directory.Exists(dir)) return;
            if (ContainsUserDataOrReparse(dir)) {
                Log("REFUSED_DELETE: Directory contains userdata/db/reparse point: " + dir);
                return;
            }
            Directory.Delete(dir, true);
        } catch { }
    }

    static void TryDeleteFile(string path) {
        try {
            if (File.Exists(path)) File.Delete(path);
        } catch { }
    }

    static void Log(string msg) {
        string line = DateTime.UtcNow.ToString("o") + " " + msg;
        if (!string.IsNullOrEmpty(_logPath)) {
            try {
                Directory.CreateDirectory(Path.GetDirectoryName(_logPath));
                File.AppendAllText(_logPath, line + Environment.NewLine, Encoding.UTF8);
            } catch { }
        }
    }
}
