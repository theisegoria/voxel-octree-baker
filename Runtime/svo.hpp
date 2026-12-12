#pragma once
#include <algorithm>
#include <array>
#include <bit>
#include <cmath>
#include <cstdint>
#include <limits>
#include <optional>
#include <span>
#include <stdexcept>

namespace svo {
using point = std::array<float, 3>;
using coord = std::array<int, 3>;
struct hit {
    std::uint32_t attribute;
    float distance;
};

// The caller retains ownership of an immutable mapping for the lifetime of tree.
class tree {
    std::span<const std::uint8_t> bytes;
    std::uint32_t depth_, nodes_, leaves_, attributes_;
    std::uint32_t word(std::size_t offset) const {
        return std::uint32_t(bytes[offset]) | (std::uint32_t(bytes[offset+1]) << 8)
            | (std::uint32_t(bytes[offset+2]) << 16) | (std::uint32_t(bytes[offset+3]) << 24);
    }
public:
    explicit tree(std::span<const std::uint8_t> data) : bytes(data) {
        if (bytes.size() < 128 || word(0) != 0x424f5653u || word(4) != 1 || word(8) != 128)
            throw std::invalid_argument("unsupported SVOB header");
        depth_ = word(12);
        nodes_ = word(16);
        leaves_ = word(20);
        attributes_ = word(48);
        const auto directory = 128ull + 8ull*nodes_ + 8ull*leaves_;
        if (depth_ < 1 || depth_ > 10 || nodes_ == 0 || leaves_ == 0 || word(24) == 0
            || word(44) != 128 || 128ull + 8ull*nodes_ != attributes_ || word(52) != directory
            || directory + 24ull*word(24) != bytes.size() || !std::isfinite(cell()) || cell() <= 0)
            throw std::invalid_argument("inconsistent SVOB sections");
    }
    int side() const { return 1 << depth_; }
    std::uint32_t count() const { return leaves_; }
    float cell() const { return std::bit_cast<float>(word(28)); }
    point origin() const {
        return {std::bit_cast<float>(word(32)),std::bit_cast<float>(word(36)),std::bit_cast<float>(word(40))};
    }
    std::span<const std::uint8_t> attribute(std::uint32_t index) const {
        if (index >= leaves_) return {};
        return bytes.subspan(attributes_ + std::size_t(index)*8, 8);
    }
    std::optional<std::uint32_t> lookup(coord p) const {
        for (int v : p) if (v < 0 || v >= side()) return {};
        std::uint32_t index = 0;
        for (int k = int(depth_) - 1; k >= 0; --k) {
            const auto offset = 128 + std::size_t(index)*8;
            const auto child = ((p[0] >> k)&1) | (((p[1] >> k)&1)<<1) | (((p[2] >> k)&1)<<2);
            const auto bit = 1u << child;
            const auto mask = bytes[offset];
            if (!(mask & bit) || bytes[offset+1] != (k == 0 ? mask : 0)) return {};
            const auto slot = std::uint64_t(word(offset+4)) + std::popcount(mask & (bit-1));
            if (slot >= (k == 0 ? leaves_ : nodes_)) return {};
            index = std::uint32_t(slot);
        }
        return index;
    }
    // Input is in grid space. For a normalized direction distance is measured in cells.
    std::optional<hit> cast(point p, point d) const {
        constexpr auto infinity = std::numeric_limits<float>::infinity();
        float enter = 0, leave = infinity;
        point next{infinity,infinity,infinity}, delta = next;
        coord position{}, step{};
        for (int k = 0; k < 3; ++k) {
            if (!std::isfinite(p[k]) || !std::isfinite(d[k])) return {};
            if (d[k] == 0) {
                if (p[k] < 0 || p[k] >= side()) return {};
                continue;
            }
            const auto a = -p[k]/d[k], b = (side()-p[k])/d[k];
            enter = std::max(enter, std::min(a,b));
            leave = std::min(leave, std::max(a,b));
            step[k] = d[k] > 0 ? 1 : -1;
            delta[k] = std::abs(1.f/d[k]);
        }
        if (!(enter < leave) || !std::isfinite(leave)) return {};
        for (int k = 0; k < 3; ++k) {
            const float x = p[k] + (enter + 0.0001f) * d[k];
            if (!std::isfinite(x)) return {};
            position[k] = int(std::clamp(x, 0.f, float(side()-1)));
            if (step[k]) next[k] = (position[k] + (step[k]>0) - p[k])/d[k];
        }
        for (int i = 0; i <= 3*side(); ++i) {
            if (auto sample = lookup(position)) return hit{*sample,enter};
            enter = std::min({next[0],next[1],next[2]});
            if (enter >= leave) break;
            for (int k = 0; k < 3; ++k) if (next[k] <= enter) {
                position[k] += step[k];
                if (position[k] < 0 || position[k] >= side()) return {};
                next[k] += delta[k];
            }
        }
        return {};
    }
};
} // namespace svo
