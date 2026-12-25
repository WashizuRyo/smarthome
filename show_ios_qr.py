"""iPhoneアプリに鍵を渡すQRコードをターミナルに表示する (ファイルには残さない)。
使い方: .venv/bin/python show_ios_qr.py
QRコードには鍵が入っているので、画面を人に見せたり撮影したりしないこと。"""
import json, sys
from pathlib import Path
from urllib.parse import quote, urlencode
import qrcode

HERE = Path(__file__).resolve().parent

def link(devices, state, sync, config):
    d = next((d for d in devices if d["category"] == "wnykq" and d["key"]), None)
    if not d:
        sys.exit("リモコン本体の local key が見つかりません。")
    items = {"id": d["id"], "key": d["key"], "host": state.get("ip") or ""}
    if config.get("meter_mac"):  # Mac と同じ温湿度計を使う
        items["meter"] = config["meter_mac"]
    if sync:
        items |= {"sync": sync["url"], "token": sync["token"]}
    return "aircon://setup?" + urlencode(items, quote_via=quote)

def main():
    f = HERE / "devices.json"
    def read(name):
        return json.loads((HERE / name).read_text()) if (HERE / name).exists() else {}
    if not f.exists():
        sys.exit("devices.json がありません。先に get_key.py を実行してください。")
    q = qrcode.QRCode(border=2)
    q.add_data(link(json.loads(f.read_text()), read("state.json"), read("sync.json"), read("config.json")))
    q.print_ascii(invert=True)
    print("iPhoneのカメラで読み取り、SmartHomeアプリで開いてください。終わったらこの画面を消してください。")

if __name__ == "__main__":
    main()
