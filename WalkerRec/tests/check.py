"""WalkerRec: comparison of the decoded samples with ffmpeg (tests/run_tests.sh)."""
import sys

import numpy as np

# the largest allowed difference from ffmpeg, by format: lossless - the rounding of float only
TOLERANCE = {"WAV": 1e-6, "FLAC": 1e-6, "Ogg Vorbis": 2e-3, "MP3": 2e-3}


def load(path, channels):
    data = np.fromfile(path, dtype="<f4")
    return data[: len(data) // channels * channels].reshape(-1, channels)


def fail(message):
    print("ОШИБКА:", message)
    sys.exit(1)


def crossings(signal):
    return int(np.count_nonzero(np.signbit(signal[1:]) != np.signbit(signal[:-1])))


def encoded(name, rate, channels):
    ours = load("our_%s.f32" % name, channels)
    ref = load("ref_%s.f32" % name, channels)
    want = 2 * rate
    if len(ours) != want:
        fail("%s: наш декодер дал %d кадров, нужно %d" % (name, len(ours), want))
    if abs(len(ref) - want) > 0:
        fail("%s: ffmpeg дал %d кадров, нужно %d (кадр Info)" % (name, len(ref), want))
    middle = ref[rate // 2 : rate // 2 + rate]
    tones = [440, 1000]
    for channel in range(channels):
        count = crossings(middle[:, channel])
        expected = 2 * tones[channel]
        if abs(count - expected) > 4:
            fail("%s: канал %d, переходов через ноль %d, нужно %d" % (name, channel, count, expected))
        peak = float(np.max(np.abs(middle[:, channel])))
        if not 0.44 < peak < 0.57:
            fail("%s: канал %d, пик %.3f, нужно около 0.5" % (name, channel, peak))
    diff = float(np.max(np.abs(ours - ref)))
    if diff > TOLERANCE["MP3"]:
        fail("%s: отличие от ffmpeg %.5f" % (name, diff))
    print("%s: %d Гц, %d кан.: длина точная, тоны и уровень верны, отличие от ffmpeg %.6f" % (name, rate, channels, diff))


def decoded(name, channels, rate, form):
    ours = load("our_%s.f32" % name, channels)
    ref = load("ref_%s.f32" % name, channels)
    tolerance = TOLERANCE[form]
    if len(ours) != len(ref):
        fail("%s: кадров %d, у ffmpeg %d" % (name, len(ours), len(ref)))
    diff = float(np.max(np.abs(ours - ref)))
    if diff > tolerance:
        fail("%s: отличие от ffmpeg %.6f (допустимо %g)" % (name, diff, tolerance))
    sought = load("seek_%s.f32" % name, channels)
    part = ref[rate : rate + len(sought)]
    if len(sought) != 4096:
        fail("%s: после перехода прочитано %d кадров" % (name, len(sought)))
    seek_diff = float(np.max(np.abs(sought - part)))
    if seek_diff > tolerance:
        fail("%s: после перехода на 1 с отличие %.6f" % (name, seek_diff))
    print("%s: %s, %d кан., %d Гц, %d кадров: отличие %.6f, переход на 1 с %.6f" % (name, form, channels, rate, len(ours), diff, seek_diff))


if sys.argv[1] == "encoded":
    encoded(sys.argv[2], int(sys.argv[3]), int(sys.argv[4]))
else:
    decoded(sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), " ".join(sys.argv[5:]))
