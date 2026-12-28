#ifndef FW_ARCHIVE_H
#define FW_ARCHIVE_H
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
/* Extract 7z / rar / other libarchive-supported archives (and fallback tar/gz). */
int fw_archive_extract(const char *archivePath, const char *destDir, const char *password,
                       int *outCount, char *err, size_t errsz);
int fw_archive_supports_path(const char *path);
#ifdef __cplusplus
}
#endif
#endif