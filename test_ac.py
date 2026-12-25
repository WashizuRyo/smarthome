"""純正リモコンの記録(samples.json)を、設定から作った信号で再現できるか照合する。"""
import json, ac
from pathlib import Path
from tinytuya.Contrib import IRRemoteControlDevice as I
S = json.loads((Path(__file__).parent / "samples.json").read_text())
def st(**k): return {**ac.DEFAULT, "power": True, "heat": 22.5, **k}
K = ac.KEYS
exp = {
 "heat": [(st(heat=22.0), 6)], "temp": [(st(), K["temp"])],
 "fan": [(st(fan=f), K["fan"]) for f in ("quiet", "1", "2", "3", "4", "powerful", "auto")],
 "vertical": [(st(v=x), K["v"]) for x in (True, False)],
 "horizontal": [(st(h=x), K["h"]) for x in (True, False)],
 "auto": [(st(mode="auto"), 0x17)], "auto_temp": [(st(mode="auto", auto=n), 2) for n in (1, 2)],
 "dry": [(st(mode="dry", dry=-1), 0)], "dry_temp": [(st(mode="dry", dry=n), 2) for n in (0, 1)],
 "blow": [(st(mode="blow"), 0)], "cool": [(st(mode="cool", fan="quiet"), 6)],
 "heat_end": [(st(), 6)], "stop": [(st(power=False), K["off"])]}
n = 0
assert exp.keys() == S.keys()
for name, items in exp.items():
    assert len(items) == len(S[name]), name
    for (s, key), rec in zip(items, S[name]):
        want = list(bytes.fromhex(rec["hex"]))
        got = ac.build(s, key, clock=(want[10], want[11]))
        assert got == want, (name, bytes(got).hex(" "), rec["hex"])
        p = I.base64_to_pulses(ac.encode(got))
        bits = [int(x > 1000) for x in p[3:-1:2]]
        assert [sum(b << i for i, b in enumerate(bits[j:j+8])) for j in range(0, 184, 8)] == want
        assert len(p) == 372
        n += 1
print(f"{n}個の信号がすべて一致")
