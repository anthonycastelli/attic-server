import { type FormEvent, useState } from "react";
import { useDialogs } from "../../components/dialogs";
import { LoadError, Loading } from "../../components/Status";
import { useToast } from "../../components/toast";
import { del, errorMessage, get, post } from "../../lib/api";
import { useLoad } from "../../lib/useLoad";
import { useTitle } from "../../lib/useTitle";
import { AdminNav, QuotaBar, Stats } from "./parts";
import type { ShortLinkPanel, TablePage } from "./types";

// Server › Storage, Links and Health: a few numbers and a table each.

function Table({ page, onRevoke }: { page: TablePage; onRevoke?: (id: string, name: string) => void }) {
  return (
    <>
      <div className="page-head"><div><h1>{page.heading}</h1><p className="lede">{page.lede}</p></div><div className="grow" /></div>
      <Stats stats={page.stats} />
      {page.notice && <p className="notice">{page.notice}</p>}
      <table className="list">
        <thead><tr>{page.columns.map((column) => <th key={column}>{column}</th>)}<th /></tr></thead>
        <tbody>
          {page.rows.map((row, index) => (
            <tr key={row.id ?? index}>
              {row.cells.map((cell, column) => (
                <td key={column}>{cell}{row.meter && row.meterColumn === column && <QuotaBar meter={row.meter} />}</td>
              ))}
              <td className="actions">
                {onRevoke && row.id && <button type="button" className="danger" onClick={() => onRevoke(row.id!, row.cells[0])}>Revoke</button>}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
      {page.rows.length === 0 && <p className="muted space-above">{page.empty}</p>}
    </>
  );
}

function useTablePage(path: string) {
  return useLoad(() => get<TablePage>(`web/admin/${path}`), [path]);
}

export function Storage() {
  useTitle("Storage – Server");
  const { data, error, reload } = useTablePage("storage");
  return (
    <>
      <AdminNav />
      {error ? <LoadError message={error} retry={reload} /> : data ? <Table page={data} /> : <Loading />}
    </>
  );
}

export function Health() {
  useTitle("Health – Server");
  const { data, error, reload } = useTablePage("health");
  return (
    <>
      <AdminNav />
      {error ? <LoadError message={error} retry={reload} /> : data ? <Table page={data} /> : <Loading />}
    </>
  );
}

export function Links() {
  useTitle("Links – Server");
  const { data, error, reload, setData } = useTablePage("links");
  const { confirm } = useDialogs();
  const toast = useToast();

  async function revoke(id: string, name: string) {
    const revoked = await confirm({
      title: `Revoke the link to ${name}?`,
      message: "It stops working at once, for everyone who has it.",
      confirmTitle: "Revoke",
      destructive: true,
      action: () => del(`web/admin/links/${id}`),
    });
    if (revoked) {
      toast("Link revoked.");
      reload();
    }
  }

  return (
    <>
      <AdminNav />
      {error ? <LoadError message={error} retry={reload} /> : data ? (
        <>
          <Table page={data} onRevoke={revoke} />
          {data.shortLinks && (
            <ShortLinks panel={data.shortLinks} onChange={(panel) => setData({ ...data, shortLinks: panel })} />
          )}
        </>
      ) : <Loading />}
    </>
  );
}

function ShortLinks({ panel, onChange }: { panel: ShortLinkPanel; onChange: (panel: ShortLinkPanel) => void }) {
  const [host, setHost] = useState("");
  const [saved, setSaved] = useState(false);
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);

  async function change(action: "add" | "remove" | "default", domain: string) {
    setBusy(true);
    setSaved(false);
    setError(undefined);
    try {
      onChange(await post<ShortLinkPanel>("web/admin/short-links", { action, host: domain }));
      setSaved(true);
      if (action === "add") setHost("");
    } catch (failure) {
      setError(errorMessage(failure));
    } finally {
      setBusy(false);
    }
  }

  function add(event: FormEvent) {
    event.preventDefault();
    void change("add", host);
  }

  return (
    <section className="panel short-links">
      <h2>Short links</h2>
      <p className="muted">Short domains make share links like <code>https://atc.li/abc123</code>, which open the link's page on Attic's own address. Everyone gets the default domain unless they pick another, or turn short links off, on their Account page.</p>
      {saved && <p className="notice" role="status">Saved.</p>}
      {error && <p className="error" role="alert">{error}</p>}
      {panel.hasRemote ? (
        <>
          {panel.domains.length > 0 && (
            <table className="list short-domains">
              <thead><tr><th>Domain</th><th className="hide-narrow">Links look like</th><th className="hide-narrow">Used by</th><th /></tr></thead>
              <tbody>
                {panel.domains.map((domain) => (
                  <tr key={domain.host}>
                    <td>{domain.host}{domain.isDefault && <> <span className="default-tag">Default</span></>}</td>
                    <td className="hide-narrow"><code>{domain.example}</code></td>
                    <td className="hide-narrow muted">{domain.people}</td>
                    <td className="actions">
                      {!domain.isDefault && <button type="button" disabled={busy} onClick={() => void change("default", domain.host)}>Make Default</button>}
                      <button type="button" className="danger" disabled={busy} onClick={() => void change("remove", domain.host)}>Remove</button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
          <form className="settings" onSubmit={add}>
            <label className="field">Add a short domain
              <input type="text" value={host} onChange={(event) => setHost(event.target.value)} placeholder="atc.li or go.yourdomain.com"
                autoCapitalize="off" spellCheck={false} required />
            </label>
            {panel.viaCloudflare
              ? <p className="hint">Attic adds the DNS record and the tunnel route for you. The domain has to be in the same Cloudflare account as Attic's address, and the token from setup needs DNS · Edit on it.</p>
              : <p className="hint">Point the domain at Attic the same way as its main address. Attic answers only <code>/&lt;code&gt;</code> on it, with a redirect.</p>}
            <div className="setup-actions"><span /><button className="primary" type="submit" disabled={busy}>Add Domain</button></div>
          </form>
        </>
      ) : <p className="notice">Set up remote access first. Short links send people on to Attic's public address.</p>}
    </section>
  );
}
