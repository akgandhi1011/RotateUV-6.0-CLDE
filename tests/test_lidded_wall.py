"""Key caps, covers and D-shaped posts: lid(s) plus one wall strip.

Checks the actual cuts: both rims, one line down the hardest corner, nothing else,
and that every piece lies flat.
"""
import math, sys, tempfile
from pathlib import Path
import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import test_extruded_blocks as t


def corner(x, y, r, start, steps):
    """Rounded corner, or a sharp one when r is 0."""
    if not r: return [(x, y)]
    return [(x+r*math.cos(a), y+r*math.sin(a)) for a in (math.radians(start+90*k/steps) for k in range(steps+1))]


def shapes(steps):
    yield 'D shape', corner(-5, -6, 0, 0, 0)+corner(5, -6, 0, 0, 0)+[(5*math.cos(a), 4+5*math.sin(a)) for a in (math.pi*k/(2*steps+2) for k in range(2*steps+3))], True
    yield 'one rounded corner', corner(5, 3, 2, 0, steps)+[(-7, 5), (-7, -5), (7, -5)], True
    yield 'two rounded corners', corner(5, 3, 2, 0, steps)+corner(-5, 3, 2, 90, steps)+[(-7, -5), (7, -5)], True
    yield 'all corners rounded', corner(5, 3, 2, 0, steps)+corner(-5, 3, 2, 90, steps)+corner(-5, -3, 2, 180, steps)+corner(5, -3, 2, 270, steps), False


def post(outline, taper, rows, closed, groove):
    m = t.Mesh(1, 1, 1); m.v = []; m.f = []; n = len(outline); rings = []
    for k in range(rows+1):
        s = 1-taper*k/rows; rings.append(list(range(len(m.v), len(m.v)+n)))
        m.v += [np.array((x*s, y*s, 9.0*k/rows)) for x, y in outline]
    for a, b in zip(rings, rings[1:]):
        m.f += [[a[k], a[(k+1) % n], b[(k+1) % n], b[k]] for k in range(n)]
    m.f.append(list(rings[-1]))
    if groove: m.inset(len(m.f)-1, .9); m.extrude(len(m.f)-n-1, -.05)
    if closed: m.f.append(rings[0][::-1])
    return m, rings


def main():
    worker = Path(sys.argv[1]).resolve(); count = 0
    with tempfile.TemporaryDirectory() as folder:
        for steps in (2, 4, 8):
            for name, outline, hard in shapes(steps):
                n = len(outline); P = [np.array(p) for p in outline]
                bend = []
                for k in range(n):
                    a, b = P[k]-P[k-1], P[(k+1) % n]-P[k]; bend.append(math.degrees(math.acos(np.clip(a@b/np.linalg.norm(a)/np.linalg.norm(b), -1, 1))))
                for taper in (0, .15):
                    for rows in (1, 3):
                        for closed in (False, True):
                            for groove in (False, True):
                                for triangles in (False, True):
                                    m, rings = post(outline, taper, rows, closed, groove); V, F, o = m.variant(count % 7, triangles); count += 1
                                    what = '%s steps=%d taper=%s rows=%d closed=%s groove=%s triangles=%s' % (name, steps, taper, rows, closed, groove, triangles)
                                    S = t.run(worker, V, F, folder)
                                    if closed and not groove and name != 'D shape':   # a box with rounded edges: one net
                                        got = t.inspect(V, F, S, .01); assert got == (1, 0, 0), '%s: %s' % (what, got)
                                        continue
                                    want = {tuple(sorted((o[a], o[b]))) for r in (rings[-1:]+rings[:1]*closed) for a, b in zip(r, r[1:]+r[:1])}
                                    assert want <= S, '%s: %d rim edges not cut' % (what, len(want-S))
                                    back = {q: i for i, q in enumerate(o)}
                                    col = {tuple(sorted((back[a] % n, back[b] % n))) for a, b in S-want if back[a] < n*(rows+1) and back[b] < n*(rows+1)}
                                    assert len(S-want) == rows and len(col) == 1 and len(set(next(iter(col)))) == 1, '%s: wall line is %s' % (what, sorted(S-want))
                                    k = next(iter(col))[0]
                                    if hard: assert bend[k] > max(bend)-3, '%s: line at a %.0f degree corner, hardest is %.0f' % (what, bend[k], max(bend))
                                    if not groove:
                                        got = t.inspect(V, F, S, .01); assert got == (2+closed, 0, 0), '%s: %s' % (what, got)
        text = (HERE/'primitives'/'lidded_cap.obj').read_text().splitlines()
        V = [np.array(list(map(float, l.split()[1:4]))) for l in text if l.startswith('v ')]
        rows = [[tuple(int(x) for x in q.split('/')[:2]) for q in l.split()[1:]] for l in text if l.startswith('f ')]
        sides = {}
        for f in rows:
            for a, b in zip(f, f[1:]+f[:1]):
                a, b = sorted((a, b)); sides.setdefault((a[0]-1, b[0]-1), set()).add((a[1], b[1]))
        S = t.run(worker, V, [[c[0]-1 for c in f] for f in rows], folder)
        assert S == {e for e, uv in sides.items() if len(uv) > 1}, 'not the artist\'s seams'
    print('PASS %d lidded walls + the artist\'s key cap, seam for seam' % count)


if __name__ == '__main__':
    main()
