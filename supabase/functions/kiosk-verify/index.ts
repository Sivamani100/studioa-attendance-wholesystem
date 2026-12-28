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

function normalizeEmbedding512(input: unknown): number[] | null {
  if (typeof input === "string") {
    try {
      input = JSON.parse(input);
    } catch {
      return null;
    }
  }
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

function cosineSimilarity(a: number[], b: number[]): number {
  let dot = 0;
  for (let i = 0; i < Math.min(a.length, b.length); i++) {
    dot += a[i] * b[i];
  }
  return dot;
}

function getIstDate(date: Date): string {
  const ist = new Date(date.getTime() + 330 * 60 * 1000);
  return ist.toISOString().slice(0, 10);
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
    const { kiosk_device_id, employee_code, event_type = "check_in", capture_image_base64, liveness_frames_base64, capture_photo_path, capture_embedding, liveness_signals } =
      await req.json();

    if (!kiosk_device_id || !employee_code || !capture_photo_path) {
      return json({ error: "kiosk_device_id, employee_code, and capture_photo_path are required" }, 400);
    }
    if (!["check_in", "check_out"].includes(event_type)) {
      return json({ error: "Invalid event_type" }, 400);
    }

    const { data: operator } = await admin
      .from("profiles")
      .select("org_id, account_status")
      .eq("id", userRes.user.id)
      .single();

    if (!operator || operator.account_status !== "active") {
      return json({ error: "Kiosk operator account is not active" }, 403);
    }

    const { data: orgRow } = await admin
      .from("organizations")
      .select("attendance_modes")
      .eq("id", operator.org_id)
      .single();

    if (orgRow?.attendance_modes && orgRow.attendance_modes.kiosk === false) {
      return json({ error: "Gate Kiosk Mode is currently disabled by Super Admin.", code: "MODE_DISABLED" }, 403);
    }

    const { data: kiosk } = await admin
      .from("kiosk_devices")
      .select("id, org_id, location_id, is_active")
      .eq("id", kiosk_device_id)
      .eq("org_id", operator.org_id)
      .single();

    if (!kiosk || !kiosk.is_active) return json({ error: "Kiosk device is inactive or not found" }, 403);

    // Kiosk checks Employee ID + 1:1 face (never 1:N search across all staff)
    const { data: staff } = await admin
      .from("profiles")
      .select("id, full_name, employee_code, account_status")
      .eq("org_id", kiosk.org_id)
      .eq("employee_code", String(employee_code).trim())
      .single();

    if (!staff) return json({ error: `Employee ID ${employee_code} not found` }, 404);
    if (staff.account_status !== "active") return json({ error: "Employee account is not active" }, 403);

    const { data: enrollment } = await admin
      .from("face_enrollments")
      .select("id, embedding, quality_metadata")
      .eq("user_id", staff.id)
      .eq("status", "active")
      .order("created_at", { ascending: false })
      .limit(1)
      .maybeSingle();

    let faceScore: number | null = null;
    let livenessPassed = false;
    let faceProvider = "google_mlkit_mobilefacenet_v2";
    const faceServiceUrl = Deno.env.get("FACE_SERVICE_URL")?.trim();
    const faceServiceSecret = Deno.env.get("FACE_SERVICE_SECRET")?.trim() ?? "";
    const onDeviceThreshold = 0.72;
    const minComponentThreshold = 0.66;

    if (faceServiceUrl && enrollment?.embedding && capture_image_base64) {
      const refEmbedding = normalizeEmbedding512(enrollment.embedding);
      if (!refEmbedding) {
        return json({ error: "Stored face template is invalid. Please re-scan employee face.", code: "INVALID_TEMPLATE" }, 422);
      }
      const qm = (enrollment.quality_metadata as Record<string, unknown> | null) ?? {};
      const gallery: Record<string, number[]> = {};
      for (const k of ["straight_embedding", "left_embedding", "right_embedding"]) {
        const v = normalizeEmbedding512(qm[k]);
        if (v) gallery[k] = v;
      }

      const headers: Record<string, string> = { "Content-Type": "application/json" };
      if (faceServiceSecret) headers["X-Face-Service-Secret"] = faceServiceSecret;

      let verifyResp: Response;
      try {
        verifyResp = await fetch(`${faceServiceUrl.replace(/\/$/, "")}/v1/verify`, {
          method: "POST",
          headers,
          signal: AbortSignal.timeout(20000),
          body: JSON.stringify({
            capture_image_base64,
            reference_embedding: refEmbedding,
            gallery_embeddings: Object.keys(gallery).length > 0 ? gallery : undefined,
            challenge_type: "kiosk",
            liveness_frames_base64: liveness_frames_base64 ?? null,
          }),
        });
      } catch (err) {
        return json(
          { error: `Face verification server unreachable (${err instanceof Error ? err.message : "timeout"}).`, code: "FACE_SERVICE_UNREACHABLE" },
          503
        );
      }

      const verifyData = await verifyResp.json().catch(() => ({}));
      faceScore = verifyData.similarity_score ?? 0;
      livenessPassed = Boolean(verifyData.liveness_passed);
      faceProvider = verifyData.provider ?? "insightface-buffalo_l";

      if (!verifyResp.ok || !verifyData.verified) {
        return json(
          { error: verifyData.reason ?? verifyData.detail ?? "Face mismatch on kiosk", code: "FACE_VERIFICATION_FAILED", similarity_score: faceScore },
          verifyResp.status >= 500 ? 503 : 403
        );
      }
    } else {
      if (!enrollment?.embedding) {
        return json({ error: "No active face template found for this Employee ID.", code: "NO_ACTIVE_FACE_ENROLLMENT" }, 403);
      }
      const refEmbedding = normalizeEmbedding512(enrollment.embedding);
      const straightEmbedding = normalizeEmbedding512(
        (enrollment.quality_metadata as Record<string, unknown> | null)?.straight_embedding
      );
      const capEmbedding = normalizeEmbedding512(capture_embedding);
      if (!refEmbedding || !capEmbedding) {
        return json({ error: "Invalid or missing kiosk face embedding", code: "INVALID_EMBEDDING" }, 422);
      }
      const meanScore = cosineSimilarity(refEmbedding, capEmbedding);
      const straightScore = straightEmbedding ? cosineSimilarity(straightEmbedding, capEmbedding) : meanScore;
      faceScore = Number((0.65 * straightScore + 0.35 * meanScore).toFixed(4));
      livenessPassed = Boolean(liveness_signals?.challenge_passed);
      faceProvider = String(liveness_signals?.provider ?? "google_mlkit_mobilefacenet_v2");

      if (!livenessPassed || !liveness_signals?.tracking_continuity || !liveness_signals?.head_hold_passed) {
        return json({ error: "Live blink and steady head hold failed on kiosk.", code: "LIVENESS_FAILED" }, 403);
      }
      if (faceScore < onDeviceThreshold || Math.min(meanScore, straightScore) < minComponentThreshold) {
        return json(
          {
            error: `Face mismatch on kiosk (${Math.round(faceScore * 100)}% match, ${Math.round(onDeviceThreshold * 100)}% required).`,
            code: "FACE_VERIFICATION_FAILED",
            similarity_score: faceScore,
          },
          403
        );
      }
    }

    const serverNow = new Date();
    const workDate = getIstDate(serverNow);

    await admin.from("kiosk_devices").update({ last_seen_at: serverNow.toISOString() }).eq("id", kiosk.id);

    const { error: evtErr } = await admin.from("attendance_events").insert({
      org_id: kiosk.org_id,
      user_id: staff.id,
      work_date: workDate,
      event_type,
      source: "kiosk",
      recorded_at: serverNow.toISOString(),
      location_id: kiosk.location_id,
      kiosk_device_id: kiosk.id,
      liveness_passed: livenessPassed,
      face_match_score: faceScore,
      face_provider: faceProvider,
      capture_photo_path,
      is_manual: false,
    });
    if (evtErr) return json({ error: evtErr.message }, 500);

    const { data: existingDay } = await admin
      .from("attendance_days")
      .select("*")
      .eq("user_id", staff.id)
      .eq("work_date", workDate)
      .maybeSingle();

    const firstCheckIn = existingDay?.first_check_in_at
      ? new Date(existingDay.first_check_in_at)
      : event_type === "check_in"
      ? serverNow
      : null;
    const lastCheckOut = event_type === "check_out"
      ? serverNow
      : existingDay?.last_check_out_at
      ? new Date(existingDay.last_check_out_at)
      : null;

    const { data: shiftRows } = await admin.rpc("resolve_user_shift", {
      p_user_id: staff.id,
      p_work_date: workDate,
    });
    const shift = shiftRows?.[0];

    let workedMinutes = existingDay?.worked_minutes ?? 0;
    let status = existingDay?.status ?? "incomplete";
    if (firstCheckIn && lastCheckOut) {
      workedMinutes = Math.max(0, Math.round((lastCheckOut.getTime() - firstCheckIn.getTime()) / 60000));
      const fullDayMins = shift?.full_day_minutes ?? 480;
      const halfDayMins = shift?.half_day_minutes ?? 240;
      status = workedMinutes < halfDayMins ? "incomplete" : workedMinutes < fullDayMins ? "half_day" : "present";
    }

    const { data: dayRow } = await admin
      .from("attendance_days")
      .upsert(
        {
          org_id: kiosk.org_id,
          user_id: staff.id,
          work_date: workDate,
          shift_id: shift?.shift_id ?? null,
          first_check_in_at: firstCheckIn?.toISOString() ?? null,
          last_check_out_at: lastCheckOut?.toISOString() ?? null,
          worked_minutes: workedMinutes,
          status,
          last_updated_by: userRes.user.id,
        },
        { onConflict: "user_id,work_date" }
      )
      .select("*")
      .single();

    return json({
      ok: true,
      staff: { id: staff.id, full_name: staff.full_name, employee_code: staff.employee_code },
      recorded_at: serverNow.toISOString(),
      face_match_score: faceScore,
      liveness_passed: livenessPassed,
      day: dayRow,
    });
  } catch (err) {
    return json({ error: err instanceof Error ? err.message : "Unexpected error" }, 500);
  }
});
