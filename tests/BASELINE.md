# PHP-FPM / NGINX runtime test guide

This guide explains, in plain language, what the regression tests check and how
to keep them up to date. It is intended for anyone maintaining this image,
including developers who are new to Docker, PHP-FPM or NGINX.

The tests describe the behaviour that the current image must keep. They are
especially important when changing the PHP base image, Alpine version,
installed packages, PHP settings, NGINX configuration or startup scripts.

## 1. What happens when a pull request is opened?

The workflow in `.github/workflows/test-pr.yml` builds the image from the
pull request's own source code. It does not download the published `:dev`
image and use that as a replacement.

The same newly built image is then used for the runtime tests and security
scans. This matters because it means the tests check the code being proposed
in the pull request, rather than an older image from a registry.

The workflow repeats this process for all six supported platforms:

| Platform | What it means |
| --- | --- |
| `linux/386` | 32-bit x86 |
| `linux/amd64` | 64-bit x86 |
| `linux/arm/v7` | 32-bit ARM |
| `linux/arm64` | 64-bit ARM |
| `linux/ppc64le` | 64-bit PowerPC, little-endian |
| `linux/s390x` | IBM Z / LinuxONE |

Some platforms run natively on the GitHub runner. Others use QEMU to emulate
the target CPU architecture. A feature that works on one architecture may be
missing or behave differently on another, so all six builds are important.

The workflow also runs Trivy and Anchore scans against the same image. At
present, vulnerability findings from these scans are configured as
non-blocking: Trivy uses `exit-code: 0` and Anchore uses `fail-build: false`.
The scan results are still useful to review, but a passing workflow does not
mean that the image has no vulnerabilities.

## 2. What does the test image represent?

This suite was first established against the pre-migration Alpine image. Its
original baseline used Alpine Linux 3.25.1 and the PHP 8.4 APK package family
(`php84`). The migrated image now starts from the official
`php:8.4.29-fpm-alpine3.25` multi-platform image and builds the required
additional extensions with the official PHP helper scripts.

The behaviour contract remains the same:

- NGINX listens on port `8080`.
- PHP-FPM listens on `/run/php-fpm.sock`.
- NGINX and PHP-FPM run as the unprivileged `nobody` user (UID 65534).
- The same PHP extension and effective configuration checks run against CLI
  and FPM.

The suite uses `EXPECTED_PHP_PACKAGING` to distinguish only the legitimate
packaging difference: set it to `apk` for the original Step 0 baseline and
`official` for the migrated image. The default Compose configuration selects
`official`. The PHP version expectation remains independently configurable.

## 3. What is tested?

### A. PHP CLI and PHP-FPM are both usable

PHP has two ways of running in this image:

- **CLI** runs PHP commands from a terminal or shell script.
- **PHP-FPM** runs PHP scripts for web requests received by NGINX.

The suite checks both. It verifies the PHP version and confirms that every
expected extension is loaded in both environments.

The extensions include database drivers (`mysqli`, `pgsql`), networking and
security support (`openssl`, `curl`, `sodium`), XML and document support,
image support, and the PECL extensions APCu, igbinary, msgpack, Memcached and
Redis. Igbinary and msgpack are also required dependencies of the Memcached
extension. It also checks Zend OPcache.

Why this matters: an extension can be available in CLI but missing from
PHP-FPM, or the other way around. A web application may then work in a command
line test but fail when a real web request reaches it.

### B. Required Alpine packages and commands are present

The suite prints the installed APK package/version inventory and checks the
runtime packages for the selected packaging mode:

- `EXPECTED_PHP_PACKAGING=apk` checks the original PHP 8.4 APK package family,
  including its PHP extensions and GNU libiconv package.
- `EXPECTED_PHP_PACKAGING=official` checks that PHP is not installed through
  APK and that the remaining runtime APK packages (NGINX, runit, curl and
  libssl) are present.

The official PHP image provides GNU libiconv, so the separate copied
iconv module and the top-level GNU libiconv APK package are no longer needed.
The runtime still needs the `gnu-libiconv-libs` shared library package;
the suite checks that package and verifies PHP reports `ICONV_IMPL=libiconv`.
It also exercises `//TRANSLIT` and checks for successful ASCII output
without pinning the exact transliteration spelling, which is implementation-
dependent.

The build temporarily installs gettext and PHP extension build dependencies.
The suite checks that gettext and the build-only dependency groups are removed
from the final runtime image, while `envsubst` itself remains available.

It separately checks that these commands can be found:

- `php`
- `php-fpm`
- `nginx`
- `runsvdir`
- `curl`
- `envsubst`

Why this matters: a command can disappear when packages are reorganised or
when a build-only dependency is removed. The image may still build but fail
when it starts.

### C. PHP configuration values are correct in both environments

The suite checks the effective PHP INI values, not just whether a
configuration file exists. It checks CLI and FPM separately.

The settings cover:

| Setting | Expected value in this test | Why it is checked |
| --- | --- | --- |
| `date.timezone` | `Asia/Tokyo` | Confirms the environment variable is applied. |
| `memory_limit` | `96M` | Confirms the environment variable is applied. |
| `allow_url_fopen` | On | Keeps URL-aware file access enabled. |
| `allow_url_include` | Off | Prevents including remote files through URL wrappers. |
| `display_errors` | Off | Avoids displaying PHP errors to visitors. |
| `file_uploads` | On | Allows HTTP file uploads. |
| `max_execution_time` | `0` | Checks the configured script execution limit. |
| `max_input_time` | `-1` | Checks the configured input parsing limit. |
| `max_input_vars` | `1000` | Limits the number of input variables. |
| `post_max_size` | `8M` | Checks the maximum accepted POST body size in PHP. |
| `upload_max_filesize` | `2M` | Checks the maximum size of one uploaded file. |
| `zlib.output_compression` | On | Checks PHP output compression configuration. |
| `expose_php` | Off | Prevents PHP from advertising its version in the response header. |
| OPcache | Enabled | Confirms the opcode cache is available and enabled. |
| OPcache memory / strings / files | `128` / `16` / `15000` | Protects the configured cache capacity. |
| OPcache JIT buffer / mode | `0` / `1235` when supported | Checks the configured JIT settings. |

The test Compose file deliberately overrides the timezone and memory limit to
`Asia/Tokyo` and `96M`. This is a test of environment-variable substitution;
it is not a statement that these are the image's normal production defaults.

**Important detail about the CLI test:** the test does not read the CLI
configuration from the separate test-runner container. The PHP fixture
(`tests/fixtures/contract.php`) starts a PHP CLI command inside the application
container and returns those values in its JSON response. The test runner then
checks those returned values. This ensures that the CLI assertions describe
the actual image under test.

Some supported architectures may be built without OPcache JIT directives.
When both JIT directives are unavailable, the test accepts that architecture
condition. If only one directive is missing, the test fails because the
configuration is inconsistent.

### D. NGINX serves files and sends PHP requests to PHP-FPM

The suite sends HTTP requests to the running test container and checks that:

- A normal static text file is returned correctly.
- A PHP file is executed and returns the expected response.
- Requests to `/` use the PHP index fallback.
- The configured custom router is selected.
- A PHP file can be requested directly and executed.
- A missing PHP script returns HTTP 404.
- The PHP version is not exposed through the `X-Powered-By` header.
- The NGINX `Server` header is present.
- A response is gzip-compressed when the client asks for gzip.

These checks help catch routing changes that could make a working web
application return the wrong content or status code.

### E. Upload and request-size limits work

The suite submits a small file and confirms that PHP receives the original
contents.

It then submits a file larger than PHP's configured
`upload_max_filesize` and checks that PHP reports the expected upload error.
Finally, it sends a request body larger than the test NGINX limit and checks
that NGINX rejects it with HTTP 413 (Payload Too Large).

This checks two different limits: PHP's per-file upload limit and NGINX's
maximum request-body limit.

### F. PHP-FPM and its service configuration work

The PHP fixture reports information from the running PHP-FPM worker. The suite
checks that:

- The PHP-FPM socket exists and is accessible.
- The FPM ping endpoint responds with HTTP 200.
- The FPM status endpoint responds with HTTP 200.
- The FPM worker receives the expected environment variable.
- The worker runs as `nobody`.
- The configured FPM pool settings are present, including the socket path,
  ondemand process manager, process limits, idle timeout, request recycling,
  environment handling and worker-output settings.

Why this matters: PHP can be installed correctly but still fail to accept
requests if the socket, worker permissions or pool configuration is wrong.

### G. The container starts and runs with limited privileges

The suite checks that the runtime user is `nobody`, rather than root, and that
the directories needed by the services are writable by the runtime process:

- `/run`
- `/tmp`
- `/var/log/nginx`
- `/var/lib/nginx`

It also checks that runit, NGINX and PHP-FPM processes are running.

The two example startup scripts in `tests/fixtures/init.d/` write markers that
prove startup scripts ran in filename order: `10-first` before `20-second`.

The workflow separately runs the `99-fail` startup fixture. That script is
expected to make startup fail with exit code `23`. This verifies that a
failing user startup script is not silently ignored.

### H. Shutdown is clean

After the runtime test, the workflow stops the application container. It
checks the container's exit state and looks for the expected shutdown messages
from runit, NGINX and PHP-FPM.

This catches problems where the container starts correctly but does not stop
its services properly when Docker sends a termination signal.

## 4. Where to look when maintaining the tests

| File | What it is for |
| --- | --- |
| `Dockerfile` | Defines the official PHP base image, extension builds, remaining APK packages, runtime user, environment defaults and startup command. |
| `docker-compose.test.yml` | Starts the application container and the separate test-runner container; mounts the test fixtures and supplies test environment values. |
| `run_tests.sh` | Contains most of the assertions. Each `PASS` or `FAIL` line describes one check. |
| `tests/fixtures/contract.php` | Runs inside the application container and reports PHP-FPM details plus the actual CLI INI values. |
| `tests/fixtures/index.php` | Provides the small PHP index-fallback test. |
| `tests/fixtures/r.php` | Provides the direct PHP-script execution test. |
| `tests/fixtures/contract-static.txt` | Provides the static-file test content. |
| `tests/fixtures/contract-router.txt` | Provides the static custom-router target. |
| `tests/fixtures/init.d/10-first` and `20-second` | Prove startup scripts run in filename order. |
| `tests/fixtures/init.d/99-fail` | Proves a failing startup script makes container startup fail. |
| `.github/workflows/test-pr.yml` | Builds and tests the candidate image on all six platforms, then runs the scans and checks shutdown/startup-failure behaviour. |

## 5. How to update the tests when changing the image

When changing the Dockerfile, PHP configuration or service configuration,
please update the tests and this guide in the same pull request if the expected
runtime behaviour changes.

Use this checklist:

1. **Check the Dockerfile package list.** Keep the runtime APK package lists
   aligned with the Dockerfile for both `EXPECTED_PHP_PACKAGING=apk` and
   `EXPECTED_PHP_PACKAGING=official`. Do not add temporary build-only
   packages or extension compilation dependencies to either runtime list.
2. **Check PHP extensions.** If an extension is intentionally added or
   removed, update both extension lists in `run_tests.sh`: the CLI list and
   the FPM list. Keep them aligned so both ways of running PHP are tested.
3. **Check PHP settings.** If a default or supported environment variable
   changes, update the corresponding expected value in `run_tests.sh` and,
   where relevant, the values in `docker-compose.test.yml`. Keep CLI and FPM
   assertions consistent.
4. **Check the fixture.** If a new runtime value needs to be inspected, add it
   to the JSON response in `tests/fixtures/contract.php`. For CLI settings,
   add the name to both the CLI probe key list and the CLI values returned by
   the fixture.
5. **Check service behaviour.** If routing, uploads, FPM, startup or shutdown
   behaviour changes, update or add a focused fixture and assertion. Avoid
   changing an expected response just to make a failing test pass; first
   confirm that the new behaviour is intentional and compatible.
6. **Update this guide.** Explain what changed, why the expected behaviour is
   correct, and which test now protects it.
7. **Run and inspect CI on all six platforms.** Do not assume an amd64 pass
   proves that ARM, 386, ppc64le or s390x behaves the same way.

When a PHP version or configuration path changes as part of a migration, use
the existing expectation variables where possible (for example,
`EXPECTED_PHP_VERSION`). Do not create a separate weaker copy of the suite
for the new image. The purpose of this baseline is to compare the old and new
images against the same behaviour contract.

## 6. Known limitation: PHP custom-router targets

There is a known issue when `custom_router` points to an existing PHP file
(for example, `/r.php`). The current NGINX `try_files` flow can serve that
file as plain text instead of sending it to PHP-FPM. That can expose the PHP
source code.

The passing custom-router test uses a static text file. It does **not** prove
that routing to a PHP file is safe. Do not treat this behaviour as acceptable.
The separate follow-up is tracked in
[Issue #412](https://github.com/jimsihk/alpine-php-nginx/issues/412).

## 7. What counts as a passing baseline?

The baseline is accepted only when, on every supported platform:

- The candidate image builds successfully.
- The runtime assertions in `run_tests.sh` have no failures.
- The startup-failure test exits with the expected code `23`.
- The application container shuts down with the expected state and service
  shutdown messages.
- The workflow's final `build-and-test-pr` check succeeds.

Review the Trivy and Anchore output as well. Remember that their current
vulnerability-finding settings are non-blocking, so their presence in a
successful workflow is not proof of a clean vulnerability report.

The workflow records the image ID and platform in its job summary. Keep these
details with migration test results so that a later comparison can identify
exactly which image was tested.

## 8. What this suite does not prove

These tests protect the specific runtime behaviours described above. They do
not prove that every application will work with the image, that every possible
NGINX/PHP configuration is correct, or that the image has no security
vulnerabilities.

In particular:

- The security scans report findings but are currently configured not to fail
  the workflow solely because vulnerabilities are found.
- The static custom-router test does not cover the known PHP custom-router
  source-disclosure issue described above.
- The suite tests the listed PHP settings and extensions; it is not a complete
  audit of every PHP setting or every installed file.
- A passing PR build tests the candidate image. Testing the published `:dev`
  or `:latest` registry tags is a separate post-publication task, tracked in
  [Issue #411](https://github.com/jimsihk/alpine-php-nginx/issues/411).
