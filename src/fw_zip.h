#ifndef FW_ZIP_H
#define FW_ZIP_H

#include <stdint.h>
#include <stddef.h>

typedef struct {
    char *name;
    uint16_t method;
    uint16_t flags;
    uint16_t aes_version;
    uint16_t aes_strength;
    uint16_t aes_compression;
    uint32_t crc;
    uint64_t csize;
    uint64_t usize;
    uint32_t dos_time;
    uint32_t dos_date;
    uint32_t external_attr;
    uint16_t version_needed;
    uint16_t extra_len;
    uint8_t *extra;
    uint64_t local_off;
    uint64_t data_off;
    int is_dir;
    int encrypted;
} FWZipEntry;

typedef struct {
    FWZipEntry *entries;
    int count;
    char *comment;
} FWZipList;

int fw_zip_list(const char *zipPath, FWZipList **outList, char *err, size_t errsz);
void fw_zip_list_free(FWZipList *list);
int fw_zip_find(const FWZipList *list, const char *name);

int fw_zip_extract_entry_data(const char *zipPath, const FWZipList *list, int idx,
                              const char *password, uint8_t **outData, size_t *outLen,
                              char *err, size_t errsz);
int fw_zip_extract_all(const char *zipPath, const char *destDir, const char *password,
                       int *outCount, char *err, size_t errsz);

/* Create a ZIP from one or more files/folders. password==NULL or "" means unencrypted.
   If password is non-empty, AES-256 (WinZip AE-2) encryption is used. */
int fw_zip_create(const char *zipPath, const char *const *diskPaths, const char *const *zipNames,
                  int count, const char *password, char *err, size_t errsz);

/* Replace one entry in an unencrypted ZIP, preserving other raw entries. */
int fw_zip_replace_entry(const char *zipPath, const char *outPath, const char *entryName,
                         const uint8_t *data, size_t len, int store, char *err, size_t errsz);

/* Rebuild ZIP by copying raw entries (unencrypted only). */
int fw_zip_copy_rebuild(const char *zipPath, const char *outPath, char *err, size_t errsz);

/* Recursively pack a folder (used for folder -> APK/IPA). */
int fw_zip_pack_folder(const char *folderPath, const char *outZipPath, int apkMode,
                       char *err, size_t errsz);

/* Create an in-memory ZIP from caller-provided entries (names/datas/lens), e.g. for compressing a folder inside another archive. */
int fw_zip_create_entries(const char *zipPath, const char *const *names,
                          const uint8_t *const *datas, const size_t *lens,
                          const int *isDirs, int count, char *err, size_t errsz);

/* Rebuild a ZIP, skipping entries matching skipFn, replacing matching names and appending new entries.
   Stores (no compression) added entries when stores[i] != 0. */
typedef int (*FWZipSkipFn)(const char *name, void *ctx);
int fw_zip_repack(const char *zipPath, const char *outPath,
                  const char *const *names, const uint8_t *const *datas, const size_t *lens,
                  const int *stores, int count,
                  FWZipSkipFn skipFn, void *skipCtx, char *err, size_t errsz);

#endif