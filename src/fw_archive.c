#include "fw_archive.h"
#include <archive.h>
#include <archive_entry.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <errno.h>
#include <ctype.h>
#include <strings.h>
#include <dirent.h>
#include <unistd.h>

extern int fw_7z_extract_7zr(const char *archivePath, const char *destDir, const char *password);
static int a_contains_ci(const char *s, const char *needle) { if (!s || !needle) return 0; size_t n = strlen(needle); for (; *s; s++) { size_t i=0; while (i<n && s[i] && tolower((unsigned char)s[i])==tolower((unsigned char)needle[i])) i++; if (i==n) return 1; } return 0; }

static int a_mkdir_p(const char *path) {
    char tmp[4096]; snprintf(tmp, sizeof(tmp), "%s", path);
    size_t len = strlen(tmp); if (!len) return -1;
    if (tmp[len-1] == '/') tmp[len-1] = 0;
    for (char *p = tmp + 1; *p; p++) if (*p == '/') {
        *p = 0; if (mkdir(tmp, 0755) != 0 && errno != EEXIST) return -1; *p = '/';
    }
    if (mkdir(tmp, 0755) != 0 && errno != EEXIST) return -1;
    return 0;
}
static int a_safe(const char *name) {
    if (!name || !*name || name[0] == '/') return 0;
    const char *p = name;
    while (*p) {
        if (p[0]=='.' && p[1]=='.' && (p[2]=='/' || p[2]==0)) return 0;
        p++;
    }
    return 1;
}
int fw_archive_supports_path(const char *path) {
    const char *dot = path ? strrchr(path, '.') : NULL;
    if (!dot) return 0;
    return strcasecmp(dot, ".7z")==0 || strcasecmp(dot, ".rar")==0 || strcasecmp(dot, ".tar")==0 ||
           strcasecmp(dot, ".gz")==0 || strcasecmp(dot, ".tgz")==0 || strcasecmp(dot, ".bz2")==0 ||
           strcasecmp(dot, ".xz")==0;
}
#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#else
#include <iconv.h>
#endif
/* 老版 Windows 打的 ZIP 常用 GBK 存文件名；不是合法 UTF-8 时按 GB18030 转换 */
static int a_utf8_ok(const unsigned char *p) {
    while (*p) {
        int n = *p < 0x80 ? 0 : (*p & 0xE0) == 0xC0 ? 1 : (*p & 0xF0) == 0xE0 ? 2 : (*p & 0xF8) == 0xF0 ? 3 : -1;
        if (n < 0) return 0;
        p++;
        while (n--) { if ((*p & 0xC0) != 0x80) return 0; p++; }
    }
    return 1;
}
static const char *a_fix_name(const char *name, char *out, size_t sz) {
    if (!name || a_utf8_ok((const unsigned char *)name)) return name;
#ifdef __APPLE__
    CFStringRef str = CFStringCreateWithCString(NULL, name, kCFStringEncodingGB_18030_2000);
    if (!str) return name;
    Boolean ok = CFStringGetCString(str, out, sz, kCFStringEncodingUTF8);
    CFRelease(str);
    return ok ? out : name;
#else
    iconv_t cd = iconv_open("UTF-8", "GB18030");
    char *in = (char *)name, *o = out; size_t il = strlen(name), ol = sz - 1;
    size_t r = iconv(cd, &in, &il, &o, &ol); iconv_close(cd); *o = 0;
    return r == (size_t)-1 ? name : out;
#endif
}

static void a_rmtree(const char *path) {
    struct stat st;
    if (lstat(path, &st) != 0) return;
    if (S_ISDIR(st.st_mode)) {
        DIR *d = opendir(path);
        if (d) {
            struct dirent *de;
            while ((de = readdir(d)) != NULL) {
                if (!strcmp(de->d_name, ".") || !strcmp(de->d_name, "..")) continue;
                char p[4096];
                if (snprintf(p, sizeof(p), "%s/%s", path, de->d_name) < (int)sizeof(p)) a_rmtree(p);
            }
            closedir(d);
        }
        rmdir(path);
    } else {
        unlink(path);
    }
}

static int a_is_7z_magic(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    unsigned char sig[6] = {0};
    int ok = (fread(sig, 1, 6, f) == 6 &&
              sig[0] == 0x37 && sig[1] == 0x7A && sig[2] == 0xBC &&
              sig[3] == 0xAF && sig[4] == 0x27 && sig[5] == 0x1C);
    fclose(f);
    return ok;
}

static int a_count_files(const char *dir, int depth) {
    if (depth > 32) return 0;
    DIR *d = opendir(dir);
    if (!d) return 0;
    int n = 0;
    struct dirent *de;
    while ((de = readdir(d)) != NULL) {
        if (!strcmp(de->d_name, ".") || !strcmp(de->d_name, "..")) continue;
        char p[4096];
        if (snprintf(p, sizeof(p), "%s/%s", dir, de->d_name) >= (int)sizeof(p)) continue;
        struct stat st;
        if (lstat(p, &st) == 0) {
            if (S_ISDIR(st.st_mode)) n += a_count_files(p, depth + 1);
            else if (S_ISREG(st.st_mode)) n++;
        }
    }
    closedir(d);
    return n;
}

static int fw_archive_extract_inner(const char *archivePath, const char *destDir, const char *password,
                       int *outCount, char *err, size_t errsz) {
    if (outCount) *outCount = 0;
    struct archive *a = archive_read_new();
    archive_read_support_filter_all(a);
    archive_read_support_format_all(a);
    if (password && password[0]) {
        int pr = archive_read_add_passphrase(a, password);
        if (pr != ARCHIVE_OK) {
            if (err && errsz) snprintf(err, errsz, "设置解压密码失败：%s", archive_error_string(a) ? archive_error_string(a) : "加密库不可用");
            archive_read_free(a); return -1;
        }
    }
    if (archive_read_open_filename(a, archivePath, 10240) != ARCHIVE_OK) {
        if (err && errsz) snprintf(err, errsz, "无法打开压缩包：%s", archive_error_string(a) ? archive_error_string(a) : "未知错误");
        archive_read_free(a); return -1;
    }
    if (a_mkdir_p(destDir) != 0) {
        if (err && errsz) snprintf(err, errsz, "无法创建解压目录");
        archive_read_free(a); return -1;
    }
    struct archive_entry *entry;
    int count = 0, headerOk = 0;
    char outPath[4096];
    uint8_t *buf = (uint8_t *)malloc(65536);
    if (!buf) { archive_read_free(a); if (err && errsz) snprintf(err, errsz, "内存不足"); return -1; }
    for (;;) {
        int r = archive_read_next_header(a, &entry);
        if (r == ARCHIVE_EOF) { headerOk = 1; break; }
        if (r != ARCHIVE_OK && r != ARCHIVE_WARN) {
            const char *es = archive_error_string(a);
            if (err && errsz) {
                if (es && (a_contains_ci(es, "passphrase") || a_contains_ci(es, "encrypted") || a_contains_ci(es, "password") || a_contains_ci(es, "decrypt")))
                    snprintf(err, errsz, "密码错误或压缩包已加密（请输入正确密码）");
                else snprintf(err, errsz, "解压失败：%s", es ? es : "压缩包格式不受支持或已损坏");
            }
            free(buf); archive_read_free(a); return -1;
        }
        const char *name = archive_entry_pathname_utf8(entry);
        if (!name) name = archive_entry_pathname(entry);
        char fixed[3072];
        name = a_fix_name(name, fixed, sizeof fixed);
        if (!name || !a_safe(name)) continue;
        snprintf(outPath, sizeof(outPath), "%s/%s", destDir, name);
        mode_t type = archive_entry_filetype(entry);
        if (type == AE_IFDIR || (name[0] && name[strlen(name)-1] == '/')) {
            a_mkdir_p(outPath); continue;
        }
        char *slash = strrchr(outPath, '/');
        if (slash) { *slash = 0; a_mkdir_p(outPath); *slash = '/'; }
        FILE *f = fopen(outPath, "wb");
        if (!f) {
            if (err && errsz) snprintf(err, errsz, "写入解压文件失败");
            free(buf); archive_read_free(a); return -1;
        }
        for (;;) {
            la_ssize_t n = archive_read_data(a, buf, 65536);
            if (n > 0) { if (fwrite(buf, 1, (size_t)n, f) != (size_t)n) { fclose(f); free(buf); archive_read_free(a); if (err && errsz) snprintf(err, errsz, "写入解压文件失败"); return -1; } }
            else if (n == 0) break;
            else {
                const char *es = archive_error_string(a);
                fclose(f);
                remove(outPath);   /* 不留下解坏的半成品 */
                if (err && errsz) {
                    if (es && (a_contains_ci(es, "passphrase") || a_contains_ci(es, "encrypted") || a_contains_ci(es, "password") || a_contains_ci(es, "decrypt")))
                        snprintf(err, errsz, "密码错误或压缩包已加密（请输入正确密码）");
                    else snprintf(err, errsz, "解压失败：%s", es ? es : "数据损坏");
                }
                free(buf); archive_read_free(a); return -1;
            }
        }
        fclose(f);
        count++;
    }
    (void)headerOk;
    free(buf); archive_read_free(a);
    if (outCount) *outCount = count;
    return 0;
}
/* libarchive 按当前语言环境转换文件名；默认的 "C" 环境读不出中文名（7z 会整项被跳过），这里临时切到 UTF-8 */
#include <locale.h>
#ifdef __APPLE__
#include <xlocale.h>
#endif
int fw_archive_extract(const char *archivePath, const char *destDir, const char *password,
                       int *outCount, char *err, size_t errsz) {
    if (outCount) *outCount = 0;
    size_t len = strlen(archivePath);
    int is7z = (len > 3 && !strcasecmp(archivePath + len - 3, ".7z")) || a_is_7z_magic(archivePath);
    /* 7z 的 AES-256 数据/文件名加密 libarchive 不支持，交给内置 7zr 核心处理 */
    if (is7z && password && password[0]) {
        if (a_mkdir_p(destDir) != 0) {
            if (err && errsz) snprintf(err, errsz, "无法创建解压目录");
            return -1;
        }
        int zr = fw_7z_extract_7zr(archivePath, destDir, password);
        if (zr == 0) {
            int n = a_count_files(destDir, 0);
            if (outCount) *outCount = n;
            return 0;
        }
        a_rmtree(destDir);   /* 密码错误/损坏时清掉 7zr 建出的半成品与空目录 */
        if (err && errsz) snprintf(err, errsz, "密码错误或 7z 压缩包损坏");
        return -1;
    }
    locale_t utf8 = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", (locale_t)0);
    locale_t old = utf8 ? uselocale(utf8) : (locale_t)0;
    int r = fw_archive_extract_inner(archivePath, destDir, password, outCount, err, errsz);
    if (utf8) { uselocale(old); freelocale(utf8); }
    /* 兜底：7z 走普通解压出错或一个文件都没解出时，再交给 7zr */
    if (is7z && (r != 0 || (outCount && *outCount == 0)) && a_mkdir_p(destDir) == 0) {
        if (fw_7z_extract_7zr(archivePath, destDir, "x") == 0) {
            if (outCount) *outCount = a_count_files(destDir, 0);
            return 0;
        }
    }
    if (r != 0 && err && errsz && is7z && strstr(err, "密码"))
        snprintf(err, errsz, "密码错误或压缩包已加密（请输入正确密码）");
    return r;
}
