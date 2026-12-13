#pragma once
#include "svo.hpp"
#include <filesystem>
#include <fstream>
#include <vector>

namespace svo {
// One reader per thread. Keep the six resident levels, directory and one
// replaceable prefix subtree. Returned samples own their eight bytes.
class disk_tree {
    using bytes = std::vector<std::uint8_t>;
    struct chunk {
        std::uint32_t first_node{}, node_count{}, first_leaf{}, leaf_count{};
        bytes nodes, leaves;
        std::size_t size() const { return nodes.size()+leaves.size(); }
    };
    std::ifstream file;
    std::size_t limit, high_water{}, reads{};
    std::uint32_t depth{}, attributes{}, cached = UINT32_MAX;
    bytes directory;
    chunk root, loaded;

    static std::uint32_t word(std::span<const std::uint8_t> p, std::size_t i) {
        return p[i] | (std::uint32_t(p[i+1]) << 8)
            | (std::uint32_t(p[i+2]) << 16) | (std::uint32_t(p[i+3]) << 24);
    }
    void read(bytes& result, std::size_t at, std::size_t length) {
        result.resize(length);
        if (length && !file.seekg(std::streamoff(at)).read(reinterpret_cast<char*>(result.data()),std::streamsize(length)))
            throw std::runtime_error("truncated SVOB section");
    }
    void fetch(chunk& target,std::size_t record) {
        const auto first_node = word(directory,record+8), node_count = word(directory,record+12);
        const auto first_leaf = word(directory,record+16), leaf_count = word(directory,record+20);
        const auto required = 128ull + directory.size() + root.size() + 8ull*(std::uint64_t(node_count)+leaf_count);
        if (required > limit) throw std::length_error("resident data and subtree exceed the SVOB byte budget");
        target = chunk{};
        target.first_node = first_node;
        target.node_count = node_count;
        target.first_leaf = first_leaf;
        target.leaf_count = leaf_count;
        read(target.nodes,128ull + 8ull*first_node,8ull*node_count);
        read(target.leaves,attributes + 8ull*first_leaf,8ull*leaf_count);
        high_water = std::max(high_water,std::size_t(required));
        ++reads;
    }
    const chunk& prefix(std::uint32_t key) {
        if (cached == key) return loaded;
        std::size_t first = 1, last = directory.size()/24;
        while (first < last) {
            const auto mid = (first + last)/2;
            if (word(directory,24*mid) < key) first = mid+1;
            else last = mid;
        }
        if (first == directory.size()/24 || word(directory,24*first) != key)
            throw std::invalid_argument("missing Morton subtree");
        cached = UINT32_MAX;
        fetch(loaded,first*24);
        cached = key;
        return loaded;
    }
public:
    explicit disk_tree(const std::filesystem::path& path, std::size_t byte_limit = 8u << 20)
        : file(path,std::ios::binary), limit(byte_limit) {
        if (!file || limit < 152) throw std::invalid_argument("invalid SVOB input or byte budget");
        bytes h;
        read(h,0,128);
        depth = word(h,12);
        attributes = word(h,48);
        const auto nodes = word(h,16), leaves = word(h,20), records = word(h,24), start = word(h,52);
        if (word(h,0) != 0x424f5653 || word(h,4)!=1 || word(h,8)!=128 || depth<1 || depth>10
            || !nodes || !leaves || !records || records>32769 || word(h,44)!=128
            || attributes != 128ull+8ull*nodes || start != attributes+8ull*leaves
            || std::filesystem::file_size(path) != start+24ull*records)
            throw std::invalid_argument("invalid SVOB header");
        if (128ull+24ull*records > limit) throw std::length_error("SVOB directory exceeds the byte budget");
        read(directory,start,24ull*records);
        std::uint64_t n=0, l=0;
        for (std::size_t r=0;r<directory.size();r+=24) {
            if (word(directory,r+4)!=(r?5u:0u) || word(directory,r+8)!=n || word(directory,r+16)!=l
                || (r==0 && word(directory,r)!=0) || (r>=48 && word(directory,r)<=word(directory,r-24))
                || word(directory,r)>=32768)
                throw std::invalid_argument("invalid SVOB directory");
            n += word(directory,r+12);
            l += word(directory,r+20);
        }
        if (n!=nodes || l!=leaves || (depth<=6)!=(records==1))
            throw std::invalid_argument("inconsistent SVOB totals");
        fetch(root,0);
    }

    int side() const { return 1 << depth; }
    std::size_t peak_bytes() const { return high_water; }
    std::size_t chunk_reads() const { return reads; }
    std::optional<std::array<std::uint8_t,8>> sample(coord p) {
        for (const auto v:p) if (v<0 || v>=side()) return {};
        const chunk* current = &root;
        std::uint32_t key=0, index=0;
        for (int k=int(depth)-1;k>=0;--k) {
            const auto level = int(depth)-1-k;
            if (level == 6) current = &prefix(key);
            if (index < current->first_node || index - current->first_node >= current->node_count)
                throw std::invalid_argument("SVOB node escapes its chunk");
            const auto at = 8ull*(index-current->first_node);
            const auto child = ((p[0]>>k)&1) | (((p[1]>>k)&1)<<1) | (((p[2]>>k)&1)<<2);
            if (level < 5) key = (key<<3) | std::uint32_t(child);
            const auto bit = 1u << child;
            const auto mask = current->nodes[at];
            if (!(mask & bit)) return {};
            if (current->nodes[at+1] != (k==0 ? mask : 0)) throw std::invalid_argument("bad SVOB leaf mask");
            const auto slot = std::uint64_t(word(current->nodes,at+4)) + std::popcount(mask & (bit-1));
            if (slot > UINT32_MAX) throw std::invalid_argument("invalid SVOB child offset");
            index = std::uint32_t(slot);
        }
        if (index < current->first_leaf || index-current->first_leaf >= current->leaf_count)
            throw std::invalid_argument("SVOB leaf escapes its chunk");
        std::array<std::uint8_t,8> result{};
        std::copy_n(current->leaves.begin()+8ull*(index-current->first_leaf),8,result.begin());
        return result;
    }
};
} // namespace svo
