// Renders a What's New clip:
//   node make_clip.js friend_chats.html clip.webp   for the app
//   node make_clip.js friend_chats.html clip.mp4    to send to people
//   node make_clip.js friend_chats.html still.webp 6.2   the backup picture, 6.2 seconds in
//
// Needs Playwright's Chromium, ffmpeg, and FLUTTER_ROOT (for the app's icon font).
// The page defines LOOP (seconds) and render(seconds). See docs/release-notes.md.
const { execFileSync, spawn } = require('child_process');
const fs = require('fs'), os = require('os'), path = require('path');
const { pathToFileURL } = require('url');
const { chromium } = require('playwright');

const FPS = 30;
const [page_, out, still] = process.argv.slice(2);
const flutter = process.env.FLUTTER_ROOT;
if (!page_ || !out || !flutter) throw new Error('usage: FLUTTER_ROOT=... node make_clip.js page.html out.webp|out.mp4 [seconds, for a still]');

const icons = fs.readFileSync(path.join(flutter, 'packages/flutter/lib/src/material/icons.dart'), 'utf8');
const icon = name => String.fromCodePoint(parseInt(icons.match(new RegExp(`IconData ${name} = (?:const )?IconData\\(\\s*0x([0-9a-f]+)`))[1], 16));
const ICONS = { mic: icon('mic_rounded'), image: icon('image_outlined'), up: icon('arrow_upward_rounded'), reply: icon('reply_rounded'),
  play: icon('play_arrow_rounded'), pause: icon('pause_rounded'), forum: icon('forum_rounded'), share: icon('ios_share_rounded'), check: icon('check_rounded'), done: icon('check_circle_rounded'), phone: icon('smartphone_rounded'), close: icon('close'),
  handshake: icon('handshake_outlined'), block: icon('block_rounded'), gpp: icon('gpp_bad_outlined'), bell: icon('notifications_active_rounded'),
  globe: icon('public_rounded'), trophy: icon('emoji_events_rounded'), chart: icon('insights_rounded'), zoomOut: icon('zoom_out_rounded'), zoomIn: icon('zoom_in_rounded'),
  groups: icon('groups_rounded'), pin: icon('push_pin_rounded'), back: icon('arrow_back') };

// Writes the animated WebP. ffmpeg's own encoder skips small colour changes, which on
// this dark theme leaves outlines of the previous screen behind. Here each frame stores
// the whole rectangle that changed, and a frame with no change lengthens the one before.
//
// Flutter shows a frame on the first screen refresh after the one before it has run
// out. A duration of exactly 33.3 ms just misses that refresh and plays at 20 fps, so
// each frame ends 5 ms early. That gives a true 30 fps at 60, 90 and 120 Hz.
const W = 960, H = 540;
const chunk = (id, body) => {
  const head = Buffer.alloc(8);
  head.write(id, 'latin1');
  head.writeUInt32LE(body.length, 4);
  return Buffer.concat([head, body, Buffer.alloc(body.length & 1)]);
};

function changed(a, b) {
  let top = H, bottom = -1, left = W, right = -1;
  for (let y = 0; y < H; y++) {
    const row = y * W * 3, end = row + W * 3;
    if (a.compare(b, row, end, row, end) === 0) continue;
    top = Math.min(top, y); bottom = y;
    for (let i = row; i < row + left * 3; i++) if (a[i] !== b[i]) { left = Math.floor((i - row) / 3); break; }
    for (let i = end - 1; i > row + right * 3 + 2; i--) if (a[i] !== b[i]) { right = Math.floor((i - row) / 3); break; }
  }
  if (bottom < 0) return null;
  const x = left & ~1, y = top & ~1; // WebP can only place frames at even positions.
  return { x, y, w: right + 1 - x, h: bottom + 1 - y };
}

function encode(pixels, { x, y, w, h, n }) {
  const quality = n > 1 ? '80' : '60'; // Nobody can study a frame shown for a thirtieth of a second.
  const rows = [];
  for (let r = y; r < y + h; r++) rows.push(pixels.subarray((r * W + x) * 3, (r * W + x + w) * 3));
  return new Promise((done, fail) => {
    const ff = spawn('ffmpeg', ['-v', 'error', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s', `${w}x${h}`, '-i', '-',
      '-c:v', 'libwebp', '-quality', quality, '-compression_level', '6', '-f', 'webp', '-'], { stdio: ['pipe', 'pipe', 'inherit'] });
    const parts = [];
    ff.stdout.on('data', d => parts.push(d));
    ff.on('close', code => {
      const file = Buffer.concat(parts);
      for (let i = 12; !code && i < file.length;) { // Only the picture itself goes into the clip.
        const size = file.readUInt32LE(i + 4);
        if (file.toString('latin1', i, i + 4) === 'VP8 ') return done(file.subarray(i, i + 8 + size + (size & 1)));
        i += 8 + size + (size & 1);
      }
      fail(new Error('ffmpeg could not encode a frame'));
    });
    ff.stdin.end(Buffer.concat(rows));
  });
}

async function writeWebp(dir, count, out) {
  const ff = spawn('ffmpeg', ['-v', 'error', '-i', path.join(dir, '%04d.png'), '-vf', `scale=${W}:${H}:flags=lanczos`,
    '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-'], { stdio: ['ignore', 'pipe', 'inherit'] });
  const frames = [], size = W * H * 3, limit = os.cpus().length;
  let parts = [], have = 0, last = null, seen = 0;
  const running = new Set();
  const add = async now => {
    seen++;
    const rect = last ? changed(last, now) : { x: 0, y: 0, w: W, h: H };
    last = now;
    if (!rect) { frames.at(-1).n++; return; }
    await finish();
    frames.push({ ...rect, n: 1, pixels: now });
  };
  // Encodes the newest frame, once it is known how long it stays.
  const finish = async () => {
    const frame = frames.at(-1);
    if (!frame) return;
    const job = encode(frame.pixels, frame).then(data => { frame.data = data; delete frame.pixels; running.delete(job); });
    running.add(job);
    if (running.size >= limit) await Promise.race(running);
  };
  for await (const d of ff.stdout) {
    parts.push(d); have += d.length;
    if (have < size) continue;
    let all = Buffer.concat(parts);
    for (; all.length >= size; all = all.subarray(size)) await add(all.subarray(0, size));
    parts = [all]; have = all.length;
  }
  await finish();
  await Promise.all(running);
  if (seen !== count) throw new Error(`expected ${count} frames, got ${seen}`);
  const canvas = Buffer.alloc(10);
  canvas[0] = 2; // Animated.
  canvas.writeUIntLE(W - 1, 4, 3); canvas.writeUIntLE(H - 1, 7, 3);
  const body = [Buffer.from('WEBP'), chunk('VP8X', canvas), chunk('ANIM', Buffer.alloc(6))]; // Repeats forever.
  for (const f of frames) {
    const head = Buffer.alloc(16);
    [f.x / 2, f.y / 2, f.w - 1, f.h - 1, Math.round(f.n * 1000 / FPS) - 5].forEach((v, i) => head.writeUIntLE(v, i * 3, 3));
    head[15] = 2; // Replace what is under it.
    body.push(chunk('ANMF', Buffer.concat([head, f.data])));
  }
  fs.writeFileSync(out, chunk('RIFF', Buffer.concat(body)));
}

(async () => {
  const src = path.resolve(page_), dir = fs.mkdtempSync(path.join(os.tmpdir(), 'clip-'));
  const font = path.join(flutter, 'bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  const html = fs.readFileSync(src, 'utf8')
    .replace('<meta charset="utf-8">', `<meta charset="utf-8"><base href="${pathToFileURL(src)}">`)
    .replace('ICONS_PLACEHOLDER', JSON.stringify(ICONS))
    .replace('MaterialIcons-Regular.otf', pathToFileURL(font).href);
  const built = path.join(dir, 'page.html');
  fs.writeFileSync(built, html);
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1280, height: 720 } });
  page.on('pageerror', e => { throw e; });
  await page.goto(pathToFileURL(built).href);
  await page.evaluate(() => { render(0); return Promise.all([...document.fonts].map(f => f.load())); });
  const shot = (t, file) => page.evaluate(t => render(t), t).then(() => page.screenshot({ path: file }));
  if (still) {
    await shot(+still, path.join(dir, 'still.png'));
    await browser.close();
    execFileSync('ffmpeg', ['-v', 'error', '-y', '-i', path.join(dir, 'still.png'), '-quality', '88', path.resolve(out)], { stdio: 'inherit' });
    return fs.rmSync(dir, { recursive: true });
  }
  const frames = Math.round(FPS * await page.evaluate(() => LOOP));
  for (let i = 0; i < frames; i++) await shot(i / FPS, path.join(dir, String(i).padStart(4, '0') + '.png'));
  await browser.close();
  const webp = out.endsWith('.webp');
  if (webp) await writeWebp(dir, frames, path.resolve(out));
  else execFileSync('ffmpeg', ['-v', 'error', '-y', '-framerate', String(FPS), '-i', path.join(dir, '%04d.png'), '-an',
    '-vf', 'scale=out_color_matrix=bt709:out_range=tv,format=yuv420p', '-c:v', 'libx264', '-profile:v', 'main',
    '-preset', 'veryslow', '-tune', 'animation', '-crf', '21', '-colorspace', 'bt709', '-color_primaries', 'bt709',
    '-color_trc', 'bt709', '-movflags', '+faststart', path.resolve(out)], { stdio: 'inherit' });
  fs.rmSync(dir, { recursive: true });
  console.log(`${out}: ${frames / FPS} s, ${Math.round(fs.statSync(out).size / 1024)} KB`);
})();
