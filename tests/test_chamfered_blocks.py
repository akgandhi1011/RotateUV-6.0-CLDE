"""Blocks and pockets with one, some or all edges chamfered or rounded.

Every foot loop must be a seam, no seam may cross a flat face, each block is one
piece, and flat-folding pieces must unfold without gaps or overlaps. Ball-shaped
corners cannot lie flat, so those are unwrapped for real and measured instead.
"""
import itertools, math, random, sys, tempfile
from pathlib import Path
import numpy as np
from scipy.spatial import ConvexHull, HalfspaceIntersection

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import test_extruded_blocks as t
import quality_gate as gate


def facets(P):
    P=np.unique(np.round(P,6),axis=0);h=ConvexHull(P);G=[]
    for s,e in zip(h.simplices,h.equations):
        for g in G:
            if g[0][:3]@e[:3]>1-1e-7 and abs(g[0][3]-e[3])<1e-4: g[1].update(s);break
        else:G.append((e,set(s)))
    F=[]
    for e,s in G:
        s=list(s);c=P[s].mean(0);n=e[:3];u=P[s[0]]-c;u/=np.linalg.norm(u);w=np.cross(n,u)
        F.append(sorted(s,key=lambda k:math.atan2((P[k]-c)@w,(P[k]-c)@u)))
    return P,F
def block(size,edges,r,seg,sphere=False):
    """edges: set of (i,j) face-index pairs; faces 0+x 1-x 2+y 3-y 4 top"""
    x,y,z=size;Nn=np.array([[1,0,0],[-1,0,0],[0,1,0],[0,-1,0],[0,0,1.]]);D=[x/2,x/2,y/2,y/2,z]
    if sphere:
        P=[]
        for sx,sy in itertools.product((1,-1),(1,-1)):
            for a in range(seg+1):
                A=a*math.pi/2/seg
                P.append([sx*(x/2-r+r*math.cos(A)),sy*(y/2-r+r*math.sin(A)),0])
                for b in range(seg+1):
                    B=b*math.pi/2/seg;P.append([sx*(x/2-r+r*math.cos(A)*math.cos(B)),sy*(y/2-r+r*math.sin(A)*math.cos(B)),z-r+r*math.sin(B)])
        return facets(np.array(P))
    H=[[*n,-d] for n,d in zip(Nn,D)]+[[0,0,-1,0]]
    for i,j in edges:
        for k in range(seg):
            a=(k+.5)/seg*math.pi/2;n=math.cos(a)*Nn[i]+math.sin(a)*Nn[j]
            H.append([*n,-((D[i]-r)*math.cos(a)+(D[j]-r)*math.sin(a)+r*math.cos(math.pi/4/seg))])
    return facets(HalfspaceIntersection(np.array(H),np.array([0,0,z/2])).intersections)
def model(size,edges,r,seg,sphere=False,pocket=False,at=(0,0)):
    P,F=block(size,edges,r,seg,sphere)
    b=next(i for i,f in enumerate(F) if all(abs(P[k][2])<1e-6 for k in f));foot=F.pop(b)[::-1]   # ccw from above
    P=P+[*at,0]
    if pocket: P=P*[1,1,-1];F=[f[::-1] for f in F];
    m=t.Mesh(60,50,40);m.v=[p-[30,25,40] for p in m.v];top=m.f.pop(1)
    o=len(m.v);m.v+=list(P);loop=[k+o for k in foot]
    m.f+=[[k+o for k in f] for f in F]
    near=[min(range(len(loop)),key=lambda q:np.linalg.norm(m.v[loop[q]]-m.v[c])) for c in top];n=len(loop)
    for k in range(4):
        a,bb=near[k],near[(k+1)%4];arc=[loop[(a+j)%n] for j in range((bb-a)%n+1)]
        m.f.append([top[k],top[(k+1)%4]]+arc[::-1])
    L={tuple(sorted((loop[k],loop[(k+1)%n]))) for k in range(n)}
    used=sorted({k for f in m.f for k in f});ix={k:i for i,k in enumerate(used)}
    m.v=[m.v[k] for k in used];m.f=[[ix[k] for k in f] for f in m.f];L={tuple(sorted((ix[a],ix[b]))) for a,b in L}
    return m,L

A=[[1,0,0],[-1,0,0],[0,1,0],[0,-1,0],[0,0,1],[0,0,-1]]
def body(size,edges,r,seg,ball=False):
    D=np.array(size)/2
    if ball:
        P=[]
        for s in itertools.product((1,-1),repeat=3):
            for a in range(seg+1):
                for b in range(seg+1):
                    x,y=a*math.pi/2/seg,b*math.pi/2/seg
                    P.append([q*(d-r+r*n) for q,d,n in zip(s,D,(math.cos(x)*math.cos(y),math.sin(x)*math.cos(y),math.sin(y)))])
        return facets(np.array(P))
    N=np.array(A,float);d=[D[0],D[0],D[1],D[1],D[2],D[2]];H=[[*n,-q] for n,q in zip(N,d)]
    for i,j in edges:
        for k in range(seg):
            a=(k+.5)/seg*math.pi/2;n=math.cos(a)*N[i]+math.sin(a)*N[j]
            H.append([*n,-((d[i]-r)*math.cos(a)+(d[j]-r)*math.sin(a)+r*math.cos(math.pi/4/seg))])
    return facets(HalfspaceIntersection(np.array(H),np.zeros(3)).intersections)
E12=[(i,j) for i in range(6) for j in range(i+1,6) if i//2!=j//2]

UP=[(0,2),(2,1),(1,3),(3,0)]; TOP=[(0,4),(2,4),(1,4),(3,4)]


def body_model(edges, r, seg, ball, blocks):
    P,F=body((60,50,40),edges,r,seg,ball)
    m=t.Mesh(1,1,1);m.v=[p.copy() for p in P];m.f=[list(f) for f in F];L=set()
    big=[max(range(len(F)),key=lambda i:(m.normal(m.f[i])@np.array(a) if len(m.f[i])>=4 else -9)) for a in A]
    for i in big[:blocks]: m.inset(i,.5);L|=m.extrude(i,8)
    return m,L


def cases():
    """name, model, foot edges, pieces, has ball corners"""
    size=(30,24,18)
    picks=(('one upright',UP[:1]),('two upright',UP[:2]),('opposite upright',UP[::2]),('all upright',UP),
           ('one top',TOP[:1]),('two top',TOP[:2]),('opposite top',TOP[::2]),('all top',TOP),
           ('upright and top',UP[:1]+TOP[:1]),('all, mitred',UP+TOP))
    for seg in (1,2,3,5):
        for pocket in (False,True):
            kind='pocket' if pocket else 'block'
            for name,edges in picks:
                yield ('%s %s seg%d'%(kind,name,seg),*model(size,edges,3,seg,False,pocket),2,False)
            for r in (2,5,7):
                yield ('%s all rounded r%d seg%d'%(kind,r,seg),*model(size,None,r,seg,True,pocket),2,seg>1)
        for name,edges in (('one',E12[:1]),('four',[(0,2),(0,3),(1,2),(1,3)]),('all',E12)):
            for n in (1,6): yield ('body %s seg%d, %d blocks'%(name,seg,n),*body_model(edges,3,seg,False,n),n+1,False)
        for n in (1,6): yield ('body rounded seg%d, %d blocks'%(seg,n),*body_model(None,3,seg,True,n),n+1,seg>1)
    # Openings nearly as large as the face they sit in: which outline is the hole?
    for seg in (1,3,4,6):
        for name,edges in (('one',UP[:1]),('two',UP[:2]),('all',UP)):
            for pocket in (False,True):
                yield ('tight frame %s seg%d %s'%(name,seg,pocket),*model((57,47,18),edges,8,seg,False,pocket),2,False)
    r=random.Random(7)
    for k in range(60):
        size=[r.uniform(14,34),r.uniform(14,30),r.uniform(8,24)]
        edges=r.sample(UP+TOP,r.randint(1,8)); rad=r.uniform(.04,.3)*min(size)
        yield ('random %d'%k,*model(size,edges,rad,r.randint(1,6),False,r.random()<.5,(r.uniform(-9,9),r.uniform(-7,7))),2,False)


def unwrap(ev, folder):
    """Worst stretch, flips and overlaps of a real unwrap of the last model."""
    P,T=ev.read_obj(str(Path(folder)/'m.obj'));S=ev.read_seams(str(Path(folder)/'m.seams'))
    charts,start,dsu,_=ev.build_charts(P,T,S);worst=1.0;faults=0
    for c in charts:
        pos,tri=ev.chart_local(P,T,c,start,dsu);uv=ev.lscm(pos,tri)
        assert uv is not None, 'a piece could not be unwrapped'
        worst=max(worst,ev.measure(pos,tri,uv)['max_stretch'])
        faults+=gate.chart_orientation_stats(tri,uv)[0]+gate.chart_uv_overlaps(tri,uv)[0]
    return worst,faults


def main():
    worker=Path(sys.argv[1]).resolve();ev=gate.load_evaluator(str(HERE));count=0;worst=1.0
    with tempfile.TemporaryDirectory() as folder:
        for name,m,loops,pieces,ball in cases():
            for triangles in (False,True):
                V,F,o=m.variant(count%5,triangles)
                S=t.run(worker,V,F,folder);got,flat,bad=t.inspect(V,F,S)
                want={tuple(sorted((o[a],o[b]))) for a,b in loops}
                what='%s triangles=%s'%(name,triangles)
                assert want<=S,'%s: %d foot edges not cut'%(what,len(want-S))
                assert not flat,'%s: %d seams cross a flat face'%(what,flat)
                assert got==pieces,'%s: %d pieces, expected %d'%(what,got,pieces)
                if not ball: assert not bad,'%s: %d overlaps or gaps'%(what,bad)
                elif triangles:
                    stretch,faults=unwrap(ev,folder);worst=max(worst,stretch)
                    assert not faults and stretch<1.3,'%s: stretch %.2f, %d flips or overlaps'%(what,stretch,faults)
                count+=1
        # The artist's models: seven blocks with some rounded edges; one pocket edge
        # rounded in a block; all upright edges rounded.
        for name,seams,pieces in (('chamfered_blocks',95,8),('chamfer_one_edge',63,7),('chamfer_all_edges',255,8)):
            text=(HERE/'primitives'/(name+'.obj')).read_text().splitlines()
            V=[np.array(list(map(float,l.split()[1:4]))) for l in text if l.startswith('v ')]
            F=[[int(q.split('/')[0])-1 for q in l.split()[1:]] for l in text if l.startswith('f ')]
            S=t.run(worker,V,F,folder);got=t.inspect(V,F,S,.05)
            assert len(S)==seams and got==(pieces,0,0),'%s: %d seams, %s'%(name,len(S),got)
    print('PASS %d chamfered and rounded models + 3 artist models, worst corner stretch %.2f'%(count,worst))


if __name__=='__main__':
    main()
