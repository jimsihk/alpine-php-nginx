# PHP-FPM / NGINX regression baseline

This suite establishes the runtime contract of the APK-based image before the
PHP base-image migration. \`docker-compose.test.yml\` builds the image under test
and runs the same \`run_tests.sh\` contract suite against its PHP-FPM service.
The fixture files are mounted only by the test Compose project and are not part
of the published image.

## Baseline identity

The first successful Step 0 CI run is the recorded baseline. The workflow logs
and job summary record the Git commit, image ID and size, Alpine release, CLI
PHP version, CLI module list, FPM module/version inventory, effective INI
values, runtime identity, and individual test results. Existing multi-platform
Buildx and Trivy/Anchore jobs remain part of the same workflow.

Expected source-image identity before migration:

- Base: \`alpine:3.25.1\` (manifest digest pinned in \`Dockerfile\`).
- PHP APK package: \`8.4.28-r0\` (PHP runtime version \`8.4.28\`).
- Runtime user: \`nobody\` (UID 65534).
- NGINX listener: \`8080\`.
- PHP-FPM socket: \`/run/php-fpm.sock\`.

## Contract covered

- CLI and FPM PHP versions and the required core, APCu, Memcached and Redis
  extensions in both SAPIs.
- Effective environment-driven INI settings, timezone, OPcache/JIT and
  \`expose_php\`; an environment-substituted custom router also verifies that
  unrelated NGINX variables survive \`envsubst\`.
- Static-file serving, PHP execution, missing-script handling, custom routing,
  response headers, gzip, uploads and NGINX request-body limits.
- FPM socket accessibility, ping/status endpoints, ondemand pool settings,
  worker environment, process limits and worker output configuration.
- \`nobody\` execution, writable runtime directories, runit/NGINX/FPM process
  presence, startup-script ordering and failure handling, and SIGTERM shutdown.
- Existing multi-architecture image builds and vulnerability scans.

## Reusing the suite after migration

Run the same Compose project and \`run_tests.sh\` against the migrated image.
Only set explicit expectation variables for genuine version or path changes,
for example \`EXPECTED_PHP_VERSION\` or a future documented config-path variable.
Do not fork the assertions or weaken the contract for the migrated image.

The baseline must be accepted only when the test job, startup-failure check and
shutdown check pass against the unchanged APK-based runtime. Until that CI run
has completed successfully, Step 0 remains in progress.
