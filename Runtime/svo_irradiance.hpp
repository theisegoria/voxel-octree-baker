// Voxel Octree Baker. Apache-2.0.
// A non-owning view. Keep the lighting bytes alive and immutable for its lifetime.
#pragma once
#include "svo_chunks.hpp"

namespace svo {
class irradiance {
    std::span<const std::uint8_t> data_;
    std::uint32_t leaves_ = 0;
    static std::uint32_t word(std::span<const std::uint8_t> b, std::size_t i) {
        return b[i] | (std::uint32_t(b[i+1]) << 8) | (std::uint32_t(b[i+2]) << 16)
            | (std::uint32_t(b[i+3]) << 24);
    }
    std::uint32_t read(std::size_t i) const { return word(data_,i); }
    float value(std::size_t i) const { return std::bit_cast<float>(read(i)); }
public:
    // Pass the exact version 1 Scene.svo and Scene.svolight from the same export.
    // The CRC binds the sidecar to the physical order of attributes in that tree.
    irradiance(std::span<const std::uint8_t> scene, std::span<const std::uint8_t> light) : data_(light) {
        const tree model(scene);
        leaves_ = model.count();
        if (data_.size() != 64ull + 16ull * leaves_ || read(0) != 0x494c5653 || read(4) != 1 ||
            read(8) != 64 || read(12) != 16 || read(16) != leaves_ || read(20) == 0 || read(20) > leaves_ ||
            read(24) < 1 || read(24) > 3 || read(28) == 0 || read(28) > 32 ||
            (read(24) == 1 && read(28) > 8) || (read(24) == 2 && read(28) <= 8) ||
            read(44) || read(48) || read(52) || read(56) ||
            chunk_stream::crc32(data_.first(60)) != read(60) ||
            chunk_stream::crc32(scene) != read(32) ||
            chunk_stream::crc32(data_.subspan(64)) != read(40))
            throw std::invalid_argument("invalid or mismatched SVLI file");
        std::uint32_t present = 0;
        for (std::size_t i=64; i<data_.size(); i+=16) {
            const auto flag = read(i+12);
            if (flag > 1) throw std::invalid_argument("invalid SVLI presence flag");
            present += flag;
            for (std::size_t j=i; j<i+12; j+=4) {
                const float x = value(j);
                if ((!flag && read(j)) || !std::isfinite(x) || x < 0)
                    throw std::invalid_argument("invalid SVLI sample");
            }
        }
        if (present != read(20)) throw std::invalid_argument("incorrect SVLI sample count");
    }
    std::uint32_t sampled() const { return read(20); }
    std::uint32_t field_version() const { return read(24); }
    std::uint32_t layers() const { return read(28); }
    std::uint32_t field_crc32() const { return read(36); }

    // Index from tree::lookup or tree::cast. No value means the leaf was
    // outside the field or the index was out of range. Zero is a valid sample.
    std::optional<point> lookup(std::uint32_t attribute) const {
        if (attribute >= leaves_) return {};
        const auto i = 64 + std::size_t(attribute)*16;
        if (!read(i+12)) return {};
        return point{value(i),value(i+4),value(i+8)};
    }
};
} // namespace svo
