#pragma once
#include "svo.hpp"

namespace svo {
using world_point = std::array<double,3>;

struct world_hit {
    coord cell;
    // Outward signs of all faces crossed at entry. A strict interior start has
    // no entry face. Edge and corner ties have two or three nonzero components.
    coord entry_faces;
    world_point position_m;
    double distance_m;
    // Owned value, valid even if a file-backed reader evicts the hit subtree.
    std::array<std::uint8_t,8> attribute;
};

namespace detail {
inline std::optional<std::array<std::uint8_t,8>> world_sample(const tree& reader, coord p, int& level) {
    const auto index = reader.find(p,level);
    if (!index) return {};
    std::array<std::uint8_t,8> value{};
    std::copy_n(reader.attribute(*index).begin(),8,value.begin());
    return value;
}
template<class Reader>
auto world_sample(Reader& reader, coord p, int& level) -> decltype(reader.sample(p,level)) {
    return reader.sample(p,level);
}
} // namespace detail

// Bounded occupancy query shared by tree, disk_tree, chunk_stream and paged_tree.
// Both endpoints count. A ray on a moving-axis plane takes the cell ahead.
// A parallel axis owns its lower plane but excludes its upper plane.
// Invalid rays return no hit. Reader failures propagate to the host as usual.
template<class Reader>
std::optional<world_hit> cast_world(Reader& reader, world_point origin_m, world_point direction,
                                    double max_distance_m, cast_stats* stats = nullptr) {
    if (!(max_distance_m >= 0) || !std::isfinite(max_distance_m)) return {};
    double scale = 0;
    for (int k = 0; k < 3; ++k) {
        if (!std::isfinite(origin_m[k]) || !std::isfinite(direction[k])) return {};
        scale = std::max(scale,std::abs(direction[k]));
    }
    if (scale == 0) return {};
    // Rescale by a power of two before taking the length. This keeps finite
    // directions usable even at the extremes and preserves exact grid ties.
    const int exponent = std::ilogb(scale);
    for (auto& v : direction) v = std::scalbn(v,-exponent);
    const double length = std::hypot(direction[0],direction[1],direction[2]);
    const int side = reader.side();
    const double edge = reader.cell();
    const auto base = reader.origin();
    const auto plane = [&](int k,int i) { return base[k] + edge*i; };
    const auto crossing = [&](int k,int i) { return (plane(k,i)-origin_m[k])/direction[k]; };

    constexpr auto inf = std::numeric_limits<double>::infinity();
    double enter = 0, leave = inf;
    coord step{}, cell{}, faces{};
    world_point next{inf,inf,inf};
    for (int k = 0; k < 3; ++k) {
        // The host's Double coordinates must be able to resolve a whole cell.
        if (!(plane(k,0) < plane(k,1) && plane(k,side-1) < plane(k,side))) return {};
        if (direction[k] == 0) {
            if (origin_m[k] < plane(k,0) || origin_m[k] >= plane(k,side)) return {};
            continue;
        }
        step[k] = direction[k] > 0 ? 1 : -1;
        const auto a = crossing(k,0), b = crossing(k,side);
        enter = std::max(enter,std::min(a,b));
        leave = std::min(leave,std::max(a,b));
    }
    if (!(enter < leave) || enter*length > max_distance_m) return {};

    // Find the last plane already crossed on each axis. Comparing plane times
    // avoids a fixed epsilon that could jump a very thin visible interval.
    for (int k = 0; k < 3; ++k) {
        int low = 0, high = side;
        while (low+1 < high) {
            const int mid = (low+high)/2;
            const bool passed = step[k] ? crossing(k,step[k]<0 ? side-mid : mid) <= enter
                                        : plane(k,mid) <= origin_m[k];
            if (passed) low = mid;
            else high = mid;
        }
        cell[k] = step[k]<0 ? side-1-low : low;
        if (step[k]) {
            if (crossing(k,cell[k]+(step[k]<0)) == enter) faces[k] = -step[k];
            next[k] = crossing(k,cell[k]+(step[k]>0));
        }
    }

    const bool skip = !stats || stats->skip_empty;
    int empty = 0;
    coord box{};
    for (int i = 0; i <= 3*side; ++i) {
        if (stats) ++stats->cells;
        if (!empty || (cell[0] >> empty) != box[0] || (cell[1] >> empty) != box[1]
            || (cell[2] >> empty) != box[2]) {
            if (stats) ++stats->lookups;
            int level = 0;
            if (const auto value = detail::world_sample(reader,cell,level)) {
                world_point position{};
                for (int k = 0; k < 3; ++k) {
                    position[k] = faces[k] ? plane(k,cell[k]+(faces[k]>0))
                                           : std::fma(direction[k],enter,origin_m[k]);
                }
                return world_hit{cell,faces,position,enter*length,*value};
            }
            empty = skip ? level : 0;
            for (int k = 0; k < 3; ++k) box[k] = cell[k] >> empty;
        }
        enter = std::min({next[0],next[1],next[2]});
        if (enter >= leave || enter*length > max_distance_m) break;
        faces = {};
        for (int k = 0; k < 3; ++k) if (next[k] == enter) {
            cell[k] += step[k];
            if (cell[k] < 0 || cell[k] >= side) return {};
            faces[k] = -step[k];
            next[k] = crossing(k,cell[k]+(step[k]>0));
        }
    }
    return {};
}
} // namespace svo
