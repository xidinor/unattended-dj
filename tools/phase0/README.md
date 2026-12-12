# Phase 0 検証キット

実装に入る前に、共用サーバーと再生 PC で設計の前提が成り立つかを確かめるための道具です。手順は [`docs/40-operations/phase0-checklist.md`](../../docs/40-operations/phase0-checklist.md) を参照してください。

| パス | 実行する場所 | 内容 |
|---|---|---|
| `server/udj-probe/` | 共用サーバー | 届いた要求の内容（ヘッダー・本文・環境）を返すプローブ。鍵がないと 404 を返す。**検証後は必ず削除** |
| `client/Invoke-ServerProbe.ps1` | 手元の PC・再生 PC | プローブを呼び、ヘッダーの到達・POST・カタログ相当のサイズ・MySQL を確認する |
| `player/Test-Beefweb.ps1` | 再生 PC | beefweb の接続・認証・LAN 遮断・キュー投入・再生の流れを確認する |

- PowerShell スクリプトは Windows PowerShell 5.1 以降が対象です。
- プローブとスクリプトは、秘密の値（鍵・トークン・パスワード）を画面にもファイルにも出しません。
- `probe-config.php` と結果ファイルは `.gitignore` でリポジトリから除外しています。
