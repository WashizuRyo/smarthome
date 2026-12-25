// Mac と iPhone で共有するエアコンの設定。操作した時刻が新しい方を、設定全体として採用する

const degrees = (x) => typeof x === "number" && Number.isInteger(x * 2) && x >= 16 && x <= 30;
const offset = (x) => Number.isInteger(x) && Math.abs(x) <= 2;
const flag = (x) => typeof x === "boolean";
const FIELDS = {
  power: flag, v: flag, h: flag, heat: degrees, cool: degrees, auto: offset, dry: offset,
  mode: (x) => ["heat", "cool", "auto", "dry", "blow"].includes(x),
  fan: (x) => ["auto", "quiet", "1", "2", "3", "4", "powerful"].includes(x),
};

/** 正しい形なら必要な項目だけを取り出し、おかしければ null */
export function parseRecord(text, now) {
  let r;
  try { r = JSON.parse(text); } catch { return null; }
  if (!r?.state || !Number.isSafeInteger(r.at) || r.at <= 0 || !["mac", "iphone"].includes(r.by)) return null;
  const state = {};
  for (const [name, valid] of Object.entries(FIELDS)) {
    if (!valid(r.state[name])) return null;
    state[name] = r.state[name];
  }
  // 時計が進んだ機器の設定が、ずっと最新扱いにならないようにする
  return { state, at: Math.min(r.at, now), by: r.by };
}

async function authorized(request, token) {
  if (!token) return false;
  const digest = async (s) => new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s)));
  const [a, b] = await Promise.all([digest(request.headers.get("Authorization") ?? ""), digest(`Bearer ${token}`)]);
  return a.reduce((diff, x, i) => diff | (x ^ b[i]), 0) === 0;
}

/** GET: 今の設定 (まだなければ null)。PUT: 保存を試み、採用された方を返す */
export async function handleState(request, env) {
  if (!(await authorized(request, env.SYNC_TOKEN))) return new Response("Unauthorized", { status: 401 });
  if (!["GET", "PUT"].includes(request.method)) return new Response("Method Not Allowed", { status: 405 });
  return env.STATE.get(env.STATE.idFromName("aircon")).fetch(request);
}

export class SharedState {
  constructor(ctx) { this.storage = ctx.storage; }

  async fetch(request) {
    let record = null;
    if (request.method === "PUT") {
      record = parseRecord(await request.text(), Date.now());
      if (!record) return new Response("Bad Request", { status: 400 });
    }
    let current = (await this.storage.get("record")) ?? null;
    if (record && (!current || record.at > current.at)) {
      await this.storage.put("record", record);
      current = record;
    }
    return Response.json(current, { headers: { "Cache-Control": "no-store" } });
  }
}
