#include "USKNativeCore.h"

uint32_t wsk_swap32(uint32_t value) {
    return ((value & 0x000000FFu) << 24) |
           ((value & 0x0000FF00u) << 8) |
           ((value & 0x00FF0000u) >> 8) |
           ((value & 0xFF000000u) >> 24);
}

uint64_t wsk_swap64(uint64_t value) {
    return ((uint64_t)wsk_swap32((uint32_t)(value & 0xFFFFFFFFu)) << 32) |
           (uint64_t)wsk_swap32((uint32_t)(value >> 32));
}

int wsk_is_fat_magic(uint32_t rawMagic) {
    return rawMagic == 0xCAFEBABEu || rawMagic == 0xCAFEBABFu;
}

int wsk_is_thin_magic(uint32_t rawMagic) {
    return rawMagic == 0xFEEDFACEu || rawMagic == 0xCEFAEDFEu ||
           rawMagic == 0xFEEDFACFu || rawMagic == 0xCFFAEDFEu;
}

int wsk_constant_time_equal(const uint8_t *a, const uint8_t *b, size_t len) {
    if (a == NULL || b == NULL) { return 0; }
    uint8_t diff = 0;
    for (size_t i = 0; i < len; i++) {
        diff |= (uint8_t)(a[i] ^ b[i]);
    }
    return diff == 0 ? 1 : 0;
}

uint32_t wsk_crc32(const uint8_t *data, size_t len) {
    uint32_t crc = 0xFFFFFFFFu;
    if (data == NULL) { return 0; }
    for (size_t i = 0; i < len; i++) {
        crc ^= data[i];
        for (int bit = 0; bit < 8; bit++) {
            uint32_t mask = (uint32_t)(-(int32_t)(crc & 1u));
            crc = (crc >> 1) ^ (0xEDB88320u & mask);
        }
    }
    return ~crc;
}

int wsk_read_u32_le(const uint8_t *base, size_t size, size_t offset, uint32_t *out) {
    if (base == NULL || out == NULL || offset > size || size - offset < 4) { return 0; }
    *out = (uint32_t)base[offset] |
           ((uint32_t)base[offset + 1] << 8) |
           ((uint32_t)base[offset + 2] << 16) |
           ((uint32_t)base[offset + 3] << 24);
    return 1;
}

int wsk_read_u32_be(const uint8_t *base, size_t size, size_t offset, uint32_t *out) {
    if (base == NULL || out == NULL || offset > size || size - offset < 4) { return 0; }
    *out = ((uint32_t)base[offset] << 24) |
           ((uint32_t)base[offset + 1] << 16) |
           ((uint32_t)base[offset + 2] << 8) |
           (uint32_t)base[offset + 3];
    return 1;
}

int wsk_read_u64_le(const uint8_t *base, size_t size, size_t offset, uint64_t *out) {
    if (base == NULL || out == NULL || offset > size || size - offset < 8) { return 0; }
    uint64_t value = 0;
    for (int i = 7; i >= 0; i--) {
        value = (value << 8) | (uint64_t)base[offset + (size_t)i];
    }
    *out = value;
    return 1;
}
