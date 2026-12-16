# Vektor

Клиент для OpenAI-совместимых API на iPhone и Apple Watch.

![Vektor](docs/preview.png)

- **iOS 17.2+** (`Vektor`)
- **watchOS 10.2+** (`VektorWatch`)
- **SwiftUI**, SwiftData, Keychain, WatchConnectivity

## Возможности

- Потоковые ответы (SSE) с возможностью остановки и повтора
- Нативный рендеринг Markdown и LaTeX без WebView
- Отправка изображений, документов и голосовой ввод
- Несколько шлюзов с хранением токенов в Keychain и certificate pinning
- Автономная работа на Apple Watch и синхронизация с iPhone

## Структура

```text
Vektor/                  приложение для iPhone
VektorWatch/             приложение для Apple Watch
Packages/VektorCore/     общие модели, сеть, аудио, разбор Markdown/LaTeX
Packages/SwiftUIMath/    рендеринг математических формул
tools/                   генерация .xcodeproj, проверка и сборка unsigned IPA
docs/                    презентация и рендеры для README
```

## Сборка

В Xcode:

```sh
open Vektor.xcodeproj
```

Без подписи (unsigned `.ipa` для iOS + watchOS):

```sh
./tools/build_ipa_unsigned.sh
```

Перед первым запуском добавьте URL шлюза, модель и Bearer-токен в **Настройки → Шлюзы и модели**.
