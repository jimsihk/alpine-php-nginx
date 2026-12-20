# PHP-FPM / NGINX regression baseline

This suite establishes the runtime contract of the currently published APK-based
image before the PHP base-image migration. The test Compose project pulls the
published `dev` image instead of rebuilding the Dockerfile: the original PHP APK pin (`8.4.28-r0`) is no longer available from the moving
Alpine repository. The PHP runtime packages are now installed by their `php84`
package names without a PHP patch-version constraint; the runtime baseline
remains the published `dev` image and is identified from the pulled artifact.

The first successful Step 0 CI run records the exact image ID, repository digest,
creation time and size, Alpine release, CLI PHP version, CLI module list, FPM
module/version inventory, effective INI values, runtime identity and individual
test results. Trivy and Anchore scan the same published baseline image.

Expected source Dockerfile identity before migration:

- Base: `alpine:3.25.1` (manifest digest pinned in `Dockerfile`).
- PHP runtime package family: `php84` (no PHP patch-version pin).
- The published `dev` image used for runtime baseline tests is independent of
  the source package resolution.
- Runtime user: `nobody` (UID 65534).
- NGINX listener: `8080`.
- PHP-FPM socket: `/run/php-fpm.sock`.

The exact PHP patch version and image identity are taken from the pulled artifact,
not inferred from the Dockerfile's package pin.

## Contract covered

- CLI and FPM PHP versions and every explicitly installed PHP extension in
  both SAPIs, including Zend OPcache, database, XML, image, crypto and PECL
  modules.
- Presence of every explicitly installed APK package from the Dockerfile
  (`php84` runtime/extension packages, `libssl3`, NGINX, runit, curl and GNU
  libiconv), plus an inventory of installed package versions. The temporary
  gettext build package is not part of the runtime package manifest.
- Availability of the expected runtime executables (`php`, `php-fpm`, `nginx`,
  `runsvdir`, `curl` and `envsubst`).
- Effective environment-driven INI settings, timezone, OPcache/JIT and
  `expose_php`; the test verifies custom-router substitution and that NGINX
  variables such as `$uri` and `$is_args` survive `envsubst`.
- Static-file serving, PHP execution, index fallback, custom-router selection,
  response headers, gzip, uploads and NGINX request-body limits.
- FPM socket accessibility, ping/status endpoints, ondemand pool settings,
  worker environment, process limits and worker output configuration.
- `nobody` execution, writable runtime directories, runit/NGINX/FPM process
  presence, startup-script ordering and failure handling, and SIGTERM shutdown.
- Runtime execution on all published platforms (386, amd64, arm/v7, arm64,
  ppc64le and s390x), plus vulnerability scans of the published baseline image.

## Known issue discovered during baseline testing

When `custom_router` is set to an existing PHP file (for example `/r.php`),
the current NGINX `try_files` flow serves that file as static text instead of
passing it to PHP-FPM. This exposes the PHP source. The passing baseline check
uses a static custom-router target and separately verifies direct PHP execution;
it does not treat PHP source disclosure as acceptable behaviour. A PHP custom
router must be corrected and re-tested before relying on that configuration.

## Reusing the suite after migration

Run the same Compose project and `run_tests.sh` against the migrated image.
Only set explicit expectation variables for genuine version or path changes,
for example `EXPECTED_PHP_VERSION` or a future documented config-path variable.
Do not fork the assertions or weaken the contract for the migrated image.

The baseline is accepted only when the runtime test job, startup-failure check
and shutdown check pass against the unchanged APK-based artifact. Record the
published image digest with those results so the migration comparison is
reproducible.
