#!/usr/bin/env sh
set -eu
APP_URL=${APP_URL:-http://app:8080}
EXPECTED_PHP_VERSION=${EXPECTED_PHP_VERSION:-8.4}
EXPECTED_TIMEZONE=${EXPECTED_TIMEZONE:-Asia/Tokyo}
EXPECTED_MEMORY_LIMIT=${EXPECTED_MEMORY_LIMIT:-96M}
EXPECTED_FPM_ENV=${EXPECTED_FPM_ENV:-visible-to-fpm}
TEST_IMAGE_NAME=${TEST_IMAGE_NAME:-jimsihk/alpine-php-nginx:dev}
TEST_COMMIT_SHA=${TEST_COMMIT_SHA:-published-dev-tag}
PASS_COUNT=0
FAIL_COUNT=0
REPORT=/tmp/regression-test-results.txt
: > "$REPORT"
pass() { printf 'PASS: %s\n' "$1" | tee -a "$REPORT"; PASS_COUNT=$((PASS_COUNT + 1)); }
fail() { printf 'FAIL: %s -- %s\n' "$1" "$2" | tee -a "$REPORT"; FAIL_COUNT=$((FAIL_COUNT + 1)); }
check_contains() {
    name=$1; value=$2; expected=$3
    case "$value" in *"$expected"*) pass "$name" ;; *) fail "$name" "expected '$expected' in '$value'" ;; esac
}
check_equal() {
    name=$1; actual=$2; expected=$3
    if [ "$actual" = "$expected" ]; then pass "$name"; else fail "$name" "expected '$expected', got '$actual'"; fi
}
check_disabled() {
    name=$1; actual=$2
    case "$actual" in ""|0|Off|off) pass "$name" ;; *) fail "$name" "expected disabled, got '$actual'" ;; esac
}
json_value() {
    file=$1; expression=$2
    php -r '$d=json_decode(file_get_contents($argv[1]), true); $v=eval("return " . $argv[2] . ";"); if (is_bool($v)) { echo $v ? "true" : "false"; } elseif (is_array($v) || is_object($v)) { echo json_encode($v); } elseif ($v === null) { echo "null"; } else { echo $v; }' "$file" "$expression"
}
printf '%s\n' '=== Alpine PHP-FPM / NGINX regression baseline ===' | tee -a "$REPORT"
printf 'Image: %s\nImage reference: %s\n' "$TEST_IMAGE_NAME" "$TEST_COMMIT_SHA" | tee -a "$REPORT"
printf '\n--- Runtime identity ---\n' | tee -a "$REPORT"
cat /etc/os-release | tee -a "$REPORT"
php -v | tee -a "$REPORT"
php -m | tee -a "$REPORT"
printf '\n--- CLI configuration ---\n' | tee -a "$REPORT"
php --ini | tee -a "$REPORT"
php -r 'foreach (["date.timezone","allow_url_fopen","allow_url_include","display_errors","file_uploads","max_execution_time","max_input_time","max_input_vars","memory_limit","post_max_size","upload_max_filesize","zlib.output_compression","expose_php","opcache.enable","opcache.enable_cli","opcache.jit_buffer_size","opcache.jit","opcache.memory_consumption","opcache.interned_strings_buffer","opcache.max_accelerated_files"] as $key) printf("%s=%s\n", $key, ini_get($key));' | tee -a "$REPORT"
printf 'Runtime user: %s (uid %s)\n' "$(id -un)" "$(id -u)" | tee -a "$REPORT"
printf '\n--- PHP CLI assertions ---\n' | tee -a "$REPORT"
CLI_VERSION=$(php -r 'echo PHP_VERSION;')
check_contains 'CLI PHP version' "$CLI_VERSION" "$EXPECTED_PHP_VERSION"
CLI_MODULES=$(php -m | tr '[:upper:]' '[:lower:]')
for module in mysqli pgsql openssl curl soap xml fileinfo phar intl dom xmlreader ctype session iconv tokenizer zip simplexml mbstring gd sodium exif apcu igbinary msgpack memcached redis 'zend opcache'; do
    if printf '%s\n' "$CLI_MODULES" | grep -Fxiq -- "$module"; then pass "CLI extension: $module"; else fail "CLI extension: $module" 'module not loaded'; fi
done
check_equal 'CLI runtime user is nobody' "$(id -un)" 'nobody'
printf '\n--- Runtime APK package assertions ---\n' | tee -a "$REPORT"
EXPECTED_PHP_PACKAGING=${EXPECTED_PHP_PACKAGING:-apk}
printf 'PHP packaging mode: %s\nInstalled APK package inventory:\n' "$EXPECTED_PHP_PACKAGING" | tee -a "$REPORT"
apk info -v | sort | tee -a "$REPORT"
case "$EXPECTED_PHP_PACKAGING" in
    apk)
        # Original Step 0 baseline: PHP and its extensions were installed as APK packages.
        REQUIRED_APK_PACKAGES='php84 php84-fpm php84-opcache php84-pecl-apcu php84-pecl-memcached php84-pecl-redis php84-mysqli php84-pgsql php84-openssl php84-curl php84-soap php84-xml php84-fileinfo php84-phar php84-intl php84-dom php84-xmlreader php84-ctype php84-session php84-iconv php84-tokenizer php84-zip php84-simplexml php84-mbstring php84-gd php84-sodium php84-exif libssl3 nginx runit curl gnu-libiconv'
        ;;
    official)
        # Migrated image: PHP is compiled into the official PHP base image, not APK-managed.
        REQUIRED_APK_PACKAGES='libssl3 nginx runit curl gnu-libiconv-libs'
        if apk info -v | grep -Eq '^php[0-9]+(-|$)'; then
            fail 'PHP is not installed from APK packages' 'found an APK-managed PHP package'
        else
            pass 'PHP is supplied by the official PHP base image'
        fi
        ;;
    *)
        fail 'PHP packaging mode is valid' "expected apk or official, got '$EXPECTED_PHP_PACKAGING'"
        REQUIRED_APK_PACKAGES=''
        ;;
esac
for package in $REQUIRED_APK_PACKAGES; do
    if apk info -e "$package" >/dev/null 2>&1; then
        installed=$(apk info -v "$package" | head -n 1)
        pass "APK package installed: $installed"
    else
        fail "APK package installed: $package" 'required runtime package is missing'
    fi
done
# Build-only tools and dependency groups must not remain in the runtime image.
for package in .gettext gettext .build-deps .phpize-deps .phpize-deps-configure; do
    if apk info -e "$package" >/dev/null 2>&1; then fail "Build-only APK package removed: $package" 'package remains in the runtime image'; else pass "Build-only APK package removed: $package"; fi
done
for executable in php php-fpm nginx runsvdir curl envsubst; do
    if command -v "$executable" >/dev/null 2>&1; then pass "Runtime executable available: $executable"; else fail "Runtime executable available: $executable" 'command not found'; fi
done
# Verify the official PHP image uses GNU libiconv. The exact //TRANSLIT
# spelling is implementation-dependent, so assert that it succeeds and returns
# ASCII rather than requiring one particular approximation (for example, "caf'e").
ICONV_IMPL=$(php -r 'echo ICONV_IMPL;')
check_equal 'PHP iconv implementation is GNU libiconv' "$ICONV_IMPL" 'libiconv'
if php -r '$value = iconv("UTF-8", "ASCII//TRANSLIT", "café"); exit($value !== false && preg_match("/^[\\x20-\\x7E]+$/D", $value) === 1 ? 0 : 1);'; then
    pass 'PHP iconv ASCII transliteration works'
else
    fail 'PHP iconv ASCII transliteration works' 'conversion failed or produced non-ASCII output'
fi
printf '\n--- HTTP and FPM assertions ---\n' | tee -a "$REPORT"
HTTP_HEADERS=/tmp/contract-headers.txt
HTTP_BODY=/tmp/contract-body.txt
HTTP_STATUS=$(curl --silent --show-error --output "$HTTP_BODY" --dump-header "$HTTP_HEADERS" --write-out '%{http_code}' "$APP_URL/contract-static.txt")
check_equal 'NGINX serves static file' "$HTTP_STATUS:$(cat "$HTTP_BODY")" '200:static-file-serving-ok'
HTTP_STATUS=$(curl --silent --show-error --output "$HTTP_BODY" --dump-header "$HTTP_HEADERS" --write-out '%{http_code}' "$APP_URL/contract.php?check=runtime")
check_equal 'NGINX executes PHP' "$HTTP_STATUS" '200'
check_equal 'Index fallback executes PHP' "$(curl --silent --show-error "$APP_URL/")" 'index-fallback-ok'
HTTP_STATUS=$(curl --silent --show-error --output "$HTTP_BODY" --write-out '%{http_code}' "$APP_URL/route-check?route=works")
check_equal 'Custom router target is selected' "$HTTP_STATUS:$(cat "$HTTP_BODY")" '200:custom-router-static-fallback-ok'
check_equal 'Direct PHP script execution' "$(curl --silent --show-error "$APP_URL/r.php?route=works")" 'custom-router-ok:works'
HTTP_STATUS=$(curl --silent --show-error --output "$HTTP_BODY" --write-out '%{http_code}' "$APP_URL/not-found.php")
check_equal 'Missing PHP script returns 404' "$HTTP_STATUS" '404'
if grep -qi '^X-Powered-By:' "$HTTP_HEADERS"; then fail 'PHP version header is hidden' 'X-Powered-By was exposed'; else pass 'PHP version header is hidden'; fi
if grep -qi '^Server: nginx' "$HTTP_HEADERS"; then pass 'NGINX server header is present'; else fail 'NGINX server header is present' 'missing or unexpected Server header'; fi
curl --silent --show-error --dump-header "$HTTP_HEADERS" --output /dev/null -H 'Accept-Encoding: gzip' "$APP_URL/contract-static.txt"
if grep -qi '^Content-Encoding: gzip' "$HTTP_HEADERS"; then pass 'NGINX gzip compression'; else fail 'NGINX gzip compression' 'response was not gzip encoded'; fi
curl --silent --show-error --output "$HTTP_BODY" "$APP_URL/contract.php?check=runtime"
printf '\nFPM runtime inventory and effective configuration:\n' | tee -a "$REPORT"
cat "$HTTP_BODY" | tee -a "$REPORT"
printf '\n--- PHP CLI configuration assertions ---\n' | tee -a "$REPORT"
# Read CLI INI values from the application container through the runtime fixture.
# This avoids accidentally testing the separate test-runner container's PHP config.
cli_ini() { json_value "$HTTP_BODY" "\$d['cli_ini']['$1']"; }
check_equal 'CLI timezone substitution' "$(cli_ini 'date.timezone')" "$EXPECTED_TIMEZONE"
check_equal 'CLI URL fopen setting' "$(cli_ini 'allow_url_fopen')" '1'
check_disabled 'CLI URL include disabled' "$(cli_ini 'allow_url_include')"
check_disabled 'CLI display_errors disabled' "$(cli_ini 'display_errors')"
check_equal 'CLI file_uploads setting' "$(cli_ini 'file_uploads')" '1'
check_equal 'CLI max_execution_time setting' "$(cli_ini 'max_execution_time')" '0'
check_equal 'CLI max_input_time setting' "$(cli_ini 'max_input_time')" '-1'
check_equal 'CLI max_input_vars setting' "$(cli_ini 'max_input_vars')" '1000'
check_equal 'CLI memory_limit substitution' "$(cli_ini 'memory_limit')" "$EXPECTED_MEMORY_LIMIT"
check_equal 'CLI post_max_size setting' "$(cli_ini 'post_max_size')" '8M'
check_equal 'CLI upload_max_filesize setting' "$(cli_ini 'upload_max_filesize')" '2M'
check_equal 'CLI zlib output compression setting' "$(cli_ini 'zlib.output_compression')" '1'
check_disabled 'CLI expose_php disabled' "$(cli_ini 'expose_php')"
check_equal 'CLI OPcache enabled' "$(cli_ini 'opcache.enable')" '1'
check_equal 'CLI OPcache CLI enabled' "$(cli_ini 'opcache.enable_cli')" '1'
CLI_JIT_BUFFER=$(cli_ini 'opcache.jit_buffer_size')
CLI_JIT_MODE=$(cli_ini 'opcache.jit')
if [ "$CLI_JIT_BUFFER" = 'false' ] && [ "$CLI_JIT_MODE" = 'false' ]; then
    # Some supported PHP architectures are built without OPcache JIT support.
    pass 'CLI JIT directives unavailable on architecture without JIT support'
elif [ "$CLI_JIT_BUFFER" != 'false' ] && [ "$CLI_JIT_MODE" != 'false' ]; then
    check_equal 'CLI JIT buffer setting' "$CLI_JIT_BUFFER" '0'
    check_equal 'CLI JIT mode configuration' "$CLI_JIT_MODE" '1235'
else
    fail 'CLI JIT directives are consistently available' "buffer='$CLI_JIT_BUFFER', mode='$CLI_JIT_MODE'"
fi
check_equal 'CLI OPcache memory setting' "$(cli_ini 'opcache.memory_consumption')" '128'
check_equal 'CLI OPcache interned strings setting' "$(cli_ini 'opcache.interned_strings_buffer')" '16'
check_equal 'CLI OPcache max files setting' "$(cli_ini 'opcache.max_accelerated_files')" '15000'
FPM_VERSION=$(json_value "$HTTP_BODY" '$d["php_version"]')
check_contains 'FPM PHP version' "$FPM_VERSION" "$EXPECTED_PHP_VERSION"
check_equal 'FPM SAPI' "$(json_value "$HTTP_BODY" '$d["sapi"]')" 'fpm-fcgi'
FPM_MODULES=$(json_value "$HTTP_BODY" '$d["extensions"]' | tr '[:upper:]' '[:lower:]')
for module in mysqli pgsql openssl curl soap xml fileinfo phar intl dom xmlreader ctype session iconv tokenizer zip simplexml mbstring gd sodium exif apcu igbinary msgpack memcached redis 'zend opcache'; do
    check_contains "FPM extension: $module" "$FPM_MODULES" "\"$module\""
done
check_equal 'FPM timezone substitution' "$(json_value "$HTTP_BODY" '$d["ini"]["date.timezone"]')" "$EXPECTED_TIMEZONE"
check_equal 'FPM memory_limit substitution' "$(json_value "$HTTP_BODY" '$d["ini"]["memory_limit"]')" "$EXPECTED_MEMORY_LIMIT"
check_disabled 'FPM expose_php disabled' "$(json_value "$HTTP_BODY" '$d["ini"]["expose_php"]')"
check_equal 'FPM OPcache enabled' "$(json_value "$HTTP_BODY" '$d["ini"]["opcache.enable"]')" '1'
check_equal 'FPM OPcache CLI enabled' "$(json_value "$HTTP_BODY" '$d["ini"]["opcache.enable_cli"]')" '1'
JIT_BUFFER=$(json_value "$HTTP_BODY" '$d["ini"]["opcache.jit_buffer_size"]')
JIT_MODE=$(json_value "$HTTP_BODY" '$d["ini"]["opcache.jit"]')
JIT_ENABLED=$(json_value "$HTTP_BODY" '$d["opcache_jit_enabled"]')
if [ "$JIT_BUFFER" = 'false' ] && [ "$JIT_MODE" = 'false' ]; then
    # Some supported PHP architectures are built without OPcache JIT support.
    check_equal 'FPM JIT status unavailable when unsupported by architecture' "$JIT_ENABLED" 'null'
elif [ "$JIT_BUFFER" != 'false' ] && [ "$JIT_MODE" != 'false' ]; then
    check_equal 'FPM JIT buffer setting' "$JIT_BUFFER" '0'
    check_equal 'FPM JIT mode configuration' "$JIT_MODE" '1235'
    check_equal 'FPM JIT execution disabled with zero buffer' "$JIT_ENABLED" 'false'
else
    fail 'FPM JIT directives are consistently available' "buffer='$JIT_BUFFER', mode='$JIT_MODE', status='$JIT_ENABLED'"
fi
check_equal 'FPM OPcache memory setting' "$(json_value "$HTTP_BODY" '$d["ini"]["opcache.memory_consumption"]')" '128'
check_equal 'FPM OPcache interned strings setting' "$(json_value "$HTTP_BODY" '$d["ini"]["opcache.interned_strings_buffer"]')" '16'
check_equal 'FPM OPcache max files setting' "$(json_value "$HTTP_BODY" '$d["ini"]["opcache.max_accelerated_files"]')" '15000'
check_equal 'FPM URL fopen setting' "$(json_value "$HTTP_BODY" '$d["ini"]["allow_url_fopen"]')" '1'
check_disabled 'FPM URL include disabled' "$(json_value "$HTTP_BODY" '$d["ini"]["allow_url_include"]')"
check_disabled 'FPM display_errors disabled' "$(json_value "$HTTP_BODY" '$d["ini"]["display_errors"]')"
check_equal 'FPM file_uploads setting' "$(json_value "$HTTP_BODY" '$d["ini"]["file_uploads"]')" '1'
check_equal 'FPM max_execution_time setting' "$(json_value "$HTTP_BODY" '$d["ini"]["max_execution_time"]')" '0'
check_equal 'FPM max_input_time setting' "$(json_value "$HTTP_BODY" '$d["ini"]["max_input_time"]')" '-1'
check_equal 'FPM max_input_vars setting' "$(json_value "$HTTP_BODY" '$d["ini"]["max_input_vars"]')" '1000'
check_equal 'FPM post_max_size setting' "$(json_value "$HTTP_BODY" '$d["ini"]["post_max_size"]')" '8M'
check_equal 'FPM upload_max_filesize setting' "$(json_value "$HTTP_BODY" '$d["ini"]["upload_max_filesize"]')" '2M'
check_equal 'FPM zlib output compression setting' "$(json_value "$HTTP_BODY" '$d["ini"]["zlib.output_compression"]')" '1'
check_equal 'FPM environment is preserved' "$(json_value "$HTTP_BODY" '$d["fpm_environment"]')" "$EXPECTED_FPM_ENV"
check_equal 'FPM worker runs as nobody' "$(json_value "$HTTP_BODY" '$d["uid"]')" '65534'
check_equal 'Startup scripts run in lexical order' "$(json_value "$HTTP_BODY" '$d["startup_order"]')" "$(printf 'first\nsecond\n')"
check_equal 'FPM socket exists' "$(json_value "$HTTP_BODY" '$d["socket"]["exists"]')" 'true'
check_equal 'FPM socket is accessible' "$(json_value "$HTTP_BODY" '$d["socket"]["writable"]')" 'true'
check_equal 'FPM ping endpoint' "$(json_value "$HTTP_BODY" '$d["fpm_ping"]["status"]')" '200'
check_equal 'FPM status endpoint' "$(json_value "$HTTP_BODY" '$d["fpm_status"]["status"]')" '200'
FPM_PROCESSES=$(json_value "$HTTP_BODY" '$d["processes"]')
check_contains 'runit supervises services' "$FPM_PROCESSES" 'runsvdir'
check_contains 'NGINX process is running' "$FPM_PROCESSES" 'nginx'
check_contains 'PHP-FPM process is running' "$FPM_PROCESSES" 'php-fpm'
FPM_MASTER_COUNT=$(printf '%s\n' "$FPM_PROCESSES" | grep -c 'php-fpm: master process' || true)
check_equal 'Only one PHP-FPM master process runs' "$FPM_MASTER_COUNT" '1'
check_contains 'NGINX and PHP-FPM run as nobody' "$FPM_PROCESSES" 'nobody'
for directory in /run /tmp /var/log/nginx /var/lib/nginx; do
    check_equal "Runtime directory writable: $directory" "$(json_value "$HTTP_BODY" "\$d[\"writable_directories\"][\"$directory\"]")" 'true'
done
NGINX_TRY_FILES=$(json_value "$HTTP_BODY" '$d["nginx_try_files"]')
check_equal 'envsubst substitutes custom router without expanding NGINX variables' "$NGINX_TRY_FILES" '$uri $uri/ /contract-router.txt /index.php$is_args$args'
printf '\n--- FPM configuration contract ---\n' | tee -a "$REPORT"
FPM_CONFIG=/etc/php/php-fpm.d/www.conf
if [ -r "$FPM_CONFIG" ]; then
    for expected in 'user = nobody' 'group = nobody' 'listen = /run/php-fpm.sock' 'pm = ondemand' 'pm.max_children = 100' 'pm.process_idle_timeout = 10s' 'pm.max_requests = 1000' 'clear_env = no' 'catch_workers_output = yes' 'decorate_workers_output = no' 'ping.path = /fpm-ping' 'pm.status_path = /fpm-status'; do
        if grep -Fq "$expected" "$FPM_CONFIG"; then pass "FPM config: $expected"; else fail "FPM config: $expected" 'setting missing or changed'; fi
    done
else
    fail 'FPM configuration is readable' "$FPM_CONFIG is missing"
fi
printf '\n--- Request body and upload limits ---\n' | tee -a "$REPORT"
printf 'small-upload-payload' >/tmp/small-upload.txt
HTTP_STATUS=$(curl --silent --show-error --output "$HTTP_BODY" --write-out '%{http_code}' -F 'upload=@/tmp/small-upload.txt' "$APP_URL/contract.php?check=upload")
check_equal 'HTTP file upload succeeds' "$HTTP_STATUS" '200'
check_equal 'Uploaded file contents preserved' "$(json_value "$HTTP_BODY" '$d["contents"]')" 'small-upload-payload'
dd if=/dev/zero of=/tmp/oversized-upload.bin bs=256K count=9 2>/dev/null
HTTP_STATUS=$(curl --silent --show-error --output "$HTTP_BODY" --write-out '%{http_code}' -F 'upload=@/tmp/oversized-upload.bin' "$APP_URL/contract.php?check=upload")
check_equal 'PHP rejects uploads above upload_max_filesize' "$HTTP_STATUS:$(json_value "$HTTP_BODY" '$d["error"]')" '200:1'
dd if=/dev/zero of=/tmp/large-request.bin bs=1M count=4 2>/dev/null
HTTP_STATUS=$(curl --silent --show-error --output /dev/null --write-out '%{http_code}' -X POST --data-binary @/tmp/large-request.bin "$APP_URL/contract.php?check=post")
check_equal 'NGINX rejects request bodies above configured limit' "$HTTP_STATUS" '413'
printf '\n--- Summary ---\n' | tee -a "$REPORT"
printf 'Passed: %s\nFailed: %s\n' "$PASS_COUNT" "$FAIL_COUNT" | tee -a "$REPORT"
if [ "$FAIL_COUNT" -ne 0 ]; then exit 1; fi
