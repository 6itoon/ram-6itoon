// C interface of ram 6itoon's install engine (InstallKit/engine/src/lib.rs).
//
// Every call blocks. A `char *` result is NULL on success, or a JSON text
// {"code": ..., "message": ...} to give back to rk_string_free.
#ifndef RAMKIT_H
#define RAMKIT_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RKDevice RKDevice;
typedef struct RKPairing RKPairing;
typedef void (*RKCode)(void *context, const char *code);
typedef void (*RKProgress)(void *context, const char *stage, double fraction);

void rk_string_free(char *text);
int32_t rk_pairing_kind(const uint8_t *data, size_t length);
char *rk_network(void);
char *rk_loopback_start(void);
void rk_loopback_stop(void);

char *rk_connect(const uint8_t *data, size_t length, RKDevice **out);
void rk_device_free(RKDevice *device);
char *rk_device_info(RKDevice *device, char **out);
char *rk_install(RKDevice *device, const char *ipa, const char *bundle_id,
                 RKProgress progress, void *context);
char *rk_install_profile(RKDevice *device, const uint8_t *data, size_t length);
char *rk_user_apps(RKDevice *device, char **out);
char *rk_uninstall(RKDevice *device, const char *bundle_id);
char *rk_place_file(RKDevice *device, const char *bundle_id, const char *name,
                    const uint8_t *data, size_t length);

// Pairing this iPhone with the app, from Settings (iOS 27 and later).
char *rk_pairing_open(const uint8_t *existing, size_t length, const uint8_t *irk,
                      RKPairing **out, char **announce);
char *rk_pairing_wait(const RKPairing *host, RKCode code, void *context, char **out);
void rk_pairing_cancel(const RKPairing *host);
void rk_pairing_free(RKPairing *host);

#ifdef __cplusplus
}
#endif
#endif
