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

function constantTimeEq(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return diff === 0;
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
    const {
      qr_payload,
      lat,
      lng,
      accuracy_m,
      is_mocked = false,
      event_type = "auto",
    } = await req.json();

    if (typeof qr_payload !== "string" || !qr_payload.trim().startsWith("GWLOC:v2:")) {
      return json({ error: "Scan a live Office Entrance QR code displayed at reception." }, 400);
    }
    if (typeof lat !== "number" || typeof lng !== "number") {
      return json({ error: "Valid GPS coordinates (lat, lng) are required." }, 400);
    }
    if (!["auto", "check_in", "check_out"].includes(event_type)) {
      return json({ error: "Invalid event_type" }, 400);
    }

    const userId = userRes.user.id;
    const { data: profile } = await admin
      .from("profiles")
      .select("id, org_id, branch_id, full_name, employee_code, account_status")
      .eq("id", userId)
      .single();

    if (!profile || profile.account_status !== "active") {
      return json({ error: "Only active employees can mark attendance" }, 403);
    }

    const { data: orgRow } = await admin
      .from("organizations")
      .select("attendance_modes")
      .eq("id", profile.org_id)
      .single();

    if (orgRow?.attendance_modes && orgRow.attendance_modes.office_qr === false) {
      return json({ error: "Office Entrance QR check-in is disabled by Super Admin.", code: "MODE_DISABLED" }, 403);
    }

    if (is_mocked === true) {
      await admin.from("audit_logs").insert({
        org_id: profile.org_id,
        actor_id: userId,
        target_user_id: userId,
        action: "security.mock_gps_blocked",
        entity_type: "attendance_events",
        new_values: { source: "office_qr", lat, lng },
      });
      return json({ error: "Mock / Fake GPS location detected. Disable mock location apps and retry.", code: "MOCK_GPS_DETECTED" }, 403);
    }

    if (typeof accuracy_m === "number" && accuracy_m > 100) {
      return json({ error: "GPS accuracy is worse than 100m. Move near the entrance or window and retry.", code: "GPS_ACCURACY_TOO_LOW" }, 422);
    }

    // Parse GWLOC:v2:<location_id>.<exp>.<nonce>.<sig>
    const bodyStr = qr_payload.trim().slice("GWLOC:v2:".length);
    const parts = bodyStr.split(".");
    if (parts.length !== 4) return json({ error: "Invalid Office QR format" }, 400);

    const [locId, expStr, nonce, sig] = parts;
    const expSec = Number(expStr);
    if (!locId || !Number.isFinite(expSec) || !nonce || !sig) {
      return json({ error: "Malformed Office QR code" }, 400);
    }

    const expectedSig = await signPayload(serviceKey, `LOC|${locId}.${expStr}.${nonce}`);
    if (!constantTimeEq(sig, expectedSig)) {
      return json({ error: "Unverified or tampered Office QR code", code: "INVALID_QR_SIGNATURE" }, 403);
    }

    const nowSec = Math.floor(Date.now() / 1000);
    if (expSec < nowSec) {
      return json({ error: "This Office QR expired (60s window). Scan the current code on the display.", code: "QR_EXPIRED" }, 410);
    }

    const { data: loc } = await admin
      .from("locations")
      .select("id, org_id, name, latitude, longitude, radius_meters, is_active")
      .eq("id", locId)
      .eq("org_id", profile.org_id)
      .eq("is_active", true)
      .maybeSingle();

    if (!loc) return json({ error: "Office location not active in your organization" }, 404);

    const distanceMeters = haversineMeters(lat, lng, Number(loc.latitude), Number(loc.longitude));
    const allowedRadius = Number(loc.radius_meters) || 120;
    if (distanceMeters > allowedRadius) {
      return json(
        {
          error: `You are ${Math.round(distanceMeters)}m from ${loc.name} (allowed ${allowedRadius}m). Stand near the office entrance to scan.`,
          code: "OUTSIDE_GEOFENCE",
          distance_meters: distanceMeters,
        },
        403
      );
    }

    // Geo-velocity impossible-travel check
    const serverNow = new Date();
    const { workDate, minutesOfDay } = getIstDateAndMinutes(serverNow);
    const { data: prevEvt } = await admin
      .from("attendance_events")
      .select("gps_lat, gps_lng, recorded_at")
      .eq("user_id", userId)
      .eq("work_date", workDate)
      .not("gps_lat", "is", null)
      .order("recorded_at", { ascending: false })
      .limit(1)
      .maybeSingle();

    if (prevEvt?.gps_lat != null && prevEvt?.gps_lng != null) {
      const elapsedMins = (serverNow.getTime() - new Date(prevEvt.recorded_at).getTime()) / 60000;
      const hopMeters = haversineMeters(Number(prevEvt.gps_lat), Number(prevEvt.gps_lng), lat, lng);
      if (elapsedMins >= 0 && elapsedMins < 15 && hopMeters > 50000) {
        await admin.from("audit_logs").insert({
          org_id: profile.org_id,
          actor_id: userId,
          target_user_id: userId,
          action: "security.impossible_travel",
          entity_type: "attendance_events",
          new_values: { source: "office_qr", hop_meters: Math.round(hopMeters), elapsed_minutes: Number(elapsedMins.toFixed(1)) },
        });
        return json({ error: "Impossible travel distance detected. Blocked for security.", code: "IMPOSSIBLE_TRAVEL" }, 403);
      }
    }

    const { data: existingDay } = await admin
      .from("attendance_days")
      .select("*")
      .eq("user_id", userId)
      .eq("work_date", workDate)
      .maybeSingle();

    let resolvedEventType: "check_in" | "check_out" = "check_in";
    if (event_type === "auto") {
      if (existingDay?.first_check_in_at) {
        const lastStamp = existingDay.last_check_out_at
          ? new Date(existingDay.last_check_out_at)
          : new Date(existingDay.first_check_in_at);
        if ((serverNow.getTime() - lastStamp.getTime()) / 1000 < 120) {
          return json({
            ok: true,
            already_marked: true,
            event_type: existingDay.last_check_out_at ? "check_out" : "check_in",
            recorded_at: lastStamp.toISOString(),
            location_name: loc.name,
            distance_meters: Math.round(distanceMeters),
            day: existingDay,
            message: "Attendance already recorded moments ago.",
          });
        }
        resolvedEventType = "check_out";
      }
    } else {
      resolvedEventType = event_type;
    }

    const { error: evtErr } = await admin.from("attendance_events").insert({
      org_id: profile.org_id,
      user_id: userId,
      work_date: workDate,
      event_type: resolvedEventType,
      source: "office_qr",
      recorded_at: serverNow.toISOString(),
      location_id: loc.id,
      gps_lat: lat,
      gps_lng: lng,
      gps_accuracy_m: accuracy_m ?? null,
      distance_meters: distanceMeters,
      liveness_passed: false,
      is_manual: false,
    });
    if (evtErr) return json({ error: evtErr.message }, 500);

    const { data: shiftRows } = await admin.rpc("resolve_user_shift", {
      p_user_id: userId,
      p_work_date: workDate,
    });
    const shift = shiftRows?.[0];

    const { data: holidays } = await admin
      .from("holidays")
      .select("id")
      .eq("org_id", profile.org_id)
      .eq("holiday_date", workDate)
      .eq("is_optional", false)
      .or(`branch_id.is.null,branch_id.eq.${profile.branch_id ?? "00000000-0000-0000-0000-000000000000"}`);

    const isExtraWork = Boolean((holidays && holidays.length > 0) || shift?.is_week_off);

    let firstCheckIn = existingDay?.first_check_in_at ? new Date(existingDay.first_check_in_at) : null;
    let lastCheckOut = existingDay?.last_check_out_at ? new Date(existingDay.last_check_out_at) : null;
    let lateMinutes = existingDay?.late_minutes ?? 0;

    if (resolvedEventType === "check_in" && !firstCheckIn) {
      firstCheckIn = serverNow;
      if (shift) {
        if (shift.shift_type === "flexible") {
          const flexEnd = timeStringToMinutes(shift.flex_window_end) ?? (20 * 60);
          const fullMins = shift.full_day_minutes ?? 480;
          const latestStart = Math.max(timeStringToMinutes(shift.effective_start_time) ?? 570, flexEnd - fullMins);
          lateMinutes = Math.max(0, minutesOfDay - (latestStart + (shift.grace_minutes ?? 0)));
        } else {
          const startMins = timeStringToMinutes(shift.effective_start_time) ?? 570;
          lateMinutes = Math.max(0, minutesOfDay - (startMins + (shift.grace_minutes ?? 0)));
        }
      }
    } else if (resolvedEventType === "check_out") {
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
      dayStatus = lateMinutes > 0 ? "late" : "incomplete";
    }

    const { data: dayRow, error: dayErr } = await admin
      .from("attendance_days")
      .upsert(
        {
          org_id: profile.org_id,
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
          is_manual: false,
        },
        { onConflict: "user_id,work_date" }
      )
      .select("*")
      .single();

    if (dayErr) return json({ error: dayErr.message }, 500);

    await admin.from("audit_logs").insert({
      org_id: profile.org_id,
      actor_id: userId,
      target_user_id: userId,
      action: "attendance.office_qr",
      entity_type: "attendance_days",
      entity_id: dayRow.id,
      new_values: { event_type: resolvedEventType, location_id: loc.id, distance_meters: Math.round(distanceMeters) },
    });

    return json({
      ok: true,
      already_marked: false,
      event_type: resolvedEventType,
      recorded_at: serverNow.toISOString(),
      location_name: loc.name,
      distance_meters: Math.round(distanceMeters),
      work_date: workDate,
      day: dayRow,
      message: `${resolvedEventType === "check_in" ? "Checked In" : "Checked Out"} at ${loc.name}.`,
    });
  } catch (err) {
    return json({ error: String(err) }, 500);
  }
});
