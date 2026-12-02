"""Original soundtrack for the Play promo video, synthesised here so there is
nothing to license: a calm C-G-Am-F loop at 100 BPM (pads, a plucked
arpeggio, soft bass, a light kick and shaker), plus a whoosh on each
transition, a soft tick when each headline appears and a chime on the end card.

  python3 promo_audio.py <music.wav> <sfx.wav> <seconds> <transitions,…> <ticks,…> <chime>

Plain Python (no numpy); make_promo.sh adds reverb, mixes and normalises it.
"""
import array, math, random, sys, wave

RATE = 44100
music_path, sfx_path, total = sys.argv[1], sys.argv[2], float(sys.argv[3])
transitions = [float(x) for x in sys.argv[4].split(",") if x]
ticks = [float(x) for x in sys.argv[5].split(",") if x]
chime_at = float(sys.argv[6])
N = int(total * RATE) + RATE
random.seed(7)


def hz(note):
    """MIDI note number → frequency."""
    return 440.0 * 2 ** ((note - 69) / 12)


def add(buf, start, samples):
    i0 = int(start * RATE)
    for i, v in enumerate(samples):
        j = i0 + i
        if 0 <= j < len(buf):
            buf[j] += v


def pad(note, dur, amp):
    """Two detuned soft triangle-ish tones with a slow swell."""
    f1, f2 = hz(note) * 0.997, hz(note) * 1.003
    n = int(dur * RATE)
    att, rel = int(0.45 * RATE), int(0.9 * RATE)
    out = []
    for i in range(n):
        t = i / RATE
        env = min(1.0, i / att) * (1.0 if i < n - rel else max(0.0, (n - i) / rel))
        s = math.sin(2 * math.pi * f1 * t) + 0.35 * math.sin(2 * math.pi * 2 * f1 * t)
        s += math.sin(2 * math.pi * f2 * t) + 0.35 * math.sin(2 * math.pi * 2 * f2 * t)
        out.append(amp * env * s * 0.5)
    return out


def pluck(note, amp, dur=0.55):
    f = hz(note)
    n = int(dur * RATE)
    return [amp * math.exp(-6.5 * i / RATE) * (math.sin(2 * math.pi * f * i / RATE)
            + 0.3 * math.sin(2 * math.pi * 2 * f * i / RATE) * math.exp(-12 * i / RATE)) for i in range(n)]


def bass(note, dur, amp):
    f = hz(note)
    n = int(dur * RATE)
    return [amp * min(1.0, i / 600) * math.exp(-1.6 * i / RATE) * math.sin(2 * math.pi * f * i / RATE) for i in range(n)]


def kick(amp):
    n, out, ph = int(0.32 * RATE), [], 0.0
    for i in range(n):
        t = i / RATE
        f = 45 + 75 * math.exp(-t * 28)
        ph += 2 * math.pi * f / RATE
        out.append(amp * math.exp(-t * 11) * math.sin(ph))
    return out


def shaker(amp):
    n, out, prev = int(0.07 * RATE), [], 0.0
    for i in range(n):
        x = random.uniform(-1, 1)
        hp = x - prev  # crude high-pass: keep the hiss, lose the rumble
        prev = x
        out.append(amp * hp * math.exp(-i / RATE * 60))
    return out


# --- music ---------------------------------------------------------------
music = array.array("f", [0.0] * N)
beat = 60 / 100
bar = 4 * beat
chords = [  # (pad voicing, bass, arpeggio notes)
    ([60, 64, 67, 71], 36, [72, 76, 79, 83]),  # Cmaj7
    ([55, 59, 62, 69], 43, [67, 71, 74, 81]),  # G(add9)
    ([57, 60, 64, 67], 45, [69, 72, 76, 79]),  # Am7
    ([53, 57, 60, 64], 41, [65, 69, 72, 76]),  # Fmaj7
]
bars = int(total / bar) + 1
arp_pattern = [0, 1, 2, 3, 2, 1, 2, 3]
for b in range(bars + 1):
    t0 = b * bar
    last = b == bars
    voicing, root, arp = chords[0] if last else chords[b % 4]
    length = bar * (2.2 if last else 1.08)
    for note in voicing:
        add(music, t0, pad(note, length, 0.055))
    add(music, t0, bass(root, length, 0.22))
    if b >= 1 and not last:  # the arpeggio comes in with the first screen
        for k, idx in enumerate(arp_pattern):
            add(music, t0 + k * beat / 2, pluck(arp[idx], 0.07 if k % 2 == 0 else 0.05))
    if b >= 1 and not last:  # light kick on 1 and 3, shaker on the off-beats
        for k in (0, 2):
            add(music, t0 + k * beat, kick(0.32))
        for k in range(4):
            add(music, t0 + k * beat + beat / 2, shaker(0.05))

# --- sound effects -------------------------------------------------------
sfx = array.array("f", [0.0] * N)


def whoosh(amp, dur=0.5):
    n, out, y = int(dur * RATE), [], 0.0
    for i in range(n):
        p = i / n
        a = 0.02 + 0.25 * p  # low-pass opening up = rising sweep
        y += a * (random.uniform(-1, 1) - y)
        out.append(amp * math.sin(math.pi * p) ** 1.5 * y)
    return out


def tick(amp):
    n = int(0.06 * RATE)
    return [amp * math.exp(-i / RATE * 70) * math.sin(2 * math.pi * (1250 + 2500 * i / RATE) * i / RATE) for i in range(n)]


def chime(amp):
    out = [0.0] * int(1.6 * RATE)
    for note, delay in ((76, 0.0), (83, 0.12)):
        f, d = hz(note), int(delay * RATE)
        for i in range(len(out) - d):
            t = i / RATE
            out[d + i] += amp * math.exp(-t * 3.2) * (math.sin(2 * math.pi * f * t) + 0.25 * math.sin(2 * math.pi * 2.76 * f * t) * math.exp(-t * 8))
    return out


for t in transitions:
    add(sfx, t - 0.25, whoosh(0.55))
for t in ticks:
    add(sfx, t, tick(0.18))
add(sfx, chime_at, chime(0.22))


def save(path, buf):
    peak = max(1e-9, max(abs(v) for v in buf))
    scale = 0.9 / peak if peak > 0.9 else 1.0
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(array.array("h", (int(max(-1, min(1, v * scale)) * 32767) for v in buf[: int(total * RATE)])).tobytes())


save(music_path, music)
save(sfx_path, sfx)
print(f"music + sfx, {total:.1f} s")
