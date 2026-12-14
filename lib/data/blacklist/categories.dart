enum CategoryOp { equals, contains, regex }

extension CategoryOpLabel on CategoryOp {
  String get label {
    switch (this) {
      case CategoryOp.equals:
        return 'равно';
      case CategoryOp.contains:
        return 'содержит';
      case CategoryOp.regex:
        return 'регулярное выражение';
    }
  }
}

const String blacklistCategoryTitle = 'blacklist';

/// Нормализованное имя категории для поиска совпадений при импорте.
String normalizeCategoryTitle(String title) => title.trim().toLowerCase();

/// Отображаемое имя категории.
String displayCategoryTitle(Category category) =>
    category.isProtected ? 'Чёрный список' : category.title;

class FieldDef {
  final String id; // "discipline", "teacher", "room"
  final String uniquePath; // "discipline.name"
  final String displayPath; // "discipline.name" или другое
  final String title; // "Дисциплина"

  const FieldDef({
    required this.id,
    required this.uniquePath,
    required this.displayPath,
    required this.title,
  });
}

class Category {
  final String id; // system id: "blacklist", "favorites", "hidden", etc
  final String title; // отображаемое имя (локализуешь в UI)
  final List<CategoryRule> rules;

  /// Цвет категории в ARGB. null — использовать цвет по умолчанию.
  final int? color;

  Category({
    required this.id,
    required this.title,
    required this.rules,
    this.color,
  });

  bool get isProtected => title.trim().toLowerCase() == blacklistCategoryTitle;

  Category copyWith({
    String? id,
    String? title,
    List<CategoryRule>? rules,
    int? color,
    bool clearColor = false,
  }) {
    return Category(
      id: id ?? this.id,
      title: title ?? this.title,
      rules: rules ?? this.rules,
      color: clearColor ? null : (color ?? this.color),
    );
  }

  factory Category.fromJson(Map<String, dynamic> json) => Category(
    id: json['id'] as String,
    title: json['title'] as String,
    color: json['color'] is int ? json['color'] as int : null,
    rules: (json['rules'] as List)
        .map((e) => CategoryRule.fromJson(e as Map<String, dynamic>))
        .toList(),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    if (color != null) 'color': color,
    'rules': rules.map((e) => e.toJson()).toList(),
  };
}

class JsonEntry {
  final String path;
  final String value;

  const JsonEntry({required this.path, required this.value});

  factory JsonEntry.fromJson(Map<String, dynamic> json) =>
      JsonEntry(path: json['path'] as String, value: json['value'] as String);

  Map<String, dynamic> toJson() => {'path': path, 'value': value};
}

class CategoryRule {
  final String id;
  final String fieldId;
  final CategoryOp op;
  final JsonEntry unique; // уникальное значение
  final JsonEntry display; // отображаемое значение
  final DateTime createdAt;

  CategoryRule({
    required this.id,
    required this.fieldId,
    required this.op,
    required this.unique,
    required this.display,
    required this.createdAt,
  });

  CategoryRule copyWith({
    String? id,
    String? fieldId,
    CategoryOp? op,
    JsonEntry? unique,
    JsonEntry? display,
    DateTime? createdAt,
  }) {
    return CategoryRule(
      id: id ?? this.id,
      fieldId: fieldId ?? this.fieldId,
      op: op ?? this.op,
      unique: unique ?? this.unique,
      display: display ?? this.display,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  factory CategoryRule.fromJson(Map<String, dynamic> json) => CategoryRule(
    id: json['id'] as String,
    fieldId: json['fieldId'] as String,
    op: CategoryOp.values.firstWhere((e) => e.name == json['op']),
    unique: JsonEntry.fromJson(json['unique'] as Map<String, dynamic>),
    display: JsonEntry.fromJson(json['display'] as Map<String, dynamic>),
    createdAt: DateTime.parse(json['createdAt'] as String),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'fieldId': fieldId,
    'op': op.name,
    'unique': unique.toJson(),
    'display': display.toJson(),
    'createdAt': createdAt.toIso8601String(),
  };
}
