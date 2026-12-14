import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:advanced_schedule/data/blacklist/categories.dart';
import 'package:advanced_schedule/data/blacklist/category_repository.dart';
import 'package:advanced_schedule/data/blacklist/category_transfer.dart';
import 'package:advanced_schedule/data/constants.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// Палитра для категорий. null — без цвета.
const List<int?> categoryColorPalette = [
  null,
  0xFFE53935,
  0xFFD81B60,
  0xFF8E24AA,
  0xFF5E35B1,
  0xFF3949AB,
  0xFF1E88E5,
  0xFF039BE5,
  0xFF00897B,
  0xFF43A047,
  0xFF7CB342,
  0xFFF9A825,
  0xFFFB8C00,
  0xFF6D4C41,
  0xFF546E7A,
];

class CategoriesPage extends StatefulWidget {
  final CategoryRepository categoryRepo;

  const CategoriesPage({super.key, required this.categoryRepo});

  @override
  State<CategoriesPage> createState() => _CategoriesPageState();
}

class _CategoriesPageState extends State<CategoriesPage> {
  List<Category> categories = [];
  Category? selectedCategory;
  List<CategoryRule> rules = [];

  bool _busy = false;

  @override
  void initState() {
    super.initState();
    loadCategories();
  }

  Future<void> loadCategories({String? selectId}) async {
    final loaded = await widget.categoryRepo.getAllCategories();
    if (!mounted) return;

    setState(() {
      categories = List<Category>.of(loaded);

      final wantedId = selectId ?? selectedCategory?.id;
      Category? wanted;
      for (final c in categories) {
        if (c.id == wantedId) {
          wanted = c;
          break;
        }
      }

      selectedCategory =
          wanted ?? (categories.isEmpty ? null : categories.first);
      rules = selectedCategory == null
          ? <CategoryRule>[]
          : widget.categoryRepo.getRules(selectedCategory!.id);
    });
  }

  Future<void> loadRules() async {
    final category = selectedCategory;
    if (category == null) return;
    if (!mounted) return;

    setState(() {
      rules = widget.categoryRepo.getRules(category.id);
    });
  }

  // ==================== Категории ====================

  Future<void> _createCategory() async {
    final result = await _showCategoryForm();
    if (result == null) return;

    try {
      final category = await widget.categoryRepo.addCategory(
        title: result.title,
        color: result.color,
      );
      await loadCategories(selectId: category.id);
    } catch (e) {
      _showSnack(_errorText(e), isError: true);
    }
  }

  Future<void> _editCategory(Category category) async {
    final result = await _showCategoryForm(category: category);
    if (result == null) return;

    try {
      await widget.categoryRepo.updateCategory(
        id: category.id,
        title: category.isProtected ? null : result.title,
        color: result.color,
        clearColor: result.color == null,
      );
      await loadCategories(selectId: category.id);
    } catch (e) {
      _showSnack(_errorText(e), isError: true);
    }
  }

  Future<void> _deleteCategory(Category category) async {
    if (category.isProtected) {
      _showSnack('Чёрный список удалить нельзя');
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Удалить «${category.title}»?'),
        content: Text(
          category.rules.isEmpty
              ? 'В категории нет правил.'
              : 'Правила категории (${category.rules.length}) тоже будут удалены. '
                    'Это действие необратимо.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      await widget.categoryRepo.removeCategory(category.id);
      await loadCategories();
    } catch (e) {
      _showSnack(_errorText(e), isError: true);
    }
  }

  Future<void> _moveCategory(int oldIndex, int newIndex) async {
    final list = List<Category>.of(categories);
    if (newIndex > oldIndex) newIndex--;
    final item = list.removeAt(oldIndex);
    list.insert(newIndex, item);

    setState(() => categories = list);
    await widget.categoryRepo.reorderCategories(list);
  }

  void _selectCategory(Category category) {
    setState(() {
      selectedCategory = category;
      rules = widget.categoryRepo.getRules(category.id);
    });

    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  // ==================== Форма категории ====================

  Future<_CategoryFormResult?> _showCategoryForm({Category? category}) async {
    final titleController = TextEditingController(text: category?.title ?? '');
    int? selectedColor = category?.color;
    var clearColor = false;

    final isProtected = category?.isProtected ?? false;

    final result = await showDialog<_CategoryFormResult>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final normalized = normalizeCategoryTitle(titleController.text);
            final titleEmpty = normalized.isEmpty;
            final duplicate =
                !isProtected &&
                categories.any(
                  (c) =>
                      c.id != category?.id &&
                      normalizeCategoryTitle(c.title) == normalized,
                );

            final canSave = isProtected || (!titleEmpty && !duplicate);

            return AlertDialog(
              title: Text(
                category == null
                    ? 'Новая категория'
                    : isProtected
                    ? 'Настройки чёрного списка'
                    : 'Редактировать категорию',
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: titleController,
                      autofocus: category == null,
                      enabled: !isProtected,
                      maxLength: 60,
                      decoration: InputDecoration(
                        labelText: 'Название',
                        hintText: 'Например, «Физкультура»',
                        errorText: duplicate
                            ? 'Такая категория уже есть'
                            : titleEmpty && !isProtected
                            ? 'Введите название'
                            : null,
                      ),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Цвет метки',
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.grey.shade700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final color in categoryColorPalette)
                          _ColorSwatch(
                            color: color == null ? null : Color(color),
                            selected: clearColor
                                ? color == null
                                : selectedColor == color,
                            onTap: () {
                              setDialogState(() {
                                if (color == null) {
                                  selectedColor = null;
                                  clearColor = true;
                                } else {
                                  selectedColor = color;
                                  clearColor = false;
                                }
                              });
                            },
                          ),
                      ],
                    ),
                    if (isProtected) ...[
                      const SizedBox(height: 12),
                      Text(
                        'Чёрный список — системная категория. Её нельзя '
                        'переименовать или удалить, но цвет менять можно.',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Отмена'),
                ),
                FilledButton(
                  onPressed: canSave
                      ? () => Navigator.pop(
                          ctx,
                          _CategoryFormResult(
                            title: titleController.text.trim(),
                            color: selectedColor,
                          ),
                        )
                      : null,
                  child: const Text('Сохранить'),
                ),
              ],
            );
          },
        );
      },
    );

    titleController.dispose();
    return result;
  }

  // ==================== Экспорт / импорт ====================

  Future<void> _exportFile() async {
    final json = CategoryTransfer.encode(categories);

    try {
      final dir = await getTemporaryDirectory();
      final stamp = DateTime.now()
          .toUtc()
          .toIso8601String()
          .replaceAll(':', '-')
          .split('.')
          .first;
      final file = File('${dir.path}/schedule_categories_$stamp.json');
      await file.writeAsString(json);

      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'application/json')],
          subject: 'Правила фильтров расписания',
          text: 'Категории и правила из приложения «Расписание».',
        ),
      );
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: json));
      _showSnack('Не удалось поделиться файлом — JSON скопирован в буфер');
    }
  }

  Future<void> _exportClipboard() async {
    final json = CategoryTransfer.encode(categories);
    await Clipboard.setData(ClipboardData(text: json));
    _showSnack('Категории скопированы в буфер обмена');
  }

  Future<void> _importFile() async {
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['json', 'txt'],
        withData: true,
      );

      if (result == null || result.files.isEmpty) return;

      final picked = result.files.single;
      String? source;

      if (picked.bytes != null) {
        source = utf8.decode(picked.bytes!, allowMalformed: true);
      } else if (picked.path != null) {
        source = await File(picked.path!).readAsString();
      }

      if (source == null) {
        _showSnack('Не удалось прочитать файл', isError: true);
        return;
      }

      await _importSource(source);
    } catch (e) {
      _showSnack('Ошибка чтения файла: ${_errorText(e)}', isError: true);
    }
  }

  Future<void> _importClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final source = data?.text;

    if (source == null || source.trim().isEmpty) {
      _showSnack('В буфере обмена нет текста', isError: true);
      return;
    }

    await _importSource(source);
  }

  Future<void> _importSource(String source) async {
    if (_busy) return;

    List<Category> incoming;
    try {
      incoming = CategoryTransfer.decode(source);
    } catch (e) {
      _showSnack('Не удалось разобрать файл: ${_errorText(e)}', isError: true);
      return;
    }

    if (incoming.isEmpty) {
      _showSnack('В файле нет категорий');
      return;
    }

    final current = await widget.categoryRepo.getAllCategories();
    if (!mounted) return;

    final plan = CategoryTransfer.buildPlan(
      existing: current,
      incoming: incoming,
    );

    final proceed = await _confirmImportPlan(plan);
    if (proceed != true) return;

    setState(() => _busy = true);

    try {
      final actions = <String, CategoryConflictAction>{};
      CategoryConflictAction? bulkAction;

      for (var i = 0; i < plan.conflicts.length; i++) {
        final conflict = plan.conflicts[i];

        if (bulkAction != null) {
          actions[conflict.key] = bulkAction;
          continue;
        }

        final choice = await _askCategoryConflict(
          conflict,
          index: i + 1,
          total: plan.conflicts.length,
        );

        if (choice == null) return;

        actions[conflict.key] = choice.action;
        if (choice.applyToAll) bulkAction = choice.action;
      }

      final displayChoices = <String, bool>{};
      bool? bulkDisplay;

      for (final conflict in plan.conflicts) {
        if (actions[conflict.key] != CategoryConflictAction.merge) continue;

        for (final ruleConflict in conflict.ruleConflicts) {
          if (bulkDisplay != null) {
            displayChoices[ruleConflict.key] = bulkDisplay;
            continue;
          }

          final choice = await _askRuleConflict(ruleConflict);
          if (choice == null) return;

          displayChoices[ruleConflict.key] = choice.useImported;
          if (choice.applyToAll) bulkDisplay = choice.useImported;
        }
      }

      final summary = await widget.categoryRepo.applyImport(
        incoming: incoming,
        actions: actions,
        useImportedDisplay: displayChoices,
      );

      await loadCategories();
      _showSnack('Импорт завершён. ${summary.description}');
    } catch (e) {
      _showSnack('Импорт не удался: ${_errorText(e)}', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool?> _confirmImportPlan(CategoryImportPlan plan) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Импорт категорий'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('В файле правил: ${plan.incomingRuleCount}'),
            const SizedBox(height: 8),
            Text('Новых категорий: ${plan.newCategories.length}'),
            Text('Совпадают по названию: ${plan.conflicts.length}'),
            if (plan.conflicts.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                'Для совпадающих категорий можно объединить правила, '
                'заменить их содержимым файла или пропустить.',
                style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Продолжить'),
          ),
        ],
      ),
    );
  }

  Future<_CategoryConflictChoice?> _askCategoryConflict(
    CategoryImportConflict conflict, {
    required int index,
    required int total,
  }) {
    var applyToAll = false;

    return showDialog<_CategoryConflictChoice>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              title: Text('Категория «${conflict.title}» уже есть'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Конфликт $index из $total'),
                    const SizedBox(height: 12),
                    Text(
                      'В файле правил: ${conflict.incoming.rules.length}, '
                      'из них новых: ${conflict.newRulesCount}.',
                    ),
                    Text(
                      'Сейчас в категории: ${conflict.existing.rules.length}.',
                    ),
                    if (conflict.ruleConflicts.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        'Совпадающих правил с другим названием: '
                        '${conflict.ruleConflicts.length}.',
                      ),
                    ],
                    const SizedBox(height: 12),
                    Text(
                      '«Объединить» добавит только новые правила. '
                      '«Заменить» удалит текущие правила категории.',
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.grey.shade700,
                      ),
                    ),
                    if (total > 1) ...[
                      const SizedBox(height: 4),
                      CheckboxListTile(
                        value: applyToAll,
                        onChanged: (value) =>
                            setDialogState(() => applyToAll = value ?? false),
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        dense: true,
                        title: const Text('Так же для остальных конфликтов'),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Отмена'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(
                    ctx,
                    _CategoryConflictChoice(
                      CategoryConflictAction.skip,
                      applyToAll,
                    ),
                  ),
                  child: const Text('Пропустить'),
                ),
                OutlinedButton(
                  onPressed: () => Navigator.pop(
                    ctx,
                    _CategoryConflictChoice(
                      CategoryConflictAction.replace,
                      applyToAll,
                    ),
                  ),
                  child: const Text('Заменить'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(
                    ctx,
                    _CategoryConflictChoice(
                      CategoryConflictAction.merge,
                      applyToAll,
                    ),
                  ),
                  child: const Text('Объединить'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<_RuleConflictChoice?> _askRuleConflict(RuleValueConflict conflict) {
    var applyToAll = false;

    final fieldTitle =
        fieldMap[conflict.incoming.fieldId]?.title ?? conflict.incoming.fieldId;

    return showDialog<_RuleConflictChoice>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              title: const Text('Одинаковое правило — разные названия'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$fieldTitle: ${conflict.incoming.unique.value}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 12),
                    Text('Сейчас: ${conflict.existing.display.value}'),
                    Text('В файле: ${conflict.incoming.display.value}'),
                    const SizedBox(height: 8),
                    Text(
                      'Сам фильтр одинаковый, отличается только подпись. '
                      'Какую оставить?',
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.grey.shade700,
                      ),
                    ),
                    CheckboxListTile(
                      value: applyToAll,
                      onChanged: (value) =>
                          setDialogState(() => applyToAll = value ?? false),
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      dense: true,
                      title: const Text('Так же для всех таких правил'),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Отмена'),
                ),
                OutlinedButton(
                  onPressed: () => Navigator.pop(
                    ctx,
                    _RuleConflictChoice(
                      useImported: false,
                      applyToAll: applyToAll,
                    ),
                  ),
                  child: const Text('Оставить текущее'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(
                    ctx,
                    _RuleConflictChoice(
                      useImported: true,
                      applyToAll: applyToAll,
                    ),
                  ),
                  child: const Text('Взять из файла'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  // ==================== Мелочи ====================

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Theme.of(context).colorScheme.error : null,
      ),
    );
  }

  String _errorText(Object error) {
    final text = error.toString();
    return text
        .replaceFirst('Exception: ', '')
        .replaceFirst('Invalid argument(s): ', '')
        .replaceFirst('Bad state: ', '');
  }

  // ==================== UI ====================

  @override
  Widget build(BuildContext context) {
    final grouped = groupRulesByField(rules);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isMobile = constraints.maxWidth < 850;

        if (isMobile) {
          return _buildMobileLayout(grouped);
        } else {
          return _buildDesktopLayout(grouped);
        }
      },
    );
  }

  List<Widget> _buildAppBarActions() {
    return [
      IconButton(
        icon: const Icon(Icons.ios_share),
        tooltip: 'Поделиться категориями',
        onPressed: _exportFile,
      ),
      IconButton(
        icon: const Icon(Icons.file_download_outlined),
        tooltip: 'Импорт категорий',
        onPressed: _importFile,
      ),
      _buildOverflowMenu(),
    ];
  }

  Widget _buildOverflowMenu() {
    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_vert),
      onSelected: (value) {
        switch (value) {
          case 'add':
            _createCategory();
          case 'edit':
            final category = selectedCategory;
            if (category != null) _editCategory(category);
          case 'export_file':
            _exportFile();
          case 'export_clipboard':
            _exportClipboard();
          case 'import_file':
            _importFile();
          case 'import_clipboard':
            _importClipboard();
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'add', child: Text('Добавить категорию')),
        if (selectedCategory != null)
          const PopupMenuItem(value: 'edit', child: Text('Изменить категорию')),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: 'export_file',
          child: Text('Поделиться файлом'),
        ),
        const PopupMenuItem(
          value: 'export_clipboard',
          child: Text('Скопировать JSON'),
        ),
        const PopupMenuItem(
          value: 'import_file',
          child: Text('Импорт из файла…'),
        ),
        const PopupMenuItem(
          value: 'import_clipboard',
          child: Text('Импорт из буфера…'),
        ),
      ],
    );
  }

  // ================= MOBILE LAYOUT =================

  Widget _buildMobileLayout(Map<String, List<CategoryRule>> grouped) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          selectedCategory == null
              ? 'Категории'
              : displayCategoryTitle(selectedCategory!),
        ),
        leading: Builder(
          builder: (context) => IconButton(
            icon: const Icon(Icons.menu),
            onPressed: () => Scaffold.of(context).openDrawer(),
          ),
        ),
        actions: _buildAppBarActions(),
      ),
      drawer: _buildDrawer(),
      body: _content(grouped),
    );
  }

  // ================= DESKTOP LAYOUT =================

  Widget _buildDesktopLayout(Map<String, List<CategoryRule>> grouped) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Категории и правила'),
        actions: _buildAppBarActions(),
      ),
      body: Row(
        children: [
          _buildSidebar(),
          Expanded(child: _content(grouped)),
        ],
      ),
    );
  }

  // ================= DRAWER (mobile) =================

  Widget _buildDrawer() {
    return Drawer(
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 6),
              child: Row(
                children: [
                  const Text(
                    'Категории',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 18),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.add),
                    tooltip: 'Добавить категорию',
                    onPressed: _createCategory,
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(child: _buildCategoryList()),
          ],
        ),
      ),
    );
  }

  // ================= SIDEBAR (desktop) =================

  Widget _buildSidebar() {
    return Container(
      width: 260,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(
          right: BorderSide(
            color: Theme.of(context).dividerColor.withValues(alpha: 0.2),
          ),
        ),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
            child: Row(
              children: [
                const Text(
                  'Категории',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.add),
                  tooltip: 'Добавить категорию',
                  onPressed: _createCategory,
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(child: _buildCategoryList()),
        ],
      ),
    );
  }

  Widget _buildCategoryList() {
    return ReorderableListView.builder(
      buildDefaultDragHandles: false,
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: categories.length,
      onReorder: _moveCategory,
      itemBuilder: (context, index) {
        final category = categories[index];
        final selected = selectedCategory?.id == category.id;
        final color = category.color;

        return Material(
          key: ValueKey(category.id),
          color: selected
              ? Theme.of(
                  context,
                ).colorScheme.primaryContainer.withValues(alpha: 0.55)
              : Colors.transparent,
          child: InkWell(
            onTap: () => _selectCategory(category),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(
                children: [
                  ReorderableDragStartListener(
                    index: index,
                    child: Icon(
                      Icons.drag_indicator,
                      size: 18,
                      color: Colors.grey.withValues(alpha: 0.6),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _CategoryDot(color: color == null ? null : Color(color)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      displayCategoryTitle(category),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                  ),
                  if (category.rules.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Text(
                        '${category.rules.length}',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ),
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.more_vert, size: 18),
                    onSelected: (value) {
                      if (value == 'edit') {
                        _editCategory(category);
                      } else if (value == 'delete') {
                        _deleteCategory(category);
                      }
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: 'edit',
                        child: Text('Редактировать'),
                      ),
                      if (!category.isProtected)
                        const PopupMenuItem(
                          value: 'delete',
                          child: Text('Удалить'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // ================= CONTENT =================

  Widget _content(Map<String, List<CategoryRule>> grouped) {
    final category = selectedCategory;

    if (category == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Нет категорий'),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _createCategory,
              icon: const Icon(Icons.add),
              label: const Text('Создать категорию'),
            ),
          ],
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _CategoryHeader(
          category: category,
          onEdit: () => _editCategory(category),
        ),
        const SizedBox(height: 12),
        if (rules.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 40),
            child: Column(
              children: [
                Icon(
                  Icons.filter_alt_off,
                  size: 40,
                  color: Colors.grey.shade400,
                ),
                const SizedBox(height: 8),
                const Text('В этой категории нет правил'),
                const SizedBox(height: 4),
                Text(
                  'Правила добавляются со страницы занятия: откройте пару и '
                  'нажмите «+» рядом с нужным полем.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
                ),
              ],
            ),
          )
        else
          ...grouped.entries.map((entry) {
            final fieldKey = entry.key;
            final fieldRules = entry.value;
            final fieldTitle = fieldMap[fieldKey]?.title ?? fieldKey;

            return Card(
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              margin: const EdgeInsets.only(bottom: 12),
              child: ExpansionTile(
                initiallyExpanded: true,
                title: Text(
                  '$fieldTitle · ${fieldRules.length}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                children: fieldRules.map((rule) {
                  final subtitle = rule.unique.value == rule.display.value
                      ? rule.op.label
                      : '${rule.unique.value} · ${rule.op.label}';

                  return ListTile(
                    title: Text(
                      rule.display.value.isEmpty
                          ? rule.unique.value
                          : rule.display.value,
                    ),
                    subtitle: Text(subtitle),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      tooltip: 'Удалить правило',
                      onPressed: () async {
                        await widget.categoryRepo.removeRule(
                          categoryId: category.id,
                          ruleId: rule.id,
                        );
                        await loadRules();
                      },
                    ),
                  );
                }).toList(),
              ),
            );
          }),
      ],
    );
  }
}

class _CategoryHeader extends StatelessWidget {
  final Category category;
  final VoidCallback onEdit;

  const _CategoryHeader({required this.category, required this.onEdit});

  @override
  Widget build(BuildContext context) {
    final color = category.color;
    final rulesCount = category.rules.length;

    return Row(
      children: [
        _CategoryDot(color: color == null ? null : Color(color), size: 14),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            displayCategoryTitle(category),
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          ),
        ),
        Text(
          '$rulesCount ${_rulesWord(rulesCount)}',
          style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
        ),
        const SizedBox(width: 4),
        IconButton(
          icon: const Icon(Icons.edit_outlined, size: 20),
          tooltip: 'Изменить категорию',
          onPressed: onEdit,
        ),
      ],
    );
  }

  String _rulesWord(int count) {
    if (count % 10 == 1 && count % 100 != 11) return 'правило';
    if (count % 10 >= 2 &&
        count % 10 <= 4 &&
        (count % 100 < 10 || count % 100 >= 20)) {
      return 'правила';
    }
    return 'правил';
  }
}

class _CategoryDot extends StatelessWidget {
  final Color? color;
  final double size;

  const _CategoryDot({required this.color, this.size = 10});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color ?? Colors.transparent,
        border: Border.all(
          color: color == null
              ? Colors.grey.withValues(alpha: 0.5)
              : color!.withValues(alpha: 0.9),
          width: 1.5,
        ),
      ),
    );
  }
}

class _ColorSwatch extends StatelessWidget {
  final Color? color;
  final bool selected;
  final VoidCallback onTap;

  const _ColorSwatch({
    required this.color,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final effective = color ?? Theme.of(context).colorScheme.surface;

    return Tooltip(
      message: color == null ? 'Без цвета' : 'Цвет',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: effective,
            shape: BoxShape.circle,
            border: Border.all(
              color: selected
                  ? Theme.of(context).colorScheme.primary
                  : Colors.grey.withValues(alpha: 0.45),
              width: selected ? 2.5 : 1,
            ),
          ),
          child: color == null
              ? Icon(Icons.block, size: 16, color: Colors.grey.shade500)
              : selected
              ? const Icon(Icons.check, size: 18, color: Colors.white)
              : null,
        ),
      ),
    );
  }
}

class _CategoryFormResult {
  final String title;
  final int? color;

  const _CategoryFormResult({required this.title, required this.color});
}

class _CategoryConflictChoice {
  final CategoryConflictAction action;
  final bool applyToAll;

  const _CategoryConflictChoice(this.action, this.applyToAll);
}

class _RuleConflictChoice {
  final bool useImported;
  final bool applyToAll;

  const _RuleConflictChoice({
    required this.useImported,
    required this.applyToAll,
  });
}

Map<String, List<CategoryRule>> groupRulesByField(List<CategoryRule> rules) {
  final map = <String, List<CategoryRule>>{};
  for (final r in rules) {
    map.putIfAbsent(r.fieldId, () => []).add(r);
  }
  return map;
}
