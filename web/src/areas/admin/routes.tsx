import { Navigate, useParams } from "react-router";
import type { AreaRoutes } from "../../lib/areas";
import { Move } from "./Move";
import { Network } from "./Network";
import { People } from "./People";
import { Person } from "./Person";
import { Settings, SignIn } from "./Settings";
import { Health, Links, Storage } from "./TablePages";
import { Update } from "./Update";

/// Addresses that were forms of their own open the same sheet over their page now.
function SheetOn({ sheet }: { sheet: "password" | "delete" }) {
  const { id = "" } = useParams();
  return <Navigate to={`/server/people/${id}?${sheet}=1`} replace />;
}

export const routes: AreaRoutes = {
  admin: [
    { path: "server", element: <People /> },
    { path: "server/people", element: <People /> },
    { path: "server/people/new", element: <Navigate to="/server?new=1" replace /> },
    { path: "server/people/:id", element: <Person /> },
    { path: "server/people/:id/delete", element: <SheetOn sheet="delete" /> },
    { path: "server/users/:id/password", element: <SheetOn sheet="password" /> },
    { path: "server/storage", element: <Storage /> },
    { path: "server/links", element: <Links /> },
    { path: "server/health", element: <Health /> },
    { path: "server/settings", element: <Settings /> },
    { path: "server/network", element: <Network /> },
    { path: "server/sign-in", element: <SignIn /> },
    { path: "server/move", element: <Move /> },
    { path: "server/update", element: <Update /> },
  ],
};
