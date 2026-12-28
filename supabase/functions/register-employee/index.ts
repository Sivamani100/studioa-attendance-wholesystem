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

function decodeBase64Bytes(b64: string): Uint8Array {
  const clean = b64.includes(",") ? b64.split(",").pop()! : b64;
  const bin = atob(clean);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) {
    bytes[i] = bin.charCodeAt(i);
  }
  return bytes;
}

function normalizeEmbedding512(input: unknown): number[] | null {
  if (!Array.isArray(input) || input.length !== 512) return null;
  const arr: number[] = [];
  let sq = 0;
  for (const val of input) {
    if (typeof val !== "number" || !Number.isFinite(val)) return null;
    arr.push(val);
    sq += val * val;
  }
  const norm = Math.sqrt(sq);
  if (norm < 0.1) return null;
  return arr.map((v) => v / norm);
}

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
    const body = await req.json();

    const {
      full_name,
      phone,
      employee_code,
      department_id,
      branch_id,
      consent_accepted,
      policy_version = "v1.0",
      straight_photo_path,
      left_photo_path,
      right_photo_path,
      straight_image_base64,
      left_image_base64,
      right_image_base64,
      face_embedding,
      quality_metadata,
      org_slug = "default-company",
    } = body;

    if (!consent_accepted) {
      return json({ error: "Face and location consent must be accepted" }, 400);
    }
    const hasPaths = Boolean(straight_photo_path && left_photo_path && right_photo_path);
    const hasBase64 = Boolean(straight_image_base64 && left_image_base64 && right_image_base64);
    if (!full_name || (!hasPaths && !hasBase64)) {
      return json({ error: "Full name and all 3 live face scan captures are required" }, 400);
    }

    const { data: org, error: orgErr } = await admin
      .from("organizations")
      .select("id")
      .eq("slug", org_slug)
      .single();
    if (orgErr || !org) return json({ error: "Organization not found" }, 404);

    const userId = userRes.user.id;
    const email = userRes.user.email ?? body.email;

    let finalStraightPath = typeof straight_photo_path === "string" ? straight_photo_path : "";
    let finalLeftPath = typeof left_photo_path === "string" ? left_photo_path : "";
    let finalRightPath = typeof right_photo_path === "string" ? right_photo_path : "";

    if (hasBase64 && (!finalStraightPath || !finalStraightPath.startsWith(`${org.id}/${userId}/`))) {
      const ts = Date.now();
      finalStraightPath = `${org.id}/${userId}/straight_${ts}.jpg`;
      finalLeftPath = `${org.id}/${userId}/left_${ts}.jpg`;
      finalRightPath = `${org.id}/${userId}/right_${ts}.jpg`;

      const uploads = await Promise.all([
        admin.storage.from("face-enrollments").upload(finalStraightPath, decodeBase64Bytes(straight_image_base64), { contentType: "image/jpeg", upsert: true }),
        admin.storage.from("face-enrollments").upload(finalLeftPath, decodeBase64Bytes(left_image_base64), { contentType: "image/jpeg", upsert: true }),
        admin.storage.from("face-enrollments").upload(finalRightPath, decodeBase64Bytes(right_image_base64), { contentType: "image/jpeg", upsert: true }),
      ]);
      const upErr = uploads.find((u) => u.error)?.error;
      if (upErr) {
        return json({ error: `Failed to store face scan: ${upErr.message}` }, 400);
      }
    }

    let embedding: number[] | null = null;
    let qualityMetadata: Record<string, unknown> = { ml_status: "awaiting_face_service" };
    let duplicateUserIds: string[] = [];

    const faceServiceUrl = Deno.env.get("FACE_SERVICE_URL")?.trim();
    const faceServiceSecret = Deno.env.get("FACE_SERVICE_SECRET")?.trim() ?? "";

    // Support direct embedding extraction for Profile -> Face verification re-enrollments
    if (body.mode === "extract_only") {
      if (!hasBase64) {
        return json({ error: "All 3 face scan captures are required." }, 400);
      }
      if (!faceServiceUrl) {
        return json({ ok: true, used_server: false, embedding: normalizeEmbedding512(face_embedding), quality_metadata: quality_metadata ?? {} });
      }
      try {
        const headers: Record<string, string> = { "Content-Type": "application/json" };
        if (faceServiceSecret) headers["X-Face-Service-Secret"] = faceServiceSecret;
        const mlResp = await fetch(`${faceServiceUrl.replace(/\/$/, "")}/v1/enroll/extract`, {
          method: "POST",
          headers,
          signal: AbortSignal.timeout(20000),
          body: JSON.stringify({
            straight_image_base64,
            left_image_base64,
            right_image_base64,
          }),
        });
        const mlData = await mlResp.json().catch(() => ({}));
        if (!mlResp.ok) {
          return json({ error: mlData.detail ?? "Face quality check failed", code: "FACE_QUALITY_FAILED" }, 422);
        }
        return json({
          ok: true,
          used_server: true,
          embedding: mlData.embedding,
          quality_metadata: {
            provider: mlData.provider,
            angles: mlData.angles,
            straight_embedding: mlData.straight_embedding,
            left_embedding: mlData.left_embedding,
            right_embedding: mlData.right_embedding,
            stored_source: "railway_insightface_buffalo_l",
          },
        });
      } catch (err) {
        return json(
          {
            error: `Face verification server unreachable: ${err instanceof Error ? err.message : "timeout"}`,
            code: "FACE_SERVICE_UNREACHABLE",
          },
          503
        );
      }
    }

    if (faceServiceUrl && straight_image_base64) {
      const headers: Record<string, string> = { "Content-Type": "application/json" };
      if (faceServiceSecret) headers["X-Face-Service-Secret"] = faceServiceSecret;
      const mlResp = await fetch(`${faceServiceUrl.replace(/\/$/, "")}/v1/enroll/extract`, {
        method: "POST",
        headers,
        signal: AbortSignal.timeout(20000),
        body: JSON.stringify({
          straight_image_base64,
          left_image_base64,
          right_image_base64,
        }),
      });
      if (!mlResp.ok) {
        const errPayload = await mlResp.json().catch(() => ({}));
        return json({ error: errPayload.detail ?? "Face quality check failed", code: "FACE_QUALITY_FAILED" }, 422);
      }
      const mlData = await mlResp.json();
      embedding = mlData.embedding;
      qualityMetadata = {
        provider: mlData.provider,
        angles: mlData.angles,
        straight_embedding: mlData.straight_embedding,
        left_embedding: mlData.left_embedding,
        right_embedding: mlData.right_embedding,
        stored_source: "railway_insightface_buffalo_l",
      };
    } else {
      const clientEmb = normalizeEmbedding512(face_embedding);
      if (clientEmb) {
        embedding = clientEmb;
        qualityMetadata =
          quality_metadata && typeof quality_metadata === "object"
            ? { ...quality_metadata, stored_source: "on_device_mlkit_tflite" }
            : { provider: "google_mlkit_mobilefacenet_v1" };
      }
    }

    if (embedding) {
      const { data: similar } = await admin.rpc("match_similar_faces", {
        p_org_id: org.id,
        p_embedding: embedding,
        p_exclude_user_id: userId,
        p_threshold: 0.72,
        p_limit: 5,
      });
      if (similar && Array.isArray(similar)) {
        duplicateUserIds = similar.map((s: { user_id: string }) => s.user_id);
      }
    }

    const { error: profileErr } = await admin.from("profiles").upsert(
      {
        id: userId,
        org_id: org.id,
        branch_id: branch_id || null,
        department_id: department_id || null,
        employee_code: employee_code || null,
        full_name: String(full_name).trim(),
        email: String(email).trim(),
        phone: phone ? String(phone).trim() : null,
        role: "employee",
        account_status: "pending",
        rejection_reason: null,
      },
      { onConflict: "id" }
    );
    if (profileErr) return json({ error: profileErr.message }, 400);

    await admin.from("user_consents").insert({
      org_id: org.id,
      user_id: userId,
      consent_type: "face_and_location",
      policy_version,
      user_agent: req.headers.get("user-agent") ?? null,
    });

    const { data: enrollment, error: enrollErr } = await admin
      .from("face_enrollments")
      .insert({
        org_id: org.id,
        user_id: userId,
        status: "pending",
        straight_photo_path: finalStraightPath,
        left_photo_path: finalLeftPath,
        right_photo_path: finalRightPath,
        embedding,
        quality_metadata: qualityMetadata,
        duplicate_warning_user_ids: duplicateUserIds,
      })
      .select("id, status, duplicate_warning_user_ids")
      .single();

    if (enrollErr) return json({ error: enrollErr.message }, 400);

    return json({
      ok: true,
      account_status: "pending",
      enrollment_id: enrollment.id,
      has_embedding: Boolean(embedding),
      duplicate_warning: duplicateUserIds.length > 0,
    });
  } catch (err) {
    return json({ error: err instanceof Error ? err.message : "Unexpected error" }, 500);
  }
});
