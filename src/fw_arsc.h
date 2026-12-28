#ifndef FW_ARSC_H
#define FW_ARSC_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint32_t resId;
    uint32_t valueType;
    uint32_t valueData;
    int valueStringIndex;      /* -1 if none */
    uint32_t valueDataOffset;  /* absolute offset of data word, for simple values */
    uint32_t typeId;
    uint32_t entryIndex;
    char *typeName;
    char *keyName;
    char *valueText;
} FWArscEntry;

typedef struct {
    uint8_t *data;
    size_t len;
    size_t poolOff, poolSize;
    int utf8;
    uint32_t stringCount;
    uint32_t styleCount;
    uint32_t *styleOffsets;
    uint8_t *stylesData;
    size_t stylesLen;
    char **strings;
    FWArscEntry *entries;
    int entryCount;
} FWArscDoc;

typedef struct {
    uint32_t offset;
    uint32_t value;
} FWArscPatch;

int fw_arsc_parse(const uint8_t *buf, size_t len, FWArscDoc **outDoc, char *err, size_t errsz);
void fw_arsc_free(FWArscDoc *doc);
int fw_arsc_save(const FWArscDoc *doc, const char *const *newStrings, int newCount,
                 const FWArscPatch *patches, int patchCount,
                 uint8_t **outData, size_t *outLen, char *err, size_t errsz);

#ifdef __cplusplus
}
#endif
#endif
