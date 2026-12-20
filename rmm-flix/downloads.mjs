// Fetch-stream download service, mounted behind the existing loopback request guard.
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import path from 'node:path';
import os from 'node:os';
import { execFile, spawn } from 'node:child_process';
import { promisify } from 'node:util';
import { fileURLToPath } from 'node:url';
import { DATA_DIR, TEST_GUARD } from './dfx_paths.mjs';

const execute = promisify(execFile);
export const DEFAULT_DESTINATION = path.join(process.env.USERPROFILE || os.homedir(), 'Downloads', 'RMM Flix');
export const STATE_FILE = path.join(DATA_DIR, 'downloads.json');
const HOST_RE = /^172\.16\.50\.(?:[1-9]|[1-9]\d|1\d\d|2[0-4]\d|25[0-5])$/;
const RESERVED = /^(con|prn|aux|nul|conin\$|conout\$|com[1-9¹²³]|lpt[1-9¹²³]) *(?:\.|$)/i;
const clipName = (value, limit) => value.slice(0, limit).replace(/[\uD800-\uDBFF]$/, '');
export function allowedUrl(value, allowFixture = false) {
  try {
    const u = new URL(String(value));
    return u.protocol === 'http:' && !u.username && !u.password && !u.hash &&
      (HOST_RE.test(u.hostname) || (allowFixture && TEST_GUARD && u.hostname === '127.0.0.1'));
  } catch { return false; }
}
export function sanitizeFilename(value) {
  let name = String(value || '').toWellFormed().normalize('NFC').replace(/[<>:"/\\|?*\x00-\x1f\x7f]/g, '_')
    .replace(/\.\.+/g, '_').replace(/[. ]+$/g, '').trim();
  if (RESERVED.test(name)) name = '_' + name;
  if (!name) name = 'RMM-Flix-video';
  const ext = path.extname(name);
  if (name.length > 150) name = ext.length < 30 ? clipName(name, 150 - ext.length).replace(/[. ]+$/g, '') + ext : clipName(name, 150);
  return name.replace(/[\uD800-\uDBFF]$/, '').replace(/[. ]+$/g, '');
}
export function safeDestination(folder, filename) {
  const base = path.resolve(String(folder)), dest = path.resolve(base, sanitizeFilename(filename));
  if (path.dirname(dest).toLowerCase() !== base.toLowerCase()) throw new Error('Destination escapes the chosen folder');
  return dest;
}
function uniqueDestination(folder, name, held = []) {
  const original = safeDestination(folder, name), ext = path.extname(original), stem = path.basename(original, ext);
  let dest = original;
  for (let n = 2; fs.existsSync(dest) || fs.existsSync(dest + '.part') || held.includes(dest); n++) {
    const suffix = ` (${n})`;
    dest = safeDestination(folder, clipName(stem, Math.max(1, 150 - ext.length - suffix.length)).replace(/[. ]+$/g, '') + suffix + ext);
  }
  return dest;
}
function lengthOf(raw) {
  if (!raw || !/^\d+$/.test(raw)) return null;
  const n = Number(raw);
  if (!Number.isSafeInteger(n)) throw new Error('File is too large');
  return n;
}
async function request(input, fixture, options = {}) {
  let url = input;
  for (let i = 0; i < 6; i++) {
    if (!allowedUrl(url, fixture)) throw new Error('File URL is outside the allowed gateway hosts');
    const response = await fetch(url, { ...options, redirect: 'manual', headers: { 'Accept-Encoding': 'identity', ...options.headers } });
    if (response.status < 300 || response.status >= 400) return { response, url };
    await response.body?.cancel();
    const location = response.headers.get('location');
    if (!location) throw new Error('Gateway redirect has no destination');
    url = new URL(location, url).href;
  }
  throw new Error('Too many gateway redirects');
}
export async function probeUrl(input, fixture = false, signal = AbortSignal.timeout(12000)) {
  const { response, url } = await request(input, fixture, { method: 'HEAD', signal });
  if (response.status === 405 || response.status === 501) return { url, length: null, validator: '' };
  if (!response.ok) throw new Error(`Gateway returned HTTP ${response.status}`);
  return { url, length: lengthOf(response.headers.get('content-length')),
    validator: response.headers.get('etag')?.replace(/^W\/.*$/, '') || response.headers.get('last-modified') || '' };
}
export class DownloadManager {
  constructor(dataDir = DATA_DIR, options = {}) {
    this.dataDir = dataDir; this.stateFile = path.join(dataDir, 'downloads.json');
    this.fixture = options.fixture === true; this.running = new Map(); this.jobs = [];
    this.diskSpace = options.diskSpace || (dir => { const s = fs.statfsSync(dir, { bigint: true }); return s.bavail * s.bsize; });
    this.openFolder = options.openFolder || (dest => new Promise((resolve, reject) => {
      const child = spawn('explorer.exe', ['/select,', dest], { windowsHide: true, stdio: 'ignore' });
      child.once('error', reject);
      child.once('spawn', () => { child.unref(); resolve(); });
    }));
    this.stopped = false; this.lastSaved = 0;
    this.idleTimeout = options.idleTimeout || 30000;
    fs.mkdirSync(dataDir, { recursive: true });
    const ids = new Set(), destinations = new Set();
    try {
      const parsed = JSON.parse(fs.readFileSync(this.stateFile, 'utf8'));
      for (const job of Array.isArray(parsed.jobs) ? parsed.jobs : []) {
        if (!job || typeof job.id !== 'string' || !allowedUrl(job.url, this.fixture) || typeof job.destination !== 'string' ||
          !path.isAbsolute(job.destination) || job.destination !== safeDestination(path.dirname(job.destination), job.name) ||
          ids.has(job.id) || destinations.has(job.destination)) continue;
        ids.add(job.id); destinations.add(job.destination);
        if (['downloading', 'checking'].includes(job.status)) job.status = 'queued';
        if (!['queued', 'paused', 'completed', 'failed', 'cancelled'].includes(job.status)) continue;
        job.size = Number.isSafeInteger(job.size) && job.size >= 0 ? job.size : null;
        job.bytes = Number.isSafeInteger(job.bytes) && job.bytes >= 0 ? job.bytes : 0;
        job.speed = 0; job.eta = null; this.jobs.push(job);
      }
    } catch { /* First run, or unreadable legacy state. Future state writes are atomic. */ }
    this.save();
  }
  save() {
    const jobs = this.jobs.map(({ id, url, name, destination, status, size, bytes, speed, eta, error, at, validator }) =>
      ({ id, url, name, destination, status, size, bytes, speed, eta, error, at, validator }));
    const temp = this.stateFile + '.tmp';
    fs.writeFileSync(temp, JSON.stringify({ version: 2, jobs }), 'utf8');
    fs.renameSync(temp, this.stateFile); this.lastSaved = Date.now();
  }
  list() { return { jobs: this.jobs.map(j => ({ ...j })), dir: DEFAULT_DESTINATION }; }
  enqueue(command) {
    if (!command || !allowedUrl(command.url, this.fixture)) throw new Error('File URL is outside the allowed gateway hosts');
    let fromUrl = new URL(command.url).pathname.split('/').pop();
    try { fromUrl = decodeURIComponent(fromUrl); } catch {}
    const name = sanitizeFilename(command.name || fromUrl), requested = command.dir || command.folder || DEFAULT_DESTINATION;
    if (typeof requested !== 'string' || !requested.trim()) throw new Error('Invalid download folder');
    fs.mkdirSync(requested, { recursive: true });
    const folder = fs.realpathSync(requested), destination = uniqueDestination(folder, name, this.jobs.map(j => j.destination));
    const job = { id: `${Date.now()}-${Math.random().toString(36).slice(2, 10)}`, url: new URL(command.url).href,
      name: path.basename(destination), destination, status: 'queued', size: null, bytes: 0, speed: 0, eta: null, error: '', at: Date.now() };
    this.jobs.unshift(job); this.save(); return job;
  }
  find(id) { const job = this.jobs.find(j => j.id === id); if (!job) throw new Error('Download not found'); return job; }
  async action(command) {
    if (command.action === 'enqueue') return this.enqueue(command);
    const job = this.find(command.id), run = this.running.get(job.id);
    if (command.action === 'pause' && ['queued', 'checking', 'downloading'].includes(job.status)) {
      job.status = 'paused'; job.speed = 0; job.eta = null; this.save(); run?.controller.abort(); await run?.promise;
    } else if (command.action === 'resume' && ['paused', 'failed'].includes(job.status)) {
      await run?.promise; job.status = 'queued'; job.error = ''; this.save();
    } else if (command.action === 'cancel' && job.status !== 'completed') {
      job.status = 'cancelled'; job.speed = 0; job.eta = null; this.save(); run?.controller.abort(); await run?.promise;
      try { fs.unlinkSync(job.destination + '.part'); } catch (e) { if (e.code !== 'ENOENT') throw e; }
      job.bytes = 0; this.save();
    } else if (command.action === 'open') {
      if (job.status !== 'completed' || !fs.existsSync(job.destination)) throw new Error('Downloaded file is not complete');
      await this.openFolder(job.destination);
    } else if (!['pause', 'resume', 'cancel'].includes(command.action)) throw new Error('Unknown download action');
    return job;
  }
  checkSpace(job, remaining) {
    const volume = path.parse(job.destination).root.toLowerCase();
    let needed = BigInt(Math.max(0, remaining));
    for (const other of this.jobs) if (other !== job && this.running.has(other.id) && path.parse(other.destination).root.toLowerCase() === volume && other.size !== null)
      needed += BigInt(Math.max(0, other.size - (other.bytes || 0)));
    if (BigInt(this.diskSpace(path.dirname(job.destination))) < needed) throw new Error('Not enough free disk space for this download');
  }
  start(job) {
    if (this.stopped || this.running.has(job.id)) return;
    const run = { controller: new AbortController() };
    run.touch = () => {
      clearTimeout(run.timer);
      run.timer = setTimeout(() => run.controller.abort(new Error('Download connection stalled')), this.idleTimeout);
      run.timer.unref();
    };
    run.touch();
    this.running.set(job.id, run);
    run.promise = this.transfer(job, run.controller.signal, run.touch).finally(() => { clearTimeout(run.timer); this.running.delete(job.id); });
  }
  async transfer(job, signal, touch) {
    const part = job.destination + '.part'; let file, response;
    job.status = 'checking'; this.save();
    try {
      if (fs.existsSync(part) && !fs.lstatSync(part).isFile()) throw new Error('Partial path is not a regular file');
      let offset = fs.existsSync(part) ? fs.statSync(part).size : 0;
      const oldValidator = job.validator;
      const info = await probeUrl(job.url, this.fixture, AbortSignal.any([signal, AbortSignal.timeout(12000)]));
      signal.throwIfAborted();
      if ((oldValidator && info.validator && oldValidator !== info.validator) || (info.length !== null && offset > info.length)) offset = 0;
      job.url = info.url; job.size = info.length;
      this.checkSpace(job, info.length === null ? 0 : info.length - offset);
      if (fs.existsSync(job.destination)) throw new Error('Destination already exists');
      const headers = offset ? { Range: `bytes=${offset}-`, ...(oldValidator ? { 'If-Range': oldValidator } : {}) } : {};
      ({ response } = await request(job.url, this.fixture, { headers, signal }));
      signal.throwIfAborted();
      touch();
      const encoding = response.headers.get('content-encoding');
      if (encoding && encoding !== 'identity') throw new Error('Gateway encoded a file transfer; exact bytes are required');
      let complete = false;
      if (response.status === 416 && offset > 0 && response.headers.get('content-range') === `bytes */${offset}` && info.length === offset) complete = true;
      else if (response.status === 206) {
        const range = response.headers.get('content-range')?.match(/^bytes (\d+)-(\d+)\/(\d+)$/);
        if (!range || Number(range[1]) !== offset || Number(range[2]) + 1 !== Number(range[3])) throw new Error('Invalid resume Content-Range');
        job.size = lengthOf(range[3]);
      } else if (response.status === 200) { offset = 0; job.size = lengthOf(response.headers.get('content-length')) ?? info.length; }
      else throw new Error(`Gateway returned HTTP ${response.status}`);
      this.checkSpace(job, job.size === null ? 0 : job.size - offset);
      job.validator = response.headers.get('etag')?.replace(/^W\/.*$/, '') || response.headers.get('last-modified') || info.validator;
      job.bytes = offset; job.status = 'downloading'; this.save();
      const begin = Date.now(), initial = offset;
      if (!complete) {
        file = await fsp.open(part, offset ? 'r+' : (fs.existsSync(part) ? 'w' : 'wx'));
        for await (const chunk of response.body) {
          signal.throwIfAborted();
          touch();
          if (job.size !== null && job.bytes + chunk.length > job.size) throw new Error('Gateway sent more bytes than Content-Length');
          this.checkSpace(job, job.size === null ? chunk.length : job.size - job.bytes);
          let written = 0;
          while (written < chunk.length) {
            const result = await file.write(chunk, written, chunk.length - written, job.bytes + written);
            if (!result.bytesWritten) throw new Error('Could not write download data');
            written += result.bytesWritten;
          }
          job.bytes += written;
          job.speed = Math.round((job.bytes - initial) / Math.max(0.1, (Date.now() - begin) / 1000));
          job.eta = job.size !== null && job.speed > 0 ? Math.ceil((job.size - job.bytes) / job.speed) : null;
          if (Date.now() - this.lastSaved > 250) this.save();
        }
        await file.sync(); await file.close(); file = null;
      }
      signal.throwIfAborted();
      if (job.size !== null && fs.statSync(part).size !== job.size) throw new Error('Downloaded size does not match Content-Length');
      // Publish exclusively: rename can overwrite on some platforms; link/copy-excl cannot.
      try { fs.linkSync(part, job.destination); }
      catch (e) {
        if (!['EPERM', 'ENOTSUP', 'EXDEV'].includes(e.code)) throw e;
        fs.copyFileSync(part, job.destination, fs.constants.COPYFILE_EXCL);
      }
      fs.unlinkSync(part);
      job.bytes = fs.statSync(job.destination).size; job.size ??= job.bytes;
      job.status = 'completed'; job.error = ''; job.speed = 0; job.eta = 0;
    } catch (error) {
      if (!['paused', 'cancelled'].includes(job.status) && !this.stopped) { job.status = 'failed'; job.error = signal.aborted ? signal.reason.message : error.message; }
    } finally {
      await file?.close().catch(() => {});
      await response?.body?.cancel().catch(() => {});
      if (job.status === 'cancelled') { try { fs.unlinkSync(part); } catch {} }
      this.save();
    }
  }
  tick() {
    if (this.stopped) return;
    for (const job of [...this.jobs].reverse()) if (job.status === 'queued' && this.running.size < 2) this.start(job);
  }
  async close() {
    if (this.closing) return this.closing;
    this.stopped = true;
    this.closing = (async () => {
      for (const run of this.running.values()) run.controller.abort();
      await Promise.all([...this.running.values()].map(run => run.promise)); this.save();
    })();
    return this.closing;
  }
}
export async function pickDownloadFolder(initial = DEFAULT_DESTINATION) {
  const script = fileURLToPath(new URL('./scripts/download-folder.ps1', import.meta.url));
  const { stdout } = await execute('powershell.exe', ['-NoProfile', '-NonInteractive', '-STA', '-ExecutionPolicy', 'Bypass', '-File', script, String(initial)],
    { windowsHide: true, timeout: 300000, maxBuffer: 64 * 1024 });
  return JSON.parse(stdout.trim() || '{}');
}
