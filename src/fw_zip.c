#define _GNU_SOURCE
#include "fw_zip.h"
#include "fw_crypto.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <dirent.h>
#include <unistd.h>
#include <errno.h>
#include <zlib.h>
#include <time.h>

static uint16_t rd16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static uint32_t rd32(const uint8_t *p) { return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24); }
static void wr16(uint8_t *p, uint16_t v) { p[0] = v & 0xff; p[1] = v >> 8; }
static void wr32(uint8_t *p, uint32_t v) { p[0]=v; p[1]=v>>8; p[2]=v>>16; p[3]=v>>24; }
static void seterr(char *err, size_t n, const char *msg) { if (err && n) { snprintf(err, n, "%s", msg); } }

static int mkdir_p(const char *path) {
    char tmp[4096];
    snprintf(tmp, sizeof(tmp), "%s", path);
    size_t len = strlen(tmp);
    if (len == 0) return -1;
    if (tmp[len-1] == '/') tmp[len-1] = 0;
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = 0;
            if (mkdir(tmp, 0755) != 0 && errno != EEXIST) return -1;
            *p = '/';
        }
    }
    if (mkdir(tmp, 0755) != 0 && errno != EEXIST) return -1;
    return 0;
}

static uint8_t *read_whole(const char *path, size_t *outLen) {
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    fseeko(f, 0, SEEK_END);
    off_t sz = ftello(f);
    if (sz < 0) { fclose(f); return NULL; }
    fseeko(f, 0, SEEK_SET);
    uint8_t *buf = (uint8_t *)malloc((size_t)sz + 1);
    if (!buf) { fclose(f); return NULL; }
    if (sz > 0 && fread(buf, 1, (size_t)sz, f) != (size_t)sz) { free(buf); fclose(f); return NULL; }
    fclose(f);
    buf[sz] = 0;
    *outLen = (size_t)sz;
    return buf;
}

static int read_at(FILE *f, uint64_t off, void *buf, size_t len) {
    if (fseeko(f, (off_t)off, SEEK_SET) != 0) return -1;
    if (len && fread(buf, 1, len, f) != len) return -1;
    return 0;
}

/* parse AES extra field */
static void parse_extra(FWZipEntry *e) {
    e->aes_version = 0; e->aes_strength = 0; e->aes_compression = 0;
    const uint8_t *p = e->extra;
    size_t left = e->extra_len;
    while (p && left >= 4) {
        uint16_t id = rd16(p), len = rd16(p + 2);
        if ((size_t)len + 4 > left) break;
        if (id == 0x9901 && len >= 7) {
            e->aes_version = rd16(p + 4);
            e->aes_strength = p[8];
            e->aes_compression = rd16(p + 9);
        }
        p += 4 + len; left -= 4 + len;
    }
}

int fw_zip_list(const char *zipPath, FWZipList **outList, char *err, size_t errsz) {
    *outList = NULL;
    FILE *f = fopen(zipPath, "rb");
    if (!f) { seterr(err, errsz, "无法打开文件"); return -1; }
    fseeko(f, 0, SEEK_END);
    off_t fsz = ftello(f);
    if (fsz < 22) { fclose(f); seterr(err, errsz, "不是有效的 ZIP 文件"); return -1; }
    size_t tailLen = fsz < 65557 ? (size_t)fsz : 65557;
    uint8_t *tail = (uint8_t *)malloc(tailLen);
    if (!tail || read_at(f, (uint64_t)(fsz - tailLen), tail, tailLen) != 0) {
        free(tail); fclose(f); seterr(err, errsz, "读取 ZIP 失败"); return -1;
    }
    ssize_t eocd = -1;
    for (ssize_t i = (ssize_t)tailLen - 22; i >= 0; i--) {
        if (rd32(tail + i) == 0x06054b50u) {
            uint16_t cl = rd16(tail + i + 20);
            if ((size_t)i + 22 + cl <= tailLen) { eocd = i; break; }
        }
    }
    if (eocd < 0) { free(tail); fclose(f); seterr(err, errsz, "不是有效的 ZIP 文件"); return -1; }
    uint16_t disk = rd16(tail + eocd + 4), cdDisk = rd16(tail + eocd + 6);
    uint16_t total = rd16(tail + eocd + 10);
    uint32_t cdSize = rd32(tail + eocd + 12), cdOff = rd32(tail + eocd + 16);
    if (disk != 0 || cdDisk != 0) { free(tail); fclose(f); seterr(err, errsz, "不支持分卷 ZIP"); return -1; }
    if (total == 0xffff || cdSize == 0xffffffffu || cdOff == 0xffffffffu) {
        free(tail); fclose(f); seterr(err, errsz, "暂不支持 ZIP64 格式"); return -1;
    }
    /* 拼接/伪装文件（例如 7z、PDF 后面追加 ZIP，或改后缀的“多变身”文件）：EOCD 里记录的目录偏移是相对 ZIP 自身起点算的，
       实际文件前面多了一段前缀，需要按 EOCD 实际位置把偏移补齐，否则会读到错误位置导致只解出前面那段或直接报损坏 */
    uint64_t eocdAbs = (uint64_t)(fsz - (off_t)tailLen + eocd);
    uint64_t prefixDelta = 0;
    if (eocdAbs > (uint64_t)cdOff + (uint64_t)cdSize) prefixDelta = eocdAbs - ((uint64_t)cdOff + (uint64_t)cdSize);
    free(tail);
    if ((uint64_t)cdSize > (uint64_t)fsz) { fclose(f); seterr(err, errsz, "ZIP 目录损坏"); return -1; }
    uint64_t realCdOff = (uint64_t)cdOff + prefixDelta;
    if (total > 0) {
        uint8_t sig[4] = {0};
        if (realCdOff + cdSize > (uint64_t)fsz || read_at(f, realCdOff, sig, 4) != 0 || rd32(sig) != 0x02014b50u) {
            /* 前缀推算不对时退回按原始偏移读一次，仍不对就报损坏 */
            if (prefixDelta != 0 && (uint64_t)cdOff + cdSize <= (uint64_t)fsz && read_at(f, cdOff, sig, 4) == 0 && rd32(sig) == 0x02014b50u) { prefixDelta = 0; realCdOff = cdOff; }
            else { fclose(f); seterr(err, errsz, "ZIP 目录损坏"); return -1; }
        }
    }
    uint8_t *cd = (uint8_t *)malloc(cdSize + 1);
    if (!cd || read_at(f, realCdOff, cd, cdSize) != 0) { free(cd); fclose(f); seterr(err, errsz, "读取 ZIP 目录失败"); return -1; }
    FWZipList *list = (FWZipList *)calloc(1, sizeof(FWZipList));
    list->entries = (FWZipEntry *)calloc(total ? total : 1, sizeof(FWZipEntry));
    size_t pos = 0;
    int count = 0;
    for (int i = 0; i < total; i++) {
        if (pos + 46 > cdSize || rd32(cd + pos) != 0x02014b50u) break;
        const uint8_t *p = cd + pos;
        uint16_t nameLen = rd16(p + 28), extraLen = rd16(p + 30), commentLen = rd16(p + 32);
        if (pos + 46 + nameLen + extraLen + commentLen > cdSize) break;
        FWZipEntry *e = &list->entries[count];
        e->version_needed = rd16(p + 6);
        e->flags = rd16(p + 8);
        e->method = rd16(p + 10);
        e->dos_time = rd16(p + 12);
        e->dos_date = rd16(p + 14);
        e->crc = rd32(p + 16);
        e->csize = rd32(p + 20);
        e->usize = rd32(p + 24);
        e->external_attr = rd32(p + 38);
        e->local_off = rd32(p + 42);
        if (e->csize == 0xffffffffu || e->usize == 0xffffffffu || e->local_off == 0xffffffffu) {
            for (int k = 0; k < count; k++) free(list->entries[k].name), free(list->entries[k].extra);
            free(list->entries); free(list); free(cd); fclose(f);
            seterr(err, errsz, "暂不支持 ZIP64 格式"); return -1;
        }
        e->name = (char *)malloc(nameLen + 1);
        memcpy(e->name, p + 46, nameLen); e->name[nameLen] = 0;
        for (char *q = e->name; *q; q++) if (*q == '\\') *q = '/';
        e->extra_len = extraLen;
        if (extraLen) { e->extra = (uint8_t *)malloc(extraLen); memcpy(e->extra, p + 46 + nameLen, extraLen); }
        parse_extra(e);
        e->encrypted = (e->flags & 1) || e->method == 99;
        e->is_dir = (nameLen > 0 && e->name[nameLen-1] == '/') || ((e->external_attr & 0x40000000u) != 0 && e->usize == 0);
        pos += 46 + nameLen + extraLen + commentLen;
        count++;
    }
    free(cd);
    list->count = count;
    /* resolve data offsets */
    for (int i = 0; i < list->count; i++) {
        FWZipEntry *e = &list->entries[i];
        e->local_off += prefixDelta;
        uint8_t lh[30];
        if (read_at(f, e->local_off, lh, 30) != 0 || rd32(lh) != 0x04034b50u) {
            fw_zip_list_free(list); fclose(f); seterr(err, errsz, "ZIP 本地文件头损坏"); return -1;
        }
        e->data_off = e->local_off + 30 + rd16(lh + 26) + rd16(lh + 28);
    }
    fclose(f);
    *outList = list;
    return 0;
}

void fw_zip_list_free(FWZipList *list) {
    if (!list) return;
    for (int i = 0; i < list->count; i++) { free(list->entries[i].name); free(list->entries[i].extra); }
    free(list->entries); free(list->comment); free(list);
}

int fw_zip_find(const FWZipList *list, const char *name) {
    for (int i = 0; i < list->count; i++) if (strcmp(list->entries[i].name, name) == 0) return i;
    return -1;
}

static int inflate_raw(const uint8_t *src, size_t srclen, uint8_t *dst, size_t dstlen, size_t *outlen) {
    z_stream zs; memset(&zs, 0, sizeof(zs));
    if (inflateInit2(&zs, -15) != Z_OK) return -1;
    zs.next_in = (Bytef *)src; zs.avail_in = (uInt)srclen;
    zs.next_out = dst; zs.avail_out = (uInt)dstlen;
    int r = inflate(&zs, Z_FINISH);
    int ok = (r == Z_STREAM_END) || (r == Z_OK && zs.avail_out == 0);
    *outlen = zs.total_out;
    inflateEnd(&zs);
    return ok ? 0 : -1;
}

static int deflate_raw(const uint8_t *src, size_t srclen, uint8_t **out, size_t *outlen) {
    z_stream zs; memset(&zs, 0, sizeof(zs));
    if (deflateInit2(&zs, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY) != Z_OK) return -1;
    uLong bound = deflateBound(&zs, (uLong)srclen) + 64;
    uint8_t *buf = (uint8_t *)malloc((size_t)bound);
    if (!buf) { deflateEnd(&zs); return -1; }
    zs.next_in = (Bytef *)src; zs.avail_in = (uInt)srclen;
    zs.next_out = buf; zs.avail_out = (uInt)bound;
    int r = deflate(&zs, Z_FINISH);
    if (r != Z_STREAM_END) { deflateEnd(&zs); free(buf); return -1; }
    *outlen = zs.total_out; *out = buf; deflateEnd(&zs); return 0;
}

int fw_zip_extract_entry_data(const char *zipPath, const FWZipList *list, int idx,
                              const char *password, uint8_t **outData, size_t *outLen,
                              char *err, size_t errsz) {
    *outData = NULL; *outLen = 0;
    if (!list || idx < 0 || idx >= list->count) { seterr(err, errsz, "条目不存在"); return -1; }
    const FWZipEntry *e = &list->entries[idx];
    if (e->is_dir) { uint8_t *z = (uint8_t *)calloc(1,1); *outData = z; *outLen = 0; return 0; }
    if (e->csize > (uint64_t)2 * 1024 * 1024 * 1024 || e->usize > (uint64_t)2 * 1024 * 1024 * 1024) {
        seterr(err, errsz, "文件过大，暂不支持"); return -1;
    }
    FILE *f = fopen(zipPath, "rb");
    if (!f) { seterr(err, errsz, "无法打开压缩包"); return -1; }
    uint8_t *raw = (uint8_t *)malloc((size_t)e->csize + 1);
    if (!raw || read_at(f, e->data_off, raw, (size_t)e->csize) != 0) {
        free(raw); fclose(f); seterr(err, errsz, "读取压缩数据失败"); return -1;
    }
    fclose(f);
    const char *pwd = password ? password : "";
    int method = e->method;
    uint8_t *comp = NULL; size_t compLen = 0;
    uint8_t *plain = NULL; size_t plainLen = 0;
    if (e->method == 99) {
        if (pwd[0] == 0) { free(raw); seterr(err, errsz, "该压缩包已加密，请输入密码"); return -1; }
        int strength = e->aes_strength;
        size_t keyLen = strength == 1 ? 16 : (strength == 2 ? 24 : 32);
        size_t saltLen = strength == 1 ? 8 : (strength == 2 ? 12 : 16);
        if (e->csize < saltLen + 2 + 10) { free(raw); seterr(err, errsz, "加密数据损坏"); return -1; }
        size_t ctLen = (size_t)e->csize - saltLen - 2 - 10;
        uint8_t *salt = raw;
        uint8_t *pv = raw + saltLen;
        uint8_t *ct = raw + saltLen + 2;
        uint8_t *auth = raw + saltLen + 2 + ctLen;
        uint8_t dk[66];
        fw_pbkdf2_sha1((const uint8_t *)pwd, strlen(pwd), salt, saltLen, 1000, dk, 2 * keyLen + 2);
        if (dk[2*keyLen] != pv[0] || dk[2*keyLen+1] != pv[1]) {
            free(raw); seterr(err, errsz, "密码错误"); return -1;
        }
        uint8_t mac[20];
        fw_hmac_sha1(dk + keyLen, keyLen, ct, ctLen, mac);
        if (memcmp(mac, auth, 10) != 0) {
            free(raw); seterr(err, errsz, "密码错误或文件已损坏"); return -1;
        }
        comp = (uint8_t *)malloc(ctLen ? ctLen : 1);
        fw_aes_ctr_xor(dk, (int)keyLen, ct, comp, ctLen, 1);
        compLen = ctLen;
        method = e->aes_compression;
        if (method != 0 && method != 8) { free(comp); free(raw); seterr(err, errsz, "不支持的压缩算法"); return -1; }
    } else if (e->encrypted) {
        if (pwd[0] == 0) { free(raw); seterr(err, errsz, "该压缩包已加密，请输入密码"); return -1; }
        if (e->csize < 12) { free(raw); seterr(err, errsz, "加密数据损坏"); return -1; }
        FWZipCrypto z; fw_zipcrypto_init(&z, pwd);
        uint8_t hdr[12];
        for (int i = 0; i < 12; i++) hdr[i] = fw_zipcrypto_decrypt_byte(&z, raw[i]);
        uint8_t chk = (uint8_t)(e->crc >> 24);
        uint8_t chk2 = (uint8_t)((e->dos_time >> 8) & 0xff);
        if (hdr[11] != chk && hdr[11] != chk2) {
            free(raw); seterr(err, errsz, "密码错误"); return -1;
        }
        compLen = (size_t)e->csize - 12;
        comp = (uint8_t *)malloc(compLen ? compLen : 1);
        size_t k = 0; for (size_t i = 12; i < (size_t)e->csize; i++) comp[k++] = fw_zipcrypto_decrypt_byte(&z, raw[i]);
        method = e->method;
        if (method != 0 && method != 8) { free(comp); free(raw); seterr(err, errsz, "不支持的压缩算法"); return -1; }
    } else {
        comp = raw; compLen = (size_t)e->csize; raw = NULL;
        if (method != 0 && method != 8) { free(comp); seterr(err, errsz, "不支持的压缩算法"); return -1; }
    }
    free(raw);
    plain = (uint8_t *)malloc((size_t)e->usize + 1);
    if (!plain) { free(comp); seterr(err, errsz, "内存不足"); return -1; }
    if (method == 0) {
        if (compLen < (size_t)e->usize) { free(comp); free(plain); seterr(err, errsz, "数据长度错误"); return -1; }
        memcpy(plain, comp, (size_t)e->usize); plainLen = (size_t)e->usize;
    } else {
        size_t got = 0;
        if (inflate_raw(comp, compLen, plain, (size_t)e->usize, &got) != 0 || got != (size_t)e->usize) {
            free(comp); free(plain); seterr(err, errsz, "解压失败，数据可能已损坏"); return -1;
        }
        plainLen = got;
    }
    free(comp);
    if (e->crc != 0) {
        uint32_t c = fw_crc32_raw(0, plain, plainLen);
        if (c != e->crc) { free(plain); seterr(err, errsz, "CRC 校验失败，文件可能已损坏"); return -1; }
    }
    plain[plainLen] = 0;
    *outData = plain; *outLen = plainLen;
    return 0;
}

static int safe_name(const char *name) {
    if (!name || !*name) return 0;
    if (name[0] == '/') return 0;
    const char *p = name;
    while (*p) {
        if (p[0] == '.' && p[1] == '.' && (p[2] == '/' || p[2] == 0)) return 0;
        if (*p == '/' && p[1] == '/' ) return 0;
        p++;
    }
    return 1;
}

int fw_zip_extract_all(const char *zipPath, const char *destDir, const char *password,
                       int *outCount, char *err, size_t errsz) {
    if (outCount) *outCount = 0;
    FWZipList *list = NULL;
    if (fw_zip_list(zipPath, &list, err, errsz) != 0) return -1;
    if (mkdir_p(destDir) != 0) { fw_zip_list_free(list); seterr(err, errsz, "无法创建解压目录"); return -1; }
    /* check encrypted and empty password up-front */
    if ((!password || !password[0])) {
        for (int i = 0; i < list->count; i++) if (list->entries[i].encrypted && !list->entries[i].is_dir) {
            fw_zip_list_free(list); seterr(err, errsz, "该压缩包已加密，请输入密码"); return -1;
        }
    }
    int okCount = 0;
    char path[4096];
    for (int i = 0; i < list->count; i++) {
        FWZipEntry *e = &list->entries[i];
        if (!safe_name(e->name)) continue;
        if (e->is_dir) {
            int pn = snprintf(path, sizeof(path), "%s/%s", destDir, e->name);
            if (pn < 0 || (size_t)pn >= sizeof(path)) continue;
            mkdir_p(path);
            continue;
        }
        int pn = snprintf(path, sizeof(path), "%s/%s", destDir, e->name);
        if (pn < 0 || (size_t)pn >= sizeof(path)) {
            fw_zip_list_free(list); seterr(err, errsz, "压缩包内有路径过长的文件，无法解压");
            return -1;
        }
        char *slash = strrchr(path, '/');
        if (slash) { *slash = 0; mkdir_p(path); *slash = '/'; }
        uint8_t *data = NULL; size_t len = 0;
        if (fw_zip_extract_entry_data(zipPath, list, i, password, &data, &len, err, errsz) != 0) {
            fw_zip_list_free(list); return -1;
        }
        FILE *out = fopen(path, "wb");
        if (!out || (len && fwrite(data, 1, len, out) != len)) {
            if (out) fclose(out);
            free(data); fw_zip_list_free(list); seterr(err, errsz, "写入解压文件失败"); return -1;
        }
        fclose(out); free(data); okCount++;
        /* 还原可执行权限，否则重打包后程序文件丢失 +x */
        mode_t perm = (e->external_attr >> 16) & 0777;
        if (perm) chmod(path, perm | 0600);
    }
    fw_zip_list_free(list);
    if (outCount) *outCount = okCount;
    return 0;
}

/* ---------------- ZIP writer ---------------- */
typedef struct {
    char *name;
    uint16_t method, flags, version_needed;
    uint32_t crc, dos_time, dos_date, ext_attr;
    uint64_t csize, usize, local_off;
    uint8_t *extra; uint16_t extra_len;
} CDItem;

typedef struct {
    FILE *f;
    CDItem *items;
    int count, cap;
    char *password;
    int apkMode;
    uint16_t nowTime, nowDate;
} ZipWriter;

static void dos_now(uint16_t *t, uint16_t *d) {
    time_t now = time(NULL); struct tm *tm = localtime(&now);
    if (!tm) { *t = 0; *d = 0x21; return; }
    *t = (uint16_t)((tm->tm_hour << 11) | (tm->tm_min << 5) | (tm->tm_sec / 2));
    *d = (uint16_t)(((tm->tm_year - 80) << 9) | ((tm->tm_mon + 1) << 5) | tm->tm_mday);
}

static int zw_cd_add(ZipWriter *w, const CDItem *it) {
    if (w->count == w->cap) {
        w->cap = w->cap ? w->cap * 2 : 32;
        w->items = (CDItem *)realloc(w->items, sizeof(CDItem) * w->cap);
    }
    w->items[w->count++] = *it;
    return 0;
}

static int zw_w(FILE *f, const void *p, size_t n) {
    if (n == 0) return 0;
    return fwrite(p, 1, n, f) == n ? 0 : -1;
}

static int zw_add_entry(ZipWriter *w, const char *zipName, const uint8_t *data, size_t len, int isDir, const char *diskPath, char *err, size_t errsz) {
    char nameBuf[4096];
    snprintf(nameBuf, sizeof(nameBuf), "%s", zipName);
    size_t nlen = strlen(nameBuf);
    if (isDir && (nlen == 0 || nameBuf[nlen-1] != '/')) { if (nlen + 1 < sizeof(nameBuf)) { nameBuf[nlen++] = '/'; nameBuf[nlen] = 0; } }
    for (size_t i = 0; i < nlen; i++) if (nameBuf[i] == '\\') nameBuf[i] = '/';
    if (nlen > 65535) { seterr(err, errsz, "文件名过长"); return -1; }
    uint32_t crc = 0, csize = 0, usize = (uint32_t)len;
    uint16_t method = 0, flags = 0x0800, version = 20;
    uint8_t *extra = NULL; uint16_t extraLen = 0;
    uint8_t *payload = NULL; size_t payloadLen = 0;
    if (!isDir) {
        crc = fw_crc32_raw(0, data, len);
        int forceStore = 0;
        if (w->apkMode && diskPath) {
            const char *dot = strrchr(diskPath, '.');
            if (dot && (strcasecmp(dot, ".arsc") == 0 || strcasecmp(dot, ".so") == 0)) forceStore = 1;
        }
        uint8_t *comp = NULL; size_t compLen = 0;
        if (!forceStore && len > 0 && deflate_raw(data, len, &comp, &compLen) == 0 && compLen < len) {
            method = 8; payload = comp; payloadLen = compLen;
        } else {
            free(comp); method = 0; payload = (uint8_t *)malloc(len ? len : 1); if (len) memcpy(payload, data, len); payloadLen = len;
        }
        const char *pwd = w->password ? w->password : "";
        if (pwd[0]) {
            flags |= 1;
            method = 99; version = 51;
            uint16_t actualMethod = method; /* overwritten below */
            actualMethod = (payloadLen < len) ? 8 : 0;
            if (forceStore) actualMethod = 0;
            /* recompute payload matching actualMethod: we already picked by size/forceStore */
            uint8_t salt[16];
            FILE *r = fopen("/dev/urandom", "rb");
            if (r) { if (fread(salt, 1, 16, r) != 16) { memset(salt, 0, 16); } fclose(r); } else { time_t t = time(NULL); for (int i=0;i<16;i++) salt[i] = (uint8_t)(t + i*37); }
            uint8_t dk[66];
            fw_pbkdf2_sha1((const uint8_t *)pwd, strlen(pwd), salt, 16, 1000, dk, 66);
            uint8_t *enc = (uint8_t *)malloc(payloadLen ? payloadLen : 1);
            fw_aes256_ctr_xor(dk, payload, enc, payloadLen, 1);
            uint8_t mac[20];
            fw_hmac_sha1(dk + 32, 32, enc, payloadLen, mac);
            payloadLen = 16 + 2 + payloadLen + 10;
            uint8_t *all = (uint8_t *)malloc(payloadLen);
            memcpy(all, salt, 16);
            all[16] = dk[64]; all[17] = dk[65];
            memcpy(all + 18, enc, payloadLen - 28);
            memcpy(all + payloadLen - 10, mac, 10);
            free(enc);
            /* build AES extra: id 0x9901 len 7, version 2, 'AE', strength 3, actual method */
            extraLen = 11; extra = (uint8_t *)calloc(1, 11);
            wr16(extra, 0x9901); wr16(extra + 2, 7); wr16(extra + 4, 2); extra[6] = 'A'; extra[7] = 'E'; extra[8] = 3; wr16(extra + 9, actualMethod);
            free(payload); payload = all; csize = (uint32_t)payloadLen;
            crc = 0; /* AE-2 */
        } else {
            csize = (uint32_t)payloadLen;
        }
    }
    if (len > 0xffffffffu || payloadLen > 0xffffffffu) { free(payload); free(extra); seterr(err, errsz, "单个文件超过 4GB，暂不支持"); return -1; }
    int needPad = 0;
    if (w->apkMode && !isDir && diskPath) {
        const char *dot = strrchr(diskPath, '.');
        if (dot && (strcasecmp(dot, ".arsc") == 0 || strcasecmp(dot, ".so") == 0)) needPad = 1;
    }
    uint64_t curOff = (uint64_t)ftello(w->f);
    /* 原生库按 16KB 页对齐（同时满足 4KB），其余按 4 字节；填充放在本地头的扩展字段里 */
    static uint8_t padField[16384 + 8]; uint16_t padFieldLen = 0;
    if (needPad) {
        const char *ext = strrchr(diskPath, '.');
        size_t align = strcasecmp(ext, ".so") == 0 ? 16384 : 4;
        size_t base = (size_t)(curOff + 30 + nlen + extraLen + 4);
        uint16_t padLen = (uint16_t)((align - (base % align)) % align);
        padFieldLen = 4 + padLen;
        memset(padField, 0, padFieldLen);
        wr16(padField, 0xd935); wr16(padField + 2, padLen);
    }
    uint16_t totalExtra = extraLen + padFieldLen;
    uint64_t localOff = curOff;
    uint8_t h[30]; memset(h, 0, 30);
    wr32(h, 0x04034b50u); wr16(h + 4, version); wr16(h + 6, flags); wr16(h + 8, method);
    wr16(h + 10, w->nowTime); wr16(h + 12, w->nowDate); wr32(h + 14, crc); wr32(h + 18, csize); wr32(h + 22, usize);
    wr16(h + 26, (uint16_t)nlen); wr16(h + 28, totalExtra);
    int wrErr = zw_w(w->f, h, 30) || zw_w(w->f, nameBuf, nlen) ||
                (extraLen && zw_w(w->f, extra, extraLen)) ||
                (padFieldLen && zw_w(w->f, padField, padFieldLen)) ||
                (payloadLen && zw_w(w->f, payload, payloadLen));
    if (wrErr) { free(payload); free(extra); seterr(err, errsz, "写入压缩包失败（存储空间不足？）"); return -1; }
    CDItem it; memset(&it, 0, sizeof(it));
    it.name = strdup(nameBuf); it.method = method; it.flags = flags; it.version_needed = version;
    it.crc = crc; it.dos_time = w->nowTime; it.dos_date = w->nowDate; it.ext_attr = isDir ? 0x41ED0010u : 0x81A40000u;
    it.csize = csize; it.usize = usize; it.local_off = localOff;
    uint8_t *cextra = NULL;
    if (totalExtra) { cextra = (uint8_t *)malloc(totalExtra); if (extraLen) memcpy(cextra, extra, extraLen); if (padFieldLen) memcpy(cextra + extraLen, padField, padFieldLen); }
    it.extra = cextra; it.extra_len = totalExtra;
    zw_cd_add(w, &it);
    free(payload); free(extra);
    return 0;
}

static int zw_add_disk_path(ZipWriter *w, const char *diskPath, const char *zipName, char *err, size_t errsz) {
    struct stat st;
    if (lstat(diskPath, &st) != 0) return 0;
    if (S_ISLNK(st.st_mode)) return 0;
    if (S_ISDIR(st.st_mode)) {
        if (zw_add_entry(w, zipName, NULL, 0, 1, diskPath, err, errsz) != 0) return -1;
        DIR *d = opendir(diskPath);
        if (!d) return 0;
        struct dirent *de;
        while ((de = readdir(d)) != NULL) {
            if (strcmp(de->d_name, ".") == 0 || strcmp(de->d_name, "..") == 0) continue;
            char dp[4096], zn[4096];
            snprintf(dp, sizeof(dp), "%s/%s", diskPath, de->d_name);
            snprintf(zn, sizeof(zn), "%s/%s", zipName, de->d_name);
            if (zw_add_disk_path(w, dp, zn, err, errsz) != 0) { closedir(d); return -1; }
        }
        closedir(d);
        return 0;
    }
    if (S_ISREG(st.st_mode)) {
        size_t len = 0; uint8_t *data = read_whole(diskPath, &len);
        if (!data) { seterr(err, errsz, "读取文件失败"); return -1; }
        int r = zw_add_entry(w, zipName, data, len, 0, diskPath, err, errsz);
        free(data);
        /* 打包时保留磁盘上的权限 */
        if (r == 0) w->items[w->count - 1].ext_attr = 0x80000000u | ((uint32_t)(st.st_mode & 0777) << 16);
        return r;
    }
    return 0;
}

static int zw_finish(ZipWriter *w, const char *outPath, char *err, size_t errsz) {
    if (w->count > 65535) { seterr(err, errsz, "文件数量过多"); return -1; }
    uint64_t cdStart = (uint64_t)ftello(w->f);
    for (int i = 0; i < w->count; i++) {
        CDItem *it = &w->items[i];
        if (it->csize > 0xffffffffu || it->usize > 0xffffffffu || it->local_off > 0xffffffffu) {
            seterr(err, errsz, "压缩包超过 4GB，暂不支持"); return -1;
        }
        size_t nlen = strlen(it->name);
        uint8_t h[46]; memset(h, 0, 46);
        wr32(h, 0x02014b50u); wr16(h + 4, 0x031E); wr16(h + 6, it->version_needed);
        wr16(h + 8, it->flags); wr16(h + 10, it->method); wr16(h + 12, it->dos_time); wr16(h + 14, it->dos_date);
        wr32(h + 16, it->crc); wr32(h + 20, (uint32_t)it->csize); wr32(h + 24, (uint32_t)it->usize);
        wr16(h + 28, (uint16_t)nlen); wr16(h + 30, it->extra_len); wr16(h + 32, 0); wr16(h + 34, 0); wr16(h + 36, 0);
        wr32(h + 38, it->ext_attr); wr32(h + 42, (uint32_t)it->local_off);
        if (zw_w(w->f, h, 46) || zw_w(w->f, it->name, nlen) || (it->extra_len && zw_w(w->f, it->extra, it->extra_len))) {
            seterr(err, errsz, "写入压缩包失败（存储空间不足？）"); return -1;
        }
    }
    uint64_t cdSize = (uint64_t)ftello(w->f) - cdStart;
    if (cdStart > 0xffffffffu || cdSize > 0xffffffffu) { seterr(err, errsz, "压缩包超过 4GB，暂不支持"); return -1; }
    uint8_t e[22]; memset(e, 0, 22);
    wr32(e, 0x06054b50u); wr16(e + 8, (uint16_t)w->count); wr16(e + 10, (uint16_t)w->count);
    wr32(e + 12, (uint32_t)cdSize); wr32(e + 16, (uint32_t)cdStart);
    if (zw_w(w->f, e, 22) || fflush(w->f) != 0) {
        seterr(err, errsz, "写入压缩包失败（存储空间不足？）"); return -1;
    }
    if (fclose(w->f) != 0) { w->f = NULL; seterr(err, errsz, "写入压缩包失败（存储空间不足？）"); return -1; }
    w->f = NULL;
    (void)outPath;
    return 0;
}

int fw_zip_create(const char *zipPath, const char *const *diskPaths, const char *const *zipNames,
                  int count, const char *password, char *err, size_t errsz) {
    char tmp[4096];
    snprintf(tmp, sizeof(tmp), "%s.tmp", zipPath);
    FILE *f = fopen(tmp, "wb");
    if (!f) { seterr(err, errsz, "无法创建压缩包"); return -1; }
    ZipWriter w; memset(&w, 0, sizeof(w));
    w.f = f; w.password = (char *)(password ? password : "");
    dos_now(&w.nowTime, &w.nowDate);
    for (int i = 0; i < count; i++) {
        if (zw_add_disk_path(&w, diskPaths[i], zipNames[i], err, errsz) != 0) {
            fclose(w.f); remove(tmp); return -1;
        }
    }
    int r = zw_finish(&w, tmp, err, errsz);
    if (r != 0 && w.f) { fclose(w.f); w.f = NULL; }
    for (int i = 0; i < w.count; i++) { free(w.items[i].name); free(w.items[i].extra); }
    free(w.items);
    if (r != 0) { remove(tmp); return -1; }
    if (rename(tmp, zipPath) != 0) { remove(tmp); seterr(err, errsz, "保存压缩包失败"); return -1; }
    return 0;
}

int fw_zip_pack_folder(const char *folderPath, const char *outZipPath, int apkMode, char *err, size_t errsz) {
    const char *base = strrchr(folderPath, '/');
    base = base ? base + 1 : folderPath;
    char tmp[4096];
    snprintf(tmp, sizeof(tmp), "%s.tmp", outZipPath);
    FILE *f = fopen(tmp, "wb");
    if (!f) { seterr(err, errsz, "无法创建压缩包"); return -1; }
    ZipWriter w; memset(&w, 0, sizeof(w));
    w.f = f; w.apkMode = apkMode; w.password = "";
    dos_now(&w.nowTime, &w.nowDate);
    /* Pack contents of folder (not the folder itself). */
    int failed = 0;
    DIR *d = opendir(folderPath);
    if (!d) { fclose(f); remove(tmp); seterr(err, errsz, "无法读取文件夹"); return -1; }
    struct dirent *de;
    while ((de = readdir(d)) != NULL) {
        if (strcmp(de->d_name, ".") == 0 || strcmp(de->d_name, "..") == 0) continue;
        char dp[4096]; snprintf(dp, sizeof(dp), "%s/%s", folderPath, de->d_name);
        if (zw_add_disk_path(&w, dp, de->d_name, err, errsz) != 0) { failed = 1; break; }
    }
    closedir(d);
    (void)base;
    if (failed) { fclose(w.f); remove(tmp); for (int i=0;i<w.count;i++){free(w.items[i].name);free(w.items[i].extra);} free(w.items); return -1; }
    int r = zw_finish(&w, tmp, err, errsz);
    if (r != 0 && w.f) { fclose(w.f); w.f = NULL; }
    for (int i = 0; i < w.count; i++) { free(w.items[i].name); free(w.items[i].extra); }
    free(w.items);
    if (r != 0) { remove(tmp); return -1; }
    if (rename(tmp, outZipPath) != 0) { remove(tmp); seterr(err, errsz, "保存 APK 失败"); return -1; }
    return 0;
}

int fw_zip_create_entries(const char *zipPath, const char *const *names,
                          const uint8_t *const *datas, const size_t *lens,
                          const int *isDirs, int count, char *err, size_t errsz) {
    char tmp[4096];
    snprintf(tmp, sizeof(tmp), "%s.tmp", zipPath);
    FILE *f = fopen(tmp, "wb");
    if (!f) { seterr(err, errsz, "无法创建压缩包"); return -1; }
    ZipWriter w; memset(&w, 0, sizeof(w));
    w.f = f; w.password = "";
    dos_now(&w.nowTime, &w.nowDate);
    int failed = 0;
    for (int i = 0; i < count; i++) {
        int isDir = isDirs ? isDirs[i] : 0;
        size_t len = lens ? lens[i] : 0;
        const uint8_t *data = datas ? datas[i] : NULL;
        if (!isDir && len > 0 && !data) { failed = 1; seterr(err, errsz, "写入条目失败"); break; }
        if (zw_add_entry(&w, names[i], data, len, isDir, NULL, err, errsz) != 0) { failed = 1; break; }
    }
    int r = failed ? -1 : zw_finish(&w, tmp, err, errsz);
    if (r != 0 && w.f) { fclose(w.f); w.f = NULL; }
    for (int i = 0; i < w.count; i++) { free(w.items[i].name); free(w.items[i].extra); }
    free(w.items);
    if (r != 0) { remove(tmp); return -1; }
    if (rename(tmp, zipPath) != 0) { remove(tmp); seterr(err, errsz, "保存压缩包失败"); return -1; }
    return 0;
}

/* Rebuild by raw-copying entries, optionally skipping entries and replacing/adding others. */
typedef struct { const char *name; const uint8_t *data; size_t len; int store; } FWZipAdd;

static int rebuild_zip_ex(const char *zipPath, const char *outPath,
                          const FWZipAdd *adds, int addCount,
                          FWZipSkipFn skipFn, void *skipCtx,
                          char *err, size_t errsz) {
    FWZipList *list = NULL;
    if (fw_zip_list(zipPath, &list, err, errsz) != 0) return -1;
    FILE *in = fopen(zipPath, "rb");
    if (!in) { fw_zip_list_free(list); seterr(err, errsz, "无法打开压缩包"); return -1; }
    char tmp[4096]; snprintf(tmp, sizeof(tmp), "%s.fwtmp", outPath);
    FILE *out = fopen(tmp, "wb");
    if (!out) { fclose(in); fw_zip_list_free(list); seterr(err, errsz, "无法写入文件"); return -1; }
    int cap = list->count + addCount + 2;
    CDItem *items = (CDItem *)calloc((size_t)cap, sizeof(CDItem));
    int *used = (int *)calloc((size_t)(addCount > 0 ? addCount : 1), sizeof(int));
    if (!items || !used) { free(items); free(used); fclose(out); fclose(in); fw_zip_list_free(list); remove(tmp); seterr(err, errsz, "内存不足"); return -1; }
    int n = 0, fail = 0;
    const char *failMsg = "写入 ZIP 失败";
    uint16_t nowT, nowD; dos_now(&nowT, &nowD);

    for (int i = 0; i < list->count && !fail; i++) {
        FWZipEntry *e = &list->entries[i];
        if (skipFn && skipFn(e->name, skipCtx)) continue;
        int ai = -1;
        for (int k = 0; k < addCount; k++) {
            if (!used[k] && strcmp(adds[k].name, e->name) == 0) { ai = k; break; }
        }
        int isTarget = (ai >= 0);
        const uint8_t *newData = isTarget ? adds[ai].data : NULL;
        size_t newLen = isTarget ? adds[ai].len : 0;
        int store = isTarget ? adds[ai].store : 1;
        if (isTarget) used[ai] = 1;
        uint64_t beforeOff = (uint64_t)ftello(out);
        if (e->encrypted && !e->is_dir && !isTarget) {
            fclose(out); fclose(in); free(items); free(used); fw_zip_list_free(list); remove(tmp);
            seterr(err, errsz, "不支持编辑加密压缩包"); return -1;
        }
        const uint8_t *payload = NULL; size_t payloadLen = 0; uint8_t *raw = NULL;
        uint16_t method = e->method, flags = (e->flags & ~(1 << 3)) | 0x0800, version = e->version_needed;
        uint32_t crc = e->crc, csize = (uint32_t)e->csize, usize = (uint32_t)e->usize;
        uint8_t *extra = NULL; uint16_t extraLen = 0;
        if (isTarget) {
            crc = fw_crc32_raw(0, newData, newLen);
            method = 0; version = 20; flags = 0x0800;
            if (!store && newLen > 0) {
                uint8_t *comp = NULL; size_t clen = 0;
                if (deflate_raw(newData, newLen, &comp, &clen) == 0 && clen < newLen) { method = 8; raw = comp; payload = comp; payloadLen = clen; }
                else { free(comp); method = 0; raw = (uint8_t *)malloc(newLen ? newLen : 1); if (newLen) memcpy(raw, newData, newLen); payload = raw; payloadLen = newLen; }
            } else {
                method = 0; raw = (uint8_t *)malloc(newLen ? newLen : 1);
                if (!raw) { fail = 1; failMsg = "内存不足"; break; }
                if (newLen) memcpy(raw, newData, newLen);
                payload = raw; payloadLen = newLen;
            }
            csize = (uint32_t)payloadLen; usize = (uint32_t)newLen;
            const char *dot = strrchr(e->name, '.');
            if (method == 0 && dot && (strcasecmp(dot, ".arsc") == 0 || strcasecmp(dot, ".so") == 0)) {
                size_t nlen = strlen(e->name);
                uint16_t pad = (uint16_t)((4 - ((beforeOff + 30 + nlen + 4) % 4)) % 4);
                if (pad) {
                    extraLen = 4 + pad; extra = (uint8_t *)calloc(1, extraLen);
                    wr16(extra, 0); wr16(extra + 2, pad);
                }
            }
        } else {
            if (e->is_dir) {
                payloadLen = 0; csize = 0; usize = 0; crc = 0; method = 0; flags = 0x0800; version = 20;
            } else {
                size_t cl = (size_t)e->csize;
                raw = (uint8_t *)malloc(cl ? cl : 1);
                if (!raw || read_at(in, e->data_off, raw, cl) != 0) {
                    free(raw); fail = 1; failMsg = "读取原始数据失败"; break;
                }
                payload = raw; payloadLen = cl;
                if (method == 0) {
                    const char *dot = strrchr(e->name, '.');
                    if (dot && (strcasecmp(dot, ".arsc") == 0 || strcasecmp(dot, ".so") == 0)) {
                        size_t nlen0 = strlen(e->name);
                        uint16_t pad = (uint16_t)((4 - ((beforeOff + 30 + nlen0 + 4) % 4)) % 4);
                        if (pad) {
                            extraLen = 4 + pad; extra = (uint8_t *)calloc(1, extraLen);
                            wr16(extra, 0); wr16(extra + 2, pad);
                        }
                    }
                }
            }
        }
        size_t nlen = strlen(e->name);
        uint64_t localOff = (uint64_t)ftello(out);
        uint8_t h[30]; memset(h, 0, 30);
        wr32(h, 0x04034b50u); wr16(h + 4, version); wr16(h + 6, flags); wr16(h + 8, method);
        wr16(h + 10, e->dos_time); wr16(h + 12, e->dos_date); wr32(h + 14, crc); wr32(h + 18, csize); wr32(h + 22, usize);
        wr16(h + 26, (uint16_t)nlen); wr16(h + 28, extraLen);
        if (zw_w(out, h, 30) || zw_w(out, e->name, nlen) ||
            (extraLen && zw_w(out, extra, extraLen)) ||
            (payloadLen && zw_w(out, payload, payloadLen))) {
            free(raw); free(extra); fail = 1; failMsg = "写入 ZIP 失败（存储空间不足？）"; break;
        }
        free(raw);
        CDItem *it = &items[n++]; memset(it, 0, sizeof(*it));
        it->name = strdup(e->name); it->method = method; it->flags = flags; it->version_needed = version;
        it->crc = crc; it->dos_time = e->dos_time; it->dos_date = e->dos_date; it->ext_attr = e->external_attr;
        it->csize = csize; it->usize = usize; it->local_off = localOff;
        it->extra = extra; it->extra_len = extraLen;
        if (e->is_dir) { it->ext_attr = 0x41ED0010u; }
    }

    for (int k = 0; k < addCount && !fail; k++) {
        if (used[k]) continue;
        const char *aname = adds[k].name;
        const uint8_t *nd = adds[k].data; size_t nl = adds[k].len; int store = adds[k].store;
        size_t nlen = strlen(aname);
        uint8_t *extra = NULL; uint16_t extraLen = 0;
        uint32_t crc = fw_crc32_raw(0, nd, nl);
        uint16_t method = 0; uint8_t *raw = NULL; size_t payloadLen = nl;
        if (!store && nl > 0) {
            size_t clen = 0; uint8_t *comp = NULL;
            if (deflate_raw(nd, nl, &comp, &clen) == 0 && clen < nl) { method = 8; raw = comp; payloadLen = clen; }
        }
        if (!raw) { raw = (uint8_t *)malloc(nl ? nl : 1); if (!raw) { fail = 1; failMsg = "内存不足"; break; } if (nl) memcpy(raw, nd, nl); payloadLen = nl; method = 0; }
        const char *newDot = strrchr(aname, '.');
        if (method == 0 && newDot && (strcasecmp(newDot, ".arsc") == 0 || strcasecmp(newDot, ".so") == 0)) {
            uint64_t cur = (uint64_t)ftello(out);
            uint16_t pad = (uint16_t)((4 - ((cur + 30 + nlen + 4) % 4)) % 4);
            if (pad) { extraLen = 4 + pad; extra = (uint8_t *)calloc(1, extraLen); wr16(extra, 0); wr16(extra + 2, pad); }
        }
        uint64_t localOff = (uint64_t)ftello(out);
        uint8_t h[30]; memset(h, 0, 30);
        wr32(h, 0x04034b50u); wr16(h + 4, 20); wr16(h + 6, 0x0800); wr16(h + 8, method); wr16(h + 10, nowT); wr16(h + 12, nowD);
        wr32(h + 14, crc); wr32(h + 18, (uint32_t)payloadLen); wr32(h + 22, (uint32_t)nl);
        wr16(h + 26, (uint16_t)nlen); wr16(h + 28, extraLen);
        if (zw_w(out, h, 30) || zw_w(out, aname, nlen) || (extraLen && zw_w(out, extra, extraLen)) ||
            (payloadLen && zw_w(out, raw, payloadLen))) {
            free(raw); free(extra); fail = 1; failMsg = "写入 ZIP 失败（存储空间不足？）"; break;
        }
        CDItem *it = &items[n++]; memset(it, 0, sizeof(*it));
        it->name = strdup(aname); it->method = method; it->flags = 0x0800; it->version_needed = 20;
        it->crc = crc; it->dos_time = nowT; it->dos_date = nowD; it->ext_attr = 0x81A40000u;
        it->csize = payloadLen; it->usize = nl; it->local_off = localOff;
        it->extra = extra; it->extra_len = extraLen; free(raw);
    }

    if (!fail) {
        uint64_t cdStart = (uint64_t)ftello(out);
        for (int i = 0; i < n && !fail; i++) {
            CDItem *it = &items[i]; size_t nlen = strlen(it->name);
            uint8_t h[46]; memset(h, 0, 46);
            wr32(h, 0x02014b50u); wr16(h + 4, 0x031E); wr16(h + 6, it->version_needed); wr16(h + 8, it->flags); wr16(h + 10, it->method);
            wr16(h + 12, it->dos_time); wr16(h + 14, it->dos_date); wr32(h + 16, it->crc); wr32(h + 20, (uint32_t)it->csize); wr32(h + 24, (uint32_t)it->usize);
            wr16(h + 28, (uint16_t)nlen); wr16(h + 30, it->extra_len); wr32(h + 38, it->ext_attr); wr32(h + 42, (uint32_t)it->local_off);
            if (zw_w(out, h, 46) || zw_w(out, it->name, nlen) || (it->extra_len && zw_w(out, it->extra, it->extra_len))) {
                fail = 1; failMsg = "写入 ZIP 失败（存储空间不足？）"; break;
            }
        }
        if (!fail) {
            uint64_t cdSize = (uint64_t)ftello(out) - cdStart;
            uint8_t eocd[22]; memset(eocd, 0, 22);
            wr32(eocd, 0x06054b50u); wr16(eocd + 8, (uint16_t)n); wr16(eocd + 10, (uint16_t)n); wr32(eocd + 12, (uint32_t)cdSize); wr32(eocd + 16, (uint32_t)cdStart);
            if (zw_w(out, eocd, 22)) { fail = 1; failMsg = "写入 ZIP 失败（存储空间不足？）"; }
        }
    }
    int closeErr = (fflush(out) != 0);
    if (fclose(out) != 0) closeErr = 1;
    fclose(in);
    for (int i = 0; i < n; i++) { free(items[i].name); free(items[i].extra); }
    free(items); free(used); fw_zip_list_free(list);
    if (!fail && closeErr) { fail = 1; failMsg = "写入 ZIP 失败（存储空间不足？）"; }
    if (fail) { remove(tmp); seterr(err, errsz, failMsg); return -1; }
    if (rename(tmp, outPath) != 0) { remove(tmp); seterr(err, errsz, "写入 ZIP 失败"); return -1; }
    return 0;
}

int fw_zip_replace_entry(const char *zipPath, const char *outPath, const char *entryName,
                         const uint8_t *data, size_t len, int store, char *err, size_t errsz) {
    FWZipAdd a = { entryName, data, len, store };
    return rebuild_zip_ex(zipPath, outPath, &a, 1, NULL, NULL, err, errsz);
}

int fw_zip_copy_rebuild(const char *zipPath, const char *outPath, char *err, size_t errsz) {
    return rebuild_zip_ex(zipPath, outPath, NULL, 0, NULL, NULL, err, errsz);
}

int fw_zip_repack(const char *zipPath, const char *outPath,
                  const char *const *names, const uint8_t *const *datas, const size_t *lens,
                  const int *stores, int count,
                  FWZipSkipFn skipFn, void *skipCtx, char *err, size_t errsz) {
    FWZipAdd *adds = NULL;
    if (count > 0) {
        adds = (FWZipAdd *)calloc((size_t)count, sizeof(FWZipAdd));
        if (!adds) { seterr(err, errsz, "内存不足"); return -1; }
        for (int i = 0; i < count; i++) {
            adds[i].name = names[i]; adds[i].data = datas[i]; adds[i].len = lens[i];
            adds[i].store = stores ? stores[i] : 1;
        }
    }
    int r = rebuild_zip_ex(zipPath, outPath, adds, count, skipFn, skipCtx, err, errsz);
    free(adds);
    return r;
}
