// The S3-compatible file store (Garage) that holds the audio. Convex reaches it at S3_ENDPOINT inside
// Docker; the app and the browser at S3_PUBLIC_ENDPOINT, through links signed for that host.
import { AwsClient } from "aws4fetch";
import { fail } from "./lib";

function config() {
  const e = process.env;
  const c = {
    endpoint: e.S3_ENDPOINT,
    publicEndpoint: e.S3_PUBLIC_ENDPOINT,
    bucket: e.S3_BUCKET,
    region: e.S3_REGION,
    accessKeyId: e.S3_ACCESS_KEY_ID,
    secretAccessKey: e.S3_SECRET_ACCESS_KEY,
  };
  for (const [k, v] of Object.entries(c)) if (!v) fail(503, "store_missing", `the file store is not configured (${k})`);
  return c as { [K in keyof typeof c]: string };
}

const client = (c: ReturnType<typeof config>) =>
  new AwsClient({ accessKeyId: c.accessKeyId, secretAccessKey: c.secretAccessKey, service: "s3", region: c.region });

// Keys are made only from IDs (see lib.audioKey), so each path segment is already URL-safe.
const objectUrl = (base: string, bucket: string, key: string) => `${base}/${bucket}/${key}`;

/** A short-lived link for the app or the browser. `headers` are signed and must be sent as given. */
export async function presign(
  method: "GET" | "PUT",
  key: string,
  seconds: number,
  headers: Record<string, string> = {},
): Promise<string> {
  const c = config();
  const url = new URL(objectUrl(c.publicEndpoint, c.bucket, key));
  url.searchParams.set("X-Amz-Expires", String(seconds));
  const signed = await client(c).sign(url.toString(), { method, headers, aws: { signQuery: true } });
  return signed.url;
}

async function call(method: string, path: string, query = ""): Promise<Response> {
  const c = config();
  const r = await client(c).fetch(`${c.endpoint}/${c.bucket}${path}${query}`, { method });
  if (!r.ok && r.status !== 404) {
    await r.body?.cancel();
    throw new Error(`file store ${method} answered ${r.status}`);
  }
  return r;
}

/** The object's bytes, or null when it is not there. Refuses anything over `maxBytes`. */
export async function getObject(key: string, maxBytes: number): Promise<Uint8Array | null> {
  const r = await call("GET", `/${key}`);
  if (r.status === 404) return null;
  const size = Number(r.headers.get("content-length"));
  if (!(size <= maxBytes)) {
    await r.body?.cancel();
    return fail(422, "too_large", "the stored audio is larger than allowed");
  }
  return new Uint8Array(await r.arrayBuffer());
}

export async function deleteObject(key: string): Promise<void> {
  const r = await call("DELETE", `/${key}`);
  await r.body?.cancel();
}

/** Every key under the prefix (S3 ListObjectsV2, following continuation tokens). */
export async function listKeys(prefix: string): Promise<string[]> {
  const keys: string[] = [];
  let token = "";
  for (;;) {
    const q = new URLSearchParams({ "list-type": "2", prefix });
    if (token) q.set("continuation-token", token);
    const xml = await (await call("GET", "", `?${q}`)).text();
    for (const m of xml.matchAll(/<Key>([^<]*)<\/Key>/g)) keys.push(m[1]);
    const next = /<NextContinuationToken>([^<]*)<\/NextContinuationToken>/.exec(xml);
    if (!next) return keys;
    token = next[1];
  }
}
