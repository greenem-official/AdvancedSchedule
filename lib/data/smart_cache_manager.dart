import 'package:advanced_schedule/api/api_client.dart';
import 'package:advanced_schedule/data/repository.dart';

/// Тонкая обёртка над репозиторием. Вся логика кеша и предзагрузки
/// теперь живёт в [ScheduleRepository].
class SmartCacheManager {
  final ScheduleRepository repo;

  SmartCacheManager({required this.repo});

  Future<void> preloadIfNeeded({
    required String id,
    required DateTime center,
    int halfRange = 7,
    Duration minInterval = const Duration(minutes: 5),
    ScheduleType type = ScheduleType.group,
  }) {
    return repo.ensureAround(id: id, type: type, date: center);
  }
}
