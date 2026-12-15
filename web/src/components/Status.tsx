/// What a page shows while it loads, or when loading failed.
export function Loading() {
  return <p className="muted loading" aria-busy="true">Loading…</p>;
}

export function LoadError({ message, retry }: { message: string; retry?: () => void }) {
  return (
    <div className="panel">
      <p className="error">{message}</p>
      {retry && <button type="button" onClick={retry}>Try Again</button>}
    </div>
  );
}
