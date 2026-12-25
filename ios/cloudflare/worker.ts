import { handleState, type Env } from "./state.ts";
export { SharedState } from "./state.ts";

interface Release { version: string; date: string; localizedDescription: string; size: number }

// SideStore の配布ソースと、設定の共有 (/state)。site/ は build.sh が作る
export default {
  async fetch(request, env): Promise<Response> {
    const url = new URL(request.url);
    if (url.pathname === "/state") return handleState(request, env);
    if (url.pathname === "/release.json") return new Response("Not Found", { status: 404 });
    if (url.pathname !== "/apps.json") return env.ASSETS.fetch(request);

    const response = await env.ASSETS.fetch(new URL("/release.json", url));
    if (!response.ok) {
      console.error(`Release metadata returned ${response.status}`);
      return Response.json({ error: "SideStore source is temporarily unavailable" }, { status: 503 });
    }
    return Response.json(createSource(url.origin, await response.json<Release>()), {
      headers: { "Cache-Control": "no-store" },
    });
  },
} satisfies ExportedHandler<Env>;

function createSource(origin: string, release: Release) {
  return {
    name: "SmartHome",
    identifier: "local.washizu.aircon.source",
    sourceURL: `${origin}/apps.json`,
    apps: [
      {
        name: "SmartHome",
        bundleIdentifier: "local.washizu.aircon.ios",
        developerName: "WashizuRyo",
        subtitle: "家のWi-Fiからエアコンを操作",
        localizedDescription:
          "Tuyaの赤外線リモコンを使い、家のWi-Fiの中だけでハイセンスのエアコンを操作するアプリです。使うにはリモコン本体の鍵が必要です。",
        iconURL: `${origin}/icon.png`,
        permissions: [
          {
            type: "network",
            usageDescription: "家のWi-Fi内にある赤外線リモコンへ、エアコンの操作を送ります。",
          },
          {
            type: "bluetooth",
            usageDescription: "SwitchBot温湿度計の室温と湿度を読み取って表示します。",
          },
        ],
        versions: [
          {
            ...release,
            downloadURL: `${origin}/Aircon-${encodeURIComponent(release.version)}.ipa`,
            minOSVersion: "17.0",
          },
        ],
      },
    ],
  };
}
