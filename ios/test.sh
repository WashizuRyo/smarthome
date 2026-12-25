#!/bin/zsh
# 信号と通信の部分だけを Mac 用にビルドして照合する (Xcode 不要)
# --live [鍵のあるフォルダ]: 本物のリモコン本体との接続も確かめる (赤外線は出さない)
set -e
HERE=${0:A:h}; OUT=$(mktemp -d); trap "rm -rf $OUT" EXIT
swiftc -swift-version 5 -o $OUT/test $HERE/Aircon/IR.swift $HERE/Aircon/Tuya.swift $HERE/Aircon/Sync.swift $HERE/Aircon/Meter.swift $HERE/Aircon/Remote.swift $HERE/Tests/main.swift
$OUT/test ${HERE:h}
if (( $+commands[node] )); then node --test $HERE/cloudflare/*.test.ts; else echo "Node.js がないため、共有先の確認を省きました"; fi
if [[ $1 == --live ]]; then $OUT/test ${2:-${HERE:h}} --live; fi
