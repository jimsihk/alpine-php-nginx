FROM php:8.4.29-fpm-alpine3.25@sha256:59e30273cbfe476a1f9aa44a99f5ea7f4b121d1fb5879dad4d0440d331692e58

LABEL org.opencontainers.image.title="alpine-php-nginx" \
      org.opencontainers.image.description="Lightweight container with official PHP-FPM & NGINX based on Alpine Linux." \
      org.opencontainers.image.url="https://github.com/jimsihk/alpine-php-nginx" \
      org.opencontainers.image.source="https://github.com/jimsihk/alpine-php-nginx" \
      org.opencontainers.image.documentation="https://github.com/jimsihk/alpine-php-nginx"

# PECL extensions are pinned independently from the official PHP base image.
# renovate: datasource=github-releases depName=krakjoe/apcu versioning=semver
ARG PHP_PECL_APCU_VERSION="5.1.28"
# renovate: datasource=github-releases depName=igbinary/igbinary versioning=semver
ARG PHP_PECL_IGBINARY_VERSION="3.2.16"
# renovate: datasource=github-releases depName=msgpack/msgpack-php versioning=semver
ARG PHP_PECL_MSGPACK_VERSION="3.0.1"
# renovate: datasource=github-releases depName=php-memcached-dev/php-memcached versioning=semver
ARG PHP_PECL_MEMCACHED_VERSION="3.4.0"
# renovate: datasource=github-releases depName=phpredis/phpredis versioning=semver
ARG PHP_PECL_REDIS_VERSION="6.3.0"

# renovate: datasource=apk depName=nginx versioning=loose
ARG NGINX_VERSION="=1.30.9-r0"
# renovate: datasource=apk depName=runit versioning=loose
ARG RUNIT_VERSION="=2.3.1-r0"
# renovate: datasource=apk depName=curl versioning=loose
ARG CURL_VERSION="=8.24.0-r0"
# renovate: datasource=apk depName=gettext versioning=loose
ARG GETTEXT_VERSION="=1.0-r0"
# renovate: datasource=apk depName=libssl3 versioning=loose
ARG LIBSSL3_VERSION="=3.5.10-r0"

# Install the non-PHP runtime packages and retain envsubst without gettext.
RUN set -eux; \
    # Apply available security fixes to inherited Alpine runtime packages only. \
    apk upgrade --no-cache busybox busybox-binsh ssl_client sqlite-libs; \
    apk add --no-cache \
        libssl3${LIBSSL3_VERSION} \
        nginx${NGINX_VERSION} \
        runit${RUNIT_VERSION} \
        curl${CURL_VERSION}; \
    apk add --no-cache --virtual .gettext gettext${GETTEXT_VERSION}; \
    mv /usr/bin/envsubst /tmp/; \
    runDeps="$( \
        scanelf --needed --nobanner /tmp/envsubst \
            | awk '{ gsub(/,/, "\nso:", $2); print "so:" $2 }' \
            | sort -u \
            | xargs -r apk info --installed \
            | sort -u \
    )"; \
    apk add --no-cache $runDeps; \
    apk del .gettext; \
    mv /tmp/envsubst /usr/local/bin/; \
    rm -rf /var/cache/apk/*; \
    rm /etc/nginx/http.d/default.conf

# Probe the actual base-image module list and compile only missing extensions.
# This avoids rebuilding modules that a future official PHP base may already provide.
RUN set -eux; \
    php_extension_loaded() { php -m | grep -iqx "$1"; }; \
    missing_core=""; \
    for extension in exif gd intl mysqli pgsql soap zip; do \
        if php_extension_loaded "$extension"; then \
            echo "Skipping bundled PHP extension: $extension"; \
        else \
            missing_core="$missing_core $extension"; \
        fi; \
    done; \
    missing_pecl=""; \
    for extension in apcu igbinary msgpack memcached redis; do \
        if php_extension_loaded "$extension"; then \
            echo "Skipping bundled PECL extension: $extension"; \
        else \
            missing_pecl="$missing_pecl $extension"; \
        fi; \
    done; \
    if [ -n "$missing_core$missing_pecl" ]; then \
        apk add --no-cache --virtual .build-deps \
            $PHPIZE_DEPS \
            coreutils \
            cyrus-sasl-dev \
            freetype-dev \
            icu-dev \
            libjpeg-turbo-dev \
            libmemcached-dev \
            libpng-dev \
            libxml2-dev \
            libzip-dev \
            postgresql-dev \
            zlib-dev; \
        case " $missing_core " in *" gd "*) docker-php-ext-configure gd --with-freetype --with-jpeg ;; esac; \
        if [ -n "$missing_core" ]; then \
            # Configure extensions concurrently; the official helper configures them serially. \
            printf '%s\\n' $missing_core \
                | xargs -P"$(nproc)" -I '{}' sh -c ' \
                    if [ "$1" = "gd" ]; then \
                        PHPIZE_DEPS= docker-php-ext-configure gd --with-freetype --with-jpeg; \
                    else \
                        PHPIZE_DEPS= docker-php-ext-configure "$1"; \
                    fi \
                ' sh '{}'; \
            # Compile independent extensions concurrently without oversubscribing make jobs. \
            printf '%s\\n' $missing_core \
                | xargs -P"$(nproc)" -I '{}' sh -c ' \
                    PHPIZE_DEPS= docker-php-ext-install -j1 "$1"; \
                ' sh '{}'; \
        fi; \
        # PECL invokes make without a parallel job count by default. Honour the \
        # runner CPU count so PECL builds do not serialize on QEMU targets. \
        export MAKEFLAGS="-j$(nproc)"; \
        for extension in $missing_pecl; do \
            case "$extension" in \
                apcu) version="$PHP_PECL_APCU_VERSION" ;; \
                igbinary) version="$PHP_PECL_IGBINARY_VERSION" ;; \
                msgpack) version="$PHP_PECL_MSGPACK_VERSION" ;; \
                memcached) version="$PHP_PECL_MEMCACHED_VERSION" ;; \
                redis) version="$PHP_PECL_REDIS_VERSION" ;; \
            esac; \
            pecl install "$extension-$version"; \
            docker-php-ext-enable "$extension"; \
        done; \
        rm -rf /tmp/pear ~/.pearrc; \
        runDeps="$( \
            scanelf --needed --nobanner --format '%n#p' --recursive /usr/local \
                | tr ',' '\n' \
                | sort -u \
                | awk 'system("[ -e /usr/local/lib/" $1 " ]") == 0 { next } { print "so:" $1 }' \
        )"; \
        apk add --no-cache $runDeps; \
        apk del .build-deps; \
        rm -rf /var/cache/apk/*; \
    else \
        echo "All required PHP extensions are already provided by the base image; skipping compilation."; \
    fi

# Add NGINX, service and application configuration.
COPY --chown=nobody rootfs/ /

# Migrate the existing configuration into the official PHP image paths.
# Keep compatibility aliases for users mounting the historical /etc/php* paths.
RUN set -eux; \
    mkdir -p "$PHP_INI_DIR/conf.d" /usr/local/etc/php-fpm.d; \
    cp "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"; \
    cp -a /etc/php/conf.d/. "$PHP_INI_DIR/conf.d/"; \
    cp -a /etc/php/php-fpm.d/. /usr/local/etc/php-fpm.d/; \
    rm -rf /etc/php; \
    ln -s "$PHP_INI_DIR" /etc/php; \
    ln -s "$PHP_INI_DIR" /etc/php8; \
    ln -s /usr/local/etc/php-fpm.d "$PHP_INI_DIR/php-fpm.d"; \
    chown -R nobody:nobody "$PHP_INI_DIR/conf.d" /usr/local/etc/php-fpm.d /etc/nginx /run /var/lib/nginx /var/log/nginx

# Switch to the same unprivileged runtime identity as the previous image.
USER nobody

WORKDIR /var/www/html

ENV nginx_root_directory=/var/www/html \
    client_max_body_size=2M \
    clear_env=no \
    allow_url_fopen=On \
    allow_url_include=Off \
    display_errors=Off \
    file_uploads=On \
    max_execution_time=0 \
    max_input_time=-1 \
    max_input_vars=1000 \
    memory_limit=128M \
    post_max_size=8M \
    upload_max_filesize=2M \
    zlib_output_compression=On \
    date_timezone=UTC \
    opcache_jit_buffer_size=0 \
    opcache_jit=1235 \
    opcache_memory_consumption=128 \
    opcache_interned_strings_buffer=16 \
    opcache_max_accelerated_files=15000 \
    custom_router='' \
    envsubst_config_list="/etc/nginx/nginx.conf \
                          /usr/local/etc/php/conf.d/custom.ini \
                          /usr/local/etc/php/conf.d/custom-opcache-jit.ini \
                          /usr/local/etc/php-fpm.d/www.conf"

EXPOSE 8080

# Let runit start NGINX & PHP-FPM through the repository's custom entrypoint.
ENTRYPOINT [ "/bin/docker-entrypoint.sh" ]

# Preserve the previous Alpine image's SIGTERM stop contract; runit handles service shutdown.
STOPSIGNAL SIGTERM

HEALTHCHECK --timeout=10s CMD curl --silent --fail http://127.0.0.1:8080/fpm-ping || exit 1
