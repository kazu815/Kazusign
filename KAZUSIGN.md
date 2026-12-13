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

## 開始ルート A：PC（iloader）

1. Windows PC の iloader で自分の Apple ID を使って KazuSign の IPA を署名・インストールする。
2. iloader でペアリングファイルを KazuSign に配置する。
3. KazuSign で Apple ID にサインインし、WireGuard Loopback（または LocalDevVPN）を有効にする。
4. 自分自身と、管理したいアプリを KazuSign から更新／インストールして動作確認する。
5. 以降は PC 不要（期限切れ・ペアリング失効・証明書失効時の復旧を除く）。

## セットアップウィザード

初回起動時のオンボーディングに正式ステップとして組み込み済み
（設定 > Advanced Settings > User Customizations > KAZUSIGN からも開ける）。
起動状態は自動判定する：Bundle ID にチームサフィックスがあるか
（自分の Apple ID 署名か共有証明書か）、ペアリングファイルの有無、
サインイン状態。判定結果から推奨ルートを提示し、PC / ESign どちらの
手順もウィザード内で確認・実行（端末内ペアリング、Export/Import への遷移）
できる。

## 開始ルート B：ESign（共有証明書）

共有証明書は Team が違うため直接上書きできない。旧（ESign 署名）と
新（自分の Apple ID 署名）が一時的に共存する移行手順を踏む。

1. ESign で KazuSign の IPA を署名・インストールする（旧 KazuSign）。
2. WireGuard Loopback を有効にする。
3. 旧 KazuSign の設定 > Advanced Settings > Pairing File Management >
   Wireless Pairing でペアリングサーバーを開始し、
   iPad の設定 > プライバシーとセキュリティ > デベロッパモード側で自分自身とペアリングする
   （iPadOS 27 の端末内ペアリング。実機未検証）。
4. 旧 KazuSign で自分の Apple ID にサインインする。
5. 旧 KazuSign から KazuSign の IPA をインストールする。
   自分の Apple ID で署名された新 KazuSign が別アプリとして入る。
6. 旧 KazuSign の設定 > Advanced Settings > Backup & Restore > Export Account で
   パスワード付きでアカウント（証明書・ペアリング等）を書き出し、
   新 KazuSign の Import Account で取り込む。Apple ID パスワードは移行されないので再入力する。
7. 新 KazuSign で自分自身の更新（Refresh）が成功することを確認する。
8. 確認できたら旧 KazuSign は削除してよい。期限切れになっても新 KazuSign には影響しない。
9. ESign で入れていた他のアプリは自動では管理下に入らない。
   KazuSign から入れ直したものだけが自動再署名の対象になる（初回移行でデータが
   引き継げない場合がある）。

## 分裂防止のルール

- 管理対象アプリの再署名後 Bundle ID（`<元のID>.<TeamID>`）は初回から固定し、途中で変えない。
  実装：`KazuSignAntiSplitGuard` が初回管理時に再署名後 Bundle ID を記録し、
  `PreflightChecksOperation` がインストール／更新／再署名の前に照合する。
  Team 変更などで ID が変わる場合は操作を止めて警告する（分裂させない）。
  なお端末上の二重存在そのものの検知（installation-proxy 照会）は未実装。
- 別インストーラ（ESign / Sideloadly 等）で元の Bundle ID のまま入れたアプリを
  KazuSign で更新すると別アプリとして分裂する。必ず KazuSign から入れ直してから管理する。
- Apple ID（Team）を変えると上書きできず分裂する。Team 変更時は入れ直しが必要。
- 更新前に旧アプリを削除しない。

## SideInstaller の取り込みについて

端末内ペアリングの手順設計は SideInstaller by FrizzleM
（https://github.com/FrizzleM/SideInstaller）を参考にしている。
ライセンスは `licenses/SideInstaller-LICENSE.md` に保持し、非商用の
個人利用に限る。公式リリース IPA の再配布はしない。

調査結果（最小構成）：SideInstaller の端末内ペアリング本体は
Rust コアの `si_pairing_run_host` / `si_find_pairing_port` /
`si_probe_pairing_port`（`rust-core/src/pairing.rs`, `pairing_port.rs`）と、
それを駆動する Swift 側 `PairingController.swift`、Loopback 用
`Loopback.swift`（WireGuard サーバー）、バックグラウンド維持の
`KeepAlive.swift`、PIN 表示の Live Activity である。Rust コアは
`build-rust.sh` で `SideInstallerFFI.xcframework` を生成し、`-lc++` で
リンクする（aws-lc / idevice 依存、arm64 のみ）。

現状の KazuSign は、フォーク側に既にある minimuxer の Wireless Pairing
（`WirelessPairView`）をウィザードから正式に使う形で実装し、Rust FFI の
リンクはまだ行っていない。理由：CI での cargo ビルド追加と pbxproj 変更は
ビルドを壊すリスクが高く、実機で minimuxer 経路が通るか先に確認すべきため。
minimuxer 経路が実機で失敗する場合は、上記最小構成（pairing FFI +
PairingController 相当 + KeepAlive）を xcframework として取り込む。

## ライセンス

SideStore / AltStore 由来のコードは AGPL-3.0。本リポジトリは公開し、
LICENSE と帰属表示を保持する。公式 SideStore とは無関係。
SideInstaller 由来部分は上記の通り帰属表示とライセンス保持、非商用。
