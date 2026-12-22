import { createContext, Fragment, type ReactNode, useCallback, useContext, useState } from "react";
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
  /// One of several answers, or null when cancelled.
  choose: (options: ChooseOptions) => Promise<string | null>;
}

interface ChooseOptions {
  title: string;
  message?: ReactNode;
  confirmTitle?: string;
  cancelTitle?: string;
  /// The first is chosen to start with.
  options: { value: string; title: string; detail?: string }[];
}

let nextID = 1;

const DialogsContext = createContext<Dialogs | null>(null);

export function useDialogs(): Dialogs {
  const dialogs = useContext(DialogsContext);
  if (!dialogs) throw new Error("useDialogs outside DialogsProvider");
  return dialogs;
}

export function DialogsProvider({ children }: { children: ReactNode }) {
  // A sheet asked for while another is open goes on top of it, and both get their answer.
  const [open, setOpen] = useState<{ id: number; sheet: ReactNode }[]>([]);
  const present = useCallback((sheet: (close: () => void) => ReactNode) => {
    const id = nextID++;
    setOpen((all) => [...all, { id, sheet: sheet(() => setOpen((now) => now.filter((one) => one.id !== id))) }]);
  }, []);

  const confirm = useCallback((options: ConfirmOptions) => new Promise<boolean>((resolve) => {
    let confirmed = false;
    present((close) => (
      <Modal
        title={options.title}
        message={options.message}
        confirmTitle={options.confirmTitle ?? "OK"}
        destructive={options.destructive}
        onConfirm={async () => { await options.action?.(); confirmed = true; }}
        onClose={() => { close(); resolve(confirmed); }}
      />
    ));
  }), [present]);

  const alert = useCallback((options: { title: string; message?: ReactNode; confirmTitle?: string }) => new Promise<void>((resolve) => {
    present((close) => (
      <Modal title={options.title} message={options.message} confirmTitle={options.confirmTitle ?? "OK"} cancelTitle={null}
        onConfirm={() => undefined} onClose={() => { close(); resolve(); }} />
    ));
  }), [present]);

  const askText = useCallback((options: AskTextOptions) => new Promise<string | null>((resolve) => {
    let result: string | null = null;
    present((close) => <AskText options={options} onDone={(text) => { result = text; }} onClose={() => { close(); resolve(result); }} />);
  }), [present]);

  const choose = useCallback((options: ChooseOptions) => new Promise<string | null>((resolve) => {
    let result: string | null = null;
    present((close) => <Choose options={options} onDone={(value) => { result = value; }} onClose={() => { close(); resolve(result); }} />);
  }), [present]);

  return (
    <DialogsContext.Provider value={{ confirm, alert, askText, choose }}>
      {children}
      {open.map(({ id, sheet }) => <Fragment key={id}>{sheet}</Fragment>)}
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

function Choose({ options, onDone, onClose }: { options: ChooseOptions; onDone: (value: string) => void; onClose: () => void }) {
  const [value, setValue] = useState(options.options[0].value);
  return (
    <Modal title={options.title} message={options.message} confirmTitle={options.confirmTitle ?? "OK"} cancelTitle={options.cancelTitle}
      onClose={onClose} onConfirm={() => onDone(value)}>
      {options.options.map((option) => (
        <label className="option" key={option.value}>
          <input type="radio" name="choice" value={option.value} checked={value === option.value} onChange={() => setValue(option.value)} />
          <span><strong>{option.title}</strong>{option.detail && <small>{option.detail}</small>}</span>
        </label>
      ))}
    </Modal>
  );
}
