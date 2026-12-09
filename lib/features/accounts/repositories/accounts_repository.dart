// lib/features/accounts/repositories/accounts_repository.dart

import 'package:flutter/foundation.dart';
import 'package:bitasa_web/features/accounts/models/financial_account.dart';
import 'package:bitasa_web/services/database_service.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

// --- CAMBIO 1: AÑADIMOS 'as sembast' AL IMPORT ---
import 'package:sembast/sembast.dart' as sembast;

class AccountsRepository {
  static const _requestTimeout = Duration(seconds: 4);
  static const _initialRetryDelay = Duration(seconds: 5);
  static const _maxRetryDelay = Duration(seconds: 30);

  final DatabaseService _dbService = DatabaseService();
  // --- CAMBIO 2: DECLARAMOS LA VARIABLE _firestore ---
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  Future<sembast.StoreRef<int, Map<String, dynamic>>> get _store async {
    await _dbService.database;
    return _dbService.accountsStore;
  }

  Stream<List<String>> getBankListStream() async* {
    final db = await _dbService.database;
    final store = _dbService.banksStore;
    final cachedRecord = await store.record('all').get(db);
    final cachedBanks = (cachedRecord?['banks'] as List<dynamic>?)
            ?.whereType<String>()
            .toList() ??
        <String>[];

    if (cachedBanks.isNotEmpty) {
      yield cachedBanks;
    }

    var retryDelay = _initialRetryDelay;
    while (true) {
      List<String> bankNames;
      try {
        final snapshot = await _firestore
            .collection('financial_institutions')
            .orderBy('name')
            .get()
            .timeout(_requestTimeout);
        bankNames = snapshot.docs.map((doc) {
          final data = doc.data();
          final code = data['bank_code'] ?? 'S/C';
          final name = data['name'] ?? 'Nombre no disponible';
          return '$code - $name';
        }).toList();
      } catch (e) {
        debugPrint('Error al obtener bancos de Firebase: $e');
        if (cachedBanks.isEmpty) {
          throw StateError(
            'No se pudo cargar la lista de bancos y no hay una copia guardada.',
          );
        }
        await Future<void>.delayed(retryDelay);
        retryDelay = Duration(
          seconds: (retryDelay.inSeconds * 2).clamp(
            _initialRetryDelay.inSeconds,
            _maxRetryDelay.inSeconds,
          ),
        );
        continue;
      }

      if (bankNames.isNotEmpty) {
        await store.record('all').put(db, {'banks': bankNames});
        yield bankNames;
      } else if (cachedBanks.isEmpty) {
        yield bankNames;
      }
      return;
    }
  }

  Future<void> addAccount(FinancialAccount account) async {
    final store = await _store;
    final db = await _dbService.database;

    // --- CAMBIO 3: USAMOS EL PREFIJO 'sembast.' PARA LA TRANSACCIÓN ---
    await db.transaction((sembast.Transaction txn) async {
      if (account.isDefault) {
        await _clearDefaultFlag(txn);
      }
      await store.add(txn, account.toMap());
    });
  }

  Future<void> updateAccount(FinancialAccount account) async {
    final store = await _store;
    final db = await _dbService.database;

    await db.transaction((sembast.Transaction txn) async {
      if (account.isDefault) {
        await _clearDefaultFlag(txn);
      }
      await store.record(account.id).update(txn, account.toMap());
    });
  }

  Future<void> deleteAccount(int id) async {
    final store = await _store;
    final db = await _dbService.database;
    await store.record(id).delete(db);
  }

  Future<void> setAsDefault(int id) async {
    final store = await _store;
    final db = await _dbService.database;

    await db.transaction((sembast.Transaction txn) async {
      await _clearDefaultFlag(txn);
      await store.record(id).update(txn, {'isDefault': true});
    });
  }

  Future<List<FinancialAccount>> getAccounts() async {
    final store = await _store;
    final db = await _dbService.database;
    final records = await store.find(db);

    return records.map((snapshot) {
      return FinancialAccount.fromMap(snapshot.value, snapshot.key);
    }).toList();
  }

  Future<FinancialAccount?> getDefaultAccount() async {
    final store = await _store;
    final db = await _dbService.database;

    // --- CAMBIO 4: USAMOS EL PREFIJO 'sembast.' PARA FILTER Y FINDER ---
    final finder = sembast.Finder(
        filter: sembast.Filter.equals('isDefault', true), limit: 1);
    final record = await store.findFirst(db, finder: finder);

    if (record != null) {
      return FinancialAccount.fromMap(record.value, record.key);
    }
    return null;
  }

  Future<void> _clearDefaultFlag(sembast.Transaction txn) async {
    final store = _dbService.accountsStore;
    final finder =
        sembast.Finder(filter: sembast.Filter.equals('isDefault', true));
    final records = await store.find(txn, finder: finder);
    for (var record in records) {
      await store.record(record.key).update(txn, {'isDefault': false});
    }
  }
}
