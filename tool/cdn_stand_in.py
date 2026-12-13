#!/usr/bin/env python3
"""A local stand-in for the video CDN (docs/API.md §3), for the downloads
integration tests (integration_test/downloads_cdn_test.dart): the ways the
real one fails, on demand.

  front (--port, default 8790): answers 302 to node 0 with the same path and
      query, like cdn.shabakaty.com sends each file to its node. Control
      endpoints live here (below).
  nodes (--port + 1 ... --port + --nodes): serve one file the way the cndwN
      nodes do: single ranges (206), a strong ETag (the file's MD5, quoted),
      never Accept-Ranges, HEAD 403, If-Match 412 on a mismatch, 416 past the
      end, 503 when down (HAProxy's page).

The file is random bytes (--size-mib, a fixed seed per version). Each
connection is throttled to --rate bytes per second (?rate= overrides it for
one request; ?slowFrom=<byte>&slowRate=<bytes/s> throttles an answer that
starts at or past that byte to slowRate instead: the last of a download's
ranges finishes after the others; ?answerAfter=<ms> answers that late, as on
a weak connection).

Control (GET on the front; each answers JSON):
  /_meta                    size, etag, md5 of the file now, the node origins
  /_reset                   everything back to the start: file v1, nodes up
  /_node?i=<n|all>&up=0|1   node n (or every node) answers 503, or serves
  /_front?up=0|1            the front answers 503 itself (it does, at times)
  /_cut?after=<bytes>[&count=1][&then=change|down]
                            the next <count> node answers longer than <after>
                            stop cleanly after <after> body bytes; then the
                            file changes (new
                            bytes, new ETag), or the node that was cut goes
                            down
  /_silent?after=<bytes>    the next node answer longer than <after> stops
                            sending after <after> bytes and keeps the
                            connection open
  /_mute                    the next GET of more than one byte gets no answer
                            at all, its connection open
  /_corrupt                 the next node answer that holds the file's
                            middle byte sends it changed (one bit), the
                            ETag and size as always: a copy damaged on the
                            way, for the finished-file check (in ranges,
                            whichever range holds it, in any order)
  /_change                  the file changes now
  /_log                     every request so far

  tool/cdn_stand_in.py [--port 8790] [--nodes 3] [--size-mib 32] [--rate 8000000]
"""
import argparse
import hashlib
import json
import random
import re
import socket
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

ARGS = None
LOCK = threading.Lock()
LOG = []
STATE = {}


def make_file(version):
    rnd = random.Random(1000 + version)
    data = rnd.randbytes(ARGS.size_mib << 20)
    return data, '"%s"' % hashlib.md5(data).hexdigest()


def reset():
    data, etag = make_file(1)
    with LOCK:
        LOG.clear()
        STATE.clear()
        STATE.update(version=1, data=data, etag=etag,
                     down=set(), front_down=False, cuts=[], silent=[], mute=0,
                     corrupt=0)


def change():
    with LOCK:
        version = STATE['version'] + 1
    data, etag = make_file(version)
    with LOCK:
        STATE.update(version=version, data=data, etag=etag)


def log(entry):
    entry['t'] = round(time.time(), 3)
    with LOCK:
        LOG.append(entry)
    print(json.dumps(entry), flush=True)


def node_origin(i):
    return 'http://127.0.0.1:%d' % (ARGS.port + 1 + i)


HAPROXY_503 = (b'<html><body><h1>503 Service Unavailable</h1>\n'
               b'No server is available to handle this request.\n'
               b'</body></html>\n')


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    node = None  # None: the front

    def log_message(self, *a):
        pass

    def _send(self, status, headers=(), body=b''):
        self.send_response(status)
        for k, v in headers:
            self.send_header(k, v)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        if body and self.command != 'HEAD':
            self.wfile.write(body)

    def _json(self, obj):
        self._send(200, [('Content-Type', 'application/json')],
                   json.dumps(obj).encode())

    def _503(self):
        self.close_connection = True
        self._send(503, [('Content-Type', 'text/html'),
                         ('Connection', 'close')], HAPROXY_503)

    # The front: redirects and control.
    def _front(self):
        url = urlsplit(self.path)
        q = {k: v[-1] for k, v in parse_qs(url.query).items()}
        if url.path == '/_meta':
            with LOCK:
                data, etag = STATE['data'], STATE['etag']
            return self._json({'size': len(data), 'etag': etag,
                               'md5': hashlib.md5(data).hexdigest(),
                               'nodes': [node_origin(i)
                                         for i in range(ARGS.nodes)]})
        if url.path == '/_reset':
            reset()
            return self._json({'ok': True})
        if url.path == '/_node':
            up = q.get('up', '1') == '1'
            which = (range(ARGS.nodes) if q.get('i') == 'all'
                     else [int(q.get('i', '0'))])
            with LOCK:
                for i in which:
                    (STATE['down'].discard if up else STATE['down'].add)(i)
            return self._json({'down': sorted(STATE['down'])})
        if url.path == '/_front':
            with LOCK:
                STATE['front_down'] = q.get('up', '1') != '1'
            return self._json({'front_down': STATE['front_down']})
        if url.path == '/_cut':
            with LOCK:
                for _ in range(int(q.get('count', '1'))):
                    STATE['cuts'].append((int(q['after']), q.get('then')))
            return self._json({'cuts': len(STATE['cuts'])})
        if url.path == '/_silent':
            with LOCK:
                STATE['silent'].append(int(q['after']))
            return self._json({'silent': len(STATE['silent'])})
        if url.path == '/_mute':
            with LOCK:
                STATE['mute'] += 1
            return self._json({'mute': STATE['mute']})
        if url.path == '/_corrupt':
            with LOCK:
                STATE['corrupt'] += 1
            return self._json({'corrupt': STATE['corrupt']})
        if url.path == '/_change':
            change()
            return self._json({'etag': STATE['etag']})
        if url.path == '/_log':
            with LOCK:
                return self._json(list(LOG))
        log({'at': 'front', 'method': self.command, 'path': url.path,
             'range': self.headers.get('Range'),
             'ifMatch': self.headers.get('If-Match')})
        with LOCK:
            front_down = STATE['front_down']
        if front_down:
            return self._503()
        self._send(302, [('Location', node_origin(0) + self.path),
                         ('Cache-Control', 'no-cache')])

    # A node: the file.
    def _serve(self):
        url = urlsplit(self.path)
        q = {k: v[-1] for k, v in parse_qs(url.query).items()}
        if 'answerAfter' in q:
            time.sleep(float(q['answerAfter']) / 1000)
        rng = self.headers.get('Range')
        if_match = self.headers.get('If-Match')
        entry = {'at': 'node%d' % self.node, 'method': self.command,
                 'path': url.path, 'range': rng, 'ifMatch': if_match}
        with LOCK:
            down = self.node in STATE['down']
            data, etag = STATE['data'], STATE['etag']
        if down:
            entry['answer'] = 503
            log(entry)
            return self._503()
        if self.command == 'HEAD':
            entry['answer'] = 403
            log(entry)
            return self._send(403, [('Content-Type', 'application/xml')])
        if if_match is not None and if_match != etag:
            entry['answer'] = 412
            log(entry)
            return self._send(412, [('Content-Type', 'application/xml')])
        size = len(data)
        start, end, status = 0, size - 1, 200
        if rng:
            m = re.fullmatch(r'bytes=(\d*)-(\d*)', rng.strip())
            if not m:
                entry['answer'] = 416
                log(entry)
                return self._send(416, [('Content-Range', '*/%d' % size)])
            a, b = m.groups()
            if a == '':
                start, end = max(0, size - int(b)), size - 1
            else:
                start = int(a)
                end = min(int(b), size - 1) if b else size - 1
            if start >= size:
                entry['answer'] = 416
                log(entry)
                return self._send(416, [('Content-Range', '*/%d' % size)])
            status = 206
        with LOCK:
            muted = STATE['mute'] > 0 and end > start
            if muted:
                STATE['mute'] -= 1
        if muted:
            entry['muted'] = True
            log(entry)
            time.sleep(ARGS.silent_seconds)
            self.close_connection = True
            return
        # A cut or a silence is for an answer that reaches it: never a
        # probe's single byte.
        length = end - start + 1
        with LOCK:
            cut = (STATE['cuts'].pop(0)
                   if STATE['cuts'] and length > STATE['cuts'][0][0] else None)
            silent = (STATE['silent'].pop(0)
                      if STATE['silent'] and length > STATE['silent'][0]
                      else None)
            corrupt = (length > 1 and STATE['corrupt'] > 0 and
                       start <= size // 2 <= end)
            if corrupt:
                STATE['corrupt'] -= 1
        entry.update(answer=status, start=start, end=end)
        if cut:
            entry['cutAfter'], entry['then'] = cut
        if silent is not None:
            entry['silentAfter'] = silent
        if corrupt:
            entry['corrupt'] = size // 2
        log(entry)
        self.send_response(status)
        self.send_header('Content-Type', 'video/mp4')
        self.send_header('ETag', etag)
        self.send_header('Content-Length', str(end - start + 1))
        if status == 206:
            self.send_header('Content-Range',
                             'bytes %d-%d/%d' % (start, end, size))
        self.send_header('Server', 'ATS/9.2.3')
        self.end_headers()
        rate = float(q.get('rate', ARGS.rate))
        if 'slowFrom' in q and start >= int(q['slowFrom']):
            rate = float(q.get('slowRate', rate))
        limit = end - start + 1
        if cut:
            limit = min(limit, cut[0])
        if silent is not None:
            limit = min(limit, silent)
        sent, began, pos = 0, time.time(), start
        try:
            while sent < limit:
                n = min(256 << 10, limit - sent)
                chunk = data[pos:pos + n]
                if corrupt and pos <= size // 2 < pos + n:
                    chunk = bytearray(chunk)
                    chunk[size // 2 - pos] ^= 0x01
                self.wfile.write(chunk)
                pos += n
                sent += n
                ahead = sent / rate - (time.time() - began)
                if ahead > 0:
                    time.sleep(ahead)
            if silent is not None:
                self.wfile.flush()
                time.sleep(ARGS.silent_seconds)
            if cut:
                self.wfile.flush()
                if cut[1] == 'change':
                    change()
                elif cut[1] == 'down':
                    with LOCK:
                        STATE['down'].add(self.node)
                self.close_connection = True
                self.connection.shutdown(socket.SHUT_RDWR)
        except (BrokenPipeError, ConnectionResetError, OSError) as e:
            log({'at': 'node%d' % self.node, 'event': 'client-gone',
                 'sent': sent, 'error': type(e).__name__})
            self.close_connection = True

    def do_GET(self):
        return self._front() if self.node is None else self._serve()

    do_HEAD = do_GET


def serve(port, node):
    handler = type('H%s' % node, (Handler,), {'node': node})
    server = ThreadingHTTPServer(('127.0.0.1', port), handler)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()


def main():
    global ARGS
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--port', type=int, default=8790)
    ap.add_argument('--nodes', type=int, default=3)
    ap.add_argument('--size-mib', type=int, default=32)
    ap.add_argument('--rate', type=float, default=8e6)
    ap.add_argument('--silent-seconds', type=float, default=120)
    ARGS = ap.parse_args()
    reset()
    for i in range(ARGS.nodes):
        serve(ARGS.port + 1 + i, i)
    print(json.dumps({'ready': True, 'front': 'http://127.0.0.1:%d'
                      % ARGS.port, 'nodes': [node_origin(i)
                                             for i in range(ARGS.nodes)]}),
          flush=True)
    serve(ARGS.port, None)
    while True:
        time.sleep(3600)


if __name__ == '__main__':
    main()
