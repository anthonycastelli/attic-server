import { createBrowserRouter, Navigate, type RouteObject } from "react-router";
import { RequireAdmin, RequireUser } from "./components/guards";
import { NotFound } from "./components/NotFound";
import { Shell } from "./components/Shell";
import type { AreaRoutes } from "./lib/areas";
import { useSession } from "./lib/session";
import { routes as admin } from "./areas/admin/routes";
import { routes as auth } from "./areas/auth/routes";
import { routes as files } from "./areas/files/routes";
import { routes as setup } from "./areas/setup/routes";
import { routes as share } from "./areas/share/routes";

const areas: AreaRoutes[] = [auth, files, share, admin, setup];
const all = (key: keyof AreaRoutes): RouteObject[] => areas.flatMap((area) => area[key] ?? []);

function Home() {
  const { user, server } = useSession();
  if (server.needsSetup) return <Navigate to="/setup" replace />;
  return <Navigate to={user ? "/browse" : "/login"} replace />;
}

export const router = createBrowserRouter([
  { index: true, element: <Home /> },
  ...all("open"),
  {
    element: <RequireUser />,
    children: [
      ...all("signedIn"),
      {
        element: <Shell />,
        children: [
          ...all("shell"),
          { element: <RequireAdmin />, children: all("admin") },
        ],
      },
    ],
  },
  { path: "*", element: <NotFound /> },
]);
