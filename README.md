# dmrender

Обобщённая обёртка над Vulkan и Metal. Один цикл кадра, написанный поверх абстракций из
`render_pipeline/`, даёт одинаковую картинку на Windows и macOS — вся разница между бэкендами
остаётся внутри библиотеки.

```
render_pipeline/   публичный API: Device, SwapChain, CommandBuffer, Pipeline, GBuffer, GImage…
render_vulkan/     реализация на Vulkan   (Windows)
render_metal/      реализация на Metal    (macOS)
```

Ровно один бэкенд компилируется за конфигурацию, и выбор делается в `CMakeLists.txt` — ни в одном
файле, который подключает библиотеку, не нужен `#ifdef` по платформе.

## Сборка

```sh
git clone --recurse-submodules <url> dmrender
cd dmrender
cmake -S . -B build
cmake --build build --config Debug
```

Если репозиторий уже склонирован без подмодулей:

```sh
git submodule update --init --recursive
```

Требуется CMake 3.20+, компилятор с C++20, и на Windows — Vulkan SDK.

| Опция | По умолчанию | Что делает |
| --- | --- | --- |
| `DMRENDER_VALIDATION` | `OFF` | слой валидации Vulkan |
| `DMRENDER_BUILD_SAMPLES` | `OFF` | примеры, если каталог `samples/` присутствует |
| `DMRENDER_GLFW_DIR` | `external/glfw` | указать свою копию GLFW |
| `DMRENDER_IMGUI_DIR` | `external/imgui` | указать свою копию Dear ImGui |

## Подключение

Три способа, в порядке от самого удобного для локальной работы.

**`add_subdirectory`** — когда обёртка лежит рядом с приложением:

```cmake
add_subdirectory(../dmrender dmrender)
target_link_libraries(MyApp PRIVATE dmrender::dmrender glfw imgui)
```

**`FetchContent`** — когда её нужно забрать из git:

```cmake
include(FetchContent)
FetchContent_Declare(dmrender
        GIT_REPOSITORY <url>
        GIT_TAG        main)
FetchContent_MakeAvailable(dmrender)
target_link_libraries(MyApp PRIVATE dmrender::dmrender glfw imgui)
```

**`find_package`** — после установки:

```sh
cmake --install build --prefix /path/to/prefix
```

```cmake
find_package(dmrender REQUIRED)
target_link_libraries(MyApp PRIVATE dmrender::dmrender)
```

Во всех случаях `glfw` и `imgui` указываются отдельно, потому что приложение обращается к ним
напрямую: оно само создаёт окно и рисует свой интерфейс. Библиотека их не навязывает через свой
интерфейс — ни один публичный заголовок не подключает ни `GLFW/glfw3.h`, ни `imgui.h`.

## Что именно публично

`render_pipeline/*.hpp` — и больше ничего. `GLFWwindow` в них объявлен вперёд (`struct GLFWwindow;`),
без подключения заголовков GLFW; заголовки бэкендов приватны и не устанавливаются.

Оба написания включений работают:

```cpp
#include "Device.hpp"           // как в исходном проекте
#include <dmrender/Device.hpp>  // после install
```

## Зависимость от GLFW и ImGui

Сознательное решение, а не недосмотр.

`helper::createSurface()` принимает `GLFWwindow*`: окно создаёт приложение, а превращение окна в
поверхность отличается между Vulkan и Metal ровно настолько, чтобы это стоило спрятать здесь.

Интеграция ImGui живёт в библиотеке по той же причине: `imgui_impl_vulkan` и `imgui_impl_metal` —
именно тот бэкенд-специфичный код, от которого обёртка избавляет приложение. Приложение вызывает
`helper::initImgui()`, `newFrameImgui()`, `renderInternalImgui()`, `shutdownImgui()` и не знает, что
под ними.

Цель — один общий контекст ImGui и одна сборка GLFW на приложение и библиотеку. Поэтому цели
`glfw` и `imgui` создаются только если их ещё нет: если приложение уже собрало свои, используются
они.

## Документация

- [`docs/PIPELINE.ru.md`](docs/PIPELINE.ru.md) — как один кадр ложится на два бэкенда
- [`docs/API.ru.md`](docs/API.ru.md) — справочник по публичному API
- [`docs/book/`](docs/book/README.ru.md) — книга о том, как обёртка устроена изнутри: от
  фундамента и первого кадра до памяти, текстур, проходов, производительности и ловушек

Примеры в документации ссылаются на приложение-просмотрщик, из которого библиотека была выделена;
оно живёт в отдельном репозитории.

## История

Библиотека выделена из монорепозитория, где лежала вместе с приложением. История коммитов
`render_pipeline/`, `render_vulkan/` и `render_metal/` перенесена целиком — `git log` и `git blame`
работают. У документации история осталась в исходном репозитории.
