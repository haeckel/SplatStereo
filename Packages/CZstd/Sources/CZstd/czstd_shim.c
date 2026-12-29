#include "czstd.h"
#include "zstd_upstream.h"

size_t czstd_compress_bound(size_t srcSize) {
    return ZSTD_compressBound(srcSize);
}

size_t czstd_compress(void *dst, size_t dstCapacity, const void *src, size_t srcSize, int compressionLevel) {
    ZSTD_CCtx *cctx = ZSTD_createCCtx();
    if (cctx == NULL) {
        return (size_t)(-1);
    }
    size_t setRes = ZSTD_CCtx_setParameter(cctx, ZSTD_c_compressionLevel, compressionLevel);
    size_t result;
    if (ZSTD_isError(setRes)) {
        result = setRes;
    } else {
        result = ZSTD_compress2(cctx, dst, dstCapacity, src, srcSize);
    }
    ZSTD_freeCCtx(cctx);
    return result;
}

size_t czstd_decompress(void *dst, size_t dstCapacity, const void *src, size_t srcSize) {
    return ZSTD_decompress(dst, dstCapacity, src, srcSize);
}

unsigned int czstd_is_error(size_t code) {
    return ZSTD_isError(code);
}

const char *czstd_get_error_name(size_t code) {
    return ZSTD_getErrorName(code);
}

unsigned int czstd_version_number(void) {
    return ZSTD_versionNumber();
}
