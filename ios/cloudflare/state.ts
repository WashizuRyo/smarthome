// Mac と iPhone で共有するエアコンの設定。操作した時刻が新しい方を、設定全体として採用する

export interface ACState {
  power: boolean; v: boolean; h: boolean;
  heat: number; cool: number; auto: number; dry: number;
  mode: "heat" | "cool" | "auto" | "dry" | "blow";
  fan: "auto" | "quiet" | "1" | "2" | "3" | "4" | "powerful";
}
/** at は操作した時刻 (ミリ秒) */
export interface SharedRecord { state: ACState; at: number; by: "mac" | "iphone" }

export interface Env {
  ASSETS: Fetcher;
  STATE: DurableObjectNamespace;
  SYNC_TOKEN?: string; // setup_sync.py を実行するまではない
}

const degrees = (x: unknown) => typeof x === "number" && Number.isInteger(x * 2) && x >= 16 && x <= 30;
const offset = (x: unknown) => typeof x === "number" && Number.isInteger(x) && Math.abs(x) <= 2;
const flag = (x: unknown) => typeof x === "boolean";
const FIELDS: Record<keyof ACState, (x: unknown) => boolean> = {
  power: flag, v: flag, h: flag, heat: degrees, cool: degrees, auto: offset, dry: offset,
  mode: (x) => typeof x === "string" && ["heat", "cool", "auto", "dry", "blow"].includes(x),
  fan: (x) => typeof x === "string" && ["auto", "quiet", "1", "2", "3", "4", "powerful"].includes(x),
};

/** 正しい形なら必要な項目だけを取り出し、おかしければ null */
export function parseRecord(text: string, now: number): SharedRecord | null {
  let r: any; // 中身は下で1つずつ確かめる
  try { r = JSON.parse(text); } catch { return null; }
  if (!r?.state || !Number.isSafeInteger(r.at) || r.at <= 0 || !["mac", "iphone"].includes(r.by)) return null;
  const state: Record<string, unknown> = {};
  for (const [name, valid] of Object.entries(FIELDS)) {
    if (!valid(r.state[name])) return null;
    state[name] = r.state[name];
  }
  // 時計が進んだ機器の設定が、ずっと最新扱いにならないようにする
  return { state: state as unknown as ACState, at: Math.min(r.at, now), by: r.by };
}

async function authorized(request: Request, token: string | undefined): Promise<boolean> {
  if (!token) return false;
  const digest = async (s: string) => new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s)));
  const [a, b] = await Promise.all([digest(request.headers.get("Authorization") ?? ""), digest(`Bearer ${token}`)]);
  return a.reduce((diff, x, i) => diff | (x ^ b[i]), 0) === 0;
}

/** GET: 今の設定 (まだなければ null)。PUT: 保存を試み、採用された方を返す */
export async function handleState(request: Request, env: Env): Promise<Response> {
  if (!(await authorized(request, env.SYNC_TOKEN))) return new Response("Unauthorized", { status: 401 });
  if (!["GET", "PUT"].includes(request.method)) return new Response("Method Not Allowed", { status: 405 });
  return env.STATE.get(env.STATE.idFromName("aircon")).fetch(request);
}

export class SharedState {
  private storage: DurableObjectStorage;

  constructor(ctx: DurableObjectState) { this.storage = ctx.storage; }

  async fetch(request: Request): Promise<Response> {
    let record: SharedRecord | null = null;
    if (request.method === "PUT") {
      record = parseRecord(await request.text(), Date.now());
      if (!record) return new Response("Bad Request", { status: 400 });
    }
    let current = (await this.storage.get<SharedRecord>("record")) ?? null;
    if (record && (!current || record.at > current.at)) {
      await this.storage.put("record", record);
      current = record;
    }
    return Response.json(current, { headers: { "Cache-Control": "no-store" } });
  }
}
