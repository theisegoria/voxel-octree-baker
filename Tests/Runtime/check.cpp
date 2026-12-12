#include "../../Runtime/svo.hpp"
#include <fstream>
#include <iostream>
#include <iterator>
#include <vector>

int main(int argc, char** argv) {
    if (argc != 2) return 2;
    std::ifstream stream(argv[1], std::ios::binary);
    std::vector<std::uint8_t> data(std::istreambuf_iterator<char>(stream), {});
    const svo::tree tree(data);
    if (tree.side() > 256) return 2;
    std::uint32_t count = 0;
    for (int x = 0; x < tree.side(); ++x) {
        for (int y = 0; y < tree.side(); ++y) {
            int first = -1;
            for (int z = 0; z < tree.side(); ++z) {
                if (auto sample = tree.lookup({x,y,z})) {
                    if (tree.attribute(*sample).size() != 8) return 1;
                    if (first < 0) first = z;
                    ++count;
                }
            }
            const auto hit = tree.cast({x+0.5f,y+0.5f,-1.f},{0,0,1});
            if ((first >= 0) != hit.has_value() || (hit && hit->distance != float(first+1))) return 1;
        }
    }
    std::cout << count << " cells, " << tree.side()*tree.side() << " depth checks\n";
    return count == tree.count() ? 0 : 1;
}
