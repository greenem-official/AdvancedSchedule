import 'package:flutter_test/flutter_test.dart';
import 'package:advanced_schedule/api/api_client.dart';
import 'package:advanced_schedule/data/repository.dart';
import 'package:advanced_schedule/data/file_cache.dart';
import 'package:advanced_schedule/models/cache.dart';
import 'package:advanced_schedule/models/lesson.dart';

class FakeApi extends ScheduleApi {
  int calls = 0;
  DateTime? lastStart;
  DateTime? lastEnd;

  @override
  Future<List<Lesson>> fetchLessons({
    required String id,
    required DateTime start,
    required DateTime end,
    ScheduleType type = ScheduleType.group,
  }) async {
    calls++;
    lastStart = start;
    lastEnd = end;

    final result = <Lesson>[];
    var day = DateTime(start.year, start.month, start.day);
    final last = DateTime(end.year, end.month, end.day);

    while (!day.isAfter(last)) {
      // Пусть в воскресенье занятий не будет — проверим и пустые дни.
      if (day.weekday != DateTime.sunday) {
        result.add(
          Lesson(
            id: day.day,
            date: day,
            beginTime: DateTime(day.year, day.month, day.day, 10),
            endTime: DateTime(day.year, day.month, day.day, 11, 30),
            raw: {
              'discipline': 'Test',
              'auditorium': '101',
              'kindOfWorkOid': 132,
              'kindOfWork': 'Лекция',
            },
          ),
        );
      }
      day = DateTime(day.year, day.month, day.day + 1);
    }

    return result;
  }
}

class MemoryStorage extends ScheduleStorage {
  final Map<String, ScheduleCache> data = {};

  @override
  Future<ScheduleCache?> load(String cacheKey) async => data[cacheKey];

  @override
  Future<void> save(String cacheKey, ScheduleCache cache) async {
    data[cacheKey] = cache;
  }
}

void main() {
  const id = '42';
  const type = ScheduleType.group;

  test('первый показ грузит 3 недели одним запросом', () async {
    final api = FakeApi();
    final storage = MemoryStorage();
    final repo = ScheduleRepository(api: api, storage: storage);

    final snapshot = await repo.getDay(
      id: id,
      date: DateTime(2026, 12, 12),
      refresh: false,
      type: type,
    );

    expect(api.calls, 1);
    expect(api.lastStart, DateTime(2026, 11, 30));
    expect(api.lastEnd, DateTime(2026, 12, 20));
    expect(snapshot.lessons, isNotEmpty);

    await Future.delayed(const Duration(milliseconds: 20));
    await repo.dispose();
  });

  test('повторный показ дня из кеша не делает запрос', () async {
    final api = FakeApi();
    final storage = MemoryStorage();
    final repo = ScheduleRepository(api: api, storage: storage);

    await repo.getDay(
      id: id,
      date: DateTime(2026, 12, 12),
      refresh: false,
      type: type,
    );
    expect(api.calls, 1);

    final snapshot = await repo.getDay(
      id: id,
      date: DateTime(2026, 12, 11),
      refresh: false,
      type: type,
    );

    expect(snapshot.lessons, isNotEmpty);
    await Future.delayed(const Duration(milliseconds: 20));
    expect(api.calls, 1);

    await repo.dispose();
  });

  test('пустой день тоже считается загруженным', () async {
    final api = FakeApi();
    final storage = MemoryStorage();
    final repo = ScheduleRepository(api: api, storage: storage);

    // Воскресенье: FakeApi не возвращает занятий.
    final first = await repo.getDay(
      id: id,
      date: DateTime(2026, 12, 13),
      refresh: false,
      type: type,
    );
    expect(first.lessons, isEmpty);
    expect(api.calls, 1);

    final second = await repo.getDay(
      id: id,
      date: DateTime(2026, 12, 13),
      refresh: false,
      type: type,
    );
    expect(second.lessons, isEmpty);

    await Future.delayed(const Duration(milliseconds: 20));
    expect(api.calls, 1);

    await repo.dispose();
  });

  test('ручное обновление недели не теряет соседние дни', () async {
    final api = FakeApi();
    final storage = MemoryStorage();
    final repo = ScheduleRepository(api: api, storage: storage);

    await repo.getDay(
      id: id,
      date: DateTime(2026, 12, 12),
      refresh: false,
      type: type,
    );
    expect(api.calls, 1);

    await repo.refreshWeek(id: id, date: DateTime(2026, 12, 9), type: type);
    expect(api.calls, 2);

    final days = await repo.readDays(
      id: id,
      type: type,
      start: DateTime(2026, 11, 30),
      end: DateTime(2026, 12, 20),
    );

    // Дни до и после обновлённой недели остались в кеше.
    expect(days['2026-11-30']!.isLoaded, isTrue);
    expect(days['2026-12-20']!.isLoaded, isTrue);
    expect(days['2026-12-09']!.lessons, isNotEmpty);

    await repo.dispose();
  });

  test('устаревший кеш отдаётся сразу и обновляется в фоне', () async {
    final api = FakeApi();
    final storage = MemoryStorage();
    final firstRepo = ScheduleRepository(api: api, storage: storage);

    await firstRepo.getDay(
      id: id,
      date: DateTime(2026, 12, 12),
      refresh: false,
      type: type,
    );
    await firstRepo.dispose();

    // Имитируем перезапуск приложения и старый кеш.
    final cacheKey = storage.data.keys.first;
    final oldCache = storage.data[cacheKey]!;
    final oldTime = DateTime.now().subtract(const Duration(hours: 3));
    storage.data[cacheKey] = ScheduleCache(
      lastUpdated: oldTime,
      days: oldCache.days,
      fetchedAt: {for (final key in oldCache.fetchedAt.keys) key: oldTime},
    );

    final api2 = FakeApi();
    final repo = ScheduleRepository(api: api2, storage: storage);

    final snapshot = await repo.getDay(
      id: id,
      date: DateTime(2026, 12, 12),
      refresh: false,
      type: type,
    );

    // Данные из кеша доступны сразу.
    expect(snapshot.lessons, isNotEmpty);

    // А фоновая проверка обновила устаревший диапазон.
    await Future.delayed(const Duration(milliseconds: 50));
    expect(api2.calls, 1);

    await repo.dispose();
  });
}
