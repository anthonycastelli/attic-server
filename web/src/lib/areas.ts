import type { RouteObject } from "react-router";

/// The pages one area of the app adds. Each area lives in src/areas/<name>/ and exports one
/// of these from routes.tsx, so areas can grow without touching each other's files.
export interface AreaRoutes {
  /// Signed-in pages inside the sidebar and top bar.
  shell?: RouteObject[];
  /// Signed-in pages that stand alone (OAuth consent, a full-window viewer).
  signedIn?: RouteObject[];
  /// Admin pages inside the shell. Non-admins get a 404.
  admin?: RouteObject[];
  /// Pages anyone can open: sign-in, share links, file requests, joining, setup.
  open?: RouteObject[];
}
