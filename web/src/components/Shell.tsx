import { type ReactNode, useEffect, useRef, useState } from "react";
import { Link, NavLink, Outlet, useLocation, useNavigate, useSearchParams } from "react-router";
import { get } from "../lib/api";
import { useSession, useUser } from "../lib/session";
import { currentTheme, setTheme, themeNames, themes } from "../lib/theme";
import { Icon, Logo } from "./Icon";

/// The signed-in app: the sidebar, the top bar with search and the account menu, and the page.
export function Shell() {
  const user = useUser();
  const { server, signOut } = useSession();
  const location = useLocation();
  const [unread, setUnread] = useState(0);

  useEffect(() => {
    if (location.pathname.startsWith("/activity")) { setUnread(0); return; }
    get<{ unreadCount: number }>("notifications").then((page) => setUnread(page.unreadCount), () => {});
  }, [location.pathname]);

  const files = location.pathname === "/browse" || location.pathname.startsWith("/browse/") || location.pathname.startsWith("/item/")
    || location.pathname.startsWith("/search");

  return (
    <div className="shell">
      <nav className="sidebar" aria-label="Attic">
        <Link className="brand" to="/browse"><Logo /></Link>
        <Nav to="/browse" icon="home" current={files}>My Attic</Nav>
        <Nav to="/starred" icon="star">Starred</Nav>
        <Nav to="/recent" icon="clock">Recent</Nav>
        <Nav to="/activity" icon="pulse">
          Activity{unread > 0 && <span className="nav-count">{unread > 99 ? "99+" : unread}</span>}
        </Nav>
        <Nav to="/links" icon="link">Links</Nav>
        <Nav to="/trash" icon="trash">Trash</Nav>
        <div className="section-label">Settings</div>
        <Nav to="/account" icon="user">Account</Nav>
        {user.isAdmin && <Nav to="/server" icon="server">Server</Nav>}
        <div className="grow" />
        {user.isAdmin && server.update && (
          <Link className="update-banner" to="/server/update">
            <Icon name="download" />
            <span><strong>Attic {server.update} is available</strong><small>Update in Server › Update</small></span>
          </Link>
        )}
        <div className="storage">
          <div className="row">
            <Link className="quiet" to="/storage"><strong>Storage</strong></Link>
            {user.hasMeter && (
              <span className={user.storageWarning ? `storage-warning ${user.storageLevel}` : undefined}>
                {user.storageWarning && `${user.storageWarning} · `}{user.storagePercent}%
              </span>
            )}
          </div>
          {user.hasMeter && (
            <div className={`meter ${user.storageLevel}`} role="meter" aria-valuemin={0} aria-valuemax={100}
              aria-valuenow={user.storagePercent} aria-label="Storage used">
              <span style={{ width: `${user.storagePercent}%` }} />
            </div>
          )}
          <div className="row"><span>{user.usage}</span><Link className="quiet small" to="/storage">Review</Link></div>
        </div>
        <p className="sidebar-version">Attic {server.version}</p>
      </nav>
      <div className="content">
        <header className="topbar">
          <SearchBox />
          <ThemeButton />
          <AccountMenu onSignOut={() => void signOut()} />
        </header>
        <main className="main">
          <Outlet />
        </main>
      </div>
    </div>
  );
}

function Nav({ to, icon, current, children }: { to: string; icon: string; current?: boolean; children: ReactNode }) {
  return (
    <NavLink to={to} className={({ isActive }) => `nav${(current ?? isActive) ? " current" : ""}`}>
      <Icon name={icon} /><span>{children}</span>
    </NavLink>
  );
}

function SearchBox() {
  const navigate = useNavigate();
  const [params] = useSearchParams();
  const location = useLocation();
  const [query, setQuery] = useState(location.pathname === "/search" ? params.get("q") ?? "" : "");
  useEffect(() => { if (location.pathname !== "/search") setQuery(""); }, [location.pathname]);
  return (
    <form className="search" role="search" onSubmit={(event) => {
      event.preventDefault();
      if (query.trim()) navigate(`/search?q=${encodeURIComponent(query.trim())}`);
    }}>
      <Icon name="search" />
      <input type="search" name="q" placeholder="Search your Attic" aria-label="Search" value={query}
        onChange={(event) => setQuery(event.target.value)} />
    </form>
  );
}

export function ThemeButton() {
  const [theme, setCurrent] = useState(currentTheme());
  useEffect(() => {
    const update = () => setCurrent(currentTheme());
    window.addEventListener("attic-theme", update);
    return () => window.removeEventListener("attic-theme", update);
  }, []);
  return (
    <button className="ghost icon-button" type="button" title={themeNames[theme]} aria-label={themeNames[theme]}
      onClick={() => setTheme(themes[(themes.indexOf(theme) + 1) % themes.length])}>
      <Icon name="theme" />
    </button>
  );
}

function AccountMenu({ onSignOut }: { onSignOut: () => void }) {
  const user = useUser();
  const ref = useRef<HTMLDetailsElement>(null);
  const location = useLocation();
  useEffect(() => { if (ref.current) ref.current.open = false; }, [location.pathname]);
  useEffect(() => {
    const close = (event: MouseEvent) => {
      if (ref.current?.open && !ref.current.contains(event.target as Node)) ref.current.open = false;
    };
    document.addEventListener("click", close);
    return () => document.removeEventListener("click", close);
  }, []);
  return (
    <details className="menu" ref={ref}>
      <summary className="avatar" title={user.displayName} aria-label="Account menu">{user.initials}</summary>
      <div className="menu-panel">
        <div className="who"><strong>{user.displayName}</strong><span className="small muted">{user.usage}</span></div>
        <Link to="/account"><Icon name="user" />Account</Link>
        {user.isAdmin && <Link to="/server"><Icon name="server" />Server</Link>}
        <button type="button" onClick={onSignOut}><Icon name="logout" />Sign Out</button>
      </div>
    </details>
  );
}
