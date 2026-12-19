#include "../../Runtime/svo.hpp"
#include <chrono>
#include <cstring>
#include <fstream>
#include <iostream>
#include <iterator>
#include <list>
#include <random>
#include <string_view>
#include <unordered_map>
#include <vector>

// leaves [--noise] <file.svo>...
//   Measurement only: the SVOB format is unchanged. Each chunk of a version 1
//   file is re-encoded in memory with two leaf attribute schemes, both over the
//   chunk's leaves in their stored (Morton) order:
//     palette  the distinct 8-byte attributes of the chunk, then one index per
//              leaf in the fewest bits that hold the largest index;
//     runs     the same palette, then one 16-bit start (32-bit above 65,536
//              leaves) and one packed index per run of equal attributes.
//   A chunk falls back to raw attributes when a scheme would not be smaller.
//   Every chunk is decoded and compared byte for byte with the file, and so are
//   in-place fetches of every 97th leaf and of 4,000,000 random leaves. The tool reports sizes, full-chunk decode
//   speed, in-place attribute fetches for random leaves, and a least recently
//   used cache simulation of uniform random cells over the depth-five subtrees.
namespace {
using clock_type = std::chrono::steady_clock;
std::uint32_t word(std::span<const std::uint8_t> p, std::size_t i) {
    return p[i] | (std::uint32_t(p[i+1]) << 8) | (std::uint32_t(p[i+2]) << 16) | (std::uint32_t(p[i+3]) << 24);
}
double seconds(clock_type::time_point start) {
    return std::chrono::duration<double>(clock_type::now()-start).count();
}

struct chunk {
    std::uint32_t prefix, nodes, first, leaves;
    // Palette scheme.
    std::uint32_t bits{};
    std::vector<std::uint64_t> palette;
    std::vector<std::uint8_t> indices;
    // Run scheme: starts of each run and the packed palette index of each run.
    std::vector<std::uint32_t> starts;
    std::vector<std::uint8_t> run_indices;
    bool raw_palette{}, raw_runs{};
    std::uint64_t palette_bytes() const {
        return raw_palette ? 8ull*leaves : 4 + 8ull*palette.size() + (std::uint64_t(leaves)*bits+7)/8;
    }
    std::uint64_t run_bytes() const {
        return raw_runs ? 8ull*leaves
            : 4 + 8ull*palette.size() + (leaves > 65536 ? 4ull : 2ull)*starts.size() + (std::uint64_t(starts.size())*bits+7)/8;
    }
};

// A chunk holds at most 262,144 leaves, so an index has at most 18 bits and
// fits one unaligned 32-bit load; the buffers carry four bytes of padding.
std::uint32_t unpack(const std::uint8_t* p, std::uint64_t i, std::uint32_t bits) {
    const auto at = i*bits;
    std::uint32_t v;
    std::memcpy(&v,p+(at>>3),4);
    return (v >> (at & 7)) & ((1u << bits) - 1);
}
void pack(std::vector<std::uint8_t>& out, std::uint64_t i, std::uint32_t bits, std::uint32_t value) {
    const auto at = i*bits;
    for (std::uint32_t b=0;b<bits;++b)
        if (value >> b & 1u) out[(at+b)>>3] |= std::uint8_t(1u << ((at+b) & 7));
}

void encode(chunk& c, const std::uint64_t* leaf) {
    std::unordered_map<std::uint64_t,std::uint32_t> index;
    std::vector<std::uint32_t> slot(c.leaves);
    for (std::uint32_t i=0;i<c.leaves;++i) {
        const auto [it,added] = index.try_emplace(leaf[i],std::uint32_t(c.palette.size()));
        if (added) c.palette.push_back(leaf[i]);
        slot[i] = it->second;
    }
    c.bits = c.palette.size() > 1 ? std::uint32_t(std::bit_width(c.palette.size()-1)) : 0;
    c.indices.assign((std::uint64_t(c.leaves)*c.bits+7)/8+4,0);
    for (std::uint32_t i=0;i<c.leaves;++i) pack(c.indices,i,c.bits,slot[i]);
    std::vector<std::uint32_t> run;
    for (std::uint32_t i=0;i<c.leaves;++i)
        if (!i || slot[i] != slot[i-1]) {
            c.starts.push_back(i);
            run.push_back(slot[i]);
        }
    c.run_indices.assign((run.size()*c.bits+7)/8+4,0);
    for (std::size_t r=0;r<run.size();++r) pack(c.run_indices,r,c.bits,run[r]);
    c.raw_palette = c.palette_bytes() >= 8ull*c.leaves;
    c.raw_runs = c.run_bytes() >= 8ull*c.leaves;
}

// Full-chunk decoders into 8-byte attributes. A raw chunk is a copy.
void decode_palette(const chunk& c, const std::uint64_t* raw, std::uint64_t* out) {
    if (c.raw_palette) { std::memcpy(out,raw,8ull*c.leaves); return; }
    if (!c.bits) { std::fill_n(out,c.leaves,c.palette[0]); return; }
    for (std::uint32_t i=0;i<c.leaves;++i) out[i] = c.palette[unpack(c.indices.data(),i,c.bits)];
}
void decode_runs(const chunk& c, const std::uint64_t* raw, std::uint64_t* out) {
    if (c.raw_runs) { std::memcpy(out,raw,8ull*c.leaves); return; }
    const auto n = c.starts.size();
    for (std::size_t r=0;r<n;++r) {
        const std::uint32_t end = r+1 < n ? c.starts[r+1] : c.leaves;
        const auto value = c.bits ? c.palette[unpack(c.run_indices.data(),r,c.bits)] : c.palette[0];
        std::fill(out+c.starts[r],out+end,value);
    }
}
// In-place fetch of one leaf without decoding the chunk.
std::uint64_t fetch_palette(const chunk& c, const std::uint64_t* raw, std::uint32_t i) {
    if (c.raw_palette) return raw[i];
    return c.palette[c.bits ? unpack(c.indices.data(),i,c.bits) : 0];
}
std::uint64_t fetch_runs(const chunk& c, const std::uint64_t* raw, std::uint32_t i) {
    if (c.raw_runs) return raw[i];
    const auto r = std::size_t(std::upper_bound(c.starts.begin(),c.starts.end(),i)-c.starts.begin()) - 1;
    return c.palette[c.bits ? unpack(c.run_indices.data(),r,c.bits) : 0];
}

// Least recently used cache of subtree chunks under a byte budget.
struct lru {
    std::uint64_t budget, used{}, misses{}, read{};
    std::list<std::uint32_t> order;
    std::unordered_map<std::uint32_t,std::list<std::uint32_t>::iterator> where;
    void touch(std::uint32_t key, std::uint64_t size) {
        if (const auto it = where.find(key); it != where.end()) {
            order.splice(order.begin(),order,it->second);
            return;
        }
        ++misses;
        read += size;
        while (used + size > budget && !order.empty()) {
            used -= sizes[order.back()];
            where.erase(order.back());
            order.pop_back();
        }
        order.push_front(key);
        where[key] = order.begin();
        used += size;
    }
    const std::vector<std::uint64_t>& sizes;
};

std::uint32_t morton_prefix(svo::coord c, int shift) {
    std::uint32_t key = 0;
    for (int level=4;level>=0;--level) {
        const int b = shift+level;
        key = (key << 3) | std::uint32_t(((c[0] >> b) & 1) | (((c[1] >> b) & 1) << 1) | (((c[2] >> b) & 1) << 2));
    }
    return key;
}

int measure(const char* path, bool noise) {
    std::ifstream file(path,std::ios::binary);
    const std::vector<std::uint8_t> data{std::istreambuf_iterator<char>(file),{}};
    const svo::tree tree(data);
    const std::uint32_t depth = word(data,12), node_count = word(data,16), leaf_count = word(data,20),
        entries = word(data,24), leaf_offset = word(data,48), directory = word(data,52);
    std::vector<std::uint64_t> leaves(leaf_count);
    std::memcpy(leaves.data(),data.data()+leaf_offset,8ull*leaf_count);
    // A deterministic high-entropy material field on the same topology.
    // Only RGB changes; roughness, normals and final channels remain intact.
    // mt19937 output is specified, unlike uniform_int_distribution mapping.
    if (noise) {
        std::mt19937 colour(20261219);
        for (auto& leaf:leaves) leaf = (leaf & ~std::uint64_t(0xffffff)) | (colour() & 0xffffff);
        std::cout << "Seeded RGB field, seed 20261219 (in memory only)\n";
    }
    std::vector<chunk> chunks;
    for (std::uint32_t e=0;e<entries;++e) {
        const auto at = directory + 24ull*e;
        chunks.push_back({.prefix = word(data,at), .nodes = word(data,at+12), .first = word(data,at+16),
                          .leaves = word(data,at+20)});
    }
    const auto start = clock_type::now();
    for (auto& c:chunks) encode(c,leaves.data()+c.first);
    const double encode_s = seconds(start);

    std::uint64_t palette_total = 0, run_total = 0, distinct = 0, runs = 0, raw_p = 0, raw_r = 0;
    std::uint32_t widest = 0;
    for (const auto& c:chunks) {
        palette_total += c.palette_bytes();
        run_total += c.run_bytes();
        distinct += c.palette.size();
        runs += c.starts.size();
        raw_p += c.raw_palette;
        raw_r += c.raw_runs;
        widest = std::max(widest,c.bits);
    }
    std::unordered_map<std::uint64_t,char> whole;
    for (const auto v:leaves) whole.try_emplace(v,0);
    const std::uint64_t leaf_bytes = 8ull*leaf_count, node_bytes = 8ull*node_count;
    std::cout << path << "\n  " << data.size() << " bytes, depth " << depth << ", " << entries << " chunks, "
              << leaf_count << " leaves (" << leaf_bytes << " bytes), " << node_count << " nodes ("
              << node_bytes << " bytes)\n  distinct attributes: " << whole.size() << " in the file, "
              << double(distinct)/entries << " per chunk on average, widest index " << widest << " bits; "
              << runs << " runs, " << double(leaf_count)/double(runs) << " leaves per run\n";
    auto row = [&](const char* name, std::uint64_t bytes, std::uint64_t raw) {
        std::cout << "  " << name << ": leaves " << bytes << " bytes (" << double(bytes)/double(leaf_bytes)
                  << " of raw), file " << double(data.size()-leaf_bytes+bytes)/double(data.size())
                  << " of raw, " << raw << " chunks left raw\n";
    };
    row("palette",palette_total,raw_p);
    row("runs   ",run_total,raw_r);
    std::cout << "  encode both: " << encode_s*1e3 << " ms\n";

    // Full decode of every chunk, best of five, checked against the file.
    std::vector<std::uint64_t> out(leaf_count);
    auto decode_all = [&](auto decoder) {
        double best = 1e30;
        for (int r=0;r<5;++r) {
            std::ranges::fill(out,0);
            const auto t = clock_type::now();
            for (const auto& c:chunks) decoder(c,leaves.data()+c.first,out.data()+c.first);
            best = std::min(best,seconds(t));
            if (out != leaves) return -1.0;
        }
        return best;
    };
    const double copy = decode_all([](const chunk& c, const std::uint64_t* raw, std::uint64_t* o) {
        std::memcpy(o,raw,8ull*c.leaves); });
    const double dp = decode_all(decode_palette), dr = decode_all(decode_runs);
    if (dp < 0 || dr < 0) { std::cerr << path << ": decode mismatch\n"; return 1; }
    auto speed = [&](const char* name, double s) {
        std::cout << "  decode " << name << ": " << s*1e3 << " ms, " << s*1e9/leaf_count << " ns per leaf, "
                  << leaf_bytes/s/1e9 << " GB/s of attributes\n";
    };
    speed("copy   ",copy);
    speed("palette",dp);
    speed("runs   ",dr);

    // In-place fetches of 4,000,000 random leaves, checked against the file.
    std::vector<std::uint32_t> owner(leaf_count);
    for (std::uint32_t k=0;k<entries;++k) std::fill_n(owner.begin()+chunks[k].first,chunks[k].leaves,k);
    std::mt19937 random(17);
    std::uniform_int_distribution<std::uint32_t> pick(0,leaf_count-1);
    std::vector<std::uint32_t> sample(4000000);
    for (auto& s:sample) s = pick(random);
    auto fetch_all = [&](auto fetch) {
        std::uint64_t sum = 0;
        const auto t = clock_type::now();
        for (const auto i:sample) {
            const auto& c = chunks[owner[i]];
            sum += fetch(c,leaves.data()+c.first,i-c.first);
        }
        const double s = seconds(t);
        std::uint64_t check = 0;
        for (const auto i:sample) check += leaves[i];
        return sum == check ? s : -1.0;
    };
    const double fr = fetch_all([](const chunk&, const std::uint64_t* raw, std::uint32_t i) { return raw[i]; });
    double fp = fetch_all(fetch_palette);
    const double fu = fetch_all(fetch_runs);
    for (std::uint32_t i=0;i<leaf_count;i+=97) {
        const auto& c = chunks[owner[i]];
        if (fetch_palette(c,leaves.data()+c.first,i-c.first) != leaves[i]
            || fetch_runs(c,leaves.data()+c.first,i-c.first) != leaves[i]) fp = -1;
    }
    if (fp < 0 || fu < 0) { std::cerr << path << ": fetch mismatch\n"; return 1; }
    std::cout << "  random leaf fetch, ns each: raw " << fr*1e9/sample.size() << ", palette "
              << fp*1e9/sample.size() << ", runs " << fu*1e9/sample.size() << '\n';

    // Uniform random cells over the subtrees: the paged reader's miss-heavy pattern.
    if (depth > 6) {
        const int side = 1 << depth, shift = int(depth) - 5;
        std::unordered_map<std::uint32_t,std::uint32_t> by_prefix;
        for (std::uint32_t k=1;k<entries;++k) by_prefix[chunks[k].prefix] = k;
        std::vector<std::uint64_t> raw_size(entries), palette_size(entries), run_size(entries);
        for (std::uint32_t k=0;k<entries;++k) {
            raw_size[k] = 8ull*chunks[k].nodes + 8ull*chunks[k].leaves;
            palette_size[k] = 8ull*chunks[k].nodes + chunks[k].palette_bytes();
            run_size[k] = 8ull*chunks[k].nodes + chunks[k].run_bytes();
        }
        std::mt19937 cells(31);
        std::uniform_int_distribution<int> axis(0,side-1);
        std::vector<std::uint32_t> touched;
        for (int q=0;q<2000000;++q) {
            const svo::coord c{axis(cells),axis(cells),axis(cells)};
            const auto it = by_prefix.find(morton_prefix(c,shift));
            const auto found = tree.lookup(c);
            if (found && (it == by_prefix.end() || *found < chunks[it->second].first
                          || *found >= chunks[it->second].first + chunks[it->second].leaves)) {
                std::cerr << path << ": prefix mapping disagrees with the tree\n";
                return 1;
            }
            if (it != by_prefix.end()) touched.push_back(it->second);
        }
        const auto resident = raw_size[0] + 160 + 24ull*entries;
        std::cout << "  uniform cells, 2,000,000 queries touching " << touched.size()
                  << " subtrees; budget less " << resident << " resident bytes\n";
        for (const std::uint64_t mib : {4,16,64}) {
            if ((mib << 20) <= resident) continue;
            std::cout << "    " << mib << " MiB:";
            for (const auto* sizes : {&raw_size,&palette_size,&run_size}) {
                lru cache{.budget = (mib << 20) - resident, .sizes = *sizes};
                for (const auto k:touched) cache.touch(k,(*sizes)[k]);
                std::cout << (sizes == &raw_size ? " raw " : sizes == &palette_size ? "; palette " : "; runs ")
                          << cache.misses << " misses, " << double(cache.read)/1e6 << " MB read";
            }
            std::cout << '\n';
        }
    }
    return 0;
}
}

int main(int argc, char** argv) {
    if (argc < 2) return 2;
    const bool noise = std::string_view(argv[1]) == "--noise";
    if (noise && argc < 3) return 2;
    for (int f=noise ? 2 : 1;f<argc;++f) if (const int status = measure(argv[f],noise)) return status;
    return 0;
}
