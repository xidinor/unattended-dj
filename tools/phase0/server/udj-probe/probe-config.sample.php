<?php
// このファイルを probe-config.php という名前でコピーし、値を書き換えてからアップロードしてください。
// probe-config.php はリポジトリに入れないでください（.gitignore 済み）。

if (!defined('UDJ_PROBE')) {
    http_response_code(404);
    exit;
}

return [
    // プローブを呼ぶための鍵。32 文字以上のランダムな文字列にしてください。
    // 生成例（PowerShell）:
    //   $b = New-Object byte[] 32; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b); [Convert]::ToBase64String($b)
    'probe_key' => 'CHANGE-ME-to-a-random-string-of-32-chars-or-more',

    // MySQL の確認をする場合だけ設定します。不要なら dsn を空のままにしてください。
    // さくらの場合、ホスト名・DB 名はコントロールパネルの「データベース」で確認できます。
    'db' => [
        'dsn' => '', // 例: 'mysql:host=mysqlXXX.db.sakura.ne.jp;dbname=xxxx_udjprobe;charset=utf8mb4'
        'user' => '',
        'password' => '',
    ],
];
