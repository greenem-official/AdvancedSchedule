import 'package:advanced_schedule/models/lesson.dart';

class ScheduleCache {
  final DateTime lastUpdated;

  /// Уроки по дням. Ключ — YYYY-MM-DD.
  /// День с пустым списком тоже хранится: это значит, что день уже загружали,
  /// и занятий в нём нет.
  final Map<String, List<Lesson>> days;

  /// Когда каждый день реально был получен с API.
  /// Нужен, чтобы обновлять только устаревшие дни, а не весь кеш.
  final Map<String, DateTime> fetchedAt;

  ScheduleCache({
    required this.lastUpdated,
    required this.days,
    Map<String, DateTime>? fetchedAt,
  }) : fetchedAt = fetchedAt ?? {};

  Map<String, dynamic> toJson() => {
    'meta': {
      'lastUpdated': lastUpdated.toIso8601String(),
      'fetchedAt': fetchedAt.map(
        (key, value) => MapEntry(key, value.toIso8601String()),
      ),
    },
    'days': days.map(
      (key, value) =>
          MapEntry(key, value.map((lesson) => lesson.toJson()).toList()),
    ),
  };

  factory ScheduleCache.fromJson(Map<String, dynamic> json) {
    final meta = json['meta'] is Map<String, dynamic>
        ? json['meta'] as Map<String, dynamic>
        : <String, dynamic>{};

    final lastUpdated =
        DateTime.tryParse(meta['lastUpdated']?.toString() ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0);

    final days = <String, List<Lesson>>{};
    final rawDays = json['days'];

    if (rawDays is Map<String, dynamic>) {
      for (final entry in rawDays.entries) {
        final rawList = entry.value;
        if (rawList is! List) continue;

        final parsed = <Lesson>[];
        for (final item in rawList) {
          if (item is Map) {
            parsed.add(Lesson.fromJson(Map<String, dynamic>.from(item)));
          }
        }
        days[entry.key] = parsed;
      }
    }

    final fetchedAt = <String, DateTime>{};
    final rawFetchedAt = meta['fetchedAt'];

    if (rawFetchedAt is Map<String, dynamic>) {
      for (final entry in rawFetchedAt.entries) {
        final parsed = DateTime.tryParse(entry.value?.toString() ?? '');
        if (parsed != null) {
          fetchedAt[entry.key] = parsed;
        }
      }
    }

    // Старый формат: время загрузки хранилось только одно на весь кеш.
    // Считаем, что все дни из него загружены тогда же.
    for (final key in days.keys) {
      fetchedAt.putIfAbsent(key, () => lastUpdated);
    }

    return ScheduleCache(
      lastUpdated: lastUpdated,
      days: days,
      fetchedAt: fetchedAt,
    );
  }
}
