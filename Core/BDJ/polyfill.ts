// A bare JavaScript engine has no event loop, clock or abort signals. This is everything the Java machine misses.
const g = globalThis as any;
g.performance ??= { now: () => native.now() };
g.queueMicrotask ??= (fn: () => void) => void Promise.resolve().then(fn);
if (!g.AbortController) {
  class Signal {
    aborted = false; reason: unknown;
    private list: { fn: any; once: boolean }[] = [];
    addEventListener(_: string, fn: any, o?: any) { this.list.push({ fn, once: !!o?.once }); }
    removeEventListener(_: string, fn: any) { this.list = this.list.filter((l) => l.fn !== fn); }
    throwIfAborted() { if (this.aborted) throw this.reason; }
    fire(reason?: unknown) {
      if (this.aborted) return;
      this.aborted = true; this.reason = reason ?? new Error('aborted');
      for (const l of this.list.splice(0)) l.fn({ type: 'abort' });
    }
  }
  g.AbortController = class { signal = new Signal(); abort(r?: unknown) { this.signal.fire(r); } };
}
// WebAssembly.instantiate needs the host's run loop; compiling in place does not.
if (g.WebAssembly && native.syncWasm) {
  const W = g.WebAssembly;
  W.instantiate = async (source: any, imports: any) => {
    const module = source instanceof W.Module ? source : new W.Module(source);
    const instance = new W.Instance(module, imports ?? {});
    return source instanceof W.Module ? instance : { module, instance };
  };
  W.compile = async (b: any) => new W.Module(b);
}
if (!g.TextDecoder) {
  g.TextDecoder = class {
    private wide: number; private fatal: boolean;
    constructor(label = 'utf-8', o?: { fatal?: boolean }) { this.wide = /^utf-16be/i.test(label) ? 2 : /^utf-16/i.test(label) ? 1 : /^(iso-8859-1|latin1|ascii|us-ascii|windows-1252)$/i.test(label) ? 3 : 0; this.fatal = !!o?.fatal; }
    decode(v?: ArrayBuffer | ArrayBufferView) {
      const b = !v ? new Uint8Array() : ArrayBuffer.isView(v) ? new Uint8Array(v.buffer, v.byteOffset, v.byteLength) : new Uint8Array(v);
      const parts: string[] = []; let out: number[] = [];
      const put = (c: number) => { if (c > 0xffff) out.push(0xd800 + ((c - 0x10000) >> 10), 0xdc00 + ((c - 0x10000) & 1023)); else out.push(c); if (out.length > 4096) { parts.push(String.fromCharCode(...out)); out = []; } };
      const bad = () => { if (this.fatal) throw new TypeError('invalid UTF-8'); put(0xfffd); };
      if (this.wide === 3) for (const c of b) put(c);
      else if (this.wide) for (let i = 0; i + 1 < b.length; i += 2) put(this.wide === 2 ? (b[i] << 8) | b[i + 1] : b[i] | (b[i + 1] << 8));
      else for (let i = 0; i < b.length; ) {
        const c = b[i++], n = c < 0x80 ? 0 : c >= 0xc2 && c < 0xe0 ? 1 : c >= 0xe0 && c < 0xf0 ? 2 : c >= 0xf0 && c < 0xf5 ? 3 : -1;
        if (n < 0) { bad(); continue; }
        let v = n ? c & (0x3f >> n) : c, k = 0;
        while (k < n && (b[i + k] & 0xc0) === 0x80) v = (v << 6) | (b[i + k++] & 63);
        i += k;
        if (k < n) bad(); else put(v);
      }
      return parts.join('') + String.fromCharCode(...out);
    }
  };
}
if (!g.TextEncoder) g.TextEncoder = class { encode(s = '') { const u = unescape(encodeURIComponent(s)); return Uint8Array.from(u, (c) => c.charCodeAt(0)); } };
