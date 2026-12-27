import { createClient } from "npm:@supabase/supabase-js@2.49.1";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

async function signPayload(secret: string, body: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(`${secret}|gw_qr_v2`),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"]
  );
  const sigBuf = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(body));
  return Array.from(new Uint8Array(sigBuf))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("")
    .slice(0, 24);
}

function randomHex(bytesLen: number): string {
  const bytes = new Uint8Array(bytesLen);
  crypto.getRandomValues(bytes);
  return Array.from(bytes)
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

const ADMIN_ROLES = new Set(["super_admin", "admin", "hr_admin", "branch_admin", "manager"]);

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });

  try {
    const authHeader = req.headers.get("Authorization");
    if (!authHeader) return json({ error: "Missing Authorization header" }, 401);

    const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY")!;
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

    const userClient = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: authHeader } },
    });
    const { data: userRes, error: authErr } = await userClient.auth.getUser();
    if (authErr || !userRes.user) return json({ error: "Unauthorized" }, 401);

    const admin = createClient(supabaseUrl, serviceKey);
    const { mode = "employee", location_id = null } = await req.json().catch(() => ({}));

    const { data: profile } = await admin
      .from("profiles")
      .select("id, org_id, role, account_status")
      .eq("id", userRes.user.id)
      .single();

    if (!profile || profile.account_status !== "active") {
      return json({ error: "Only active users can request live QR codes" }, 403);
    }

    const nowSec = Math.floor(Date.now() / 1000);

    if (mode === "office") {
      if (!ADMIN_ROLES.has(profile.role)) {
        return json({ error: "Only Admins or Managers can generate an Office Entrance QR" }, 403);
      }
      if (!location_id || typeof location_id !== "string") {
        return json({ error: "location_id is required for Office QR" }, 400);
      }

      const { data: loc } = await admin
        .from("locations")
        .select("id, name, org_id, is_active")
        .eq("id", location_id)
        .eq("org_id", profile.org_id)
        .eq("is_active", true)
        .maybeSingle();

      if (!loc) return json({ error: "Active office location not found" }, 404);

      const ttlSeconds = 60;
      const exp = nowSec + ttlSeconds;
      const nonce = randomHex(6);
      const rawBody = `${loc.id}.${exp}.${nonce}`;
      const sig = await signPayload(serviceKey, `LOC|${rawBody}`);
      const payload = `GWLOC:v2:${rawBody}.${sig}`;

      return json({
        ok: true,
        mode: "office",
        payload,
        location_id: loc.id,
        location_name: loc.name,
        expires_at: new Date(exp * 1000).toISOString(),
        ttl_seconds: ttlSeconds,
      });
    }

    // Default: dynamic anti-screenshot Employee QR valid for 90s
    const ttlSeconds = 90;
    const exp = nowSec + ttlSeconds;
    const nonce = randomHex(6);
    const rawBody = `${profile.id}.${exp}.${nonce}`;
    const sig = await signPayload(serviceKey, `EMP|${rawBody}`);
    const payload = `GWATT:v2:${rawBody}.${sig}`;

    return json({
      ok: true,
      mode: "employee",
      payload,
      expires_at: new Date(exp * 1000).toISOString(),
      ttl_seconds: ttlSeconds,
    });
  } catch (err) {
    return json({ error: String(err) }, 500);
  }
});
