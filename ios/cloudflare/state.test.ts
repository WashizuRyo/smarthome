import assert from "node:assert/strict";
import { test } from "node:test";
import { SharedState, handleState, type Env } from "./state.ts";

const STATE = { power: true, mode: "heat", heat: 23, cool: 26, auto: 0, dry: -1, fan: "auto", v: false, h: false };
function setup(token = "secret") {
  const map = new Map<string, unknown>();
  const object = new SharedState({ storage: { get: async (k: string) => map.get(k), put: async (k: string, v: unknown) => void map.set(k, v) } } as unknown as DurableObjectState);
  const env = { SYNC_TOKEN: token, STATE: { idFromName: (n: string) => n, get: () => object } } as unknown as Env;
  return (method: string, body?: unknown, auth = "Bearer secret") =>
    handleState(new Request("https://x/state", { method, headers: { Authorization: auth }, body: body ? JSON.stringify(body) : undefined }), env);
}

test("合言葉がなければ読み書きできない", async () => {
  assert.equal((await setup()("GET", null, "Bearer wrong")).status, 401);
  assert.equal((await setup(undefined)("GET", null, "")).status, 401);
  assert.equal((await setup("")("GET", null, "Bearer ")).status, 401);
});
test("新しい操作だけを採用し、採用した方を返す", async () => {
  const call = setup();
  assert.equal(await (await call("GET")).json(), null);
  const first = { state: STATE, at: 200, by: "mac" };
  assert.deepEqual(await (await call("PUT", first)).json(), first);
  assert.deepEqual(await (await call("PUT", { state: { ...STATE, heat: 20 }, at: 100, by: "iphone" })).json(), first);
  const newer = { state: { ...STATE, heat: 24.5 }, at: 300, by: "iphone" };
  await call("PUT", newer);
  assert.deepEqual(await (await call("GET")).json(), newer);
});
test("未来の時刻は今に直す", async () => {
  const r = await (await setup()("PUT", { state: STATE, at: Date.now() + 1e9, by: "mac" })).json() as { at: number };
  assert.ok(r.at <= Date.now());
});
test("おかしな設定は保存しない", async () => {
  const call = setup();
  for (const bad of [{ heat: 31 }, { heat: 22.3 }, { heat: "22" }, { auto: 3 }, { mode: "x" }, { fan: 1 }, { power: 1 }, { v: null }])
    assert.equal((await call("PUT", { state: { ...STATE, ...bad }, at: 1, by: "mac" })).status, 400, JSON.stringify(bad));
  assert.equal((await call("PUT", { state: STATE, at: 1, by: "other" })).status, 400);
  assert.equal((await call("DELETE")).status, 405);
  assert.equal(await (await call("GET")).json(), null);
});
