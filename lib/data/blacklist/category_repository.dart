import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:advanced_schedule/data/blacklist/categories.dart';
import 'package:advanced_schedule/data/blacklist/category_storage.dart';
import 'package:advanced_schedule/data/blacklist/category_transfer.dart';
import 'package:uuid/uuid.dart';

class CategoryRepository {
  final CategoryStorage storage;
  final _uuid = const Uuid();

  List<Category>? _cache;
  final Map<String, List<CategoryRule>> _index = {};
  final StreamController<void> _changes = StreamController<void>.broadcast();

  CategoryRepository({CategoryStorage? storage})
    : storage = storage ?? CategoryStorage();

  /// Уведомления об изменении категорий (для перерисовки расписания).
  Stream<void> get changes => _changes.stream;

  Future<List<Category>> getAllCategories() async {
    if (_cache == null) {
      _cache = await storage.load();
      _rebuildIndex();
    }
    return _cache!;
  }

  void _rebuildIndex() {
    _index.clear();

    final titles = <String>{};

    for (final c in _cache!) {
      final key = normalizeCategoryTitle(c.title);
      if (titles.contains(key)) {
        debugPrint("⚠ Duplicate category title detected: ${c.title}");
      }
      titles.add(key);

      _index[c.id] = c.rules;
    }
  }

  void _notifyChanged() {
    _rebuildIndex();
    if (!_changes.isClosed) _changes.add(null);
  }

  List<CategoryRule> getRules(String categoryId) {
    return _index[categoryId] ?? [];
  }

  Future<Category?> getCategoryByIdAsync(String id) async {
    final categories = await getAllCategories();
    try {
      return categories.firstWhere((c) => c.id == id);
    } catch (_) {
      return null;
    }
  }

  Future<Category?> getCategoryByTitleAsync(String title) async {
    final categories = await getAllCategories();
    final key = normalizeCategoryTitle(title);
    try {
      return categories.firstWhere(
        (c) => normalizeCategoryTitle(c.title) == key,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> addRule({
    required String categoryId,
    required String fieldId,
    required CategoryOp op,
    required JsonEntry unique,
    required JsonEntry display,
  }) async {
    final categories = await getAllCategories();

    final category = categories.firstWhere(
      (c) => c.id == categoryId,
      orElse: () {
        final c = Category(id: categoryId, title: categoryId, rules: []);
        categories.add(c);
        return c;
      },
    );

    final incomingKey = _ruleIdentity(fieldId, op, unique);
    final alreadyExists = category.rules.any(
      (r) => _ruleIdentity(r.fieldId, r.op, r.unique) == incomingKey,
    );

    if (!alreadyExists) {
      category.rules.add(
        CategoryRule(
          id: _uuid.v4(),
          fieldId: fieldId,
          op: op,
          unique: unique,
          display: display,
          createdAt: DateTime.now(),
        ),
      );
    }

    _notifyChanged();
    await storage.save(categories);
  }

  Future<void> removeRule({
    required String categoryId,
    required String ruleId,
  }) async {
    final categories = await getAllCategories();

    final category = categories.firstWhere(
      (c) => c.id == categoryId,
      orElse: () => throw Exception("Category not found: $categoryId"),
    );

    category.rules.removeWhere((r) => r.id == ruleId);

    _notifyChanged();
    await storage.save(categories);
  }

  Future<Category> addCategory({required String title, int? color}) async {
    final categories = await getAllCategories();

    final key = normalizeCategoryTitle(title);
    final existing = categories
        .where((c) => normalizeCategoryTitle(c.title) == key)
        .toList();
    if (existing.isNotEmpty) {
      return existing.first; // exists already
    }

    final c = Category(
      id: _uuid.v4(),
      title: title.trim(),
      color: color,
      rules: [],
    );

    categories.add(c);
    _notifyChanged();
    await storage.save(categories);

    return c;
  }

  /// Меняет название и/или цвет категории.
  ///
  /// Системную категорию (чёрный список) нельзя переименовать, но цвет
  /// менять можно.
  Future<void> updateCategory({
    required String id,
    String? title,
    int? color,
    bool clearColor = false,
  }) async {
    final categories = await getAllCategories();
    final index = categories.indexWhere((c) => c.id == id);

    if (index < 0) {
      throw StateError("Category not found: $id");
    }

    final current = categories[index];
    final newTitle = title?.trim();

    if (newTitle != null && newTitle.isEmpty) {
      throw ArgumentError("Название категории не может быть пустым");
    }

    if (current.isProtected &&
        newTitle != null &&
        normalizeCategoryTitle(newTitle) !=
            normalizeCategoryTitle(current.title)) {
      throw StateError("Системную категорию нельзя переименовать");
    }

    if (newTitle != null) {
      final key = normalizeCategoryTitle(newTitle);
      final duplicate = categories.any(
        (c) => c.id != id && normalizeCategoryTitle(c.title) == key,
      );
      if (duplicate) {
        throw ArgumentError("Категория с таким названием уже существует");
      }
    }

    categories[index] = current.copyWith(
      title: newTitle,
      color: color,
      clearColor: clearColor,
    );

    _notifyChanged();
    await storage.save(categories);
  }

  Future<void> removeCategory(String categoryId) async {
    final categories = await getAllCategories();

    final target = categories.where((c) => c.id == categoryId).toList();
    if (target.isNotEmpty && target.first.isProtected) {
      throw StateError("Системную категорию нельзя удалить");
    }

    categories.removeWhere((c) => c.id == categoryId);

    _notifyChanged();
    await storage.save(categories);
  }

  /// Сохраняет пользовательский порядок категорий.
  Future<void> reorderCategories(List<Category> ordered) async {
    final categories = await getAllCategories();
    final byId = {for (final c in categories) c.id: c};

    final result = <Category>[
      for (final c in ordered)
        if (byId.containsKey(c.id)) byId[c.id]!,
      for (final c in categories)
        if (!ordered.any((o) => o.id == c.id)) c,
    ];

    _cache = result;
    _notifyChanged();
    await storage.save(result);
  }

  /// Применяет разобранный импорт и сохраняет результат.
  Future<CategoryImportSummary> applyImport({
    required List<Category> incoming,
    required Map<String, CategoryConflictAction> actions,
    Map<String, bool> useImportedDisplay = const {},
  }) async {
    final categories = await getAllCategories();
    final plan = CategoryTransfer.buildPlan(
      existing: categories,
      incoming: incoming,
    );

    final result = CategoryTransfer.applyPlan(
      existing: categories,
      plan: plan,
      actions: actions,
      newId: _uuid.v4,
      prefersImportedDisplay: (rule) {
        for (final conflict in plan.conflicts) {
          if (!conflict.incoming.rules.contains(rule)) continue;

          final key = CategoryTransfer.ruleConflictKey(
            conflict.incoming.title,
            CategoryTransfer.ruleKey(rule),
          );
          return useImportedDisplay[key] ?? false;
        }
        return false;
      },
    );

    var merged = 0;
    var replaced = 0;
    var skipped = 0;

    for (final conflict in plan.conflicts) {
      switch (actions[conflict.key] ?? CategoryConflictAction.skip) {
        case CategoryConflictAction.merge:
          merged++;
        case CategoryConflictAction.replace:
          replaced++;
        case CategoryConflictAction.skip:
          skipped++;
      }
    }

    _cache = result;
    _notifyChanged();
    await storage.save(result);

    return CategoryImportSummary(
      added: plan.newCategories.length,
      merged: merged,
      replaced: replaced,
      skipped: skipped,
    );
  }

  void dispose() {
    _changes.close();
  }

  String _ruleIdentity(String fieldId, CategoryOp op, JsonEntry unique) {
    return '$fieldId\u0000${op.name}\u0000${unique.path}\u0000${unique.value}';
  }
}
