import { type ReactNode, useCallback, useMemo, useState } from "react";
import { useDialogs } from "../../components/dialogs";
import { useToast } from "../../components/toast";
import { del, errorMessage, patch, post, put } from "../../lib/api";
import { copy } from "./clipboard";
import { LinkReadyDialog, PrivateLinkDialog, RequestFilesDialog } from "./LinkDialogs";
import { MoveDialog } from "./MoveDialog";
import { validName } from "./names";
import { ShareWithDialog } from "./ShareWithDialog";
import type { ShareLink } from "./types";

export interface ItemActions {
  rename: (id: string, name: string) => Promise<void>;
  /// Moves the item to the trash. Resolves true when it went.
  remove: (id: string, name: string) => Promise<boolean>;
  copyLink: (id: string) => Promise<boolean>;
  /// Stars or unstars; resolves with whether it's starred now.
  star: (id: string, starred: boolean) => Promise<boolean | undefined>;
  move: (id: string, name: string, from?: string) => void;
  shareWith: (id: string, name: string) => void;
  privateLink: (id: string, name: string) => void;
  requestFiles: (id: string, name: string) => void;
  /// The open modal, if any: render it in the page.
  dialog: ReactNode;
}

/// What can be done to a file or folder from the pages, each a modal over the page.
/// `changed` runs after anything that changes what the page shows.
export function useItemActions(changed: () => void): ItemActions {
  const dialogs = useDialogs();
  const toast = useToast();
  const [dialog, setDialog] = useState<ReactNode>(null);
  const close = useCallback(() => setDialog(null), []);

  const showLink = useCallback((link: ShareLink, message: string) => {
    setDialog(<LinkReadyDialog link={link} message={message} onClose={() => { close(); changed(); }} />);
  }, [changed, close]);

  const failed = useCallback((error: unknown) => toast(errorMessage(error), "error"), [toast]);

  return useMemo<ItemActions>(() => ({
    async rename(id, name) {
      const next = await dialogs.askText({
        title: "Rename",
        label: "Name",
        value: name,
        confirmTitle: "Rename",
        selectStem: true,
        validate: validName,
        action: async (value) => { if (value !== name) await patch(`items/${id}`, { name: value }); },
      });
      if (next && next !== name) changed();
    },

    async remove(id, name) {
      const sure = await dialogs.confirm({
        title: `Move “${name}” to the trash?`,
        message: "You can restore it from Trash for 30 days. Anyone it's shared with loses it too.",
        confirmTitle: "Move to Trash",
        destructive: true,
        action: () => del(`items/${id}`),
      });
      return sure;
    },

    async copyLink(id) {
      try {
        const link = await post<ShareLink>(`items/${id}/links`, { kind: "public", requireSignIn: false, allowDownload: true });
        await copy(link.url);
        return true;
      } catch (error) {
        failed(error);
        return false;
      }
    },

    async star(id, starred) {
      try {
        const item = starred ? await del<{ isStarred?: boolean }>(`items/${id}/star`) : await put<{ isStarred?: boolean }>(`items/${id}/star`);
        return item?.isStarred === true;
      } catch (error) {
        failed(error);
        return undefined;
      }
    },

    move(id, name, from) {
      setDialog(<MoveDialog id={id} name={name} from={from} onClose={close} onMoved={changed} />);
    },

    shareWith(id, name) {
      setDialog(<ShareWithDialog id={id} name={name} onClose={(didChange) => { close(); if (didChange) changed(); }} />);
    },

    privateLink(id, name) {
      setDialog(<PrivateLinkDialog id={id} name={name} onClose={close} onCreated={(link) => {
        // The Modal closes itself after this; show the link once it has.
        setTimeout(() => showLink(link, "Anyone with the link and the password can open it. Manage it any time from Links."));
      }} />);
    },

    requestFiles(id, name) {
      setDialog(<RequestFilesDialog id={id} name={name} onClose={close} onCreated={(link) => {
        setTimeout(() => showLink(link, "Send this link to the people you want files from. Turn it off any time from Links."));
      }} />);
    },

    dialog,
  }), [changed, close, dialog, dialogs, failed, showLink]);
}
