#include "../../Runtime/svo.hpp"
#include <fstream>
#include <iostream>
#include <iterator>
#include <random>
#include <vector>
#include <string_view>
// Independent reference for the eight-sample-per-axis octahedral brick fixture.
// Lattice samples are 4096*(|x-3.5|+|y-3.5|+|z-3.5|-3), clamped to the band.
static double field(svo::point d, double t) {
    double q[3]; int base[3];
    for(int k=0;k<3;++k) { q[k]=3.5+17.5*d[k]*t; if(q[k]<0 || q[k]>7) return 24576; base[k]=std::min(6,int(q[k])); }
    double result=0;
    for(int z=0;z<2;++z) for(int y=0;y<2;++y) for(int x=0;x<2;++x) {
        const int bit[3]={x,y,z}; double weight=1, value=-3;
        for(int k=0;k<3;++k) { double f=q[k]-base[k]; weight*=bit[k]?f:1-f; value+=std::abs(base[k]+bit[k]-3.5); }
        result+=weight*std::clamp(4096*value,-24576.,24576.);
    }
    return result;
}
int main(int argc,char** argv) {
    if (argc == 3 && std::string_view(argv[1]) == "--write-brick") {
        std::ofstream output(argv[2],std::ios::binary);
        for (int z=0; z<8; ++z) for (int y=0; y<8; ++y) for (int x=0; x<8; ++x) {
            const int value=2048*(std::abs(2*x-7)+std::abs(2*y-7)+std::abs(2*z-7)-6);
            const auto code=std::uint16_t(std::clamp(value,-24576,24576));
            output.put(char(code & 255)).put(char(code >> 8));
        }
        return output.flush() ? 0 : 1;
    }
    if(argc!=2) return 2;
    std::ifstream in(argv[1],std::ios::binary);
    const std::vector<std::uint8_t> bytes{std::istreambuf_iterator<char>(in),{}};
    const svo::tree tree(bytes);
    svo::point centre{}; for(int k=0;k<3;++k) centre[k]=(0.5f-tree.origin()[k])/tree.cell();
    std::mt19937 rng(20261219); double worst=0; int misses=0, beyond=0;
    for(int i=0;i<100000;++i) {
        const double y=1-2*(double(rng())/4294967296.), a=6.283185307179586*(double(rng())/4294967296.);
        const double r=std::sqrt(1-y*y); const svo::point d{float(r*std::cos(a)),float(y),float(r*std::sin(a))};
        // The chosen field is monotone along each outward ray. Trilinear
        // evaluation plus bisection gives the zero to substantially below 1 nm.
        double lo=0,hi=0.35;
        for(int j=0;j<50;++j) { const double mid=(lo+hi)*0.5; if(field(d,mid)<=0) lo=mid; else hi=mid; }
        const auto hit=tree.cast(centre,d);
        if(!hit || !std::isfinite(hit->distance)) { ++misses; continue; }
        const double error=std::abs(hit->distance*tree.cell()-(lo+hi)*0.5);
        worst=std::max(worst,error); if(error>std::sqrt(3.)*tree.cell()) ++beyond;
    }
    std::cout<<"Brick: seed 20261219, 100000 rays, misses "<<misses<<", beyond diagonal "<<beyond<<", max error "<<worst<<" m\n";
    return misses || beyond ? 1:0;
}
