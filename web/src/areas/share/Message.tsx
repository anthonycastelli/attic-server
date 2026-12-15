import { Link } from "react-router";
import { Mark } from "../../components/Icon";
import { useSession } from "../../lib/session";
import { useTitle } from "../../lib/useTitle";

/// A centred card that says what went wrong with a link or an invite, and what to do.
export function MessageCard({ heading, message, action }: {
  heading: string;
  message: string;
  action?: { href: string; title: string };
}) {
  const { server } = useSession();
  useTitle(heading);
  return (
    <main className="center">
      <div className="card">
        <div className="brand"><Mark />{server.name}</div>
        <h1>{heading}</h1>
        <p className="lede">{message}</p>
        {action && <p className="card-actions"><Link className="button primary" to={action.href}>{action.title}</Link></p>}
      </div>
    </main>
  );
}
