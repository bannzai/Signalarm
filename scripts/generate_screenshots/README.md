# App Store Screenshot Scripts

AppStoreScreenshotsUITests を実行して、App Store 用スクリーンショットを多言語で自動生成するスクリプト群。
(取り込み元: bannzai/mementomorning の同名ディレクトリ。手法は `/appstore-screenshot-builder` skill の SnapshotUITest 方式)

## 仕組み

1. `AppStoreScreenshots/Sources/` のスクショページ (背景 + キャッチコピー + デバイスフレーム + モック画面) を SwiftUI で実装
2. `AppStoreScreenshotsUITests` が各ページを言語ごとに起動してキャプチャ (`XCTAttachment`)
3. `xcresulttool` で画像を抽出し、fastlane 形式 (`{index}_{表示サイズ名}_{index}.png`) に整理
4. バリアント別に `artifacts/_variant-{name}/{言語}/` へ出力し、`apply_variant.sh` で `fastlane/screenshots/` に適用

## スクリプト構成

```text
scripts/generate_screenshots/
├── README.md                          # このファイル
├── appstore_screenshot_env.sh         # 環境変数・共通関数 (バリアント定義・撮影デバイス定義・言語マッピング・シミュレータ自動作成)
├── build_appstore_screenshot.sh       # build-for-testing
├── run_appstore_screenshot.sh         # 個別テストを test-without-building で実行
├── organize_appstore_screenshots.sh   # 抽出画像を fastlane 形式に整理
├── generate_appstore_screenshots.sh   # メインスクリプト (ビルド → 実行 → 抽出 → 整理)
├── apply_variant.sh                   # 選択バリアントを fastlane/screenshots/ に適用
├── generate_duo_screenshots.sh        # iPhone Duo (外側・内側ディスプレイ) のスクリーンショットを生成
├── verify_duo_screenshots.sh          # iPhone Duo のスクリーンショットの寸法・alpha・枚数を機械検証
└── tests/test_verify_duo_screenshots.sh
```

## 使い方

### simtunnel で撮影ページを確認する

`simulator-session.yml` の `bundle_id` に撮影用アプリを指定すると、GitHub Actions 上でビルドして simtunnel にインストールする。ローカルの Xcode・Simulator は使わない。

```bash
SIMTUNNEL_REPO=bannzai/Signalarm ~/ghq/github.com/bannzai/simtunnel/local/simtunnel up issue-81 --ref issue-81 --device "iPhone 17 Pro Max" --bundle-id com.bannzai.Alarmify.AppStoreScreenshots --wait
```

セッション名と `--ref` は確認対象の worktree・ブランチに置き換える。アプリの一覧から `AppStoreScreenshot1Page_Previews_0` 等のボタンを開くと、UITest と同じ撮影ページを表示できる。操作は `/ios-simulator` の `ios-wda.sh --session <セッション名>` を使う。

入稿用の PNG が必要な場合は WDA の `GET /screenshot` の base64 応答を復号する。通常の `ios-wda.sh shot` は確認用 JPEG のため、拡張子だけを PNG に変えない。言語は WDA のアプリ起動 API の `arguments` に、既存 UITest と同じ `-AppleLanguages` / `-AppleLocale` を渡して切り替える。撮影した画面と画像サイズを確認し、対応する `fastlane/screenshots/{locale}/` の画像を更新する。

ヘッダーと OGP の生成結果は同じ run の `creative-assets` artifact、ビルドログは `oss-build-evidence` artifact に保存される。確認後は `simtunnel down <セッション名>` で閉じる。

simtunnel は runner に存在する機種だけ起動できる。2026-09-12 の確認では iPhone 17 Pro Max は起動でき、iPhone 13 Pro Max は機種がなく起動できなかった。

### XCUITest で自動生成する

```bash
# 全言語 (ja, en)・全番号・全デバイス (6.9 インチ + 6.5 インチ) で生成
./scripts/generate_screenshots/generate_appstore_screenshots.sh

# 1枚だけ日本語・6.9 インチで生成 (動作確認用)
./scripts/generate_screenshots/generate_appstore_screenshots.sh -l "ja" -n "1" -d "69"

# 並列数・ビルドスキップ・上書き
./scripts/generate_screenshots/generate_appstore_screenshots.sh -p 1 --skip-build --overwrite

# 生成したバリアントを fastlane/screenshots/ に適用
./scripts/generate_screenshots/apply_variant.sh signal
```

## バリアントと番号

スクリーンショット番号とバリアントの対応は `appstore_screenshot_env.sh` の `get_variant_name` が SSOT。
現状は 1〜5 が `signal` (夜色の地 + 橙のシグナルの微光 + 極太左揃え見出し) の 1 バリアントのみ。
5 枚の訴求軸は次の通り。

| 番号 | 訴求軸 |
| --- | --- |
| 1 | 外部サービスからアラームを予約する |
| 2 | サイレントモード・集中モードを突破して鳴る |
| 3 | 何とでもつながる (連携レシピ画面: GitHub Actions / Home Assistant / Shortcuts / Grafana / Uptime Kuma / cron) |
| 4 | POST ひとつでアラームを登録できる |
| 5 | API トークンは手元で管理できる (API トークン画面: 発行・コピー・失効) |

訴求軸のバリアントを追加する時は 5 枚単位で番号帯を割り当て (6〜10 が次のバリアント、...)、対応する
`AppStoreScreenshots/Sources/Layouts/` のレイアウト・ページと
`AppStoreScreenshotsUITests/Features/AppStoreScreenshot/` のテストを追加する。

## 撮影デバイス (表示サイズ)

デバイスと出力ファイル名の対応は `appstore_screenshot_env.sh` の `get_display_type` / `get_device_type_name` が SSOT。
`-d` (または `SCREENSHOT_DEVICES`) で指定し、既定は両方 (`69,65`)。

| 区分 | シミュレータ | 解像度 | ファイル名 | App Store Connect での扱い |
| --- | --- | --- | --- | --- |
| `69` | iPhone 17 Pro Max | 1320×2868 | `{index}_APP_IPHONE_67_{index}.png` | 6.9 インチ (必須) |
| `65` | iPhone 13 Pro Max | 1284×2778 | `{index}_APP_IPHONE_65_{index}.png` | 6.5 インチ (任意。未提供なら 6.9 インチの縮小が使われる) |

ファイル名の表示サイズ名は fastlane deliver の DisplayType に合わせる (deliver は 6.9 インチを `APP_IPHONE_67` として扱う。
アップロード時の区分判定は画像の解像度で行われる)。
参照: https://developer.apple.com/help/app-store-connect/reference/screenshot-specifications/

## 対象言語

`AppStoreScreenshotsUITests/Languages.swift` が SSOT。現状は ja / en の 2 言語。
fastlane ディレクトリ名への変換 (en → en-US) は `appstore_screenshot_env.sh` の `map_language_to_fastlane` で行う。

## iPhone Duo (外側・内側ディスプレイ)

折りたたみ端末 iPhone Duo 用のスクリーンショットを、上と同じ UITest を iPhone Duo の simulator で動かして作る。作り方の SSOT は appstore-screenshot-builder skill の `references/iphone-duo.md`。Apple の仕様 ( https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications ) では 2027 年 4 月から iOS 27.1 SDK 以降でビルドしたアプリに Duo のスクリーンショットが必須になる。

```bash
# 全言語 (ja, en) × 1-5 の外側・内側を生成して機械検証する
./scripts/generate_screenshots/generate_duo_screenshots.sh

# 言語・ページを絞る / ビルドを省略する
./scripts/generate_screenshots/generate_duo_screenshots.sh -l "ja" -n "1,4" --skip-build

# 終わったら simulator を止める
sim-shutdown "$(sim-id)"
```

- 外側は閉じた姿勢で 1398×2034 px、内側は開いた姿勢で横向き 2853×2007 px を撮る。姿勢の切り替えは ios-simulator skill の `duo-pose.sh` が Device Hub のウィンドウを操作して行うため、ローカルの Mac でしか実行できない
- レイアウトは `AppStoreScreenshotSignalLayout` が表示領域の形で切り替える (横長なら見出しを左・端末を右、背の低い縦長なら端末を下に大きくはみ出させる)。iPhone の縦長の描き方は変えていない
- 出力先は `scripts/generate_screenshots/artifacts/_duo/_variant-{名前}/{言語}/{outer|inner}/{インデックス}.png` (言語は fastlane の言語名。例: `en-US`)。fastlane deliver は Duo の寸法を受け付けず (fastlane 2.241.0 の `deliver/lib/deliver/app_screenshot.rb` の `DEVICE_RESOLUTIONS` に Duo の寸法が無い)、`fastlane/screenshots/` に置くとアップロード全体が止まるため、`apply_variant.sh` の対象にしない

### App Store Connect へのアップロード

外側と内側は同じ表示タイプ `APP_IPHONE_DUO` の 1 つの枠 (最大 10 枚) に入る (出典: appstore-screenshot-builder skill の `references/iphone-duo.md`「App Store Connect へのアップロード経路」)。5 ページ × 外側・内側 = 10 枚でちょうど枠に収まる。

Web UI から手で上げる時は、App Store Connect > アプリ > 配信 (対象バージョン) > プレビューとスクリーンショット の **iPhone Duo** の枠に、`{言語}/outer/0.png` 〜 `4.png` の後に `{言語}/inner/0.png` 〜 `4.png` の順でドラッグする (日本語は `ja/`、英語 (米国) は `en-US/` を、ローカライズの切り替えで対応する言語に上げる)。枠の名前と並び順は上げる時に画面で確かめる (Web UI の表示は未確認)。

CLI で上げる時は `asc` 5.12.0 以降の `--device-type APP_IPHONE_DUO` を使う (`asc --version` で版を確かめる。1.2.8 のような古い版は送信前に弾く。出典は同 `references/iphone-duo.md` と `asc` の対応 PR https://github.com/rorkai/App-Store-Connect-CLI/pull/2926 )。

```bash
# 言語ごとに、その言語の version localization の ID と画像のディレクトリを渡す
asc screenshots upload --version-localization <LOCALIZATION_ID> \
  --path scripts/generate_screenshots/artifacts/_duo/_variant-signal/<言語>/outer \
  --device-type APP_IPHONE_DUO --skip-existing
asc screenshots upload --version-localization <LOCALIZATION_ID> \
  --path scripts/generate_screenshots/artifacts/_duo/_variant-signal/<言語>/inner \
  --device-type APP_IPHONE_DUO --skip-existing
```

- `asc` はディレクトリ内のファイルをファイル名でソートして上げるため、`0.png` 〜 `4.png` の順に並ぶ (ソース参照: `internal/cli/assets/assets_screenshots_discovery.go` が集めたファイル一覧を `sort.Strings(files)` で並べ替えてから返す。実際の並びは上げた後に App Store Connect で確かめる)
- 内側 (2853×2007) の画像をサーバが受け付けるかは未確認 (`asc` の対応 PR が「外側だけ実際にアップロードした」と明記)。拒否された時は Web UI から手で上げる

## 前提条件

- Xcode (xcresulttool 同梱)
- jq (`brew install jq`)
- iOS 26.0 ランタイムのシミュレータ (無ければ `iPhone 17 Pro Max` / `iPhone 13 Pro Max` を自動作成する)

## 注意事項

- UITest はローカルシミュレータでしか実行できないため、リモート simulator (simtunnel) では生成できない
  (AGENTS.md「検証方法」の「simtunnel では成立しない手順」に該当)
- 複数 worktree で同時に生成する時は `DESTINATION_SIM_NAME` で専用シミュレータ名を渡して分離する (専用名は 1 機種分にしか付けられないため、`-d` で 1 デバイスに絞って実行する)
- 生成した画像は `apply_variant.sh` で `fastlane/screenshots/{locale}/` に配置し、git にコミットする (中間出力の `artifacts/` は .gitignore 済みで、`fastlane/screenshots/` だけがコミット対象)
