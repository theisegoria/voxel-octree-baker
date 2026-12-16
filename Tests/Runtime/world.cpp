// world snapshot.svo stream.svo [--range-study|--stress|--cavity]
// The optional short-probe study expects Examples/Grazing.obj at 1 cm.
#include "../../Runtime/svo_world.hpp"
#include "../../Runtime/svo_stream.hpp"
#include <iostream>
#include <iterator>
#include <random>
#include <string_view>

namespace {
using bytes = std::vector<std::uint8_t>;
using point = svo::world_point;
using coord = svo::coord;
using result = std::optional<svo::world_hit>;

void require(bool valid, const char* reason) {
    if (!valid) throw std::runtime_error(reason);
}

bytes load(const char* path) {
    std::ifstream file(path,std::ios::binary);
    require(file.good(),"unreadable snapshot");
    return {std::istreambuf_iterator<char>(file),{}};
}

struct voxel {
    point low, high;
    coord cell;
    std::uint32_t index;
    std::array<std::uint8_t,8> attribute;
};

// Enumerate the v1 node lists in stored order. No DDA or coordinate lookup.
void collect(const bytes& data,const svo::tree& tree,std::vector<voxel>& list,
             std::uint32_t node,coord corner,int size) {
    const auto at = 128ull + 8ull*node;
    const unsigned mask = data.at(at);
    std::uint32_t slot = 0;
    for (int k=7;k>=4;--k) slot = (slot<<8) | data.at(at+k);
    const int half = size/2;
    for (int child=0;child<8;++child) {
        if (!(mask & (1u<<child))) continue;
        auto cell = corner;
        for (int k=0;k<3;++k) if (child & (1<<k)) cell[k] += half;
        if (half>1) {
            collect(data,tree,list,slot,cell,half);
        } else {
            voxel v{{},{},cell,slot,{}};
            const auto attr = tree.attribute(slot);
            require(attr.size()==8,"bad test leaf");
            std::copy_n(attr.begin(),8,v.attribute.begin());
            for (int k=0;k<3;++k) {
                v.low[k] = tree.origin()[k]+double(tree.cell())*cell[k];
                v.high[k] = v.low[k]+tree.cell();
            }
            list.push_back(v);
        }
        ++slot;
    }
}

// Independent reference: intersect each occupied cell's box directly,
// keeping a positive-length interval and the nearest inclusive entry.
result boxes(std::span<const voxel> list,point eye,point direction,double limit) {
    const double length = std::sqrt(direction[0]*direction[0]+direction[1]*direction[1]+direction[2]*direction[2]);
    result best;
    for (const auto& v : list) {
        double first = 0, last = std::numeric_limits<double>::infinity();
        coord faces{};
        for (int k=0;k<3;++k) {
            if (direction[k] == 0) {
                if (eye[k]<v.low[k] || eye[k]>=v.high[k]) { last=0; break; }
                continue;
            }
            const bool reverse = direction[k]<0;
            const double in = ((reverse ? v.high[k] : v.low[k])-eye[k])/direction[k];
            const double out = ((reverse ? v.low[k] : v.high[k])-eye[k])/direction[k];
            if (in > first) { first = in; faces = {}; }
            if (in == first) faces[k] = reverse ? 1 : -1;
            last = std::min(last,out);
            if (last <= first) break;
        }
        const double distance = first*length;
        if (last <= first || distance > limit || (best && distance >= best->distance_m)) continue;
        point position{};
        for (int k=0;k<3;++k) position[k] = eye[k]+direction[k]*first;
        best = svo::world_hit{v.cell,faces,position,distance,v.attribute};
    }
    return best;
}

// For heavy scenes split boxes by median along the longest occupied axis.
// This index is independent of SVOB child links and the reader's DDA.
class box_index {
    struct range {
        point low, high;
        std::size_t first, count, right;
    };
    std::vector<range> index;
    std::vector<voxel>& cells;
    void build(std::size_t first,std::size_t count) {
        const auto id = index.size();
        range node{cells[first].low,cells[first].high,first,count,0};
        for (std::size_t i=first+1;i<first+count;++i)
            for (int k=0;k<3;++k) {
                node.low[k] = std::min(node.low[k],cells[i].low[k]);
                node.high[k] = std::max(node.high[k],cells[i].high[k]);
            }
        index.push_back(node);
        if (count<=16) return;
        int axis = 0;
        for (int k=1;k<3;++k)
            if (node.high[k]-node.low[k] > node.high[axis]-node.low[axis]) axis = k;
        auto start = cells.begin()+std::ptrdiff_t(first);
        std::nth_element(start,start+count/2,start+count,[axis](const voxel& a,const voxel& b) {
            return a.cell[axis]!=b.cell[axis] ? a.cell[axis]<b.cell[axis] : a.index<b.index;
        });
        build(first,count/2);
        index[id].right=index.size();
        build(first+count/2,count-count/2);
    }
public:
    explicit box_index(std::vector<voxel>& list):cells(list) { build(0,list.size()); }
    result cast(point eye,point d,double limit,std::size_t id=0) const {
        const auto& node=index[id];
        double first=0,last=std::numeric_limits<double>::infinity();
        for (int k=0;k<3;++k) {
            if (!d[k]) {
                if (eye[k]<node.low[k] || eye[k]>=node.high[k]) return {};
                continue;
            }
            const auto a=(node.low[k]-eye[k])/d[k], b=(node.high[k]-eye[k])/d[k];
            first=std::max(first,std::min(a,b));
            last=std::min(last,std::max(a,b));
            if (last<=first) return {};
        }
        if (!node.right) return boxes(std::span(cells).subspan(node.first,node.count),eye,d,limit);
        auto a=cast(eye,d,limit,id+1), b=cast(eye,d,limit,node.right);
        return !a || (b && b->distance_m<a->distance_m) ? b : a;
    }
};

double compare(const result& a,const result& b) {
    require(bool(a) == bool(b),"hit/miss disagrees");
    if (!a) return 0;
    require(a->cell==b->cell && a->entry_faces==b->entry_faces,"cell or faces disagree");
    require(a->attribute==b->attribute,"material disagrees");
    const auto error = std::abs(a->distance_m-b->distance_m);
    require(error <= 1e-11*std::max(1.,b->distance_m),"distance disagrees");
    for (int k=0;k<3;++k)
        require(std::abs(a->position_m[k]-b->position_m[k]) <= 1e-11*std::max(1.,std::abs(b->position_m[k])),
                "position disagrees");
    return error;
}

// A camera in front of a depth-10 back sheet, with no surface inside the
// 0.5 m probe range. Longer probes must hit the sheet and read its subtrees.
void range_study(const char* path) {
    svo::paged_tree bounded(path), unbounded(path);
    require(bounded.side()==1024,"range study needs a depth-ten scene");
    const auto before = bounded.stats().bytes_read, other = unbounded.stats().bytes_read;
    const double edge = bounded.cell();
    const auto base = bounded.origin();
    svo::cast_stats short_stats{}, long_stats{};
    std::size_t n = 0;
    for (int i=0;i<32;++i) for (int j=0;j<32;++j) {
        point eye{0.6+0.01*i,0.55+0.01*j,2};
        require(!svo::cast_world(bounded,eye,{0,0,3},0.5,&short_stats),"unexpected near surface");
        svo::point grid{};
        for (int k=0;k<3;++k) grid[k] = float((eye[k]-base[k])/edge);
        const auto hit = unbounded.cast(grid,{0,0,1},&long_stats);
        require(hit && hit->distance*edge>5.9,"missing back sheet");
        ++n;
    }
    const auto reads = bounded.stats().bytes_read-before, full = unbounded.stats().bytes_read-other;
    require(reads==0 && full>0 && short_stats.cells<long_stats.cells,"range bound failed to avoid reads");
    std::cout << "v" << bounded.version() << " short rays " << n << ", additional bytes " << reads << " vs " << full
              << ", grid steps " << short_stats.cells << " vs " << long_stats.cells
              << ", lookups " << short_stats.lookups << " vs " << long_stats.lookups << '\n';
}

void verify(const char* image,const char* stream,bool stress,bool cavity) {
    const auto data = load(image);
    const svo::tree full(data);
    svo::disk_tree disk(image);
    svo::chunk_stream single(stream);
    svo::paged_tree v1(image), v2(stream);
    const auto base = full.origin();
    const double edge = full.cell(), width = edge*full.side();
    auto matches = [&](const auto& r) {
        return r.side()==full.side() && r.cell()==edge && r.origin()==base;
    };
    require(matches(disk) && matches(single) && matches(v1) && matches(v2),"transform mismatch");
    std::vector<voxel> list;
    list.reserve(full.count());
    collect(data,full,list,0,{},full.side());
    require(list.size()==full.count(),"incomplete reference");
    std::optional<box_index> index;
    if (stress) index.emplace(list);
    std::mt19937_64 rng(0x55667788);
    auto unit = [&] { return double(rng()>>11)*0x1p-53; };
    const int rays = stress ? 32768 : 2048;
    std::size_t thin=0, open_starts=0;
    std::array<int,4> category_hits{};
    std::size_t hits = 0, legacy_matched = 0, wrong_floor = 0, wrong_offset = 0;
    double max_error = 0;
    svo::cast_stats fast{}, plain{};
    plain.skip_empty = false;
    for (int i=0;i<rays;++i) {
        const auto& target = list[rng()%list.size()];
        point eye{}, d{};
        for (int k=0;k<3;++k) {
            const double aim = target.low[k]+edge*(0.1+0.8*unit());
            eye[k] = base[k]+width*(3*unit()-1);
            if (i%8==0 && k!=i/8%3) eye[k]=aim;
            if (i%23==0) eye[k] += (k==1 ? -400 : 400);
            d[k] = aim-eye[k];
        }
        double limit = i%4==0 ? 0.125*width : 1000+4*width;
        if (cavity) {
            // The bundled 5 cm cube with the central box cut on generation two.
            eye={0.5,0.5,0.5};
            for (auto& component:d) component=2*unit()-1;
            limit = (i%2==0) ? 0.2 : 1.0;
        } else if (stress) {
            const int axis = (i/4)%3, across=(axis+1)%3;
            const double sign = i%8<4 ? -1 : 1;
            point centre{};
            for (int k=0;k<3;++k) centre[k] = target.low[k]+0.5*edge;
            switch (i%4) {
            case 0: { // Camera 400 metres from the target, with occasional clipped probes.
                const double length=std::hypot(d[0],d[1],d[2]);
                for (int k=0;k<3;++k) {
                    eye[k] = centre[k]-400*d[k]/length;
                    d[k]=centre[k]-eye[k];
                }
                limit = (i%32==0) ? 1 : 500;
                break;
            }
            case 1: // Cross the target sheet within one billionth of a cell face.
                eye=centre;
                eye[axis] -= width;
                eye[across] = target.low[across]+sign*edge*1e-9;
                d={}; d[axis]=1; d[across]=sign*1e-13;
                break;
            case 2: { // From nearby air pockets as well as inside occupied cells.
                eye=centre;
                auto neighbour=target.cell;
                neighbour[axis] += int(sign);
                eye[axis] += sign*edge;
                if (neighbour[axis]>=0 && neighbour[axis]<full.side() && !full.lookup(neighbour)) ++open_starts;
                for (int k=0;k<3;++k) d[k]=centre[k]-eye[k]+(unit()-0.5)*edge;
                break;
            }
            default: // Isolate a one-voxel sheet along one axis when present.
                for (int attempt=0;attempt<128;++attempt) {
                    const auto& v = list[rng()%list.size()];
                    auto before=v.cell, after=v.cell;
                    --before[axis]; ++after[axis];
                    if (full.lookup(before) || full.lookup(after)) continue;
                    for (int k=0;k<3;++k) eye[k]=v.low[k]+0.5*edge;
                    eye[axis] += 0.75*sign*edge;
                    d={}; d[axis]=-sign;
                    limit = edge;
                    ++thin;
                    break;
                }
            }
        }
        const auto expected = index ? index->cast(eye,d,limit) : boxes(list,eye,d,limit);
        if (index && i<12) compare(expected,boxes(list,eye,d,limit));
        const auto hit = svo::cast_world(full,eye,d,limit,&fast);
        if (cavity) {
            require(single.generation()==2 && bool(hit)==bool(i%2),"unexpected cavity opening");
            if (hit) require(hit->distance_m>0.22 && hit->distance_m<0.40,"unexpected cavity distance");
        }
        max_error = std::max(max_error,compare(hit,expected));
        compare(svo::cast_world(full,eye,d,limit,&plain),expected);
        compare(svo::cast_world(disk,eye,d,limit),expected);
        compare(svo::cast_world(single,eye,d,limit),expected);
        compare(svo::cast_world(v1,eye,d,limit),expected);
        compare(svo::cast_world(v2,eye,d,limit),expected);
        if (!hit) continue;
        ++hits;
        ++category_hits[i%4];
        compare(svo::cast_world(full,eye,d,hit->distance_m),expected);
        if (hit->distance_m>0)
            require(!svo::cast_world(full,eye,d,std::nextafter(hit->distance_m,0.)),"probe overreached");
        // Compare two host-side guesses only when the old reader picked the
        // same exact leaf. This isolates reconstruction from traversal changes.
        svo::point grid{}, dir{};
        const auto length = std::hypot(d[0],d[1],d[2]);
        for (int k=0;k<3;++k) {
            grid[k] = float((eye[k]-base[k])/edge);
            dir[k] = float(d[k]/length);
        }
        const auto old = full.cast(grid,dir);
        if (!old || full.lookup(hit->cell)!=old->attribute) continue;
        ++legacy_matched;
        auto guessed = [&](float extra) {
            coord cell{};
            for (int k=0;k<3;++k)
                cell[k] = int(std::floor(grid[k]+(old->distance+extra)*dir[k]));
            return cell;
        };
        wrong_floor += guessed(0)!=hit->cell;
        wrong_offset += guessed(0.0001f)!=hit->cell;
    }
    require(hits>0 && hits<std::size_t(rays) && fast.cells==plain.cells && plain.cells==plain.lookups &&
            fast.lookups<=plain.lookups,"inconsistent counts");
    std::cout << image << " side " << full.side() << ", boxes " << list.size() << ", rays " << rays
              << ", hits " << hits << ", max error m " << max_error << ", matching old leaves "
              << legacy_matched << ", wrong floor " << wrong_floor << ", wrong offset " << wrong_offset << '\n';
    if (stress)
        std::cout << "Open neighbour starts " << open_starts << ", thin probes " << thin << ", hits by group "
                  << category_hits[0] << ' ' << category_hits[1] << ' ' << category_hits[2] << ' ' << category_hits[3] << '\n';
}
} // namespace

int main(int argc,char** argv) try {
    const bool stress = argc==4 && std::string_view(argv[3])=="--stress";
    const bool ranges = argc==4 && std::string_view(argv[3])=="--range-study";
    const bool cavity = argc==4 && std::string_view(argv[3])=="--cavity";
    if (argc!=3 && !ranges && !stress && !cavity) return 2;
    verify(argv[1],argv[2],stress,cavity);
    if (ranges) { range_study(argv[1]); range_study(argv[2]); }
    return 0;
} catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
}
