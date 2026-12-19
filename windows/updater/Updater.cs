using System;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Text;
using System.Threading;

internal static class AstralisUpdater {
    const long MaxExtractBytes = 2L * 1024L * 1024L * 1024L; // 2 GB zip-bomb guard

    static string _logPath;

    static int Main(string[] args) {
        try {
            int pid = 0;
            var pids = new System.Collections.Generic.List<int>();
            string ownerId = null;
            string appDir = null;
            string pkgPath = null;
            string backupDir = null;
            string launchExe = "companion.exe";
            int healthTimeoutSec = 25;
            bool noRelaunch = false;

            for (int i = 0; i < args.Length; i++) {
                string a = args[i];
                if (a == "--pid" && i + 1 < args.Length) {
                    pid = int.Parse(args[++i]);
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
                else if (a == "--launch-exe" && i + 1 < args.Length) launchExe = args[++i];
                else if (a == "--health-timeout-sec" && i + 1 < args.Length) healthTimeoutSec = int.Parse(args[++i]);
                else if (a == "--no-relaunch") noRelaunch = true;
            }

            if (string.IsNullOrEmpty(appDir) || string.IsNullOrEmpty(pkgPath) || string.IsNullOrEmpty(backupDir)) {
                Log("ERROR: Missing required arguments (--app-dir, --pkg, --backup-dir).");
                return 2;
            }

            string fullApp = Path.GetFullPath(appDir).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            string fullBackup = Path.GetFullPath(backupDir).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            string parentDir = Path.GetDirectoryName(fullApp);
            string fullStaging = Path.Combine(parentDir, "app_staging_" + Guid.NewGuid().ToString("N").Substring(0, 8));
            string fullFailed = Path.Combine(parentDir, "app_failed_" + DateTime.UtcNow.ToString("yyyyMMddHHmmss"));

            // Hard safety invariant: NEVER touch or move any directory inside OR containing user data.
            if (IsInsideUserData(fullApp) || IsInsideUserData(fullBackup) || IsInsideUserData(fullStaging) ||
                ContainsUserData(fullApp) || ContainsUserData(fullBackup) || ContainsUserData(fullStaging)) {
                Log("ABORT: Refusing to operate on or move a directory containing userdata/portable data.");
                return 3;
            }

            if (!File.Exists(pkgPath)) {
                Log("ERROR: Package not found: " + pkgPath);
                return 4;
            }

            // 1. Wait gracefully up to 15s for all target processes (engine + optional shell), never force-kill.
            if (pids.Count > 0) {
                var waitSw = Stopwatch.StartNew();
                foreach (int targetPid in pids) {
                    int remain = Math.Max(500, 15000 - (int)waitSw.ElapsedMilliseconds);
                    try {
                        var proc = Process.GetProcessById(targetPid);
                        if (!proc.WaitForExit(remain)) {
                            Log("ABORT: Process " + targetPid + " did not exit within 15 seconds.");
                            return 5;
                        }
                    } catch (ArgumentException) {
                        // Already exited.
                    }
                }
            }

            // 2. Extract ZIP into same-drive staging directory with strict Zip Slip guard.
            Directory.CreateDirectory(fullStaging);
            try {
                ExtractZipSafely(pkgPath, fullStaging);
            } catch (Exception ex) {
                Log("ABORT: Unsafe or corrupted package: " + ex.Message);
                TryDeleteDir(fullStaging);
                return 6;
            }

            string stagedExe = Path.Combine(fullStaging, launchExe);
            if (!File.Exists(stagedExe)) {
                Log("ABORT: Missing executable in staging: " + launchExe);
                TryDeleteDir(fullStaging);
                return 7;
            }

            // 3. Atomic swap: app/ -> app_prev/, app_staging/ -> app/
            // Never delete an existing backup directory unless proven to belong to this installation.
            if (Directory.Exists(fullBackup)) {
                if (!IsOwnedBackupDir(fullBackup, ownerId)) {
                    Log("ABORT: Existing backup directory is not owned by this Astralis installation: " + fullBackup);
                    TryDeleteDir(fullStaging);
                    return 11;
                }
                TryDeleteDir(fullBackup);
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
                TryDeleteDir(fullStaging);
                return 8;
            }

            // 4. Launch new version with --post-update-check=<healthFile>
            string healthFile = Path.Combine(Path.GetTempPath(), "astralis-health-" + Guid.NewGuid().ToString("N") + ".json");
            bool healthy = RunHealthCheck(Path.Combine(fullApp, launchExe), healthFile, healthTimeoutSec);
            TryDeleteFile(healthFile);

            if (healthy) {
                Log("OK: Update succeeded and passed post-update health check.");
                if (!noRelaunch) {
                    TryStart(Path.Combine(fullApp, launchExe), "");
                }
                return 0;
            }

            // 5. Automatic rollback on crash or timeout
            Log("ROLLBACK: Health check failed or timed out; restoring previous version.");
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
                return 10;
            }

            if (!noRelaunch && File.Exists(Path.Combine(fullApp, launchExe))) {
                TryStart(Path.Combine(fullApp, launchExe), "");
            }
            Log("ROLLBACK_COMPLETE: Restored previous version safely.");
            return 9;
        } catch (Exception ex) {
            Log("FATAL: " + ex);
            return 1;
        }
    }

    const string BackupMarkerName = ".astralis_backup_marker";

    static bool IsInsideUserData(string path) {
        string[] parts = path.Split(new[] { Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar }, StringSplitOptions.RemoveEmptyEntries);
        foreach (string part in parts) {
            if (string.Equals(part, "userdata", StringComparison.OrdinalIgnoreCase)) return true;
        }
        return false;
    }

    static bool ContainsUserData(string dir) {
        if (string.IsNullOrEmpty(dir) || !Directory.Exists(dir)) return false;
        try {
            if (Directory.Exists(Path.Combine(dir, "userdata"))) return true;
            if (File.Exists(Path.Combine(dir, "portable.flag"))) return true;
            string[] dbs = Directory.GetFiles(dir, "*.sqlite3", SearchOption.TopDirectoryOnly);
            if (dbs != null && dbs.Length > 0) return true;
            string[] profilesDir = Directory.GetDirectories(dir, "profiles", SearchOption.TopDirectoryOnly);
            if (profilesDir != null && profilesDir.Length > 0) return true;
        } catch {
            // If we cannot inspect safely, refuse destructive moves.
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
            File.WriteAllText(Path.Combine(dir, BackupMarkerName), json, Encoding.UTF8);
        } catch (Exception ex) {
            Log("Marker write warning: " + ex.Message);
        }
    }

    static void DeleteBackupMarker(string dir) {
        TryDeleteFile(Path.Combine(dir, BackupMarkerName));
    }

    static void ExtractZipSafely(string zipPath, string destDir) {
        string fullDest = Path.GetFullPath(destDir);
        if (!fullDest.EndsWith(Path.DirectorySeparatorChar.ToString())) {
            fullDest += Path.DirectorySeparatorChar;
        }
        long total = 0;
        using (var archive = ZipFile.OpenRead(zipPath)) {
            foreach (var entry in archive.Entries) {
                string raw = entry.FullName;
                if (string.IsNullOrEmpty(raw)) continue;
                if (raw.StartsWith("/") || raw.StartsWith("\\") || raw.Contains(":")) {
                    throw new InvalidOperationException("Absolute or drive-qualified path blocked: " + raw);
                }
                string normalized = raw.Replace('/', Path.DirectorySeparatorChar).Replace('\\', Path.DirectorySeparatorChar);
                if (normalized.Contains("..")) {
                    throw new InvalidOperationException("Path traversal blocked: " + raw);
                }
                string outPath = Path.GetFullPath(Path.Combine(fullDest, normalized));
                if (!outPath.StartsWith(fullDest, StringComparison.OrdinalIgnoreCase)) {
                    throw new InvalidOperationException("Zip Slip blocked: " + raw);
                }
                if (raw.EndsWith("/") || raw.EndsWith("\\")) {
                    Directory.CreateDirectory(outPath);
                    continue;
                }
                total += entry.Length;
                if (total > MaxExtractBytes) {
                    throw new InvalidOperationException("Package exceeds maximum allowed extract size.");
                }
                Directory.CreateDirectory(Path.GetDirectoryName(outPath));
                entry.ExtractToFile(outPath, true);
            }
        }
    }

    static bool RunHealthCheck(string exePath, string healthFile, int timeoutSec) {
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
            var sw = Stopwatch.StartNew();
            while (sw.Elapsed.TotalSeconds < timeoutSec) {
                if (File.Exists(healthFile)) {
                    string text = File.ReadAllText(healthFile, Encoding.UTF8);
                    if (text.Contains("\"ok\":true") || text.Contains("\"ok\": true")) {
                        return true;
                    }
                }
                if (p != null && p.HasExited && p.ExitCode != 0) {
                    return false;
                }
                Thread.Sleep(200);
            }
            return false;
        } catch (Exception ex) {
            Log("Health check error: " + ex.Message);
            return false;
        } finally {
            try {
                if (p != null && !p.HasExited) {
                    p.WaitForExit(1000);
                }
            } catch { }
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

    static void TryDeleteDir(string dir) {
        try {
            if (Directory.Exists(dir)) Directory.Delete(dir, true);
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
