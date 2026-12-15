import { createContext, type ReactNode, useCallback, useContext, useState } from "react";
import { Modal } from "./Modal";

// Promise-style confirm, alert and text prompts, in place of the browser's own.

interface ConfirmOptions {
  title: string;
  message?: ReactNode;
  confirmTitle?: string;
  destructive?: boolean;
  /// Runs before the sheet closes, so a server error shows in it.
  action?: () => unknown | Promise<unknown>;
}

interface AskTextOptions {
  title: string;
  message?: ReactNode;
  label: string;
  value?: string;
  confirmTitle?: string;
  type?: "text" | "password" | "email";
  /// Selects a file name without its extension.
  selectStem?: boolean;
  /// A problem to show, or undefined when the text is fine.
  validate?: (text: string) => string | undefined;
  action?: (text: string) => unknown | Promise<unknown>;
}

interface Dialogs {
  confirm: (options: ConfirmOptions) => Promise<boolean>;
  alert: (options: { title: string; message?: ReactNode; confirmTitle?: string }) => Promise<void>;
  askText: (options: AskTextOptions) => Promise<string | null>;
}

const DialogsContext = createContext<Dialogs | null>(null);

export function useDialogs(): Dialogs {
  const dialogs = useContext(DialogsContext);
  if (!dialogs) throw new Error("useDialogs outside DialogsProvider");
  return dialogs;
}

export function DialogsProvider({ children }: { children: ReactNode }) {
  const [current, setCurrent] = useState<ReactNode>(null);
  const close = useCallback(() => setCurrent(null), []);

  const confirm = useCallback((options: ConfirmOptions) => new Promise<boolean>((resolve) => {
    let confirmed = false;
    setCurrent(
      <Modal
        title={options.title}
        message={options.message}
        confirmTitle={options.confirmTitle ?? "OK"}
        destructive={options.destructive}
        onConfirm={async () => { await options.action?.(); confirmed = true; }}
        onClose={() => { close(); resolve(confirmed); }}
      />,
    );
  }), [close]);

  const alert = useCallback((options: { title: string; message?: ReactNode; confirmTitle?: string }) => new Promise<void>((resolve) => {
    setCurrent(
      <Modal title={options.title} message={options.message} confirmTitle={options.confirmTitle ?? "OK"} cancelTitle={null}
        onConfirm={() => undefined} onClose={() => { close(); resolve(); }} />,
    );
  }), [close]);

  const askText = useCallback((options: AskTextOptions) => new Promise<string | null>((resolve) => {
    let result: string | null = null;
    setCurrent(<AskText options={options} onDone={(text) => { result = text; }} onClose={() => { close(); resolve(result); }} />);
  }), [close]);

  return (
    <DialogsContext.Provider value={{ confirm, alert, askText }}>
      {children}
      {current}
    </DialogsContext.Provider>
  );
}

function AskText({ options, onDone, onClose }: { options: AskTextOptions; onDone: (text: string) => void; onClose: () => void }) {
  const [value, setValue] = useState(options.value ?? "");
  const type = options.type ?? "text";
  return (
    <Modal
      title={options.title}
      message={options.message}
      confirmTitle={options.confirmTitle ?? "OK"}
      onClose={onClose}
      onConfirm={async () => {
        const text = type === "password" ? value : value.trim();
        const problem = options.validate?.(text);
        if (problem) throw new Error(problem);
        await options.action?.(text);
        onDone(text);
      }}
    >
      <label className="field">
        {options.label}
        <input
          type={type}
          value={value}
          autoComplete="off"
          spellCheck={false}
          autoFocus
          onChange={(event) => setValue(event.target.value)}
          onFocus={(event) => {
            const dot = value.lastIndexOf(".");
            if (options.selectStem && dot > 0) event.target.setSelectionRange(0, dot);
            else event.target.select();
          }}
        />
      </label>
    </Modal>
  );
}
