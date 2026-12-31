"""Boxes with thin ribs or grooves running round them: one piece per side.

Every side must be a single piece, two sides must never share one, and anything
left over may only be a tiny end face of a rib.
"""
import itertools, sys, tempfile
from pathlib import Path
import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import test_extruded_blocks as t
from test_boxes_plates import reference


def ribbed(size, ribs, width, height, taper, rows, closed):
    """Union of a box and thin slabs round it, or the box less those slabs."""
    half = [s/2 for s in size]; lines = []
    for k in range(3):
        c = {-half[k], half[k], -half[k]-height, half[k]+height}
        if k in ribs: c |= {-width/2, width/2}
        if k == 2: c |= {-half[2]+size[2]*j/rows for j in range(1, rows)}
        lines.append(sorted(c))
    def solid(c):
        mid = [(lines[k][c[k]]+lines[k][c[k]+1])/2 if 0 <= c[k] < len(lines[k])-1 else 1e9 for k in range(3)]
        if not closed and mid[2] < -half[2]: return False             # ribs stop at the open end
        if height < 0: return all(abs(mid[k]) < half[k] for k in range(3)) and not any(
            abs(mid[a]) < width/2 and any((abs(mid[k]) if closed or k < 2 else mid[k]) > half[k]+height for k in range(3) if k != a) for a in ribs)
        if all(abs(mid[k]) < half[k] for k in range(3)): return True
        return any(abs(mid[a]) < width/2 and all(abs(mid[k]) < half[k]+height for k in range(3)) for a in ribs)
    m = t.Mesh(1, 1, 1); m.v = []; m.f = []; ids = {}
    def vertex(c):
        if c not in ids:
            ids[c] = len(m.v); p = np.array([lines[k][c[k]] for k in range(3)]); p[:2] *= 1-taper*(p[2]/size[2]+.5); m.v.append(p)
        return ids[c]
    for c in itertools.product(*(range(len(l)-1) for l in lines)):
        if not solid(c): continue
        for k in range(3):
            for s in (0, 1):
                n = list(c); n[k] += 2*s-1
                if solid(tuple(n)): continue
                a, b = (k+1) % 3, (k+2) % 3; f = []
                for x, y in ((0, 0), (1, 0), (1, 1), (0, 1)):
                    q = list(c); q[k] += s; q[a] += x; q[b] += y; f.append(vertex(tuple(q)))
                if not closed and k == 2 and s == 0 and c[2] == lines[2].index(-half[2]) and all(
                        abs(lines[a][c[a]]+lines[a][c[a]+1])/2 < half[a] for a in (0, 1)): continue
                m.f.append(f if s else f[::-1])
    used = sorted({k for f in m.f for k in f}); ix = {k: i for i, k in enumerate(used)}
    m.v = [m.v[k] for k in used]; m.f = [[ix[k] for k in f] for f in m.f]
    return m


def main():
    worker = Path(sys.argv[1]).resolve(); count = 0
    with tempfile.TemporaryDirectory() as folder:
        for size, ribs, height, taper, rows, closed in itertools.product(
                ((10, 8, 12), (20, 9, 9)), ((0,), (0, 1), (0, 1, 2)), (.08, -.08), (0, .15), (1, 2), (False, True)):
            m = ribbed(size, ribs, .1, height, taper, rows, closed); V, F, o = m.variant(count % 6, False); count += 1
            what = 'size=%s ribs=%s height=%s taper=%s rows=%d closed=%s' % (size, ribs, height, taper, rows, closed)
            S = t.run(worker, V, F, folder)
            sides = {}
            for i, f in enumerate(F):
                for a, b in zip(f, f[1:]+f[:1]): sides.setdefault(tuple(sorted((a, b))), []).append(i)
            own = {}; pieces = []
            for s in range(len(F)):
                if s in own: continue
                own[s] = len(pieces); todo = [s]; pieces.append([])
                while todo:
                    i = todo.pop(); pieces[-1].append(i)
                    for a, b in zip(F[i], F[i][1:]+F[i][:1]):
                        e = tuple(sorted((a, b)))
                        if e not in S:
                            for j in sides[e]:
                                if j not in own: own[j] = own[s]; todo.append(j)
            normal = [sum(np.cross(V[f[k]]-V[f[0]], V[f[k+1]]-V[f[0]]) for k in range(1, len(f)-1))/2 for f in F]
            area = [np.linalg.norm(n) for n in normal]; real = 0
            for p in pieces:
                big = [normal[i]/area[i] for i in p if area[i] > 1.5]
                if not big: assert sum(area[i] for i in p) < .3, '%s: a loose piece of area %.2f' % (what, sum(area[i] for i in p)); continue
                real += 1
                assert min(a@b for a in big for b in big) > .9, '%s: two sides in one piece' % what
            assert real == 5+closed, '%s: %d sides, expected %d' % (what, real, 5+closed)
        V, F, own = reference('ribbed_cover'); S = t.run(worker, V, F, folder)
        assert S == own, 'ribbed cover: not the artist\'s seams'
    print('PASS %d ribbed boxes + the artist\'s cover, seam for seam' % count)


if __name__ == '__main__':
    main()
