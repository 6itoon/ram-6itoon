// C interface over zsign (https://github.com/zhlynn/zsign, MIT) and OpenSSL:
// what InstallKit needs to unpack, sign and pack an app.
#ifndef CSIGNER_H
#define CSIGNER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Bytes made here. Free with cs_buffer_free.
typedef struct {
    uint8_t *data;
    size_t length;
} CSBuffer;

void cs_buffer_free(CSBuffer buffer);

/// Unpacks a zip into `folder`, which is replaced. Entries that would land
/// outside it are left out.
bool cs_extract(const char *archive, const char *folder);
/// Reads one entry whose path is Payload/<name>.app/<file>, or fails.
bool cs_read_app_file(const char *archive, const char *file, CSBuffer *out);
/// Packs what's inside `folder`. `level` is 0 (store) to 9.
bool cs_archive(const char *folder, const char *archive, int level);

/// Signs the .app at `app` and everything inside it. The first profile is the
/// app's own; the others are matched to extensions by bundle identifier.
/// Returns NULL, or a message to free with cs_text_free.
char *cs_sign(const char *app, const char *p12, const char *password,
              const char *const *profiles, size_t profile_count);
void cs_text_free(char *text);

/// The entitlements a Mach-O file is signed with, as an XML plist.
bool cs_entitlements(const char *executable, CSBuffer *out);

/// Whether a Mach-O file still carries the App Store's encryption. Such an app
/// can be signed but never starts.
bool cs_is_encrypted(const char *executable);

/// Opens a .p12. `serial` is upper-case hex without leading zeros.
bool cs_p12_info(const uint8_t *p12, size_t length, const char *password,
                 char *serial, size_t serial_size, char *name, size_t name_size,
                 int64_t *expires);
/// A new RSA key and a signing request for it, both PEM.
bool cs_new_request(CSBuffer *request, CSBuffer *key);
/// Joins a DER certificate and its PEM key into a .p12.
bool cs_make_p12(const uint8_t *certificate, size_t length, const uint8_t *key,
                 size_t key_length, const char *password, CSBuffer *out);

#ifdef __cplusplus
}
#endif
#endif
