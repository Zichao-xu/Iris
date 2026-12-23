// Runs a disc's Java menu in any JavaScript engine: Seikou's Java machine, with libbluray itself as the player.
import './polyfill';
import { BdjRuntime } from '@seikou/bdj/runtime';
import type { BdjHost } from '@seikou/bdj/host';
import { registerClassLibraryIntrinsics } from '@seikou/bdj-classlib/intrinsics';
import { loadFreeType } from '@seikou/engine/fonts/freetype';

// ---- timers, driven by pump() ----
const timers = new Map<number, { at: number; fn: () => void }>();
let nextTimer = 1;
const setTimer = (ms: number, fn: () => void) => {
  const id = nextTimer++;
  timers.set(id, { at: native.now() + ms, fn });
  return () => void timers.delete(id);
};

// The Java machine asks in upper case; the source keeps the names it has.
const real = new Map(native.paths().split('\n').filter(Boolean).map((p) => [p.toUpperCase(), p]));
const paths = [...real.keys()];
const sizes = new Map<string, number>();
const size = (p: string) => { let s = sizes.get(p); if (s === undefined) sizes.set(p, (s = native.size(real.get(p) ?? p))); return s; };
const disc = {
  paths: () => paths,
  exists: (p: string) => real.has(p),
  size,
  list: (d: string) => {
    const root = d ? d.replace(/\/?$/, '/') : '';
    return paths.filter((p) => p.startsWith(root) && !p.slice(root.length).includes('/')).map((p) => p.slice(root.length)).sort();
  },
  read: async (p: string, offset: number, length: number) => new Uint8Array(native.read(real.get(p) ?? p, offset, length)),
};

const big = (o: any, keys: string[]) => { for (const k of keys) o[k] = BigInt(o[k]); return o; };
const host: BdjHost = {
  selectTitle: (t) => native.selectTitle(t),
  selectPlaylist: (p, i, m, t) => native.selectPlaylist(p, i, m, Number(t)),
  seek: (i, m, t) => BigInt(native.seek(i, m, Number(t))),
  selectAngle: (a) => native.selectAngle(a),
  selectRate: (r, why) => native.selectRate(r, why),
  tellTime: () => BigInt(native.tellTime()),
  mediaTime: () => BigInt(native.tellTime()),
  readReg: (psr, n) => native.readReg(Number(psr), n) | 0,
  writeReg: (psr, n, v, mask) => native.writeReg(Number(psr), n, v, mask),
  getUOMask: () => BigInt(native.uoMask()),
  setUOMask: (menu, title) => native.setUoMask((menu ? 1 : 0) | (title ? 2 : 0)),
  setKeyInterest: (m) => native.setKeyInterest(m),
  soundEffect: (id) => native.soundEffect(id),
  getTitleInfos: () => JSON.parse(native.titles()),
  getPlaylistInfo: (id) => {
    const text = native.playlist(id);
    if (!text) return null;
    const p = big(JSON.parse(text), ['durationTicks']);
    for (const m of p.marks) big(m, ['startTicks']);
    for (const c of p.clips) big(c, ['inTicks', 'outTicks']);
    return p;
  },
  getAacsData: () => null,
  setVirtualPackage: (path, backup) => native.virtualPackage(path, Number(backup)),
  updateGraphic: (w, h, argb, x0, y0, x1, y1) => native.graphic(w, h, argb, x0, y0, x1, y1),
  log: () => undefined, // the runtime's log has it too
};

const asset = (name: string) => {
  const bytes = native.asset(name);
  if (!bytes) throw new Error("Missing runtime resource: " + name);
  return new Uint8Array(bytes);
};
let rt: BdjRuntime | null = null;
const waiting: [number, number][] = [];
let stopped = false;
(globalThis as any).bdj = {
  open(discId: string) {
    const t0 = native.now();
    rt = new BdjRuntime({
      disc, discId,
      classLibrary: { rt: asset('rt-bdj.jar'), libbluray: asset('libbluray-j2se.jar'), libblurayAwt: asset('libbluray-awt-j2se.jar') },
      host: () => host,
      nowMs: () => native.wallClock(),
      setTimer,
      yieldTask: () => new Promise<void>((r) => void setTimer(0, r)),
      extraIntrinsics: registerClassLibraryIntrinsics,
      log: (l) => native.log(l),
      fonts: { loadFreeType: () => loadFreeType(asset('freetype.wasm')), loadDefaultFont: async () => asset('default-font.ttf') },
    });
    const fail = (e: any) => { native.log(`FAILED ${e?.message ?? e} ${e?.stack ?? ''}`); stopped = true; };
    rt.boot().then(async () => {
      native.log(`BOOTED ${Math.round(native.now() - t0)} ms`);
      for (const [ev, p] of waiting.splice(0)) rt!.processEvent(ev, p);
      booted = true;
      while (!stopped) {
        await rt!.run({ signal: (driving = new AbortController()).signal });
        if (!dirty) await new Promise<void>((r) => { wake = r; });
        dirty = false;
      }
    }).catch(fail);
  },
  event(ev: number, param: number) {
    if (!booted) { waiting.push([ev, param]); return; }
    try { rt!.processEvent(ev, param); } catch (e: any) { native.log(`event ${ev}: ${e.message}`); }
    dirty = true;          // Java may be asleep on a timer of its own, or have nothing left to do
    driving?.abort();
    wake?.();
    wake = null;
  },
  /** Runs what is due. What it starts goes on once this has returned, so next() is a call of its own. */
  pump() {
    const now = native.now();
    for (const [id, t] of [...timers]) if (t.at <= now && timers.delete(id)) t.fn();
  },
  /** The milliseconds until pump has work, -1 for none. */
  next(): number {
    const now = native.now();
    let next = -1;
    for (const t of timers.values()) { const d = Math.max(0, t.at - now); if (next < 0 || d < next) next = d; }
    return next;
  },
  close() { rt?.stop(2000).catch(() => undefined).then(() => { stopped = true; }); },
  closed: () => stopped,
};
let booted = false, dirty = false;
let wake: (() => void) | null = null, driving: AbortController | null = null;
