import type { AreaRoutes } from "../../lib/areas";
import { Account } from "./Account";
import { Join } from "./Join";
import { OAuthConsent } from "./OAuthConsent";
import { SharePage } from "./SharePage";

/// Share links and file requests, joining from an invite, MCP consent and Account.
export const routes: AreaRoutes = {
  open: [
    { path: "files/:token", element: <SharePage /> },
    { path: "files/:token/i/:itemID", element: <SharePage /> },
    { path: "join/:code", element: <Join /> },
  ],
  signedIn: [
    { path: "oauth/consent", element: <OAuthConsent /> },
  ],
  shell: [
    { path: "account", element: <Account /> },
  ],
};
