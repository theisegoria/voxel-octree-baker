#include "../../Runtime/svo_chunks.hpp"
#include <iostream>
#include <iterator>

// chunks <v1.svo> <stream.svo>
//   Every coordinate of the stream agrees with the version 1 snapshot.
// chunks <old-v1.svo> <live-stream.svo> <new-v1.svo> <next-stream.svo>
//   Replace the live stream by rename while a reader is half way through it.
namespace {
std::vector<std::uint8_t> load(const char* path) {
    std::ifstream file(path,std::ios::binary);
    return {std::istreambuf_iterator<char>(file),{}};
}
bool agree(const svo::tree& full, svo::chunk_stream& paged, int from, int to) {
    for (int x=from;x<to;++x)
        for (int y=0;y<full.side();++y)
            for (int z=0;z<full.side();++z) {
                const auto expected = full.lookup({x,y,z});
                const auto sample = paged.sample({x,y,z});
                if (expected.has_value()!=sample.has_value()) return false;
                if (expected && !std::ranges::equal(full.attribute(*expected),*sample)) return false;
            }
    return true;
}
}

int main(int argc, char** argv) {
    if (argc!=3 && argc!=5) return 2;
    const auto before = load(argv[1]);
    const svo::tree old(before);
    svo::chunk_stream reader(argv[2]);
    if (old.side()>256 || old.side()!=reader.side()) return 2;
    const int side = old.side();
    if (argc==3) {
        if (!agree(old,reader,0,side)) return 1;
        try {
            svo::chunk_stream tooSmall(argv[2],200);
            return 1;
        } catch (const std::length_error&) {}
        std::cout << std::uint64_t(side)*side*side << " lookups agree. Generation " << reader.generation()
                  << ", " << reader.entries() << " directory entries, " << reader.interior_materials()
                  << " interior materials, " << reader.peak_bytes() << " peak payload bytes, "
                  << reader.chunk_reads() << " chunk reads.\n";
        return 0;
    }
    const auto after = load(argv[3]);
    const svo::tree updated(after);
    if (updated.side()!=side) return 2;
    if (!agree(old,reader,0,side/2)) return 1;
    std::filesystem::rename(argv[4],argv[2]);
    // The open reader still serves the complete old generation.
    if (!agree(old,reader,side/2,side)) return 1;
    if (!agree(old,reader,0,side/2)) return 1;
    svo::chunk_stream next(argv[2]);
    if (!agree(updated,next,0,side)) return 1;
    if (next.generation()!=reader.generation()+1) return 1;
    std::size_t kept=0, rewritten=0, emptied=0, added=0;
    for (std::uint32_t i=0;i<next.entries();++i) {
        const auto now = next.entry(i);
        const auto slot = i ? reader.find(now.prefix) : std::optional<std::uint32_t>(0);
        if (!slot) {
            if (now.version!=next.generation() || now.empty()) return 1;
            ++added;
            continue;
        }
        const auto was = reader.entry(*slot);
        if (now.version!=next.generation()) {
            // An older version promises the same chunk bytes.
            if (now.version!=was.version || now.crc!=was.crc || now.nodes!=was.nodes || now.leaves!=was.leaves) return 1;
            ++kept;
        } else if (now.empty()) {
            if (was.empty()) return 1;
            ++emptied;
        } else ++rewritten;
    }
    for (std::uint32_t i=1;i<reader.entries();++i)
        if (!next.find(reader.entry(i).prefix)) return 1;
    std::cout << "Old reader stayed on generation " << reader.generation() << " across the rename. Generation "
              << next.generation() << " kept " << kept << " chunks, rewrote " << rewritten << ", emptied "
              << emptied << " and added " << added << ".\n";
}
