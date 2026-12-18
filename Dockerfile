# ============================================================
# STAGE: base — общая база для prod и dev
# ============================================================
# PHP_VERSION пиннится на security-релизы от 2026-12-18:
#   8.2.37 / 8.4.29 / 8.5.14 / 8.6.1 — 15 CVE, включая 5 критических
ARG PHP_VERSION=8.5.14
FROM php:${PHP_VERSION}-cli-alpine AS base
ARG PHP_VERSION

LABEL maintainer="Traineratwot <traineratwot@yandex.ru>"
LABEL org.opencontainers.image.source="https://github.com/Traineratwot/php"
LABEL org.opencontainers.image.licenses="MIT"

RUN apk add --no-cache \
        curl \
        git \
        zip \
        unzip \
        icu-libs \
        libpng \
        libjpeg-turbo \
        freetype \
        libwebp \
        libzip \
        libpq \
        libxml2 \
        oniguruma \
        imagemagick \
        imagemagick-libs \
        libstdc++ \
        openssl \
        bash \
        linux-headers \
    && apk add --no-cache --virtual .build-deps \
        $PHPIZE_DEPS \
        icu-dev \
        libpng-dev \
        libjpeg-turbo-dev \
        freetype-dev \
        libwebp-dev \
        libzip-dev \
        postgresql-dev \
        libxml2-dev \
        oniguruma-dev \
        imagemagick-dev \
        openssl-dev \
        curl-dev \
    && docker-php-ext-configure gd \
        --with-freetype \
        --with-jpeg \
        --with-webp \
    && for e in \
         pdo_pgsql pgsql pdo_mysql mysqli mbstring exif pcntl bcmath \
         gd opcache zip intl xml soap sockets; do \
         # PHP 8.5+: opcache собран статически и не ставится как shared
         if [ "$e" = "opcache" ] && php -n -m | grep -qi '^Zend OPcache$'; then \
             echo "skip $e (compiled into PHP)"; \
             continue; \
         fi; \
         docker-php-ext-install -j"$(nproc)" "$e"; \
     done \
    && install_pecl() { \
        name="$1"; \
        url="${2:-https://pecl.php.net/get/${name}}"; \
        for i in 1 2 3 4 5 6 7 8; do \
            echo "pecl ${name}: attempt ${i}"; \
            rm -rf "/tmp/pecl-${name}"; \
            if curl -fsSL --retry 3 --retry-all-errors --retry-delay 2 \
                    -o "/tmp/${name}.tgz" "$url" \
                && mkdir -p "/tmp/pecl-${name}" \
                && tar -xzf "/tmp/${name}.tgz" -C "/tmp/pecl-${name}" --strip-components=1 \
                && (cd "/tmp/pecl-${name}" \
                    && phpize \
                    && ./configure \
                    && make -j"$(nproc)" \
                    && ls modules/ \
                    && MAKEFLAGS= make -j1 install); then \
                rm -rf "/tmp/pecl-${name}" "/tmp/${name}.tgz"; \
                return 0; \
            fi; \
            echo "pecl ${name}: failed (attempt ${i}), retrying..." >&2; \
            rm -rf "/tmp/pecl-${name}" "/tmp/${name}.tgz" /tmp/pear; \
            sleep $((i * 5)); \
        done; \
        echo "pecl ${name}: all attempts failed" >&2; \
        return 1; \
    } \
    && install_pecl redis \
    && if php -r 'exit(PHP_VERSION_ID >= 80600 ? 0 : 1);'; then \
         # Imagick #795 принят, но не выпущен; Swoole #6163 добавляет поддержку PHP 8.6.
         install_pecl imagick "https://github.com/Imagick/imagick/archive/6e058f221ce6e51173608b99da6e47e45b621934.tar.gz"; \
         install_pecl swoole "https://github.com/swoole/swoole-src/archive/564b4e01f7b0f0cb297935d700eb0e9508235129.tar.gz"; \
       else \
         install_pecl imagick; \
         install_pecl swoole; \
       fi \
    && install_pecl opentelemetry \
    && install_pecl protobuf \
    && docker-php-ext-enable redis imagick swoole opentelemetry protobuf \
    && apk del .build-deps \
    && rm -rf /tmp/pear /var/cache/apk/*

COPY --from=composer:2 /usr/bin/composer /usr/bin/composer

# BUILD_DATE передаётся из CI. Объявляется и используется только здесь,
# чтобы смена даты не сбивала cache тяжёлых слоёв выше.
# cat /version — UTC ISO-8601; дата >= 2026-12-18 = security-фикс PHP.
ARG BUILD_DATE=unknown
RUN printf '%s\n' "${BUILD_DATE}" > /version
LABEL org.opencontainers.image.created="${BUILD_DATE}"

WORKDIR /app

# ============================================================
# STAGE: prod
# ============================================================
FROM base AS prod
ARG PHP_VERSION

LABEL description="PHP ${PHP_VERSION} Alpine — production base image (security fixes through 2026-12-18)"

RUN { \
        echo 'opcache.enable=1'; \
        echo 'opcache.memory_consumption=256'; \
        echo 'opcache.interned_strings_buffer=64'; \
        echo 'opcache.max_accelerated_files=30000'; \
        echo 'opcache.validate_timestamps=0'; \
        echo 'opcache.save_comments=1'; \
        echo 'opcache.jit=1255'; \
        echo 'opcache.jit_buffer_size=128M'; \
    } > /usr/local/etc/php/conf.d/opcache-prod.ini

RUN php -m

CMD ["php", "-a"]

# ============================================================
# STAGE: dev
# ============================================================
FROM base AS dev
ARG PHP_VERSION

LABEL description="PHP ${PHP_VERSION} Alpine — development base image with Xdebug & tools (security fixes through 2026-12-18)"

RUN apk add --no-cache \
        procps \
        htop \
        btop \
        mc \
        nano \
        wget \
        net-tools \
        bind-tools \
        strace \
        lsof \
        busybox-extras

RUN apk add --no-cache --virtual .xdebug-build-deps $PHPIZE_DEPS linux-headers \
    && if php -r 'exit(PHP_VERSION_ID >= 80600 ? 0 : 1);'; then \
         # Для PHP 8.6 нужен Xdebug 3.6; стабильный 3.5.3 поддерживает PHP только до 8.5.
         xdebug_url="https://github.com/xdebug/xdebug/archive/61a5212380bbd6f4f173ac4b869ba43fc8f5168f.tar.gz"; \
       else \
         xdebug_url="https://pecl.php.net/get/xdebug"; \
       fi \
    && for i in 1 2 3 4 5 6 7 8; do \
         echo "pecl xdebug: attempt ${i}"; \
         rm -rf /tmp/pecl-xdebug; \
         if curl -fsSL --retry 3 --retry-all-errors --retry-delay 2 \
                 -o /tmp/xdebug.tgz "$xdebug_url" \
             && mkdir -p /tmp/pecl-xdebug \
             && tar -xzf /tmp/xdebug.tgz -C /tmp/pecl-xdebug --strip-components=1 \
             && (cd /tmp/pecl-xdebug \
                 && phpize \
                 && ./configure \
                 && make -j"$(nproc)" \
                 && ls modules/ \
                 && MAKEFLAGS= make -j1 install); then \
             rm -rf /tmp/pecl-xdebug /tmp/xdebug.tgz; \
             break; \
         fi; \
         echo "pecl xdebug: failed (attempt ${i}), retrying..." >&2; \
         rm -rf /tmp/pecl-xdebug /tmp/xdebug.tgz /tmp/pear; \
         [ "$i" -eq 8 ] && exit 1; \
         sleep $((i * 5)); \
       done \
    && docker-php-ext-enable xdebug \
    && apk del .xdebug-build-deps \
    && rm -rf /tmp/pear /var/cache/apk/*

RUN { \
        echo 'xdebug.mode=debug,develop,coverage'; \
        echo 'xdebug.start_with_request=trigger'; \
        echo 'xdebug.discover_client_host=1'; \
        echo 'xdebug.client_port=9003'; \
        echo 'xdebug.idekey=PHPSTORM'; \
        echo 'xdebug.log_level=0'; \
    } > /usr/local/etc/php/conf.d/xdebug.ini

RUN { \
        echo 'opcache.enable=1'; \
        echo 'opcache.memory_consumption=256'; \
        echo 'opcache.interned_strings_buffer=64'; \
        echo 'opcache.max_accelerated_files=30000'; \
        echo 'opcache.validate_timestamps=1'; \
        echo 'opcache.revalidate_freq=0'; \
        echo 'opcache.save_comments=1'; \
        echo 'opcache.jit=disable'; \
    } > /usr/local/etc/php/conf.d/opcache-dev.ini

RUN php -m

CMD ["php", "-a"]
