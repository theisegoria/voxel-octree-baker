// Cross-check the actual sidecar against the Neural Light host on a small scene.
// clang++ -std=c++23 -O2 -Wall -Wextra -Werror Tests/Runtime/irradiance.cpp -o check
// ./check <export-folder> <field.nlight> [gain0 gain1 ...]
// ./check <export-folder> <field.nlight> --reference <samples.f32> [gain0 gain1 ...]
#include "../../Runtime/svo_irradiance.hpp"
#include "../../Sources/CNeuralLight/nlight_decoder.h"
#include <iostream>
#include <iomanip>
#include <iterator>
#include <string>

namespace {
using bytes = std::vector<std::uint8_t>;

bytes read(const std::filesystem::path& path) {
    std::ifstream input(path,std::ios::binary);
    if (!input) throw std::invalid_argument("unreadable file");
    return {std::istreambuf_iterator<char>(input),std::istreambuf_iterator<char>()};
}

void require(bool ok) {
    if (!ok) throw std::runtime_error("unexpected lighting result");
}

void reject(const bytes& scene, const bytes& side) {
    try { (void)svo::irradiance(scene,side); }
    catch (const std::invalid_argument&) { return; }
    throw std::runtime_error("accepted damaged lighting");
}

void put(bytes& side, std::size_t at, std::uint32_t word) {
    for (unsigned i = 0; i < 4; ++i) side.at(at+i) = std::uint8_t(word >> (8*i));
}

void repair_crc(bytes& side) {
    put(side,40,svo::chunk_stream::crc32(std::span(side).subspan(64)));
    put(side,60,svo::chunk_stream::crc32(std::span(side).first(60)));
}

void check_rejection(const bytes& scene, const bytes& side) {
    auto wrong = scene;
    wrong.back() ^= 1;
    reject(wrong,side);
    auto damaged = side;
    damaged.pop_back();
    reject(scene,damaged);
    damaged = side;
    damaged.back() ^= 1;
    reject(scene,damaged);
    damaged = side;
    damaged[36] ^= 1;
    reject(scene,damaged);
    for (auto bad : {0x7fc00000u,0x7f800000u,0xbf800000u}) {
        damaged = side;
        put(damaged,64,bad);
        repair_crc(damaged);
        reject(scene,damaged);
    }
    damaged = side;
    put(damaged,76,2);
    repair_crc(damaged);
    reject(scene,damaged);
    damaged = side;
    put(damaged,76,0);
    put(damaged,64,0x3f800000u);
    repair_crc(damaged);
    reject(scene,damaged);
}

svo::point normal(std::span<const std::uint8_t> attr) {
    float x = attr[4]/127.5f-1, y = attr[5]/127.5f-1;
    const float z = 1-std::abs(x)-std::abs(y);
    const float fold = std::max(0.f,-z);
    x -= std::copysign(fold,x);
    y -= std::copysign(fold,y);
    const float length = std::sqrt(x*x+y*y+z*z);
    return {x/length,y/length,z/length};
}

// Walk the tracer's withheld rows rather than scanning the voxel grid. Use
// the standalone C decoder and the exported files, independent of StudioKit.
void compare(const svo::tree& tree, const svo::irradiance& lighting, const bytes& field,
             const NLHeader& h, const bytes& rows, const std::vector<float>& gains) {
    const auto stride = 6 + h.layers * 3;
    require(h.version < 3 && rows.size() % (4 * stride) == 0);
    const auto count = rows.size() / (4 * stride);
    require(count >= 4 && count <= 65536);
    unsigned held = 0, matched = 0, disagreements = 0;
    double energy = 0, directError = 0, voxelError = 0;
    for (std::size_t i = 3; i < count; i += 7) {
        ++held;
        float row[6 + 3 * 32], rgb[3];
        std::memcpy(row, rows.data() + i * 4 * stride, 4 * stride);
        svo::coord cell;
        bool inside = true;
        for (unsigned k = 0; k < 3; ++k) {
            const double delta = double(h.origin[k]) - tree.origin()[k];
            const double q = (delta + double(row[k]) * h.extent) / tree.cell();
            if (!(q >= 0 && q < tree.side())) { inside = false; break; }
            cell[k] = int(std::floor(q));
        }
        if (!inside) continue;
        const auto id = tree.lookup(cell);
        if (!id) continue;
        const auto sample = lighting.lookup(*id);
        if (!sample) continue;
        ++matched;
        const auto n = normal(tree.attribute(*id));
        if (n[0]*row[3] + n[1]*row[4] + n[2]*row[5] < 0.95f) ++disagreements;
        nl_decode(field.data(), row, row+3, gains.data(), rgb);
        for (unsigned c = 0; c < 3; ++c) {
            double target = 0;
            for (unsigned j = 0; j < h.layers; ++j) target += double(gains[j]) * row[6+3*j+c];
            const double a = rgb[c] - target, b = (*sample)[c] - target;
            energy += target * target;
            directError += a * a;
            voxelError += b * b;
        }
    }
    require(matched && energy > 1e-12 && std::isfinite(directError + voxelError + energy));
    std::cout << held << ' ' << matched << ' ' << disagreements << ' ' << std::setprecision(15)
              << directError / energy << ' ' << voxelError / energy << '\n';
}
} // namespace

int main(int argc, char** argv) try {
    if (argc < 3) throw std::invalid_argument("expected an export folder, NLGT field and optional gains");
    const std::filesystem::path dir = argv[1];
    const auto scene = read(dir/"Scene.svo"), side = read(dir/"Scene.svolight");
    auto field = read(argv[2]);
    const svo::tree tree(scene);
    const svo::irradiance lighting(scene,side);
    require(nl_validate(field.data(),field.size()) && lighting.field_crc32() == svo::chunk_stream::crc32(field));
    NLHeader h;
    std::memcpy(&h,field.data(),sizeof h);
    require(lighting.field_version() == h.version && lighting.layers() == h.layers);
    // After validating the original bytes, use the host's world decoder in
    // a unit frame like the Neural Light training check. Keep the original
    // transform in h for mapping the grid and the held-out rows.
    NLHeader unit = h;
    unit.origin[0] = unit.origin[1] = unit.origin[2] = 0;
    unit.extent = 1;
    std::memcpy(field.data(),&unit,sizeof unit);
    std::vector<float> gains(h.layers,1.f);
    const bool reference = argc >= 5 && std::string(argv[3]) == "--reference";
    const int first = reference ? 5 : 3;
    if (argc > first) {
        require(argc-first == int(h.layers));
        for (unsigned k=0;k<h.layers;k++) {
            const std::string text(argv[first+k]);
            std::size_t end{};
            gains[k]=std::stof(text,&end);
            require(end == text.size() && std::isfinite(gains[k]) && gains[k]>=0 && gains[k]<=3);
        }
    }
    if (reference) {
        compare(tree, lighting, field, h, read(argv[4]), gains);
        return 0;
    }
    require(tree.side() <= 128);
    const auto origin = tree.origin();
    std::uint32_t seen = 0, sampled = 0;
    float worst = 0;
    for (int z=0;z<tree.side();z++) for (int y=0;y<tree.side();y++) for (int x=0;x<tree.side();x++) {
        const svo::coord cell{x,y,z};
        const auto id = tree.lookup(cell);
        if (!id) continue;
        ++seen;
        svo::point centre;
        bool inside = true;
        for (unsigned k=0;k<3;k++) {
            const double offset = (double(cell[k])+0.5)*tree.cell();
            const double local = (double(origin[k])-h.origin[k])+offset;
            centre[k] = static_cast<float>(local/h.extent);
            inside &= local >= 0 && centre[k] <= 1;
        }
        const auto sample = lighting.lookup(*id);
        require(sample.has_value() == inside);
        if (!sample) continue;
        ++sampled;
        const auto n = normal(tree.attribute(*id));
        float rgb[3];
        nl_decode(field.data(),centre.data(),n.data(),gains.data(),rgb);
        for (unsigned k=0;k<3;k++) {
            require(std::isfinite(rgb[k]));
            const float error = std::abs((*sample)[k]-rgb[k]);
            require(error <= 0.00001f*std::max(1.f,std::abs(rgb[k])));
            worst=std::max(worst,error);
        }
    }
    require(seen == tree.count() && sampled == lighting.sampled());
    require(!lighting.lookup(tree.count()) && !lighting.lookup(UINT32_MAX));
    check_rejection(scene,side);
    std::cout << "Examined " << seen << " cells, " << sampled << " covered, peak RGB error " << worst << '\n';
    return 0;
} catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
}
