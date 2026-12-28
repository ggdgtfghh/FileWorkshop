#ifndef FW_APKSIGN_H
#define FW_APKSIGN_H

#include <stdint.h>
#include <stddef.h>

/* RSA PKCS#1 v1.5 + SHA-256 raw signer callback. Returns 0 on success. */
typedef int (*FWRsaSignSHA256Fn)(const uint8_t *data, size_t len,
                                 uint8_t *sigOut, size_t *sigLenInOut, void *ctx);

/* Per-device signer identity: dynamically generated self-signed certificate and its parts.
   issuerDer/serialDer must be the exact DER TLVs that appear inside certDer. */
typedef struct {
    const uint8_t *certDer; size_t certLen;
    const uint8_t *issuerDer; size_t issuerLen;
    const uint8_t *serialDer; size_t serialLen;
    const uint8_t *spkiDer; size_t spkiLen;
} FWApkSignerCert;

/* Build a self-signed X.509 v1 certificate for a device-local RSA key.
   rsaPublicKeyPKCS1 is the DER RSAPublicKey (PKCS#1) from SecKeyCopyExternalRepresentation.
   signFn/signCtx signs the TBS certificate with the matching private key (SHA-256 + RSA PKCS#1 v1.5).
   On success out owns four malloc'd buffers; free with fw_generated_cert_free(). */
typedef struct {
    uint8_t *certDer; size_t certLen;
    uint8_t *issuerDer; size_t issuerLen;
    uint8_t *serialDer; size_t serialLen;
    uint8_t *spkiDer; size_t spkiLen;
} FWGeneratedSignerCert;

void fw_generated_cert_free(FWGeneratedSignerCert *c);
int fw_make_self_signed_cert(const uint8_t *rsaPublicKeyPKCS1, size_t pkcs1Len,
                             FWRsaSignSHA256Fn signFn, void *signCtx,
                             FWGeneratedSignerCert *out, char *err, size_t errsz);

/* Sign an APK with Android signature schemes v1/v2/v3 and optionally produce a v4
   .idsig sidecar file. V4 requires v2 or v3 to be enabled. */
int fw_apk_sign(const char *apkPath, const char *outApkPath, const char *outIdsigPath,
                int useV1, int useV2, int useV3, int useV4,
                const FWApkSignerCert *signerCert,
                FWRsaSignSHA256Fn signFn, void *signCtx,
                int *outV4Written, char *err, size_t errsz);

#endif