import { Link } from "react-router";
import { useTitle } from "../lib/useTitle";

export function NotFound({ message = "This page isn't here. It may have moved, or the link is wrong." }: { message?: string }) {
  useTitle("Not Found");
  return (
    <div className="center">
      <div className="card">
        <h1>Not Found</h1>
        <p className="lede">{message}</p>
        <Link className="button primary" to="/">Go to Attic</Link>
      </div>
    </div>
  );
}
