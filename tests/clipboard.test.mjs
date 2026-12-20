import test from 'node:test';
import assert from 'node:assert/strict';
import { Writable } from 'node:stream';
import { clipboardLinks, directFileUrl, writeClipboard, CLIPBOARD_COMMAND } from '../rmm-flix/clipboard.mjs';

const raw = "http://172.16.50.7/A & B/বাংলা É's Movie (2026).mkv";
const encoded = 'http://172.16.50.7/A%20%26%20B/%E0%A6%AC%E0%A6%BE%E0%A6%82%E0%A6%B2%E0%A6%BE%20%C3%89%27s%20Movie%20%282026%29.mkv';
test('clipboard file URLs encode symbols/Unicode once and preserve direct-file semantics', () => {
  assert.equal(directFileUrl(raw), encoded);
  assert.equal(directFileUrl(encoded), encoded);
  assert.equal(clipboardLinks(raw + '\nhttp://172.16.50.14/Season%201/E01.mp4'), encoded + '\r\nhttp://172.16.50.14/Season%201/E01.mp4');
  for (const url of ['http://example.invalid/a.mp4', 'https://172.16.50.7/a.mp4', 'http://u:p@172.16.50.7/a.mp4',
    'http://172.16.50.7/folder/', 'http://172.16.50.7/a.mp4?token=x', 'http://172.16.50.7/a.mp4#fragment', 'http://172.16.50.7/a%xx.mp4']) {
    assert.throws(() => directFileUrl(url), undefined, url);
  }
  assert.throws(() => clipboardLinks(''));
  assert.throws(() => clipboardLinks('x'.repeat(131073)));
});
test('PowerShell receives only a constant program; complete clipboard text travels on UTF-8 stdin', async () => {
  let call, input = '';
  const run = (exe, args, options, done) => {
    call = { exe, args, options };
    return { stdin: new Writable({ write(chunk, encoding, next) { input += chunk.toString('utf8'); next(); },
      final(next) { next(); queueMicrotask(() => done(null)); } }) };
  };
  const result = await writeClipboard(raw, { run });
  assert.deepEqual(result, { ok: true, text: encoded, count: 1 });
  assert.equal(call.exe, 'powershell.exe');
  assert.deepEqual(call.args, ['-NoProfile', '-NonInteractive', '-Command', CLIPBOARD_COMMAND]);
  assert.equal(call.options.windowsHide, true);
  assert.ok(call.args.every(arg => !arg.includes('172.16.50.7') && !arg.includes('বাংলা')));
  assert.equal(input, encoded);
});
test('clipboard failures reject and cannot report success', async () => {
  const run = (_exe, _args, _options, done) => ({ stdin: new Writable({ write(_chunk, _encoding, next) { next(); },
    final(next) { next(); queueMicrotask(() => done(new Error('PowerShell failed'))); } }) });
  await assert.rejects(writeClipboard(raw, { run }), /clipboard copy failed/);
});
test('overlapping requests are serialized so an older copy cannot overwrite a newer copy', async () => {
  const calls = [], input = [];
  const run = (_exe, _args, _options, done) => {
    calls.push(done);
    return { stdin: new Writable({ write(chunk, _encoding, next) { input.push(chunk.toString('utf8')); next(); } }) };
  };
  const first = writeClipboard(raw, { run });
  const second = writeClipboard('http://172.16.50.7/Second.mp4', { run });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(calls.length, 1);
  calls[0](null); await first;
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(calls.length, 2);
  calls[1](null); await second;
  assert.deepEqual(input, [encoded, 'http://172.16.50.7/Second.mp4']);
});
