<?php
header('Content-Type: application/json; charset=utf-8');
function php_fpm_master_process_count(): int {
    $count = 0;
    foreach (glob('/proc/[0-9]*') ?: [] as $processPath) {
        $comm = @file_get_contents($processPath . '/comm');
        if ($comm === false || trim($comm) !== 'php-fpm') continue;
        $status = @file_get_contents($processPath . '/status');
        if ($status === false || !preg_match('/^PPid:\\s+(\\d+)/m', $status, $matches)) continue;
        $parentComm = @file_get_contents('/proc/' . $matches[1] . '/comm');
        if ($parentComm !== false && trim($parentComm) === 'runsv') $count++;
    }
    return $count;
}
function process_uid(): ?int {
    $status = @file_get_contents('/proc/self/status');
    if ($status === false || !preg_match('/^Uid:\s+(\d+)/m', $status, $matches)) return null;
    return (int) $matches[1];
}
function local_http(string $path): array {
    $handle = curl_init('http://127.0.0.1:8080' . $path);
    curl_setopt_array($handle, [CURLOPT_RETURNTRANSFER => true, CURLOPT_CONNECTTIMEOUT => 2, CURLOPT_TIMEOUT => 5]);
    $body = curl_exec($handle);
    $result = ['status' => curl_getinfo($handle, CURLINFO_RESPONSE_CODE), 'body' => $body === false ? curl_error($handle) : $body];
    curl_close($handle);
    return $result;
}
$loadedExtensions = get_loaded_extensions();
$extensions = array_map('strtolower', $loadedExtensions);
sort($extensions);
$extensionVersions = [];
foreach ($loadedExtensions as $extension) $extensionVersions[strtolower($extension)] = phpversion($extension) ?: null;
$opcacheStatus = function_exists('opcache_get_status') ? opcache_get_status(false) : false;
$nginxConfig = @file_get_contents('/etc/nginx/nginx.conf') ?: '';
preg_match('/try_files\s+([^;]+);/', $nginxConfig, $tryFilesMatch);
$check = $_GET['check'] ?? 'runtime';
if ($check === 'runtime') {
    $cliIniKeys = [
        'date.timezone', 'allow_url_fopen', 'allow_url_include', 'display_errors',
        'file_uploads', 'max_execution_time', 'max_input_time', 'max_input_vars',
        'memory_limit', 'post_max_size', 'upload_max_filesize', 'zlib.output_compression',
        'expose_php', 'opcache.enable', 'opcache.enable_cli', 'opcache.jit_buffer_size',
        'opcache.jit', 'opcache.memory_consumption', 'opcache.interned_strings_buffer',
        'opcache.max_accelerated_files',
    ];
    $cliProbe = '$keys=json_decode($argv[1], true); $values=[]; foreach ($keys as $key) { $value=ini_get($key); $values[$key]=$value === false ? false : $value; } echo json_encode($values);';
    $cliProbeOutput = shell_exec('php -r ' . escapeshellarg($cliProbe) . ' ' . escapeshellarg(json_encode($cliIniKeys)));
    $cliIni = is_string($cliProbeOutput) ? json_decode($cliProbeOutput, true) : null;
    echo json_encode([
        'cli_ini' => $cliIni,
        'php_version' => PHP_VERSION,
        'php_version_id' => PHP_VERSION_ID,
        'sapi' => PHP_SAPI,
        'extensions' => $extensions,
        'extension_versions' => $extensionVersions,
        'opcache_jit_enabled' => is_array($opcacheStatus) ? ($opcacheStatus['jit']['enabled'] ?? null) : null,
        'ini' => [
            'date.timezone' => ini_get('date.timezone'),
            'allow_url_fopen' => ini_get('allow_url_fopen'),
            'allow_url_include' => ini_get('allow_url_include'),
            'display_errors' => ini_get('display_errors'),
            'file_uploads' => ini_get('file_uploads'),
            'max_execution_time' => ini_get('max_execution_time'),
            'max_input_time' => ini_get('max_input_time'),
            'max_input_vars' => ini_get('max_input_vars'),
            'memory_limit' => ini_get('memory_limit'),
            'post_max_size' => ini_get('post_max_size'),
            'upload_max_filesize' => ini_get('upload_max_filesize'),
            'zlib.output_compression' => ini_get('zlib.output_compression'),
            'expose_php' => ini_get('expose_php'),
            'opcache.enable' => ini_get('opcache.enable'),
            'opcache.enable_cli' => ini_get('opcache.enable_cli'),
            'opcache.jit_buffer_size' => ini_get('opcache.jit_buffer_size'),
            'opcache.jit' => ini_get('opcache.jit'),
            'opcache.memory_consumption' => ini_get('opcache.memory_consumption'),
            'opcache.interned_strings_buffer' => ini_get('opcache.interned_strings_buffer'),
            'opcache.max_accelerated_files' => ini_get('opcache.max_accelerated_files'),
        ],
        'nginx_try_files' => $tryFilesMatch[1] ?? null,
        'uid' => process_uid(),
        'fpm_environment' => getenv('CONTRACT_FPM_ENV') ?: null,
        'startup_order' => @file_get_contents('/tmp/contract-init-order') ?: null,
        'socket' => [
            'exists' => file_exists('/run/php-fpm.sock'),
            'readable' => is_readable('/run/php-fpm.sock'),
            'writable' => is_writable('/run/php-fpm.sock'),
            'mode' => file_exists('/run/php-fpm.sock') ? substr(sprintf('%o', fileperms('/run/php-fpm.sock')), -4) : null,
            'owner_uid' => file_exists('/run/php-fpm.sock') ? fileowner('/run/php-fpm.sock') : null,
            'group_gid' => file_exists('/run/php-fpm.sock') ? filegroup('/run/php-fpm.sock') : null,
        ],
        'writable_directories' => array_filter([
            '/run' => is_writable('/run'),
            '/tmp' => is_writable('/tmp'),
            '/var/log/nginx' => is_writable('/var/log/nginx'),
            '/var/lib/nginx' => is_writable('/var/lib/nginx'),
        ]),
        'fpm_master_count' => php_fpm_master_process_count(),
        'processes' => shell_exec('ps 2>&1') ?: '',
        'fpm_ping' => local_http('/fpm-ping'),
        'fpm_status' => local_http('/fpm-status?json'),
    ], JSON_UNESCAPED_SLASHES | JSON_PRETTY_PRINT);
    exit;
}
if ($check === 'upload') {
    $file = $_FILES['upload'] ?? null;
    echo json_encode([
        'upload_enabled' => (bool) ini_get('file_uploads'),
        'error' => $file['error'] ?? UPLOAD_ERR_NO_FILE,
        'size' => $file['size'] ?? 0,
        'contents' => isset($file['tmp_name']) && is_uploaded_file($file['tmp_name']) ? file_get_contents($file['tmp_name']) : null,
    ]);
    exit;
}
if ($check === 'post') {
    echo json_encode(['length' => (int) ($_SERVER['CONTENT_LENGTH'] ?? 0), 'body_length' => strlen(file_get_contents('php://input'))]);
    exit;
}
http_response_code(400);
echo json_encode(['error' => 'unknown check']);
