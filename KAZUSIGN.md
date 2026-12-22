# KazuSign

SideStore（AGPL-3.0）をベースにした個人用フォーク。表示名は KazuSign だが、
アプリ分裂を防ぐため内部の Bundle ID は `com.SideStore.SideStore` のまま変えない。
自分の Apple ID で署名すると `com.SideStore.SideStore.<TeamID>` になり、
以降の更新は同じ Bundle ID / Team / App Group で上書きされるためデータは保持される。

## 自動再署名

- 設定 > Advanced Settings > User Customizations > KAZUSIGN で間隔を 1〜6 日から選べる（デフォルト 6 日）。
- 失敗した場合は次回のバックグラウンド実行／ショートカット実行で再試行される。
- 有効期限まで 2 日を切ったアプリは、間隔設定に関係なく更新対象になる。
- iOS のバックグラウンド実行タイミングは OS 任せなので、ショートカットの
  オートメーションで「Refresh All Apps」を毎日実行する設定を併用するのが確実。
- 無料 Apple ID の制限：同時インストール 3 アプリまで（KazuSign 自身を含む）、
  署名有効期限 7 日、App ID は週 10 個まで。

## 開始方法：PC（Sideloadly）

開始方法は PC スタートのみ。

1. PC の Sideloadly で自分の Apple ID を使って KazuSign の IPA を署名・インストールする。
2. ペアリングファイルを用意し、KazuSign のペアリングファイル管理から取り込む
   （ウィザードで配置済みかどうかを確認できる）。
3. App Store から WireGuard をインストールし、設定 > Advanced Settings >
   User Customizations の「Export WireGuard Config」で書き出した
   KazuSign.conf を WireGuard に取り込んで、Loopback トンネルを有効にする。
4. KazuSign で Apple ID にサインインする。
5. 自分自身と、管理したいアプリを KazuSign から更新／インストールして動作確認する。
6. 以降は PC 不要（期限切れ・ペアリング失効・証明書失効時の復旧を除く）。

## セットアップウィザード

初回起動時のオンボーディングに正式ステップとして組み込み済み
（設定 > Advanced Settings > User Customizations > KAZUSIGN からも開ける）。
起動状態は自動判定する：Bundle ID にチームサフィックスがあるか
（自分の Apple ID で署名されているか）、ペアリングファイルの有無、
サインイン状態。ウィザードは PC スタート専用で、ペアリング確認 →
WireGuard Loopback 案内 → Apple ID サインイン → 完了の順に進む。
自分の Apple ID で署名されていない場合は、PC の Sideloadly で
署名・インストールし直すよう案内する。

## 分裂防止のルール

- 管理対象アプリの再署名後 Bundle ID（`<元のID>.<TeamID>`）は初回から固定し、途中で変えない。
  実装：`KazuSignAntiSplitGuard` が初回管理時に再署名後 Bundle ID を記録し、
  `PreflightChecksOperation` がインストール／更新／再署名の前に照合する。
  Team 変更などで ID が変わる場合は操作を止めて警告する（分裂させない）。
  なお端末上の二重存在そのものの検知（installation-proxy 照会）は未実装。
- KazuSign 以外の方法で元の Bundle ID のまま入れたアプリを
  KazuSign で更新すると別アプリとして分裂する。必ず KazuSign から入れ直してから管理する。
  （KazuSign 自身の初回インストールだけは Sideloadly で行う。）
- Apple ID（Team）を変えると上書きできず分裂する。Team 変更時は入れ直しが必要。
- 更新前に旧アプリを削除しない。

## ライセンス

SideStore / AltStore 由来のコードは AGPL-3.0。本リポジトリは公開し、
LICENSE と帰属表示を保持する。公式 SideStore とは無関係。
同梱する第三者ライセンスファイルはそのまま保持する。

<!-- rebuild trigger: runner infra failure on tunnel warmup build run #41 (commit 583dc14, hosted runner not acquired); retrigger 2026-12-22 16:25 JST -->

<!-- rebuild trigger: runner infra failure after audit fixes -->

<!-- retrigger picker fix build after runner infra failure (run #36) -->

<!-- retrigger picker fix build after runner infra failure (run #37) -->

<!-- retrigger tunnel warmup build after runner infra failure (run #40) -->
