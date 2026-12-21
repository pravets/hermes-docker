# hermes-docker

Docker-образ [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent) (пин на номерной релиз) с предустановленными CLI: **gh** (GitHub), **glab** (GitLab), **tea** (Gitea), **rclone** (синхронизация облаков), **tesseract** (OCR, языки `rus` + `eng`) — и docker-compose, готовый к подключению клиентов:

- [fathah/hermes-desktop](https://github.com/fathah/hermes-desktop) — через gateway API `http://<host>:8642`
- [rusty4444/ares](https://github.com/rusty4444/ares) — gateway `:8642` + dashboard `:9119` (клиент ждёт дашборд — смотрите примечание ниже)
- [Giton22/kyllene](https://github.com/Giton22/kyllene) — dashboard `:9119` (см. примечание)

> С hermes-agent **v1.0.0** встроенный дашборд (9119) deprecated и заменён **Webapp** — браузерным Hermes Desktop, который гейтвей сам раздаёт на порту **9120** (тот же sign-in: basic auth из `HERMES_DASHBOARD_BASIC_AUTH_*`). Клиенты, указывающие на 9119, пока могут работать, если поднять `HERMES_DASHBOARD=true` вручную, но мигрируйте на 9120.

Публикация: GitHub Actions → `ghcr.io/pravets/hermes-docker`. Номерные релизы имеют вид `<версия hermes>-<номер сборки>` (`1.0.0-1`, `1.0.0-2`, … — см. [Версии образа](#версии-образа)); сборки с ветки — `master` и `sha-*`, `latest` двигается на каждом релизном теге.

## Быстрый старт

```bash
cp .env.example .env
# заполнить API_SERVER_KEY, HERMES_DASHBOARD_BASIC_AUTH_* и ключ провайдера модели
docker compose pull        # образ ghcr.io/pravets/hermes-docker:1.0.0-2 (HERMES_IMAGE_TAG в .env)
docker compose up -d
```

Порты:

| Порт | Сервис | Авторизация |
|---|---|---|
| 8642 | Gateway API (OpenAI-совместимый, `/v1/chat/completions`, `/health`, WS JSON-RPC) | `Authorization: Bearer $API_SERVER_KEY` |
| 9120 | Webapp (браузерный Desktop; заменил дашборд 9119 в v1.0.0) | sign-in (basic auth `HERMES_DASHBOARD_BASIC_AUTH_*`) |

Данные hermes (config.yaml, .env, sessions, БД) — в volume `hermes-data` (`/opt/data`).

## Подключение клиентов

- **hermes-desktop**: Settings → Gateways → Remote gateway → URL `http://<host>:8642`, ключ = `API_SERVER_KEY`.
- **Браузер (встроенный Webapp)**: `http://<host>:9120`, вход по basic auth (`HERMES_DASHBOARD_BASIC_AUTH_USERNAME/PASSWORD`).
- **ares / kyllene**: рассчитаны на deprecated дашборд 9119 — с v1.0.0 он выключен в этом образе; обновите клиентов на gateway API 8642 или встроенный Webapp 9120.

> ⚠️ Без Caddy не публикуйте порты 8642/9120 напрямую в интернет — только LAN/Tailscale/VPN.

## SSL через Caddy (опционально)

В `.env` задать `HERMES_DOMAIN` и `HERMES_WEBAPP_DOMAIN` (DNS → этот хост), затем:

```bash
docker compose --profile caddy up -d
```

Caddy сам получит сертификаты Let's Encrypt: `https://$HERMES_DOMAIN` → gateway 8642, `https://$HERMES_WEBAPP_DOMAIN` → Webapp 9120 (WebSocket проксируется автоматически). Клиентам указывать https-URL.

## Безопасность и UID

Как устроена привилегия внутри контейнера (штатный механизм образа hermes-agent):

- Контейнер **стартует как root**, но это только bootstrap: s6-стадия `cont-init` ремапит встроенного пользователя `hermes` (UID 10000) на `HERMES_UID`/`HERMES_GID` (или `PUID`/`PGID`) и делает адресный chown `/opt/data`. После этого **каждый процесс** (gateway, webapp) дропается в этот non-root пользователя через `s6-setuidgid` — прикладной код root не исполняет.
- Дерево `/opt/hermes` (код, venv, CLI) — root-owned и read-only; всё мутабельное живёт в volume `/opt/data`.
- **Произвольный UID хоста**: `HERMES_UID=1000 HERMES_GID=1000` в `.env` — под файлы на bind-mount с хоста. Работает любой 1–65534. С named volume можно ничего не задавать.
- `docker run --user <uid>` upstream сознательно не поддерживается: bootstrap (usermod/chown/seed) требует root, при non-root старте скрипты fail-fast с понятным сообщением. Полностью non-root паттерн (OpenShift-style) из образа удалён авторами hermes-agent; наш образ его не патчит — та же причина, что и в [pravets/ekko-docker](https://github.com/pravets/ekko-docker).
- Hardening в compose: `no-new-privileges:true`, `cap_drop: ALL` + минимальный набор кап (`CHOWN, DAC_OVERRIDE, FOWNER, SETGID, SETUID, SYS_CHROOT`) для bootstrap-стадии. Если на вашей платформе что-то не взлетает, временно уберите `cap_drop`/`cap_add` из `docker-compose.yml` и сообщите issue.
- Сеть: без Caddy порты 8642/9120 держите в приватной сети/LAN или Tailscale; наружу — только через `--profile caddy` с TLS.

## Версии образа

Схема: `<версия hermes-agent>-<номер сборки>`, например `1.0.0-1`, `1.0.0-2`, `1.1.0-1`.

- **Номер сборки** — счётчик изменений нашего образа в рамках одной версии hermes-agent. Он живёт только в git-теге (`v1.0.0-2` → образ `1.0.0-2`) и сбрасывается на `1` при переходе на новую версию hermes-agent.
- **Опубликованный тег неизменяем.** Любая правка образа — это следующий номер, а не перезапись `1.0.0-1`. CI отдельным шагом падает, если такой тег уже есть в GHCR.
- Сборки с `master` публикуются как `master` и `sha-*`; номерного тега они не получают, `latest` двигается только релизным тегом.

Релиз:

1. Тег `v<версия hermes>-<номер сборки>`, например `v1.0.0-2`.
2. CI проверяет, что база тега совпадает с `ARG HERMES_VERSION` в `Dockerfile`, и что тега `1.0.0-2` ещё нет в GHCR.
3. Публикуются `1.0.0-2` + `latest` (+ `sha-*`).

## Обновление версии hermes-agent

1. Поменять `ARG HERMES_VERSION` и `HERMES_COMMIT` в `Dockerfile`, `HERMES_VERSION` в `.github/workflows/docker.yml` и в `.env.example`, дефолты `HERMES_VERSION`/`IMAGE_VERSION` (`<версия>-dev`) в `docker-compose.yml`; перенести в наш `Dockerfile` изменения официального Dockerfile между версиями (сравнить его на тегах).
2. Мерж в `master` → образ `master` (тег `1.1.0-dev` как label, не публикуется).
3. Тег `v1.1.0-1` → образы `1.1.0-1` + `latest`. Номер сборки начинается заново с `1`.

## Локальная сборка

```bash
docker compose build
# переопределить версии (номер релиза локально не публикуется, label будет 1.0.8-dev):
HERMES_VERSION=v1.0.8 IMAGE_VERSION=1.0.8-dev GLAB_VERSION=1.133.0 docker compose build
```

Проверка CLI внутри образа:

```bash
docker run --rm ghcr.io/pravets/hermes-docker:latest sh -c \
  'gh --version && glab --version && tea --version && rclone version && tesseract --version && tesseract --list-langs'
```

## Как устроен образ

`Dockerfile` вендорит официальный Dockerfile hermes-agent и меняет в нём немногое:

1. Стадия `hermes-src` скачивает тарбол hermes-agent по пину `HERMES_VERSION` — исходники не лежат в этом репозитории.
2. Финальная стадия `runtime-extras` ставит gh/glab/tea и rclone (пины через ARG), а также копирует tesseract, собранный из исходников в стадии `tesseract_build`; добавляет cont-init-хук `010-webapp-config` (включает Webapp вместо deprecated дашборда) и объявляет `EXPOSE 8642 9120`.
3. Из набора инструментов `pm` убраны `chromium` и `ffmpeg`: браузер вынесен в отдельный контейнер (см. «Браузер: Camoufox»), ffmpeg берётся из trixie.

### rclone

Ставится из апстрим-релиза (`downloads.rclone.org`, `.deb`, пин по версии + SHA256 отдельно для amd64 и arm64), а не из trixie: там 1.60.1 (2023). SHA256 — проверка целостности, не подлинности: при обновлении пина сверяйте хеш с PGP-подписанным `SHA256SUMS`.

`rclone mount` **не работает** — контейнер запускается с `cap_drop: ALL` и `no-new-privileges`, без `/dev/fuse`. Недоступны `mount`, `nfsmount` и `serve docker` (он тоже поднимает FUSE-mount). Работают `copy`, `sync`, `check`, `ls`, а из `serve` — сетевые варианты без FUSE: `serve http`, `serve webdav`, `serve s3`, `serve sftp`.

### tesseract

Пакет из trixie **не используется**: там 5.5.0, у которой на [Debian tracker](https://security-tracker.debian.org/tracker/source-package/tesseract) 14 открытых CVE и ни одного DSA: 73066 и 73067 исправлены в 5.5.3, 88047–88054 и 119338–119341 — в 5.5.4. Апстрим Linux-бинарей не публикует, поэтому tesseract собирается из исходников в стадии `tesseract_build` (сейчас 5.5.5):

- версия и SHA256 архива — ARG-пины (`TESSERACT_VERSION`, `TESSERACT_SHA256`), сейчас 5.5.5;
- сборка идёт против дистрибутивной Leptonica (trixie 1.84.1 ≥ требуемой 1.80) — так образ не тащит свою сборку libtiff/libpng/libjpeg; в рантайм ставится только `libleptonica6`;
- CLI линкуется статически (`BUILD_SHARED_LIBS=OFF`), поэтому в образ копируются только бинарь, конфиги и языковые модели — ни `.so`, ни заголовков, ни компилятора в финальном слое нет;
- языки: `eng` + `rus` из [tessdata_fast](https://github.com/tesseract-ocr/tessdata_fast) (рев 4.1.0, пин по SHA256), модели лежат в `/opt/tesseract/share/tessdata`, `TESSDATA_PREFIX` выставлен в образе; модели едут отдельным слоем, чтобы их обновление не перекомпилировало движок;
- `tesseract` попадает в `PATH` и обычных, и login-шеллов (`/etc/profile.d/tesseract.sh`) — иначе `bash -lic tesseract ...` (в т.ч. шелл terminal-инструмента) его не находил;
- SHA256 архива и моделей — та же оговорка, что у rclone: целостность, не подлинность. При обновлении пина сверяйте хеш с апстримом (подписанный релиз/тег);
- `LICENSE` tesseract и tessdata (Apache-2.0) кладутся в `/opt/tesseract/share/doc/`.

Сборка сама себя проверяет: `tesseract --version`, отсутствие `not found` в `ldd` бинаря (с падением слоя, а не молча) и наличие **обоих** языков (`grep -Fx eng`, `grep -Fx rus` по списку).

Другие языки — добавить в цикл загрузки в стадии `tesseract_build` (`for lang in eng rus deu`) вместе с их SHA256. Версия Leptonica идёт из apt и не пинуется: digest base-образа фиксирует файловую систему, но не состояние репозиториев trixie, поэтому пересборка может взять другую минорную версию.

Внутри контейнера s6-overlay управляет процессами: главный процесс — `hermes gateway` (CMD). Entrypoint официально-штатный (`entrypoint-dispatch.sh`), процессы падают на non-root пользователя `hermes`.

### ffmpeg

Ставится из trixie (`apt install ffmpeg`, 7.1.6) — `ffmpeg`, `ffprobe` и `ffplay` едут с общими `libav*`. Раньше `pm` тянул статическую сборку BtbN (9.0.1): три бинаря по ~146 МБ, 438 МБ распакованных — самый тяжёлый пункт набора инструментов.

Что это меняет: аудио-конвертация (TTS → ogg/opus, декод для STT) и `ffprobe` для видео-скиллов работают как раньше, `ffplay` тоже на месте. Разница только в версии и в том, что новые кодеки upstream-сборки не появятся до обновления дистрибутива.

Оговорка: lockfile `pm` по-прежнему считает ffmpeg обязательным инструментом, поэтому `hermes update` или скилл с `deps: [ffmpeg]` может докачать статическую сборку в `/opt/data`. Это volume, а не образ: PATH pm-стора приоритетнее `/usr/bin`, так что подхватится именно докачанная версия.

То же и с браузером: `hermes tools post-setup chromium` (или мастер настройки браузерного провайдера) при отсутствии baked-пути скачает pm-сборку Chromium в `/opt/data` — образ от этого не потяжелеет, но volume вырастет примерно на 400 МБ.

### Браузер: Camoufox вместо Chromium

Chromium в образе больше нет: `pm ensure` вызывается без `chromium`, `/etc/hermes/chromium-executable-path` не пишется (хук stage2 молчит, если файла нет). Вместо него — официальный плагин `camofox` и отдельный контейнер `camofox` в `docker-compose.yml`:

| | Где | Размер |
|---|---|---|
| hermes | наш образ | без браузера |
| camoufox-browser | `ghcr.io/jo-inc/camofox-browser` (sidecar, порт 9377, наружу не публикуется) | ~1.2 ГБ сжатых |

Sidecar пинится по digest мультиарх-индекса (`docker-compose.yml`), а не по плавающему `latest`: этот браузер ходит по сайтам от имени агента, подмена сборки под нами недопустима. Обновление — осознанная правка digest.

Состояние браузера (профили с cookies/localStorage, `cookies/`, `uploads/`, `traces/`) живёт в отдельном volume `camofox-data`. Образ sidecar'а ходит от root без `HOME`, поэтому в нём это `/root/.camofox`; без volume каждое пересоздание контейнера `camofox` (в т.ч. `docker compose up` после обновления digest) стирает логины. В volume лежат настоящие cookies — считайте его таким же чувствительным, как `hermes-data`. При смене digest проверьте путь по конфигу образа (`User`/`HOME`).

Camoufox — Firefox-форк и CDP не умеет, поэтому штатные браузерные инструменты hermes (`browser_exec`, CDP-тулы) в этом образе не работают. Плагин регистрирует свой тулсет `camofox` с `browser_*` и говорит с сервером по REST через `CAMOFOX_URL` (`http://camofox:9377` по умолчанию в compose).

Плагин ставится один раз на volume — плагины живут в `/opt/data`, не в образе:

```bash
docker compose up -d
docker compose exec hermes hermes plugins install camofox
docker compose exec hermes hermes camofox status
```

Браузер не нужен вовсе — поднимайте только `hermes` (`docker compose up -d hermes`), сервис `camofox` останется выключенным.
