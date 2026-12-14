#pragma once
#include "svo.hpp"
#include <charconv>
#include <string_view>

// The exact binary PLY layout exported by removed-cells. This is deliberately
// narrower than a general PLY parser. The caller owns the immutable file bytes.
namespace svo {
class removed_cells {
public:
    struct sample {
        std::array<double,3> centre;
        std::array<std::uint8_t,3> colour;
        std::uint8_t roughness;
        std::uint32_t morton;
        coord position() const {
            coord result{};
            for (int bit=0; bit<10; ++bit)
                for (int axis=0; axis<3; ++axis)
                    result[axis] |= int((morton >> (3*bit+axis)) & 1u) << bit;
            return result;
        }
    };

    explicit removed_cells(std::span<const std::uint8_t> data) {
        require(data.size() >= 200);
        std::string_view header(reinterpret_cast<const char*>(data.data()),std::min<std::size_t>(data.size(),1024));
        const auto start = header.size();
        auto match = [&](std::string_view literal) {
            require(header.starts_with(literal));
            header.remove_prefix(literal.size());
        };
        auto read = [&](auto& target) {
            auto result = std::from_chars(header.data(),header.data()+header.size(),target);
            require(result.ec == std::errc{});
            header.remove_prefix(std::size_t(result.ptr-header.data()));
        };
        match("ply\nformat binary_little_endian 1.0\ncomment Voxel Octree Baker removed cells\n"
              "comment units metres\ncomment sequence ");
        read(sequence_);
        match("\ncomment cell_m ");
        read(cell_);
        match("\ncomment origin_m ");
        read(origin_[0]); match(" "); read(origin_[1]); match(" "); read(origin_[2]);
        match("\nelement vertex ");
        std::uint32_t count{};
        read(count);
        match("\nproperty double x\nproperty double y\nproperty double z\n"
              "property uchar red\nproperty uchar green\nproperty uchar blue\n"
              "property uchar roughness\nproperty uint morton\nend_header\n");
        require(sequence_>0 && sequence_<=128 && count<=2'000'000 && cell_>0 && grid_number(cell_));
        for (const auto value:origin_) require(grid_number(value));
        records = data.subspan(start-header.size());
        require(records.size()==std::size_t(count)*stride);
        std::uint32_t previous = 0;
        for (std::uint32_t i=0; i<count; ++i) {
            const sample s=at(i);
            require((!i || s.morton>previous) && s.morton<(1u<<30));
            previous=s.morton;
            const coord p=s.position();
            for (int k=0; k<3; ++k)
                require(s.centre[k]==origin_[k]+(p[k]+0.5)*cell_);
        }
    }

    std::uint32_t sequence() const { return sequence_; }
    std::size_t count() const { return records.size()/stride; }
    double cell() const { return cell_; }
    const std::array<double,3>& origin() const { return origin_; }
    sample at(std::size_t index) const {
        if (index>=count()) throw std::out_of_range("removed cell index");
        const auto* p=records.data()+index*stride;
        auto packed = [&](int offset) {
            std::uint64_t result=0;
            for (int i=0; i<8; ++i) result |= std::uint64_t(p[offset+i]) << (i*8);
            return result;
        };
        return {{std::bit_cast<double>(packed(0)),std::bit_cast<double>(packed(8)),std::bit_cast<double>(packed(16))},
                {p[24],p[25],p[26]},p[27],std::uint32_t(packed(24)>>32)};
    }

private:
    static constexpr std::size_t stride=32;
    std::span<const std::uint8_t> records;
    std::uint32_t sequence_{};
    double cell_{};
    std::array<double,3> origin_{};
    static bool grid_number(double value) {
        return std::isfinite(value) && std::abs(value)<=std::numeric_limits<float>::max() &&
               value==static_cast<double>(static_cast<float>(value));
    }
    static void require(bool ok) {
        if (!ok) throw std::invalid_argument("invalid Voxel Octree Baker removed-cells PLY");
    }
};
} // namespace svo
