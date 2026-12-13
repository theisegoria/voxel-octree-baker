#include "../../Runtime/svo.hpp"
#include <fstream>
#include <iostream>
#include <iterator>
#include <vector>

static std::vector<std::uint8_t> read_file(const char* path) {
    std::ifstream input(path,std::ios::binary);
    return std::vector<std::uint8_t>(std::istreambuf_iterator<char>(input),{});
}

// Analytic ray exit from the midpoint of a capsule. Axis (.8,.6,0).
// The side has constant radius. Outside the finite cylinder solve the
// ray-sphere equation for the forward end cap. Half-length zero is a sphere.
static double distance(double cosine, double half_length, double radius) {
    const double transverse = std::sqrt(std::max(0.,1-cosine*cosine));
    if (radius*cosine <= half_length*transverse) return radius/transverse;
    return half_length*cosine + std::sqrt(radius*radius-half_length*half_length*transverse*transverse);
}

static bool rays(const char* path, double half_length) {
    const auto data=read_file(path);
    const svo::tree tree(data);
    if (std::abs(tree.cell()-0.02f)>1e-7f) return false;
    svo::point center{};
    for (int k=0;k<3;++k) center[k]=(0.5f-tree.origin()[k])/tree.cell();
    const double diagonal=std::sqrt(3.)*tree.cell();
    double worst=0, total=0;
    int beyond=0;
    constexpr int count=100000;
    for (int i=0;i<count;++i) {
        const double y=1-2*(i+0.5)/count, radius=std::sqrt(1-y*y), angle=2.39996322972865332*i;
        const svo::point d{float(radius*std::cos(angle)),float(y),float(radius*std::sin(angle))};
        const auto hit=tree.cast(center,d);
        if (!hit || !std::isfinite(hit->distance)) return false;
        const double c=std::abs(0.8*d[0]+0.6*d[1]);
        const double exact=distance(c,half_length,0.2);
        const double measured=hit->distance*tree.cell();
        // Every carved box intersects the shape. Its farthest point can
        // lie at most one diagonal from it, in Euclidean distance.
        if (measured+1e-5<exact || measured>distance(c,half_length,0.2+diagonal)+1e-5) return false;
        const double error=std::abs(measured-exact);
        worst=std::max(worst,error);
        total+=error;
        if (error>diagonal) ++beyond;
    }
    std::cout<<(half_length?"Capsule":"Sphere")<<": "<<count<<" cavity rays, mean "<<total/count
             <<" m, maximum "<<worst<<" m, over one radial diagonal "<<beyond<<"\n";
    return half_length>0 || !beyond;
}

static bool paint(const char* path, const char* painted) {
    const auto before=read_file(path), after=read_file(painted);
    const svo::tree a(before), b(after);
    if (a.count()!=b.count() || before.size()!=after.size()) return false;
    unsigned changed=0;
    for (std::uint32_t i=0;i<a.count();++i) {
        const auto x=a.attribute(i), y=b.attribute(i);
        if (!std::equal(x.begin()+4,x.end(),y.begin()+4)) return false;
        if (std::equal(x.begin(),x.begin()+4,y.begin())) continue;
        if (y[0]!=217 || y[1]!=209 || y[2]!=189 || y[3]!=32) return false;
        ++changed;
    }
    std::cout<<changed<<" of "<<a.count()<<" attributes changed, normals and final channels preserved\n";
    return changed>0 && changed<a.count();
}

int main(int argc,char** argv) {
    if (argc!=2 && argc!=5) return 2;
    if (!rays(argv[1],0)) return 1;
    if (argc==5 && (!rays(argv[2],0.1) || !paint(argv[3],argv[4]))) return 1;
    return 0;
}
