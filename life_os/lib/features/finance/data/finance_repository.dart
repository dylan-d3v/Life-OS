import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/crypto/crypto.dart';
import '../../../core/offline/local_database_engine.dart';
import '../../../core/offline/offline_sync_engine.dart';
import '../../../core/offline/uuid_generator.dart';
import '../domain/finance_transaction_item.dart';

/// Repositorio encargado de la persistencia de transacciones financieras con cifrado E2EE
/// y soporte Offline-First bidireccional (`finance_transactions.db` + `sync_outbox.db`).
///
/// Protege con AES-256-GCM los montos numéricos, categorías y notas tanto en disco local
/// como antes de sincronizar con Supabase.
class FinanceRepository {
  final SupabaseClient? client;
  final EncryptionService encryptionService;
  final KeyVaultService vault;
  final LocalDatabaseEngine? localDb;
  final OfflineSyncEngine? syncEngine;

  static const _table = 'finance_transactions';

  FinanceRepository({
    this.client,
    required this.encryptionService,
    required this.vault,
    this.localDb,
    this.syncEngine,
  });

  bool get _isOfflineFirst => localDb != null && syncEngine != null;

  /// Crea una nueva transacción cifrando el monto y datos descriptivos localmente.
  Future<FinanceTransactionItem> createTransaction({
    required TransactionType type,
    required double amount,
    required DateTime transactionDate,
    String currency = 'USD',
    String category = 'General',
    String notes = '',
    String? fromAccount,
    String? toAccount,
  }) async {
    final userId = _requireUserId();

    final sensitiveData = {
      'amount': amount,
      'currency': currency,
      'category': category,
      'notes': notes,
      'from_account': fromAccount,
      'to_account': toAccount,
    };

    final payload = await encryptionService.encryptJson(
      sensitiveData,
      vault.activeKey,
    );

    if (_isOfflineFirst) {
      final nowIso = DateTime.now().toUtc().toIso8601String();
      final row = <String, dynamic>{
        'id': UuidV4Generator.generate(),
        'user_id': userId,
        'type': type.value,
        'transaction_date': transactionDate.toIso8601String(),
        'encrypted_data': payload.serialize(),
        'created_at': nowIso,
        'updated_at': nowIso,
        'deleted_at': null,
      };

      await syncEngine!.saveLocalAndEnqueue(
        userId: userId,
        table: _table,
        row: row,
      );

      return FinanceTransactionItem.fromDecryptedMap(
        row: row,
        decryptedFields: sensitiveData,
      );
    }

    final supabase = _requireClient();
    final row = <String, dynamic>{
      'user_id': userId,
      'type': type.value,
      'transaction_date': transactionDate.toIso8601String(),
      'encrypted_data': payload.serialize(),
    };

    final response = await supabase
        .from(_table)
        .insert(row)
        .select()
        .single();

    return FinanceTransactionItem.fromDecryptedMap(
      row: response,
      decryptedFields: sensitiveData,
    );
  }

  /// Obtiene las transacciones activas ordenadas por fecha reciente y las descifra localmente.
  Future<List<FinanceTransactionItem>> fetchTransactions() async {
    List<Map<String, dynamic>> rows;

    if (_isOfflineFirst) {
      final userId = _requireUserId();
      final hydrated = await localDb!.isTableHydrated(
        userId: userId,
        table: _table,
      );
      if (!hydrated) {
        try {
          await syncEngine!.pullTable(userId: userId, table: _table);
        } catch (_) {}
      } else {
        syncEngine!
            .pullTable(
              userId: userId,
              table: _table,
              notifyListeners: true,
            )
            .ignore();
      }

      rows = await localDb!.getActiveRows(userId: userId, table: _table);
      rows.sort((a, b) {
        final aDate = DateTime.tryParse(a['transaction_date']?.toString() ?? '');
        final bDate = DateTime.tryParse(b['transaction_date']?.toString() ?? '');
        if (aDate != null && bDate != null) {
          return bDate.compareTo(aDate);
        }
        return (b['transaction_date']?.toString() ?? '')
            .compareTo(a['transaction_date']?.toString() ?? '');
      });
    } else {
      final supabase = _requireClient();
      final res = await supabase
          .from(_table)
          .select()
          .isFilter('deleted_at', null)
          .order('transaction_date', ascending: false);
      rows = res.map((r) => Map<String, dynamic>.from(r)).toList();
    }

    final transactions = <FinanceTransactionItem>[];
    Object? lastDecryptError;

    for (final row in rows) {
      try {
        final encryptedString = row['encrypted_data'] as String;
        final payload = EncryptedPayload.deserialize(encryptedString);
        final decryptedFields = await encryptionService.decryptJson(
          payload,
          vault.activeKey,
        );
        transactions.add(FinanceTransactionItem.fromDecryptedMap(
          row: row,
          decryptedFields: decryptedFields,
        ));
      } catch (e) {
        lastDecryptError = e;
      }
    }

    if (rows.isNotEmpty && transactions.isEmpty && lastDecryptError != null) {
      throw lastDecryptError;
    }

    return transactions;
  }

  /// Actualiza una transacción existente re-cifrando los datos confidenciales.
  Future<void> updateTransaction(FinanceTransactionItem item) async {
    final sensitiveData = item.toEncryptedFieldsMap();
    final payload = await encryptionService.encryptJson(
      sensitiveData,
      vault.activeKey,
    );
    final nowIso = DateTime.now().toUtc().toIso8601String();

    if (_isOfflineFirst) {
      final userId = _requireUserId();
      final existing = await localDb!.getRowById(
        userId: userId,
        table: _table,
        id: item.id,
      );
      final row = <String, dynamic>{
        ...?existing,
        'id': item.id,
        'user_id': existing?['user_id'] ?? userId,
        'type': item.type.value,
        'transaction_date': item.transactionDate.toIso8601String(),
        'encrypted_data': payload.serialize(),
        'created_at':
            existing?['created_at'] ?? item.createdAt.toUtc().toIso8601String(),
        'updated_at': nowIso,
        'deleted_at': null,
      };

      await syncEngine!.saveLocalAndEnqueue(
        userId: userId,
        table: _table,
        row: row,
      );
      return;
    }

    final supabase = _requireClient();
    final updates = <String, dynamic>{
      'type': item.type.value,
      'transaction_date': item.transactionDate.toIso8601String(),
      'encrypted_data': payload.serialize(),
      'updated_at': nowIso,
    };

    await supabase.from(_table).update(updates).eq('id', item.id);
  }

  /// Elimina una transacción de forma suave (soft delete).
  Future<void> softDeleteTransaction(String transactionId) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();

    if (_isOfflineFirst) {
      final userId = _requireUserId();
      final existing = await localDb!.getRowById(
        userId: userId,
        table: _table,
        id: transactionId,
      );
      if (existing != null) {
        await syncEngine!.saveLocalAndEnqueue(
          userId: userId,
          table: _table,
          row: {
            ...existing,
            'deleted_at': nowIso,
            'updated_at': nowIso,
          },
        );
        return;
      }
    }

    final supabase = _requireClient();
    await supabase
        .from(_table)
        .update({'deleted_at': nowIso, 'updated_at': nowIso})
        .eq('id', transactionId);
  }

  // ---------------------------------------------------------------------------
  // Helpers internos
  // ---------------------------------------------------------------------------

  SupabaseClient _requireClient() {
    final c = client;
    if (c == null) {
      throw StateError('El cliente de Supabase no está inicializado.');
    }
    return c;
  }

  String _requireUserId() {
    final uid = client?.auth.currentUser?.id ?? vault.activeUserId;
    if (uid == null || uid.isEmpty) {
      throw StateError('No hay usuario autenticado.');
    }
    return uid;
  }
}
