#!/bin/zsh
# エアコン.app をビルドして ~/Applications に入れる
set -e
HERE=${0:A:h}; PROJ=${HERE:h}; OUT=$HERE/build; APP=$OUT/エアコン.app
rm -rf $OUT; mkdir -p $APP/Contents/{MacOS,Resources}
swiftc -O -swift-version 5 -o $APP/Contents/MacOS/Aircon $HERE/main.swift &
C=$!
swift $HERE/icon.swift $OUT/icon.iconset && iconutil -c icns -o $APP/Contents/Resources/icon.icns $OUT/icon.iconset
wait $C
cat > $APP/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.washizu.aircon</string>
<key>CFBundleName</key><string>エアコン</string>
<key>CFBundleExecutable</key><string>Aircon</string>
<key>CFBundleIconFile</key><string>icon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>家のWi-Fi内にある赤外線リモコンへ、エアコンの操作を送るために使います。</string>
<key>NSBluetoothAlwaysUsageDescription</key><string>SwitchBot温度計の気温と湿度を読み取って表示するために使います。</string>
<key>ACProjectDir</key><string>$PROJ</string>
</dict></plist>
P
plutil -lint $APP/Contents/Info.plist
# 作り直しても同じアプリと認識され、Bluetooth等の許可が引き継がれるように、識別条件をIDに固定する
codesign --force -s - -r='designated => identifier "local.washizu.aircon"' $APP && codesign --verify --strict $APP
mkdir -p ~/Applications
pkill -x Aircon || true
rm -rf ~/Applications/エアコン.app; cp -R $APP ~/Applications/
echo "インストールしました: ~/Applications/エアコン.app"
