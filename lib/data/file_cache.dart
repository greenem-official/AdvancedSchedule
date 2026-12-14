// file_cache.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/cupertino.dart';
import 'package:advanced_schedule/models/cache.dart';
import 'package:path_provider/path_provider.dart';

class ScheduleStorage {
  // мьютекс для каждого файла
  final Map<String, Future<void>> _locks = {};

  Future<File> _file(String cacheKey) async {
    final dir = await getApplicationDocumentsDirectory();
    final folder = Directory('${dir.path}/AdvancedSchedule');
    if (!await folder.exists()) {
      await folder.create(recursive: true);
    }
    // Для групп имя остаётся прежним: schedule_group_<id>.json,
    // поэтому старый кеш продолжает читаться.
    return File('${folder.path}/schedule_$cacheKey.json');
  }

  /// Блокирует доступ к файлу на время операции
  Future<T> _withLock<T>(String cacheKey, Future<T> Function() action) async {
    // Ждём пока предыдущая операция с этим файлом завершится
    while (_locks.containsKey(cacheKey)) {
      await _locks[cacheKey];
    }

    final completer = Completer<void>();
    _locks[cacheKey] = completer.future;

    try {
      return await action();
    } finally {
      completer.complete();
      _locks.remove(cacheKey);
    }
  }

  Future<ScheduleCache?> load(String cacheKey) async {
    return _withLock(cacheKey, () async {
      try {
        final file = await _file(cacheKey);
        if (!await file.exists()) return null;

        final jsonStr = await file.readAsString();

        if (jsonStr.trim().isEmpty) {
          debugPrint("⚠️ Empty cache for $cacheKey, deleting...");
          try {
            await file.delete();
          } catch (_) {}
          return null;
        }

        try {
          final decoded = jsonDecode(jsonStr);

          if (decoded is! Map<String, dynamic>) {
            debugPrint("⚠️ Invalid cache format for $cacheKey");
            try {
              await file.delete();
            } catch (_) {}
            return null;
          }

          return ScheduleCache.fromJson(decoded);
        } on FormatException catch (e) {
          debugPrint("⚠️ Corrupted cache for $cacheKey: $e");
          try {
            await file.delete();
          } catch (_) {}
          return null;
        }
      } catch (e) {
        debugPrint("⚠️ Error loading cache for $cacheKey: $e");
        return null;
      }
    });
  }

  Future<void> save(String cacheKey, ScheduleCache cache) async {
    return _withLock(cacheKey, () async {
      try {
        final file = await _file(cacheKey);
        final jsonStr = jsonEncode(cache.toJson());

        // пишем напрямую, с flush
        await file.writeAsString(jsonStr, flush: true);

        debugPrint("💾 Cache saved: ${cache.days.length} days");
      } catch (e) {
        debugPrint("⚠️ Error saving cache: $e");
      }
    });
  }
}
