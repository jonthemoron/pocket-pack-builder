"""Writes sound files that Minecraft can play (Ogg Vorbis, one channel) with nothing but Python.

It is a very plain encoder: every block is 256 samples, each block gets one loudness (the "floor") and the sound inside
it is rounded to steps of that loudness. That keeps the rounding noise about 38 dB below the sound, close to
what the 8-bit samples of a Game Boy Advance have anyway.

    data = encode(samples)            # samples: floats from -1 to 1
    ogg(data, rate)                   # the file; the same data can be written with different rates
"""
import cmath
import heapq
import math
import struct
import zlib

N = 256                     # samples in a block
HALF = N // 2
K = 127                      # rounded values go from -K to K
PART = 16                   # coefficients per partition of the residue


# ---------------------------------------------------------------- bits
class Bits:
    """Packs bits the Vorbis way: the lowest bit first."""
    def __init__(self):
        self.out, self.acc, self.n = bytearray(), 0, 0

    def put(self, value, count):
        self.acc |= (value & ((1 << count) - 1)) << self.n
        self.n += count
        while self.n >= 8:
            self.out.append(self.acc & 255)
            self.acc >>= 8
            self.n -= 8

    def done(self):
        if self.n:
            self.out.append(self.acc & 255)
        self.acc = self.n = 0
        return bytes(self.out)


def ilog(v):
    n = 0
    while v > 0:
        n, v = n + 1, v >> 1
    return n


def vorbis_float(v):
    """The 32-bit float of the Vorbis setup header."""
    if v == 0:
        return 0
    sign = 0x80000000 if v < 0 else 0
    v = abs(v)
    exp = 0
    while v < (1 << 20):
        v, exp = v * 2, exp - 1
    while v >= (1 << 21):
        v, exp = v / 2, exp + 1
    return sign | ((exp + 788) << 21) | int(v)


# ---------------------------------------------------------------- codebooks
def huffman_lengths(weights):
    """Code lengths of a complete prefix code for these weights."""
    heap = [(w, i, [i]) for i, w in enumerate(weights)]
    heapq.heapify(heap)
    lengths = [0] * len(weights)
    count = len(weights)
    while len(heap) > 1:
        w1, _, a = heapq.heappop(heap)
        w2, _, b = heapq.heappop(heap)
        for i in a + b:
            lengths[i] += 1
        heapq.heappush(heap, (w1 + w2, count, a + b))
        count += 1
    return lengths


def codewords(lengths):
    """The codewords a decoder gives these lengths: entries in order, each the first free code of its length.
    Returned bit-reversed, so that they can be written lowest bit first."""
    def reverse(v):
        r = 0
        for _ in range(32):
            r, v = (r << 1) | (v & 1), v >> 1
        return r
    available = [0] * 33
    out = []
    for i, z in enumerate(lengths):
        if i == 0:
            res = 0
            for j in range(1, z + 1):
                available[j] = 1 << (32 - j)
        else:
            k = z
            while k > 0 and not available[k]:
                k -= 1
            assert k > 0, "the code is too full"
            res = available[k]
            available[k] = 0
            for y in range(z, k, -1):
                available[y] = res + (1 << (32 - y))
        out.append((reverse(res), z))
    return out


VALUE_LENGTHS = huffman_lengths([math.exp(-abs(v) / (K / 12)) + 1e-6 for v in range(-K, K + 1)])
VALUE_CODES = codewords(VALUE_LENGTHS)


def write_book(b, lengths, lookup=None):
    b.put(0x564342, 24)
    b.put(1, 16)                                # dimensions
    b.put(len(lengths), 24)
    b.put(0, 1)                                 # not ordered
    b.put(0, 1)                                 # not sparse
    for n in lengths:
        b.put(n - 1, 5)
    if lookup is None:
        b.put(0, 4)
    else:
        minimum, delta, bits = lookup
        b.put(1, 4)
        b.put(vorbis_float(minimum), 32)
        b.put(vorbis_float(delta), 32)
        b.put(bits - 1, 4)
        b.put(0, 1)                             # no sequence
        for i in range(len(lengths)):
            b.put(i, bits)


# ---------------------------------------------------------------- headers
def headers(rate):
    ident = Bits()
    ident.put(1, 8)
    for c in b"vorbis":
        ident.put(c, 8)
    ident.put(0, 32)                            # version
    ident.put(1, 8)                             # one channel
    ident.put(rate, 32)
    ident.put(0, 32), ident.put(0, 32), ident.put(0, 32)
    ident.put(ilog(N) - 1, 4), ident.put(ilog(N) - 1, 4)    # both block sizes are N
    ident.put(1, 1)

    comment = Bits()
    comment.put(3, 8)
    for c in b"vorbis":
        comment.put(c, 8)
    vendor = b"pack builder"
    comment.put(len(vendor), 32)
    for c in vendor:
        comment.put(c, 8)
    comment.put(0, 32)
    comment.put(1, 1)

    s = Bits()
    s.put(5, 8)
    for c in b"vorbis":
        s.put(c, 8)
    s.put(2 - 1, 8)                             # two codebooks
    write_book(s, [1, 1])                       # 0: which partitions have sound
    write_book(s, VALUE_LENGTHS, (-K, 1, ilog(2 * K)))     # 1: the rounded values
    s.put(0, 6), s.put(0, 16)                   # time domain transforms
    s.put(0, 6)                                 # one floor
    s.put(1, 16)                                # of type 1
    s.put(0, 5)                                 # with no partitions: a straight line between both ends
    s.put(0, 2)                                 # multiplier 1
    s.put(ilog(HALF) - 1, 4)                    # rangebits
    s.put(0, 6)                                 # one residue
    s.put(1, 16)                                # of type 1
    s.put(0, 24), s.put(HALF, 24)               # begin, end
    s.put(PART - 1, 24)
    s.put(2 - 1, 6)                             # two classes
    s.put(0, 8)                                 # classbook 0
    s.put(0, 3), s.put(0, 1)                    # class 0: no books
    s.put(1, 3), s.put(0, 1)                    # class 1: a book in the first pass
    s.put(1, 8)                                 # which is book 1
    s.put(0, 6)                                 # one mapping
    s.put(0, 16)
    s.put(0, 1)                                 # one submap
    s.put(0, 1)                                 # no coupling
    s.put(0, 2)
    s.put(0, 8), s.put(0, 8), s.put(0, 8)       # submap 0: floor 0, residue 0
    s.put(0, 6)                                 # one mode
    s.put(0, 1), s.put(0, 16), s.put(0, 16), s.put(0, 8)
    s.put(1, 1)
    return [ident.done(), comment.done(), s.done()]


# ---------------------------------------------------------------- the floor's loudness steps
# floor1_inverse_dB_table of the Vorbis specification: 256 equal steps from 1.0649863e-07 to 1.0
FLOOR = [1.0649863e-07 * 1.0649863 ** i for i in range(256)]


# ---------------------------------------------------------------- MDCT
WINDOW = [math.sin(math.pi / 2 * math.sin((n + 0.5) / N * math.pi) ** 2) for n in range(N)]
_Q = N // 4
_PRE = [cmath.exp(-2j * math.pi * (k + 1 / 8) / N) for k in range(_Q)]
_ROOTS = {}


def _fft(a):
    n = len(a)
    if n == 1:
        return a
    roots = _ROOTS.get(n)
    if roots is None:
        roots = _ROOTS[n] = [cmath.exp(-2j * math.pi * k / n) for k in range(n // 2)]
    even, odd = _fft(a[0::2]), _fft(a[1::2])
    out = [0j] * n
    for k in range(n // 2):
        t = roots[k] * odd[k]
        out[k], out[k + n // 2] = even[k] + t, even[k] - t
    return out


def mdct(x):
    """X[k] = sum x[n] cos(2 pi / N (n + 1/2 + N/4)(k + 1/2)), k < N/2, by an N/4-point FFT."""
    n2, n4 = N // 2, N // 4
    # rotate by N/4 and fold into N/2 values
    r = [0.0] * n2
    for i in range(n4):
        r[i] = -x[3 * n4 + i] - x[3 * n4 - 1 - i]
        r[n4 + i] = x[i] - x[n2 - 1 - i]
    z = [complex(r[2 * k], r[n2 - 1 - 2 * k]) * _PRE[k] for k in range(n4)]
    z = _fft(z)
    out = [0.0] * n2
    for k in range(n4):
        c = z[k] * _PRE[k]
        out[2 * k] = c.real
        out[n2 - 1 - 2 * k] = -c.imag
    return out


# ---------------------------------------------------------------- encoding
SCALE = 4 / N               # the coefficients a decoder expects


def encode(samples):
    """Returns (packets, length). Packets are the audio packets, length the number of samples."""
    length = len(samples)
    pad = [0.0] * HALF
    x = pad + [max(-1.0, min(1.0, v)) for v in samples] + pad + pad
    blocks = (length + HALF - 1) // HALF + 1
    packets = []
    for k in range(blocks):
        frame = x[k * HALF:k * HALF + N]
        if len(frame) < N:
            frame = frame + [0.0] * (N - len(frame))
        b = Bits()
        b.put(0, 1)                             # an audio packet
        top = max(abs(v) for v in frame)
        if top < 1e-5:
            b.put(0, 1)                         # silent block
            packets.append(b.done())
            continue
        c = mdct([v * w for v, w in zip(frame, WINDOW)])
        c = [v * SCALE for v in c]
        peak = max(abs(v) for v in c)
        # the smallest floor step at which the largest value still fits
        y = 0
        while y < 255 and FLOOR[y] * K < peak:
            y += 1
        step = FLOOR[y]
        q = [max(-K, min(K, int(round(v / step)))) for v in c]
        if not any(q):
            b.put(0, 1)
            packets.append(b.done())
            continue
        b.put(1, 1)                             # the floor is used
        b.put(y, 8), b.put(y, 8)
        for p in range(0, HALF, PART):
            part = q[p:p + PART]
            b.put(1 if any(part) else 0, 1)     # classbook: [1, 1] lengths, codes 0 and 1
            if any(part):
                for v in part:
                    code, n = VALUE_CODES[v + K]
                    b.put(code, n)
        packets.append(b.done())
    return packets, length


# ---------------------------------------------------------------- Ogg
_CRC = []
for _i in range(256):
    _r = _i << 24
    for _ in range(8):
        _r = ((_r << 1) ^ 0x04C11DB7) if _r & 0x80000000 else (_r << 1)
    _CRC.append(_r & 0xFFFFFFFF)


def _crc(data):
    r = 0
    for b in data:
        r = ((r << 8) & 0xFFFFFFFF) ^ _CRC[((r >> 24) ^ b) & 255]
    return r


def _page(packets, granule, serial, seq, flags):
    segs = bytearray()
    body = bytearray()
    for p, complete in packets:
        n = len(p)
        while n >= 255:
            segs.append(255)
            n -= 255
        if complete:
            segs.append(n)
        body += p
    head = bytearray(b"OggS" + bytes([0, flags]) + struct.pack("<qIII", granule, serial, seq, 0) + bytes([len(segs)]) + segs)
    page = head + body
    struct.pack_into("<I", page, 22, _crc(page))
    return bytes(page)


def ogg(data, rate, serial=0x504B):
    """The bytes of an Ogg Vorbis file."""
    packets, length = data
    out = bytearray()
    h = headers(rate)
    seq = 0
    out += _page([(h[0], True)], 0, serial, seq, 2)
    seq += 1
    out += _page([(h[1], True), (h[2], True)], 0, serial, seq, 0)
    seq += 1
    page, size, segs = [], 0, 0
    for i, p in enumerate(packets):
        page.append((p, True))
        size += len(p)
        segs += len(p) // 255 + 1
        last = i == len(packets) - 1
        nxt = 0 if last else len(packets[i + 1]) // 255 + 1
        if size > 4000 or segs + nxt > 255 or last:
            out += _page(page, length if last else min(length, i * HALF), serial, seq, 4 if last else 0)
            seq += 1
            page, size, segs = [], 0, 0
    return bytes(out)


def write_ogg(path, data, rate):
    b = ogg(data, rate)
    with open(path, "wb") as f:
        f.write(b)
    return len(b)
