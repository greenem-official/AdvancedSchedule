import 'package:flutter_test/flutter_test.dart';
import 'package:advanced_schedule/data/blacklist/categories.dart';
import 'package:advanced_schedule/data/blacklist/category_transfer.dart';

CategoryRule rule({
  required String id,
  String fieldId = 'discipline',
  CategoryOp op = CategoryOp.equals,
  String uniquePath = 'disciplineOid',
  required String uniqueValue,
  String displayPath = 'discipline',
  String? displayValue,
}) {
  return CategoryRule(
    id: id,
    fieldId: fieldId,
    op: op,
    unique: JsonEntry(path: uniquePath, value: uniqueValue),
    display: JsonEntry(path: displayPath, value: displayValue ?? uniqueValue),
    createdAt: DateTime(2026, 1, 1),
  );
}

Category category({
  required String id,
  required String title,
  int? color,
  List<CategoryRule> rules = const [],
}) {
  return Category(id: id, title: title, color: color, rules: List.of(rules));
}

void main() {
  test('экспорт и импорт сохраняют название, цвет и правила', () {
    final source = [
      category(
        id: 'local',
        title: 'Физкультура',
        color: 0xFF43A047,
        rules: [rule(id: 'r1', uniqueValue: '42', displayValue: 'Физкультура')],
      ),
    ];

    final json = CategoryTransfer.encode(source);
    final decoded = CategoryTransfer.decode(json);

    expect(decoded, hasLength(1));
    expect(decoded.first.title, 'Физкультура');
    expect(decoded.first.color, 0xFF43A047);
    expect(decoded.first.rules, hasLength(1));
    expect(decoded.first.rules.first.unique.value, '42');
    expect(decoded.first.rules.first.display.value, 'Физкультура');
  });

  test('конфликтом считается совпадение названия без учёта регистра', () {
    final existing = [category(id: 'a', title: 'Спорт')];
    final incoming = [category(id: '', title: '  спорт ')];

    final plan = CategoryTransfer.buildPlan(
      existing: existing,
      incoming: incoming,
    );

    expect(plan.newCategories, isEmpty);
    expect(plan.conflicts, hasLength(1));
    expect(plan.conflicts.first.key, 'спорт');
  });

  test('объединение добавляет только новые правила и сохраняет id', () {
    final existing = category(
      id: 'keep-me',
      title: 'Спорт',
      rules: [rule(id: 'local', uniqueValue: '1', displayValue: 'Старое имя')],
    );

    final incoming = category(
      id: '',
      title: 'Спорт',
      rules: [
        rule(id: '', uniqueValue: '1', displayValue: 'Новое имя'),
        rule(id: '', uniqueValue: '2', displayValue: 'Второе'),
      ],
    );

    final merged = CategoryTransfer.mergeCategory(
      existing: existing,
      incoming: incoming,
      newId: () => 'generated',
      prefersImportedDisplay: (_) => true,
    );

    expect(merged.id, 'keep-me');
    expect(merged.rules, hasLength(2));
    expect(merged.rules.first.display.value, 'Новое имя');
    expect(merged.rules.last.unique.value, '2');
    expect(merged.rules.last.id, 'generated');
  });

  test('по умолчанию при объединении остаётся местное название', () {
    final existing = category(
      id: 'a',
      title: 'Спорт',
      rules: [rule(id: 'local', uniqueValue: '1', displayValue: 'Местное')],
    );
    final incoming = category(
      id: '',
      title: 'Спорт',
      rules: [rule(id: '', uniqueValue: '1', displayValue: 'Из файла')],
    );

    final merged = CategoryTransfer.mergeCategory(
      existing: existing,
      incoming: incoming,
      newId: () => 'generated',
      prefersImportedDisplay: (_) => false,
    );

    expect(merged.rules, hasLength(1));
    expect(merged.rules.single.display.value, 'Местное');
  });

  test('правило с тем же смыслом и другим названием попадает в конфликты', () {
    final existing = category(
      id: 'a',
      title: 'Спорт',
      rules: [rule(id: 'local', uniqueValue: '1', displayValue: 'Местное')],
    );
    final incoming = category(
      id: '',
      title: 'Спорт',
      rules: [rule(id: '', uniqueValue: '1', displayValue: 'Из файла')],
    );

    final conflict = CategoryImportConflict(
      existing: existing,
      incoming: incoming,
    );

    expect(conflict.newRulesCount, 0);
    expect(conflict.ruleConflicts, hasLength(1));
    expect(conflict.ruleConflicts.first.existing.display.value, 'Местное');
    expect(conflict.ruleConflicts.first.incoming.display.value, 'Из файла');
  });

  test('разные операторы при одном значении не считаются конфликтом', () {
    final existing = category(
      id: 'a',
      title: 'Спорт',
      rules: [
        rule(
          id: 'local',
          op: CategoryOp.equals,
          uniqueValue: '1',
          displayValue: 'Равно',
        ),
      ],
    );
    final incoming = category(
      id: '',
      title: 'Спорт',
      rules: [
        rule(
          id: '',
          op: CategoryOp.contains,
          uniqueValue: '1',
          displayValue: 'Содержит',
        ),
      ],
    );

    final conflict = CategoryImportConflict(
      existing: existing,
      incoming: incoming,
    );

    expect(conflict.newRulesCount, 1);
    expect(conflict.ruleConflicts, isEmpty);
  });

  test('замена перезаписывает правила и цвет, оставляя id категории', () {
    final existing = category(
      id: 'keep-me',
      title: 'Спорт',
      color: 0xFF111111,
      rules: [rule(id: 'old', uniqueValue: '1')],
    );
    final incoming = category(
      id: '',
      title: 'Новое имя',
      color: 0xFF222222,
      rules: [rule(id: '', uniqueValue: '2')],
    );

    final replaced = CategoryTransfer.replaceCategory(
      existing: existing,
      incoming: incoming,
      newId: () => 'generated',
    );

    expect(replaced.id, 'keep-me');
    expect(replaced.title, 'Новое имя');
    expect(replaced.color, 0xFF222222);
    expect(replaced.rules, hasLength(1));
    expect(replaced.rules.single.unique.value, '2');
    expect(replaced.rules.single.id, 'generated');
  });

  test(
    'applyPlan выполняет выбранные действия и добавляет новые категории',
    () {
      final existing = [
        category(id: 'a', title: 'Спорт'),
        category(id: 'b', title: 'Музыка'),
      ];
      final incoming = [
        category(
          id: '',
          title: 'Спорт',
          rules: [rule(id: '', uniqueValue: '1')],
        ),
        category(
          id: '',
          title: 'Наука',
          rules: [rule(id: '', uniqueValue: '2')],
        ),
      ];

      final plan = CategoryTransfer.buildPlan(
        existing: existing,
        incoming: incoming,
      );

      var counter = 0;
      final result = CategoryTransfer.applyPlan(
        existing: existing,
        plan: plan,
        actions: {'спорт': CategoryConflictAction.merge},
        newId: () => 'id-${counter++}',
        prefersImportedDisplay: (_) => false,
      );

      expect(result, hasLength(3));
      final sport = result.firstWhere((c) => c.title == 'Спорт');
      expect(sport.rules, hasLength(1));
      expect(result.any((c) => c.title == 'Наука'), isTrue);
      expect(result.any((c) => c.title == 'Музыка'), isTrue);
    },
  );

  test('дубликаты названий внутри файла склеиваются', () {
    final source = [
      category(
        id: '',
        title: 'Спорт',
        rules: [rule(id: '', uniqueValue: '1')],
      ),
      category(
        id: '',
        title: 'спорт',
        rules: [rule(id: '', uniqueValue: '2')],
      ),
    ];

    final decoded = CategoryTransfer.decode(CategoryTransfer.encode(source));

    expect(decoded, hasLength(1));
    expect(decoded.single.rules, hasLength(2));
  });

  test('битый формат даёт понятную ошибку', () {
    expect(
      () => CategoryTransfer.decode('not json'),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => CategoryTransfer.decode('{"format": "other", "categories": []}'),
      throwsA(isA<FormatException>()),
    );
  });
}
