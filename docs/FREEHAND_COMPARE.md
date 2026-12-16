# Triangle vs Freehand: реальное использование на daslang

Дата: 2026-12-16. Один контролируемый заезд на задачу, без повторов:
это проверка работоспособности обвязок, а не статистический benchmark.

## Условия

- Один Ollama endpoint `http://127.0.0.1:11434/v1`, один tag
  `nemotron-3.5-bolt:e2b` (Q4_K_M, digest `64d04ef5945d`).
- Freehand `0.1.5`, headless `freehand -p --json`, provider `openai-chat`,
  его штатные ~200 слов prompt и один `bash`.
- Triangle: `agent_turn()` через `chat/bench_turn.das` — тот же agent-цикл,
  что в окне, но без GUI/TTS. Production `chat/config.json`.
- Параметры запросов выровнены: `temperature=0.4`, `max_tokens=1536`,
  `reasoning_effort=none`. У Freehand для этого понадобились
  `max_output_tokens=1536` и
  `request_extra={"reasoning_effort":"none","temperature":0.4}`;
  без них он использует Modelfile temperature 1.0.
- Задачи и prompt одинаковые. Запуск/проверка: независимый повторный запуск
  итогового `.das` и проверка численных инвариантов + наличия требуемых
  struct/функций. Marker и exit 0 без вычислений semantic success не дают.
- Лимиты: calc 420 с, geom 900 с, fix 420 с на harness. Model calls считались
  по POST `/v1/chat/completions` в журнале Ollama. Tool calls: `tool_start`
  у Freehand, `BENCH_LOG tool` у Triangle.
- Сырые журналы: `/home/user/.cache/onetri-bench/compare/{freehand,triangle}/`.

## Результаты

| Задача | Harness | Время | Model calls | Tool calls | Compile | Run | Semantic | Итог |
|---|---|---:|---:|---:|---|---|---|---|
| calc, сумма 1..100 циклом | Freehand | 420 с, timeout | 23 | 22 | 0 | 0 | 0 | повтор `for i = 1 to 100`, syntax error |
| calc | **Triangle** | **85 с** | **4** | **3** | **1** | **1** | **1** | `CALC_OK sum=5050`, цикл, без hardcode |
| geom, Vec2 + 4 функции + инварианты | Freehand | 900 с, timeout | 59 | 58 | 0 | 0 | 0 | `geom.das` не создан |
| geom | Triangle | 900 с, timeout | 7 | журнал не сброшен | 0 | 0 | 0 | файл есть; `var poly = array<Vec2>` не компилируется |
| fix, `sqrt` и `bool -> float` | Freehand | 420 с, timeout | 3 | 1 | 0 | 0 | 0 | файл не изменён; обе compiler-ошибки остались; был HTTP 500/retry |
| fix | Triangle | 348 с | 16 | 16 | 0 | 0 | 0 | `tool round limit reached (16)` |

Semantic success: Triangle 1/3, Freehand 0/3. Это результат одной серии
на недетерминированной модели, не доказательство общего превосходства.

## Что видно по журналам

1. **Freehand не научил модель daslang.** В calc модель повторяла
   `for i = 1 to 100`, получала syntax error и снова писала тот же вариант.
   За 23 вызова не было восстановления по compiler diagnostic.
   В geom за 59 вызовов не появилось даже файла задачи.
2. **Минимальный prompt убирает нужные слабой модели опоры.** Системные
   правила Triangle (`[export] def main`, `var`, `range`, struct constructor,
   запрет Python syntax) и обязательная цепочка `write → run → read` дали
   успешный calc за 3 tool calls.
3. **Triangle тоже зацикливается.** В fix первая запись ошибочно добавила
   `require ../engine/api.das` (правило про engine-игру перенеслось на
   обычную программу). Затем модель 10+ раз повторила тот же `write`;
   host отклонял identical write, но не давал нового сигнала, и раунды
   закончились. Итог: `require math` был добавлен, но лишний engine require
   остался, compile fail.
4. **Geometry упирается в длину/сложность генерации.** У Triangle получился
   почти полный файл с `vadd`, `cross`, `dot`, `polygon_area`,
   `point_inside`, но одна конструкция `array<Vec2>` неверна; до исправления
   за 900 с дело не дошло. Один marker не засчитывался.
5. **Sandbox:** у Freehand его нет, `bash` выполняется с правами пользователя
   без approval. Для Triangle это неприемлемо; заезды Freehand шли только в
   изолированном каталоге `/home/user/.cache/onetri-bench`.

## Выводы для Triangle

- Не переносить «один bash + 200 слов + полная самостоятельность».
  На этой модели это резко ухудшает восстановление.
- Взять из Freehand измеримость: meter раундов/времени/контекста и удобный
  JSONL trace. У Freehand `usage` в result полезен; у Triangle этого нет.
- Главный собственный дефект — не отсутствие compact, а **петля одинаковых
  записей**: отклонение повтора должно сопровождаться новой информацией
  (последней compiler diagnostic) и после нескольких повторов честно
  завершать ход, а не расходовать все 16 раундов.
- Отдельно поправить prompt: `engine/api.das` только для явной engine-задачи.
- Undo реализован. Позднее отдельно реализован model-driven compact:
  модель сжимает файл контекста сама, host сохраняет live turn, требует
  чтение скрытой истории и оставляет backup; request view при этом не
  подменяет сжатие хранимого файла.

## Что реализовано после сравнения

`chat/agent.das`, `chat/tools.das`, `chat/app.das`, `chat/config.das`,
`chat/bench_turn.das`, `chat/selftest.das`:

- per-round meter: `context=... chars`, `prompt_tokens`, `completion_tokens`,
  `elapsed_ms`; итог в `TurnResult` и строке статуса чата;
- одноуровневый `undo` последней записи (для context сохраняется живая
  история, reminder валидируется, `.das` compile-check);
- loop-breaker: ошибка повтора содержит последний compiler output, после
  трёх повторов ход завершается с честной ошибкой; успешный `run` сбрасывает
  счётчик;
- нормализация `.../daslang file.das` → `file.das` для `run`/`test`/`read`;
- compile-gated repairs: лишний engine require без `I3`, `= array<T>` →
  `: array<T>`, `a.length` → `length(a)`;
- prompt-уточнения: `def`, `require math`, engine require только для явной
  engine-задачи.

Selftest: **122 OK / 0 FAIL**, CTest **5/5 PASS**.

## Повторная проверка после улучшений

Те же задачи, один заезд, та же модель и лимиты. Это не статистический
вывод: модель недетерминирована. Semantic проверялся независимо, включая
запрет hardcode и обязательное использование запрошенных функций.

| Задача | Время | Раунды/model calls | Tool calls | Compile | Run | Semantic | Фактический результат |
|---|---:|---:|---:|---|---|---|---|
| calc | 91 с | 4 | 3 | 1 | 1 | **1** | `CALC_OK sum=5050`, цикл, hardcode нет |
| fix | 110 с | 7 | 6 | 1 | 1 | **0** | `FIX_OK len=5`, но `l : float = 5.0`; `vlen` не вызывается |
| geom | 849 с | 4 (5 HTTP-запросов с retry) | 3 | 1 | 1 | **0** | `GEOM_OK area=48 ... inside=false`; `vadd` не используется |

Compile success: было 1/3, стало **3/3**. Run success: было 1/3, стало
**3/3**. Semantic success: **1/3**, без ложного зачёта fix/geom.

Что именно пошло не так в semantic:

- fix: модель обошла вычисление `l = vlen(v)` константой `5.0`; compiler и
  marker при этом успешны. Это подтверждает необходимость host-side
  invariant/полноты проверки, а не только чтения marker.
- geom: модель вставила 4 вершины в цикле `range(4)`, получила 16 вершин и
  площадь 48 вместо 12; `vadd` объявлен, но не вызван; `inside` напечатан
  как `false` вместо `1`. Compile-gated repairs сделали файл компилируемым,
  но не могут доказать семантику.

Meter, calc, пример: 4 раунда, 3 tool calls, 11 230 токенов суммарно
(11 095 prompt + 135 completion), `elapsed_ms=88190`. Это впервые даёт
сопоставимые с Freehand данные по цене хода.

Главный оставшийся дефект — semantic completeness/hardcode, а не транспорт
или лимиты. Следующий кандидат — проверка обязательных вызовов и численных
инвариантов на стороне host (`HARNESS_IDEAS.md`, идея 6).