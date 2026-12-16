// Compare a cropped SVOB snapshot with the original Terrain Studio arrays.
// Arguments: map.terrain file.svo source_width x z width cell_cm [dig_x dig_z dig_cm]
#include "../../Runtime/svo.hpp"
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <string>
#include <vector>

namespace {
using bytes = std::vector<std::uint8_t>;

void require(bool ok, const char* reason) {
    if (!ok) throw std::runtime_error(reason);
}

bytes read(const std::filesystem::path& file) {
    std::ifstream input(file, std::ios::binary);
    require(input.good(), "missing file");
    return {std::istreambuf_iterator<char>(input), std::istreambuf_iterator<char>()};
}

int centimetres(const bytes& raster, std::size_t i) {
    return raster.at(i*2) + 256 * raster.at(i*2+1);
}
} // namespace

int main(int argc, char** argv) try {
    require(argc == 8 || argc == 11, "expected source, snapshot, source width, X, Z, width, cell cm and optional dig");
    const std::filesystem::path root = argv[1];
    const auto image = read(argv[2]);
    const svo::tree tree(image);
    const int n = std::stoi(argv[3]), x0 = std::stoi(argv[4]), z0 = std::stoi(argv[5]);
    const int width = std::stoi(argv[6]), cell = std::stoi(argv[7]);
    require(n >= 2 && n <= 4097 && width > 0 && width <= n && x0 >= 0 && z0 >= 0 &&
            x0 <= n-width && z0 <= n-width && cell > 0 && 100%cell == 0, "invalid region");
    const int sub = 100/cell;
    require(width * sub <= tree.side() && tree.cell() == 1.f/sub, "wrong cell size");
    require(tree.origin() == svo::point{float(x0)-0.5f,0,float(z0)-0.5f}, "wrong world origin");
    const auto height = read(root/"height.u16"), rock = read(root/"bedrock.u16"),
               soil = read(root/"soil.u16"), sediment = read(root/"sediment.u16"),
               protection = read(root/"protected.u8");
    const int cutX = argc == 11 ? std::stoi(argv[8]) : -1;
    const int cutZ = argc == 11 ? std::stoi(argv[9]) : -1;
    const int cutCM = argc == 11 ? std::stoi(argv[10]) : 0;
    require(argc != 11 || (cutX >= x0 && cutX < x0+width && cutZ >= z0 && cutZ < z0+width &&
            cutCM > 0 && cutCM <= 65535), "invalid source dig");
    constexpr std::uint8_t layers[][4] = {{93,98,106,220},{136,99,68,196},{223,179,119,181}};
    int worst = 0;
    std::uint64_t occupied = 0;
    for (int z = 0; z < width*sub; ++z) for (int x = 0; x < width*sub; ++x) {
        const int sx = x0 + x/sub, sz = z0 + z/sub;
        const auto i = std::size_t(sz)*n + sx;
        const int bed = centimetres(rock,i), earth = bed + centimetres(soil,i);
        int ground = centimetres(height,i);
        require(earth + centimetres(sediment,i) == ground, "invalid source strata");
        if (sx == cutX && sz == cutZ) {
            require(!protection.at(i), "dig touched a protected column");
            ground = std::max(0,ground-cutCM);
        }
        // Count centres under the residual ground. Include exact ties in the lower layer.
        int y = 0;
        for (; (2*y+1)*cell <= 2*ground; ++y) {
            const auto id = tree.lookup({x,y,z});
            require(id.has_value(), "missing solid cell");
            const int centre = (2*y+1)*cell;
            const auto& expected = layers[centre <= 2*bed ? 0 : centre <= 2*earth ? 1 : 2];
            const auto attribute = tree.attribute(*id);
            require(std::equal(std::begin(expected), std::end(expected), attribute.begin()), "wrong stratum");
            ++occupied;
        }
        require(!tree.lookup({x,y,z}), "cell above surface");
        worst = std::max(worst,std::abs(y*cell-ground));
    }
    require(tree.count() == occupied && worst*2 <= cell, "unexpected cells or height error");
    std::cout << width*width << " source columns, " << occupied << " occupied cells, "
              << worst << " cm maximum height error\n";
    return 0;
} catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
}
