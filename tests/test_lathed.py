"""Turned parts: domed bolts, knobs, stepped shafts, with hard or filleted edges.

Checks the actual cuts: every hard ring is a seam, no other ring is, each section
is one piece, and each has exactly one straight line unless it is a flat cap.
"""
import math, random, sys, tempfile
from pathlib import Path
import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import test_extruded_blocks as t
import quality_gate as gate


def CENTRE(V):
    return (np.max(V, axis=0)+np.min(V, axis=0))/2


def turned(outline, sides, cap_start=False, cap_end=False):
    """Mesh from (radius, height) points, bottom to top; radius 0 is a tip."""
    m = t.Mesh(1, 1, 1); m.v = []; m.f = []; rings = []
    for r, z in outline:
        n = sides if r > 0 else 1; rings.append(list(range(len(m.v), len(m.v)+n)))
        m.v += [np.array((r*math.cos(2*math.pi*k/n), r*math.sin(2*math.pi*k/n), z)) for k in range(n)]
    for a, b in zip(rings, rings[1:]):
        for k in range(sides):
            j = (k+1) % sides
            if len(a) == 1: m.f.append([a[0], b[j], b[k]])
            elif len(b) == 1: m.f.append([a[k], a[j], b[0]])
            else: m.f.append([a[k], a[j], b[j], b[k]])
    if cap_start: m.f.append(rings[0][::-1])
    if cap_end: m.f.append(rings[-1])
    return m, rings


def dome(r, z, height, steps):
    return [(r*math.cos(a), z+height*math.sin(a)) for a in (math.pi/2*k/steps for k in range(1, steps))]+[(0, z+height)]


def shallow(r, z, height, steps):
    """Slice of a large ball: meets the wall at a hard edge, like an oil tank."""
    R = (r*r+height*height)/(2*height); a = math.asin(r/R)
    return [(R*math.sin(a*(1-k/steps)), z+height-R+R*math.cos(a*(1-k/steps))) for k in range(1, steps)]+[(0, z+height)]


def arc(r, z, size, steps):
    """Quarter fillet from a wall at radius r up to a flat top at height z."""
    return [(r-size+size*math.cos(a), z-size+size*math.sin(a)) for a in (math.pi/2*k/steps for k in range(steps+1))]


def cases():
    """name, outline, caps, hard rings, pieces, straight edges, fillet"""
    shaft = [(4, 0), (4, 14)]
    for steps in (3, 5, 9):
        head = [(9, 14), (9, 20)]+dome(9, 20, 9, steps)
        yield 'domed bolt %d' % steps, shaft+head, (0, 0), [1, 2], 3, 2+1+steps
        yield 'domed bolt, closed %d' % steps, shaft+head, (1, 0), [0, 1, 2], 4, 2+1+steps
        yield 'dome on tube %d' % steps, [(9, 0), (12, 0), (12, 9)]+dome(12, 9, 12, steps), (0, 0), [1], 2, 2+steps
    yield 'stepped shaft', [(3, 0), (3, 8), (6, 8), (6, 14), (9, 14), (9, 18)], (1, 1), [0, 1, 2, 3, 4, 5], 7, 5
    yield 'open stepped tube', [(3, 0), (3, 8), (6, 8), (6, 14)], (0, 0), [1, 2], 3, 3
    yield 'shallow head', shaft+[(9, 14), (9, 18)]+shallow(9, 18, 2, 5), (0, 0), [1, 2, 3], 4, 3
    # Small ridges, grooves and lips stay on the surface beside them.
    for name, d in (('ridges', .3), ('grooves', -.3)):
        body = [(4, 0)]+[p for z in (3, 5, 9) for p in ((4, z), (4+d, z), (4+d, z+.3), (4, z+.3))]+[(4, 14)]
        yield 'shaft with '+name, body+[(9, 14), (9, 20)], (0, 1), [13, 14, 15], 4, 13+1+1
        yield 'closed shaft with '+name, body, (1, 1), [0, 13], 3, 13
    yield 'lid with a lip', shaft+[(9, 14), (9, 20), (8.6, 20), (8.6, 19.6)], (0, 1), [1, 2, 3], 4, 3
    for steps in (1, 2, 4):
        yield 'filleted head %d' % steps, shaft+[(9, 14)]+arc(9, 22, 1.5, steps), (0, 1), [1, 2, 3+steps], 4, 3+steps


def main():
    worker = Path(sys.argv[1]).resolve(); ev = gate.load_evaluator(str(HERE)); count = 0
    with tempfile.TemporaryDirectory() as folder:
        for name, outline, caps, hard, pieces, straight in cases():
            for sides in (12, 18, 32):
                for triangles in (False, True):
                    m, rings = turned(outline, sides, *caps); V, F, o = m.variant(count % 7, triangles)
                    S = t.run(worker, V, F, folder)
                    what = '%s, %d sides, triangles=%s' % (name, sides, triangles)
                    want = {tuple(sorted((o[a], o[b]))) for k in hard for a, b in zip(rings[k], rings[k][1:]+rings[k][:1])}
                    assert want <= S, '%s: %d hard ring edges not cut' % (what, len(want-S))
                    assert len(S-want) == straight, '%s: %d other seams, expected %d' % (what, len(S-want), straight)
                    P, T = ev.read_obj(str(Path(folder)/'m.obj')); charts = ev.build_charts(P, T, ev.read_seams(str(Path(folder)/'m.seams')))
                    assert len(charts[0]) == pieces, '%s: %d pieces, expected %d' % (what, len(charts[0]), pieces)
                    for c in charts[0]:
                        assert ev.chart_topology(*ev.chart_local(P, T, c, charts[1], charts[2])) == (1, 1), '%s: a closed band' % what
                    count += 1
        # The artist's models: same rings, wherever round the axis the line sits.
        for name, total, count_rings in (('domed_bolt', 75, 64), ('ridged_post', 105, 80)):
            text = (HERE/'primitives'/(name+'.obj')).read_text().splitlines()
            V = [np.array(list(map(float, l.split()[1:4]))) for l in text if l.startswith('v ')]
            rows = [[tuple(int(x) for x in q.split('/')[:2]) for q in l.split()[1:]] for l in text if l.startswith('f ')]
            sides = {}
            for f in rows:
                for a, b in zip(f, f[1:]+f[:1]):
                    a, b = sorted((a, b)); sides.setdefault((a[0]-1, b[0]-1), set()).add((a[1], b[1]))
            own = {e for e, uv in sides.items() if len(uv) > 1}
            rings = {e for e in own if abs(V[e[0]][1]-V[e[1]][1]) < .002 and abs(math.dist(V[e[0]], V[e[1]])) > .04
                     and abs(np.hypot(*(V[e[0]]-CENTRE(V))[[0, 2]])-np.hypot(*(V[e[1]]-CENTRE(V))[[0, 2]])) < .01}
            S = t.run(worker, V, [[c[0]-1 for c in f] for f in rows], folder)
            assert len(rings) == count_rings and rings <= S and len(S) == total == len(own), '%s: %d seams, %d of %d ring edges' % (name, len(S), len(rings & S), len(rings))
    print('PASS %d turned parts + 2 artist models' % count)


if __name__ == '__main__':
    main()
