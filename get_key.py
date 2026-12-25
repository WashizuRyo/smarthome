"""アプリのQRログインで local key を取得し devices.json に保存する。
使い方: .venv/bin/python get_key.py <ユーザーコード>"""
import json, os, subprocess, sys, time
from pathlib import Path
import qrcode
from tuya_sharing import LoginControl, Manager

# Home Assistant 公式 Tuya 連携が使う公開クライアントID
CLIENT_ID, SCHEMA = "HA_3y9q4ak7g4ephrvke", "haauthorize"
HERE = Path(__file__).resolve().parent

def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    user_code = sys.argv[1].strip()
    login = LoginControl()
    png = HERE / "login_qr.png"
    info = None
    try:
        for _ in range(6):  # 2.5分ごとにQRを更新、最大15分
            r = login.qr_code(CLIENT_ID, SCHEMA, user_code)
            if not r.get("success"):
                sys.exit(f"QR発行に失敗: {r.get('code')} {r.get('msg')}")
            token = r["result"]["qrcode"]
            qrcode.make("tuyaSmart--qrLogin?token=" + token).save(png)
            subprocess.run(["open", str(png)])
            print("QRを表示しました。Tuyaアプリで読み取って承認してください", flush=True)
            end = time.time() + 150
            while time.time() < end and info is None:
                ok, res = login.login_result(token, CLIENT_ID, user_code)
                if ok:
                    info = res
                else:
                    time.sleep(2)
            if info:
                break
        else:
            sys.exit("時間切れです。もう一度実行してください。")
    finally:
        png.unlink(missing_ok=True)
    keys = ("t", "uid", "expire_time", "access_token", "refresh_token")
    m = Manager(CLIENT_ID, user_code, info["terminal_id"], info["endpoint"],
                {k: info[k] for k in keys})
    m.update_device_cache()
    out = [{"id": d.id, "name": d.name, "category": d.category,
            "product_id": d.product_id, "key": d.local_key}
           for d in m.device_map.values()]
    fd = os.open(HERE / "devices.json", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(out, f, ensure_ascii=False, indent=2)
    for d in out:
        print(d["name"], d["category"], d["id"], "key:", "取得OK" if d["key"] else "なし")

main()
