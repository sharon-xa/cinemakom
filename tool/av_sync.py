#!/usr/bin/env python3
"""Picture against sound, and how long each frame stays on screen, on
Windows (docs/PLAYER_PERF.md §4, V5): play tool/cadence_clip.sh's clip made with
`beeps` (each frame shows its number; a 30 ms beep starts exactly when every
24th frame is due), then run this while it plays:

  tool/av_sync.py --monitor 0 --rate 300 --seconds 20 [--json out.json]

It watches the screen through Desktop Duplication (dxcam: each new frame
Windows composes, timed as it arrives) and records what the speakers are
sent (soundcard: WASAPI loopback of the default output), both on one clock
(time.perf_counter). Then:

- **Picture against sound:** for each beep, its start in the loopback minus
  the moment its frame (0, 24, 48, ...) came on screen. Positive: the sound
  comes after the picture. Loopback is what Windows hands the output device,
  before the device's own latency (a wireless headset adds some), so judge
  the app against plain mpv measured the same way, not against zero.
- **Cadence:** how many refreshes each frame stayed, as
  tool/screen_cadence.py reports it (`--rate` is the monitor's refresh rate).

Needs: pip install dxcam soundcard numpy (Windows only). The video must be
on the chosen monitor, in front, nothing moving over its middle.
"""
import argparse
import collections
import json
import os
import statistics
import sys
import threading
import time

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from screen_cadence import decode_row, report_runs  # noqa: E402


def find_rows(frame):
    """Three rows across the clip's bars (any row through the video crosses
    them all: the bars are full height), as offsets into a strip."""
    h, w = frame.shape
    for frac in np.linspace(0.3, 0.7, 41):
        y = int(h * frac)
        if decode_row(bytes(frame[y]), w) is not None:
            if y + 80 < h and all(
                    decode_row(bytes(frame[y + d]), w) is not None
                    for d in (40, 80)):
                return y
    return None


def gray_of(bgra):
    return bgra[:, :, 1]  # green: the clip's greys are equal in R, G and B


def record_audio(stop, blocks, rate):
    import soundcard as sc
    speaker = sc.default_speaker()
    mic = sc.get_microphone(id=str(speaker.name), include_loopback=True)
    print(f'sound: loopback of "{speaker.name}"', flush=True)
    with mic.recorder(samplerate=rate, blocksize=256) as rec:
        while not stop.is_set():
            data = rec.record(numframes=480)
            blocks.append((time.perf_counter(), data.mean(axis=1)))


def beep_onsets(blocks, rate):
    """When each beep starts, on the perf_counter clock. A block can't come
    before its samples were played, so the earliest (arrival - samples so
    far) is the best estimate of when sample 0 was handed out."""
    total, t0 = 0, None
    for t, d in blocks:
        total += len(d)
        est = t - total / rate
        t0 = est if t0 is None else min(t0, est)
    pcm = np.concatenate([d for _, d in blocks]) if blocks else np.zeros(0)
    loud = np.abs(pcm) > 0.1
    onsets, last = [], -rate
    for i in np.flatnonzero(loud):
        if i - last > rate // 5:  # 200 ms of quiet before: a new beep
            onsets.append(t0 + i / rate)
        last = i
    return onsets, float(np.max(np.abs(pcm))) if len(pcm) else 0.0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--monitor', type=int, default=0, help="dxcam's output index")
    ap.add_argument('--rate', type=float, required=True, help="the monitor's Hz")
    ap.add_argument('--seconds', type=float, default=20)
    ap.add_argument('--fps', type=float, default=24000 / 1001)
    ap.add_argument('--json', help='write the raw times here')
    a = ap.parse_args()

    import dxcam
    cam = dxcam.create(output_idx=a.monitor, output_color='BGRA')
    first = None
    deadline = time.time() + 5
    while first is None and time.time() < deadline:
        first = cam.grab()
    if first is None:
        sys.exit('no frame from the screen')
    g = gray_of(first)
    y = find_rows(g)
    if y is None:
        sys.exit("the clip's bars aren't on that monitor (in front, middle third)")
    w = g.shape[1]
    region = (0, y, w, y + 81)
    print(f'bars found at row {y} of {g.shape[0]}', flush=True)

    stop, blocks = threading.Event(), []
    audio = threading.Thread(target=record_audio, args=(stop, blocks, 48000))
    audio.start()
    # Only the time and three rows during the capture: decoding them here
    # would slow the loop (the app's window is recomposed every refresh,
    # ~300 updates a second) and blur the times it records.
    grabbed = []  # (time, three rows)
    end = time.perf_counter() + a.seconds
    while time.perf_counter() < end:
        f = cam.grab(region=region)
        if f is None:
            continue
        t = time.perf_counter()
        grabbed.append((t, gray_of(f)[[0, 40, 80]].copy()))
    stop.set()
    audio.join()
    del cam
    seen = []  # (time, frame number or None)
    for t, rows in grabbed:
        got = [decode_row(bytes(r), w) for r in rows]
        votes = collections.Counter(n for n in got if n is not None).most_common(1)
        seen.append((t, votes[0][0] if votes and votes[0][1] >= 2 else None))

    # Each frame number's first appearance.
    on, last, skipped, back = [], None, 0, 0
    for t, n in seen:
        if n is None or n == last:
            continue
        if last is not None:
            if n < last:
                back += 1
            elif n > last + 1:
                skipped += n - last - 1
        on.append((n, t))
        last = n
    print(f'{len(seen)} screen updates, {sum(n is None for _, n in seen)} unreadable; '
          f'frames {on[0][0] if on else "-"}..{on[-1][0] if on else "-"}: '
          f'skipped {skipped}, out of order {back}')
    runs = [round((on[i + 1][1] - on[i][1]) * a.rate) for i in range(1, len(on) - 1)]
    if runs:
        report_runs(runs, a.rate, a.fps)

    onsets, peak = beep_onsets(blocks, 48000)
    print(f'sound: {len(onsets)} beeps, peak {peak:.2f}')
    shown = {n: t for n, t in on}
    offsets = []
    for ta in onsets:
        best = None
        for n, t in shown.items():
            if n % 24 == 0 and (best is None or abs(ta - t) < abs(ta - best)):
                best = t
        if best is not None and abs(ta - best) < 0.5:
            offsets.append((ta - best) * 1000)
    if offsets:
        print(f'sound after picture: median {statistics.median(offsets):.1f} ms, '
              f'range {min(offsets):.1f} to {max(offsets):.1f}, '
              f'spread (stdev) {statistics.pstdev(offsets):.1f} ms, {len(offsets)} beeps')
        print('each:', ' '.join(f'{o:.0f}' for o in offsets))
    else:
        print('no beep matched a frame (is the clip made with `beeps`? sound on?)')
    if a.json:
        with open(a.json, 'w') as f:
            json.dump({'shown': on, 'onsets': onsets, 'offsets_ms': offsets,
                       'runs': runs, 'rate': a.rate}, f)


if __name__ == '__main__':
    main()
