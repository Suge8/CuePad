// 房间号是 Ed25519 公钥（32 字节的 base64url，不补等号）。门铃入房、通话登记与实时活动推送都用这把钥匙签名；
// 签名内容由各自协议构造（各带协议名），不能把一种声明换成另一种。
export const ROOM_PATTERN = "[A-Za-z0-9_-]{43}";
const SIGNATURE_PATTERN = "[A-Za-z0-9_-]{86}";

export async function verifySignature(room: string, message: string, signature: Uint8Array): Promise<boolean> {
  if (signature.byteLength !== 64) return false;
  try {
    const key = await crypto.subtle.importKey("raw", Buffer.from(room, "base64url"), { name: "Ed25519" }, false, ["verify"]);
    return await crypto.subtle.verify("Ed25519", key, signature, new TextEncoder().encode(message));
  } catch {
    return false;
  }
}

// 实时活动推送是无状态的 HTTP 请求，所以不发随机数，签的是时刻与请求体的摘要：
//   Authorization: CuePad <房间号>.<Unix 秒>.<对 "cuepad-relay-activity-v1\n<房间号>\n<Unix 秒>\n<请求体 SHA-256 的 base64url>" 的签名>
// 时刻与中转相差 ACTIVITY_WINDOW_S 以上的不收；窗口内原样重放只是把同一份内容再推一次，改不了内容。
const ACTIVITY_PROTOCOL = "cuepad-relay-activity-v1";
const ACTIVITY_WINDOW_S = 300;
const ACTIVITY_AUTHORIZATION = new RegExp(`^CuePad (${ROOM_PATTERN})\\.(\\d{1,12})\\.(${SIGNATURE_PATTERN})$`);

export type ActivityClaim = { room: string; at: number; signature: string };

export function activityClaim(header: string | null): ActivityClaim | undefined {
  const match = header?.match(ACTIVITY_AUTHORIZATION);
  return match ? { room: match[1], at: Number(match[2]), signature: match[3] } : undefined;
}

export async function verifyActivity(claim: ActivityClaim, body: Uint8Array): Promise<boolean> {
  if (Math.abs(Date.now() / 1000 - claim.at) > ACTIVITY_WINDOW_S) return false;
  const digest = Buffer.from(await crypto.subtle.digest("SHA-256", body)).toString("base64url");
  return verifySignature(claim.room, `${ACTIVITY_PROTOCOL}\n${claim.room}\n${claim.at}\n${digest}`, Buffer.from(claim.signature, "base64url"));
}
