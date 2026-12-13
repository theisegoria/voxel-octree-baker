#include "../../Runtime/svo_refine.hpp"
#include <fstream>
#include <iostream>
#include <iterator>
#include <vector>

using point=svo::double_point;
using bytes=std::vector<std::uint8_t>;
static bytes read(const char* path) {
    std::ifstream f(path,std::ios::binary);
    if (!f) throw std::runtime_error("missing input");
    return {std::istreambuf_iterator<char>(f),{}};
}

// Analytic intersection with the three bounded planes in Grazing.obj.
// No voxel traversal, triangle test or access to the index.
static double analytic(point p,point d) {
    const double norm=std::hypot(d[0],d[1],d[2]);
    double t=std::numeric_limits<double>::infinity();
    if (d[2]!=0) {
        for (double z:{0.,8.}) {
            double u=(z-p[2])/d[2], x=p[0]+u*d[0], y=p[1]+u*d[1];
            if (u>=0 && x>=0 && x<=(z?1.:.5) && y>=0 && y<=1) t=std::min(u,t);
        }
    }
    const double denom=d[2]-96*d[1];
    if (denom!=0) {
        double u=(96*p[1]-p[2]-23)/denom, x=p[0]+u*d[0], z=p[2]+u*d[2];
        if (u>=0 && x>=.5 && x<=1 && z>=1 && z<=7) t=std::min(u,t);
    }
    return t*norm;
}

static int grazing(const svo::refined_tree& scene) {
    std::uint32_t state=0x2b6ef13u;
    auto random=[&]() {state=1664525u*state+1013904223u;return (state+.5)/4294967296.;};
    int matched=0, misses=0, extra=0, wrong=0, broadExtra=0;
    double maxError=0;
    constexpr int count=100000;
    for (int i=0;i<count;++i) {
        point p{random()*1.5-.25,random()*1.5-.25,-1},d{0,0,1};
        switch (i%5) {
        case 1: p[2]=9; d={.2*random()-.1,.03*random()-.015,-1};break;
        case 2: p[2]=random()*8; d={random()-.5,random()-.5,random()-.5};break;
        case 3: p[0]=.5+random()*.5;p[1]=.25-2./96+(random()-.5)*1.e-6;
                d={0,1./96+(random()-.5)*1.e-6,1};break;
        case 4: p[0]=.5+(random()-.5)*1.e-7;d[2]=.1+100*random();break;
        default: break;
        }
        const auto expected=analytic(p,d);
        const auto result=scene.cast(p,d);
        if (!std::isfinite(expected)) {
            if (result) ++extra;
            svo::point origin{},direction{};
            for (int k=0;k<3;++k) {
                origin[k]=float((p[k]-scene.voxels().origin()[k])/scene.voxels().cell());
                direction[k]=float(d[k]);
            }
            if (scene.voxels().cast(origin,direction)) ++broadExtra;
        } else if (!result) ++misses;
        else {
            ++matched;
            const auto error=std::abs(result->distance_m-expected);
            if (error>1.e-7) ++wrong;
            maxError=std::max(maxError,error);
        }
    }
    std::cout<<"Grazing: "<<count<<" rays, "<<matched<<" matched, "<<broadExtra
             <<" conservative extras, "<<misses<<" refined misses, "<<extra
             <<" refined extras, "<<wrong<<" over 1e-7 m, max "<<maxError<<" m\n";
    if (misses || extra || wrong || matched<40000 || !broadExtra) return 1;
    if (scene.cast({0,0,0},{0,0,0}) || scene.cast({NAN,0,1},{0,0,1})) return 1;
    return 0;
}

// Independent brute-force Möller–Trumbore intersections over every stored
// triangle. No leaf references, DDA, edge shear or projected depth raster.
static point minus(point a,point b) { return {a[0]-b[0],a[1]-b[1],a[2]-b[2]}; }
static point cross(point a,point b) {
    return {a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]};
}
static double dot(point a,point b) { return a[0]*b[0]+a[1]*b[1]+a[2]*b[2]; }
static int camera(const svo::refined_tree& scene,const bytes& source) {
    const auto& tree=scene.voxels();
    struct triangle { point a,u,v; };
    std::vector<triangle> faces;
    auto word=[&](std::size_t p) {
        return source[p]|(std::uint32_t(source[p+1])<<8)|(std::uint32_t(source[p+2])<<16)|
               (std::uint32_t(source[p+3])<<24);
    };
    std::size_t start=source.size()-36*word(16);
    point low{1e30,1e30,1e30},high{-1e30,-1e30,-1e30};
    auto vertex=[&](std::size_t at) {
        point v{};
        for (int k=0;k<3;++k) {
            v[k]=double(std::bit_cast<float>(word(at+4*k)))*tree.cell()+tree.origin()[k];
            low[k]=std::min(low[k],v[k]);high[k]=std::max(high[k],v[k]);
        }
        return v;
    };
    for (auto i=start;i<source.size();i+=36) {
        point a=vertex(i),b=vertex(i+12),c=vertex(i+24);
        faces.push_back({a,minus(b,a),minus(c,a)});
    }
    std::uint32_t state=0x71c54a3u;
    auto random=[&]() {state=1664525u*state+1013904223u;return (state+.5)/4294967296.;};
    auto sample=[&](int k) {return low[k]+random()*(high[k]-low[k]);};
    int missed=0,extra=0,broadMissed=0,broadExtra=0,matched=0;
    std::vector<double> errors,baseline;
    constexpr int count=1024;
    for (int i=0;i<count;++i) {
        const bool reverse=i%2;
        const double gap=std::array{10.,50.,150.,400.}[(i/2)%4];
        const point origin{sample(0),sample(1),reverse?high[2]+gap:low[2]-gap};
        auto d=minus(point{sample(0),sample(1),sample(2)},origin);
        const double length=std::sqrt(dot(d,d));
        for (auto& x:d) x/=length;
        double nearest=std::numeric_limits<double>::infinity();
        for (auto& f:faces) {
            auto h=cross(d,f.v);
            auto det=dot(f.u,h);
            if (!det) continue;
            auto s=minus(origin,f.a);
            double u=dot(s,h)/det;
            if (u<0 || u>1) continue;
            auto q=cross(s,f.u);
            const double v=dot(d,q)/det;
            if (v<0 || u+v>1) continue;
            const double t=dot(f.v,q)/det;
            if (t>=0) nearest=std::min(nearest,t);
        }
        const bool expected=std::isfinite(nearest);
        svo::point p{},dir{};
        for (int k=0;k<3;++k) {
            p[k]=float((origin[k]-tree.origin()[k])/tree.cell());
            dir[k]=float(d[k]);
        }
        auto coarse=tree.cast(p,dir);
        if (coarse && expected) baseline.push_back(std::abs(coarse->distance*tree.cell()-nearest));
        else if (coarse) ++broadExtra;
        else if (expected) ++broadMissed;
        auto hit=scene.cast(origin,d);
        if (hit && expected) { ++matched;errors.push_back(std::abs(hit->distance_m-nearest)); }
        else if (hit) ++extra;
        else if (expected) ++missed;
    }
    if (errors.empty() || baseline.empty()) return 1;
    std::sort(errors.begin(),errors.end());
    std::sort(baseline.begin(),baseline.end());
    std::cout<<"Oblique: "<<count<<" rays, "<<faces.size()<<" triangles, "<<matched
             <<" refined matches, "<<missed<<" misses, "<<extra<<" extra, p95 "
             <<errors[std::size_t((errors.size()-1)*.95)]<<" m, max "<<errors.back()
             <<" m. Conservative: "<<broadMissed<<" misses, "<<broadExtra<<" extra, p95 "
             <<baseline[std::size_t((baseline.size()-1)*.95)]<<" m\n";
    return (missed || extra || errors.back()>1.e-7)?1:0;
}

static int raster(const svo::refined_tree& scene,int n) {
    const auto& tree=scene.voxels();
    const auto base=tree.origin();
    std::size_t broad=0, precise=0, onlyPrecise=0;
    std::vector<double> early;
    double sum=0;
    for (int y=0;y<n;++y) for (int x=0;x<n;++x) {
        const double step=double(tree.side())/n;
        point p{(x+.5)*step,(y+.5)*step,-1};
        auto coarse=tree.cast({float(p[0]),float(p[1]),-1},{0,0,1});
        if (coarse) ++broad;
        for (int k=0;k<3;++k) p[k]=p[k]*tree.cell()+base[k];
        if (auto hit=scene.cast(p,{0,0,1})) {
            ++precise;sum+=hit->distance_m;
            if (!coarse) ++onlyPrecise;
            else early.push_back(std::abs(hit->distance_m-coarse->distance*tree.cell()));
        }
    }
    std::sort(early.begin(),early.end());
    std::cout.precision(14);
    std::cout<<"Raster: "<<n*n<<" rays, "<<broad<<" conservative, "<<precise<<" refined, "
             <<onlyPrecise<<" refined-only, sum "<<sum<<" m";
    if (!early.empty()) std::cout<<", p95 change "<<early[std::size_t((early.size()-1)*.95)]<<" m";
    std::cout<<"\n";
    return onlyPrecise ? 1:0;
}

int main(int argc,char** argv) {
    if (argc!=4) { std::cerr<<"usage: refine Scene.svo Scene.svorefine grazing|camera|width\n";return 2; }
    try {
        auto raw=read(argv[1]), index=read(argv[2]);
        const svo::refined_tree scene(raw,index);
        if (std::string(argv[3])=="camera") return camera(scene,index);
        if (std::string(argv[3])!="grazing") {
            const int width=std::stoi(argv[3]);
            return width>=8 && width<=512 ? raster(scene,width):2;
        }
        if (grazing(scene)) return 1;
        auto damaged=index;
        damaged.back()^=1;
        try { svo::refined_tree rejected(raw,damaged);return 1; } catch(const std::invalid_argument&) {}
        auto wrong=raw;
        wrong.back()^=1;
        try { svo::refined_tree rejected(wrong,index);return 1; } catch(const std::invalid_argument&) {}
        return 0;
    } catch(const std::exception& e) { std::cerr<<e.what()<<"\n"; return 2; }
}
