#!/usr/bin/env sh
PHP_VERSION="$(php -r 'echo PHP_VERSION;')"
curl --silent --fail http://app:8080 | grep -F "$PHP_VERSION"
