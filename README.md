# smarthome

Tuya の Wi-Fi 赤外線リモコンを使って、Mac と iPhone から LAN 内だけでエアコンを操作するツールとアプリです。

- **ac.py**: コマンドラインからエアコンを操作
- **エアコン.app**: メニューバー常駐の Mac アプリ (SwiftUI / AppKit、Xcode プロジェクト不要)
  - どのアプリを使っていても効くショートカットキー、操作結果の通知
  - SwitchBot 温湿度計の室温・湿度を Bluetooth で直接読んで表示
- **ios/**: iPhone アプリ (SideStore で配布)。Mac を通さず、リモコン本体へ直接送る。室温・湿度も温湿度計から直接読む

エアコンへの操作に Tuya のクラウドは使いません (最初の鍵の取得だけ使います)。Mac と iPhone の設定を共有するときは、設定だけを自分の Cloudflare Workers に置きます。

## 対応機器

| 機器 | 確認したもの |
|---|---|
| エアコン | ハイセンス HA-S25D-W (同じ方式のリモコンなら動く可能性があります) |
| 赤外線リモコン | Tuya Wi-Fi Smart IR (プロトコル 3.3 / DP 201 方式) |
| 温湿度計 | SwitchBot 温湿度計プラス (なくても動きます) |

## 準備

```sh
python3 -m venv .venv
.venv/bin/pip install -r requirements.txt
.venv/bin/python get_key.py <ユーザーコード>
```

1. リモコン本体を Tuya / Smart Life アプリに登録する
2. ユーザーコードは、アプリの「設定 → アカウントとセキュリティ」で確認する
3. 表示された QR コードをアプリで読み取って承認すると、`devices.json` に鍵が保存される

> **`devices.json` には機器を操作できる鍵が入っています。公開しないでください。**

温湿度計が複数あるときは、`config.example.json` を `config.json` にコピーして、使う温湿度計の MAC アドレスを書きます。

## コマンド

```sh
.venv/bin/python ac.py heat 22.5            # 暖房 22.5度 (16-30、0.5刻み)
.venv/bin/python ac.py cool 26 fan quiet    # 冷房 26度、風量しずか
.venv/bin/python ac.py up                   # 温度を1段階上げる
.venv/bin/python ac.py v on                 # 上下スイング
.venv/bin/python ac.py off                  # 停止
```

すべての指定は `ac.py --help` で見られます。

## Mac アプリ

```sh
app/build.sh    # ビルドして ~/Applications に入れる (Command Line Tools が必要)
```

アプリはこのフォルダの `ac.py` を呼び出します。フォルダを移動したら、もう一度 `app/build.sh` を実行してください。

| 操作 | キー |
|---|---|
| 温度を下げる / 上げる | fn+Z / fn+X |
| 暖房 / 冷房 / 自動 / 除湿 / 送風 | ⌃⌥⌘ + H / C / A / D / B |
| 停止 / 前回の設定で運転 | ⌃⌥⌘ + S / R |
| 風量 自動 / しずか / 1〜4 / パワフル | ⌃⌥⌘ + 0 / Z / 1〜4 / P |
| 上下 / 左右スイング | ⌃⌥⌘ + V / L |
| ウインドウを表示 | ⌃⌥⌘ + W |

HHKB の Fn は Mac に届かないため、キーマップ変更ツールで Fn+C に PSc、Fn+V に Ins を割り当てると、温度の下げ / 上げに使えます。

## iPhone アプリ (SmartHome)

iOS 17 以降。家の Wi-Fi につないでいるときだけ使えます。Mac の電源が切れていても動きます。

1. SideStore に `https://aircon.<Cloudflareのサブドメイン>.workers.dev/apps.json` をソースとして追加し、インストールする
2. Mac で `.venv/bin/python show_ios_qr.py` を実行し、表示された QR コードを iPhone のカメラで読み取る
3. アプリで「接続して保存」を押し、ローカルネットワークと Bluetooth の使用を許可する

室温・湿度は、温湿度計の電波が届く場所でアプリを開いている間だけ、1分ごとに読みます。`config.json` に MAC アドレスを書いてから QR コードを読み取ると、Mac と同じ温湿度計を使います。書いていなければ、最初に見つかったものを使います。

アクションボタンから開くには (iPhone 15 Pro 以降などのアクションボタンがある機種)、iPhone の「設定」→「アクションボタン」→「ショートカット」で、SmartHome の「リモコンを開く」を選びます。

> **QR コードにはリモコン本体の鍵が入っています。人に見せないでください。** 配布する IPA に鍵は入っていません。鍵は iPhone のキーチェーンに保存します。

公開は手動です。Xcode が入った Mac で `npx wrangler login` を済ませ、main で `ios/build.sh --deploy` を実行すると、IPA を作って Cloudflare Workers に公開します。Xcode がないときは `gh workflow run ios.yml --ref main` で GitHub Actions に任せられます (Secrets に `CLOUDFLARE_API_TOKEN` と `CLOUDFLARE_ACCOUNT_ID` が必要)。

```sh
ios/test.sh           # 信号と通信データの照合 (Xcode 不要)
ios/test.sh --live    # 本物のリモコン本体との接続も確かめる (赤外線は出さない)
```

## Mac と iPhone の設定の共有

どちらで操作しても、もう一方の画面と次の操作に反映します。使わないときは、この準備をしなければ今までどおり別々に動きます。

1. iPhone アプリを公開しておく (上記)
2. Mac で `npx wrangler login` を済ませ、`.venv/bin/python setup_sync.py https://aircon.<Cloudflareのサブドメイン>.workers.dev` を実行する。最初の値は Mac の今の設定になる
3. `.venv/bin/python show_ios_qr.py` の QR コードを iPhone で読み直し、「接続して保存」を押す

- Cloudflare に置くのは、運転・温度・風量・スイングと、操作した時刻・機器だけです。リモコン本体の鍵は置きません
- 読み書きには合言葉が必要です。合言葉は `sync.json` と iPhone のキーチェーンに保存します。**`sync.json` は公開しないでください**
- 操作の直前に最新の設定を取得します。表示中は5秒ごと、Mac のメニューバーだけのときは30秒ごとに更新します
- ほぼ同時に操作したときは、時刻が新しい方の設定全体を採用します
- インターネットにつながらないときも操作できます。画面に「未同期」と出し、つながったら共有します

```sh
.venv/bin/python test_sync.py            # Mac 側の確認 (通信も送信もしない)
node --test ios/cloudflare/*.test.ts     # 共有先の確認 (Node.js 22.18 以降)
(cd ios && npx wrangler@4.136.3 types cloudflare/runtime.d.ts --include-env=false && npx -p typescript@7.1.2 tsc -p cloudflare)  # 共有先の型の確認
```

## 赤外線信号の形式 (HA-S25D-W)

38kHz、先頭 8.9ms / 4.5ms、23バイト (各バイト下位ビットから)。純正リモコンの記録から解読したものです。

| バイト | 内容 |
|---|---|
| 0-2 | `60 38 13` 固定 |
| 3 | 運転: 暖房 `01` 自動 `03` 冷房 `05` 除湿 `07` 送風 `09` 停止 `00` |
| 4 | 風量: 自動 `7F` しずか `01` 1〜4 `0A` `2D` `41` `5A` パワフル `64` |
| 6 | (温度 − 16) × 10 |
| 7 | 自動・除湿の温度補正 |
| 10-11 | リモコンの時計 (時・分) |
| 16 / 17 | 上下スイング `00` (停止 `08`) / 左右スイング `03` (停止 `05`) |
| 19 | 押したボタン |
| 22 | バイト3〜21 の XOR |

`test_ac.py` は、純正リモコンの記録 (`samples.json`) と同じ信号を作れるか照合します。

## 注意

- 赤外線は一方通行なので、表示されるのは「最後に Mac か iPhone から送った設定」です。純正リモコンやエアコン本体での操作は反映されません
- 信号には毎回すべての設定が入るため、共有していないときに片方で操作すると、温度や風量もその機器の設定に変わります
- 非公式のツールです。Tuya、ハイセンス、SwitchBot、PFU とは関係ありません
