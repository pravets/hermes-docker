# hermes-docker

Docker-образ [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent) (пин на номерной релиз) с предустановленными CLI: **gh** (GitHub), **glab** (GitLab), **tea** (Gitea), **rclone** (синхронизация облаков), **tesseract** (OCR, языки `rus` + `eng`) — и docker-compose, готовый к подключению клиентов:

- [fathah/hermes-desktop](https://github.com/fathah/hermes-desktop) — через gateway API `http://<host>:8642`
- [rusty4444/ares](https://github.com/rusty4444/ares) — gateway `:8642` + dashboard `:9119` (клиент ждёт дашборд — смотрите примечание ниже)
- [Giton22/kyllene](https://github.com/Giton22/kyllene) — dashboard `:9119` (см. примечание)

> С hermes-agent **v1.0.0** встроенный дашборд (9119) deprecated и заменён **Webapp** — браузерным Hermes Desktop, который гейтвей сам раздаёт на порту **9120** (тот же sign-in: basic auth из `HERMES_DASHBOARD_BASIC_AUTH_*`). Клиенты, указывающие на 9119, пока могут работать, если поднять `HERMES_DASHBOARD=true` вручную, но мигрируйте на 9120.

Публикация: GitHub Actions → `ghcr.io/pravets/hermes-docker` (теги `master`, `sha-*`, релизные `vX.Y.Z` + `latest`).

## Быстрый старт

```bash
cp .env.example .env
# заполнить API_SERVER_KEY, HERMES_DASHBOARD_BASIC_AUTH_* и ключ провайдера модели
docker compose pull        # образ ghcr.io/pravets/hermes-docker:0.23.4 (HERMES_IMAGE_TAG в .env)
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

## Обновление версии hermes-agent

1. В `.env` и в `.github/workflows/docker.yml` поменять `HERMES_VERSION` (например `v0.23.5`).
2. Пуш в `master` → образ `master`; тег `v0.23.5` → образы `v0.23.5` + `latest`.

## Локальная сборка

```bash
docker compose build
# переопределить версии:
HERMES_VERSION=v0.23.4 GLAB_VERSION=1.133.0 docker compose build
```

Проверка CLI внутри образа:

```bash
docker run --rm ghcr.io/pravets/hermes-docker:latest sh -c \
  'gh --version && glab --version && tea --version && rclone version && tesseract --version && tesseract --list-langs'
```

## Как устроен образ

`Dockerfile` вендорит официальный Dockerfile hermes-agent (два изменения):

1. Стадия `hermes-src` скачивает тарбол hermes-agent по пину `HERMES_VERSION` — исходники не лежат в этом репозитории.
2. Финальная стадия `runtime-extras` ставит gh/glab/tea, rclone и tesseract (пины через ARG), добавляет cont-init-хук `010-webapp-config` (включает Webapp вместо deprecated дашборда) и объявляет `EXPOSE 8642 9120`.

### rclone

Ставится из апстрим-релиза (`downloads.rclone.org`, `.deb`, пин по версии + SHA256), а не из trixie: там 1.60.1 (2023). `rclone mount` **не работает** — контейнер запускается с `cap_drop: ALL` и `no-new-privileges`, без `/dev/fuse`; используйте `copy`/`sync`/`serve`/`check`.

### tesseract

`tesseract-ocr` + `tesseract-ocr-rus` + `tesseract-ocr-eng` из trixie, версия не пинуется (доверяем digest-пину base-образа). Ограничения:

- В trixie это 5.5.0, а CVE-2026-73066 (heap overflow при загрузке крафченого `.traineddata`) исправлен только в 5.5.3+, которого в trixie нет. Языковые модели у нас из образа, чужие `.traineddata` по умолчанию не загружаются; если нужно гонять пользовательские модели — дождитесь 5.5.3+ или собирайте tesseract самостоятельно.
- Другие языки добавляются строкой в тот же `apt-get install` в `runtime-extras` (например `tesseract-ocr-deu`).

Внутри контейнера s6-overlay управляет процессами: главный процесс — `hermes gateway` (CMD). Entrypoint официально-штатный (`entrypoint-dispatch.sh`), процессы падают на non-root пользователя `hermes`.
