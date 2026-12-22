import { useCallback, useEffect, useState } from "react";
import { errorMessage } from "./api";

export interface Loaded<T> {
  data: T | undefined;
  error: string | undefined;
  loading: boolean;
  reload: () => void;
  /// Replaces the data in place, after a change the page made itself.
  setData: (update: T | ((current: T | undefined) => T)) => void;
}

/// Loads data for a page, again whenever `deps` change; `reload` loads it again on demand.
/// What was loaded for other `deps` is never shown: on the way to another folder, an upload
/// or a rename would otherwise act on the last one.
export function useLoad<T>(load: () => Promise<T>, deps: unknown[]): Loaded<T> {
  const key = JSON.stringify(deps);
  const [state, setState] = useState<{ key: string; data?: T; error?: string; loading: boolean }>({ key, loading: true });
  const [generation, setGeneration] = useState(0);

  useEffect(() => {
    let current = true;
    setState((last) => (last.key === key ? { ...last, loading: true } : { key, loading: true }));
    load().then(
      (value) => {
        if (!current) return;
        setState({ key, data: value, loading: false });
      },
      (failure) => {
        if (!current) return;
        setState((last) => ({ key, data: last.key === key ? last.data : undefined, error: errorMessage(failure), loading: false }));
      },
    );
    return () => {
      current = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key, generation]);

  const reload = useCallback(() => setGeneration((n) => n + 1), []);
  const setData = useCallback<Loaded<T>["setData"]>((update) => {
    setState((last) => {
      const current = last.key === key ? last.data : undefined;
      const data = typeof update === "function" ? (update as (current: T | undefined) => T)(current) : update;
      return { ...last, key, data };
    });
  }, [key]);
  const shown = state.key === key ? state : { data: undefined, error: undefined, loading: true };
  return { data: shown.data, error: shown.error, loading: shown.loading, reload, setData };
}
