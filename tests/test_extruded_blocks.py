"""Boxes with extruded blocks, pockets, holes and round bosses.

Checks the actual cuts: every foot or rim loop is a seam, no seam crosses a flat
face, the number of pieces is right, and no piece overlaps itself when its flat
faces are unfolded.
"""
import collections, math, random, subprocess, sys, tempfile
from pathlib import Path
import numpy as np

HERE = Path(__file__).resolve().parent


class Mesh:
    def __init__(self, x, y, z):
        self.v = [np.array(p, float) for p in
                  ((0,0,0),(x,0,0),(x,y,0),(0,y,0),(0,0,z),(x,0,z),(x,y,z),(0,y,z))]
        self.f = [[3,2,1,0],[4,5,6,7],[0,1,5,4],[1,2,6,5],[2,3,7,6],[3,0,4,7]]

    def normal(self, f):
        p = [self.v[i] for i in f]
        n = sum(np.cross(a, b) for a, b in zip(p, p[1:]+p[:1]))
        return n/np.linalg.norm(n)

    def inset(self, i, scale, shift=(0, 0)):
        """Frame of quads around a smaller copy of face i; face i becomes the copy."""
        f = self.f[i]; p = [self.v[k] for k in f]; c = sum(p)/len(p)
        u = p[1]-p[0]; w = p[-1]-p[0]; c2 = c + shift[0]*u + shift[1]*w
        new = []
        for q in p:
            new.append(len(self.v)); self.v.append(c2 + (q-c)*scale)
        self.f[i] = new
        n = len(f)
        self.f += [[f[k], f[(k+1) % n], new[(k+1) % n], new[k]] for k in range(n)]
        return new

    def circle(self, i, radius, sides):
        """Frame of triangles and quads round a circle; face i becomes the disc."""
        f = self.f[i]; p = [self.v[k] for k in f]; c = sum(p)/4
        u = (p[1]-p[0])/np.linalg.norm(p[1]-p[0]); w = np.cross(self.normal(f), u)
        ang = [math.atan2((q-c)@w, (q-c)@u) for q in p]
        new = []
        for k in range(sides):
            a = ang[0] + 2*math.pi*k/sides
            new.append(len(self.v)); self.v.append(c + radius*(math.cos(a)*u + math.sin(a)*w))
        self.f[i] = new
        q = sides//4
        for k in range(4):
            a, b = f[k], f[(k+1) % 4]
            arc = [new[(k*q+j) % sides] for j in range(q+1)]
            mid = q//2
            for j in range(q):
                self.f.append([a if j < mid else b, arc[j+1], arc[j]])
            self.f.append([a, b, arc[mid]])

    def extrude(self, i, depth):
        f = self.f[i]; d = self.normal(f)*depth; new = []
        for k in f:
            new.append(len(self.v)); self.v.append(self.v[k]+d)
        self.f[i] = new
        n = len(f)
        self.f += [[f[k], f[(k+1) % n], new[(k+1) % n], new[k]] for k in range(n)]
        return {tuple(sorted((f[k], f[(k+1) % n]))) for k in range(n)}

    def bridge(self, i, j):
        """Drill through: join two facing insets and delete them."""
        a, b = self.f[i], self.f[j]
        m = {k: min(b, key=lambda q: np.linalg.norm(np.delete(self.v[q]-self.v[k], 2))) for k in a}
        n = len(a)
        walls = [[a[k], a[(k+1) % n], m[a[(k+1) % n]], m[a[k]]] for k in range(n)]
        self.f = [f for q, f in enumerate(self.f) if q not in (i, j)] + walls
        return {tuple(sorted(e)) for r in (a, b) for e in zip(r, r[1:]+r[:1])}

    def variant(self, seed, triangles):
        r = random.Random(seed); order = list(range(len(self.v)))
        if seed: r.shuffle(order)
        q = np.linalg.qr(np.random.RandomState(seed).normal(size=(3, 3)))[0] if seed else np.eye(3)
        if np.linalg.det(q) < 0: q[:, 0] *= -1
        V = [None]*len(order)
        for old, new in enumerate(order): V[new] = q@self.v[old]
        F = [[order[k] for k in f] for f in self.f]
        if seed: r.shuffle(F)
        if triangles: F = [t for f in F for t in split(V, f)]
        return V, F, order


def split(V, f):
    """Triangles of a polygon that may be notched or have points on its sides."""
    f = list(f); out = []
    n = sum(np.cross(V[f[k]]-V[f[0]], V[f[k+1]]-V[f[0]]) for k in range(1, len(f)-1))
    n = n/np.linalg.norm(n)
    area = lambda a, b, c: np.cross(V[b]-V[a], V[c]-V[a]) @ n
    while len(f) > 3:
        best = None
        for k in range(len(f)):
            a, b, c = f[k-1], f[k], f[(k+1) % len(f)]
            if area(a, b, c) <= 1e-9: continue
            if any(area(a, b, q) >= 0 and area(b, c, q) >= 0 and area(c, a, q) >= 0
                   for q in f if q not in (a, b, c)): continue
            rest = f[:k]+f[k+1:]
            flat = min(abs(area(rest[i-1], rest[i], rest[(i+1) % len(rest)])) for i in range(len(rest))) if len(rest) == 3 else 1
            score = (flat > 1e-9, area(a, b, c)/max(np.sum((V[a]-V[b])**2), np.sum((V[b]-V[c])**2), np.sum((V[c]-V[a])**2)))
            if best is None or score > best[0]: best = (score, k)
        k = best[1]; out.append([f[k-1], f[k], f[(k+1) % len(f)]]); del f[k]
    return out+[f]


def run(worker, V, F, folder):
    obj, out = Path(folder)/'m.obj', Path(folder)/'m.seams'
    obj.write_text(''.join('v %.6f %.6f %.6f\n' % tuple(p) for p in V) +
                   ''.join('f '+' '.join(str(k+1) for k in f)+'\n' for f in F))
    out.unlink(missing_ok=True)
    r = subprocess.run([str(worker), str(obj), str(out)], capture_output=True, text=True)
    assert r.returncode == 0, 'exit %d: %s' % (r.returncode, r.stderr)
    return {tuple(sorted(int(x)-1 for x in l.split()[1:3])) for l in out.read_text().splitlines()
            if l.startswith('SEAM ')}


def overlap(a, b):
    """Area shared by two counter-clockwise triangles."""
    poly = list(a)
    for i in range(3):
        p, d = b[i], b[(i+1) % 3]-b[i]; out = []
        side = [d[0]*(q[1]-p[1])-d[1]*(q[0]-p[0]) for q in poly]
        for k in range(len(poly)):
            j = (k+1) % len(poly)
            if side[k] >= 0: out.append(poly[k])
            if side[k]*side[j] < 0: out.append(poly[k]+(poly[j]-poly[k])*side[k]/(side[k]-side[j]))
        poly = out
        if not poly: return 0.0
    return abs(sum(poly[k][0]*poly[(k+1) % len(poly)][1]-poly[(k+1) % len(poly)][0]*poly[k][1]
                   for k in range(len(poly))))/2


def inspect(V, F, S, tol=1e-3):
    """Unfold every piece by hinging triangles; return (pieces, flat-face cuts, faults)."""
    T = [t for f in F for t in split(V, f)]
    edges = collections.defaultdict(list)
    for i, f in enumerate(T):
        for k in range(3): edges[tuple(sorted((f[k], f[(k+1) % 3])))].append(i)
    N = []
    for f in T:
        n = np.cross(V[f[1]]-V[f[0]], V[f[2]]-V[f[0]]); N.append(n/np.linalg.norm(n))
    flatcuts = sum(1 for e in S if N[edges[e][0]]@N[edges[e][1]] > 0.99999)
    seen = {}; pieces = 0; bad = 0
    for s in range(len(T)):
        if s in seen: continue
        pieces += 1
        a, b, c = (V[k] for k in T[s]); L = np.linalg.norm(b-a); x = (c-a)@(b-a)/L
        seen[s] = {T[s][0]: np.zeros(2), T[s][1]: np.array([L, 0]),
                   T[s][2]: np.array([x, math.sqrt(max(0, (c-a)@(c-a)-x*x))])}
        todo = [s]; mine = [s]
        while todo:
            i = todo.pop()
            for k in range(3):
                p, q = T[i][k], T[i][(k+1) % 3]; e = tuple(sorted((p, q)))
                if e in S or len(edges[e]) < 2: continue
                j = edges[e][0] if edges[e][1] == i else edges[e][1]
                r = next(z for z in T[j] if z not in e)
                A, B = seen[i][q], seen[i][p]; d = V[p]-V[q]; L = np.linalg.norm(d)
                x = (V[r]-V[q])@d/L; h = np.linalg.norm(np.cross(V[r]-V[q], d))/L
                u = (B-A)/L; pos = A+u*x+np.array([-u[1], u[0]])*h
                if j in seen:
                    if np.linalg.norm(seen[j][r]-pos) > tol*max(1, L): bad += 1
                else:
                    seen[j] = {p: B, q: A, r: pos}; todo.append(j); mine.append(j)
        tri = [[seen[i][k] for k in T[i]] for i in mine]
        for i in range(len(tri)):
            for j in range(i):
                if overlap(tri[i], tri[j]) > 1e-3: bad += 1
    return pieces, flatcuts, bad


def models():
    def box(): return Mesh(50, 40, 70)
    m = box(); L = set()
    for i in range(5): m.inset(i, .5); L |= m.extrude(i, 8)
    yield 'five blocks', m, L, 6
    m = box(); L = set()
    for i in range(6): m.inset(i, .6); L |= m.extrude(i, -6)
    yield 'six pockets', m, L, 7
    m = box(); L = set()
    for i in range(6): m.inset(i, .5, (.1, -.12)); L |= m.extrude(i, 9 if i % 2 else -7)
    yield 'blocks and pockets, off centre', m, L, 7
    m = box(); m.inset(1, .7); L = m.extrude(1, 10); m.inset(1, .5); L |= m.extrude(1, 12)
    yield 'block on a block', m, L, 3
    m = box(); m.inset(1, .7); L = m.extrude(1, 20); m.inset(1, .6); L |= m.extrude(1, -10)
    yield 'pocket in a block', m, L, 3
    m = box(); m.inset(0, .4); m.inset(1, .4); L = m.bridge(0, 1)
    yield 'hole right through', m, L, 2
    for sides in (12, 24, 48):
        m = box(); m.circle(1, 12, sides); L = m.extrude(1, 15)
        yield 'round boss %d' % sides, m, L, 3
        m = box(); m.circle(1, 12, sides); L = m.extrude(1, -15)
        yield 'round pocket %d' % sides, m, L, 3
    m = Mesh(200, 10, 150); m.inset(4, .5); L = m.extrude(4, 30)
    yield 'thin plate, tall block', m, L, 2


def main():
    worker = Path(sys.argv[1]).resolve(); count = 0
    with tempfile.TemporaryDirectory() as folder:
        for name, m, loops, pieces in models():
            for triangles in (False, True):
                for seed in (0, 1, 2, 3):
                    V, F, order = m.variant(seed, triangles)
                    S = run(worker, V, F, folder)
                    want = {tuple(sorted((order[a], order[b]))) for a, b in loops}
                    got, flat, bad = inspect(V, F, S)
                    what = '%s seed=%d triangles=%s' % (name, seed, triangles)
                    assert want <= S, '%s: %d of %d loop edges not cut' % (what, len(want-S), len(want))
                    assert not flat, '%s: %d seams cross a flat face' % (what, flat)
                    assert not bad, '%s: %d overlaps or gaps' % (what, bad)
                    assert got == pieces, '%s: %d pieces, expected %d' % (what, got, pieces)
                    count += 1
        # The artist's reference: a box with five blocks, 47 seams, 6 pieces.
        text = (HERE/'primitives'/'box_blocks.obj').read_text().splitlines()
        V = [np.array(list(map(float, l.split()[1:4]))) for l in text if l.startswith('v ')]
        F = [[int(q.split('/')[0])-1 for q in l.split()[1:]] for l in text if l.startswith('f ')]
        S = run(worker, V, F, folder); got = inspect(V, F, S, 1e-2)
        assert len(S) == 47 and got[:2] == (6, 0), 'reference: %d seams, %s' % (len(S), got)
    print('PASS %d block, pocket, hole and boss models + reference box' % count)


if __name__ == '__main__':
    main()
