import { DurableObject } from "cloudflare:workers";

// Read-only relay for the MetroDesk app. It holds the WMATA key and shares one upstream answer among all users,
// so the request count stays flat however many people run the app.
// Path -> seconds an answer may be reused.
const FEEDS = {
  "StationPrediction.svc/json/GetPrediction/All": 20,
  "TrainPositions/TrainPositions": 20,
  "gtfs/rail-gtfsrt-vehiclepositions.pb": 20,
  "gtfs/rail-gtfsrt-tripupdates.pb": 30,
  "Bus.svc/json/jBusPositions": 30,
  "gtfs/bus-gtfsrt-vehiclepositions.pb": 30,
  "Incidents.svc/json/Incidents": 60,
  "Incidents.svc/json/BusIncidents": 60,
  "Incidents.svc/json/ElevatorIncidents": 600,
};
const DAILY = {
  "Bus.svc/json/jStops": 86400,
  "TrainPositions/StandardRoutes": 86400,
  "TrainPositions/TrackCircuits": 86400,
  "gtfs/rail-gtfs-static.zip": 21600,
  "gtfs/bus-gtfs-static.zip": 21600,
};
const JSON_QUERY = new Set(["TrainPositions/TrainPositions", "TrainPositions/StandardRoutes", "TrainPositions/TrackCircuits"]);
const PREDICTIONS = "NextBusService.svc/json/jPredictions";
const PER_DAY = 45000, PER_DAY_STOPS = 20000; // WMATA's default tier allows 50,000

const upstream = (path, env) =>
  fetch((env.UPSTREAM ?? "https://api.wmata.com/") + path, { headers: { api_key: env.WMATA_KEY }, redirect: "manual" });
const log = (path, e) => console.error("upstream", path.split("?")[0], String(e)); // never the key
const fail = (status, retry) => new Response(null, { status, headers: retry ? { "Retry-After": String(retry) } : {} });

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url), path = url.pathname.slice(1);
    if (request.method !== "GET") return fail(405);
    if (path === "") return new Response("MetroDesk relay. Transit data provided by WMATA. Not affiliated with WMATA.");
    // Only known paths and parameters go upstream; anything else a caller sends is dropped.
    let target = path + (JSON_QUERY.has(path) ? "?contentType=json" : ""), ttl = FEEDS[path] ?? DAILY[path];
    if (path === PREDICTIONS) {
      const stop = url.searchParams.get("StopID") ?? "";
      if (!/^\d{7}$/.test(stop)) return fail(400);
      target += "?StopID=" + stop;
      ttl = 30;
    }
    if (!ttl) return fail(404);

    const cache = caches.default, id = new Request("https://cache.metrodesk/" + target);
    let res = await cache.match(id);
    if (!res) {
      if (path in DAILY) {
        // Large files stream straight through instead of being held in memory.
        const allowed = await env.RELAY.getByName("main").spend(false);
        if (!allowed) return fail(429, 600);
        try { res = await upstream(target, env); } catch (e) { log(target, e); return fail(502); }
        if (!res.ok) return fail(res.status === 429 || res.status === 403 ? 429 : 502, 60);
        const headers = { "Cache-Control": `public, max-age=${ttl}` };
        for (const h of ["Content-Type", "Content-Length", "ETag"]) if (res.headers.get(h)) headers[h] = res.headers.get(h);
        res = new Response(res.body, { headers });
      } else {
        res = await env.RELAY.getByName("main").get(target, ttl);
        if (!res.ok) return res;
      }
      ctx.waitUntil(cache.put(id, res.clone()));
    }
    const etag = res.headers.get("ETag");
    if (etag && request.headers.get("If-None-Match") === etag) return new Response(null, { status: 304, headers: { ETag: etag } });
    return res;
  },
};

// One instance worldwide, so simultaneous requests share a single upstream call and the daily total is exact.
export class Relay extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.memory = new Map();
    this.pending = new Map();
    this.used = ctx.storage.kv.get("used") ?? { day: "", all: 0, stops: 0 };
  }
  spend(isStop) {
    const day = new Date().toLocaleDateString("en-CA", { timeZone: "America/New_York" });
    if (this.used.day !== day) this.used = { day, all: 0, stops: 0 };
    if (this.used.all >= PER_DAY || (isStop && this.used.stops >= PER_DAY_STOPS)) return false;
    this.used.all++;
    if (isStop) this.used.stops++;
    this.ctx.storage.kv.put("used", this.used);
    return true;
  }
  async get(target, ttl) {
    const now = Date.now();
    for (const [k, v] of this.memory) if (v.until <= now) this.memory.delete(k);
    let hit = this.memory.get(target);
    if (!hit) {
      if (!this.pending.has(target)) {
        this.pending.set(target, this.load(target, ttl).finally(() => this.pending.delete(target)));
      }
      hit = await this.pending.get(target);
    }
    if (hit.status) return fail(hit.status, 30);
    const age = Math.max(1, Math.ceil((hit.until - Date.now()) / 1000));
    return new Response(hit.body, { headers: { "Content-Type": hit.type, "Cache-Control": `public, max-age=${age}` } });
  }
  async load(target, ttl) {
    const entry = await this.ask(target, ttl);
    // Failures are remembered briefly too, so an outage isn't hammered by every waiting app.
    entry.until ??= Date.now() + 10_000;
    this.memory.set(target, entry);
    return entry;
  }
  async ask(target, ttl) {
    if (!this.spend(target.startsWith(PREDICTIONS))) return { status: 429 };
    let res;
    try { res = await upstream(target, this.env); } catch (e) { log(target, e); return { status: 502 }; }
    if (!res.ok) return { status: res.status === 429 || res.status === 403 ? 429 : 502 };
    return { body: await res.arrayBuffer(), type: res.headers.get("Content-Type") ?? "application/octet-stream", until: Date.now() + ttl * 1000 };
  }
}
