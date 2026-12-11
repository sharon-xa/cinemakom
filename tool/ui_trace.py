#!/usr/bin/env python3
"""The slow UI frames of a profile build and what ran in them, from its VM
service (docs/DESKTOP.md §8.11, §8.13).

  python tool/ui_trace.py ws://127.0.0.1:PORT/TOKEN=/ws SECONDS [MIN_MS]

Start the app with `fvm flutter run --profile -d <linux|windows>` and pass
the VM service address it prints (http:// becomes ws://, with /ws added).
For SECONDS it records the timeline (widget builds and layouts on) and CPU
samples while you reproduce the problem, then lists the UI frames of MIN_MS
or more (default 30) and, for the four slowest, the longest spans inside,
long spans on other threads, and the functions sampled most. A frame
missing here while the screen stalled was a pause (nothing asked for a
frame), not a slow frame. Needs: pip install websocket-client.
"""
import collections
import json
import sys
import time

import websocket


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    url, seconds = sys.argv[1], float(sys.argv[2])
    min_ms = float(sys.argv[3]) if len(sys.argv) > 3 else 30
    ws = websocket.create_connection(url, timeout=120)
    n = 0

    def call(method, **params):
        nonlocal n
        n += 1
        ws.send(json.dumps({'jsonrpc': '2.0', 'id': str(n),
                            'method': method, 'params': params}))
        while True:
            r = json.loads(ws.recv())
            if r.get('id') == str(n):
                if 'error' in r:
                    print('ERR', method, r['error'].get('message'),
                          file=sys.stderr)
                return r.get('result', {})

    vm = call('getVM')
    iso = [i for i in vm['isolates'] if 'main' in i['name']][0]['id']
    for ext in ('ext.flutter.profileWidgetBuilds',
                'ext.flutter.profileRenderObjectLayouts'):
        call(ext, isolateId=iso, enabled='true')
    call('setVMTimelineFlags', recordedStreams=['Dart', 'Embedder', 'GC'])
    call('clearVMTimeline')
    call('clearCpuSamples', isolateId=iso)
    t0 = call('getVMTimelineMicros')['timestamp']
    print('recording', flush=True)
    time.sleep(seconds)
    events = call('getVMTimeline')['traceEvents']
    print(f'{len(events)} timeline events')

    stacks = collections.defaultdict(list)
    spans = []  # (thread, name, start µs, duration µs)
    for e in events:
        ph = e.get('ph')
        if ph == 'X':
            spans.append((e['tid'], e['name'], e['ts'], e.get('dur', 0)))
        elif ph == 'B':
            stacks[e['tid']].append(e)
        elif ph == 'E' and stacks[e['tid']]:
            b = stacks[e['tid']].pop()
            spans.append((e['tid'], b['name'], b['ts'], e['ts'] - b['ts']))
    ui = [s for s in spans if s[1] == 'Animator::BeginFrame'] or \
        [s for s in spans if s[1] == 'Frame']
    slow = sorted([s for s in ui if s[3] / 1000 >= min_ms], key=lambda s: -s[3])
    print(f'{len(ui)} UI frames, {len(slow)} of {min_ms} ms or more:',
          [round(s[3] / 1000) for s in slow[:20]])

    for tid, name, ts, dur in slow[:4]:
        inside = [s for s in spans if s[0] == tid and s[2] >= ts
                  and s[2] + s[3] <= ts + dur and s[1] != name]
        total = collections.Counter()
        for s in inside:
            total[s[1]] += s[3]
        print(f'\n== {name} {dur / 1000:.0f} ms at +{(ts - t0) / 1e6:.2f} s; '
              'longest inside (total ms):')
        for nm, d in total.most_common(25):
            print(f'   {d / 1000:8.1f}  {nm}')
        other = [s for s in spans if s[0] != tid and s[2] < ts + dur
                 and s[2] + s[3] > ts and s[3] > 5000]
        for s in sorted(other, key=lambda s: -s[3])[:5]:
            print(f'   [other thread {s[0]}] {s[3] / 1000:.1f} {s[1]}')

        cpu = call('getCpuSamples', isolateId=iso, timeOriginMicros=ts,
                   timeExtentMicros=dur)
        funcs = cpu.get('functions', [])

        def fname(i):
            f = funcs[i]['function']
            if not isinstance(f, dict):
                return str(f), ''
            owner = f.get('owner', {}).get('name', '')
            nm = f.get('name', '?')
            uri = funcs[i].get('resolvedUrl', '').split('/')[-1]
            return (f'{owner}.{nm}' if owner else nm), uri

        incl, excl = collections.Counter(), collections.Counter()
        samples = cpu.get('samples', [])
        for smp in samples:
            st = smp.get('stack', [])
            if st:
                excl[fname(st[0])] += 1
            for i in set(st):
                incl[fname(i)] += 1
        print(f'   CPU samples: {len(samples)}; top by self:')
        for (nm, uri), c in excl.most_common(12):
            print(f'     {c:5d} {nm}  ({uri})')
        print('   top by inclusive (framework plumbing left out):')
        shown = 0
        for (nm, uri), c in incl.most_common(500):
            if shown >= 25:
                break
            if uri in ('framework.dart', 'binding.dart', 'zone.dart',
                       'platform_dispatcher.dart', 'hooks.dart'):
                continue
            print(f'     {c:5d} {nm}  ({uri})')
            shown += 1


if __name__ == '__main__':
    main()
