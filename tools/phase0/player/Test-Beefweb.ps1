<#
.SYNOPSIS
    unattended-dj Phase 0: 再生 PC 上の foobar2000 + beefweb で、Player Adapter として使えるかを確かめます。

.DESCRIPTION
    次のことを確認します。
      1. beefweb に接続でき、foobar2000 / beefweb のバージョンと再生状態が取れるか
      2. 認証が有効か（認証なしの要求が拒否されるか）
      3. LAN 側の IP アドレスから接続できないか（allowRemote が無効か）
      4. （-TestFile 指定時）検証用プレイリストに曲を追加し、再生キューに入れられるか
      5. （-MonitorSeconds 指定時）再生状態の変化を記録する
         → キューの曲が終わったあと、どのプレイリストのどの曲に戻るかを観察するため

    -TestFile を指定しない限り、プレイリストやキューは変更しません。
    Windows PowerShell 5.1 以降で動きます。

.PARAMETER BaseUrl
    beefweb の URL。既定: http://127.0.0.1:8880

.PARAMETER Credential
    beefweb の認証を有効にしている場合のユーザー名とパスワード。例: -Credential (Get-Credential)

.PARAMETER TestFile
    キュー追加の試験に使う音声ファイルのフルパス（大文字・小文字も実際のパスに合わせてください）。

.PARAMETER MonitorSeconds
    再生状態の変化を記録する秒数。0 なら記録しません。

.PARAMETER StagingPlaylistTitle
    キューに入れる曲を置く検証用プレイリストの名前。既定: UDJ Staging

.EXAMPLE
    # 状態の確認だけ（何も変更しない）
    .\Test-Beefweb.ps1 -Credential (Get-Credential)

.EXAMPLE
    # 曲をキューに入れて、10 分間の再生の流れを記録する
    .\Test-Beefweb.ps1 -Credential (Get-Credential) -TestFile 'D:\Music\test.flac' -MonitorSeconds 600
#>
[CmdletBinding()]
param(
    [string] $BaseUrl = 'http://127.0.0.1:8880',

    [System.Management.Automation.PSCredential] $Credential,

    [string] $TestFile,

    [int] $MonitorSeconds = 0,

    [string] $StagingPlaylistTitle = 'UDJ Staging',

    [string] $OutputDirectory = (Get-Location).Path
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

if ($PSVersionTable.PSVersion.Major -lt 5) {
    throw "PowerShell 5.1 以降が必要です（現在: $($PSVersionTable.PSVersion)）。Windows Server 2008 R2 では WMF 5.1 を導入してください。"
}

$BaseUrl = $BaseUrl.TrimEnd('/')
$summary = New-Object System.Collections.Generic.List[object]

function Add-Summary([string] $Name, [string] $Result, [string] $Note) {
    $summary.Add([pscustomobject]@{ Test = $Name; Result = $Result; Note = $Note })
}

$authHeaders = @{}
if ($null -ne $Credential) {
    $pair = '{0}:{1}' -f $Credential.UserName, $Credential.GetNetworkCredential().Password
    $authHeaders['Authorization'] = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($pair))
}

function Format-Columns([string[]] $Columns) {
    return (($Columns | ForEach-Object { [Uri]::EscapeDataString($_) }) -join ',')
}

function Invoke-Beefweb {
    param(
        [string] $Method = 'GET',
        [string] $Path,
        $Body = $null,
        [hashtable] $Headers = $authHeaders
    )
    $params = @{
        Uri             = $BaseUrl + $Path
        Method          = $Method
        Headers         = $Headers
        UseBasicParsing = $true
        TimeoutSec      = 15
    }
    if ($null -ne $Body) {
        $params['Body'] = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 6 -Compress))
        $params['ContentType'] = 'application/json; charset=utf-8'
    }
    try {
        $resp = Invoke-WebRequest @params
        $content = $resp.Content
        if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
        $data = $null
        if (-not [string]::IsNullOrWhiteSpace($content)) { $data = $content | ConvertFrom-Json }
        return [pscustomobject]@{ Status = [int]$resp.StatusCode; Data = $data; Error = $null }
    }
    catch {
        $status = $null
        if ($_.Exception.PSObject.Properties['Response'] -and $null -ne $_.Exception.Response) {
            try { $status = [int]$_.Exception.Response.StatusCode } catch { }
        }
        return [pscustomobject]@{ Status = $status; Data = $null; Error = $_.Exception.Message }
    }
}

$trackColumns = @('%title%', '%artist%', '%path%')

# ---- 1. 接続とバージョン ---------------------------------------------------
Write-Host '== 1. 接続とバージョン'
$player = Invoke-Beefweb -Path ('/api/player?columns=' + (Format-Columns $trackColumns))
if ($player.Status -ne 200) {
    Add-Summary 'beefweb 接続' 'NG' ("HTTP $($player.Status) $($player.Error)")
    $summary | Format-Table -AutoSize -Wrap
    return
}
$info = $player.Data.player.info
Add-Summary 'beefweb 接続' 'OK' $BaseUrl
Add-Summary 'プレイヤー' 'INFO' ("$($info.name) $($info.version) / beefweb $($info.pluginVersion)")
Add-Summary '再生状態' 'INFO' $player.Data.player.playbackState
if ($player.Data.player.PSObject.Properties['permissions']) {
    $perm = $player.Data.player.permissions
    Add-Summary '許可されている操作' 'INFO' ("changePlaylists=$($perm.changePlaylists), changeOutput=$($perm.changeOutput), changeClientConfig=$($perm.changeClientConfig)")
}

# ---- 2. 認証 ---------------------------------------------------------------
Write-Host '== 2. 認証'
$noAuth = Invoke-Beefweb -Path '/api/player' -Headers @{}
if ($noAuth.Status -eq 401) {
    Add-Summary '認証' 'OK' '認証なしの要求は 401 で拒否されました'
} elseif ($noAuth.Status -eq 200) {
    Add-Summary '認証' 'NG' '認証なしで操作できます。beefweb の設定で認証を有効にしてください'
} else {
    Add-Summary '認証' 'INFO' ("認証なしの要求: HTTP $($noAuth.Status) $($noAuth.Error)")
}

# ---- 3. LAN からの到達性 ---------------------------------------------------
Write-Host '== 3. LAN 側からの接続'
$port = ([Uri]$BaseUrl).Port
$lanAddresses = @([Net.Dns]::GetHostAddresses([Net.Dns]::GetHostName()) |
    Where-Object { $_.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork -and -not [Net.IPAddress]::IsLoopback($_) })
if ($lanAddresses.Count -eq 0) {
    Add-Summary 'LAN 側からの接続' 'SKIP' 'LAN 側の IPv4 アドレスが見つかりません'
}
foreach ($addr in $lanAddresses) {
    $client = New-Object Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($addr, $port, $null, $null)
        $connected = $async.AsyncWaitHandle.WaitOne(2000) -and $client.Connected
        if ($connected) {
            Add-Summary "LAN 側からの接続 ($addr)" 'NG' "ポート $port に接続できます。beefweb の「Allow remote connections」を無効にしてください"
        } else {
            Add-Summary "LAN 側からの接続 ($addr)" 'OK' '接続できません（localhost のみで待ち受け）'
        }
    }
    catch {
        Add-Summary "LAN 側からの接続 ($addr)" 'OK' '接続できません（localhost のみで待ち受け）'
    }
    finally {
        $client.Close()
    }
}

# ---- 4. キュー追加 ---------------------------------------------------------
$playlists = Invoke-Beefweb -Path '/api/playlists'
$playlistTitles = @{}
if ($playlists.Status -eq 200) {
    foreach ($pl in $playlists.Data.playlists) { $playlistTitles[$pl.id] = $pl.title }
}

if (-not [string]::IsNullOrEmpty($TestFile)) {
    Write-Host '== 4. 検証用プレイリストへの追加とキュー投入'
    $staging = $null
    if ($playlists.Status -eq 200) {
        $staging = $playlists.Data.playlists | Where-Object { $_.title -eq $StagingPlaylistTitle } | Select-Object -First 1
    }
    if ($null -eq $staging) {
        $created = Invoke-Beefweb -Method 'POST' -Path '/api/playlists/add' -Body @{ title = $StagingPlaylistTitle; setCurrent = $false }
        if ($created.Status -ne 200) {
            Add-Summary 'プレイリスト作成' 'NG' ("HTTP $($created.Status) $($created.Error)")
        } else {
            $staging = $created.Data
            Add-Summary 'プレイリスト作成' 'OK' "$StagingPlaylistTitle ($($staging.id))"
        }
    } else {
        Add-Summary 'プレイリスト' 'INFO' "既存の $StagingPlaylistTitle ($($staging.id)) を使います"
    }

    if ($null -ne $staging) {
        $playlistTitles[$staging.id] = $StagingPlaylistTitle
        $added = Invoke-Beefweb -Method 'POST' -Path "/api/playlists/$($staging.id)/items/add" -Body @{ items = @($TestFile); async = $false }
        if ($added.Status -ne 200 -and $added.Status -ne 204) {
            Add-Summary '曲の追加' 'NG' ("HTTP $($added.Status) $($added.Error)。beefweb の Music directories に、このファイルのフォルダが含まれているか確認してください")
        } else {
            $items = Invoke-Beefweb -Path ("/api/playlists/$($staging.id)/items/0:100000?columns=" + (Format-Columns @('%path%')))
            $index = -1
            if ($items.Status -eq 200) {
                $list = @($items.Data.playlistItems.items)
                for ($i = $list.Count - 1; $i -ge 0; $i--) {
                    if ([string]::Equals($list[$i].columns[0], $TestFile, [StringComparison]::OrdinalIgnoreCase)) { $index = $i; break }
                }
            }
            if ($index -lt 0) {
                Add-Summary '曲の追加' 'NG' 'プレイリストに追加した曲が見つかりません（パスの表記を確認してください）'
            } else {
                Add-Summary '曲の追加' 'OK' "$StagingPlaylistTitle の $index 番目"
                $queued = Invoke-Beefweb -Method 'POST' -Path '/api/playqueue/add' -Body @{ plref = $staging.id; itemIndex = $index }
                if ($queued.Status -eq 200 -or $queued.Status -eq 204) {
                    $queue = Invoke-Beefweb -Path ('/api/playqueue?columns=' + (Format-Columns @('%title%')))
                    $count = '?'
                    if ($queue.Status -eq 200) { $count = @($queue.Data.playQueue).Count }
                    Add-Summary 'キュー投入' 'OK' "キューの件数: $count"
                } else {
                    Add-Summary 'キュー投入' 'NG' ("HTTP $($queued.Status) $($queued.Error)")
                }
            }
        }
    }
}

# ---- 5. 再生の流れの記録 ---------------------------------------------------
$logPath = $null
if ($MonitorSeconds -gt 0) {
    Write-Host "== 5. 再生状態の記録（$MonitorSeconds 秒。Ctrl+C で中断できます）"
    $logPath = Join-Path $OutputDirectory ('phase0-beefweb-log-{0}.csv' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $query = '/api/query?player=true&playQueue=true&trcolumns=' + (Format-Columns $trackColumns) + '&qcolumns=' + (Format-Columns @('%title%'))
    $lastKey = $null
    $rows = New-Object System.Collections.Generic.List[object]
    $deadline = (Get-Date).AddSeconds($MonitorSeconds)
    while ((Get-Date) -lt $deadline) {
        $q = Invoke-Beefweb -Path $query
        if ($q.Status -eq 200) {
            $p = $q.Data.player
            $a = $p.activeItem
            $queueCount = @($q.Data.playQueue).Count
            $key = '{0}|{1}|{2}|{3}' -f $p.playbackState, $a.playlistId, $a.index, $queueCount
            if ($key -ne $lastKey) {
                $plTitle = [string]$a.playlistId
                if ($playlistTitles.ContainsKey($plTitle)) { $plTitle = $playlistTitles[$plTitle] }
                $cols = @($a.columns)
                $title = ''
                $path = ''
                if ($cols.Count -ge 1) { $title = $cols[0] }
                if ($cols.Count -ge 3) { $path = $cols[2] }
                $row = [pscustomobject]@{
                    Time        = (Get-Date).ToString('HH:mm:ss')
                    State       = $p.playbackState
                    Playlist    = $plTitle
                    Index       = $a.index
                    Title       = $title
                    Position    = [math]::Round([double]$a.position, 1)
                    Duration    = [math]::Round([double]$a.duration, 1)
                    QueueCount  = $queueCount
                    Path        = $path
                }
                $rows.Add($row)
                Write-Host ("{0} {1,-8} [{2}] #{3} {4} (queue={5})" -f $row.Time, $row.State, $row.Playlist, $row.Index, $row.Title, $row.QueueCount)
                $lastKey = $key
            }
        } else {
            Write-Host ("{0} 取得失敗: HTTP {1} {2}" -f (Get-Date).ToString('HH:mm:ss'), $q.Status, $q.Error)
        }
        Start-Sleep -Seconds 1
    }
    $rows | Export-Csv -Path $logPath -NoTypeInformation -Encoding UTF8
}

# ---- 出力 ------------------------------------------------------------------
Write-Host ''
$summary | Format-Table -AutoSize -Wrap
if ($null -ne $logPath) {
    Write-Host "再生状態の記録: $logPath"
    Write-Host 'キューの曲が終わったあと、Playlist 列が元のプレイリストに戻ったか、検証用プレイリストのまま進んだかを確認してください。'
}
