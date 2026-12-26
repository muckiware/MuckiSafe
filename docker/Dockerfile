# syntax=docker/dockerfile:1
#
# MuckiSafe image — the muckidrive platform (Shopware 6.7 core framework,
# no shop context) combined with the Muckiware facility, logging and agent
# plugins into a ready-to-run backup server.
#
# Build context = this (MuckiSafe) repository root with the muckidrive
# platform cloned into the ./muckidrive subdirectory. The CI workflow does
# this automatically; locally run:
#   git clone https://github.com/muckiware/muckidrive.git muckidrive
#
# Plugins are added at build time via composer (Packagist) — they do NOT live
# in muckidrive (which is a general platform):
#   - muckiware/facility-plugin      (MuckiFacilityPlugin)
#   - muckiware/facility-menu-plugin (MuckiFacilityMenuPlugin)
#   - muckiware/log-plugin           (MuckiLogPlugin)
#   - muckiware/mucki-safe-agent-plugin (MuckiSafeAgentPlugin): control plane
#     of the MuckiSafe host agent. Only the PHP plugin is installed; the Go
#     agent is released separately and runs on the host, never in the image.
#   - muckiware/muckisafe-plugin        (MuckiSafePlugin)
#   - muckiware/teams-plugin            (MuckiTeamsPlugin): Microsoft Teams
#     channels and the flow action "Send Teams message".
# Their versions are composer constraints (build args below). The default "*"
# lets composer pick the newest stable release of each plugin that fits the
# other plugins' requirements, so plugin releases never need a change here.
# The CI workflow pins only the plugin whose release triggered the build.
# They are installed/activated/updated on every container start by
# shopware/deployment-helper (docker/entrypoint.sh), because that needs a DB.
# The restic PHP client library (muckiware/restic) comes from Packagist as a
# dependency of facility-plugin; its version is bounded by that plugin.

# ---------------------------------------------------------------------------
# Stage 1: dependencies + administration build (discarded afterwards)
# ---------------------------------------------------------------------------
FROM php:8.4-fpm-bookworm AS build

ARG MUCKIDRIVE_REF=main
ARG FACILITY_PLUGIN_VERSION=*
ARG FACILITY_MENU_PLUGIN_VERSION=*
ARG LOG_PLUGIN_VERSION=*
ARG AGENT_PLUGIN_VERSION=*
ARG MUCKISAFE_PLUGIN_VERSION=*
ARG TEAMS_PLUGIN_VERSION=*
ARG DEPLOYMENT_HELPER_VERSION=0.1.11

RUN apt-get update && apt-get install -y --no-install-recommends \
        git unzip curl jq ca-certificates \
        libzip-dev libicu-dev libpng-dev libjpeg-dev libfreetype6-dev libsodium-dev \
    && rm -rf /var/lib/apt/lists/*

RUN docker-php-ext-configure gd --with-freetype --with-jpeg \
    && docker-php-ext-install -j"$(nproc)" \
        pdo_mysql mysqli intl gd zip sodium opcache bcmath

COPY --from=composer:2 /usr/bin/composer /usr/bin/composer

# Node.js 22 for the administration build (Vue 3 + Vite)
RUN curl -fsSL https://deb.nodesource.com/setup_22.x | bash - \
    && apt-get install -y --no-install-recommends nodejs \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /var/www/html

# Platform skeleton from the muckidrive checkout inside the build context.
# muckidrive does not commit a composer.lock: dependencies are resolved at
# build time, so new muckiware/core and muckiware/master releases end up in
# the image (muckidrive's composer.json bounds their versions).
COPY muckidrive/composer.json muckidrive/symfony.lock ./
COPY muckidrive/bin ./bin
COPY muckidrive/config ./config
COPY muckidrive/files ./files
COPY muckidrive/public ./public
COPY muckidrive/src ./src
COPY muckidrive/.htaccess ./
COPY muckidrive/custom/muckiware ./custom/muckiware

# --- MuckiSafe additions -----------------------------------------------------
# Defensive cleanup: local checkouts inside the cloned muckidrive tree
# (gitignored there) would shadow the Packagist packages, because composer
# path repositories are canonical and take priority over Packagist.
RUN rm -rf custom/muckiware/restic \
        custom/plugins/MuckiFacilityPlugin \
        custom/plugins/MuckiFacilityMenuPlugin \
        custom/plugins/MuckiLogPlugin \
        custom/plugins/MuckiSafeAgentPlugin \
        custom/plugins/MuckiSafePlugin \
        custom/plugins/MuckiTeamsPlugin \
        custom/static-plugins/MuckiTeamsPlugin

# muckidrive does not commit a composer.lock, so the composer step below must
# re-resolve on every build. Docker cannot see that Packagist changed: without
# a changing input the layer is served from the build cache and new
# muckiware/core, muckiware/master or plugin releases never reach the image.
# The CI workflow passes a unique value per run.
ARG CACHE_BUST=local

# Plugins + shopware/deployment-helper from Packagist in ONE composer require:
# if the pinned plugin does not fit the others, the whole resolution fails and
# no half-updated plugin set reaches the image. custom/apps, custom/plugins and
# custom/static-plugins are referenced by composer.json path repositories —
# create them so composer does not fail on missing dirs.
RUN echo "composer resolve: ${CACHE_BUST}" \
 && mkdir -p custom/apps custom/plugins custom/static-plugins \
 && composer require \
        muckiware/facility-plugin:"${FACILITY_PLUGIN_VERSION}" \
        muckiware/facility-menu-plugin:"${FACILITY_MENU_PLUGIN_VERSION}" \
        muckiware/log-plugin:"${LOG_PLUGIN_VERSION}" \
        muckiware/mucki-safe-agent-plugin:"${AGENT_PLUGIN_VERSION}" \
        muckiware/muckisafe-plugin:"${MUCKISAFE_PLUGIN_VERSION}" \
        muckiware/teams-plugin:"${TEAMS_PLUGIN_VERSION}" \
        shopware/deployment-helper:"${DEPLOYMENT_HELPER_VERSION}" \
        --no-interaction --no-scripts \
 && composer dump-autoload --optimize \
 && composer install --no-dev --optimize-autoloader --no-interaction

# muckidrive does not load the Shopware storefront bundle. The MuckiLogPlugin
# storefront ErrorControllerDecorator decorates a service that does not exist
# here and would break container compilation. Up to v2.4.0 the service block is
# active and gets removed here; from v2.5.0 on the plugin ships it commented
# out and nothing needs patching.
RUN LOG_SERVICES=vendor/muckiware/log-plugin/src/Resources/config/services.xml \
 && if grep -q '^[[:space:]]*<service id="MuckiLogPlugin\\Storefront\\Controller\\ErrorControllerDecorator"' "$LOG_SERVICES" \
    && ! grep -q 'Disabled: Storefront is not available' "$LOG_SERVICES"; then \
        sed -i '/<service id="MuckiLogPlugin\\Storefront\\Controller\\ErrorControllerDecorator"/,/<\/service>/d' "$LOG_SERVICES" \
        && ! grep -q ErrorControllerDecorator "$LOG_SERVICES" \
        && echo "MuckiLogPlugin services.xml patched"; \
    else \
        echo "MuckiLogPlugin services.xml needs no patch"; \
    fi \
 && php -r 'exit(simplexml_load_file($argv[1]) === false ? 1 : 0);' "$LOG_SERVICES"

# Administration production build (no database required — verified:
# bundle:dump, feature:dump, framework:schema and assets:install all run
# without a DB connection).
#
# CI=1 makes bin/build-administration.sh use bin/ci instead of bin/console.
# bin/ci boots the kernel with the ComposerPluginLoader, which treats every
# composer-installed plugin as active. Only then do the plugins end up in
# var/plugins.json, get their administration compiled and their assets copied
# to public/bundles. With bin/console (no database at build time) no plugin is
# loaded at all, and the container start skips the asset install on purpose.
ENV APP_ENV=prod \
    CI=1 \
    MUCKIWARE_ROOT=/var/www/html \
    PUPPETEER_SKIP_CHROMIUM_DOWNLOAD=true \
    DISABLE_ADMIN_COMPILATION_TYPECHECK=true \
    NPM_CONFIG_FUND=false \
    NPM_CONFIG_AUDIT=false \
    NPM_CONFIG_UPDATE_NOTIFIER=false

RUN bash bin/build-administration.sh

# Fingerprint of everything composer resolved for this image. The entrypoint
# compares it with the value it stored in the var volume to detect "this is a
# new image" and then drops the stale cache and runs the migrations.
RUN sha256sum composer.lock | cut -d' ' -f1 > .image-fingerprint \
 && rm -rf var/cache/* \
 && echo "image fingerprint: $(cat .image-fingerprint)"

# Component versions composer actually resolved ("<package> <version>" per
# line). The CI workflow reads this file from the published image for the
# release notes; "cat /var/www/html/.muckisafe-versions" shows it at runtime.
RUN composer show --locked --format=json \
    | jq -r '.locked[] | select(.name | test("^muckiware/|^shopware/deployment-helper$")) | "\(.name) \(.version | ltrimstr("v"))"' \
    > .muckisafe-versions \
 && test -s .muckisafe-versions \
 && cat .muckisafe-versions

# ---------------------------------------------------------------------------
# Stage 2: runtime (Apache + PHP; Node.js 22 + Composer for console tasks)
# ---------------------------------------------------------------------------
FROM php:8.4-apache-bookworm

ARG TARGETARCH
ARG COMPOSER_VERSION=2.7.7
ARG SUPERCRONIC_VERSION=v0.2.51
ARG SUPERCRONIC_SHA256_AMD64=cc232108374e8e2b537045f2d5eaa1229f619db314c3ba6a14d38b35dc0aa123
ARG SUPERCRONIC_SHA256_ARM64=4ae22576a78223d8ccdf5f3b3660a5cbb5288416bf0ca96afc4a36d195932b94
# restic binary from the official GitHub release. Debian bookworm only ships
# restic 0.14.0, which ignores --json on `restic init`; muckiware/restic needs
# >= 0.15. When changing RESTIC_VERSION, update both checksums from the
# release's SHA256SUMS file (restic_<version>_linux_<arch>.bz2).
ARG RESTIC_VERSION=0.18.1
ARG RESTIC_SHA256_AMD64=680838f19d67151adba227e1570cdd8af12c19cf1735783ed1ba928bc41f363d
ARG RESTIC_SHA256_ARM64=87f53fddde38764095e9c058a3b31834052c37e5826d2acf34e18923c006bd45

# Debian locks root by default. Give it a discarded random password hash so
# OpenSSH permits public-key login; sshd_config still disables all password
# and interactive authentication.
#
# mariadb-client: the facility plugin dumps databases (the own default
# connection AND configured external database connections) through
# spatie/db-dumper, which executes the `mysqldump` binary. Debian bookworm's
# mariadb-client ships /usr/bin/mysqldump; mariadb-client-core does NOT
# (only mariadb/mariadb-check/mysql names).
RUN apt-get update && apt-get install -y --no-install-recommends \
        curl ca-certificates openssl passwd netcat-openbsd util-linux tzdata openssh-server \
        git unzip bzip2 mariadb-client libcap2-bin \
        libzip-dev libicu-dev libpng-dev libjpeg-dev libfreetype6-dev libsodium-dev \
    && ROOT_SSH_PASSWORD="$(openssl rand -base64 48)" \
    && ROOT_SSH_HASH="$(printf '%s' "$ROOT_SSH_PASSWORD" | openssl passwd -6 -stdin)" \
    && usermod --password "$ROOT_SSH_HASH" root \
    && unset ROOT_SSH_PASSWORD ROOT_SSH_HASH \
    && case "${TARGETARCH}" in \
        amd64) SUPERCRONIC_SHA256="${SUPERCRONIC_SHA256_AMD64}" ;; \
        arm64) SUPERCRONIC_SHA256="${SUPERCRONIC_SHA256_ARM64}" ;; \
        *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac \
    && curl -fsSL \
        "https://github.com/aptible/supercronic/releases/download/${SUPERCRONIC_VERSION}/supercronic-linux-${TARGETARCH}" \
        -o /usr/local/bin/supercronic \
    && echo "${SUPERCRONIC_SHA256}  /usr/local/bin/supercronic" | sha256sum -c - \
    && chmod +x /usr/local/bin/supercronic \
    && rm -rf /var/lib/apt/lists/* \
    && rm -f /etc/ssh/ssh_host_* \
    && a2enmod rewrite headers \
    && mysqldump --version

# Pinned restic release binary. Two copies: restic (no capability) and
# restic-host (file capability cap_dac_read_search, to read the root-only parts
# of the read-only /host mount). /usr/bin/restic is a launcher that picks
# restic-host only if the container's bounding set contains the capability.
RUN case "${TARGETARCH}" in \
        amd64) RESTIC_SHA256="${RESTIC_SHA256_AMD64}" ;; \
        arm64) RESTIC_SHA256="${RESTIC_SHA256_ARM64}" ;; \
        *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac \
    && curl -fsSL \
        "https://github.com/restic/restic/releases/download/v${RESTIC_VERSION}/restic_${RESTIC_VERSION}_linux_${TARGETARCH}.bz2" \
        -o /tmp/restic.bz2 \
    && echo "${RESTIC_SHA256}  /tmp/restic.bz2" | sha256sum -c - \
    && mkdir -p /usr/lib/muckisafe \
    && bunzip2 -c /tmp/restic.bz2 > /usr/lib/muckisafe/restic \
    && rm /tmp/restic.bz2 \
    && chmod 0755 /usr/lib/muckisafe/restic \
    && cp /usr/lib/muckisafe/restic /usr/lib/muckisafe/restic-host \
    && setcap cap_dac_read_search=+ep /usr/lib/muckisafe/restic-host \
    && getcap /usr/lib/muckisafe/restic-host

COPY --chmod=0755 docker/restic-select.sh /usr/bin/restic
RUN restic version

RUN docker-php-ext-configure gd --with-freetype --with-jpeg \
    && docker-php-ext-install -j"$(nproc)" \
        pdo_mysql mysqli intl gd zip sodium opcache bcmath

# Node.js 22 and pinned Composer for console/build/debug tasks inside the
# container (SSH sessions, docker compose exec). The running app itself does
# not depend on them. The Composer SHA-384 was cross-verified against both
# getcomposer.org and the composer/composer GitHub release asset.
RUN curl -fsSL https://deb.nodesource.com/setup_22.x | bash - \
    && apt-get install -y --no-install-recommends nodejs \
    && rm -rf /var/lib/apt/lists/* \
    && curl -fsSL "https://getcomposer.org/download/${COMPOSER_VERSION}/composer.phar" \
        -o /usr/local/bin/composer \
    && echo "a63342c65fa12bab2c079f4ea64d621aaeabbbb42942aeb113a78044c2325781bf887f64fd479e0c38dd4f7a720067d4  /usr/local/bin/composer" | sha384sum -c - \
    && chmod +x /usr/local/bin/composer \
    && node --version \
    && npm --version \
    && COMPOSER_HOME=/tmp/composer composer --version

WORKDIR /var/www/html

COPY --from=build /var/www/html /var/www/html
COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
COPY docker/scheduler-entrypoint.sh /usr/local/bin/scheduler-entrypoint.sh
COPY docker/configure-ssh-keys.sh /usr/local/bin/configure-ssh-keys.sh
COPY docker/db-probe.php /usr/local/bin/db-probe.php
COPY docker/sshd_config /etc/ssh/sshd_config

# The deployment helper reports anonymous usage telemetry to Shopware unless
# this is set. A self-hosted backup server should not phone home by default.
ENV DO_NOT_TRACK=1

RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/scheduler-entrypoint.sh /usr/local/bin/configure-ssh-keys.sh \
    && sed -i 's|/var/www/html|/var/www/html/public|' /etc/apache2/sites-available/000-default.conf \
    && printf '<Directory /var/www/html/public>\n    AllowOverride All\n    Require all granted\n</Directory>\n' \
       > /etc/apache2/conf-available/docroot.conf \
    && a2enconf docroot \
    && mkdir -p /var/www/html/var /var/www/html/files /var/www/html/public/media \
    && chown -R www-data:www-data /var/www/html

EXPOSE 80 22

# Release version of this image (vX.Y.Z, "check" for unpublished test builds),
# passed by the build workflow. The MuckiSafe plugin shows it in the admin menu
# header (falls back to the plugin version when unset). Declared last on
# purpose: the value changes with every release and must not invalidate the
# cached layers above. Do not set MUCKISAFE_VERSION via the container
# environment - that would override this value and outlive image updates.
ARG MUCKISAFE_VERSION=dev
ENV MUCKISAFE_VERSION=${MUCKISAFE_VERSION}

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["apache2-foreground"]