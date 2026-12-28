#include <stdio.h>
/*
 * 加密 7z 解压桥接：复用 7-Zip 24.09 的 7zr 提取核心（LGPL-2.1+），
 * 弥补 libarchive 3.7.4 不支持 7z AES-256（含加密文件名）的缺口。
 * 只用于带密码的 .7z；普通压缩包仍走 libarchive。
 */
#include <stdlib.h>
#include <string.h>
#include <pthread.h>

int fw_7zr_main(int argc, char **argv);

static pthread_mutex_t g_fw_7z_lock = PTHREAD_MUTEX_INITIALIZER;

extern "C" int fw_7z_extract_7zr(const char *archivePath, const char *destDir, const char *password) {
    if (!archivePath || !destDir || !password) return -1;
    size_t olen = strlen(destDir) + 3;
    size_t plen = strlen(password) + 3;
    char *outArg = (char *)malloc(olen);
    char *pwdArg = (char *)malloc(plen);
    if (!outArg || !pwdArg) { free(outArg); free(pwdArg); return -1; }
    snprintf(outArg, olen, "-o%s", destDir);
    snprintf(pwdArg, plen, "-p%s", password);

    /* 7zr 的 CLI 状态主要为全局变量，串行调用避免并发互相影响 */
    pthread_mutex_lock(&g_fw_7z_lock);
    char *argv[10];
    int n = 0;
    argv[n++] = (char *)"7zr";
    argv[n++] = (char *)"x";
    argv[n++] = (char *)archivePath;
    argv[n++] = outArg;
    argv[n++] = pwdArg;
    argv[n++] = (char *)"-y";
    argv[n++] = (char *)"-bd";
    argv[n++] = (char *)"-bso0";
    argv[n++] = (char *)"-bsp0";
    argv[n] = NULL;
    int ret = fw_7zr_main(n, argv);
    pthread_mutex_unlock(&g_fw_7z_lock);

    free(outArg);
    free(pwdArg);
    return ret == 0 ? 0 : -1;
}
