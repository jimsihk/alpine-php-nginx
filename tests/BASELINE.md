# PHP-FPM / NGINX regression baseline

This document defines the runtime compatibility contract established before the
PHP base-image migration. It records expected behaviour and configuration for
the existing APK-based image; it is a specification for regression testing,
not an instruction to pull the published `:dev` image during pull-request
validation.

## PR validation image

For each pull request, `.github/workflows/test-pr.yml` builds the image from
the PR's Dockerfile and source once for each supported architecture. The image
is loaded locally and tagged with the PR commit SHA and architecture. The
runtime regression suite, Trivy and Anchore all consume that same locally built
candidate image. PR validation does not substitute the mutable published
`:dev` tag, publish temporary PR images, or rebuild a separate image for
testing and scanning.

The workflow records the candidate image ID, OS/architecture and creation
metadata in the job summary. The image tag used by the test and scan steps
identifies the same local build for that architecture.

## Expected source Dockerfile identity before migration

- Base: `alpine:3.25.1` (manifest digest pinned in `Dockerfile`).
- PHP runtime package family: `php84` (no PHP patch-version pin).
- Runtime user: `nobody` (UID 65534).
- NGINX listener: `8080`.
- PHP-FPM socket: `/run/php-fpm.sock`.

The exact PHP patch version and image identity are taken from the image built
for the test run, not inferred from the Dockerfile's package pin. The original
published APK-based image informed this contract, but the mutable published
tag is not the PR test artifact.

## Contract covered

- CLI and FPM PHP versions and every explicitly installed PHP extension in
  both SAPIs, including Zend OPcache, database, XML, image, crypto and PECL
  modules.
- Presence of every explicitly installed APK package from the Dockerfile
  (`php84` runtime/extension packages, `libssl3`, NGINX, runit, curl and GNU
  libiconv), plus an inventory of installed package versions. The temporary
  gettext build package is not part of the runtime package manifest.
- Availability of the expected runtime executables (`php`, `php-fpm`,
  `nginx`, `runsvdir`, `curl` and `envsubst`).
- Effective environment-driven INI settings, timezone, OPcache/JIT and
  `expose_php`; the test verifies custom-router substitution and that NGINX
  variables such as `$uri` and `$is_args` survive `envsubst`.
- Static-file serving, PHP execution, index fallback, custom-router selection,
  response headers, gzip, uploads and NGINX request-body limits.
- FPM socket accessibility, ping/status endpoints, ondemand pool settings,
  worker environment, process limits and worker output configuration.
- `nobody` execution, writable runtime directories, runit/NGINX/FPM process
  presence, startup-script ordering and failure handling, and SIGTERM shutdown.
- Runtime execution on all six supported platforms:
  `linux/386`, `linux/amd64`, `linux/arm/v7`, `linux/arm64`,
  `linux/ppc64le` and `linux/s390x`.

## Known issue discovered during baseline testing

When `custom_router` is set to an existing PHP file (for example `/r.php`),
the current NGINX `try_files` flow serves that file as static text instead of
passing it to PHP-FPM. This exposes the PHP source. The passing baseline check
uses a static custom-router target and separately verifies direct PHP execution;
it does not treat PHP source disclosure as acceptable behaviour. A PHP custom
router must be corrected and re-tested before relying on that configuration.

## Reusing the suite after migration

Run the same Compose project and `run_tests.sh` against the image built from
the candidate source for each architecture. Only set explicit expectation
variables for genuine version or path changes, for example
`EXPECTED_PHP_VERSION` or a future documented config-path variable. Do not
fork the assertions or weaken the contract for the migrated image.

The baseline is accepted only when the runtime test job, startup-failure check
and shutdown check pass against the PR-built candidate on all six platforms.
Record the candidate image ID and platform with those results so the migration
comparison is reproducible.

## Published image tag validation

Validation of the published `:dev` and `:latest` tags is a separate
post-publication concern. The existing `build.yml` / `nightly.yml` publishing
lifecycle remains authoritative for which workflow publishes each tag;
published-tag validation should pull and test the resulting registry artifact,
not change the PR candidate test path described above. The separate follow-up
for post-publication tag validation is tracked in
[Issue #411](https://github.com/jimsihk/alpine-php-nginx/issues/411).
