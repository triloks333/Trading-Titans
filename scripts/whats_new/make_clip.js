// Renders a What's New clip:
//   node make_clip.js friend_chats.html clip.webp   for the app
//   node make_clip.js friend_chats.html clip.mp4    to send to people
//
// Needs Playwright's Chromium, ffmpeg, and FLUTTER_ROOT (for the app's icon font).
// The page defines LOOP (seconds) and render(seconds). See docs/release-notes.md.
const { execFileSync } = require('child_process');
const fs = require('fs'), os = require('os'), path = require('path');
const { pathToFileURL } = require('url');
const { chromium } = require('playwright');

const FPS = 30;
const [page_, out] = process.argv.slice(2);
const flutter = process.env.FLUTTER_ROOT;
if (!page_ || !out || !flutter) throw new Error('usage: FLUTTER_ROOT=... node make_clip.js page.html out.webp|out.mp4');

const icons = fs.readFileSync(path.join(flutter, 'packages/flutter/lib/src/material/icons.dart'), 'utf8');
const icon = name => String.fromCodePoint(parseInt(icons.match(new RegExp(`IconData ${name} = (?:const )?IconData\\(\\s*0x([0-9a-f]+)`))[1], 16));
const ICONS = { mic: icon('mic_rounded'), image: icon('image_outlined'), up: icon('arrow_upward_rounded'), reply: icon('reply_rounded'),
  play: icon('play_arrow_rounded'), pause: icon('pause_rounded'), close: icon('close'),
  handshake: icon('handshake_outlined'), block: icon('block_rounded'), gpp: icon('gpp_bad_outlined'), bell: icon('notifications_active_rounded'),
  globe: icon('public_rounded'), trophy: icon('emoji_events_rounded'), chart: icon('insights_rounded'), zoomOut: icon('zoom_out_rounded'), zoomIn: icon('zoom_in_rounded'),
  groups: icon('groups_rounded'), pin: icon('push_pin_rounded'), back: icon('arrow_back') };

// The WebP is encoded at 40 ms a frame, which has no rounding, and then retimed.
//
// Flutter shows a frame on the first screen refresh after the one before it has run
// out. A duration of exactly 33.3 ms just misses that refresh and plays at 20 fps, so
// each frame ends 5 ms early. That gives a true 30 fps at 60, 90 and 120 Hz.
const STEP = 40;
function setTiming(file, frames) {
  const b = fs.readFileSync(file);
  let shown = 0;
  for (let i = 12; i < b.length;) {
    const size = b.readUInt32LE(i + 4);
    if (b.toString('latin1', i, i + 4) === 'ANMF') {
      const n = b.readUIntLE(i + 20, 3) / STEP; // Identical frames are stored as one long one.
      shown += n;
      b.writeUIntLE(Math.round(n * 1000 / FPS) - 5, i + 20, 3);
    }
    i += 8 + size + (size & 1);
  }
  if (shown !== frames) throw new Error(`expected ${frames} frames, the file has ${shown}`);
  fs.writeFileSync(file, b);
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
  const frames = Math.round(FPS * await page.evaluate(() => LOOP));
  for (let i = 0; i < frames; i++) await shot(i / FPS, path.join(dir, String(i).padStart(4, '0') + '.png'));
  await browser.close();
  const webp = out.endsWith('.webp');
  const codec = webp
    ? ['-vf', 'scale=960:-1:flags=lanczos', '-c:v', 'libwebp_anim', '-quality', '80', '-compression_level', '6', '-loop', '0']
    : ['-vf', 'scale=out_color_matrix=bt709:out_range=tv,format=yuv420p', '-c:v', 'libx264', '-profile:v', 'main',
      '-preset', 'veryslow', '-tune', 'animation', '-crf', '21', '-colorspace', 'bt709', '-color_primaries', 'bt709',
      '-color_trc', 'bt709', '-movflags', '+faststart'];
  execFileSync('ffmpeg', ['-v', 'error', '-y', '-framerate', String(webp ? 1000 / STEP : FPS), '-i', path.join(dir, '%04d.png'), '-an', ...codec, path.resolve(out)],
    { stdio: 'inherit' });
  if (webp) setTiming(path.resolve(out), frames);
  fs.rmSync(dir, { recursive: true });
  console.log(`${out}: ${frames / FPS} s, ${Math.round(fs.statSync(out).size / 1024)} KB`);
})();
