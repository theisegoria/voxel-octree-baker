#include "../../Runtime/svo.hpp"
#include <fstream>
#include <iostream>
#include <iterator>
#include <vector>

// Run on Examples/Cube.obj baked at 2 cm after cutting a 20 cm sphere at its centre.
int main(int argc, char** argv) {
    if (argc != 2) return 2;
    std::ifstream input(argv[1],std::ios::binary);
    std::vector<std::uint8_t> bytes(std::istreambuf_iterator<char>(input),{});
    svo::tree tree(bytes);
    if (std::abs(tree.cell()-0.02f)>1e-7f) return 2;
    svo::point center{};
    for (int k=0;k<3;++k) center[k]=(0.5f-tree.origin()[k])/tree.cell();
    float worst=0;
    constexpr int count=100000;
    for (int i=0;i<count;++i) {
        const double y=1-2*(i+0.5)/count;
        const double radius=std::sqrt(1-y*y);
        const double angle=2.39996322972865332*i;
        svo::point d{float(radius*std::cos(angle)),float(y),float(radius*std::sin(angle))};
        const auto hit=tree.cast(center,d);
        if (!hit || !std::isfinite(hit->distance)) return 1;
        worst=std::max(worst,std::abs(hit->distance*tree.cell()-0.2f));
    }
    std::cout<<count<<" cavity rays, maximum absolute error "<<worst<<" m\n";
    return worst<=std::sqrt(3.f)*tree.cell() ? 0 : 1;
}
