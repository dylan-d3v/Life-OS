#include "crypto_service.h"
#include <ArduinoJson.h>
#include <esp_system.h>
#include <mbedtls/base64.h>
#include <mbedtls/gcm.h>
#include <mbedtls/md.h>
#include <mbedtls/pkcs5.h>
#include <mbedtls/sha256.h>
#include <string.h>

CryptoService::CryptoService()
    : _hasKey(false), _lastError("") {
    memset(_key, 0, sizeof(_key));
}

CryptoService::~CryptoService() {
    memset(_key, 0, sizeof(_key));
    _hasKey = false;
}

bool CryptoService::encodeBase64(const uint8_t* input, size_t inputLen, String& outBase64) {
    outBase64 = "";
    if (inputLen == 0) {
        return true;
    }
    if (input == nullptr) {
        return false;
    }

    size_t requiredLen = 0;
    mbedtls_base64_encode(nullptr, 0, &requiredLen, input, inputLen);
    if (requiredLen == 0) {
        return false;
    }

    uint8_t* buf = (uint8_t*)malloc(requiredLen + 1);
    if (buf == nullptr) {
        return false;
    }

    size_t writtenLen = 0;
    int ret = mbedtls_base64_encode(buf, requiredLen + 1, &writtenLen, input, inputLen);
    if (ret != 0) {
        free(buf);
        return false;
    }

    buf[writtenLen] = '\0';
    outBase64 = String((const char*)buf);
    free(buf);
    return true;
}

bool CryptoService::decodeBase64(const String& base64, uint8_t* output, size_t maxOutputLen, size_t& outLen) {
    outLen = 0;
    if (base64.length() == 0) {
        return true;
    }
    if (output == nullptr) {
        return false;
    }

    int ret = mbedtls_base64_decode(
        output,
        maxOutputLen,
        &outLen,
        (const unsigned char*)base64.c_str(),
        base64.length()
    );
    return (ret == 0);
}

bool CryptoService::setKeyFromBase64(const String& base64Key) {
    _lastError = "";
    String trimmed = base64Key;
    trimmed.trim();

    if (trimmed.isEmpty()) {
        _lastError = "Clave Base64 vacía";
        _hasKey = false;
        return false;
    }

    uint8_t decoded[64];
    size_t decodedLen = 0;
    if (!decodeBase64(trimmed, decoded, sizeof(decoded), decodedLen)) {
        _lastError = "Error decodificando clave E2EE Base64";
        _hasKey = false;
        return false;
    }

    if (decodedLen != 32) {
        _lastError = "Longitud de clave inválida: se esperan 32 bytes (recibidos " + String((unsigned int)decodedLen) + ")";
        memset(decoded, 0, sizeof(decoded));
        _hasKey = false;
        return false;
    }

    memcpy(_key, decoded, 32);
    memset(decoded, 0, sizeof(decoded));
    _hasKey = true;
    return true;
}

bool CryptoService::deriveKeyFromMasterPassword(const String& email, const String& masterPassword) {
    _lastError = "";
    String cleanEmail = email;
    cleanEmail.trim();
    cleanEmail.toLowerCase();

    if (cleanEmail.isEmpty() || masterPassword.isEmpty()) {
        _lastError = "Email o contraseña maestra vacíos para derivación PBKDF2";
        _hasKey = false;
        return false;
    }

    // 1. Salt determinista exacto de AuthRepository._generateUserSalt():
    //    SHA256("life_os_salt_" + cleanEmail)[0..15]
    String saltInput = "life_os_salt_" + cleanEmail;
    uint8_t hash32[32];
    int ret = mbedtls_sha256_ret(
        (const unsigned char*)saltInput.c_str(),
        saltInput.length(),
        hash32,
        0 // SHA-256 (no SHA-224)
    );
    if (ret != 0) {
        _lastError = "Error calculando SHA-256 del salt";
        _hasKey = false;
        return false;
    }

    uint8_t salt16[16];
    memcpy(salt16, hash32, 16);

    // 2. Derivación PBKDF2-HMAC-SHA256 con 100,000 iteraciones (idéntico a KeyVaultService)
    Serial.println(F("[CRYPTO] Derivando clave AES-256 vía PBKDF2 (100,000 iteraciones)..."));
    unsigned long t0 = millis();

    mbedtls_md_context_t mdCtx;
    mbedtls_md_init(&mdCtx);
    const mbedtls_md_info_t* mdInfo = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
    if (mdInfo == nullptr || mbedtls_md_setup(&mdCtx, mdInfo, 1) != 0) {
        mbedtls_md_free(&mdCtx);
        _lastError = "Error inicializando contexto HMAC-SHA256";
        _hasKey = false;
        return false;
    }

    ret = mbedtls_pkcs5_pbkdf2_hmac(
        &mdCtx,
        (const unsigned char*)masterPassword.c_str(),
        masterPassword.length(),
        salt16,
        sizeof(salt16),
        100000,
        32,
        _key
    );
    mbedtls_md_free(&mdCtx);

    if (ret != 0) {
        memset(_key, 0, sizeof(_key));
        _lastError = "Error en derivación PBKDF2 (código " + String(ret) + ")";
        _hasKey = false;
        return false;
    }

    _hasKey = true;
    Serial.printf("[CRYPTO] Clave AES-256 derivada exitosamente en %lu ms.\n", millis() - t0);
    return true;
}

String CryptoService::getKeyBase64() const {
    if (!_hasKey) {
        return "";
    }
    String b64;
    if (!encodeBase64(_key, 32, b64)) {
        return "";
    }
    return b64;
}

bool CryptoService::encryptJsonPayload(const String& plainJson, String& outSerializedPayload) const {
    outSerializedPayload = "";
    _lastError = "";

    if (!_hasKey) {
        _lastError = "CryptoService sin clave AES-256 configurada";
        return false;
    }

    size_t plainLen = plainJson.length();
    uint8_t iv[12];
    uint8_t tag[16];

    // Nonce aleatorio de 12 bytes generado con el TRNG hardware del ESP32
    esp_fill_random(iv, sizeof(iv));

    uint8_t* cipherBuf = nullptr;
    if (plainLen > 0) {
        cipherBuf = (uint8_t*)malloc(plainLen);
        if (cipherBuf == nullptr) {
            _lastError = "Sin memoria para buffer de cifrado (" + String((unsigned int)plainLen) + " bytes)";
            return false;
        }
    }

    mbedtls_gcm_context gcm;
    mbedtls_gcm_init(&gcm);

    int ret = mbedtls_gcm_setkey(&gcm, MBEDTLS_CIPHER_ID_AES, _key, 256);
    if (ret == 0) {
        ret = mbedtls_gcm_crypt_and_tag(
            &gcm,
            MBEDTLS_GCM_ENCRYPT,
            plainLen,
            iv,
            sizeof(iv),
            nullptr, // AAD vacío (idéntico a AesGcm.with256bits() en Dart)
            0,
            (const unsigned char*)plainJson.c_str(),
            cipherBuf,
            sizeof(tag),
            tag
        );
    }

    mbedtls_gcm_free(&gcm);

    if (ret != 0) {
        if (cipherBuf != nullptr) free(cipherBuf);
        _lastError = "Error mbedtls_gcm_crypt_and_tag (código " + String(ret) + ")";
        return false;
    }

    String ctB64, ivB64, macB64;
    bool encOk = encodeBase64(cipherBuf, plainLen, ctB64) &&
                 encodeBase64(iv, sizeof(iv), ivB64) &&
                 encodeBase64(tag, sizeof(tag), macB64);

    if (cipherBuf != nullptr) {
        free(cipherBuf);
    }

    if (!encOk) {
        _lastError = "Error codificando payload cifrado a Base64";
        return false;
    }

    // Formato exacto de `EncryptedPayload.serialize()` en Flutter:
    // {"v":1,"ct":"...","iv":"...","mac":"..."}
    outSerializedPayload.reserve(ctB64.length() + ivB64.length() + macB64.length() + 40);
    outSerializedPayload = "{\"v\":1,\"ct\":\"" + ctB64 + "\",\"iv\":\"" + ivB64 + "\",\"mac\":\"" + macB64 + "\"}";
    return true;
}

bool CryptoService::decryptJsonPayload(const String& serializedPayload, String& outPlainJson) const {
    outPlainJson = "";
    _lastError = "";

    if (!_hasKey) {
        _lastError = "CryptoService sin clave AES-256 configurada";
        return false;
    }

    JsonDocument doc;
    DeserializationError jsonErr = deserializeJson(doc, serializedPayload);
    if (jsonErr) {
        _lastError = "JSON de EncryptedPayload inválido: " + String(jsonErr.c_str());
        return false;
    }

    if (!doc["ct"].is<const char*>() || !doc["iv"].is<const char*>() || !doc["mac"].is<const char*>()) {
        _lastError = "Faltan campos ct/iv/mac en EncryptedPayload";
        return false;
    }

    String ctB64 = doc["ct"].as<String>();
    String ivB64 = doc["iv"].as<String>();
    String macB64 = doc["mac"].as<String>();

    uint8_t iv[24];
    uint8_t tag[24];
    size_t ivLen = 0;
    size_t tagLen = 0;

    if (!decodeBase64(ivB64, iv, sizeof(iv), ivLen) || ivLen != 12) {
        _lastError = "Nonce (iv) inválido (se esperan 12 bytes)";
        return false;
    }
    if (!decodeBase64(macB64, tag, sizeof(tag), tagLen) || tagLen != 16) {
        _lastError = "MAC inválido (se esperan 16 bytes)";
        return false;
    }

    size_t maxCipherLen = ((ctB64.length() * 3) / 4) + 4;
    uint8_t* cipherBuf = (uint8_t*)malloc(maxCipherLen);
    uint8_t* plainBuf = (uint8_t*)malloc(maxCipherLen + 1);
    if (cipherBuf == nullptr || plainBuf == nullptr) {
        if (cipherBuf) free(cipherBuf);
        if (plainBuf) free(plainBuf);
        _lastError = "Sin memoria para descifrado GCM";
        return false;
    }

    size_t cipherLen = 0;
    if (!decodeBase64(ctB64, cipherBuf, maxCipherLen, cipherLen)) {
        free(cipherBuf);
        free(plainBuf);
        _lastError = "Error decodificando ciphertext Base64";
        return false;
    }

    mbedtls_gcm_context gcm;
    mbedtls_gcm_init(&gcm);

    int ret = mbedtls_gcm_setkey(&gcm, MBEDTLS_CIPHER_ID_AES, _key, 256);
    if (ret == 0) {
        ret = mbedtls_gcm_auth_decrypt(
            &gcm,
            cipherLen,
            iv,
            12,
            nullptr,
            0,
            tag,
            16,
            cipherBuf,
            plainBuf
        );
    }

    mbedtls_gcm_free(&gcm);
    free(cipherBuf);

    if (ret != 0) {
        free(plainBuf);
        _lastError = "Fallo de autenticación AES-256-GCM (clave incorrecta o datos alterados)";
        return false;
    }

    plainBuf[cipherLen] = '\0';
    outPlainJson = String((const char*)plainBuf);
    free(plainBuf);
    return true;
}

String CryptoService::generateUuidV4() {
    uint8_t b[16];
    esp_fill_random(b, sizeof(b));

    // RFC 4122 sección 4.4: versión 4 (0100xxxx) y variante (10xxxxxx)
    b[6] = (b[6] & 0x0F) | 0x40;
    b[8] = (b[8] & 0x3F) | 0x80;

    char uuidStr[37];
    snprintf(
        uuidStr,
        sizeof(uuidStr),
        "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
        b[0], b[1], b[2], b[3],
        b[4], b[5],
        b[6], b[7],
        b[8], b[9],
        b[10], b[11], b[12], b[13], b[14], b[15]
    );
    return String(uuidStr);
}

bool CryptoService::runSelfTest() const {
    if (!_hasKey) {
        _lastError = "Self-test omitido: no hay clave cargada";
        return false;
    }

    const String sample = "{\"title\":\"Comprar café ñandú\",\"notes\":\"Prueba E2EE v1\"}";
    String encrypted;
    if (!encryptJsonPayload(sample, encrypted)) {
        return false;
    }

    String decrypted;
    if (!decryptJsonPayload(encrypted, decrypted)) {
        return false;
    }

    if (decrypted != sample) {
        _lastError = "Self-test falló: texto descifrado distinto al original";
        return false;
    }

    // Prueba de integridad: alterar 1 carácter del MAC debe fallar autenticación
    String tampered = encrypted;
    int macPos = tampered.indexOf("\"mac\":\"");
    if (macPos > 0 && (macPos + 8) < (int)tampered.length()) {
        char orig = tampered[macPos + 7];
        tampered.setCharAt(macPos + 7, (orig == 'A') ? 'B' : 'A');
        String shouldFail;
        if (decryptJsonPayload(tampered, shouldFail)) {
            _lastError = "Self-test falló: MAC alterado no fue rechazado";
            return false;
        }
    }

    String uuid = generateUuidV4();
    if (uuid.length() != 36 || uuid[14] != '4') {
        _lastError = "Self-test falló: UUID v4 inválido";
        return false;
    }

    return true;
}
