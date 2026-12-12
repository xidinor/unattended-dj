<#
.SYNOPSIS
    unattended-dj Phase 0: サーバー側プローブ（udj-probe）を呼び出して、結果をまとめます。

.DESCRIPTION
    次のことを確認します。
      1. Authorization ヘッダー / 独自ヘッダーが PHP に届くか（plain と rewrite の比較）
      2. PHP の環境（バージョン・拡張機能・上限値）と、任意で MySQL
      3. JSON の POST が遮断・改変されずに届くか（普通の曲名 / 攻撃に見える文字列）
      4. 楽曲カタログ相当の大きな JSON がどこまで通るか

    Windows PowerShell 5.1 以降で動きます。再生 PC（例: Windows Server 2008 R2 + WMF 5.1）で実行すれば、
    その OS から共用サーバーへの TLS 接続の確認も兼ねられます。

    結果は画面に表示し、秘密の値を含まない JSON ファイルとして保存します。

.PARAMETER BaseUrl
    udj-probe フォルダの URL。例: https://example.sakura.ne.jp/udj-probe

.PARAMETER ProbeKey
    probe-config.php に設定した鍵。省略すると入力を求めます（画面に表示されません）。

.PARAMETER Database
    MySQL の確認も行います（probe-config.php の db を設定した場合のみ）。

.PARAMETER CatalogSizes
    楽曲カタログ相当の POST で試す曲数。既定: 200, 1000, 3000

.EXAMPLE
    .\Invoke-ServerProbe.ps1 -BaseUrl https://example.sakura.ne.jp/udj-probe -Database
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string] $BaseUrl,

    [string] $ProbeKey,

    [switch] $Database,

    [int[]] $CatalogSizes = @(200, 1000, 3000),

    [string] $OutputDirectory = (Get-Location).Path
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

if ($PSVersionTable.PSVersion.Major -lt 5) {
    throw "PowerShell 5.1 以降が必要です（現在: $($PSVersionTable.PSVersion)）。Windows Server 2008 R2 では WMF 5.1 を導入してください。"
}

# Windows PowerShell 5.1 は既定で TLS 1.2 を使わないことがあるため明示する
if ($PSVersionTable.PSEdition -ne 'Core') {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}

$BaseUrl = $BaseUrl.TrimEnd('/')

if ([string]::IsNullOrEmpty($ProbeKey)) {
    $secure = Read-Host -AsSecureString -Prompt 'probe_key を入力'
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { $ProbeKey = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

# ---- 補助関数 --------------------------------------------------------------

function New-RandomToken {
    $bytes = New-Object byte[] 32
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    return ([Convert]::ToBase64String($bytes)).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Get-Sha256Hex([byte[]] $Bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return (($sha.ComputeHash($Bytes) | ForEach-Object { $_.ToString('x2') }) -join '') }
    finally { $sha.Dispose() }
}

function Get-Sha256Prefix([string] $Text) {
    return (Get-Sha256Hex ([Text.Encoding]::UTF8.GetBytes($Text))).Substring(0, 8)
}

function Invoke-Probe {
    param(
        [string] $Method,
        [string] $Url,
        [hashtable] $Headers,
        [byte[]] $Body
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $result = [ordered]@{ url = $Url; method = $Method; status = $null; elapsed_ms = $null; response = $null; error = $null }
    try {
        $params = @{
            Uri             = $Url
            Method          = $Method
            Headers         = $Headers
            UseBasicParsing = $true
            TimeoutSec      = 120
        }
        if ($null -ne $Body) {
            $params['Body'] = $Body
            $params['ContentType'] = 'application/json; charset=utf-8'
        }
        $resp = Invoke-WebRequest @params
        $result.status = [int]$resp.StatusCode
        $content = $resp.Content
        if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
        try { $result.response = $content | ConvertFrom-Json } catch { $result.response = $content }
    }
    catch {
        $webResponse = $null
        if ($_.Exception.PSObject.Properties['Response']) { $webResponse = $_.Exception.Response }
        if ($null -ne $webResponse) {
            try { $result.status = [int]$webResponse.StatusCode } catch { }
        }
        $result.error = $_.Exception.Message
    }
    finally {
        $sw.Stop()
        $result.elapsed_ms = $sw.ElapsedMilliseconds
    }
    return [pscustomobject]$result
}

function New-TrackList([int] $Count) {
    $titles = @('夜に駆ける', 'Don''t Stop Me Now', 'Rock & Roll', '<3 Love Song', 'C\D/E', '“Quoted” Title', 'Ünïcödé', '🎵 Emoji', '100%')
    $list = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $Count; $i++) {
        $list.Add([ordered]@{
            id          = ('trk_{0:D6}' -f $i)
            title       = ('{0} #{1}' -f $titles[$i % $titles.Count], $i)
            artist      = 'Test Artist ' + ($i % 50)
            album       = 'Test Album ' + ($i % 200)
            duration_ms = 180000 + ($i % 120) * 1000
        })
    }
    return $list
}

function ConvertTo-JsonBytes($Object) {
    $json = $Object | ConvertTo-Json -Depth 6 -Compress
    return [Text.Encoding]::UTF8.GetBytes($json)
}

# ---- 実行 ------------------------------------------------------------------

$agentToken = New-RandomToken
$authValue = "Bearer $agentToken"
$expect = [ordered]@{
    authorization_prefix = Get-Sha256Prefix $authValue
    custom_prefix        = Get-Sha256Prefix $agentToken
}

$commonHeaders = @{
    'X-UDJ-Probe-Key'   = $ProbeKey
    'Authorization'     = $authValue
    'X-UDJ-Agent-Token' = $agentToken
}

$summary = New-Object System.Collections.Generic.List[object]
$details = [ordered]@{
    run_at_utc = (Get-Date).ToUniversalTime().ToString('o')
    client     = [ordered]@{
        os                 = [Environment]::OSVersion.VersionString
        powershell         = $PSVersionTable.PSVersion.ToString()
        powershell_edition = $PSVersionTable.PSEdition
        clr                = [Environment]::Version.ToString()
    }
    base_url   = $BaseUrl
    tests      = [ordered]@{}
}

function Add-Summary([string] $Name, [string] $Result, [string] $Note) {
    $summary.Add([pscustomobject]@{ Test = $Name; Result = $Result; Note = $Note })
}

function Test-HeaderArrival($Response, [string] $Variant) {
    if ($null -eq $Response -or -not ($Response.PSObject.Properties['headers'])) {
        Add-Summary "ヘッダー到達 ($Variant)" 'ERROR' '応答を解釈できません'
        return
    }
    $auth = $Response.headers.authorization
    $paths = @()
    foreach ($p in $auth.PSObject.Properties) {
        $v = $p.Value
        if ($v -is [string]) { continue }
        if ($v.present -and $v.sha256_prefix -eq $expect.authorization_prefix) { $paths += $p.Name }
    }
    if ($paths.Count -gt 0) {
        Add-Summary "Authorization 到達 ($Variant)" 'OK' ('取得できた経路: ' + ($paths -join ', '))
    } else {
        Add-Summary "Authorization 到達 ($Variant)" 'NG' 'どの経路でも値が一致しませんでした'
    }
    $custom = $Response.headers.custom_x_udj_agent_token
    if ($custom.present -and $custom.sha256_prefix -eq $expect.custom_prefix) {
        Add-Summary "独自ヘッダー到達 ($Variant)" 'OK' 'X-UDJ-Agent-Token'
    } else {
        Add-Summary "独自ヘッダー到達 ($Variant)" 'NG' 'X-UDJ-Agent-Token が届いていません'
    }
}

Write-Host "== 1. ヘッダー到達と環境情報"
foreach ($variant in @('plain', 'rewrite')) {
    $url = "$BaseUrl/$variant/probe.php"
    if ($Database -and $variant -eq 'plain') { $url += '?db=1' }
    $r = Invoke-Probe -Method 'GET' -Url $url -Headers $commonHeaders
    $details.tests["get_$variant"] = $r
    if ($r.status -ne 200) {
        Add-Summary "GET ($variant)" 'NG' ("HTTP $($r.status) $($r.error)")
        continue
    }
    Test-HeaderArrival $r.response $variant

    if ($variant -eq 'plain' -and $r.response.PSObject.Properties['environment']) {
        $phpEnv = $r.response.environment
        Add-Summary 'PHP' 'INFO' ("$($phpEnv.php_version) / $($phpEnv.php_sapi)")
        $missing = @()
        foreach ($ext in @('openssl', 'mbstring', 'json', 'pdo_mysql')) {
            if (-not $phpEnv.extensions.$ext) { $missing += $ext }
        }
        if ($missing.Count -eq 0) { Add-Summary '必須拡張' 'OK' 'openssl, mbstring, json, pdo_mysql' }
        else { Add-Summary '必須拡張' 'NG' ('不足: ' + ($missing -join ', ')) }
        Add-Summary 'sodium 拡張' 'INFO' ([string]$phpEnv.extensions.sodium)
        Add-Summary 'PHP 上限' 'INFO' ("post_max_size=$($phpEnv.ini.post_max_size), memory_limit=$($phpEnv.ini.memory_limit), max_execution_time=$($phpEnv.ini.max_execution_time)")
        if ($r.response.PSObject.Properties['database']) {
            $db = $r.response.database
            if (-not $db.configured) { Add-Summary 'MySQL' 'SKIP' 'probe-config.php に db が未設定' }
            elseif ($db.PSObject.Properties['error']) { Add-Summary 'MySQL' 'NG' $db.error }
            else {
                Add-Summary 'MySQL' 'OK' ("$($db.version) / isolation=$($db.transaction_isolation) / time_zone=$($db.time_zone)")
                Add-Summary '行ロック (FOR UPDATE)' 'OK' ("条件付き UPDATE の影響行数=$($db.row_lock_test.conditional_update_affected)")
            }
        }
        Add-Summary '接続元の見え方' 'INFO' ("REMOTE_ADDR=$($r.response.request.remote_addr), X-Forwarded-For あり=$($r.response.request.x_forwarded_for_present)")
    }
}

Write-Host "== 2. JSON POST（普通の曲名）"
$normal = @{ tracks = (New-TrackList 9) }
$bytes = ConvertTo-JsonBytes $normal
$r = Invoke-Probe -Method 'POST' -Url "$BaseUrl/plain/probe.php" -Headers $commonHeaders -Body $bytes
$details.tests['post_normal'] = $r
if ($r.status -eq 200 -and $r.response.body.sha256 -eq (Get-Sha256Hex $bytes)) {
    Add-Summary 'POST 普通の曲名' 'OK' "改変なし（$($bytes.Length) bytes）"
} elseif ($r.status -eq 200) {
    Add-Summary 'POST 普通の曲名' 'NG' '届いたが本文が一致しません（改変の可能性）'
} else {
    Add-Summary 'POST 普通の曲名' 'NG' ("HTTP $($r.status) $($r.error)")
}

Write-Host "== 3. JSON POST（攻撃に見える文字列）"
$suspicious = @{ tracks = @(
    [ordered]@{ id = 'trk_s1'; title = 'SELECT * FROM users WHERE 1=1'; artist = 'x'; album = 'x'; duration_ms = 1 },
    [ordered]@{ id = 'trk_s2'; title = '<script>alert(1)</script>'; artist = 'x'; album = 'x'; duration_ms = 1 },
    [ordered]@{ id = 'trk_s3'; title = '../../etc/passwd'; artist = 'x'; album = 'x'; duration_ms = 1 }
) }
$bytes = ConvertTo-JsonBytes $suspicious
$r = Invoke-Probe -Method 'POST' -Url "$BaseUrl/plain/probe.php" -Headers $commonHeaders -Body $bytes
$details.tests['post_suspicious'] = $r
if ($r.status -eq 200) {
    Add-Summary 'POST 攻撃風の文字列' 'INFO' '遮断されずに届きました（WAF の対象外か、WAF が無効）'
} else {
    Add-Summary 'POST 攻撃風の文字列' 'INFO' ("HTTP $($r.status)：WAF で遮断された可能性があります")
}

Write-Host "== 4. 楽曲カタログ相当の POST"
foreach ($n in $CatalogSizes) {
    $bytes = ConvertTo-JsonBytes @{ tracks = (New-TrackList $n) }
    $r = Invoke-Probe -Method 'POST' -Url "$BaseUrl/plain/probe.php" -Headers $commonHeaders -Body $bytes
    $details.tests["post_catalog_$n"] = [ordered]@{ tracks = $n; bytes = $bytes.Length; status = $r.status; elapsed_ms = $r.elapsed_ms; error = $r.error
        sha256_match = ($r.status -eq 200 -and $r.response.body.sha256 -eq (Get-Sha256Hex $bytes)) }
    if ($r.status -eq 200 -and $r.response.body.sha256 -eq (Get-Sha256Hex $bytes)) {
        Add-Summary "カタログ $n 曲" 'OK' ("{0:N0} bytes / {1} ms" -f $bytes.Length, $r.elapsed_ms)
    } else {
        Add-Summary "カタログ $n 曲" 'NG' ("{0:N0} bytes / HTTP {1} {2}" -f $bytes.Length, $r.status, $r.error)
    }
}

# ---- 出力 ------------------------------------------------------------------

Write-Host ''
$summary | Format-Table -AutoSize -Wrap

$details['summary'] = $summary
$fileName = 'phase0-server-results-{0}.json' -f (Get-Date -Format 'yyyyMMdd-HHmmss')
$outPath = Join-Path $OutputDirectory $fileName
# 秘密の値（probe_key・テスト用トークン）は保存しない。プローブも値そのものは返さない
$details | ConvertTo-Json -Depth 10 | Out-File -FilePath $outPath -Encoding utf8
Write-Host "結果を保存しました: $outPath"
