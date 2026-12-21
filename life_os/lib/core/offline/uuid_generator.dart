import 'dart:math';

/// Generador criptográficamente seguro de identificadores `UUID v4` (RFC 4122)
/// en Dart puro sin dependencias externas.
///
/// Permite asignar a cada Proyecto, Tarea, Nota, Evento o Transacción su UUID
/// definitivo en el milisegundo 0 aunque el dispositivo esté 100% sin internet.
class UuidV4Generator {
  static final Random _secureRandom = Random.secure();

  static String generate() {
    final bytes = List<int>.generate(16, (_) => _secureRandom.nextInt(256));

    // RFC 4122 sección 4.4: versión 4 (0100xxxx) y variante (10xxxxxx)
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;

    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).toList();

    return '${hex.sublist(0, 4).join()}-'
        '${hex.sublist(4, 6).join()}-'
        '${hex.sublist(6, 8).join()}-'
        '${hex.sublist(8, 10).join()}-'
        '${hex.sublist(10, 16).join()}';
  }
}
