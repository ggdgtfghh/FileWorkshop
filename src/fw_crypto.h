#ifndef FW_CRYPTO_H
#define FW_CRYPTO_H

#include <stdint.h>
#include <stddef.h>


typedef struct { uint32_t h[8]; uint64_t bits; uint8_t buf[64]; size_t n; } FWSHA256Ctx;
void fw_sha256_init(FWSHA256Ctx *c);
void fw_sha256_update(FWSHA256Ctx *c, const uint8_t *data, size_t len);
void fw_sha256_final(FWSHA256Ctx *c, uint8_t out[32]);
void fw_sha256(const uint8_t *data, size_t len, uint8_t out[32]);

void fw_sha1(const uint8_t *data, size_t len, uint8_t out[20]);
void fw_hmac_sha1(const uint8_t *key, size_t keylen, const uint8_t *data, size_t len, uint8_t out[20]);
void fw_pbkdf2_sha1(const uint8_t *pwd, size_t pwdlen, const uint8_t *salt, size_t saltlen,
                    uint32_t rounds, uint8_t *out, size_t outlen);

/* AES-256 block encryption (ECB single block); WinZip AES-CTR uses this primitive. */
typedef struct {
    uint32_t rk[60];
    int rounds;
} FWAES256;

void fw_aes_init(FWAES256 *ctx, const uint8_t *key, int keylen);
void fw_aes_encrypt_block(const FWAES256 *ctx, const uint8_t in[16], uint8_t out[16]);
void fw_aes_ctr_xor(const uint8_t *key, int keylen, const uint8_t *in, uint8_t *out, size_t len, int little_endian_counter);
void fw_aes256_init(FWAES256 *ctx, const uint8_t key[32]);
void fw_aes256_encrypt_block(const FWAES256 *ctx, const uint8_t in[16], uint8_t out[16]);
void fw_aes256_ctr_xor(const uint8_t key[32], const uint8_t *in, uint8_t *out, size_t len, int little_endian_counter);

/* Traditional PKWARE ZipCrypto. */
typedef struct {
    uint32_t k0, k1, k2;
} FWZipCrypto;

void fw_zipcrypto_init(FWZipCrypto *z, const char *password);
uint8_t fw_zipcrypto_decrypt_byte(FWZipCrypto *z, uint8_t c);
void fw_zipcrypto_encrypt_buffer(FWZipCrypto *z, const uint8_t *in, uint8_t *out, size_t len);

uint32_t fw_crc32_raw(uint32_t crc, const uint8_t *buf, size_t len);
uint32_t fw_adler32_raw(uint32_t adler, const uint8_t *buf, size_t len);

#endif