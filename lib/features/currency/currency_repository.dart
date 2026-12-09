// lib/features/currency/currency_repository.dart

import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:bitasa_web/features/currency/exchange_rate.dart';
import 'package:bitasa_web/features/currency/rate_info.dart'; // Importamos nuestro nuevo modelo
import 'package:bitasa_web/services/database_service.dart';
import 'package:sembast/sembast.dart' as sembast;

class CurrencyRepository {
  static const _requestTimeout = Duration(seconds: 4);
  static const _initialRetryDelay = Duration(seconds: 5);
  static const _maxRetryDelay = Duration(seconds: 30);

  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final DatabaseService _dbService = DatabaseService();

  // --- NUEVO MÉTODO INTELIGENTE ---
  // Este método se convertirá en el punto de entrada principal para la calculadora.
  Stream<RateInfo> getDefaultRateInfoStream() async* {
    final db = await _dbService.database;
    final store = _dbService.ratesStore;
    final now = DateTime.now();

    // --- LÓGICA OFFLINE-FIRST ---

    // 1. BUSCAR EN LA CACHÉ LOCAL (SEMBAST) PRIMERO
    final defaultRateLocal = await _findDefaultRateInCache(now);
    ExchangeRate? futureRateLocal;
    if (defaultRateLocal != null) {
      futureRateLocal = await _findFutureRateInCache(defaultRateLocal.date);
      // Emitimos lo que encontramos en la caché inmediatamente.
      yield RateInfo(
          defaultRate: defaultRateLocal, futureRate: futureRateLocal);
    }

    // 2. BUSCAR EN LA RED (FIREBASE) PARA ACTUALIZAR
    var retryDelay = _initialRetryDelay;
    while (true) {
      List<ExchangeRate> freshRates;
      try {
        freshRates =
            await _fetchAllRecentRatesFromFirestore().timeout(_requestTimeout);
      } catch (e) {
        debugPrint("No se pudieron obtener datos frescos de Firebase: $e");
        if (defaultRateLocal == null) {
          throw StateError(
            'No hay tasas guardadas en este dispositivo. Conéctate para '
            'descargar los datos y luego podrás usar la aplicación sin conexión.',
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

      if (freshRates.isNotEmpty) {
        await db.transaction((txn) async {
          for (final rate in freshRates) {
            await store
                .record(rate.date.toIso8601String())
                .put(txn, rate.toMap());
          }
        });

        final defaultRateFresh = _findDefaultRateInList(now, freshRates);
        ExchangeRate? futureRateFresh;
        if (defaultRateFresh != null) {
          futureRateFresh =
              _findFutureRateInList(defaultRateFresh.date, freshRates);
          yield RateInfo(
              defaultRate: defaultRateFresh, futureRate: futureRateFresh);
        }
      } else if (defaultRateLocal == null) {
        throw StateError('Firebase no tiene tasas disponibles para mostrar.');
      }

      try {
        await for (final snapshot in _recentRatesQuery().snapshots()) {
          if (snapshot.docs.isEmpty) continue;
          final updatedRates = snapshot.docs
              .map((doc) => ExchangeRate.fromFirestore(doc))
              .toList();
          await db.transaction((txn) async {
            for (final rate in updatedRates) {
              await store
                  .record(rate.date.toIso8601String())
                  .put(txn, rate.toMap());
            }
          });
          final updatedDefault = _findDefaultRateInList(now, updatedRates);
          if (updatedDefault != null) {
            yield RateInfo(
              defaultRate: updatedDefault,
              futureRate:
                  _findFutureRateInList(updatedDefault.date, updatedRates),
            );
          }
        }
      } catch (e) {
        debugPrint('Se interrumpió la sincronización de tasas: $e');
      }

      await Future<void>.delayed(retryDelay);
      retryDelay = Duration(
        seconds: (retryDelay.inSeconds * 2).clamp(
          _initialRetryDelay.inSeconds,
          _maxRetryDelay.inSeconds,
        ),
      );
    }
  }

  // --- MÉTODOS AUXILIARES PARA LA NUEVA LÓGICA ---

  Future<ExchangeRate?> _findDefaultRateInCache(DateTime fromDate) async {
    final db = await _dbService.database;
    final store = _dbService.ratesStore;
    final finder = sembast.Finder(
      filter:
          sembast.Filter.lessThanOrEquals('date', fromDate.toIso8601String()),
      sortOrders: [sembast.SortOrder('date', false)],
      limit: 1,
    );
    final record = await store.findFirst(db, finder: finder);
    return record != null ? ExchangeRate.fromMap(record.value) : null;
  }

  Future<ExchangeRate?> _findFutureRateInCache(DateTime afterDate) async {
    final db = await _dbService.database;
    final store = _dbService.ratesStore;
    final finder = sembast.Finder(
      filter: sembast.Filter.greaterThan('date', afterDate.toIso8601String()),
      sortOrders: [sembast.SortOrder('date', true)], // true = ascendente
      limit: 1,
    );
    final record = await store.findFirst(db, finder: finder);
    return record != null ? ExchangeRate.fromMap(record.value) : null;
  }

  Future<List<ExchangeRate>> _fetchAllRecentRatesFromFirestore() async {
    final snapshot = await _recentRatesQuery().get();
    return snapshot.docs.map((doc) => ExchangeRate.fromFirestore(doc)).toList();
  }

  Query<Map<String, dynamic>> _recentRatesQuery() {
    final startDate = DateTime.now()
        .subtract(const Duration(days: 7)); // Buscamos en la última semana
    return _db
        .collection('exchange_rates')
        .where('date', isGreaterThanOrEqualTo: Timestamp.fromDate(startDate))
        .orderBy('date', descending: true);
  }

  ExchangeRate? _findDefaultRateInList(
      DateTime fromDate, List<ExchangeRate> rates) {
    // Ordenamos por si acaso
    rates.sort((a, b) => b.date.compareTo(a.date));
    return rates.firstWhere((rate) => !rate.date.isAfter(fromDate),
        orElse: () => rates.last);
  }

  ExchangeRate? _findFutureRateInList(
      DateTime afterDate, List<ExchangeRate> rates) {
    rates.sort((a, b) => a.date.compareTo(b.date));
    try {
      return rates.firstWhere((rate) => rate.date.isAfter(afterDate));
    } catch (e) {
      return null;
    }
  }

  // --- MÉTODO PARA LA PANTALLA DE LA CALCULADORA (sin cambios) ---
  Stream<ExchangeRate> getRatesForDateStream(DateTime date) async* {
    final db = await _dbService.database;
    final store = _dbService.ratesStore;

    final finder = sembast.Finder(
      filter: sembast.Filter.lessThanOrEquals('date', date.toIso8601String()),
      sortOrders: [sembast.SortOrder('date', false)],
      limit: 1,
    );
    final localRecord = await store.findFirst(db, finder: finder);

    if (localRecord != null) {
      final rate = ExchangeRate.fromMap(localRecord.value);
      yield rate;
    }

    var retryDelay = _initialRetryDelay;
    while (true) {
      ExchangeRate freshRate;
      try {
        freshRate =
            await _fetchRateFromFirestore(date).timeout(_requestTimeout);
      } catch (e) {
        debugPrint(
            "No se pudieron obtener datos de Firebase para la fecha seleccionada: $e");
        if (localRecord == null) {
          throw StateError(
            'No hay una tasa guardada para la fecha seleccionada. '
            'Conéctate para descargarla.',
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

      await store
          .record(freshRate.date.toIso8601String())
          .put(db, freshRate.toMap());

      yield freshRate;
      return;
    }
  }

  // --- MÉTODO PARA LA PANTALLA DE HISTÓRICOS (MODIFICADO) ---
  Stream<List<ExchangeRate>> getHistoricalRatesStream() async* {
    final db = await _dbService.database;
    final store = _dbService.ratesStore;

    final finder =
        sembast.Finder(sortOrders: [sembast.SortOrder('date', false)]);
    final localRecords = await store.find(db, finder: finder);

    if (localRecords.isNotEmpty) {
      final rates = localRecords
          .map((record) => ExchangeRate.fromMap(record.value))
          .toList();
      yield rates;
    }

    var retryDelay = _initialRetryDelay;
    while (true) {
      List<ExchangeRate> freshRates;
      try {
        final snapshot = await _db
            .collection('exchange_rates')
            .orderBy('date', descending: true)
            .get()
            .timeout(_requestTimeout);
        freshRates = snapshot.docs.map(ExchangeRate.fromFirestore).toList();
      } catch (e) {
        debugPrint("No se pudieron obtener datos históricos de Firebase: $e");
        if (localRecords.isEmpty) {
          throw StateError(
            'No hay datos históricos guardados en este dispositivo. '
            'Conéctate para descargarlos.',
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

      if (freshRates.isNotEmpty) {
        await db.transaction((txn) async {
          await store.delete(txn);
          for (final rate in freshRates) {
            await store
                .record(rate.date.toIso8601String())
                .put(txn, rate.toMap());
          }
        });
        yield freshRates;
      }
      return;
    }
  }

  // --- MÉTODO PRIVADO (sin cambios) ---
  Future<ExchangeRate> _fetchRateFromFirestore(DateTime date) async {
    final startOfDay = DateTime(date.year, date.month, date.day);
    final endOfDay = DateTime(date.year, date.month, date.day, 23, 59, 59);

    var query = _db
        .collection('exchange_rates')
        .where('date', isGreaterThanOrEqualTo: startOfDay)
        .where('date', isLessThanOrEqualTo: endOfDay)
        .limit(1);

    var snapshot = await query.get();

    if (snapshot.docs.isEmpty) {
      query = _db
          .collection('exchange_rates')
          .where('date', isLessThan: startOfDay)
          .orderBy('date', descending: true)
          .limit(1);
      snapshot = await query.get();
    }

    if (snapshot.docs.isEmpty) {
      throw Exception(
          'No se encontraron tasas para la fecha solicitada ni anteriores.');
    }

    return ExchangeRate.fromFirestore(snapshot.docs.first);
  }
}
