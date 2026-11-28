# hermes-docker

Docker-образ [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent) (пин на номерной релиз) с предустановленными CLI: **gh** (GitHub), **glab** (GitLab), **tea** (Gitea) — и docker-compose, готовый к подключению клиентов:

- [fathah/hermes-desktop](https://github.com/fathah/hermes-desktop) — через gateway API `http://<host>:8642`
- [rusty4444/ares](https://github.com/rusty4444/ares) — gateway `:8642` + dashboard `:9119`
- [Giton22/kyllene](https://github.com/Giton22/kyllene) — dashboard `:9119`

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
| 8642 | Gateway API (OpenAI-совместимый, `/v1/chat/completions`, WS JSON-RPC) | `Authorization: Bearer $API_SERVER_KEY` |
| 9119 | Dashboard (`/api/status`, WS `/api/ws`) | basic auth |

Данные hermes (config.yaml, .env, sessions, БД) — в volume `hermes-data` (`/opt/data`).

## Подключение клиентов

- **hermes-desktop**: Settings → Gateways → Remote gateway → URL `http://<host>:8642`, ключ = `API_SERVER_KEY`.
- **ares**: Host `http://<host>:8642` (gateway) и `http://<host>:9119` (dashboard), логин/пароль basic auth.
- **kyllene**: адрес dashboard `http://<host>:9119`, логин/пароль dashboard.

> ⚠️ Без Caddy не публикуйте порты 8642/9119 напрямую в интернет — только LAN/Tailscale/VPN.

## SSL через Caddy (опционально)

В `.env` задать `HERMES_DOMAIN` и `HERMES_DASHBOARD_DOMAIN` (DNS → этот хост), затем:

```bash
docker compose --profile caddy up -d
```

Caddy сам получит сертификаты Let's Encrypt: `https://$HERMES_DOMAIN` → gateway 8642, `https://$HERMES_DASHBOARD_DOMAIN` → dashboard 9119 (WebSocket проксируется автоматически). Клиентам указывать https-URL.

## Безопасность и UID

Как устроена привилегия внутри контейнера (штатный механизм образа hermes-agent):

- Контейнер **стартует как root**, но это только bootstrap: s6-стадия `cont-init` ремапит встроенного пользователя `hermes` (UID 10000) на `HERMES_UID`/`HERMES_GID` (или `PUID`/`PGID`) и делает адресный chown `/opt/data`. После этого **каждый процесс** (gateway, dashboard) дропается в этот non-root пользователя через `s6-setuidgid` — прикладной код root не исполняет.
- Дерево `/opt/hermes` (код, venv, CLI) — root-owned и read-only; всё мутабельное живёт в volume `/opt/data`.
- **Произвольный UID хоста**: `HERMES_UID=1000 HERMES_GID=1000` в `.env` — под файлы на bind-mount с хоста. Работает любой 1–65534. С named volume можно ничего не задавать.
- `docker run --user <uid>` upstream сознательно не поддерживается: bootstrap (usermod/chown/seed) требует root, при non-root старте скрипты fail-fast с понятным сообщением. Полностью non-root паттерн (OpenShift-style) из образа удалён авторами hermes-agent; наш образ его не патчит — та же причина, что и в [pravets/ekko-docker](https://github.com/pravets/ekko-docker).
- Hardening в compose: `no-new-privileges:true`, `cap_drop: ALL` + минимальный набор кап (`CHOWN, DAC_OVERRIDE, FOWNER, SETGID, SETUID, SYS_CHROOT`) для bootstrap-стадии. Если на вашей платформе что-то не взлетает, временно уберите `cap_drop`/`cap_add` из `docker-compose.yml` и сообщите issue.
- Сеть: без Caddy порты 8642/9119 держите в приватной сети/LAN или Tailscale; наружу — только через `--profile caddy` с TLS.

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
docker run --rm ghcr.io/pravets/hermes-docker:latest sh -c 'gh --version && glab --version && tea --version'
```

## Как устроен образ

`Dockerfile` вендорит официальный Dockerfile hermes-agent (два изменения):

1. Стадия `hermes-src` скачивает тарбол hermes-agent по пину `HERMES_VERSION` — исходники не лежат в этом репозитории.
2. Финальная стадия `runtime-extras` ставит gh/glab/tea (пины через ARG) и объявляет `EXPOSE 8642 9119`.

Внутри контейнера s6-overlay управляет процессами: главный процесс — `hermes gateway` (CMD), dashboard — s6-сервис при `HERMES_DASHBOARD=true`. Entrypoint официально-штатный (`entrypoint-dispatch.sh`), процессы падают на non-root пользователя `hermes`.
