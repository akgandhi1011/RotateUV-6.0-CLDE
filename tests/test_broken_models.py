#!/usr/bin/env python3
"""A damaged or complicated model must still get seams: no refusal, no crash, no hang,
and only edges that exist on the model's own polygons."""
import collections, math, random, subprocess, sys, tempfile, time
from pathlib import Path

import numpy as np
sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_extruded_blocks as t
import test_lathed
from test_chamferbox_segments import grid


def clean(r):
    k = r.randrange(6)
    if k == 0:
        m = t.Mesh(3, 3, 2); return m.v, m.f
    if k == 1:
        m = grid(10, 8, 6, 1, r.randint(1, 5), 2, 2, 1); return m.v, m.f
    if k == 2:
        n = r.choice((8, 12, 20)); m, _ = test_lathed.turned([(5, 0), (5, 4), (8, 4), (8, 9), (3, 9), (3, 14)], n, 1, 1); return m.v, m.f
    if k == 3:                                                    # ball
        n = 12; m, _ = test_lathed.turned([(0, -5)] + [(5 * math.sin(a), -5 * math.cos(a)) for a in (math.pi * i / 8 for i in range(1, 8))] + [(0, 5)], n); return m.v, m.f
    if k == 4:                                                    # wavy sheet
        V = [np.array((i, j, math.sin(i) * math.cos(j))) for i in range(9) for j in range(9)]
        return V, [[i * 9 + j, i * 9 + 9 + j, i * 9 + 10 + j, i * 9 + j + 1] for i in range(8) for j in range(8)]
    n, k = 16, 8                                                  # ring
    V = [np.array(((6 + 2 * math.cos(2 * math.pi * b / k)) * math.cos(2 * math.pi * a / n), (6 + 2 * math.cos(2 * math.pi * b / k)) * math.sin(2 * math.pi * a / n), 2 * math.sin(2 * math.pi * b / k))) for a in range(n) for b in range(k)]
    return V, [[a * k + b, (a + 1) % n * k + b, (a + 1) % n * k + (b + 1) % k, a * k + (b + 1) % k] for a in range(n) for b in range(k)]


def break_it(V, F, r):
    V = [np.array(v, float) for v in V]; F = [list(f) for f in F]; done = []
    for _ in range(r.randint(1, 4)):
        k = r.choice(('weld', 'flat', 'twice', 'self', 'fin', 'drop', 'double', 'flip', 'noise', 'soup', 'straight', 'bowtie', 'loose', 'second'))
        done.append(k); f = r.choice(F)
        if k == 'weld': V[f[0]] = V[f[1]].copy()                  # two points in one place
        if k == 'flat':                                           # whole polygon without area
            for v in f[1:]: V[v] = V[f[0]].copy()
        if k == 'straight':                                       # polygon squeezed to a line
            for i, v in enumerate(f): V[v] = V[f[0]] + np.array((i * .1, 0, 0))
        if k == 'twice': f.insert(1, f[0])
        if k == 'self': f += [r.choice(F)[0], f[0]] if r.random() < .5 else [f[1]]
        if k == 'fin': V.append(V[f[0]] + np.array((1., 2., 1.))); F.append([f[0], f[1], len(V) - 1])
        if k == 'drop': F = [x for x in F if r.random() > .15] or F
        if k == 'double': F.append(list(f))
        if k == 'flip': F = [x[::-1] if r.random() < .2 else x for x in F]
        if k == 'noise': V = [v + np.array([r.uniform(-.4, .4) for _ in range(3)]) for v in V]
        if k == 'soup': F += [r.sample(range(len(V)), r.choice((3, 4, 5))) for _ in range(5)]
        if k == 'bowtie' and len(f) > 3: f[1], f[2] = f[2], f[1]
        if k == 'loose': V.append(np.array((99., 99., 99.)))
        if k == 'second':
            b = len(V); W, G = clean(r); V += [np.array(w, float) + 20 for w in W]; F += [[a + b for a in g] for g in G]
    return V, F, done


def blob(n, rough, holes, seed=1):
    """a lumpy closed body, like a rock or a scan"""
    q = np.random.default_rng(seed); r = random.Random(seed); m = n // 2
    V = np.array([(0, 0, -1)] + [(math.sin(math.pi * i / m) * math.cos(2 * math.pi * j / n), math.sin(math.pi * i / m) * math.sin(2 * math.pi * j / n), -math.cos(math.pi * i / m)) for i in range(1, m) for j in range(n)] + [(0, 0, 1)], float)
    V = V * (1 + .25 * np.sin(V @ (q.normal(size=(6, 3)) * 3).T).sum(1) / 3)[:, None] + q.normal(size=V.shape) * rough / n
    g = lambda i, j: 1 + (i - 1) * n + j % n
    F = [[0, g(1, j + 1), g(1, j)] for j in range(n)] + [[len(V) - 1, g(m - 1, j), g(m - 1, j + 1)] for j in range(n)]
    F += [[g(i, j), g(i, j + 1), g(i + 1, j + 1), g(i + 1, j)] for i in range(1, m - 1) for j in range(n)]
    return V * 50, [f for f in F if r.random() >= holes]


def opens_flat(F, S):
    """pieces, and whether each one is open (has a border) with no handle left"""
    cut = {tuple(sorted(e)) for e in S}; group = list(range(len(F))); first = {}; free = []
    def find(a):
        while group[a] != a: group[a] = group[group[a]]; a = group[a]
        return a
    for i, f in enumerate(F):
        for k in range(len(f)):
            e = tuple(sorted((f[k], f[(k + 1) % len(f)])))
            if e in first and e not in cut: group[find(i)] = find(first[e]); free.append((i, first[e], e))
            first[e] = i
    corner = {(i, v): (i, v) for i, f in enumerate(F) for v in f}
    def at(a):
        while corner[a] != a: corner[a] = corner[corner[a]]; a = corner[a]
        return a
    for i, j, e in free:
        for v in e: corner[at((i, v))] = at((j, v))
    count = collections.defaultdict(lambda: [0, 0, 0])            # corners, edges, faces
    for c in corner:
        if at(c) == c: count[find(c[0])][0] += 1
    for i, f in enumerate(F): count[find(i)][1] += len(f); count[find(i)][2] += 1
    for i, j, e in free: count[find(i)][1] -= 1
    return len(count), all(v - e + f <= 1 for v, e, f in count.values())


def rough_models(worker, tmp):
    bad = 0
    for n in (40, 60, 120, 200):
        for rough in (1, 2, 3):
            for holes in (0, .02):
                V, F = blob(n, rough, holes); start = time.time(); S = t.run(worker, V, F, tmp); spent = time.time() - start
                pieces, flat = opens_flat(F, S)
                if not flat or spent > 20 or len(S) > 12 * n:
                    bad += 1; print('FAIL rough', n, rough, holes, 'seams', len(S), 'pieces', pieces, flat, '%.1f s' % spent)
    print('%s 24 rough closed models opened with few cuts' % ('FAIL' if bad else 'PASS'))
    return bad


def main():
    worker = sys.argv[1]; count = int(sys.argv[2]) if len(sys.argv) > 2 else 1500
    flags = sys.argv[3:]; codes = collections.Counter(); why = collections.Counter(); slowest = 0
    with tempfile.TemporaryDirectory() as tmp:
        rough = rough_models(worker, tmp) if not flags else 0
        a, b = tmp + '/m.obj', tmp + '/m.seams'
        for seed in range(count):
            r = random.Random(seed); V, F, done = break_it(*clean(r), r)
            with open(a, 'w') as o:
                for v in V: o.write('v %.6g %.6g %.6g\n' % tuple(v))
                for f in F: o.write('f ' + ' '.join(str(x + 1) for x in f) + '\n')
            Path(b).unlink(missing_ok=True); start = time.time()
            try: p = subprocess.run([worker, a, b, *flags], capture_output=True, text=True, timeout=30); code = p.returncode; said = p.stderr
            except subprocess.TimeoutExpired: code = 'hang'; said = ''
            slowest = max(slowest, time.time() - start)
            if code == 0:
                own = {tuple(sorted((f[i], f[(i + 1) % len(f)]))) for f in F for i in range(len(f))}
                S = [tuple(sorted((int(l.split()[1]) - 1, int(l.split()[2]) - 1))) for l in open(b) if l.startswith('SEAM ')]
                if not all(s in own and s[0] != s[1] for s in S): code = 'wrong edge'
            codes[code] += 1
            if code != 0: why[(code, ' '.join(w for w in said.strip().split('\n')[-1].split() if not w.isdigit())[:70])] += 1; last = (seed, done)
    bad = count - codes[0]
    print('%s %d of %d damaged models got seams, slowest %.1f s' % ('FAIL' if bad else 'PASS', codes[0], count, slowest), dict(codes) if bad else '')
    for w, n in why.most_common(8): print('   ', n, w)
    if bad: print('    last', last)
    return 1 if bad or rough else 0


if __name__ == '__main__':
    sys.exit(main())
