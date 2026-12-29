#ifndef CZSTD_SHIM_H
#define CZSTD_SHIM_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Returns the maximum compressed size in worst-case single-pass compression.
size_t czstd_compress_bound(size_t srcSize);

/// Compresses `src` into `dst` using ZSTD at `compressionLevel` (default SPZ v4 uses 12).
/// Returns compressed byte count, or an error code detectable via `czstd_is_error`.
size_t czstd_compress(void *dst, size_t dstCapacity, const void *src, size_t srcSize, int compressionLevel);

/// Decompresses a ZSTD stream (automatically skipping any RFC 8878 skippable frames,
/// including SPZ v4 extension frames) into `dst`.
/// Returns decompressed byte count, or an error code detectable via `czstd_is_error`.
size_t czstd_decompress(void *dst, size_t dstCapacity, const void *src, size_t srcSize);

/// Non-zero if `code` represents a ZSTD error.
unsigned int czstd_is_error(size_t code);

/// Human-readable error message for a ZSTD error code.
const char *czstd_get_error_name(size_t code);

/// Returns ZSTD runtime version number (e.g. 10507 for v1.5.7).
unsigned int czstd_version_number(void);

#ifdef __cplusplus
}
#endif

#endif /* CZSTD_SHIM_H */
