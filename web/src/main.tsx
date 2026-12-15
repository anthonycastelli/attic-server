import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { RouterProvider } from "react-router";
import { DialogsProvider } from "./components/dialogs";
import { ToastProvider } from "./components/toast";
import { SessionProvider } from "./lib/session";
import { router } from "./router";
import "./styles/index.css";

createRoot(document.getElementById("root")!).render(
  <StrictMode>
    <SessionProvider>
      <ToastProvider>
        <DialogsProvider>
          <RouterProvider router={router} />
        </DialogsProvider>
      </ToastProvider>
    </SessionProvider>
  </StrictMode>,
);
