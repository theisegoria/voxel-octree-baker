#pragma once
#include "svo.hpp"
#include <filesystem>
#include <fstream>
#include <vector>

namespace svo {
namespace detail {
// Tables for slicing-by-8 CRC-32: row 0 is the bytewise table for the reflected
// polynomial 0xedb88320, row k advances row k-1 by one more zero byte.
constexpr std::array<std::array<std::uint32_t,256>,8> make_crc_tables() {
    std::array<std::array<std::uint32_t,256>,8> t{};
    for (std::uint32_t i=0;i<256;++i) {
        std::uint32_t value = i;
        for (int k=0;k<8;++k) value = (value >> 1) ^ (0xedb88320u & (0u - (value & 1u)));
        t[0][i] = value;
    }
    for (std::size_t k=1;k<8;++k)
        for (std::size_t i=0;i<256;++i) t[k][i] = (t[k-1][i] >> 8) ^ t[0][t[k-1][i] & 0xff];
    return t;
}
inline constexpr auto crc_tables = make_crc_tables();

// Both SVOB layouts store the grid edge and minimum corner at bytes 28..43.
// Keep the transform from the open file, even after the path is replaced.
struct stream_grid {
    float edge{};
    point base{};
    void read(auto word) {
        edge = std::bit_cast<float>(word(28));
        if (!std::isfinite(edge) || edge <= 0) throw std::invalid_argument("invalid SVOB cell size");
        for (std::size_t k = 0; k < 3; ++k) {
            base[k] = std::bit_cast<float>(word(32 + 4*k));
            if (!std::isfinite(base[k])) throw std::invalid_argument("invalid SVOB origin");
        }
    }
};
} // namespace detail

// File-backed reader for the optional SVOB version 2 streaming layout.
// One reader per thread. It keeps the header, directory, interior material
// table and resident chunk, plus one replaceable subtree chunk. Every chunk is
// checked against its CRC-32 when loaded. A reader keeps its file open, so a
// stream replaced by an atomic rename stays readable as the complete old
// generation until the reader is destroyed.
class chunk_stream {
    using bytes = std::vector<std::uint8_t>;
    std::ifstream file;
    std::size_t limit, high_water{}, reads{};
    std::uint32_t depth{}, flags{}, generation_{}, records{}, shells{}, cached = UINT32_MAX;
    detail::stream_grid grid;
    bytes table, root, loaded;

    static std::uint32_t word(std::span<const std::uint8_t> p, std::size_t i) {
        return p[i] | (std::uint32_t(p[i+1]) << 8)
            | (std::uint32_t(p[i+2]) << 16) | (std::uint32_t(p[i+3]) << 24);
    }
    void read(bytes& result, std::size_t at, std::size_t length) {
        result.resize(length);
        if (length && !file.seekg(std::streamoff(at)).read(reinterpret_cast<char*>(result.data()),std::streamsize(length)))
            throw std::runtime_error("truncated SVOB section");
    }
    void fetch(bytes& target, std::size_t index) {
        const auto e = entry(index);
        const auto size = 8ull*(std::uint64_t(e.nodes)+e.leaves);
        const auto required = 160ull + table.size() + (index ? root.size() : 0) + size;
        if (required > limit) throw std::length_error("resident data and chunk exceed the SVOB byte budget");
        checked_read(target,e);
        high_water = std::max(high_water,std::size_t(required));
        ++reads;
    }
    void checked_read(bytes& target, const auto& e) {
        read(target,e.offset,std::size_t(8ull*(std::uint64_t(e.nodes)+e.leaves)));
        if (crc32(target) != e.crc) throw std::invalid_argument("SVOB chunk checksum mismatch");
    }
public:
    struct record {
        std::uint32_t prefix, level, version, offset, nodes, leaves, crc;
        bool empty() const { return nodes == 0; }
    };
    // CRC-32/ISO-HDLC, as in zlib, slicing by eight bytes. Words are assembled
    // byte by byte, so the result does not depend on the host byte order.
    static std::uint32_t crc32(std::span<const std::uint8_t> data) {
        const auto& t = detail::crc_tables;
        std::uint32_t value = 0xffffffffu;
        const std::uint8_t* p = data.data();
        std::size_t n = data.size();
        for (; n >= 8; n -= 8, p += 8) {
            const std::uint32_t one = value ^ word(std::span(p,4),0), two = word(std::span(p+4,4),0);
            value = t[7][one & 0xff] ^ t[6][(one >> 8) & 0xff] ^ t[5][(one >> 16) & 0xff] ^ t[4][one >> 24]
                  ^ t[3][two & 0xff] ^ t[2][(two >> 8) & 0xff] ^ t[1][(two >> 16) & 0xff] ^ t[0][two >> 24];
        }
        for (; n; --n, ++p) value = (value >> 8) ^ t[0][(value ^ *p) & 0xff];
        return ~value;
    }

    explicit chunk_stream(const std::filesystem::path& path, std::size_t byte_limit = 8u << 20)
        : file(path,std::ios::binary), limit(byte_limit) {
        if (!file || limit < 200) throw std::invalid_argument("invalid SVOB input or byte budget");
        bytes h;
        read(h,0,160);
        depth = word(h,12);
        records = word(h,24);
        flags = word(h,128);
        generation_ = word(h,132);
        shells = word(h,136);
        const auto start = 160ull + 32ull*records, first = start + 8ull*shells;
        if (word(h,0) != 0x424f5653 || word(h,4)!=2 || word(h,8)!=160 || depth<1 || depth>10
            || crc32(std::span(h).first(156)) != word(h,156) || !records || records>65536
            || (flags & ~1u) || !generation_ || shells>65535 || (shells && !flags) || word(h,152)
            || word(h,44)!=160 || word(h,48)!=start || word(h,52)!=first
            || std::filesystem::file_size(path) != word(h,144) || first > word(h,144)
            || (depth<=6 && records!=1))
            throw std::invalid_argument("invalid SVOB stream header");
        grid.read([&](std::size_t i) { return word(h,i); });
        if (first > limit) throw std::length_error("SVOB directory exceeds the byte budget");
        read(table,160,std::size_t(first-160));
        if (crc32(table) != word(h,148)) throw std::invalid_argument("SVOB directory checksum mismatch");
        std::uint64_t at = first, n = 0, l = 0, live = 0;
        for (std::uint32_t i=0;i<records;++i) {
            const auto e = entry(i);
            if (e.level != (i?5u:0u) || e.prefix >= 32768 || !e.version || e.version > generation_
                || word(table,32ull*i+28) || (i==0 && (e.prefix || e.empty()))
                || (i>1 && e.prefix <= entry(i-1).prefix))
                throw std::invalid_argument("invalid SVOB stream directory");
            if (e.empty()) {
                if (e.leaves || e.offset || e.crc) throw std::invalid_argument("invalid empty SVOB entry");
                continue;
            }
            if (e.offset != at) throw std::invalid_argument("SVOB chunks are not packed in directory order");
            at += 8ull*(std::uint64_t(e.nodes)+e.leaves);
            n += e.nodes;
            l += e.leaves;
            ++live;
        }
        if (at != word(h,144) || n != word(h,16) || l != word(h,20) || live != word(h,140) || !l
            || (depth>6) != (entry(0).leaves==0))
            throw std::invalid_argument("inconsistent SVOB stream totals");
        fetch(root,0);
    }

    int side() const { return 1 << depth; }
    float cell() const { return grid.edge; }
    point origin() const { return grid.base; }
    bool solid() const { return flags & 1u; }
    std::uint32_t generation() const { return generation_; }
    std::uint32_t entries() const { return records; }
    std::uint32_t interior_materials() const { return shells; }
    std::size_t peak_bytes() const { return high_water; }
    std::size_t chunk_reads() const { return reads; }
    // Bytes kept by the reader before any subtree chunk: header, directory,
    // material table and resident chunk.
    std::size_t resident_bytes() const { return 160 + table.size() + root.size(); }
    // The resident chunk: nodes of entry 0 followed by its leaves.
    std::span<const std::uint8_t> resident() const { return root; }
    // Read a live subtree chunk into target and check its CRC. This leaves the
    // replaceable chunk, peak_bytes and chunk_reads alone, and does not apply
    // the byte budget: a caller that keeps chunks accounts for them itself.
    void load(std::uint32_t index, std::vector<std::uint8_t>& target) {
        const auto e = entry(index);
        if (!index || e.empty()) throw std::invalid_argument("missing Morton subtree");
        checked_read(target,e);
    }
    record entry(std::size_t index) const {
        const auto at = 32*index;
        if (index >= records) throw std::out_of_range("SVOB directory index");
        return {word(table,at),word(table,at+4),word(table,at+8),word(table,at+12),
                word(table,at+16),word(table,at+20),word(table,at+24)};
    }
    // Nominal interior attribute record of one closed source shell.
    std::array<std::uint8_t,8> interior_material(std::size_t index) const {
        if (index >= shells) throw std::out_of_range("SVOB interior material index");
        std::array<std::uint8_t,8> result{};
        std::copy_n(table.begin()+std::ptrdiff_t(32ull*records+8*index),8,result.begin());
        return result;
    }
    // Directory index of a depth-five prefix, live or explicitly empty.
    std::optional<std::uint32_t> find(std::uint32_t prefix) const {
        std::uint32_t first = 1, last = records;
        while (first < last) {
            const auto mid = first + (last-first)/2;
            if (entry(mid).prefix < prefix) first = mid+1;
            else last = mid;
        }
        if (first == records || entry(first).prefix != prefix) return {};
        return first;
    }

    std::optional<std::array<std::uint8_t,8>> sample(coord p) {
        int level = 0;
        return sample(p,level);
    }
    std::optional<std::array<std::uint8_t,8>> sample(coord p, int& empty_level) {
        empty_level = 0;
        for (const auto v:p) if (v<0 || v>=side()) return {};
        const bytes* current = &root;
        auto limits = entry(0);
        std::uint32_t key=0, index=0;
        for (int k=int(depth)-1;k>=0;--k) {
            const auto level = int(depth)-1-k;
            if (level == 6) {
                const auto slot = find(key);
                if (!slot || entry(*slot).empty()) throw std::invalid_argument("missing Morton subtree");
                if (cached != *slot) {
                    cached = UINT32_MAX;
                    fetch(loaded,*slot);
                    cached = *slot;
                }
                current = &loaded;
                limits = entry(*slot);
            }
            if (index >= limits.nodes) throw std::invalid_argument("SVOB node escapes its chunk");
            const auto at = 8ull*index;
            const auto child = ((p[0]>>k)&1) | (((p[1]>>k)&1)<<1) | (((p[2]>>k)&1)<<2);
            if (level < 5) key = (key<<3) | std::uint32_t(child);
            const auto bit = 1u << child;
            const auto mask = (*current)[at];
            if (!(mask & bit)) {
                empty_level = k;
                return {};
            }
            if ((*current)[at+1] != (k==0 ? mask : 0)) throw std::invalid_argument("bad SVOB leaf mask");
            if (level == 5 && k > 0 && word(*current,at+4)) throw std::invalid_argument("resident SVOB link is not zero");
            index = word(*current,at+4) + std::uint32_t(std::popcount(mask & (bit-1)));
        }
        if (index >= limits.leaves) throw std::invalid_argument("SVOB leaf escapes its chunk");
        std::array<std::uint8_t,8> result{};
        std::copy_n(current->begin()+std::ptrdiff_t(8ull*(limits.nodes+index)),8,result.begin());
        return result;
    }
};
} // namespace svo
