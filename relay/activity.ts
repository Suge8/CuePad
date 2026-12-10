import { type APNs, type Push, type Result } from "./apns";
import { activityClaim, verifyActivity } from "./auth";

export const MAX_REQUEST_BYTES = 16 * 1024;
const MAX_PAYLOAD_BYTES = 4096;
const MAX_TOKEN_HEX_LENGTH = 1024;
const MAX_ACTIVITY_LIFETIME_S = 8 * 60 * 60;
const START_KEYS = ["attributes-type", "attributes", "alert", "input-push-token"];
// 一个房间（一个人的那几台设备）同时在途的推送：Mac 逐条发，几条就够；一个房间占满不挡别的房间。
const MAX_IN_FLIGHT_PER_ROOM = 4;
const BODY_TIMEOUT_MS = 5_000;
const inFlight = new Map<string, number>();

const object = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null && !Array.isArray(value);
const only = (value: Record<string, unknown>, keys: string[]) => Object.keys(value).every(key => keys.includes(key));
// 提醒的标题与正文：一句话，或按键在设备上取文案的 { "loc-key": … }
const shown = (value: unknown) => (typeof value === "string" && value.length > 0) || (object(value) && typeof value["loc-key"] === "string" && value["loc-key"].length > 0);
const seconds = (value: unknown): value is number => typeof value === "number" && Number.isSafeInteger(value) && value >= 0;

function parse(value: unknown, environment: string): Push | Result {
  if (!object(value) || !only(value, ["token", "environment", "priority", "expiration", "payload"])
    || typeof value.token !== "string" || !/^(?:[a-fA-F0-9]{2})+$/.test(value.token) || value.token.length > MAX_TOKEN_HEX_LENGTH
    || (value.environment !== "production" && value.environment !== "development")
    || (value.priority !== 5 && value.priority !== 10) || !seconds(value.expiration)
    || !object(value.payload) || !only(value.payload, ["aps"]) || !object(value.payload.aps)) return { status: 400, reason: "InvalidActivity" };
  const aps = value.payload.aps;
  // start 发给开岛令牌（push-to-start）：Apple 要求带活动类型、属性与提醒；其余两种发给某只活动自己的令牌，不许带这些。
  const starting = aps.event === "start";
  if (!only(aps, ["timestamp", "event", "content-state", "stale-date", "dismissal-date", ...(starting ? START_KEYS : [])])
    || !seconds(aps.timestamp) || value.expiration < aps.timestamp || value.expiration - aps.timestamp > MAX_ACTIVITY_LIFETIME_S
    || (aps.event !== "update" && aps.event !== "end" && !starting) || !object(aps["content-state"])
    || ("stale-date" in aps && !seconds(aps["stale-date"]))
    || ("dismissal-date" in aps && !seconds(aps["dismissal-date"]))
    || (starting && (typeof aps["attributes-type"] !== "string" || !/^[A-Za-z_][A-Za-z0-9_]{0,63}$/.test(aps["attributes-type"])
      || !object(aps.attributes) || !object(aps.alert) || !shown(aps.alert.title) || !shown(aps.alert.body)
      || ("input-push-token" in aps && aps["input-push-token"] !== 1)))) return { status: 400, reason: "InvalidActivity" };
  if (value.environment !== environment) return { status: 400, reason: "EnvironmentMismatch" };
  const body = JSON.stringify(value.payload);
  if (Buffer.byteLength(body) > MAX_PAYLOAD_BYTES) return { status: 413, reason: "PayloadTooLarge" };
  return { token: value.token.toLowerCase(), priority: value.priority, expiration: value.expiration, body };
}

function reply(result: Result): Response {
  const headers = { "cache-control": "no-store" };
  if (result.status === 204) return new Response(null, { status: 204, headers });
  const { status, ...body } = result;
  return Response.json(body, { status, headers });
}

export async function activity(req: Request, apns: APNs | undefined, secure: boolean): Promise<Response> {
  if (!secure) return reply({ status: 426, reason: "HTTPSRequired" });
  if (req.method !== "POST") return Response.json({ reason: "MethodNotAllowed" }, { status: 405, headers: { allow: "POST", "cache-control": "no-store" } });
  if (new URL(req.url).search) return reply({ status: 400, reason: "QueryNotAllowed" });
  if (!apns) return reply({ status: 503, reason: "ActivityUnavailable" });
  if (req.headers.get("content-type")?.split(";")[0].trim().toLowerCase() !== "application/json"
    || (req.headers.has("content-encoding") && req.headers.get("content-encoding") !== "identity")) return reply({ status: 415, reason: "JSONRequired" });
  if (Number(req.headers.get("content-length")) > MAX_REQUEST_BYTES) return reply({ status: 413, reason: "RequestTooLarge" });
  const claim = activityClaim(req.headers.get("authorization"));
  if (!claim) return reply({ status: 401, reason: "AuthorizationRequired" });
  // 头里的房间号是自称的：读完请求体、验过签名之前不占这个房间的名额，也不碰 APNs。
  const body = await readBody(req);
  if (!(body instanceof Uint8Array)) return reply(body);
  if (!await verifyActivity(claim, body)) return reply({ status: 401, reason: "BadSignature" });
  const busy = inFlight.get(claim.room) ?? 0;
  if (busy >= MAX_IN_FLIGHT_PER_ROOM) return reply({ status: 429, reason: "ActivityBusy" });
  inFlight.set(claim.room, busy + 1);
  try {
    return reply(await deliver(body, apns));
  } finally {
    const left = inFlight.get(claim.room)! - 1;
    if (left) inFlight.set(claim.room, left); else inFlight.delete(claim.room);
  }
}

// 请求体整个读完要在 BODY_TIMEOUT_MS 内：没验过签名的连接不能靠慢慢发一直挂着。
async function readBody(req: Request): Promise<Uint8Array | Result> {
  if (!req.body) return { status: 400, reason: "InvalidJSON" };
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  let late = false;
  const timer = setTimeout(() => {
    late = true;
    reader.cancel().catch(() => {});
  }, BODY_TIMEOUT_MS);
  try {
    for (;;) {
      const { done, value: chunk } = await reader.read();
      if (late) return { status: 408, reason: "RequestTimeout" };
      if (done) return Buffer.concat(chunks);
      size += chunk.length;
      if (size > MAX_REQUEST_BYTES) {
        await reader.cancel();
        return { status: 413, reason: "RequestTooLarge" };
      }
      chunks.push(chunk);
    }
  } catch {
    return late ? { status: 408, reason: "RequestTimeout" } : { status: 400, reason: "InvalidJSON" };
  } finally {
    clearTimeout(timer);
    reader.releaseLock();
  }
}

async function deliver(body: Uint8Array, apns: APNs): Promise<Result> {
  let value: unknown;
  try {
    value = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(body));
  } catch {
    return { status: 400, reason: "InvalidJSON" };
  }
  const push = parse(value, apns.environment);
  return "status" in push ? push : await apns.send(push);
}
