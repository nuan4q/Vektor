# Vektor — сборка unsigned IPA

Сборка: **успешно**. Артефакт: `~/Desktop/Vektor-unsigned.ipa` (внутри — `Payload/Vektor.app` с встроенным `Watch/VektorWatch.app`).

| | |
|---|---|
| Размер | 1 502 352 байт (1.4 МиБ) |
| SHA-256 | `c94e94c00ef52c33029025b8c87a528e2e79a4c73c22935af4f19654b58b6104` |
| Подпись | отсутствует (`code object is not signed at all`) |

Сборка выполняется скриптом `tools/build_ipa_unsigned.sh` (обычный `swiftc` по device-SDK, без `xcodebuild`, без симуляторных runtime и без code signing).

## Окружение

| | |
|---|---|
| Xcode | 15.2 (15C500b) |
| Swift | 5.9.2 |
| iOS SDK | 17.2 (`arm64-apple-ios17.2`) |
| watchOS SDK | 10.2 (`arm64-apple-watchos10.2`, `arm64_32-apple-watchos10.2`) |
| Deployment targets | iOS 17.2 / watchOS 10.2 (не менялись) |
| Bundle IDs | `com.vektor.app` / `com.vektor.app.watchkitapp` (не менялись) |

## Почему не xcodebuild

`actool` из Xcode 15.2 даже при сборке под устройство ищет установленный
**симуляторный** runtime (`iphonesimulator 17.2` / `watchsimulator 10.2`).
SDK сами по себе есть, runtime — нет, и сборка ассетов падает:

```
Assets.xcassets: error: Failed to locate any simulator runtime matching options:
  { Platforms = ("com.apple.platform.iphonesimulator"); VersionString = "17.2"; }
```

Скрипт обходит это: компилирует исходники напрямую `swiftc` и собирает `.app` вручную.
В итоге симуляторные runtime не нужны вообще.

## Почему часы падали при запуске (исправлено)

Первая версия IPA содержала watch-бинарник **только для `arm64`**: скрипт собирал его
с `-target arm64-apple-watchos10.2`. Xcode же для watchOS по умолчанию использует
`ARCHS = arm64 arm64_32` (проверено `xcodebuild -showBuildSettings` на эталонном проекте:
`ARCHS_STANDARD = arm64 arm64_32`). Раскладка по моделям:

- Apple Watch Series 4 – Series 8, SE, SE 2, Ultra 1 (все, что поддерживают watchOS 10) — **`arm64_32`**;
- Apple Watch Series 9 и новее — `arm64`.

На `arm64_32`-часах `arm64`-бинарник не может быть загружен: dyld не находит подходящего
слайса, и приложение закрывается сразу после запуска. Симулятор этого не показывал, потому
что тестовая сборка была `x86_64-apple-watchos10.2-simulator`, а не под архитектуру часов.

Исправление в `tools/build_ipa_unsigned.sh`: SwiftUIMath, VektorCore и VektorWatch
собираются отдельно под `arm64` и `arm64_32`, затем слайсы объединяются `lipo -create`.
Проверка готового IPA:

```
lipo -info …/VektorWatch.app/VektorWatch
→ Architectures in the fat file: … are: arm64_32 arm64
```

Оба слайса: `platform WATCHOS`, `minos 10.2`, `sdk 10.2`; `_main` присутствует в `arm64_32`.
iOS-бинарник остаётся `arm64` (все устройства с iOS 17.2 — 64-битные arm64).

ВАЖНО: сам бинарник по-прежнему не подписан. Установщик (Sideloadly/Xcode) обязан
переподписать **вложенный** watch-бандл вместе с основным приложением — неподписанный
watch-бандл watchOS не запустит.

## Изменения в коде (только реальные ошибки компиляции, первая сборка)

1. `Packages/VektorCore/Sources/VektorCore/Networking/StreamChunk.swift:156`
   - было: `let parts: [Part]` / `Part(...)`
   - стало: `let parts: [Message.Part]` / `Message.Part(...)`
   - причина: типа `Part` верхнего уровня нет, он вложен в `Message`.

2. `Packages/VektorCore/Sources/VektorCore/Networking/SSEStreamParser.swift:43`
   - было: `if continuation.yield(chunk) == .terminated`
   - стало: `if case .terminated = continuation.yield(chunk)`
   - причина: у `YieldResult` нет `Equatable`.

3. `Vektor/Features/Settings/SettingsScreen.swift:39` и `:49` (+ хелпер `binding(_:)`)
   - было: `isOn: $app.settings.watchAccessEnabled`, `isOn: $app.settings.speakAnswersAloud`
   - стало: `isOn: binding(\.watchAccessEnabled)`, `isOn: binding(\.speakAnswersAloud)`
   - причина: `AppModel.settings` объявлен как `let SettingsStore`, поэтому `$app.settings…`
     не может построить writable key path (`cannot assign to property: 'settings' is a 'let' constant`).
     Хелпер делает `Binding(get:set:)` через сам `SettingsStore`; поведение и модель не менялись.

Архитектура, bundle IDs, deployment targets, `SWIFT_VERSION`, зависимости, signing и публичные API не менялись. Новых API (iOS 18+/26+, Swift 6-атрибутов) нет.

## Доработки по замечаниям пользователя (эта сборка)

Архитектура, зависимости и публичные точки входа не менялись; правки минимальные и
локальные.

### 1. Модели подтягиваются с гейтвея

- `Packages/VektorCore/Sources/VektorCore/Model/GatewayConfig.swift` — добавлен
  `modelsURL`: собирает `GET /models` так же, как `chatCompletionsURL` собирает
  `/chat/completions` (поддерживаются база `…/v1`, `…/openai/v1`, полный
  `…/chat/completions` и уже готовый `…/models`).
- `Packages/VektorCore/Sources/VektorCore/Networking/ChatCompletionClient.swift` —
  метод `listModels(gateway:token:)`: тот же `URLSession` (значит, тот же pinning и
  Bearer), разбор `{ "data": [{ "id": … }] }` и простого массива строк, дедупликация
  с сохранением порядка.
- `Vektor/Features/Settings/GatewayEditorView.swift` — список моделей загружается
  автоматически через `.task(id:)` при изменении Base URL или токена (с задержкой
  600 мс, чтобы не дёргать гейтвей на каждую букву). Появляется `Picker` с
  доступными ID; ручное поле `Model ID` и кнопка обновления сохранены. Ошибка
  `/models` показывается текстом и не мешает сохранить гейтвей вручную. Для самого
  запроса списка используется короткий таймаут 20/60 с, чтобы неверный URL не
  оставлял спиннер на 15 минут; на чат это не влияет.

### 2. Долгие ответы больше не обрываются по таймауту

- `ChatCompletionClient.Timeouts` по умолчанию: `firstByte` 30 → **900 с**,
  `resource` 900 → **3600 с**. `timeoutIntervalForRequest` — это таймаут простоя:
  он сбрасывается на каждом полученном байте, поэтому длинная пауза «модель думает
  над фото и большой задачей» больше не считается мёртвым соединением.
- `Vektor/Features/Chat/ChatViewModel.swift` — при `URLError.timedOut` в сообщении
  теперь явно сказано, что модель могла ещё работать и можно нажать Retry, вместо
  сухого системного текста.
- Проверка соединения в редакторе: 20/60 → 60/180 с.

### 3. Выбор источника фото

`Vektor/Features/Chat/ComposerBar.swift`: кнопка фото открывает меню

- **Camera** — `UIImagePickerController` (тонкая обёртка `CameraPicker`);
- **Photo Library** — SwiftUI `.photosPicker(isPresented:)`;
- **Files** — `.fileImporter` с `UTType.image`, читает security-scoped URL.

`Vektor/Info.plist`: добавлен `NSCameraUsageDescription`. Существующие
`NSPhotoLibraryUsageDescription` и `NSSpeechRecognitionUsageDescription` сохранены;
текст последнего уточнён под серверное распознавание.

### 4. Markdown и LaTeX

- `Packages/VektorCore/Sources/VektorCore/Markdown/MarkdownTextBuilder.swift` —
  `flowWords` разбирает весь текстовый фрагмент одним `AttributedString(markdown:)`
  и только затем режет его на слова. Раньше каждое слово разбиралось отдельно, и
  `**жирный текст**` или `` `swift build` `` с пробелом внутри выводились с literal
  `**`/backticks, если в абзаце была inline-формула.
- `NativeMathMarkdownView.swift` — fenced code blocks вырезаются до разметки формул,
  поэтому код остаётся кодом даже в абзаце с `$…$`; добавлен явный перенос строки
  для flow-раскладки (`FlowLineBreakKey` в `InlineMathFlowLayout.swift`).
- Сам рендерер формул заменён на настоящий upstream SwiftUIMath — см. §11. Правки
  прежней «совместимой» реализации (`MathTypesetter.swift`, `LaTeXParser.swift`)
  больше не участвуют в сборке.

### 5. Диктовка через сервер Apple

- `Vektor/Platform/LiveDictation.swift` — `requiresOnDeviceRecognition` всегда
  `false`, локаль `ru-RU`. Русского on-device пакета на iOS 17 нет, поэтому раньше
  диктовка молчала или падала; теперь аудио уходит в сервис распознавания Apple.
- `Vektor/Features/Chat/ComposerBar.swift` — кнопка микрофона использует
  `LiveDictation`, распознанный текст добавляется в поле сообщения.
- На Apple Watch `Speech.framework` отсутствует, поэтому там нет и
  `SFSpeechRecognizer`. Единственная Apple-диктовка на часах — микрофон системной
  клавиатуры; приложение открывает поле ввода с фокусом, а распознавание (в языке
  часов, у пользователя — русский) выполняет система. Путь `AudioRecorder` +
  `TranscriptionClient` (Whisper через гейтвей) с часов убран полностью — именно он
  давал ошибку OpenAI/Whisper.

## Доработки по замечаниям пользователя (текущая сборка)

### 6. Часы: пропажа сообщения, отсутствие стриминга и обратная синхронизация

Причина была в трёх местах сразу:

1. `WatchAppModel` создавал `WatchStore` и `WatchSyncService`, но не связывал их:
   `store.sync` оставался `nil`, поэтому чаты, созданные на часах, никогда не уходили
   на телефон.
2. `WatchStore.send` добавлял сообщение в локальный массив, но телефон при следующем
   snapshot/индексе присылал свою (более старую) копию, и `upsert(snapshot)` заменял
   разговор целиком — только что сказанный вопрос исчезал, а ответ появлялся лишь
   после повторного входа в чат.
3. `AppModel` игнорировал входящие `.message`/`.snapshot`, потому что у него не было
   `ModelContext`.

Что изменено:

- `VektorWatch/WatchSyncService.swift` — `shareMessage`, `shareSnapshot`,
  `adoptModel`; отправка идёт через тот же `sendMessageData`/`transferUserInfo`.
- `VektorWatch/VektorWatchApp.swift` — `store.sync = sync`.
- `VektorWatch/WatchStore.swift`
  - `send` сразу отдаёт телефону `userMessage` (а не весь snapshot, который может
    превысить лимит WatchConnectivity);
  - `finishStreaming` отдаёт финальный ответ;
  - `merge(snapshot:)` и обработка `.message` больше не затирают более длинный
    локальный текст стримящегося ответа;
  - `createConversation()` используется и из списка чатов, поэтому новый чат
    синхронизируется, а не существует только на часах.
- `Vektor/App/AppModel.swift` — `attachModelContext`, обработка `.message` и
  `.snapshot` через `ChatRepository`, публикация `syncedConversationID`.
- `Vektor/Data/ChatRepository.swift` — `apply(snapshot:)` и
  `apply(message:conversationID:)` с merge-семантикой (не удаляют сообщения, которых
  нет во входящей копии).
- `Vektor/App/VektorApp.swift`, `Vektor/Features/Chat/ChatScreen.swift` — корневое
  view отдаёт `ModelContext`, открытый чат перезагружается, когда часы что-то записали.
- `Vektor/Data/SettingsStore.swift` — `setModel(_:gatewayID:)`: у каждого провайдера
  ровно одна выбранная модель, выбор часов применяется на телефоне.

Дополнительно к этому (текущая сборка):

- `VektorWatch/VektorWatchApp.swift` — корень отдаёт в environment и `WatchAppModel`,
  и сам `WatchStore`; все экраны и шторки работают с одним и тем же store, поэтому
  сообщение, добавленное композером, сразу видно в открытом чате без выхода и входа.
- `VektorWatch/WatchStore.send` возвращает `Bool`; композер закрывается только при
  реальной отправке, а при ошибке оставляет текст в поле и показывает banner.
- `WatchStore.merge(_:)` и обработка `.message` больше никогда не уменьшают текст
  сообщения: входящая короткая/пустая копия не затирает уже полученный ответ, но
  терминальный статус всё равно применяется, чтобы остановить индикатор. Это
  устраняет пропажу вопроса и ответа после синхронизации с телефоном.

Ограничение unsigned-сборки остаётся: без App Group и подписи WatchConnectivity
не получает entitlement, поэтому на неподписанном IPA синхронизация часов и телефона
по-прежнему не заработает. Это не ошибка кода; после подписи с
`group.com.vektor.shared` цепочка работает.

### 7. Часы: поле ввода прямо под чатом

- `VektorWatch/WatchConversationThreadView.swift` — убран промежуточный экран
  «Message». Под последним сообщением теперь **само поле ввода** с кнопкой отправки:
  одно нажатие на поле открывает клавиатуру, одно нажатие на стрелку отправляет.
  Во время ответа поле заменяется кнопкой **Stop**.
- Микрофон системной клавиатуры — это и есть Apple-диктовка (watchOS не содержит
  `Speech.framework`), поэтому набор и речь используют одно поле. Ошибка
  OpenAI/Whisper с часов исчезла.
- Новый чат сразу ставит курсор в это поле: список передаёт `autoCompose: true`, а
  `WatchConversationThreadView` в `.task` фокусирует поле после перехода. Отдельное
  нажатие «Ask» или «Message» больше не нужно.
- `VektorWatch/WatchComposerView.swift` удалён — его роль полностью выполняет поле в
  треде; `showsComposer`-шторка убрана.

### 8. Ответы больше не читаются вслух автоматически

`Vektor/Features/Chat/ChatViewModel.swift` — удалён вызов
`synthesizer.speak(text)` из `completeStreaming`. Кнопка динамика у сообщения
(`speak(_:)`) сохранена и работает по нажатию.
`Vektor/Features/Settings/SettingsScreen.swift` — неработающий тумблер
«Read answers aloud» убран; вместо него в разделе Speech короткая подсказка, что
озвучивание запускается кнопкой динамика у ответа.

### 9. Выбор модели на часах

- `VektorWatch/WatchStore.swift` — `availableModels`, `isLoadingModels`,
  `selectGateway`, `selectModel`, `loadModels` (`GET /models` с тем же токеном).
- `VektorWatch/WatchModelPickerView.swift` — новый экран: список гейтвеев,
  список моделей с галочкой, обновление списка и ручное поле Model ID.
  При смене гейтвея список моделей запрашивается заново; поздний ответ прежнего
  гейтвея отбрасывается по счётчику поколений.
- `VektorWatch/WatchConversationThreadView.swift` — кнопка `slider.horizontal.3`
  в тулбаре открывает этот экран.
- Выбор модели отправляется на телефон как `.adoptedModel`, телефон обновляет
  `GatewayConfig.model` и рассылает настройки обратно.

### 10. Фото + «реши всё»: первый запрос надёжнее

`Vektor/Features/Chat/ChatViewModel.swift` — если стрим падает до первого токена
из-за обрыва соединения (`networkConnectionLost`, `cannotConnectToHost`,
`cannotFindHost`, `dnsLookupFailed`, `badServerResponse`), ответа 500/502/503/504/525/529
или нечитаемого ответа 200 (HTML-страница прокси), делается одна автоматическая
повторная попытка через 600 мс. Тем же способом повторяется пустой стрим, который
закрылся без единого токена — именно так выглядел первый неудачный запрос с фото,
после которого помогал ручной Retry. Таймаут (900 с) не повторяется, чтобы не
удваивать ожидание. Ручной Retry остаётся.

### 11. LaTeX: настоящий SwiftUIMath вместо «совместимой» переделки

Причина «всё криво отображается»: `Packages/SwiftUIMath` был не библиотекой, а
компактной переделкой её публичного API — собственные `LaTeXParser.swift` и
`MathTypesetter.swift`, системный шрифт и приблизительные метрики вместо OpenType
math-таблиц. Настоящий upstream [gonzalezreal/swiftui-math](https://github.com/gonzalezreal/swiftui-math)
содержит полный typesetter (~116 КБ), парсер (~46 КБ), реальные шрифты Latin Modern и
поддерживает iOS 17+/watchOS 10+ без WebView.

Что сделано:

- `Packages/SwiftUIMath/Sources/SwiftUIMath` заменён настоящим upstream (main,
  tree `cf7c701`, MIT): 43 Swift-файла, `Internal/Display/Typesetter.swift`,
  `Internal/Syntax/Parser.swift`, `mathFonts.bundle`.
- Для сборки `swiftc` под Swift 5.9.2 применены пять точечных патчей (см.
  `VENDORING.md`): `@Entry` → `EnvironmentKey`; `Bundle.module` → поиск
  `mathFonts.bundle` в `Bundle.main`; `.compactMap(\.self)` → `.compactMap { $0 }`;
  нулевая/`nil` ширина proposal трактуется как естественная ширина; убран баг
  upstream, который после 60 % ширины отключал переносы и длинные формулы уезжали
  за пузырь.
- `tools/build_ipa_unsigned.sh` копирует `mathFonts.bundle` в корень обоих бандлов
  (`Vektor.app` и `VektorWatch.app`) — рендерер ищет его в `Bundle.main`. В бандле
  оставлен только Latin Modern (`latinmodern-math.otf` + метрики `.plist`), это
  ~0.8 МБ на бандл вместо ~7 МБ.
- `NativeMathMarkdownView.swift` вызывает `.mathFont(Math.Font(name: .latinModern,
  size: …))` вместо прежнего `mathFontSize`. Display-формулы остаются в
  горизонтальном `ScrollView`, но перед этим измеряется естественная ширина
  (`Math.naturalSize`) и формула получает фиксированный frame: «голый» ScrollView
  предлагает нулевую ширину, из-за чего typesetter выдавал пустой узел и формула
  исчезала.
- `Packages/VektorCore/.../LaTeXNormalizer.swift` — нормализация частого вывода
  моделей: `\begin{array}{ll}` → `\begin{matrix}` (иначе `array` не поддерживается
  и вся формула пропадала), `\operatorname*`/`\operatorname` → `\mathrm`,
  `\boxed{X}` → `\overline{\underline{X}}` (рамки в typesetter нет, но содержимое
  остаётся видимым).
- `Math.canRender` + fallback в `NativeMathMarkdownView`: если команда всё же
  неизвестна, показывается исходный LaTeX моноширинным текстом, а не пустое место.

Проверка: macOS-стенд с теми же исходниками (`ImageRenderer`, шрифт из
`mathFonts.bundle`) отрисовал дроби, корни, суммы/интегралы с пределами, `cases`,
`pmatrix`, `array`-кусочную функцию, `\binom`, масштабируемые `\left…\right`,
`\boxed`, `\operatorname`, `aligned` и длинные суммы. Скриншот:
`~/Desktop/vektor-math-check.png`. Оговорка: `ImageRenderer` не рисует содержимое
`ScrollView`; чтобы увидеть display-формулы на стенде, использовалась копия view без
 ScrollView, а в приложении оставлен scroller.

### 12. Markdown: заголовки, списки, цитаты, таблицы

Раньше `AttributedString(markdown:)` обрабатывал только inline-разметку, поэтому
`### 6. …` печаталось вместе с решётками, а таблицы и списки не оформлялись.

- Новый `Packages/VektorCore/Sources/VektorCore/Markdown/MarkdownBlockParser.swift` —
  блочный парсер CommonMark-подмножества: ATX-заголовки (`#`…`######`), маркированные
  и нумерованные списки, цитаты (`>`), горизонтальные линии (`---`), fenced code,
  pipe-таблицы с выравниванием (`:---`, `:---:`, `---:`) и абзацы. Вложенные
  inline-стили и формулы внутри пунктов/ячеек сохраняются.
- `NativeMathMarkdownView` переписан на блочный рендер: заголовки получают
  соответствующий шрифт без символов `#`, списки — маркер/номер с отступом, цитаты —
  акцентную полосу, таблицы — `Grid` с заголовком, выравниванием колонок и
  чередующимся фоном, горизонтальные линии — `Divider`. Таблицы и код, как и
  display-формулы, лежат в горизонтальном `ScrollView`, поэтому длинная таблица на
  часах прокручивается, а не обрезается.
- Длинные inline-формулы (шире `maximumInlineMathWidth`: 300 pt на iPhone, 130 pt на
  часах) автоматически становятся отдельным display-блоком с горизонтальной
  прокруткой. Раньше такая формула оставалась внутри `InlineMathFlowLayout`, вылезала
  за край экрана и создавала «слепые зоны», которые нельзя было прокрутить.
- Проверено на macOS-стенде (`ImageRenderer`): заголовки, жирный/курсив, списки,
  цитаты, таблица с формулами в ячейках, код и длинная формула. Скриншоты:
  `~/Desktop/vektor-markdown-check.png`, `~/Desktop/vektor-table-check.png`.

### 14. Удаление чатов на часах

- `VektorWatch/WatchSettingsView.swift` — новый экран настроек (шестерёнка в списке
  чатов): удаление одного чата кнопкой-корзиной и **Delete all chats** с
  подтверждением. В основном списке также работает свайп влево → Delete.
- `WatchStore.deleteConversation` / `deleteAllConversations` останавливают стрим,
  если он относится к удаляемому чату, обновляют кэш и отправляют телефону
  `.deletedConversation` / `.deletedAllConversations`. Удалённые идентификаторы
  сохраняются как tombstones, поэтому поздний `snapshot`/`index` с телефона не
  воскрешает чат.
- `Vektor/Data/ChatRepository.swift` — `deleteConversation(id:)` и
  `deleteAllConversations()` (сообщения удаляются каскадом);
  `Vektor/App/AppModel.swift` обрабатывает новые envelope-кейсы.

### 15. Виброотклик и иконка приложения

- `WatchStore.completionTick` увеличивается в `finishStreaming` только при успешном
  завершении ответа. `WatchConversationThreadView` использует
  `.sensoryFeedback(.success, trigger: store.completionTick)`, поэтому вибро срабатывает
  в конце ответа, а не в момент отправки вопроса (старый триггер был `messages.count`).
- Иконка: `Vektor/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png`
  (чёрная V на белом, обрезанная по центру) добавлена в каталог ассетов. Так как
  `actool` в этой сборке не используется, `tools/build_ipa_unsigned.sh` генерирует
  legacy-иконки `AppIcon60x60@2x/@3x`, `AppIcon76x76@2x/@3x~ipad` и размеры для часов,
  кладёт их в корни обоих бандлов и добавляет `CFBundleIcons`/`CFBundleIconFiles` в
  `Info.plist`. После подписи/обычной Xcode-сборки та же картинка подхватится
  каталогом ассетов.

- Кнопки **настроек** и **нового чата** в списке теперь залитые и ярко-синие
  (`gearshape.fill`, `plus.circle.fill`, явный `Color(red:0.29,green:0.56,blue:1.0)`):
  контурные символы в цвете системного accent на чёрной навигационной панели часов
  были почти не видны.

### 16. Виджеты на циферблате

- Новый таргет-расширение `VektorWatchWidget/` (WidgetKit, watchOS 10+):
  - **Vektor** — маленькая круглая/угловая иконка с V; нажатие просто открывает
    приложение;
  - **New chat** — такая же иконка с плюсом; нажатие открывает приложение и сразу
    начинает новый чат с открытым полем ввода.
- Оба виджета — `accessoryCircular`/`accessoryCorner`, с `widgetURL("vektor://open")`
  и `widgetURL("vektor://new")` соответственно. В `VektorWatch/Info.plist` добавлен
  URL-схема `vektor`, а `WatchConversationListView.onOpenURL` обрабатывает
  `vektor://new` через тот же `startConversation()`, что и кнопка «+».
- `tools/build_ipa_unsigned.sh` собирает расширение отдельным бинарником под
  `arm64`/`arm64_32`, объединяет `lipo` и кладёт в
  `Payload/Vektor.app/Watch/VektorWatch.app/PlugIns/VektorWatchWidget.appex` с
  `NSExtensionPointIdentifier = com.apple.widgetkit-extension`.
- Ограничение: расширение, как и всё в IPA, не подписано. Sideloadly должен
  переподписать вложенный `.appex`; если он вырезает watch-расширения, виджеты на
  часах не появятся — это ограничение установщика, а не кода.

### 17. Синхронизация после переустановки

- `AppModel.publishSettingsToWatch()` теперь всегда отправляет индекс чатов
  (`shareIndex()`), а не только настройки. Свежеустановленные часы получают список
  сразу после `activationDidComplete`/`requestRefresh`.
- Новый envelope `.requestConversation`: при открытии чата на часах
  `WatchStore.requestSnapshot(for:)` просит у телефона полный транскрипт. Раньше
  чат, начатый на iPhone, мог открыться на часах пустым (в кэше была только строка
  индекса).
- `ConversationListView.onAppear` и изменение `watchReachable` также переотправляют
  индекс.

### 18. Счётчик 7 дней и напоминания об обновлении

- `Vektor/Platform/UpdateReminder.swift` — `@MainActor`-объект, который считает
  7-дневное окно бесплатной подписи. Старт берётся из даты создания бандла (установка);
  при переустановке более нового IPA счётчик автоматически начинается заново.
- В `Settings` появился раздел **Sideload**: «Update in N d», переключатель
  «Remind me to update» и кнопка «Start a new 7-day cycle» (ручной сброс после
  переподписи, если данные приложения сохранились).
- При первом запуске приложение запрашивает разрешение на уведомления
  (`UNUserNotificationCenter.requestAuthorization(.alert, .sound, .badge)`).
  Если разрешение уже выдано, планируются два локальных уведомления:
  за день до истечения срока и в последний день («Free provisioning expires
  tomorrow…» / «Vektor's 7 days are over…»). При отключённых уведомлениях раздел
  показывает это и кнопку открытия системных настроек.
- Если пользователь выключит тумблер, запланированные уведомления удаляются.
  Перезапуск приложения не создаёт дубликаты: перед планированием старые запросы
  снимаются по идентификаторам.

### 19. Кэш рендера Markdown/LaTeX

- `NativeMathMarkdownView` кэширует разобранные блоки (`NSCache`, ключ — текст +
  размеры формул/лимиты стиля). Повторная отрисовка того же сообщения (скролл,
  пересоздание view, смена настроек) больше не переразбирает Markdown.
- `Math.naturalSize` и `Math.canRender` в `VektorMathSupport.swift` получили
  собственные NSCache. Во время стрима ключ сообщения меняется на каждом токене, но
  уже готовые формулы внутри переразбора не измеряются и не парсятся заново — это
  заметно снижает стоимость длинных ответов с формулами.
- Стрим по-прежнему обновляется с троттлингом 80 мс на телефоне и часах, поэтому
  рендер не запускается на каждый байт.

### 20. Контекст и счётчик токенов

- `Packages/VektorCore/.../Model/TokenBudget.swift` — эвристическая оценка токенов
  (ASCII/кириллица, +4 на сообщение, +1100 на изображение) и
  `ChatContextBuilder.fit`: сохраняет системные сообщения и самые новые реплики,
  резервирует место под ответ (`gateway.maxTokens`), никогда не отправляет пустой
  запрос.
- `ChatViewModel` применяет обрезку перед каждым запросом и публикует
  `contextTokens/contextLimit/contextWasTrimmed`.
- Над композером появился счётчик `1.8k/8k`; при срабатывании обрезки рядом
  показывается «Older messages omitted», при >80 % заполнения счётчик краснеет.
- В `Settings → Context` выбирается бюджет: 4k/8k/16k/32k (по умолчанию 8k).
- Часы используют ту же обрезку с бюджетом 8k перед запросом, чтобы не упираться в
  контекст модели.
- Оценка токенов — именно оценка (без токенизатора), но консервативная.

### 21. Часы: ретрай и офлайн-очередь

- `StreamRetryPolicy` в `VektorCore` теперь общий для iPhone и часов: одна
  автоматическая повторная попытка до первого токена при обрыве, 5xx, нечитаемом
  ответе или пустом стриме; таймауты не повторяются.
- `WatchStore` слушает `NWPathMonitor`. Если сети нет, вопрос сразу ставится в
  очередь: в чате появляется «Waiting for network…» с кнопкой **Retry now**, а
  сообщение отправляется автоматически, как только связь возвращается.
- Очередь переживает перезапуск (хранится в `UserDefaults`), очищается при удалении
  чата и не дублируется. При обрыве после первого токена ответ по-прежнему
  помечается failed с ручным Retry, чтобы не отправить вопрос дважды.
- Это убирает «красный» failed-пузырь, когда часы остались без Wi-Fi/LTE.

### 22. Исправление «ошибки подключения» на часах

- Причина: `NWPathMonitor` на watchOS может сообщать `.unsatisfied`, когда часы
  выходят в сеть через спаренный iPhone по Bluetooth. Отправка блокировалась этим
  флагом, и сообщение либо зависало в «Waiting for network», либо показывало ошибку
  подключения.
- `WatchStore.send` теперь **всегда сначала пробует реальный запрос**; путь-монитор
  используется только как подсказка. Настоящие офлайн-ошибки по-прежнему ставятся в
  очередь.
- Очередь получила собственный таймер повторных попыток (4 с → 8 с → … → 60 с) и
  очищается при удалении чата. Это работает, даже если `NWPathMonitor` молчит.
- `StreamRetryPolicy` дополнительно считает `.badServerResponse` временной ошибкой, а
  `.dataNotAllowed`, `.internationalRoamingOff`, `.callIsActive` — офлайн-состоянием
  (очередь вместо красного failed).
- Если ошибка всё же останется, в ней будет виден текст системы; пришлите его —
  посмотрим конкретный домен/код.

### Проверка текущей сборки

`./tools/build_ipa_unsigned.sh` проходит; IPA содержит
`Payload/Vektor.app/Vektor` и `Payload/Vektor.app/Watch/VektorWatch.app/VektorWatch`
(`arm64_32 arm64`), оба бандла `code object is not signed at all`,
`plutil -lint` — OK. `_CodeSignature` и `embedded.mobileprovision` отсутствуют.
Размер IPA — 3 533 744 байт, sha256 —
`ddbbe9e75c93a06ce248d74dac05c3ee824d1ae97c92cef48e235ab47f6e8da1`.
`tools/validate_project.py` — `Static verification passed.`

## Изменения в генераторе проекта

`tools/generate_project.py` (сам `project.pbxproj` руками не правился):

1. `quote()` (строка ~50): без кавычек допускаются только `[A-Za-z0-9_./]`.
   - причина: `PRODUCT_NAME = $(TARGET_NAME)` писалось без кавычек, и Xcode считал
     `project.pbxproj` повреждённым (`parse error`).
2. Watch-таргет: `com.apple.product-type.application.watchapp2` → `com.apple.product-type.application`
   - причина: при `watchapp2` две команды сборки писали один и тот же бинарник
     (`Multiple commands produce …/VektorWatch.app/VektorWatch`).
     `application` + `SDKROOT = watchos` — это тип single-target watchOS-приложения в Xcode 14/15.

После изменений `plutil -lint` и `tools/validate_project.py` проходят.

## Отличия от сборки Xcode (осознанные)

- **Нет `Assets.car`.** Каталоги ресурсов содержат только `AccentColor` и `AppIcon` без
  картинок. `actool` для iOS-платформы требует iOS-симуляторный runtime, поэтому ассеты
  не компилировались. Следствие: акцентный цвет — системный (у проекта в ассетах
  `#2E66FA`, близкий к системному синему), иконки приложения нет (в каталоге нет изображений).
  На функциональность не влияет.
- **Нет подписи.** Ожидаемо для unsigned IPA: `codesign -dv` → `code object is not signed at all`.
- **App Group.** `SharedContainer` использует `group.com.vektor.shared`. В unsigned-сборке
  без entitlements контейнер группы недоступен: `UserDefaults(suiteName:)` падает на
  `.standard`, `containerURL(forSecurityApplicationGroupIdentifier:)` возвращает `nil`.
  Это ожидаемо и не «лечится» правками кода — нужна подпись с App Group.
  Синхронизация iPhone ↔ Watch через App Group в такой сборке работать не будет.

## Как повторить

```bash
cd ~/Vektor
./tools/build_ipa_unsigned.sh                # → ~/Desktop/Vektor-unsigned.ipa
./tools/build_ipa_unsigned.sh /path/out.ipa  # свой путь
```

Проверки, которые делает скрипт: `plutil -lint` обоих `Info.plist`, `zip`-листинг,
`lipo -info` watch-бинарника (должно быть `arm64_32 arm64`), `codesign -dv`
(должно быть «not signed»), размер и sha256.

## Прочее

- Каталог `build/` в корне проекта удалён: это были промежуточные артефакты
  неудачных попыток `xcodebuild`, включая битый `Info.plist`, из-за которого падал
  `validate_project.py`. На исходники не влияло.
- При первом прогоне `find` подхватывал AppleDouble-файлы `._*.swift` (появляются на
  сетевом/exFAT-томе) — в скрипте они исключены.
- `tools/validate_project.py` не пропускает AppleDouble-файлы `._*.swift`: после правки
  любого `.swift` на этом томе он падает с `UnicodeDecodeError`. Лечится
  `find . -name '._*' -delete` перед запуском; на сборку и на сам проект это не влияет.
