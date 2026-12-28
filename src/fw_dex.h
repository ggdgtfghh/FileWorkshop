#ifndef FW_DEX_H
#define FW_DEX_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    char *descriptor;
    char *superDescriptor;
    char *methods;      /* comma separated method names */
    uint32_t accessFlags;
    uint32_t methodCount;
} FWDexClass;

typedef struct {
    uint8_t *data;
    size_t len;
    uint32_t stringCount;
    uint32_t typeCount;
    uint32_t classCount;
    char **strings;
    FWDexClass *classes;
    char *magic;
    char *checksum;
    char *signature;
} FWDexDoc;

int fw_dex_parse(const uint8_t *buf, size_t len, FWDexDoc **outDoc, char *err, size_t errsz);
void fw_dex_free(FWDexDoc *doc);
/* Max MUTF-8 bytes that can replace string idx in place (same or shorter only). */
int fw_dex_string_capacity(const FWDexDoc *doc, uint32_t idx);
/* Returns 1 if the given UTF-8 text can safely replace string idx in place. */
int fw_dex_string_fits(const FWDexDoc *doc, uint32_t idx, const char *utf8);
/* Strict check for in-place replacement: exact encoded size + keeps string_ids sorted.
   Returns 0 if safe, -1 with a Chinese reason in err otherwise. */
int fw_dex_string_replace_check(const FWDexDoc *doc, uint32_t idx, const char *utf8, char *err, size_t errsz);
/* Apply edited strings in place, recompute SHA-1 signature and Adler-32 checksum. */
int fw_dex_save(const FWDexDoc *doc, const char *const *newStrings, int newCount,
                uint8_t **outData, size_t *outLen, char *err, size_t errsz);

#ifdef __cplusplus
}
#endif
#endif
