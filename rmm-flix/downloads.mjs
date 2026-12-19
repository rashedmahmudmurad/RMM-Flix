// Persistent download worker. Commands are JSON files written by the mpv Lua UI.
// All HTTP transfers use curl.exe with argv arrays, never a shell command string.
import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";
import { DATA_DIR, TEST_GUARD } from "./dfx_paths.mjs";

export const DEFAULT_DESTINATION = path.join(os.homedir(), "Downloads", "RMM Flix");
export const COMMAND_DIR = path.join(DATA_DIR, "download-commands");
export const STATE_FILE = path.join(DATA_DIR, "downloads.json");
const HOST_RE = /^172\.16\.50\.(?:[1-9]|\d\d|1\d\d|2[0-4]\d|25[0-5])$/;
const RESERVED = /^(con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)/i;
const MEDIA_RE = /\.(?:mkv|mp4|avi|mov|webm|m4v|ts|wmv|mpg|mpeg|m2ts|3gp|flv|mp3|flac|m4a|aac|ogg|opus|wav|srt|ass|ssa|vtt|sub)$/i;

export function allowedUrl(value, allowFixture = false) {
  try {
    const u = new URL(String(value));
    if (u.protocol !== "http:" && u.protocol !== "https:") return false;
    if (u.username || u.password) return false;
    const h = u.hostname.toLowerCase();
    return HOST_RE.test(h) || (allowFixture && TEST_GUARD && (h === "127.0.0.1" || h === "localhost"));
  } catch { return false; }
}

export function sanitizeFilename(value) {
  let name = String(value || "").normalize("NFC").replace(/[<>:"/\\|?*\x00-\x1f]/g, "_");
  name = name.replace(/\.\.+/g, "_").replace(/[. ]+$/g, "").trim();
  if (RESERVED.test(name)) name = "_" + name;
  if (!name) name = "RMM-Flix-video";
  const ext = path.extname(name);
  if (name.length > 150) name = name.slice(0, Math.max(1, 150 - ext.length)).replace(/[. ]+$/g, "") + ext;
  return name;
}

export function safeDestination(folder, filename) {
  const base = path.resolve(String(folder));
  const dest = path.resolve(base, sanitizeFilename(filename));
  if (path.dirname(dest).toLowerCase() !== base.toLowerCase()) throw new Error("Destination escapes the chosen folder");
  return dest;
}

function filenameFromUrl(value) {
  const u = new URL(value);
  let raw = u.pathname.split("/").pop() || "RMM-Flix-video";
  try { raw = decodeURIComponent(raw); } catch { /* retain literal name */ }
  return sanitizeFilename(raw);
}

function uniqueDestination(folder, name, held = []) {
  const original = safeDestination(folder, name);
  const ext = path.extname(original);
  const stem = original.slice(0, original.length - ext.length);
  let dest = original;
  for (let n = 2; fs.existsSync(dest) || fs.existsSync(dest + ".part") || held.includes(dest); n++) {
    const suffix = ` (${n})`;
    const shortStem = path.basename(stem).slice(0, Math.max(1, 150 - ext.length - suffix.length)).replace(/[. ]+$/g, "");
    dest = safeDestination(folder, shortStem + suffix + ext);
  }
  return dest;
}

export async function probeUrl(input, fixture = false) {
  let current = input;
  for (let redirects = 0; redirects < 6; redirects++) {
    if (!allowedUrl(current, fixture)) throw new Error("File URL is outside the allowed gateway hosts");
    const response = await fetch(current, { method: "HEAD", redirect: "manual", signal: AbortSignal.timeout(12000) });
    if (response.status >= 300 && response.status < 400) {
      const location = response.headers.get("location");
      if (!location) throw new Error("Gateway redirect has no destination");
      current = new URL(location, current).href;
      continue;
    }
    if (!response.ok) throw new Error(`Gateway returned HTTP ${response.status}`);
    const raw = response.headers.get("content-length");
    const length = raw && /^\d+$/.test(raw) ? Number(raw) : null;
    return { url: current, length };
  }
  throw new Error("Too many gateway redirects");
}

export class DownloadManager {
  constructor(dataDir = DATA_DIR, options = {}) {
    this.dataDir = dataDir;
    this.commandDir = path.join(dataDir, "download-commands");
    this.stateFile = path.join(dataDir, "downloads.json");
    this.fixture = options.fixture === true;
    this.curl = options.curl || "curl.exe";
    this.jobs = [];
    this.running = new Map();
    this.busy = false;
    fs.mkdirSync(this.commandDir, { recursive: true });
    try {
      const parsed = JSON.parse(fs.readFileSync(this.stateFile, "utf8"));
      if (Array.isArray(parsed.jobs)) this.jobs = parsed.jobs.filter((j) => j && typeof j.id === "string");
    } catch { /* first run */ }
    for (const job of this.jobs) if (job.status === "downloading" || job.status === "checking") job.status = "queued";
    this.save();
  }

  save() {
    const view = this.jobs.map(({ id, url, name, destination, status, size, bytes, speed, eta, error, at }) =>
      ({ id, url, name, destination, status, size, bytes, speed, eta, error, at }));
    fs.writeFileSync(this.stateFile, JSON.stringify({ version: 1, jobs: view }), "utf8");
  }

  enqueue(command) {
    if (!allowedUrl(command.url, this.fixture)) throw new Error("File URL is outside the allowed gateway hosts");
    const proposed = command.name || filenameFromUrl(command.url);
    const name = sanitizeFilename(proposed);
    if (!MEDIA_RE.test(name)) throw new Error("Only video, audio, and subtitle files can be downloaded");
    const folder = path.resolve(String(command.folder || DEFAULT_DESTINATION));
    fs.mkdirSync(folder, { recursive: true });
    const destination = uniqueDestination(folder, name, this.jobs.filter((j) => !["cancelled", "failed"].includes(j.status)).map((j) => j.destination));
    const job = { id: `${Date.now()}-${Math.random().toString(36).slice(2, 10)}`, url: command.url,
      name: path.basename(destination), destination, status: "queued", size: null, bytes: 0, speed: 0, eta: null, error: "", at: Date.now() };
    this.jobs.unshift(job);
    this.save();
    return job;
  }

  action(command) {
    if (command.action === "enqueue") return this.enqueue(command);
    const job = this.jobs.find((j) => j.id === command.id);
    if (!job) return;
    if (command.action === "pause" && ["queued", "checking", "downloading"].includes(job.status)) {
      job.status = "paused";
      this.running.get(job.id)?.kill();
    } else if (command.action === "resume" && ["paused", "failed"].includes(job.status)) {
      job.status = "queued"; job.error = "";
    } else if (command.action === "cancel" && job.status !== "completed") {
      job.status = "cancelled";
      this.running.get(job.id)?.kill();
      try { fs.unlinkSync(job.destination + ".part"); } catch { /* no partial file */ }
    }
    this.save();
  }

  processCommands() {
    for (const filename of fs.readdirSync(this.commandDir).filter((f) => /^cmd-[\w.-]+\.json$/.test(f)).sort()) {
      const full = path.join(this.commandDir, filename);
      try {
        const command = JSON.parse(fs.readFileSync(full, "utf8"));
        if (command && typeof command.action === "string") this.action(command);
      } catch (error) { console.error(`download command rejected: ${error.message}`); }
      finally { try { fs.unlinkSync(full); } catch { /* already removed */ } }
    }
  }

  async start(job) {
    job.status = "checking"; this.save();
    try {
      const info = await probeUrl(job.url, this.fixture);
      if (job.status !== "checking") return;
      job.url = info.url; job.size = info.length;
      const part = job.destination + ".part";
      const already = fs.existsSync(part) ? fs.statSync(part).size : 0;
      const free = fs.statfsSync(path.dirname(job.destination));
      if (job.size !== null && (free.bavail * free.bsize) < Math.max(0, job.size - already))
        throw new Error("Not enough free disk space for this download");
      if (fs.existsSync(job.destination)) throw new Error("Destination already exists");
      const args = ["--proto", "=http,https", "--proto-redir", "=http,https", "-L", "--max-redirs", "0",
        "--fail", "-C", "-", "--retry", "3", "--silent", "--show-error", "-o", part, job.url];
      job.status = "downloading"; job.bytes = already; this.save();
      const child = spawn(this.curl, args, { shell: false, windowsHide: true, stdio: "ignore" });
      this.running.set(job.id, child);
      const code = await new Promise((resolve) => { child.on("error", () => resolve(-1)); child.on("close", resolve); });
      this.running.delete(job.id);
      if (job.status === "cancelled") { try { fs.unlinkSync(part); } catch { /* no partial file */ } return; }
      if (job.status === "paused") return;
      if (code !== 0) throw new Error(`curl exited with code ${code}`);
      if (!fs.existsSync(part)) throw new Error("Download completed without a partial file");
      if (job.size !== null && fs.statSync(part).size !== job.size) throw new Error("Downloaded size does not match Content-Length");
      if (fs.existsSync(job.destination)) throw new Error("Destination appeared during download");
      fs.renameSync(part, job.destination);
      job.bytes = fs.statSync(job.destination).size;
      job.status = "completed"; job.speed = 0; job.eta = 0; job.error = "";
    } catch (error) {
      if (job.status !== "paused" && job.status !== "cancelled") { job.status = "failed"; job.error = error.message; }
    }
    this.save();
  }

  tick() {
    this.processCommands();
    for (const job of this.jobs) {
      if (job.status !== "downloading") continue;
      const part = job.destination + ".part";
      const bytes = fs.existsSync(part) ? fs.statSync(part).size : job.bytes;
      const now = Date.now();
      const dt = Math.max(0.1, (now - (job.lastTick || now - 500)) / 1000);
      job.speed = Math.max(0, Math.round((bytes - (job.lastBytes || 0)) / dt));
      job.eta = job.size && job.speed > 0 ? Math.ceil((job.size - bytes) / job.speed) : null;
      job.bytes = bytes; job.lastBytes = bytes; job.lastTick = now;
    }
    const active = this.jobs.filter((j) => j.status === "checking" || j.status === "downloading").length;
    for (const job of this.jobs.filter((j) => j.status === "queued").reverse().slice(0, Math.max(0, 2 - active))) this.start(job);
    this.save();
  }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === path.resolve(process.argv[1])) {
  const manager = new DownloadManager();
  setInterval(() => manager.tick(), 500);
  manager.tick();
}
