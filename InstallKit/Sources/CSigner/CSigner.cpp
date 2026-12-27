#include "CSigner.h"

#include "archive.h"
#include "bundle.h"
#include "common.h"
#include "mach-o.h"
#include "openssl.h"

#include <list>
#include <mutex>
#include <string>
#include <time.h>
#include <vector>

#include <openssl/bio.h>
#include <openssl/bn.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <openssl/provider.h>
#include <openssl/rsa.h>
#include <openssl/x509.h>

extern "C" {
#include "minizip/unzip.h"
}

// zsign keeps its log level and hook in globals, so one job at a time.
static std::mutex g_lock;
static std::string g_errors;

static void Collect(const char *message, bool error)
{
    if (error) {
        g_errors += message;
    }
}

struct LogScope {
    LogScope()
    {
        g_errors.clear();
        ZLog::g_pLogHook = Collect;
    }
    ~LogScope() { ZLog::g_pLogHook = NULL; }
};

static bool Give(const void *data, size_t length, CSBuffer *out)
{
    out->data = (uint8_t *)malloc(length > 0 ? length : 1);
    if (NULL == out->data) {
        out->length = 0;
        return false;
    }
    if (length > 0) {
        memcpy(out->data, data, length);
    }
    out->length = length;
    return true;
}

static bool Give(BIO *bio, CSBuffer *out)
{
    char *data = NULL;
    long length = BIO_get_mem_data(bio, &data);
    return length > 0 && Give(data, (size_t)length, out);
}

void cs_buffer_free(CSBuffer buffer) { free(buffer.data); }
void cs_text_free(char *text) { free(text); }

// MARK: Archives

bool cs_extract(const char *archive, const char *folder)
{
    std::lock_guard<std::mutex> guard(g_lock);
    LogScope scope;
    try {
        return Zip::Extract(archive, folder);
    } catch (...) {
        return false;
    }
}

bool cs_archive(const char *folder, const char *archive, int level)
{
    std::lock_guard<std::mutex> guard(g_lock);
    LogScope scope;
    try {
        return Zip::Archive(folder, archive, level);
    } catch (...) {
        return false;
    }
}

bool cs_read_app_file(const char *archive, const char *file, CSBuffer *out)
{
    // Info.plist and icons are small; anything bigger isn't what was asked for.
    const uint64_t limit = 32 * 1024 * 1024;
    unzFile zip = unzOpen64(archive);
    if (NULL == zip) {
        return false;
    }
    bool found = false;
    std::vector<char> name(4096);
    for (int next = unzGoToFirstFile(zip); UNZ_OK == next; next = unzGoToNextFile(zip)) {
        unz_file_info64 info;
        if (UNZ_OK != unzGetCurrentFileInfo64(zip, &info, name.data(), name.size() - 1, NULL, 0, NULL, 0)) {
            break;
        }
        std::string path(name.data());
        if (0 != path.compare(0, 8, "Payload/")) {
            continue;
        }
        size_t slash = path.find('/', 8);
        if (std::string::npos == slash || slash < 12 || 0 != path.compare(slash - 4, 4, ".app")
            || 0 != path.compare(slash + 1, std::string::npos, file)) {
            continue;
        }
        if (info.uncompressed_size > limit || UNZ_OK != unzOpenCurrentFile(zip)) {
            break;
        }
        std::vector<char> data((size_t)info.uncompressed_size);
        size_t done = 0;
        int count = 0;
        while (done < data.size()
               && (count = unzReadCurrentFile(zip, data.data() + done, (unsigned)(data.size() - done))) > 0) {
            done += (size_t)count;
        }
        unzCloseCurrentFile(zip);
        found = done == data.size() && Give(data.data(), done, out);
        break;
    }
    unzClose(zip);
    return found;
}

// MARK: Signing

char *cs_sign(const char *app, const char *p12, const char *password,
              const char *const *profiles, size_t profile_count)
{
    std::lock_guard<std::mutex> guard(g_lock);
    LogScope scope;
    try {
        std::list<ZSignAsset> assets;
        for (size_t i = 0; i < profile_count; i++) {
            assets.push_back(ZSignAsset());
            // SHA-256 only, as Xcode signs. With SHA-1 beside it, for iOS 10,
            // Apple's own verifier calls the signature invalid.
            if (!assets.back().Init("", p12, profiles[i], "", password, false, true, false)) {
                return strdup(g_errors.empty() ? "The certificate or profile can't be read." : g_errors.c_str());
            }
        }
        if (assets.empty()) {
            return strdup("There's no provisioning profile.");
        }
        ZBundle bundle;
        const std::vector<std::string> none;
        if (bundle.SignFolder(&assets, app, "", "", "", none, none, true, false, false, false)) {
            return NULL;
        }
    } catch (const std::exception &error) {
        return strdup(error.what());
    } catch (...) {
        return strdup("Signing stopped unexpectedly.");
    }
    return strdup(g_errors.empty() ? "Signing failed." : g_errors.c_str());
}

static uint32_t Big(uint32_t value) { return __builtin_bswap32(value); }

/// The entitlements blob of the Mach-O image at `base`.
static bool SliceEntitlements(const std::string &file, size_t base, CSBuffer *out)
{
    if (base + sizeof(mach_header) > file.size()) {
        return false;
    }
    const mach_header *header = (const mach_header *)(file.data() + base);
    size_t cursor = base;
    if (MH_MAGIC_64 == header->magic) {
        cursor += sizeof(mach_header_64);
    } else if (MH_MAGIC == header->magic) {
        cursor += sizeof(mach_header);
    } else {
        return false;
    }
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if (cursor + sizeof(load_command) > file.size()) {
            return false;
        }
        const load_command *command = (const load_command *)(file.data() + cursor);
        if (command->cmdsize < sizeof(load_command)) {
            return false;
        }
        if (LC_CODE_SIGNATURE == command->cmd) {
            if (cursor + sizeof(codesignature_command) > file.size()) {
                return false;
            }
            const codesignature_command *signature = (const codesignature_command *)command;
            size_t start = base + signature->dataoff;
            if (start + 12 > file.size()) {
                return false;
            }
            uint32_t words[3];
            memcpy(words, file.data() + start, sizeof(words));
            if (0xfade0cc0 != Big(words[0])) {
                return false;
            }
            for (uint32_t slot = 0; slot < Big(words[2]) && slot < 64; slot++) {
                uint32_t entry[2];
                if (start + 12 + (slot + 1) * 8 > file.size()) {
                    return false;
                }
                memcpy(entry, file.data() + start + 12 + slot * 8, sizeof(entry));
                size_t blob = start + Big(entry[1]);
                uint32_t head[2];
                if (blob + 8 > file.size()) {
                    continue;
                }
                memcpy(head, file.data() + blob, sizeof(head));
                size_t length = Big(head[1]);
                if (0xfade7171 == Big(head[0]) && length > 8 && blob + length <= file.size()) {
                    return Give(file.data() + blob + 8, length - 8, out);
                }
            }
            return false;
        }
        cursor += command->cmdsize;
    }
    return false;
}

bool cs_entitlements(const char *executable, CSBuffer *out)
{
    try {
        std::string file;
        if (!ZFile::ReadFile(executable, file) || file.size() < 8) {
            return false;
        }
        uint32_t words[2];
        memcpy(words, file.data(), sizeof(words));
        if (FAT_CIGAM != words[0]) {
            return SliceEntitlements(file, 0, out);
        }
        for (uint32_t i = 0; i < Big(words[1]) && i < 16; i++) {
            uint32_t arch[5];
            if (8 + (i + 1) * sizeof(arch) > file.size()) {
                break;
            }
            memcpy(arch, file.data() + 8 + i * sizeof(arch), sizeof(arch));
            if (SliceEntitlements(file, Big(arch[2]), out)) {
                return true;
            }
        }
    } catch (...) {
    }
    return false;
}

static bool SliceEncrypted(const std::string &file, size_t base)
{
    if (base + sizeof(mach_header_64) > file.size()) {
        return false;
    }
    const mach_header *header = (const mach_header *)(file.data() + base);
    bool wide = MH_MAGIC_64 == header->magic;
    if (!wide && MH_MAGIC != header->magic) {
        return false;
    }
    size_t cursor = base + (wide ? sizeof(mach_header_64) : sizeof(mach_header));
    for (uint32_t i = 0; i < header->ncmds; i++) {
        uint32_t command[5]; // cmd, cmdsize, cryptoff, cryptsize, cryptid
        if (cursor + sizeof(command) > file.size()) {
            return false;
        }
        memcpy(command, file.data() + cursor, sizeof(command));
        if (LC_ENCRYPTION_INFO == command[0] || LC_ENCRYPTION_INFO_64 == command[0]) {
            return 0 != command[4];
        }
        if (command[1] < 8) {
            return false;
        }
        cursor += command[1];
    }
    return false;
}

bool cs_is_encrypted(const char *executable)
{
    try {
        std::string file;
        if (!ZFile::ReadFile(executable, file) || file.size() < 8) {
            return false;
        }
        uint32_t words[2];
        memcpy(words, file.data(), sizeof(words));
        if (FAT_CIGAM != words[0]) {
            return SliceEncrypted(file, 0);
        }
        for (uint32_t i = 0; i < Big(words[1]) && i < 16; i++) {
            uint32_t arch[5];
            if (8 + (i + 1) * sizeof(arch) > file.size()) {
                break;
            }
            memcpy(arch, file.data() + 8 + i * sizeof(arch), sizeof(arch));
            if (SliceEncrypted(file, Big(arch[2]))) {
                return true;
            }
        }
    } catch (...) {
    }
    return false;
}

// MARK: Certificates

/// SideStore's .p12 uses ciphers OpenSSL 3 keeps in its legacy provider.
static void LoadProviders()
{
    static std::once_flag once;
    std::call_once(once, [] {
        OSSL_PROVIDER_load(NULL, "default");
        OSSL_PROVIDER_load(NULL, "legacy");
    });
}

bool cs_p12_info(const uint8_t *p12, size_t length, const char *password,
                 char *serial, size_t serial_size, char *name, size_t name_size,
                 int64_t *expires)
{
    LoadProviders();
    PKCS12 *store = d2i_PKCS12(NULL, &p12, (long)length);
    if (NULL == store) {
        return false;
    }
    EVP_PKEY *key = NULL;
    X509 *certificate = NULL;
    int parsed = PKCS12_parse(store, password, &key, &certificate, NULL);
    PKCS12_free(store);
    bool ok = 1 == parsed && NULL != key && NULL != certificate;
    if (ok) {
        BIGNUM *number = ASN1_INTEGER_to_BN(X509_get0_serialNumber(certificate), NULL);
        char *hex = NULL == number ? NULL : BN_bn2hex(number);
        const char *digits = NULL == hex ? "" : hex;
        while ('0' == *digits) {
            digits++;
        }
        snprintf(serial, serial_size, "%s", digits);
        OPENSSL_free(hex);
        BN_free(number);

        name[0] = 0;
        X509_NAME_get_text_by_NID(X509_get_subject_name(certificate), NID_commonName, name, (int)name_size);

        struct tm date;
        memset(&date, 0, sizeof(date));
        *expires = 1 == ASN1_TIME_to_tm(X509_get0_notAfter(certificate), &date) ? (int64_t)timegm(&date) : 0;
    }
    EVP_PKEY_free(key);
    X509_free(certificate);
    return ok;
}

bool cs_new_request(CSBuffer *request, CSBuffer *key)
{
    request->data = NULL;
    key->data = NULL;
    LoadProviders();
    EVP_PKEY *pair = EVP_RSA_gen(2048);
    X509_REQ *csr = X509_REQ_new();
    BIO *csrText = BIO_new(BIO_s_mem());
    BIO *keyText = BIO_new(BIO_s_mem());
    bool ok = NULL != pair && NULL != csr && NULL != csrText && NULL != keyText;
    if (ok) {
        X509_NAME *subject = X509_REQ_get_subject_name(csr);
        const char *fields[][2] = {{"C", "US"}, {"ST", "CA"}, {"L", "Cupertino"}, {"O", "ram 6itoon"}, {"CN", "ram 6itoon"}};
        for (auto &field : fields) {
            ok = ok && X509_NAME_add_entry_by_txt(subject, field[0], MBSTRING_ASC, (const unsigned char *)field[1], -1, -1, 0);
        }
        ok = ok && X509_REQ_set_pubkey(csr, pair) && X509_REQ_sign(csr, pair, EVP_sha256()) > 0
            && PEM_write_bio_X509_REQ(csrText, csr)
            && PEM_write_bio_PrivateKey(keyText, pair, NULL, NULL, 0, NULL, NULL)
            && Give(csrText, request) && Give(keyText, key);
    }
    BIO_free(csrText);
    BIO_free(keyText);
    X509_REQ_free(csr);
    EVP_PKEY_free(pair);
    if (!ok) {
        free(request->data);
        free(key->data);
        request->data = NULL;
        key->data = NULL;
    }
    return ok;
}

bool cs_make_p12(const uint8_t *certificate, size_t length, const uint8_t *key,
                 size_t key_length, const char *password, CSBuffer *out)
{
    LoadProviders();
    X509 *cert = d2i_X509(NULL, &certificate, (long)length);
    BIO *keyText = BIO_new_mem_buf(key, (int)key_length);
    EVP_PKEY *pair = NULL == keyText ? NULL : PEM_read_bio_PrivateKey(keyText, NULL, NULL, NULL);
    BIO *packed = BIO_new(BIO_s_mem());
    PKCS12 *store = NULL;
    bool ok = false;
    if (NULL != cert && NULL != pair && NULL != packed && 1 == X509_check_private_key(cert, pair)) {
        store = PKCS12_create(password, "ram 6itoon", pair, cert, NULL, 0, 0, 0, 0, 0);
        ok = NULL != store && i2d_PKCS12_bio(packed, store) && Give(packed, out);
    }
    PKCS12_free(store);
    BIO_free(packed);
    BIO_free(keyText);
    EVP_PKEY_free(pair);
    X509_free(cert);
    return ok;
}
