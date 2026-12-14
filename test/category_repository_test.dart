import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:advanced_schedule/data/blacklist/categories.dart';
import 'package:advanced_schedule/data/blacklist/category_repository.dart';
import 'package:advanced_schedule/data/blacklist/category_storage.dart';
import 'package:advanced_schedule/data/blacklist/category_transfer.dart';

class _MemoryCategoryStorage extends CategoryStorage {
  List<Category> data = [];

  @override
  Future<List<Category>> load() async {
    return data.map((c) => Category.fromJson(c.toJson())).toList();
  }

  @override
  Future<void> save(List<Category> categories) async {
    data = categories.map((c) => Category.fromJson(c.toJson())).toList();
  }
}

Category _category({
  required String id,
  required String title,
  int? color,
  List<CategoryRule> rules = const [],
}) {
  return Category(id: id, title: title, color: color, rules: List.of(rules));
}

CategoryRule _rule({
  required String id,
  required String value,
  String? display,
  CategoryOp op = CategoryOp.equals,
}) {
  return CategoryRule(
    id: id,
    fieldId: 'discipline',
    op: op,
    unique: JsonEntry(path: 'disciplineOid', value: value),
    display: JsonEntry(path: 'discipline', value: display ?? value),
    createdAt: DateTime(2026, 1, 1),
  );
}

void main() {
  test(
    'импорт объединяет правила, добавляет новые категории и сохраняет',
    () async {
      final storage = _MemoryCategoryStorage()
        ..data = [
          _category(
            id: 'sport-id',
            title: 'Спорт',
            rules: [_rule(id: 'local-rule', value: '1', display: 'Местное')],
          ),
          _category(id: 'blacklist-id', title: 'blacklist'),
        ];

      final repo = CategoryRepository(storage: storage);

      final summary = await repo.applyImport(
        incoming: [
          _category(
            id: '',
            title: 'спорт',
            color: 0xFF43A047,
            rules: [
              _rule(id: '', value: '1', display: 'Из файла'),
              _rule(id: '', value: '2', display: 'Второе'),
            ],
          ),
          _category(
            id: '',
            title: 'Наука',
            color: 0xFF1E88E5,
            rules: [_rule(id: '', value: '3')],
          ),
        ],
        actions: {'спорт': CategoryConflictAction.merge},
      );

      expect(summary.added, 1);
      expect(summary.merged, 1);
      expect(summary.replaced, 0);

      final categories = await repo.getAllCategories();
      final sport = categories.firstWhere((c) => c.title == 'Спорт');

      expect(sport.id, 'sport-id');
      expect(sport.color, 0xFF43A047);
      expect(sport.rules, hasLength(2));
      expect(sport.rules.first.display.value, 'Местное');
      expect(sport.rules.last.unique.value, '2');
      expect(sport.rules.last.id, isNot(''));

      final science = categories.firstWhere((c) => c.title == 'Наука');
      expect(science.color, 0xFF1E88E5);
      expect(science.rules, hasLength(1));

      // Данные ушли в хранилище, а не остались только в памяти.
      expect(storage.data.any((c) => c.title == 'Наука'), isTrue);
      final storedSport = storage.data.firstWhere((c) => c.title == 'Спорт');
      expect(storedSport.rules, hasLength(2));

      repo.dispose();
    },
  );

  test('импорт умеет брать название из файла для совпавшего правила', () async {
    final storage = _MemoryCategoryStorage()
      ..data = [
        _category(
          id: 'sport-id',
          title: 'Спорт',
          rules: [_rule(id: 'local', value: '1', display: 'Старое')],
        ),
      ];

    final repo = CategoryRepository(storage: storage);

    await repo.applyImport(
      incoming: [
        _category(
          id: '',
          title: 'Спорт',
          rules: [_rule(id: '', value: '1', display: 'Новое')],
        ),
      ],
      actions: {'спорт': CategoryConflictAction.merge},
      useImportedDisplay: {
        CategoryTransfer.ruleConflictKey(
          'Спорт',
          CategoryTransfer.ruleKey(_rule(id: '', value: '1')),
        ): true,
      },
    );

    final sport = (await repo.getAllCategories()).single;
    expect(sport.rules.single.display.value, 'Новое');

    repo.dispose();
  });

  test('замена перезаписывает правила и меняет цвет', () async {
    final storage = _MemoryCategoryStorage()
      ..data = [
        _category(
          id: 'sport-id',
          title: 'Спорт',
          color: 0xFF111111,
          rules: [_rule(id: 'old', value: '1')],
        ),
      ];

    final repo = CategoryRepository(storage: storage);

    await repo.applyImport(
      incoming: [
        _category(
          id: '',
          title: 'Спорт',
          color: 0xFFE53935,
          rules: [_rule(id: '', value: '2')],
        ),
      ],
      actions: {'спорт': CategoryConflictAction.replace},
    );

    final sport = (await repo.getAllCategories()).single;
    expect(sport.id, 'sport-id');
    expect(sport.color, 0xFFE53935);
    expect(sport.rules, hasLength(1));
    expect(sport.rules.single.unique.value, '2');

    repo.dispose();
  });

  test('пропуск оставляет категорию без изменений', () async {
    final storage = _MemoryCategoryStorage()
      ..data = [
        _category(
          id: 'sport-id',
          title: 'Спорт',
          rules: [_rule(id: 'old', value: '1')],
        ),
      ];

    final repo = CategoryRepository(storage: storage);

    final summary = await repo.applyImport(
      incoming: [
        _category(
          id: '',
          title: 'Спорт',
          rules: [_rule(id: '', value: '2')],
        ),
      ],
      actions: {'спорт': CategoryConflictAction.skip},
    );

    expect(summary.skipped, 1);
    final sport = (await repo.getAllCategories()).single;
    expect(sport.rules, hasLength(1));
    expect(sport.rules.single.unique.value, '1');

    repo.dispose();
  });

  test('нельзя переименовать или удалить чёрный список', () async {
    final storage = _MemoryCategoryStorage()
      ..data = [_category(id: 'blacklist-id', title: 'blacklist')];

    final repo = CategoryRepository(storage: storage);

    await expectLater(
      repo.updateCategory(id: 'blacklist-id', title: 'Другое'),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      repo.removeCategory('blacklist-id'),
      throwsA(isA<StateError>()),
    );

    // Цвет менять можно.
    await repo.updateCategory(id: 'blacklist-id', color: 0xFFE53935);
    final blacklist = (await repo.getAllCategories()).single;
    expect(blacklist.color, 0xFFE53935);

    repo.dispose();
  });

  test('изменения категорий приходят подписчикам', () async {
    final storage = _MemoryCategoryStorage();
    final repo = CategoryRepository(storage: storage);

    final events = <void>[];
    final sub = repo.changes.listen(events.add);

    await repo.addCategory(title: 'Наука');
    await Future<void>.delayed(Duration.zero);

    expect(events, isNotEmpty);

    await sub.cancel();
    repo.dispose();
  });
}
