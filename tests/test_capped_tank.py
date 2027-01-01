#!/usr/bin/env python3
"""OilTank, Capsule, Spindle: two cap rims and one straight line, and for one tank
exactly the same edges whatever the cap height, blend, pose or triangulation."""
import math, sys, tempfile
from pathlib import Path

import numpy as np
sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_extruded_blocks as t

HEIGHTS = (.03, .05, .1, .2, .3, .4, .5, .6, .7, .8, .9, .97, 1.0)


def turned(profile, sides):
    V, F, L = [], [], []
    for r, z in profile:
        if r < 1e-9:
            L.append([len(V)]); V.append(np.array((0., 0., z)))
        else:
            L.append(list(range(len(V), len(V) + sides)))
            V += [np.array((r * math.cos(2 * math.pi * k / sides), r * math.sin(2 * math.pi * k / sides), z)) for k in range(sides)]
    for a, b in zip(L, L[1:]):
        for k in range(sides):
            j = (k + 1) % sides
            F.append([a[0], b[j], b[k]] if len(a) == 1 else [a[k], a[j], b[0]] if len(b) == 1 else [a[k], a[j], b[j], b[k]])
    return V, F


def tank(c, sides, rows, kind, h=4.):
    """cap outline from the pole to the wall, and how many of its rings belong to the cap"""
    steps = max(2, sides // 3); ball = (1 + c * c) / (2 * c)
    if kind == 'spindle':
        cap = [(0, 0), (1, c)]
    elif kind == 'blend':
        w = .15; zc = ball - math.sqrt((ball - w) ** 2 - (1 - w) ** 2); d = math.atan2(1 - w, ball - zc)
        cap = [(ball * math.sin(d * k / steps), ball - ball * math.cos(d * k / steps)) for k in range(steps + 1)]
        cap += [(1 - w + w * math.sin(a), zc - w * math.cos(a)) for a in (d + (math.pi / 2 - d) * k / 3 for k in (1, 2, 3))]
    else:
        d = math.asin(min(1, 1 / ball))
        cap = [(ball * math.sin(d * k / steps), ball - ball * math.cos(d * k / steps)) for k in range(steps + 1)]
    z = cap[-1][1]
    V, F = turned(cap + [(1, z + (h - 2 * z) * k / rows) for k in range(1, rows)] + [(r, h - q) for r, q in cap[::-1]], sides)
    return [v * 30 for v in V], F, len(cap) - 1


def main():
    worker = sys.argv[1]; checked = failed = 0
    Q = np.linalg.qr(np.random.default_rng(4).normal(size=(3, 3)))[0]; Q *= np.sign(np.linalg.det(Q))
    with tempfile.TemporaryDirectory() as tmp:
        for kind in ('tank', 'blend', 'spindle'):
            for sides in (8, 12, 18, 24, 32):
                for rows in (1, 3, 4):
                    for pose in ('straight', 'rotated', 'triangles'):
                        first = None
                        for c in HEIGHTS:
                            if kind == 'blend' and not .15 <= c < .95: continue
                            V, F, rim = tank(c, sides, rows, kind)
                            ring = lambda i: set(range(1 + sides * (i - 1), 1 + sides * i))
                            if pose == 'rotated': V = [Q @ v + [40, -9, 13] for v in V]
                            if pose == 'triangles': F = [x for f in F for x in ([f] if len(f) == 3 else [[f[0], f[1], f[2]], [f[0], f[2], f[3]]])]
                            S = {tuple(sorted(e)) for e in t.run(worker, V, F, tmp)}; checked += 1
                            A, B = ring(rim), ring(rim + rows)
                            rims = sum(a in A and b in A for a, b in S), sum(a in B and b in B for a, b in S)
                            line = sorted((a, b) for a, b in S if not ((a in A and b in A) or (a in B and b in B)))
                            ok = rims == (sides, sides) and len(line) == rows and all(b - a == sides for a, b in line) and all(line[i][1] == line[i + 1][0] for i in range(rows - 1))
                            first = first or S
                            if not ok or S != first:
                                failed += 1; print('FAIL', kind, 'sides', sides, 'rows', rows, pose, 'cap', c, len(S), 'moved' if ok else 'shape')
    print(f"{'FAIL' if failed else 'PASS'} {checked - failed} of {checked} capped tanks: two rims and one line, the same at every cap height")
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
