"""設定の共有を、偽の共有先と偽の送信で確かめる (通信も赤外線の送信もしない)。"""
import json, tempfile
from pathlib import Path
import ac

ac.HERE = Path(tempfile.mkdtemp())
ac.STATE, ac.SYNC = ac.HERE / "state.json", ac.HERE / "sync.json"
ac.transmit = lambda data, ip=None: sent.append(data) or "ip"
sent, shared, online = [], None, True

def exchange(record, timeout):
    global shared
    if not online:
        raise OSError("offline")
    if record and (not shared or record["at"] > shared["at"]):
        shared = json.loads(json.dumps(record))
    return shared
real, ac.exchange = ac.exchange, exchange

def iphone(at, **k):
    global shared
    shared = {"state": {**ac.settings(ac.load()), **k}, "at": at, "by": "iphone"}

# 共有の設定がなければ今までどおり
ac.operate(["heat", "22"])
assert shared is None and not ac.load()["unsynced"]

# 相手が変えた温度を、風量だけの操作で戻さない
ac.SYNC.write_text("{}")
ac.operate(["heat", "22"])
assert shared["by"] == "mac" and shared["state"]["heat"] == 22
iphone(shared["at"] + 1, heat=23)
ac.operate(["fan", "quiet"])
assert sent[-1][6] == 70 and shared["state"]["heat"] == 23 and shared["state"]["fan"] == "quiet"

# 温度は最新の値から上げる。相手の時計が進んでいても、あとの操作が勝つ
iphone(shared["at"] + 10**7, heat=25)
ac.operate(["up"])
assert shared["by"] == "mac" and shared["state"]["heat"] == 25.5

# 停止中で操作できなくても、相手の設定は取り込む
iphone(shared["at"] + 1, power=False)
try:
    ac.operate(["up"]); assert False
except SystemExit:
    assert ac.load()["power"] is False and ac.load()["by"] == "iphone"

# つながらない間も操作でき、復旧したら送る。相手の方が新しければ相手に合わせる
online = False
ac.operate(["cool", "27"])
assert ac.load()["unsynced"] and shared["by"] == "iphone"
online = True
ac.sync()
assert shared["state"]["cool"] == 27 and not ac.load()["unsynced"] and ac.load()["ip"] == "ip"
online = False
ac.operate(["cool", "28"])
online = True
iphone(ac.load()["at"] + 1, cool=20)
ac.sync()
assert ac.load()["cool"] == 20 and ac.load()["by"] == "iphone" and not ac.load()["unsynced"]

# 確認の通信中に操作されたら、古い結果で上書きしない
def slow(record, timeout):
    ac.exchange = exchange
    old = shared
    ac.operate(["heat", "19"])
    return old
ac.exchange = slow
ac.sync()
assert ac.load()["heat"] == 19 and ac.load()["by"] == "mac"

# 本物の通信処理は、つながらないと OSError になる
ac.SYNC.write_text(json.dumps({"url": "http://127.0.0.1:1", "token": "x"}))
try:
    real(None, 1); assert False
except OSError:
    pass
print("設定の共有: すべてOK")
