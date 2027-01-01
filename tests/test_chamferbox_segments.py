#!/usr/bin/env python3
"""A ChamferBox opens along clean loops for every fillet and side segment count.

Six panels, eight three-way corners, no loose ends and no sudden turn anywhere
along a seam; the same network, mirrored, whatever the number of segments.
"""
import collections, math, subprocess, sys, tempfile
from pathlib import Path

import numpy as np
sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_extruded_blocks as t


def grid(x,y,z,r,n,sx=1,sy=1,sz=1):
    """ChamferBox with side segments: same rounding, straight parts subdivided"""
    ang=[math.pi/2*k/n for k in range(n+1)];V=[];F=[]
    def arc(h,rad,pole=False):
        R=[];c=[(1,1,0),(-1,1,90),(-1,-1,180),(1,-1,270)]
        for q,(cx,cy,a0) in enumerate(c):
            P=[np.array((cx*(x/2-r)+rad*math.cos(math.radians(a0)+a),cy*(y/2-r)+rad*math.sin(math.radians(a0)+a),h)) for a in (ang if not pole else [0])]
            if pole:P=[np.array((cx*(x/2-r),cy*(y/2-r),h))]
            nx=c[(q+1)%4];a=math.radians(nx[2]);b=np.array((nx[0]*(x/2-r)+(0 if pole else rad)*math.cos(a),nx[1]*(y/2-r)+(0 if pole else rad)*math.sin(a),h))
            s=sx if q%2==0 else sy
            P+=[P[-1]+(b-P[-1])*k/s for k in range(1,s)]
            for p in P: V.append(p);R.append(len(V)-1)
        return R
    L=[arc(r-r*math.sin(a),r*math.cos(a)) for a in ang[::-1][1:]]
    lo,hi=r,z-r
    L+=[arc(lo+(hi-lo)*k/sz,r) for k in range(1,sz)]
    L+=[arc(z-r+r*math.sin(a),r*math.cos(a)) for a in ang[:-1]]
    m=len(L[0])
    for a,b in zip(L,L[1:]): F+=[[a[k],a[(k+1)%m],b[(k+1)%m],b[k]] for k in range(m)]
    for R,h,up in((L[0],0.,0),(L[-1],float(z),1)):
        X=np.linspace(-(x/2-r),x/2-r,sx+1);Y=np.linspace(-(y/2-r),y/2-r,sy+1);G={}
        for i in range(sx+1):
            for j in range(sy+1): V.append(np.array((X[i],Y[j],h)));G[i,j]=len(V)-1
        for i in range(sx):
            for j in range(sy):
                f=[G[i,j],G[i+1,j],G[i+1,j+1],G[i,j+1]];F.append(f if up else f[::-1])
        bd=[]
        for q in range(4):
            corner=[(sx,sy),(0,sy),(0,0),(sx,0)][q];bd+=[G[corner]]*(n+1)
            s=sx if q%2==0 else sy;d=[(-1,0),(0,-1),(1,0),(0,1)][q]
            bd+=[G[corner[0]+d[0]*k,corner[1]+d[1]*k] for k in range(1,s)]
        for k in range(m):
            f=[R[k],R[(k+1)%m],bd[(k+1)%m],bd[k]]
            if f[2]==f[3]:f=f[:3]
            F.append(f if up else f[::-1])
    o=t.Mesh(1,1,1);o.v=V;o.f=F;return o


def network(V, F, S, limit=-.5):
    """(panels, three-way corners, loose ends, sharp turns) of the seam network"""
    near = collections.defaultdict(list)
    for a, b in S:
        near[a].append(b); near[b].append(a)
    turns = 0
    for v, q in near.items():
        if len(q) == 2:
            a, b = (np.array(V[w]) - V[v] for w in q)
            turns += np.dot(a, b) / np.linalg.norm(a) / np.linalg.norm(b) > limit
    cut = {tuple(sorted(e)) for e in S}; group = list(range(len(F))); first = {}
    def find(a):
        while group[a] != a: a = group[a]
        return a
    for i, f in enumerate(F):
        for k in range(len(f)):
            e = tuple(sorted((f[k], f[(k + 1) % len(f)])))
            if e in first and e not in cut: group[find(i)] = find(first[e])
            first[e] = i
    ends = collections.Counter(len(q) for q in near.values())
    return len({find(i) for i in range(len(F))}), ends[3], ends[1], int(turns)


def mirrored(V, S):
    """seams on one side of each middle plane have a partner on the other"""
    P = np.array(V); P = P - (P.max(0) + P.min(0)) / 2; size = np.ptp(P, 0).max()
    mids = {tuple(np.round((P[a] + P[b]) / size * 500).astype(int)) for a, b in S}
    near = lambda q: any((q[0] + i, q[1] + j, q[2] + k) in mids for i in (-1, 0, 1) for j in (-1, 0, 1) for k in (-1, 0, 1))
    return all(near(tuple(-c if x == a else c for x, c in enumerate(q))) for q in mids for a in range(3))


def main():
    worker = sys.argv[1]; failed = checked = 0
    turn = np.linalg.qr(np.random.default_rng(3).normal(size=(3, 3)))[0]
    turn *= np.sign(np.linalg.det(turn))
    with tempfile.TemporaryDirectory() as tmp:
        for size in ((10, 10, 10), (20, 10, 6), (10, 10, 30), (34.5, 14.8, 26.4)):
            for share in (.05, .2, .35, .45):
                for sides in ((1, 1, 1), (2, 2, 2), (3, 3, 3), (1, 1, 3), (5, 3, 7)):
                    for seg in range(1, 13):
                        m = grid(*size, min(size) * share, seg, *sides)
                        for kind in ('straight', 'rotated', 'squashed'):
                            if kind != 'straight' and (share != .2 or sides == (1, 1, 1)): continue
                            V = m.v
                            if kind == 'rotated': V = [turn @ np.array(v) + [7, -3, 5] for v in V]
                            if kind == 'squashed': V = [np.array(v) * [1.4, 1, .7] for v in V]
                            S = t.run(worker, V, m.f, tmp); checked += 1
                            got = network(V, m.f, S, -.3 if kind == 'squashed' else -.5)  # squashing bends the outline itself
                            ok = got == (6, 8, 0, 0) and (kind == 'rotated' or mirrored(V, S))
                            if not ok:
                                failed += 1
                                print('FAIL', size, 'fillet', share, 'sides', sides, 'segments', seg, kind, got)
    print(f'ChamferBox segments: {checked - failed} of {checked} passed')
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
