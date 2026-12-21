import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';

/// Servicio ligero de detección de conectividad a internet y reconexión automática.
///
/// Verifica conectividad real hacia el host de Supabase (o DNS público) sin
/// requerir paquetes nativos adicionales que compliquen compilaciones Android/Windows.
class NetworkStatusService {
  final String? targetHostOverride;
  final Future<bool> Function()? customProbe;

  final StreamController<bool> _onlineController =
      StreamController<bool>.broadcast();
  Timer? _monitorTimer;
  bool _isOnline = true;
  bool _disposed = false;

  NetworkStatusService({
    this.targetHostOverride,
    this.customProbe,
  });

  bool get isOnline => _isOnline;
  Stream<bool> get onConnectivityChanged => _onlineController.stream;

  /// Inicia un monitoreo periódico ligero (cada 12 s cuando está offline, 30 s online).
  void startMonitoring({String? supabaseUrl}) {
    if (_disposed) return;
    if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    _monitorTimer?.cancel();
    checkConnectivity(supabaseUrl: supabaseUrl).ignore();
    _monitorTimer = Timer.periodic(const Duration(seconds: 12), (_) {
      if (!_disposed) {
        checkConnectivity(supabaseUrl: supabaseUrl).ignore();
      }
    });
  }

  /// Fuerza la marca de estado offline (por ejemplo, cuando una petición HTTP lanza `SocketException`).
  void reportNetworkFailure() {
    _updateState(false);
  }

  /// Fuerza la marca de estado online (cuando una petición HTTP a Supabase responde exitosamente).
  void reportNetworkSuccess() {
    _updateState(true);
  }

  /// Comprueba activamente si hay salida real a internet.
  Future<bool> checkConnectivityNow({String? supabaseUrl}) =>
      checkConnectivity(supabaseUrl: supabaseUrl);

  Future<bool> checkConnectivity({String? supabaseUrl}) async {
    if (customProbe != null) {
      final ok = await customProbe!();
      _updateState(ok);
      return ok;
    }

    if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
      return _isOnline;
    }

    String host = targetHostOverride ?? '';
    if (host.isEmpty && supabaseUrl != null && supabaseUrl.isNotEmpty) {
      try {
        host = Uri.parse(supabaseUrl).host;
      } catch (_) {}
    }
    if (host.isEmpty) {
      host = 'supabase.co';
    }

    try {
      final result = await InternetAddress.lookup(host)
          .timeout(const Duration(seconds: 3));
      final reachable =
          result.isNotEmpty && result.first.rawAddress.isNotEmpty;
      _updateState(reachable);
      return reachable;
    } catch (_) {
      _updateState(false);
      return false;
    }
  }

  void _updateState(bool online) {
    if (_disposed) return;
    final changed = _isOnline != online;
    _isOnline = online;
    if (changed && !_onlineController.isClosed) {
      _onlineController.add(online);
    }
  }

  void dispose() {
    _disposed = true;
    _monitorTimer?.cancel();
    _onlineController.close();
  }
}
