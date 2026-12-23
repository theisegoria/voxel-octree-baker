#include "../../Runtime/svo_stream.hpp"
#include <chrono>
#include <cstring>
#include <iostream>
#include <iterator>
#include <random>
#include <string_view>

// paged <v1.svo> [<stream.svo>]
//   Seeded lookups and rays agree between the in-memory tree, disk_tree and
//   paged_tree, and, for a version 2 stream of the same scene, paged_tree on
//   the stream. Rays agree with and without empty-space skipping. Every cell is
//   checked as well up to 256 cells per axis.
// paged --miss-rays <v1.svo> <stream.svo>
//   Check both readers with repeated eviction on the carved cube.
// paged --bench <v1.svo> [<stream.svo>]
//   Time disk_tree against paged_tree budgets on coherent and random paths.
namespace {
using attribute = std::array<std::uint8_t,8>;
std::vector<std::uint8_t> load(const char* path) {
    std::ifstream file(path,std::ios::binary);
    return {std::istreambuf_iterator<char>(file),{}};
}
attribute copy(const svo::tree& full, std::uint32_t index) {
    attribute a{};
    std::ranges::copy(full.attribute(index),a.begin());
    return a;
}
bool same(float a, float b) { return std::memcmp(&a,&b,sizeof a) == 0; }

struct ray { svo::point origin, direction; };
svo::point unit(svo::point d) {
    const auto n = std::sqrt(d[0]*d[0]+d[1]*d[1]+d[2]*d[2]);
    return {d[0]/n,d[1]/n,d[2]/n};
}
// A pinhole camera outside the grid, scanned row by row: neighbouring rays are coherent.
std::vector<ray> camera(int side, int width) {
    const float s = float(side);
    const svo::point eye{-0.6f*s,1.4f*s,-0.9f*s}, centre{0.5f*s,0.5f*s,0.5f*s};
    const auto forward = unit({centre[0]-eye[0],centre[1]-eye[1],centre[2]-eye[2]});
    const auto right = unit({forward[2],0,-forward[0]});
    const svo::point up{right[1]*forward[2]-right[2]*forward[1],right[2]*forward[0]-right[0]*forward[2],
                        right[0]*forward[1]-right[1]*forward[0]};
    std::vector<ray> rays;
    for (int y=0;y<width;++y)
        for (int x=0;x<width;++x) {
            const float u = (x+0.5f)/float(width)*2-1, v = (y+0.5f)/float(width)*2-1;
            rays.push_back({eye,unit({forward[0]+0.6f*(u*right[0]+v*up[0]),forward[1]+0.6f*(u*right[1]+v*up[1]),
                                      forward[2]+0.6f*(u*right[2]+v*up[2])})});
        }
    return rays;
}
// Origins on a sphere around the grid, aimed at random interior points.
std::vector<ray> scattered(int side, std::size_t count, std::uint32_t seed) {
    std::mt19937 random(seed);
    std::normal_distribution<float> normal;
    std::uniform_real_distribution<float> inside(0,float(side));
    std::vector<ray> rays;
    const float s = float(side);
    while (rays.size() < count) {
        const auto around = unit({normal(random),normal(random),normal(random)});
        const svo::point o{0.5f*s+s*around[0],0.5f*s+s*around[1],0.5f*s+s*around[2]};
        const svo::point t{inside(random),inside(random),inside(random)};
        rays.push_back({o,unit({t[0]-o[0],t[1]-o[1],t[2]-o[2]})});
    }
    return rays;
}
// Occupied cells found by rays, in the order given or shuffled.
std::vector<svo::coord> surface(const svo::tree& full, const std::vector<ray>& rays) {
    std::vector<svo::coord> cells;
    for (const auto& r:rays) if (const auto h = full.cast(r.origin,r.direction)) {
        svo::coord c{};
        bool found = false;
        // The hit cell is the occupied cell just past the entry distance.
        for (float t : {h->distance+0.0001f,h->distance+0.01f,h->distance}) {
            for (int k=0;k<3;++k) c[k] = std::clamp(int(r.origin[k]+t*r.direction[k]),0,full.side()-1);
            if (full.lookup(c)) { found = true; break; }
        }
        if (found) cells.push_back(c);
    }
    return cells;
}
std::vector<svo::coord> uniform(int side, std::size_t count, std::uint32_t seed) {
    std::mt19937 random(seed);
    std::uniform_int_distribution<int> cell(0,side-1);
    std::vector<svo::coord> cells(count);
    for (auto& c:cells) c = {cell(random),cell(random),cell(random)};
    return cells;
}
// A random walk of unit steps that restarts at a surface cell after leaving the grid.
std::vector<svo::coord> walk(int side, const std::vector<svo::coord>& starts, std::size_t count, std::uint32_t seed) {
    if (starts.empty()) return {};
    std::mt19937 random(seed);
    std::uniform_int_distribution<int> axis(0,2), sign(0,1);
    std::uniform_int_distribution<std::size_t> pick(0,starts.size()-1);
    std::vector<svo::coord> cells;
    auto at = starts[pick(random)];
    while (cells.size() < count) {
        cells.push_back(at);
        at[std::size_t(axis(random))] += sign(random) ? 1 : -1;
        for (int v:at) if (v<0 || v>=side) { at = starts[pick(random)]; break; }
    }
    return cells;
}
// Row-major scans of whole XZ slabs at seeded heights.
std::vector<svo::coord> slabs(int side, int count, std::uint32_t seed) {
    std::mt19937 random(seed);
    std::uniform_int_distribution<int> height(0,side-1);
    std::vector<svo::coord> cells;
    for (int s=0;s<count;++s) {
        const int y = height(random);
        for (int z=0;z<side;++z) for (int x=0;x<side;++x) cells.push_back({x,y,z});
    }
    return cells;
}

// Allow twice the largest payload in addition to each reader's resident data.
std::size_t subtree_budget(const std::vector<std::uint8_t>& data) {
    std::uint64_t largest = 0;
    const auto word = [&](std::size_t i) { return svo::detail::le32(data,i); };
    for (std::uint64_t r = 1; r < word(24); ++r) {
        const auto at = word(52) + 24*r;
        largest = std::max<std::uint64_t>(largest,8ull*(std::uint64_t(word(at+12))+word(at+20)));
    }
    return 2*largest;
}

// Time opening the reader and tracing rays entering at random faces. Check
// distances and attributes afterwards, including cells behind the first hit.
int miss_rays(const char* snapshot, const char* stream) {
    const auto data = load(snapshot);
    const svo::tree full(data);
    const auto capacity = subtree_budget(data);
    if (!capacity) return 2;
    const auto side = unsigned(full.side());
    std::mt19937 random(21);
    std::vector<ray> rays(20000);
    for (auto& r:rays) {
        const auto axis = random()%3;
        const bool positive = (random()&1) != 0;
        r.origin[axis] = positive ? -1.f : float(side+1);
        r.direction[axis] = positive ? 1.f : -1.f;
        for (unsigned k=1;k<=2;++k) r.origin[(axis+k)%3] = float(random()%side)+0.5f;
    }
    const auto interior = uniform(full.side(),4096,29);
    for (unsigned version:{1u,2u}) {
        const auto path = version == 1 ? snapshot : stream;
        const auto limit = svo::paged_tree(path).base_bytes() + capacity;
        std::vector<std::optional<svo::sample_hit>> results;
        results.reserve(rays.size());
        const auto start = std::chrono::steady_clock::now();
        svo::paged_tree reader(path,limit);
        for (const auto& r:rays) results.push_back(reader.cast(r.origin,r.direction));
        const std::chrono::duration<double,std::milli> ms = std::chrono::steady_clock::now()-start;
        const auto stats = reader.stats();
        if (reader.version()!=version || reader.side()!=full.side() ||
            reader.cell()!=full.cell() || reader.origin()!=full.origin()) return 2;
        std::size_t hits = 0;
        for (std::size_t i=0;i<rays.size();++i) {
            const auto expected = full.cast(rays[i].origin,rays[i].direction);
            const auto& result = results[i];
            if (result.has_value() != expected.has_value()) return 1;
            if (!expected) continue;
            ++hits;
            if (!same(result->distance,expected->distance) || result->attribute!=copy(full,expected->attribute)) return 1;
        }
        for (const auto& cell:interior) {
            const auto expected = full.lookup(cell);
            const auto actual = reader.sample(cell);
            if (expected.has_value()!=actual.has_value() || (expected && *actual!=copy(full,*expected))) return 1;
        }
        if (reader.peak_bytes()>limit || !stats.evictions || !stats.hits || !stats.misses) return 1;
        std::cout << "Random face rays v" << version << ": " << rays.size() << " rays, " << hits
                  << " hits, " << stats.misses << " subtree misses, " << stats.hits << " subtree hits, "
                  << stats.evictions << " evictions, " << limit << " budget bytes, "
                  << stats.bytes_read << " read bytes, " << ms.count() << " ms\n";
    }
    return 0;
}

int check(int argc, char** argv) {
    const auto data = load(argv[1]);
    const svo::tree full(data);
    const int side = full.side();
    svo::disk_tree disk(argv[1]);
    svo::paged_tree probe(argv[1]);
    svo::paged_tree paged(argv[1],probe.base_bytes() + subtree_budget(data));
    std::optional<svo::paged_tree> stream;
    if (argc == 3) {
        stream.emplace(argv[2]);
        if (stream->version() != 2 || stream->side() != side) return 2;
    }
    if (paged.version() != 1 || paged.side() != side || disk.side() != side) return 2;
    std::size_t lookups = 0;
    auto agree = [&](svo::coord c) {
        const auto expected = full.lookup(c);
        const auto a = disk.sample(c), b = paged.sample(c);
        if (expected.has_value() != a.has_value() || expected.has_value() != b.has_value()) return false;
        if (expected && (copy(full,*expected) != *a || *a != *b)) return false;
        if (stream) {
            const auto s = stream->sample(c);
            if (s.has_value() != expected.has_value() || (s && *s != *a)) return false;
        }
        int level = 0;
        if (!expected) {
            // Every cell of a reported empty node is empty.
            (void)full.find(c,level);
            int disk_level = 0, paged_level = 0;
            (void)disk.sample(c,disk_level);
            (void)paged.sample(c,paged_level);
            if (disk_level != level || paged_level != level) return false;
            if (level) {
                svo::coord corner{};
                for (int k=0;k<3;++k) corner[k] = ((c[k] >> level) << level) + ((c[k]+lookups) & ((1 << level)-1));
                if (full.lookup(corner)) return false;
            }
        }
        ++lookups;
        return true;
    };
    for (const auto& c:uniform(side,200000,7)) if (!agree(c)) return 1;
    const auto rays = scattered(side,20000,11), view = camera(side,128);
    for (const auto& c:walk(side,surface(full,rays),200000,13)) if (!agree(c)) return 1;
    if (side <= 256)
        for (int x=0;x<side;++x) for (int y=0;y<side;++y) for (int z=0;z<side;++z) if (!agree({x,y,z})) return 1;
    svo::cast_stats plain{.skip_empty = false}, skipped;
    std::size_t hits = 0, total = 0;
    for (const auto* set : {&rays,&view})
        for (const auto& r:*set) {
            const auto before = full.cast(r.origin,r.direction,&plain);
            const auto after = full.cast(r.origin,r.direction,&skipped);
            const auto fast = full.cast(r.origin,r.direction);
            const auto a = disk.cast(r.origin,r.direction), b = paged.cast(r.origin,r.direction);
            const auto s = stream ? stream->cast(r.origin,r.direction) : a;
            ++total;
            if (before.has_value() != after.has_value() || before.has_value() != fast.has_value()
                || before.has_value() != a.has_value() || before.has_value() != b.has_value()
                || before.has_value() != s.has_value()) return 1;
            if (!before) continue;
            ++hits;
            const auto bytes = copy(full,before->attribute);
            if (before->attribute != after->attribute || before->attribute != fast->attribute
                || !same(before->distance,after->distance) || !same(before->distance,fast->distance)
                || a->attribute != bytes || b->attribute != bytes || s->attribute != bytes
                || !same(a->distance,before->distance) || !same(b->distance,before->distance)
                || !same(s->distance,before->distance)) return 1;
        }
    if (skipped.cells != plain.cells || skipped.lookups > plain.lookups || plain.lookups != plain.cells) return 1;
    try {
        svo::paged_tree tooSmall(argv[1],152);
        return 1;
    } catch (const std::length_error&) {}
    std::cout << lookups << " lookups and " << total << " rays (" << hits << " hits) agree";
    if (stream) std::cout << ", including the version 2 stream";
    std::cout << ". Ray steps " << plain.cells << ", lookups " << plain.lookups << " without skipping and "
              << skipped.lookups << " with it. Paged reader: " << paged.stats().hits << " subtree hits, "
              << paged.stats().misses << " misses, " << paged.stats().evictions << " evictions, peak "
              << paged.peak_bytes() << " bytes.\n";
    return 0;
}

template<class Reader>
void lookups(Reader& reader, const std::vector<svo::coord>& cells, std::size_t& found) {
    for (const auto& c:cells) found += reader.sample(c).has_value();
}
template<class Reader>
void casts(Reader& reader, const std::vector<ray>& rays, std::size_t& found) {
    for (const auto& r:rays) found += reader.cast(r.origin,r.direction).has_value();
}

int bench(int argc, char** argv) {
    const auto data = load(argv[2]);
    const svo::tree full(data);
    const int side = full.side();
    const auto rays = scattered(side,20000,21);
    const auto view = camera(side,256);
    auto hits = surface(full,rays);
    if (hits.empty()) {
        std::cerr << "No occupied surface found for the seeded walk. Choose a denser fixture.\n";
        return 2;
    }
    auto shuffled = hits;
    std::shuffle(shuffled.begin(),shuffled.end(),std::mt19937(5));
    const auto steps = walk(side,hits,2000000,23), scan = slabs(side,4,29), random = uniform(side,2000000,31);
    struct pattern { const char* name; const std::vector<svo::coord>* cells; const std::vector<ray>* rays; };
    const pattern patterns[] = {
        {"camera rays",nullptr,&view}, {"scattered rays",nullptr,&rays},
        {"slab scan",&scan,nullptr}, {"surface walk",&steps,nullptr},
        {"shuffled surface",&shuffled,nullptr}, {"uniform cells",&random,nullptr}};
    std::cout << "file " << data.size() << " bytes, side " << side << ", " << full.count() << " leaves\n";
    std::cout << "pattern\tqueries\treader\tbudget MiB\tms\tsubtree reads\thit rate\tMB read\tpeak MB\n";
    std::array<std::size_t,std::size(patterns)> reference{};
    for (int f = 2; f < argc; ++f) {
        for (std::size_t i=0;i<std::size(patterns);++i) {
            const auto& p = patterns[i];
            const auto queries = p.cells ? p.cells->size() : p.rays->size();
            auto report = [&](const char* name, double budget, double ms, std::uint64_t reads, double rate,
                              std::uint64_t read, std::size_t peak) {
                std::cout << p.name << '\t' << queries << '\t' << name << '\t' << budget << '\t' << ms << '\t'
                          << reads << '\t' << rate << '\t' << read/1e6 << '\t' << peak/1e6 << '\n';
            };
            auto& expected = reference[i];
            if (f == 2) {
                svo::disk_tree disk(argv[f]);
                const auto start = std::chrono::steady_clock::now();
                if (p.cells) lookups(disk,*p.cells,expected); else casts(disk,*p.rays,expected);
                const std::chrono::duration<double,std::milli> ms = std::chrono::steady_clock::now()-start;
                report("disk_tree",8,ms.count(),disk.chunk_reads()-1,-1,disk.bytes_read(),disk.peak_bytes());
            }
            for (const std::size_t mib : {1,4,16,64,256}) {
                std::optional<svo::paged_tree> opened;
                try { opened.emplace(argv[f],mib << 20); } catch (const std::length_error&) { continue; }
                auto& paged = *opened;
                std::size_t found = 0;
                const auto start = std::chrono::steady_clock::now();
                if (p.cells) lookups(paged,*p.cells,found); else casts(paged,*p.rays,found);
                const std::chrono::duration<double,std::milli> ms = std::chrono::steady_clock::now()-start;
                if (found != expected) {
                    std::cerr << p.name << " returned " << found << " hits for " << argv[f]
                              << ", expected " << expected << " from the v1 snapshot.\n";
                    return 1;
                }
                const auto& s = paged.stats();
                const double rate = s.hits + s.misses ? double(s.hits)/double(s.hits+s.misses) : 1;
                report(paged.version() == 2 ? "paged v2" : "paged v1",double(mib),ms.count(),s.misses,rate,
                       s.bytes_read,paged.peak_bytes());
            }
        }
    }
    svo::cast_stats plain{.skip_empty = false}, skipped;
    for (const auto* set : {&view,&rays}) {
        for (auto* stats : {&plain,&skipped}) {
            const auto start = std::chrono::steady_clock::now();
            std::size_t found = 0;
            for (const auto& r:*set) found += full.cast(r.origin,r.direction,stats).has_value();
            const std::chrono::duration<double,std::milli> ms = std::chrono::steady_clock::now()-start;
            std::cout << "tree::cast " << (set == &view ? "camera" : "scattered") << (stats == &plain ? " plain" : " skipping")
                      << '\t' << found << " hits\t" << ms.count() << " ms\n";
        }
    }
    std::cout << "steps " << plain.cells << ", lookups plain " << plain.lookups << ", skipping " << skipped.lookups << '\n';
    return 0;
}
}

int main(int argc, char** argv) {
    if (argc >= 2 && std::string_view(argv[1]) == "--miss-rays") return argc == 4 ? miss_rays(argv[2],argv[3]) : 2;
    if (argc >= 3 && std::string_view(argv[1]) == "--bench") return bench(argc,argv);
    if (argc != 2 && argc != 3) return 2;
    return check(argc,argv);
}
