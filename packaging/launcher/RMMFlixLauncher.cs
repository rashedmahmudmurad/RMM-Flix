// RMM Flix launcher (part of orbit-player).
// - first-run / Settings dialog for the user's own gateway (TMDB uses built-in credentials; an advanced
//   Settings section lets authorised users replace them)
// - installed vs portable data location (portable.flag next to the exe)
// - environment for the player Lua script and Node helper workers
// - verified, on-demand mpv download from the upstream distributor (mpv is not bundled)
// - Windows job object so helper processes never outlive the player
// Compiled with the C# compiler included in .NET Framework 4.x (see packaging/build.ps1).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Net;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Win32;

namespace RMMFlix
{
    static class GatewayPolicy
    {
        public const string Url = "http://172.16.50.4/";
    }

    static class ExternalPlayers
    {
        static string AppPath(string name)
        {
            try
            {
                using (RegistryKey key = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\" + name))
                    if (key != null) { string value = key.GetValue(null) as string; if (!String.IsNullOrEmpty(value) && File.Exists(value)) return value; }
                using (RegistryKey key = Registry.CurrentUser.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\" + name))
                    if (key != null) { string value = key.GetValue(null) as string; if (!String.IsNullOrEmpty(value) && File.Exists(value)) return value; }
            }
            catch { }
            return null;
        }
        public static string Vlc()
        {
            string root = Environment.GetEnvironmentVariable("ProgramW6432") ?? Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            string candidate = Path.Combine(root, "VideoLAN", "VLC", "vlc.exe");
            return File.Exists(candidate) ? candidate : AppPath("vlc.exe");
        }
        public static string PotPlayer()
        {
            string[] candidates = {
                AppPath("PotPlayerMini64.exe"), AppPath("PotPlayerMini.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "DAUM", "PotPlayer", "PotPlayerMini64.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "DAUM", "PotPlayer", "PotPlayerMini.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86), "DAUM", "PotPlayer", "PotPlayerMini.exe")
            };
            foreach (string path in candidates) if (!String.IsNullOrEmpty(path) && File.Exists(path)) return path;
            return null;
        }
    }

    static class Paths
    {
        public static string Root, App, Data, Cache, Logs, ConfigFile;
        public static bool Portable;
        public static string Refused;
        public static bool DefaultData;   // the default installed data folder (not portable mode or --data-dir): the only place the migration runs   // test builds: the real data folder was requested (Main refuses to start)

        // True when dir is (inside) a real installed data folder: %LOCALAPPDATA%\RMMFlix, or a previous product's folder
        // (OrbitPlayer or SamOnlineMPV, kept as a .migrated rollback copy) or a staging copy
        // (RMMFlix.migrating). The -Test folders of test builds are not real data. dfx_paths.mjs uses the same rule.
        public static bool IsRealUserData(string dir)
        {
            string sep = Path.DirectorySeparatorChar.ToString();
            string la = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData).TrimEnd(Path.DirectorySeparatorChar) + sep;
            string full = Path.GetFullPath(dir).TrimEnd(Path.DirectorySeparatorChar) + sep;
            if (!full.StartsWith(la, StringComparison.OrdinalIgnoreCase)) return false;
            return System.Text.RegularExpressions.Regex.IsMatch(full.Substring(la.Length).Split(Path.DirectorySeparatorChar)[0],
                "^(RMMFlix|OrbitPlayer|SamOnlineMPV)(?!-Test)", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
        }

        public static void SetData(string dir)
        {
            Data = dir;
            Cache = Path.Combine(Data, "cache");
            Logs = Path.Combine(Data, "logs");
            ConfigFile = Path.Combine(Data, "config.json");
        }

        public static void Init(string dataOverride)
        {
            Root = Path.GetDirectoryName(Application.ExecutablePath);
            App = Path.Combine(Root, "app");
            Portable = File.Exists(Path.Combine(Root, "portable.flag"));
            if (!string.IsNullOrEmpty(dataOverride)) Data = Path.GetFullPath(dataOverride);
            else if (Portable) Data = Path.Combine(Root, "data");
            else Data = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), BuildInfo.DataFolder);
            DefaultData = string.IsNullOrEmpty(dataOverride) && !Portable;
            Data = Data.TrimEnd(Path.DirectorySeparatorChar);
            // A test build never uses the real installed data folder, whatever --data-dir or portable mode say.
            if (BuildInfo.TestBuild && IsRealUserData(Data)) Refused = Data;
            SetData(Data);
        }
    }

    static class Log
    {
        static readonly object Gate = new object();

        public static void Write(string file, string line)
        {
            try
            {
                lock (Gate)
                {
                    Directory.CreateDirectory(Paths.Logs);
                    File.AppendAllText(Path.Combine(Paths.Logs, file), DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + line + Environment.NewLine, Encoding.UTF8);
                }
            }
            catch { }
        }

        public static void Rotate(string file)
        {
            try
            {
                string p = Path.Combine(Paths.Logs, file);
                if (File.Exists(p) && new FileInfo(p).Length > 2 * 1024 * 1024)
                {
                    string old = p + ".old";
                    if (File.Exists(old)) File.Delete(old);
                    File.Move(p, old);
                }
            }
            catch { }
        }
    }

    static class UserConfig
    {
        public enum State { Missing, Ok, Recovered, Unreadable }

        static string BackupFile { get { return Paths.ConfigFile + ".bak"; } }
        public static string KeptCopy;   // where an unreadable config.json was preserved (this run)

        static Dictionary<string, object> TryRead(string file, out string error)
        {
            error = null;
            try
            {
                if (!File.Exists(file)) { error = "missing"; return null; }
                string s = File.ReadAllText(file, Encoding.UTF8);
                Dictionary<string, object> d = new JavaScriptSerializer().DeserializeObject(s) as Dictionary<string, object>;
                if (d == null) error = "not a JSON object";
                return d;
            }
            catch (Exception ex) { error = ex.Message; return null; }
        }

        public static Dictionary<string, object> Load()
        {
            State st;
            return Load(out st);
        }

        // A missing config.json is a fresh install. An unreadable one never is: it is kept as a copy and restored
        // from config.json.bak (kept by every save); without a usable backup the caller offers Settings, never the
        // first-run screen.
        public static Dictionary<string, object> Load(out State state)
        {
            string err;
            if (!File.Exists(Paths.ConfigFile)) { state = State.Missing; return new Dictionary<string, object>(); }
            Dictionary<string, object> d = TryRead(Paths.ConfigFile, out err);
            if (d != null)
            {
                if (Get(d, "gatewayUrl") != GatewayPolicy.Url || d.ContainsKey("gateways") || d.ContainsKey("serverHosts"))
                {
                    d["gatewayUrl"] = GatewayPolicy.Url;
                    d.Remove("gateways");
                    d.Remove("serverHosts");
                    try { Save(d); } catch (Exception ex) { Log.Write("launcher.log", "could not rewrite legacy gateway setting: " + ex.Message); }
                }
                // installs from before backups were kept get one now
                if (!File.Exists(BackupFile) && Get(d, "gatewayUrl").Length > 0) { try { File.Copy(Paths.ConfigFile, BackupFile); } catch { } }
                state = State.Ok;
                return d;
            }
            Log.Write("launcher.log", "config.json unreadable: " + err);
            if (KeptCopy == null)
            {
                try
                {
                    string copy = Paths.ConfigFile + ".unreadable-" + DateTime.Now.ToString("yyyyMMdd-HHmmss");
                    File.Copy(Paths.ConfigFile, copy, true);
                    KeptCopy = copy;
                    Log.Write("launcher.log", "kept a copy of the unreadable config.json as " + Path.GetFileName(copy));
                }
                catch (Exception ex) { Log.Write("launcher.log", "could not copy the unreadable config.json: " + ex.Message); }
            }
            string berr;
            Dictionary<string, object> b = TryRead(BackupFile, out berr);
            if (b != null && KeptCopy != null)
            {
                try
                {
                    File.Copy(BackupFile, Paths.ConfigFile, true);
                    Log.Write("launcher.log", "config.json restored from config.json.bak");
                    b["gatewayUrl"] = GatewayPolicy.Url;
                    b.Remove("gateways");
                    b.Remove("serverHosts");
                    try { Save(b); } catch (Exception ex) { Log.Write("launcher.log", "could not rewrite recovered gateway setting: " + ex.Message); }
                    state = State.Recovered;
                    return b;
                }
                catch (Exception ex) { Log.Write("launcher.log", "restoring config.json.bak failed: " + ex.Message); }
            }
            state = State.Unreadable;
            return new Dictionary<string, object>();
        }

        public static string Get(Dictionary<string, object> c, string key)
        {
            object v;
            if (c.TryGetValue(key, out v) && v != null) return Convert.ToString(v).Trim();
            return "";
        }

        // Crash-safe: the new settings go to a temporary file, are read back, then replace config.json with
        // File.Replace, which keeps the previous version as config.json.bak. Empty values are never written and
        // an empty gateway address is refused.
        public static void Save(Dictionary<string, object> c)
        {
            c["gatewayUrl"] = GatewayPolicy.Url;
            c.Remove("gateways");
            c.Remove("serverHosts");
            Dictionary<string, object> o = new Dictionary<string, object>();
            foreach (KeyValuePair<string, object> kv in c)
            {
                if (kv.Value == null) continue;
                string s = kv.Value as string;
                if (s != null && s.Trim().Length == 0) continue;
                o[kv.Key] = kv.Value;
            }
            Directory.CreateDirectory(Paths.Data);
            string tmp = Paths.ConfigFile + ".tmp", err;
            File.WriteAllText(tmp, new JavaScriptSerializer().Serialize(o), new UTF8Encoding(false));
            Dictionary<string, object> check = TryRead(tmp, out err);
            if (check == null || Get(check, "gatewayUrl") != Get(o, "gatewayUrl"))
            {
                try { File.Delete(tmp); } catch { }
                throw new IOException("The new settings could not be verified (" + (err ?? "content differs") + ").");
            }
            // the previous config becomes the backup, unless it is unreadable (that one is kept as .unreadable-*)
            string perr;
            if (File.Exists(Paths.ConfigFile)) File.Replace(tmp, Paths.ConfigFile, TryRead(Paths.ConfigFile, out perr) != null ? BackupFile : null, true);
            else File.Move(tmp, Paths.ConfigFile);
        }

        static readonly System.Text.RegularExpressions.Regex IndexFile = new System.Text.RegularExpressions.Regex(
            "^(index|default)\\.(html?|php|aspx?)$", System.Text.RegularExpressions.RegexOptions.IgnoreCase);

        // Returns "" for empty input, null for an invalid address, else http(s)://host/path/ . The address of a landing
        // page (https://media.example/index.html) becomes the folder (https://media.example/): a trailing index/default file,
        // the query and the fragment are dropped. Keep in sync with normalizeGatewayUrl() in dfx_paths.mjs and
        // normalize_gateway() in dhakaflix.lua.
        public static string NormalizeUrl(string s)
        {
            s = (s ?? "").Trim();
            if (s.Length == 0) return "";
            if (s.IndexOf("://", StringComparison.Ordinal) < 0) s = "http://" + s;
            Uri u;
            if (!Uri.TryCreate(s, UriKind.Absolute, out u)) return null;
            if (u.Scheme != Uri.UriSchemeHttp && u.Scheme != Uri.UriSchemeHttps) return null;
            string r = u.GetLeftPart(UriPartial.Path);
            int cut = r.LastIndexOf('/');
            if (cut >= 0 && IndexFile.IsMatch(r.Substring(cut + 1))) r = r.Substring(0, cut + 1);
            if (!r.EndsWith("/")) r += "/";
            return r;
        }

    }

    // TMDB credentials: the user's own (config.json, set in Settings > Advanced) win; otherwise the built-in
    // credentials compiled into this launcher (BuiltinTmdb, generated by packaging/build.ps1). Values are never
    // logged or displayed; only their source is.
    static class TmdbCreds
    {
        public static bool HasOverride(Dictionary<string, object> c)
        {
            return UserConfig.Get(c, "tmdbReadToken").Length > 0 || UserConfig.Get(c, "tmdbApiKey").Length > 0;
        }

        public static string Effective(Dictionary<string, object> c, out string token, out string key)
        {
            token = UserConfig.Get(c, "tmdbReadToken");
            key = UserConfig.Get(c, "tmdbApiKey");
            if (token.Length > 0 || key.Length > 0) return "user";
            if (BuiltinTmdb.Available) { token = BuiltinTmdb.ReadToken; key = BuiltinTmdb.ApiKey; return "built-in"; }
            return "none";
        }

        public static string Describe(Dictionary<string, object> c)
        {
            if (HasOverride(c)) return "TMDB: your own credentials";
            return BuiltinTmdb.Available ? "TMDB: built-in credentials" : "TMDB: not configured";
        }
    }

    static class Tester
    {
        static HttpWebRequest Req(string url, int timeoutMs)
        {
            HttpWebRequest r = (HttpWebRequest)WebRequest.Create(url);
            r.Timeout = timeoutMs;
            r.ReadWriteTimeout = timeoutMs;
            r.UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) RMMFlix-Setup";
            r.AllowAutoRedirect = true;
            return r;
        }

        public static string Gateway(string url)
        {
            if (string.IsNullOrEmpty(url)) return "Gateway: enter an http:// or https:// address.";
            try
            {
                HttpWebRequest r = Req(url, 8000);
                using (HttpWebResponse resp = (HttpWebResponse)r.GetResponse())
                using (StreamReader sr = new StreamReader(resp.GetResponseStream()))
                {
                    char[] buf = new char[262144];
                    int n = sr.ReadBlock(buf, 0, buf.Length);
                    string html = new string(buf, 0, n);
                    int links = 0, i = 0;
                    while ((i = html.IndexOf("href=", i, StringComparison.OrdinalIgnoreCase)) >= 0) { links++; i += 5; }
                    bool h5ai = html.IndexOf("_h5ai", StringComparison.OrdinalIgnoreCase) >= 0;
                    return "Gateway: reachable (HTTP " + (int)resp.StatusCode + ", " + links + " links" + (h5ai ? ", h5ai listing" : "") + ").";
                }
            }
            catch (WebException ex)
            {
                HttpWebResponse er = ex.Response as HttpWebResponse;
                if (er != null) return "Gateway: the server answered HTTP " + (int)er.StatusCode + ".";
                return "Gateway: not reachable (" + ex.Status + "). Check the address and that this PC is on the gateway's network.";
            }
            catch (Exception ex) { return "Gateway: " + ex.Message; }
        }

        public static string Tmdb(string token, string apiKey)
        {
            if (token.Length == 0 && apiKey.Length == 0)
                return "TMDB: not configured. The catalog still works; posters then come only from the gateway and ratings are hidden.";
            try
            {
                string url = "https://api.themoviedb.org/3/configuration";
                if (token.Length == 0) url += "?api_key=" + Uri.EscapeDataString(apiKey);
                HttpWebRequest r = Req(url, 10000);
                r.Accept = "application/json";
                if (token.Length > 0) r.Headers["Authorization"] = "Bearer " + token;
                using (r.GetResponse()) { }
                return "TMDB: credentials accepted.";
            }
            catch (WebException ex)
            {
                HttpWebResponse er = ex.Response as HttpWebResponse;
                if (er != null && (int)er.StatusCode == 401) return "TMDB: credentials rejected (HTTP 401).";
                if (er != null) return "TMDB: the server answered HTTP " + (int)er.StatusCode + ".";
                return "TMDB: not reachable (" + ex.Status + ").";
            }
            catch (Exception ex) { return "TMDB: " + ex.Message; }
        }
    }

    class SetupForm : Form
    {
        static readonly Color Bg = Color.FromArgb(18, 18, 22);
        static readonly Color FieldBg = Color.FromArgb(34, 34, 42);
        static readonly Color Fg = Color.FromArgb(236, 236, 242);
        static readonly Color Muted = Color.FromArgb(150, 150, 165);
        static readonly Color Accent = Color.FromArgb(229, 9, 20);
        static readonly Color ErrorFg = Color.FromArgb(255, 120, 120);

        readonly Dictionary<string, object> cfg;
        readonly TextBox token, apiKey;
        readonly Label status, tmdbState;
        readonly Button testBtn, saveBtn, aboutBtn, cancelBtn;
        readonly CheckBox advToggle, tmdbSwitch;
        readonly ComboBox audioBox, subBox;
        readonly CheckBox rememberBox;
        readonly List<Control> pb = new List<Control>();
        readonly int pbH;
        readonly List<Control> adv = new List<Control>();
        readonly int advTop, advBottom;
        readonly bool hadOverride;
        bool useBuiltin;
        public bool Saved;
        readonly bool firstRun;

        // firstRun: shows the fixed gateway and optional connection test. TMDB keys are managed in Settings.
        public SetupForm(Dictionary<string, object> cfg, bool alreadyRunning, bool firstRun)
        {
            this.cfg = cfg;
            this.firstRun = firstRun;
            Text = firstRun ? "RMM Flix - Welcome" : "RMM Flix - Settings";
            AutoScaleDimensions = new SizeF(96F, 96F);
            AutoScaleMode = AutoScaleMode.Dpi;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Bg;
            ForeColor = Fg;
            Font = new Font("Segoe UI", 9.75F);
            ClientSize = new Size(580, 476);
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

            int x = 24, w = 532, y = 20;
            Lbl("RMM Flix network", x, y, w, 32, new Font("Segoe UI Semibold", 15F), Fg); y += 40;
            Lbl("This edition works only with " + GatewayPolicy.Url + ". Connect to that network before launching. Your settings stay on this PC" + (Paths.Portable ? " in the portable data folder." : "."), x, y, w, 52, null, Muted); y += 62;

            // Playback: preferred audio and subtitle language (config.json audioLang / subLang, read by the player
            // for the next file without a restart) and whether manually picked tracks are remembered. Not shown on
            // the first-run screen, which asks for the gateway only.
            int pbTop = y;
            pb.Add(Lbl("Audio language", x, y, 256, 20, null, Fg));
            pb.Add(Lbl("Subtitles", x + 276, y, 256, 20, null, Fg)); y += 22;
            audioBox = Combo(x, y, 256, AudioChoices, UserConfig.Get(cfg, "audioLang")); pb.Add(audioBox);
            subBox = Combo(x + 276, y, 256, SubChoices, UserConfig.Get(cfg, "subLang")); pb.Add(subBox); y += 32;
            object rv;
            rememberBox = new CheckBox();
            rememberBox.Text = "Remember the audio and subtitle tracks I pick (per series or file)";
            rememberBox.ForeColor = Muted;
            rememberBox.AutoSize = true;
            rememberBox.Location = new Point(x, y);
            rememberBox.Checked = !(cfg.TryGetValue("rememberTracks", out rv) && rv is bool && !(bool)rv);
            Controls.Add(rememberBox);
            pb.Add(rememberBox);
            y += 34;
            pbH = y - pbTop;
            foreach (Control c in pb) c.Visible = !firstRun;

            tmdbSwitch = new CheckBox();
            tmdbSwitch.Text = "Enable optional TMDB details and backdrops (off by default)";
            tmdbSwitch.ForeColor = Fg;
            tmdbSwitch.AutoSize = true;
            tmdbSwitch.Location = new Point(x, y);
            object enabled;
            tmdbSwitch.Checked = cfg.TryGetValue("tmdbEnabled", out enabled) && enabled is bool && (bool)enabled;
            tmdbSwitch.Visible = !firstRun;
            Controls.Add(tmdbSwitch);
            y += 32;

            // Advanced (collapsed): replace the TMDB credentials. Fields hold only the user's own credentials,
            // masked; the built-in credentials are never shown.
            hadOverride = TmdbCreds.HasOverride(cfg);
            advToggle = new CheckBox();
            advToggle.Text = "Advanced: TMDB credentials";
            advToggle.ForeColor = Muted;
            advToggle.AutoSize = true;
            advToggle.Location = new Point(x, y);
            Controls.Add(advToggle);
            tmdbState = Lbl(TmdbCreds.Describe(cfg), x + 240, y + 2, w - 240, 20, null, Muted);
            tmdbState.TextAlign = ContentAlignment.TopRight;
            y += 30;
            advTop = y;
            adv.Add(Lbl("Only replace these if you were given authorised TMDB credentials. An empty field keeps the current value.", x, y, w, 36, null, Muted)); y += 40;
            adv.Add(Lbl("TMDB Read Access Token", x, y, w, 20, null, Fg)); y += 22;
            token = Box(x, y, w, true); token.Text = UserConfig.Get(cfg, "tmdbReadToken"); adv.Add(token); y += 34;
            adv.Add(Lbl("TMDB API Key (v3)", x, y, w, 20, null, Fg)); y += 22;
            apiKey = Box(x, y, w, true); apiKey.Text = UserConfig.Get(cfg, "tmdbApiKey"); adv.Add(apiKey); y += 32;

            CheckBox show = new CheckBox();
            show.Text = "Show keys";
            show.ForeColor = Muted;
            show.AutoSize = true;
            show.Location = new Point(x, y);
            show.CheckedChanged += delegate { token.UseSystemPasswordChar = apiKey.UseSystemPasswordChar = !show.Checked; };
            Controls.Add(show);
            adv.Add(show);
            if (hadOverride && BuiltinTmdb.Available)
            {
                LinkLabel reset = new LinkLabel();
                reset.Text = "Use the built-in credentials";
                reset.LinkColor = Color.FromArgb(120, 160, 255);
                reset.ActiveLinkColor = Fg;
                reset.AutoSize = true;
                reset.Location = new Point(x + 360, y + 2);
                reset.LinkClicked += delegate
                {
                    if (MessageBox.Show(this, "Remove your own TMDB credentials and use the built-in ones? This takes effect when you save.", Text,
                        MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
                    useBuiltin = true;
                    token.Text = apiKey.Text = "";
                    tmdbState.Text = "TMDB: built-in credentials after saving";
                };
                Controls.Add(reset);
                adv.Add(reset);
            }
            y += 34;
            advBottom = y;

            status = Lbl(alreadyRunning ? "The player is running. TMDB changes restart it; audio and subtitle choices apply from the next video." : "", x, y, w, 66, null, Muted);

            testBtn = Btn("Test connection", x, y, 150, false);
            testBtn.Click += delegate { RunTest(); };
            aboutBtn = Btn("About", x + 150 + 10, y, 80, false);
            aboutBtn.Click += delegate { using (AboutForm a = new AboutForm()) a.ShowDialog(this); };
            cancelBtn = Btn("Cancel", x + w - 110, y, 110, false);
            cancelBtn.Click += delegate { Close(); };
            saveBtn = Btn(alreadyRunning ? "Save" : "Save and launch", x + w - 110 - 12 - 160, y, 160, true);
            saveBtn.Click += delegate { DoSave(); };
            AcceptButton = saveBtn;
            CancelButton = cancelBtn;

            // a build without built-in credentials (test builds only) opens the section so TMDB can still be set
            bool open = !firstRun && !BuiltinTmdb.Available && !hadOverride;
            advToggle.Checked = open;
            advToggle.Visible = tmdbState.Visible = !firstRun;
            ArrangeTmdb(open);
            advToggle.CheckedChanged += delegate { ArrangeTmdb(advToggle.Checked); };
            Shown += delegate { Activate(); };   // opened from the player's Settings button: come to the front
        }

        // Shows or hides the advanced TMDB section and moves the status line and buttons below it.
        // Positions are in design units, scaled by the factor the DPI auto-scaling applied.
        void ArrangeTmdb(bool open)
        {
            float f = token.Width / 532f;
            foreach (Control c in adv) c.Visible = open;
            // first run has no Playback section and no Advanced row
            int yy = open ? advBottom : (firstRun ? advTop - 30 - pbH - 32 : advTop);
            status.Top = (int)Math.Round(yy * f);
            yy += 74;
            foreach (Button b in new[] { testBtn, aboutBtn, cancelBtn, saveBtn }) b.Top = (int)Math.Round(yy * f);
            ClientSize = new Size((int)Math.Round(580 * f), (int)Math.Round((yy + 34 + 20) * f));
        }

        Label Lbl(string text, int x, int y, int w, int h, Font f, Color c)
        {
            Label l = new Label();
            l.Text = text;
            l.Location = new Point(x, y);
            l.Size = new Size(w, h);
            l.ForeColor = c;
            l.BackColor = Color.Transparent;
            if (f != null) l.Font = f;
            Controls.Add(l);
            return l;
        }

        TextBox Box(int x, int y, int w, bool secret)
        {
            TextBox t = new TextBox();
            t.Location = new Point(x, y);
            t.Width = w;
            t.BackColor = FieldBg;
            t.ForeColor = Fg;
            t.BorderStyle = BorderStyle.FixedSingle;
            t.UseSystemPasswordChar = secret;
            Controls.Add(t);
            return t;
        }

        Button Btn(string text, int x, int y, int w, bool primary)
        {
            Button b = new Button();
            b.Text = text;
            b.Location = new Point(x, y);
            b.Size = new Size(w, 34);
            b.FlatStyle = FlatStyle.Flat;
            b.UseVisualStyleBackColor = false;
            b.BackColor = primary ? Accent : FieldBg;
            b.ForeColor = Color.White;
            b.FlatAppearance.BorderColor = primary ? Accent : Color.FromArgb(70, 70, 82);
            Controls.Add(b);
            return b;
        }

        class Choice
        {
            public readonly string Code, Label;
            public Choice(string code, string label) { Code = code; Label = label; }
            public override string ToString() { return Label; }
        }
        static readonly string[,] Langs = {
            { "eng", "English" }, { "ben", "Bangla" }, { "hin", "Hindi" }, { "urd", "Urdu" }, { "tam", "Tamil" },
            { "tel", "Telugu" }, { "mal", "Malayalam" }, { "kan", "Kannada" }, { "jpn", "Japanese" }, { "kor", "Korean" },
            { "chi", "Chinese" }, { "ara", "Arabic" }, { "spa", "Spanish" }, { "fre", "French" }, { "ger", "German" } };
        static List<Choice> LangChoices(bool withOff)
        {
            List<Choice> l = new List<Choice>();
            l.Add(new Choice("auto", "Automatic (file default)"));
            if (withOff) l.Add(new Choice("off", "Off"));
            for (int i = 0; i < Langs.GetLength(0); i++) l.Add(new Choice(Langs[i, 0], Langs[i, 1]));
            return l;
        }
        static List<Choice> AudioChoices { get { return LangChoices(false); } }
        static List<Choice> SubChoices { get { return LangChoices(true); } }

        // a saved value that is not in the list (for example "eng,ben" written by hand) is kept as "Custom"
        ComboBox Combo(int x, int y, int w, List<Choice> items, string current)
        {
            ComboBox cb = new ComboBox();
            cb.DropDownStyle = ComboBoxStyle.DropDownList;
            cb.FlatStyle = FlatStyle.Flat;
            cb.BackColor = FieldBg;
            cb.ForeColor = Fg;
            cb.Location = new Point(x, y);
            cb.Width = w;
            string cur = (current ?? "").Trim().ToLowerInvariant();
            int sel = 0;
            for (int i = 0; i < items.Count; i++) { cb.Items.Add(items[i]); if (items[i].Code == cur) sel = i; }
            if (cur.Length > 0 && cur != "auto" && sel == 0) { cb.Items.Add(new Choice(cur, "Custom: " + cur)); sel = cb.Items.Count - 1; }
            cb.SelectedIndex = sel;
            Controls.Add(cb);
            return cb;
        }

        void RunTest()
        {
            string url = GatewayPolicy.Url;
            // what saving would use: typed values, else the kept user credentials, else the built-in ones
            string tok = token.Text.Trim(), key = apiKey.Text.Trim(), src = "your credentials";
            if (tok.Length == 0 && key.Length == 0)
            {
                if (hadOverride && !useBuiltin) { tok = UserConfig.Get(cfg, "tmdbReadToken"); key = UserConfig.Get(cfg, "tmdbApiKey"); }
                else if (BuiltinTmdb.Available) { tok = BuiltinTmdb.ReadToken; key = BuiltinTmdb.ApiKey; src = "built-in credentials"; }
            }
            testBtn.Enabled = saveBtn.Enabled = false;
            status.ForeColor = Muted;
            status.Text = "Testing...";
            ThreadPool.QueueUserWorkItem(delegate
            {
                string msg = Tester.Gateway(url) + ((firstRun || !tmdbSwitch.Checked) ? "" : Environment.NewLine + Tester.Tmdb(tok, key).Replace("TMDB:", "TMDB (" + src + "):"));
                try { BeginInvoke((MethodInvoker)delegate { status.Text = msg; testBtn.Enabled = saveBtn.Enabled = true; }); } catch { }
            });
        }

        void DoSave()
        {
            cfg["gatewayUrl"] = GatewayPolicy.Url;
            cfg["tmdbEnabled"] = tmdbSwitch.Checked;
            // Working credentials are never overwritten with empty values: an empty field keeps the saved value,
            // unless the user explicitly chose "Use the built-in credentials".
            string nt = token.Text.Trim(), nk = apiKey.Text.Trim();
            if (nt.Length > 0) cfg["tmdbReadToken"] = nt; else if (useBuiltin) cfg.Remove("tmdbReadToken");
            if (nk.Length > 0) cfg["tmdbApiKey"] = nk; else if (useBuiltin) cfg.Remove("tmdbApiKey");
            if (!firstRun)
            {
                cfg["audioLang"] = ((Choice)audioBox.SelectedItem).Code;
                cfg["subLang"] = ((Choice)subBox.SelectedItem).Code;
                cfg["rememberTracks"] = rememberBox.Checked;
            }
            try { UserConfig.Save(cfg); }
            catch (Exception ex) { status.ForeColor = ErrorFg; status.Text = "Could not save settings: " + ex.Message; return; }
            Saved = true;
            Close();
        }
    }

    // ---- About window ------------------------------------------------------------------------------
    // Opened from Settings. Text and logos live in shared/about (about.json plus the official logo assets)
    // and are embedded into the launcher at build time, so the planned Android phone and TV apps can reuse
    // the same content. The application version comes from this build (BuildInfo.Version).
    static class AboutData
    {
        public static Dictionary<string, object> Load()
        {
            try
            {
                using (Stream s = typeof(AboutData).Assembly.GetManifestResourceStream("about.json"))
                {
                    if (s == null) return null;
                    using (StreamReader r = new StreamReader(s, Encoding.UTF8))
                        return new JavaScriptSerializer().DeserializeObject(r.ReadToEnd()) as Dictionary<string, object>;
                }
            }
            catch { return null; }
        }

        public static Bitmap Picture(string name)
        {
            if (string.IsNullOrEmpty(name)) return null;
            try
            {
                using (Stream s = typeof(AboutData).Assembly.GetManifestResourceStream(name))
                {
                    if (s == null) return null;
                    using (Image i = Image.FromStream(s)) return new Bitmap(i);
                }
            }
            catch { return null; }
        }

        public static Dictionary<string, object> Obj(Dictionary<string, object> d, string k)
        {
            object v;
            return d != null && d.TryGetValue(k, out v) ? v as Dictionary<string, object> : null;
        }

        public static string Str(Dictionary<string, object> d, string k)
        {
            object v;
            return d != null && d.TryGetValue(k, out v) && v is string ? (string)v : "";
        }

        public static object[] Arr(Dictionary<string, object> d, string k)
        {
            object v;
            return d != null && d.TryGetValue(k, out v) && v is object[] ? (object[])v : new object[0];
        }
    }

    static class Shapes
    {
        public static GraphicsPath Round(Rectangle r, int radius)
        {
            int d = Math.Max(2, Math.Min(radius * 2, Math.Min(r.Width, r.Height)));
            GraphicsPath p = new GraphicsPath();
            p.AddArc(r.X, r.Y, d, d, 180, 90);
            p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure();
            return p;
        }
    }

    // Rounded card; the area outside the corners is painted in the parent's colour.
    class RoundPanel : Panel
    {
        public Color Fill, Border;
        public int Radius = 14, BarWidth = 5;
        public bool AccentBar;

        public RoundPanel()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        }

        protected override void OnPaintBackground(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            using (SolidBrush ob = new SolidBrush(Parent != null ? Parent.BackColor : AboutForm.Bg)) g.FillRectangle(ob, ClientRectangle);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
            using (GraphicsPath p = Shapes.Round(r, Radius))
            {
                using (SolidBrush b = new SolidBrush(Fill)) g.FillPath(b, p);
                if (AccentBar)
                {
                    Region old = g.Clip;
                    g.SetClip(p, CombineMode.Intersect);
                    using (LinearGradientBrush lb = new LinearGradientBrush(new Rectangle(0, 0, Math.Max(1, BarWidth), Math.Max(1, Height)), AboutForm.AccentHi, Color.FromArgb(109, 40, 217), 90f))
                        g.FillRectangle(lb, 0, 0, BarWidth, Height);
                    g.Clip = old;
                }
                using (Pen pen = new Pen(Border)) g.DrawPath(pen, p);
            }
        }
    }

    // Rounded pill button in the purple accent style.
    class PillButton : Button
    {
        public bool Primary;
        bool hover, down;

        public PillButton()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
            FlatStyle = FlatStyle.Flat;
            FlatAppearance.BorderSize = 0;
            Cursor = Cursors.Hand;
            ForeColor = Color.White;
        }

        protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hover = down = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnMouseDown(MouseEventArgs e) { down = true; Invalidate(); base.OnMouseDown(e); }
        protected override void OnMouseUp(MouseEventArgs e) { down = false; Invalidate(); base.OnMouseUp(e); }
        protected override void OnGotFocus(EventArgs e) { Invalidate(); base.OnGotFocus(e); }
        protected override void OnLostFocus(EventArgs e) { Invalidate(); base.OnLostFocus(e); }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.Clear(Parent != null ? Parent.BackColor : AboutForm.Bg);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            Color fill = Primary
                ? (down ? Color.FromArgb(112, 66, 220) : hover ? AboutForm.AccentHi : AboutForm.Accent)
                : (down ? Color.FromArgb(46, 38, 66) : hover ? Color.FromArgb(60, 50, 88) : Color.FromArgb(40, 34, 58));
            bool ring = Focused && ShowFocusCues;
            using (GraphicsPath p = Shapes.Round(new Rectangle(1, 1, Width - 3, Height - 3), (Height - 3) / 2))
            {
                using (SolidBrush b = new SolidBrush(fill)) g.FillPath(b, p);
                using (Pen pen = new Pen(ring ? AboutForm.AccentText : (Primary ? fill : AboutForm.CardLine), ring ? 2f : 1f)) g.DrawPath(pen, p);
            }
            TextRenderer.DrawText(g, Text, Font, ClientRectangle, Enabled ? ForeColor : Color.Gray,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix);
        }
    }

    // Vertical-only scrolling host: the About content reflows to the width, so a horizontal scrollbar is never
    // wanted (WinForms AutoScroll can briefly add one while the window is being resized). Dark scrollbar theme.
    class VScrollPanel : Panel
    {
        [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
        [DllImport("user32.dll")] static extern int SetWindowLong(IntPtr h, int i, int v);
        [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)] static extern int SetWindowTheme(IntPtr h, string app, string id);
        const int GWL_STYLE = -16, WS_HSCROLL = 0x00100000, WM_NCCALCSIZE = 0x0083;

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            try { SetWindowTheme(Handle, "DarkMode_Explorer", null); } catch { }
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == WM_NCCALCSIZE)
            {
                int style = GetWindowLong(Handle, GWL_STYLE);
                if ((style & WS_HSCROLL) != 0) SetWindowLong(Handle, GWL_STYLE, style & ~WS_HSCROLL);
            }
            base.WndProc(ref m);
        }
    }

    class AboutForm : Form
    {
        internal static readonly Color Bg = Color.FromArgb(13, 11, 19);
        internal static readonly Color CardBg = Color.FromArgb(24, 21, 34);
        internal static readonly Color CardLine = Color.FromArgb(52, 44, 72);
        internal static readonly Color Fg = Color.FromArgb(241, 239, 247);
        internal static readonly Color Muted = Color.FromArgb(164, 158, 184);
        internal static readonly Color Accent = Color.FromArgb(139, 92, 246);
        internal static readonly Color AccentHi = Color.FromArgb(167, 139, 250);
        internal static readonly Color AccentText = Color.FromArgb(200, 182, 255);

        class Row { public Control C; public int Gap, Nudge; public bool Wrap, Full; }
        class Card { public RoundPanel P; public List<Row> Rows = new List<Row>(); }

        readonly Panel host, footer;
        readonly PillButton closeBtn;
        readonly List<Card> cards = new List<Card>();
        readonly float k;
        bool laying;

        int S(float v) { return (int)Math.Round(v * k); }

        [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int value, int size);

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            int on = 1; // dark title bar (Windows 10 2004+ / Windows 11); ignored elsewhere
            try { if (DwmSetWindowAttribute(Handle, 20, ref on, 4) != 0) DwmSetWindowAttribute(Handle, 19, ref on, 4); } catch { }
        }

        public AboutForm()
        {
            using (Graphics g = CreateGraphics()) k = Math.Max(1f, g.DpiX / 96f);
            Dictionary<string, object> d = AboutData.Load();
            string app = AboutData.Str(d, "appName");
            Text = app.Length > 0 ? "About " + app : "About";
            AutoScaleMode = AutoScaleMode.None;
            FormBorderStyle = FormBorderStyle.Sizable;
            MinimizeBox = false;
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.CenterParent;
            BackColor = Bg;
            ForeColor = Fg;
            Font = new Font("Segoe UI", 9.75F);
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }
            Rectangle wa = Screen.FromPoint(Cursor.Position).WorkingArea;
            ClientSize = new Size(Math.Min(S(640), wa.Width - 40), Math.Min(S(780), wa.Height - 60));
            MinimumSize = new Size(S(420), S(380));

            host = new VScrollPanel();
            host.Dock = DockStyle.Fill;
            host.AutoScroll = true;
            host.BackColor = Bg;
            footer = new Panel();
            footer.Dock = DockStyle.Bottom;
            footer.Height = S(64);
            footer.BackColor = Bg;
            footer.Paint += (s, e) => { using (Pen p = new Pen(CardLine)) e.Graphics.DrawLine(p, 0, 0, footer.Width, 0); };
            closeBtn = new PillButton();
            closeBtn.Text = "Close";
            closeBtn.Primary = true;
            closeBtn.Font = new Font("Segoe UI Semibold", 9.75F);
            closeBtn.Size = new Size(S(112), S(36));
            closeBtn.Click += delegate { Close(); };
            footer.Controls.Add(closeBtn);
            footer.Resize += delegate { closeBtn.Location = new Point(footer.ClientSize.Width - closeBtn.Width - S(20), (footer.ClientSize.Height - closeBtn.Height) / 2); };
            Controls.Add(host);
            Controls.Add(footer);
            host.BringToFront();
            CancelButton = closeBtn;

            Build(d);
            host.Resize += delegate { Relayout(); };
            Shown += delegate { Relayout(); closeBtn.Focus(); };
        }

        void Build(Dictionary<string, object> d)
        {
            Font title = new Font("Segoe UI Semibold", 20F);
            Font tag = new Font("Segoe UI", 11F, FontStyle.Italic);
            Font head = new Font("Segoe UI Semibold", 11.5F);
            Font body = new Font("Segoe UI", 9.75F);
            Font strong = new Font("Segoe UI Semibold", 10.5F);
            Font small = new Font("Segoe UI", 9F);
            if (d == null)
            {
                Txt(NewCard(true), "About information is unavailable in this build.", body, Muted, 0);
                return;
            }

            Card h = NewCard(true);
            Txt(h, AboutData.Str(d, "appName"), title, Fg, 0);
            Txt(h, AboutData.Str(d, "tagline"), tag, AccentText, S(2));
            Txt(h, "Version " + BuildInfo.Version, small, Muted, S(6));
            Txt(h, AboutData.Str(d, "credit"), strong, Fg, S(14));
            Txt(h, AboutData.Str(d, "builtWith"), body, Muted, S(4));

            Dictionary<string, object> repo = AboutData.Obj(d, "repository");
            string repoUrl = AboutData.Str(repo, "url");
            Card rc = NewCard(false);
            Txt(rc, AboutData.Str(repo, "heading"), head, AccentText, 0);
            Panel line = new Panel();
            line.BackColor = CardBg;
            line.Height = S(30);
            PictureBox gh = Pic(AboutData.Str(repo, "icon"), S(22), S(22));
            gh.Cursor = Cursors.Hand;
            gh.AccessibleName = "GitHub";
            gh.Click += delegate { Open(repoUrl); };
            LinkLabel ll = Link(AboutData.Str(repo, "label"), repoUrl, strong);
            ll.AccessibleName = "Project repository " + AboutData.Str(repo, "label");
            line.Controls.Add(gh);
            line.Controls.Add(ll);
            gh.Location = new Point(S(3), (line.Height - gh.Height) / 2); // lines up with the label text inset
            ll.Location = new Point(gh.Right + S(10), (line.Height - ll.PreferredHeight) / 2);
            Add(rc, line, S(10), true);
            Txt(rc, repoUrl, small, Muted, S(2));

            Dictionary<string, object> t = AboutData.Obj(d, "tmdb");
            string tmdbUrl = AboutData.Str(t, "url");
            Card tc = NewCard(false);
            Txt(tc, AboutData.Str(t, "section"), head, AccentText, 0);
            PictureBox logo = Pic(AboutData.Str(t, "logo"), S(128), 0);
            if (logo.Image != null)
            {
                logo.Height = (int)Math.Round(logo.Width * (double)logo.Image.Height / logo.Image.Width);
                logo.Cursor = Cursors.Hand;
                logo.AccessibleName = "TMDB logo";
                logo.Click += delegate { Open(tmdbUrl); };
                Add(tc, logo, S(14), false);
                tc.Rows[tc.Rows.Count - 1].Nudge = S(3);
            }
            Txt(tc, AboutData.Str(t, "heading"), strong, Fg, S(12));
            Txt(tc, AboutData.Str(t, "description"), body, Muted, S(2));
            Txt(tc, AboutData.Str(t, "disclaimer"), small, Muted, S(10));

            Dictionary<string, object> a = AboutData.Obj(d, "acknowledgements");
            Card ac = NewCard(false);
            Txt(ac, AboutData.Str(a, "heading"), head, AccentText, 0);
            bool firstItem = true;
            foreach (object o in AboutData.Arr(a, "items"))
            {
                Txt(ac, "\u2022  " + o, body, Fg, firstItem ? S(10) : S(4));
                firstItem = false;
            }

            Dictionary<string, object> l = AboutData.Obj(d, "licence");
            Card lc = NewCard(false);
            Txt(lc, AboutData.Str(l, "heading"), head, AccentText, 0);
            string projLic = AboutData.Str(l, "projectLicence");
            bool hasLicFile = Paths.Root != null && File.Exists(Path.Combine(Paths.Root, "LICENSE.txt"));
            string projLine = projLic.Length > 0 ? "Project licence: " + projLic
                : hasLicFile ? "Project licence: see LICENSE.txt" : AboutData.Str(l, "projectLicencePending");
            Txt(lc, projLine, body, Fg, S(10));
            Txt(lc, "Bundled third-party components", strong, Fg, S(12));
            foreach (object o in AboutData.Arr(l, "components"))
            {
                Dictionary<string, object> c = o as Dictionary<string, object>;
                if (c == null) continue;
                Txt(lc, "\u2022  " + AboutData.Str(c, "name") + " (" + AboutData.Str(c, "role") + ")  \u2014  " + AboutData.Str(c, "licence"), small, Muted, S(4));
            }
            string notices = AboutData.Str(l, "noticesFile"), lics = AboutData.Str(l, "licencesFolder");
            FlowLayoutPanel btns = new FlowLayoutPanel();
            btns.WrapContents = true;
            btns.FlowDirection = FlowDirection.LeftToRight;
            btns.BackColor = CardBg;
            btns.Margin = Padding.Empty;
            btns.Padding = Padding.Empty;
            btns.Controls.Add(Pill("Third-party notices", delegate { OpenLocal(notices, false); }));
            btns.Controls.Add(Pill("Licence texts", delegate { OpenLocal(lics, true); }));
            if (hasLicFile) btns.Controls.Add(Pill("Project licence", delegate { OpenLocal("LICENSE.txt", false); }));
            Add(lc, btns, S(14), true);
        }

        Card NewCard(bool accent)
        {
            Card c = new Card();
            c.P = new RoundPanel();
            c.P.Fill = CardBg;
            c.P.Border = CardLine;
            c.P.BackColor = CardBg;
            c.P.Radius = S(14);
            c.P.AccentBar = accent;
            c.P.BarWidth = S(5);
            host.Controls.Add(c.P);
            cards.Add(c);
            return c;
        }

        Label Txt(Card c, string text, Font f, Color col, int gap)
        {
            Label lb = new Label();
            // "&" is escaped as "&&": it still displays as "&", and the Windows accessibility layer (which strips
            // single "&" mnemonic markers from label text) reports "Designed & Developed" / "Movie & TV Data" intact
            lb.UseMnemonic = true;
            lb.Text = (text ?? "").Replace("&", "&&");
            lb.Font = f;
            lb.ForeColor = col;
            lb.BackColor = CardBg;
            lb.AutoSize = false;
            c.P.Controls.Add(lb);
            Row r = new Row();
            r.C = lb;
            r.Gap = gap;
            r.Wrap = true;
            r.Full = true;
            c.Rows.Add(r);
            return lb;
        }

        void Add(Card c, Control ctl, int gap, bool full)
        {
            c.P.Controls.Add(ctl);
            Row r = new Row();
            r.C = ctl;
            r.Gap = gap;
            r.Full = full;
            c.Rows.Add(r);
        }

        PictureBox Pic(string res, int w, int h)
        {
            PictureBox p = new PictureBox();
            p.BackColor = CardBg;
            p.SizeMode = PictureBoxSizeMode.Zoom;
            p.Image = AboutData.Picture(res);
            p.Size = new Size(w, h > 0 ? h : w);
            return p;
        }

        LinkLabel Link(string text, string url, Font f)
        {
            LinkLabel lk = new LinkLabel();
            lk.Text = text;
            lk.Font = f;
            lk.AutoSize = true;
            lk.BackColor = CardBg;
            lk.LinkColor = AccentText;
            lk.VisitedLinkColor = AccentText;
            lk.ActiveLinkColor = Fg;
            lk.LinkBehavior = LinkBehavior.HoverUnderline;
            lk.TabStop = true;
            lk.LinkClicked += delegate { Open(url); };
            return lk;
        }

        PillButton Pill(string text, EventHandler click)
        {
            PillButton b = new PillButton();
            b.Text = text;
            b.Font = new Font("Segoe UI Semibold", 9F);
            b.Size = new Size(TextRenderer.MeasureText(text, b.Font).Width + S(32), S(34));
            b.Margin = new Padding(0, 0, S(10), S(8));
            b.Click += click;
            return b;
        }

        void Open(string target)
        {
            if (string.IsNullOrEmpty(target)) return;
            Log.Write("launcher.log", "about: open " + target);
            try { Process.Start(target); }
            catch (Exception ex)
            {
                MessageBox.Show(this, "Could not open:" + Environment.NewLine + target + Environment.NewLine + ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        void OpenLocal(string rel, bool folder)
        {
            string p = Path.Combine(Paths.Root ?? "", rel ?? "");
            if (folder ? Directory.Exists(p) : File.Exists(p)) Open(p);
            else MessageBox.Show(this, "Not found:" + Environment.NewLine + p, Text, MessageBoxButtons.OK, MessageBoxIcon.Information);
        }

        // Stacks the cards and their rows; wrapped text is measured at the current width, so the window
        // reflows at any size and scrolls when the content is taller than the window.
        int Place(int width, bool apply)
        {
            int pad = S(18), cp = S(20), between = S(14);
            int cw = Math.Max(S(160), width - 2 * pad);
            int y = pad;
            foreach (Card c in cards)
            {
                int bar = c.P.AccentBar ? c.P.BarWidth + S(4) : 0;
                int x0 = cp + bar, iw = Math.Max(S(80), cw - 2 * cp - bar);
                int ry = cp;
                for (int i = 0; i < c.Rows.Count; i++)
                {
                    Row r = c.Rows[i];
                    if (i > 0) ry += r.Gap;
                    int h;
                    if (r.Wrap)
                    {
                        Label lb = (Label)r.C;
                        h = lb.Text.Length == 0 ? 0 : TextRenderer.MeasureText(lb.Text, lb.Font, new Size(iw, int.MaxValue),
                            TextFormatFlags.WordBreak | TextFormatFlags.TextBoxControl).Height + S(2);
                    }
                    else if (r.C is FlowLayoutPanel) h = r.C.GetPreferredSize(new Size(iw, 0)).Height;
                    else h = r.C.Height;
                    if (apply) r.C.SetBounds(x0 + r.Nudge, ry, r.Full ? iw : r.C.Width, h);
                    ry += h;
                }
                int ch = ry + cp;
                if (apply) c.P.SetBounds(pad, y + host.AutoScrollPosition.Y, cw, ch);
                y += ch + between;
            }
            return y - between + pad;
        }

        void Relayout()
        {
            if (laying || cards.Count == 0) return;
            laying = true;
            try
            {
                int w = host.Width;
                if (Place(w, false) > host.Height) w -= SystemInformation.VerticalScrollBarWidth;
                host.SuspendLayout();
                int total = Place(w, true);
                host.AutoScrollMinSize = new Size(0, total);
                host.ResumeLayout(true);
                host.Invalidate(true);
            }
            finally { laying = false; }
        }
    }

    // Only the player's own normal-window bounds are persisted. Never store a fullscreen rectangle.
    sealed class PlayerWindow
    {
        [StructLayout(LayoutKind.Sequential)] struct Rect { public int Left, Top, Right, Bottom; }
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out Rect r);
        [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
        [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
        [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int height, uint flags);
        readonly string file = Path.Combine(Paths.Data, "player-window.json");
        bool restored;
        Rect last;
        public void Poll(Process player)
        {
            try
            {
                player.Refresh();
                IntPtr h = player.MainWindowHandle;
                if (h == IntPtr.Zero || IsIconic(h) || IsZoomed(h)) return;
                Rect r;
                if (!GetWindowRect(h, out r)) return;
                Rectangle screen = Screen.FromHandle(h).Bounds;
                // mpv fullscreen is a borderless normal window, not WS_MAXIMIZE.
                if (Math.Abs(r.Left-screen.Left)<3 && Math.Abs(r.Top-screen.Top)<3 &&
                    Math.Abs(r.Right-screen.Right)<3 && Math.Abs(r.Bottom-screen.Bottom)<3) return;
                if (!restored)
                {
                    restored = true;
                    if (File.Exists(file))
                    {
                        int[] a = new JavaScriptSerializer().Deserialize<int[]>(File.ReadAllText(file));
                        if (a != null && a.Length == 4 && a[2] >= 640 && a[2] <= 16384 && a[3] >= 360 && a[3] <= 16384)
                        {
                            Rectangle saved = new Rectangle(a[0], a[1], a[2], a[3]);
                            foreach (Screen s in Screen.AllScreens)
                            {
                                Rectangle visible = Rectangle.Intersect(saved, s.WorkingArea);
                                if (visible.Width >= 160 && visible.Height >= 80)
                                {
                                    SetWindowPos(h, IntPtr.Zero, a[0], a[1], a[2], a[3], 0x0014); // no activate / no z-order
                                    return;
                                }
                            }
                        }
                    }
                }
                if (r.Right-r.Left < 640 || r.Bottom-r.Top < 360) return;
                if (r.Left==last.Left && r.Top==last.Top && r.Right==last.Right && r.Bottom==last.Bottom) return;
                last = r;
                File.WriteAllText(file, new JavaScriptSerializer().Serialize(new[] {r.Left,r.Top,r.Right-r.Left,r.Bottom-r.Top}), new UTF8Encoding(false));
            }
            catch (Exception ex) { Log.Write("launcher.log", "window bounds: " + ex.Message); }
        }
    }

    static class Job
    {
        [StructLayout(LayoutKind.Sequential)]
        struct BasicLimits
        {
            public long PerProcessUserTimeLimit, PerJobUserTimeLimit;
            public uint LimitFlags;
            public UIntPtr MinimumWorkingSetSize, MaximumWorkingSetSize;
            public uint ActiveProcessLimit;
            public UIntPtr Affinity;
            public uint PriorityClass, SchedulingClass;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct IoCounters { public ulong R1, R2, R3, R4, R5, R6; }

        [StructLayout(LayoutKind.Sequential)]
        struct ExtendedLimits
        {
            public BasicLimits Basic;
            public IoCounters Io;
            public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateJobObject(IntPtr attrs, string name);
        [DllImport("kernel32.dll")] static extern bool SetInformationJobObject(IntPtr job, int infoClass, IntPtr info, uint length);
        [DllImport("kernel32.dll")] static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
        [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();

        static IntPtr handle = IntPtr.Zero; // kept open for the launcher's lifetime

        // Every process started after this (mpv, node, curl ...) is killed when the launcher exits.
        public static bool Setup()
        {
            handle = CreateJobObject(IntPtr.Zero, null);
            if (handle == IntPtr.Zero) return false;
            ExtendedLimits info = new ExtendedLimits();
            info.Basic.LimitFlags = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
            int len = Marshal.SizeOf(typeof(ExtendedLimits));
            IntPtr p = Marshal.AllocHGlobal(len);
            try
            {
                Marshal.StructureToPtr(info, p, false);
                if (!SetInformationJobObject(handle, 9, p, (uint)len)) return false; // JobObjectExtendedLimitInformation
            }
            finally { Marshal.FreeHGlobal(p); }
            return AssignProcessToJobObject(handle, GetCurrentProcess());
        }
    }

    static class MpvRuntime
    {
        const string ArchiveUrl = "https://github.com/shinchiro/mpv-winbuild-cmake/releases/download/20261210/mpv-x86_64-20261210-git-afd386480c.7z";
        const string ArchiveSha256 = "F91B579ECBBF620C7DCD4DE100E5A79589FB5EA224E9D2E95C78C792D5EEA63A";
        const string ExtractorUrl = "https://www.7-zip.org/a/7zr.exe";
        const string ExtractorSha256 = "256FECA8E274E5DA655E2A284FABAFD9F554365EB164862089DACD4E8276D282";
        const string VersionDir = "mpv-20261210-afd386480c";

        static bool Complete(string dir)
        {
            return File.Exists(Path.Combine(dir, "mpv.exe")) && File.Exists(Path.Combine(dir, "mpv.com")) &&
                File.Exists(Path.Combine(dir, "mpv", "fonts.conf"));
        }

        static void Download(string target)
        {
            string baseDir = Path.GetDirectoryName(target);
            string staging = target + ".staging";
            string archive = Path.Combine(baseDir, VersionDir + ".7z.part");
            string extractor = Path.Combine(baseDir, "7zr.exe");
            Directory.CreateDirectory(baseDir);
            if (Directory.Exists(target)) Directory.Delete(target, true);
            if (Directory.Exists(staging)) Directory.Delete(staging, true);
            if (File.Exists(archive)) File.Delete(archive);
            try
            {
                using (WebClient client = new WebClient()) client.DownloadFile(ArchiveUrl, archive);
                using (SHA256 sha = SHA256.Create())
                using (FileStream input = File.OpenRead(archive))
                {
                    string actual = BitConverter.ToString(sha.ComputeHash(input)).Replace("-", "");
                    if (!string.Equals(actual, ArchiveSha256, StringComparison.OrdinalIgnoreCase))
                        throw new InvalidDataException("The mpv download failed SHA-256 verification.");
                }
                using (WebClient client = new WebClient()) client.DownloadFile(ExtractorUrl, extractor);
                using (SHA256 sha = SHA256.Create())
                using (FileStream input = File.OpenRead(extractor))
                {
                    string actual = BitConverter.ToString(sha.ComputeHash(input)).Replace("-", "");
                    if (!string.Equals(actual, ExtractorSha256, StringComparison.OrdinalIgnoreCase))
                        throw new InvalidDataException("The 7-Zip extractor failed SHA-256 verification.");
                }
                Directory.CreateDirectory(staging);
                ProcessStartInfo psi = new ProcessStartInfo(extractor, "x -y -o\"" + staging + "\" \"" + archive + "\"");
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                using (Process p = Process.Start(psi))
                {
                    p.WaitForExit();
                    if (p.ExitCode != 0) throw new InvalidDataException("7-Zip could not extract the verified mpv archive.");
                }
                if (!Complete(staging)) throw new InvalidDataException("The verified mpv archive is missing required files.");
                Directory.Move(staging, target);
            }
            finally
            {
                if (File.Exists(archive)) File.Delete(archive);
                if (Directory.Exists(staging)) Directory.Delete(staging, true);
            }
        }

        public static string Ensure()
        {
            string target = Path.Combine(Paths.Data, "mpv-runtime", VersionDir);
            if (Complete(target)) return target;
            string message = "RMM Flix needs mpv to play videos. mpv is not included in this installer.\r\n\r\n" +
                "Download the pinned Windows build directly from its upstream distributor now (about 42 MB)? " +
                "RMM Flix will verify it and the upstream 7-Zip extractor by SHA-256 before using them.\r\n\r\n" + ArchiveUrl;
            if (MessageBox.Show(message, "Install mpv for RMM Flix", MessageBoxButtons.YesNo, MessageBoxIcon.Information) != DialogResult.Yes)
                return null;
            Form progress = new Form();
            progress.Text = "Preparing mpv for RMM Flix";
            progress.Width = 520;
            progress.Height = 145;
            progress.StartPosition = FormStartPosition.CenterScreen;
            progress.FormBorderStyle = FormBorderStyle.FixedDialog;
            progress.MaximizeBox = false;
            progress.MinimizeBox = false;
            Label label = new Label();
            label.Text = "Downloading and verifying mpv from upstream. Please wait...";
            label.AutoSize = true;
            label.Location = new Point(20, 20);
            progress.Controls.Add(label);
            ProgressBar bar = new ProgressBar();
            bar.Style = ProgressBarStyle.Marquee;
            bar.Location = new Point(20, 53);
            bar.Width = 465;
            progress.Controls.Add(bar);
            bool done = false;
            string error = null;
            progress.FormClosing += delegate(object sender, FormClosingEventArgs e) { if (!done) e.Cancel = true; };
            progress.Shown += delegate
            {
                Thread worker = new Thread(new ThreadStart(delegate()
                {
                    try { Download(target); }
                    catch (Exception ex) { error = ex.Message; }
                    progress.BeginInvoke((MethodInvoker)delegate { done = true; progress.Close(); });
                }));
                worker.IsBackground = true;
                worker.Start();
            };
            Application.Run(progress);
            progress.Dispose();
            if (error != null)
            {
                MessageBox.Show("Could not prepare mpv:\r\n" + error + "\r\n\r\nTry again when online.",
                    "RMM Flix", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return null;
            }
            return Complete(target) ? target : null;
        }
    }

    static class Runner
    {
        static readonly List<Process> Helpers = new List<Process>();
        const string NL = "\r\n";
        const int RestartCode = 75;   // the player's exit code after Settings changed the gateway or TMDB credentials

        static string Q(string a) { return "\"" + a.TrimEnd(Path.DirectorySeparatorChar) + "\""; }

        static void SetEnv(string k, string v) { Environment.SetEnvironmentVariable(k, v); }

        public static void Fail(string msg)
        {
            Log.Write("launcher.log", "ERROR " + msg.Replace(NL, " | "));
            MessageBox.Show(msg, "RMM Flix", MessageBoxButtons.OK, MessageBoxIcon.Error);
        }

        public static int Run(List<string> passThrough)
        {
            string nodeDir = Path.Combine(Paths.App, "node");
            string nodeExe = Path.Combine(nodeDir, "node.exe");
            string dfDir = Path.Combine(Paths.App, "rmm-flix");
            string confDir = Path.Combine(Paths.App, "config");
            string[] required = {
                nodeExe,
                Path.Combine(dfDir, "scripts", "dhakaflix.lua"), Path.Combine(dfDir, "scripts", "bridge.ps1"),
                Path.Combine(dfDir, "scripts", "download-folder.ps1"), Path.Combine(dfDir, "browse.mjs"),
                Path.Combine(dfDir, "clipboard.mjs"),
                Path.Combine(dfDir, "pixel_raster.mjs"), Path.Combine(dfDir, "scripts", "ui_pixels.lua"),
                Path.Combine(dfDir, "scripts", "player_ui.lua"),
                Path.Combine(dfDir, "tmdb_worker.mjs"), Path.Combine(dfDir, "downloads.mjs"),
                Path.Combine(confDir, "mpv.conf"), Path.Combine(confDir, "scripts", "uosc", "main.lua")
            };
            foreach (string f in required)
            {
                if (!File.Exists(f))
                {
                    Fail("A required application file is missing:" + NL + f + NL + NL + "Reinstall RMM Flix or extract the portable package again.");
                    return 2;
                }
            }

            try
            {
                foreach (string d in new[] { Paths.Data, Paths.Cache, Paths.Logs, Path.Combine(Paths.Data, "watch_later"), Path.Combine(Paths.Data, "mpv_cache"), Path.Combine(Paths.Data, "download-commands") })
                    Directory.CreateDirectory(d);
                string probe = Path.Combine(Paths.Data, ".write-test");
                File.WriteAllText(probe, "ok");
                File.Delete(probe);
            }
            catch (Exception ex)
            {
                Fail("The data folder is not writable:" + NL + Paths.Data + NL + NL + ex.Message +
                     (Paths.Portable ? NL + NL + "Extract the portable package to a writable folder (not Program Files)." : ""));
                return 3;
            }

            string mpvDir = MpvRuntime.Ensure();
            if (mpvDir == null) return 2;
            string mpvExe = Path.Combine(mpvDir, "mpv.exe");
            string mpvCom = Path.Combine(mpvDir, "mpv.com");

            Log.Rotate("launcher.log");
            Log.Write("launcher.log", "start " + BuildInfo.Version + (Paths.Portable ? " portable" : " installed") + " app=" + Paths.Root + " data=" + Paths.Data);
            if (!Job.Setup()) Log.Write("launcher.log", "job object unavailable; helpers are stopped explicitly on exit");

            SetEnv("DFX_DATA_DIR", Paths.Data);
            SetEnv("DFX_CACHE_DIR", Paths.Cache);
            SetEnv("DFX_PACKAGED", "1");
            SetEnv("RMM_VLC_EXE", ExternalPlayers.Vlc());
            SetEnv("RMM_POTPLAYER_EXE", ExternalPlayers.PotPlayer());
            SetEnv("DFX_NODE", nodeExe);
            SetEnv("DFX_MPV_COM", mpvCom);
            SetEnv("DFX_LAUNCHER", Application.ExecutablePath);   // the player's Settings button reopens this launcher with --setup
            foreach (string k in new[] { "DFX_CACHE_ROOT", "DFX_HOME_DIR", "DFX_PORT", "DFX_HOME_INTERVAL_MS", "DFX_TMDB_API", "DFX_TMDB_IMG", "DFX_TMDB_BUDGET", "DFX_TMDB_BG_MAX", "DFX_TMDB_CB_MS" }) SetEnv(k, null);
            // Test-only builds: DFX_TEST_GUARD=1 makes every helper refuse the real data folder. Release builds clear the
            // guard and the indexer's test hooks, so a leftover environment never changes their behaviour.
            SetEnv("DFX_TEST_GUARD", BuildInfo.TestBuild ? "1" : null);
            if (!BuildInfo.TestBuild)
                foreach (string k in new[] { "DFX_INDEX_INTERVAL_MS", "DFX_INDEX_RETRY_MS", "DFX_INDEX_SNAPSHOT_MS", "DFX_INDEX_CONCURRENCY", "DFX_INDEX_RENAME_TIMEOUT_MS", "DFX_INDEX_STANDALONE", "DFX_INDEX_CRASH_AT" }) SetEnv(k, null);
            SetEnv("PATH", mpvDir + ";" + nodeDir + ";" + (Environment.GetEnvironmentVariable("PATH") ?? ""));
            int restarts = 0;
        // After a restart request (RestartCode) the configuration is read again from here: helpers get the new
        // TMDB environment and gateway, and mpv starts again.
        restart:
            // TMDB credentials reach the helper workers through the environment only (never on a command line or in a log)
            string tTok, tKey;
            string tSrc = TmdbCreds.Effective(UserConfig.Load(), out tTok, out tKey);
            SetEnv("DFX_TMDB_READ_TOKEN", tTok.Length > 0 ? tTok : null);
            SetEnv("DFX_TMDB_API_KEY", tKey.Length > 0 ? tKey : null);
            Log.Write("launcher.log", "tmdb credentials: " + tSrc);

            // The loopback worker owns downloads as well; never start a second queue writer.
            foreach (string js in new[] { "indexer_tsv.mjs", "tmdb_worker.mjs", "home_builder.mjs" })
                StartHelper(nodeExe, dfDir, js);

            StringBuilder args = new StringBuilder();
            args.Append(Q("--config-dir=" + confDir));
            args.Append(' ').Append(Q("--watch-later-dir=" + Path.Combine(Paths.Data, "watch_later")));
            args.Append(' ').Append(Q("--demuxer-cache-dir=" + Path.Combine(Paths.Data, "mpv_cache")));
            args.Append(" --load-scripts=no");
            args.Append(' ').Append(Q("--script-opt=thumbfast-mpv_path=" + mpvExe));
            args.Append(' ').Append(Q("--script=" + Path.Combine(confDir, "scripts", "uosc")));
            args.Append(' ').Append(Q("--script=" + Path.Combine(confDir, "scripts", "thumbfast.lua")));
            args.Append(' ').Append(Q("--script=" + Path.Combine(dfDir, "scripts", "dhakaflix.lua")));
            foreach (string a in passThrough) args.Append(' ').Append(Q(a));

            int code;
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo(mpvExe, args.ToString());
                psi.UseShellExecute = false;
                psi.WorkingDirectory = Paths.Data;
                using (Process mpv = Process.Start(psi))
                {
                    Log.Write("launcher.log", "mpv pid " + mpv.Id);
                    PlayerWindow window = new PlayerWindow();
                    while (!mpv.WaitForExit(500)) window.Poll(mpv);
                    code = mpv.ExitCode;
                }
            }
            catch (Exception ex) { Fail("Could not start mpv:" + NL + ex.Message); code = 4; }
            Log.Write("launcher.log", "mpv exited " + code);
            if (code == RestartCode && ++restarts <= 20)
            {
                Log.Write("launcher.log", "restart requested by the player (settings changed)");
                StopHelpers(nodeExe);
                goto restart;
            }
            StopHelpers(null);
            return code == RestartCode ? 0 : code;
        }

        // Stops the helpers this launcher started. With nodeExe, also every other process of the bundled node.exe
        // (the player can start its own poster worker), so a restart never keeps a worker with the old settings.
        static void StopHelpers(string nodeExe)
        {
            foreach (Process p in Helpers) { try { if (!p.HasExited) { p.Kill(); p.WaitForExit(3000); } } catch { } }
            Helpers.Clear();
            if (nodeExe == null) return;
            foreach (Process p in Process.GetProcessesByName("node"))
            {
                try
                {
                    if (string.Equals(p.MainModule.FileName, nodeExe, StringComparison.OrdinalIgnoreCase)) { p.Kill(); p.WaitForExit(3000); }
                }
                catch { }
                finally { p.Dispose(); }
            }
        }

        static void StartHelper(string node, string dir, string js)
        {
            string logName = Path.GetFileNameWithoutExtension(js) + ".log";
            Log.Rotate(logName);
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo(node, Q(Path.Combine(dir, js)));
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                psi.WorkingDirectory = dir;
                psi.RedirectStandardOutput = true;
                psi.RedirectStandardError = true;
                Process p = new Process();
                p.StartInfo = psi;
                p.OutputDataReceived += delegate(object s, DataReceivedEventArgs e) { if (e.Data != null) Log.Write(logName, e.Data); };
                p.ErrorDataReceived += delegate(object s, DataReceivedEventArgs e) { if (e.Data != null) Log.Write(logName, "! " + e.Data); };
                p.Start();
                p.BeginOutputReadLine();
                p.BeginErrorReadLine();
                Helpers.Add(p);
                Log.Write("launcher.log", js + " pid " + p.Id);
            }
            catch (Exception ex) { Log.Write("launcher.log", js + " failed to start: " + ex.Message); }
        }
    }

    // One-time move of a previous product data folder to the RMM Flix data folder. Only for the default installed
    // location (never portable mode or --data-dir) and never
    // while a previous version runs. The old folder is copied to <data>.migrating, every file is verified (file list,
    // size, SHA-256), the copy is renamed to <data>, and the old folder is renamed to <legacy>.migrated as the rollback
    // copy. Nothing is deleted except an incomplete copy of our own. On failure the old folder is used unchanged for this
    // run and the move is tried again at the next start. When both folders exist nothing is merged.
    static class Migration
    {
        public static readonly List<string> Notes = new List<string>();   // written to launcher.log once the data folder is final
        static void Note(string s) { Notes.Add("migration: " + s); }

        static string DataPath(string name)
        {
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), name);
        }

        public static string LegacyDir
        {
            get
            {
                string first = DataPath(BuildInfo.LegacyDataFolder);
                if (Directory.Exists(first)) return first;
                string second = DataPath(BuildInfo.LegacyDataFolder2);
                return Directory.Exists(second) ? second : first;
            }
        }

        public static bool Pending { get { return !Directory.Exists(Paths.Data) && (Directory.Exists(DataPath(BuildInfo.LegacyDataFolder)) || Directory.Exists(DataPath(BuildInfo.LegacyDataFolder2))); } }

        public static bool LegacyRunning()
        {
            try
            {
                Mutex m;
                if (Mutex.TryOpenExisting(BuildInfo.LegacyMutexName, out m)) { m.Dispose(); return true; }
                if (Mutex.TryOpenExisting(BuildInfo.LegacyMutexName2, out m)) { m.Dispose(); return true; }
                return false;
            }
            catch (UnauthorizedAccessException) { return true; }
        }

        static string Sha(string f)
        {
            using (System.Security.Cryptography.SHA256 h = System.Security.Cryptography.SHA256.Create())
            using (FileStream s = File.OpenRead(f))
                return BitConverter.ToString(h.ComputeHash(s));
        }

        static List<string> Files(string root)
        {
            List<string> l = new List<string>();
            foreach (string f in Directory.GetFiles(root, "*", SearchOption.AllDirectories)) l.Add(f.Substring(root.Length + 1));
            l.Sort(StringComparer.OrdinalIgnoreCase);
            return l;
        }

        // null: nothing to do, or done. Otherwise the reason it failed (the old folder is unchanged).
        public static string Run()
        {
            string legacy = LegacyDir, data = Paths.Data, stage = Paths.Data + ".migrating";
            if (!Directory.Exists(legacy)) return null;
            if (Directory.Exists(data)) { Note("both " + legacy + " and " + data + " exist: using " + data + ", nothing merged"); return null; }
            if (BuildInfo.TestBuild && Paths.IsRealUserData(legacy)) { Note("test build: not touching " + legacy); return null; }
            try
            {
                if (Directory.Exists(stage)) { Note("removing the incomplete copy " + stage); Directory.Delete(stage, true); }
                List<string> files = Files(legacy);
                long bytes = 0;
                foreach (string rel in files) bytes += new FileInfo(Path.Combine(legacy, rel)).Length;
                long free = new DriveInfo(Path.GetPathRoot(data)).AvailableFreeSpace;
                if (free < bytes + 64L * 1024 * 1024)
                    throw new IOException("Not enough free disk space: " + (bytes >> 20) + " MB needed, " + (free >> 20) + " MB free.");
                Note("copying " + files.Count + " files (" + bytes + " bytes) from " + legacy + " to " + stage);
                Directory.CreateDirectory(stage);
                foreach (string d in Directory.GetDirectories(legacy, "*", SearchOption.AllDirectories))
                    Directory.CreateDirectory(Path.Combine(stage, d.Substring(legacy.Length + 1)));
                foreach (string rel in files)
                {
                    string src = Path.Combine(legacy, rel), dst = Path.Combine(stage, rel);
                    File.Copy(src, dst, false);
                    File.SetLastWriteTimeUtc(dst, File.GetLastWriteTimeUtc(src));
                }
                string want = string.Join("|", files);
                List<string> now = Files(legacy), copied = Files(stage);
                if (string.Join("|", now) != want || string.Join("|", copied) != want)
                    throw new IOException("The file list changed while copying (" + files.Count + " files before, " + now.Count + " now, " + copied.Count + " copied).");
                foreach (string rel in files)
                {
                    string src = Path.Combine(legacy, rel), dst = Path.Combine(stage, rel);
                    if (new FileInfo(src).Length != new FileInfo(dst).Length || Sha(src) != Sha(dst)) throw new IOException("Verification failed for " + rel + ".");
                }
                Note("verified " + files.Count + " files (size and SHA-256)");
                Dictionary<string, object> rec = new Dictionary<string, object>();
                rec["from"] = legacy; rec["to"] = data; rec["files"] = files.Count; rec["bytes"] = bytes;
                rec["date"] = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"); rec["version"] = BuildInfo.Version;
                rec["rollbackCopy"] = Directory.Exists(legacy + ".migrated") ? legacy : legacy + ".migrated";
                File.WriteAllText(Path.Combine(stage, "migration.json"), new JavaScriptSerializer().Serialize(rec), new UTF8Encoding(false));
                Directory.Move(stage, data);
                Note("moved the verified copy to " + data);
            }
            catch (Exception ex)
            {
                Note("FAILED, the old folder is unchanged: " + ex.Message);
                try { if (Directory.Exists(stage)) Directory.Delete(stage, true); }
                catch (Exception e2) { Note("could not remove the incomplete copy " + stage + ": " + e2.Message); }
                return ex.Message;
            }
            // The data is in place; renaming the old folder only marks it as the rollback copy (it is never deleted).
            string keep = legacy + ".migrated";
            if (Directory.Exists(keep)) Note("kept the old folder where it is (" + keep + " already exists)");
            else
            {
                try { Directory.Move(legacy, keep); Note("kept the old folder as the rollback copy " + keep); }
                catch (Exception ex) { Note("kept the old folder where it is (" + legacy + "): could not rename it: " + ex.Message); }
            }
            return null;
        }

        // Run() with a small window while the copy runs (a large search index takes a while).
        public static string RunWithWindow()
        {
            if (!Pending) return Run();
            string result = null;
            bool done = false;
            Form f = new Form();
            f.Text = "RMM Flix";
            f.FormBorderStyle = FormBorderStyle.FixedDialog;
            f.ControlBox = false;
            f.StartPosition = FormStartPosition.CenterScreen;
            f.ClientSize = new Size(460, 100);
            Label l = new Label();
            l.Dock = DockStyle.Fill;
            l.TextAlign = ContentAlignment.MiddleCenter;
            l.Text = "Moving your data from the previous version to RMM Flix..." + Environment.NewLine + "This happens once and may take a minute.";
            f.Controls.Add(l);
            f.FormClosing += delegate(object s, FormClosingEventArgs e) { if (!done) e.Cancel = true; };
            f.Shown += delegate
            {
                Thread t = new Thread(new ThreadStart(delegate () { result = Run(); f.BeginInvoke((MethodInvoker)delegate { done = true; f.Close(); }); }));
                t.IsBackground = true;
                t.Start();
            };
            Application.Run(f);
            return result;
        }
    }

    static class Program
    {
        [DllImport("user32.dll")] static extern bool SetProcessDPIAware();

        [STAThread]
        static int Main(string[] argv)
        {
            try { SetProcessDPIAware(); } catch { }
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            try { ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12 | (SecurityProtocolType)12288; }
            catch { ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12; }

            bool setup = false;
            string dataDir = null;
            List<string> pass = new List<string>();
            foreach (string a in argv)
            {
                if (a == "--setup" || a == "/setup") setup = true;
                else if (a.StartsWith("--data-dir=", StringComparison.Ordinal)) dataDir = a.Substring(11);
                else pass.Add(a);
            }
            Paths.Init(dataDir);
            if (Paths.Refused != null)
            {
                MessageBox.Show("This test build refuses to use the real data folder:" + Environment.NewLine + Paths.Refused, "RMM Flix test build", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 86;
            }

            bool first;
            using (Mutex running = new Mutex(true, BuildInfo.MutexName, out first))
            {
                if (!first && !setup)
                {
                    MessageBox.Show("RMM Flix is already running.", "RMM Flix", MessageBoxButtons.OK, MessageBoxIcon.Information);
                    return 0;
                }
                if (first && Paths.DefaultData)
                {
                    if (Migration.Pending && Migration.LegacyRunning())
                    {
                        MessageBox.Show("The previous version of RMM Flix is still running." + Environment.NewLine + "Close it, then start RMM Flix again.", "RMM Flix", MessageBoxButtons.OK, MessageBoxIcon.Information);
                        return 0;
                    }
                    string merr = Migration.RunWithWindow();
                    if (merr != null) Paths.SetData(Migration.LegacyDir);
                    foreach (string note in Migration.Notes) Log.Write("launcher.log", note);
                    if (merr != null)
                    {
                        string mnl = Environment.NewLine;
                        MessageBox.Show("Your data could not be moved to the RMM Flix data folder:" + mnl + merr + mnl + mnl +
                            "Nothing was lost. Your data stays in" + mnl + Paths.Data + mnl + "and is used from there for now. The move is tried again the next time RMM Flix starts." + mnl + mnl +
                            "Details: " + Path.Combine(Paths.Logs, "launcher.log"), "RMM Flix", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    }
                    // test builds only: stop right after the migration, so tests can compare the copy before the app uses it
                    if (BuildInfo.TestBuild && Environment.GetEnvironmentVariable("DFX_MIGRATE_ONLY") == "1") return merr == null ? 0 : 5;
                }
                UserConfig.State state;
                Dictionary<string, object> cfg = UserConfig.Load(out state);
                bool configured = state != UserConfig.State.Missing;
                if (state == UserConfig.State.Unreadable)
                {
                    // never the first-run screen, and never overwritten without asking (a copy is kept)
                    string nl = Environment.NewLine;
                    string msg = "Your settings file could not be read:" + nl + Paths.ConfigFile + nl + nl +
                        (UserConfig.KeptCopy != null ? "A copy was kept as " + Path.GetFileName(UserConfig.KeptCopy) + " in the same folder." : "It could not be copied; saving Settings replaces it.") + nl + nl +
                        "Open Settings to enter your gateway again?";
                    if (MessageBox.Show(msg, "RMM Flix", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return 1;
                    setup = true;
                }
                if (setup || !configured)
                {
                    SetupForm f = new SetupForm(cfg, !first, !setup && !configured);
                    Application.Run(f);
                    if (!f.Saved || !first) return 0;
                }
                return Runner.Run(pass);
            }
        }
    }
}
