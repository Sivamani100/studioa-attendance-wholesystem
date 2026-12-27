import { createClient } from "@supabase/supabase-js";

/**
 * Bootstrap the first Super Admin account safely via Supabase Auth Admin API.
 * Never expose public sign-up for admin roles.
 *
 * Usage:
 *   $env:SUPABASE_URL="https://kolloiiwdphlutroydiw.supabase.co"
 *   $env:SUPABASE_SERVICE_ROLE_KEY="<your-service-role-key>"
 *   $env:ADMIN_EMAIL="superadmin@company.example"
 *   $env:ADMIN_PASSWORD="ChangeMe!Strong123"
 *   $env:ADMIN_NAME="Primary Super Admin"
 *   node scripts/bootstrap-admin.mjs
 */

const supabaseUrl = process.env.SUPABASE_URL ?? "https://kolloiiwdphlutroydiw.supabase.co";
const serviceKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
const email = process.env.ADMIN_EMAIL;
const password = process.env.ADMIN_PASSWORD;
const fullName = process.env.ADMIN_NAME ?? "Super Admin";
const employeeCode = process.env.ADMIN_EMPLOYEE_CODE ?? "EMP-0001";
const orgSlug = process.env.ORG_SLUG ?? "default-company";

if (!serviceKey || !email || !password) {
  console.error("Missing required env vars: SUPABASE_SERVICE_ROLE_KEY, ADMIN_EMAIL, ADMIN_PASSWORD");
  process.exit(1);
}

const admin = createClient(supabaseUrl, serviceKey, {
  auth: { autoRefreshToken: false, persistSession: false },
});

async function main() {
  const { data: org, error: orgErr } = await admin
    .from("organizations")
    .select("id, name")
    .eq("slug", orgSlug)
    .single();
  if (orgErr || !org) throw new Error(`Organization '${orgSlug}' not found: ${orgErr?.message}`);

  const { data: branch } = await admin
    .from("branches")
    .select("id")
    .eq("org_id", org.id)
    .order("created_at", { ascending: true })
    .limit(1)
    .maybeSingle();

  const { data: location } = await admin
    .from("locations")
    .select("id")
    .eq("org_id", org.id)
    .order("created_at", { ascending: true })
    .limit(1)
    .maybeSingle();

  const { data: existingList } = await admin.auth.admin.listUsers();
  const existingUser = existingList?.users?.find((u) => u.email?.toLowerCase() === email.toLowerCase());

  let userId;
  if (existingUser) {
    userId = existingUser.id;
    await admin.auth.admin.updateUserById(userId, {
      password,
      email_confirm: true,
      app_metadata: { user_role: "super_admin", org_id: org.id },
    });
    console.log(`Updated existing auth user: ${email} (${userId})`);
  } else {
    const { data: created, error: createErr } = await admin.auth.admin.createUser({
      email,
      password,
      email_confirm: true,
      app_metadata: { user_role: "super_admin", org_id: org.id },
      user_metadata: { full_name: fullName },
    });
    if (createErr || !created.user) throw new Error(`Failed to create auth user: ${createErr?.message}`);
    userId = created.user.id;
    console.log(`Created auth user: ${email} (${userId})`);
  }

  const { error: profErr } = await admin.from("profiles").upsert(
    {
      id: userId,
      org_id: org.id,
      branch_id: branch?.id ?? null,
      employee_code: employeeCode,
      full_name: fullName,
      email,
      role: "super_admin",
      account_status: "active",
      approved_at: new Date().toISOString(),
      joining_date: new Date().toISOString().slice(0, 10),
    },
    { onConflict: "id" }
  );
  if (profErr) throw new Error(`Failed to upsert profile: ${profErr.message}`);

  if (location) {
    await admin
      .from("employee_locations")
      .upsert(
        { org_id: org.id, user_id: userId, location_id: location.id, is_primary: true },
        { onConflict: "user_id,location_id" }
      );
  }

  await admin.from("audit_logs").insert({
    org_id: org.id,
    actor_id: userId,
    target_user_id: userId,
    action: "admin.bootstrap",
    entity_type: "profile",
    entity_id: userId,
    new_values: { role: "super_admin", account_status: "active", email },
    reason: "Initial super admin bootstrap script",
  });

  console.log(`Super admin ready for '${org.name}': ${email}`);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
