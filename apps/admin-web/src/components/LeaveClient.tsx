"use client";

import { useEffect, useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { createClient } from "@/lib/supabase/client";
import { formatDisplayDate } from "@/lib/time";
import {
  Badge,
  Button,
  EmptyState,
  ErrorState,
  Field,
  Input,
  SectionCard,
  SegmentedTabs,
  Select,
  TableCard,
} from "@/components/ui";

export function LeaveClient({ adminProfile, requests, leaveTypes, balances, staff, year }: any) {
  const router = useRouter();
  const supabase = createClient();
  const [tab, setTab] = useState<"queue" | "calendar" | "balances" | "types">("queue");
  const [adjUser, setAdjUser] = useState(staff[0]?.id ?? "");
  const [adjType, setAdjType] = useState(leaveTypes[0]?.id ?? "");
  const [adjDelta, setAdjDelta] = useState("1");
  const [newTypeName, setNewTypeName] = useState("");
  const [newTypeCode, setNewTypeCode] = useState("");
  const [newTypeQuota, setNewTypeQuota] = useState("12");
  const [notice, setNotice] = useState<{ type: "info" | "error"; text: string } | null>(null);
  const [balancesList, setBalancesList] = useState<any[]>(balances);
  const [typesList, setTypesList] = useState<any[]>(leaveTypes);
  const [, startTransition] = useTransition();

  useEffect(() => {
    setBalancesList(balances);
    setTypesList(leaveTypes);
  }, [balances, leaveTypes]);

  async function applyAdjustment(e: React.FormEvent) {
    e.preventDefault();
    const delta = Number(adjDelta);
    if (!adjUser || !adjType || Number.isNaN(delta)) return;
    setNotice(null);

    const { data: existing, error: selErr } = await supabase
      .from("leave_balances")
      .select("id, adjustments, available_balance")
      .eq("user_id", adjUser)
      .eq("leave_type_id", adjType)
      .eq("leave_year", year)
      .maybeSingle();

    if (selErr) {
      setNotice({ type: "error", text: selErr.message });
      return;
    }

    if (existing) {
      const nextAdj = Number(existing.adjustments) + delta;
      const { error } = await supabase.from("leave_balances").update({ adjustments: nextAdj }).eq("id", existing.id);
      if (error) {
        setNotice({ type: "error", text: error.message });
        return;
      }
      setBalancesList((prev) =>
        prev.map((b) =>
          b.id === existing.id
            ? { ...b, adjustments: nextAdj, available_balance: Number(b.available_balance ?? 0) + delta }
            : b
        )
      );
    } else {
      const lt = typesList.find((l: any) => l.id === adjType);
      const { error } = await supabase.from("leave_balances").insert({
        org_id: adminProfile.org_id,
        user_id: adjUser,
        leave_type_id: adjType,
        leave_year: year,
        credited: lt?.yearly_quota ?? 0,
        adjustments: delta,
      });
      if (error) {
        setNotice({ type: "error", text: error.message });
        return;
      }
    }
    setNotice({ type: "info", text: "Updated worker's leave days." });
    startTransition(() => router.refresh());
  }

  async function addLeaveType(e: React.FormEvent) {
    e.preventDefault();
    if (!newTypeName || !newTypeCode) return;
    const quota = Number(newTypeQuota) || 12;
    const { data, error } = await supabase
      .from("leave_types")
      .insert({
        org_id: adminProfile.org_id,
        name: newTypeName.trim(),
        code: newTypeCode.trim().toUpperCase(),
        yearly_quota: quota,
      })
      .select()
      .single();
    if (error) {
      setNotice({ type: "error", text: error.message });
      return;
    }
    if (data) setTypesList((prev) => [...prev, data]);
    setNewTypeName("");
    setNewTypeCode("");
    setNotice({ type: "info", text: "Added new leave type." });
    startTransition(() => router.refresh());
  }

  const approvedLeaves = requests.filter((r: any) => r.status === "approved");

  return (
    <div className="space-y-6">
      {notice &&
        (notice.type === "error" ? (
          <ErrorState message={notice.text} />
        ) : (
          <div className="rounded-[0.75rem] border border-[var(--border)] bg-[var(--primary-soft)] px-4 py-2.5 text-[0.8125rem] text-[var(--primary)] font-medium">
            {notice.text}
          </div>
        ))}

      <SegmentedTabs
        value={tab}
        onChange={setTab}
        tabs={[
          { id: "queue", label: "All Leave Requests", count: requests.length },
          { id: "calendar", label: "Approved Calendar", count: approvedLeaves.length },
          { id: "balances", label: `Balances (${year})` },
          { id: "types", label: "Leave Types", count: typesList.length },
        ]}
      />

      {tab === "queue" && (
        <TableCard>
          <table className="w-full text-left text-[0.8125rem]">
            <thead className="h-[2.5rem] bg-[var(--surface-muted)] border-b border-[var(--border)] text-[0.75rem] font-medium uppercase tracking-[0.04em] text-[var(--text-muted)]">
              <tr>
                <th className="px-4">Employee</th>
                <th className="px-4">Leave Type</th>
                <th className="px-4">Dates</th>
                <th className="px-4 text-right">Days</th>
                <th className="px-4">Status</th>
                <th className="px-4">Reason</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-[var(--border)] tabular-nums">
              {requests.map((r: any) => (
                <tr key={r.id} className="h-[2.75rem] hover:bg-[var(--surface-subtle)]/70">
                  <td className="px-4 font-medium text-[var(--text)]">{r.profiles?.full_name}</td>
                  <td className="px-4 text-[var(--text-secondary)]">{r.leave_types?.name}</td>
                  <td className="px-4 text-[var(--text-secondary)]">
                    {formatDisplayDate(r.start_date)} – {formatDisplayDate(r.end_date)}
                  </td>
                  <td className="px-4 text-right font-medium text-[var(--text)]">{r.working_days_count}</td>
                  <td className="px-4">
                    <Badge variant={r.status === "approved" ? "primary" : r.status === "pending" ? "warning" : "muted"}>
                      {r.status}
                    </Badge>
                  </td>
                  <td className="px-4 text-[var(--text-secondary)]">{r.reason}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </TableCard>
      )}

      {tab === "calendar" &&
        (approvedLeaves.length === 0 ? (
          <EmptyState message="No approved leave entries yet." />
        ) : (
          <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-3">
            {approvedLeaves.map((r: any) => (
              <SectionCard key={r.id} contentClassName="space-y-1.5">
                <div className="flex items-center justify-between gap-2">
                  <span className="text-[0.875rem] font-semibold text-[var(--text)]">{r.profiles?.full_name}</span>
                  <Badge variant="primary">{r.leave_types?.name}</Badge>
                </div>
                <div className="text-[0.75rem] text-[var(--text-secondary)] tabular-nums">
                  {formatDisplayDate(r.start_date)} to {formatDisplayDate(r.end_date)} ({r.working_days_count} days)
                </div>
              </SectionCard>
            ))}
          </div>
        ))}

      {tab === "balances" && (
        <div className="space-y-5">
          <SectionCard title="Adjust Employee Balance">
            <form onSubmit={applyAdjustment} className="grid grid-cols-1 sm:grid-cols-4 gap-3 items-end">
              <Field label="Employee">
                <Select value={adjUser} onChange={(e) => setAdjUser(e.target.value)}>
                  {staff.map((s: any) => (
                    <option key={s.id} value={s.id}>{s.full_name}</option>
                  ))}
                </Select>
              </Field>
              <Field label="Leave Type">
                <Select value={adjType} onChange={(e) => setAdjType(e.target.value)}>
                  {typesList.map((lt: any) => (
                    <option key={lt.id} value={lt.id}>{lt.name}</option>
                  ))}
                </Select>
              </Field>
              <Field label="Adjustment Days">
                <Input type="number" step="0.5" value={adjDelta} onChange={(e) => setAdjDelta(e.target.value)} />
              </Field>
              <Button type="submit" variant="primary" size="md">Update Balance</Button>
            </form>
          </SectionCard>

          <TableCard>
            <table className="w-full text-left text-[0.8125rem]">
              <thead className="h-[2.5rem] bg-[var(--surface-muted)] border-b border-[var(--border)] text-[0.75rem] font-medium uppercase tracking-[0.04em] text-[var(--text-muted)]">
                <tr>
                  <th className="px-4">Employee</th>
                  <th className="px-4">Leave Type</th>
                  <th className="px-4 text-right">Credited</th>
                  <th className="px-4 text-right">Carry Forward</th>
                  <th className="px-4 text-right">Adjusted</th>
                  <th className="px-4 text-right">Used</th>
                  <th className="px-4 text-right">Pending</th>
                  <th className="px-4 text-right">Available</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-[var(--border)] tabular-nums">
                {balancesList.map((b: any) => (
                  <tr key={b.id} className="h-[2.75rem] hover:bg-[var(--surface-subtle)]/70">
                    <td className="px-4 font-medium text-[var(--text)]">{b.profiles?.full_name}</td>
                    <td className="px-4 text-[var(--text-secondary)]">{b.leave_types?.name}</td>
                    <td className="px-4 text-right">{b.credited}</td>
                    <td className="px-4 text-right">{b.carried_forward}</td>
                    <td className="px-4 text-right">{b.adjustments}</td>
                    <td className="px-4 text-right">{b.used_approved}</td>
                    <td className="px-4 text-right">{b.pending_reserved}</td>
                    <td className="px-4 text-right font-semibold text-[var(--primary)]">{b.available_balance}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableCard>
        </div>
      )}

      {tab === "types" && (
        <div className="space-y-5">
          <SectionCard title="Add Leave Type">
            <form onSubmit={addLeaveType} className="grid grid-cols-1 sm:grid-cols-4 gap-3 items-end">
              <Field label="Name">
                <Input placeholder="e.g. Marriage Leave" value={newTypeName} onChange={(e) => setNewTypeName(e.target.value)} />
              </Field>
              <Field label="Short Code">
                <Input placeholder="e.g. ML" value={newTypeCode} onChange={(e) => setNewTypeCode(e.target.value)} />
              </Field>
              <Field label="Yearly Quota">
                <Input type="number" value={newTypeQuota} onChange={(e) => setNewTypeQuota(e.target.value)} />
              </Field>
              <Button type="submit" variant="primary" size="md">Add Type</Button>
            </form>
          </SectionCard>

          <div className="grid grid-cols-1 md:grid-cols-2 gap-3">
            {typesList.map((lt: any) => (
              <SectionCard key={lt.id} contentClassName="space-y-1">
                <div className="flex items-center justify-between">
                  <span className="text-[0.875rem] font-semibold text-[var(--text)]">{lt.name}</span>
                  <Badge variant="neutral">{lt.code}</Badge>
                </div>
                <div className="text-[0.75rem] text-[var(--text-secondary)]">
                  {lt.yearly_quota} days/year · Half day: {lt.half_day_allowed ? "Yes" : "No"} · Document:{" "}
                  {lt.document_required ? "Required" : "Optional"}
                </div>
              </SectionCard>
            ))}
          </div>
        </div>
      )}
    </div>
  );
}
