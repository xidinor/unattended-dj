<?php
/**
 * unattended-dj Phase 0: サーバー検証用プローブ
 *
 * 共用サーバー上で次のことを確かめるための使い捨てスクリプトです。
 *   - PHP のバージョン・実行モード・拡張機能・各種上限
 *   - Authorization ヘッダー / 独自ヘッダーが PHP に届くか
 *   - JSON の POST が WAF などで遮断・改変されずに届くか
 *   - （任意）MySQL の接続・バージョン・行ロック
 *
 * 秘密の値そのものは返しません。届いた値の長さと SHA-256 の先頭 8 文字だけを返します。
 * 検証が終わったら、サーバーから udj-probe フォルダごと削除してください。
 */

declare(strict_types=1);

define('UDJ_PROBE', true);

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store');
header('X-Robots-Tag: noindex, nofollow');

$startedAt = microtime(true);

// ---- アクセス制限 ---------------------------------------------------------
$configFile = dirname(__DIR__) . '/probe-config.php';
if (!is_file($configFile)) {
    http_response_code(500);
    echo json_encode(['error' => 'probe-config.php が見つかりません'], JSON_UNESCAPED_UNICODE);
    exit;
}
$config = require $configFile;
$probeKey = (string)($config['probe_key'] ?? '');
$givenKey = (string)($_SERVER['HTTP_X_UDJ_PROBE_KEY'] ?? '');
if (strlen($probeKey) < 32 || !hash_equals($probeKey, $givenKey)) {
    // 鍵が合わなければ、存在しないふりをする
    http_response_code(404);
    exit;
}

// ---- 補助関数 -------------------------------------------------------------
function udj_describe_secret(?string $value): array
{
    if ($value === null || $value === '') {
        return ['present' => false];
    }
    $parts = explode(' ', $value, 2);
    return [
        'present' => true,
        'length' => strlen($value),
        'scheme' => count($parts) === 2 ? $parts[0] : null,
        'sha256_prefix' => substr(hash('sha256', $value), 0, 8),
    ];
}

function udj_find_header(array $headers, string $name): ?string
{
    foreach ($headers as $key => $value) {
        if (strcasecmp((string)$key, $name) === 0) {
            return (string)$value;
        }
    }
    return null;
}

function udj_ini(string $name): ?string
{
    $value = ini_get($name);
    return $value === false ? null : $value;
}

// ---- ヘッダー到達の確認 ---------------------------------------------------
$allHeaders = function_exists('getallheaders') ? (getallheaders() ?: []) : null;
$apacheHeaders = function_exists('apache_request_headers') ? (apache_request_headers() ?: []) : null;

$headerReport = [
    'authorization' => [
        'server_HTTP_AUTHORIZATION' => udj_describe_secret($_SERVER['HTTP_AUTHORIZATION'] ?? null),
        'server_REDIRECT_HTTP_AUTHORIZATION' => udj_describe_secret($_SERVER['REDIRECT_HTTP_AUTHORIZATION'] ?? null),
        'getallheaders' => $allHeaders === null
            ? 'function_unavailable'
            : udj_describe_secret(udj_find_header($allHeaders, 'Authorization')),
        'apache_request_headers' => $apacheHeaders === null
            ? 'function_unavailable'
            : udj_describe_secret(udj_find_header($apacheHeaders, 'Authorization')),
    ],
    'custom_x_udj_agent_token' => udj_describe_secret($_SERVER['HTTP_X_UDJ_AGENT_TOKEN'] ?? null),
];

$report = [
    'probe' => 'unattended-dj phase0',
    'variant' => basename(dirname((string)($_SERVER['SCRIPT_FILENAME'] ?? __FILE__))),
    'request' => [
        'method' => $_SERVER['REQUEST_METHOD'] ?? null,
        'https' => !empty($_SERVER['HTTPS']) && $_SERVER['HTTPS'] !== 'off',
        'server_protocol' => $_SERVER['SERVER_PROTOCOL'] ?? null,
        'remote_addr' => $_SERVER['REMOTE_ADDR'] ?? null,
        'x_forwarded_for_present' => isset($_SERVER['HTTP_X_FORWARDED_FOR']),
        'request_time_utc' => gmdate('c'),
    ],
    'headers' => $headerReport,
];

$method = strtoupper((string)($_SERVER['REQUEST_METHOD'] ?? 'GET'));

// ---- GET: 環境情報 --------------------------------------------------------
if ($method === 'GET') {
    $extensions = ['openssl', 'mbstring', 'json', 'pdo_mysql', 'mysqli', 'sodium', 'curl', 'intl', 'gmp', 'bcmath', 'apcu'];
    $loaded = [];
    foreach ($extensions as $ext) {
        $loaded[$ext] = extension_loaded($ext);
    }

    $randomOk = true;
    try {
        random_bytes(32);
    } catch (Throwable $e) {
        $randomOk = false;
    }

    $report['environment'] = [
        'php_version' => PHP_VERSION,
        'php_sapi' => PHP_SAPI,
        'php_int_size' => PHP_INT_SIZE,
        'os_family' => PHP_OS_FAMILY,
        'server_software' => $_SERVER['SERVER_SOFTWARE'] ?? null,
        'openssl_version' => defined('OPENSSL_VERSION_TEXT') ? OPENSSL_VERSION_TEXT : null,
        'extensions' => $loaded,
        'random_bytes_ok' => $randomOk,
        'default_timezone' => date_default_timezone_get(),
        'ini' => [
            'max_execution_time' => udj_ini('max_execution_time'),
            'max_input_time' => udj_ini('max_input_time'),
            'memory_limit' => udj_ini('memory_limit'),
            'post_max_size' => udj_ini('post_max_size'),
            'upload_max_filesize' => udj_ini('upload_max_filesize'),
            'default_charset' => udj_ini('default_charset'),
            'date.timezone' => udj_ini('date.timezone'),
            'session.cookie_secure' => udj_ini('session.cookie_secure'),
            'session.cookie_samesite' => udj_ini('session.cookie_samesite'),
        ],
    ];

    // ---- 任意: MySQL ------------------------------------------------------
    if (isset($_GET['db']) && $_GET['db'] === '1') {
        $report['database'] = udj_probe_database($config['db'] ?? null);
    }
}

// ---- POST: 本文の到達確認 -------------------------------------------------
if ($method === 'POST') {
    $raw = file_get_contents('php://input');
    $raw = $raw === false ? '' : $raw;
    $decoded = json_decode($raw, true);
    $jsonOk = json_last_error() === JSON_ERROR_NONE;

    $report['body'] = [
        'content_type' => $_SERVER['CONTENT_TYPE'] ?? null,
        'bytes' => strlen($raw),
        'sha256' => hash('sha256', $raw),
        'json_valid' => $jsonOk,
        'json_error' => $jsonOk ? null : json_last_error_msg(),
        'track_count' => ($jsonOk && is_array($decoded) && isset($decoded['tracks']) && is_array($decoded['tracks']))
            ? count($decoded['tracks'])
            : null,
        'utf8_valid' => function_exists('mb_check_encoding') ? mb_check_encoding($raw, 'UTF-8') : null,
    ];
}

$report['elapsed_ms'] = (int)round((microtime(true) - $startedAt) * 1000);
echo json_encode($report, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_PRETTY_PRINT);

// ---- MySQL の確認 ---------------------------------------------------------
function udj_probe_database($db): array
{
    if (!is_array($db) || empty($db['dsn'])) {
        return ['configured' => false];
    }
    $result = ['configured' => true];
    try {
        $pdo = new PDO((string)$db['dsn'], (string)($db['user'] ?? ''), (string)($db['password'] ?? ''), [
            PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
            PDO::ATTR_TIMEOUT => 5,
        ]);
        $result['connected'] = true;

        $row = $pdo->query('SELECT VERSION() AS v, @@time_zone AS tz, @@system_time_zone AS stz, @@sql_mode AS sm, @@character_set_server AS cs')->fetch(PDO::FETCH_ASSOC);
        $result['version'] = $row['v'] ?? null;
        $result['time_zone'] = $row['tz'] ?? null;
        $result['system_time_zone'] = $row['stz'] ?? null;
        $result['sql_mode'] = $row['sm'] ?? null;
        $result['character_set_server'] = $row['cs'] ?? null;

        try {
            $result['transaction_isolation'] = $pdo->query('SELECT @@transaction_isolation')->fetchColumn();
        } catch (Throwable $e) {
            $result['transaction_isolation'] = $pdo->query('SELECT @@tx_isolation')->fetchColumn();
        }

        // 行ロック（SELECT ... FOR UPDATE）が使えるか。一時テーブルなので後に残らない
        $pdo->exec('CREATE TEMPORARY TABLE udj_probe_lock (id INT PRIMARY KEY, v INT NOT NULL) ENGINE=InnoDB');
        $pdo->exec('INSERT INTO udj_probe_lock (id, v) VALUES (1, 0)');
        $pdo->beginTransaction();
        $pdo->query('SELECT v FROM udj_probe_lock WHERE id = 1 FOR UPDATE')->fetchColumn();
        $affected = $pdo->exec('UPDATE udj_probe_lock SET v = v + 1 WHERE id = 1 AND v = 0');
        $pdo->commit();
        $result['row_lock_test'] = ['ok' => true, 'conditional_update_affected' => $affected];
    } catch (Throwable $e) {
        $result['error'] = get_class($e) . ': ' . $e->getMessage();
    }
    return $result;
}
