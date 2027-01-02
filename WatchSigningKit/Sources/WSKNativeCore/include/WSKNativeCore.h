#ifndef WSK_NATIVE_CORE_H
#define WSK_NATIVE_CORE_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Byte-order helpers. Mach-O headers on Apple platforms are little-endian,
/// fat headers are big-endian.
uint32_t wsk_swap32(uint32_t value);
uint64_t wsk_swap64(uint64_t value);
int wsk_is_fat_magic(uint32_t rawMagic);
int wsk_is_thin_magic(uint32_t rawMagic);

/// Constant-time comparison for secret material (passwords, key bytes).
int wsk_constant_time_equal(const uint8_t *a, const uint8_t *b, size_t len);

/// CRC-32 (IEEE) used by the package writer and archive validator.
uint32_t wsk_crc32(const uint8_t *data, size_t len);

/// Bounds-checked read helpers. Return 1 on success, 0 when out of range.
int wsk_read_u32_le(const uint8_t *base, size_t size, size_t offset, uint32_t *out);
int wsk_read_u64_le(const uint8_t *base, size_t size, size_t offset, uint64_t *out);
int wsk_read_u32_be(const uint8_t *base, size_t size, size_t offset, uint32_t *out);

#ifdef __cplusplus
}
#endif

#endif
