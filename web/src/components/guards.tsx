import { Navigate, Outlet, useLocation } from "react-router";
import { useSession } from "../lib/session";
import { NotFound } from "./NotFound";

/// Sends anyone not signed in to the sign-in page, and back here afterwards.
export function RequireUser() {
  const { user, server } = useSession();
  const location = useLocation();
  if (server.needsSetup) return <Navigate to="/setup" replace />;
  if (!user) {
    const next = location.pathname + location.search;
    return <Navigate to={`/login?next=${encodeURIComponent(next)}`} replace />;
  }
  return <Outlet />;
}

export function RequireAdmin() {
  const { user } = useSession();
  return user?.isAdmin ? <Outlet /> : <NotFound />;
}
