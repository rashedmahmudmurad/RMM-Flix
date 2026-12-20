import { execFile } from 'node:child_process';
import { allowedUrl } from './downloads.mjs';

// A constant program only; clipboard data is never part of executable code or argv.
export const CLIPBOARD_COMMAND = '[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false); Set-Clipboard -Value ([Console]::In.ReadToEnd())';
let clipboardQueue = Promise.resolve();
export function directFileUrl(value, fixture = false) {
  if (typeof value !== 'string' || !allowedUrl(value, fixture)) throw new Error('Invalid gateway file URL');
  const url = new URL(value);
  if (url.search || url.hash || url.pathname.endsWith('/')) throw new Error('Choose a direct file URL');
  try {
    url.pathname = url.pathname.split('/').map(segment => encodeURIComponent(decodeURIComponent(segment))
      .replace(/[!'()*]/g, c => '%' + c.charCodeAt(0).toString(16).toUpperCase())).join('/');
  } catch { throw new Error('Invalid URL percent encoding'); }
  return url.href;
}
export function clipboardLinks(text, fixture = false) {
  if (typeof text !== 'string' || !text || Buffer.byteLength(text, 'utf8') > 128 * 1024 || text.includes('\0'))
    throw new Error('Expected file links, at most 128 KiB');
  const lines = text.split(/\r?\n/);
  if (lines.length > 1000) throw new Error('Copy at most 1000 links at once');
  return lines.map(line => directFileUrl(line, fixture)).join('\r\n');
}
export function writeClipboard(text, { fixture = false, run = execFile } = {}) {
  const value = clipboardLinks(text, fixture);
  const result = clipboardQueue.then(() => new Promise((resolve, reject) => {
    const child = run('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', CLIPBOARD_COMMAND],
      { windowsHide: true, timeout: 10000, maxBuffer: 64 * 1024 }, error => {
        if (error) reject(new Error('Windows clipboard copy failed'));
        else resolve({ ok: true, text: value, count: value.split('\r\n').length });
      });
    child.stdin.on('error', () => reject(new Error('Could not write clipboard input')));
    child.stdin.end(value, 'utf8');
  }));
  clipboardQueue = result.catch(() => {});
  return result;
}
