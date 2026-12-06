"""Generates pcm_data.h, the shim's waveform library (24 kHz signed 8-bit PCM).

Sources: the Pixel 7 haptic wavetable (cs40l26.bin, Cirrus WMDR file from the Pixel 7 vendor image)
for CLICK / TICK / MFG_2, and primitives re-synthesised from the Pixel PWLE timings.

  python -I gen_pcm.py [path/to/cs40l26.bin]      default: firmware/cs40l26.bin next to this file
"""
import math, os, struct, sys
import numpy as np
from scipy.signal import resample_poly

HERE = os.path.dirname(os.path.abspath(__file__))
FS = 24000
F0 = 174.5       # Nothing Phone (3) LRA resonance
PX_F0 = 148.3    # Pixel 7 LRA resonance
WT_NAMES = ["LONG_VIBRATION", "RESERVED_1", "CLICK", "SHORT_VIBRATION", "THUD", "SPIN",
            "QUICK_RISE", "SLOW_RISE", "QUICK_FALL", "LIGHT_TICK", "LOW_TICK",
            "MFG_1", "MFG_2", "MFG_3"]


def wavetable(path):
    """PCM entries of a cs40l26 wavetable: name -> int8 samples at 8 kHz.

    The data block of algorithm 0x400BD holds big-endian 24-bit words (one per 32 bits): a header
    of (type|flags, offset, size) triples ending with 0xFFFFFF, then the waveforms. Type 8 is PCM
    (word 0 = sample count, word 1 = params, then three int8 samples per word)."""
    d = open(path, "rb").read()
    assert d[:4] == b"WMDR", "not a WMDR wavetable"
    o = struct.unpack_from("<I", d, 4)[0]
    while o + 24 <= len(d):
        _, _, alg, _, _, ln = struct.unpack_from("<HHIIII", d, o)
        data = d[o + 20:o + 20 + ln]
        o += 20 + ln + (-ln % 4)
        if alg != 0x400BD:
            continue
        w = [int.from_bytes(data[i + 1:i + 4], "big") for i in range(0, len(data) - 3, 4)]
        ents, i = [], 0
        while w[i] != 0xFFFFFF:
            ents.append(w[i:i + 3]); i += 3
        s8 = lambda x: x - 256 if x > 127 else x
        out = {}
        for n, (tf, off, size) in enumerate(ents):
            body = w[off:off + size]
            if tf & 0xFF != 8:
                continue
            samples = []
            for x in body[2:]:
                samples += [s8((x >> 16) & 0xFF), s8((x >> 8) & 0xFF), s8(x & 0xFF)]
            out[WT_NAMES[n] if n < len(WT_NAMES) else "W%d" % n] = samples[:body[0] & 0xFFFF]
        return out
    raise ValueError("no wavetable block in " + path)


def silence(ms):
    return [0.0] * int(FS * ms / 1000)


def sine(freq, cycles, amp=1.0, phase=0.0, drive=1.0):
    """`cycles` periods of a sine; drive > 1 clips it toward a square."""
    n = int(round(FS * cycles / freq))
    return [max(-1.0, min(1.0, math.sin(2 * math.pi * freq * i / FS + phase) * drive)) * amp for i in range(n)]


def brake(freq, cycles, amp=1.0):
    """Antiphase drive at resonance, stops the mass."""
    return sine(freq, cycles, amp, phase=math.pi, drive=1.6)


def chirp(f_start, f_end, ms, amp_curve):
    n = int(FS * ms / 1000); ph = 0.0; out = []
    for i in range(n):
        t = i / n
        ph += 2 * math.pi * (f_start + (f_end - f_start) * t) / FS
        out.append(math.sin(ph) * amp_curve(t))
    return out


def port(px, name, peak, f0_match=False):
    """Pixel PCM resampled to 24 kHz; f0_match time-compresses it onto this LRA's resonance."""
    x = resample_poly(np.array(px[name], dtype=float) / 127.0, 3, 1)
    if f0_match:
        n = int(round(len(x) * PX_F0 / F0))
        x = np.interp(np.linspace(0, len(x) - 1, n), np.arange(len(x)), x)
    return list(x / np.max(np.abs(x)) * peak)


def rise(ms, peak):
    return chirp(F0, F0, ms, lambda t: peak * t ** 1.5)


def low_tick():
    """One Hann-windowed bipolar cycle at 0.7 * f0, padded to 12 ms. Pixel's LOW_TICK is a one-sided
    push; chained back to back (launcher ramps) it sums to a near-DC shape this motor cannot follow."""
    n = int(round(FS / (F0 * 0.7)))
    w = [math.sin(2 * math.pi * i / n) * 0.5 * (1 - math.cos(2 * math.pi * i / n)) * 0.95 for i in range(n)]
    return w + [0.0] * (int(FS * 0.012) - n)


def kick(peak):
    """1.5 near-square cycles at f0 and one braking cycle."""
    return [v * peak for v in sine(F0, 1.5, 1.0, drive=2.5) + brake(F0, 1.0)]


def main():
    px = wavetable(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "firmware", "cs40l26.bin"))
    click = port(px, "CLICK", 0.9, f0_match=True)
    tick = port(px, "LIGHT_TICK", 0.8)
    thud = chirp(130, 90, 300, lambda t: (1 - t) ** 2 * 0.85)
    waves = {
        "PRIM_CLICK":       click,
        "PRIM_THUD":        thud,
        "PRIM_SPIN":        [v * 0.75 for v in chirp(120, 240, 66, lambda t: 0.3 + 0.5 * t)
                             + chirp(240, 120, 67, lambda t: 0.8 - 0.5 * t)],
        "PRIM_QUICK_RISE":  rise(150, 0.45),
        "PRIM_SLOW_RISE":   rise(500, 0.40),
        "PRIM_QUICK_FALL":  [v * 0.6 for v in chirp(F0, F0 * 0.8, 101, lambda t: 0.75 * (1 - t) ** 1.5)],
        "PRIM_TICK":        tick,
        "PRIM_LOW_TICK":    low_tick(),
        "EFF_CLICK":        click,
        "EFF_DOUBLE_CLICK": click + silence(100) + click,
        "EFF_TICK":         tick,
        "EFF_THUD":         thud,
        "EFF_POP":          port(px, "MFG_2", 0.75, f0_match=True),
        "EFF_HEAVY_CLICK":  kick(0.25),
        "EFF_TEXTURE_TICK": [v * 0.5 for v in tick],
    }
    out = ["// generated by gen_pcm.py - 24 kHz signed 8-bit PCM", "#pragma once", "#include <stdint.h>", ""]
    for name, w in waves.items():
        a = np.clip(np.round(np.array(list(w) + silence(4)) * 127), -127, 127).astype(np.int8)
        out.append("static const int8_t %s[%d] = {%s};" % (name, len(a), ",".join(str(int(v)) for v in a)))
        print("%-18s %5d samples %6.1f ms peak %d" % (name, len(a), len(a) / 24.0, int(np.abs(a).max())))
    open(os.path.join(HERE, "pcm_data.h"), "w").write("\n".join(out) + "\n")


if __name__ == "__main__":
    main()
