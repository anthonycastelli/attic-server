import type { AreaRoutes } from "../../lib/areas";
import { SetupStart, Wizard } from "./Wizard";

/// The setup wizard, before there's anyone to sign in. `/setup/restore` is a `:step` too.
export const routes: AreaRoutes = {
  open: [
    { path: "setup", element: <SetupStart /> },
    { path: "setup/:step", element: <Wizard /> },
  ],
};
