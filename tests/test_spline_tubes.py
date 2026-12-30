"""Swept splines: both cap rims plus ONE straight edge line, and nothing else.

Chart counts are not enough: a zigzag seam with side branches also gives three
charts. This compares the exact seam edges.
"""
import math, random, subprocess, sys, tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent


def seams(worker, obj, folder):
    out = Path(folder) / 'o.seams'
    out.unlink(missing_ok=True)
    r = subprocess.run([str(worker), str(obj), str(out)], capture_output=True, text=True)
    if r.returncode:
        raise AssertionError('%s: exit %d %s' % (obj, r.returncode, r.stderr))
    return {tuple(sorted(map(int, l.split()[1:3]))) for l in out.read_text().splitlines()
            if l.startswith('SEAM ')}


def edges(line):
    return {tuple(sorted(e)) for e in zip(line, line[1:])}


def path(kind, smooth):
    pts = {'L': [(0, 0, 0), (0, 0, 8), (8, 0, 8)],
           'Z': [(0, 0, 0), (0, 0, 8), (8, 0, 8), (8, 0, 16)],
           '3D': [(0, 0, 0), (0, 0, 8), (8, 0, 8), (8, 9, 8), (15, 9, 14)]}[kind]
    if not smooth:
        return pts
    out = [pts[0]]
    for a, b, c in zip(pts, pts[1:], pts[2:]):
        u = [b[i] + (a[i] - b[i]) * .3 for i in range(3)]
        w = [b[i] + (c[i] - b[i]) * .3 for i in range(3)]
        for k in range(9):
            s = k / 8
            out.append(tuple((1-s)**2*u[i] + 2*s*(1-s)*b[i] + s*s*w[i] for i in range(3)))
    return out + [pts[-1]]


def unit(v):
    n = math.sqrt(sum(x*x for x in v))
    return tuple(x/n for x in v)


def cross(a, b):
    return (a[1]*b[2]-a[2]*b[1], a[2]*b[0]-a[0]*b[2], a[0]*b[1]-a[1]*b[0])


def tube(pts, n, caps, seed):
    """Mitred sweep. Returns verts, faces, rings, all in shuffled numbering."""
    dirs = [unit(tuple(b[i]-a[i] for i in range(3))) for a, b in zip(pts, pts[1:])]
    x = unit(cross(dirs[0], (0.31, 0.9, 0.2)))
    y = cross(dirs[0], x)
    ring = [tuple(pts[0][i] + math.cos(2*math.pi*k/n)*x[i] + math.sin(2*math.pi*k/n)*y[i]
                  for i in range(3)) for k in range(n)]
    rings = [ring]
    for s, d in enumerate(dirs):
        p = pts[s+1]
        m = d if s+1 == len(dirs) else unit(tuple(d[i]+dirs[s+1][i] for i in range(3)))
        dm = sum(d[i]*m[i] for i in range(3))
        rings.append([tuple(q[i] + d[i]*sum((p[j]-q[j])*m[j] for j in range(3))/dm
                            for i in range(3)) for q in rings[-1]])
    total = n*len(rings)
    order = list(range(1, total+1))
    if seed:
        random.Random(seed).shuffle(order)
    ids = [[order[r*n+k] for k in range(n)] for r in range(len(rings))]
    verts = [None]*total
    for r, rg in enumerate(rings):
        for k, q in enumerate(rg):
            verts[ids[r][k]-1] = q
    faces = [[ids[r][k], ids[r][(k+1) % n], ids[r+1][(k+1) % n], ids[r+1][k]]
             for r in range(len(rings)-1) for k in range(n)]
    if caps:
        faces += [ids[0][::-1], ids[-1][:]]
    return verts, faces, ids


def main():
    worker = Path(sys.argv[1]).resolve()
    count = 0
    with tempfile.TemporaryDirectory() as folder:
        # Real 3ds Max exports. The bend and curvy lines are the seams stored in
        # the artist's own reference unwrap, not output copied from the worker.
        for name in ('spline_straight', 'spline_bend', 'spline_curvy'):
            obj = HERE / 'primitives' / (name + '.obj')
            text = obj.read_text().splitlines()
            nv = sum(l.startswith('v ') for l in text)
            faces = [[int(t.split('/')[0]) for t in l.split()[1:]] for l in text if l.startswith('f ')]
            want = edges([1, 2] + list(range(25, nv+1, 12)))
            for f in faces:
                if len(f) > 4:
                    want |= edges(f + f[:1])
            got = seams(worker, obj, folder)
            if got != want:
                raise AssertionError('%s: missing %s extra %s' % (name, want-got, got-want))
            count += 1
        for kind in ('L', 'Z', '3D'):
            for smooth in (False, True):
                for n in (3, 4, 6, 12, 24):
                    for caps in (True, False):
                        for seed in (0, 7):
                            V, F, ids = tube(path(kind, smooth), n, caps, seed)
                            obj = Path(folder) / 't.obj'
                            obj.write_text(''.join('v %.6f %.6f %.6f\n' % v for v in V) +
                                           ''.join('f ' + ' '.join(map(str, f)) + '\n' for f in F))
                            got = seams(worker, obj, folder)
                            rims = edges(ids[0]+ids[0][:1]) | edges(ids[-1]+ids[-1][:1])
                            lines = [edges([r[k] for r in ids]) for k in range(n)]
                            # an open end is already a border, so it needs no seam
                            if (caps and not rims <= got) or got - rims not in lines:
                                raise AssertionError('%s smooth=%s n=%d caps=%s seed=%d: %s'
                                    % (kind, smooth, n, caps, seed, sorted(got-rims)))
                            count += 1
    print('PASS %d swept splines: cap rims + one straight edge line' % count)


if __name__ == '__main__':
    main()
