import type { AreaRoutes } from "../../lib/areas";
import { Login } from "./Login";
import { LoginCode } from "./LoginCode";
import { PasskeyApp } from "./PasskeyApp";

export const routes: AreaRoutes = {
  open: [
    { path: "login", element: <Login /> },
    { path: "login/code", element: <LoginCode /> },
    { path: "login/passkey", element: <PasskeyApp /> },
  ],
};
