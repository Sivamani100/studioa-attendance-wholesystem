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

function haversineMeters(lat1: number, lng1: number, lat2: number, lng2: number): number {
  const toRad = (d: number) => (d * Math.PI) / 180;
  const R = 6371000;
  const dLat = toRad(lat2 - lat1);
  const dLng = toRad(lng2 - lng1);
  const a =
    Math.sin(dLat / 2) ** 2 +
    Math.cos(toRad(lat1)) * Math.cos(toRad(lat2)) * Math.sin(dLng / 2) ** 2;
  return 2 * R * Math.asin(Math.min(1, Math.sqrt(a)));
}

function getIstDateAndMinutes(date: Date): { workDate: string; minutesOfDay: number } {
  const ist = new Date(date.getTime() + 330 * 60 * 1000);
  const workDate = ist.toISOString().slice(0, 10);
  const minutesOfDay = ist.getUTCHours() * 60 + ist.getUTCMinutes();
  return { workDate, minutesOfDay };
}

function timeStringToMinutes(timeStr: string | null | undefined): number | null {
  if (!timeStr) return null;
  const [h, m] = timeStr.split(":").map(Number);
  return h * 60 + m;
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
      challenge_id,
      nonce,
      lat,
      lng,
      accuracy_m,
      is_mocked = false,
      capture_photo_path,
      capture_image_base64,
      liveness_frames_base64,
      capture_embedding,
      liveness_signals,
    } = body;

    if (!challenge_id || !nonce || !capture_photo_path) {
      return json({ error: "challenge_id, nonce, and capture_photo_path are required" }, 400);
    }

    const userId = userRes.user.id;
    const { data: challenge, error: chErr } = await admin
      .from("attendance_challenges")
      .select("*")
      .eq("id", challenge_id)
      .eq("user_id", userId)
      .single();

    if (chErr || !challenge) return json({ error: "Challenge not found" }, 404);
    if (challenge.used_at) return json({ error: "Challenge already used", code: "CHALLENGE_USED" }, 409);
    if (challenge.nonce !== nonce) return json({ error: "Invalid challenge nonce", code: "INVALID_NONCE" }, 403);
    if (new Date(challenge.expires_at).getTime() < Date.now()) {
      return json({ error: "Challenge expired (60s limit). Please request a new challenge.", code: "CHALLENGE_EXPIRED" }, 410);
    }

    const { data: orgRow } = await admin
      .from("organizations")
      .select("attendance_modes")
      .eq("id", challenge.org_id)
      .single();

    if (orgRow?.attendance_modes && orgRow.attendance_modes.gps_face === false) {
      return json(
        { error: "Self Check-In (GPS + Face) is disabled by Super Admin policy.", code: "MODE_DISABLED" },
        403
      );
    }

    if (is_mocked === true) {
      await admin.from("audit_logs").insert({
        org_id: challenge.org_id,
        actor_id: userId,
        target_user_id: userId,
        action: "security.mock_gps_blocked",
        entity_type: "attendance_events",
        new_values: { challenge_id, lat, lng },
      });
      return json(
        { error: "Mock / Fake GPS location detected. Turn off mock location apps and retry.", code: "MOCK_GPS_DETECTED" },
        403
      );
    }

    // Re-verify geofence if fresh coords supplied
    let distanceMeters = challenge.distance_meters as number;
    const checkLat = typeof lat === "number" ? lat : (challenge.gps_lat as number | null);
    const checkLng = typeof lng === "number" ? lng : (challenge.gps_lng as number | null);
    if (typeof lat === "number" && typeof lng === "number") {
      if (typeof accuracy_m === "number" && accuracy_m > 100) {
        return json({ error: "GPS accuracy worse than 100m", code: "GPS_ACCURACY_TOO_LOW" }, 422);
      }
      const { data: targetLoc } = await admin
        .from("locations")
        .select("id, latitude, longitude, radius_meters, is_active")
        .eq("id", challenge.location_id)
        .maybeSingle();

      if (!targetLoc || !targetLoc.is_active) {
        return json({ error: "Office location is no longer active", code: "LOCATION_INACTIVE" }, 403);
      }
      const dist = haversineMeters(lat, lng, Number(targetLoc.latitude), Number(targetLoc.longitude));
      if (dist > Number(targetLoc.radius_meters)) {
        return json({ error: "Moved outside office geofence radius", code: "OUTSIDE_GEOFENCE" }, 403);
      }
      distanceMeters = dist;
    }

    if (checkLat != null && checkLng != null) {
      const istNow = getIstDateAndMinutes(new Date());
      const { data: prevLocEvt } = await admin
        .from("attendance_events")
        .select("gps_lat, gps_lng, recorded_at")
        .eq("user_id", userId)
        .eq("work_date", istNow.workDate)
        .not("gps_lat", "is", null)
        .order("recorded_at", { ascending: false })
        .limit(1)
        .maybeSingle();
      if (prevLocEvt?.gps_lat != null && prevLocEvt?.gps_lng != null) {
        const elapsedMins = (Date.now() - new Date(prevLocEvt.recorded_at).getTime()) / 60000;
        const hopMeters = haversineMeters(Number(prevLocEvt.gps_lat), Number(prevLocEvt.gps_lng), checkLat, checkLng);
        if (elapsedMins >= 0 && elapsedMins < 15 && hopMeters > 50000) {
          await admin.from("audit_logs").insert({
            org_id: challenge.org_id,
            actor_id: userId,
            target_user_id: userId,
            action: "security.impossible_travel",
            entity_type: "attendance_events",
            new_values: { source: "mobile", hop_meters: Math.round(hopMeters), elapsed_minutes: Number(elapsedMins.toFixed(1)) },
          });
          return json({ error: "Impossible travel speed detected. Blocked for security.", code: "IMPOSSIBLE_TRAVEL" }, 403);
        }
      }
    }

    // Face verification (mandatory — never fall through unverified)
    const { data: enrollment } = await admin
      .from("face_enrollments")
      .select("id, embedding, quality_metadata")
      .eq("user_id", userId)
      .eq("status", "active")
      .order("created_at", { ascending: false })
      .limit(1)
      .maybeSingle();

    let livenessPassed = false;
    let faceScore: number | null = null;
    let faceProvider = "google_mlkit_mobilefacenet_v2";

    const faceServiceUrl = Deno.env.get("FACE_SERVICE_URL")?.trim();
    const faceServiceSecret = Deno.env.get("FACE_SERVICE_SECRET")?.trim() ?? "";
    const onDeviceThreshold = 0.72;
    const minComponentThreshold = 0.66;

    if (faceServiceUrl && enrollment?.embedding && capture_image_base64) {
      const refEmbedding = normalizeEmbedding512(enrollment.embedding);
      if (!refEmbedding) {
        return json(
          { error: "Stored face template is invalid. Please re-scan your face in Profile.", code: "INVALID_TEMPLATE" },
          422
        );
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
            challenge_type: challenge.challenge_type,
            liveness_frames_base64: liveness_frames_base64 ?? null,
          }),
        });
      } catch (err) {
        return json(
          {
            error: `Face verification server is waking up or unreachable (${err instanceof Error ? err.message : "timeout"}). Please retry in a few seconds.`,
            code: "FACE_SERVICE_UNREACHABLE",
          },
          503
        );
      }

      const verifyData = await verifyResp.json().catch(() => ({}));
      faceScore = verifyData.similarity_score ?? 0;
      livenessPassed = Boolean(verifyData.liveness_passed);
      faceProvider = verifyData.provider ?? "insightface-buffalo_l";

      if (!verifyResp.ok || !verifyData.verified) {
        return json(
          {
            error: verifyData.reason ?? verifyData.detail ?? "Face verification failed",
            code: "FACE_VERIFICATION_FAILED",
            similarity_score: faceScore,
            liveness_passed: livenessPassed,
            provider: faceProvider,
          },
          verifyResp.status >= 500 ? 503 : 403
        );
      }
    } else {
      if (!enrollment?.embedding) {
        return json(
          {
            error: "No active face template found for your account. Request Face Re-enrolment first.",
            code: "NO_ACTIVE_FACE_ENROLLMENT",
          },
          403
        );
      }
      const refEmbedding = normalizeEmbedding512(enrollment.embedding);
      const straightEmbedding = normalizeEmbedding512(
        (enrollment.quality_metadata as Record<string, unknown> | null)?.straight_embedding
      );
      const capEmbedding = normalizeEmbedding512(capture_embedding);
      if (!refEmbedding || !capEmbedding) {
        return json(
          {
            error: "Valid live face scan embedding is required. Please update app or scan again.",
            code: "INVALID_EMBEDDING",
          },
          422
        );
      }

      if (!liveness_signals?.challenge_passed || liveness_signals?.challenge_type !== challenge.challenge_type) {
        return json(
          { error: "Live blink verification did not complete. Please scan again.", code: "LIVENESS_FAILED" },
          403
        );
      }
      const blinkMs = Number(liveness_signals?.blink_duration_ms ?? 0);
      const eyeDelta = Number(liveness_signals?.eye_delta ?? 0);
      if (
        !liveness_signals?.tracking_continuity ||
        !liveness_signals?.head_hold_passed ||
        blinkMs < 60 ||
        blinkMs > 1800 ||
        eyeDelta < 0.45
      ) {
        return json(
          { error: "Live blink and steady head hold are required (photos/screens are not allowed).", code: "SPOOF_RISK_REJECTED" },
          403
        );
      }

      const meanScore = cosineSimilarity(refEmbedding, capEmbedding);
      const straightScore = straightEmbedding ? cosineSimilarity(straightEmbedding, capEmbedding) : meanScore;
      faceScore = Number((0.65 * straightScore + 0.35 * meanScore).toFixed(4));
      livenessPassed = true;
      faceProvider = String(liveness_signals?.provider ?? "google_mlkit_mobilefacenet_v2");

      if (faceScore < onDeviceThreshold || Math.min(meanScore, straightScore) < minComponentThreshold) {
        return json(
          {
            error: `Face mismatch (${Math.round(faceScore * 100)}% match, ${Math.round(onDeviceThreshold * 100)}% required). Only the registered employee can check in.`,
            code: "FACE_VERIFICATION_FAILED",
            similarity_score: faceScore,
            liveness_passed: livenessPassed,
          },
          403
        );
      }

      // Cross-check if the captured face closely matches a DIFFERENT employee in this organization
      const { data: similarOthers } = await admin.rpc("match_similar_faces", {
        p_org_id: challenge.org_id,
        p_embedding: capEmbedding,
        p_exclude_user_id: userId,
        p_threshold: 0.70,
        p_limit: 1,
      });
      const bestOther = similarOthers?.[0] as { similarity?: number } | undefined;
      if (bestOther?.similarity && bestOther.similarity > faceScore + 0.04) {
        return json(
          {
            error: "Face matches a different employee closer than this account.",
            code: "FACE_IDENTITY_CONFLICT",
            similarity_score: faceScore,
          },
          403
        );
      }
    }

    // Mark challenge consumed
    await admin.from("attendance_challenges").update({ used_at: new Date().toISOString() }).eq("id", challenge.id);

    // Server authoritative timestamp
    const serverNow = new Date();
    const { workDate, minutesOfDay } = getIstDateAndMinutes(serverNow);

    const { error: evtErr } = await admin.from("attendance_events").insert({
      org_id: challenge.org_id,
      user_id: userId,
      work_date: workDate,
      event_type: challenge.event_type,
      source: "mobile",
      recorded_at: serverNow.toISOString(),
      location_id: challenge.location_id,
      gps_lat: lat ?? challenge.gps_lat,
      gps_lng: lng ?? challenge.gps_lng,
      gps_accuracy_m: accuracy_m ?? challenge.gps_accuracy_m,
      distance_meters: distanceMeters,
      challenge_id: challenge.id,
      liveness_passed: livenessPassed,
      face_match_score: faceScore,
      face_provider: faceProvider,
      capture_photo_path,
      is_manual: false,
    });
    if (evtErr) return json({ error: evtErr.message }, 500);

    // Resolve shift & holiday/week-off status
    const { data: shiftRows } = await admin.rpc("resolve_user_shift", {
      p_user_id: userId,
      p_work_date: workDate,
    });
    const shift = shiftRows?.[0];

    const { data: profile } = await admin.from("profiles").select("branch_id").eq("id", userId).single();
    const { data: holidays } = await admin
      .from("holidays")
      .select("id")
      .eq("org_id", challenge.org_id)
      .eq("holiday_date", workDate)
      .eq("is_optional", false)
      .or(`branch_id.is.null,branch_id.eq.${profile?.branch_id ?? "00000000-0000-0000-0000-000000000000"}`);

    const isExtraWork = Boolean((holidays && holidays.length > 0) || shift?.is_week_off);

    const { data: existingDay } = await admin
      .from("attendance_days")
      .select("*")
      .eq("user_id", userId)
      .eq("work_date", workDate)
      .maybeSingle();

    let firstCheckIn = existingDay?.first_check_in_at ? new Date(existingDay.first_check_in_at) : null;
    let lastCheckOut = existingDay?.last_check_out_at ? new Date(existingDay.last_check_out_at) : null;
    let lateMinutes = existingDay?.late_minutes ?? 0;

    if (challenge.event_type === "check_in" && !firstCheckIn) {
      firstCheckIn = serverNow;
      if (shift) {
        if (shift.shift_type === "flexible") {
          const flexEnd = timeStringToMinutes(shift.flex_window_end) ?? (20 * 60);
          const fullMins = shift.full_day_minutes ?? 480;
          // In flexible mode, late only if starting too late to finish full shift inside flex window (or past start + grace if flex window unset)
          const latestStart = Math.max(timeStringToMinutes(shift.effective_start_time) ?? 570, flexEnd - fullMins);
          lateMinutes = Math.max(0, minutesOfDay - (latestStart + (shift.grace_minutes ?? 0)));
        } else {
          const startMins = timeStringToMinutes(shift.effective_start_time) ?? 570;
          lateMinutes = Math.max(0, minutesOfDay - (startMins + (shift.grace_minutes ?? 0)));
        }
      }
    } else if (challenge.event_type === "check_out") {
      lastCheckOut = serverNow;
    }

    let workedMinutes = existingDay?.worked_minutes ?? 0;
    let overtimeMinutes = 0;
    let dayStatus = "incomplete";

    if (firstCheckIn && lastCheckOut) {
      workedMinutes = Math.max(0, Math.round((lastCheckOut.getTime() - firstCheckIn.getTime()) / 60000));
      const fullDayMins = shift?.full_day_minutes ?? 480;
      const halfDayMins = shift?.half_day_minutes ?? 240;
      const otThreshold = shift?.overtime_threshold_minutes ?? 540;

      overtimeMinutes = Math.max(0, workedMinutes - otThreshold);
      if (workedMinutes < halfDayMins) {
        dayStatus = "incomplete";
      } else if (workedMinutes < fullDayMins) {
        dayStatus = "half_day";
      } else if (lateMinutes > 0) {
        dayStatus = "late";
      } else {
        dayStatus = "present";
      }
    } else if (firstCheckIn) {
      dayStatus = "incomplete";
    }

    const { data: dayRow, error: dayErr } = await admin
      .from("attendance_days")
      .upsert(
        {
          org_id: challenge.org_id,
          user_id: userId,
          work_date: workDate,
          shift_id: shift?.shift_id ?? null,
          first_check_in_at: firstCheckIn?.toISOString() ?? null,
          last_check_out_at: lastCheckOut?.toISOString() ?? null,
          worked_minutes: workedMinutes,
          overtime_minutes: overtimeMinutes,
          late_minutes: lateMinutes,
          status: dayStatus,
          is_extra_work: isExtraWork,
          last_updated_by: userId,
        },
        { onConflict: "user_id,work_date" }
      )
      .select("*")
      .single();

    if (dayErr) return json({ error: dayErr.message }, 500);

    return json({
      ok: true,
      event_type: challenge.event_type,
      recorded_at: serverNow.toISOString(),
      work_date: workDate,
      distance_meters: Math.round(distanceMeters),
      face_match_score: faceScore,
      liveness_passed: livenessPassed,
      face_provider: faceProvider,
      day: dayRow,
    });
  } catch (err) {
    return json({ error: err instanceof Error ? err.message : "Unexpected error" }, 500);
  }
});
