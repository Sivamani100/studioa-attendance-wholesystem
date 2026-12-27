import * as React from "react";
import Link from "next/link";
import { cn } from "./cn";

export function ActionCard({
  href,
  icon: Icon,
  title,
  description,
  attention = false,
  className,
}: {
  href: string;
  icon: React.ComponentType<{ className?: string }>;
  title: string;
  description: string;
  attention?: boolean;
  className?: string;
}) {
  return (
    <Link
      href={href}
      prefetch={true}
      className={cn(
        "min-h-[4.5rem] rounded-[0.75rem] border border-[var(--border)] bg-[var(--surface)] px-4 py-3 flex items-center gap-3",
        "transition-[border-color,background-color] duration-150 ease-out hover:border-[var(--soft-border)] hover:bg-[var(--surface-muted)]",
        "focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[var(--primary)]",
        className
      )}
    >
      <div
        className={cn(
          "h-10 w-10 rounded-[0.5rem] flex items-center justify-center shrink-0",
          attention
            ? "bg-[var(--accent-soft)] text-[var(--accent-text)] border border-[var(--accent-border)]"
            : "bg-[var(--primary-soft)] text-[var(--link)] border border-[var(--soft-border)]"
        )}
      >
        <Icon className="h-4 w-4" />
      </div>
      <div className="min-w-0">
        <div className="text-[0.9375rem] font-semibold text-[var(--text)] truncate">{title}</div>
        <div className="text-[0.8125rem] text-[var(--muted)] truncate">{description}</div>
      </div>
    </Link>
  );
}

export function StatCard({
  label,
  value,
  detail,
  icon: Icon,
  dangerValue = false,
  accentDetail = false,
  className,
}: {
  label: string;
  value: React.ReactNode;
  detail: string;
  icon?: React.ComponentType<{ className?: string }>;
  dangerValue?: boolean;
  accentDetail?: boolean;
  className?: string;
}) {
  return (
    <div
      className={cn(
        "min-h-[7rem] rounded-[0.75rem] border border-[var(--border)] bg-[var(--surface)] p-4 flex flex-col justify-between gap-2",
        className
      )}
    >
      <div className="flex items-center justify-between gap-2">
        <span className="text-[0.8125rem] font-medium text-[var(--muted)] truncate">{label}</span>
        {Icon && <Icon className="h-4 w-4 text-[var(--muted)] shrink-0" />}
      </div>
      <div
        className={cn(
          "stat-number-fluid tabular-nums",
          dangerValue ? "text-[var(--danger-text)]" : "text-[var(--text)]"
        )}
      >
        {value}
      </div>
      <div
        className={cn(
          "text-[0.75rem] truncate",
          accentDetail ? "text-[var(--accent-text)] font-medium" : "text-[var(--secondary)]"
        )}
      >
        {detail}
      </div>
    </div>
  );
}

export function SectionCard({
  title,
  subtitle,
  action,
  children,
  className,
  contentClassName,
}: {
  title?: React.ReactNode;
  subtitle?: string;
  action?: React.ReactNode;
  children: React.ReactNode;
  className?: string;
  contentClassName?: string;
}) {
  return (
    <section
      className={cn(
        "rounded-[0.75rem] border border-[var(--border)] bg-[var(--surface)] p-4 sm:p-5",
        className
      )}
    >
      {(title || action) && (
        <div className="flex flex-wrap items-center justify-between gap-3 mb-4">
          <div className="min-w-0">
            {title && <h2 className="text-[0.9375rem] font-semibold text-[var(--text)]">{title}</h2>}
            {subtitle && <p className="text-[0.8125rem] text-[var(--muted)] mt-0.5">{subtitle}</p>}
          </div>
          {action && <div className="shrink-0">{action}</div>}
        </div>
      )}
      <div className={contentClassName}>{children}</div>
    </section>
  );
}
