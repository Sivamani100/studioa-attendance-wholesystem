"use client";

import * as React from "react";
import { CheckCircle2, AlertCircle, X } from "lucide-react";

export interface ToastItem {
  id: string;
  message: string;
  tone?: "success" | "error" | "info";
  onUndo?: () => void;
}

const ToastContext = React.createContext<{
  toast: (opts: Omit<ToastItem, "id">) => void;
}>({
  toast: () => {},
});

export function useToast() {
  return React.useContext(ToastContext);
}

export function ToastProvider({ children }: { children: React.ReactNode }) {
  const [items, setItems] = React.useState<ToastItem[]>([]);

  const dismiss = React.useCallback((id: string) => {
    setItems((prev) => prev.filter((t) => t.id !== id));
  }, []);

  const toast = React.useCallback(
    (opts: Omit<ToastItem, "id">) => {
      const id = `${Date.now()}-${Math.random().toString(36).slice(2, 7)}`;
      setItems((prev) => [...prev.slice(-3), { ...opts, id }]);
      setTimeout(() => {
        dismiss(id);
      }, 5000);
    },
    [dismiss]
  );

  return (
    <ToastContext.Provider value={{ toast }}>
      {children}
      <div
        aria-live="polite"
        className="fixed bottom-4 right-4 z-[60] flex flex-col gap-2 max-w-[calc(100vw-2rem)] sm:w-96 pointer-events-none"
      >
        {items.map((item) => {
          const isErr = item.tone === "error";
          return (
            <div
              key={item.id}
              className="pointer-events-auto rounded-[0.75rem] border border-[var(--border)] bg-[var(--surface)] px-4 py-3 shadow-lg flex items-center justify-between gap-3 text-[0.875rem]"
            >
              <div className="flex items-center gap-2 min-w-0">
                {isErr ? (
                  <AlertCircle className="h-4 w-4 text-[var(--danger)] shrink-0" />
                ) : (
                  <CheckCircle2 className="h-4 w-4 text-[var(--primary)] shrink-0" />
                )}
                <span className="text-[var(--text)] truncate">{item.message}</span>
              </div>
              <div className="flex items-center gap-2 shrink-0">
                {item.onUndo && (
                  <button
                    type="button"
                    onClick={() => {
                      item.onUndo?.();
                      dismiss(item.id);
                    }}
                    className="h-[1.75rem] px-2.5 rounded-[0.5rem] bg-[var(--primary-soft)] text-[var(--link)] text-[0.8125rem] font-medium hover:opacity-90 cursor-pointer"
                  >
                    Undo
                  </button>
                )}
                <button
                  type="button"
                  onClick={() => dismiss(item.id)}
                  aria-label="Dismiss"
                  className="text-[var(--muted)] hover:text-[var(--text)] cursor-pointer"
                >
                  <X className="h-4 w-4" />
                </button>
              </div>
            </div>
          );
        })}
      </div>
    </ToastContext.Provider>
  );
}

