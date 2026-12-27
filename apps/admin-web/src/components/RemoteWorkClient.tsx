"use client";

import { useEffect, useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { createClient } from "@/lib/supabase/client";
import { formatDisplayDate } from "@/lib/time";
import { Badge, Button, EmptyState, ErrorState, FilterChip, TableCard } from "@/components/ui";

const TYPE_LABELS: Record<string, string> = {
  wfh: "Work From Home",
  on_duty: "On Duty",
  field_visit: "Field Visit",
};

export function RemoteWorkClient({ adminProfile, requests }: any) {
  const router = useRouter();
  const supabase = createClient();
  const [filter, setFilter] = useState("all");
  const [notice, setNotice] = useState<{ type: "info" | "error"; text: string } | null>(null);
  const [items, setItems] = useState<any[]>(requests);
  const [, startTransition] = useTransition();

  useEffect(() => {
    setItems(requests);
  }, [requests]);

  const filtered = items.filter((r: any) => filter === "all" || r.request_type === filter);

  async function decide(id: string, status: "approved" | "rejected") {
    const prev = items;
    setItems((curr) => curr.map((r) => (r.id === id ? { ...r, status } : r)));
    setNotice({ type: "info", text: `Request ${status}.` });

    const { error } = await supabase
      .from("remote_work_requests")
      .update({ status, reviewed_by: adminProfile.id, reviewed_at: new Date().toISOString() })
      .eq("id", id);

    if (error) {
      setItems(prev);
      setNotice({ type: "error", text: error.message });
      return;
    }
    startTransition(() => router.refresh());
  }

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h2 className="text-[0.875rem] font-semibold text-[var(--text)]">WFH &amp; Field Work Requests</h2>
          <p className="text-[0.75rem] text-[var(--text-muted)]">Approve or reject work-from-home and client site visit requests</p>
        </div>
        <div className="flex flex-wrap gap-2">
          {[
            { id: "all", label: "All" },
            { id: "wfh", label: "Work From Home" },
            { id: "on_duty", label: "On Duty" },
            { id: "field_visit", label: "Field Visit" },
          ].map((t) => (
            <FilterChip key={t.id} label={t.label} active={filter === t.id} onClick={() => setFilter(t.id)} />
          ))}
        </div>
      </div>

      {notice &&
        (notice.type === "error" ? (
          <ErrorState message={notice.text} />
        ) : (
          <div className="rounded-[0.75rem] border border-[var(--border)] bg-[var(--primary-soft)] px-4 py-2.5 text-[0.8125rem] text-[var(--primary)] font-medium">
            {notice.text}
          </div>
        ))}

      {filtered.length === 0 ? (
        <EmptyState message="No WFH or field visit requests in this view." />
      ) : (
        <TableCard>
          <table className="w-full text-left text-[0.8125rem]">
            <thead className="h-[2.5rem] bg-[var(--surface-muted)] border-b border-[var(--border)] text-[0.75rem] font-medium uppercase tracking-[0.04em] text-[var(--text-muted)]">
              <tr>
                <th className="px-4">Employee</th>
                <th className="px-4">Type</th>
                <th className="px-4">Dates</th>
                <th className="px-4">Location</th>
                <th className="px-4">Reason</th>
                <th className="px-4">Status</th>
                <th className="px-4 text-right">Actions</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-[var(--border)] tabular-nums">
              {filtered.map((r: any) => (
                <tr key={r.id} className="h-[3.5rem] hover:bg-[var(--surface-subtle)]/70">
                  <td className="px-4">
                    <div className="font-medium text-[var(--text)]">{r.profiles?.full_name}</div>
                    <div className="text-[0.75rem] text-[var(--text-muted)]">
                      <span className="font-mono">{r.profiles?.employee_code}</span> · {r.profiles?.branches?.name}
                    </div>
                  </td>
                  <td className="px-4">
                    <Badge variant="neutral">{TYPE_LABELS[r.request_type] ?? r.request_type}</Badge>
                  </td>
                  <td className="px-4 text-[var(--text-secondary)]">
                    {formatDisplayDate(r.start_date)} – {formatDisplayDate(r.end_date)}
                  </td>
                  <td className="px-4 text-[var(--text-secondary)]">{r.client_or_site || r.location_note || "—"}</td>
                  <td className="px-4 text-[var(--text-secondary)]">{r.reason}</td>
                  <td className="px-4">
                    <Badge variant={r.status === "approved" ? "primary" : r.status === "pending" ? "warning" : "muted"}>
                      {r.status}
                    </Badge>
                  </td>
                  <td className="px-4 text-right">
                    {r.status === "pending" ? (
                      <div className="inline-flex gap-1.5">
                        <Button size="sm" variant="danger" onClick={() => decide(r.id, "rejected")}>Reject</Button>
                        <Button size="sm" variant="primary" onClick={() => decide(r.id, "approved")}>Approve</Button>
                      </div>
                    ) : (
                      <span className="text-[0.75rem] text-[var(--text-muted)]">Reviewed</span>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </TableCard>
      )}
    </div>
  );
}
