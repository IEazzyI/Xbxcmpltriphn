# Far Cry 3 (Xbox 360) на iPhone без JIT

Эксперимент. Запуск на iPhone пока не проверен.

Основа: [FarCry3Apple](https://github.com/SrishantKumar/FarCry3Apple) (порт Srishant Kumar) и [ReXGlue](https://github.com/rexglue/rexglue-sdk).
Они скачиваются во время сборки. Файлов игры в репозитории нет.

## Порядок

1. **1. Check iPhone engine build** проверяет, что движок собирается под iPhone. Игра не нужна.
2. Создай черновик релиза (Draft) с тегом `game` и прикрепи свой `default.xex`. Не публикуй его.
3. Запусти **2. Build Far Cry 3 IPA**.
4. Скачай `FarCry3-unsigned.ipa` из того же черновика. Никому его не передавай.
5. Подпиши и установи .ipa (нужно право Increased Memory Limit), iOS 18+.
6. Распакованные файлы своего диска положи в «Файлы» → Far Cry 3 → `game`.

## Ограничения

- Звук вступительного ролика пока отключён.
- Подходит не всякое издание диска: адреса в настройках привязаны к конкретному `default.xex`.
- Автор основы замерял на Mac M1 около 14–24 FPS в тяжёлой 3D-сцене. На iPhone может быть хуже.
