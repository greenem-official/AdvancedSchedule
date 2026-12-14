import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:advanced_schedule/api/api_client.dart';
import 'package:advanced_schedule/data/cache_policy.dart';
import 'package:advanced_schedule/data/file_cache.dart';
import 'package:advanced_schedule/models/cache.dart';
import 'package:advanced_schedule/models/lesson.dart';

/// Снимок одного дня: данные + когда они были получены.
class DaySnapshot {
  final List<Lesson> lessons;
  final DateTime? fetchedAt;

  const DaySnapshot({required this.lessons, required this.fetchedAt});

  bool get isLoaded => fetchedAt != null;

  bool get isStale =>
      fetchedAt == null ||
      DateTime.now().difference(fetchedAt!) >= CachePolicy.ttl;
}

/// Обновление, которое репозиторий рассылает после успешной загрузки.
/// UI сам решает, что из этого показывать, а что просто положить в счётчики.
class ScheduleUpdate {
  final String id;
  final ScheduleType type;
  final Map<String, List<Lesson>> days;
  final Map<String, DateTime> fetchedAt;

  const ScheduleUpdate({
    required this.id,
    required this.type,
    required this.days,
    required this.fetchedAt,
  });
}

class ScheduleRepository {
  ScheduleRepository({ScheduleApi? api, ScheduleStorage? storage})
    : api = api ?? ScheduleApi(),
      storage = storage ?? ScheduleStorage();

  final ScheduleApi api;
  final ScheduleStorage storage;

  /// Кеш в памяти, чтобы не читать файл на каждый день.
  final Map<String, ScheduleCache> _memory = {};

  /// Очередь операций на каждый (тип + id).
  final Map<String, Future<void>> _tails = {};

  final StreamController<ScheduleUpdate> _updates =
      StreamController<ScheduleUpdate>.broadcast();

  Stream<ScheduleUpdate> get updates => _updates.stream;

  Future<void> dispose() => _updates.close();

  String _cacheKey(String id, ScheduleType type) => '${type.name}_$id';

  // ==================== Публичное API ====================

  /// Возвращает дни из кеша (без сети).
  Future<Map<String, DaySnapshot>> readDays({
    required String id,
    required ScheduleType type,
    required DateTime start,
    required DateTime end,
  }) async {
    final cache = await _loadCache(_cacheKey(id, type));
    final result = <String, DaySnapshot>{};

    var day = _dayOnly(start);
    final last = _dayOnly(end);

    while (!day.isAfter(last)) {
      final key = _key(day);
      result[key] = DaySnapshot(
        lessons: cache?.days[key] ?? const <Lesson>[],
        fetchedAt: cache?.fetchedAt[key],
      );
      day = _addDays(day, 1);
    }

    return result;
  }

  /// Загружает день.
  ///
  /// - Если день есть в кеше — отдаёт его сразу и запускает фоновое
  ///   обновление/предзагрузку вокруг просматриваемой даты.
  /// - Если дня нет — ждёт загрузку диапазона вокруг него.
  Future<DaySnapshot> getDay({
    required String id,
    required DateTime date,
    required bool refresh,
    ScheduleType type = ScheduleType.group,
  }) async {
    final day = _dayOnly(date);
    final key = _key(day);
    final cacheKey = _cacheKey(id, type);

    if (refresh) {
      await refreshWeek(id: id, date: day, type: type);
    } else {
      final cache = await _loadCache(cacheKey);
      final loaded = cache?.fetchedAt.containsKey(key) ?? false;

      if (!loaded) {
        // Блокирующая загрузка: нужен именно этот день.
        await _ensureWindow(id: id, type: type, center: day);
        // Остальное (текущая неделя) — уже без ожидания.
        unawaited(_ensureTodayWindow(id: id, type: type, center: day));
      } else {
        // Показываем кеш сразу, обновляем/предзагружаем в фоне.
        unawaited(ensureAround(id: id, type: type, date: day));
      }
    }

    final cache = await _loadCache(cacheKey);
    return DaySnapshot(
      lessons: cache?.days[key] ?? const <Lesson>[],
      fetchedAt: cache?.fetchedAt[key],
    );
  }

  /// Для обратной совместимости.
  Future<DaySnapshot> getDayForGroup({
    required String groupId,
    required DateTime date,
    required bool refresh,
  }) {
    return getDay(
      id: groupId,
      date: date,
      refresh: refresh,
      type: ScheduleType.group,
    );
  }

  /// Принудительно обновляет видимую неделю (пн–вс) целиком.
  Future<void> refreshWeek({
    required String id,
    required DateTime date,
    ScheduleType type = ScheduleType.group,
  }) async {
    final weekStart = _weekStart(date);
    final weekEnd = _addDays(weekStart, 6);
    final cacheKey = _cacheKey(id, type);

    await _locked(cacheKey, () async {
      final cache = await _loadCache(cacheKey);
      await _fetchAndMergeLocked(
        id: id,
        type: type,
        cacheKey: cacheKey,
        start: weekStart,
        end: weekEnd,
        current: cache,
      );
    });
  }

  /// Фоново проверяет и обновляет данные вокруг точки просмотра
  /// и вокруг сегодняшнего дня. Далёкие дни не трогает.
  Future<void> ensureAround({
    required String id,
    required ScheduleType type,
    required DateTime date,
  }) async {
    final center = _dayOnly(date);
    final today = _dayOnly(DateTime.now());

    final futures = <Future<void>>[
      _ensureWindow(id: id, type: type, center: center, swallowErrors: true),
    ];

    // Если сегодняшняя неделя уже входит в окно ±1 неделя вокруг
    // просматриваемой — второй запрос не нужен.
    if (_weeksBetween(center, today) > 1) {
      futures.add(
        _ensureWindow(id: id, type: type, center: today, swallowErrors: true),
      );
    }

    await Future.wait(futures);
  }

  /// Полная загрузка диапазона с сохранением в кеш.
  /// Оставлено для совместимости со старым кодом.
  Future<void> getLessonsForRange({
    required String id,
    required DateTime start,
    required DateTime end,
    ScheduleType type = ScheduleType.group,
  }) async {
    final cacheKey = _cacheKey(id, type);
    await _locked(cacheKey, () async {
      final cache = await _loadCache(cacheKey);
      await _fetchAndMergeLocked(
        id: id,
        type: type,
        cacheKey: cacheKey,
        start: _dayOnly(start),
        end: _dayOnly(end),
        current: cache,
      );
    });
  }

  // ==================== Внутренняя логика ====================

  /// Сериализует операции чтения-изменения-записи для одного кеша.
  Future<T> _locked<T>(String key, Future<T> Function() action) {
    final previous = _tails[key] ?? Future<void>.value();
    final completer = Completer<void>();
    _tails[key] = completer.future;

    return previous.then((_) => action()).whenComplete(() {
      completer.complete();
      if (identical(_tails[key], completer.future)) {
        _tails.remove(key);
      }
    });
  }

  Future<ScheduleCache?> _loadCache(String cacheKey) async {
    final cached = _memory[cacheKey];
    if (cached != null) return cached;

    final loaded = await storage.load(cacheKey);
    if (loaded == null) return null;

    return _memory.putIfAbsent(cacheKey, () => loaded);
  }

  Future<void> _persist(String cacheKey, ScheduleCache cache) async {
    await storage.save(cacheKey, cache);
    _memory[cacheKey] = cache;
  }

  /// Догружает недостающие/устаревшие дни в окне ±1 неделя от center.
  Future<void> _ensureWindow({
    required String id,
    required ScheduleType type,
    required DateTime center,
    bool swallowErrors = false,
  }) async {
    final weekStart = _weekStart(center);
    final windowStart = _addDays(weekStart, -7 * CachePolicy.preloadWeeks);
    final windowEnd = _addDays(weekStart, 6 + 7 * CachePolicy.preloadWeeks);
    final cacheKey = _cacheKey(id, type);

    try {
      await _locked(cacheKey, () async {
        final cache = await _loadCache(cacheKey);
        final now = DateTime.now();

        DateTime? firstNeeded;
        DateTime? lastNeeded;

        var day = windowStart;
        while (!day.isAfter(windowEnd)) {
          final fetchedAt = cache?.fetchedAt[_key(day)];
          final needsFetch =
              fetchedAt == null || now.difference(fetchedAt) >= CachePolicy.ttl;

          if (needsFetch) {
            firstNeeded ??= day;
            lastNeeded = day;
          }

          day = _addDays(day, 1);
        }

        if (firstNeeded == null || lastNeeded == null) return;

        await _fetchAndMergeLocked(
          id: id,
          type: type,
          cacheKey: cacheKey,
          start: firstNeeded,
          end: lastNeeded,
          current: cache,
        );
      });
    } catch (e, stack) {
      debugPrint(
        "Schedule ensure failed ($id, ${type.name}, $center): $e\n$stack",
      );
      if (!swallowErrors) rethrow;
    }
  }

  /// После блокирующей загрузки догружает ещё и сегодняшнюю неделю,
  /// если она не попала в окно вокруг просматриваемой даты.
  Future<void> _ensureTodayWindow({
    required String id,
    required ScheduleType type,
    required DateTime center,
  }) async {
    final today = _dayOnly(DateTime.now());
    if (_weeksBetween(center, today) <= 1) return;

    await _ensureWindow(id: id, type: type, center: today, swallowErrors: true);
  }

  Future<void> _fetchAndMergeLocked({
    required String id,
    required ScheduleType type,
    required String cacheKey,
    required DateTime start,
    required DateTime end,
    required ScheduleCache? current,
  }) async {
    debugPrint(
      "Fetch range: ${_key(start)} - ${_key(end)} "
      "(id=$id, type=${type.name})",
    );

    final lessons = await api.fetchLessons(
      id: id,
      start: start,
      end: end,
      type: type,
    );

    final byDay = <String, List<Lesson>>{};
    for (final lesson in lessons) {
      byDay.putIfAbsent(_key(lesson.date), () => []).add(lesson);
    }

    final now = DateTime.now();
    final newDays = Map<String, List<Lesson>>.from(
      current?.days ?? const <String, List<Lesson>>{},
    );
    final newFetchedAt = Map<String, DateTime>.from(
      current?.fetchedAt ?? const <String, DateTime>{},
    );

    final updatedDays = <String, List<Lesson>>{};
    final updatedFetchedAt = <String, DateTime>{};

    var day = _dayOnly(start);
    final last = _dayOnly(end);

    while (!day.isAfter(last)) {
      final key = _key(day);
      final dayLessons = byDay[key] ?? const <Lesson>[];

      newDays[key] = dayLessons;
      newFetchedAt[key] = now;

      updatedDays[key] = dayLessons;
      updatedFetchedAt[key] = now;

      day = _addDays(day, 1);
    }

    final cache = ScheduleCache(
      lastUpdated: now,
      days: newDays,
      fetchedAt: newFetchedAt,
    );

    await _persist(cacheKey, cache);

    if (!_updates.isClosed) {
      _updates.add(
        ScheduleUpdate(
          id: id,
          type: type,
          days: updatedDays,
          fetchedAt: updatedFetchedAt,
        ),
      );
    }
  }

  // ==================== Даты ====================

  DateTime _dayOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  DateTime _addDays(DateTime d, int days) =>
      DateTime(d.year, d.month, d.day + days);

  DateTime _weekStart(DateTime d) {
    final day = _dayOnly(d);
    return _addDays(day, -(day.weekday - 1));
  }

  /// Разница в неделях между понедельниками (0 — одна неделя,
  /// 1 — соседние и т.д.).
  int _weeksBetween(DateTime a, DateTime b) {
    final startA = _weekStart(a);
    final startB = _weekStart(b);
    final diff = DateTime.utc(
      startA.year,
      startA.month,
      startA.day,
    ).difference(DateTime.utc(startB.year, startB.month, startB.day)).inDays;
    return diff.abs() ~/ 7;
  }

  String _key(DateTime d) {
    final day = _dayOnly(d);
    final year = day.year.toString().padLeft(4, '0');
    final month = day.month.toString().padLeft(2, '0');
    final date = day.day.toString().padLeft(2, '0');
    return '$year-$month-$date';
  }
}
