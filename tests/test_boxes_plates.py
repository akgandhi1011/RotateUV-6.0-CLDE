"""Plain and chamfered boxes open as one net; thin plates as a butterfly and a strip."""
import itertools, math, random, sys, tempfile
from pathlib import Path
import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import test_extruded_blocks as t
import test_chamfered_blocks as c


def plate(outline, thick, missing=()):
    n = len(outline); m = t.Mesh(1, 1, 1)
    m.v = [np.array((x, y, z)) for z in (0, thick) for x, y in outline]
    m.f = [list(range(n))[::-1], list(range(n, 2*n))]
    m.f += [[k, (k+1) % n, n+(k+1) % n, n+k] for k in range(n) if k not in missing]
    return m


def reference(name):
    text = (HERE/'primitives'/(name+'.obj')).read_text().splitlines()
    V = [np.array(list(map(float, l.split()[1:4]))) for l in text if l.startswith('v ')]
    rows = [[tuple(int(x) for x in q.split('/')[:2]) for q in l.split()[1:]] for l in text if l.startswith('f ')]
    sides = {}
    for f in rows:
        for a, b in zip(f, f[1:]+f[:1]):
            a, b = sorted((a, b)); sides.setdefault((a[0]-1, b[0]-1), set()).add((a[1], b[1]))
    return V, [[q[0]-1 for q in f] for f in rows], {e for e, uv in sides.items() if len(uv) > 1}


def main():
    worker = Path(sys.argv[1]).resolve(); count = 0; r = random.Random(3)
    with tempfile.TemporaryDirectory() as folder:
        def check(m, pieces, seams, what):
            for triangles in (False, True):
                V, F, o = m.variant(r.randrange(9), triangles); S = t.run(worker, V, F, folder); got = t.inspect(V, F, S, .01)
                assert got == (pieces, 0, 0), '%s triangles=%s: %s' % (what, triangles, got)
                assert seams is None or len(S) == seams, '%s: %d seams, expected %d' % (what, len(S), seams)
        for size in ((1, 1, 1), (1.08, .75, 2.28), (9, 2, 3), (4, 5, 6), (30, 3, 3), (8, 6, 3)):
            check(t.Mesh(*size), 1, 7, 'box %s' % (size,)); count += 1
        for seg in (1, 2, 4):
            for k in range(12):
                edges = r.sample(c.E12, (1, 2, 4, 12)[k % 4]); P, F = c.body((60, 50, 40), edges, r.choice((2, 5)), seg)
                m = t.Mesh(1, 1, 1); m.v = list(P); m.f = F
                check(m, 1, None, 'chamfered box %d seg%d' % (len(edges), seg)); count += 1
        shapes = {'wedge': [(0, 0), (10, 0), (10, 15), (8.3, 15)], 'plank': [(0, 0), (12, 0), (12, 5), (0, 5)], 'triangle': [(0, 0), (9, 0), (2, 7)],
                  'hexagon': [(5*math.cos(math.pi/3*k), 6*math.sin(math.pi/3*k)) for k in range(6)], 'L shape': [(0, 0), (12, 0), (12, 3), (4, 3), (4, 9), (0, 9)]}
        for name, outline in shapes.items():
            n = len(outline); length = [math.dist(outline[k], outline[(k+1) % n]) for k in range(n)]; spine = length.index(max(length))
            for thick in (.1, .4, 1):
                check(plate(outline, thick), 2, 2*(n-1)+2, 'plate %s %s' % (name, thick)); count += 1
            left = [k for k in range(n) if k not in (spine, (spine+1) % n)]           # only one neighbour wall remains
            tail = length[(spine+1) % n] <= .25*length[spine]
            check(plate(outline, .4, left), 1 if tail else 2, 2 if tail else 3, 'open plate '+name); count += 1
        import test_lathed as turned
        for n in (8, 12, 16, 24, 40):                                  # round bodies are neither
            for h in (2, 6, 30):
                m, rings = turned.turned([(5, 0), (5, h)], n, 1, 1); check(m, 3, 2*n+1, 'cylinder %d sides, %d high' % (n, h)); count += 1
        V, F, own = reference('plain_box'); S = t.run(worker, V, F, folder)
        assert len(S) == len(own) == 7 and t.inspect(V, F, S, .01) == (1, 0, 0), 'plain box: %d seams' % len(S)
        V, F, own = reference('thin_plates'); S = t.run(worker, V, F, folder)
        assert S == own, 'thin plates: not the artist\'s seams'
    print('PASS %d boxes and plates + 2 artist models' % count)


if __name__ == '__main__':
    main()
