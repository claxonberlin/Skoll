import { call, esc, sym, fav, loadSites, siteName, hostOf, fmt, onShow, prefs, dayKey, daysAgo, isNative, $ } from "./common.js";

const page = (name) => (isNative ? `skoll://${name}` : `/${name}.html`);

// --- Background: as picked in Settings, a rotating gradient changes now and then ----------
// Declared before the first onShow(background) below runs it: otherwise that first run fails, and
// the page stays opaque until it's next shown (under a tab restored at launch, it never is).

let shownBackground = null;
let backgroundTimer;

onShow(refresh);
onShow(background);
matchMedia("(prefers-color-scheme: dark)").addEventListener("change", background);
// Another background picked in Settings.
addEventListener("skoll-background", background);

async function background() {
  clearTimeout(backgroundTimer);
  const dark = matchMedia("(prefers-color-scheme: dark)").matches;
  const bg = await call("background.get", { dark });
  const key = bg?.kind === "picture" ? bg.url : bg?.kind === "solid" ? `solid:${bg.color}` : "material";
  if (key !== shownBackground) {
    shownBackground = key;
    if (bg?.kind === "picture") await showPicture(bg.url, bg.grain);
    else if (bg?.kind === "solid") showSolid(bg.color);
    else showMaterial();
  }
  document.documentElement.classList.remove("bg-pending");
  // Ask again when the gradient changes (hourly at least, as timers stop while the Mac sleeps), or
  // soon while the gradients are still being drawn.
  const next = Math.min(bg?.next ?? 3600, 3600) * 1000 + 2000;
  backgroundTimer = setTimeout(background, bg?.pending ? 4000 : next);
}

/** Crossfades to the new background once it has loaded, so there's never a half-drawn picture. */
/** Grain Gradients are drawn by Skoll under the see-through page (and crossfade there). */
async function showPicture(url, grain = false) {
  document.documentElement.style.backgroundColor = "";
  if (isNative) await call("background.show", { path: url.replace("/_background/", ""), grain });
  document.documentElement.classList.add("has-bg");
  document.body.classList.add("has-bg");
}

/** One plain colour (sRGB 0…1), drawn by Skoll under the whole window; by the page in other browsers. */
function showSolid(rgb) {
  const root = document.documentElement;
  if (!isNative) root.style.backgroundColor = `rgb(${rgb.map((c) => Math.round(c * 255)).join(" ")})`;
  root.classList.add("has-bg");
  document.body.classList.add("has-bg");
  if (isNative) call("background.show", { color: rgb });
}

/** No picture at all: the window's own translucent material shows through the see-through page. */
function showMaterial() {
  const root = document.documentElement;
  root.style.backgroundColor = "";
  root.classList.add("has-bg");
  document.body.classList.add("has-bg");
  if (isNative) call("background.show", {});
}

/** Refreshing redraws only what changed, so icons don't blink when the page comes back. */
const drawn = new WeakMap();
function setHTML(el, html) {
  if (drawn.get(el) === html) return;
  drawn.set(el, html);
  el.innerHTML = html;
}

/** A private window's New Tab page: what private means, and nothing from the rest of Skoll. */
function renderPrivate() {
  setHTML($("#widgets"), `
    <div class="private">
      <span class="glyph">${sym("sunglasses.fill", 20)}</span>
      <h1>Private window</h1>
      <p>History, cookies and website data stay in this window and are gone when you close it. Nothing is shared with your other windows.</p>
      <p>Files you download and bookmarks you add are kept. Websites and your network can still see your visits.</p>
    </div>`);
}

async function refresh() {
  if (await call("window.isPrivate")) return renderPrivate();
  await loadSites();
  const [bookmarks, history, blockerProviders, passwordProviders] = await Promise.all([
    call("bookmarks.get"),
    call("history.get"),
    call("providers.get", { kind: "adBlocker" }),
    call("providers.get", { kind: "passwords" }),
  ]);
  await renderWidgets({ bookmarks, history, blockerProviders, passwordProviders });
}

// --- Widgets --------------------------------------------------------------------------------

async function renderWidgets({ bookmarks, history, blockerProviders, passwordProviders }) {

  // Bookmarks: how many, and the most recently added.
  const items = bookmarks.items;
  const recent = [...items].sort((a, b) => b.added - a.added).slice(0, 5);
  const folders = bookmarks.folders.length;

  // History: visits per day this week.
  const week = Array.from({ length: 7 }, (_, i) => {
    const key = dayKey(daysAgo(6 - i));
    return history.sites.reduce((n, s) => n + (s.daily?.[key] || 0), 0);
  });
  const weekTotal = week.reduce((a, b) => a + b, 0);
  const max = Math.max(...week, 1);

  // Content blocking: which blockers are on.
  const active = (blockerProviders.active || []).map((id) => blockerProviders.options.find((o) => o.id === id)).filter(Boolean);
  const blockerOn = active.length > 0;
  const blockerName = !active.length ? "No blocker" : active.map((o) => o.name).join(", ");

  // Passwords: the manager in use. Both show on the one Safety card.
  const pwOption = passwordProviders.options.find((o) => o.id === passwordProviders.selected && o.installed);
  const safeCount = (blockerOn ? 1 : 0) + (pwOption ? 1 : 0);

  setHTML($("#widgets"), `
    <a class="widget" href="${page("history")}" style="--c: var(--blue)">
      <div class="head"><span class="glyph">${sym("clock.fill", 16)}</span>History${sym("chevron.right", 12, "chev")}</div>
      <div><div class="big">${fmt(weekTotal)}</div><div class="cap">visits this week</div></div>
      <div class="foot week"><div class="bars" style="--bar: var(--blue)">${week.map((n, i) => `<span style="height:${Math.max(6, (n / max) * 100)}%" class="${i === 6 ? "" : "dim"}" title="${fmt(n)}"></span>`).join("")}</div></div>
    </a>
    <a class="widget" href="${page("bookmarks")}" style="--c: var(--amber)">
      <div class="head"><span class="glyph">${sym("book.fill", 16)}</span>Bookmarks${sym("chevron.right", 12, "chev")}</div>
      <div><div class="big">${fmt(items.length)}</div><div class="cap">in ${folders} folders</div></div>
      <div class="foot"><span class="stack">${recent.map((b) => fav(hostOf(b.url), 24, b.title)).join("")}</span></div>
    </a>
    <a class="widget" href="${page("safety")}" style="--c: var(--green)">
      <div class="head"><span class="glyph">${sym(safeCount ? "checkmark.shield.fill" : "shield.slash", 16)}</span>Safety${sym("chevron.right", 12, "chev")}</div>
      <div><div class="big">${safeCount === 2 ? "On" : safeCount ? "Partly" : "Off"}</div><div class="cap">${safeCount === 2 ? "blocking and filling passwords" : blockerOn ? "no password manager" : pwOption ? "nothing is blocked" : "no blocker or password manager"}</div></div>
      <div class="foot"><span class="dot ${blockerOn ? "green" : ""}"></span><span class="truncate">${esc(blockerName)}</span><span class="dot ${pwOption ? "green" : ""}"></span><span class="truncate">${pwOption ? esc(pwOption.name) : "No manager"}</span></div>
    </a>`);
}
