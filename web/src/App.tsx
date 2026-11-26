import { Icon, type IconName } from "./components/Icon";
import { ConfigProvider } from "./lib/config";
import { Link, type Route, useRoute } from "./lib/router";
import { Compose } from "./screens/Compose";
import { Contacts } from "./screens/Contacts";
import { History } from "./screens/History";
import { MessageView } from "./screens/MessageView";
import { Settings } from "./screens/Settings";

const TABS: { to: string; label: string; icon: IconName; match: Route["name"][] }[] = [
  { to: "/", label: "New", icon: "compose", match: ["compose"] },
  { to: "/history", label: "History", icon: "history", match: ["history", "message"] },
  { to: "/contacts", label: "People", icon: "people", match: ["contacts"] },
  { to: "/settings", label: "Settings", icon: "settings", match: ["settings"] },
];

function Screen({ route }: { route: Route }) {
  switch (route.name) {
    case "compose":
      return <Compose query={route.query} />;
    case "message":
      return <MessageView key={route.id} id={route.id} />;
    case "history":
      return <History query={route.query} />;
    case "contacts":
      return <Contacts />;
    case "settings":
      return <Settings />;
    default:
      return (
        <main className="page">
          <div className="empty">
            <p className="empty-title">Nothing here</p>
            <Link to="/" className="btn btn-primary">
              Go home
            </Link>
          </div>
        </main>
      );
  }
}

export function App() {
  const route = useRoute();
  return (
    <div className="shell">
      <a href="#main" className="skip-link">
        Skip to content
      </a>
      <nav className="tabbar" aria-label="Main">
        <span className="brand" aria-hidden="true">
          <img className="brand-mark" src="/favicon-32.png" alt="" width={28} height={28} /> Between
        </span>
        {TABS.map((t) => {
          const active = t.match.includes(route.name);
          return (
            <Link key={t.to} to={t.to} className={`tab${active ? " is-on" : ""}`} aria-current={active ? "page" : undefined}>
              <Icon name={t.icon} size={22} />
              <span className="tab-label">{t.label}</span>
            </Link>
          );
        })}
      </nav>
      <div id="main" className="main">
        <ConfigProvider>
          <Screen route={route} />
        </ConfigProvider>
      </div>
    </div>
  );
}
