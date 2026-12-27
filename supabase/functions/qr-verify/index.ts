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

async function sha256Hex(value: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

function extractQrToken(rawInput: string): string {
  const trimmed = rawInput.trim();
  if (!trimmed) return "";
  if (trimmed.startsWith("GWATT:v1:")) {
    return trimmed.slice("GWATT:v1:".length).trim();
  }
  if (trimmed.startsWith("{")) {
    try {
      const parsed = JSON.parse(trimmed);
      if (typeof parsed?.qr_token === "string") return parsed.qr_token.trim();
      if (typeof parsed?.token === "string") return parsed.token.trim();
    } catch {
      // fall through
    }
  }
  return trimmed;
}

const ADMIN_SCAN_ROLES = new Set(["super_admin", "admin", "hr_admin", "branch_admin", "manager"]);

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
      event_type = "auto",
      location_id = null,
    } = await req.json();

    if (typeof qr_payload !== "string" || !qr_payload.trim()) {
      return json({ error: "QR code value is required" }, 400);
    }
    if (!["auto", "check_in", "check_out"].includes(event_type)) {
      return json({ error: "Invalid event_type" }, 400);
    }

    const { data: scanner } = await admin
      .from("profiles")
      .select("id, org_id, branch_id, role, account_status, full_name")
      .eq("id", userRes.user.id)
      .single();

    if (!scanner || scanner.account_status !== "active" || !ADMIN_SCAN_ROLES.has(scanner.role)) {
      return json({ error: "Only active Admins or Managers can scan employee QR badges" }, 403);
    }

    const { data: orgRow } = await admin
      .from("organizations")
      .select("attendance_modes")
      .eq("id", scanner.org_id)
      .single();

    if (orgRow?.attendance_modes && orgRow.attendance_modes.qr_scan === false) {
      return json({ error: "QR Badge Attendance is currently disabled by Super Admin.", code: "MODE_DISABLED" }, 403);
    }

    const rawTrimmed = qr_payload.trim();
    let staff: any = null;
    let dynamicConsume: { tokenHash: string; expIso: string } | null = null;

    if (rawTrimmed.startsWith("GWATT:v2:")) {
      const bodyStr = rawTrimmed.slice("GWATT:v2:".length);
      const parts = bodyStr.split(".");
      if (parts.length !== 4) return json({ error: "Malformed live QR code" }, 400);
      const [uid, expStr, nonce, sig] = parts;
      const expSec = Number(expStr);
      if (!uid || !Number.isFinite(expSec) || !nonce || !sig) {
        return json({ error: "Invalid live QR payload" }, 400);
      }

      const expectedSig = await signPayload(serviceKey, `EMP|${uid}.${expStr}.${nonce}`);
      if (!constantTimeEq(sig, expectedSig)) {
        return json({ error: "Unverified QR badge signature", code: "INVALID_QR_SIGNATURE" }, 403);
      }
      if (expSec < Math.floor(Date.now() / 1000)) {
        return json(
          { error: "This QR screenshot/code has expired (90s limit). Ask employee to show their live badge.", code: "QR_EXPIRED" },
          410
        );
      }

      const tokenHash = await sha256Hex(rawTrimmed);
      const { data: usedBefore } = await admin
        .from("qr_consumed_tokens")
        .select("token_hash")
        .eq("token_hash", tokenHash)
        .maybeSingle();

      if (usedBefore) {
        return json(
          { error: "This live QR code was already used once. Wait for the next code refresh.", code: "QR_REPLAY_BLOCKED" },
          409
        );
      }

      dynamicConsume = { tokenHash, expIso: new Date(expSec * 1000).toISOString() };

      const { data: staffById } = await admin
        .from("profiles")
        .select("id, org_id, branch_id, full_name, employee_code, account_status, branches(name), departments(name)")
        .eq("org_id", scanner.org_id)
        .eq("id", uid)
        .maybeSingle();
      staff = staffById;
    } else {
      if (orgRow?.attendance_modes?.strict_dynamic_qr === true) {
        return json(
          {
            error: "Anti-Screenshot Lock is ON. Static QR codes are blocked; scan the employee's live refreshing QR badge.",
            code: "DYNAMIC_QR_REQUIRED",
          },
          403
        );
      }

      const token = extractQrToken(rawTrimmed);
      if (!token) return json({ error: "Unrecognized QR format" }, 400);

      // Match by unique qr_token first (or uuid fallback if legacy code)
      const { data: staffByToken } = await admin
        .from("profiles")
        .select("id, org_id, branch_id, full_name, employee_code, account_status, branches(name), departments(name)")
        .eq("org_id", scanner.org_id)
        .eq("qr_token", token)
        .maybeSingle();

      staff = staffByToken;
      if (!staff && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(token)) {
        const { data: staffById } = await admin
          .from("profiles")
          .select("id, org_id, branch_id, full_name, employee_code, account_status, branches(name), departments(name)")
          .eq("org_id", scanner.org_id)
          .eq("id", token)
          .maybeSingle();
        staff = staffById;
      }
    }

    if (dynamicConsume && staff) {
      const { error: replayErr } = await admin.from("qr_consumed_tokens").insert({
        token_hash: dynamicConsume.tokenHash,
        org_id: scanner.org_id,
        user_id: staff.id,
        mode: "employee",
        expires_at: dynamicConsume.expIso,
      });
      if (replayErr) {
        return json(
          { error: "This live QR code was already scanned. Wait for the employee badge to refresh.", code: "QR_REPLAY_BLOCKED" },
          409
        );
      }
    }

    if (!staff) {
      return json({ error: "Invalid QR badge: employee not found in your organization" }, 404);
    }
    if (staff.account_status !== "active") {
      return json({ error: `${staff.full_name}'s account is ${staff.account_status} and cannot mark attendance` }, 403);
    }
    if (scanner.role === "branch_admin" && scanner.branch_id && staff.branch_id && scanner.branch_id !== staff.branch_id) {
      return json({ error: `${staff.full_name} belongs to another branch` }, 403);
    }

    const serverNow = new Date();
    const { workDate, minutesOfDay } = getIstDateAndMinutes(serverNow);

    const { data: existingDay } = await admin
      .from("attendance_days")
      .select("*")
      .eq("user_id", staff.id)
      .eq("work_date", workDate)
      .maybeSingle();

    let resolvedEventType: "check_in" | "check_out" = "check_in";
    if (event_type === "auto") {
      if (existingDay?.first_check_in_at) {
        const lastStamp = existingDay.last_check_out_at
          ? new Date(existingDay.last_check_out_at)
          : new Date(existingDay.first_check_in_at);
        const secondsSinceLast = (serverNow.getTime() - lastStamp.getTime()) / 1000;
        if (secondsSinceLast < 120) {
          return json({
            ok: true,
            already_marked: true,
            event_type: existingDay.last_check_out_at ? "check_out" : "check_in",
            recorded_at: lastStamp.toISOString(),
            work_date: workDate,
            staff: {
              id: staff.id,
              full_name: staff.full_name,
              employee_code: staff.employee_code,
              branch_name: (staff as any).branches?.name ?? null,
              department_name: (staff as any).departments?.name ?? null,
            },
            day: existingDay,
            message: `${staff.full_name} was already marked moments ago.`,
          });
        }
        resolvedEventType = "check_out";
      }
    } else {
      resolvedEventType = event_type;
    }

    let resolvedLocationId: string | null = location_id;
    if (!resolvedLocationId) {
      const { data: empLoc } = await admin
        .from("employee_locations")
        .select("location_id")
        .eq("user_id", staff.id)
        .order("is_primary", { ascending: false })
        .limit(1)
        .maybeSingle();
      resolvedLocationId = empLoc?.location_id ?? null;
    }

    const { error: evtErr } = await admin.from("attendance_events").insert({
      org_id: scanner.org_id,
      user_id: staff.id,
      work_date: workDate,
      event_type: resolvedEventType,
      source: "qr_scan",
      recorded_at: serverNow.toISOString(),
      location_id: resolvedLocationId,
      liveness_passed: false,
      is_manual: false,
      marked_by: scanner.id,
    });
    if (evtErr) return json({ error: evtErr.message }, 500);

    const { data: shiftRows } = await admin.rpc("resolve_user_shift", {
      p_user_id: staff.id,
      p_work_date: workDate,
    });
    const shift = shiftRows?.[0];

    const { data: holidays } = await admin
      .from("holidays")
      .select("id")
      .eq("org_id", scanner.org_id)
      .eq("holiday_date", workDate)
      .eq("is_optional", false)
      .or(`branch_id.is.null,branch_id.eq.${staff.branch_id ?? "00000000-0000-0000-0000-000000000000"}`);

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
      dayStatus = "incomplete";
    }

    const { data: dayRow, error: dayErr } = await admin
      .from("attendance_days")
      .upsert(
        {
          org_id: scanner.org_id,
          user_id: staff.id,
          work_date: workDate,
          shift_id: shift?.shift_id ?? null,
          first_check_in_at: firstCheckIn?.toISOString() ?? null,
          last_check_out_at: lastCheckOut?.toISOString() ?? null,
          worked_minutes: workedMinutes,
          overtime_minutes: overtimeMinutes,
          late_minutes: lateMinutes,
          status: dayStatus,
          is_extra_work: isExtraWork,
          last_updated_by: scanner.id,
        },
        { onConflict: "user_id,work_date" }
      )
      .select("*")
      .single();

    if (dayErr) return json({ error: dayErr.message }, 500);

    await admin.from("audit_logs").insert({
      org_id: scanner.org_id,
      actor_id: scanner.id,
      target_user_id: staff.id,
      action: "attendance.qr_scan",
      entity_type: "attendance_days",
      entity_id: dayRow.id,
      is_self_action: scanner.id === staff.id,
      new_values: { event_type: resolvedEventType, source: "qr_scan", status: dayStatus, worked_minutes: workedMinutes },
      reason: `QR badge scanned by ${scanner.full_name}`,
    });

    return json({
      ok: true,
      already_marked: false,
      event_type: resolvedEventType,
      recorded_at: serverNow.toISOString(),
      work_date: workDate,
      staff: {
        id: staff.id,
        full_name: staff.full_name,
        employee_code: staff.employee_code,
        branch_name: (staff as any).branches?.name ?? null,
        department_name: (staff as any).departments?.name ?? null,
      },
      day: dayRow,
    });
  } catch (err) {
    return json({ error: err instanceof Error ? err.message : "Unexpected error" }, 500);
  }
});
