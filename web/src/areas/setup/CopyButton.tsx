import { type ReactNode, useState } from "react";

/// Copies text. The Clipboard API needs a secure page (HTTPS or localhost); at home over
/// plain http://<nas>:8080 this falls back to copying from a hidden, selected text field.
export async function copy(text: string) {
  if (navigator.clipboard && window.isSecureContext) {
    await navigator.clipboard.writeText(text);
    return;
  }
  const field = document.createElement("textarea");
  field.value = text;
  field.setAttribute("readonly", "");
  field.style.position = "fixed";
  field.style.opacity = "0";
  document.body.append(field);
  field.select();
  const copied = document.execCommand("copy");
  field.remove();
  if (!copied) throw new Error("Couldn't copy. Select the text and copy it instead.");
}

/// A Copy button: its label says "Copied" for a moment.
export function CopyButton({ text, className, children }: { text: string; className?: string; children: ReactNode }) {
  const [label, setLabel] = useState<string>();
  async function click() {
    try {
      await copy(text);
      setLabel("Copied");
    } catch {
      setLabel("Select and copy the text");
    }
    setTimeout(() => setLabel(undefined), 1500);
  }
  return <button type="button" className={className} onClick={() => void click()}>{label ?? children}</button>;
}
