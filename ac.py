#!/usr/bin/env python3
"""ハイセンス HA-S25D-W をLAN内の赤外線リモコン(Tuya)経由で操作する。

運転:  ac.py heat [温度]     暖房 16-30 (0.5刻み)
       ac.py cool [温度]     冷房 16-30 (0.5刻み)
       ac.py auto [補正]     自動 -2〜+2 (1刻み)
       ac.py dry  [補正]     除湿 -2〜+2 (1刻み)
       ac.py blow            送風
       ac.py on / off        前回の設定で運転 / 停止
調整:  ac.py temp 22.5       温度 (自動・除湿では補正値)
       ac.py up / down       温度を1段階 上げる / 下げる
       ac.py fan 風量        auto quiet 1 2 3 4 powerful
       ac.py v on|off        上下スイング
       ac.py h on|off        左右スイング
まとめて: ac.py heat 22.5 fan quiet v on h off
確認:  ac.py state           最後に送った設定 (iPhone からの操作も含む)
       ac.py sync            iPhone と設定を合わせる
       ac.py status          リモコン本体との接続確認"""
import base64, fcntl, json, os, struct, sys, threading, time
from contextlib import contextmanager
from pathlib import Path

HERE = Path(__file__).resolve().parent
STATE = HERE / "state.json"
SYNC = HERE / "sync.json"  # 共有先の URL と合言葉。なければ共有しない
IR_CATEGORY = "wnykq"  # Tuya の「赤外線リモコン本体」を表す種別

# --- 信号の形式 (純正リモコンの記録から解読) ---
MODES = {"heat": 0, "auto": 1, "cool": 2, "dry": 3, "blow": 4}
MODE_KEYS = {"heat": 0x06, "cool": 0x06, "auto": 0x17, "dry": 0x00, "blow": 0x00}
FANS = {"auto": 0x7F, "quiet": 1, "1": 10, "2": 45, "3": 65, "4": 90, "powerful": 100}
KEYS = {"off": 0x01, "temp": 0x02, "fan": 0x11, "v": 0x07, "h": 0x08}
JA = {"heat": "暖房", "cool": "冷房", "auto": "自動", "dry": "除湿", "blow": "送風",
      "quiet": "しずか", "powerful": "パワフル"}
DEFAULT = {"power": False, "mode": "heat", "heat": 22.0, "cool": 26.0,
           "auto": 0, "dry": 0, "fan": "auto", "v": False, "h": False}

def build(st, key, clock=(14, 10)):
    """設定から23バイトの信号データを作る"""
    m, b = st["mode"], [0] * 23
    b[0:3] = [0x60, 0x38, 0x13]
    b[3] = MODES[m] << 1 | 1 if st["power"] else 0
    fan = st["fan"]
    if m == "dry":
        fan = "auto"                       # 除湿は風量変更不可
    elif m == "blow" and fan in ("auto", "powerful"):
        fan = "quiet"                      # 送風は自動・パワフル不可
    b[4] = FANS[fan]
    if m in ("heat", "cool"):
        b[6] = round((st[m] - 16) * 10)
    elif m == "blow":
        b[6] = 0x1E
    else:
        b[6] = 0x5A
        b[7] = st[m] if st[m] >= 0 else 4 | -st[m]  # 符号+大きさ (-2は推定)
    b[10], b[11] = clock                   # リモコンの時計
    b[16] = 0x00 if st["v"] else 0x08
    b[17] = 0x03 if st["h"] else 0x05
    b[19] = key
    for x in b[3:22]:
        b[22] ^= x
    return b

def encode(data):
    p = [8920, 4465]
    for byte in data:
        for n in range(8):
            p += [548, 1727 if byte >> n & 1 else 548]
    p += [548, 30000]
    return base64.b64encode(struct.pack(f"<{len(p)}H", *p)).decode()

# --- 通信 ---
def device(dev_id, ip, key):
    import tinytuya  # 読み込みが重いので、共有だけのときは使わない
    d = tinytuya.Device(dev_id, ip, key, version=3.3, persist=True)
    d.set_socketTimeout(3); d.set_socketRetryLimit(1)
    return d

def connect(ip=None):
    """接続して (device, ip) を返す。前回のIPで失敗したらLAN内を探す"""
    f = HERE / "devices.json"
    if not f.exists():
        sys.exit("devices.json がありません。先に get_key.py を実行してください。")
    dev_id, key = next(((d["id"], d["key"]) for d in json.loads(f.read_text())
                        if d["category"] == IR_CATEGORY and d["key"]), (None, None))
    if not key:
        sys.exit("リモコン本体の local key が見つかりません。")
    if ip:
        d = device(dev_id, ip, key); r = d.status()
        if not (isinstance(r, dict) and r.get("Error")):
            return d, ip
    import tinytuya
    found = tinytuya.find_device(dev_id)
    if not found or not found.get("ip"):
        sys.exit("LAN内にリモコン本体が見つかりません。電源とWi-Fiを確認してください。")
    d = device(dev_id, found["ip"], key); r = d.status()
    if isinstance(r, dict) and r.get("Error"):
        sys.exit(f"接続できません: {r['Error']} ({r.get('Err')})")
    return d, found["ip"]

def transmit(data, ip=None):
    d, ip = connect(ip)
    cmd = {"control": "send_ir", "type": 0, "head": "", "key1": "1" + encode(data)}
    d.set_socketTimeout(0.7)  # 受理の応答はすぐ届く。その後の追加応答は待たない
    r = d.set_value("201", json.dumps(cmd, separators=(",", ":")))
    if isinstance(r, dict) and r.get("Error"):
        sys.exit(f"送信エラー: {r['Error']} ({r.get('Err')})")
    return ip

# --- 設定の保存と、iPhone との共有 (共有先は ios/cloudflare/state.ts) ---
# state.json には設定のほか、ip、操作した時刻 at (ミリ秒)、機器 by、まだ共有できていない印 unsynced を入れる
def load():
    return json.loads(STATE.read_text()) if STATE.exists() else {}

def save(saved):
    tmp = STATE.with_suffix(".tmp")
    tmp.write_text(json.dumps(saved, ensure_ascii=False, indent=2))
    os.replace(tmp, STATE)  # 途中まで書いたものを Mac アプリに読ませない

@contextmanager
def lock():
    with open(HERE / "state.lock", "w") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        yield

def settings(saved):
    return {k: saved.get(k, v) for k, v in DEFAULT.items()}

def exchange(record, timeout):
    """record があれば送り、共有されている設定を返す。つながらなければ OSError"""
    from urllib.request import Request, urlopen
    conf, result = json.loads(SYNC.read_text()), []
    def work():
        try:
            q = Request(conf["url"] + "/state", json.dumps(record).encode() if record else None,
                        {"Authorization": "Bearer " + conf["token"], "User-Agent": "smarthome-sync"},
                        method="PUT" if record else "GET")
            with urlopen(q, timeout=timeout) as r:
                result.append(json.load(r))
        except Exception as e:
            result.append(e)
    # urlopen の timeout は名前解決などを含まないので、全体の時間はここで区切る
    t = threading.Thread(target=work, daemon=True); t.start(); t.join(timeout)
    r = result[0] if result else TimeoutError("時間切れ")
    if isinstance(r, Exception):
        raise OSError(str(r)) from r
    return r

def synced(saved, timeout):
    """未共有の操作があれば送り、共有されている設定に合わせたものを返す"""
    record = {"state": settings(saved), "at": saved["at"], "by": saved["by"]} if saved.get("unsynced") else None
    r = exchange(record, timeout)
    if not r:
        return saved
    return {**saved, **r["state"], "at": r["at"], "by": r["by"], "unsynced": False}

def sync():
    """通信中に操作されたら、そちらを優先して何も書かない"""
    before = load()
    after = synced(before, 5)
    if after != before:
        with lock():
            if load() == before:
                save(after)

def operate(args):
    with lock():  # アプリとターミナルから同時に操作しても1つずつ
        saved = load()
        if SYNC.exists():
            try:
                saved = synced(saved, 1); save(saved)
            except OSError:
                pass  # つながらなくても手元の設定で操作できる
        st, key = apply(settings(saved), args)
        ip = transmit(build(st, key), saved.get("ip"))
        at = max(int(time.time() * 1000), saved.get("at", 0) + 1)
        saved = {**st, "ip": ip, "at": at, "by": "mac", "unsynced": SYNC.exists()}
        save(saved)
        if SYNC.exists():
            try:
                save(synced(saved, 1))
            except OSError:
                pass  # unsynced のまま残り、次の sync で送る
        return st

def origin(saved):
    if not saved.get("at"):
        return ""
    t = time.localtime(saved["at"] / 1000)
    when = time.strftime("%H:%M" if t[:3] == time.localtime()[:3] else "%m/%d %H:%M", t)
    return f" ({'iPhone' if saved['by'] == 'iphone' else 'Mac'}から {when}{'・未同期' if saved.get('unsynced') else ''})"

# --- コマンド解釈 ---
def set_temp(st, text):
    m = st["mode"]
    if m == "blow":
        sys.exit("送風では温度を変えられません")
    try:
        t = float(text)
    except ValueError:
        sys.exit(f"温度が読み取れません: {text}")
    if m in ("heat", "cool"):
        if not 16 <= t <= 30 or t * 2 != int(t * 2):
            sys.exit("温度は16〜30、0.5刻みで指定してください")
        st[m] = t
    else:
        if not -2 <= t <= 2 or t != int(t):
            sys.exit("自動・除湿の補正は -2〜+2 の整数で指定してください")
        st[m] = int(t)

def number(s):
    return s.lstrip("+-").replace(".", "", 1).isdigit()

def apply(old, args):
    """引数を反映した新しい設定と、送信するボタン種別を返す"""
    st, a, changed = dict(old), list(args), []
    while a:
        w = a.pop(0)
        if w in MODES:
            st.update(mode=w, power=True); changed.append("mode")
            if a and number(a[0]):
                set_temp(st, a.pop(0))
        elif w in ("on", "off"):
            st["power"] = w == "on"; changed.append("mode" if w == "on" else "off")
        elif w in ("up", "down"):
            step = 0.5 if st["mode"] in ("heat", "cool") else 1
            set_temp(st, str(st.get(st["mode"], 0) + (step if w == "up" else -step)))
            changed.append("temp")
        elif w in ("temp", "fan", "v", "h"):
            if not a:
                sys.exit(f"{w} の値を指定してください")
            v = a.pop(0)
            if w == "temp":
                set_temp(st, v)
            elif w == "fan":
                if v not in FANS:
                    sys.exit("風量は " + " ".join(FANS) + " から選んでください")
                if st["mode"] == "dry" or st["mode"] == "blow" and v in ("auto", "powerful"):
                    sys.exit(f"{JA[st['mode']]}では、その風量にできません")
                st["fan"] = v
            else:
                if v not in ("on", "off"):
                    sys.exit(f"{w} は on か off で指定してください")
                st[w] = v == "on"
            changed.append(w)
        else:
            sys.exit(f"不明な指定です: {w}\n\n{__doc__}")
    if "off" in changed and len(changed) > 1:
        sys.exit("off は単独で指定してください")
    if not st["power"] and changed != ["off"]:
        sys.exit("停止中です。先に heat / cool / on などで運転してください")
    key = KEYS[changed[0]] if len(changed) == 1 and changed[0] in KEYS else MODE_KEYS[st["mode"]]
    return st, key

def describe(st):
    if not st["power"]:
        return "停止"
    m, fan = st["mode"], st["fan"]
    if m == "dry":
        fan = "auto"
    elif m == "blow" and fan in ("auto", "powerful"):
        fan = "quiet"
    temp = f" {st[m]:g}度" if m in ("heat", "cool") else "" if m == "blow" else f" 補正{st[m]:+d}"
    return (f"{JA[m]}{temp} / 風量 {JA.get(fan, fan)}"
            f" / 上下 {'スイング' if st['v'] else '停止'} / 左右 {'スイング' if st['h'] else '停止'}")

def main():
    a = sys.argv[1:]
    if not a or a[0] in ("-h", "--help", "help"):
        print(__doc__)
    elif a in (["state"], ["sync"]):
        error = None
        if SYNC.exists():
            try:
                sync()
            except OSError as e:
                error = f"未同期: 共有先につながりません ({e})"
        elif a == ["sync"]:
            sys.exit("sync.json がありません。先に setup_sync.py を実行してください。")
        saved = load()
        print(describe(settings(saved)) + origin(saved))
        if error:
            sys.exit(error)
    elif a == ["status"]:
        print("接続OK:", connect(load().get("ip"))[1])
    else:
        print("送信しました:", describe(operate(a)))

if __name__ == "__main__":
    main()
