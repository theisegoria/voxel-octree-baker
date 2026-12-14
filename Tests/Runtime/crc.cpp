#include "../../Runtime/svo_chunks.hpp"
#include <chrono>
#include <iostream>
#include <iterator>
#include <random>

// crc [<file>...]
//   chunk_stream::crc32 matches the bitwise CRC-32 on random buffers of every
//   length up to 4,096 bytes at every start alignment, on the check string,
//   and on each file and seeded slices of it. A version 2 stream also opens,
//   which checks its header, directory and resident chunk, and every live
//   subtree chunk is loaded and checked.
// crc --bench <bytes>
//   Throughput of the table and bitwise versions over one buffer.
namespace {
std::uint32_t bitwise(std::span<const std::uint8_t> data) {
    std::uint32_t value = 0xffffffffu;
    for (const auto byte : data) {
        value ^= byte;
        for (int k=0;k<8;++k) value = (value >> 1) ^ (0xedb88320u & (0u - (value & 1u)));
    }
    return ~value;
}
std::vector<std::uint8_t> load(const char* path) {
    std::ifstream file(path,std::ios::binary);
    return {std::istreambuf_iterator<char>(file),{}};
}
bool stream(const char* path) {
    std::ifstream file(path,std::ios::binary);
    std::array<std::uint8_t,8> magic{};
    file.read(reinterpret_cast<char*>(magic.data()),8);
    if (!file || magic[0] != 'S' || magic[4] != 2) return false;
    svo::chunk_stream reader(path,std::size_t(1) << 40);
    std::vector<std::uint8_t> chunk;
    std::size_t live = 0;
    for (std::uint32_t i=1;i<reader.entries();++i) {
        try { reader.load(i,chunk); ++live; } catch (const std::invalid_argument& e) {
            if (std::string_view(e.what()) != "missing Morton subtree") throw;
        }
    }
    std::cout << path << ": version 2, " << live << " subtree chunks checked\n";
    return true;
}
template<class F> double rate(F crc, std::span<const std::uint8_t> data, int rounds, std::uint32_t& out) {
    const auto start = std::chrono::steady_clock::now();
    for (int r=0;r<rounds;++r) out += crc(data);
    const std::chrono::duration<double> s = std::chrono::steady_clock::now()-start;
    return double(data.size())*rounds/s.count()/1e9;
}
}

int main(int argc, char** argv) {
    if (argc == 3 && std::string_view(argv[1]) == "--bench") {
        std::vector<std::uint8_t> data(std::stoull(argv[2]));
        std::mt19937 random(3);
        for (auto& b:data) b = std::uint8_t(random());
        std::uint32_t sink = 0;
        const double table = rate(svo::chunk_stream::crc32,data,20,sink);
        const double bits = rate(bitwise,data,2,sink);
        std::cout << data.size() << " bytes: table " << table << " GB/s, bitwise " << bits << " GB/s, "
                  << table/bits << "x (" << sink << ")\n";
        return 0;
    }
    const std::string_view check = "123456789";
    if (svo::chunk_stream::crc32(std::span(reinterpret_cast<const std::uint8_t*>(check.data()),check.size()))
        != 0xcbf43926u) return 1;
    std::mt19937 random(11);
    std::vector<std::uint8_t> buffer(4096+8);
    for (auto& b:buffer) b = std::uint8_t(random());
    for (std::size_t start=0;start<8;++start)
        for (std::size_t length=0;length+start<=buffer.size();++length) {
            const auto part = std::span<const std::uint8_t>(buffer).subspan(start,length);
            if (svo::chunk_stream::crc32(part) != bitwise(part)) {
                std::cerr << "mismatch at start " << start << ", length " << length << '\n';
                return 1;
            }
        }
    std::size_t compared = 0;
    for (int f=1;f<argc;++f) {
        const auto data = load(argv[f]);
        if (svo::chunk_stream::crc32(data) != bitwise(data)) return 1;
        for (int k=0;k<200 && !data.empty();++k) {
            const auto from = std::uniform_int_distribution<std::size_t>(0,data.size()-1)(random);
            const auto to = std::uniform_int_distribution<std::size_t>(from,data.size())(random);
            const auto part = std::span<const std::uint8_t>(data).subspan(from,to-from);
            if (svo::chunk_stream::crc32(part) != bitwise(part)) {
                std::cerr << argv[f] << ": mismatch on bytes " << from << " to " << to << '\n';
                return 1;
            }
        }
        compared += data.size();
        stream(argv[f]);
    }
    std::cout << "crc32 matches the bitwise CRC on " << 8*(buffer.size()+1)-28 << " random buffers and "
              << argc-1 << " files (" << compared << " bytes)\n";
    return 0;
}
