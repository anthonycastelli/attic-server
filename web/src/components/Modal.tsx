import { type FormEvent, type MouseEvent, type ReactNode, useEffect, useRef, useState } from "react";
import { errorMessage } from "../lib/api";

export interface ModalProps {
  title: string;
  message?: ReactNode;
  children?: ReactNode;
  /// The confirm button's title. Without it there is no confirm button (and no form submit).
  confirmTitle?: string;
  /// null hides the Cancel button (an alert).
  cancelTitle?: string | null;
  destructive?: boolean;
  wide?: boolean;
  className?: string;
  /// Runs on submit. Throwing shows the error in the modal and keeps it open; returning
  /// false keeps it open without an error; anything else closes it.
  onConfirm?: () => unknown | Promise<unknown>;
  onClose: () => void;
}

/// An in-app sheet on a native <dialog>: focus trap, Escape and the backdrop for free.
/// Create and invite flows use this in place of a page of their own.
export function Modal({
  title, message, children, confirmTitle, cancelTitle = "Cancel", destructive, wide, className, onConfirm, onClose,
}: ModalProps) {
  const ref = useRef<HTMLDialogElement>(null);
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);
  const pressedOutside = useRef(false);

  // Whether the pointer is on the backdrop. Selecting text and letting go outside the sheet
  // also ends as a click on the dialog, so the press has to start outside too.
  const isOutside = (event: MouseEvent) => {
    const box = ref.current?.getBoundingClientRect();
    if (!box || event.target !== ref.current) return false;
    return event.clientX < box.left || event.clientX > box.right || event.clientY < box.top || event.clientY > box.bottom;
  };

  useEffect(() => {
    const dialog = ref.current;
    if (!dialog) return;
    dialog.showModal();
    (dialog.querySelector<HTMLElement>("[autofocus], input, select, textarea") ?? dialog.querySelector<HTMLElement>("button[type=submit]"))?.focus();
    return () => dialog.close();
  }, []);

  async function submit(event: FormEvent) {
    event.preventDefault();
    if (!onConfirm) return onClose();
    setBusy(true);
    setError(undefined);
    try {
      const result = await onConfirm();
      if (result !== false) onClose();
    } catch (failure) {
      setError(errorMessage(failure));
    } finally {
      setBusy(false);
    }
  }

  return (
    <dialog
      ref={ref}
      className={className ?? "app-dialog" + (wide ? " wide" : "")}
      aria-label={title}
      onCancel={(event) => { event.preventDefault(); if (!busy) onClose(); }}
      onPointerDown={(event) => { pressedOutside.current = isOutside(event); }}
      onClick={(event) => { if (pressedOutside.current && isOutside(event) && !busy) onClose(); }}
    >
      <form className="sheet-form" onSubmit={submit} noValidate={false}>
        <h2>{title}</h2>
        {message && <p className="dialog-message">{message}</p>}
        {children}
        {error && <p className="error" role="alert">{error}</p>}
        <div className="dialog-actions">
          {cancelTitle !== null && <button type="button" onClick={onClose} disabled={busy}>{cancelTitle}</button>}
          {confirmTitle && (
            <button className={destructive ? "primary destructive" : "primary"} type="submit" disabled={busy}>{confirmTitle}</button>
          )}
        </div>
      </form>
    </dialog>
  );
}
