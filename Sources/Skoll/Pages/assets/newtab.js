import { call, esc, sym, fav, loadSites, siteName, hostOf, fmt, onShow, prefs, dayKey, daysAgo, isNative, $ } from "./common.js";

const page = (name) => (isNative ? `skoll://${name}` : `/${name}.html`);

// --- Background: a picture from the provider in Settings, another each hour ---------------------
// Declared before the first onShow(background) below runs it: otherwise that first run fails, and
// the page stays opaque until it's next shown (under a tab restored at launch, it never is).

let shownBackground = null;
let backgroundTimer;

onShow(refresh);
onShow(background);
matchMedia("(prefers-color-scheme: dark)").addEventListener("change", background);

async function background() {
  clearTimeout(backgroundTimer);
  const dark = matchMedia("(prefers-color-scheme: dark)").matches;
  const bg = await call("background.get", { dark });
  const key = bg?.kind === "photo" ? bg.url : bg?.kind === "gradient" ? `gradient:${dark}:${bg.seed ?? hourNow()}` : bg?.kind === "translucent" ? "translucent" : "none";
  if (key !== shownBackground) {
    shownBackground = key;
    if (bg?.kind === "photo") await showPicture(bg.url, bg.grain);
    else if (bg?.kind === "gradient") showGradient(gradient(dark, bg.seed ?? hourNow()));
    else if (bg?.kind === "translucent") showTranslucent();
    else hidePicture();
  }
  document.documentElement.classList.remove("bg-pending");
  // Ask again at the next full hour, or soon while the provider's photos are still coming in.
  const untilHour = 3600e3 - (Date.now() % 3600e3) + 2000;
  backgroundTimer = setTimeout(background, bg?.pending ? 4000 : untilHour);
}

const hourNow = () => Math.floor(Date.now() / 3600e3);



/** Crossfades to the new background once it has loaded, so there's never a half-drawn picture. */
/** Photos are drawn by Skoll under the see-through page (and crossfade there). */
async function showPicture(url, grain = false) {
  document.documentElement.classList.remove("gradient-bg");
  if (isNative) await call("background.show", { path: url.replace("/_background/", ""), grain });
  document.documentElement.classList.add("has-bg");
  document.body.classList.add("has-bg");
}

/** The gradient is the page's own (fixed) background; its base colour goes underneath too. */
function showGradient([image, color, rgb]) {
  const root = document.documentElement;
  root.style.setProperty("--picture", image);
  root.style.backgroundColor = color;
  root.classList.add("has-bg", "gradient-bg");
  document.body.classList.add("has-bg");
  if (isNative) call("background.show", { color: rgb });
}

/** No picture at all: the window's own translucent material shows through the see-through page. */
function showTranslucent() {
  const root = document.documentElement;
  root.classList.remove("gradient-bg");
  root.style.backgroundColor = "";
  root.classList.add("has-bg");
  document.body.classList.add("has-bg");
  if (isNative) call("background.show", { translucent: true });
}

function hidePicture() {
  const root = document.documentElement;
  root.classList.remove("has-bg", "gradient-bg");
  root.style.backgroundColor = "";
  document.body.classList.remove("has-bg");
  if (isNative) call("background.show", {});
}

function hslToRgb(h, s, l) {
  s /= 100; l /= 100;
  const k = (n) => (n + h / 30) % 12, a = s * Math.min(l, 1 - l);
  const f = (n) => l - a * Math.max(-1, Math.min(k(n) - 3, Math.min(9 - k(n), 1)));
  return [f(0), f(8), f(4)];
}

/** Soft blobs of colour, a new set of hues every hour: pastel in light mode, deep in dark mode.
 *  Returns the background images, the colour under them, and that colour as sRGB 0…1. */
function gradient(dark, from) {
  let seed = from % 2147483646 + 1;
  const rand = () => ((seed = (seed * 16807) % 2147483647) / 2147483647);
  for (let i = 0; i < 3; i++) rand();
  const base = Math.floor(rand() * 360);
  const [s, l] = dark ? [45, 22] : [70, 88];
  const blob = (dx) => {
    const h = Math.round((base + dx + rand() * 30) % 360);
    return `radial-gradient(circle at ${Math.round(rand() * 100)}% ${Math.round(rand() * 100)}%, hsl(${h} ${s}% ${l}%) 0, transparent 60%)`;
  };
  const [bs, bl] = [dark ? 25 : 40, dark ? 13 : 95];
  return [[blob(0), blob(60), blob(140), blob(220)].join(", "), `hsl(${base} ${bs}% ${bl}%)`, hslToRgb(base, bs, bl)];
}

/** Refreshing redraws only what changed, so icons don't blink when the page comes back. */
const drawn = new WeakMap();
function setHTML(el, html) {
  if (drawn.get(el) === html) return;
  drawn.set(el, html);
  el.innerHTML = html;
}

async function refresh() {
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
