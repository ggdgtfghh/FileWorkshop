#include "fw_crypto.h"
#include <string.h>
#include <stdlib.h>

/* ---------------- SHA-1 ---------------- */
typedef struct { uint32_t h[5]; uint64_t bits; uint8_t buf[64]; size_t n; } SHA1Ctx;
static uint32_t rol32(uint32_t x, int n) { return (x << n) | (x >> (32 - n)); }
static void sha1_block(SHA1Ctx *c, const uint8_t *p) {
    uint32_t w[80], a, b, d, e, f, k, t;
    uint32_t cc;
    int i;
    for (i = 0; i < 16; i++) w[i] = ((uint32_t)p[i*4] << 24) | ((uint32_t)p[i*4+1] << 16) | ((uint32_t)p[i*4+2] << 8) | p[i*4+3];
    for (i = 16; i < 80; i++) w[i] = rol32(w[i-3] ^ w[i-8] ^ w[i-14] ^ w[i-16], 1);
    a = c->h[0]; b = c->h[1]; cc = c->h[2]; d = c->h[3]; e = c->h[4];
    for (i = 0; i < 80; i++) {
        if (i < 20) { f = (b & cc) | ((~b) & d); k = 0x5A827999; }
        else if (i < 40) { f = b ^ cc ^ d; k = 0x6ED9EBA1; }
        else if (i < 60) { f = (b & cc) | (b & d) | (cc & d); k = 0x8F1BBCDC; }
        else { f = b ^ cc ^ d; k = 0xCA62C1D6; }
        t = rol32(a, 5) + f + e + k + w[i];
        e = d; d = cc; cc = rol32(b, 30); b = a; a = t;
    }
    c->h[0] += a; c->h[1] += b; c->h[2] += cc; c->h[3] += d; c->h[4] += e;
}
static void sha1_init(SHA1Ctx *c) { c->h[0]=0x67452301; c->h[1]=0xEFCDAB89; c->h[2]=0x98BADCFE; c->h[3]=0x10325476; c->h[4]=0xC3D2E1F0; c->bits=0; c->n=0; }
static void sha1_update(SHA1Ctx *c, const uint8_t *p, size_t len) {
    c->bits += (uint64_t)len * 8;
    while (len) {
        size_t take = 64 - c->n; if (take > len) take = len;
        memcpy(c->buf + c->n, p, take); c->n += take; p += take; len -= take;
        if (c->n == 64) { sha1_block(c, c->buf); c->n = 0; }
    }
}
static void sha1_final(SHA1Ctx *c, uint8_t out[20]) {
    uint64_t bits = c->bits;
    uint8_t pad = 0x80; sha1_update(c, &pad, 1);
    uint8_t zero = 0; while (c->n != 56) sha1_update(c, &zero, 1);
    uint8_t lenb[8]; for (int i = 0; i < 8; i++) lenb[i] = (uint8_t)(bits >> (56 - i*8));
    sha1_update(c, lenb, 8);
    for (int i = 0; i < 5; i++) { out[i*4] = c->h[i] >> 24; out[i*4+1] = c->h[i] >> 16; out[i*4+2] = c->h[i] >> 8; out[i*4+3] = c->h[i]; }
}
void fw_sha1(const uint8_t *data, size_t len, uint8_t out[20]) { SHA1Ctx c; sha1_init(&c); sha1_update(&c, data, len); sha1_final(&c, out); }

/* ---------------- SHA-256 ---------------- */
typedef struct { uint32_t h[8]; uint64_t bits; uint8_t buf[64]; size_t n; } SHA256Ctx;
static uint32_t ror32(uint32_t x, int n) { return (x >> n) | (x << (32 - n)); }
static const uint32_t K256[64] = {
    0x428a2f98u,0x71374491u,0xb5c0fbcfu,0xe9b5dba5u,0x3956c25bu,0x59f111f1u,0x923f82a4u,0xab1c5ed5u,
    0xd807aa98u,0x12835b01u,0x243185beu,0x550c7dc3u,0x72be5d74u,0x80deb1feu,0x9bdc06a7u,0xc19bf174u,
    0xe49b69c1u,0xefbe4786u,0x0fc19dc6u,0x240ca1ccu,0x2de92c6fu,0x4a7484aau,0x5cb0a9dcu,0x76f988dau,
    0x983e5152u,0xa831c66du,0xb00327c8u,0xbf597fc7u,0xc6e00bf3u,0xd5a79147u,0x06ca6351u,0x14292967u,
    0x27b70a85u,0x2e1b2138u,0x4d2c6dfcu,0x53380d13u,0x650a7354u,0x766a0abbu,0x81c2c92eu,0x92722c85u,
    0xa2bfe8a1u,0xa81a664bu,0xc24b8b70u,0xc76c51a3u,0xd192e819u,0xd6990624u,0xf40e3585u,0x106aa070u,
    0x19a4c116u,0x1e376c08u,0x2748774cu,0x34b0bcb5u,0x391c0cb3u,0x4ed8aa4au,0x5b9cca4fu,0x682e6ff3u,
    0x748f82eeu,0x78a5636fu,0x84c87814u,0x8cc70208u,0x90befffau,0xa4506cebu,0xbef9a3f7u,0xc67178f2u
};
static void sha256_block(SHA256Ctx *c, const uint8_t *p) {
    uint32_t w[64], a, b, cc, d, e, f, g, h, t1, t2;
    for (int i = 0; i < 16; i++) w[i] = ((uint32_t)p[i*4] << 24) | ((uint32_t)p[i*4+1] << 16) | ((uint32_t)p[i*4+2] << 8) | p[i*4+3];
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = ror32(w[i-15], 7) ^ ror32(w[i-15], 18) ^ (w[i-15] >> 3);
        uint32_t s1 = ror32(w[i-2], 17) ^ ror32(w[i-2], 19) ^ (w[i-2] >> 10);
        w[i] = w[i-16] + s0 + w[i-7] + s1;
    }
    a = c->h[0]; b = c->h[1]; cc = c->h[2]; d = c->h[3]; e = c->h[4]; f = c->h[5]; g = c->h[6]; h = c->h[7];
    for (int i = 0; i < 64; i++) {
        uint32_t S1 = ror32(e, 6) ^ ror32(e, 11) ^ ror32(e, 25);
        uint32_t ch = (e & f) ^ ((~e) & g);
        t1 = h + S1 + ch + K256[i] + w[i];
        uint32_t S0 = ror32(a, 2) ^ ror32(a, 13) ^ ror32(a, 22);
        uint32_t maj = (a & b) ^ (a & cc) ^ (b & cc);
        t2 = S0 + maj;
        h = g; g = f; f = e; e = d + t1; d = cc; cc = b; b = a; a = t1 + t2;
    }
    c->h[0] += a; c->h[1] += b; c->h[2] += cc; c->h[3] += d; c->h[4] += e; c->h[5] += f; c->h[6] += g; c->h[7] += h;
}
void fw_sha256_init(FWSHA256Ctx *c) {
    c->h[0]=0x6a09e667u; c->h[1]=0xbb67ae85u; c->h[2]=0x3c6ef372u; c->h[3]=0xa54ff53au;
    c->h[4]=0x510e527fu; c->h[5]=0x9b05688cu; c->h[6]=0x1f83d9abu; c->h[7]=0x5be0cd19u; c->bits=0; c->n=0;
}
void fw_sha256_update(FWSHA256Ctx *c, const uint8_t *p, size_t len) {
    c->bits += (uint64_t)len * 8;
    while (len) {
        size_t take = 64 - c->n; if (take > len) take = len;
        memcpy(c->buf + c->n, p, take); c->n += take; p += take; len -= take;
        if (c->n == 64) { sha256_block((SHA256Ctx *)c, c->buf); c->n = 0; }
    }
}
void fw_sha256_final(FWSHA256Ctx *c, uint8_t out[32]) {
    uint64_t bits = c->bits;
    uint8_t pad = 0x80; fw_sha256_update(c, &pad, 1);
    uint8_t zero = 0; while (c->n != 56) fw_sha256_update(c, &zero, 1);
    uint8_t lenb[8]; for (int i = 0; i < 8; i++) lenb[i] = (uint8_t)(bits >> (56 - i*8));
    fw_sha256_update(c, lenb, 8);
    for (int i = 0; i < 8; i++) { out[i*4] = c->h[i] >> 24; out[i*4+1] = c->h[i] >> 16; out[i*4+2] = c->h[i] >> 8; out[i*4+3] = c->h[i]; }
}
void fw_sha256(const uint8_t *data, size_t len, uint8_t out[32]) { FWSHA256Ctx c; fw_sha256_init(&c); fw_sha256_update(&c, data, len); fw_sha256_final(&c, out); }


void fw_hmac_sha1(const uint8_t *key, size_t keylen, const uint8_t *data, size_t len, uint8_t out[20]) {
    uint8_t k[64]; memset(k, 0, sizeof(k));
    if (keylen > 64) fw_sha1(key, keylen, k); else memcpy(k, key, keylen);
    uint8_t ipad[64], opad[64];
    for (int i = 0; i < 64; i++) { ipad[i] = k[i] ^ 0x36; opad[i] = k[i] ^ 0x5c; }
    SHA1Ctx c; uint8_t inner[20];
    sha1_init(&c); sha1_update(&c, ipad, 64); sha1_update(&c, data, len); sha1_final(&c, inner);
    sha1_init(&c); sha1_update(&c, opad, 64); sha1_update(&c, inner, 20); sha1_final(&c, out);
}

void fw_pbkdf2_sha1(const uint8_t *pwd, size_t pwdlen, const uint8_t *salt, size_t saltlen,
                    uint32_t rounds, uint8_t *out, size_t outlen) {
    uint8_t *block = (uint8_t *)malloc(saltlen + 4);
    uint32_t blocks = (uint32_t)((outlen + 19) / 20);
    for (uint32_t i = 1; i <= blocks; i++) {
        memcpy(block, salt, saltlen);
        block[saltlen] = i >> 24; block[saltlen+1] = i >> 16; block[saltlen+2] = i >> 8; block[saltlen+3] = i;
        uint8_t u[20], t[20];
        fw_hmac_sha1(pwd, pwdlen, block, saltlen + 4, u);
        memcpy(t, u, 20);
        for (uint32_t r = 1; r < rounds; r++) {
            fw_hmac_sha1(pwd, pwdlen, u, 20, u);
            for (int k = 0; k < 20; k++) t[k] ^= u[k];
        }
        size_t off = (size_t)(i - 1) * 20;
        size_t take = outlen - off; if (take > 20) take = 20;
        memcpy(out + off, t, take);
    }
    free(block);
}

/* ---------------- AES-256 ---------------- */
static uint8_t sbox[256];
static int sbox_ready = 0;
static uint8_t gmul(uint8_t a, uint8_t b) {
    uint8_t p = 0;
    for (int i = 0; i < 8; i++) {
        if (b & 1) p ^= a;
        uint8_t hi = a & 0x80; a <<= 1; if (hi) a ^= 0x1b;
        b >>= 1;
    }
    return p;
}
static uint8_t rotl8(uint8_t x, int n) { return (uint8_t)((x << n) | (x >> (8 - n))); }
static void aes_init_sbox(void) {
    if (sbox_ready) return;
    for (int i = 0; i < 256; i++) {
        uint8_t inv = 0;
        if (i) {
            uint8_t p = 1, b = (uint8_t)i; int e = 254;
            while (e) { if (e & 1) p = gmul(p, b); b = gmul(b, b); e >>= 1; }
            inv = p;
        }
        sbox[i] = (uint8_t)(inv ^ rotl8(inv,1) ^ rotl8(inv,2) ^ rotl8(inv,3) ^ rotl8(inv,4) ^ 0x63);
    }
    sbox_ready = 1;
}
static uint32_t subword(uint32_t w) {
    return ((uint32_t)sbox[(w>>24)&0xff] << 24) | ((uint32_t)sbox[(w>>16)&0xff] << 16) |
           ((uint32_t)sbox[(w>>8)&0xff] << 8) | sbox[w & 0xff];
}
void fw_aes_init(FWAES256 *ctx, const uint8_t *key, int keylen) {
    aes_init_sbox();
    int nk = keylen / 4;
    int nr = nk + 6;
    if (nk != 4 && nk != 6 && nk != 8) return;
    ctx->rounds = nr;
    uint32_t *w = ctx->rk;
    for (int i = 0; i < nk; i++) w[i] = ((uint32_t)key[4*i]<<24)|((uint32_t)key[4*i+1]<<16)|((uint32_t)key[4*i+2]<<8)|key[4*i+3];
    uint8_t rc = 1;
    int total = 4 * (nr + 1);
    for (int i = nk; i < total; i++) {
        uint32_t t = w[i-1];
        if (i % nk == 0) { t = subword(rol32(t, 8)) ^ ((uint32_t)rc << 24); rc = gmul(rc, 2); }
        else if (nk > 6 && i % nk == 4) t = subword(t);
        w[i] = w[i-nk] ^ t;
    }
}
void fw_aes_encrypt_block(const FWAES256 *ctx, const uint8_t in[16], uint8_t out[16]) {
    int nr = ctx->rounds;
    if (nr < 10 || nr > 14) return;
    uint8_t s[16];
    for (int i = 0; i < 16; i++) s[i] = in[i] ^ (ctx->rk[i/4] >> (24 - 8*(i%4)));
    for (int round = 1; round <= nr; round++) {
        for (int i = 0; i < 16; i++) s[i] = sbox[s[i]];
        uint8_t t[16];
        t[0]=s[0]; t[1]=s[5]; t[2]=s[10]; t[3]=s[15];
        t[4]=s[4]; t[5]=s[9]; t[6]=s[14]; t[7]=s[3];
        t[8]=s[8]; t[9]=s[13]; t[10]=s[2]; t[11]=s[7];
        t[12]=s[12]; t[13]=s[1]; t[14]=s[6]; t[15]=s[11];
        if (round != nr) {
            for (int c = 0; c < 4; c++) {
                uint8_t a0=t[4*c], a1=t[4*c+1], a2=t[4*c+2], a3=t[4*c+3];
                s[4*c]   = gmul(a0,2) ^ gmul(a1,3) ^ a2 ^ a3;
                s[4*c+1] = a0 ^ gmul(a1,2) ^ gmul(a2,3) ^ a3;
                s[4*c+2] = a0 ^ a1 ^ gmul(a2,2) ^ gmul(a3,3);
                s[4*c+3] = gmul(a0,3) ^ a1 ^ a2 ^ gmul(a3,2);
            }
        } else memcpy(s, t, 16);
        for (int i = 0; i < 16; i++) s[i] ^= (ctx->rk[round*4 + i/4] >> (24 - 8*(i%4)));
    }
    memcpy(out, s, 16);
}
void fw_aes_ctr_xor(const uint8_t *key, int keylen, const uint8_t *in, uint8_t *out, size_t len, int little_endian_counter) {
    FWAES256 ctx; fw_aes_init(&ctx, key, keylen);
    uint8_t ctr[16]; memset(ctr, 0, 16); ctr[little_endian_counter ? 0 : 15] = 1;
    uint8_t ks[16]; size_t pos = 0;
    while (pos < len) {
        fw_aes_encrypt_block(&ctx, ctr, ks);
        if (little_endian_counter) { for (int i = 0; i < 16; i++) { if (++ctr[i]) break; } }
        else { for (int i = 15; i >= 0; i--) { if (++ctr[i]) break; } }
        size_t take = len - pos; if (take > 16) take = 16;
        for (size_t i = 0; i < take; i++) out[pos+i] = in[pos+i] ^ ks[i];
        pos += take;
    }
}
void fw_aes256_init(FWAES256 *ctx, const uint8_t key[32]) { fw_aes_init(ctx, key, 32); }
void fw_aes256_encrypt_block(const FWAES256 *ctx, const uint8_t in[16], uint8_t out[16]) { fw_aes_encrypt_block(ctx, in, out); }
void fw_aes256_ctr_xor(const uint8_t key[32], const uint8_t *in, uint8_t *out, size_t len, int little_endian_counter) { fw_aes_ctr_xor(key, 32, in, out, len, little_endian_counter); }

/* ---------------- CRC32 / Adler32 ---------------- */
static uint32_t crc_table[256];
static int crc_ready = 0;
static void crc_init(void) {
    if (crc_ready) return;
    for (uint32_t i = 0; i < 256; i++) {
        uint32_t c = i;
        for (int k = 0; k < 8; k++) c = (c & 1) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
        crc_table[i] = c;
    }
    crc_ready = 1;
}
uint32_t fw_crc32_raw(uint32_t crc, const uint8_t *buf, size_t len) {
    crc_init();
    uint32_t c = crc ^ 0xFFFFFFFFu;
    for (size_t i = 0; i < len; i++) c = crc_table[(c ^ buf[i]) & 0xff] ^ (c >> 8);
    return c ^ 0xFFFFFFFFu;
}
uint32_t fw_adler32_raw(uint32_t adler, const uint8_t *buf, size_t len) {
    uint32_t a = adler & 0xffff, b = (adler >> 16) & 0xffff;
    for (size_t i = 0; i < len; i++) { a = (a + buf[i]) % 65521; b = (b + a) % 65521; }
    return (b << 16) | a;
}

/* ---------------- Traditional PKWARE ZipCrypto ---------------- */
static uint32_t crc32_byte(uint32_t c, uint8_t b) { crc_init(); return crc_table[(c ^ b) & 0xff] ^ (c >> 8); }
static void zipcrypto_update(FWZipCrypto *z, uint8_t c) {
    z->k0 = crc32_byte(z->k0, c);
    z->k1 = (z->k1 + (z->k0 & 0xff)) * 134775813u + 1;
    z->k2 = crc32_byte(z->k2, (uint8_t)(z->k1 >> 24));
}
static uint8_t zipcrypto_stream_byte(FWZipCrypto *z) {
    uint16_t t = (uint16_t)((z->k2 & 0xffff) | 2);
    return (uint8_t)(((t * (t ^ 1)) >> 8) & 0xff);
}
void fw_zipcrypto_init(FWZipCrypto *z, const char *password) {
    z->k0 = 0x12345678; z->k1 = 0x23456789; z->k2 = 0x34567890;
    for (const unsigned char *p = (const unsigned char *)password; *p; p++) zipcrypto_update(z, *p);
}
uint8_t fw_zipcrypto_decrypt_byte(FWZipCrypto *z, uint8_t c) {
    uint8_t p = c ^ zipcrypto_stream_byte(z);
    zipcrypto_update(z, p);
    return p;
}
void fw_zipcrypto_encrypt_buffer(FWZipCrypto *z, const uint8_t *in, uint8_t *out, size_t len) {
    for (size_t i = 0; i < len; i++) {
        uint8_t p = in[i];
        out[i] = p ^ zipcrypto_stream_byte(z);
        zipcrypto_update(z, p);
    }
}