#pragma once

#include <Arduino.h>

/**
 * =============================================================================
 * Crypto Service - Motor E2EE AES-256-GCM compatible con Life-OS (Flutter)
 * =============================================================================
 * Produce y verifica exactamente el formato `EncryptedPayload` de
 * `life_os/lib/core/crypto/encrypted_payload.dart`:
 *   {"v":1,"ct":"<base64>","iv":"<base64_12B>","mac":"<base64_16B>"}
 *
 * Usa mbedTLS acelerado por hardware del ESP32 y el generador físico TRNG
 * (`esp_fill_random`) para nonces de 12 bytes y UUIDs v4 (RFC 4122).
 */
class CryptoService {
public:
    CryptoService();
    ~CryptoService();

    /**
     * Configura la clave simétrica AES-256 (32 bytes) desde su representación Base64
     * (44 caracteres, copiable desde Ajustes -> "Clave Derivada AES-256" en Life-OS).
     */
    bool setKeyFromBase64(const String& base64Key);

    /**
     * Deriva la clave AES-256 usando exactamente el mismo esquema de `AuthRepository`
     * y `KeyVaultService` en Flutter:
     *   salt = SHA256("life_os_salt_" + lowercase_trimmed_email)[0..15]
     *   key  = PBKDF2-HMAC-SHA256(masterPassword, salt, 100000 iteraciones, 32 bytes)
     */
    bool deriveKeyFromMasterPassword(const String& email, const String& masterPassword);

    /**
     * Exporta la clave activa de 32 bytes en formato Base64 (para caché en NVS).
     */
    String getKeyBase64() const;

    /**
     * Indica si hay una clave AES-256 válida cargada en memoria.
     */
    bool isReady() const { return _hasKey; }

    /**
     * Cifra un string JSON plano en formato `EncryptedPayload` v1 serializado:
     *   {"v":1,"ct":"...","iv":"...","mac":"..."}
     */
    bool encryptJsonPayload(const String& plainJson, String& outSerializedPayload) const;

    /**
     * Descifra y autentica un `EncryptedPayload` v1 serializado.
     * Retorna false si el formato es inválido o si falla la etiqueta GCM (MAC).
     */
    bool decryptJsonPayload(const String& serializedPayload, String& outPlainJson) const;

    /**
     * Genera un UUID v4 criptográficamente seguro (RFC 4122) usando el TRNG del ESP32.
     */
    static String generateUuidV4();

    /**
     * Ejecuta una autoprueba criptográfica (roundtrip UTF-8 + rechazo de alteración MAC + UUID v4).
     */
    bool runSelfTest() const;

    String getLastError() const { return _lastError; }

private:
    uint8_t _key[32];
    bool _hasKey;
    mutable String _lastError;

    static bool encodeBase64(const uint8_t* input, size_t inputLen, String& outBase64);
    static bool decodeBase64(const String& base64, uint8_t* output, size_t maxOutputLen, size_t& outLen);
};
