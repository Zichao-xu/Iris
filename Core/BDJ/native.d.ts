/** What the player supplies (iris_bdj.c). Times are 90 kHz ticks, -1 for none. */
declare const native: {
  now(): number; wallClock(): number; log(line: string): void; asset(name: string): ArrayBuffer | null; syncWasm: boolean;
  paths(): string; size(path: string): number; read(path: string, offset: number, length: number): ArrayBuffer;
  titles(): string; playlist(id: number): string | null;
  selectTitle(t: number): number; selectPlaylist(p: number, item: number, mark: number, time: number): number;
  seek(item: number, mark: number, time: number): number; selectAngle(a: number): number; selectRate(r: number, why: number): number;
  tellTime(): number; readReg(psr: number, n: number): number; writeReg(psr: number, n: number, v: number, mask: number): number;
  uoMask(): string; setUoMask(bits: number): void; setKeyInterest(mask: number): void; soundEffect(id: number): number;
  virtualPackage(path: string | null, backup: number): number;
  graphic(w: number, h: number, argb: Int32Array | null, x0: number, y0: number, x1: number, y1: number): void;
};
