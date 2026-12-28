#define _GNU_SOURCE
#include "fw_apksign.h"
#include "fw_zip.h"
#include "fw_crypto.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <stdint.h>
#include <unistd.h>
#include <sys/stat.h>

static void seterr(char *err, size_t n, const char *msg) { if (err && n) snprintf(err, n, "%s", msg); }

static void wr32le(uint8_t *p, uint32_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24); }
static void wr64le(uint8_t *p, uint64_t v) { for (int i = 0; i < 8; i++) p[i] = (uint8_t)(v >> (8 * i)); }
static uint16_t rd16le(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static uint32_t rd32le(const uint8_t *p) { return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24); }
static uint64_t rd64le(const uint8_t *p) { uint64_t v = 0; for (int i = 0; i < 8; i++) v |= ((uint64_t)p[i]) << (8 * i); return v; }

/* ---------------- dynamic buffer ---------------- */
typedef struct { uint8_t *p; size_t len, cap; } Buf;

static int buf_reserve(Buf *b, size_t extra) {
    if (b->len + extra <= b->cap) return 0;
    size_t nc = b->cap ? b->cap * 2 : 256;
    while (nc < b->len + extra) nc *= 2;
    uint8_t *np = (uint8_t *)realloc(b->p, nc);
    if (!np) return -1;
    b->p = np; b->cap = nc;
    return 0;
}
static int buf_put(Buf *b, const void *d, size_t n) {
    if (buf_reserve(b, n) != 0) return -1;
    if (n) memcpy(b->p + b->len, d, n);
    b->len += n;
    return 0;
}
static int buf_u32(Buf *b, uint32_t v) { uint8_t t[4]; wr32le(t, v); return buf_put(b, t, 4); }
static int buf_u64(Buf *b, uint64_t v) { uint8_t t[8]; wr64le(t, v); return buf_put(b, t, 8); }
static int buf_bytes(Buf *b, const uint8_t *d, size_t n) { if (buf_u32(b, (uint32_t)n) != 0) return -1; return buf_put(b, d, n); }
static void buf_free(Buf *b) { free(b->p); b->p = NULL; b->len = b->cap = 0; }

static Buf der_tlv(uint8_t tag, const uint8_t *content, size_t len) {
    Buf b = {0};
    size_t hdr = 2;
    if (len >= 128) { size_t v = len; int n = 0; while (v) { n++; v >>= 8; } hdr = 2 + (size_t)n; }
    if (buf_reserve(&b, hdr + len) != 0) return b;
    b.p[b.len++] = tag;
    if (len < 128) b.p[b.len++] = (uint8_t)len;
    else {
        size_t v = len; int n = 0; while (v) { n++; v >>= 8; }
        b.p[b.len++] = (uint8_t)(0x80 | n);
        for (int i = n - 1; i >= 0; i--) b.p[b.len++] = (uint8_t)(len >> (8 * i));
    }
    if (len) memcpy(b.p + b.len, content, len);
    b.len += len;
    return b;
}

static void b64_encode(const uint8_t *in, size_t len, char *out) {
    static const char *tab = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    size_t o = 0, i = 0;
    while (i + 3 <= len) {
        uint32_t v = ((uint32_t)in[i] << 16) | ((uint32_t)in[i+1] << 8) | in[i+2];
        out[o++] = tab[(v >> 18) & 63]; out[o++] = tab[(v >> 12) & 63]; out[o++] = tab[(v >> 6) & 63]; out[o++] = tab[v & 63];
        i += 3;
    }
    if (i + 1 == len) {
        uint32_t v = (uint32_t)in[i] << 16;
        out[o++] = tab[(v >> 18) & 63]; out[o++] = tab[(v >> 12) & 63]; out[o++] = '='; out[o++] = '=';
    } else if (i + 2 == len) {
        uint32_t v = ((uint32_t)in[i] << 16) | ((uint32_t)in[i+1] << 8);
        out[o++] = tab[(v >> 18) & 63]; out[o++] = tab[(v >> 12) & 63]; out[o++] = tab[(v >> 6) & 63]; out[o++] = '=';
    }
    out[o] = 0;
}

/* ---------------- JAR signature (v1) ---------------- */
static int is_jar_sig_name(const char *name) {
    if (strncasecmp(name, "META-INF/", 9) != 0) return 0;
    const char *rest = name + 9;
    if (!*rest || strchr(rest, '/')) return 0; /* keep META-INF/services/... etc. */
    if (strcasecmp(rest, "MANIFEST.MF") == 0) return 1;
    if (strncasecmp(rest, "SIG-", 4) == 0) return 1;
    const char *dot = strrchr(rest, '.');
    if (dot && (strcasecmp(dot, ".SF") == 0 || strcasecmp(dot, ".RSA") == 0 ||
                strcasecmp(dot, ".DSA") == 0 || strcasecmp(dot, ".EC") == 0)) return 1;
    return 0;
}
static int skip_jar_sig_cb(const char *name, void *ctx) { (void)ctx; return is_jar_sig_name(name); }

static int build_pkcs7(const FWApkSignerCert *cert, const uint8_t *sig, size_t sigLen, Buf *out) {
    static const uint8_t algSha256[] = { 0x30,0x0d,0x06,0x09,0x60,0x86,0x48,0x01,0x65,0x03,0x04,0x02,0x01,0x05,0x00 };
    static const uint8_t algRsa[] = { 0x30,0x0d,0x06,0x09,0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x01,0x05,0x00 };
    static const uint8_t contentData[] = { 0x30,0x0b,0x06,0x09,0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x07,0x01 };
    static const uint8_t oidSignedData[] = { 0x06,0x09,0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x07,0x02 };
    static const uint8_t intOne[] = { 0x02,0x01,0x01 };
    Buf signerContent = {0}, signerSeq = {0}, signerSet = {0}, sdContent = {0}, sdSeq = {0}, explicit0 = {0}, ciContent = {0};
    Buf digestAlgs = {0};
    Buf oct = {0};
    uint8_t *tmp = NULL;
    int rc = -1;

    /* digestAlgorithms SET { sha256 } */
    if (buf_put(&digestAlgs, "\x31", 1) != 0) goto done;
    { uint8_t l = (uint8_t)sizeof(algSha256); if (buf_put(&digestAlgs, &l, 1) != 0) goto done; }
    if (buf_put(&digestAlgs, algSha256, sizeof(algSha256)) != 0) goto done;

    size_t tlvLen = sigLen + 4;
    if (sigLen >= 128) { size_t v = sigLen; int n = 0; while (v) { n++; v >>= 8; } tlvLen = sigLen + 2 + (size_t)n; }
    tmp = (uint8_t *)malloc(tlvLen + 4);
    if (!tmp) goto done;
    size_t off = 0; tmp[off++] = 0x04;
    if (sigLen < 128) tmp[off++] = (uint8_t)sigLen;
    else { size_t v = sigLen; int n = 0; while (v) { n++; v >>= 8; } tmp[off++] = (uint8_t)(0x80 | n); for (int i = n - 1; i >= 0; i--) tmp[off++] = (uint8_t)(sigLen >> (8 * i)); }
    memcpy(tmp + off, sig, sigLen); off += sigLen;
    if (buf_put(&oct, tmp, off) != 0) goto done;
    free(tmp); tmp = NULL;

    Buf iasContent = {0};
    if (buf_put(&iasContent, cert->issuerDer, cert->issuerLen) != 0 ||
        buf_put(&iasContent, cert->serialDer, cert->serialLen) != 0) { buf_free(&iasContent); goto done; }
    Buf ias = der_tlv(0x30, iasContent.p, iasContent.len);
    buf_free(&iasContent);
    if (!ias.p) goto done;
    int iasOk = (buf_put(&signerContent, intOne, sizeof(intOne)) == 0 &&
        buf_put(&signerContent, ias.p, ias.len) == 0 &&
        buf_put(&signerContent, algSha256, sizeof(algSha256)) == 0 &&
        buf_put(&signerContent, algRsa, sizeof(algRsa)) == 0 &&
        buf_put(&signerContent, oct.p, oct.len) == 0);
    buf_free(&ias);
    if (!iasOk) goto done;
    signerSeq = der_tlv(0x30, signerContent.p, signerContent.len);
    if (!signerSeq.p) goto done;
    signerSet = der_tlv(0x31, signerSeq.p, signerSeq.len);
    if (!signerSet.p) goto done;

    /* SignedData */
    if (buf_put(&sdContent, intOne, sizeof(intOne)) != 0 ||
        buf_put(&sdContent, digestAlgs.p, digestAlgs.len) != 0 ||
        buf_put(&sdContent, contentData, sizeof(contentData)) != 0) goto done;
    {
        Buf certCtx = der_tlv(0xA0, cert->certDer, cert->certLen);
        if (!certCtx.p) goto done;
        int r = buf_put(&sdContent, certCtx.p, certCtx.len);
        buf_free(&certCtx);
        if (r != 0) goto done;
    }
    if (buf_put(&sdContent, signerSet.p, signerSet.len) != 0) goto done;
    sdSeq = der_tlv(0x30, sdContent.p, sdContent.len);
    if (!sdSeq.p) goto done;
    explicit0 = der_tlv(0xA0, sdSeq.p, sdSeq.len);
    if (!explicit0.p) goto done;
    if (buf_put(&ciContent, oidSignedData, sizeof(oidSignedData)) != 0 ||
        buf_put(&ciContent, explicit0.p, explicit0.len) != 0) goto done;
    *out = der_tlv(0x30, ciContent.p, ciContent.len);
    rc = out->p ? 0 : -1;
done:
    free(tmp);
    buf_free(&signerContent); buf_free(&signerSeq); buf_free(&signerSet);
    buf_free(&sdContent); buf_free(&sdSeq); buf_free(&explicit0); buf_free(&ciContent);
    buf_free(&digestAlgs); buf_free(&oct);
    return rc;
}

typedef struct { const char *name; size_t secStart; size_t secLen; } ManifestRec;

static int build_v1_files(const char *apkPath, int v2v3Flags,
                          uint8_t **outManifest, size_t *outManifestLen,
                          uint8_t **outSF, size_t *outSFLen,
                          uint8_t **outRsa, size_t *outRsaLen,
                          const FWApkSignerCert *cert,
                          FWRsaSignSHA256Fn signFn, void *signCtx,
                          char *err, size_t errsz) {
    FWZipList *list = NULL;
    if (fw_zip_list(apkPath, &list, err, errsz) != 0) return -1;
    Buf man = {0}, sf = {0};
    ManifestRec *recs = (ManifestRec *)calloc((size_t)(list->count + 1), sizeof(ManifestRec));
    int nrec = 0, rc = -1;
    if (!recs) { seterr(err, errsz, "内存不足"); goto done; }
    const char *hdr = "Manifest-Version: 1.0\r\nCreated-By: 1.0 (FileLab)\r\n\r\n";
    if (buf_put(&man, hdr, strlen(hdr)) != 0) { seterr(err, errsz, "内存不足"); goto done; }
    size_t mainEnd = man.len;

    for (int i = 0; i < list->count; i++) {
        FWZipEntry *e = &list->entries[i];
        if (e->is_dir || is_jar_sig_name(e->name)) continue;
        uint8_t *data = NULL; size_t dlen = 0;
        char zerr[256] = {0};
        if (fw_zip_extract_entry_data(apkPath, list, i, "", &data, &dlen, zerr, sizeof(zerr)) != 0) {
            seterr(err, errsz, zerr[0] ? zerr : "读取 APK 条目失败"); goto done;
        }
        uint8_t dig[32]; fw_sha256(data, dlen, dig);
        free(data);
        char b64[64]; b64_encode(dig, 32, b64);
        size_t start = man.len;
        char line[1024];
        int l = snprintf(line, sizeof(line), "Name: %s\r\nSHA-256-Digest: %s\r\n\r\n", e->name, b64);
        if (l < 0 || buf_put(&man, line, (size_t)l) != 0) { seterr(err, errsz, "内存不足"); goto done; }
        recs[nrec].name = e->name; recs[nrec].secStart = start; recs[nrec].secLen = man.len - start;
        nrec++;
    }

    uint8_t manDig[32], mainDig[32];
    fw_sha256(man.p, man.len, manDig);
    fw_sha256(man.p, mainEnd, mainDig);
    char b64Man[64], b64Main[64];
    b64_encode(manDig, 32, b64Man); b64_encode(mainDig, 32, b64Main);
    {
        char h[512];
        int l = snprintf(h, sizeof(h), "Signature-Version: 1.0\r\nCreated-By: 1.0 (FileLab)\r\nSHA-256-Digest-Manifest: %s\r\nSHA-256-Digest-Manifest-Main-Attributes: %s\r\n", b64Man, b64Main);
        if (l < 0 || buf_put(&sf, h, (size_t)l) != 0) goto done;
    }
    if (v2v3Flags) {
        const char *x = (v2v3Flags == 1) ? "X-Android-APK-Signed: 2\r\n" :
                        (v2v3Flags == 2) ? "X-Android-APK-Signed: 3\r\n" : "X-Android-APK-Signed: 2, 3\r\n";
        if (buf_put(&sf, x, strlen(x)) != 0) goto done;
    }
    if (buf_put(&sf, "\r\n", 2) != 0) goto done;
    for (int i = 0; i < nrec; i++) {
        uint8_t sd[32]; fw_sha256(man.p + recs[i].secStart, recs[i].secLen, sd);
        char sdb[64]; b64_encode(sd, 32, sdb);
        char line[1024];
        int l = snprintf(line, sizeof(line), "Name: %s\r\nSHA-256-Digest: %s\r\n\r\n", recs[i].name, sdb);
        if (l < 0 || buf_put(&sf, line, (size_t)l) != 0) goto done;
    }

    uint8_t sig[512]; size_t sigLen = sizeof(sig);
    if (signFn(sf.p, sf.len, sig, &sigLen, signCtx) != 0 || sigLen == 0) { seterr(err, errsz, "RSA 签名失败"); goto done; }
    Buf p7 = {0};
    if (build_pkcs7(cert, sig, sigLen, &p7) != 0) { buf_free(&p7); seterr(err, errsz, "生成 PKCS#7 失败"); goto done; }

    *outManifest = man.p; *outManifestLen = man.len; man.p = NULL;
    *outSF = sf.p; *outSFLen = sf.len; sf.p = NULL;
    *outRsa = p7.p; *outRsaLen = p7.len;
    rc = 0;
done:
    free(recs); buf_free(&man); buf_free(&sf); fw_zip_list_free(list);
    return rc;
}

/* ---------------- ZIP / APK Signing Block helpers ---------------- */
typedef struct { uint64_t size, cdOffset, cdSize, eocdOffset, entriesEnd; uint8_t *eocd; size_t eocdLen; uint8_t *cd; } ApkLayout;

static int read_at(FILE *f, uint64_t off, void *buf, size_t len) {
    if (fseeko(f, (off_t)off, SEEK_SET) != 0) return -1;
    if (len && fread(buf, 1, len, f) != len) return -1;
    return 0;
}

static int parse_apk_layout(FILE *f, ApkLayout *L, char *err, size_t errsz) {
    memset(L, 0, sizeof(*L));
    if (fseeko(f, 0, SEEK_END) != 0) { seterr(err, errsz, "无法读取 APK"); return -1; }
    off_t sz = ftello(f);
    if (sz < 22) { seterr(err, errsz, "不是有效的 APK"); return -1; }
    L->size = (uint64_t)sz;
    size_t tailLen = L->size < 65557 ? (size_t)L->size : 65557;
    uint8_t *tail = (uint8_t *)malloc(tailLen);
    if (!tail || read_at(f, L->size - tailLen, tail, tailLen) != 0) { free(tail); seterr(err, errsz, "读取 APK 失败"); return -1; }
    ssize_t eo = -1;
    for (ssize_t i = (ssize_t)tailLen - 22; i >= 0; i--) {
        if (rd32le(tail + i) == 0x06054b50u) {
            uint16_t cl = rd16le(tail + i + 20);
            if ((size_t)i + 22 + cl == tailLen) { eo = i; break; }
        }
    }
    if (eo < 0) { free(tail); seterr(err, errsz, "不是有效的 ZIP/APK"); return -1; }
    uint16_t disk = rd16le(tail + eo + 4), cdDisk = rd16le(tail + eo + 6);
    uint16_t total = rd16le(tail + eo + 10);
    uint32_t cdSize = rd32le(tail + eo + 12), cdOff = rd32le(tail + eo + 16);
    if (disk != 0 || cdDisk != 0) { free(tail); seterr(err, errsz, "不支持分卷 APK"); return -1; }
    if (total == 0xffff || cdSize == 0xffffffffu || cdOff == 0xffffffffu) { free(tail); seterr(err, errsz, "暂不支持 ZIP64 APK"); return -1; }
    L->eocdOffset = L->size - tailLen + (uint64_t)eo;
    L->eocdLen = L->size - L->eocdOffset;
    L->eocd = (uint8_t *)malloc(L->eocdLen);
    if (!L->eocd) { free(tail); seterr(err, errsz, "内存不足"); return -1; }
    memcpy(L->eocd, tail + eo, L->eocdLen);
    free(tail);
    L->cdOffset = cdOff; L->cdSize = cdSize;
    if (L->cdOffset + L->cdSize > L->size) { seterr(err, errsz, "APK 目录损坏"); return -1; }
    L->cd = (uint8_t *)malloc((size_t)L->cdSize ? (size_t)L->cdSize : 1);
    if (!L->cd || read_at(f, L->cdOffset, L->cd, (size_t)L->cdSize) != 0) { seterr(err, errsz, "读取 APK 目录失败"); return -1; }
    L->entriesEnd = L->cdOffset;
    if (L->cdOffset >= 24) {
        uint8_t foot[24];
        if (read_at(f, L->cdOffset - 24, foot, 24) == 0 && memcmp(foot + 8, "APK Sig Block 42", 16) == 0) {
            uint64_t bsz = rd64le(foot);
            if (bsz + 8 <= L->cdOffset) L->entriesEnd = L->cdOffset - bsz - 8;
        }
    }
    return 0;
}
static void free_layout(ApkLayout *L) { free(L->eocd); free(L->cd); L->eocd = NULL; L->cd = NULL; }

#define V2_BLOCK_ID 0x7109871au
#define V3_BLOCK_ID 0xf05368c0u
#define PAD_BLOCK_ID 0x42726577u
#define SIG_ALG_RSA_SHA256 0x0103u
#define V3_MIN_SDK 24u
#define V3_MAX_SDK 0x7fffffffu

static int compute_apk_digest(FILE *f, const ApkLayout *L, const uint8_t *eocdNew, size_t eocdNewLen, uint8_t out[32]) {
    (void)L;
    uint64_t len1 = L->entriesEnd, len2 = L->cdSize, len3 = eocdNewLen;
    const uint64_t CS = 1024 * 1024;
    uint64_t total = (len1 + CS - 1) / CS + (len2 + CS - 1) / CS + (len3 + CS - 1) / CS;
    FWSHA256Ctx top; fw_sha256_init(&top);
    uint8_t pre[5]; pre[0] = 0x5a; wr32le(pre + 1, (uint32_t)total);
    fw_sha256_update(&top, pre, 5);
    uint8_t *chunk = (uint8_t *)malloc((size_t)CS);
    if (!chunk) return -1;
    uint8_t dig[32];
    /* section 1: file [0, entriesEnd) */
    for (uint64_t off = 0; off < len1; off += CS) {
        size_t n = (size_t)((len1 - off) < CS ? (len1 - off) : CS);
        if (read_at(f, off, chunk, n) != 0) { free(chunk); return -1; }
        FWSHA256Ctx c; fw_sha256_init(&c);
        uint8_t p5[5]; p5[0] = 0xa5; wr32le(p5 + 1, (uint32_t)n); fw_sha256_update(&c, p5, 5);
        fw_sha256_update(&c, chunk, n); fw_sha256_final(&c, dig);
        fw_sha256_update(&top, dig, 32);
    }
    /* section 2: central directory */
    for (uint64_t off = 0; off < len2; off += CS) {
        size_t n = (size_t)((len2 - off) < CS ? (len2 - off) : CS);
        FWSHA256Ctx c; fw_sha256_init(&c);
        uint8_t p5[5]; p5[0] = 0xa5; wr32le(p5 + 1, (uint32_t)n); fw_sha256_update(&c, p5, 5);
        fw_sha256_update(&c, L->cd + off, n); fw_sha256_final(&c, dig);
        fw_sha256_update(&top, dig, 32);
    }
    /* section 3: EOCD with central directory offset replaced by entriesEnd */
    for (uint64_t off = 0; off < len3; off += CS) {
        size_t n = (size_t)((len3 - off) < CS ? (len3 - off) : CS);
        FWSHA256Ctx c; fw_sha256_init(&c);
        uint8_t p5[5]; p5[0] = 0xa5; wr32le(p5 + 1, (uint32_t)n); fw_sha256_update(&c, p5, 5);
        fw_sha256_update(&c, eocdNew + off, n); fw_sha256_final(&c, dig);
        fw_sha256_update(&top, dig, 32);
    }
    free(chunk);
    fw_sha256_final(&top, out);
    return 0;
}

static int buf_certs_seq(Buf *b, const uint8_t *cert, size_t certLen) {
    if (buf_u32(b, (uint32_t)(4 + certLen)) != 0) return -1; /* sequence content: cert length field + cert */
    return buf_bytes(b, cert, certLen);
}

static int make_signer_block(int v3, const FWApkSignerCert *cert, const uint8_t digest[32], const uint8_t *sig, size_t sigLen, Buf *valueOut, char *err, size_t errsz) {
    (void)err; (void)errsz;
    Buf signedData = {0};
    int rc = -1;
    /* digests sequence: length-prefixed record(alg + len + digest) */
    if (buf_u32(&signedData, 4 + 40) != 0) goto done; /* digests sequence content: record length field + 40-byte record */
    if (buf_u32(&signedData, 40) != 0) goto done; /* record len = alg(4)+digestlen(4)+32 = 40 */
    if (buf_u32(&signedData, SIG_ALG_RSA_SHA256) != 0) goto done;
    if (buf_u32(&signedData, 32) != 0 || buf_put(&signedData, digest, 32) != 0) goto done;
    /* certificates sequence */
    if (buf_certs_seq(&signedData, cert->certDer, cert->certLen) != 0) goto done;
    if (v3) {
        if (buf_u32(&signedData, V3_MIN_SDK) != 0 || buf_u32(&signedData, V3_MAX_SDK) != 0) goto done;
    }
    if (buf_u32(&signedData, 0) != 0) goto done; /* additional attributes */

    uint8_t *sd = signedData.p; size_t sdLen = signedData.len;
    if (sdLen > 512 * 1024) goto done;
    Buf signatures = {0};
    if (buf_u32(&signatures, 4 + 4 + (uint32_t)sigLen) != 0) goto done;
    if (buf_u32(&signatures, SIG_ALG_RSA_SHA256) != 0) goto done;
    if (buf_bytes(&signatures, sig, sigLen) != 0) goto done;

    Buf signer = {0};
    if (buf_bytes(&signer, sd, sdLen) != 0) goto done;
    if (v3) { if (buf_u32(&signer, V3_MIN_SDK) != 0 || buf_u32(&signer, V3_MAX_SDK) != 0) goto done; }
    if (buf_bytes(&signer, signatures.p, signatures.len) != 0) goto done;
    if (buf_bytes(&signer, cert->spkiDer, cert->spkiLen) != 0) goto done;

    if (buf_u32(valueOut, (uint32_t)(4 + signer.len)) != 0) goto done; /* length-prefixed sequence of signers */
    if (buf_u32(valueOut, (uint32_t)signer.len) != 0) goto done;          /* length-prefixed signer */
    if (buf_put(valueOut, signer.p, signer.len) != 0) goto done;
    rc = 0;
done:
    buf_free(&signedData); buf_free(&signatures); buf_free(&signer);
    return rc;
}

static int append_pair(Buf *b, uint32_t id, const uint8_t *value, size_t valueLen) {
    if (buf_u64(b, (uint64_t)valueLen + 4) != 0) return -1;
    if (buf_u32(b, id) != 0) return -1;
    return buf_put(b, value, valueLen);
}

/* ---------------- V4 idsig ---------------- */
typedef struct { uint8_t *hashes; size_t count; } V4Level;
typedef struct { V4Level *levels; size_t count; } V4Tree;

static void v4_tree_free(V4Tree *t) {
    for (size_t i = 0; i < t->count; i++) free(t->levels[i].hashes);
    free(t->levels); t->levels = NULL; t->count = 0;
}
static int v4_build_tree(FILE *f, uint64_t fileSize, V4Tree *tree, uint8_t rootOut[32], uint8_t **treeOut, size_t *treeLenOut, char *err, size_t errsz) {
    memset(tree, 0, sizeof(*tree));
    uint64_t nChunks = (fileSize + 4095) / 4096;
    if (nChunks == 0) nChunks = 1;
    if (nChunks > 100000000ULL) { seterr(err, errsz, "APK 过大，无法生成 V4 树"); return -1; }
    uint8_t *leaves = (uint8_t *)malloc((size_t)nChunks * 32);
    uint8_t *chunk = (uint8_t *)calloc(1, 4096);
    if (!leaves || !chunk) { free(leaves); free(chunk); seterr(err, errsz, "内存不足"); return -1; }
    for (uint64_t i = 0; i < nChunks; i++) {
        memset(chunk, 0, 4096);
        uint64_t off = i * 4096;
        size_t n = (size_t)((fileSize - off) < 4096 ? (fileSize - off) : 4096);
        if (n && read_at(f, off, chunk, n) != 0) { free(leaves); free(chunk); seterr(err, errsz, "读取 APK 失败"); return -1; }
        fw_sha256(chunk, 4096, leaves + i * 32);
    }
    free(chunk);

    /* Build levels bottom-up, then store top-down. */
    size_t cap = 16, cnt = 0;
    V4Level *levels = (V4Level *)calloc(cap, sizeof(V4Level));
    levels[cnt].hashes = leaves; levels[cnt].count = (size_t)nChunks; cnt++;
    while (levels[cnt - 1].count * 32 > 4096) {
        V4Level *cur = &levels[cnt - 1];
        size_t bytes = cur->count * 32;
        size_t padded = ((bytes + 4095) / 4096) * 4096;
        size_t nNext = padded / 4096;
        uint8_t *next = (uint8_t *)malloc(nNext * 32);
        if (!next) { for (size_t i = 0; i < cnt; i++) free(levels[i].hashes); free(levels); seterr(err, errsz, "内存不足"); return -1; }
        uint8_t *tmp = (uint8_t *)calloc(1, 4096);
        if (!tmp) { free(next); for (size_t i = 0; i < cnt; i++) free(levels[i].hashes); free(levels); seterr(err, errsz, "内存不足"); return -1; }
        for (size_t j = 0; j < nNext; j++) {
            size_t off = j * 4096;
            size_t take = (bytes > off) ? (bytes - off < 4096 ? bytes - off : 4096) : 0;
            memset(tmp, 0, 4096);
            if (take) memcpy(tmp, cur->hashes + off, take);
            fw_sha256(tmp, 4096, next + j * 32);
        }
        free(tmp);
        if (cnt == cap) { cap *= 2; V4Level *nl = (V4Level *)realloc(levels, cap * sizeof(V4Level)); if (!nl) { free(next); for (size_t i = 0; i < cnt; i++) free(levels[i].hashes); free(levels); seterr(err, errsz, "内存不足"); return -1; } levels = nl; }
        levels[cnt].hashes = next; levels[cnt].count = nNext; cnt++;
    }

    /* serialize top-down, each level padded to 4096 bytes */
    Buf treeBuf = {0};
    for (size_t li = cnt; li > 0; li--) {
        V4Level *lv = &levels[li - 1];
        size_t bytes = lv->count * 32;
        size_t padded = ((bytes + 4095) / 4096) * 4096;
        if (buf_put(&treeBuf, lv->hashes, bytes) != 0) goto oom;
        if (padded > bytes) {
            uint8_t *z = (uint8_t *)calloc(1, padded - bytes);
            if (!z) goto oom;
            int r = buf_put(&treeBuf, z, padded - bytes); free(z);
            if (r != 0) goto oom;
        }
    }
    if (treeBuf.len < 4096) { uint8_t *z = (uint8_t *)calloc(1, 4096 - treeBuf.len); if (!z) goto oom; int r = buf_put(&treeBuf, z, 4096 - treeBuf.len); free(z); if (r != 0) goto oom; }
    fw_sha256(treeBuf.p, 4096, rootOut);
    tree->levels = levels; tree->count = cnt;
    *treeOut = treeBuf.p; *treeLenOut = treeBuf.len;
    return 0;
oom:
    for (size_t i = 0; i < cnt; i++) free(levels[i].hashes);
    free(levels); buf_free(&treeBuf); seterr(err, errsz, "内存不足"); return -1;
}

/* ---------------- device-local self-signed certificate ---------------- */
void fw_generated_cert_free(FWGeneratedSignerCert *c) {
    if (!c) return;
    free(c->certDer); free(c->issuerDer); free(c->serialDer); free(c->spkiDer);
    memset(c, 0, sizeof(*c));
}

/* Build one RDN SET { SEQUENCE { OID, value } } */
static Buf der_rdn(const uint8_t *oidBytes, size_t oidLen, uint8_t valTag, const char *val) {
    Buf oid = der_tlv(0x06, oidBytes, oidLen);
    Buf valTlv = der_tlv(valTag, (const uint8_t *)val, strlen(val));
    Buf content = {0};
    Buf seq = {0};
    Buf set = {0};
    if (!oid.p || !valTlv.p) goto done;
    if (buf_put(&content, oid.p, oid.len) != 0 || buf_put(&content, valTlv.p, valTlv.len) != 0) goto done;
    seq = der_tlv(0x30, content.p, content.len);
    if (!seq.p) goto done;
    set = der_tlv(0x31, seq.p, seq.len);
done:
    buf_free(&oid); buf_free(&valTlv); buf_free(&content); buf_free(&seq);
    return set;
}

int fw_make_self_signed_cert(const uint8_t *rsaPublicKeyPKCS1, size_t pkcs1Len,
                             FWRsaSignSHA256Fn signFn, void *signCtx,
                             FWGeneratedSignerCert *out, char *err, size_t errsz) {
    static const uint8_t algSha256[] = { 0x30,0x0d,0x06,0x09,0x60,0x86,0x48,0x01,0x65,0x03,0x04,0x02,0x01,0x05,0x00 };
    static const uint8_t algRsa[] = { 0x30,0x0d,0x06,0x09,0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x01,0x05,0x00 };
    static const uint8_t oidC[] = { 0x55,0x04,0x06 };
    static const uint8_t oidO[] = { 0x55,0x04,0x0a };
    static const uint8_t oidCN[] = { 0x55,0x04,0x03 };
    static const char *timeNotBefore = "250101000000Z";
    static const char *timeNotAfter  = "491231235959Z";
    if (out) memset(out, 0, sizeof(*out));
    if (!rsaPublicKeyPKCS1 || !pkcs1Len || !signFn || !out) { seterr(err, errsz, "证书参数无效"); return -1; }
    Buf bitContent = {0}, bitStr = {0}, spki = {0}, name = {0}, validity = {0}, tbsContent = {0}, tbs = {0};
    Buf sigBitContent = {0}, sigBitStr = {0}, certContent = {0}, cert = {0}, tmpTime = {0};
    Buf rdnC = {0}, rdnO = {0}, rdnCN = {0}, serialContent = {0}, serial = {0};
    int rc = -1;

    /* SPKI = SEQUENCE { rsaEncryption AlgorithmIdentifier, BIT STRING(0x00 || RSAPublicKey) } */
    uint8_t zero = 0;
    if (buf_put(&bitContent, &zero, 1) != 0 || buf_put(&bitContent, rsaPublicKeyPKCS1, pkcs1Len) != 0) goto done;
    bitStr = der_tlv(0x03, bitContent.p, bitContent.len);
    if (!bitStr.p) goto done;
    if (buf_put(&spki, algRsa, sizeof(algRsa)) != 0 || buf_put(&spki, bitStr.p, bitStr.len) != 0) goto done;
    { Buf spkiSeq = der_tlv(0x30, spki.p, spki.len); buf_free(&spki); spki = spkiSeq; }
    if (!spki.p) goto done;

    /* Name = SEQUENCE { RDN(C=CN), RDN(O=FileLab), RDN(CN=FileLab APK Signer) } */
    rdnC = der_rdn(oidC, sizeof(oidC), 0x13, "CN");
    rdnO = der_rdn(oidO, sizeof(oidO), 0x0C, "FileLab");
    rdnCN = der_rdn(oidCN, sizeof(oidCN), 0x0C, "FileLab APK Signer");
    if (!rdnC.p || !rdnO.p || !rdnCN.p) goto done;
    if (buf_put(&name, rdnC.p, rdnC.len) != 0 || buf_put(&name, rdnO.p, rdnO.len) != 0 ||
        buf_put(&name, rdnCN.p, rdnCN.len) != 0) goto done;
    {
        Buf seq = der_tlv(0x30, name.p, name.len);
        buf_free(&name); name = seq;
    }
    if (!name.p) goto done;

    /* serialNumber = positive INTEGER from first 16 bytes of SHA-256(SPKI) */
    uint8_t spkiDig[32]; uint8_t serialBytes[16];
    fw_sha256(spki.p, spki.len, spkiDig);
    memcpy(serialBytes, spkiDig, 16);
    serialBytes[0] &= 0x7f;
    if (serialBytes[0] == 0) serialBytes[0] = 1;
    if (buf_put(&serialContent, serialBytes, 16) != 0) goto done;
    serial = der_tlv(0x02, serialContent.p, serialContent.len);
    if (!serial.p) goto done;

    /* validity = SEQUENCE { UTCTime notBefore, UTCTime notAfter } */
    Buf nb = der_tlv(0x17, (const uint8_t *)timeNotBefore, strlen(timeNotBefore));
    Buf na = der_tlv(0x17, (const uint8_t *)timeNotAfter, strlen(timeNotAfter));
    if (!nb.p || !na.p) { buf_free(&nb); buf_free(&na); goto done; }
    if (buf_put(&validity, nb.p, nb.len) != 0 || buf_put(&validity, na.p, na.len) != 0) { buf_free(&nb); buf_free(&na); goto done; }
    buf_free(&nb); buf_free(&na);
    { Buf seq = der_tlv(0x30, validity.p, validity.len); buf_free(&validity); validity = seq; }
    if (!validity.p) goto done;

    /* TBSCertificate (v1): serial, sigAlg, issuer, validity, subject, spki */
    if (buf_put(&tbsContent, serial.p, serial.len) != 0 ||
        buf_put(&tbsContent, algSha256, sizeof(algSha256)) != 0 ||
        buf_put(&tbsContent, name.p, name.len) != 0 ||
        buf_put(&tbsContent, validity.p, validity.len) != 0 ||
        buf_put(&tbsContent, name.p, name.len) != 0 ||
        buf_put(&tbsContent, spki.p, spki.len) != 0) goto done;
    tbs = der_tlv(0x30, tbsContent.p, tbsContent.len);
    if (!tbs.p) goto done;

    uint8_t sig[512]; size_t sigLen = sizeof(sig);
    if (signFn(tbs.p, tbs.len, sig, &sigLen, signCtx) != 0 || sigLen == 0) { seterr(err, errsz, "证书签名失败"); goto done; }
    if (buf_put(&sigBitContent, &zero, 1) != 0 || buf_put(&sigBitContent, sig, sigLen) != 0) goto done;
    sigBitStr = der_tlv(0x03, sigBitContent.p, sigBitContent.len);
    if (!sigBitStr.p) goto done;

    if (buf_put(&certContent, tbs.p, tbs.len) != 0 ||
        buf_put(&certContent, algSha256, sizeof(algSha256)) != 0 ||
        buf_put(&certContent, sigBitStr.p, sigBitStr.len) != 0) goto done;
    cert = der_tlv(0x30, certContent.p, certContent.len);
    if (!cert.p) goto done;

    out->certDer = cert.p; out->certLen = cert.len; cert.p = NULL;
    out->issuerDer = name.p; out->issuerLen = name.len; name.p = NULL;
    out->serialDer = serial.p; out->serialLen = serial.len; serial.p = NULL;
    out->spkiDer = spki.p; out->spkiLen = spki.len; spki.p = NULL;
    rc = 0;
done:
    if (rc != 0) fw_generated_cert_free(out);
    buf_free(&bitContent); buf_free(&bitStr); buf_free(&spki); buf_free(&name); buf_free(&validity);
    buf_free(&tbsContent); buf_free(&tbs); buf_free(&sigBitContent); buf_free(&sigBitStr);
    buf_free(&certContent); buf_free(&cert); buf_free(&tmpTime);
    buf_free(&rdnC); buf_free(&rdnO); buf_free(&rdnCN); buf_free(&serialContent); buf_free(&serial);
    return rc;
}

/* ---------------- main entry ---------------- */
int fw_apk_sign(const char *apkPath, const char *outApkPath, const char *outIdsigPath,
                int useV1, int useV2, int useV3, int useV4,
                const FWApkSignerCert *signerCert,
                FWRsaSignSHA256Fn signFn, void *signCtx,
                int *outV4Written, char *err, size_t errsz) {
    if (outV4Written) *outV4Written = 0;
    if (!apkPath || !outApkPath || !signFn) { seterr(err, errsz, "参数无效"); return -1; }
    if (!signerCert || !signerCert->certDer || !signerCert->certLen ||
        !signerCert->issuerDer || !signerCert->issuerLen ||
        !signerCert->serialDer || !signerCert->serialLen ||
        !signerCert->spkiDer || !signerCert->spkiLen) { seterr(err, errsz, "签名证书无效"); return -1; }
    if (!useV1 && !useV2 && !useV3 && !useV4) { seterr(err, errsz, "至少选择一种签名方案"); return -1; }
    if (useV4 && !(useV2 || useV3)) { seterr(err, errsz, "V4 签名需要同时启用 V2 或 V3"); return -1; }
    struct stat st;
    if (stat(apkPath, &st) != 0) { seterr(err, errsz, "找不到 APK 文件"); return -1; }

    int rc = -1;
    char stagePath[4096], tmpOut[4096];
    snprintf(stagePath, sizeof(stagePath), "%s.stage", outApkPath);
    snprintf(tmpOut, sizeof(tmpOut), "%s.fwtmpout", outApkPath);
    remove(stagePath); remove(tmpOut);
    uint8_t *v1Man = NULL, *v1SF = NULL, *v1Rsa = NULL;
    size_t v1ManLen = 0, v1SFLen = 0, v1RsaLen = 0;
    uint8_t *signingBlock = NULL; size_t signingBlockLen = 0;
    ApkLayout L; memset(&L, 0, sizeof(L));
    FILE *fin = NULL, *fout = NULL;

    if (useV1) {
        if (build_v1_files(apkPath, (useV2 ? 1 : 0) | (useV3 ? 2 : 0), &v1Man, &v1ManLen, &v1SF, &v1SFLen, &v1Rsa, &v1RsaLen, signerCert, signFn, signCtx, err, errsz) != 0) goto done;
    }
    /* Rebuild the APK without old JAR signature entries / APK Signing Block; append new v1 files. */
    {
        const char *names[3]; const uint8_t *datas[3]; size_t lens[3]; int stores[3] = {1, 1, 1};
        int cnt = 0;
        if (useV1) {
            names[cnt] = "META-INF/MANIFEST.MF"; datas[cnt] = v1Man; lens[cnt] = v1ManLen; cnt++;
            names[cnt] = "META-INF/FILELAB.SF"; datas[cnt] = v1SF; lens[cnt] = v1SFLen; cnt++;
            names[cnt] = "META-INF/FILELAB.RSA"; datas[cnt] = v1Rsa; lens[cnt] = v1RsaLen; cnt++;
        }
        if (fw_zip_repack(apkPath, stagePath, cnt ? names : NULL, cnt ? datas : NULL, cnt ? lens : NULL,
                          cnt ? stores : NULL, cnt, skip_jar_sig_cb, NULL, err, errsz) != 0) goto done;
    }

    fin = fopen(stagePath, "rb");
    if (!fin) { seterr(err, errsz, "无法打开临时 APK"); goto done; }
    if (parse_apk_layout(fin, &L, err, errsz) != 0) goto done;

    uint8_t *eocdNew = (uint8_t *)malloc(L.eocdLen ? L.eocdLen : 1);
    if (!eocdNew) { seterr(err, errsz, "内存不足"); goto done; }
    memcpy(eocdNew, L.eocd, L.eocdLen);
    if (L.eocdLen >= 20) wr32le(eocdNew + 16, (uint32_t)L.entriesEnd);

    uint8_t digest[32]; memset(digest, 0, sizeof(digest));
    if (useV2 || useV3 || useV4) {
        if (compute_apk_digest(fin, &L, eocdNew, L.eocdLen, digest) != 0) { free(eocdNew); seterr(err, errsz, "计算 APK 摘要失败"); goto done; }
    }

    /* Build v2 / v3 signer blocks. */
    if (useV2 || useV3) {
        Buf pairs = {0};
        int ok = 1;
        if (useV2) {
            uint8_t sig[512]; size_t sigLen = sizeof(sig);
            Buf sd = {0};
            buf_u32(&sd, 44); buf_u32(&sd, 40); buf_u32(&sd, SIG_ALG_RSA_SHA256); buf_u32(&sd, 32); buf_put(&sd, digest, 32);
            buf_certs_seq(&sd, signerCert->certDer, signerCert->certLen); buf_u32(&sd, 0);
            if (signFn(sd.p, sd.len, sig, &sigLen, signCtx) != 0 || sigLen == 0) { ok = 0; seterr(err, errsz, "V2 签名失败"); }
            buf_free(&sd);
            Buf v2val = {0};
            if (ok && make_signer_block(0, signerCert, digest, sig, sigLen, &v2val, err, errsz) != 0) ok = 0;
            if (ok && append_pair(&pairs, V2_BLOCK_ID, v2val.p, v2val.len) != 0) ok = 0;
            buf_free(&v2val);
        }
        if (ok && useV3) {
            uint8_t sig[512]; size_t sigLen = sizeof(sig);
            Buf sd = {0};
            buf_u32(&sd, 44); buf_u32(&sd, 40); buf_u32(&sd, SIG_ALG_RSA_SHA256); buf_u32(&sd, 32); buf_put(&sd, digest, 32);
            buf_certs_seq(&sd, signerCert->certDer, signerCert->certLen);
            buf_u32(&sd, V3_MIN_SDK); buf_u32(&sd, V3_MAX_SDK); buf_u32(&sd, 0);
            if (signFn(sd.p, sd.len, sig, &sigLen, signCtx) != 0 || sigLen == 0) { ok = 0; seterr(err, errsz, "V3 签名失败"); }
            buf_free(&sd);
            Buf v3val = {0};
            if (ok && make_signer_block(1, signerCert, digest, sig, sigLen, &v3val, err, errsz) != 0) ok = 0;
            if (ok && append_pair(&pairs, V3_BLOCK_ID, v3val.p, v3val.len) != 0) ok = 0;
            buf_free(&v3val);
        }
        if (ok) {
            size_t base = 8 + pairs.len + 24;
            size_t padTotal = (4096 - (base % 4096)) % 4096;
            if (padTotal > 0 && padTotal < 12) padTotal += 4096;
            size_t blockTotal = base + padTotal;
            size_t valueLen = padTotal >= 12 ? padTotal - 12 : 0;
            signingBlockLen = blockTotal;
            signingBlock = (uint8_t *)malloc(blockTotal);
            if (!signingBlock) { ok = 0; seterr(err, errsz, "内存不足"); }
            else {
                uint8_t *p = signingBlock;
                wr64le(p, (uint64_t)blockTotal - 8); p += 8;
                memcpy(p, pairs.p, pairs.len); p += pairs.len;
                if (valueLen > 0) {
                    wr64le(p, (uint64_t)valueLen + 4); p += 8;
                    wr32le(p, PAD_BLOCK_ID); p += 4;
                    memset(p, 0, valueLen); p += valueLen;
                }
                wr64le(p, (uint64_t)blockTotal - 8); p += 8;
                memcpy(p, "APK Sig Block 42", 16); p += 16;
                if ((size_t)(p - signingBlock) != blockTotal) ok = 0;
            }
        }
        buf_free(&pairs);
        if (!ok) { if (!(err && err[0])) seterr(err, errsz, "生成签名块失败"); free(eocdNew); goto done; }
    }

    uint8_t *eocdBuf = eocdNew;
    if (signingBlockLen > 0) {
        eocdBuf = (uint8_t *)malloc(L.eocdLen ? L.eocdLen : 1);
        if (!eocdBuf) { free(eocdNew); seterr(err, errsz, "内存不足"); goto done; }
        memcpy(eocdBuf, eocdNew, L.eocdLen);
        if (L.eocdLen >= 20) wr32le(eocdBuf + 16, (uint32_t)(L.entriesEnd + signingBlockLen));
        free(eocdNew); eocdNew = NULL;
    }
    fout = fopen(tmpOut, "wb");
    if (!fout) { free(eocdBuf); seterr(err, errsz, "无法写入签名 APK"); goto done; }
    {
        uint8_t *copybuf = (uint8_t *)malloc(1024 * 1024);
        if (!copybuf) { fclose(fout); fout = NULL; free(eocdBuf); seterr(err, errsz, "内存不足"); goto done; }
        uint64_t left = L.entriesEnd, off = 0;
        while (left > 0) {
            size_t n = (size_t)(left < 1024 * 1024 ? left : 1024 * 1024);
            if (read_at(fin, off, copybuf, n) != 0 || fwrite(copybuf, 1, n, fout) != n) { free(copybuf); fclose(fout); fout = NULL; free(eocdBuf); seterr(err, errsz, "写入签名 APK 失败"); goto done; }
            off += n; left -= n;
        }
        free(copybuf);
        if (signingBlockLen && fwrite(signingBlock, 1, signingBlockLen, fout) != signingBlockLen) { fclose(fout); fout = NULL; free(eocdBuf); seterr(err, errsz, "写入签名块失败"); goto done; }
        if (L.cdSize && fwrite(L.cd, 1, (size_t)L.cdSize, fout) != (size_t)L.cdSize) { fclose(fout); fout = NULL; free(eocdBuf); seterr(err, errsz, "写入 APK 目录失败"); goto done; }
        if (fwrite(eocdBuf, 1, L.eocdLen, fout) != L.eocdLen) { fclose(fout); fout = NULL; free(eocdBuf); seterr(err, errsz, "写入 APK 尾记录失败"); goto done; }
    }
    fflush(fout); fclose(fout); fout = NULL;
    free(eocdBuf); eocdNew = NULL; eocdBuf = NULL;
    if (rename(tmpOut, outApkPath) != 0) { seterr(err, errsz, "保存签名 APK 失败"); goto done; }
    rc = 0;

    /* V4 idsig sidecar. */
    if (useV4 && outIdsigPath) {
        FILE *fapk = fopen(outApkPath, "rb");
        if (!fapk) { seterr(err, errsz, "无法读取签名后的 APK"); rc = -1; goto done; }
        uint64_t apkSize = 0;
        fseeko(fapk, 0, SEEK_END); apkSize = (uint64_t)ftello(fapk); fseeko(fapk, 0, SEEK_SET);
        V4Tree tree; memset(&tree, 0, sizeof(tree));
        uint8_t merkleRoot[32]; uint8_t *treeBytes = NULL; size_t treeLen = 0;
        if (v4_build_tree(fapk, apkSize, &tree, merkleRoot, &treeBytes, &treeLen, err, errsz) != 0) { fclose(fapk); goto done; }
        /* HashingInfo: alg=1, log2=12, salt len 0, rawRootHash len 32 + root */
        Buf hi = {0};
        buf_u32(&hi, 1); uint8_t l2 = 12; buf_put(&hi, &l2, 1); buf_u32(&hi, 0); buf_bytes(&hi, merkleRoot, 32);
        /* signed data for V4 */
        size_t certLen = signerCert->certLen, spkiLen = signerCert->spkiLen;
        uint32_t total = (uint32_t)(17 + 4 + 36 + 36 + 4 + certLen + 4);
        Buf v4sd = {0};
        buf_u32(&v4sd, total); buf_u64(&v4sd, apkSize); buf_u32(&v4sd, 1); buf_put(&v4sd, &l2, 1);
        buf_u32(&v4sd, 0); buf_bytes(&v4sd, merkleRoot, 32); buf_bytes(&v4sd, digest, 32);
        buf_bytes(&v4sd, signerCert->certDer, certLen); buf_u32(&v4sd, 0);
        uint8_t v4sig[512]; size_t v4sigLen = sizeof(v4sig);
        int v4ok = (v4sd.len == total) && signFn(v4sd.p, v4sd.len, v4sig, &v4sigLen, signCtx) == 0 && v4sigLen > 0;
        buf_free(&v4sd);
        if (!v4ok) { seterr(err, errsz, "V4 签名失败"); buf_free(&hi); free(treeBytes); v4_tree_free(&tree); fclose(fapk); rc = -1; goto done; }
        Buf si = {0};
        buf_bytes(&si, digest, 32); buf_bytes(&si, signerCert->certDer, certLen); buf_u32(&si, 0);
        buf_bytes(&si, signerCert->spkiDer, spkiLen); buf_u32(&si, SIG_ALG_RSA_SHA256); buf_bytes(&si, v4sig, v4sigLen);
        Buf idsig = {0};
        buf_u32(&idsig, 2); buf_bytes(&idsig, hi.p, hi.len); buf_bytes(&idsig, si.p, si.len);
        buf_u32(&idsig, (uint32_t)treeLen); buf_put(&idsig, treeBytes, treeLen);
        buf_free(&hi); buf_free(&si); free(treeBytes); v4_tree_free(&tree); fclose(fapk);
        FILE *fid = fopen(outIdsigPath, "wb");
        if (!fid) { buf_free(&idsig); seterr(err, errsz, "无法写入 V4 .idsig 文件"); rc = -1; goto done; }
        int wr = (fwrite(idsig.p, 1, idsig.len, fid) == idsig.len);
        fclose(fid); buf_free(&idsig);
        if (!wr) { remove(outIdsigPath); seterr(err, errsz, "写入 V4 .idsig 失败"); rc = -1; goto done; }
        if (outV4Written) *outV4Written = 1;
    }

done:
    if (fin) fclose(fin);
    if (fout) fclose(fout);
    free(signingBlock);
    free_layout(&L);
    free(v1Man); free(v1SF); free(v1Rsa);
    remove(stagePath); remove(tmpOut);
    return rc;
}