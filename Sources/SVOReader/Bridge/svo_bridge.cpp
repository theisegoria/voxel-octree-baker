#include "svo_bridge.h"
#include "../../../Runtime/svo_chunks.hpp"
#include "../../../Runtime/svo_world.hpp"
#include <cstring>
#include <exception>
#include <new>

struct svo_bridge_tree { svo::tree tree; };
struct svo_bridge_stream { svo::chunk_stream stream; };

namespace {
void report(char *message, size_t capacity, const char *text) {
    if (!message || capacity == 0) return;
    std::strncpy(message, text, capacity - 1);
    message[capacity - 1] = 0;
}
}

svo_bridge_tree *svo_bridge_open(const uint8_t *bytes, size_t count, char *message, size_t capacity) {
    try {
        if (!bytes) throw std::invalid_argument("no SVOB bytes");
        return new svo_bridge_tree{svo::tree(std::span<const std::uint8_t>(bytes, count))};
    } catch (const std::exception &error) {
        report(message, capacity, error.what());
    } catch (...) {
        report(message, capacity, "unknown SVOB reader failure");
    }
    return nullptr;
}

void svo_bridge_close(svo_bridge_tree *tree) { delete tree; }
int32_t svo_bridge_side(const svo_bridge_tree *tree) { return tree->tree.side(); }
uint32_t svo_bridge_count(const svo_bridge_tree *tree) { return tree->tree.count(); }
float svo_bridge_cell(const svo_bridge_tree *tree) { return tree->tree.cell(); }

void svo_bridge_origin(const svo_bridge_tree *tree, float origin[3]) {
    const auto value = tree->tree.origin();
    for (int k = 0; k < 3; ++k) origin[k] = value[k];
}

bool svo_bridge_lookup(const svo_bridge_tree *tree, int32_t x, int32_t y, int32_t z, uint32_t *index) {
    const auto found = tree->tree.lookup({x, y, z});
    if (!found) return false;
    if (index) *index = *found;
    return true;
}

bool svo_bridge_cast(const svo_bridge_tree *tree, const float origin[3], const float direction[3],
                     uint32_t *attribute, float *distance) {
    const auto found = tree->tree.cast({origin[0], origin[1], origin[2]}, {direction[0], direction[1], direction[2]});
    if (!found) return false;
    if (attribute) *attribute = found->attribute;
    if (distance) *distance = found->distance;
    return true;
}

bool svo_bridge_cast_world(const svo_bridge_tree *tree, const double origin_m[3], const double direction[3],
                           double max_distance_m, svo_bridge_world_hit *result) {
    if (!tree || !origin_m || !direction || !result) return false;
    const auto hit = svo::cast_world(tree->tree, {origin_m[0],origin_m[1],origin_m[2]},
                                     {direction[0],direction[1],direction[2]}, max_distance_m);
    if (!hit) return false;
    std::copy_n(hit->cell.begin(),3,result->cell);
    std::copy_n(hit->entry_faces.begin(),3,result->entry_faces);
    std::copy_n(hit->position_m.begin(),3,result->position_m);
    result->distance_m = hit->distance_m;
    std::copy_n(hit->attribute.begin(),8,result->attribute);
    return true;
}

svo_bridge_stream *svo_bridge_stream_open(const char *path, char *message, size_t capacity) {
    try {
        if (!path) throw std::invalid_argument("no SVOB path");
        return new svo_bridge_stream{svo::chunk_stream(std::filesystem::path(path))};
    } catch (const std::exception &error) {
        report(message, capacity, error.what());
    } catch (...) {
        report(message, capacity, "unknown SVOB reader failure");
    }
    return nullptr;
}

void svo_bridge_stream_close(svo_bridge_stream *stream) { delete stream; }
int32_t svo_bridge_stream_side(const svo_bridge_stream *stream) { return stream->stream.side(); }
uint32_t svo_bridge_stream_generation(const svo_bridge_stream *stream) { return stream->stream.generation(); }
uint32_t svo_bridge_stream_entries(const svo_bridge_stream *stream) { return stream->stream.entries(); }
bool svo_bridge_stream_solid(const svo_bridge_stream *stream) { return stream->stream.solid(); }

int32_t svo_bridge_stream_sample(svo_bridge_stream *stream, int32_t x, int32_t y, int32_t z, uint8_t attribute[8]) {
    try {
        const auto found = stream->stream.sample({x, y, z});
        if (!found) return 0;
        std::memcpy(attribute, found->data(), 8);
        return 1;
    } catch (...) {
        return -1;
    }
}

uint32_t svo_bridge_crc32(const uint8_t *bytes, size_t count) {
    return svo::chunk_stream::crc32(std::span<const std::uint8_t>(bytes, count));
}
