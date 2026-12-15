import { useEffect } from "react";

/// Sets the tab's title, "<page> – Attic".
export function useTitle(title: string | undefined) {
  useEffect(() => {
    if (title) document.title = `${title} – Attic`;
  }, [title]);
}
