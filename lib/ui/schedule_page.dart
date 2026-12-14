import 'dart:async';

import 'package:flutter/material.dart';
import 'package:advanced_schedule/api/api_client.dart';
import 'package:advanced_schedule/data/blacklist/categories.dart';
import 'package:advanced_schedule/data/blacklist/category_engine.dart';
import 'package:advanced_schedule/data/blacklist/category_repository.dart';
import 'package:advanced_schedule/data/constants.dart';
import 'package:advanced_schedule/data/repository.dart';
import 'package:advanced_schedule/ui/lesson_details_page.dart';
import '../models/lesson.dart';

class SchedulePageContent extends StatefulWidget {
  final ScheduleRepository repo;
  final CategoryRepository categoryRepo;
  final String groupId; // передаём извне
  final String? title; // опциональный заголовок
  final bool showAppBar; // для встраивания без AppBar
  final ScheduleType scheduleType;

  const SchedulePageContent({
    super.key,
    required this.repo,
    required this.categoryRepo,
    required this.groupId,
    this.title,
    this.showAppBar = true,
    this.scheduleType = ScheduleType.group,
  });

  @override
  State<SchedulePageContent> createState() => _SchedulePageContentState();
}

class _SchedulePageContentState extends State<SchedulePageContent>
    with WidgetsBindingObserver {
  final categoryEngine = CategoryEngine();

  String get groupId => widget.groupId;

  DateTime selectedDate = dateOnly(DateTime.now());

  bool loading = false;
  String? error;

  List<Lesson> lessons = const <Lesson>[];
  List<Lesson> filteredLessons = const <Lesson>[];

  DateTime get weekStart => weekStartOf(selectedDate);

  List<DateTime> get weekDays => List.generate(7, (i) => addDays(weekStart, i));

  /// Счётчики для точек в верхней полоске дней.
  final Map<String, int> lessonsCountByDay = {};
  final Map<String, int> filteredLessonsCountByDay = {};

  /// Дни, данные которых уже есть в памяти.
  final Set<String> loadedDays = {};

  /// Дни, которые загружаются прямо сейчас (только foreground).
  final Set<String> loadingDays = {};

  /// Сырые и отфильтрованные уроки по дням, чтобы не ходить на диск/API
  /// при переключении дней и тоггле блэклиста.
  final Map<String, List<Lesson>> _dayLessons = {};
  final Map<String, List<Lesson>> _filteredDayLessons = {};
  final Map<String, DateTime> _dayFetchedAt = {};

  Category? _blacklistCategory;
  List<Category> _allCategories = const <Category>[];
  bool _categoriesLoaded = false;

  bool showBlacklisted = false;
  bool fabOpen = false;

  StreamSubscription<ScheduleUpdate>? _updatesSub;
  StreamSubscription<void>? _categorySub;
  Timer? _refreshTimer;
  bool _isResumed = true;

  /// Защита от поздних ответов: ответ применяется к экрану,
  /// только если пользователь всё ещё смотрит ту же неделю/день.
  int _viewGeneration = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _updatesSub = widget.repo.updates.listen(_onScheduleUpdate);
    _categorySub = widget.categoryRepo.changes.listen(
      (_) => _onCategoriesChanged(),
    );
    unawaited(_ensureCategories());

    // Если приложение остаётся открытым дольше TTL, обновляем данные сами.
    // Сама проверка дешёвая: сеть дёргается только для реально устаревших дней.
    _refreshTimer = Timer.periodic(const Duration(minutes: 15), (_) {
      if (!_isResumed || !mounted) return;
      _refreshAroundView();
    });

    _loadWeekView();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _isResumed = state == AppLifecycleState.resumed;

    if (state == AppLifecycleState.resumed) {
      _refreshAroundView();
    }
  }

  /// Не блокирует UI и не меняет выбранный день. Если данные свежие,
  /// репозиторий просто ничего не запросит.
  void _refreshAroundView() {
    unawaited(
      widget.repo.ensureAround(
        id: groupId,
        type: widget.scheduleType,
        date: selectedDate,
      ),
    );
  }

  @override
  void didUpdateWidget(SchedulePageContent oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.groupId != widget.groupId ||
        oldWidget.scheduleType != widget.scheduleType) {
      _viewGeneration++;

      _dayLessons.clear();
      _filteredDayLessons.clear();
      _dayFetchedAt.clear();
      lessonsCountByDay.clear();
      filteredLessonsCountByDay.clear();
      loadedDays.clear();
      loadingDays.clear();

      lessons = const <Lesson>[];
      filteredLessons = const <Lesson>[];
      error = null;
      loading = false;

      _loadWeekView();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _refreshTimer?.cancel();
    _updatesSub?.cancel();
    _categorySub?.cancel();
    super.dispose();
  }

  // ==================== Загрузка ====================

  bool _isCurrentView(int generation, String id, ScheduleType type) {
    return mounted &&
        generation == _viewGeneration &&
        id == widget.groupId &&
        type == widget.scheduleType;
  }

  void _onScheduleUpdate(ScheduleUpdate update) {
    if (!mounted) return;
    if (update.id != groupId || update.type != widget.scheduleType) return;

    unawaited(_applyDays(update.days, fetchedAt: update.fetchedAt));
  }

  /// Показывает кеш недели сразу, затем догружает выбранный день.
  Future<void> _loadWeekView() async {
    final generation = ++_viewGeneration;
    final id = groupId;
    final type = widget.scheduleType;
    final start = weekStartOf(selectedDate);
    final end = addDays(start, 6);

    try {
      final snapshots = await widget.repo.readDays(
        id: id,
        type: type,
        start: start,
        end: end,
      );

      if (!_isCurrentView(generation, id, type)) return;

      final cachedDays = <String, List<Lesson>>{
        for (final entry in snapshots.entries)
          if (entry.value.isLoaded) entry.key: entry.value.lessons,
      };
      final cachedAt = <String, DateTime>{
        for (final entry in snapshots.entries)
          if (entry.value.fetchedAt != null) entry.key: entry.value.fetchedAt!,
      };

      if (cachedDays.isNotEmpty) {
        await _applyDays(cachedDays, fetchedAt: cachedAt);
        if (!_isCurrentView(generation, id, type)) return;
      }
    } catch (e) {
      debugPrint("Cache read failed: $e");
    }

    await _loadSelectedDay(generation: generation);
  }

  Future<void> _loadSelectedDay({required int generation}) async {
    final id = groupId;
    final type = widget.scheduleType;
    final day = dateOnly(selectedDate);
    final key = keyOf(day);
    final hasCached = _dayLessons.containsKey(key);

    setState(() {
      error = null;
      loading = !hasCached;

      if (hasCached) {
        lessons = _dayLessons[key] ?? const <Lesson>[];
        filteredLessons = _filteredDayLessons[key] ?? const <Lesson>[];
        loadingDays.remove(key);
      } else {
        lessons = const <Lesson>[];
        filteredLessons = const <Lesson>[];
        loadingDays.add(key);
      }
    });

    try {
      final snapshot = await widget.repo.getDay(
        id: id,
        date: day,
        refresh: false,
        type: type,
      );

      if (!_isCurrentView(generation, id, type)) return;

      await _applyDays(
        {key: snapshot.lessons},
        fetchedAt: snapshot.fetchedAt == null
            ? null
            : {key: snapshot.fetchedAt!},
      );

      if (!_isCurrentView(generation, id, type)) return;

      setState(() {
        loading = false;
        loadingDays.remove(key);
      });
    } catch (e) {
      if (!mounted) return;

      final isCurrent = _isCurrentView(generation, id, type);

      setState(() {
        // Индикатор дня убираем в любом случае, даже если пользователь
        // уже ушёл на другой день — иначе он может зависнуть навсегда.
        loadingDays.remove(key);

        if (isCurrent) {
          loading = false;
          error = e.toString();
        }
      });
    }
  }

  /// Централизованно применяет полученные дни.
  ///
  /// Верхняя полоска обновляется всегда, а видимый список — только если
  /// среди обновлённых дней есть текущий отображаемый день.
  Future<void> _applyDays(
    Map<String, List<Lesson>> days, {
    Map<String, DateTime>? fetchedAt,
  }) async {
    if (days.isEmpty || !mounted) return;

    final id = groupId;
    final type = widget.scheduleType;

    // Не даём старому ответу затереть более свежие данные того же дня.
    final applicableDays = <String, List<Lesson>>{};
    for (final entry in days.entries) {
      final incoming = fetchedAt?[entry.key];
      final known = _dayFetchedAt[entry.key];

      if (incoming != null && known != null && incoming.isBefore(known)) {
        continue;
      }
      applicableDays[entry.key] = entry.value;
    }

    if (applicableDays.isEmpty) return;

    await _ensureCategories();

    if (!mounted || id != widget.groupId || type != widget.scheduleType) {
      return;
    }

    final filteredByDay = <String, List<Lesson>>{
      for (final entry in applicableDays.entries)
        entry.key: _filterLessons(entry.value),
    };

    final selectedKey = keyOf(selectedDate);

    setState(() {
      for (final entry in applicableDays.entries) {
        final key = entry.key;
        final dayLessons = entry.value;
        final filtered = filteredByDay[key] ?? const <Lesson>[];

        final known = fetchedAt?[key];
        if (known != null) {
          _dayFetchedAt[key] = known;
        }

        _dayLessons[key] = dayLessons;
        _filteredDayLessons[key] = filtered;
        loadedDays.add(key);
        loadingDays.remove(key);

        if (dayLessons.isEmpty) {
          lessonsCountByDay.remove(key);
        } else {
          lessonsCountByDay[key] = dayLessons.length;
        }

        if (filtered.isEmpty) {
          filteredLessonsCountByDay.remove(key);
        } else {
          filteredLessonsCountByDay[key] = filtered.length;
        }
      }

      final selected = applicableDays[selectedKey];
      if (selected != null) {
        lessons = selected;
        filteredLessons = filteredByDay[selectedKey] ?? const <Lesson>[];
        loading = false;
        loadingDays.remove(selectedKey);
      }
    });
  }

  /// Ручное обновление видимой недели. Один запрос, без изменения выбора.
  Future<void> refreshWeek() async {
    final generation = ++_viewGeneration;
    final id = groupId;
    final type = widget.scheduleType;
    final day = selectedDate;

    setState(() {
      loading = true;
      error = null;
    });

    try {
      await widget.repo.refreshWeek(id: id, date: day, type: type);

      if (!_isCurrentView(generation, id, type)) return;

      // Обновляем и видимый день, даже если стрим ещё не успел прийти.
      final snapshot = await widget.repo.getDay(
        id: id,
        date: day,
        refresh: false,
        type: type,
      );

      if (!_isCurrentView(generation, id, type)) return;

      await _applyDays(
        {keyOf(day): snapshot.lessons},
        fetchedAt: snapshot.fetchedAt == null
            ? null
            : {keyOf(day): snapshot.fetchedAt!},
      );
    } catch (e) {
      if (!_isCurrentView(generation, id, type)) return;
      setState(() => error = e.toString());
    } finally {
      if (_isCurrentView(generation, id, type)) {
        setState(() => loading = false);
      }
    }
  }

  // ==================== Навигация ====================

  void _selectDay(DateTime day) {
    final newDay = dateOnly(day);
    final weekChanged = !isSameWeek(newDay, selectedDate);

    setState(() {
      selectedDate = newDay;
      error = null;
      _applyImmediateDay(newDay);
    });

    if (weekChanged) {
      unawaited(_loadWeekView());
    } else {
      final generation = ++_viewGeneration;
      unawaited(_loadSelectedDay(generation: generation));
    }
  }

  /// Мгновенно показывает то, что уже есть в памяти, не дожидаясь сети.
  void _applyImmediateDay(DateTime day) {
    final key = keyOf(day);
    final cached = _dayLessons[key];

    lessons = cached ?? const <Lesson>[];
    filteredLessons = _filteredDayLessons[key] ?? const <Lesson>[];

    if (cached != null) {
      loading = false;
      loadingDays.remove(key);
    } else {
      loading = true;
      loadingDays.add(key);
    }
  }

  void changeDay(int offset) {
    _selectDay(addDays(selectedDate, offset));
  }

  void changeWeek(int offset) {
    _selectDay(addDays(selectedDate, offset * 7));
  }

  Future<void> pickDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );

    if (date != null) {
      _selectDay(date);
    }
  }

  // ==================== Фильтрация ====================

  Future<void> _ensureCategories() async {
    if (_categoriesLoaded) return;

    try {
      final categories = await widget.categoryRepo.getAllCategories();
      Category? blacklist;

      for (final category in categories) {
        if (category.isProtected) {
          blacklist = category;
          break;
        }
      }

      _allCategories = categories;
      _blacklistCategory = blacklist;
      _categoriesLoaded = true;
    } catch (e) {
      debugPrint("Categories load failed: $e");
    }
  }

  void _onCategoriesChanged() {
    _categoriesLoaded = false;
    unawaited(_reloadCategories());
  }

  /// Перечитывает категории и сразу перекрашивает/перефильтровывает уже
  /// загруженные дни, не дожидаясь перезагрузки расписания.
  Future<void> _reloadCategories() async {
    await _ensureCategories();
    if (!mounted) return;

    final days = Map<String, List<Lesson>>.of(_dayLessons);

    if (days.isEmpty) {
      setState(() {});
      return;
    }

    await _applyDays(days);
  }

  /// Цвета категорий, к которым относится занятие.
  ///
  /// Используются как тонкая полоска слева от карточки, чтобы не спорить
  /// с цветом типа занятия.
  List<Color> _categoryColorsFor(Lesson lesson) {
    final result = <Color>[];

    for (final category in _allCategories) {
      final value = category.color;
      if (value == null) continue;

      try {
        if (!categoryEngine.matchCategory(lesson.raw, category)) continue;
      } catch (_) {
        // Битое регулярное выражение в одном правиле не должно ломать список.
        continue;
      }

      final color = Color(value);
      if (!result.contains(color)) result.add(color);
    }

    return result;
  }

  /// Сколько пар текущего дня скрыто чёрным списком.
  int get _hiddenCountForSelectedDay {
    final key = keyOf(selectedDate);
    final total = lessonsCountByDay[key] ?? 0;
    final visible = filteredLessonsCountByDay[key] ?? 0;

    final hidden = total - visible;
    return hidden > 0 ? hidden : 0;
  }

  List<Lesson> _filterLessons(List<Lesson> lessons) {
    final category = _blacklistCategory;

    if (showBlacklisted || category == null || lessons.isEmpty) {
      return List<Lesson>.from(lessons);
    }

    return lessons
        .where((lesson) => !categoryEngine.matchCategory(lesson.raw, category))
        .toList();
  }

  void _toggleBlacklist() {
    setState(() {
      showBlacklisted = !showBlacklisted;
    });

    // Пересчитываем только текущую неделю и выбранный день.
    final keys = <String>{
      for (final day in weekDays) keyOf(day),
      keyOf(selectedDate),
    };

    final subset = <String, List<Lesson>>{
      for (final key in keys)
        if (_dayLessons.containsKey(key)) key: _dayLessons[key]!,
    };

    if (subset.isNotEmpty) {
      unawaited(_applyDays(subset));
    }
  }

  // ==================== Форматирование ====================

  String formatWeekRange(DateTime start) {
    final end = start.add(const Duration(days: 6));

    String monthName(int month) {
      const names = [
        '', // индекс 0
        'янв', 'фев', 'мар', 'апр', 'май', 'июн',
        'июл', 'авг', 'сен', 'окт', 'ноя', 'дек',
      ];
      return names[month];
    }

    if (start.month == end.month) {
      // один месяц
      return "${start.day}–${end.day} ${monthName(start.month)}";
    } else {
      // разные месяцы
      return "${start.day} ${monthName(start.month)} – ${end.day} ${monthName(end.month)}";
    }
  }

  String getLessonNumber(DateTime beginTime) {
    // эталонные времена начала пар
    final lessonTimes = [
      const Duration(hours: 8, minutes: 30),
      const Duration(hours: 10, minutes: 10),
      const Duration(hours: 11, minutes: 50),
      const Duration(hours: 14, minutes: 0),
      const Duration(hours: 15, minutes: 40),
      const Duration(hours: 17, minutes: 20),
      const Duration(hours: 18, minutes: 55),
      const Duration(hours: 20, minutes: 30),
    ];

    final t = Duration(hours: beginTime.hour, minutes: beginTime.minute);

    for (int i = 0; i < lessonTimes.length; i++) {
      if (t == lessonTimes[i]) return "$i";
      if (i > 0 && t > lessonTimes[i - 1] && t < lessonTimes[i]) {
        return "${i - 1}*"; // между предыдущей и текущей
      }
    }

    if (t < lessonTimes[0]) return "0*"; // до первой пары
    return "${lessonTimes.length - 1}*"; // после последней пары
  }

  // ==================== UI ====================

  @override
  Widget build(BuildContext context) {
    final hiddenToday = _hiddenCountForSelectedDay;

    return Scaffold(
      appBar: widget.showAppBar
          ? AppBar(
              title: Text(widget.title ?? "Расписание"),
              actions: [
                IconButton(
                  icon: const Icon(Icons.refresh),
                  tooltip: "Обновить неделю",
                  onPressed: loading ? null : refreshWeek,
                ),
                IconButton(
                  icon: const Icon(Icons.calendar_month),
                  onPressed: pickDate,
                ),
              ],
            )
          : null,

      // Оборачиваем body в Stack, чтобы индикатор загрузки не сдвигал layout.
      body: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onHorizontalDragEnd: (details) {
                if (details.primaryVelocity == null) return;

                if (details.primaryVelocity! > 100) {
                  // Свайп вправо - предыдущий день
                  changeDay(-1);
                } else if (details.primaryVelocity! < -100) {
                  // Свайп влево - следующий день
                  changeDay(1);
                }
              },
              child: Column(
                children: [
                  // ===== WEEK HEADER =====
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.chevron_left),
                          onPressed: () => changeWeek(-1),
                        ),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                formatWeekRange(weekStart),
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              SizedBox(
                                height: 14,
                                child: hiddenToday == 0
                                    ? const SizedBox.shrink()
                                    : Center(
                                        child: Tooltip(
                                          message: 'Показать скрытые занятия',
                                          child: InkWell(
                                            onTap: _toggleBlacklist,
                                            borderRadius: BorderRadius.circular(
                                              8,
                                            ),
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 6,
                                                  ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(
                                                    Icons
                                                        .visibility_off_outlined,
                                                    size: 11,
                                                    color: Colors.grey.shade600,
                                                  ),
                                                  const SizedBox(width: 3),
                                                  Text(
                                                    'скрыто: $hiddenToday',
                                                    style: TextStyle(
                                                      fontSize: 11,
                                                      color:
                                                          Colors.grey.shade600,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.chevron_right),
                          onPressed: () => changeWeek(1),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 6),

                  // ===== DAYS STRIP =====
                  buildWeekStrip(),

                  const SizedBox(height: 10),

                  // ===== ERROR =====
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        "Ошибка: $error",
                        style: const TextStyle(color: Colors.red),
                      ),
                    ),

                  // ===== LESSONS LIST =====
                  Expanded(
                    child: filteredLessons.isEmpty
                        ? const Center(child: Text("Нет занятий"))
                        : ListView.builder(
                            padding: const EdgeInsets.all(12),
                            itemCount: filteredLessons.length,
                            itemBuilder: (context, i) {
                              final l = filteredLessons[i];
                              return GestureDetector(
                                onTap: () {
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => LessonDetailPage(
                                        lesson: l,
                                        categoryRepo: widget.categoryRepo,
                                        fieldDefs: fieldDefs,
                                      ),
                                    ),
                                  );
                                },
                                child: Container(
                                  margin: const EdgeInsets.only(bottom: 10),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(14),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Colors.black.withValues(
                                          alpha: 0.05,
                                        ),
                                        blurRadius: 12,
                                        offset: const Offset(0, 6),
                                      ),
                                    ],
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: IntrinsicHeight(
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        _LessonCategoryStripe(
                                          colors: _categoryColorsFor(l),
                                        ),
                                        Expanded(
                                          child: Padding(
                                            padding: const EdgeInsets.fromLTRB(
                                              10,
                                              12,
                                              12,
                                              12,
                                            ),
                                            child: Row(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                SizedBox(
                                                  width: 30,
                                                  child: Center(
                                                    child: Text(
                                                      getLessonNumber(
                                                        l.beginTime,
                                                      ),
                                                      style: const TextStyle(
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        fontSize: 14,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Row(
                                                        children: [
                                                          Container(
                                                            padding:
                                                                const EdgeInsets.symmetric(
                                                                  horizontal: 6,
                                                                  vertical: 2,
                                                                ),
                                                            decoration:
                                                                BoxDecoration(
                                                                  color: l
                                                                      .lessonType
                                                                      .color,
                                                                  borderRadius:
                                                                      BorderRadius.circular(
                                                                        6,
                                                                      ),
                                                                ),
                                                            child: Text(
                                                              l
                                                                  .lessonType
                                                                  .displayName,
                                                              style: const TextStyle(
                                                                color: Color(
                                                                  0xFFFFFFFF,
                                                                ),
                                                                fontSize: 11,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w600,
                                                              ),
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                            width: 6,
                                                          ),
                                                          Expanded(
                                                            child: Text(
                                                              "${l.beginTime.hour.toString().padLeft(2, '0')}:${l.beginTime.minute.toString().padLeft(2, '0')} - "
                                                              "${l.endTime.hour.toString().padLeft(2, '0')}:${l.endTime.minute.toString().padLeft(2, '0')}",
                                                              style: const TextStyle(
                                                                fontWeight:
                                                                    FontWeight
                                                                        .bold,
                                                                color: Color(
                                                                  0xFF1565C0,
                                                                ),
                                                                fontSize: 13,
                                                              ),
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                      const SizedBox(height: 4),
                                                      Text(
                                                        l.title,
                                                        style: const TextStyle(
                                                          fontWeight:
                                                              FontWeight.bold,
                                                          fontSize: 15,
                                                        ),
                                                      ),
                                                      const SizedBox(height: 2),
                                                      Text(
                                                        "Ауд. ${l.room}",
                                                        style: TextStyle(
                                                          color: Colors
                                                              .grey
                                                              .shade600,
                                                          fontSize: 13,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          ),

          // Тонкий индикатор поверх контента: ничего не сдвигает.
          if (loading)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: SizedBox(
                  height: 2,
                  child: LinearProgressIndicator(minHeight: 2),
                ),
              ),
            ),
        ],
      ),

      floatingActionButton: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (fabOpen) ...[
            FloatingActionButton.small(
              heroTag: "fabBlacklist",
              onPressed: _toggleBlacklist,
              child: Icon(
                showBlacklisted ? Icons.visibility : Icons.visibility_off,
              ),
            ),
            const SizedBox(height: 8),

            FloatingActionButton.small(
              heroTag: "fabSync",
              onPressed: refreshWeek,
              child: const Icon(Icons.sync),
            ),
            const SizedBox(height: 8),
          ],

          FloatingActionButton(
            heroTag: "fabMore",
            onPressed: () {
              setState(() {
                fabOpen = !fabOpen;
              });
            },
            child: Icon(fabOpen ? Icons.close : Icons.more_vert),
          ),
        ],
      ),
    );
  }

  // ===== WEEK STRIP =====
  Widget buildWeekStrip() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final screenWidth = constraints.maxWidth;
        final stripWidth = screenWidth * 0.7;

        return Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: stripWidth,
              maxWidth: screenWidth,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: List.generate(7, (index) {
                final date = weekDays[index];
                final active = isSameDay(date, selectedDate);
                final dayKey = keyOf(date);

                return Expanded(
                  child: GestureDetector(
                    onTap: () => _selectDay(date),
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      padding: const EdgeInsets.symmetric(
                        vertical: 6,
                        horizontal: 2,
                      ),
                      decoration: BoxDecoration(
                        color: active ? Colors.blue.shade100 : Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: active ? Colors.blue : Colors.grey.shade300,
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"][index],
                            style: const TextStyle(fontSize: 12),
                          ),
                          Text(
                            "${date.day}",
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          SizedBox(
                            height: 8, // фиксированная высота
                            child: _buildDotIndicator(
                              dayKey: dayKey,
                              active: active,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),
        );
      },
    );
  }

  Widget _buildDotIndicator({required String dayKey, required bool active}) {
    final isLoading = loadingDays.contains(dayKey);
    final isLoaded = loadedDays.contains(dayKey);

    // Используем отфильтрованный счётчик, если не показываем блэклист.
    final count = showBlacklisted
        ? lessonsCountByDay[dayKey]
        : filteredLessonsCountByDay[dayKey];

    if (isLoading) {
      return Center(
        child: SizedBox(
          width: 10,
          height: 10,
          child: CircularProgressIndicator(
            strokeWidth: 1.5,
            valueColor: AlwaysStoppedAnimation<Color>(
              active ? Colors.blue : Colors.grey.shade400,
            ),
          ),
        ),
      );
    }

    if (!isLoaded) {
      return const SizedBox.shrink();
    }

    if (count == null || count == 0) {
      return const SizedBox.shrink();
    }

    final dots = count > 3 ? 3 : count;

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: List.generate(
        dots,
        (i) => Container(
          width: 4,
          height: 4,
          margin: const EdgeInsets.symmetric(horizontal: 1),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: active ? Colors.blue : Colors.grey.shade500,
          ),
        ),
      ),
    );
  }
}

/// Тонкая цветная полоска слева от карточки занятия.
///
/// Если категорий несколько, полоска делится на равные сегменты. Цвет
/// остаётся приглушённым фоном и не перебивает цвет типа занятия.
class _LessonCategoryStripe extends StatelessWidget {
  final List<Color> colors;

  const _LessonCategoryStripe({required this.colors});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 4,
      child: colors.isEmpty
          ? const ColoredBox(color: Colors.transparent)
          : Column(
              children: [
                for (final color in colors.take(4))
                  Expanded(child: ColoredBox(color: color)),
              ],
            ),
    );
  }
}

DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

DateTime addDays(DateTime d, int days) =>
    DateTime(d.year, d.month, d.day + days);

DateTime weekStartOf(DateTime d) {
  final day = dateOnly(d);
  return addDays(day, -(day.weekday - 1));
}

String keyOf(DateTime d) {
  final day = dateOnly(d);
  final year = day.year.toString().padLeft(4, '0');
  final month = day.month.toString().padLeft(2, '0');
  final date = day.day.toString().padLeft(2, '0');
  return '$year-$month-$date';
}

bool isSameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

bool isSameWeek(DateTime a, DateTime b) =>
    isSameDay(weekStartOf(a), weekStartOf(b));
