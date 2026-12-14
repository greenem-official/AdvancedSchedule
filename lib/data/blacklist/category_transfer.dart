import 'dart:convert';

import 'package:advanced_schedule/data/blacklist/categories.dart';

/// Формат файла экспорта. Версию поднимаем, если меняется структура.
const String categoryTransferFormat = 'advanced_schedule_categories';
const int categoryTransferVersion = 1;

/// Что делать с категорией, которая уже есть у пользователя.
enum CategoryConflictAction { merge, replace, skip }

/// Результат применения импорта.
class CategoryImportSummary {
  final int added;
  final int merged;
  final int replaced;
  final int skipped;

  const CategoryImportSummary({
    required this.added,
    required this.merged,
    required this.replaced,
    required this.skipped,
  });

  int get totalChanged => added + merged + replaced;

  String get description {
    final parts = <String>[
      if (added > 0) 'добавлено: $added',
      if (merged > 0) 'объединено: $merged',
      if (replaced > 0) 'заменено: $replaced',
      if (skipped > 0) 'пропущено: $skipped',
    ];
    return parts.isEmpty ? 'Ничего не изменилось' : parts.join(', ');
  }
}

/// Совпадение категорий из файла и уже существующей категории.
class CategoryImportConflict {
  final Category existing;
  final Category incoming;

  const CategoryImportConflict({
    required this.existing,
    required this.incoming,
  });

  String get title => incoming.title;

  String get key => normalizeCategoryTitle(incoming.title);

  /// Правила из файла, которых ещё нет в текущей категории.
  List<CategoryRule> get newRules {
    return incoming.rules
        .where(
          (incomingRule) => !existing.rules.any(
            (localRule) =>
                CategoryTransfer.ruleKey(localRule) ==
                CategoryTransfer.ruleKey(incomingRule),
          ),
        )
        .toList();
  }

  int get newRulesCount => newRules.length;

  int get duplicateRulesCount => incoming.rules.length - newRulesCount;

  /// Одинаковые по смыслу правила, у которых отличается отображаемое название.
  List<RuleValueConflict> get ruleConflicts {
    final result = <RuleValueConflict>[];

    for (final incomingRule in incoming.rules) {
      for (final localRule in existing.rules) {
        if (CategoryTransfer.ruleKey(localRule) !=
            CategoryTransfer.ruleKey(incomingRule)) {
          continue;
        }
        if (localRule.display.value == incomingRule.display.value) continue;

        result.add(
          RuleValueConflict(
            categoryTitle: incoming.title,
            existing: localRule,
            incoming: incomingRule,
          ),
        );
        break;
      }
    }

    return result;
  }
}

/// Одно правило, которое есть в обеих категориях, но с разными названиями.
class RuleValueConflict {
  final String categoryTitle;
  final CategoryRule existing;
  final CategoryRule incoming;

  const RuleValueConflict({
    required this.categoryTitle,
    required this.existing,
    required this.incoming,
  });

  String get key => CategoryTransfer.ruleConflictKey(
    categoryTitle,
    CategoryTransfer.ruleKey(incoming),
  );
}

/// План импорта: что добавится, а что конфликтует.
class CategoryImportPlan {
  final List<Category> newCategories;
  final List<CategoryImportConflict> conflicts;

  const CategoryImportPlan({
    required this.newCategories,
    required this.conflicts,
  });

  bool get isEmpty => newCategories.isEmpty && conflicts.isEmpty;

  int get incomingRuleCount =>
      newCategories.fold<int>(0, (sum, c) => sum + c.rules.length) +
      conflicts.fold<int>(0, (sum, c) => sum + c.incoming.rules.length);
}

/// Экспорт и импорт категорий с правилами.
///
/// Идентификаторы категорий и правил при экспорте не сохраняются: на другом
/// устройстве они всё равно другие. Категории сопоставляются по названию,
/// поэтому импорт не создаёт дубликаты.
class CategoryTransfer {
  /// Ключ правила, определяющий его смысл (без отображаемого названия).
  static String ruleKey(CategoryRule rule) {
    return '${rule.fieldId}\u0000${rule.op.name}'
        '\u0000${rule.unique.path}\u0000${rule.unique.value}';
  }

  /// Ключ конфликта отображаемых названий для конкретной категории.
  static String ruleConflictKey(String categoryTitle, String key) {
    return '${normalizeCategoryTitle(categoryTitle)}\u0000$key';
  }

  static String encode(List<Category> categories, {DateTime? exportedAt}) {
    final payload = <String, dynamic>{
      'format': categoryTransferFormat,
      'version': categoryTransferVersion,
      'exportedAt': (exportedAt ?? DateTime.now()).toUtc().toIso8601String(),
      'categories': [
        for (final category in categories)
          {
            'title': category.title,
            if (category.color != null) 'color': category.color,
            'rules': [
              for (final rule in category.rules)
                {
                  'fieldId': rule.fieldId,
                  'op': rule.op.name,
                  'unique': rule.unique.toJson(),
                  'display': rule.display.toJson(),
                  'createdAt': rule.createdAt.toIso8601String(),
                },
            ],
          },
      ],
    };

    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  /// Читает файл экспорта. Также понимает «сырой» список категорий.
  static List<Category> decode(String source) {
    dynamic data;

    try {
      data = jsonDecode(source);
    } catch (_) {
      throw const FormatException('Это не JSON-файл с категориями');
    }

    if (data is Map) {
      final format = data['format'];
      if (format != null && format != categoryTransferFormat) {
        throw const FormatException('Неизвестный формат файла');
      }

      final version = data['version'];
      if (version is int && version > categoryTransferVersion) {
        throw const FormatException(
          'Файл создан более новой версией приложения',
        );
      }

      data = data['categories'];
    }

    if (data is! List) {
      throw const FormatException('В файле нет списка категорий');
    }

    final byTitle = <String, Category>{};

    for (final item in data) {
      if (item is! Map) {
        throw const FormatException('Повреждённая запись категории');
      }

      final title = (item['title'] as String?)?.trim() ?? '';
      if (title.isEmpty) continue;

      final color = item['color'];
      final rules = <CategoryRule>[];
      final rawRules = item['rules'];

      if (rawRules is List) {
        for (final rawRule in rawRules) {
          if (rawRule is! Map) continue;
          rules.add(_ruleFromJson(rawRule));
        }
      }

      final incoming = Category(
        id: '',
        title: title,
        color: color is int ? color : null,
        rules: rules,
      );

      final key = normalizeCategoryTitle(title);
      final already = byTitle[key];

      if (already == null) {
        byTitle[key] = incoming;
      } else {
        // Одинаковые названия внутри одного файла склеиваем.
        byTitle[key] = mergeCategory(
          existing: already,
          incoming: incoming,
          newId: () => '',
          prefersImportedDisplay: (_) => false,
        );
      }
    }

    return byTitle.values.toList();
  }

  static CategoryRule _ruleFromJson(Map raw) {
    final fieldId = raw['fieldId'];
    if (fieldId is! String || fieldId.isEmpty) {
      throw const FormatException('У правила не указано поле');
    }

    final opName = raw['op'];
    final op = CategoryOp.values
        .where((candidate) => candidate.name == opName)
        .toList();
    if (op.isEmpty) {
      throw FormatException('Неизвестный оператор правила: $opName');
    }

    final unique = _entryFromJson(raw['unique'], 'уникальное значение');
    final display = _entryFromJson(raw['display'], 'отображаемое значение');
    final createdAt = DateTime.tryParse(raw['createdAt']?.toString() ?? '');

    return CategoryRule(
      id: '',
      fieldId: fieldId,
      op: op.first,
      unique: unique,
      display: display,
      createdAt: createdAt ?? DateTime.now(),
    );
  }

  static JsonEntry _entryFromJson(dynamic raw, String what) {
    if (raw is! Map) {
      throw FormatException('У правила нет поля «$what»');
    }

    final path = raw['path']?.toString() ?? '';
    final value = raw['value']?.toString() ?? '';

    if (path.isEmpty) {
      throw FormatException('У поля «$what» нет пути');
    }

    return JsonEntry(path: path, value: value);
  }

  /// Сопоставляет категории из файла с текущими.
  static CategoryImportPlan buildPlan({
    required List<Category> existing,
    required List<Category> incoming,
  }) {
    final existingByTitle = <String, Category>{
      for (final category in existing)
        normalizeCategoryTitle(category.title): category,
    };

    final newCategories = <Category>[];
    final conflicts = <CategoryImportConflict>[];

    for (final category in incoming) {
      final current = existingByTitle[normalizeCategoryTitle(category.title)];

      if (current == null) {
        newCategories.add(category);
      } else {
        conflicts.add(
          CategoryImportConflict(existing: current, incoming: category),
        );
      }
    }

    return CategoryImportPlan(
      newCategories: newCategories,
      conflicts: conflicts,
    );
  }

  /// Объединяет категории: добавляет только новые правила, сохраняя id
  /// существующей категории. Дубликаты по смыслу не добавляются.
  static Category mergeCategory({
    required Category existing,
    required Category incoming,
    required String Function() newId,
    required bool Function(CategoryRule rule) prefersImportedDisplay,
  }) {
    final rules = List<CategoryRule>.of(existing.rules);

    for (final incomingRule in incoming.rules) {
      final index = rules.indexWhere(
        (localRule) => ruleKey(localRule) == ruleKey(incomingRule),
      );

      if (index < 0) {
        rules.add(
          incomingRule.copyWith(id: newId(), createdAt: incomingRule.createdAt),
        );
        continue;
      }

      if (prefersImportedDisplay(incomingRule) &&
          rules[index].display.value != incomingRule.display.value) {
        rules[index] = rules[index].copyWith(display: incomingRule.display);
      }
    }

    return Category(
      id: existing.id,
      title: existing.title,
      color: existing.color ?? incoming.color,
      rules: rules,
    );
  }

  /// Заменяет содержимое существующей категории данными из файла.
  static Category replaceCategory({
    required Category existing,
    required Category incoming,
    required String Function() newId,
  }) {
    return Category(
      id: existing.id,
      title: incoming.title.trim(),
      color: incoming.color,
      rules: [
        for (final rule in incoming.rules)
          rule.copyWith(id: newId(), createdAt: rule.createdAt),
      ],
    );
  }

  /// Убирает из импортируемых категорий те, что пользователь решил пропустить,
  /// и возвращает итоговый список для сохранения.
  static List<Category> applyPlan({
    required List<Category> existing,
    required CategoryImportPlan plan,
    required Map<String, CategoryConflictAction> actions,
    required String Function() newId,
    required bool Function(CategoryRule rule) prefersImportedDisplay,
  }) {
    final result = <Category>[];
    final conflictsByKey = {for (final c in plan.conflicts) c.key: c};
    final handledKeys = <String>{};

    for (final category in existing) {
      final key = normalizeCategoryTitle(category.title);
      final conflict = conflictsByKey[key];

      // Дубликаты названий (если они есть) не трогаем повторно.
      if (conflict == null || !handledKeys.add(key)) {
        result.add(category);
        continue;
      }

      switch (actions[key] ?? CategoryConflictAction.skip) {
        case CategoryConflictAction.merge:
          result.add(
            mergeCategory(
              existing: category,
              incoming: conflict.incoming,
              newId: newId,
              prefersImportedDisplay: prefersImportedDisplay,
            ),
          );
        case CategoryConflictAction.replace:
          result.add(
            replaceCategory(
              existing: category,
              incoming: conflict.incoming,
              newId: newId,
            ),
          );
        case CategoryConflictAction.skip:
          result.add(category);
      }
    }

    for (final category in plan.newCategories) {
      result.add(
        replaceCategory(
          existing: Category(
            id: newId(),
            title: category.title,
            rules: const [],
          ),
          incoming: category,
          newId: newId,
        ),
      );
    }

    return result;
  }
}
