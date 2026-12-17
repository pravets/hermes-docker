# Vendored from NousResearch/hermes-agent (official Dockerfile at tag HERMES_VERSION)
# with these local changes:
#   1. A `hermes-src` stage downloads the pinned hermes-agent release tarball,
#      and every context-relative COPY reads from that stage instead of the
#      build context (so this repo ships no hermes sources itself).
#   2. A final `runtime-extras` stage adds gh, glab (GitLab CLI), tea (Gitea
#      CLI), rclone and tesseract (the latter built from source in its own
#      `tesseract_build` stage), plus EXPOSE for the gateway API (8642) and
#      Webapp (9120).

# Debian 13 still ships SQLite 3.46.1, which contains the upstream WAL-reset
# corruption bug. Build a pinned shared library for the runtime image instead
# of relying on a distro backport that trixie does not currently provide.
# See #70480 and https://sqlite.org/wal.html#walresetbug.
# Pinned by the multi-arch index digest: uv and node already come from pm's
# sha-verified lock, and a tag alone would let the base drift under them.


# ---------- Pinned hermes-agent sources ----------
FROM alpine:3.21 AS hermes-src
ARG HERMES_VERSION=v1.0.6
# Commit SHA of the HERMES_VERSION tag (peeled if annotated); feeds
# install-stamp.json. CI derives it automatically; bump when HERMES_VERSION changes.
ARG HERMES_COMMIT=bfc3c81caa2837c53baa6930c3c9a458b1c0acc0
RUN apk add --no-cache python3 ca-certificates curl && \
    curl -fsSL --retry 3 -o /tmp/src.tar.gz \
        "https://github.com/NousResearch/hermes-agent/archive/refs/tags/${HERMES_VERSION}.tar.gz" && \
    mkdir /src && \
    tar -xzf /tmp/src.tar.gz -C /src --strip-components=1 && \
    rm /tmp/src.tar.gz && \
    cd /src && \
    # Upstream CI runs scripts/write_install_stamp.py before `docker build`;
    # without it the runtime reports version "unknown" (Dockerfile's fallback
    # stamp has no baseVersion). Generate the full stamp here so /health and
    # `hermes dump` report the real release. The commit SHA comes in via
    # HERMES_COMMIT (CI resolves it from the tag); bump it together with
    # HERMES_VERSION when pinning a new release.
    python3 scripts/write_install_stamp.py \
        --output /src/install-stamp.json \
        --commit "${HERMES_COMMIT}" \
        --base-version "${HERMES_VERSION#v}" \
        --distance 0 \
        --source ci --distribution docker --update-mechanism external

FROM debian:trixie-20261020@sha256:4c25275446ca371766b8b093c696782eabce06263fccacb8d5d813b3dc44b308 AS sqlite_build
ARG SQLITE_AUTOCONF_VERSION=3530400
ARG SQLITE_SHA256=0e9483900e92cd5de8fd48d16bf9200145a61f7fd5be542a5ac81d8a9516eb9c
RUN apt-get -o Acquire::Retries=3 update && \
    apt-get -o Acquire::Retries=3 install -y --no-install-recommends \
        build-essential ca-certificates curl && \
    rm -rf /var/lib/apt/lists/* && \
    (curl -fsSL --retry 1 --retry-all-errors --connect-timeout 15 --max-time 60 \
        -o /tmp/sqlite.tar.gz \
        "https://sqlite.org/2026/sqlite-autoconf-${SQLITE_AUTOCONF_VERSION}.tar.gz" || \
     curl -fsSL --retry 3 --retry-all-errors --connect-timeout 15 --max-time 120 \
        -o /tmp/sqlite.tar.gz \
        "https://sources.buildroot.net/sqlite/sqlite-autoconf-${SQLITE_AUTOCONF_VERSION}.tar.gz") && \
    printf '%s  %s\n' "${SQLITE_SHA256}" /tmp/sqlite.tar.gz > /tmp/sqlite.sha256 && \
    sha256sum -c /tmp/sqlite.sha256 && \
    tar -xzf /tmp/sqlite.tar.gz -C /tmp && \
    cd "/tmp/sqlite-autoconf-${SQLITE_AUTOCONF_VERSION}" && \
    CFLAGS="-O2 \
        -DSQLITE_ENABLE_FTS3 \
        -DSQLITE_ENABLE_FTS3_PARENTHESIS \
        -DSQLITE_ENABLE_FTS4 \
        -DSQLITE_ENABLE_FTS5 \
        -DSQLITE_ENABLE_RTREE \
        -DSQLITE_ENABLE_GEOPOLY \
        -DSQLITE_ENABLE_COLUMN_METADATA \
        -DSQLITE_ENABLE_UNLOCK_NOTIFY \
        -DSQLITE_ENABLE_DBSTAT_VTAB \
        -DSQLITE_ENABLE_DBPAGE_VTAB \
        -DSQLITE_ENABLE_MATH_FUNCTIONS \
        -DSQLITE_ENABLE_PREUPDATE_HOOK \
        -DSQLITE_ENABLE_SESSION \
        -DSQLITE_SECURE_DELETE \
        -DSQLITE_THREADSAFE=1 \
        -DSQLITE_MAX_VARIABLE_NUMBER=250000" \
        ./configure --prefix=/opt/sqlite-fixed --disable-static && \
    make -j"$(nproc)" && \
    make install

# ---------- Tesseract OCR (built from source) ----------
# Upstream publishes no Linux binaries, and trixie's tesseract 5.5.0 has 14 open
# CVEs on the Debian tracker, none of them fixed there ("no DSA"): 73066/73067
# are fixed upstream in 5.5.3, 88047-88054 and 119338-119341 in 5.5.4. We build
# the current release (5.5.5) against the distro's Leptonica (trixie 1.84.1 >=
# required 1.80), so the engine is current while the image keeps the distro's
# image-format libraries instead of bundling its own.
# BUILD_SHARED_LIBS=OFF links the CLI statically: the runtime image gets one
# self-contained binary plus the language models, never the toolchain.
FROM debian:trixie-20261020@sha256:4c25275446ca371766b8b093c696782eabce06263fccacb8d5d813b3dc44b308 AS tesseract_build
ARG TESSERACT_VERSION=5.5.5
ARG TESSERACT_SHA256=b02cf6f37cfc95be5bf7e4b2d39e51997b1ac41f7beb4e2bd16777bb67561c79
# tessdata_fast (integer LSTM models): smaller and ~2x faster than tessdata_best.
ARG TESSDATA_FAST_REV=4.1.0
ARG TESSDATA_ENG_SHA256=7d4322bd2a7749724879683fc3912cb542f19906c83bcc1a52132556427170b2
ARG TESSDATA_RUS_SHA256=e16e5e036cce1d9ec2b00063cf8b54472625b9e14d893a169e2b0dedeb4df225
RUN apt-get -o Acquire::Retries=3 update && \
    apt-get -o Acquire::Retries=3 install -y --no-install-recommends \
        build-essential cmake pkg-config libleptonica-dev ca-certificates curl && \
    rm -rf /var/lib/apt/lists/* && \
    curl -fsSL --retry 3 -o /tmp/tesseract.tar.gz \
        "https://github.com/tesseract-ocr/tesseract/archive/refs/tags/${TESSERACT_VERSION}.tar.gz" && \
    printf '%s  %s\n' "${TESSERACT_SHA256}" /tmp/tesseract.tar.gz > /tmp/tesseract.sha256 && \
    sha256sum -c /tmp/tesseract.sha256 && \
    mkdir -p /tmp/src && \
    tar -xzf /tmp/tesseract.tar.gz -C /tmp/src --strip-components=1 && \
    # Training tools, libcurl and libarchive support are not needed at runtime;
    # disabling them keeps the shared library's dependency set to Leptonica.
    cmake -S /tmp/src -B /tmp/build \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX=/opt/tesseract \
        -DBUILD_SHARED_LIBS=OFF \
        -DBUILD_TRAINING_TOOLS=OFF \
        -DINSTALL_CONFIGS=ON \
        -DDISABLE_CURL=ON \
        -DDISABLE_ARCHIVE=ON && \
    cmake --build /tmp/build -j"$(nproc)" && \
    cmake --install /tmp/build && \
    # BUILD_SHARED_LIBS=OFF links the CLI statically against libtesseract, so
    # only bin/ and share/ are needed at runtime: drop the static archive,
    # headers, cmake and pkgconfig files that `cmake --install` also wrote.
    rm -rf /opt/tesseract/include /opt/tesseract/lib && \
    strip --strip-unneeded /opt/tesseract/bin/tesseract && \
    install -Dm0644 /tmp/src/LICENSE /opt/tesseract/share/doc/tesseract/LICENSE && \
    rm -rf /tmp/src /tmp/build /tmp/tesseract.tar.gz /tmp/tesseract.sha256

# Language models are a separate layer: bumping a model must not invalidate the
# ~2 minute tesseract compile above. Both projects are Apache-2.0, so the model
# licence ships next to the data.
RUN set -eu; \
    mkdir -p /opt/tesseract/share/tessdata /opt/tesseract/share/doc/tessdata; \
    for lang in eng rus; do \
        curl -fsSL --retry 3 -o "/opt/tesseract/share/tessdata/${lang}.traineddata" \
            "https://github.com/tesseract-ocr/tessdata_fast/raw/${TESSDATA_FAST_REV}/${lang}.traineddata"; \
    done; \
    curl -fsSL --retry 3 -o /opt/tesseract/share/doc/tessdata/LICENSE \
        "https://github.com/tesseract-ocr/tessdata_fast/raw/${TESSDATA_FAST_REV}/LICENSE"; \
    printf '%s  %s\n' "${TESSDATA_ENG_SHA256}" /opt/tesseract/share/tessdata/eng.traineddata \
                      "${TESSDATA_RUS_SHA256}" /opt/tesseract/share/tessdata/rus.traineddata > /tmp/tessdata.sha256; \
    sha256sum -c /tmp/tessdata.sha256; \
    rm /tmp/tessdata.sha256

# Same digest as sqlite_build: the built libsqlite must match this libc.
FROM debian:trixie-20261020@sha256:4c25275446ca371766b8b093c696782eabce06263fccacb8d5d813b3dc44b308 AS runtime_base

# Disable Python stdout buffering to ensure logs are printed immediately.
# Do not write .pyc files at runtime: /opt/hermes is immutable in the
# published container and writable state belongs under /opt/data.
ENV PYTHONUNBUFFERED=1
ENV PYTHONDONTWRITEBYTECODE=1

# This image bakes no browser: browsing goes through the Camoufox sidecar (see
# docker-compose.yml and the README). The store root is still exported because
# pm writes every tool there, so a browser that pm installs later (an explicit
# `hermes tools post-setup chromium` into /opt/data) lands where Playwright and
# the browser tool look for it even before pm composes tool env.
ENV PLAYWRIGHT_BROWSERS_PATH=/opt/hermes/tools

# Install system dependencies in one layer, clear APT cache.
# tini was previously PID 1 to reap orphaned zombie processes (MCP stdio
# subprocesses, git, bun, etc.) that would otherwise accumulate when hermes
# ran as PID 1. See #15012. Phase 2 of the s6-overlay supervision plan
# replaces tini with s6-overlay's /init (PID 1 = s6-svscan), which reaps
# zombies non-blockingly on SIGCHLD and additionally supervises the main
# hermes process, the dashboard, and per-profile gateways.
# The second package list is the shared libraries the pinned Chromium links
# against. `npx playwright install --with-deps` used to apt-install them as
# a side effect; pm stages the pinned browser instead (below), so the libs
# must be declared here. The list is the `ldd ... | grep "not found"` set of
# the pinned chrome binary in this base image, mapped to trixie package
# names (see .hermes/plans/termux-removal-commit-spec.md).
# tmux backs the hermes-agent skill's interactive spawning recipe; the runtime
# user cannot apt-get it later (no root, and the root fs resets on restart).
# ffmpeg is taken from the distro here (7.1.6, shared libav*) instead of pm's
# static BtbN build: the same audio work (TTS -> ogg/opus, STT decode, ffprobe
# for video skills) for tens of MB of packages instead of 438 MB of
# self-contained binaries. pm may still fetch its own build into /opt/data if a
# skill declares `deps: [ffmpeg]`; that is a volume concern, not an image one.
RUN apt-get -o Acquire::Retries=3 update && \
    apt-get -o Acquire::Retries=3 install -y --no-install-recommends \
    ca-certificates curl iputils-ping python3 python-is-python3 gcc g++ make cmake python3-dev python3-venv libffi-dev libolm-dev libatomic1 procps git openssh-client docker-cli xz-utils tmux ffmpeg \
    libasound2t64 libatk-bridge2.0-0t64 libatk1.0-0t64 libatspi2.0-0t64 libcairo2 libcups2t64 libdbus-1-3 libgbm1 libglib2.0-0t64 libnspr4 libnss3 libpango-1.0-0 libx11-6 libxcb1 libxcomposite1 libxdamage1 libxext6 libxfixes3 libxkbcommon0 libxrandr2 && \
    rm -rf /var/lib/apt/lists/*

# Bot Screen (opt-in): PACKAGES["apt"] from tools/bot_desktop/runtime.py plus apt
# `chromium` for the restricted-userns sandbox fallback. PM already stages
# pinned full Chromium for both variants; no separate Playwright install.
# Nothing starts
# at boot. docker.yml builds both variants and publishes these packages under
# the `-desktop` tags: hosted sandboxes pull a prebuilt image and never run a
# build, and cannot apt at run time either (unprivileged, no sudo). Only this
# build step needs root —
# Xvnc is a userspace X server, so the runtime user can drive it.
#   docker build --build-arg HERMES_BOT_DESKTOP=1 .
ARG HERMES_BOT_DESKTOP=0
RUN if [ "$HERMES_BOT_DESKTOP" = "1" ]; then \
        apt-get -o Acquire::Retries=3 update && \
        DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=3 install -y --no-install-recommends \
        tigervnc-standalone-server xfce4-panel xfwm4 xfdesktop4 xfce4-settings xfce4-terminal \
        dbus-x11 x11-xserver-utils x11-utils x11-xkb-utils xauth fonts-dejavu-core chromium && \
        rm -rf /var/lib/apt/lists/*; \
    fi

# Prefer the fixed SQLite over Debian's vulnerable libsqlite3.so.0. Keep the
# public library name stable so both the system interpreter and the uv-created
# venv resolve the replacement without changing Python import paths.
COPY --from=sqlite_build /opt/sqlite-fixed/lib/libsqlite3.so.3.53.4 /usr/local/lib/
RUN ln -sf libsqlite3.so.3.53.4 /usr/local/lib/libsqlite3.so.0 && \
    ln -sf libsqlite3.so.3.53.4 /usr/local/lib/libsqlite3.so && \
    printf '/usr/local/lib\n' > /etc/ld.so.conf.d/000-sqlite-fixed.conf && \
    ldconfig && \
    python3 -c "import sqlite3, sys; \
v = sqlite3.sqlite_version_info; \
sys.exit(f'linked SQLite {sqlite3.sqlite_version} still has the WAL-reset bug') if v < (3, 51, 3) else None; \
db = sqlite3.connect(':memory:'); \
db.execute(\"CREATE VIRTUAL TABLE docs USING fts5(content, tokenize='trigram')\"); \
db.execute(\"INSERT INTO docs VALUES ('hermes')\"); \
sys.exit('SQLite FTS5 trigram self-test failed') if db.execute(\"SELECT count(*) FROM docs WHERE docs MATCH 'erm'\").fetchone()[0] != 1 else None; \
db.close()"

# ---------- s6-overlay install ----------
# s6-overlay provides supervision for the main hermes process, the dashboard,
# and per-profile gateways. /init becomes PID 1 below — see ENTRYPOINT.
#
# Multi-arch: BuildKit auto-populates TARGETARCH (amd64 / arm64). s6-overlay
# uses tarball names keyed on the kernel arch string (x86_64 / aarch64), so
# we map between them inline. The noarch + symlinks tarballs are
# architecture-independent and reused as-is.
#
# We use `curl` instead of `ADD` for ALL three tarballs: `ADD` evaluates its
# URL at parse time (no ARG / TARGETARCH substitution) and — critically for
# CI reliability — cannot retry, so a single GitHub-release CDN blip fails
# the whole 15-45 min build. curl -fsSL --retry 3 self-heals those blips,
# and every tarball is still checksum-verified below before extraction.
ARG TARGETARCH
ARG S6_OVERLAY_VERSION=3.2.3.0
ARG S6_OVERLAY_NOARCH_SHA256=b720f9d9340efc8bb07528b9743813c836e4b02f8693d90241f047998b4c53cf
ARG S6_OVERLAY_X86_64_SHA256=a93f02882c6ed46b21e7adb5c0add86154f01236c93cd82c7d682722e8840563
ARG S6_OVERLAY_AARCH64_SHA256=0952056ff913482163cc30e35b2e944b507ba1025d78f5becbb89367bf344581
ARG S6_OVERLAY_SYMLINKS_SHA256=a60dc5235de3ecbcf874b9c1f18d73263ab99b289b9329aa950e8729c4789f0e
RUN set -eu; \
    case "${TARGETARCH:-amd64}" in \
        amd64) s6_arch="x86_64"; s6_arch_sha="${S6_OVERLAY_X86_64_SHA256}" ;; \
        arm64) s6_arch="aarch64"; s6_arch_sha="${S6_OVERLAY_AARCH64_SHA256}" ;; \
        *) echo "Unsupported TARGETARCH=${TARGETARCH} for s6-overlay" >&2; exit 1 ;; \
    esac; \
    base="https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}"; \
    curl -fsSL --retry 3 -o /tmp/s6-overlay-noarch.tar.xz \
        "${base}/s6-overlay-noarch.tar.xz"; \
    curl -fsSL --retry 3 -o /tmp/s6-overlay-symlinks-noarch.tar.xz \
        "${base}/s6-overlay-symlinks-noarch.tar.xz"; \
    curl -fsSL --retry 3 -o /tmp/s6-overlay-arch.tar.xz \
        "${base}/s6-overlay-${s6_arch}.tar.xz"; \
    { \
        printf '%s  %s\n' "${S6_OVERLAY_NOARCH_SHA256}" /tmp/s6-overlay-noarch.tar.xz; \
        printf '%s  %s\n' "${s6_arch_sha}" /tmp/s6-overlay-arch.tar.xz; \
        printf '%s  %s\n' "${S6_OVERLAY_SYMLINKS_SHA256}" /tmp/s6-overlay-symlinks-noarch.tar.xz; \
    } > /tmp/s6-overlay.sha256; \
    sha256sum -c /tmp/s6-overlay.sha256; \
    tar -C / -Jxpf /tmp/s6-overlay-noarch.tar.xz; \
    tar -C / -Jxpf /tmp/s6-overlay-arch.tar.xz; \
    tar -C / -Jxpf /tmp/s6-overlay-symlinks-noarch.tar.xz; \
    rm /tmp/s6-overlay-*.tar.xz /tmp/s6-overlay.sha256

# #34192 / #66679: backward-compat shim for orchestration templates that
# still reference the legacy /usr/bin/tini entrypoint (Hostinger's
# 'Hermes WebUI' catalog, NAS compose projects that preserve an old
# entrypoint on image update, etc.). A plain symlink to /init made the
# path exist, but forwarded tini flags like `-g` into s6-overlay's
# rc.init as the container CMD (`rc.init: 91: -g: not found`) and
# boot-looped any `restart: unless-stopped` deploy. The shim strips the
# tini CLI surface, then exec's /init + main-wrapper — see
# docker/tini-shim.sh. Safe to drop once the affected catalogs are
# updated.
COPY --from=hermes-src --chmod=0755 /src/docker/tini-shim.sh /usr/bin/tini

# Non-root user for runtime; UID can be overridden via HERMES_UID at runtime
RUN useradd -u 10000 -m -d /opt/data hermes


WORKDIR /opt/hermes

# ---------- Pinned toolchain from pm/lock.json (single authority) ----------
# The image used to assemble uv from a second authority — an astral image
# tag (ghcr.io/astral-sh/uv:0.11.6-python3.13-trixie) that had already
# drifted to 0.11.6 while pm/lock.json pinned uv 0.12.3. That is exactly
# the two-authorities failure the pm design exists to end. The image is now
# a pin consumer: the stdlib-only pm provisioner reads pm/lock.json and
# stages the pinned uv + full Chromium (sha256-verified at
# download — the same code path pm.sh/pm.ps1 and the desktop payload use)
# into the image's own runtime dir, a self-contained store baked under
# /opt/hermes, outside the /opt/data volume so it survives the overlay.
# PM alone resolves the pinned uv for dependency preparation; build consumers
# receive Python environments, never an installer executable.
#
# Chromium is NOT staged in this image: browsing runs against the Camoufox
# sidecar (see docker-compose.yml), so neither the browser tree nor
# /etc/hermes/chromium-executable-path exists here. stage2-hook.sh is quiet
# when that file is absent, and hermes_cli/browser_runtime.py reports the
# browser through the `camofox` toolset instead. The upstream rationale for
# staging a browser here was that `npx playwright install` fetched whatever
# revision the npm-resolved playwright wanted, unverified, and recorded no
# fact — that concern does not apply to a browser that is a separate service.
ENV HERMES_RUNTIME_DIR=/opt/hermes/tools
COPY --from=hermes-src /src/pm/ pm/
# pm's lazy imports resolve get_default_hermes_root()/project_venv_dir()
# from hermes_constants (stdlib-only) at install time — a sealed-stage
# `python3 -m pm.cli install` fails with "No module named
# 'hermes_constants'" without it on the path. Copy the module next to pm.
COPY --from=hermes-src /src/hermes_constants.py hermes_constants.py
# PM imports the shared stdlib locking owner before deps exist.
COPY --from=hermes-src /src/hermes_cli/__init__.py /src/hermes_cli/runtime_state.py hermes_cli/
COPY --from=hermes-src /src/scripts/bundles/payload.py scripts/bundles/payload.py
RUN set -eu; \
    # Chromium is deliberately NOT provisioned: browsing goes through the
    # Camofox plugin (official `camofox` plugin, browser_* tools in the
    # `camofox` toolset) against a separate camofox-browser server, which keeps
    # ~413 MB of Chromium out of this image. ffmpeg is the distro package.
    python3 -c 'from pm import ensure; [ensure(name, explicit=True) for name in ("uv", "npm", "ripgrep")]'; \
    python3 -c 'from pathlib import Path; from pm import installed_package; [Path("/usr/local/bin", command).symlink_to(installed_package(package).binary) for command, package in (("python3", "python"), ("node", "node"), ("npm", "npm"), ("rg", "ripgrep"))]'; \
    ffmpeg -version >/dev/null; ffprobe -version >/dev/null; ffplay -version >/dev/null; rg --version >/dev/null; \
    python3 -c 'import shutil; from pathlib import Path; from pm import env_for; Path("/usr/local/bin/npx").symlink_to(shutil.which("npx", path=env_for("npm", base_env={})["PATH"]))'; \
    node --version; npm --version

# PM is resident too: never borrow application libraries or create its worker
# environment under /root (unreachable to the runtime UID).
RUN python3 -c 'from pathlib import Path; from pm import stage_manager_runtime; from scripts.bundles.payload import seal_pm_runtime; root = Path("/opt/hermes"); python = Path("/usr/local/bin/python3").resolve(); stage_manager_runtime(python=python, destination=root / "pm-runtime", project=root / "pm"); seal_pm_runtime(root, python)'

# JS build helpers use the prepared interpreter without an installer parent.
ENV HERMES_PYTHON=/usr/local/bin/python3
# The standalone interpreter records its builder's clang toolchain;
# native extensions must use the compiler installed in this image.
ENV CC=gcc CXX=g++

FROM runtime_base AS python_deps
# ---------- Layer-cached Python dependency install ----------
# Copy only pyproject.toml + uv.lock so the Python dep resolve + wheel
# download + native-extension compile layer is cached unless those inputs
# change.  Before this split the Python install sat after `COPY . .`, so
# every source-only commit re-did ~4-5 min of dep work on cold builds.
#
# README.md is referenced by pyproject.toml's `readme =` field, but it's
# excluded from the build context by .dockerignore's `*.md`.  uv's build
# frontend stats the readme path during dep resolution, so we `touch` an
# empty placeholder — the real README is restored by `COPY . .` below.
#
# `pm.build_env --no-install-project --extra all --extra messaging --extra otlp`
# installs the deps reachable through the composite `[all]` extra
# (handpicked set intended for the production image; dependency groups are not selected),
# plus gateway messaging adapters that should work in the published image
# without a first-boot lazy install.  We do NOT use `--all-extras`:
# that would pull in `[rl]` (atroposlib + tinker + torch + wandb from
# git) and `[yc-bench]` (another git dep), neither of which belongs in
# the published container.
#
# Provider packages (anthropic, bedrock, azure-identity) are included
# so Docker users can use these providers without requiring runtime
# lazy-install access to PyPI (often blocked in containerized envs).
#
# The [otlp] extra contains the SDK/exporter imported by Hermes when Gateway
# Health export is enabled. Collector and observability-backend dependencies
# remain external and are not part of the Hermes production image.
#
# The Matrix gateway's deps ([matrix] extra) are baked in because
# python-olm (transitive via mautrix[encryption]) builds from source on
# Python/image combinations without usable wheels.  The Docker image is
# Linux-only, so keeping the native libolm/build-toolchain packages here
# avoids the cross-platform failures that kept [matrix] out of [all]
# while still making Matrix work in the published container. Fixes #30399.
#
# Google Chat's [google-chat] extra (google-cloud-pubsub + Chat API clients)
# is baked so hosted/immutable images can enable the adapter without writing
# the sealed venv.
#
# [fal] is baked because the image tool's availability check imports
# fal_client whenever a FAL backend resolves, which the Nous-managed gateway
# always does on hosted agents. Lazy-installing it at the gateway's first boot
# builds a whole new venv generation on the volume (about 90s).
#
# --record-selection writes these extras to the store's facts.json as the venv
# selection, as a bundle build does. Without it, the first opt-in extra a
# container installs on use (FAL, a plugin's deps) records a selection of
# just that extra, and every later boot runs a generation without the extras
# baked here (aiohttp, so no API server). stage2's dependency refresh
# restores this baseline into volumes that already lost it.
#
# The [documents] extra (python-docx, openpyxl, python-pptx, reportlab, pypdf;
# ~25 MB) is baked so the microsoft-office and pdf skills work out of the box:
# this venv is sealed and has no pip, so the agent could not add them itself.
#
# Source binding is created after the source copy below. setup.py is copied here too: the
# recorded selection's stamp hashes the packaging files, and must match the full tree copied below.
COPY --from=hermes-src /src/pyproject.toml /src/setup.py /src/uv.lock ./
RUN touch ./README.md
# --cache puts uv's cache at /opt/hermes/uv-cache, the seed path that
# pm.packages.uv_cache_dir() merges into $HERMES_HOME/cache/uv on first use.
# Do not leave the cache at its default: HERMES_HOME is not set yet in this
# stage, so the default is /root/.hermes/cache/uv, which nothing reads. A plugin
# install then runs with an empty cache and builds python-olm from source.
RUN python3 -m pm.build_env --source /opt/hermes --python /usr/local/bin/python3 \
    --cache /opt/hermes/uv-cache \
    --out /opt/hermes/.venv --no-install-project --sealed --record-selection \
    --extra all --extra messaging --extra otlp --extra anthropic --extra bedrock \
    --extra azure-identity --extra matrix --extra google-chat --extra fal --extra documents

# Icons render on the runtime environment: Pillow and resvg-py are core
# dependencies. A stage of its own so the frontend stage keeps building its
# Node dependencies in parallel with the Python ones.
FROM python_deps AS icons
COPY --from=hermes-src /src/scripts/generate_icons.py scripts/
COPY --from=hermes-src /src/assets/ assets/
RUN /opt/hermes/.venv/bin/python -I scripts/generate_icons.py --source /opt/hermes --out /tmp/hermes-icons

# Frontend dependencies never enter the runtime layers.
FROM runtime_base AS frontend_build
# pnpm installs the workspaces; nothing in the runtime image runs it, so only
# the build stages (this one and webapp_build) stage it.
RUN python3 -c 'from pathlib import Path; from pm import ensure, installed_package; ensure("pnpm", explicit=True); Path("/usr/local/bin/pnpm").symlink_to(installed_package("pnpm").binary)' && \
    pnpm --version
COPY --from=hermes-src /src/package.json /src/pnpm-lock.yaml /src/pnpm-workspace.yaml /src/.npmrc ./
COPY --from=hermes-src /src/web/package.json web/
COPY --from=hermes-src /src/ui-tui/package.json ui-tui/
COPY --from=hermes-src /src/ui-tui/packages/hermes-ink/ ui-tui/packages/hermes-ink/
COPY --from=hermes-src /src/apps/shared/ apps/shared/
COPY --from=hermes-src /src/scripts/build/node-deps*.mjs /src/scripts/build/electron-runtime.mjs /src/scripts/build/pnpm-lock.mjs scripts/build/
# Root node_modules/typescript is a link into pnpm's virtual store, which never
# reaches the runtime image: stage a dereferenced copy for it.
RUN node scripts/build/node-deps.mjs --source /opt/hermes --workspace ui-tui --workspace web && \
    mkdir -p /opt/products && \
    cp -RL node_modules/typescript /opt/products/typescript

COPY --from=hermes-src /src/pyproject.toml /src/uv.lock ./
COPY --from=hermes-src /src/web/ web/
COPY --from=hermes-src /src/ui-tui/ ui-tui/
COPY --from=hermes-src /src/scripts/build/*.mjs scripts/build/
COPY --from=hermes-src /src/scripts/generate-icons.mjs /src/scripts/generate_icons.py scripts/
COPY --from=hermes-src /src/assets/ assets/
COPY --from=icons /tmp/hermes-icons /tmp/hermes-icons
RUN node scripts/build/tui.mjs --source /opt/hermes --out /opt/products/tui && \
    node scripts/build/web.mjs --source /opt/hermes --icons /tmp/hermes-icons --out /opt/products/web

# The Webapp (the browser-hosted Desktop) builds through its source recipe,
# which installs Desktop's dependencies in a private workspace. A stage of its
# own so Desktop changes leave the TUI and dashboard layers cached.
FROM runtime_base AS webapp_build
RUN python3 -c 'from pathlib import Path; from pm import ensure, installed_package; ensure("pnpm", explicit=True); Path("/usr/local/bin/pnpm").symlink_to(installed_package("pnpm").binary)' && \
    pnpm --version
COPY --from=hermes-src /src/package.json /src/pnpm-lock.yaml /src/pnpm-workspace.yaml /src/.npmrc ./
COPY --from=hermes-src /src/apps/desktop/package.json apps/desktop/
COPY --from=hermes-src /src/apps/desktop/scripts/build-webapp.mjs apps/desktop/scripts/
COPY --from=hermes-src /src/apps/shared/package.json apps/shared/
COPY --from=hermes-src /src/scripts/build/*.mjs scripts/build/
# Dependencies first, keyed only by the manifests and the recipe, so a source
# change reuses this layer and the build below reuses its install.
RUN node apps/desktop/scripts/build-webapp.mjs --deps-only
COPY --from=hermes-src /src/apps/ apps/
RUN node apps/desktop/scripts/build-webapp.mjs

FROM python_deps AS runtime
# Standalone TypeScript linting is a runtime feature; Vite/esbuild are not.
COPY --from=frontend_build /opt/products/typescript /opt/hermes/node_modules/typescript
RUN mkdir -p /opt/hermes/node_modules/.bin && \
    ln -s ../typescript/bin/tsc /opt/hermes/node_modules/.bin/tsc

# ---------- Photon iMessage sidecar deps (baked, NS-606) ----------
# The photon plugin's Node sidecar needs its own node_modules
# (spectrum-ts). The install tree is immutable at runtime, so a lazy
# `npm ci` on first connect would hit EROFS — bake the deps here instead
# (deterministic installs, NS-559). The patch script is copied alongside
# the manifests because package.json's postinstall runs it, which also
# means the spectrum-ts patch is applied at build time. Layer-cached:
# only re-runs when the sidecar manifests/patch change.
COPY --from=hermes-src /src/plugins/platforms/photon/sidecar/package.json \
     /src/plugins/platforms/photon/sidecar/package-lock.json \
     /src/plugins/platforms/photon/sidecar/patch-spectrum-mixed-attachments.mjs \
     plugins/platforms/photon/sidecar/
RUN cd plugins/platforms/photon/sidecar && \
    npm ci --no-audit --fetch-retries=5 && \
    npm cache clean --force

# Shared product outputs are independent of application dependency assembly.
COPY --from=frontend_build /opt/products/tui /opt/hermes/ui-tui
COPY --from=frontend_build /opt/products/web /opt/hermes/hermes_cli/web_dist
COPY --from=webapp_build /opt/hermes/apps/desktop/dist-webapp /opt/hermes/apps/desktop/dist-webapp
# ---------- Bot Screen X socket directory ----------
# Xvnc would create this itself (/tmp is 1777); pre-creating it keeps ownership
# deterministic when HERMES_UID is remapped between boots.
RUN mkdir -p /tmp/.X11-unix && chmod 1777 /tmp/.X11-unix

# XDG_RUNTIME_DIR (set below) sits under a predictable name in world-writable /tmp.
# Shipping it root-owned means stage2 finds a directory it trusts and chowns it.
RUN mkdir -p /tmp/hermes-runtime && chmod 0700 /tmp/hermes-runtime

# ---------- Source code ----------
# .dockerignore excludes node_modules, so the installs above survive.
# --link decouples this layer from parents for cache purposes; --chmod bakes
# the final read-only permissions at copy time so we skip the separate
# `chmod -R` pass that previously walked ~30k files across the venv +
# node_modules + source (21s amd64 / 222s arm64 — #49113).  `a+rX,go-w`
# gives the non-root hermes user read + traverse but no write; root retains
# write so the build steps below don't need chmod u+w dances.
COPY --from=hermes-src --chmod=a+rX,go-w /src/. .

# The shared assembler binds the prepared environment and frontend products.
RUN /opt/hermes/.venv/bin/python -m docker.build_agent

# Wire the exec shim and install-method stamp.  Files under /opt/hermes are
# already root-owned (COPY, dep assembly, npm install all run as root) and
# read-only for the hermes user (go-w from the --chmod above).

USER root
RUN mkdir -p /opt/hermes/bin && \
    cp /opt/hermes/docker/hermes-exec-shim.sh /opt/hermes/bin/hermes && \
    chmod 0755 /opt/hermes /opt/hermes/bin/hermes && \
    printf 'docker\n' > /opt/hermes/.install_method
# The ``.install_method`` stamp is baked next to the running code (the install
# tree), NOT into $HERMES_HOME. $HERMES_HOME (/opt/data) is a shared data
# volume that is commonly bind-mounted from the host and even shared with a
# host-side Desktop/CLI install; stamping it at boot used to clobber that
# host install's marker and wrongly block its ``hermes update``. A code-scoped
# stamp is read first by detect_install_method() and is immune to the share.
# Start as root so the s6-overlay stage2 hook can usermod/groupmod and chown
# the data volume. Each supervised service then drops to the hermes user via
# `s6-setuidgid hermes` in its run script. If HERMES_UID is unset, services
# run as the default hermes user (UID 10000).

# ---------- Image provenance + install stamp ----------
# CI (.github/workflows/docker.yml) runs scripts/write_install_stamp.py
# before `docker build`, so the bulk `COPY . .` above already placed a
# full-provenance /opt/hermes/install-stamp.json next to the code.
# .dockerignore excludes .git, so the stamp is the only commit channel the
# image carries: hermes_cli/version_info.py reads it at runtime (stamp
# first, live git second, unknown third), and both `hermes dump` and
# banner.get_git_banner_state() consume it through version_info.
#
# A local `docker build` without CI gets the minimal all-zero fallback
# stamp below; version_info skips the placeholder commit, so dump honestly
# reports "(unknown)". updateMechanism is `external`: the image is rebuilt
# and re-pulled, it never updates itself.
#
# The versioned, non-secret provenance marker is the authoritative runtime
# signal that this filesystem came from an immutable image.  It deliberately
# lives outside both /opt/hermes (which operators sometimes bind-mount as a
# checkout) and /opt/data (the mutable HERMES_HOME volume).  Its `revision`
# is read from the install stamp; the fallback stamp's all-zero commit maps
# to null.
RUN set -eu; \
    if [ ! -f /opt/hermes/install-stamp.json ]; then \
        printf '{"schemaVersion":2,"commit":"0000000000000000000000000000000000000000","distribution":"docker","source":"fallback","updateMechanism":"external"}\n' \
            > /opt/hermes/install-stamp.json; \
    fi; \
    python3 -c 'import json; from pathlib import Path; path = Path("/opt/hermes/install-stamp.json"); stamp = json.loads(path.read_text()); stamp["pmRuntime"] = "/opt/hermes/pm-runtime"; path.write_text(json.dumps(stamp) + "\n")'; \
    mkdir -p /etc/hermes; \
    python3 -c 'import json, pathlib, tomllib; project = tomllib.loads(pathlib.Path("/opt/hermes/pyproject.toml").read_text(encoding="utf-8"))["project"]; stamp = json.loads(pathlib.Path("/opt/hermes/install-stamp.json").read_text(encoding="utf-8")); commit = stamp.get("commit"); revision = commit if commit and set(commit) != {"0"} else None; marker = pathlib.Path("/etc/hermes/image-provenance.json"); marker.write_text(json.dumps({"schema": 1, "deployment_kind": "image", "manager": "docker", "image": "nousresearch/hermes-agent", "version": project["version"], "revision": revision}, sort_keys=True, separators=(",", ":")) + "\n", encoding="utf-8"); marker.chmod(0o444)'

# ---------- s6-overlay service wiring ----------
# Static services declared at build time: main-hermes, dashboard and
# profile-gateways. Per-profile gateway services are registered
# dynamically at runtime by the profile create/delete hooks (Phase 4);
# they live under /run/hermes-service/ (tmpfs), supervised by the
# hermes-owned s6-svscan of the profile-gateways service, never in the
# root /run/service scandir, and are reconciled on container restart by
# /etc/cont-init.d/02-reconcile-profiles (Phase 4 Task 4.0).
COPY --from=hermes-src /src/docker/s6-rc.d/ /etc/s6-overlay/s6-rc.d/

# stage2-hook handles UID/GID remap, volume chown, config seeding,
# skills sync — all the work the old entrypoint.sh did before
# `exec hermes`. Wired in as cont-init.d/01- so it
# runs before user services start.
#
# 02-reconcile-profiles re-creates per-profile gateway s6 service
# slots from $HERMES_HOME/profiles/<name>/ after a container restart
# (the /run/hermes-service/ scandir is tmpfs and wiped on restart). Phase 4.
RUN mkdir -p /etc/cont-init.d && \
    printf '#!/command/with-contenv /bin/sh\nexec /opt/hermes/docker/stage2-hook.sh\n' \
        > /etc/cont-init.d/01-hermes-setup && \
    chmod +x /etc/cont-init.d/01-hermes-setup
COPY --from=hermes-src --chmod=0755 /src/docker/cont-init.d/015-supervise-perms /etc/cont-init.d/015-supervise-perms
# Seed webapp.enabled into config.yaml (v1.0.0 Webapp replaces the deprecated
# dashboard). Runs after stage2-hook (01-) seeded config.yaml, before
# 02-reconcile-profiles.
COPY --chmod=0755 cont-init.d/010-webapp-config /etc/cont-init.d/010-webapp-config
COPY --from=hermes-src --chmod=0755 /src/docker/cont-init.d/02-reconcile-profiles /etc/cont-init.d/02-reconcile-profiles

# ---------- Runtime ----------
ENV HERMES_WEB_DIST=/opt/hermes/hermes_cli/web_dist
# Point the TUI launcher at the prebuilt bundle baked at build time (the
# frontend_build stage's scripts/build/tui.mjs product). This makes
# _make_tui_argv take the prebuilt-bundle fast path
# (`node --expose-gc /opt/hermes/ui-tui/dist/entry.js`) and skip source
# dependency preparation (scripts/build/node-deps.mjs, a pnpm install)
# entirely — exactly the nix/packaged-release path the launcher was designed for.
#
# Why this is required (not just an optimization): the runtime image carries
# no workspace node_modules (frontend dependencies stay in frontend_build; only
# a TypeScript copy ships) and no pnpm. So the launcher's install check fails on
# every launch, and the install it triggers (a) can never converge here and
# (b) races itself across concurrent embedded-chat (/api/pty) connections →
# ENOTEMPTY → the chat tab dies with a 502 / "[session ended]". Pointing at the
# prebuilt bundle sidesteps the whole check. (A separate launcher hardening is
# tracked independently.)
ENV HERMES_TUI_DIR=/opt/hermes/ui-tui
ENV HERMES_HOME=/opt/data
ENV HERMES_WRITE_SAFE_ROOT=/opt/data
# Opt-in backend SDKs install on first use into PM dependency generations under
# /opt/data/installs (the sealed /opt/hermes/.venv is never written); stage2
# re-resolves them against each new image. security.allow_lazy_installs: false
# turns this off.

# Xfce, dbus and the display-allocation lock need one; containers have no logind
# to create /run/user/<uid>. The default fallback ($HOME/.cache) is the /opt/data
# volume, which a host-side install may share — two instances would then contend
# for one lock. Container-scoped instead; seeded 0700 by docker/stage2-hook.sh.
ENV XDG_RUNTIME_DIR=/tmp/hermes-runtime

# `docker exec` privilege-drop shim. When operators run
# `docker exec <c> hermes ...` they default to root, and any file the
# command writes under $HERMES_HOME (auth.json, .env, config.yaml) ends
# up root-owned and unreadable to the supervised gateway (UID 10000).
# The shim lives at /opt/hermes/bin/hermes, sits earliest on PATH, and
# transparently re-exec's the real venv binary via `s6-setuidgid hermes`
# when invoked as root. Non-root callers (supervised processes,
# `--user hermes`, etc.) hit the short-circuit path with no overhead.
# Recursion is impossible because the shim exec's the venv binary by
# absolute path (/opt/hermes/.venv/bin/hermes). See the shim source for
# the opt-out env var (HERMES_DOCKER_EXEC_AS_ROOT=1).
COPY --from=hermes-src --chmod=0755 /src/docker/hermes-exec-shim.sh /opt/hermes/bin/hermes
COPY --from=hermes-src --chmod=0755 /src/docker/entrypoint-dispatch.sh /opt/hermes/docker/entrypoint-dispatch.sh

# Pre-s6 entrypoint.sh did `source .venv/bin/activate` which exported
# the venv bin onto PATH; Architecture B's main-wrapper.sh does the
# same for the container's main process, but `docker exec` and our
# cont-init.d scripts don't pass through the wrapper. Expose the venv
# bin globally so `docker exec <container> hermes ...` and any
# subprocess that doesn't activate the venv first still find hermes.
#
# /opt/hermes/bin is prepended ahead of the venv so the privilege-drop
# shim wins PATH resolution. The shim's last act is to exec the venv
# binary by absolute path, so this PATH ordering is transparent to
# every other consumer.
#
# Only root-owned directories go here: this PATH is also the PATH of
# PID 1, of every with-contenv script and of root `docker exec`, and
# root boot scripts additionally pin a system-only PATH. The hermes
# user's ~/.local/bin (profile wrappers, pip --user, uv tool) is added
# right after the venv bin, where this PATH used to list it, only after
# the switch to the hermes user: login shells (profile.d below), the
# dropped CMD, the dashboard and the supervised gateways.
ENV PATH="/opt/hermes/bin:/opt/hermes/.venv/bin:${PATH}"
# Login shells re-read /etc/profile, which resets PATH; this re-adds the dirs above.
COPY --from=hermes-src --chmod=0644 /src/docker/profile-hermes-path.sh /etc/profile.d/hermes.sh
# PM's atomic writer creates private facts for source installs. In the
# image these are shared, non-secret package metadata, read by UID 10000.
# uv's environment locks are build-only and may be world-writable. Remove
# them after all builds; never relax permissions on mutable PM/home state.
# uv also creates its cache locks 0666 (the root .lock and one <entry>.lock
# per wheel/sdist entry), and the seed copy into $HERMES_HOME/cache/uv keeps
# modes. Drop the world bit instead of deleting by name: "*.lock" also matches
# files inside unpacked wheels (setuptools/_vendor/.lock).
RUN mkdir -p /opt/data && chmod 0644 /opt/hermes/tools/facts.json && \
    rm -f /opt/hermes/.venv/.lock /opt/hermes/pm-runtime/.lock && \
    find /opt/hermes/uv-cache ! -type l -perm -0002 -exec chmod o-w {} +
# Build helpers use system Python above; TUI gateway children need the sealed runtime.
ENV HERMES_PYTHON=/opt/hermes/.venv/bin/python
VOLUME [ "/opt/data" ]

# The image ENTRYPOINT is a tiny dispatcher rather than `/init` directly.
# When the image really owns PID 1 (normal Docker / Podman), the dispatcher
# execs `/init` and preserves the full s6 supervision tree. When a platform
# wraps the image entrypoint under its own PID-1 init (Fly Machines,
# `docker run --init`, some schedulers), `/init` would abort with
# `can only run as pid 1`; in that case the dispatcher falls back to
# `stage2-hook.sh` + `main-wrapper.sh` directly so foreground commands still
# work. See #38349.
#
# On the PID-1 path, s6-overlay's /init sets up the supervision tree, runs
# /etc/cont-init.d/* (our stage2 hook), starts s6-rc services declared in
# /etc/s6-overlay/s6-rc.d/, then exec's its remaining argv as the container's
# "main program" with stdin/stdout/stderr inherited (this is what makes
# interactive --tui work). When the main program exits, /init begins stage 3
# shutdown and the container exits with the program's exit code. Replaces
# tini — see Phase 2 of docs/plans/2026-05-07-s6-overlay-dynamic-subagent-gateways.md.
#
# We use the ENTRYPOINT+CMD split rather than CMD alone so the
# wrapper is prepended to user-supplied args automatically:
#
#   docker run <image>                  → entrypoint-dispatch.sh   (CMD default)
#   docker run <image> chat -q "hi"     → entrypoint-dispatch.sh chat -q hi
#   docker run <image> sleep infinity   → entrypoint-dispatch.sh sleep infinity
#   docker run <image> --tui            → entrypoint-dispatch.sh --tui
#
# main-wrapper.sh handles arg routing (bare-exec vs. hermes
# subcommand vs. no-args), drops to the hermes user via s6-setuidgid,
# and exec's the final program so its exit code becomes the container
# exit code. The dispatcher preserves that contract across both the
# supervised PID-1 path and the non-PID-1 fallback path. Without the
# wrapper-as-ENTRYPOINT, leading-dash args like `--version` would be
# intercepted by /init's POSIX shell.
ENTRYPOINT [ "/opt/hermes/docker/entrypoint-dispatch.sh" ]
CMD [ ]



# ---------- Extra CLI tools (gh / glab / tea) ----------
# Installed as root; runtime processes still drop to the hermes user via the
# s6 run scripts / exec shim. Versions are pinned by build ARGs.
FROM runtime AS runtime-extras
ARG TARGETARCH
# Image version = hermes-agent release + this repo's build counter ("1.0.0-2").
# CI derives it from the release tag (v1.0.0-2 -> 1.0.0-2); local builds get
# "-dev" so a hand-built layer is never mistaken for a published release.
ARG IMAGE_VERSION=1.0.0-dev
LABEL org.opencontainers.image.version="${IMAGE_VERSION}"
ARG GH_VERSION=2.106.0
ARG GLAB_VERSION=1.133.0
ARG TEA_VERSION=0.16.0
# rclone ships a static Go binary; the .deb from downloads.rclone.org has no
# runtime dependencies. trixie's own package is 1.60.1 (2023), so we take the
# upstream release and pin it by version + SHA256 (as with gh/glab/tea).
# NB: the ARGs are CLI_RCLONE_*, not RCLONE_*: build ARGs land in the build
# environment, and rclone treats every RCLONE_<name> env var as its --<name>
# flag, so a plain RCLONE_VERSION=1.76.1 makes `rclone version` abort with
# "Invalid value when setting --version from environment variable".
ARG CLI_RCLONE_VERSION=1.76.1
ARG CLI_RCLONE_SHA256_AMD64=4518e2fe43af85d241153f03e85e0fc16f52d89c07425fc500cfa23b8b59d108
ARG CLI_RCLONE_SHA256_ARM64=9265560cfed1f2aad3f1db645cc807df1d635e7d0db276343f1f5d3dd94b9163
USER root
RUN set -eu;     case "${TARGETARCH:-amd64}" in         amd64) deb_arch="amd64"; tea_arch="amd64" ;;         arm64) deb_arch="arm64"; tea_arch="arm64" ;;         *) echo "Unsupported TARGETARCH=${TARGETARCH}" >&2; exit 1 ;;     esac;     curl -fsSL --retry 3 -o /tmp/gh.deb         "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_${deb_arch}.deb";     dpkg -i /tmp/gh.deb;     rm -f /tmp/gh.deb;     curl -fsSL --retry 3 -o /tmp/glab.deb         "https://gitlab.com/api/v4/projects/gitlab-org%2Fcli/packages/generic/glab/${GLAB_VERSION}/glab_${GLAB_VERSION}_linux_${deb_arch}.deb";     dpkg -i /tmp/glab.deb;     rm -f /tmp/glab.deb;     curl -fsSL --retry 3 -o /tmp/tea.xz         "https://gitea.com/gitea/tea/releases/download/v${TEA_VERSION}/tea-${TEA_VERSION}-linux-${tea_arch}.xz";     xz -d /tmp/tea.xz;     install -m 0755 /tmp/tea /usr/local/bin/tea;     rm -f /tmp/tea;     gh --version && glab --version && tea --version

# ---------- Extra CLI tools (rclone / tesseract) ----------
# rclone: upstream .deb, pinned by version + SHA256 (see ARGs above).
# tesseract: built in the tesseract_build stage from the current upstream
# release — the distro package is deliberately NOT used (trixie ships 5.5.0
# with 14 open CVEs and no Debian fix). The CLI is linked statically, so only
# the binary, its configs and the rus/eng tessdata_fast models are copied in;
# the runtime side needs libleptonica6, which pulls in the image-format
# libraries (jpeg/png/tiff/webp) the engine decodes with.
COPY --from=tesseract_build /opt/tesseract /opt/tesseract
ENV PATH="/opt/tesseract/bin:${PATH}" \
    TESSDATA_PREFIX=/opt/tesseract/share/tessdata
# Debian's /etc/profile resets PATH for login shells and the upstream
# profile-hermes-path.sh only restores the hermes dirs, so `docker exec <c>
# bash -lic tesseract ...` (the terminal tool's shell) would miss ours.
RUN printf '%s\n' 'PATH="/opt/tesseract/bin:$PATH"' 'export PATH' \
        > /etc/profile.d/tesseract.sh && \
    chmod 0644 /etc/profile.d/tesseract.sh
RUN set -eu; \
    arch="${TARGETARCH:-amd64}"; \
    case "$arch" in \
        amd64) rclone_sha="${CLI_RCLONE_SHA256_AMD64}" ;; \
        arm64) rclone_sha="${CLI_RCLONE_SHA256_ARM64}" ;; \
        *) echo "Unsupported TARGETARCH=${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --retry 3 -o /tmp/rclone.deb \
        "https://downloads.rclone.org/v${CLI_RCLONE_VERSION}/rclone-v${CLI_RCLONE_VERSION}-linux-${arch}.deb"; \
    printf '%s  %s\n' "${rclone_sha}" /tmp/rclone.deb > /tmp/rclone.sha256; \
    sha256sum -c /tmp/rclone.sha256; \
    dpkg -i /tmp/rclone.deb; \
    rm -f /tmp/rclone.deb /tmp/rclone.sha256; \
    apt-get -o Acquire::Retries=3 update; \
    DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=3 install -y --no-install-recommends \
        libleptonica6; \
    rm -rf /var/lib/apt/lists/*; \
    rclone version; \
    tesseract --version; \
    ldd /opt/tesseract/bin/tesseract > /tmp/tesseract.ldd; \
    if grep -q 'not found' /tmp/tesseract.ldd; then \
        cat /tmp/tesseract.ldd >&2; \
        exit 1; \
    fi; \
    tesseract --list-langs > /tmp/tesseract.langs; \
    grep -Fx eng /tmp/tesseract.langs; \
    grep -Fx rus /tmp/tesseract.langs; \
    rm -f /tmp/tesseract.ldd /tmp/tesseract.langs

# Gateway API server and dashboard ports.
EXPOSE 8642 9120
