#!/bin/zsh
# IPA と SideStore 用の公開ファイルを ios/site に作る (Xcode が必要)
# --deploy: そのまま Cloudflare Workers に公開する (先に npx wrangler login が必要)
set -eo pipefail
cd ${0:A:h}
if [[ -z $DEVELOPER_DIR && -d /Applications/Xcode.app ]]; then export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer; fi
[[ -z $(git status --porcelain) ]] || { echo "コミットしていない変更があります。" >&2; exit 1; }
[[ $(git rev-parse --is-shallow-repository) == false ]] || { echo "履歴が省かれているため版の番号を決められません。git fetch --unshallow を実行してください。" >&2; exit 1; }
xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1 || { echo "Xcode が見つかりません。App Store から入れて、一度起動してください。" >&2; exit 1; }

BUILD=$(git rev-list --count HEAD); VERSION=1.0.$BUILD  # コミットのたびに増える番号
OUT=$(mktemp -d); trap "rm -rf $OUT" EXIT
./test.sh
xcodebuild -quiet -project Aircon.xcodeproj -scheme Aircon -configuration Release -sdk iphoneos -derivedDataPath $OUT/derived \
  CODE_SIGNING_ALLOWED=NO MARKETING_VERSION=$VERSION CURRENT_PROJECT_VERSION=$BUILD build
APP=$OUT/derived/Build/Products/Release-iphoneos/Aircon.app
[[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' $APP/Info.plist) == $VERSION ]]

# 日本語だと SideStore でのインストールが appIdName のエラーになる
[[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' $APP/Info.plist) =~ '^[A-Za-z0-9 ]+$' ]]

rm -rf site; mkdir -p site $OUT/package/Payload
cp -R $APP $OUT/package/Payload/
ditto -c -k --sequesterRsrc --keepParent $OUT/package/Payload site/Aircon-$VERSION.ipa
cp Aircon/Assets.xcassets/AppIcon.appiconset/icon.png cloudflare/index.html site/
jq -n --arg version $VERSION --arg date $(date -u '+%Y-%m-%dT%H:%M:%SZ') --arg notes "$(git log -1 --format=%s)" \
  --argjson size $(stat -f '%z' site/Aircon-$VERSION.ipa) \
  '{version: $version, date: $date, localizedDescription: $notes, size: $size}' > site/release.json
echo "作成しました: ios/site/Aircon-$VERSION.ipa"
if [[ $1 == --deploy ]]; then npx --yes wrangler@4.136.3 deploy; fi
