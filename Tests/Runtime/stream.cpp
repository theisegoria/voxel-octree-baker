#include "../../Runtime/svo_stream.hpp"
#include <iostream>
#include <iterator>

int main(int argc, char** argv) {
    if (argc!=2) return 2;
    std::ifstream file(argv[1],std::ios::binary);
    std::vector<std::uint8_t> data(std::istreambuf_iterator<char>(file),{});
    const svo::tree full(data);
    svo::disk_tree paged(argv[1]);
    if (full.side()>256 || full.side()!=paged.side()) return 2;
    std::size_t samples=0;
    for (int x=0;x<full.side();++x)
        for (int y=0;y<full.side();++y)
            for (int z=0;z<full.side();++z) {
                auto expected = full.lookup({x,y,z});
                auto sample = paged.sample({x,y,z});
                if (expected.has_value()!=sample.has_value()) return 1;
                if (expected && !std::ranges::equal(full.attribute(*expected),*sample)) return 1;
                ++samples;
            }
    try {
        svo::disk_tree tooSmall(argv[1],152);
        return 1;
    } catch (const std::length_error&) {}
    std::cout << samples << " lookups agree. " << paged.peak_bytes() << " peak payload bytes, "
              << data.size() << " file bytes, " << paged.chunk_reads() << " chunk reads.\n";
}
