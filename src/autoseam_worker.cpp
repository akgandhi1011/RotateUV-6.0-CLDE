#include <algorithm>
#include <array>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <functional>
#include <iomanip>
#include <iostream>
#include <limits>
#include <map>
#include <queue>
#include <set>
#include <sstream>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

namespace fs = std::filesystem;

#define RUV_AUTOSEAM_VERSION "4.0.4.14-optionA-rc1"
// Build switch: repair every path, or only the unrecognized fallback.
#ifndef RUV_DISK_REPAIR_ALL
#define RUV_DISK_REPAIR_ALL 1
#endif
static bool g_verbose=false;
static bool g_roundedBoxSeams=true; // --no-rounded-box-seams restores Stage-2 routing for A/B comparisons
static bool g_curvatureRelief=true; // --no-curvature-relief reproduces V3.7 seam planning
static bool g_bagRelief=true;       // --no-bag-relief reproduces V4.0.3 seam planning exactly
// Edges deliberately added as structural openings (slits, region connectors).
// pruneTinyBranches must never remove these: eating a slit turns a closed shell
// back into a non-disk chart, which is how the cylinder ended up with 1 cut edge.
struct EdgeKey;
static std::set<EdgeKey> *g_protectedEdges=nullptr;
static void diag(const std::string&msg){ if(g_verbose) std::cerr<<"[autoseam] "<<msg<<"\n"; }

struct Vec3 { double x=0, y=0, z=0; };
static Vec3 operator+(const Vec3&a,const Vec3&b){return {a.x+b.x,a.y+b.y,a.z+b.z};}
static Vec3 operator-(const Vec3&a,const Vec3&b){return {a.x-b.x,a.y-b.y,a.z-b.z};}
static Vec3 operator*(const Vec3&a,double s){return {a.x*s,a.y*s,a.z*s};}
static Vec3 operator/(const Vec3&a,double s){return s!=0?a*(1.0/s):Vec3{};}
static double dot(const Vec3&a,const Vec3&b){return a.x*b.x+a.y*b.y+a.z*b.z;}
static Vec3 cross(const Vec3&a,const Vec3&b){return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};}
static double len2(const Vec3&a){return dot(a,a);} static double len(const Vec3&a){return std::sqrt(len2(a));}
static Vec3 norm(const Vec3&a){double l=len(a);return l>1e-15?a/l:Vec3{};}
static double clampd(double v,double a,double b){return std::max(a,std::min(b,v));}

struct ObjCorner { int v=0; int vt=0; };
struct ObjFace { std::array<ObjCorner,3> c{}; };
struct ObjMesh {
    std::vector<Vec3> vertices;
    std::vector<std::array<double,2>> tex;
    std::vector<ObjFace> faces;
    // Retain actual source-polygon boundaries.  Triangulation diagonals are
    // valid solver edges but are NOT selectable edges in an Editable Poly.
    // Legacy triangle-only OBJ input leaves hasNgons=false and is unchanged.
    std::set<std::pair<int,int>> sourceEdges;
    bool hasNgons=false;
};

struct EdgeKey {
    int a=0,b=0;
    EdgeKey()=default;
    EdgeKey(int x,int y){ if(x<y){a=x;b=y;} else {a=y;b=x;} }
    bool operator==(const EdgeKey&o)const{return a==o.a&&b==o.b;}
    bool operator<(const EdgeKey&o)const{return a<o.a||(a==o.a&&b<o.b);}
};
struct EdgeHash { size_t operator()(const EdgeKey&e)const noexcept {return (static_cast<size_t>(static_cast<unsigned>(e.a))<<32)^static_cast<unsigned>(e.b);} };

static bool parseIndexToken(const std::string& tok,int&v,int&vt){
    // Reject e.g. '1oops' / '1/2oops' rather than silently accepting std::stoi
    // prefixes. Texture/normal indices are optional in an OBJ face token.
    v=vt=0;
    if(tok.empty()) return false;
    auto parseExact=[](const std::string&s,int&value)->bool{
        if(s.empty()) return false;
        size_t used=0;
        value=std::stoi(s,&used);
        return used==s.size();
    };
    try{
        const auto p1=tok.find('/');
        if(p1==std::string::npos) return parseExact(tok,v);
        if(!parseExact(tok.substr(0,p1),v)) return false;
        const auto p2=tok.find('/',p1+1);
        const std::string tex=tok.substr(p1+1,(p2==std::string::npos?tok.size():p2)-(p1+1));
        if(!tex.empty() && (!parseExact(tex,vt)||vt==0)) return false;
        return true;
    }catch(...){return false;}
}

// Split a polygon into triangles. A fan from the first corner is right for a
// convex face and is kept for those. On a notched face (a chamfer leaves them
// round a block) it gives flipped triangles, and on a face with an extra point
// along a straight edge it gives empty ones, so those are clipped ear by ear.
static std::vector<std::array<int,3>> splitPolygon(const std::vector<Vec3>&vertices,const std::vector<ObjCorner>&cs)
{
    const int n=(int)cs.size();
    std::vector<std::array<int,3>> fan;
    for(int k=1;k+1<n;++k) fan.push_back({{0,k,k+1}});
    if(n<4) return fan;
    for(const auto&c:cs) if(c.v<1||(size_t)c.v>vertices.size()) return fan;   // reported later
    auto P=[&](int k)->const Vec3&{return vertices[cs[k].v-1];};
    Vec3 normal{};
    for(const auto&f:fan) normal=normal+cross(P(f[1])-P(f[0]),P(f[2])-P(f[0]));
    if(len2(normal)<=0.0) return fan;
    normal=norm(normal);
    auto turn=[&](int a,int b,int c){                       // sine-like, scale free
        const Vec3 u=P(b)-P(a),w=P(c)-P(a);const double L=len(u)*len(w);
        return L>0.0?dot(cross(u,w),normal)/L:0.0;};
    bool good=true;
    for(const auto&f:fan) if(turn(f[0],f[1],f[2])<=1e-6) good=false;
    if(good) return fan;
    std::vector<int> left(n); for(int k=0;k<n;++k) left[k]=k;
    std::vector<std::array<int,3>> out;
    while(left.size()>3){
        const int c=(int)left.size(); int pick=-1; double score=-1.0;
        for(int k=0;k<c;++k){
            const int a=left[(k+c-1)%c],b=left[k],d=left[(k+1)%c];
            if(turn(a,b,d)<=1e-6) continue;
            bool clear=true;
            for(int q:left){
                if(q==a||q==b||q==d) continue;
                if(dot(cross(P(b)-P(a),P(q)-P(a)),normal)>=0&&dot(cross(P(d)-P(b),P(q)-P(b)),normal)>=0&&
                   dot(cross(P(a)-P(d),P(q)-P(d)),normal)>=0){clear=false;break;}
            }
            if(!clear) continue;
            const double A=std::max(len2(P(b)-P(a)),std::max(len2(P(d)-P(b)),len2(P(a)-P(d))));
            double v=dot(cross(P(b)-P(a),P(d)-P(a)),normal)/A;
            // Use up points on straight edges first; left to the end they
            // would leave an empty triangle.
            const int a0=left[(k+c-2)%c],d1=left[(k+2)%c];
            if(std::abs(turn(a0,a,b))<=1e-6||std::abs(turn(b,d,d1))<=1e-6) v+=10.0;
            if(v>score){score=v;pick=k;}
            if(c>200) break;
        }
        if(pick<0) return fan;
        out.push_back({{left[(pick+c-1)%c],left[pick],left[(pick+1)%c]}});
        left.erase(left.begin()+pick);
    }
    out.push_back({{left[0],left[1],left[2]}});
    return out;
}

// A polygon as damaged models have them: repeated points dropped, and one that
// touches itself taken apart at that point. Every edge left is one of its own.
static std::vector<std::vector<ObjCorner>> simpleLoops(const std::vector<ObjCorner>&cs,size_t vertexCount)
{
    std::vector<std::vector<ObjCorner>> out;
    std::vector<ObjCorner> path; std::unordered_map<int,size_t> where;
    for(const auto&c:cs) if(c.v<1||(size_t)c.v>vertexCount) return out;
    for(const auto&c:cs){
        auto it=where.find(c.v);
        if(it==where.end()){where[c.v]=path.size();path.push_back(c);continue;}
        const size_t from=it->second;
        if(path.size()-from>=3) out.emplace_back(path.begin()+from,path.end());
        for(size_t k=from+1;k<path.size();++k) where.erase(path[k].v);
        path.resize(from+1);
    }
    if(path.size()>=3) out.push_back(path);
    return out;
}
static bool hasNoArea(const Vec3&a,const Vec3&b,const Vec3&c){
    const Vec3 x=b-a,y=c-a; return len2(cross(x,y))<=1e-30*len2(x)*len2(y);
}

static bool readTriObj(const fs::path&path,ObjMesh&mesh,std::string&err){
    std::ifstream in(path); if(!in){err="Cannot open OBJ: "+path.string();return false;}
    std::string line; std::vector<std::vector<ObjCorner>> polygons;
    while(std::getline(in,line)){
        if(line.size()<2) continue; std::istringstream ss(line); std::string tag; ss>>tag;
        if(tag=="v"){
            // An unreadable point keeps its number, so the others keep theirs.
            Vec3 p; if(!(ss>>p.x>>p.y>>p.z)||!std::isfinite(p.x)||!std::isfinite(p.y)||!std::isfinite(p.z)) p=mesh.vertices.empty()?Vec3{}:mesh.vertices.back();
            mesh.vertices.push_back(p);
        }else if(tag=="vt"){
            double u=0,v=0; if(!(ss>>u>>v)){err="Malformed vt in OBJ.";return false;} mesh.tex.push_back({u,v});
        }else if(tag=="f"){
            std::vector<ObjCorner> cs; std::string tok;
            while(ss>>tok){int vi=0,vti=0;if(!parseIndexToken(tok,vi,vti)){err="Malformed face token in OBJ.";return false;}
                if(vi<0) vi=(int)mesh.vertices.size()+vi+1; if(vti<0) vti=(int)mesh.tex.size()+vti+1; cs.push_back({vi,vti});}
            for(auto&c:cs) if(c.vt<0||(size_t)c.vt>mesh.tex.size()) c.vt=0;
            polygons.push_back(std::move(cs));
        }
    }
    for(const auto&polygon:polygons) for(const auto&cs:simpleLoops(polygon,mesh.vertices.size())){
            // OBJ vertices are still 1-based.  We preserve this numbering while
            // triangulating the polygon for the existing C++ planners.
            if(cs.size()>3) mesh.hasNgons=true;
            for(size_t k=0;k<cs.size();++k){
                const int a=cs[k].v,b=cs[(k+1)%cs.size()].v;
                mesh.sourceEdges.insert(std::make_pair(std::min(a,b),std::max(a,b)));
            }
            for(const auto&tri:splitPolygon(mesh.vertices,cs)){
                ObjFace f; f.c={{cs[tri[0]],cs[tri[1]],cs[tri[2]]}};
                mesh.faces.push_back(f);
            }
    }
    return true;
}

struct EdgeInfo {
    EdgeKey key;
    std::vector<int> faces;
    double length=0.0;
    double dihedralDeg=0.0;
    bool openBoundary=false;
    // Set only for a native-polygon mesh: this edge came from triangulating an
    // n-gon and has no counterpart in the caller's polygon topology.
    bool triangulationDiagonal=false;
};
struct MeshTopo {
    std::vector<Vec3> faceNormal;
    std::vector<Vec3> faceCenter;
    std::vector<double> faceArea;
    std::unordered_map<EdgeKey,EdgeInfo,EdgeHash> edges;
    std::vector<std::vector<EdgeKey>> vertexEdges;
    double avgEdge=1.0;
    double totalArea=0.0;
};

static MeshTopo buildTopo(const ObjMesh&m){
    MeshTopo t; int nf=(int)m.faces.size(); t.faceNormal.resize(nf);t.faceCenter.resize(nf);t.faceArea.resize(nf);
    double edgeSum=0; int edgeCount=0;
    for(int fi=0;fi<nf;++fi){
        const auto&f=m.faces[fi]; Vec3 p0=m.vertices[f.c[0].v-1],p1=m.vertices[f.c[1].v-1],p2=m.vertices[f.c[2].v-1];
        Vec3 cr=cross(p1-p0,p2-p0); double a=0.5*len(cr); t.faceArea[fi]=a;t.totalArea+=a;t.faceNormal[fi]=norm(cr);t.faceCenter[fi]=(p0+p1+p2)/3.0;
        for(int k=0;k<3;k++){EdgeKey e(f.c[k].v,f.c[(k+1)%3].v);auto&ei=t.edges[e];ei.key=e;ei.faces.push_back(fi);}
    }
    // Triangles without area have no direction of their own. They take the one
    // across their longest edge, so they never look like a sharp corner.
    std::vector<int> empty;
    for(int f=0;f<nf;++f){const auto&c=m.faces[f].c;if(hasNoArea(m.vertices[c[0].v-1],m.vertices[c[1].v-1],m.vertices[c[2].v-1])){empty.push_back(f);t.faceNormal[f]=Vec3{};}}
    for(size_t before=empty.size()+1;!empty.empty()&&empty.size()<before;){
        before=empty.size(); std::vector<int> left; std::vector<std::pair<int,Vec3>> found;
        for(int f:empty){
            double longest=-1.0; Vec3 n{};
            for(int k=0;k<3;++k){const int a=m.faces[f].c[k].v,b=m.faces[f].c[(k+1)%3].v;const double l=len(m.vertices[a-1]-m.vertices[b-1]);
                for(int o:t.edges.at(EdgeKey(a,b)).faces) if(o!=f&&l>longest&&len2(t.faceNormal[o])>0.0){longest=l;n=t.faceNormal[o];}}
            if(longest>=0.0) found.push_back({f,n}); else left.push_back(f);
        }
        for(const auto&x:found) t.faceNormal[x.first]=x.second;
        empty.swap(left);
    }
    for(int f:empty) t.faceNormal[f]=Vec3{0,0,1};
    t.vertexEdges.resize(m.vertices.size()+1);
    for(auto&kv:t.edges){auto&e=kv.second;Vec3 a=m.vertices[e.key.a-1],b=m.vertices[e.key.b-1];e.length=len(b-a);edgeSum+=e.length;edgeCount++;
        e.openBoundary=(e.faces.size()==1); if(e.faces.size()==2){double c=clampd(dot(t.faceNormal[e.faces[0]],t.faceNormal[e.faces[1]]),-1.0,1.0);e.dihedralDeg=std::acos(c)*57.2957795130823208768;} else e.dihedralDeg=180.0;
        // A native-polygon mesh is triangulated on the way in, and the diagonals
        // that creates do not exist in the caller's Unwrap UVW topology, so a
        // seam cannot be placed on one. Every path search in this file walks
        // vertexEdges, so leaving the diagonals out of it is what stops a route
        // from using one - a single place rather than nine traversal sites, and
        // the only way to be sure a pass added later inherits the rule.
        //
        // t.edges keeps every edge, including the diagonals, because face
        // adjacency, dihedral angles and region boundaries are all computed from
        // the triangulation and must stay complete.
        //
        // A triangle-only OBJ sets hasNgons=false and sourceEdges is not
        // consulted, so nothing about it changes.
        if(m.hasNgons &&
           !m.sourceEdges.count(std::make_pair(std::min(e.key.a,e.key.b),
                                               std::max(e.key.a,e.key.b)))){
            e.triangulationDiagonal=true;
            continue;
        }
        t.vertexEdges[e.key.a].push_back(e.key);t.vertexEdges[e.key.b].push_back(e.key);
    }
    if(edgeCount>0) t.avgEdge=edgeSum/edgeCount; return t;
}

#include "surface_recognition.h"

struct Profile {
    // One production policy.  The UI no longer exposes seam-profile presets: the
    // planner classifies the component and chooses its structural strategy.
    std::string name="Professional Minimal Seams";
    double featureAngle=52.0;
    double planarAngle=5.0;
    double minFeatureLengthFactor=0.20;
    double minRegionAreaFrac=0.008;
    bool addClosedFallback=true;
};
static Profile professionalProfile(){ return Profile{}; }

static std::vector<std::vector<int>> faceComponents(const ObjMesh&m){
    std::unordered_map<EdgeKey,std::vector<int>,EdgeHash> ef;
    for(int fi=0;fi<(int)m.faces.size();++fi){auto&f=m.faces[fi];for(int k=0;k<3;k++)ef[EdgeKey(f.c[k].v,f.c[(k+1)%3].v)].push_back(fi);}
    std::vector<std::vector<int>> adj(m.faces.size());
    for(auto&kv:ef) if(kv.second.size()==2){int a=kv.second[0],b=kv.second[1];adj[a].push_back(b);adj[b].push_back(a);}
    std::vector<char>seen(m.faces.size(),0);std::vector<std::vector<int>>cs;
    for(int s=0;s<(int)m.faces.size();++s)if(!seen[s]){std::queue<int>q;q.push(s);seen[s]=1;std::vector<int>c;while(!q.empty()){int f=q.front();q.pop();c.push_back(f);for(int n:adj[f])if(!seen[n]){seen[n]=1;q.push(n);}}cs.push_back(std::move(c));}
    return cs;
}

static std::set<EdgeKey> featureCycleCore(const ObjMesh&m,const MeshTopo&t,const std::unordered_set<int>&compFaces,const Profile&p){
    std::set<EdgeKey> cand;
    for(auto&kv:t.edges){const auto&e=kv.second;if(e.faces.size()!=2)continue;if(!compFaces.count(e.faces[0])||!compFaces.count(e.faces[1]))continue;
        if(e.length < t.avgEdge*p.minFeatureLengthFactor) continue;
        if(e.dihedralDeg>=p.featureAngle) cand.insert(e.key);
    }
    if(cand.empty()) return {};
    std::unordered_map<int,int> deg; std::unordered_map<int,std::vector<EdgeKey>> inc;
    for(auto&e:cand){deg[e.a]++;deg[e.b]++;inc[e.a].push_back(e);inc[e.b].push_back(e);}
    std::queue<int>q; for(auto&kv:deg) if(kv.second<2) q.push(kv.first); std::set<EdgeKey> alive=cand;
    while(!q.empty()){
        int v=q.front();q.pop(); if(deg[v]>=2) continue;
        auto it=inc.find(v);if(it==inc.end())continue;
        for(auto&e:it->second) if(alive.erase(e)){
            int o=(e.a==v?e.b:e.a);deg[v]--;deg[o]--;if(deg[o]==1)q.push(o);
        }
    }
    return alive;
}

static std::vector<std::vector<int>> planarPatches(const ObjMesh&m,const MeshTopo&t,const std::unordered_set<int>&compFaces,const Profile&p){
    std::vector<std::vector<int>> adj(m.faces.size());
    for(auto&kv:t.edges){auto&e=kv.second;if(e.faces.size()!=2)continue;int a=e.faces[0],b=e.faces[1];if(!compFaces.count(a)||!compFaces.count(b))continue;
        if(e.dihedralDeg<=p.planarAngle){adj[a].push_back(b);adj[b].push_back(a);}
    }
    std::unordered_set<int>seen;std::vector<std::vector<int>>out;
    for(int s:compFaces) if(!seen.count(s)){
        std::queue<int>q;q.push(s);seen.insert(s);std::vector<int>patch;
        while(!q.empty()){int f=q.front();q.pop();patch.push_back(f);for(int n:adj[f])if(!seen.count(n)){seen.insert(n);q.push(n);}}
        out.push_back(std::move(patch));
    }
    return out;
}

static std::vector<std::vector<EdgeKey>> edgeConnectedComponents(const std::set<EdgeKey>&edges){
    std::unordered_map<int,std::vector<EdgeKey>>inc;for(auto&e:edges){inc[e.a].push_back(e);inc[e.b].push_back(e);}std::set<EdgeKey>left=edges;std::vector<std::vector<EdgeKey>>cs;
    while(!left.empty()){
        EdgeKey seed=*left.begin();left.erase(left.begin());std::queue<int>q;q.push(seed.a);q.push(seed.b);std::set<int>seenV{seed.a,seed.b};std::vector<EdgeKey>c{seed};
        while(!q.empty()){int v=q.front();q.pop();for(auto&e:inc[v])if(left.erase(e)){c.push_back(e);int o=(e.a==v?e.b:e.a);if(seenV.insert(o).second)q.push(o);}}
        cs.push_back(std::move(c));
    }return cs;
}

static bool looksLikeClosedLoop(const std::vector<EdgeKey>&es){
    if(es.size()<3)return false;std::unordered_map<int,int>d;for(auto&e:es){d[e.a]++;d[e.b]++;}for(auto&kv:d)if(kv.second!=2)return false;return true;
}


// V2.1 structured standard-geometry assist.
// This is intentionally a high-confidence pre-pass. If it cannot prove that a component
// behaves like an axial/extruded solid, the original V2 feature-aware planner is used unchanged.
static void addLongitudinalOpenings(const ObjMesh&,const MeshTopo&,const std::unordered_set<int>&,const Profile&,std::set<EdgeKey>&);
static void pruneTinyBranches(const MeshTopo&,const Profile&,std::set<EdgeKey>&);
static bool componentClosedChi(const ObjMesh&,const MeshTopo&,const std::vector<int>&,long long&);
static double componentSharpLengthFraction(const MeshTopo&,const std::vector<int>&,double);

struct PlanarLoopCandidate {
    std::vector<EdgeKey> edges;
    Vec3 center{};
    Vec3 normal{};
    double length=0.0;
    double patchArea=0.0;
    double avgBoundaryAngle=0.0;
    double strongFraction=0.0;
};

static Vec3 loopCenter(const ObjMesh&m,const std::vector<EdgeKey>&es){
    std::set<int> vs; for(const auto&e:es){vs.insert(e.a);vs.insert(e.b);} Vec3 c{};
    for(int v:vs)c=c+m.vertices[v-1]; return vs.empty()?c:c/(double)vs.size();
}

static double loopLength(const MeshTopo&t,const std::vector<EdgeKey>&es){
    double L=0.0; for(const auto&e:es){auto it=t.edges.find(e);if(it!=t.edges.end())L+=it->second.length;} return L;
}

static double loopEdgeLengthCV(const MeshTopo&t,const std::vector<EdgeKey>&es){
    if(es.size()<4) return 1.0;
    double mean=0.0; std::vector<double> ls; ls.reserve(es.size());
    for(const auto&e:es){auto it=t.edges.find(e);if(it!=t.edges.end()){ls.push_back(it->second.length);mean+=it->second.length;}}
    if(ls.empty()) return 1.0; mean/=ls.size(); if(mean<1e-12) return 1.0;
    double v=0.0; for(double x:ls){double d=x-mean;v+=d*d;} v/=ls.size();
    return std::sqrt(v)/mean;
}

static std::vector<PlanarLoopCandidate> collectPlanarLoopCandidates(
    const ObjMesh&m,const MeshTopo&t,const std::unordered_set<int>&compFaces,const Profile&p)
{
    std::vector<PlanarLoopCandidate> out;
    auto patches=planarPatches(m,t,compFaces,p);
    for(auto&patch:patches){
        double area=0.0; Vec3 nsum{}; std::unordered_set<int>pf(patch.begin(),patch.end());
        for(int f:patch){area+=t.faceArea[f];nsum=nsum+t.faceNormal[f]*t.faceArea[f];}
        if(area < t.totalArea*p.minRegionAreaFrac) continue;
        Vec3 pnorm=norm(nsum); if(len2(pnorm)<1e-12) continue;

        std::set<EdgeKey>bd; bool hasOutside=false;
        for(auto&kv:t.edges){const auto&e=kv.second;int inCount=0;for(int f:e.faces)if(pf.count(f))inCount++;
            if(inCount==1){bd.insert(e.key);if(e.faces.size()==2)hasOutside=true;}}
        if(!hasOutside||bd.size()<3) continue;

        auto comps=edgeConnectedComponents(bd);
        for(auto&ec:comps){
            if(!looksLikeClosedLoop(ec))continue;
            double angleSum=0.0;int angleN=0,strongN=0; bool hasOpen=false;
            for(auto&e:ec){auto it=t.edges.find(e);if(it==t.edges.end())continue;const auto&ei=it->second;
                if(ei.openBoundary){hasOpen=true;break;}
                if(ei.faces.size()==2){angleSum+=ei.dihedralDeg;angleN++;if(ei.dihedralDeg>=p.featureAngle)strongN++;}}
            if(hasOpen||angleN==0)continue;
            double avgAng=angleSum/angleN; double strongFrac=(double)strongN/angleN;
            if(avgAng < p.featureAngle*0.70 || strongFrac < 0.65) continue;
            PlanarLoopCandidate c; c.edges=ec;c.center=loopCenter(m,ec);c.normal=pnorm;c.length=loopLength(t,ec);
            c.patchArea=area;c.avgBoundaryAngle=avgAng;c.strongFraction=strongFrac;out.push_back(std::move(c));
        }
    }
    return out;
}

static bool dijkstraAxialSlit(
    const ObjMesh&m,const MeshTopo&t,const std::unordered_set<int>&regionVerts,
    const std::set<EdgeKey>&loopEdges,const std::unordered_set<int>&sources,
    const std::unordered_set<int>&targets,const Vec3&axis,std::vector<EdgeKey>&path)
{
    const double INF=std::numeric_limits<double>::infinity();
    struct AxPrevRec{int v=0;EdgeKey e;bool has=false;}; std::vector<double>d(m.vertices.size()+1,INF);std::vector<AxPrevRec>pr(m.vertices.size()+1);
    using Q=std::pair<double,int>;std::priority_queue<Q,std::vector<Q>,std::greater<Q>>pq;
    for(int s:sources)if(regionVerts.count(s)){d[s]=0.0;pq.push({0.0,s});}
    Vec3 ax=norm(axis); if(len2(ax)<1e-12)return false; int hit=0;
    while(!pq.empty()){
        auto [cd,v]=pq.top();pq.pop();if(cd!=d[v])continue;if(targets.count(v)){hit=v;break;}
        for(auto&e:t.vertexEdges[v]){
            int o=(e.a==v?e.b:e.a);if(!regionVerts.count(o))continue;auto it=t.edges.find(e);if(it==t.edges.end())continue;
            Vec3 ev=norm(m.vertices[o-1]-m.vertices[v-1]);double axial=std::abs(dot(ev,ax));
            // Strongly prefer one continuous generator along the extrusion axis. Radial/shoulder
            // crossings are still possible, but wandering around a cap/feature loop is expensive.
            double dirPenalty=1.0 + 5.0*(1.0-axial)*(1.0-axial);
            double crease=clampd(it->second.dihedralDeg/90.0,0.0,1.0);
            double creaseFactor=1.0-0.45*crease;
            double loopPenalty=loopEdges.count(e)?12.0:1.0;
            double w=std::max(1e-9,it->second.length*dirPenalty*creaseFactor*loopPenalty);
            double nd=cd+w;if(nd<d[o]){d[o]=nd;pr[o]={v,e,true};pq.push({nd,o});}
        }
    }
    if(!hit)return false;path.clear();int cur=hit;
    while(!sources.count(cur)){auto&r=pr[cur];if(!r.has){path.clear();return false;}path.push_back(r.e);cur=r.v;}
    std::reverse(path.begin(),path.end());return !path.empty();
}

// ---------------------------------------------------------------------------
// Structural rings from concentrated Gaussian curvature.
//
// collectPlanarLoopCandidates can only see rings that bound a large *planar*
// patch, so on a lathe it finds the two flat end caps and nothing else: the
// shoulder rings between conical bands bound cones, not planes. The result was
// one chart spanning a radius change, which cannot be unrolled isometrically
// (a union of cones joined along a circle is not developable).
//
// The criterion used here is the one that actually matters to the solver: a
// vertex carries Gaussian curvature when its angle defect is non-zero. A faceted
// cylinder or cone wall has exactly zero defect at every interior vertex - a
// fold is still developable - while cap rings and shoulder rings do not. So the
// rings worth cutting are the closed, axis-perpendicular loops through
// curvature-carrying vertices. No angle thresholds tuned per primitive.
// ---------------------------------------------------------------------------
static void addCurvatureRings(const ObjMesh&m,const MeshTopo&t,const std::unordered_set<int>&cf,
                              const Vec3&axis,std::set<EdgeKey>&loops)
{
    // per-vertex angle defect over this component
    std::unordered_map<int,double> angleSum;
    std::unordered_map<int,int> faceCount;
    for(int f:cf){
        const auto&fc=m.faces[f];
        for(int k=0;k<3;k++){
            const int v=fc.c[k].v;
            const Vec3 p=m.vertices[v-1];
            const Vec3 a=m.vertices[fc.c[(k+1)%3].v-1];
            const Vec3 b=m.vertices[fc.c[(k+2)%3].v-1];
            const Vec3 e1=norm(a-p), e2=norm(b-p);
            if(len2(e1)<1e-18||len2(e2)<1e-18) continue;
            angleSum[v]+=std::acos(clampd(dot(e1,e2),-1.0,1.0));
            faceCount[v]++;
        }
    }
    const double TWO_PI=6.28318530717958647692;
    // 0.02 rad (~1.15 deg) sits far above the numerical noise of a developable
    // wall and far below the defect of any real cap or shoulder ring.
    const double defectTol=0.02;
    std::unordered_set<int> curved;
    for(const auto&kv:angleSum){
        if(faceCount[kv.first]<3) continue;                 // open border vertex
        if(std::abs(TWO_PI-kv.second)>defectTol) curved.insert(kv.first);
    }
    if(curved.size()<6) return;

    const Vec3 ax=norm(axis);
    std::set<EdgeKey> ringEdges;
    for(const auto&kv:t.edges){
        const auto&e=kv.second;
        if(e.faces.size()!=2) continue;
        if(!cf.count(e.faces[0])||!cf.count(e.faces[1])) continue;
        if(!curved.count(e.key.a)||!curved.count(e.key.b)) continue;
        const Vec3 d=norm(m.vertices[e.key.b-1]-m.vertices[e.key.a-1]);
        if(len2(d)<1e-18) continue;
        if(std::abs(dot(d,ax))>0.35) continue;              // must run around the axis
        ringEdges.insert(e.key);
    }
    if(ringEdges.empty()) return;

    int added=0;
    for(const auto&ec:edgeConnectedComponents(ringEdges)){
        if(ec.size()<6||!looksLikeClosedLoop(ec)) continue;
        for(const auto&e:ec){
            auto it=t.edges.find(e);
            if(it!=t.edges.end()&&!it->second.openBoundary){ loops.insert(e); ++added; }
        }
    }
    diag("curvature rings: curvedVerts="+std::to_string(curved.size())+
         " ringEdges="+std::to_string(ringEdges.size())+
         " added="+std::to_string(added));
}

// Structural rings from a crease, for bodies of revolution with CURVED caps.
//
// collectPlanarLoopCandidates finds a ring only where it bounds a large planar
// patch. That is true of a flat-capped cylinder and false of every 3ds Max
// primitive whose caps bulge: OilTank, Capsule, Spindle. Those fell through to
// the generic patch net, which is why the same OilTank at the same segment
// count gave 25 seams with flat caps and 100 with domed ones - same topology,
// same 98 vertices, four times the seams.
//
// The rim is not invisible, only unbounded by any plane: on a 12-sided OilTank
// the dome/wall junction is a 64.7 degree crease while the dome's own rings run
// 1.9 to 12.7. A crease test alone is not enough, because the wall's vertical
// facet edges are 360/N degrees - 30 at N=12 - and they bridge the two rims
// into one 36-edge graph that is not a loop at all. So the axis of revolution
// is established first, by the same covariance test used for lathed surfaces
// further down, and only creased edges running around that axis are kept. What
// is left must still be closed, round and planar, which is what "station"
// means.
static bool jacobiSmallestEigenVector(const double Ain[3][3],Vec3&out);
static bool componentEulerGenusOne(const ObjMesh&m,const MeshTopo&t,const std::vector<int>&comp);

static std::vector<PlanarLoopCandidate> collectCreasedRingCandidates(
    const ObjMesh&m,const MeshTopo&t,const std::unordered_set<int>&cf)
{
    std::vector<PlanarLoopCandidate> out;
    std::set<int> cv;
    for(int f:cf){const auto&fc=m.faces[f];for(int k=0;k<3;k++)cv.insert(fc.c[k].v);}
    if(cv.size()<16) return out;

    Vec3 ctr{};for(int v:cv)ctr=ctr+m.vertices[v-1];ctr=ctr/(double)cv.size();
    double C[3][3]={{0}};
    for(int v:cv){Vec3 d=m.vertices[v-1]-ctr;double q[3]={d.x,d.y,d.z};
        for(int i=0;i<3;i++)for(int j=0;j<3;j++)C[i][j]+=q[i]*q[j];}
    Vec3 axis; if(!jacobiSmallestEigenVector(C,axis)) return out;
    // Standard lathed meshes sit on a world axis, and a tiny PCA tilt from
    // asymmetric triangulation is enough to break constant-station detection.
    // Same correction as the rotational path uses.
    Vec3 mn{ std::numeric_limits<double>::infinity(), std::numeric_limits<double>::infinity(), std::numeric_limits<double>::infinity()};
    Vec3 mx{-std::numeric_limits<double>::infinity(),-std::numeric_limits<double>::infinity(),-std::numeric_limits<double>::infinity()};
    for(int v:cv){const Vec3&q=m.vertices[v-1];
        mn.x=std::min(mn.x,q.x);mn.y=std::min(mn.y,q.y);mn.z=std::min(mn.z,q.z);
        mx.x=std::max(mx.x,q.x);mx.y=std::max(mx.y,q.y);mx.z=std::max(mx.z,q.z);}
    double dd[3]={mx.x-mn.x,mx.y-mn.y,mx.z-mn.z};
    int bestAxis=-1;double bestEq=1e9;
    for(int a=0;a<3;++a){int b=(a+1)%3,c=(a+2)%3;
        double den=std::max(1e-9,std::max(dd[b],dd[c]));
        double eq=std::abs(dd[b]-dd[c])/den; if(eq<bestEq){bestEq=eq;bestAxis=a;}}
    // Two transverse spans must match for this to be a body of revolution at
    // all. Without that the covariance axis is meaningless and the generic
    // planner is the right place for the component.
    if(bestEq>=0.06) return out;
    axis=(bestAxis==0?Vec3{1,0,0}:(bestAxis==1?Vec3{0,1,0}:Vec3{0,0,1}));

    // 20 degrees sits above the 12.7 of the steepest dome ring on a 12-sided
    // OilTank and far below its 64.7 rim. The direction test, not this number,
    // is what removes the wall edges.
    constexpr double CREASE_DEG=20.0;
    std::set<EdgeKey> creased;
    for(const auto&kv:t.edges){
        const auto&e=kv.second;
        if(e.faces.size()!=2) continue;
        if(!cf.count(e.faces[0])||!cf.count(e.faces[1])) continue;
        if(e.openBoundary) continue;
        if(e.dihedralDeg<CREASE_DEG) continue;
        const Vec3 d=m.vertices[e.key.b-1]-m.vertices[e.key.a-1];
        if(len2(d)<1e-18) continue;
        if(std::abs(dot(norm(d),axis))>0.35) continue;     // must run around the axis
        creased.insert(e.key);
    }
    if(creased.size()<8) return out;

    for(const auto&ec:edgeConnectedComponents(creased)){
        if(ec.size()<8) continue;
        if(!looksLikeClosedLoop(ec)) continue;
        std::vector<EdgeKey> edges(ec.begin(),ec.end());
        if(loopEdgeLengthCV(t,edges)>0.22) continue;       // round, as elsewhere

        std::set<int> vs; for(const auto&e:edges){vs.insert(e.a);vs.insert(e.b);}
        if(vs.size()<8) continue;
        const Vec3 c=loopCenter(m,edges);
        double radius=0.0,maxDev=0.0,length=0.0;
        for(int v:vs){const Vec3 d=m.vertices[v-1]-c;
            radius+=len(d); maxDev=std::max(maxDev,std::abs(dot(d,axis)));}
        radius/=(double)vs.size();
        if(radius<=1e-9) continue;
        if(maxDev>radius*0.08) continue;                   // a station is planar
        for(const auto&e:edges){auto it=t.edges.find(e);
            if(it!=t.edges.end()) length+=it->second.length;}

        PlanarLoopCandidate cand;
        cand.edges=edges; cand.center=c; cand.normal=axis; cand.length=length;
        out.push_back(cand);
    }
    if(!out.empty())
        diag("creased rings: "+std::to_string(out.size())+" station(s) on a curved-cap body");
    return out;
}

static bool tryAxialStandardAssist(
    const ObjMesh&m,const MeshTopo&t,const std::vector<int>&comp,const Profile&p,std::set<EdgeKey>&cuts)
{
    std::unordered_set<int>cf(comp.begin(),comp.end());
    // Axial detection needs truly planar caps/shoulders. A 5-degree merge angle
    // can accidentally merge the tiny facets of a high-segment cylinder/tube
    // into pseudo-planar bands, making recognition depend on segment count.
    // Keep this local threshold strict so 16-, 64- and 128-sided versions take
    // the same structural path.
    Profile axialProfile=p;
    axialProfile.planarAngle=std::min(1.0,p.planarAngle);
    auto loops=collectPlanarLoopCandidates(m,t,cf,axialProfile);
    // Curved caps bound no planar patch, so fall back to crease-found rings
    // rather than handing a lathed body to the generic net planner.
    // Genus 1 only looks like a body of revolution. A torus has creased
    // station rings too, but cutting it as a stack of bands gives 300 seams
    // and 12 charts where its own two-fundamental-cycle planner gives 36 and
    // 1. Leave it to tryTorusIdealAssist, which runs next.
    if(loops.size()<2 && !componentEulerGenusOne(m,t,comp)){
        auto rings=collectCreasedRingCandidates(m,t,cf);
        // Exactly two stations is what "one body between two caps" means,
        // and it is the whole case this fallback exists for. More than two
        // is a stepped or detailed lathe, which the planar-loop path and
        // addCurvatureRings already handle: on the production asset two
        // components report five stations each, and letting those through
        // cut 997 seams across 57 charts instead of 615 across 45, to move
        // max stretch only from 3.82 to 3.53. Not a trade worth making.
        if(rings.size()==2)
            for(auto&r:rings) loops.push_back(std::move(r));
    }
    if(loops.size()<2)return false;

    // Find the strongest family of parallel planar structural loops. Cylinders, boxes,
    // chamfered boxes and stepped/extruded parts all produce this pattern.
    const double cosParallel=std::cos(18.0/57.2957795130823208768);
    int bestSeed=-1;std::vector<int>bestFamily;double bestScore=-1.0;
    for(int i=0;i<(int)loops.size();++i){
        std::vector<int>fam;double score=0.0;
        for(int j=0;j<(int)loops.size();++j){
            if(std::abs(dot(norm(loops[i].normal),norm(loops[j].normal)))>=cosParallel){fam.push_back(j);score+=loops[j].length;}
        }
        if(fam.size()>=2 && (fam.size()>bestFamily.size() || (fam.size()==bestFamily.size()&&score>bestScore))){bestSeed=i;bestFamily=fam;bestScore=score;}
    }
    if(bestSeed<0||bestFamily.size()<2)return false;

    // Axial standard recognition is reserved for genuinely round Tube/Cylinder-style
    // stations. Rounded rectangles and ChamferBoxes also have parallel end loops, but
    // their long/short perimeter edges have a much larger length variation and must go
    // through the topology-aware patch-net planner instead.
    bool roundStation=false;
    for(int idx:bestFamily){
        if(loops[idx].edges.size()>=8 && loopEdgeLengthCV(t,loops[idx].edges)<=0.22){roundStation=true;break;}
    }
    if(!roundStation)return false;

    Vec3 axis=norm(loops[bestSeed].normal);Vec3 meanC{};
    for(int idx:bestFamily){if(dot(loops[idx].normal,axis)<0){} meanC=meanC+loops[idx].center;}
    meanC=meanC/(double)bestFamily.size();

    // Reject unrelated parallel loops scattered around an arbitrary model. Their centers must
    // approximately share one extrusion axis and span a meaningful distance.
    double minS=std::numeric_limits<double>::infinity(),maxS=-minS,maxPerp=0.0,meanRadius=0.0;
    int minIdx=-1,maxIdx=-1;
    for(int idx:bestFamily){
        Vec3 dc=loops[idx].center-meanC;double s=dot(dc,axis);Vec3 perp=dc-axis*s;maxPerp=std::max(maxPerp,len(perp));
        if(s<minS){minS=s;minIdx=idx;}if(s>maxS){maxS=s;maxIdx=idx;}
        meanRadius+=loops[idx].length/(2.0*3.14159265358979323846);
    }
    meanRadius/=bestFamily.size();double span=maxS-minS;
    if(span < t.avgEdge*0.60)return false;
    if(maxPerp > std::max(t.avgEdge*1.75,meanRadius*0.30))return false;

    // Avoid grabbing several almost-coincident bevel loops that describe the same station.
    // Keep the strongest/longest loop per small axial band, but preserve distinct concentric
    // loops at the same station (e.g. an annular shoulder) because they are real separators.
    std::vector<int>kept=bestFamily;
    std::sort(kept.begin(),kept.end(),[&](int a,int b){return dot(loops[a].center,axis)<dot(loops[b].center,axis);});

    std::set<EdgeKey>structuredLoops;
    for(int idx:kept)for(auto&e:loops[idx].edges)structuredLoops.insert(e);
    // Also take every ring where Gaussian curvature concentrates. On a plain
    // cylinder this is the two cap rings already found; on a lathe it adds the
    // shoulder rings between conical bands, which the planar-patch search cannot
    // see and without which the lateral surface is not developable.
    addCurvatureRings(m,t,cf,axis,structuredLoops);
    if(structuredLoops.size()<3)return false;

    // Genus-0 closed solids (cylinder/lathe) need one continuous global slit.
    // Genus-1/open axial pieces (hollow tubes) are different: once the four
    // structural junction rings are cut, each resulting band needs exactly one
    // opening. Adding the global slit as well creates an unnecessary fifth slit.
    long long chi=0; const bool closedSolid=componentClosedChi(m,t,comp,chi) && chi==2;
    std::vector<EdgeKey>slit;
    if(closedSolid){
        std::unordered_set<int>src,dst,rv;
        for(int f:comp){auto&fc=m.faces[f];for(auto&c:fc.c)rv.insert(c.v);}
        for(auto&e:loops[maxIdx].edges){src.insert(e.a);src.insert(e.b);}
        for(auto&e:loops[minIdx].edges){dst.insert(e.a);dst.insert(e.b);}
        if(!dijkstraAxialSlit(m,t,rv,structuredLoops,src,dst,axis,slit))return false;
    }

    // For a closed solid of genus 0, keep only two strongest station loops plus one
    // longitudinal slit. This avoids the old failure where a lathed/capsule-like model
    // received every detected station ring and was shredded into many strips.
    if(closedSolid && kept.size()>2){
        std::vector<int> ranked=kept;
        std::sort(ranked.begin(),ranked.end(),[&](int a,int b){
            double sa=loops[a].avgBoundaryAngle*loops[a].strongFraction;
            double sb=loops[b].avgBoundaryAngle*loops[b].strongFraction;
            if(std::abs(sa-sb)>1e-9)return sa>sb;
            return loops[a].length>loops[b].length;
        });
        structuredLoops.clear();
        for(int k=0;k<std::min<int>(2,ranked.size());++k)for(const auto&e:loops[ranked[k]].edges)structuredLoops.insert(e);
    }
    cuts=structuredLoops;
    if(closedSolid){
        if(g_protectedEdges) for(const auto&e:slit) g_protectedEdges->insert(e);
        for(const auto&e:slit) cuts.insert(e);
    }
    if(!closedSolid){
        // Hollow/open axial pieces still need one opening per resulting wall/cap band.
        addLongitudinalOpenings(m,t,cf,p,cuts);
        pruneTinyBranches(t,p,cuts);
    }
    return !cuts.empty();
}



// V2.5 FINAL topology-aware Standard Geometry helpers -------------------------------------------------
// High-confidence topology-first patterns are attempted before the generic planner:
//   * Box / chamfer-box / extruded hard-surface solids -> one connected patch net.
//   * Cylinder / hollow tube -> cap separator loops + one opening per resulting band.
//   * Smooth genus-1 torus -> one meridian cycle + one longitude cycle.
// If confidence is low, the existing V2.2 feature-aware planner remains the fallback.

struct PatchAdj {
    int a=-1,b=-1;
    std::vector<EdgeKey> edges;
    double length=0.0;
    double meanAngle=0.0;
};

static double componentFlatLengthFraction(const MeshTopo&t,const std::vector<int>&comp,double angleDeg=1.25){
    std::unordered_set<int>cf(comp.begin(),comp.end()); double flat=0.0,total=0.0;
    for(const auto&kv:t.edges){const auto&e=kv.second;if(e.faces.size()==2&&cf.count(e.faces[0])&&cf.count(e.faces[1])){
        total+=e.length;if(e.dihedralDeg<=angleDeg)flat+=e.length;
    }}
    return total>1e-12?flat/total:0.0;
}

// Maya-style topology-aware hard-surface net.
// 1) Collapse triangulation/coplanar faces into logical surface patches.
// 2) Build the dual adjacency graph of those patches.
// 3) Keep a maximum-quality spanning tree as hinges.
// 4) Cut only the remaining patch boundaries, producing one coherent low-cut net.
// Smooth/rounded patch boundaries are deliberately preferred as hinges; sharper corners
// are preferred seam locations. This makes bevel/chamfer bands stay attached instead of
// being shredded into separate strips.
static bool tryHardSurfaceIdealNet(
    const ObjMesh&m,const MeshTopo&t,const std::vector<int>&comp,const Profile&p,std::set<EdgeKey>&cuts)
{
    std::unordered_set<int> cf(comp.begin(),comp.end());

    // Hard-surface meshes made from boxes, chamfered boxes, furniture, bridge panels,
    // machinery etc. normally contain a meaningful amount of truly coplanar internal
    // triangulation. This gate keeps smooth spheres/freeform meshes out of the patch-net path.
    const double flatFrac=componentFlatLengthFraction(t,comp,1.25);

    // Smooth rounded boxes can have almost no strictly coplanar edge length even though
    // every vertex still lies close to one of the six oriented bounding-box slabs. Use a
    // conservative box-surface occupancy test to distinguish them from spheres/blobs.
    std::unordered_set<int> gateVerts; for(int f:comp)for(const auto&co:m.faces[f].c)gateVerts.insert(co.v);
    Vec3 gmin{ std::numeric_limits<double>::infinity(), std::numeric_limits<double>::infinity(), std::numeric_limits<double>::infinity() };
    Vec3 gmax{-std::numeric_limits<double>::infinity(),-std::numeric_limits<double>::infinity(),-std::numeric_limits<double>::infinity() };
    for(int vi:gateVerts){const Vec3&q=m.vertices[vi-1];gmin.x=std::min(gmin.x,q.x);gmin.y=std::min(gmin.y,q.y);gmin.z=std::min(gmin.z,q.z);gmax.x=std::max(gmax.x,q.x);gmax.y=std::max(gmax.y,q.y);gmax.z=std::max(gmax.z,q.z);}
    const double gx=std::max(1e-12,gmax.x-gmin.x), gy=std::max(1e-12,gmax.y-gmin.y), gz=std::max(1e-12,gmax.z-gmin.z);
    int slabVerts=0;
    for(int vi:gateVerts){const Vec3&q=m.vertices[vi-1];bool near=(std::min(std::abs(q.x-gmin.x),std::abs(gmax.x-q.x))<=0.05*gx)||(std::min(std::abs(q.y-gmin.y),std::abs(gmax.y-q.y))<=0.05*gy)||(std::min(std::abs(q.z-gmin.z),std::abs(gmax.z-q.z))<=0.05*gz);if(near)slabVerts++;}
    const double boxSurfaceFrac=gateVerts.empty()?0.0:(double)slabVerts/gateVerts.size();
    const bool roundedBoxLike=(boxSurfaceFrac>=0.85);
    const double gateSharpFrac=componentSharpLengthFraction(t,comp,35.0);
    diag("hard-gate flat="+std::to_string(flatFrac)+" boxFrac="+std::to_string(boxSurfaceFrac)+" rounded="+std::to_string((int)roundedBoxLike)+" sharp="+std::to_string(gateSharpFrac));
    if(gateSharpFrac<0.08 && !roundedBoxLike) return false; // smooth sphere/blob belongs to smooth planners
    if(flatFrac < 0.14 && !roundedBoxLike) return false;

    Profile pp=p;
    // Strict for ordinary panelized hard-surface meshes; rounded boxes need the smooth
    // fillet progression merged back into six logical side patches.
    const double localSharpFrac=gateSharpFrac;
    pp.planarAngle = (roundedBoxLike && localSharpFrac<0.10) ? 20.0 : std::min(2.0,std::max(0.75,p.planarAngle*0.30));
    auto patches=planarPatches(m,t,cf,pp);
    if(patches.size()<4 || patches.size()>320) return false;

    // Adaptive bevel grouping for elongated closed hard-surface parts. A strict
    // 1-2 degree patch angle correctly identifies box panels, but subdivides a
    // rounded rail/beam bevel into scores of tiny strips. If the component is
    // closed, strongly elongated and produces a very dense patch graph, merge
    // the smooth bevel progression (up to 20 deg) before choosing chart borders.
    long long preChi=0; const bool preClosed=componentClosedChi(m,t,comp,preChi);
    Vec3 bbMin{ std::numeric_limits<double>::infinity(), std::numeric_limits<double>::infinity(), std::numeric_limits<double>::infinity() };
    Vec3 bbMax{-std::numeric_limits<double>::infinity(),-std::numeric_limits<double>::infinity(),-std::numeric_limits<double>::infinity() };
    std::unordered_set<int> compVerts; for(int f:comp)for(const auto&co:m.faces[f].c)compVerts.insert(co.v);
    for(int vi:compVerts){const Vec3&q=m.vertices[vi-1];bbMin.x=std::min(bbMin.x,q.x);bbMin.y=std::min(bbMin.y,q.y);bbMin.z=std::min(bbMin.z,q.z);bbMax.x=std::max(bbMax.x,q.x);bbMax.y=std::max(bbMax.y,q.y);bbMax.z=std::max(bbMax.z,q.z);}
    double dims[3]={bbMax.x-bbMin.x,bbMax.y-bbMin.y,bbMax.z-bbMin.z};
    double dmax=std::max(dims[0],std::max(dims[1],dims[2])); double dmin=std::max(1e-12,std::min(dims[0],std::min(dims[1],dims[2])));
    const double aspect=dmax/dmin;
    if(preClosed && aspect>4.0 && patches.size()>80){
        Profile smoothPP=pp; smoothPP.planarAngle=20.0;
        auto merged=planarPatches(m,t,cf,smoothPP);
        if(merged.size()>=4 && merged.size()<patches.size()) patches=std::move(merged);
    }
    diag("hard-surface patches="+std::to_string(patches.size())+" aspect="+std::to_string(aspect));

    std::vector<int> facePatch(m.faces.size(),-1);
    std::vector<double> patchArea(patches.size(),0.0);
    for(int pi=0;pi<(int)patches.size();++pi){
        for(int f:patches[pi]){facePatch[f]=pi;patchArea[pi]+=t.faceArea[f];}
    }

    std::map<std::pair<int,int>,PatchAdj> amap;
    for(const auto&kv:t.edges){
        const auto&e=kv.second; if(e.faces.size()!=2) continue;
        int f0=e.faces[0],f1=e.faces[1]; if(!cf.count(f0)||!cf.count(f1)) continue;
        int a=facePatch[f0],b=facePatch[f1]; if(a<0||b<0||a==b) continue;
        if(a>b) std::swap(a,b);
        auto key=std::make_pair(a,b); auto&pa=amap[key]; pa.a=a;pa.b=b;pa.edges.push_back(e.key);
        pa.length+=e.length;pa.meanAngle+=e.dihedralDeg*e.length;
    }
    if(amap.size()<patches.size()-1) return false;

    std::vector<PatchAdj> adjs; adjs.reserve(amap.size());
    for(auto&kv:amap){auto a=kv.second;if(a.length>0)a.meanAngle/=a.length;adjs.push_back(std::move(a));}

    struct DSU{std::vector<int>p,r;DSU(int n):p(n),r(n,0){for(int i=0;i<n;i++)p[i]=i;}int F(int x){return p[x]==x?x:p[x]=F(p[x]);}bool U(int a,int b){a=F(a);b=F(b);if(a==b)return false;if(r[a]<r[b])std::swap(a,b);p[b]=a;if(r[a]==r[b])r[a]++;return true;}};
    std::vector<int> order(adjs.size()); for(int i=0;i<(int)order.size();++i)order[i]=i;
    std::sort(order.begin(),order.end(),[&](int ia,int ib){
        const auto&A=adjs[ia];const auto&B=adjs[ib];
        auto hingeScore=[&](const PatchAdj&x){
            double smallArea=std::min(patchArea[x.a],patchArea[x.b]);
            double areaScale=1.0+0.16*std::log1p(smallArea/std::max(1e-12,t.avgEdge*t.avgEdge));
            // Smooth transitions are valuable hinges. 90-degree corners remain viable, but
            // lose ties against chamfer/bevel continuity of similar length.
            double smoothBonus=1.0+1.35*std::exp(-x.meanAngle/18.0);
            double verySharpPenalty=1.0/(1.0+0.22*std::max(0.0,(x.meanAngle-70.0)/20.0));
            return x.length*areaScale*smoothBonus*verySharpPenalty;
        };
        return hingeScore(A)>hingeScore(B);
    });

    // A single spanning-tree net is mathematically minimal, but on closed hard-surface
    // solids it often creates one huge zig-zag island. Maya/Unfold3D-style results are
    // cleaner when the patch graph is intentionally left as a small forest. Four charts
    // is a strong default for box/chamfer-box style solids: a triangulated cube keeps two
    // hinges and cuts ten of its twelve structural edges instead of forcing a six-face cross.
    // This is automatic policy, not a user-facing preset.
    long long hardChi=0; const bool hardClosed=componentClosedChi(m,t,comp,hardChi);
    int targetCharts=1;
    if(hardClosed){
        // Simple box/chamfer-box solids target four clean islands. Highly elongated
        // closed parts that were bevel-grouped above keep more longitudinal panels;
        // this avoids forcing unrelated sides into one sprawling shell.
        if(roundedBoxLike && localSharpFrac<0.10) targetCharts=std::min(2,(int)patches.size());
        else if(aspect>4.0 && patches.size()>=12) targetCharts=std::min(12,(int)patches.size());
        else targetCharts=std::min(4,(int)patches.size());
    }
    const int targetHinges = std::max(0, (int)patches.size()-targetCharts);
    DSU dsu((int)patches.size()); std::set<std::pair<int,int>> keep; int kept=0;
    for(int oi:order){const auto&a=adjs[oi];if(dsu.U(a.a,a.b)){keep.insert({a.a,a.b});if(++kept>=targetHinges)break;}}
    if(kept<targetHinges) return false;

    cuts.clear();
    for(const auto&a:adjs){
        if(!keep.count({a.a,a.b})) for(const auto&e:a.edges){
            auto it=t.edges.find(e);if(it!=t.edges.end()&&!it->second.openBoundary)cuts.insert(e);
        }
    }

    // Closed hard-surface objects need a real opening, not a token 2-3 edge slit.
    // The cycle rank of the patch graph tells us whether a meaningful net was created.
    const size_t cycleRank = adjs.size()>=patches.size() ? adjs.size()-patches.size()+1 : 0;
    if(cycleRank==0 || cuts.size()<std::min<size_t>(4,std::max<size_t>(1,patches.size()/8))) return false;

    // Closed panelized solids retain every structural border segment. On open parts,
    // prune only tiny dangling twigs; otherwise open beveled strips can explode into
    // hundreds of meaningless micro-seams.
    if(!hardClosed) pruneTinyBranches(t,p,cuts);
    return !cuts.empty();
}

static bool jacobiSmallestEigenVector(const double Ain[3][3],Vec3&out){
    double a[3][3]; for(int i=0;i<3;i++)for(int j=0;j<3;j++)a[i][j]=Ain[i][j];
    double v[3][3]={{1,0,0},{0,1,0},{0,0,1}};
    for(int it=0;it<32;it++){
        int p=0,q=1;double mx=std::abs(a[0][1]);
        if(std::abs(a[0][2])>mx){p=0;q=2;mx=std::abs(a[0][2]);}
        if(std::abs(a[1][2])>mx){p=1;q=2;mx=std::abs(a[1][2]);}
        if(mx<1e-12)break;
        double phi=0.5*std::atan2(2*a[p][q],a[q][q]-a[p][p]);double c=std::cos(phi),s=std::sin(phi);
        for(int k=0;k<3;k++){double apk=a[p][k],aqk=a[q][k];a[p][k]=c*apk-s*aqk;a[q][k]=s*apk+c*aqk;}
        for(int k=0;k<3;k++){double akp=a[k][p],akq=a[k][q];a[k][p]=c*akp-s*akq;a[k][q]=s*akp+c*akq;}
        for(int k=0;k<3;k++){double vkp=v[k][p],vkq=v[k][q];v[k][p]=c*vkp-s*vkq;v[k][q]=s*vkp+c*vkq;}
    }
    int mi=0;if(a[1][1]<a[mi][mi])mi=1;if(a[2][2]<a[mi][mi])mi=2;out=norm({v[0][mi],v[1][mi],v[2][mi]});return len2(out)>1e-12;
}

static bool componentEulerGenusOne(const ObjMesh&m,const MeshTopo&t,const std::vector<int>&comp){
    std::unordered_set<int>fs(comp.begin(),comp.end()),vs;std::set<EdgeKey>es;bool open=false;
    for(int f:comp){for(const auto&c:m.faces[f].c)vs.insert(c.v);}
    for(const auto&kv:t.edges){const auto&e=kv.second;int n=0;for(int f:e.faces)if(fs.count(f))n++;if(n){es.insert(e.key);if(n==1)open=true;}}
    if(open)return false; long long chi=(long long)vs.size()-(long long)es.size()+(long long)comp.size(); return chi==0;
}

static bool pickDirectionalClosedLoop(const ObjMesh&m,const MeshTopo&t,const std::unordered_set<int>&cf,const Vec3&axis,bool wantMajor,std::vector<EdgeKey>&best){
    std::set<EdgeKey>cand; Vec3 c{};std::unordered_set<int>vs;
    for(int f:cf)for(const auto&co:m.faces[f].c)vs.insert(co.v);for(int v:vs)c=c+m.vertices[v-1];if(!vs.empty())c=c/(double)vs.size();
    for(const auto&kv:t.edges){const auto&e=kv.second;if(e.faces.size()!=2||!cf.count(e.faces[0])||!cf.count(e.faces[1]))continue;
        Vec3 mid=(m.vertices[e.key.a-1]+m.vertices[e.key.b-1])*0.5;Vec3 rel=mid-c;Vec3 radial=rel-axis*dot(rel,axis);double rl=len(radial);if(rl<1e-9)continue;radial=radial/rl;Vec3 tang=norm(cross(axis,radial));Vec3 d=norm(m.vertices[e.key.b-1]-m.vertices[e.key.a-1]);double maj=std::abs(dot(d,tang));double minr=std::sqrt(std::max(0.0,1.0-maj*maj));
        double score=wantMajor?maj:minr;double other=wantMajor?minr:maj;if(score>0.82 && score>other*1.35)cand.insert(e.key);
    }
    if(cand.empty())return false;auto cs=edgeConnectedComponents(cand);double bestLen=std::numeric_limits<double>::infinity();
    for(auto&ec:cs){if(!looksLikeClosedLoop(ec))continue;double L=loopLength(t,ec);if(L<bestLen){bestLen=L;best=ec;}}
    return !best.empty();
}

static double componentSharpLengthFraction(const MeshTopo&t,const std::vector<int>&comp,double angleDeg=35.0){
    std::unordered_set<int>cf(comp.begin(),comp.end()); double sharp=0.0,total=0.0;
    for(const auto&kv:t.edges){const auto&e=kv.second;if(e.faces.size()==2&&cf.count(e.faces[0])&&cf.count(e.faces[1])){total+=e.length;if(e.dihedralDeg>angleDeg)sharp+=e.length;}}
    return total>1e-12?sharp/total:0.0;
}


static double wrapPi(double a){
    const double PI=3.14159265358979323846, TWO=2.0*PI;
    while(a<=-PI)a+=TWO; while(a>PI)a-=TWO; return a;
}

// Robust torus grid fallback. Converted 3ds Max tori are regular two-parameter
// meshes, but diagonal triangulation can defeat the older direction-only cycle picker.
// Parameterize vertices geometrically around the PCA axis, then recover one exact
// constant-major-angle ring and one exact constant-minor-angle ring from the mesh.
static bool pickExactParamLoop(const ObjMesh&m,const MeshTopo&t,const std::unordered_set<int>&cf,
                               const Vec3&ctr,const Vec3&axis,const Vec3&u,const Vec3&v,
                               double majorRadius,bool useTheta,std::vector<EdgeKey>&best)
{
    std::unordered_set<int>vs; for(int f:cf)for(const auto&co:m.faces[f].c)vs.insert(co.v);
    std::unordered_map<int,double>par;
    std::vector<double>targets; targets.reserve(vs.size());
    for(int vi:vs){
        Vec3 d=m.vertices[vi-1]-ctr; double x=dot(d,u), y=dot(d,v), z=dot(d,axis);
        double rho=std::sqrt(x*x+y*y); double theta=std::atan2(y,x); double phi=std::atan2(z,rho-majorRadius);
        par[vi]=useTheta?theta:phi; targets.push_back(par[vi]);
    }
    const double tol=1e-5; size_t bestN=std::numeric_limits<size_t>::max();
    struct Along{EdgeKey key;double a,b;}; std::vector<Along> along;   // only edges that run along the parameter
    for(const auto&kv:t.edges){const auto&e=kv.second;if(e.faces.size()!=2||!cf.count(e.faces[0])||!cf.count(e.faces[1]))continue;
        auto ia=par.find(e.key.a),ib=par.find(e.key.b);if(ia==par.end()||ib==par.end())continue;
        if(std::abs(wrapPi(ia->second-ib->second))<2.0*tol) along.push_back({e.key,ia->second,ib->second});}
    for(double target:targets){
        std::set<EdgeKey>cand;
        for(const auto&e:along) if(std::abs(wrapPi(e.a-target))<tol && std::abs(wrapPi(e.b-target))<tol)cand.insert(e.key);
        if(cand.empty())continue;
        for(auto&ec:edgeConnectedComponents(cand)){
            if(ec.size()<4||!looksLikeClosedLoop(ec))continue;
            if(ec.size()<bestN){bestN=ec.size();best=ec;}
        }
    }
    return !best.empty();
}

static bool tryTorusIdealAssist(const ObjMesh&m,const MeshTopo&t,const std::vector<int>&comp,std::set<EdgeKey>&cuts){
    if(comp.size()<24||!componentEulerGenusOne(m,t,comp))return false;
    // Torus assist is strictly for a smooth genus-1 surface. A 3ds Max Tube is also
    // genus-1 topologically, but has strong cap/wall creases and must be handled by
    // the axial Tube recognizer instead.
    std::unordered_set<int>cf(comp.begin(),comp.end());
    if(componentSharpLengthFraction(t,comp,35.0)>0.18)return false;
    Vec3 ctr{};std::unordered_set<int>vs;for(int f:comp)for(const auto&co:m.faces[f].c)vs.insert(co.v);for(int v:vs)ctr=ctr+m.vertices[v-1];ctr=ctr/(double)vs.size();
    double C[3][3]={{0}};for(int v:vs){Vec3 d=m.vertices[v-1]-ctr;double q[3]={d.x,d.y,d.z};for(int i=0;i<3;i++)for(int j=0;j<3;j++)C[i][j]+=q[i]*q[j];}
    Vec3 axis;if(!jacobiSmallestEigenVector(C,axis))return false;
    std::vector<EdgeKey>minorLoop,majorLoop;
    bool okMinor=pickDirectionalClosedLoop(m,t,cf,axis,false,minorLoop);
    bool okMajor=pickDirectionalClosedLoop(m,t,cf,axis,true,majorLoop);
    if(!okMinor||!okMajor){
        // Build a stable orthonormal basis in the torus plane. Use the largest-variance
        // PCA direction when possible; an arbitrary perpendicular is only a fallback.
        Vec3 ref=std::abs(axis.x)<0.8?Vec3{1,0,0}:Vec3{0,0,1};
        Vec3 u=norm(ref-axis*dot(ref,axis)); Vec3 v=norm(cross(axis,u));
        double R=0.0; for(int vi:vs){Vec3 d=m.vertices[vi-1]-ctr;double z=dot(d,axis);Vec3 rp=d-axis*z;R+=len(rp);} R/=std::max<size_t>(1,vs.size());
        if(!okMinor) okMinor=pickExactParamLoop(m,t,cf,ctr,axis,u,v,R,true,minorLoop);
        if(!okMajor) okMajor=pickExactParamLoop(m,t,cf,ctr,axis,u,v,R,false,majorLoop);
    }
    if(!okMinor||!okMajor)return false;
    cuts.clear();for(auto&e:minorLoop)cuts.insert(e);for(auto&e:majorLoop)cuts.insert(e);return cuts.size()>=6;
}

static std::set<EdgeKey> planarBoundaryLoops(const ObjMesh&m,const MeshTopo&t,const std::unordered_set<int>&compFaces,const Profile&p){
    std::set<EdgeKey> seams;auto patches=planarPatches(m,t,compFaces,p);
    for(auto&patch:patches){
        double area=0;std::unordered_set<int>pf(patch.begin(),patch.end());for(int f:patch)area+=t.faceArea[f];
        if(area < t.totalArea*p.minRegionAreaFrac) continue;
        std::set<EdgeKey>bd;bool hasOutside=false;
        for(auto&kv:t.edges){auto&e=kv.second;int inCount=0;for(int f:e.faces)if(pf.count(f))inCount++;if(inCount==1){bd.insert(e.key);if(e.faces.size()==2)hasOutside=true;}}
        if(!hasOutside||bd.size()<3) continue;
        auto comps=edgeConnectedComponents(bd);
        for(auto&ec:comps){if(!looksLikeClosedLoop(ec))continue;
            // Require the loop to border a real normal change; excludes arbitrary patch fragmentation.
            double angleSum=0;int angleN=0, strongN=0;
            for(auto&e:ec){auto it=t.edges.find(e);if(it!=t.edges.end()&&it->second.faces.size()==2){angleSum+=it->second.dihedralDeg;angleN++;if(it->second.dihedralDeg>=p.featureAngle)strongN++;}}
            double avgAng=angleN?angleSum/angleN:0; double strongFrac=angleN?(double)strongN/angleN:0.0;
            // A real cap/structural separator has most of its perimeter on a meaningful normal break.
            // This rejects individual cylinder side quads, whose top/bottom edges are sharp but vertical borders are smooth.
            if(avgAng < p.featureAngle*0.70 || strongFrac < 0.65) continue;
            for(auto&e:ec){auto it=t.edges.find(e);if(it!=t.edges.end()&&!it->second.openBoundary)seams.insert(e);}
        }
    }
    return seams;
}

static std::vector<std::vector<int>> faceRegionsAfterCuts(const ObjMesh&m,const MeshTopo&t,const std::unordered_set<int>&compFaces,const std::set<EdgeKey>&cuts){
    std::vector<std::vector<int>>adj(m.faces.size());
    for(auto&kv:t.edges){auto&e=kv.second;if(e.faces.size()!=2||cuts.count(e.key))continue;int a=e.faces[0],b=e.faces[1];if(compFaces.count(a)&&compFaces.count(b)){adj[a].push_back(b);adj[b].push_back(a);}}
    std::unordered_set<int>seen;std::vector<std::vector<int>>rs;
    for(int s:compFaces)if(!seen.count(s)){std::queue<int>q;q.push(s);seen.insert(s);std::vector<int>r;while(!q.empty()){int f=q.front();q.pop();r.push_back(f);for(int n:adj[f])if(!seen.count(n)){seen.insert(n);q.push(n);}}rs.push_back(std::move(r));}return rs;
}

static std::vector<std::vector<EdgeKey>> regionBoundaryComponents(const MeshTopo&t,const std::unordered_set<int>&rf,const std::set<EdgeKey>&cuts){
    std::set<EdgeKey>bd;
    for(auto&kv:t.edges){auto&e=kv.second;int in=0;for(int f:e.faces)if(rf.count(f))in++;
        if(in==1 && (e.openBoundary || cuts.count(e.key) || e.faces.size()==2)) bd.insert(e.key);
    }
    return edgeConnectedComponents(bd);
}

static Vec3 verticesCentroid(const ObjMesh&m,const std::vector<EdgeKey>&edges){
    std::set<int>vs;for(auto&e:edges){vs.insert(e.a);vs.insert(e.b);}Vec3 c{};for(int v:vs)c=c+m.vertices[v-1];return vs.empty()?c:c/(double)vs.size();
}

struct PrevRec { int v=0; EdgeKey e; bool has=false; };
static bool shortestPathBetweenSets(const ObjMesh&m,const MeshTopo&t,const std::unordered_set<int>&regionVerts,const std::set<EdgeKey>&blocked,const std::unordered_set<int>&sources,const std::unordered_set<int>&targets,const Vec3&axis,std::vector<EdgeKey>&path){
    const double INF=std::numeric_limits<double>::infinity();std::vector<double>d(m.vertices.size()+1,INF);std::vector<PrevRec>pr(m.vertices.size()+1);
    using Q=std::pair<double,int>;std::priority_queue<Q,std::vector<Q>,std::greater<Q>>pq;for(int s:sources)if(regionVerts.count(s)){d[s]=0;pq.push({0,s});}
    int hit=0;Vec3 ax=norm(axis);bool useAxis=len2(ax)>1e-12;
    while(!pq.empty()){auto [cd,v]=pq.top();pq.pop();if(cd!=d[v])continue;if(targets.count(v)){hit=v;break;}
        for(auto&e:t.vertexEdges[v]){if(blocked.count(e))continue;int o=(e.a==v?e.b:e.a);if(!regionVerts.count(o))continue;auto it=t.edges.find(e);if(it==t.edges.end())continue;
            Vec3 ev=norm(m.vertices[o-1]-m.vertices[v-1]);double align=useAxis?std::abs(dot(ev,ax)):0.5;double smoothPenalty=1.0+1.7*(1.0-align);
            // Prefer corners/creases for a seam when they are available, but not enough to override path length.
            double creaseBonus=1.0-0.35*clampd(it->second.dihedralDeg/90.0,0.0,1.0);double w=std::max(1e-9,it->second.length*smoothPenalty*creaseBonus);
            double nd=cd+w;if(nd<d[o]){d[o]=nd;pr[o]={v,e,true};pq.push({nd,o});}
        }
    }
    if(!hit)return false;path.clear();int cur=hit;while(!sources.count(cur)){auto&r=pr[cur];if(!r.has){path.clear();return false;}path.push_back(r.e);cur=r.v;}std::reverse(path.begin(),path.end());return !path.empty();
}

static void addLongitudinalOpenings(const ObjMesh&m,const MeshTopo&t,const std::unordered_set<int>&compFaces,const Profile&p,std::set<EdgeKey>&cuts){
    auto regions=faceRegionsAfterCuts(m,t,compFaces,cuts);
    for(auto&r:regions){
        double area=0;std::unordered_set<int>rf(r.begin(),r.end());std::unordered_set<int>rv;for(int f:r){area+=t.faceArea[f];auto&fc=m.faces[f];for(auto&c:fc.c)rv.insert(c.v);}if(area<t.totalArea*p.minRegionAreaFrac)continue;
        auto bcs=regionBoundaryComponents(t,rf,cuts);std::vector<std::vector<EdgeKey>> loops;for(auto&bc:bcs)if(bc.size()>=2)loops.push_back(bc);
        if(loops.size()>=2){
            // Connect the two boundary components with the largest centroid separation.
            int bi=0,bj=1;double best=-1;for(int i=0;i<(int)loops.size();++i)for(int j=i+1;j<(int)loops.size();++j){Vec3 a=verticesCentroid(m,loops[i]),b=verticesCentroid(m,loops[j]);double q=len2(b-a);if(q>best){best=q;bi=i;bj=j;}}
            std::unordered_set<int>A,B;for(auto&e:loops[bi]){A.insert(e.a);A.insert(e.b);}for(auto&e:loops[bj]){B.insert(e.a);B.insert(e.b);}Vec3 ca=verticesCentroid(m,loops[bi]),cb=verticesCentroid(m,loops[bj]);
            std::vector<EdgeKey>path;if(shortestPathBetweenSets(m,t,rv,cuts,A,B,cb-ca,path)){for(auto&e:path)if(!t.edges.at(e).openBoundary){cuts.insert(e);if(g_protectedEdges)g_protectedEdges->insert(e);}}        
        }else if(loops.empty() && p.addClosedFallback && r.size()>=12){
            // Closed smooth region fallback: create one long controlled slit rather than random little cuts.
            // Approximate a geodesic diameter with two Dijkstra-like sweeps on the edge graph.
            int seed=*rv.begin();
            auto farthest=[&](int s,std::vector<int>*prevOut)->int{
                std::vector<double>d(m.vertices.size()+1,std::numeric_limits<double>::infinity());std::vector<int>pr(m.vertices.size()+1,0);using Q=std::pair<double,int>;std::priority_queue<Q,std::vector<Q>,std::greater<Q>>pq;d[s]=0;pq.push({0,s});int far=s;
                while(!pq.empty()){auto [cd,v]=pq.top();pq.pop();if(cd!=d[v])continue;if(cd>d[far])far=v;for(auto&e:t.vertexEdges[v]){if(cuts.count(e))continue;int o=(e.a==v?e.b:e.a);if(!rv.count(o))continue;double nd=cd+t.edges.at(e).length;if(nd<d[o]){d[o]=nd;pr[o]=v;pq.push({nd,o});}}}
                if(prevOut)*prevOut=std::move(pr);return far;};
            int a=farthest(seed,nullptr);std::vector<int>pr;int b=farthest(a,&pr);int cur=b;while(cur!=a&&pr[cur]){EdgeKey e(cur,pr[cur]);if(!t.edges.at(e).openBoundary){cuts.insert(e);if(g_protectedEdges)g_protectedEdges->insert(e);}cur=pr[cur];}
        }
    }
}

static void pruneTinyBranches(const MeshTopo&t,const Profile&p,std::set<EdgeKey>&cuts){
    // Remove very short dangling seam twigs, but preserve loops, long connector
    // paths and anything registered as a structural opening.
    bool changed=true;double minLen=t.avgEdge*0.60;
    while(changed){changed=false;std::unordered_map<int,int>d;for(auto&e:cuts){d[e.a]++;d[e.b]++;}std::vector<EdgeKey>rm;
        for(auto&e:cuts){
            if(g_protectedEdges && g_protectedEdges->count(e)) continue;
            if((d[e.a]==1||d[e.b]==1)&&t.edges.at(e).length<minLen)rm.push_back(e);
        }
        for(auto&e:rm)if(cuts.erase(e))changed=true;
    }
}

// Euler characteristic of a closed component: 2 = sphere, 0 = torus.
static bool componentClosedChi(const ObjMesh&m,const MeshTopo&t,const std::vector<int>&comp,long long&chi){
    std::unordered_set<int>fs(comp.begin(),comp.end()),vs;std::set<EdgeKey>es;bool open=false;
    for(int f:comp) for(const auto&c:m.faces[f].c) vs.insert(c.v);
    for(const auto&kv:t.edges){const auto&e=kv.second;int n=0;for(int f:e.faces)if(fs.count(f))n++;
        if(n){es.insert(e.key);if(n==1)open=true;}}
    if(open) return false;
    chi=(long long)vs.size()-(long long)es.size()+(long long)comp.size();
    return true;
}

// ---------------------------------------------------------------------------
// Smooth closed genus-0 surface (sphere, ellipsoid, blob): the minimal cut is a
// SINGLE pole-to-pole meridian. The old planner had no path for this - a smooth
// sphere has no edge above featureAngle, so featureCycleCore came back empty and
// the legacy fallback shredded it into ~170 scattered cut edges.
// Poles are found from the valence anomaly of a UV sphere when present, and
// otherwise from a graph-geodesic farthest pair, which is antipodal on a sphere.
// ---------------------------------------------------------------------------

struct StationLoop {
    std::vector<EdgeKey> edges;
    double station=0.0;
    double radius=0.0;
};

static bool componentEulerAndBoundaries(const ObjMesh&m,const MeshTopo&t,const std::vector<int>&comp,
                                        long long&chi,std::vector<std::vector<EdgeKey>>&boundaryLoops,
                                        std::unordered_set<int>&componentVerts)
{
    std::unordered_set<int>cf(comp.begin(),comp.end()); std::set<EdgeKey>es,boundary;
    componentVerts.clear();
    for(int f:comp)for(const auto&co:m.faces[f].c)componentVerts.insert(co.v);
    for(const auto&kv:t.edges){const auto&e=kv.second;int n=0;for(int f:e.faces)if(cf.count(f))n++;if(n){es.insert(e.key);if(n==1)boundary.insert(e.key);}}
    chi=(long long)componentVerts.size()-(long long)es.size()+(long long)comp.size();
    boundaryLoops.clear(); if(!boundary.empty()) boundaryLoops=edgeConnectedComponents(boundary);
    return true;
}

static std::vector<StationLoop> collectRotationalStationLoops(const ObjMesh&m,const MeshTopo&t,
                                                               const std::unordered_set<int>&cf,
                                                               const std::unordered_set<int>&verts,
                                                               const Vec3&ctr,const Vec3&axis)
{
    double smin=std::numeric_limits<double>::infinity(),smax=-smin;
    for(int v:verts){double s=dot(m.vertices[v-1]-ctr,axis);smin=std::min(smin,s);smax=std::max(smax,s);}
    const double tol=std::max(1e-8,(smax-smin)*1e-5);
    std::set<EdgeKey>stationEdges;
    for(const auto&kv:t.edges){const auto&e=kv.second;if(e.faces.empty())continue;bool in=false;for(int f:e.faces)if(cf.count(f))in=true;if(!in)continue;
        double a=dot(m.vertices[e.key.a-1]-ctr,axis),b=dot(m.vertices[e.key.b-1]-ctr,axis);
        if(std::abs(a-b)<=tol)stationEdges.insert(e.key);
    }
    std::vector<StationLoop>out;
    for(auto&ec:edgeConnectedComponents(stationEdges)){
        if(ec.size()<8||!looksLikeClosedLoop(ec))continue;
        std::set<int>lv;for(const auto&e:ec){lv.insert(e.a);lv.insert(e.b);}double ss=0,rr=0;
        for(int v:lv){Vec3 d=m.vertices[v-1]-ctr;double a=dot(d,axis);Vec3 rp=d-axis*a;ss+=a;rr+=len(rp);}
        StationLoop L;L.edges=ec;L.station=ss/std::max<size_t>(1,lv.size());L.radius=rr/std::max<size_t>(1,lv.size());out.push_back(std::move(L));
    }
    std::sort(out.begin(),out.end(),[](const StationLoop&a,const StationLoop&b){if(std::abs(a.station-b.station)>1e-8)return a.station<b.station;return a.radius<b.radius;});
    return out;
}

// Smooth open surfaces need topology-aware cuts even when they have no sharp edges.
// This covers rotational bodies/lids and annular appendages without primitive names.
static bool trySmoothOpenRotationalAssist(const ObjMesh&m,const MeshTopo&t,const std::vector<int>&comp,
                                          const Profile&p,std::set<EdgeKey>&cuts)
{
    if(comp.size()<64) return false;
    if(componentSharpLengthFraction(t,comp,35.0)>0.08) return false;
    long long chi=0; std::vector<std::vector<EdgeKey>> boundaryLoops; std::unordered_set<int>rv;
    componentEulerAndBoundaries(m,t,comp,chi,boundaryLoops,rv);
    if(boundaryLoops.empty()) return false;
    std::unordered_set<int>cf(comp.begin(),comp.end());

    // Annulus/cylindrical open component: one connector between its two boundary cycles.
    if(chi==0 && boundaryLoops.size()==2){
        std::unordered_set<int>A,B;for(const auto&e:boundaryLoops[0]){A.insert(e.a);A.insert(e.b);}for(const auto&e:boundaryLoops[1]){B.insert(e.a);B.insert(e.b);}
        std::set<EdgeKey>blocked;std::vector<EdgeKey>path;Vec3 zero{};
        if(!shortestPathBetweenSets(m,t,rv,blocked,A,B,zero,path))return false;
        cuts.clear();for(const auto&e:path){auto it=t.edges.find(e);if(it!=t.edges.end()&&!it->second.openBoundary)cuts.insert(e);}
        return cuts.size()>=2;
    }
    if(chi!=1 || boundaryLoops.size()!=1) return false;

    // Detect rotational symmetry from covariance: two transverse variances are similar.
    Vec3 ctr{};for(int v:rv)ctr=ctr+m.vertices[v-1];ctr=ctr/std::max<size_t>(1,rv.size());
    double C[3][3]={{0}};for(int v:rv){Vec3 d=m.vertices[v-1]-ctr;double q[3]={d.x,d.y,d.z};for(int i=0;i<3;i++)for(int j=0;j<3;j++)C[i][j]+=q[i]*q[j];}
    Vec3 axis;if(!jacobiSmallestEigenVector(C,axis))return false;
    // If the AABB has two nearly identical transverse spans, prefer the remaining
    // world axis. This is exact for standard lathed meshes and avoids tiny PCA tilt
    // from asymmetric triangulation destroying constant-station ring detection.
    Vec3 mn{ std::numeric_limits<double>::infinity(),std::numeric_limits<double>::infinity(),std::numeric_limits<double>::infinity() };
    Vec3 mx{-std::numeric_limits<double>::infinity(),-std::numeric_limits<double>::infinity(),-std::numeric_limits<double>::infinity() };
    for(int v:rv){const Vec3&q=m.vertices[v-1];mn.x=std::min(mn.x,q.x);mn.y=std::min(mn.y,q.y);mn.z=std::min(mn.z,q.z);mx.x=std::max(mx.x,q.x);mx.y=std::max(mx.y,q.y);mx.z=std::max(mx.z,q.z);}
    double dd[3]={mx.x-mn.x,mx.y-mn.y,mx.z-mn.z};int bestAxis=-1;double bestEq=1e9;
    for(int a=0;a<3;++a){int b=(a+1)%3,c=(a+2)%3;double den=std::max(1e-9,std::max(dd[b],dd[c]));double eq=std::abs(dd[b]-dd[c])/den;if(eq<bestEq){bestEq=eq;bestAxis=a;}}
    if(bestEq<0.06){axis=(bestAxis==0?Vec3{1,0,0}:(bestAxis==1?Vec3{0,1,0}:Vec3{0,0,1}));}
    auto loops=collectRotationalStationLoops(m,t,cf,rv,ctr,axis); if(loops.size()<6)return false;

    double maxR=0,smin=std::numeric_limits<double>::infinity(),smax=-smin;
    for(const auto&L:loops){maxR=std::max(maxR,L.radius);smin=std::min(smin,L.station);smax=std::max(smax,L.station);}
    if(maxR<1e-9)return false;
    const double axialRatio=(smax-smin)/(2.0*maxR);

    int chosen=-1;
    if(axialRatio<0.45){
        // Shallow rotational lid: an internal neck/minimum-radius station separates
        // the knob from the broad lid while keeping both charts clean.
        double best=std::numeric_limits<double>::infinity();
        for(int i=1;i+1<(int)loops.size();++i){
            if(loops[i].radius<best){best=loops[i].radius;chosen=i;}
        }
    }else{
        // Body-like shell: start from the narrower axial end and choose the first
        // station that has reached roughly 72% of the maximum body radius. This
        // tracks the end of the base fillet rather than cutting every latitude ring.
        double minEndR=loops.front().radius,maxEndR=loops.back().radius;
        bool fromMin=minEndR<=maxEndR;
        if(fromMin){for(int i=0;i<(int)loops.size();++i)if(loops[i].radius>=0.72*maxR){chosen=i;break;}}
        else {for(int i=(int)loops.size()-1;i>=0;--i)if(loops[i].radius>=0.72*maxR){chosen=i;break;}}
    }
    if(chosen<0)return false;

    cuts.clear();for(const auto&e:loops[chosen].edges){auto it=t.edges.find(e);if(it!=t.edges.end()&&!it->second.openBoundary)cuts.insert(e);}
    if(cuts.size()<8)return false;

    if(axialRatio>=0.45){
        // Add one generator from the structural ring to the mesh boundary. The open
        // branch relieves the large body chart without creating a forest of rings.
        std::unordered_set<int>src,dst;for(const auto&e:loops[chosen].edges){src.insert(e.a);src.insert(e.b);}for(const auto&e:boundaryLoops[0]){dst.insert(e.a);dst.insert(e.b);}
        std::vector<EdgeKey>branch;if(dijkstraAxialSlit(m,t,rv,cuts,src,dst,axis,branch))for(const auto&e:branch){auto it=t.edges.find(e);if(it!=t.edges.end()&&!it->second.openBoundary)cuts.insert(e);}
    }
    return !cuts.empty();
}

static bool trySphereMeridian(const ObjMesh&m,const MeshTopo&t,const std::vector<int>&comp,std::set<EdgeKey>&cuts){
    if(comp.size()<24) return false;
    long long chi=0;
    if(!componentClosedChi(m,t,comp,chi)) return false;
    if(chi!=2) return false;                                   // not genus 0, or not closed
    if(componentSharpLengthFraction(t,comp,35.0)>0.10) return false;  // hard-surface: other paths own it

    std::unordered_set<int> cf(comp.begin(),comp.end()), rv;
    for(int f:comp) for(const auto&c:m.faces[f].c) rv.insert(c.v);
    if(rv.size()<12) return false;

    // component-local vertex valence
    std::unordered_map<int,int> valence;
    for(const auto&kv:t.edges){
        const auto&e=kv.second;
        bool inComp=false; for(int f:e.faces) if(cf.count(f)) inComp=true;
        if(!inComp) continue;
        valence[e.key.a]++; valence[e.key.b]++;
    }
    std::vector<int> vals; vals.reserve(valence.size());
    for(const auto&kv:valence) vals.push_back(kv.second);
    std::sort(vals.begin(),vals.end());
    const int median = vals.empty()?4:vals[vals.size()/2];

    std::vector<int> poles;
    for(const auto&kv:valence) if(kv.second>=median+2) poles.push_back(kv.first);

    auto dijkstra=[&](int s,std::vector<double>&d,std::vector<PrevRec>&pr){
        const double INF=std::numeric_limits<double>::infinity();
        d.assign(m.vertices.size()+1,INF); pr.assign(m.vertices.size()+1,PrevRec{});
        using Q=std::pair<double,int>; std::priority_queue<Q,std::vector<Q>,std::greater<Q>>pq;
        d[s]=0.0; pq.push({0.0,s});
        int far=s;
        while(!pq.empty()){
            auto [cd,v]=pq.top();pq.pop(); if(cd!=d[v])continue;
            if(cd>d[far]) far=v;
            for(const auto&e:t.vertexEdges[v]){
                const int o=(e.a==v?e.b:e.a);
                if(!rv.count(o))continue;
                auto it=t.edges.find(e); if(it==t.edges.end())continue;
                const double nd=cd+it->second.length;
                if(nd<d[o]){d[o]=nd;pr[o]={v,e,true};pq.push({nd,o});}
            }
        }
        return far;
    };

    int A=0,B=0;
    std::vector<double> d; std::vector<PrevRec> pr;
    if(poles.size()==2){
        A=poles[0]; B=poles[1];
        dijkstra(A,d,pr);
        if(!std::isfinite(d[B])) return false;
    }else{
        const int seed=*rv.begin();
        const int a=dijkstra(seed,d,pr);
        const int b=dijkstra(a,d,pr);
        A=a; B=b;
        if(A==B||!std::isfinite(d[B])) return false;
    }

    cuts.clear();
    int cur=B;
    int guard=0;
    while(cur!=A && guard++ < (int)m.vertices.size()+4){
        const auto&r=pr[cur];
        if(!r.has) { cuts.clear(); return false; }
        auto it=t.edges.find(r.e);
        if(it!=t.edges.end() && !it->second.openBoundary) cuts.insert(r.e);
        cur=r.v;
    }
    if(cur!=A){ cuts.clear(); return false; }
    return cuts.size()>=3;
}

static std::set<EdgeKey> planFeatureAwareLegacy(const ObjMesh&m,const MeshTopo&t,const std::vector<int>&comp,const Profile&p){
    std::unordered_set<int>cf(comp.begin(),comp.end());
    std::set<EdgeKey>cuts=featureCycleCore(m,t,cf,p);
    auto planar=planarBoundaryLoops(m,t,cf,p);cuts.insert(planar.begin(),planar.end());
    addLongitudinalOpenings(m,t,cf,p,cuts);pruneTinyBranches(t,p,cuts);
    // Never output true mesh boundaries: Max already has them for free.
    for(auto it=cuts.begin();it!=cuts.end();){auto ei=t.edges.find(*it);if(ei!=t.edges.end()&&ei->second.openBoundary)it=cuts.erase(it);else ++it;}
    return cuts;
}

// ---------------------------------------------------------------------------
// Disk-topology guarantee.
//
// Every parameterization method - LSCM, ABF, and the conformal stage that seeds
// Unfold3D - is well posed only on a disk. A region the planner leaves closed,
// carrying a handle, or with several boundary loops is where the solve degrades
// or fails outright. On a real production asset the V3.4 planner left 5 of 37
// charts non-disk, holding 25.8% of the surface area; the worst was a 54-triangle
// region with chi = -2 and 4 boundary loops covering 20.4% of the model.
//
// The individual planner paths each open SOME regions, but none of them
// guarantees the result, because each one only reasons about the structure it
// recognizes. This pass runs afterwards and repairs whatever is left:
//
//   b >= 2             -> connect boundary loop 0 to every other loop
//   b == 0             -> closed: cut a non-separating cycle, else a long slit
//   b == 1, chi != 1   -> handle: same treatment
//   still not a disk   -> last resort, keep a dual spanning tree of the region
//                         and cut the rest, which is simply connected by
//                         construction
//
// chi is computed on the CUT mesh (corners unified across interior uncut edges),
// so chi == 1 with one boundary loop really does mean a disk.
// ---------------------------------------------------------------------------
static void regionCutTopology(const ObjMesh&m,const MeshTopo&t,const std::vector<int>&region,
                              const std::set<EdgeKey>&cuts,long long&chi,int&boundaryLoops)
{
    // Both numbers are read off the CUT mesh, never off the geometry mesh.
    //
    // regionBoundaryComponents() cannot be used here: it counts an edge as
    // boundary only when exactly ONE adjacent face lies in the region, so a seam
    // that runs THROUGH a chart - a sphere meridian, a torus loop - is invisible
    // to it and the chart reports zero boundary loops. That made open disks look
    // like closed shells and triggered a cascade of unnecessary cuts.
    //
    // In the cut mesh an uncut shared edge is one edge, while a cut edge becomes
    // two, one per side, each of which is a boundary. Unifying face corners
    // across uncut shared edges reproduces exactly that structure.
    const int F=(int)region.size();
    if(F<1){ chi=0; boundaryLoops=0; return; }
    std::unordered_map<int,int> slot;
    for(int i=0;i<F;i++) slot[region[i]]=i;
    std::unordered_set<int> rf(region.begin(),region.end());

    std::vector<int> parent(3*F);
    for(int i=0;i<3*F;i++) parent[i]=i;
    std::function<int(int)> find=[&](int x){ while(parent[x]!=x){ parent[x]=parent[parent[x]]; x=parent[x]; } return x; };
    auto unite=[&](int a,int b){ a=find(a); b=find(b); if(a!=b) parent[b]=a; };

    for(const auto&kv:t.edges){
        const auto&e=kv.second;
        if(cuts.count(e.key)||e.openBoundary) continue;
        std::vector<int> fs;
        for(int f:e.faces) if(rf.count(f)) fs.push_back(f);
        if(fs.size()!=2) continue;
        const int f0=fs[0],f1=fs[1];
        int c0=-1,c0n=-1,c1=-1,c1n=-1;
        for(int k=0;k<3;k++){
            const int a=m.faces[f0].c[k].v, b=m.faces[f0].c[(k+1)%3].v;
            if(EdgeKey(a,b)==e.key){ c0=3*slot[f0]+k; c0n=3*slot[f0]+((k+1)%3); if(a!=e.key.a) std::swap(c0,c0n); }
        }
        for(int k=0;k<3;k++){
            const int a=m.faces[f1].c[k].v, b=m.faces[f1].c[(k+1)%3].v;
            if(EdgeKey(a,b)==e.key){ c1=3*slot[f1]+k; c1n=3*slot[f1]+((k+1)%3); if(a!=e.key.a) std::swap(c1,c1n); }
        }
        if(c0>=0&&c1>=0){ unite(c0,c1); unite(c0n,c1n); }
    }

    // cut-mesh edges, by corner class
    std::map<std::pair<int,int>,int> ecount;
    for(int i=0;i<F;i++){
        for(int k=0;k<3;k++){
            const int ca=find(3*i+k), cb=find(3*i+((k+1)%3));
            ecount[{std::min(ca,cb),std::max(ca,cb)}]++;
        }
    }
    std::unordered_set<int> roots;
    for(int i=0;i<3*F;i++) roots.insert(find(i));

    const long long V=(long long)roots.size();
    const long long E=(long long)ecount.size();
    chi=V-E+(long long)F;

    // boundary loops = connected components of the multiplicity-1 edges
    std::unordered_map<int,std::vector<int>> nb;
    for(const auto&kv:ecount){
        if(kv.second!=1) continue;
        nb[kv.first.first].push_back(kv.first.second);
        nb[kv.first.second].push_back(kv.first.first);
    }
    std::unordered_set<int> seen;
    int loops=0;
    for(const auto&kv:nb){
        if(seen.count(kv.first)) continue;
        ++loops;
        std::queue<int> q; q.push(kv.first); seen.insert(kv.first);
        while(!q.empty()){
            const int v=q.front(); q.pop();
            auto it=nb.find(v);
            if(it==nb.end()) continue;
            for(int w:it->second) if(!seen.count(w)){ seen.insert(w); q.push(w); }
        }
    }
    boundaryLoops=loops;
}

// A non-separating cycle: cutting it must leave the region in one piece and
// lower its genus. A short contractible loop would merely carve out a disk and
// leave an annulus behind, which needs MORE cuts, not fewer.
static bool nonSeparatingCycle(const ObjMesh&m,const MeshTopo&t,const std::vector<int>&region,
                               const std::unordered_set<int>&rv,const std::set<EdgeKey>&cuts,
                               long long chiNow,std::vector<EdgeKey>&out)
{
    std::vector<int> seeds(rv.begin(),rv.end());
    std::sort(seeds.begin(),seeds.end());
    if(seeds.empty()) return false;
    const int stride=std::max<int>(1,(int)seeds.size()/16);
    double bestLen=std::numeric_limits<double>::infinity();
    std::vector<EdgeKey> best;

    for(size_t si=0;si<seeds.size();si+=stride){
        const int s=seeds[si];
        std::unordered_map<int,double> d;
        std::unordered_map<int,int> par;
        std::set<EdgeKey> tree;
        using Q=std::pair<double,int>;
        std::priority_queue<Q,std::vector<Q>,std::greater<Q>> pq;
        d[s]=0.0; par[s]=0; pq.push({0.0,s});
        while(!pq.empty()){
            auto [cd,v]=pq.top(); pq.pop();
            auto dv=d.find(v); if(dv==d.end()||cd!=dv->second) continue;
            for(const auto&e:t.vertexEdges[v]){
                if(cuts.count(e)) continue;
                const int o=(e.a==v?e.b:e.a);
                if(!rv.count(o)) continue;
                auto it=t.edges.find(e); if(it==t.edges.end()) continue;
                const double nd=cd+it->second.length;
                auto dit=d.find(o);
                if(dit==d.end()||nd<dit->second){ d[o]=nd; par[o]=v; tree.insert(e); pq.push({nd,o}); }
            }
        }
        for(const auto&kv:t.edges){
            const auto&e=kv.second;
            if(cuts.count(e.key)||e.openBoundary) continue;
            if(!rv.count(e.key.a)||!rv.count(e.key.b)) continue;
            if(tree.count(e.key)) continue;
            auto da=d.find(e.key.a), db=d.find(e.key.b);
            if(da==d.end()||db==d.end()) continue;
            const double L=da->second+e.length+db->second;
            if(L>=bestLen) continue;
            std::vector<int> pa,pb;
            for(int v=e.key.a;;){ pa.push_back(v); if(v==s) break; auto f=par.find(v); if(f==par.end()) break; v=f->second; }
            for(int v=e.key.b;;){ pb.push_back(v); if(v==s) break; auto f=par.find(v); if(f==par.end()) break; v=f->second; }
            std::unordered_map<int,int> posA;
            for(size_t i=0;i<pa.size();i++) posA[pa[i]]=(int)i;
            int meetA=-1,meetB=-1;
            for(size_t i=0;i<pb.size();i++){ auto f=posA.find(pb[i]); if(f!=posA.end()){ meetB=(int)i; meetA=f->second; break; } }
            if(meetA<0||meetB<0||meetA+meetB<2) continue;
            std::vector<EdgeKey> cyc;
            bool ok=true;
            for(int i=0;i<meetA&&ok;i++){ EdgeKey ce(pa[i],pa[i+1]); auto it=t.edges.find(ce); if(it==t.edges.end()||it->second.openBoundary) ok=false; else cyc.push_back(ce); }
            for(int i=0;i<meetB&&ok;i++){ EdgeKey ce(pb[i],pb[i+1]); auto it=t.edges.find(ce); if(it==t.edges.end()||it->second.openBoundary) ok=false; else cyc.push_back(ce); }
            if(!ok||cyc.size()<2) continue;
            cyc.push_back(e.key);
            // accept only if it opens the region without splitting it
            std::set<EdgeKey> trial=cuts;
            for(const auto&ce:cyc) trial.insert(ce);
            std::unordered_set<int> rfT(region.begin(),region.end());
            if(faceRegionsAfterCuts(m,t,rfT,trial).size()!=1) continue;
            long long chi2=0; int b2=0;
            regionCutTopology(m,t,region,trial,chi2,b2);
            if(chi2<=chiNow) continue;
            bestLen=L; best=cyc;
        }
    }
    if(best.empty()) return false;
    out=best;
    return true;
}


// Opens any region with the shortest cuts that let it lie flat in one piece: the
// loops round its handles, a line between its separate borders, and slits out to
// its far ends. Works on any shape, so it is the last resort for irregular models.
// Shortest paths over the points, a spanning tree over the faces that avoids them;
// what neither uses is exactly what has to be cut.
static void openRegionShortest(const ObjMesh&m,const MeshTopo&t,const std::vector<int>&region,std::set<EdgeKey>&cuts)
{
    std::unordered_map<int,int> face; for(size_t i=0;i<region.size();++i) face[region[i]]=(int)i;
    struct Side{int f,g;}; std::map<EdgeKey,Side> inner; std::set<EdgeKey> border; double area=0.0;
    std::map<int,std::vector<std::pair<int,double>>> next;
    for(int f:region){ area+=t.faceArea[f];
        for(int k=0;k<3;++k){
            const EdgeKey e(m.faces[f].c[k].v,m.faces[f].c[(k+1)%3].v); const auto&i=t.edges.at(e);
            if(cuts.count(e)||i.faces.size()!=2||!face.count(i.faces[0])||!face.count(i.faces[1])){border.insert(e);continue;}
            if(!inner.emplace(e,Side{face[i.faces[0]],face[i.faces[1]]}).second||i.triangulationDiagonal) continue;
            const double w=i.length*(1.0-0.25*clampd(i.dihedralDeg/90.0,0.0,1.0))+1e-12*t.avgEdge;
            next[e.a].push_back({e.b,w}); next[e.b].push_back({e.a,w});
        }}
    std::set<int> onCut; std::map<int,std::vector<int>> rim;
    for(const auto&e:border){rim[e.a].push_back(e.b);rim[e.b].push_back(e.a);}
    // A small hole may stay inside a piece. For the count of loose ends it is one
    // point, so a cut can pass it but need not lead to it.
    std::map<int,int> hole; int root=0; double widest=-1.0;
    for(const auto&x:rim){
        if(hole.count(x.first)) continue;
        std::vector<int> q{x.first}; hole[x.first]=x.first; double around=0.0;
        for(size_t i=0;i<q.size();++i) for(int o:rim[q[i]]){around+=0.5*len(m.vertices[o-1]-m.vertices[q[i]-1]); if(hole.emplace(o,x.first).second) q.push_back(o);}
        if(around>widest){widest=around;root=x.first;}
        if(around>0.35*std::sqrt(std::max(area,0.0))) for(int v:q) onCut.insert(v);
    }
    auto point=[&](int v){auto it=hole.find(v);return it==hole.end()||onCut.count(v)?v:it->second;};

    // Shortest paths from the given points; along an existing border it costs nothing.
    using Q=std::pair<double,int>;
    auto reach=[&](const std::vector<int>&from,std::map<int,double>&d,std::map<int,int>&back,bool alongRim){
        std::priority_queue<Q,std::vector<Q>,std::greater<Q>> q; int far=0; double most=-1.0;
        for(int v:from){d[v]=0.0;q.push({0.0,v});}
        while(!q.empty()){
            const double c=q.top().first; const int v=q.top().second; q.pop(); if(c!=d[v]) continue;
            if(c>most){most=c;far=v;}
            auto go=[&](int o,double w){auto it=d.find(o);if(it==d.end()||c+w<it->second){d[o]=c+w;back[o]=v;q.push({c+w,o});}};
            if(alongRim){auto it=rim.find(v);if(it!=rim.end())for(int o:it->second)go(o,0.0);}
            auto it=next.find(v); if(it!=next.end()) for(const auto&x:it->second) go(x.first,x.second);
        }
        return std::make_pair(far,most);
    };
    if(!root) root=m.faces[region[0]].c[0].v;
    std::map<int,double> d; std::map<int,int> back; reach({root},d,back,true);
    std::set<EdgeKey> tree; for(const auto&x:back) tree.insert(EdgeKey(x.first,x.second));
    std::vector<int> up(region.size()); for(size_t i=0;i<up.size();++i) up[i]=(int)i;
    auto top=[&](int a){while(up[a]!=a){up[a]=up[up[a]];a=up[a];}return a;};
    std::vector<std::pair<std::pair<int,double>,EdgeKey>> order;         // inside polygons first, near the root last
    for(const auto&x:inner) if(!tree.count(x.first)){
        const auto&i=t.edges.at(x.first); auto a=d.find(x.first.a),b=d.find(x.first.b);
        order.push_back({{i.triangulationDiagonal?0:1,-((a==d.end()?0:a->second)+(b==d.end()?0:b->second)+i.length)},x.first});}
    std::sort(order.begin(),order.end(),[](const auto&a,const auto&b){return a.first!=b.first?a.first<b.first:a.second<b.second;});
    std::set<EdgeKey> keep;                                              // tree edges and what closes a loop
    for(const auto&e:tree) if(inner.count(e)) keep.insert(e);
    for(const auto&x:order){const auto&i=inner.at(x.second);const int a=top(i.f),b=top(i.g);
        if(a!=b) up[a]=b; else if(!t.edges.at(x.second).triangulationDiagonal) keep.insert(x.second);}
    std::map<int,std::set<EdgeKey>> g; for(const auto&e:keep){const int a=point(e.a),b=point(e.b);if(a==b) continue;g[a].insert(e);g[b].insert(e);}
    std::vector<int> loose; for(const auto&x:g) if(x.second.size()==1&&!onCut.count(x.first)) loose.push_back(x.first);
    while(!loose.empty()){                                               // dead ends need no cut
        const int v=loose.back();loose.pop_back(); if(g[v].size()!=1) continue;
        const EdgeKey e=*g[v].begin(); const int o=point(e.a)==v?point(e.b):point(e.a);
        g[v].clear(); g[o].erase(e); if(g[o].size()==1&&!onCut.count(o)) loose.push_back(o);
    }
    std::set<EdgeKey> made; for(const auto&x:g) made.insert(x.second.begin(),x.second.end());
    for(const auto&e:made){onCut.insert(e.a);onCut.insert(e.b);}

    // Slits to the parts far from every cut. A closed blob starts at one far end.
    const bool bare=onCut.empty();
    if(bare){std::map<int,double> a;std::map<int,int> b;onCut.insert(reach({root},a,b,false).first);}
    const double longArm=0.5*std::sqrt(std::max(area,0.0));
    for(int k=0;k<12;++k){
        std::map<int,double> a; std::map<int,int> b;
        const auto far=reach(std::vector<int>(onCut.begin(),onCut.end()),a,b,false);
        if(!far.first||!(far.second>(made.empty()&&bare?0.0:longArm))) break;
        for(int v=far.first;b.count(v);v=b[v]){made.insert(EdgeKey(v,b[v]));onCut.insert(v);}
    }
    cuts.insert(made.begin(),made.end());
}

static void enforceDiskRegions(const ObjMesh&m,const MeshTopo&t,const std::unordered_set<int>&compFaces,
                               std::set<EdgeKey>&cuts)
{
    for(int iter=0;iter<6;iter++){
        auto regions=faceRegionsAfterCuts(m,t,compFaces,cuts);
        int nonDisk=0; bool changed=false;
        for(const auto&r:regions){
            if(r.empty()) continue;
            long long chi=0; int b=0;
            regionCutTopology(m,t,r,cuts,chi,b);
            if(b==1&&chi==1) continue;
            ++nonDisk;
            // The searches below grow with the square of the size, and two rounds of
            // them settle every sound surface.
            if(r.size()>1200||iter>=2||chi<-3){const size_t had=cuts.size();openRegionShortest(m,t,r,cuts);if(cuts.size()>had) changed=true;continue;}

            std::unordered_set<int> rv,rfSet(r.begin(),r.end());
            for(int f:r) for(const auto&c:m.faces[f].c) rv.insert(c.v);
            if(rv.empty()) continue;

            if(b>=2){
                auto bcs=regionBoundaryComponents(t,rfSet,cuts);
                std::vector<std::vector<EdgeKey>> loops;
                for(auto&bc:bcs) if(bc.size()>=2) loops.push_back(bc);
                if(loops.size()>=2){
                    std::unordered_set<int> A;
                    for(const auto&e:loops[0]){ A.insert(e.a); A.insert(e.b); }
                    const Vec3 ca=verticesCentroid(m,loops[0]);
                    // connect loop 0 to EVERY other loop, not only the farthest
                    for(size_t i=1;i<loops.size();i++){
                        std::unordered_set<int> B;
                        for(const auto&e:loops[i]){ B.insert(e.a); B.insert(e.b); }
                        const Vec3 cb=verticesCentroid(m,loops[i]);
                        std::vector<EdgeKey> path;
                        if(shortestPathBetweenSets(m,t,rv,cuts,A,B,cb-ca,path)){
                            for(const auto&e:path){
                                auto it=t.edges.find(e);
                                if(it!=t.edges.end()&&!it->second.openBoundary){
                                    cuts.insert(e);
                                    if(g_protectedEdges) g_protectedEdges->insert(e);
                                    changed=true;
                                }
                            }
                        }
                    }
                    continue;
                }
            }

            // closed region, or a handle: open it with a non-separating cycle
            std::vector<EdgeKey> cyc;
            if(nonSeparatingCycle(m,t,r,rv,cuts,chi,cyc)){
                for(const auto&e:cyc){
                    auto it=t.edges.find(e);
                    if(it!=t.edges.end()&&!it->second.openBoundary){
                        cuts.insert(e);
                        if(g_protectedEdges) g_protectedEdges->insert(e);
                        changed=true;
                    }
                }
                continue;
            }
            // fall back to a geodesic-diameter slit
            {
                const int seed=*rv.begin();
                auto farthest=[&](int s,std::vector<int>*prevOut)->int{
                    std::unordered_map<int,double> d; std::unordered_map<int,int> pr;
                    using Q=std::pair<double,int>;
                    std::priority_queue<Q,std::vector<Q>,std::greater<Q>> pq;
                    d[s]=0.0; pq.push({0.0,s}); int far=s; double farD=0.0;
                    while(!pq.empty()){
                        auto [cd,v]=pq.top(); pq.pop();
                        auto dv=d.find(v); if(dv==d.end()||cd!=dv->second) continue;
                        if(cd>farD){ farD=cd; far=v; }
                        for(const auto&e:t.vertexEdges[v]){
                            if(cuts.count(e)) continue;
                            const int o=(e.a==v?e.b:e.a);
                            if(!rv.count(o)) continue;
                            auto it=t.edges.find(e); if(it==t.edges.end()) continue;
                            const double nd=cd+it->second.length;
                            auto dit=d.find(o);
                            if(dit==d.end()||nd<dit->second){ d[o]=nd; pr[o]=v; pq.push({nd,o}); }
                        }
                    }
                    if(prevOut){ prevOut->assign(m.vertices.size()+1,0); for(const auto&kv:pr) (*prevOut)[kv.first]=kv.second; }
                    return far;
                };
                const int a=farthest(seed,nullptr);
                std::vector<int> pr;
                const int bb=farthest(a,&pr);
                int cur=bb, guard=0;
                while(cur!=a && cur>0 && pr[cur] && guard++ < (int)m.vertices.size()+4){
                    const EdgeKey e(cur,pr[cur]);
                    auto it=t.edges.find(e);
                    if(it!=t.edges.end()&&!it->second.openBoundary){
                        cuts.insert(e);
                        if(g_protectedEdges) g_protectedEdges->insert(e);
                        changed=true;
                    }
                    cur=pr[cur];
                }
            }
        }
        if(nonDisk==0){
            if(iter) diag("disk repair: converged after "+std::to_string(iter)+" pass(es)");
            return;
        }
        diag("disk repair pass "+std::to_string(iter)+": nonDisk="+std::to_string(nonDisk));
        if(!changed) break;
    }
    // last resort: force a spanning-tree net on whatever is still not a disk
    auto regions=faceRegionsAfterCuts(m,t,compFaces,cuts);
    int forced=0;
    for(const auto&r:regions){
        if(r.size()<2) continue;
        long long chi=0; int b=0;
        regionCutTopology(m,t,r,cuts,chi,b);
        if(b==1&&chi==1) continue;
        openRegionShortest(m,t,r,cuts);
        ++forced;
    }
    if(forced) diag("disk repair: shortest opening on "+std::to_string(forced)+" region(s)");
}

// V3.8: intrinsic-curvature relief slits (conservative post-process).
//
// A UV chart may be a topological disk yet still contain concentrated Gaussian
// curvature (angle defect). No planar isometry can preserve all distances
// around an interior cone singularity. We can expose a strong singularity to
// the chart boundary with ONE short slit rather than slicing the whole region
// into new islands. This is a geometrical *risk proxy*, not an LSCM solve:
// it predicts a likely source of stretch and must be validated in 3ds Max.
//
// Gate: |2pi-sum(corner angles)| >= 0.30 rad at an INTERIOR chart vertex,
// minimum 30 triangles, shortest path of 2..16 edges to chart boundary,
// no crossings of existing seams. We accept the slit only if the exact cut-
// mesh topology remains one disk, with no extra chart. One slit per chart.
// Historical geometry-classification paths and every existing cut are untouched.
static int relieveInteriorCurvature(const ObjMesh&m,const MeshTopo&t,
                                   const std::unordered_set<int>&compFaces,
                                   std::set<EdgeKey>&cuts)
{
    if(!g_curvatureRelief) return 0;
    constexpr double minDefect=0.30; // 17.2 degrees; reject gentle smooth curvature
    constexpr double TWO_PI=6.28318530717958647692;
    const auto regions=faceRegionsAfterCuts(m,t,compFaces,cuts);
    int accepted=0, addedEdges=0;
    for(const auto&reg:regions){
        if(reg.size()<30) continue;
        std::unordered_set<int>rf(reg.begin(),reg.end());
        std::set<EdgeKey>regionEdges;
        std::map<int,double>angleSum;
        for(int fi:reg){
            const auto&f=m.faces[fi];
            for(int k=0;k<3;k++){
                const int v=f.c[k].v;
                const Vec3 p=m.vertices[v-1];
                const Vec3 a=m.vertices[f.c[(k+1)%3].v-1]-p;
                const Vec3 b=m.vertices[f.c[(k+2)%3].v-1]-p;
                const double al=len(a), bl=len(b);
                if(al>1e-15&&bl>1e-15)
                    angleSum[v]+=std::acos(clampd(dot(a,b)/(al*bl),-1.0,1.0));
                regionEdges.insert(EdgeKey(v,f.c[(k+1)%3].v));
            }
        }
        std::set<int>boundary;
        for(const auto&e:regionEdges){
            auto it=t.edges.find(e);
            if(it==t.edges.end())continue;
            int faceIn=0;
            for(int fi:it->second.faces) if(rf.count(fi)) ++faceIn;
            if(faceIn==1 || cuts.count(e) || it->second.openBoundary || faceIn>2){
                boundary.insert(e.a);boundary.insert(e.b);
            }
        }
        if(boundary.empty())continue;
        // Highest intrinsic singularity first, deterministic vertex-id tie break.
        std::vector<std::pair<double,int>>sources;
        for(const auto&kv:angleSum){
            if(boundary.count(kv.first)) continue;
            double deficit=std::abs(TWO_PI-kv.second);
            if(deficit>=minDefect) sources.push_back({deficit,kv.first});
        }
        if(sources.empty()) continue;
        std::sort(sources.begin(),sources.end(),[](const auto&a,const auto&b){
            if(std::abs(a.first-b.first)>1e-10) return a.first>b.first;
            return a.second<b.second;
        });
        // Try at most five singularities. A source next to the border may only
        // produce a cosmetic one-edge twig; skip it and look for a real slit.
        int tried=0;
        for(const auto&source:sources){
            if(++tried>5) break;
            const int start=source.second;
            std::unordered_map<int,double>dist;
            std::unordered_map<int,std::pair<int,EdgeKey>>parent;
            using Q=std::pair<double,int>;
            std::priority_queue<Q,std::vector<Q>,std::greater<Q>>pq;
            pq.push({0.0,start});dist[start]=0.0;
            int finish=0;
            while(!pq.empty()){
                auto [cd,v]=pq.top();pq.pop();
                if(cd!=dist[v])continue;
                if(boundary.count(v)){finish=v;break;}
                for(const auto&e:t.vertexEdges[v]){
                    if(!regionEdges.count(e)||cuts.count(e))continue;
                    auto it=t.edges.find(e);
                    if(it==t.edges.end()||it->second.openBoundary)continue;
                    const int other=(e.a==v?e.b:e.a);
                    // Prefer short, naturally creased paths over arbitrary cuts
                    // across broad, smooth faces; minimum remains positive.
                    const double sharp=clampd(it->second.dihedralDeg/90.0,0.0,1.0);
                    const double w=it->second.length*(1.0-0.25*sharp);
                    const double nd=cd+w;
                    auto jt=dist.find(other);
                    if(jt==dist.end()||nd<jt->second){
                        dist[other]=nd;parent[other]={v,e};pq.push({nd,other});
                    }
                }
            }
            if(!finish) continue;
            std::vector<EdgeKey>path;
            int cur=finish;
            while(cur!=start && path.size()<=16){
                auto jt=parent.find(cur);
                if(jt==parent.end())break;
                path.push_back(jt->second.second);
                cur=jt->second.first;
            }
            if(cur!=start||path.size()<2||path.size()>16)continue;
            std::set<EdgeKey>trial=cuts;
            trial.insert(path.begin(),path.end());
            if(trial.size()!=cuts.size()+path.size()) continue;
            // Do not silently convert a disk into a non-disk or create new islands.
            const auto after=faceRegionsAfterCuts(m,t,rf,trial);
            if(after.size()!=1||after[0].size()!=reg.size()) continue;
            long long chi=0;int loops=0;
            regionCutTopology(m,t,reg,trial,chi,loops);
            if(chi!=1||loops!=1)continue;
            cuts.swap(trial);
            ++accepted;addedEdges+=(int)path.size();
            diag("curvature-relief: faces="+std::to_string(reg.size())+
                 " defect="+std::to_string(source.first)+
                 " slitEdges="+std::to_string(path.size()));
            break;
        }
    }
    if(accepted)diag("curvature-relief: " + std::to_string(accepted) +
                     " chart(s), "+std::to_string(addedEdges)+" extra cut edges");
    return accepted;
}

// A region can be a disk, carry no single sharp singularity, and still be
// impossible to flatten well: a bag with a small mouth. relieveInteriorCurvature
// cannot see it, because that pass looks for one vertex whose angle defect
// exceeds 0.30 rad, and a bag spreads its curvature thinly over many vertices.
//
// Total curvature does not identify these either. Measured over the whole
// 35-mesh corpus (225 disk charts), the two charts carrying the MOST interior
// curvature - a sphere at 1.88x2pi and a 960-triangle asset chart at 1.93x2pi -
// both flatten with zero foldovers and zero overlaps. Curvature above 2pi is
// not a defect, and a threshold on it would cut charts that are already fine.
//
// What does separate them is shape: the isoperimetric ratio L^2/A of the
// region, L being its boundary length and A its area. A flat disk sits at 4pi
// (12.57); the sphere and the big asset chart sit near 3.2, because a meridian
// cut gives them a long mouth for their area. The one chart in the corpus that
// folds sits at 1.02 - three times lower than anything else, and the lowest of
// all 225 by a wide margin. That is the bag signature: lots of area reachable
// only through a small opening.
//
// So this pass fires on shape, not on curvature, and the slit it cuts runs from
// the deepest interior vertex - the bottom of the bag - out to the mouth, which
// is what actually opens it. Every safety check from the curvature pass is kept:
// the region must stay one region and must stay a disk, or the slit is rejected.
static int relieveClosedBags(const ObjMesh&m,const MeshTopo&t,
                             const std::unordered_set<int>&compFaces,
                             std::set<EdgeKey>&cuts)
{
    if(!g_curvatureRelief||!g_bagRelief) return 0;
    // 1.02 observed on the one bad chart, 3.16 on the nearest good one. 2.0
    // sits between them with roughly a factor of two of headroom either way,
    // so it is not fitted to a single measurement.
    constexpr double BAG_RATIO=2.0;
    constexpr int    MAX_SLITS_PER_REGION=3;
    int accepted=0, addedEdges=0;
    for(int round=0;round<MAX_SLITS_PER_REGION;++round){
        bool progressed=false;
        const auto regions=faceRegionsAfterCuts(m,t,compFaces,cuts);
        for(const auto&reg:regions){
            if(reg.size()<30) continue;
            std::unordered_set<int>rf(reg.begin(),reg.end());
            std::set<EdgeKey>regionEdges;
            double area=0.0;
            for(int fi:reg){
                const auto&f=m.faces[fi];
                const Vec3 p0=m.vertices[f.c[0].v-1];
                const Vec3 e1=m.vertices[f.c[1].v-1]-p0;
                const Vec3 e2=m.vertices[f.c[2].v-1]-p0;
                area+=0.5*len(cross(e1,e2));
                for(int k=0;k<3;k++) regionEdges.insert(EdgeKey(f.c[k].v,f.c[(k+1)%3].v));
            }
            if(area<=1e-12) continue;
            std::set<int>boundary;
            double perim=0.0;
            for(const auto&e:regionEdges){
                auto it=t.edges.find(e);
                if(it==t.edges.end())continue;
                int faceIn=0;
                for(int fi:it->second.faces) if(rf.count(fi)) ++faceIn;
                if(faceIn==1 || cuts.count(e) || it->second.openBoundary || faceIn>2){
                    boundary.insert(e.a);boundary.insert(e.b);
                    perim+=it->second.length;
                }
            }
            if(boundary.empty())continue;
            const double ratio=perim*perim/area;
            if(ratio>=BAG_RATIO) continue;

            // Deepest interior vertex: most hops from the mouth, measured over
            // the region's own edges so a slit cannot be counted as a shortcut.
            std::unordered_map<int,int>depth;
            std::deque<int>q;
            for(int v:boundary){depth[v]=0;q.push_back(v);}
            while(!q.empty()){
                const int v=q.front();q.pop_front();
                for(const auto&e:t.vertexEdges[v]){
                    if(!regionEdges.count(e)||cuts.count(e))continue;
                    auto it=t.edges.find(e);
                    if(it==t.edges.end()||it->second.openBoundary)continue;
                    const int other=(e.a==v?e.b:e.a);
                    if(depth.count(other))continue;
                    depth[other]=depth[v]+1;q.push_back(other);
                }
            }
            std::vector<std::pair<int,int>>sources;
            for(const auto&kv:depth)
                if(kv.second>0 && !boundary.count(kv.first))
                    sources.push_back({kv.second,kv.first});
            if(sources.empty())continue;
            // Deepest first; vertex id breaks ties so the result is stable.
            std::sort(sources.begin(),sources.end(),[](const auto&a,const auto&b){
                if(a.first!=b.first) return a.first>b.first;
                return a.second<b.second;
            });

            int tried=0;
            for(const auto&source:sources){
                if(++tried>5) break;
                const int start=source.second;
                // A bag is deep by definition, so the slit has to be allowed to
                // be longer than the 16 edges the curvature pass permits.
                const size_t maxPath=(size_t)std::max(16,2*source.first+4);
                std::unordered_map<int,double>dist;
                std::unordered_map<int,std::pair<int,EdgeKey>>parent;
                using Q=std::pair<double,int>;
                std::priority_queue<Q,std::vector<Q>,std::greater<Q>>pq;
                pq.push({0.0,start});dist[start]=0.0;
                int finish=0;
                while(!pq.empty()){
                    auto [cd,v]=pq.top();pq.pop();
                    if(cd!=dist[v])continue;
                    if(boundary.count(v)){finish=v;break;}
                    for(const auto&e:t.vertexEdges[v]){
                        if(!regionEdges.count(e)||cuts.count(e))continue;
                        auto it=t.edges.find(e);
                        if(it==t.edges.end()||it->second.openBoundary)continue;
                        const int other=(e.a==v?e.b:e.a);
                        const double sharp=clampd(it->second.dihedralDeg/90.0,0.0,1.0);
                        const double w=it->second.length*(1.0-0.25*sharp);
                        const double nd=cd+w;
                        auto jt=dist.find(other);
                        if(jt==dist.end()||nd<jt->second){
                            dist[other]=nd;parent[other]={v,e};pq.push({nd,other});
                        }
                    }
                }
                if(!finish) continue;
                std::vector<EdgeKey>path;
                int cur=finish;
                while(cur!=start && path.size()<=maxPath){
                    auto jt=parent.find(cur);
                    if(jt==parent.end())break;
                    path.push_back(jt->second.second);
                    cur=jt->second.first;
                }
                if(cur!=start||path.size()<2||path.size()>maxPath)continue;
                std::set<EdgeKey>trial=cuts;
                trial.insert(path.begin(),path.end());
                if(trial.size()!=cuts.size()+path.size()) continue;
                const auto after=faceRegionsAfterCuts(m,t,rf,trial);
                if(after.size()!=1||after[0].size()!=reg.size()) continue;
                long long chi=0;int loops=0;
                regionCutTopology(m,t,reg,trial,chi,loops);
                if(chi!=1||loops!=1)continue;
                cuts.swap(trial);
                ++accepted;addedEdges+=(int)path.size();progressed=true;
                diag("bag-relief: faces="+std::to_string(reg.size())+
                     " L2overA="+std::to_string(ratio)+
                     " depth="+std::to_string(source.first)+
                     " slitEdges="+std::to_string(path.size()));
                break;
            }
        }
        if(!progressed) break;
    }
    if(accepted)diag("bag-relief: "+std::to_string(accepted)+
                     " slit(s), "+std::to_string(addedEdges)+" extra cut edges");
    return accepted;
}

#include "rounded_box_seams.h"

// A profile swept along a spline: the shape a 3ds Max spline becomes when it is
// given a thickness and converted to an editable poly.
//
// No axis of revolution exists once the spline bends, so tryAxialStandardAssist
// cannot see it and a bent one fell through to the sphere planner. That put a
// single meridian on it, left both end caps joined to the wall, and measured
// 1131x stretch with 195 overlaps on a real spline from the field.
//
// What it does have is an exact topological signature, which holds whatever the
// profile is, however the spline bends and at any segment count: the mesh is a
// quad grid closed by one cap at each end. In the SOURCE polygon graph, every
// vertex on a cap rim has valence 3 - two ring edges and one longitudinal - and
// every other vertex has valence 4. The valence-3 vertices form exactly two
// closed loops, and those loops are the seams an artist would cut.
//
// So the seams are both rims plus one longitudinal run between them, which
// opens the wall into a rectangle and leaves each cap a disk: three charts.
// That is what a straight tube already got from the axial planner by having an
// axis, and it is what the user asked for by hand.
static bool trySweptTubeCaps(const ObjMesh&m,const MeshTopo&t,
                             const std::vector<int>&comp,std::set<EdgeKey>&cuts,
                             bool bentOnly)
{
    std::unordered_set<int> cf(comp.begin(),comp.end());
    // Work in the source polygon graph. On a triangulated input that is every
    // edge; on native polygons the triangulation diagonals are excluded, and
    // counting them would turn every quad corner into valence 5 or 6 and hide
    // the signature completely.
    std::set<EdgeKey> src;
    for(int fi:comp){
        const auto&f=m.faces[fi];
        for(int k=0;k<3;k++){
            EdgeKey e(f.c[k].v,f.c[(k+1)%3].v);
            auto it=t.edges.find(e);
            if(it==t.edges.end()||it->second.triangulationDiagonal) continue;
            src.insert(e);
        }
    }
    if(src.size()<12) return false;

    std::unordered_map<int,std::vector<int>> adj;
    for(const auto&e:src){ adj[e.a].push_back(e.b); adj[e.b].push_back(e.a); }
    std::vector<int> rim;
    for(const auto&kv:adj){
        const size_t d=kv.second.size();
        if(d==3) rim.push_back(kv.first);
        else if(d!=4) return false;          // not a clean swept grid
    }
    if(rim.size()<6) return false;
    std::unordered_set<int> rimSet(rim.begin(),rim.end());

    // Each rim vertex must have exactly two rim neighbours, or the valence-3
    // vertices are scattered detail rather than two clean rings.
    std::unordered_map<int,std::vector<int>> rimAdj;
    for(int v:rim){
        for(int o:adj[v]) if(rimSet.count(o)) rimAdj[v].push_back(o);
        if(rimAdj[v].size()!=2) return false;
    }
    // Exactly two closed loops.
    std::vector<std::vector<int>> loops;
    std::unordered_set<int> seen;
    for(int v:rim){
        if(seen.count(v)) continue;
        std::vector<int> loop; int cur=v,prev=-1;
        while(true){
            loop.push_back(cur); seen.insert(cur);
            int nxt=-1;
            for(int o:rimAdj[cur]) if(o!=prev){ nxt=o; break; }
            if(nxt<0) return false;
            if(nxt==v) break;
            if(seen.count(nxt)) return false;   // figure-of-eight, not a ring
            prev=cur; cur=nxt;
        }
        if(loop.size()<3) return false;
        loops.push_back(std::move(loop));
        if(loops.size()>2) return false;
    }
    if(loops.size()!=2) return false;
    if(loops[0].size()!=loops[1].size()) return false;   // swept, so same profile

    std::set<EdgeKey> trial=cuts;
    for(const auto&loop:loops)
        for(size_t i=0;i<loop.size();++i){
            EdgeKey e(loop[i],loop[(i+1)%loop.size()]);
            if(!src.count(e)) return false;
            trial.insert(e);
        }

    // One longitudinal run, following a single edge line of the sweep from ring
    // to ring. It must NOT be a shortest path: on a bend the shortest route cuts
    // round the tube to the inside of the corner, which gives a zigzag seam.
    // Peel the grid one profile ring at a time; every vertex has exactly one
    // neighbour in the next ring, and that neighbour is its line's next vertex.
    const size_t N=loops[0].size();
    std::unordered_map<int,int> ringOf;
    std::vector<std::vector<int>> strands;
    for(int v:loops[0]){ ringOf[v]=0; strands.push_back({v}); }
    const std::unordered_set<int> target(loops[1].begin(),loops[1].end());
    for(int ring=1;;++ring){
        std::vector<int> next;
        std::unordered_set<int> unique;
        for(const auto&line:strands){
            int found=-1,count=0;
            for(int o:adj[line.back()]) if(!ringOf.count(o)){ found=o; ++count; }
            if(count!=1||!unique.insert(found).second) return false;
            next.push_back(found);
        }
        size_t onTarget=0;
        for(size_t k=0;k<N;++k){
            ringOf[next[k]]=ring; strands[k].push_back(next[k]);
            onTarget+=target.count(next[k]);
        }
        if(onTarget==N) break;
        if(onTarget!=0) return false;
    }
    if(ringOf.size()!=adj.size()) return false;

    // A straight prism is also a swept grid, but cylinders and segmented boxes
    // already have verified planners. Leave those to them on the early call.
    if(bentOnly){
        bool bent=false;
        for(const auto&line:strands){
            const Vec3 d=norm(m.vertices[line.back()-1]-m.vertices[line.front()-1]);
            for(size_t k=1;k<line.size()&&!bent;++k)
                if(dot(norm(m.vertices[line[k]-1]-m.vertices[line[k-1]-1]),d)<0.9999) bent=true;
            if(bent) break;
        }
        if(!bent) return false;
    }
    // The line holding the lowest vertex number: the first profile vertex of the
    // spline, and the line used in the artist's reference unwrap.
    size_t best=0; int bestId=std::numeric_limits<int>::max();
    for(size_t k=0;k<N;++k)
        for(int v:strands[k]) if(v<bestId){ bestId=v; best=k; }
    for(size_t k=1;k<strands[best].size();++k)
        trial.insert(EdgeKey(strands[best][k-1],strands[best][k]));

    // A spline may be built without caps; an open end contributes no chart.
    size_t expected=1;
    for(const auto&loop:loops){
        auto it=t.edges.find(EdgeKey(loop[0],loop[1]));
        if(it!=t.edges.end()&&!it->second.openBoundary) ++expected;
    }

    // The wall and each cap must be a disk, or this is not the shape
    // the signature claimed and the component goes to the next planner.
    const auto regions=faceRegionsAfterCuts(m,t,cf,trial);
    if(regions.size()!=expected) return false;
    for(const auto&reg:regions){
        long long chi=0; int lo=0;
        regionCutTopology(m,t,reg,trial,chi,lo);
        if(chi!=1||lo!=1) return false;
    }
    cuts.swap(trial);
    diag("swept-tube: 2 cap rims of "+std::to_string(loops[0].size())+
         " + 1 straight edge line");
    return true;
}

// Boxes with blocks extruded out of them, or pockets pushed into them.
//
// The patch-net planner joins flat faces across the foot of a block, and the
// one-boundary rule then keeps cutting the body until no hole is left in it: a
// box with five blocks came out as 23 slivers. An artist cuts round the foot of
// each block, opens every block into a cross and leaves the body in one piece
// with holes in it. A piece made only of flat faces joined in a tree lies flat
// exactly, holes or not, so the one-boundary rule does not apply here.
//
// The foot of a block (or the rim of a pocket or drilled hole) is an INNER
// boundary loop of a flat face. With no such loop this planner declines.
// Each piece is laid out in the plane as it grows, so a face that would land on
// another starts a new piece instead of overlapping.
static double layoutOverlap(const std::array<double,6>&A,const std::array<double,6>&B)
{
    for(int k=0;k<2;++k){
        if(std::max({A[k],A[k+2],A[k+4]})<=std::min({B[k],B[k+2],B[k+4]})) return 0.0;
        if(std::max({B[k],B[k+2],B[k+4]})<=std::min({A[k],A[k+2],A[k+4]})) return 0.0;
    }
    std::vector<std::pair<double,double>> poly={{A[0],A[1]},{A[2],A[3]},{A[4],A[5]}};
    for(int i=0;i<3&&!poly.empty();++i){                  // both are counter-clockwise
        const double x0=B[2*i],y0=B[2*i+1],x1=B[(2*i+2)%6],y1=B[(2*i+3)%6];
        auto side=[&](const std::pair<double,double>&q){return (x1-x0)*(q.second-y0)-(y1-y0)*(q.first-x0);};
        std::vector<std::pair<double,double>> out;
        for(size_t k=0;k<poly.size();++k){
            const auto&a=poly[k];const auto&b=poly[(k+1)%poly.size()];
            const double sa=side(a),sb=side(b);
            if(sa>=0) out.push_back(a);
            if((sa>0&&sb<0)||(sa<0&&sb>0)){const double u=sa/(sa-sb);
                out.push_back({a.first+u*(b.first-a.first),a.second+u*(b.second-a.second)});}
        }
        poly.swap(out);
    }
    double area=0.0;
    for(size_t k=0;k<poly.size();++k){const auto&a=poly[k];const auto&b=poly[(k+1)%poly.size()];
        area+=0.5*(a.first*b.second-b.first*a.second);}
    return std::abs(area);
}

// A wall with a lid: key caps, covers, D-shaped or partly rounded posts, straight
// or tapered. The lid comes off round its rim, small grooves in it stay on it, and
// the wall opens with one line down its hardest corner. One or two lids.
static bool tryLiddedWall(const ObjMesh&m,const MeshTopo&t,
                          const std::vector<int>&comp,std::set<EdgeKey>&cuts,bool shallowOnly)
{
    if(comp.size()<12) return false;
    const std::unordered_set<int> cf(comp.begin(),comp.end());
    std::set<int> verts; std::vector<EdgeKey> edges; std::set<EdgeKey> openEdges;
    for(int f:comp) for(int k=0;k<3;++k) verts.insert(m.faces[f].c[k].v);
    for(const auto&kv:t.edges){const auto&e=kv.second; if(e.faces.empty()||!cf.count(e.faces[0])) continue;
        if(e.faces.size()>2) return false;
        edges.push_back(e.key); if(e.faces.size()==1) openEdges.insert(e.key);}
    const auto openLoops=edgeConnectedComponents(openEdges);
    if(openLoops.size()>1||(openLoops.size()==1&&!looksLikeClosedLoop(openLoops[0]))) return false;
    if((long long)verts.size()-(long long)edges.size()+(long long)comp.size()!=(openLoops.empty()?2:1)) return false;

    // Which way does the wall run? Across the open end, or across a large flat face.
    std::vector<Vec3> axes;
    if(!openLoops.empty()){
        const Vec3 o=m.vertices[openLoops[0].begin()->a-1]; Vec3 n{};
        for(int f:comp) for(int k=0;k<3;++k){const int a=m.faces[f].c[k].v,b=m.faces[f].c[(k+1)%3].v;
            if(openEdges.count(EdgeKey(a,b))) n=n+cross(m.vertices[a-1]-o,m.vertices[b-1]-o);}
        if(len2(n)<=0.0) return false;
        axes.push_back(norm(n));
    }else{
        std::vector<std::pair<double,Vec3>> flat;
        for(int f:comp){bool found=false;
            for(auto&q:flat) if(dot(q.second,t.faceNormal[f])>0.9998){q.first+=t.faceArea[f];found=true;break;}
            if(!found) flat.push_back({t.faceArea[f],t.faceNormal[f]});
            if(flat.size()>400) return false;}
        std::stable_sort(flat.begin(),flat.end(),[](const std::pair<double,Vec3>&a,const std::pair<double,Vec3>&b){return a.first>b.first*(1.0+1e-6);});
        for(size_t k=0;k<flat.size()&&k<6;++k) axes.push_back(flat[k].second);
    }

    for(const Vec3&axis:axes){
        std::unordered_map<int,char> isWall; for(int f:comp) isWall[f]=std::abs(dot(t.faceNormal[f],axis))<0.5;
        // The wall is the largest upright region; upright bits elsewhere are details of a lid.
        std::unordered_map<int,int> region; std::vector<double> area;
        auto flood=[&](int s,int id){std::vector<int> q{s};region[s]=id;double A=0.0;
            for(size_t k=0;k<q.size();++k){A+=t.faceArea[q[k]];
                for(int c=0;c<3;++c){const auto&e=t.edges.at(EdgeKey(m.faces[q[k]].c[c].v,m.faces[q[k]].c[(c+1)%3].v));
                    for(int o:e.faces) if(!region.count(o)&&isWall[o]==isWall[s]){region[o]=id;q.push_back(o);}}}
            return A;};
        int wall=-1;
        for(int f:comp) if(isWall[f]&&!region.count(f)){const int id=(int)area.size();area.push_back(flood(f,id));if(wall<0||area[id]>area[wall]*(1.0+1e-6))wall=id;}
        if(wall<0) continue;
        for(int f:comp) isWall[f]=isWall[f]&&region[f]==wall;
        region.clear(); std::vector<double> lidArea,lidFlat,lidSide; bool ok=true;
        for(int f:comp) if(!isWall[f]&&!region.count(f)){const int id=(int)lidArea.size();lidArea.push_back(flood(f,id));lidFlat.push_back(0.0);lidSide.push_back(0.0);}
        if(lidArea.size()!=(openLoops.empty()?2u:1u)) continue;
        for(int f:comp) if(!isWall[f]){const double c=dot(t.faceNormal[f],axis);const int id=region[f];
            if(std::abs(c)>=0.9) lidFlat[id]+=t.faceArea[f];
            lidSide[id]+=c*t.faceArea[f];}
        for(size_t k=0;k<lidArea.size();++k) if(lidFlat[k]<0.6*lidArea[k]||std::abs(lidSide[k])<0.65*lidArea[k]) ok=false;
        if(ok&&lidArea.size()==2&&lidSide[0]*lidSide[1]>=0) ok=false;
        // Only hair-thin grooves may stay on a lid: up to 8 percent of its width
        // deep. Anything deeper is a pocket or a block for another planner.
        double lids=0.0,rough=0.0,rim=0.0,edge=0.0;
        auto upright=[&](int f){return !isWall[f]&&std::abs(dot(t.faceNormal[f],axis))<0.5;};
        for(int f:comp) if(!isWall[f]){lids+=t.faceArea[f];
            for(int c=0;c<3;++c){
                const auto&e=t.edges.at(EdgeKey(m.faces[f].c[c].v,m.faces[f].c[(c+1)%3].v));
                if(e.faces.size()==2&&isWall[e.faces[0]]!=isWall[e.faces[1]]) rim+=e.length;
                if(upright(f)&&e.faces.size()==2&&!upright(e.faces[0]==f?e.faces[1]:e.faces[0])) edge+=e.length;}
            if(upright(f)) rough+=t.faceArea[f];}
        // A groove's side is a strip: its depth is its area over half its outline.
        const double deep=edge>0.0?2.0*rough/edge:0.0;
        if(shallowOnly&&rough<=0.0) ok=false;
        // On a long narrow lid the unwrap folds over at an attached groove, so
        // only a compact lid keeps it (a circle is 1, a 1:4 rectangle 2).
        const double slender=rim*rim/(4.0*3.14159265358979323846*std::max(1e-30,lids*(double)lidArea.size()));
        if(rough>0.0&&slender>2.5) ok=false;
        if(rough>0.1*lids||deep>0.08*2.0*lids/std::max(1e-30,rim)) ok=false;
        if(!ok) continue;

        // Rims, and whether the wall is partly rounded (a plain box is not for us).
        std::set<EdgeKey> rims; std::set<int> top,bottom; std::map<int,std::vector<EdgeKey>> up; int gentle=0;
        for(const auto&k:edges){const auto&e=t.edges.at(k);
            const bool a=isWall[e.faces[0]],b=e.faces.size()==2&&isWall[e.faces[1]];
            if(e.faces.size()==2&&a!=b){rims.insert(k);auto&side=(!openLoops.empty()||lidSide[region[a?e.faces[1]:e.faces[0]]]>0)?top:bottom;side.insert(k.a);side.insert(k.b);}
            else if(e.faces.size()==1){ if(!a){ok=false;break;} bottom.insert(k.a);bottom.insert(k.b);}
            else if(a&&!e.triangulationDiagonal){up[k.a].push_back(k);up[k.b].push_back(k);
                const Vec3 d=m.vertices[k.a-1]-m.vertices[k.b-1];
                if(std::abs(dot(d,axis))>0.7*len(d)&&e.dihedralDeg>4.0&&e.dihedralDeg<50.0) ++gentle;}
        }
        const auto loops=edgeConnectedComponents(rims);
        if(!ok||gentle<2||loops.size()!=lidArea.size()) continue;
        for(const auto&l:loops) if(!looksLikeClosedLoop(l)) ok=false;
        for(int v:top) if(bottom.count(v)) ok=false;
        if(!ok) continue;

        // One line down the wall: the one whose least sharp edge is sharpest.
        double centre=0.0; for(int v:top) centre+=dot(m.vertices[v-1],axis)/(double)top.size();
        double low=0.0; for(int v:bottom) low+=dot(m.vertices[v-1],axis)/(double)bottom.size();
        const Vec3 down=low<centre?axis*-1.0:axis;
        std::vector<EdgeKey> line; double sharp=-1.0;
        for(int s:top){
            std::vector<EdgeKey> path; double least=180.0; int v=s; std::set<int> seen{s};
            while(!bottom.count(v)){
                const EdgeKey*pick=nullptr; double fit=0.5;
                for(const auto&e:up[v]){const int o=e.a==v?e.b:e.a; if(seen.count(o)||top.count(o)) continue;
                    const Vec3 d=m.vertices[o-1]-m.vertices[v-1]; const double c=dot(d,down)/std::max(1e-30,len(d));
                    if(c>fit+1e-6){fit=c;pick=&e;}}
                if(!pick) break;
                path.push_back(*pick); least=std::min(least,t.edges.at(*pick).dihedralDeg); v=pick->a==v?pick->b:pick->a; seen.insert(v);
            }
            if(bottom.count(v)&&!path.empty()&&least>sharp+0.5){sharp=least;line=path;}
        }
        if(line.empty()) continue;
        cuts=rims; cuts.insert(line.begin(),line.end());
        for(const auto&e:cuts) if(t.edges.at(e).triangulationDiagonal){ok=false;break;}
        if(!ok){cuts.clear();continue;}
        diag("lidded-wall: "+std::to_string(loops.size())+" lid(s), line along a "+std::to_string((int)(sharp+0.5))+" degree corner");
        return true;
    }
    return false;
}

// Panels with thin raised ribs, trims or grooves, which may run on over the corners.
// Each side is one piece and keeps its part of the ribs; seams follow the corners.
static bool tryRibbedPanels(const ObjMesh&m,const MeshTopo&t,const std::vector<int>&comp,std::set<EdgeKey>&cuts,bool wholeOnly)
{
    if(comp.size()<16||comp.size()>50000) return false;
    auto makeSets=[](int n){std::vector<int>p(n);for(int i=0;i<n;++i)p[i]=i;return p;};
    auto find=[](std::vector<int>&p,int x){while(p[x]!=x){p[x]=p[p[x]];x=p[x];}return x;};
    // Work on the source polygons: a rib's side can be coplanar all round a corner.
    std::unordered_map<int,int> at; const int nf=(int)comp.size(); for(int i=0;i<nf;++i) at[comp[i]]=i;
    struct Link{int a,b;EdgeKey e;double length,deg;};
    std::vector<Link> links; auto ps=makeSets(nf); Vec3 lo=m.vertices[m.faces[comp[0]].c[0].v-1],hi=lo; double total=0.0;
    for(int f:comp){total+=t.faceArea[f];for(int k=0;k<3;++k){const Vec3&q=m.vertices[m.faces[f].c[k].v-1];
        lo.x=std::min(lo.x,q.x);lo.y=std::min(lo.y,q.y);lo.z=std::min(lo.z,q.z);hi.x=std::max(hi.x,q.x);hi.y=std::max(hi.y,q.y);hi.z=std::max(hi.z,q.z);}}
    std::vector<EdgeKey> open;
    for(const auto&kv:t.edges){const auto&e=kv.second; if(e.faces.empty()||!at.count(e.faces[0])) continue;
        if(e.faces.size()>2) return false;
        if(e.faces.size()==1){open.push_back(e.key);continue;}
        const int a=at[e.faces[0]],b=at[e.faces[1]];
        if(e.triangulationDiagonal) ps[find(ps,a)]=find(ps,b); else links.push_back({a,b,e.key,e.length,e.dihedralDeg});}
    std::map<int,int> id; std::vector<int> poly(nf); for(int i=0;i<nf;++i){const int g=find(ps,i);if(!id.count(g)){const int k=(int)id.size();id[g]=k;}poly[i]=id[g];}
    const int np=(int)id.size(); std::vector<double> area(np,0.0),rim(np,0.0),longest(np,0.0); std::vector<Vec3> normal(np);
    for(int i=0;i<nf;++i){area[poly[i]]+=t.faceArea[comp[i]];normal[poly[i]]=normal[poly[i]]+t.faceNormal[comp[i]]*t.faceArea[comp[i]];}
    auto side=[&](int q,double l){rim[q]+=l;longest[q]=std::max(longest[q],l);};
    for(auto&l:links){l.a=poly[l.a];l.b=poly[l.b];if(l.a==l.b) continue;side(l.a,l.length);side(l.b,l.length);}
    for(const auto&e:open){const auto&i=t.edges.at(e);side(poly[at[i.faces[0]]],i.length);}
    const double size=len(hi-lo); std::vector<char> thin(np,0); double thinArea=0.0; int ribs=0;
    // Thin is judged on the whole flat patch, so that triangles and support loops
    // count as part of the face they lie in.
    auto fp=makeSets(np); for(const auto&l:links) if(l.a!=l.b&&l.deg<1.0) fp[find(fp,l.a)]=find(fp,l.b);
    std::vector<double> patchArea(np,0.0),patchRim(np,0.0);
    for(int q=0;q<np;++q){patchArea[find(fp,q)]+=area[q];patchRim[find(fp,q)]+=rim[q];}
    for(const auto&l:links) if(l.a!=l.b&&find(fp,l.a)==find(fp,l.b)) patchRim[find(fp,l.a)]-=2.0*l.length;
    for(int q=0;q<np;++q){const int g=find(fp,q);if(2.0*patchArea[g]<0.015*size*std::max(1e-30,patchRim[g])) thin[q]=1;}
    // A rib meets something at a hard edge along its length; a facet of a fillet
    // only bends gently, and is part of its side.
    std::vector<char> stepped(np,0);
    for(const auto&l:links) if(l.a!=l.b&&l.deg>=50.0){
        if(l.length>=0.5*longest[l.a]) stepped[l.a]=1;
        if(l.length>=0.5*longest[l.b]) stepped[l.b]=1;}
    for(int q=0;q<np;++q){if(!stepped[q]&&longest[q]>=0.02*size) thin[q]=0; if(thin[q]) thinArea+=area[q];}
    if(thinArea<=0.0||thinArea>0.25*total) return false;

    // Sides: proper faces joined by gentle folds.
    auto sp=makeSets(np);
    for(const auto&l:links) if(l.a!=l.b&&!thin[l.a]&&!thin[l.b]&&l.deg<50.0) sp[find(sp,l.a)]=find(sp,l.b);
    std::vector<int> label(np,-1); std::map<int,Vec3> facing;
    for(int q=0;q<np;++q) if(!thin[q]){label[q]=find(sp,q);facing[label[q]]=facing[label[q]]+normal[q];}
    // Ribs join the side they lie along, over their long edges, and hold the parts
    // of that side together. One between two sides facing different ways is a
    // bevel, and this is not our kind of model.
    auto along=[&](const Link&l){return l.a!=l.b&&l.length>=0.03*size&&(!thin[l.a]||l.length>=0.5*longest[l.a])&&(!thin[l.b]||l.length>=0.5*longest[l.b]);};
    for(bool more=true;more;){more=false;
        for(const auto&l:links) if(along(l)&&(label[l.a]<0)!=(label[l.b]<0)){
            int&u=label[l.a]<0?label[l.a]:label[l.b]; u=std::max(label[l.a],label[l.b]); ++ribs; more=true;}}
    if(ribs==0) return false;
    int spans=0; std::map<int,int> joined; for(const auto&f:facing) joined[f.first]=f.first;
    auto root=[&](int x){while(joined[x]!=x)x=joined[x];return x;};
    for(const auto&l:links) if((thin[l.a]||thin[l.b])&&along(l)&&label[l.a]>=0&&label[l.b]>=0){
        const int a=root(label[l.a]),b=root(label[l.b]);
        if(a==b) continue;
        if(dot(norm(facing[a]),norm(facing[b]))<0.8) return false;
        joined[std::max(a,b)]=std::min(a,b);
        ++spans;
    }
    if(spans==0) return false;                                         // no rib runs across a side
    std::map<int,Vec3> whole; for(const auto&f:facing) whole[root(f.first)]=whole[root(f.first)]+f.second;
    facing=whole;
    for(int q=0;q<np;++q) if(label[q]>=0) label[q]=root(label[q]);
    // Where ribs cross, the small middle faces follow their flat neighbours.
    for(bool more=true;more;){more=false;
        std::vector<int> want(np,-1);
        for(const auto&l:links) if(l.a!=l.b&&l.deg<50.0&&(label[l.a]<0)!=(label[l.b]<0)){
            const int u=label[l.a]<0?l.a:l.b,v=label[l.a]<0?label[l.b]:label[l.a];
            want[u]=want[u]==-1||want[u]==v?v:-2;}
        for(int q=0;q<np;++q) if(want[q]>=0){label[q]=want[q];more=true;}
        // A corner square between two sides goes with either; it is not a loose bit.
        if(!more) for(const auto&l:links) if(l.a!=l.b&&l.deg<1.0&&(label[l.a]<0)!=(label[l.b]<0)){
            (label[l.a]<0?label[l.a]:label[l.b])=std::max(label[l.a],label[l.b]);more=true;break;}}
    for(int q=0;q<np;++q) if(label[q]<0){if(wholeOnly) return false; label[q]=np+q;}   // end caps of ribs
    if(facing.size()<2||facing.size()>200) return false;
    std::set<int> ribbed; for(int q=0;q<np;++q) if(thin[q]&&facing.count(label[q])) ribbed.insert(label[q]);
    if(2*ribbed.size()<facing.size()) return false;                    // ribs are not what this model is about
    for(int q=0;q<np;++q) if(!thin[q]&&dot(normal[q],norm(facing[label[q]]))<0.6*len(normal[q])) return false;

    std::set<EdgeKey> result;
    for(const auto&l:links) if(l.a!=l.b&&label[l.a]!=label[l.b]) result.insert(l.e);
    if(result.empty()) return false;
    diag("ribbed-panels: "+std::to_string(facing.size())+" side(s), "+std::to_string(ribs)+" rib face(s)");
    cuts=std::move(result);
    return true;
}

// Six real flat sides, in three facing pairs, making up most of the surface: a box,
// whatever has been done to its edges.
static bool looksLikeBox(const MeshTopo&t,const std::vector<int>&comp)
{
    std::vector<std::pair<Vec3,double>> flat; double total=0.0;
    for(int f:comp){total+=t.faceArea[f];bool found=false;
        for(auto&q:flat) if(dot(q.first,t.faceNormal[f])>0.9998){q.second+=t.faceArea[f];found=true;break;}
        if(!found) flat.push_back({t.faceNormal[f],t.faceArea[f]});
        if(flat.size()>4000) return false;}
    std::vector<std::pair<Vec3,double>> big;
    for(const auto&q:flat) if(q.second>=0.03*total) big.push_back(q);
    std::stable_sort(big.begin(),big.end(),[](const std::pair<Vec3,double>&a,const std::pair<Vec3,double>&b){return a.second>b.second*(1.0+1e-6);});
    std::vector<Vec3> axes; double covered=0.0,least=1e300,extra=0.0; std::vector<char> side(big.size(),0);
    for(size_t i=0;i<big.size();++i){
        const auto&q=big[i]; bool fresh=true; for(const auto&a:axes) if(std::abs(dot(a,q.first))>0.2) fresh=false;
        if(!fresh) continue;
        int facing=-1; double best=-0.94;                              // up to 20 degrees of taper
        for(size_t k=0;k<big.size();++k) if(dot(big[k].first,q.first)<best-1e-9){best=dot(big[k].first,q.first);facing=(int)k;}
        if(facing>=0){axes.push_back(q.first);covered+=q.second+big[facing].second;side[i]=side[facing]=1;}
    }
    if(axes.size()!=3||covered<0.5*total) return false;
    // A many-sided round body has further sides just as large; a chamfer is smaller.
    for(size_t k=0;k<big.size();++k){if(side[k]) least=std::min(least,big[k].second); else extra=std::max(extra,big[k].second);}
    return extra<0.6*least;
}

// Thin plates of any outline, closed or with some edge walls missing. The two faces
// stay joined through the longest edge wall, like a butterfly, and the other edge
// walls unroll as one strip. A very short strip stays on the end of that wall.
static bool tryThinPlate(const ObjMesh&m,const MeshTopo&t,const std::vector<int>&comp,
                         const Profile&p,std::set<EdgeKey>&cuts)
{
    if(comp.size()<6) return false;
    const std::unordered_set<int> cf(comp.begin(),comp.end());
    Profile strict=p; strict.planarAngle=1.0;
    const auto patches=planarPatches(m,t,cf,strict); const int np=(int)patches.size();
    if(np<3||np>1000) return false;
    std::unordered_map<int,int> of; std::vector<double> area(np,0.0); std::vector<Vec3> normal(np);
    for(int q=0;q<np;++q){Vec3 n{};for(int f:patches[q]){of[f]=q;area[q]+=t.faceArea[f];n=n+t.faceNormal[f]*t.faceArea[f];}
        if(len2(n)<=0.0) return false; normal[q]=norm(n);}
    if((int)of.size()!=(int)comp.size()) return false;
    int A=0,B=-1; for(int q=1;q<np;++q) if(area[q]>area[A]*(1.0+1e-6)) A=q;
    for(int q=0;q<np;++q) if(q!=A&&dot(normal[q],normal[A])<-0.9995&&(B<0||area[q]>area[B]*(1.0+1e-6))) B=q;
    if(B<0||area[B]<0.9*area[A]) return false;
    const Vec3 n=normal[A];
    double top=0.0,base=0.0; int ka=0,kb=0;
    for(int f:patches[A]) for(const auto&c:m.faces[f].c){top+=dot(m.vertices[c.v-1],n);++ka;}
    for(int f:patches[B]) for(const auto&c:m.faces[f].c){base+=dot(m.vertices[c.v-1],n);++kb;}
    const double thick=top/ka-base/kb;
    if(thick<=0.0||thick>0.3*std::sqrt(area[A])) return false;

    // Every other face is an edge wall reaching from one face to the other.
    std::map<std::pair<int,int>,std::vector<EdgeKey>> between; std::map<int,std::set<int>> beside;
    for(const auto&kv:t.edges){const auto&e=kv.second; if(e.faces.empty()||!cf.count(e.faces[0])) continue;
        if(e.faces.size()>2) return false;
        if(e.faces.size()<2) continue;
        const int a=of[e.faces[0]],b=of[e.faces[1]]; if(a==b) continue;
        between[{std::min(a,b),std::max(a,b)}].push_back(e.key);
        if(a!=A&&a!=B&&b!=A&&b!=B){beside[a].insert(b);beside[b].insert(a);}}
    auto shared=[&](int a,int b)->const std::vector<EdgeKey>*{const auto it=between.find({std::min(a,b),std::max(a,b)});return it==between.end()?nullptr:&it->second;};
    if(shared(A,B)) return false;
    std::vector<double> along(np,0.0); int spine=-1;
    std::set<int> faceVerts; for(int f:patches[A]) for(const auto&c:m.faces[f].c) faceVerts.insert(c.v);
    for(int q=0;q<np;++q){
        if(q==A||q==B) continue;
        const auto*a=shared(q,A);const auto*b=shared(q,B);
        if(std::abs(dot(normal[q],n))>0.1||!a||!b||beside[q].size()>2) return false;
        if(edgeConnectedComponents(std::set<EdgeKey>(a->begin(),a->end())).size()!=1||edgeConnectedComponents(std::set<EdgeKey>(b->begin(),b->end())).size()!=1) return false;
        for(const auto&e:*a) along[q]+=t.edges.at(e).length;
        // The spine must lie on the outside of the outline, or the faces overlap.
        const Vec3 at=m.vertices[a->front().a-1]; bool outside=true;
        for(int v:faceVerts) if(dot(m.vertices[v-1]-at,normal[q])>1e-3*std::sqrt(area[A])) outside=false;
        if(outside&&(spine<0||along[q]>along[spine]*(1.0+1e-4))) spine=q;
    }
    if(spine<0) return false;
    double outline=0.0; for(double x:along) outline+=x;
    if(along[spine]<0.15*outline) return false;                         // a coin: no real side to hinge on
    // The walls form one ring or one open run round the plate; holes are not for us.
    std::vector<int> run{spine}; std::set<int> seen{spine};
    for(size_t k=0;k<run.size();++k) for(int o:beside[run[k]]) if(seen.insert(o).second) run.push_back(o);
    if((int)run.size()!=np-2) return false;

    std::set<EdgeKey> result;
    for(const auto&kv:between){const int a=kv.first.first,b=kv.first.second;
        if((a==A||a==B||b==A||b==B)&&a!=spine&&b!=spine) result.insert(kv.second.begin(),kv.second.end());}
    int strips=0;
    for(int side:beside[spine]){
        std::vector<int> rest{side}; std::set<int> got{spine,side}; double length=along[side]; bool ring=false;
        for(size_t k=0;k<rest.size();++k) for(int o:beside[rest[k]]){
            if(o==spine&&k>0) ring=true;
            if(got.insert(o).second){rest.push_back(o);length+=along[o];}}
        if(ring||length>0.25*along[spine]){const auto*e=shared(side,spine);result.insert(e->begin(),e->end());++strips;}
    }
    for(const auto&e:result) if(t.edges.at(e).triangulationDiagonal) return false;
    if(result.empty()) return false;
    diag("thin-plate: "+std::to_string(np-2)+" edge wall(s), "+std::to_string(strips)+" strip end(s) cut");
    cuts=std::move(result);
    return true;
}

// Turned parts (bolts, knobs, mushrooms, stepped shafts): rings of vertices round
// one axis, joined in a chain. Every hard ring is a seam, and each section between
// two of them is opened by one straight line. A flat or shallow end needs no line;
// a dome gets one from its rim to the tip.
static bool tryLathedSections(const ObjMesh&m,const MeshTopo&t,
                              const std::vector<int>&comp,std::set<EdgeKey>&cuts)
{
    if(comp.size()<24) return false;
    const double RAD=57.2957795130823208768;
    const std::unordered_set<int> cf(comp.begin(),comp.end());
    std::set<int> verts; std::map<int,std::set<int>> next; std::set<EdgeKey> hard;
    for(int f:comp) for(int k=0;k<3;++k) verts.insert(m.faces[f].c[k].v);
    for(int v:verts) for(const auto&e:t.vertexEdges[v]) next[v].insert(e.a==v?e.b:e.a);
    for(int v:verts) for(const auto&e:t.vertexEdges[v]){const auto&i=t.edges.at(e);
        if(i.faces.size()>2) return false;
        if(i.faces.size()==1||i.dihedralDeg>35.0) hard.insert(e);}

    // Axis: a hard or open ring gives its centre and direction.
    Vec3 axis{},centre{}; double best=0.0;
    for(const auto&ring:edgeConnectedComponents(hard)){
        if(ring.size()<8||!looksLikeClosedLoop(ring)) continue;
        std::set<int> rv; for(const auto&e:ring){rv.insert(e.a);rv.insert(e.b);}
        Vec3 c{}; for(int v:rv) c=c+m.vertices[v-1]; c=c/(double)rv.size();
        Vec3 n{}; double lo=1e300,hi=0.0;
        for(const auto&e:ring){Vec3 x=cross(m.vertices[e.a-1]-c,m.vertices[e.b-1]-c); if(dot(x,n)<0) x=x*-1.0; n=n+x;}
        if(len2(n)<=0.0) continue;
        n=norm(n); bool flat=true;
        for(int v:rv){const Vec3 d=m.vertices[v-1]-c; lo=std::min(lo,len(d));hi=std::max(hi,len(d)); if(std::abs(dot(d,n))>1e-3*len(d)) flat=false;}
        if(flat&&hi-lo<=2e-3*hi&&hi>best){best=hi;axis=n;centre=c;}
    }
    if(best<=0.0) return false;

    // Rings: neighbours at the same height and radius.
    std::map<int,double> S,R; const double tol=2e-3*best;
    for(int v:verts){const Vec3 d=m.vertices[v-1]-centre;S[v]=dot(d,axis);R[v]=len(d-axis*S[v]);}
    auto level=[&](int a,int b){return std::abs(S[a]-S[b])<=tol&&std::abs(R[a]-R[b])<=tol;};
    // The rim itself, not a diagonal across a triangulated cap.
    std::map<int,double> step;
    for(int v:verts) for(int o:next[v]) if(level(v,o)){const double l=len(m.vertices[v-1]-m.vertices[o-1]);if(!step.count(v)||l<step[v])step[v]=l;}
    auto rim=[&](int a,int b){return level(a,b)&&len(m.vertices[a-1]-m.vertices[b-1])<=1.3*step[a];};
    std::map<int,int> ringOf; std::vector<std::vector<int>> rings; std::vector<double> rs,rr;
    for(int v:verts){
        if(ringOf.count(v)) continue;
        std::vector<int> q{v}; const int id=(int)rings.size(); ringOf[v]=id;
        if(R[v]>tol) for(size_t k=0;k<q.size();++k){
            int same=0;
            for(int o:next[q[k]]) if(rim(q[k],o)){
                ++same; if(!ringOf.count(o)){ringOf[o]=id;q.push_back(o);}}
            if(same!=2) return false;                                  // not a closed ring
        }
        if(R[v]>tol&&q.size()<8) return false;
        rings.push_back(q);rs.push_back(S[v]);rr.push_back(R[v]>tol?R[v]:0.0);
    }
    const int nr=(int)rings.size();
    std::vector<std::set<int>> link(nr);
    for(int v:verts) for(int o:next[v]) if(ringOf[o]!=ringOf[v]) link[ringOf[v]].insert(ringOf[o]);
    std::vector<int> chain; int end=-1;
    for(int k=0;k<nr;++k){if(link[k].empty()||link[k].size()>2) return false; if(link[k].size()==1&&(end<0||rs[k]<rs[end])) end=k;}
    if(end<0||nr<3) return false;                                      // a loop: tube or torus
    for(int k=end,from=-1;;){chain.push_back(k);int to=-1;for(int o:link[k]) if(o!=from) to=o;if(to<0)break;from=k;k=to;}
    if((int)chain.size()!=nr) return false;

    // How sharply the outline turns at each ring. A face closing the end ring is a cap.
    auto capped=[&](int k){for(int v:rings[k]) for(const auto&e:t.vertexEdges[v]) if(rim(e.a,e.b)) return t.edges.at(e).faces.size()==2; return false;};
    using D=std::pair<double,double>;
    auto direction=[&](int i)->D{                                      // from ring i to i+1
        const double x=rr[chain[i+1]]-rr[chain[i]],y=rs[chain[i+1]]-rs[chain[i]],l=std::max(1e-30,std::hypot(x,y)); return {x/l,y/l};};
    const bool capA=rr[chain[0]]>0&&capped(chain[0]),capB=rr[chain[nr-1]]>0&&capped(chain[nr-1]);
    std::vector<double> turn(nr,0.0);
    for(int i=0;i<nr;++i){
        if((i==0&&!capA)||(i==nr-1&&!capB)||rr[chain[i]]<=0) continue;
        const D a=i?direction(i-1):D{1,0},b=i+1<nr?direction(i):D{-1,0};
        turn[i]=std::atan2(a.first*b.second-a.second*b.first,a.first*b.first+a.second*b.second)*RAD;
    }
    auto gap=[&](int i){return std::hypot(rr[chain[i+1]]-rr[chain[i]],rs[chain[i+1]]-rs[chain[i]]);};
    struct Bend{int first,last,ring;};                                 // where the outline turns hard
    std::vector<Bend> bends;
    for(int i=0;i<nr;++i){
        if(std::abs(turn[i])>50.0){bends.push_back({i,i,i});continue;}
        if(std::abs(turn[i])<4.0) continue;
        // A chamfer or fillet: several gentle turns the same way over a short
        // distance. It counts as one hard ring, cut on its flatter side.
        int j=i; double sum=turn[i],length=0.0;
        while(j+1<nr&&turn[j+1]*turn[i]>0&&std::abs(turn[j+1])>=4.0&&std::abs(turn[j+1])<=50.0&&
              length+gap(j)<=0.35*std::max(rr[chain[i]],rr[chain[j+1]])){length+=gap(j);++j;sum+=turn[j];}
        const bool more=j+1<nr&&turn[j+1]*turn[i]>0&&std::abs(turn[j+1])>=4.0&&std::abs(turn[j+1])<=50.0;
        if(j>i&&!more&&std::abs(sum)>50.0&&(j+1<nr||capB)){
            const double before=i?std::abs(direction(i-1).first):1.0,after=j+1<nr?std::abs(direction(j).first):1.0;
            bends.push_back({i,j,before>after?i:j});
        }
        while(j+1<nr&&turn[j+1]*turn[i]>0&&std::abs(turn[j+1])>=4.0&&std::abs(turn[j+1])<=50.0) ++j;
        i=j;
    }
    // Small ridges, lips and grooves stay on the surface beside them: only where
    // the outline changes direction between two proper surfaces is there a seam,
    // on the outermost of the hard rings in between.
    double widest=0.0; for(double x:rr) widest=std::max(widest,x);
    auto size=[&](int a,int b){double l=0.0;for(int i=a;i<b;++i)l+=gap(i);return l;};
    std::vector<int> cutAt;
    if(!bends.empty()){
        const int nb=(int)bends.size(); std::vector<char> proper(nb+1,0);     // surface before bend k
        for(int k=0;k<=nb;++k){
            const int a=k?bends[k-1].last:0,b=k<nb?bends[k].first:nr-1; double l=size(a,b);
            if(k==0&&capA) l+=rr[chain[0]];
            if(k==nb&&capB) l+=rr[chain[nr-1]];
            proper[k]=l>=0.08*widest;
        }
        for(int k=0;k<nb;){
            if(!proper[k]){++k;continue;}
            int e=k+1; while(e<=nb&&!proper[e]) ++e;
            if(e>nb) break;                                            // only a small lip follows
            const int a=bends[k].first,b=bends[e-1].last;
            const D u=a?direction(a-1):D{1,0},w=b<nr-1?direction(b):D{-1,0};
            if(e==k+1||u.first*w.first+u.second*w.second<0.643){
                int pick=k; for(int q=k+1;q<e;++q) if(rr[chain[bends[q].ring]]>rr[chain[bends[pick].ring]]+tol) pick=q;
                cutAt.push_back(bends[pick].ring);
            }
            k=e;
        }
    }
    if(cutAt.empty()) return false;

    // One straight line per section, all at the same angle where the mesh allows.
    const Vec3 zero=norm(m.vertices[rings[chain[cutAt[0]]][0]-1]-centre-axis*rs[chain[cutAt[0]]]);
    auto facing=[&](int v){return R[v]<=tol?1.0:dot(m.vertices[v-1]-centre-axis*S[v],zero)/R[v];};
    std::set<EdgeKey> result; int lines=0; bool dome=false;
    auto line=[&](int a,int b){
        int v=rings[chain[a]][0]; for(int o:rings[chain[a]]) if(facing(o)>facing(v)+1e-9||(std::abs(facing(o)-facing(v))<=1e-9&&o<v)) v=o;
        for(int i=a;i<b;++i){
            int to=0; double fit=-2.0; const Vec3 d=m.vertices[v-1]-centre-axis*S[v];
            for(const auto&e:t.vertexEdges[v]){const int o=e.a==v?e.b:e.a; if(ringOf[o]!=chain[i+1]) continue;
                const double c=(R[o]<=tol||R[v]<=tol)?(R[v]<=tol?facing(o):1.0):dot(m.vertices[o-1]-centre-axis*S[o],d)/(R[o]*R[v]);
                if(c>fit){fit=c;to=o;}}
            if(!to||(R[v]>tol&&fit<0.995)) return false;
            result.insert(EdgeKey(v,to));v=to;
        }
        ++lines; return true;
    };
    for(int c:cutAt) for(int v:rings[chain[c]]) for(const auto&e:t.vertexEdges[v]) if(rim(e.a,e.b)) result.insert(e);
    int a=0;
    for(size_t k=0;k<=cutAt.size();++k){
        const int b=k<cutAt.size()?cutAt[k]:nr-1;
        const bool endA=k==0,endB=k==cutAt.size();
        const bool closedA=endA&&(capA||rr[chain[a]]<=0),closedB=endB&&(capB||rr[chain[b]]<=0);
        if(b>a){
            if(closedA||closedB){
                double run=rr[chain[closedA?a:b]]; for(int i=a;i<b;++i) run+=gap(i);
                if(rr[chain[closedA?b:a]]<0.8*run){dome=true;if(!line(a,b)) return false;}
            }else if(!line(a,b)) return false;
        }
        a=b;
    }
    const bool open=(rr[chain[0]]>0&&!capA)||(rr[chain[nr-1]]>0&&!capB);
    // Two flat or shallow ends and one wall is a plain cylinder or tank.
    if(!open&&!dome&&cutAt.size()<=2&&bends.size()==cutAt.size()) return false;
    for(const auto&e:result) if(t.edges.at(e).triangulationDiagonal) return false;
    diag("lathed: "+std::to_string(nr)+" rings, "+std::to_string(cutAt.size())+" hard, "+std::to_string(lines)+" straight line(s)");
    cuts=std::move(result);
    return true;
}

static bool tryExtrudedBlocks(const ObjMesh&m,const MeshTopo&t,
                              const std::vector<int>&comp,std::set<EdgeKey>&cuts,
                              bool cornersOnly,bool plain=false)
{
    constexpr double FLAT_DEG=1.0;   // below: same flat face
    constexpr double SOFT_DEG=50.0;  // below: a facet of a round wall, not a corner
    const int nf=(int)comp.size();
    if(nf<(plain?4:20)||nf>20000) return false;
    std::unordered_map<int,int> idx;
    for(int i=0;i<nf;++i) idx[comp[i]]=i;

    struct Link{EdgeKey e;int a,b;double deg;bool diagonal;};
    std::vector<Link> links; std::map<EdgeKey,std::vector<int>> faceOf;
    for(int i=0;i<nf;++i) for(int k=0;k<3;++k)
        faceOf[EdgeKey(m.faces[comp[i]].c[k].v,m.faces[comp[i]].c[(k+1)%3].v)].push_back(i);
    for(const auto&kv:faceOf){
        if(kv.second.size()>2) return false;
        const auto&e=t.edges.at(kv.first);
        links.push_back({kv.first,kv.second[0],kv.second.size()==2?kv.second[1]:-1,e.dihedralDeg,e.triangulationDiagonal});
    }
    auto makeSets=[](int n){std::vector<int>p(n);for(int i=0;i<n;++i)p[i]=i;return p;};
    auto find=[](std::vector<int>&p,int x){while(p[x]!=x){p[x]=p[p[x]];x=p[x];}return x;};

    // Flat faces.
    auto fp=makeSets(nf);
    for(const auto&l:links) if(l.b>=0&&(l.diagonal||l.deg<FLAT_DEG)) fp[find(fp,l.a)]=find(fp,l.b);
    std::map<int,int> pid; std::vector<int> patch(nf);
    for(int i=0;i<nf;++i){const int q=find(fp,i);auto it=pid.emplace(q,(int)pid.size()).first;patch[i]=it->second;}
    const int np=(int)pid.size();
    if(np<(plain?4:7)||np>3000) return false;
    std::vector<std::vector<int>> pf(np); std::vector<Vec3> pn(np); std::vector<double> pa(np,0.0);
    for(int i=0;i<nf;++i){const int f=comp[i];
        pf[patch[i]].push_back(i);pn[patch[i]]=pn[patch[i]]+t.faceNormal[f]*t.faceArea[f];pa[patch[i]]+=t.faceArea[f];}
    for(int q=0;q<np;++q){
        if(len2(pn[q])<1e-24) return false;
        pn[q]=norm(pn[q]);
        for(int i:pf[q]) if(t.faceArea[comp[i]]>1e-12&&dot(t.faceNormal[comp[i]],pn[q])<0.9990) return false;
    }

    // Feet and rims: every boundary loop of a flat face except its outer one.
    std::vector<std::set<EdgeKey>> border(np);
    for(const auto&l:links){
        if(l.b<0) border[patch[l.a]].insert(l.e);
        else if(patch[l.a]!=patch[l.b]){border[patch[l.a]].insert(l.e);border[patch[l.b]].insert(l.e);}
    }
    std::set<EdgeKey> feet; int loopCount=0; bool corners=false;
    for(int q=0;q<np;++q){
        auto loops=edgeConnectedComponents(border[q]);
        if(loops.size()<2) continue;
        // The outer one encloses the largest area. (Distance from the middle of
        // its points is not safe: a chamfer crowds points into one corner.)
        std::map<EdgeKey,Vec3> sweep; const Vec3 base=m.vertices[loops[0].begin()->a-1];
        for(int i:pf[q]) for(int k=0;k<3;++k){
            const auto&f=m.faces[comp[i]]; const int a=f.c[k].v,b=f.c[(k+1)%3].v; const EdgeKey e(a,b);
            if(border[q].count(e)) sweep[e]=cross(m.vertices[a-1]-base,m.vertices[b-1]-base);
        }
        size_t outer=0; double widest=-1.0;
        for(size_t k=0;k<loops.size();++k){
            Vec3 sum{}; for(const auto&e:loops[k]) sum=sum+sweep[e];
            if(len(sum)>widest){widest=len(sum);outer=k;}
        }
        for(size_t k=0;k<loops.size();++k){
            if(k==outer) continue;
            bool open=false; for(const auto&e:loops[k]) if(faceOf[e].size()<2) open=true;
            if(open) continue;
            feet.insert(loops[k].begin(),loops[k].end()); ++loopCount;
        }
        // Does the face carrying the block have a real corner in its outline?
        std::map<int,std::vector<int>> ring;
        for(const auto&e:loops[outer]){ring[e.a].push_back(e.b);ring[e.b].push_back(e.a);}
        for(const auto&kv:ring) if(kv.second.size()==2){
            const Vec3 c=m.vertices[kv.first-1];
            const Vec3 u=norm(c-m.vertices[kv.second[0]-1]),w=norm(m.vertices[kv.second[1]-1]-c);
            if(dot(u,w)<std::cos(SOFT_DEG/57.2957795130823208768)) corners=true;
        }
    }
    if(feet.empty()!=plain) return false;
    if(cornersOnly&&!corners) return false;   // a flange or shaft: the axial planner's job

    // Groups of flat faces joined by gentle folds: round walls and chamfers.
    auto sp=makeSets(np); 
    for(const auto&l:links) if(l.b>=0&&!feet.count(l.e)&&patch[l.a]!=patch[l.b]&&l.deg<SOFT_DEG) sp[find(sp,patch[l.a])]=find(sp,patch[l.b]);
    std::vector<int> group(np),groupSize(np,0); std::vector<double> groupArea(np,0.0);
    for(int q=0;q<np;++q){group[q]=find(sp,q);++groupSize[group[q]];groupArea[group[q]]+=pa[q];}
    // Where chamfers meet at a block corner the surface curves two ways. That is
    // fine on a block, which is mostly big flat faces, but a dome has none and
    // belongs to another planner.
    std::vector<int> clusterOf(np,-1); std::vector<std::vector<int>> clusters;
    {
        std::map<int,double> angle; std::map<int,std::set<int>> around; std::set<int> onBorder,curved;
        for(int i=0;i<nf;++i){const auto&f=m.faces[comp[i]];
            for(int k=0;k<3;++k){
                const Vec3 u=m.vertices[f.c[(k+1)%3].v-1]-m.vertices[f.c[k].v-1],w=m.vertices[f.c[(k+2)%3].v-1]-m.vertices[f.c[k].v-1];
                if(len(u)*len(w)>1e-18) angle[f.c[k].v]+=std::acos(clampd(dot(u,w)/(len(u)*len(w)),-1.0,1.0));
                around[f.c[k].v].insert(group[patch[i]]);
            }}
        for(const auto&l:links) if(l.b<0||feet.count(l.e)){onBorder.insert(l.e.a);onBorder.insert(l.e.b);}
        for(const auto&kv:angle) if(!onBorder.count(kv.first)&&around[kv.first].size()==1&&std::abs(2.0*3.14159265358979323846-kv.second)>0.02) curved.insert(*around[kv.first].begin());
        std::vector<char> corner(np,0);
        for(int g:curved){
            // The block's own faces: the largest ones that look clearly different ways.
            std::vector<int> big,byArea; double bigArea=0.0;
            for(int q=0;q<np;++q) if(group[q]==g&&pa[q]>=0.02*groupArea[g]) byArea.push_back(q);
            std::sort(byArea.begin(),byArea.end(),[&](int a,int b){return std::abs(pa[a]-pa[b])>1e-6*groupArea[g]?pa[a]>pa[b]:a<b;});
            for(int q:byArea){
                bool fresh=true; for(int b:big) if(dot(pn[q],pn[b])>0.643) fresh=false;   // 50 degrees
                if(fresh){big.push_back(q);bigArea+=pa[q];}
            }
            if(big.size()<3||bigArea<0.15*groupArea[g]) return false;
            // A chamfer or fillet turns from one big face to another, so its
            // normal lies between their two normals. A corner face turns three ways.
            for(int q=0;q<np;++q){
                if(group[q]!=g||std::find(big.begin(),big.end(),q)!=big.end()) continue;
                bool between=false;
                for(size_t x=0;x<big.size()&&!between;++x) for(size_t y=x+1;y<big.size()&&!between;++y){
                    const Vec3 a=pn[big[x]],b=pn[big[y]],c=cross(a,b);
                    if(len(c)<0.05) continue;
                    if(std::abs(dot(pn[q],norm(c)))>=0.035||dot(pn[q],a)<=dot(a,b)-0.02||dot(pn[q],b)<=dot(a,b)-0.02) continue;
                    // A strip has two sides along its fold. The facets at the
                    // pole of a ball corner face the same way but have none.
                    int along=0;
                    for(const auto&e:border[q]){const Vec3 d=m.vertices[e.b-1]-m.vertices[e.a-1];
                        if(std::abs(dot(d,norm(c)))>0.9995*len(d)) ++along;}
                    between=along>=2;
                }
                corner[q]=!between;
                if(between) bigArea+=pa[q];
            }
            if(bigArea<0.6*groupArea[g]) return false;   // mostly curved: a dome
        }
        auto cp=makeSets(np);
        for(const auto&l:links) if(l.b>=0&&corner[patch[l.a]]&&corner[patch[l.b]]) cp[find(cp,patch[l.a])]=find(cp,patch[l.b]);
        std::map<int,std::vector<int>> found;
        for(int q=0;q<np;++q) if(corner[q]) found[find(cp,q)].push_back(q);
        // One flat corner facet needs no special care; a rounded corner stays whole.
        for(auto&kv:found) if(kv.second.size()>1){
            for(int q:kv.second) clusterOf[q]=(int)clusters.size();
            clusters.push_back(kv.second);
        }
    }
    std::vector<double> rimLength(np,0.0);
    for(int q=0;q<np;++q) for(const auto&e:border[q]) rimLength[q]+=t.edges.at(e).length;

    // Straight runs of edge shared by two flat faces: the possible hinges.
    std::map<std::pair<int,int>,std::set<EdgeKey>> between;
    for(const auto&l:links) if(l.b>=0&&patch[l.a]!=patch[l.b]&&!feet.count(l.e))
        between[{std::min(patch[l.a],patch[l.b]),std::max(patch[l.a],patch[l.b])}].insert(l.e);
    struct Hinge{int a,b;EdgeKey e;double length;bool soft;};
    std::vector<Hinge> hinges; std::vector<std::vector<int>> at(np);
    for(const auto&kv:between) for(const auto&run:edgeConnectedComponents(kv.second)){
        double total=0.0; const EdgeKey*best=nullptr; double bl=-1.0;
        for(const auto&e:run){const double L=t.edges.at(e).length;total+=L;if(L>bl){bl=L;best=&e;}}
        if(!best||bl<=1e-12) continue;
        const int a=kv.first.first,b=kv.first.second;
        const bool soft=group[a]==group[b];
        // A round wall keeps its caps separate; one facet is no hinge for a cap.
        // A long straight side of a chamfered block is one.
        if(!soft&&(groupSize[group[a]]>1||groupSize[group[b]]>1)&&total<0.15*std::min(rimLength[a],rimLength[b])) continue;
        if(clusterOf[a]>=0||clusterOf[b]>=0) continue;
        at[a].push_back((int)hinges.size());at[b].push_back((int)hinges.size());
        hinges.push_back({a,b,*best,total,soft});
    }

    // Lay the faces out, largest first, nearest ring first, longest hinge first.
    using P2=std::pair<double,double>;
    std::vector<std::map<int,P2>> flat(np);
    for(int q=0;q<np;++q){
        const Vec3 ref=std::abs(pn[q].x)<0.8?Vec3{1,0,0}:Vec3{0,1,0};
        const Vec3 u=norm(cross(ref,pn[q])),w=cross(pn[q],u);
        for(int i:pf[q]) for(const auto&c:m.faces[comp[i]].c) flat[q][c.v]={dot(m.vertices[c.v-1],u),dot(m.vertices[c.v-1],w)};
    }
    auto triangles=[&](int q){std::vector<std::array<double,6>> out;
        for(int i:pf[q]){const auto&f=m.faces[comp[i]];std::array<double,6> r;
            for(int k=0;k<3;++k){const P2&c=flat[q][f.c[k].v];r[2*k]=c.first;r[2*k+1]=c.second;}
            out.push_back(r);}
        return out;};
    std::vector<int> order(np),piece(np,-1); for(int q=0;q<np;++q) order[q]=q;
    std::stable_sort(order.begin(),order.end(),[&](int a,int b){return pa[a]>pa[b]*(1.0+1e-6);});
    int pieces=0; std::vector<std::vector<std::array<double,6>>> laid;
    for(int root:order){
        if(piece[root]>=0||clusterOf[root]>=0) continue;
        std::vector<std::array<double,6>> placed=triangles(root);
        std::vector<int> depth(np,-1); depth[root]=0; piece[root]=pieces;
        std::set<int> refused;
        while(true){
            int pick=-1,from=-1,to=-1;
            for(int q=0;q<np;++q) if(piece[q]==pieces) for(int h:at[q]){
                const int o=hinges[h].a==q?hinges[h].b:hinges[h].a;
                if(piece[o]>=0||refused.count(h)) continue;
                bool better=pick<0;
                if(!better){
                    if(hinges[h].soft!=hinges[pick].soft) better=hinges[h].soft;
                    else if(depth[q]!=depth[from]) better=depth[q]<depth[from];
                    else better=hinges[h].length>hinges[pick].length*(1.0+1e-6);
                }
                if(better){pick=h;from=q;to=o;}
            }
            if(pick<0) break;
            const EdgeKey e=hinges[pick].e;
            const P2 A=flat[from][e.a],B=flat[from][e.b],a=flat[to][e.a],b=flat[to][e.b];
            const double L=(b.first-a.first)*(b.first-a.first)+(b.second-a.second)*(b.second-a.second);
            const double cs=((b.first-a.first)*(B.first-A.first)+(b.second-a.second)*(B.second-A.second))/L;
            const double sn=((b.first-a.first)*(B.second-A.second)-(b.second-a.second)*(B.first-A.first))/L;
            const auto keep=flat[to];
            for(auto&kv:flat[to]){const double x=kv.second.first-a.first,y=kv.second.second-a.second;
                kv.second={A.first+cs*x-sn*y,A.second+sn*x+cs*y};}
            const auto tri=triangles(to); bool clash=false;
            for(const auto&x:tri){
                const double ax=0.5*std::abs((x[2]-x[0])*(x[5]-x[1])-(x[4]-x[0])*(x[3]-x[1]));
                for(const auto&y:placed) if(layoutOverlap(x,y)>1e-3*ax){clash=true;break;}
                if(clash) break;
            }
            if(clash){flat[to]=keep;refused.insert(pick);continue;}
            placed.insert(placed.end(),tri.begin(),tri.end());
            piece[to]=pieces;depth[to]=depth[from]+1;
        }
        ++pieces;
        laid.push_back(std::move(placed));
    }
    if(plain&&pieces>4) return false;                                  // no better than the patch net

    // Everything that does not lie edge to edge in the layout is a seam.
    std::set<EdgeKey> result=feet;
    for(const auto&l:links){
        if(l.b<0||patch[l.a]==patch[l.b]||feet.count(l.e)) continue;
        if(clusterOf[patch[l.a]]>=0||clusterOf[patch[l.b]]>=0) continue;
        const int a=patch[l.a],b=patch[l.b]; const double tol=1e-3*t.edges.at(l.e).length;
        auto same=[&](int v){const P2&x=flat[a][v],&y=flat[b][v];return std::hypot(x.first-y.first,x.second-y.second)<=tol;};
        if(piece[a]!=piece[b]||!same(l.e.a)||!same(l.e.b)) result.insert(l.e);
    }
    // Rounded corners: each stays whole and hangs from the end of one fillet,
    // or from one big face, wherever it fits. Its other sides are seams.
    for(const auto&cl:clusters){
        const std::set<int> in(cl.begin(),cl.end());
        std::vector<std::pair<EdgeKey,int>> rim;            // edge, flat face outside
        for(const auto&l:links){
            if(l.b<0||feet.count(l.e)||patch[l.a]==patch[l.b]) continue;
            const bool x=in.count(patch[l.a])>0,y=in.count(patch[l.b])>0;
            if(x!=y){rim.push_back({l.e,x?patch[l.b]:patch[l.a]});result.insert(l.e);}
        }
        // Arcs: rim edges whose outside faces are still joined to each other.
        auto rp=makeSets((int)rim.size());
        for(size_t x=0;x<rim.size();++x) for(size_t y=x+1;y<rim.size();++y){
            const int a=rim[x].second,b=rim[y].second;
            const EdgeKey&e=rim[x].first,&f=rim[y].first;
            const int v=(e.a==f.a||e.a==f.b)?e.a:((e.b==f.a||e.b==f.b)?e.b:0);
            if(!v||piece[a]<0||piece[a]!=piece[b]) continue;
            if(a!=b){
                bool joined=false;
                const auto it=between.find({std::min(a,b),std::max(a,b)});
                if(it!=between.end()) for(const auto&h:it->second) if((h.a==v||h.b==v)&&!result.count(h)) joined=true;
                if(!joined) continue;
            }
            rp[find(rp,(int)x)]=find(rp,(int)y);
        }
        std::map<int,std::pair<double,std::vector<int>>> arcs;
        for(size_t x=0;x<rim.size();++x) if(piece[rim[x].second]>=0){
            auto&A=arcs[find(rp,(int)x)];A.first+=t.edges.at(rim[x].first).length;A.second.push_back((int)x);}
        std::vector<std::pair<double,int>> best;
        for(const auto&kv:arcs) best.push_back({-kv.second.first,kv.first});
        std::sort(best.begin(),best.end());
        // Among arcs of similar length take the one with most open space beside
        // it: a ball corner spreads when flattened and would touch a neighbour.
        std::map<int,double> filled;
        for(const auto&b:best){
            const auto&arc=arcs[b.second].second; std::map<int,int> uses; std::map<int,P2> where;
            for(int x:arc) for(int v:{rim[x].first.a,rim[x].first.b}){++uses[v];where[v]=flat[rim[x].second][v];}
            for(const auto&u:uses) if(u.second==1) for(const auto&r:laid[piece[rim[arc[0]].second]]) for(int k=0;k<3;++k){
                const double ax=r[2*((k+1)%3)]-r[2*k],ay=r[2*((k+1)%3)+1]-r[2*k+1],bx=r[2*((k+2)%3)]-r[2*k],by=r[2*((k+2)%3)+1]-r[2*k+1];
                const P2&w=where[u.first];
                if(std::hypot(r[2*k]-w.first,r[2*k+1]-w.second)>1e-3*(std::hypot(ax,ay)+std::hypot(bx,by))) continue;
                filled[b.second]+=std::abs(std::atan2(ax*by-ay*bx,ax*bx+ay*by));
            }
        }
        const double longest=best.empty()?0.0:-best[0].first;
        std::stable_sort(best.begin(),best.end(),[&](const std::pair<double,int>&a,const std::pair<double,int>&b){
            const bool la=-a.first>=0.7*longest,lb=-b.first>=0.7*longest;
            if(la!=lb) return la;
            return la&&std::round(filled[a.second]*20.0)<std::round(filled[b.second]*20.0);});
        // Ask for room to spread first, then settle for less.
        bool hung=false;
        for(const double grow:{1.2,1.1,1.0}) for(const auto&b:best){
            if(hung) break;
            const auto&arc=arcs[b.second].second; const int pc=piece[rim[arc[0]].second];
            // Rough layout, triangle by triangle outwards from the arc.
            std::map<int,P2> at2;
            for(int x:arc) for(int v:{rim[x].first.a,rim[x].first.b}) at2[v]=flat[rim[x].second][v];
            std::vector<int> todo; for(int q:cl) for(int i:pf[q]) todo.push_back(i);
            std::vector<std::array<double,6>> tri; bool moved=true;
            while(moved&&!todo.empty()){
                moved=false;
                for(size_t n=0;n<todo.size();++n){
                    const auto&f=m.faces[comp[todo[n]]]; int k=0;
                    while(k<3&&!(at2.count(f.c[k].v)&&at2.count(f.c[(k+1)%3].v))) ++k;
                    if(k==3) continue;
                    const int a=f.c[k].v,bv=f.c[(k+1)%3].v,c=f.c[(k+2)%3].v;
                    if(!at2.count(c)){
                        const Vec3 d=m.vertices[bv-1]-m.vertices[a-1],w=m.vertices[c-1]-m.vertices[a-1];
                        const double L=len(d),x=dot(w,d)/L,h=len(cross(w,d))/L; const P2 A=at2[a],B=at2[bv];
                        const double M=std::max(1e-12,std::hypot(B.first-A.first,B.second-A.second)),ux=(B.first-A.first)/M,uy=(B.second-A.second)/M;
                        at2[c]={A.first+ux*x-uy*h,A.second+uy*x+ux*h};
                    }
                    std::array<double,6> r; for(int z=0;z<3;++z){r[2*z]=at2[f.c[z].v].first;r[2*z+1]=at2[f.c[z].v].second;}
                    tri.push_back(r); todo.erase(todo.begin()+(long)n); moved=true; break;
                }
            }
            // The walk above leaves the far tip distorted; even out edge lengths
            // with the attached arc held still.
            std::set<int> held; for(int x:arc){held.insert(rim[x].first.a);held.insert(rim[x].first.b);}
            std::set<EdgeKey> sides;
            for(int q:cl) for(int i:pf[q]) for(int z=0;z<3;++z) sides.insert(EdgeKey(m.faces[comp[i]].c[z].v,m.faces[comp[i]].c[(z+1)%3].v));
            for(int pass=0;pass<200;++pass) for(const auto&e:sides){
                P2&a=at2[e.a],&b=at2[e.b]; const double wa=held.count(e.a)?0.0:1.0,wb=held.count(e.b)?0.0:1.0;
                const double dx=b.first-a.first,dy=b.second-a.second,d=std::hypot(dx,dy);
                if(wa+wb<=0.0||d<=1e-12) continue;
                const double g=0.5*(d-len(m.vertices[e.b-1]-m.vertices[e.a-1]))/(d*(wa+wb));
                a.first+=wa*g*dx;a.second+=wa*g*dy;b.first-=wb*g*dx;b.second-=wb*g*dy;
            }
            tri.clear();
            for(int q:cl) for(int i:pf[q]){std::array<double,6> r;
                for(int z=0;z<3;++z){const P2&w=at2[m.faces[comp[i]].c[z].v];r[2*z]=w.first;r[2*z+1]=w.second;} tri.push_back(r);}
            auto wide=tri; const P2 A=at2[rim[arc[0]].first.a];
            for(auto&x:wide) for(int z=0;z<3;++z){x[2*z]=A.first+grow*(x[2*z]-A.first);x[2*z+1]=A.second+grow*(x[2*z+1]-A.second);}
            double area=0.0,hit=0.0;
            for(const auto&x:wide){area+=0.5*std::abs((x[2]-x[0])*(x[5]-x[1])-(x[4]-x[0])*(x[3]-x[1]));
                for(const auto&y:laid[pc]) hit+=layoutOverlap(x,y);}
            if(hit>(grow>1.0?0.001:0.01)*area) continue;
            for(int x:arc) result.erase(rim[x].first);
            laid[pc].insert(laid[pc].end(),tri.begin(),tri.end());
            hung=true;
        }
    }
    for(const auto&e:result) if(t.edges.at(e).triangulationDiagonal) return false;
    cuts.swap(result);
    diag("extruded-blocks: "+std::to_string(loopCount)+" foot/rim loop(s), "+std::to_string(np)+" flat faces, "+std::to_string(pieces)+" piece(s)");
    return true;
}

// A straight round wall closed by a bulging cap at each end: OilTank, Capsule,
// Spindle. Always the two rims and one straight line, however tall the caps are,
// with or without a blended rim, and turned any way. The shape is read ring by ring
// from pole to pole, so no crease angle can switch the layout.
static bool tryCappedTank(const ObjMesh&m,const MeshTopo&t,const std::vector<int>&comp,std::set<EdgeKey>&cuts){
    if(comp.size()<20) return false;
    std::map<int,std::set<int>> next;
    for(int f:comp) for(int k=0;k<3;++k){
        const int a=m.faces[f].c[k].v,b=m.faces[f].c[(k+1)%3].v;
        const auto&e=t.edges.at(EdgeKey(a,b));
        if(e.faces.size()!=2) return false;
        if(!e.triangulationDiagonal){next[a].insert(b);next[b].insert(a);}
    }
    // The poles carry one edge per side; nothing else carries as many.
    size_t sides=0; std::vector<int> poles;
    for(const auto&x:next){
        if(x.second.size()>sides){sides=x.second.size();poles.clear();}
        if(x.second.size()==sides) poles.push_back(x.first);
    }
    if(poles.size()!=2||sides<5) return false;
    const Vec3 base=m.vertices[poles[0]-1],span=m.vertices[poles[1]-1]-base; const double height=len(span);
    if(!(height>0.0)) return false;
    const Vec3 axis=span/height;

    std::vector<std::vector<int>> rings{{poles[0]}};
    std::set<int> seen{poles[0]};
    std::vector<double> S{0.0},R{0.0}; double radius=0.0;
    while(rings.back()[0]!=poles[1]){
        std::vector<int> ring;
        for(int v:rings.back()) for(int o:next[v]) if(seen.insert(o).second) ring.push_back(o);
        if(ring.size()==1&&ring[0]==poles[1]){rings.push_back(ring);S.push_back(height);R.push_back(0.0);break;}
        if(ring.size()!=sides) return false;
        double ms=0.0,mr=0.0;
        for(int v:ring){const Vec3 d=m.vertices[v-1]-base;const double z=dot(d,axis);ms+=z;mr+=len(d-axis*z);}
        ms/=(double)sides;mr/=(double)sides;
        const double tol=2e-3*std::max(mr,height*0.01);
        for(int v:ring){const Vec3 d=m.vertices[v-1]-base;const double z=dot(d,axis);
            if(std::abs(z-ms)>tol||std::abs(len(d-axis*z)-mr)>tol) return false;}
        rings.push_back(ring);S.push_back(ms);R.push_back(mr);radius=std::max(radius,mr);
    }
    if(seen.size()!=next.size()) return false;
    const int last=(int)rings.size()-1;
    int lo=-1,hi=-1;
    for(int i=1;i<last;++i) if(R[i]>=radius*(1.0-1e-3)){if(lo<0)lo=i;hi=i;}
    // The last row of a blended rim is almost as wide as the wall, but still slopes.
    while(lo>=0&&lo<hi&&R[lo+1]-R[lo]>0.004*(S[lo+1]-S[lo])) ++lo;
    while(lo>=0&&lo<hi&&R[hi-1]-R[hi]>0.004*(S[hi]-S[hi-1])) --hi;
    if(lo<0||hi==lo||S[hi]-S[lo]<radius*0.02) return false;
    for(int i=lo;i<=hi;++i) if(R[i]<radius*(1.0-1e-3)) return false;
    // Each cap rises from the wall to its pole and never turns inward. A cap whose
    // middle is flat belongs to a rounded cylinder, which has its own rules.
    auto cap=[&](int pole,int rim){
        const int step=rim>pole?1:-1; double before=-1.0;
        for(int i=pole;i!=rim;i+=step){
            const double out=R[i+step]-R[i],up=(S[i+step]-S[i])*step;
            if(out<=0.0||up<-1e-4*radius) return false;
            const double slope=std::atan2(up,out);
            if(slope<before-0.02) return false;
            before=std::max(before,slope);
        }
        const int second=std::abs(rim-pole)>1?pole+2*step:rim;
        return std::abs(S[second]-S[pole])>1e-4*radius;
    };
    if(!cap(0,lo)||!cap(last,hi)) return false;

    std::set<EdgeKey> result;
    for(int i:{lo,hi}){
        const std::set<int> on(rings[i].begin(),rings[i].end()); size_t count=0;
        for(int v:rings[i]) for(int o:next[v]) if(v<o&&on.count(o)){result.insert(EdgeKey(v,o));++count;}
        if(count!=sides) return false;
    }
    // The line goes down the tank's first column. A shortest-path search would pick
    // among equal columns by rounding noise, so the line jumped with the cap height.
    int at=*std::min_element(rings[lo].begin(),rings[lo].end());
    for(int i=lo;i<hi;++i){
        int to=-1; double best=0.999;
        for(int o:next[at]){const double c=dot(norm(m.vertices[o-1]-m.vertices[at-1]),axis);if(c>best){best=c;to=o;}}
        if(to<0) return false;
        result.insert(EdgeKey(at,to));
        if(g_protectedEdges) g_protectedEdges->insert(EdgeKey(at,to));
        at=to;
    }
    cuts.swap(result);
    diag("capped tank: "+std::to_string(sides)+" sides, wall between rings "+std::to_string(lo)+" and "+std::to_string(hi)+" of "+std::to_string(last));
    return true;
}

static std::set<EdgeKey> planFeatureAware(const ObjMesh&m,const MeshTopo&t,const std::vector<int>&comp,const Profile&p){
    std::set<EdgeKey> structured;
    std::set<EdgeKey> protectedEdges;
    g_protectedEdges=&protectedEdges;
    const bool genusOne=componentEulerGenusOne(m,t,comp);
    const double sharpFrac=componentSharpLengthFraction(t,comp,35.0);

    // V2.5 strategy: geometry-aware when confidence is high, topology-aware otherwise.
    // Round axial parts are handled first; a smooth torus uses its two fundamental cycles;
    // hard-surface objects use the generic patch adjacency spanning-tree net. Primitive names
    // are never required, so converted Editable Poly objects still receive the same treatment.
    bool matched=false;
    std::string path="legacy-feature-aware";
    // First of all: a block on a box face is also a stack of parallel rings, which
    // others read as a tube or a shaft, and a rounded box ignores what stands on it.
    // Before even that: a lid with a hair-thin groove keeps the groove.
    // An exact rounded box cannot be anything else, whatever its segments.
    if(g_roundedBoxSeams && (matched=ruvTryExactRoundedBox(m,t,comp,structured))) path="rounded-box-region-net";
    if(!matched && (matched=tryCappedTank(m,t,comp,structured))) path="capped-tank";
    if(!matched && (matched=tryLiddedWall(m,t,comp,structured,true))) path="lidded-wall";
    if(!matched && (matched=tryRibbedPanels(m,t,comp,structured,true))) path="ribbed-panels";
    if(!matched && (matched=tryExtrudedBlocks(m,t,comp,structured,true))) path="extruded-blocks";
    // Stage 3: only a strongly recognized six-core rounded box may take the
    // segment-independent region path; all other primitives remain on the
    // verified legacy routing.
    if(!matched && g_roundedBoxSeams && (matched=ruvTryRoundedBoxSeams(m,t,comp,structured))) {
        path="rounded-box-region-net";
    }
    // No sharpFrac gate here: tryAxialStandardAssist already validates that it found
    // genuinely round, co-axial, well-separated stations. The old gate (sharpFrac>0.10)
    // rejected ordinary cylinders, whose cap creases are a small share of total edge
    // length, and pushed them into the patch-net path which under-cut them.
    // A thin plate, before the box rule: its narrow edges would make long thin arms.
    if(!matched && (matched=tryThinPlate(m,t,comp,p,structured))) path="thin-plate";
    if(!matched && (matched=tryRibbedPanels(m,t,comp,structured,false))) path="ribbed-panels";
    // A plain box, chamfered or not, in one connected net.
    if(!matched && looksLikeBox(t,comp) && (matched=tryExtrudedBlocks(m,t,comp,structured,false,true))) path="flat-net";
    // Before the spline planner, which reads a stepped shaft as a bent tube.
    if(!matched && (matched=tryLathedSections(m,t,comp,structured))) path="lathed";
    // Before the axial planner: a spline with one corner still offers it two round
    // stations, and it then cuts the wall as if the tube were straight.
    if(!matched && (matched=trySweptTubeCaps(m,t,comp,structured,true))) path="swept-tube";
    if(!matched && (matched=tryAxialStandardAssist(m,t,comp,p,structured))) path="axial";
    if(!matched && (matched=tryLiddedWall(m,t,comp,structured,false))) path="lidded-wall";
    if(!matched && genusOne && (matched=tryTorusIdealAssist(m,t,comp,structured))) path="torus";
    if(!matched && (matched=trySmoothOpenRotationalAssist(m,t,comp,p,structured))) path="smooth-open-rotational";
    // Hard-surface recognition precedes the generic smooth genus-0 meridian so rounded
    // boxes are not mistaken for spheres merely because they have no sharp creases.
    if(!matched && (matched=tryExtrudedBlocks(m,t,comp,structured,false))) path="extruded-blocks";
    // Any other flat-sided body: the same layout.
    if(!matched && (matched=tryExtrudedBlocks(m,t,comp,structured,false,true))) path="flat-net";
    if(!matched && (matched=tryHardSurfaceIdealNet(m,t,comp,p,structured))) path="hard-surface-net";
    if(!matched && (matched=trySweptTubeCaps(m,t,comp,structured,false))) path="swept-tube";
    if(!matched && (matched=trySphereMeridian(m,t,comp,structured))) path="sphere-meridian";
    diag("component faces="+std::to_string(comp.size())+
         " sharpFrac="+std::to_string(sharpFrac)+
         " genus1="+std::to_string((int)genusOne)+
         " path="+path+
         " rawCuts="+std::to_string(structured.size()));

    std::unordered_set<int> cf(comp.begin(),comp.end());
    // The two halves of a warped polygon are not separate faces. Drop such cuts
    // before the topology repair, which then works from edges that really exist.
    auto dropDiagonals=[&](std::set<EdgeKey>&c){
        for(auto it=c.begin();it!=c.end();){auto ei=t.edges.find(*it);
            if(ei!=t.edges.end()&&ei->second.triangulationDiagonal) it=c.erase(it); else ++it;}};
    if(matched){
        dropDiagonals(structured);
        // Its pieces lie flat exactly, so holes in them are allowed.
        if(RUV_DISK_REPAIR_ALL && path!="extruded-blocks" && path!="flat-net" && path!="thin-plate") enforceDiskRegions(m,t,cf,structured);
        // Relief slits would add branches to a swept tube's single seam line.
        if(path!="rounded-box-region-net" && path!="capped-tank" && path!="swept-tube" && path!="extruded-blocks" && path!="flat-net" && path!="thin-plate" && path!="lathed" && path!="lidded-wall" && path!="ribbed-panels"){
            relieveInteriorCurvature(m,t,cf,structured);
            relieveClosedBags(m,t,cf,structured);
        }
        for(auto it=structured.begin();it!=structured.end();){auto ei=t.edges.find(*it);if(ei!=t.edges.end()&&ei->second.openBoundary)it=structured.erase(it);else ++it;}
        dropDiagonals(structured);
        g_protectedEdges=nullptr;
        return structured;
    }
    // Nothing recognized this component, so the fallback's cuts carry no topology
    // guarantee at all. Repair it here, where there is no verified layout to damage.
    auto legacy=planFeatureAwareLegacy(m,t,comp,p);
    dropDiagonals(legacy);
    // Rough, irregular surfaces (rocks, scans, sculpts) have hard edges everywhere,
    // and cutting those shreds the model. Open such a part as a whole instead.
    const size_t patches=faceRegionsAfterCuts(m,t,cf,legacy).size();
    double cutLength=0.0,area=0.0; for(const auto&e:legacy) cutLength+=t.edges.at(e).length; for(int f:comp) area+=t.faceArea[f];
    const size_t scraps=edgeConnectedComponents(legacy).size();      // cuts that separate nothing
    if((patches>8&&(comp.size()<patches*60||cutLength>20.0*std::sqrt(area)))||scraps>patches+6){
        diag("irregular surface: "+std::to_string(patches)+" patches, opened with the shortest cuts");
        legacy.clear(); openRegionShortest(m,t,comp,legacy);
    }else{
        enforceDiskRegions(m,t,cf,legacy);
        relieveInteriorCurvature(m,t,cf,legacy);
        relieveClosedBags(m,t,cf,legacy);
    }
    for(auto it=legacy.begin();it!=legacy.end();){auto ei=t.edges.find(*it);if(ei!=t.edges.end()&&ei->second.openBoundary)it=legacy.erase(it);else ++it;}
    dropDiagonals(legacy);
    g_protectedEdges=nullptr;
    return legacy;
}

int main(int argc,char**argv){
    std::vector<std::string> positional;
    bool diagnoseSurfaces=false,safeMode=false;
    for(int i=1;i<argc;i++){
        const std::string a=argv[i];
        if(a=="--version"){
            std::cout<<"RotateUV_AutoSeam "<<RUV_AUTOSEAM_VERSION<<"\n";
            return 0;
        }
        if(a=="--diagnose-surfaces"){ diagnoseSurfaces=true; continue; }
        if(a=="--no-curvature-relief"){ g_curvatureRelief=false; continue; }
        if(a=="--no-bag-relief"){ g_bagRelief=false; continue; }
        if(a=="--no-rounded-box-seams"){ g_roundedBoxSeams=false; continue; }
        if(a=="--stage32-feature-net"){
            std::cerr<<"Unsupported: asymmetric experimental Stage 3.2 four-chart routing was retired.\n";
            return 2;
        }
        if(a=="--stage32-baseline")continue; // compatibility with existing A/B commands
        if(a=="--safe"){ safeMode=true; continue; }   // second try after a crash
        if(a=="--verbose"){
            g_verbose=true;
            continue;
        }
        positional.push_back(a);
    }
    if(positional.size()!=2){
        std::cerr<<"RotateUV Auto Seam V"<<RUV_AUTOSEAM_VERSION<<" - Professional Minimal Seams\n"
                   "Usage: RotateUV_AutoSeam.exe input.obj output.seams [--verbose] [--no-curvature-relief] [--no-bag-relief] [--no-rounded-box-seams] [--diagnose-surfaces] [--stage32-baseline]\n";
        return 2;
    }

    const fs::path inputPath=fs::absolute(positional[0]);
    const fs::path outputPath=fs::absolute(positional[1]);
    const Profile prof=professionalProfile();

    ObjMesh mesh;
    std::string err;
    if(!readTriObj(inputPath,mesh,err)){
        std::cerr<<err<<"\n";
        return 4;
    }

    MeshTopo topo=buildTopo(mesh);
    auto comps=faceComponents(mesh);
    std::set<EdgeKey>allCuts; int weak=0;
    for(size_t ci=0;ci<comps.size();++ci){
        auto&c=comps[ci];
        if(diagnoseSurfaces) ruvPrintSurfaceReport(ruvRecognizeSurfaces(mesh,topo,c),ci);
        // A part no planner can handle still gets a plain layout: cut at its hard
        // edges, and opened until every piece can lie flat.
        std::set<EdgeKey> s;
        const std::unordered_set<int> cf(c.begin(),c.end());
        for(int attempt=safeMode?1:0;attempt<3;++attempt){
            try{
                s.clear();
                if(attempt==0) s=planFeatureAware(mesh,topo,c,prof);
                else{
                    g_protectedEdges=nullptr;
                    for(const auto&kv:topo.edges){const auto&e=kv.second;
                        if(e.faces.size()==2&&cf.count(e.faces[0])&&!e.triangulationDiagonal&&e.dihedralDeg>50.0) s.insert(e.key);}
                    if(attempt==1) enforceDiskRegions(mesh,topo,cf,s);
                }
                break;
            }catch(const std::exception&e){
                ++weak; std::cerr<<"Part "<<ci+1<<": simpler plan used ("<<e.what()<<")\n";
            }
        }
        allCuts.insert(s.begin(),s.end());
    }
    // Never emit an edge that is not on one of the caller's polygons.
    for(auto it=allCuts.begin();it!=allCuts.end();)
        if(it->a==it->b||!mesh.sourceEdges.count(std::make_pair(it->a,it->b))) it=allCuts.erase(it); else ++it;

    std::ofstream out(outputPath);
    if(!out){
        std::cerr<<"Cannot create seam output file.\n";
        return 6;
    }
    out<<"RUVSEAM 1\n";
    out<<"COMPONENTS "<<comps.size()<<"\n";
    out<<"FAILED_COMPONENTS "<<weak<<"\n";
    out<<"UNMATCHED_TRIANGLES 0\n";
    out<<"POLICY PROFESSIONAL_MINIMAL_SEAMS\n";
    out<<"SEAMS "<<allCuts.size()<<"\n";
    for(auto&e:allCuts) out<<"SEAM "<<e.a<<" "<<e.b<<"\n";
    out<<"END\n";
    out.close();

    std::cout<<"RotateUV Auto Seam V"<<RUV_AUTOSEAM_VERSION
             <<": "<<allCuts.size()<<" seam edges | "<<prof.name
             <<" | components="<<comps.size()<<"\n";
    return 0;
}
