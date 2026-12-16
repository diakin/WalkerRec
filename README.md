# WalkerRec

Две программы для Windows 7 и новее, которые записывают звук компьютера (то, что слышно в
колонках, через WASAPI loopback) в MP3:

| Папка | Программа | Что это |
|---|---|---|
| `WalkerRec/` | `WalkerRec.exe` (64 бита) | программа с окном на Free Pascal и LCL Lazarus: запись с запуском по звуку и остановкой по тишине, проигрыватель WAV, MP3, OGG, FLAC с навигацией по папкам |
| `walker-rec/` | `walker-rec.exe` (64 бита), `walker-rec32.exe` (32 бита) | консольная утилита на Go 1.20 |

Описание и использование — `WalkerRec/README.md` и `walker-rec/README.md`, история — `HISTORY.md`.
До 16.12.2026 обе программы делались в репозитории игры Walker26 и выходили в её релизах.

## Скачать

Последний выпуск: <https://github.com/diakin/WalkerRec/releases/latest> — `WalkerRec.zip` и
`walker-rec.zip`.

## Сборка

Workflow `build` (`.github/workflows/build.yml`) при каждом push в `main`: `walker-rec` (`go vet`,
тесты, программы для Windows 64 и 32), `WalkerRec.exe` (`WalkerRec/build.sh`), проверки кодеков
(`WalkerRec/tests/run_tests.sh`). Выпуск: `[release]` в сообщении любого коммита push'а или ручной
запуск с `release=true`; тег `build-<число коммитов>`.

Локально (Debian или Ubuntu):

```
sudo apt-get install fpc-3.2.2 fpc-source-3.2.2 fp-units-win-rtl-3.2.2 lazarus-src-3.0 binutils-mingw-w64-x86-64 gcc-mingw-w64-x86-64
WalkerRec/build.sh                # dist/win64/WalkerRec.exe
cd walker-rec && GOOS=windows GOARCH=amd64 go build -o walker-rec.exe .
```

## Сторонний код

- `WalkerRec/codecs/shine` — кодировщик MP3 shine, LGPL 2 (`WalkerRec/codecs/shine/COPYING`);
  в `WalkerRec/codecs/win64` — его объектные файлы, собранные из этих исходников
  (`WalkerRec/codecs/build_codecs.sh`).
- `WalkerRec/codecs/dr_*.h` — dr_libs (`WalkerRec/codecs/LICENSE-dr_libs`), `stb_vorbis.c` —
  на выбор MIT или общественное достояние (в конце файла).
- `walker-rec/mp3` — кодировщик MP3 на Go, LGPL 2 (`walker-rec/mp3/LICENSE`).

## Лицензия

WalkerRec и walker-rec — свободные программы под GNU LGPL версии 2.1 или (по вашему выбору) любой
более поздней (`LICENSE`), как и встроенные кодировщики MP3 shine и его перевод на Go (они под
GNU Library GPL 2, а она разрешает брать её более поздние версии, в том числе 2.1).
Copyright (C) 2026 diakin (https://github.com/diakin).
