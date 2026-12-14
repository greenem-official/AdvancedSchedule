# Advanced Schedule

Приложение для просмотра расписания занятий Финансового университета (API `ruz.fa.ru`), написанное на Flutter.

Показывает расписание группы или преподавателя, кеширует загруженные дни для работы без сети и позволяет скрывать ненужные пары с помощью настраиваемых категорий-фильтров. Категории поддерживают цвета, экспорт и импорт в JSON, а также отображаются прямо в расписании и на странице пары.

## Сборка

Все команды выполняются из корня проекта.

`flutter build` без аргументов ничего не собирает — он показывает список доступных подкоманд (`apk`, `appbundle`, `windows`, `web` и т.д.).

### Android

Универсальный release APK (сразу под все архитектуры):

```powershell
flutter build apk --release
```

Результат:

```text
build/app/outputs/flutter-apk/app-release.apk
build/app/outputs/apk/release/app-release.apk
```

Отдельные APK под архитектуры:

```powershell
flutter build apk --release --split-per-abi
```

Результат:

```text
build/app/outputs/apk/release/app-arm64-v8a-release.apk
build/app/outputs/apk/release/app-armeabi-v7a-release.apk
build/app/outputs/apk/release/app-x86_64-release.apk
```

- `arm64-v8a` — почти все современные телефоны;
- `armeabi-v7a` — старые 32-битные устройства;
- `x86_64` — эмулятор Android на ПК.

Для Google Play собирается не APK, а App Bundle:

```powershell
flutter build appbundle --release
```

Результат:

```text
build/app/outputs/bundle/release/app-release.aab
```

Debug-сборка:

```powershell
flutter build apk --debug
```

Результат:

```text
build/app/outputs/apk/debug/app-debug.apk
build/app/outputs/flutter-apk/app-debug.apk
```

### Windows

```powershell
flutter build windows --release
```

Результат:

```text
build/windows/x64/runner/Release/
```

Раздавать нужно всю папку `Release` целиком (`.exe`, `.dll` и `data/`), а не только `AdvancedSchedule.exe`.

### Linux

Linux-сборка выполняется только на Linux-хосте:

```bash
flutter build linux --release
```

Результат:

```text
build/linux/x64/release/bundle/
```

Если папки `linux/` в проекте ещё нет, один раз на Linux-машине нужно добавить платформу:

```bash
flutter create --platforms=linux --org org.daylight .
```

После генерации при необходимости поправить `BINARY_NAME`, `APPLICATION_ID` и заголовок окна в `linux/CMakeLists.txt` и `linux/runner/my_application.cc`.

### Чистая пересборка

После смены имени проекта, бинарника или ABI в `build/` могут остаться старые артефакты, из-за которых CMake/Gradle ищут прежние цели. В этом случае:

```powershell
flutter clean
flutter pub get
flutter build apk --release
```

## Подпись Android

Сейчас release-сборка подписана debug-ключом (см. `android/app/build.gradle.kts`). Для установки вручную и тестов этого достаточно, но для публикации в Google Play нужен собственный keystore и файл `android/key.properties`.
