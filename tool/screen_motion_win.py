#!/usr/bin/env python3
"""Windows: how a list moved on screen, refresh by refresh, captured live
(docs/DESKTOP.md §8.13). tool/screen_motion.py does the same from a
recording on Linux.

  python tool/screen_motion_win.py MONITOR X Y W H SECONDS [-o raw.txt]
  python tool/screen_motion_win.py --read raw.txt

Captures a strip of one monitor (dxcam's output index; X Y W H in that
monitor's pixels) at every refresh through Desktop Duplication for SECONDS,
finds how far each refresh moved the strip (phase correlation), and sums up
each scrolling stretch:
  still mid-scroll  refreshes that didn't move between two that did;
  step change/mean  the mean change in pixels moved from one refresh to the
                    next, over the mean (0 is a perfectly even glide);
  lurches           a refresh that moved more than twice the one before
                    plus 4 px (making up for a stall).
Then one line of the steps: a `.` is a refresh that stood still.

Crop a strip that scrolls (posters, not the top bar or the frame-rate
panel), start this, then scroll: tool/windows_input.ps1 sends real wheel
notches. -o keeps the raw lines (refresh, mean change, pixels moved) for
--read later. Needs: pip install dxcam numpy.
"""
import sys
import time


def capture(monitor, x, y, w, h, seconds):
    import dxcam
    import numpy as np
    cam = dxcam.create(output_idx=monitor, output_color='BGRA')
    cam.start(region=(x, y, x + w, y + h), target_fps=0, video_mode=False)
    frames, last = [], None
    end = time.perf_counter() + seconds
    while time.perf_counter() < end:
        f = cam.get_latest_frame()
        if f is not None and f is not last:
            frames.append(f[:, :, 1].astype(np.float32))
            last = f
    cam.stop()
    win = np.outer(np.hanning(h), np.hanning(w)).astype(np.float32)

    def shift(a, b):
        fa = np.fft.rfft2((a - a.mean()) * win)
        fb = np.fft.rfft2((b - b.mean()) * win)
        r = fa * np.conj(fb)
        r /= np.abs(r) + 1e-6
        col = np.fft.irfft2(r, s=a.shape)[:, 0]
        i = int(np.argmax(col))
        return -(i if i < h // 2 else i - h)

    rows = []
    for i in range(1, len(frames)):
        d = float(np.abs(frames[i] - frames[i - 1]).mean())
        rows.append((i, d, shift(frames[i], frames[i - 1]) if d > 0.8 else 0))
    return rows


def read(path):
    rows = []
    for line in open(path):
        p = line.split()
        if len(p) == 3 and p[0].isdigit():
            rows.append((int(p[0]), float(p[1]), int(p[2])))
    return rows


def summary(rows):
    moving = [abs(dy) if d > 0.8 else 0 for _, d, dy in rows]
    # A stretch runs from a move to the last move, through fewer than 10
    # still refreshes in a row.
    stretches, cur, still = [], [], 0
    for m in moving:
        if m:
            if cur and still:
                cur += [0] * still
            cur.append(m)
            still = 0
        elif cur:
            still += 1
            if still >= 10:
                stretches.append(cur)
                cur, still = [], 0
    if cur:
        stretches.append(cur)
    moves = [m for m in moving if m]
    print(f'{len(rows) + 1} refreshes captured, {len(moves)} moved, '
          f'{sum(moves)} px in all')
    for s in stretches:
        if len(s) < 20:
            continue
        z = s.count(0)
        ch = [abs(s[i] - s[i - 1]) for i in range(1, len(s))]
        mean = sum(s) / len(s)
        lurches = sum(1 for i in range(1, len(s))
                      if s[i - 1] and s[i] > 2 * s[i - 1] + 4)
        print(f'{len(s)} refreshes, {sum(s)} px, still mid-scroll {z} '
              f'({100 * z / len(s):.0f}%), mean step {mean:.1f}, max {max(s)}, '
              f'step change/mean {sum(ch) / len(ch) / max(mean, 1e-6):.2f}, '
              f'lurches {lurches}')
        print('   ', ' '.join(str(v) if v else '.' for v in s[:160]))
    if not any(len(s) >= 20 for s in stretches) and moves:
        # Jumps a notch at a time (no glide): no stretch to sum up.
        from collections import Counter
        print('no glide: steps', Counter(moves).most_common(6))


def main():
    a = sys.argv[1:]
    if a[:1] == ['--read'] and len(a) == 2:
        summary(read(a[1]))
        return
    if len(a) not in (6, 8) or (len(a) == 8 and a[6] != '-o'):
        sys.exit(__doc__)
    monitor, x, y, w, h = (int(v) for v in a[:5])
    rows = capture(monitor, x, y, w, h, float(a[5]))
    if len(a) == 8:
        with open(a[7], 'w') as f:
            for i, d, dy in rows:
                f.write(f'{i} {d:6.2f} {dy}\n')
    summary(rows)


if __name__ == '__main__':
    main()
