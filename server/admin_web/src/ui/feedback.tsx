// Toasts for the result of a write, and a confirmation dialog for destructive
// ones. `act` runs a write, reports the result and then redraws.
import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { CircleAlert, CircleCheck } from "lucide-react";
import { errorText } from "../api/http";
import { Button } from "./controls";

interface ConfirmOptions {
  title: string;
  text?: string;
  confirmLabel: string;
  danger?: boolean;
}

interface ActOptions {
  confirm?: ConfirmOptions;
  after?: () => void | Promise<void>;
}

interface Feedback {
  toast(message: string, isError?: boolean): void;
  act(run: () => Promise<unknown>, options?: ActOptions): Promise<void>;
  busy: boolean;
}

const Context = createContext<Feedback | null>(null);

export function useFeedback(): Feedback {
  const value = useContext(Context);
  if (!value) throw new Error("FeedbackProvider is missing");
  return value;
}

interface Toast {
  id: number;
  message: string;
  isError: boolean;
}

export function FeedbackProvider({ children }: { children: ReactNode }) {
  const [toasts, setToasts] = useState<Toast[]>([]);
  const [pending, setPending] = useState<{ options: ConfirmOptions; resolve: (ok: boolean) => void } | null>(null);
  const [busy, setBusy] = useState(false);
  const nextId = useRef(1);
  const confirmButton = useRef<HTMLDivElement>(null);

  const toast = useCallback((message: string, isError = false) => {
    const id = nextId.current++;
    setToasts((list) => [...list.slice(-3), { id, message, isError }]);
    window.setTimeout(() => setToasts((list) => list.filter((item) => item.id !== id)), isError ? 8000 : 3500);
  }, []);

  const confirm = useCallback(
    (options: ConfirmOptions) => new Promise<boolean>((resolve) => setPending({ options, resolve })),
    [],
  );

  const act = useCallback(
    async (run: () => Promise<unknown>, options: ActOptions = {}) => {
      if (options.confirm && !(await confirm(options.confirm))) return;
      setBusy(true);
      try {
        await run();
        toast("Done.");
        if (options.after) await options.after();
      } catch (error) {
        toast("Refused: " + errorText(error), true);
      } finally {
        setBusy(false);
      }
    },
    [confirm, toast],
  );

  const settle = useCallback(
    (ok: boolean) => {
      pending?.resolve(ok);
      setPending(null);
    },
    [pending],
  );

  useEffect(() => {
    if (!pending) return undefined;
    confirmButton.current?.querySelector<HTMLButtonElement>("button")?.focus();
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") settle(false);
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, [pending, settle]);

  const value = useMemo(() => ({ toast, act, busy }), [toast, act, busy]);

  return (
    <Context.Provider value={value}>
      {children}
      <div className="toasts" role="status" aria-live="polite">
        {toasts.map((item) => (
          <div key={item.id} className={item.isError ? "toast toast-error" : "toast"}>
            {item.isError ? <CircleAlert size={16} aria-hidden="true" /> : <CircleCheck size={16} aria-hidden="true" />}
            <span>{item.message}</span>
          </div>
        ))}
      </div>
      {pending ? (
        <div className="dialog-layer">
          <div className="dialog" role="alertdialog" aria-modal="true" aria-label={pending.options.title}>
            <h2>{pending.options.title}</h2>
            {pending.options.text ? <p>{pending.options.text}</p> : null}
            <div className="dialog-actions" ref={confirmButton}>
              <Button onClick={() => settle(false)}>Cancel</Button>
              <Button tone={pending.options.danger ? "danger" : "primary"} onClick={() => settle(true)}>
                {pending.options.confirmLabel}
              </Button>
            </div>
          </div>
        </div>
      ) : null}
    </Context.Provider>
  );
}
