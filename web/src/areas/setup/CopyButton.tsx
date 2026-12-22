import { type ReactNode, useState } from "react";
import { copyText } from "../../lib/copy";

/// A Copy button: its label says "Copied" for a moment.
export function CopyButton({ text, className, children }: { text: string; className?: string; children: ReactNode }) {
  const [label, setLabel] = useState<string>();
  async function click() {
    try {
      await copyText(text);
      setLabel("Copied");
    } catch {
      setLabel("Select and copy the text");
    }
    setTimeout(() => setLabel(undefined), 1500);
  }
  return <button type="button" className={className} onClick={() => void click()}>{label ?? children}</button>;
}
