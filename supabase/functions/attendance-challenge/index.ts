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

const CHALLENGES = ["blink"] as const;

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
    const { lat, lng, accuracy_m, is_mocked = false, event_type = "check_in" } = await req.json();

    if (typeof lat !== "number" || typeof lng !== "number") {
      return json({ error: "Valid GPS coordinates (lat, lng) are required" }, 400);
    }
    if (!["check_in", "check_out"].includes(event_type)) {
      return json({ error: "Invalid event_type" }, 400);
    }
    if (typeof accuracy_m === "number" && accuracy_m > 100) {
      return json(
        {
          error: "GPS accuracy is worse than 100m. Please move near a window or outdoors and retry.",
          code: "GPS_ACCURACY_TOO_LOW",
          accuracy_m,
        },
        422
      );
    }

    const { data: profile, error: profErr } = await admin
      .from("profiles")
      .select("id, org_id, account_status")
      .eq("id", userRes.user.id)
      .single();

    if (profErr || !profile) return json({ error: "Profile not found" }, 404);
    if (profile.account_status !== "active") {
      return json({ error: `Account is ${profile.account_status} and cannot mark attendance` }, 403);
    }

    const { data: orgRow } = await admin
      .from("organizations")
      .select("attendance_modes")
      .eq("id", profile.org_id)
      .single();

    if (orgRow?.attendance_modes && orgRow.attendance_modes.gps_face === false) {
      return json(
        { error: "Self Check-In (GPS + Face) is disabled by Super Admin policy.", code: "MODE_DISABLED" },
        403
      );
    }

    if (is_mocked === true) {
      await admin.from("audit_logs").insert({
        org_id: profile.org_id,
        actor_id: profile.id,
        target_user_id: profile.id,
        action: "security.mock_gps_blocked",
        entity_type: "attendance_challenges",
        new_values: { event_type, lat, lng },
      });
      return json(
        { error: "Mock / Fake GPS location detected. Disable mock location apps and retry.", code: "MOCK_GPS_DETECTED" },
        403
      );
    }

    const { data: activeFace } = await admin
      .from("face_enrollments")
      .select("id")
      .eq("user_id", profile.id)
      .eq("status", "active")
      .not("embedding", "is", null)
      .limit(1)
      .maybeSingle();

    if (!activeFace) {
      const { data: pendingFace } = await admin
        .from("face_enrollments")
        .select("id")
        .eq("user_id", profile.id)
        .eq("status", "pending")
        .limit(1)
        .maybeSingle();

      return json(
        {
          error: pendingFace
            ? "Your face scan is waiting for Admin approval in Approvals Queue."
            : "No active face template found for your account. Complete a 3-angle face scan first.",
          code: "NO_ACTIVE_FACE_ENROLLMENT",
          has_pending_reenrollment: Boolean(pendingFace),
        },
        403
      );
    }

    const { data: rpcLocations, error: locErr } = await admin.rpc("check_location_distance", {
      p_user_id: profile.id,
      p_lat: lat,
      p_lng: lng,
    });

    if (locErr) return json({ error: locErr.message }, 500);

    let locations = (rpcLocations ?? []) as Array<{
      location_id: string;
      location_name: string;
      latitude: number;
      longitude: number;
      radius_meters: number;
      distance_meters: number;
      within_radius: boolean;
    }>;

    // Also evaluate all active organization locations so new pins work even before employee_locations assignment
    if (!locations.some((l) => l.within_radius)) {
      const { data: orgLocs } = await admin
        .from("locations")
        .select("id, name, latitude, longitude, radius_meters")
        .eq("org_id", profile.org_id)
        .eq("is_active", true);

      if (orgLocs && orgLocs.length > 0) {
        const computed = orgLocs
          .map((l) => {
            const dist = haversineMeters(lat, lng, Number(l.latitude), Number(l.longitude));
            const rad = Number(l.radius_meters) || 120;
            return {
              location_id: l.id,
              location_name: l.name,
              latitude: Number(l.latitude),
              longitude: Number(l.longitude),
              radius_meters: rad,
              distance_meters: dist,
              within_radius: dist <= rad,
            };
          })
          .sort((a, b) => Number(b.within_radius) - Number(a.within_radius) || a.distance_meters - b.distance_meters);
        if (computed.length > 0 && (computed[0].within_radius || locations.length === 0)) {
          locations = computed;
        }
      }
    }

    if (!locations || locations.length === 0) {
      return json(
        { error: "No active office locations are configured for your company. Contact HR or your admin.", code: "NO_ASSIGNED_LOCATION" },
        422
      );
    }

    const closest = locations[0];
    if (!closest.within_radius) {
      return json(
        {
          error: `You are ${Math.round(closest.distance_meters)}m away from ${closest.location_name} (allowed radius: ${closest.radius_meters}m).`,
          code: "OUTSIDE_GEOFENCE",
          closest_location: closest,
        },
        403
      );
    }

    const challengeType = CHALLENGES[Math.floor(Math.random() * CHALLENGES.length)];
    const nonceBytes = new Uint8Array(16);
    crypto.getRandomValues(nonceBytes);
    const nonce = Array.from(nonceBytes)
      .map((b) => b.toString(16).padStart(2, "0"))
      .join("");

    const expiresAt = new Date(Date.now() + 60 * 1000).toISOString();

    const { data: challenge, error: chErr } = await admin
      .from("attendance_challenges")
      .insert({
        org_id: profile.org_id,
        user_id: profile.id,
        location_id: closest.location_id,
        event_type,
        challenge_type: challengeType,
        nonce,
        gps_lat: lat,
        gps_lng: lng,
        gps_accuracy_m: accuracy_m ?? null,
        distance_meters: closest.distance_meters,
        expires_at: expiresAt,
      })
      .select("id, challenge_type, nonce, expires_at")
      .single();

    if (chErr) return json({ error: chErr.message }, 500);

    return json({
      ok: true,
      challenge_id: challenge.id,
      challenge_type: challenge.challenge_type,
      nonce: challenge.nonce,
      expires_at: challenge.expires_at,
      location: closest,
    });
  } catch (err) {
    return json({ error: err instanceof Error ? err.message : "Unexpected error" }, 500);
  }
});
