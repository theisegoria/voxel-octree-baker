#include "../../Runtime/svo_removed.hpp"
#include <fstream>
#include <iostream>
#include <iterator>
#include <vector>

using bytes=std::vector<std::uint8_t>;
static bytes read_file(const char* path) {
    std::ifstream file(path,std::ios::binary);
    if (!file) throw std::runtime_error("could not open input");
    return bytes(std::istreambuf_iterator<char>(file),{});
}

static void check(bool valid) {
    if (!valid) throw std::runtime_error("removed cell verification failed");
}

static void reject(const bytes& b) {
    try { (void)svo::removed_cells(b); }
    catch (const std::invalid_argument&) { return; }
    throw std::runtime_error("invalid PLY accepted");
}

// Use two SVOB v1 snapshots immediately before and after the selected cut.
int main(int argc,char** argv) try {
    if (argc!=4) {
        std::cerr<<"usage: removed before.svo after.svo cut.ply\n";
        return 2;
    }
    const auto a=read_file(argv[1]), b=read_file(argv[2]), c=read_file(argv[3]);
    const svo::tree before(a), after(b);
    const svo::removed_cells cloud(c);
    check(before.side()==after.side() && before.cell()==after.cell() && before.origin()==after.origin());
    check(cloud.cell()==before.cell() && before.count()==after.count()+cloud.count());
    for (int k=0; k<3; ++k) check(cloud.origin()[k]==before.origin()[k]);
    std::array<double,3> sum{};
    for (std::size_t i=0; i<cloud.count(); ++i) {
        const auto item=cloud.at(i);
        auto p=item.position();
        auto index=before.lookup(p);
        check(index.has_value() && !after.lookup(p));
        auto material=before.attribute(*index);
        for (int k=0; k<3; ++k) {
            check(material[k]==item.colour[k]);
            sum[k]+=item.centre[k];
        }
        check(material[3]==item.roughness);
    }
    bool past=false;
    try { (void)cloud.at(cloud.count()); } catch (const std::out_of_range&) { past=true; }
    check(past);
    auto bad=c;
    bad.resize(c.size()-1);
    reject(bad);
    bad=c; bad.push_back(0); reject(bad);
    bad=c; bad[0]='x'; reject(bad);
    if (cloud.count()) {
        bad=c; bad[c.size()-32]^=1; reject(bad);
        bad=c; bad.back()|=0x80; reject(bad);
    }
    if (cloud.count()>1) {
        bad=c;
        std::copy_n(c.end()-64,32,bad.end()-32);
        reject(bad);
    }
    std::cout<<"cut "<<cloud.sequence()<<", "<<cloud.count()<<" verified cells";
    if (cloud.count()) std::cout<<", centre "<<sum[0]/cloud.count()<<" "<<sum[1]/cloud.count()<<" "<<sum[2]/cloud.count()<<" m";
    std::cout<<"\n";
    return 0;
} catch (const std::exception& e) {
    std::cerr<<e.what()<<"\n";
    return 1;
}
