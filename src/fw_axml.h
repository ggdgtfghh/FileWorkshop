#ifndef FW_AXML_H
#define FW_AXML_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint32_t attrOff;      /* absolute offset of the 20-byte attribute item */
    uint32_t nameIdx;
    uint32_t nameResId;
    uint32_t rawIdx;
    uint8_t dataType;
    uint32_t data;
    char *name;            /* local attribute name */
    char *ns;              /* namespace URI or "" */
} FWAxmlAttr;

typedef struct {
    uint32_t chunkOff;
    char *tag;
    int depth;
    int attrCount;
    FWAxmlAttr *attrs;
} FWAxmlElement;

typedef struct {
    uint8_t *data;
    size_t len;
    size_t poolOff, poolSize;
    int utf8;
    uint32_t stringCount, styleCount;
    char **strings;
    uint32_t *styleOffsets;
    uint8_t *stylesData;
    size_t stylesLen;
    uint32_t stylesStartRel;
    uint32_t *resIds;
    int resIdCount;
    FWAxmlElement *elements;
    int elementCount;
} FWAxmlDoc;

int fw_axml_parse(const uint8_t *buf, size_t len, FWAxmlDoc **outDoc, char *err, size_t errsz);
void fw_axml_free(FWAxmlDoc *doc);
/* Render decoded binary XML to editable text (attributes as literal values). */
char *fw_axml_to_text(const FWAxmlDoc *doc);
/* Optional per-attribute hint callback used by fw_axml_to_text_annotated.
   Return a malloc'ed UTF-8 hint string (caller frees), or NULL for no hint. */
typedef char *(*FWAxmlHintFn)(void *ctx, const FWAxmlElement *el, const FWAxmlAttr *attr);
/* Same editable text, but inserts automatic <!-- comments --> before elements.
   Comments are ignored by fw_axml_apply_text, so they are safe to keep or delete. */
char *fw_axml_to_text_annotated(const FWAxmlDoc *doc, FWAxmlHintFn hintFn, void *ctx);
/* Apply edits from text back to binary XML; only attribute values may change. */
typedef struct { int element, attr; const char *value; } FWAxmlEdit;
char *fw_axml_value(const FWAxmlDoc *doc, int element, int attr);
int fw_axml_apply_edits(const FWAxmlDoc *doc, const FWAxmlEdit *edits, int count, uint8_t **outData, size_t *outLen, char *err, size_t errsz);
int fw_axml_apply_text(const FWAxmlDoc *doc, const char *newText, uint8_t **outData, size_t *outLen, char *err, size_t errsz);
/* Return android:icon resource id from AndroidManifest.xml, or 0. */
uint32_t fw_axml_manifest_icon(const uint8_t *buf, size_t len);
/* Collect reference-type attribute values (used for adaptive icons). */
int fw_axml_collect_ref_values(const uint8_t *buf, size_t len, uint32_t *out, int cap);

#ifdef __cplusplus
}
#endif
#endif
