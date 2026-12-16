# Правила для сессий Claude в репозитории WalkerRec

WalkerRec и walker-rec — программы записи звука компьютера в MP3 (Windows 7 и новее). Вынесены из
репозитория игры `diakin/Walker64` 16.12.2026 (решение пользователя); история — `HISTORY.md`.

- Ветка `main`. Перед push: `git fetch origin` и `git merge origin/main`. Force push запрещён.
- После каждого изменения: коммит и push.
- Сборка (`.github/workflows/build.yml`) идёт только когда репозиторий публичный (в закрытом она
  тратила бы минуты GitHub Actions аккаунта). Выпуск: `[release]` в сообщении коммита push'а или
  ручной запуск с `release=true`; в ответе пользователю дать номер сборки и ссылку.
- Сборку проверять локально (`WalkerRec/build.sh`, `WalkerRec/tests/run_tests.sh`, `go test` в
  `walker-rec`).
- Отвечать по-русски, спокойно, без маркетингового тона. Документы только в Markdown (`.md`).
  Имена переменных не короче трёх букв, кроме счётчиков.
