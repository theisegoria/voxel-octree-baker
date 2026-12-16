// C interface to the portable SVOB readers in Runtime/svo.hpp and Runtime/svo_chunks.hpp.
// The readers are included unchanged. Every function is safe to call from any thread for a
// tree; a stream reader must stay on one thread at a time.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct svo_bridge_tree svo_bridge_tree;
typedef struct svo_bridge_stream svo_bridge_stream;

// Opens a view over version 1 bytes. The caller keeps the bytes alive and unchanged until
// svo_bridge_close. Returns NULL and writes a message when the reader rejects the header.
svo_bridge_tree *svo_bridge_open(const uint8_t *bytes, size_t count, char *message, size_t capacity);
void svo_bridge_close(svo_bridge_tree *tree);
int32_t svo_bridge_side(const svo_bridge_tree *tree);
uint32_t svo_bridge_count(const svo_bridge_tree *tree);
float svo_bridge_cell(const svo_bridge_tree *tree);
void svo_bridge_origin(const svo_bridge_tree *tree, float origin[3]);
bool svo_bridge_lookup(const svo_bridge_tree *tree, int32_t x, int32_t y, int32_t z, uint32_t *index);
// Grid-space ray. For a unit direction the distance is in cells.
bool svo_bridge_cast(const svo_bridge_tree *tree, const float origin[3], const float direction[3],
                     uint32_t *attribute, float *distance);

// Metre-space query against the immutable view (including flattened streams).
// On a miss or invalid request the result is left untouched.
typedef struct svo_bridge_world_hit {
    int32_t cell[3], entry_faces[3];
    double position_m[3], distance_m;
    uint8_t attribute[8];
} svo_bridge_world_hit;
bool svo_bridge_cast_world(const svo_bridge_tree *tree, const double origin_m[3], const double direction[3],
                           double max_distance_m, svo_bridge_world_hit *result);

// File-backed reader for a version 2 stream.
svo_bridge_stream *svo_bridge_stream_open(const char *path, char *message, size_t capacity);
void svo_bridge_stream_close(svo_bridge_stream *stream);
int32_t svo_bridge_stream_side(const svo_bridge_stream *stream);
uint32_t svo_bridge_stream_generation(const svo_bridge_stream *stream);
uint32_t svo_bridge_stream_entries(const svo_bridge_stream *stream);
bool svo_bridge_stream_solid(const svo_bridge_stream *stream);
// 1 for an occupied cell (eight attribute bytes written), 0 for an empty cell, -1 when the reader failed.
int32_t svo_bridge_stream_sample(svo_bridge_stream *stream, int32_t x, int32_t y, int32_t z, uint8_t attribute[8]);
uint32_t svo_bridge_crc32(const uint8_t *bytes, size_t count);

#ifdef __cplusplus
}
#endif
