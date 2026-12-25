"""Mac と iPhone で設定を共有する準備をする。最初の値は Mac の今の設定になる。
使い方: .venv/bin/python setup_sync.py https://aircon.<Cloudflareのサブドメイン>.workers.dev
先に iPhone アプリの公開 (ios/build.sh --deploy) と npx wrangler login を済ませておくこと。"""
import json, os, secrets, subprocess, sys, time
import ac

def main():
    if len(sys.argv) != 2 or not sys.argv[1].startswith("https://"):
        sys.exit(__doc__)
    url = sys.argv[1].rstrip("/")
    if ac.SYNC.exists():  # やり直しても、iPhone に渡した合言葉はそのまま使う
        token = json.loads(ac.SYNC.read_text())["token"]
    else:
        token = secrets.token_urlsafe(32)
        with ac.lock():
            saved = ac.load()
            ac.save({**saved, **ac.settings(saved), "at": saved.get("at") or int(time.time() * 1000),
                     "by": saved.get("by", "mac"), "unsynced": True})
    with open(os.open(ac.SYNC, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
        json.dump({"url": url, "token": token}, f)
    subprocess.run(["npx", "--yes", "wrangler@4.136.3", "secret", "put", "SYNC_TOKEN"],
                   input=token, text=True, check=True, cwd=ac.HERE / "ios")
    for wait in (2, 3, 5, 10, 0):  # 合言葉が行き渡るまで少しかかる
        try:
            ac.sync()
            break
        except OSError as e:
            if not wait:
                sys.exit(f"共有先につながりません: {e}")
            time.sleep(wait)
    print("共有を始めました:", ac.describe(ac.settings(ac.load())))
    print("続けて show_ios_qr.py を実行し、iPhone で QR コードを読み直してください。")

if __name__ == "__main__":
    main()
