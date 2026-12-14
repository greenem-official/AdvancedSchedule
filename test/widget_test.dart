import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:advanced_schedule/data/blacklist/categories.dart';
import 'package:advanced_schedule/data/blacklist/category_repository.dart';
import 'package:advanced_schedule/ui/categories_page.dart';

class _FakeCategoryRepository extends CategoryRepository {
  _FakeCategoryRepository(this.data);

  final List<Category> data;

  @override
  Future<List<Category>> getAllCategories() async => data;

  @override
  List<CategoryRule> getRules(String categoryId) {
    return data.firstWhere((c) => c.id == categoryId).rules;
  }
}

void main() {
  testWidgets('страница категорий показывает названия и число правил', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repo = _FakeCategoryRepository([
      Category(
        id: 'sport',
        title: 'Спорт',
        color: 0xFF43A047,
        rules: [
          CategoryRule(
            id: 'rule',
            fieldId: 'discipline',
            op: CategoryOp.equals,
            unique: const JsonEntry(path: 'disciplineOid', value: '1'),
            display: const JsonEntry(path: 'discipline', value: 'Физкультура'),
            createdAt: DateTime(2026, 1, 1),
          ),
        ],
      ),
      Category(id: 'music', title: 'Музыка', rules: []),
    ]);

    await tester.pumpWidget(
      MaterialApp(home: CategoriesPage(categoryRepo: repo)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Категории и правила'), findsOneWidget);
    expect(find.text('Музыка'), findsOneWidget);
    expect(find.text('1 правило'), findsOneWidget);
    expect(find.text('Физкультура'), findsOneWidget);
  });
}
