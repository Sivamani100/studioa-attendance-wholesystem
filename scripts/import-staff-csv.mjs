import fs from "node:fs";
import path from "node:path";
import { createClient } from "@supabase/supabase-js";

/**
 * Bulk HR staff CSV importer.
 * Invites staff via Supabase Auth and pre-fills their profiles (Pending face capture & approval).
 *
 * CSV columns: employee_code,full_name,email,phone,branch_code,department_code,joining_date
 *
 * Usage:
 *   $env:SUPABASE_SERVICE_ROLE_KEY="<your-service-role-key>"
 *   node scripts/import-staff-csv.mjs scripts/sample-staff.csv
 */

const csvPath = process.argv[2];
const supabaseUrl = process.env.SUPABASE_URL ?? "https://kolloiiwdphlutroydiw.supabase.co";
const serviceKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
const orgSlug = process.env.ORG_SLUG ?? "default-company";

if (!csvPath || !serviceKey) {
  console.error("Usage: SUPABASE_SERVICE_ROLE_KEY=... node scripts/import-staff-csv.mjs <path-to-csv>");
  process.exit(1);
}

const admin = createClient(supabaseUrl, serviceKey, {
  auth: { autoRefreshToken: false, persistSession: false },
});

function parseCsv(content) {
  const lines = content
    .split(/\r?\n/)
    .map((l) => l.trim())
    .filter(Boolean);
  const headers = lines[0].split(",").map((h) => h.trim());
  return lines.slice(1).map((line) => {
    const cols = line.split(",").map((c) => c.trim());
    return Object.fromEntries(headers.map((h, i) => [h, cols[i] ?? ""]));
  });
}

async function main() {
  const raw = fs.readFileSync(path.resolve(csvPath), "utf8");
  const rows = parseCsv(raw);

  const { data: org } = await admin.from("organizations").select("id").eq("slug", orgSlug).single();
  if (!org) throw new Error(`Org '${orgSlug}' not found`);

  const { data: branches } = await admin.from("branches").select("id, code").eq("org_id", org.id);
  const { data: departments } = await admin.from("departments").select("id, code").eq("org_id", org.id);

  const branchMap = new Map((branches ?? []).map((b) => [b.code.toUpperCase(), b.id]));
  const deptMap = new Map((departments ?? []).map((d) => [(d.code ?? "").toUpperCase(), d.id]));

  let invited = 0;
  let failed = 0;

  for (const row of rows) {
    try {
      const { data: inviteData, error: inviteErr } = await admin.auth.admin.inviteUserByEmail(row.email, {
        data: { full_name: row.full_name, employee_code: row.employee_code },
      });
      if (inviteErr || !inviteData.user) {
        throw new Error(inviteErr?.message ?? "Invite failed");
      }

      const { error: profErr } = await admin.from("profiles").upsert(
        {
          id: inviteData.user.id,
          org_id: org.id,
          branch_id: branchMap.get((row.branch_code ?? "").toUpperCase()) ?? null,
          department_id: deptMap.get((row.department_code ?? "").toUpperCase()) ?? null,
          employee_code: row.employee_code || null,
          full_name: row.full_name,
          email: row.email,
          phone: row.phone || null,
          joining_date: row.joining_date || null,
          role: "employee",
          account_status: "pending",
        },
        { onConflict: "id" }
      );
      if (profErr) throw new Error(profErr.message);

      invited++;
      console.log(`Invited: ${row.employee_code} - ${row.full_name} <${row.email}>`);
    } catch (err) {
      failed++;
      console.error(`Failed (${row.email}): ${err.message}`);
    }
  }

  console.log(`Done. Invited: ${invited}, Failed: ${failed}`);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
