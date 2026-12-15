/// An icon from the /icons.svg sprite.
export function Icon({ name, className = "i" }: { name: string; className?: string }) {
  return <svg className={className} aria-hidden="true"><use href={`/icons.svg#${name}`} /></svg>;
}

/// The Attic mark, light and dark.
export function Mark() {
  return (
    <>
      <img className="mark only-light" src="/mark.svg" alt="" />
      <img className="mark only-dark" src="/mark-on-dark.svg" alt="" />
    </>
  );
}

/// The Attic lockup (mark and name), light and dark.
export function Logo() {
  return (
    <>
      <img className="lockup only-light" src="/lockup.svg" alt="Attic" />
      <img className="lockup only-dark" src="/lockup-on-dark.svg" alt="Attic" />
    </>
  );
}
