# Кодеки WalkerRec

Библиотеки на C, взятые из открытых проектов на GitHub 11.12.2026, и обёртка `wcglue.c`, через
которую их вызывает Паскаль (`audiocodecs.pas`). Компилируются в объектные файлы
(`build_codecs.sh win64|linux64`) и компонуются Free Pascal прямо в exe; библиотека C и libgcc не
нужны — нужные функции даёт `ccrt.pas`.

| Файлы | Откуда | Лицензия |
|---|---|---|
| `dr_wav.h`, `dr_flac.h`, `dr_mp3.h` | https://github.com/mackron/dr_libs, коммит dfbebc36 | общественное достояние или MIT No Attribution (`LICENSE-dr_libs`) |
| `stb_vorbis.c` | https://github.com/nothings/stb, коммит 2b4a3cf3 | общественное достояние или MIT (в конце файла) |
| `shine/` | https://github.com/toots/shine (src/lib), коммит 1fbbe008 | GNU LGPL 2 (`shine/COPYING`) |
| `wcglue.c` | WalkerRec | как проект |

Объектные файлы `win64/*.o` хранятся в репозитории, чтобы программа собиралась в Lazarus на
Windows без компилятора C. `linux64/` — только для проверок (`tests/run_tests.sh`), в репозиторий
не входит.

## Правки

- `shine/kernels_x86.c`: проверка AVX2 через `cpuid` и `xgetbv` вместо `__builtin_cpu_supports`
  (ему нужна libgcc). Остальные файлы shine и библиотеки dr_libs и stb без изменений.
- Флаги сборки: `-DSHINE_NO_ENVIRONMENT` (shine не читает переменные окружения и не пишет в stderr),
  `-DNDEBUG`, `-fno-stack-protector`, `-fno-math-errno`, `-mcmodel=small` для Windows (без
  секций `.refptr`, которые не принимает компоновщик Free Pascal).

## LGPL

shine распространяется под LGPL 2: его исходники вместе с правками лежат здесь, исходники всей
программы и объектные файлы — в этом репозитории, так что программу можно пересобрать с изменённой
версией shine (`build.sh --codecs`). При раздаче `WalkerRec.exe` нужно дать доступ к этим исходникам
(как и для игры под GPL, `LICENSES.md`); текст LGPL лежит в `WalkerRec.zip`.
