#!/usr/bin/env python3
"""Draws the alert sound: two soft notes going up a fourth, 0.4 s, quiet. Made from scratch, no sample.

    python3 scripts/chime.py packaging/alert.wav
"""
import math
import struct
import sys
import wave

RATE = 48_000
NOTES = [(587.33, 0.00), (783.99, 0.11)]  # D5 then G5
LENGTH = 0.46

samples = []
for i in range(int(RATE * LENGTH)):
    t = i / RATE
    value = 0.0
    for pitch, start in NOTES:
        if t < start:
            continue
        x = t - start
        attack = min(1.0, x / 0.006)
        body = math.exp(-x * 11) * attack
        value += body * (math.sin(2 * math.pi * pitch * x) + 0.22 * math.exp(-x * 20) * math.sin(4 * math.pi * pitch * x))
    fade = min(1.0, (LENGTH - t) / 0.05)
    samples.append(value * 0.16 * fade)

with wave.open(sys.argv[1], "wb") as out:
    out.setnchannels(1)
    out.setsampwidth(2)
    out.setframerate(RATE)
    out.writeframes(b"".join(struct.pack("<h", int(max(-1, min(1, s)) * 32767)) for s in samples))
