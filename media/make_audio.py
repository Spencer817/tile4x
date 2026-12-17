#!/usr/bin/env python3
"""Build the launch video soundtrack: a young male neural narration
(Edge TTS, en-US-BrianNeural), a composed ambient-electronic music bed with
reverb, and subtle UI effects."""
import asyncio
import math
import subprocess
import time
import wave
from pathlib import Path

import edge_tts
import numpy as np

SR = 48000
DUR = 39.0
N = int(SR * DUR)
OUT = Path(__file__).resolve().parent / "audio"
OUT.mkdir(exist_ok=True)
rng = np.random.default_rng(11)

# ---- narration: young US male neural voice, concise lines ------------------
VOICE = "en-US-BrianNeural"
NARR = [
    (0.15, "WeChat, music, YouTube, Cursor."),
    (2.75, "Hold Command Shift X."),
    (4.90, "Clean two by two grid."),
    (6.55, "Dock and Stage Manager step aside."),
    (8.90, "Point at a window. Press Option X."),
    (11.50, "The chat box keeps its share."),
    (13.55, "Option X again."),
    (15.00, "Hold again to undo."),
    (17.30, "Everything back where it was."),
    (19.95, "Now six windows."),
    (21.50, "Hold Command Shift X."),
    (23.90, "Four most recent. Two by two."),
    (26.95, "The other two. Side by side."),
    (29.20, "Hold again to undo."),
    (31.60, "All back. Temporary desktops gone."),
    (34.95, "tile4x. Hold to tile. Hold again to undo."),
]

def read_wav_mono(path):
    with wave.open(str(path), "rb") as w:
        frames = w.readframes(w.getnframes())
        data = np.frombuffer(frames, dtype=np.int16).astype(np.float64) / 32768.0
        if w.getnchannels() > 1:
            data = data.reshape(-1, w.getnchannels()).mean(axis=1)
    return data

voice = np.zeros(N)
print("narration:")
for i, (start, text) in enumerate(NARR):
    mp3 = OUT / f"n{i:02d}.mp3"
    wav = OUT / f"n{i:02d}.wav"
    if not mp3.exists() or mp3.stat().st_size < 1000:
        for attempt in range(5):
            try:
                asyncio.run(edge_tts.Communicate(text, VOICE).save(str(mp3)))
                if mp3.exists() and mp3.stat().st_size >= 1000:
                    break
            except Exception as exc:
                print(f"  retry {i + 1} ({attempt + 1}/5): {type(exc).__name__}")
            time.sleep(2 + attempt * 2)
        else:
            raise RuntimeError(f"edge-tts failed for line {i + 1}: {text}")
        time.sleep(0.5)
    subprocess.run([
        "ffmpeg", "-y", "-loglevel", "error", "-i", str(mp3),
        "-ar", str(SR), "-ac", "1", "-af", "highpass=f=80", "-c:a", "pcm_s16le", str(wav),
    ], check=True)
    data = read_wav_mono(wav)
    loud = np.flatnonzero(np.abs(data) > 0.01)
    if len(loud):
        data = data[loud[0]:loud[-1] + 1]
    fade = min(int(0.008 * SR), len(data) // 4)
    if fade > 0:
        data[:fade] *= np.linspace(0.0, 1.0, fade)
        data[-fade:] *= np.linspace(1.0, 0.0, fade)
    rms = math.sqrt(float(np.mean(data ** 2)) + 1e-12)
    data = data * (0.095 / rms)
    data = np.clip(data, -0.95, 0.95)
    s = int(start * SR)
    e = min(N, s + len(data))
    voice[s:e] += data[:e - s]
    print(f"  {i + 1:2d}  {start:5.2f}s -> {start + len(data) / SR:5.2f}s  {text}")

# ---- helpers --------------------------------------------------------------
def midi_hz(m):
    return 440.0 * 2 ** ((m - 69) / 12.0)

def place(buf_l, buf_r, t0, sig, pan=0.0):
    s = int(round(t0 * SR))
    if s >= N:
        return
    if s < 0:
        sig = sig[-s:]
        s = 0
    e = min(N, s + len(sig))
    g = sig[:e - s]
    a = (pan + 1) * math.pi / 4
    buf_l[s:e] += g * math.cos(a) * 1.4142
    buf_r[s:e] += g * math.sin(a) * 1.4142

def place_lr(buf_l, buf_r, t0, sig_l, sig_r):
    s = int(round(t0 * SR))
    if s >= N:
        return
    e = min(N, s + len(sig_l))
    buf_l[s:e] += sig_l[:e - s]
    buf_r[s:e] += sig_r[:e - s]

def fft_band(x, lo, hi):
    spec = np.fft.rfft(x)
    f = np.fft.rfftfreq(len(x), 1 / SR)
    mask = 1.0 / (1.0 + (lo / np.maximum(f, 1e-3)) ** 4) / (1.0 + (f / hi) ** 4)
    return np.fft.irfft(spec * mask, len(x))

def convolve_reverb(x, amt, decay=1.4, dark=4200):
    n_ir = int(2.6 * SR)
    tau = np.arange(n_ir) / SR
    ir = rng.standard_normal(n_ir) * np.exp(-tau / decay)
    ir = fft_band(ir, 180, dark)
    ir[:int(0.018 * SR)] = 0
    ir /= math.sqrt(float(np.sum(ir ** 2)) + 1e-12)
    nfft = 1 << (len(x) + n_ir - 1).bit_length()
    wet = np.fft.irfft(np.fft.rfft(x, nfft) * np.fft.rfft(ir, nfft), nfft)[:len(x)]
    return wet * amt

# ---- music: ambient electronic, 92 BPM, 7 lush chords x 2 bars ------------
BPM = 92.0
BEAT = 60.0 / BPM
BAR = 4 * BEAT
CHORD_LEN = 2 * BAR
CHORDS = [
    dict(pad=[54, 57, 61, 62, 66], tones=[66, 69, 73, 74, 78], root=35),  # Bm9
    dict(pad=[55, 59, 62, 66],     tones=[67, 71, 74, 78],     root=43),  # Gmaj7
    dict(pad=[50, 57, 61, 64, 66], tones=[62, 69, 73, 76, 78], root=38),  # Dmaj9
    dict(pad=[57, 61, 64, 66, 71], tones=[69, 73, 76, 78, 83], root=45),  # A6/9
    dict(pad=[52, 55, 59, 62, 66], tones=[64, 67, 71, 74, 78], root=40),  # Em9
    dict(pad=[54, 57, 61, 64, 69], tones=[66, 69, 73, 76, 81], root=42),  # F#m7
    dict(pad=[50, 57, 61, 64, 66], tones=[74, 78, 81, 85],     root=38),  # Dmaj9
]

pad_l = np.zeros(N); pad_r = np.zeros(N)
motif_l = np.zeros(N); motif_r = np.zeros(N)
arp_l = np.zeros(N); arp_r = np.zeros(N)
bass = np.zeros(N)
drum_l = np.zeros(N); drum_r = np.zeros(N)

for ci, ch in enumerate(CHORDS):
    t0 = ci * CHORD_LEN
    # --- warm evolving pad, 3 detuned voices per note with slow swell ---
    for k, m in enumerate(ch["pad"]):
        f = midi_hz(m)
        dur = CHORD_LEN + 1.1
        n = int(dur * SR)
        tau = np.arange(n) / SR
        env = np.minimum(np.clip(tau / 1.1, 0, 1), np.clip((dur - tau) / 1.5, 0, 1)) ** 1.3
        lfo = 1.0 + 0.05 * np.sin(2 * np.pi * 0.11 * tau + k)
        sig_l = np.zeros(n); sig_r = np.zeros(n)
        for det, amp, phase in ((-0.0018, 0.34, 0.0), (0.0, 0.36, 0.7), (0.0019, 0.30, 1.9)):
            w = 2 * np.pi * f * (1 + det)
            voice_sig = (np.sin(w * tau + phase) + 0.22 * np.sin(2 * w * tau + phase)
                         + 0.06 * np.sin(3 * w * tau + phase)) * amp
            if det <= 0:
                sig_l += voice_sig * 0.85
                sig_r += voice_sig * 0.45
            else:
                sig_l += voice_sig * 0.45
                sig_r += voice_sig * 0.85
        g = 0.055 * env * lfo
        s = int(round((t0 - 0.05) * SR))
        if s < 0:
            s = 0
        e = min(N, s + n)
        pad_l[s:e] += (sig_l * g)[:e - s]
        pad_r[s:e] += (sig_r * g)[:e - s]

    # --- deep round bass, root note plus a soft fifth pickup ---
    root = midi_hz(ch["root"])
    for offset_beat, length, gain in ((0.0, CHORD_LEN * 0.94, 1.0), (5.5, 1.8, 0.45)):
        n = int(length * SR)
        tau = np.arange(n) / SR
        env = (1 - np.exp(-tau * 14)) * np.clip((length - tau) / 0.6, 0, 1) * (1 - 0.15 * tau / length)
        f = root * (1.5 if offset_beat > 0 else 1.0)
        sig = (np.sin(2 * np.pi * f * tau) + 0.28 * np.sin(4 * np.pi * f * tau)
               + 0.08 * np.sin(6 * np.pi * f * tau)) * env * 0.125 * gain
        s = int(round((t0 + offset_beat * BEAT) * SR))
        e = min(N, s + n)
        if s < N:
            bass[s:e] += sig[:e - s]

    # --- felt-piano motif, sparse and human ---
    pattern = [(0.0, 1, 1.0), (1.5, 2, 0.72), (3.0, 3, 0.80), (5.0, 1, 0.62), (6.25, -1, 0.50)]
    if ci == len(CHORDS) - 1:
        pattern = [(0.0, 1, 0.95), (1.5, 2, 0.75), (3.0, 3, 0.85), (5.0, 2, 0.55)]
    for beat, idx, vel in pattern:
        tones = ch["tones"]
        m = tones[(idx if idx >= 0 else len(tones) - 1) % len(tones)]
        if ci >= 4 and beat == 3.0:
            m += 12
        f = midi_hz(m)
        n = int(3.0 * SR)
        tau = np.arange(n) / SR
        env = (1 - np.exp(-tau * 180)) * np.exp(-tau * 1.15)
        sig = (np.sin(2 * np.pi * f * tau) + 0.36 * np.exp(-tau * 1.4) * np.sin(4 * np.pi * f * tau)
               + 0.13 * np.exp(-tau * 2.6) * np.sin(6 * np.pi * f * tau)
               + 0.05 * np.sin(8 * np.pi * f * tau)) * env
        sig *= 0.105 * vel * (0.85 if ci < 2 else 1.0)
        jitter = 0.006 * math.sin(ci * 3.1 + beat)
        ts = t0 + beat * BEAT + jitter
        pan = 0.22 if (idx % 2 == 0) else -0.22
        place(motif_l, motif_r, ts, sig, pan)
        place(motif_l, motif_r, ts + BEAT * 0.75, sig * 0.26, -pan)
        place(motif_l, motif_r, ts + BEAT * 1.5, sig * 0.09, pan)

    # --- airy glass plucks, very soft, enter from the second chord ---
    if 1 <= ci <= 5:
        level = [0, 0.45, 0.75, 1.0, 0.95, 0.75][ci]
        tones = ch["tones"]
        arp_idx = [0, None, 2, None, 1, 3, None, 2, 0, None, 2, None, 3, 1, None, 2]
        for k, ai in enumerate(arp_idx):
            if ai is None:
                continue
            m = tones[ai % len(tones)] + 12
            f = midi_hz(m)
            n = int(0.8 * SR)
            tau = np.arange(n) / SR
            env = (1 - np.exp(-tau * 300)) * np.exp(-tau * 6.5)
            sig = (np.sin(2 * np.pi * f * tau) + 0.30 * np.sin(4 * np.pi * f * tau)) * env
            sig *= 0.020 * level * (0.8 + 0.2 * math.sin(k * 1.7))
            ts = t0 + k * BEAT / 2
            pan = 0.45 if k % 2 else -0.45
            place(arp_l, arp_r, ts, sig, pan)
            place(arp_l, arp_r, ts + BEAT * 0.75, sig * 0.34, -pan)
            place(arp_l, arp_r, ts + BEAT * 1.5, sig * 0.12, pan)

    # --- restrained drums for the middle chords ---
    if 2 <= ci <= 5:
        def soft_kick(gain=1.0):
            n = int(0.5 * SR)
            tau = np.arange(n) / SR
            freq = 44 + 62 * np.exp(-tau * 26)
            phase = 2 * np.pi * np.cumsum(freq) / SR
            return np.sin(phase) * np.exp(-tau * 7.5) * (1 - np.exp(-tau * 500)) * 0.16 * gain
        def shaker(gain=1.0):
            n = int(0.085 * SR)
            tau = np.arange(n) / SR
            x = rng.standard_normal(n)
            x = np.diff(x, prepend=0.0); x = np.diff(x, prepend=0.0)
            return x * np.exp(-tau * 60) * 0.022 * gain
        def rim(gain=1.0):
            n = int(0.12 * SR)
            tau = np.arange(n) / SR
            x = fft_band(rng.standard_normal(n), 700, 3200)
            return (x * np.exp(-tau * 55) + 0.4 * np.sin(2 * np.pi * 420 * tau) * np.exp(-tau * 70)) * 0.040 * gain
        density = {2: 0.5, 3: 0.75, 4: 1.0, 5: 0.9}[ci]
        for bar in range(2):
            bt = t0 + bar * BAR
            place(drum_l, drum_r, bt, soft_kick(1.0 * density), 0.0)
            if ci >= 3:
                place(drum_l, drum_r, bt + 2.5 * BEAT, soft_kick(0.55 * density), 0.0)
            for b, g in ((1.0, 0.7), (3.0, 0.85)):
                if ci >= 3:
                    place(drum_l, drum_r, bt + b * BEAT, rim(g * density), 0.15)
            if ci >= 3:
                for k in range(8):
                    ts = bt + k * BEAT / 2
                    place(drum_l, drum_r, ts, shaker((0.7 if k % 2 else 0.45) * density), 0.28 if k % 2 else -0.28)

# ---- reverb and atmosphere ------------------------------------------------
pad_l = pad_l + convolve_reverb(pad_l, 0.32, decay=1.6)
pad_r = pad_r + convolve_reverb(pad_r, 0.32, decay=1.6)
motif_l = motif_l + convolve_reverb(motif_l, 0.50, decay=1.5, dark=5200)
motif_r = motif_r + convolve_reverb(motif_r, 0.50, decay=1.5, dark=5200)
arp_l = arp_l + convolve_reverb(arp_l, 0.42, decay=1.3)
arp_r = arp_r + convolve_reverb(arp_r, 0.42, decay=1.3)
drum_l = drum_l + convolve_reverb(drum_l, 0.12, decay=0.6, dark=3500)
drum_r = drum_r + convolve_reverb(drum_r, 0.12, decay=0.6, dark=3500)

# soft air layer
t = np.arange(N) / SR
air = fft_band(rng.standard_normal(N), 300, 2400) * 0.0035 * (0.6 + 0.4 * np.sin(2 * np.pi * 0.07 * t))
air_r = fft_band(rng.standard_normal(N), 300, 2400) * 0.0035 * (0.6 + 0.4 * np.cos(2 * np.pi * 0.06 * t))
pad_l += air
pad_r += air_r

bed_l = pad_l * 0.92 + motif_l + arp_l + bass + drum_l
bed_r = pad_r * 0.92 + motif_r + arp_r + bass + drum_r

# ---- UI sound effects -----------------------------------------------------
sfx_l = np.zeros(N); sfx_r = np.zeros(N)

def whoosh(reverse=False):
    n = int(0.8 * SR)
    noise = rng.standard_normal(n)
    out = np.zeros(n)
    for seg in range(8):
        a, b = seg * n // 8, (seg + 1) * n // 8
        center = 450 + (1400 if reverse else 320) * (seg / 7)
        out[a:b] = fft_band(noise[a:b], center * 0.6, center * 1.7)
    env = np.sin(np.linspace(0, np.pi, n)) ** 2
    return out * env * 0.040

def blip(f0=880, f1=1320):
    n = int(0.22 * SR)
    tau = np.arange(n) / SR
    freq = f0 + (f1 - f0) * np.clip(tau / 0.07, 0, 1)
    phase = 2 * np.pi * np.cumsum(freq) / SR
    return (np.sin(phase) * np.exp(-tau * 26) + 0.22 * np.sin(2 * phase) * np.exp(-tau * 44)) * 0.5

for ts, rev in ((4.15, False), (16.40, True), (22.95, False), (30.60, True)):
    place(sfx_l, sfx_r, ts, whoosh(rev), 0.0)
    place(sfx_l, sfx_r, ts + 0.62, blip(560, 840), 0.0)
place(sfx_l, sfx_r, 10.00, blip(740, 1110), 0.0)
place(sfx_l, sfx_r, 13.45, blip(1110, 740), 0.0)

# ---- mix ------------------------------------------------------------------
fade_in = np.clip(t / 1.4, 0, 1) ** 1.2
fade_out = np.clip((DUR - t) / 2.6, 0, 1) ** 1.4
bed_env = fade_in * fade_out
bed_l *= bed_env
bed_r *= bed_env

# duck music while narration speaks
hop = 480
frames = N // hop
env = np.zeros(frames)
for i in range(frames):
    env[i] = np.max(np.abs(voice[i * hop:(i + 1) * hop]))
sm = np.zeros(frames)
cur = 0.0
for i in range(frames):
    v = env[i]
    if v > cur:
        cur += (v - cur) * 0.55
    else:
        cur *= 0.958
    sm[i] = cur
e = sm / (np.max(sm) + 1e-9)
duck = 1.0 - 0.62 * np.clip(e, 0, 1)
duck_full = np.interp(np.arange(N), np.arange(frames) * hop, duck)
bed_l *= duck_full
bed_r *= duck_full
# sound effects duck slightly too, but stay audible
sfx_l *= (1.0 - 0.35 * np.clip(np.interp(np.arange(N), np.arange(frames) * hop, e), 0, 1))
sfx_r *= (1.0 - 0.35 * np.clip(np.interp(np.arange(N), np.arange(frames) * hop, e), 0, 1))

print("bed rms (no voice region 18.9-19.9):",
      round(20 * math.log10(math.sqrt(float(np.mean((bed_l[int(18.9*SR):int(19.9*SR)]) ** 2))) + 1e-9), 1), "dBFS")
print("bed peak:", round(float(np.max(np.abs(bed_l))), 3))

mix_l = voice + bed_l * 0.46 + sfx_l * 0.9
mix_r = voice + bed_r * 0.46 + sfx_r * 0.9
peak = max(float(np.max(np.abs(mix_l))), float(np.max(np.abs(mix_r))))
scale = 0.89 / peak
mix_l *= scale
mix_r *= scale

stereo = np.stack([mix_l, mix_r], axis=1)
pcm = np.clip(stereo * 32767, -32768, 32767).astype(np.int16)
mix_path = OUT / "mix.wav"
with wave.open(str(mix_path), "wb") as w:
    w.setnchannels(2)
    w.setsampwidth(2)
    w.setframerate(SR)
    w.writeframes(pcm.tobytes())
print("wrote", mix_path)
