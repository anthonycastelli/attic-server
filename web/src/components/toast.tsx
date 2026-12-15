import { createContext, type ReactNode, useCallback, useContext, useState } from "react";

type Kind = "info" | "error";
interface Toast { id: number; message: string; kind: Kind; leaving: boolean }

const ToastContext = createContext<(message: string, kind?: Kind) => void>(() => {});

/// Shows a short message at the bottom of the window that goes away on its own.
export const useToast = () => useContext(ToastContext);

let nextID = 1;

export function ToastProvider({ children }: { children: ReactNode }) {
  const [toasts, setToasts] = useState<Toast[]>([]);
  const remove = useCallback((id: number) => setToasts((all) => all.filter((t) => t.id !== id)), []);
  const show = useCallback((message: string, kind: Kind = "info") => {
    const id = nextID++;
    setToasts((all) => [...all, { id, message, kind, leaving: false }]);
    setTimeout(() => setToasts((all) => all.map((t) => (t.id === id ? { ...t, leaving: true } : t))), 5200);
    setTimeout(() => remove(id), 5600);
  }, [remove]);

  return (
    <ToastContext.Provider value={show}>
      {children}
      {toasts.length > 0 && (
        <div className="toasts" role="status" aria-live="polite">
          {toasts.map((t) => (
            <div key={t.id} className={`toast ${t.kind}${t.leaving ? " leaving" : ""}`}>
              <span>{t.message}</span>
              <button type="button" className="ghost" aria-label="Dismiss" onClick={() => remove(t.id)}>×</button>
            </div>
          ))}
        </div>
      )}
    </ToastContext.Provider>
  );
}
