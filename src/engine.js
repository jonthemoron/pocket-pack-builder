"use strict";
/* Builds the packs. Runs in the page (to look at files) and in a worker (to build). DATA comes from build_page.py. */
const Engine = (DATA => {
  class BuildError extends Error {}
  const fail = text => { throw new BuildError(text); };
  const text = new TextEncoder();
  const latin = (b, from, to) => { let s = ""; for (let i = from; i < to; i++) s += String.fromCharCode(b[i]); return s; };
  const comma = n => String(n).replace(/\B(?=(\d{3})+$)/g, ",");
  const same = (a, b) => { if (a.length !== b.length) return false; for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false; return true; };
  const constant = b => { for (let i = 1; i < b.length; i++) if (b[i] !== b[0]) return false; return true; };

  function has(b, mark) {
    const first = mark.charCodeAt(0), n = mark.length;
    for (let i = b.indexOf(first); i >= 0; i = b.indexOf(first, i + 1)) {
      let k = 1;
      while (k < n && b[i + k] === mark.charCodeAt(k)) k++;
      if (k === n) return true;
    }
    return false;
  }

  function toBase64(b) {
    let s = "";
    for (let i = 0; i < b.length; i += 0x3000) s += btoa(String.fromCharCode.apply(null, b.subarray(i, i + 0x3000)));
    return s;
  }
  function fromBase64(s) {
    const t = atob(s), b = new Uint8Array(t.length);
    for (let i = 0; i < t.length; i++) b[i] = t.charCodeAt(i);
    return b;
  }

  function sha1(b) {
    const h = new Int32Array([0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]), w = new Int32Array(80);
    const whole = b.length & ~63, tail = new Uint8Array(b.length - whole > 55 ? 128 : 64);
    tail.set(b.subarray(whole)); tail[b.length - whole] = 128;
    const v = new DataView(tail.buffer);
    v.setUint32(tail.length - 8, Math.floor(b.length / 0x20000000)); v.setUint32(tail.length - 4, b.length << 3);
    const run = (d, end) => {
      for (let at = 0; at < end; at += 64) {
        for (let i = 0; i < 16; i++) { const p = at + i * 4; w[i] = d[p] << 24 | d[p + 1] << 16 | d[p + 2] << 8 | d[p + 3]; }
        for (let i = 16; i < 80; i++) { const x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]; w[i] = x << 1 | x >>> 31; }
        let [a, c, e, f, g] = h;
        for (let i = 0; i < 80; i++) {
          const m = i < 20 ? (c & e | ~c & f) + 0x5A827999 : i < 40 ? (c ^ e ^ f) + 0x6ED9EBA1
            : i < 60 ? (c & e | c & f | e & f) + 0x8F1BBCDC : (c ^ e ^ f) + 0xCA62C1D6;
          const t = (a << 5 | a >>> 27) + m + g + w[i] | 0;
          g = f; f = e; e = c << 30 | c >>> 2; c = a; a = t;
        }
        h[0] += a; h[1] += c; h[2] += e; h[3] += f; h[4] += g;
      }
    };
    run(b, whole); run(tail, tail.length);
    return [...h].map(x => (x >>> 0).toString(16).padStart(8, "0")).join("");
  }

  // ------------------------------------------------------------ zip files
  const CRC = new Int32Array(256).map((_, i) => { for (let k = 0; k < 8; k++) i = i & 1 ? i >>> 1 ^ 0xEDB88320 : i >>> 1; return i; });
  const crc32 = b => { let c = -1; for (let i = 0; i < b.length; i++) c = CRC[(c ^ b[i]) & 255] ^ c >>> 8; return ~c >>> 0; };
  const through = async (b, stream) => new Uint8Array(await new Response(new Blob([b]).stream().pipeThrough(stream)).arrayBuffer());

  /** The entries of a zip file, still packed. */
  function unzip(b) {
    const v = new DataView(b.buffer, b.byteOffset, b.length);
    let end = b.length - 22;
    while (end >= 0 && end > b.length - 66000 && v.getUint32(end, true) !== 0x06054b50) end--;
    if (end < 0 || v.getUint32(end, true) !== 0x06054b50) fail("This zip file is damaged.");
    const out = [];
    try {
      for (let n = v.getUint16(end + 10, true), p = v.getUint32(end + 16, true); n > 0; n--) {
        const size = v.getUint32(p + 20, true), nameLength = v.getUint16(p + 28, true), local = v.getUint32(p + 42, true);
        const from = local + 30 + v.getUint16(local + 26, true) + v.getUint16(local + 28, true);
        out.push({ name: new TextDecoder().decode(b.subarray(p + 46, p + 46 + nameLength)), method: v.getUint16(p + 10, true),
          locked: v.getUint16(p + 8, true) & 1, crc: v.getUint32(p + 16, true), size: v.getUint32(p + 24, true), data: b.subarray(from, from + size) });
        p += 46 + nameLength + v.getUint16(p + 30, true) + v.getUint16(p + 32, true);
      }
    } catch (e) { fail("This zip file is damaged."); }
    return out;
  }
  async function unpack(e) {
    if (e.locked) fail("This zip file has a password. Unpack it first.");
    if (e.method === 0) return e.data;
    if (e.method !== 8 || typeof DecompressionStream === "undefined") fail("This zip file can't be read here. Unpack it first and use the file inside.");
    try { return await through(e.data, new DecompressionStream("deflate-raw")); } catch (x) { return fail("This zip file is damaged."); }
  }
  async function pack(name, data) {
    const e = { name, method: 0, crc: crc32(data), size: data.length, data };
    if (typeof CompressionStream !== "undefined" && data.length > 100) {
      const small = await through(data, new CompressionStream("deflate-raw"));
      if (small.length < data.length) { e.method = 8; e.data = small; }
    }
    return e;
  }
  function zip(entries) {
    if (entries.length > 65000) fail("These games have too many sounds for one pack. Put fewer games into it.");
    const d = new Date(), time = d.getHours() << 11 | d.getMinutes() << 5 | d.getSeconds() >> 1;
    const date = Math.max(0, d.getFullYear() - 1980) << 9 | d.getMonth() + 1 << 5 | d.getDate();
    const parts = [], list = [];
    let at = 0;
    for (const e of entries) {
      const name = text.encode(e.name), head = new Uint8Array(30 + name.length), c = new Uint8Array(46 + name.length);
      const h = new DataView(head.buffer), v = new DataView(c.buffer);
      h.setUint32(0, 0x04034b50, true); v.setUint32(0, 0x02014b50, true); v.setUint16(4, 20, true);
      for (const [w, o] of [[h, 4], [v, 6]]) {
        w.setUint16(o, 20, true); w.setUint16(o + 2, 0x800, true); w.setUint16(o + 4, e.method, true);
        w.setUint16(o + 6, time, true); w.setUint16(o + 8, date, true); w.setUint32(o + 10, e.crc, true);
        w.setUint32(o + 14, e.data.length, true); w.setUint32(o + 18, e.size, true); w.setUint16(o + 22, name.length, true);
      }
      v.setUint32(42, at, true); head.set(name, 30); c.set(name, 46);
      parts.push(head, e.data); list.push(c);
      at += head.length + e.data.length;
    }
    const size = list.reduce((n, c) => n + c.length, 0), end = new DataView(new ArrayBuffer(22));
    end.setUint32(0, 0x06054b50, true); end.setUint16(8, list.length, true); end.setUint16(10, list.length, true);
    end.setUint32(12, size, true); end.setUint32(16, at, true);
    return new Blob([...parts, ...list, end.buffer], { type: "application/zip" });
  }

  // ------------------------------------------------------------ games
  const MAPPERS = { 0: 0, 8: 0, 9: 0, 1: 1, 2: 1, 3: 1, 5: 2, 6: 2, 15: 3, 16: 3, 17: 3, 18: 3, 19: 3, 25: 5, 26: 5, 27: 5, 28: 5, 29: 5, 30: 5 };
  const RAM = { 1: 0x800, 2: 0x2000, 3: 0x8000, 4: 0x20000, 5: 0x10000 };
  const SAVES = [["FLASH1M_V", "flash128"], ["FLASH512_V", "flash64"], ["FLASH_V", "flash64"], ["EEPROM_V", "eeprom"], ["SRAM_V", "sram"], ["SRAM_F_V", "sram"]];
  const SIZES = { sram: 0x8000, flash64: 0x10000, flash128: 0x20000, eeprom: 0x2000 };
  const titleOf = (b, from, to) => latin(b.map(c => c >= 32 && c < 127 ? c : 32).subarray(from, to), 0, to - from).trim() || "GAME";

  /** What kind of game this is, or null. */
  function identify(rom) {
    if (rom.length >= 0xC0 && rom[0xB2] === 0x96) {
      let sum = 0x19;
      for (let i = 0xA0; i < 0xBD; i++) sum += rom[i];
      if (rom[0xBD] === (-sum & 255)) {
        if (rom.length > 0x2000000) fail("This file is larger than 32 MB, the most a cartridge can hold.");
        const found = SAVES.find(([mark]) => has(rom, mark));
        return { system: "gba", title: titleOf(rom.slice(0, 0xC0), 0xA0, 0xAC), save: found ? found[1] : "sram", saves: !!found,
          clock: has(rom, "SIIRTC_V"), samples: has(rom, "Smsh") ? findSamples(rom).length : 0 };
      }
    }
    if (rom.length >= 0x8000) {
      let sum = 0;
      for (let i = 0x134; i < 0x14D; i++) sum = sum - rom[i] - 1 & 255;
      if (sum === rom[0x14D]) {
        const color = rom[0x143] > 127, kind = rom[0x147];
        if (!(kind in MAPPERS)) fail(`This cartridge type (0x${kind.toString(16).toUpperCase().padStart(2, "0")}) isn't supported.`);
        const mapper = MAPPERS[kind], ram = RAM[rom[0x149]] || 0;
        return { system: "gb", title: titleOf(rom.slice(0, 0x150), 0x134, color ? 0x13F : 0x143), mapper, ram, color,
          clock: kind === 15 || kind === 16, saves: [3, 6, 9, 15, 16, 19, 27, 30].includes(kind) };
      }
    }
    return null;
  }

  /** The first part of a save file, if the rest is only filler, a copy or a short note from another emulator. */
  function fit(save, size) {
    const rest = save.subarray(size);
    let ok = save.length >= size;
    if (ok && rest.length > 64 && !constant(rest)) for (let i = 0; i < rest.length && ok; i++) ok = rest[i] === save[i % size];
    if (!ok) fail(`This save file doesn't fit the game. The game saves ${comma(size)} bytes, the file has ${comma(save.length)}. Use the game's own save (.sav or .srm), not a save state.`);
    if (constant(save.subarray(0, size))) fail("This save file is empty.");
    return save.slice(0, size);
  }

  /** Other emulators put the clock behind the save. Returns it as the pack stores it ("base held carry"), or null. */
  function readClock(note, now) {
    if (note.length !== 44 && note.length !== 48) return null;
    const [sec, minute, hour, day, high] = [0, 4, 8, 12, 16].map(i => note[i]);
    let at = 0;
    for (let i = note.length - 1; i >= 40; i--) at = at * 256 + note[i];
    if (!(at > 0 && at <= now + 86400)) at = now;       // no usable time: carry on from now
    const seconds = ((day + (high & 1) * 256) * 24 + hour % 32) * 3600 + minute % 64 * 60 + sec % 64;
    return `${at - seconds} ${high & 64 ? seconds : ""} ${high >> 7}`;
  }

  /** Checks a save file against a game. Returns {start, clock, note}. */
  function readSave(game, file, now = Math.floor(Date.now() / 1000)) {
    if (game.system === "gba") {
      const start = latin(file, 0, Math.min(32, file.length));
      if (start.startsWith("ADVSAVEG") || start.includes("SharkPortSave")) fail("This save file is from a cheat device. Convert it to a .sav file first.");
      if (game.save === "eeprom") {
        if (file.length === 0x22000) file = file.subarray(0x20000);     // some RetroArch cores put both kinds of save chip into one file
        if (file.length >= 512 && file.length <= 576) return { start: fit(file, 512) };
      }
      return { start: fit(file, SIZES[game.save]) };
    }
    const size = game.mapper === 2 ? 512 : game.ram;
    if (!size) fail("This game has no save memory, so it can't use a save file.");
    let start = fit(file, size);
    if (game.mapper === 2) start = start.map(b => b & 15);              // this chip keeps only 4 bits of each byte
    const clock = game.clock ? readClock(file.subarray(size), now) : null;
    return { start, clock, note: game.clock && !clock ? "This save has no clock in it, so you may have to set the time in the game again." : "" };
  }

  // ------------------------------------------------------------ Nintendo's music engine: finding its instruments
  function findSamples(rom) {
    const v = new DataView(rom.buffer, rom.byteOffset, rom.length), seen = new Set(), out = [];
    for (let at = 0; at + 8 <= rom.length; at += 4) {
      const bank = rom[at + 7], kind = rom[at];
      if (bank !== 8 && bank !== 9 || kind !== 0 && kind !== 8 && kind !== 16 && kind !== 24 || rom[at + 1] > 127) continue;
      const p = v.getUint32(at + 4, true) - 0x08000000;
      if (p % 4 || p + 16 > rom.length || seen.has(p)) continue;
      seen.add(p);
      const status = v.getUint16(p + 2, true), freq = v.getUint32(p + 4, true), loop = v.getUint32(p + 8, true), size = v.getUint32(p + 12, true);
      if (v.getUint16(p, true) || status && status !== 0x4000 || freq < 2048000 || freq > 49152000 || size < 16 || size > 0x400000
        || loop > size || p + 16 + size > rom.length) continue;
      out.push({ at: p, rate: freq / 1024, loops: status === 0x4000, loop, size });
    }
    return out.sort((a, b) => a.at - b.at);
  }

  // ------------------------------------------------------------ a plain Ogg Vorbis encoder (see vorbis.py)
  const N = 256, HALF = 128, K = 127, PART = 16, { floor: FLOOR, codes: CODES } = DATA.vorbis;
  const COMMENT = fromBase64(DATA.vorbis.comment), SETUP = fromBase64(DATA.vorbis.setup);
  const WINDOW = Float64Array.from({ length: N }, (_, n) => Math.sin(Math.PI / 2 * Math.sin((n + 0.5) / N * Math.PI) ** 2));
  const Q = 64, PRE_R = new Float64Array(Q), PRE_I = new Float64Array(Q), ROOT_R = new Float64Array(32), ROOT_I = new Float64Array(32), TURN = new Uint8Array(Q);
  for (let k = 0; k < Q; k++) {
    PRE_R[k] = Math.cos(2 * Math.PI * (k + 1 / 8) / N); PRE_I[k] = -Math.sin(2 * Math.PI * (k + 1 / 8) / N);
    for (let b = 0; b < 6; b++) if (k >> b & 1) TURN[k] |= 32 >> b;
    if (k < 32) { ROOT_R[k] = Math.cos(2 * Math.PI * k / Q); ROOT_I[k] = -Math.sin(2 * Math.PI * k / Q); }
  }
  const zr = new Float64Array(Q), zi = new Float64Array(Q), fold = new Float64Array(HALF), coef = new Float64Array(HALF), frame = new Float64Array(N), q = new Int32Array(HALF);
  function mdct(x) {
    for (let i = 0; i < Q; i++) { fold[i] = -x[3 * Q + i] - x[3 * Q - 1 - i]; fold[Q + i] = x[i] - x[HALF - 1 - i]; }
    for (let k = 0; k < Q; k++) {
      const a = fold[2 * k], b = fold[HALF - 1 - 2 * k], t = TURN[k];
      zr[t] = a * PRE_R[k] - b * PRE_I[k]; zi[t] = a * PRE_I[k] + b * PRE_R[k];
    }
    for (let half = 1; half < Q; half *= 2) for (let s = 0; s < Q; s += 2 * half) for (let k = 0; k < half; k++) {
      const w = k * 32 / half, a = s + k, b = a + half, r = zr[b] * ROOT_R[w] - zi[b] * ROOT_I[w], i = zr[b] * ROOT_I[w] + zi[b] * ROOT_R[w];
      zr[b] = zr[a] - r; zi[b] = zi[a] - i; zr[a] += r; zi[a] += i;
    }
    for (let k = 0; k < Q; k++) {
      coef[2 * k] = (zr[k] * PRE_R[k] - zi[k] * PRE_I[k]) * 4 / N;
      coef[HALF - 1 - 2 * k] = -(zr[k] * PRE_I[k] + zi[k] * PRE_R[k]) * 4 / N;
    }
  }
  const even = v => { const f = Math.floor(v), d = v - f; return d < 0.5 ? f : d > 0.5 ? f + 1 : f % 2 ? f + 1 : f; };    // rounds like Python

  function encode(x) {
    const length = x.length, blocks = Math.floor((length + HALF - 1) / HALF) + 1, packets = [];
    for (let block = 0; block < blocks; block++) {
      let top = 0;
      for (let i = 0; i < N; i++) {
        const p = (block - 1) * HALF + i, v = p >= 0 && p < length ? Math.max(-1, Math.min(1, x[p])) : 0;
        top = Math.max(top, Math.abs(v)); frame[i] = v * WINDOW[i];
      }
      const bytes = [];
      let acc = 0, n = 0;
      const put = (v, count) => {
        while (count > 0) {
          const t = Math.min(16, count);
          acc |= (v & (1 << t) - 1) << n; n += t;
          while (n >= 8) { bytes.push(acc & 255); acc >>>= 8; n -= 8; }
          v = v >>> t; count -= t;
        }
      };
      put(0, 1);                                        // an audio packet
      let used = false, y = 0;
      if (top >= 1e-5) {
        mdct(frame);
        let peak = 0;
        for (const c of coef) peak = Math.max(peak, Math.abs(c));
        while (y < 255 && FLOOR[y] * K < peak) y++;
        for (let i = 0; i < HALF; i++) { q[i] = Math.max(-K, Math.min(K, even(coef[i] / FLOOR[y]))); used ||= q[i] !== 0; }
      }
      put(used ? 1 : 0, 1);
      if (used) {
        put(y, 8); put(y, 8);
        for (let p = 0; p < HALF; p += PART) {
          let any = 0;
          for (let i = 0; i < PART; i++) any |= q[p + i];
          put(any ? 1 : 0, 1);
          if (any) for (let i = 0; i < PART; i++) put(CODES[q[p + i] + K][0], CODES[q[p + i] + K][1]);
        }
      }
      if (n) bytes.push(acc & 255);
      packets.push(bytes);
    }
    return { packets, length };
  }

  const OGG = new Int32Array(256).map((_, i) => { let r = i << 24; for (let k = 0; k < 8; k++) r = r < 0 ? r << 1 ^ 0x04C11DB7 : r << 1; return r; });
  function ogg({ packets, length }, rate) {
    const pages = [];
    const page = (list, granule, flags) => {
      const segments = [];
      let size = 0;
      for (const p of list) { let n = p.length; size += n; for (; n >= 255; n -= 255) segments.push(255); segments.push(n); }
      const b = new Uint8Array(27 + segments.length + size), v = new DataView(b.buffer);
      b.set([79, 103, 103, 83, 0, flags]); v.setUint32(6, granule, true); v.setUint32(14, 0x504B, true); v.setUint32(18, pages.length, true);
      b[26] = segments.length; b.set(segments, 27);
      let at = 27 + segments.length, c = 0;
      for (const p of list) { b.set(p, at); at += p.length; }
      for (let i = 0; i < b.length; i++) c = c << 8 ^ OGG[c >>> 24 ^ b[i]];
      v.setInt32(22, c, true);
      pages.push(b);
    };
    const ident = new Uint8Array(30);
    ident.set([1, 118, 111, 114, 98, 105, 115]); ident[11] = 1; ident[28] = 0x88; ident[29] = 1;
    new DataView(ident.buffer).setUint32(12, rate, true);
    page([ident], 0, 2); page([COMMENT, SETUP], 0, 0);
    let list = [], size = 0, segments = 0;
    packets.forEach((p, i) => {
      list.push(p); size += p.length; segments += Math.floor(p.length / 255) + 1;
      const last = i === packets.length - 1, next = last ? 0 : Math.floor(packets[i + 1].length / 255) + 1;
      if (size > 4000 || segments + next > 255 || last) { page(list, last ? length : Math.min(length, i * HALF), last ? 4 : 0); list = []; size = segments = 0; }
    });
    const out = new Uint8Array(pages.reduce((n, p) => n + p.length, 0));
    let at = 0;
    for (const p of pages) { out.set(p, at); at += p.length; }
    return out;
  }

  // ------------------------------------------------------------ instruments as Minecraft sounds (see samples.py)
  const VERSIONS = [0.25, 1, 4];
  function fade(x, rate, start, end) {
    const n = x.length, a = Math.max(1, Math.trunc(start * rate)), b = Math.max(1, Math.trunc(end * rate));
    for (let i = 0; i < Math.min(a, n); i++) x[i] *= Math.sin(1.5707963 * (i + 0.5) / a);
    for (let i = 0; i < Math.min(b, n); i++) x[n - 1 - i] *= Math.sin(1.5707963 * (i + 0.5) / b);
    return x;
  }
  function* clips(s, x) {
    if (!s.loops) { yield ["h", fade(x, s.rate, 0.0005, 0.003), null]; return; }
    const loop = x.slice(s.loop), n = loop.length;
    if (!n) { yield ["h", fade(x, s.rate, 0.0005, 0.003), null]; return; }
    const head = new Float64Array(s.loop + Math.trunc(0.04 * s.rate));
    head.set(x.subarray(0, s.loop));
    for (let i = s.loop; i < head.length; i++) head[i] = loop[(i - s.loop) % n];
    yield ["h", fade(head, s.rate, 0.0005, 0.025), null];
    for (let v = 0; v < 3; v++) {
      const rate = s.rate * VERSIONS[v], hop = Math.max(1, Math.trunc(0.05 * s.rate * VERSIONS[v] + 0.5)), length = Math.max(2, Math.trunc(0.1 * s.rate * VERSIONS[v] + 0.5));
      for (let k = 0; k < (n <= hop ? 1 : Math.ceil(n / hop)); k++)
        yield [`p${k}_${v}`, fade(Float64Array.from({ length }, (_, i) => loop[(k * hop + i) % n]), rate, 0.02, 0.02), v];
    }
  }
  const number = v => Number.isInteger(v) ? v + ".0" : String(v);

  function makeSounds(rom, game, put, events, progress) {
    const list = findSamples(rom), lines = [], total = list.reduce((n, s) => n + s.size + 4000, 0);
    let done = 0;
    list.forEach((s, i) => {
      const raw = new Int8Array(rom.buffer, rom.byteOffset + s.at + 16, s.size), x = Float64Array.from(raw, v => v / 128);
      for (const [name, steps, only] of clips(s, x)) {
        const data = encode(steps);
        for (let v = 0; v < 3; v++) {
          if (only !== null && only !== v) continue;
          const key = only === null ? `${name}_${v}` : name, file = `pocketadvance/g${game}/${i}${key}`;
          put(`assets/minecraft/sounds/${file}.ogg`, ogg(data, Math.max(1, even(s.rate * VERSIONS[v]))));
          events[`pocketadvance.g${game}.${i}${key}`] = { sounds: [{ name: file, preload: true }] };
        }
      }
      lines.push(`    [0x${(0x08000000 + s.at).toString(16).padStart(8, "0")}] = { n = ${i}, rate = ${number(s.rate)}, size = ${s.size}${s.loops ? `, loop = ${s.loop}` : ""} },`);
      progress((done += s.size + 4000) / total);
    });
    return "{\n" + lines.join("\n") + "\n}";
  }

  // ------------------------------------------------------------ packs
  const LIMIT = { gba: 4, gb: 8 }, LABEL = { gba: "Pocket Advance", gb: "Pocket Console" };
  const packName = (system, titles) => `${LABEL[system]} - ${titles.map(t => t.replace(/[^A-Za-z0-9 _-]/g, "").trim() || "GAME").join(" + ")}`;
  const template = system => unzip(fromBase64(DATA.packs[system]));

  function gbScript(rom, g, n) {
    let size = 0x8000;
    while (size < rom.length) size *= 2;
    const full = new Uint8Array(size).fill(255);
    full.set(rom);
    const rows = b => { const out = []; for (let i = 0; i < b.length; i += 0x4000) out.push(`"${toBase64(b.subarray(i, i + 0x4000))}",`); return out; };
    const lines = [`shared.pocketboy_roms[${n}] = {`, `    id = "${sha1(full).slice(0, 16)}",`, `    core = "${DATA.core}",`, `    mapper = ${g.mapper},`,
      `    ramSize = ${g.ram},`, `    color = ${g.color},`, `    clock = ${g.clock},`];
    if (g.start) lines.push(`    start = "${sha1(g.start).slice(0, 8)}",`, "    startSave = {", ...rows(g.start), "    },");
    if (g.startClock) lines.push(`    startClock = "${g.startClock}",`);
    return [...lines, "    banks = {", ...rows(full), "}}", ""].join("\n");
  }

  /** games: [{rom, save}] with the bytes of each. progress(part from 0 to 1, what is being done). Returns the zip as a Blob. */
  async function build(system, games, progress = () => {}, now) {
    if (!games.length || games.length > LIMIT[system]) fail(`A pack holds 1 to ${LIMIT[system]} games.`);
    const files = [], put = (name, data) => files.push([name, typeof data === "string" ? text.encode(data) : data]);
    let entries = template(system);
    const info = games.map(({ rom, save }, i) => {
      const g = identify(rom);
      if (!g || g.system !== system) fail("This is not a game for this pack, or the file is damaged.");
      if (games.some((o, k) => k < i && same(o.rom, rom))) fail(`${g.title} is in the list twice.`);
      if (save) { const s = readSave(g, save, now); g.start = s.start; g.startClock = s.clock; }
      return g;
    });
    if (system === "gb") {
      put("assets/pocketboy/holdmyitems/rom.lua", ["shared.pocketboy_roms = {}", ...games.map((g, i) => gbScript(g.rom, info[i], i + 1)), "shared.pocketboy_rom = shared.pocketboy_roms[1]\n"].join("\n"));
    } else {
      const dir = "assets/pocketadvance/holdmyitems/", tables = [], roms = [], at = entries.findIndex(e => e.name === "assets/minecraft/sounds.json");
      const events = JSON.parse(new TextDecoder().decode(await unpack(entries[at])));
      entries.splice(at, 1);
      games.forEach(({ rom }, i) => {
        const g = info[i], n = i + 1, tag = i ? n : "";
        roms.push(`    { id = "${sha1(rom).slice(0, 16)}", size = ${rom.length}, file = "game${tag}.gba", save = "${g.save}", clock = ${g.clock}`
          + (g.start ? `, start = "${sha1(g.start).slice(0, 8)}", startFile = "start${tag}.sav"` : "") + " },");
        put(`${dir}game${tag}.gba`, rom);
        if (g.start) put(`${dir}start${tag}.sav`, g.start);
        if (g.samples) tables.push(`[${n}] = ${makeSounds(rom, n, put, events, p => progress((i + p) / games.length * 0.7, "sound"))},`);
      });
      put(dir + "rom.lua", `shared.pocketadvance_roms = {\n${roms.join("\n")}\n}\nshared.pocketadvance_rom = shared.pocketadvance_roms[1]\nshared.pocketadvance_samples = {\n${tables.join("\n")}\n}\n`);
      put("assets/minecraft/sounds.json", JSON.stringify(events, null, 1) + "\n");
    }
    const base = system === "gba" ? 0.7 : 0, sum = files.reduce((n, f) => n + f[1].length + 2000, 0);
    let done = 0;
    for (let i = 0; i < files.length; i += 32) {
      entries.push(...await Promise.all(files.slice(i, i + 32).map(([name, data]) => pack(name, data))));
      for (const f of files.slice(i, i + 32)) done += f[1].length + 2000;
      progress(base + (1 - base) * done / sum, "pack");
    }
    return zip(entries);
  }

  // ------------------------------------------------------------ getting saves back out
  function clockNote(state, now) {
    const m = /^(-?\d+) (-?\d*) ([01])$/.exec(state);
    if (!m) return new Uint8Array();
    const seconds = Math.max(0, m[2] ? Number(m[2]) : now - Number(m[1])), days = Math.floor(seconds / 86400);
    const high = days >> 8 & 1 | (m[2] ? 64 : 0) | (m[3] === "1" || days > 511 ? 128 : 0), v = new DataView(new ArrayBuffer(48));
    const registers = [seconds % 60, Math.floor(seconds / 60) % 60, Math.floor(seconds / 3600) % 24, days & 255, high];
    [...registers, ...registers].forEach((r, i) => v.setUint32(i * 4, r, true));
    v.setUint32(40, now, true); v.setUint32(44, Math.floor(now / 2 ** 32), true);
    return new Uint8Array(v.buffer);
  }
  function exportSaves(file, now = Math.floor(Date.now() / 1000)) {
    let options = null;
    try { options = JSON.parse(new TextDecoder().decode(file)); } catch (e) { /* said below */ }
    if (!options || typeof options !== "object" || Array.isArray(options)) fail("This is not the options file. Use holdmyitems_options.json from the config folder of your Minecraft profile.");
    const data = key => { try { const d = options[key].data; return typeof d === "string" ? fromBase64(d) : null; } catch (e) { return null; } };
    const saves = [];
    for (const key of Object.keys(options)) {
      const m = /^(.+):save\.([0-9a-f]{16})$/.exec(key);
      let save = m && data(key);
      if (!save || !save.length) continue;
      const clock = data(`${m[1]}:clock.${m[2]}`);
      if (clock && clock.length) { const note = clockNote(latin(clock, 0, clock.length), now), b = new Uint8Array(save.length + note.length); b.set(save); b.set(note, save.length); save = b; }
      else if (save.length % 512 === 16) save = save.slice(0, -16);     // mGBA's own note about the clock chip
      const name = m[1].replace(/^pocket_(console|advance)_+(?=.)/, "").replace(/[^\p{L}\p{N}_-]+|_+/gu, " ").trim().toUpperCase() || "GAME";
      saves.push({ name, save });
    }
    if (!saves.length) fail("There are no saves of Pocket Console or Pocket Advance in this file. Save inside the game first and wait a few seconds.");
    return saves;
  }

  return { BuildError, identify, readSave, build, exportSaves, unzip, unpack, packName, same, fromBase64, LIMIT, LABEL };
})(PACK_DATA);
