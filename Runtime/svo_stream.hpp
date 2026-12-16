#pragma once
#include "svo_chunks.hpp"
#include <filesystem>
#include <fstream>
#include <vector>

namespace svo {
// A ray hit from a file-backed reader. It owns a copy of the eight attribute bytes.
struct sample_hit {
    std::array<std::uint8_t,8> attribute;
    float distance;
};

namespace detail {
// Nodes and leaves of one chunk. Node and leaf indices start at first_node and
// first_leaf, which are zero for the chunk-local indices of version 2.
struct subtree_view {
    std::uint32_t first_node{}, node_count{}, first_leaf{}, leaf_count{};
    std::span<const std::uint8_t> nodes, leaves;
};
inline std::uint32_t le32(std::span<const std::uint8_t> p, std::size_t i) {
    return p[i] | (std::uint32_t(p[i+1]) << 8)
        | (std::uint32_t(p[i+2]) << 16) | (std::uint32_t(p[i+3]) << 24);
}
// Descend from the resident levels and switch to the depth-five prefix subtree
// returned by subtree(prefix) at level six. Returns the eight leaf bytes, or
// nullptr for an empty cell. On a miss, level is k when the cell lies in an
// absent child of side 2^k, as in tree::find. Version 2 resident links at
// level five must be zero.
template<class Subtree>
const std::uint8_t* descend(std::uint32_t depth, const subtree_view& root, Subtree&& subtree,
                            bool zero_links, coord p, int& level) {
    level = 0;
    for (const auto v:p) if (v<0 || v>=(1 << depth)) return nullptr;
    const subtree_view* current = &root;
    std::uint32_t key=0, index=0;
    for (int k=int(depth)-1;k>=0;--k) {
        const auto depth_level = int(depth)-1-k;
        if (depth_level == 6) current = &subtree(key);
        if (index < current->first_node || index - current->first_node >= current->node_count)
            throw std::invalid_argument("SVOB node escapes its chunk");
        const auto at = 8ull*(index-current->first_node);
        const auto child = ((p[0]>>k)&1) | (((p[1]>>k)&1)<<1) | (((p[2]>>k)&1)<<2);
        if (depth_level < 5) key = (key<<3) | std::uint32_t(child);
        const auto bit = 1u << child;
        const auto mask = current->nodes[at];
        if (!(mask & bit)) {
            level = k;
            return nullptr;
        }
        if (current->nodes[at+1] != (k==0 ? mask : 0)) throw std::invalid_argument("bad SVOB leaf mask");
        if (zero_links && depth_level == 5 && k > 0 && le32(current->nodes,at+4))
            throw std::invalid_argument("resident SVOB link is not zero");
        const auto slot = std::uint64_t(le32(current->nodes,at+4)) + std::popcount(mask & (bit-1));
        if (slot > UINT32_MAX) throw std::invalid_argument("invalid SVOB child offset");
        index = std::uint32_t(slot);
    }
    if (index < current->first_leaf || index-current->first_leaf >= current->leaf_count)
        throw std::invalid_argument("SVOB leaf escapes its chunk");
    return current->leaves.data() + 8ull*(index-current->first_leaf);
}
} // namespace detail

// One reader per thread. Keep the six resident levels, directory and one
// replaceable prefix subtree. Returned samples own their eight bytes.
class disk_tree {
    using bytes = std::vector<std::uint8_t>;
public:
    // One directory record: global node and leaf ranges with their bytes.
    struct subtree {
        std::uint32_t first_node{}, node_count{}, first_leaf{}, leaf_count{};
        bytes nodes, leaves;
        std::size_t size() const { return nodes.size()+leaves.size(); }
        detail::subtree_view view() const { return {first_node,node_count,first_leaf,leaf_count,nodes,leaves}; }
    };
private:
    std::ifstream file;
    std::size_t limit, high_water{}, reads{}, read_bytes{};
    std::uint32_t depth{}, attributes{}, cached = UINT32_MAX;
    detail::stream_grid grid;
    bytes directory;
    subtree root, loaded;

    static std::uint32_t word(std::span<const std::uint8_t> p, std::size_t i) { return detail::le32(p,i); }
    void read(bytes& result, std::size_t at, std::size_t length) {
        result.resize(length);
        if (length && !file.seekg(std::streamoff(at)).read(reinterpret_cast<char*>(result.data()),std::streamsize(length)))
            throw std::runtime_error("truncated SVOB section");
        read_bytes += length;
    }
    void fill(subtree& target, std::size_t record) {
        target.first_node = word(directory,record+8);
        target.node_count = word(directory,record+12);
        target.first_leaf = word(directory,record+16);
        target.leaf_count = word(directory,record+20);
        read(target.nodes,128ull + 8ull*target.first_node,8ull*target.node_count);
        read(target.leaves,attributes + 8ull*target.first_leaf,8ull*target.leaf_count);
    }
    void fetch(subtree& target,std::size_t record) {
        const auto node_count = word(directory,record+12), leaf_count = word(directory,record+20);
        const auto required = 128ull + directory.size() + root.size() + 8ull*(std::uint64_t(node_count)+leaf_count);
        if (required > limit) throw std::length_error("resident data and subtree exceed the SVOB byte budget");
        target = subtree{};
        fill(target,record);
        high_water = std::max(high_water,std::size_t(required));
        ++reads;
    }
    const subtree& prefix(std::uint32_t key) {
        if (cached == key) return loaded;
        const auto record = find(key);
        if (!record) throw std::invalid_argument("missing Morton subtree");
        cached = UINT32_MAX;
        fetch(loaded,*record*24ull);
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
        grid.read([&](std::size_t i) { return word(h,i); });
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
    float cell() const { return grid.edge; }
    point origin() const { return grid.base; }
    std::size_t peak_bytes() const { return high_water; }
    std::size_t chunk_reads() const { return reads; }
    // Every byte read from the file, including the header and directory.
    std::size_t bytes_read() const { return read_bytes; }
    // Header, directory and resident levels: the bytes kept before any subtree.
    std::size_t resident_bytes() const { return 128 + directory.size() + root.size(); }
    const subtree& resident() const { return root; }
    // Directory record of a depth-five Morton prefix.
    std::optional<std::uint32_t> find(std::uint32_t key) const {
        std::size_t first = 1, last = directory.size()/24;
        while (first < last) {
            const auto mid = (first + last)/2;
            if (word(directory,24*mid) < key) first = mid+1;
            else last = mid;
        }
        if (first == directory.size()/24 || word(directory,24*first) != key) return {};
        return std::uint32_t(first);
    }
    // Node and leaf bytes of one subtree record.
    std::uint64_t subtree_bytes(std::uint32_t record) const {
        if (record >= directory.size()/24) throw std::out_of_range("SVOB directory index");
        return 8ull*(std::uint64_t(word(directory,24ull*record+12))+word(directory,24ull*record+20));
    }
    // Read one subtree record into target, reusing its buffers. This leaves the replaceable subtree,
    // peak_bytes and chunk_reads alone and does not apply the byte budget: a
    // caller that keeps subtrees accounts for them itself.
    void load(std::uint32_t record, subtree& target) {
        if (!record || record >= directory.size()/24) throw std::out_of_range("SVOB directory index");
        fill(target,24ull*record);
    }
    std::optional<std::array<std::uint8_t,8>> sample(coord p) {
        int level = 0;
        return sample(p,level);
    }
    // As sample. On a miss, level is k when the cell lies in an empty node of side 2^k.
    std::optional<std::array<std::uint8_t,8>> sample(coord p, int& level) {
        const auto base = root.view();
        detail::subtree_view current;
        const auto leaf = detail::descend(depth,base,[&](std::uint32_t key) -> const detail::subtree_view& {
            current = prefix(key).view();
            return current;
        },false,p,level);
        if (!leaf) return {};
        std::array<std::uint8_t,8> result{};
        std::copy_n(leaf,8,result.begin());
        return result;
    }
    // Grid-space ray with the traversal of tree::cast.
    std::optional<sample_hit> cast(point p, point d, cast_stats* stats = nullptr) {
        std::array<std::uint8_t,8> found{};
        const auto distance = detail::march(side(),p,d,[&](coord cell, int& level) {
            const auto value = sample(cell,level);
            if (value) found = *value;
            return value.has_value();
        },stats);
        if (!distance) return {};
        return sample_hit{found,*distance};
    }
};

// File-backed reader for version 1 files and version 2 streams that keeps many
// depth-five prefix subtrees inside one byte budget. When a new subtree would
// not fit, it evicts the least recently used ones. Version 2 chunks are read
// through chunk_stream, so each is checked against its CRC and explicitly empty
// entries are never loaded. One reader per thread. disk_tree and chunk_stream
// remain the single-subtree readers.
class paged_tree {
    using bytes = std::vector<std::uint8_t>;
    struct entry {
        std::uint32_t prefix{};
        std::int32_t newer = -1, older = -1;
        bytes nodes, leaves;
        detail::subtree_view view;
        std::size_t size() const { return nodes.size()+leaves.size(); }
    };
    std::optional<disk_tree> v1;
    std::optional<chunk_stream> v2;
    detail::subtree_view root;
    std::uint32_t depth{};
    std::size_t limit, base{}, used{}, high_water{};
    std::vector<std::int32_t> slots;
    std::vector<entry> pool;
    std::vector<std::int32_t> spare;
    bytes recycled_nodes, recycled_leaves;
    std::int32_t newest = -1, oldest = -1;

    static std::uint32_t version_of(const std::filesystem::path& path) {
        std::ifstream file(path,std::ios::binary);
        std::array<char,8> h{};
        if (!file.read(h.data(),8)) throw std::invalid_argument("invalid SVOB input or byte budget");
        return std::uint8_t(h[4]) | (std::uint32_t(std::uint8_t(h[5])) << 8)
            | (std::uint32_t(std::uint8_t(h[6])) << 16) | (std::uint32_t(std::uint8_t(h[7])) << 24);
    }
    void unlink(std::int32_t i) {
        auto& e = pool[std::size_t(i)];
        if (e.newer >= 0) pool[std::size_t(e.newer)].older = e.older; else newest = e.older;
        if (e.older >= 0) pool[std::size_t(e.older)].newer = e.newer; else oldest = e.newer;
        e.newer = e.older = -1;
    }
    void push(std::int32_t i) {
        auto& e = pool[std::size_t(i)];
        e.newer = -1;
        e.older = newest;
        if (newest >= 0) pool[std::size_t(newest)].newer = i; else oldest = i;
        newest = i;
    }
    void evict() {
        const auto i = oldest;
        unlink(i);
        auto& e = pool[std::size_t(i)];
        slots[e.prefix] = -1;
        used -= e.size();
        // Keep the buffers of one evicted subtree for the next read.
        recycled_nodes = std::move(e.nodes);
        recycled_leaves = std::move(e.leaves);
        e.nodes = bytes{};
        e.leaves = bytes{};
        spare.push_back(i);
        ++counts.evictions;
    }
    const detail::subtree_view& subtree(std::uint32_t key) {
        auto i = slots[key];
        if (i >= 0) {
            ++counts.hits;
            if (i != newest) {
                unlink(i);
                push(i);
            }
            return pool[std::size_t(i)].view;
        }
        ++counts.misses;
        entry e;
        e.prefix = key;
        if (v2) {
            // A version 2 chunk stays in one buffer: its nodes, then its leaves.
            const auto slot = v2->find(key);
            if (!slot || v2->entry(*slot).empty()) throw std::invalid_argument("missing Morton subtree");
            const auto r = v2->entry(*slot);
            reserve(8ull*(std::uint64_t(r.nodes)+r.leaves));
            e.nodes = std::move(recycled_nodes);
            v2->load(*slot,e.nodes);
            const std::span<const std::uint8_t> all = e.nodes;
            e.view = {0,r.nodes,0,r.leaves,all.first(8ull*r.nodes),all.subspan(8ull*r.nodes)};
        } else {
            const auto record = v1->find(key);
            if (!record) throw std::invalid_argument("missing Morton subtree");
            reserve(v1->subtree_bytes(*record));
            disk_tree::subtree s;
            s.nodes = std::move(recycled_nodes);
            s.leaves = std::move(recycled_leaves);
            v1->load(*record,s);
            e.nodes = std::move(s.nodes);
            e.leaves = std::move(s.leaves);
            e.view = {s.first_node,s.node_count,s.first_leaf,s.leaf_count,e.nodes,e.leaves};
        }
        counts.bytes_read += e.size();
        used += e.size();
        high_water = std::max(high_water,base+used);
        if (spare.empty()) {
            i = std::int32_t(pool.size());
            pool.push_back(std::move(e));
        } else {
            i = spare.back();
            spare.pop_back();
            pool[std::size_t(i)] = std::move(e);
        }
        slots[key] = i;
        push(i);
        return pool[std::size_t(i)].view;
    }
    // Make room for size more bytes, evicting least recently used subtrees.
    void reserve(std::uint64_t size) {
        if (base + size > limit) throw std::length_error("resident data and subtree exceed the SVOB byte budget");
        while (base + used + size > limit) evict();
    }
public:
    struct counters {
        std::uint64_t hits{}, misses{}, evictions{}, bytes_read{};
    };
    explicit paged_tree(const std::filesystem::path& path, std::size_t byte_limit = 64u << 20) : limit(byte_limit) {
        if (version_of(path) == 2) {
            v2.emplace(path,byte_limit);
            depth = std::uint32_t(std::countr_zero(std::uint32_t(v2->side())));
            const auto r = v2->entry(0);
            const auto bytes = v2->resident();
            root = {0,r.nodes,0,r.leaves,bytes.first(8ull*r.nodes),bytes.subspan(8ull*r.nodes)};
            base = v2->resident_bytes();
            counts.bytes_read = v2->resident_bytes();
        } else {
            v1.emplace(path,byte_limit);
            depth = std::uint32_t(std::countr_zero(std::uint32_t(v1->side())));
            root = v1->resident().view();
            base = v1->resident_bytes();
            counts.bytes_read = v1->bytes_read();
        }
        if (depth > 6) {
            base += 4u*32768u;
            if (base > limit) throw std::length_error("SVOB subtree table exceeds the byte budget");
            slots.assign(32768,-1);
        }
        high_water = base;
    }

    int side() const { return 1 << depth; }
    float cell() const { return v2 ? v2->cell() : v1->cell(); }
    point origin() const { return v2 ? v2->origin() : v1->origin(); }
    std::uint32_t version() const { return v2 ? 2 : 1; }
    // Header, directory, resident levels and the subtree table.
    std::size_t base_bytes() const { return base; }
    // base_bytes plus the subtrees held now, and the largest such total so far.
    std::size_t resident_bytes() const { return base + used; }
    std::size_t peak_bytes() const { return high_water; }
    std::size_t cached_subtrees() const { return pool.size() - spare.size(); }
    // Subtree hits and misses at level six, evictions, and every byte read from
    // the file since opening it.
    const counters& stats() const { return counts; }

    std::optional<std::array<std::uint8_t,8>> sample(coord p) {
        int level = 0;
        return sample(p,level);
    }
    // As sample. On a miss, level is k when the cell lies in an empty node of side 2^k.
    std::optional<std::array<std::uint8_t,8>> sample(coord p, int& level) {
        const auto leaf = detail::descend(depth,root,[&](std::uint32_t key) -> const detail::subtree_view& {
            return subtree(key);
        },bool(v2),p,level);
        if (!leaf) return {};
        std::array<std::uint8_t,8> result{};
        std::copy_n(leaf,8,result.begin());
        return result;
    }
    // Grid-space ray with the traversal of tree::cast.
    std::optional<sample_hit> cast(point p, point d, cast_stats* stats = nullptr) {
        std::array<std::uint8_t,8> found{};
        const auto distance = detail::march(side(),p,d,[&](coord cell, int& level) {
            const auto value = sample(cell,level);
            if (value) found = *value;
            return value.has_value();
        },stats);
        if (!distance) return {};
        return sample_hit{found,*distance};
    }
private:
    counters counts;
};
} // namespace svo
