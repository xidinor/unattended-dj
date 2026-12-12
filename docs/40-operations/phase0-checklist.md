# Phase 0 検証チェックリスト

[クロスレビュー](../notes/2026-12-07-cross-review.md) の 8 章で決めた Phase 0 を、実際に手元で進めるための手順です。設計の前提が成り立つかを、実装に入る前に確かめます。

- **A. 共用サーバー**：PHP の環境、`Authorization` ヘッダーの到達（H-1）、JSON の POST が遮断されないか、MySQL の行ロック（H-5）
- **B. 再生 PC**：foobar2000 と beefweb が動くか、再生キューを外から操作できるか、キューが空になったあとの挙動（H-3、M-9）

使う道具は [`tools/phase0/`](../../tools/phase0/) にあります。

| ファイル | 実行する場所 | 役割 |
|---|---|---|
| `server/udj-probe/` | 共用サーバーにアップロード | 届いた要求の内容を返す使い捨てのプローブ（PHP） |
| `client/Invoke-ServerProbe.ps1` | 手元の PC、および再生 PC | プローブを呼んで結果をまとめる |
| `player/Test-Beefweb.ps1` | 再生 PC | beefweb の接続・認証・キュー操作・再生の流れを確かめる |

PowerShell のスクリプトは Windows PowerShell 5.1 以降で動きます。実行を止められる場合は、そのウィンドウだけで `Set-ExecutionPolicy -Scope Process Bypass` を実行してから使ってください。

---

## A. 共用サーバー

### A-1. 準備

- [ ] コントロールパネルで、検証するドメインの PHP バージョンを確認・記録する（例：8.3）
- [ ] PHP の動作モード（モジュール／CGI）を記録する。選べる場合は、両方で A-3 を試すと比較できる
- [ ] （任意）MySQL 8.0 のデータベースを検証用に 1 つ作る。ホスト名・DB 名・ユーザー・パスワードを控える

### A-2. プローブの設置

1. `tools/phase0/server/udj-probe/probe-config.sample.php` をコピーして、`probe-config.php` という名前にする
2. `probe_key` を 32 文字以上のランダムな文字列に書き換える（生成方法はファイル内のコメント参照）
3. MySQL を確認する場合は、`db` の `dsn`・`user`・`password` を設定する
4. `udj-probe` フォルダごと、公開フォルダの下にアップロードする（例：`/home/<アカウント>/www/udj-probe/`）
   - `.htaccess` が 2 つあります（フォルダ直下と `rewrite/` の下）。FTP クライアントの設定で隠しファイルが送られない場合があるので、アップロード後に存在を確認してください
5. ブラウザで `https://<ドメイン>/udj-probe/plain/probe.php` を開き、**何も表示されない（404）**ことを確認する。鍵なしでは応答しない作りです

### A-3. 手元の PC から実行

```powershell
cd tools\phase0\client
.\Invoke-ServerProbe.ps1 -BaseUrl https://<ドメイン>/udj-probe -Database
```

`probe_key` は実行時に入力を求められます（画面には表示されません）。`-Database` は MySQL を設定した場合だけ付けます。

結果は表で表示され、`phase0-server-results-<日時>.json` に保存されます。このファイルには鍵やテスト用トークンは入っていません。

確認する項目：

- [ ] `Authorization 到達 (plain)`：OK なら、`Authorization: Bearer` をそのまま使える
- [ ] `Authorization 到達 (rewrite)`：plain が NG でこちらが OK なら、`.htaccess` の回避策で使える
- [ ] `独自ヘッダー到達`：OK なら、`X-UDJ-Agent-Token` のような独自ヘッダーが代替手段になる
- [ ] `必須拡張`：openssl・mbstring・json・pdo_mysql がそろっているか
- [ ] `sodium 拡張`：パスキー（Ed25519 の鍵）への対応に関わる。無ければ記録しておく
- [ ] `POST 普通の曲名`：日本語・記号・絵文字を含む JSON が改変されずに届くか
- [ ] `POST 攻撃風の文字列`：`SELECT ...` や `<script>` を含む曲名が WAF で止められるか（止められた場合は、カタログ同期で誤検知が起こり得る）
- [ ] `カタログ N 曲`：どの曲数まで 1 回で送れるか（M-3 の分割サイズの目安）
- [ ] `MySQL` と `行ロック (FOR UPDATE)`：バージョンと、行ロック・条件付き UPDATE が使えるか
- [ ] `接続元の見え方`：`REMOTE_ADDR` が自分のグローバル IP か、プロキシの IP か（回数制限を IP で行えるかに関わる）

### A-4. 再生 PC から実行

A-3 と同じスクリプトを再生 PC でも実行します。再生 PC の OS から共用サーバーへ、TLS で接続できるかの確認を兼ねています。

- [ ] Windows Server 2008 R2 の場合は、先に B-1 の準備をする
- [ ] 接続エラー（「接続が切断されました」「SSL/TLS のセキュリティで保護されているチャネルを作成できませんでした」など）になる場合は、TLS 1.2 が無効になっている可能性が高い（B-1 参照）

### A-5. 片付け

- [ ] 検証が終わったら、サーバーから `udj-probe` フォルダを**丸ごと削除**する
- [ ] 検証用に作ったデータベースが不要なら削除する

---

## B. 再生 PC

### B-1. OS の準備（Windows Server 2008 R2 の場合）

- [ ] SP1 が適用されていること
- [ ] .NET Framework 4.8 を入れる（Agent の実行環境。2008 R2 SP1 に対応）
- [ ] WMF 5.1（PowerShell 5.1）を入れる。前提として .NET Framework 4.5.2 以上が必要（[Microsoft: WMF 5.1 のインストール](https://learn.microsoft.com/en-us/previous-versions/powershell/scripting/windows-powershell/wmf/setup/install-configure)）
- [ ] A-4 で TLS の接続エラーが出た場合：2008 R2 では TLS 1.1/1.2 が既定で無効です。レジストリで有効にする必要があります（[Microsoft: Support for SSL/TLS protocols on Windows](https://learn.microsoft.com/en-nz/archive/blogs/kaushal/support-for-ssltls-protocols-on-windows)）。変更前にレジストリをバックアップしてください

### B-2. foobar2000

- [ ] 最新版を入れ、バージョンと 32/64bit を記録する。64bit 版は Windows 7 64bit 以降が要件で、Windows Server 2008 R2 は動作環境として明記されていません
- [ ] 起動し、普通に再生できることを確認する

### B-3. beefweb

- [ ] foobar2000 公式のコンポーネントページから beefweb（Beefweb Remote Control）を入れる（[foo_beefweb](https://www.foobar2000.org/components/view/foo_beefweb)）
- [ ] foobar2000 の設定（Preferences）で Beefweb Remote Control の画面を開き、次のように設定する
  - **Allow remote connections：オフ**（localhost だけで待ち受ける）
  - **Require authentication：オン**、ユーザー名とパスワードを設定する
  - **Music directories**：音楽ライブラリのフォルダを登録する
  - 権限の画面にある **Changing playlists はオンのまま**にする（理由は末尾の「参考」）
- [ ] 設定ファイル `%APPDATA%\foobar2000-v2\beefweb\config.json` がある場合は、画面の設定より優先されます。中身も確認する（[beefweb: Advanced configuration](https://github.com/hyperblast/beefweb/blob/master/docs/advanced-config.md)）

### B-4. 状態の確認（何も変更しない）

```powershell
cd tools\phase0\player
.\Test-Beefweb.ps1 -Credential (Get-Credential)
```

- [ ] `beefweb 接続` と `プレイヤー`：foobar2000 と beefweb のバージョンを記録する
- [ ] `認証`：OK（認証なしの要求が 401 で拒否される）
- [ ] `LAN 側からの接続`：OK（LAN 側の IP アドレスからは接続できない）

### B-5. キュー投入と、再生の流れの観察

この検証で一番確かめたいことです。

1. foobar2000 で普段使うプレイリスト（以下「通常プレイリスト」）を再生しておく
2. キューの試験に使う曲のフルパスを用意する（例：`D:\Music\test.flac`）。短い曲だと観察が早く済みます
3. 次を実行する。`-MonitorSeconds` は「今の曲の残り＋試験曲の長さ＋数分」にする

```powershell
.\Test-Beefweb.ps1 -Credential (Get-Credential) -TestFile 'D:\Music\test.flac' -MonitorSeconds 900
```

スクリプトは `UDJ Staging` という検証用プレイリストを作り（既にあれば使い）、そこに試験曲を追加して、再生キューに入れます。そのあと、再生状態が変わるたびに 1 行ずつ表示し、CSV にも記録します。

観察すること：

- [ ] 今の曲が終わったあと、試験曲（キューの曲）が再生されたか
- [ ] **試験曲が終わったあと、どこに戻ったか**
  - (a) 通常プレイリストの、元の曲の次に戻った → 期待どおり。Agent が曲を入れ損ねても、通常プレイリストで放送が続く
  - (b) `UDJ Staging` の中で次へ進んだ／停止した → foobar2000 の設定で直るか確認する（Playback → 「Cursor follows playback」「Playback follows cursor」など）。直らなければ、Agent 側で戻す処理が必要になる
- [ ] 曲の切り替わりで、無音や途切れが目立たないか

観察が終わったら、`UDJ Staging` プレイリストは消して構いません。

### B-6. （任意）配信ソフトとの同居

foobar2000 から Icecast / Shoutcast へ配信する仕組み（プラグインや外部のエンコーダー）を使う予定なら、B-5 と同時に動かして、キューの切り替えで配信が途切れないかを見ておくと安心です。

---

## C. 結果の記録

結果は、次の表に書き込むか、`phase0-server-results-*.json` と `phase0-beefweb-log-*.csv` をそのまま共有してください。そこから設計の判断（H-1、H-3、M-3、M-9 など）に反映します。

| 項目 | 結果 | メモ |
|---|---|---|
| PHP バージョン／動作モード | | |
| Authorization の到達（plain / rewrite） | | |
| 独自ヘッダーの到達 | | |
| 必須拡張・sodium | | |
| POST（普通の曲名／攻撃風の文字列） | | |
| カタログを 1 回で送れた最大曲数 | | |
| MySQL バージョン／行ロック | | |
| REMOTE_ADDR の見え方 | | |
| 再生 PC の OS／PowerShell／.NET | | |
| 再生 PC → サーバーの TLS 接続 | | |
| foobar2000／beefweb のバージョン | | |
| beefweb の認証・LAN 遮断 | | |
| キュー投入 | | |
| キュー消化後の戻り先（a / b） | | |

---

## 参考：この検証で分かった設計上の注意（beefweb）

beefweb の API 定義（`docs/player-api.yml`）を確認した時点で、次のことが分かっています。

- **キューに入れられるのは「プレイリストに入っている曲」だけです。** キュー追加の API は、プレイリストの ID と曲の位置を指定する形で、ファイルパスを直接は受け付けません。そのため Agent は、検証スクリプトと同じく「作業用プレイリストに曲を追加してから、キューに入れる」手順を取ることになります。
- **プレイリスト変更の権限は止められません。** beefweb v0.10 には、クライアントの操作（プレイリストの変更など）を制限する機能があります。ただし上の手順でプレイリストへの追加が必要なので、この制限は使えません。守りは「localhost だけで待ち受ける」と「認証」で担うことになります（クロスレビュー H-3）。
- **「Allow remote connections」を無効にすると、beefweb はループバックのアドレスだけで待ち受けます**（ソースコードで確認）。B-4 の LAN 側からの接続確認は、この挙動を確かめるものです。
