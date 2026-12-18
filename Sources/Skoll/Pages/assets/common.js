// Shared by Skoll's own pages: the bridge to the app, site icons, SF Symbols and small helpers.
//
// In Skoll, `call()` goes to the app (InternalPages.swift). Opened from a plain web server (for
// working on the pages in any browser) it falls back to a small mock backend over the same demo
// data, kept in localStorage.

const native = window.webkit?.messageHandlers?.skoll;

export const isNative = !!native;

// Steps inside a page (a folder, a section: links to "#…") replace the address instead of adding to
// the tab's history, so Back leaves the page for the one before it.
document.addEventListener("click", (e) => {
  const link = e.target.closest?.('a[href^="#"]');
  if (!link || e.defaultPrevented || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
  e.preventDefault();
  location.replace(link.getAttribute("href"));
});

// Symbols in the static markup: <span class="sym" data-sym="name">.
for (const el of document.querySelectorAll("[data-sym]")) el.style.setProperty("--sym", `url('/_symbol/${el.dataset.sym}.png')`);

export async function call(cmd, args = {}) {
  if (native) {
    const reply = await native.postMessage(JSON.stringify({ cmd, args }));
    return reply == null ? null : JSON.parse(reply);
  }
  return mock(cmd, args);
}

// --- Markup helpers -------------------------------------------------------------------------

const ESC = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" };
export const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ESC[c]);

export const $ = (sel, root = document) => root.querySelector(sel);
export const $$ = (sel, root = document) => [...root.querySelectorAll(sel)];

/** An SF Symbol, drawn by Skoll as a mask so it takes the current text color. */
/** Icon sizes, in pixels: the same scale as `Tokens.Icon` in Skoll. Every icon uses one of these. */
export const ICON = { micro: 10, mini: 12, small: 14, medium: 16, large: 20, hero: 44 };
const SCALE = Object.values(ICON);

/** An SF Symbol at a size from `ICON` (a name or its number); any other size is a mistake, so it's
 *  reported and drawn at the nearest size on the scale. */
export function sym(name, size = ICON.medium, cls = "") {
  if (typeof size === "string") size = ICON[size];
  if (!SCALE.includes(size)) {
    console.warn(`sym("${name}"): ${size} isn't on the icon scale`);
    size = SCALE.reduce((a, b) => (Math.abs(b - size) < Math.abs(a - size) ? b : a));
  }
  const sizeClass = size === 16 ? "" : ` s${size}`;
  return `<span class="sym${sizeClass} ${cls}" style="--sym:url('/_symbol/${esc(name)}.png')" aria-hidden="true"></span>`;
}

export function hue(text) {
  let h = 0;
  for (const c of String(text)) h = (h * 31 + c.charCodeAt(0)) % 360;
  return h;
}

/** A site's icon (fetched by Skoll from the site itself), or a letter tile if it has none. */
export function fav(host, size = 16, name) {
  const label = (name || siteName(host) || host || "?").replace(/^[^A-Za-z0-9]+/, "");
  const letter = esc((label[0] || "?").toUpperCase());
  const src = isNative ? `/_icon/${encodeURIComponent(host)}` : `https://${host}/favicon.ico`;
  const cls = size === 16 ? "fav" : `fav s${size}`;
  return `<span class="${cls}" data-l="${letter}" style="--h:${hue(host)}"><img src="${esc(src)}" alt="" loading="lazy" decoding="async" onerror="this.parentNode.classList.add('mono')" onload="this.naturalWidth>=96&&this.parentNode.classList.add('big')"></span>`;
}

// --- Sites ----------------------------------------------------------------------------------

let directory = new Map();
let sitesLoaded;

/** The site directory: names and categories for well-known hosts. */
export function loadSites() {
  sitesLoaded ??= fetch("/data/sites.json").then((r) => r.json())
    .then((data) => { directory = new Map(data.sites.map((s) => [s.host, s])); }, () => {});
  return sitesLoaded;
}

export function hostOf(url) {
  try {
    return new URL(url).hostname.replace(/^www\./, "");
  } catch {
    return "";
  }
}

export function siteInfo(host) {
  return directory.get(host) || directory.get(host?.replace(/^www\./, ""));
}

/** "github.com" → "GitHub" from the directory, else the domain's main label, capitalized. */
export function siteName(host) {
  if (!host) return "";
  const known = siteInfo(host);
  if (known) return known.name;
  const parts = host.split(".");
  const main = parts.length > 2 && parts.at(-2).length <= 3 ? parts.at(-3) : parts.at(-2) ?? parts[0];
  return main ? main[0].toUpperCase() + main.slice(1) : host;
}

export function prettyURL(url) {
  try {
    const u = new URL(url);
    const path = (u.pathname + u.search).replace(/\/$/, "");
    return u.hostname.replace(/^www\./, "") + (path === "" ? "" : path);
  } catch {
    return url;
  }
}

// --- Numbers and dates ----------------------------------------------------------------------

const nf = new Intl.NumberFormat();
export const fmt = (n) => nf.format(Math.round(n));
export const plural = (n, one, many = one + "s") => `${fmt(n)} ${n === 1 ? one : many}`;

export const DAY = 86400000;
/** Dates in English like the rest of Skoll (with day-month order); numbers follow the system. */
export const DATE_LOCALE = "en-GB";

export function dayKey(date) {
  const d = new Date(date);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
}

export function startOfDay(date = Date.now()) {
  const d = new Date(date);
  d.setHours(0, 0, 0, 0);
  return d.getTime();
}

/** The date `n` days before today, at local midnight. */
export const daysAgo = (n) => {
  const d = new Date();
  d.setHours(0, 0, 0, 0);
  d.setDate(d.getDate() - n);
  return d.getTime();
};

export function dayLabel(ms) {
  const diff = Math.round((startOfDay() - startOfDay(ms)) / DAY);
  if (diff === 0) return "Today";
  if (diff === 1) return "Yesterday";
  const opts = diff < 7 ? { weekday: "long" } : { weekday: "long", day: "numeric", month: "long" };
  return new Date(ms).toLocaleDateString(DATE_LOCALE, opts);
}

export const longDate = (ms) => new Date(ms).toLocaleDateString(DATE_LOCALE, { day: "numeric", month: "long", year: "numeric" });
export const shortDate = (ms) => new Date(ms).toLocaleDateString(DATE_LOCALE, { day: "numeric", month: "short", year: new Date(ms).getFullYear() === new Date().getFullYear() ? undefined : "numeric" });
export const timeOf = (ms) => new Date(ms).toLocaleTimeString(DATE_LOCALE, { hour: "2-digit", minute: "2-digit" });

export function ago(ms) {
  const s = (Date.now() - ms) / 1000;
  if (s < 60) return "just now";
  if (s < 3600) return `${Math.floor(s / 60)} min ago`;
  if (s < 86400) return `${Math.floor(s / 3600)} hr ago`;
  const d = Math.floor(s / 86400);
  if (d < 30) return d === 1 ? "yesterday" : `${d} days ago`;
  if (d < 365) return `${Math.floor(d / 30)} mo ago`;
  return `${Math.floor(d / 365)} yr ago`;
}

// --- Bits of UI -----------------------------------------------------------------------------

export function toast(message, symbol = "checkmark.circle.fill") {
  $$(".toast").forEach((t) => t.remove());
  const el = document.createElement("div");
  el.className = "toast";
  el.innerHTML = `${sym(symbol, 16)}<span>${esc(message)}</span>`;
  document.body.append(el);
  setTimeout(() => el.remove(), 1900);
}

/** A popover menu under `anchor` (an element, or {x, y}). items: {label, symbol, action, danger} or "-". */
export function menu(anchor, items) {
  closeMenus();
  const el = document.createElement("div");
  el.className = "menu";
  for (const item of items) {
    if (item === "-") {
      el.append(document.createElement("hr"));
      continue;
    }
    const b = document.createElement("button");
    b.innerHTML = `${item.symbol ? sym(item.symbol, 14) : ""}<span>${esc(item.label)}</span>`;
    if (item.danger) b.classList.add("danger");
    b.onclick = (e) => {
      e.stopPropagation();
      closeMenus();
      item.action();
    };
    el.append(b);
  }
  document.body.append(el);
  const r = anchor instanceof Element ? anchor.getBoundingClientRect() : { left: anchor.x, right: anchor.x, bottom: anchor.y, top: anchor.y };
  const w = el.offsetWidth, h = el.offsetHeight;
  let x = anchor instanceof Element ? r.right - w : r.left;
  let y = r.bottom + 4;
  if (y + h > innerHeight - 8) y = r.top - h - 4;
  el.style.left = `${Math.max(8, Math.min(x, innerWidth - w - 8))}px`;
  el.style.top = `${Math.max(8, y)}px`;
  setTimeout(() => addEventListener("mousedown", outside), 0);
  function outside(e) {
    if (!el.contains(e.target)) closeMenus();
  }
  el._cleanup = () => removeEventListener("mousedown", outside);
  return el;
}

export function closeMenus() {
  $$(".menu").forEach((m) => {
    m._cleanup?.();
    m.remove();
  });
}
addEventListener("keydown", (e) => e.key === "Escape" && closeMenus());
addEventListener("blur", closeMenus);

/**
 * A modal form. fields: [{name, label, value, type: "text"|"url"|"select"|"textarea", options}].
 * Resolves with the values, null when cancelled, or "delete" when the delete button was used.
 */
export function form({ title, fields, submit = "Save", danger }) {
  return new Promise((resolve) => {
    const d = document.createElement("dialog");
    const inputs = fields.map((f) => {
      const id = `f-${f.name}`;
      if (f.type === "select") {
        const opts = f.options.map((o) => `<option value="${esc(o.value)}" ${o.value === f.value ? "selected" : ""}>${esc(o.label)}</option>`).join("");
        return `<label for="${id}">${esc(f.label)}<span class="select"><select class="field" id="${id}" name="${f.name}">${opts}</select></span></label>`;
      }
      if (f.type === "textarea") {
        return `<label for="${id}">${esc(f.label)}<textarea class="field" id="${id}" name="${f.name}" rows="${f.rows || 5}">${esc(f.value)}</textarea></label>`;
      }
      return `<label for="${id}">${esc(f.label)}<input class="field" id="${id}" name="${f.name}" type="text" value="${esc(f.value)}" placeholder="${esc(f.placeholder || "")}" ${f.required ? "required" : ""} spellcheck="false" autocomplete="off"></label>`;
    }).join("");
    d.innerHTML = `<form method="dialog"><h2>${esc(title)}</h2>${inputs}
      <div class="buttons">${danger ? `<button class="btn plain danger" value="delete" formnovalidate>${esc(danger)}</button><span class="spacer"></span>` : ""}
      <button class="btn" value="cancel" formnovalidate>Cancel</button><button class="btn primary" value="ok">${esc(submit)}</button></div></form>`;
    document.body.append(d);
    d.addEventListener("close", () => {
      const result = d.returnValue;
      const values = Object.fromEntries(new FormData(d.querySelector("form")));
      d.remove();
      resolve(result === "ok" ? values : result === "delete" ? "delete" : null);
    });
    d.showModal();
    const first = d.querySelector("input, textarea");
    first?.focus();
    first?.select?.();
  });
}

// An extension's panel (Safety) is a view laid over the page, so it would
// cover any modal dialog: Skoll hides it while one is open.
if (isNative && window.HTMLDialogElement) {
  const showModal = HTMLDialogElement.prototype.showModal;
  HTMLDialogElement.prototype.showModal = function () {
    call("extension.hidden", { hidden: true });
    this.addEventListener("close", () => {
      if (!document.querySelector("dialog[open]")) call("extension.hidden", { hidden: false });
    }, { once: true });
    return showModal.call(this);
  };
}

/** Asks before something destructive. With `checkbox` (its label), it resolves to { ok, checked }
 *  instead of a boolean; the box starts unticked. */
export async function confirmDialog(title, message, action = "Delete", { checkbox } = {}) {
  return new Promise((resolve) => {
    const d = document.createElement("dialog");
    d.innerHTML = `<form method="dialog"><h2>${esc(title)}</h2><p class="muted">${esc(message)}</p>
      ${checkbox ? `<label class="setting check"><span class="meta"><span>${esc(checkbox)}</span></span><span class="toggle"><input type="checkbox" name="extra"><i></i></span></label>` : ""}
      <div class="buttons"><button class="btn" value="cancel">Cancel</button><button class="btn primary" value="ok" style="background:var(--red-fill)">${sym("trash", 12)}${esc(action)}</button></div></form>`;
    document.body.append(d);
    d.addEventListener("close", () => {
      const ok = d.returnValue === "ok";
      const checked = !!d.querySelector('[name="extra"]')?.checked;
      d.remove();
      resolve(checkbox ? { ok, checked } : ok);
    });
    d.showModal();
  });
}

/** Runs `fn` now and whenever the page comes back into view (another tab may have changed things,
 *  or Back brought the page out of the back/forward cache). */
export function onShow(fn) {
  fn();
  document.addEventListener("visibilitychange", () => document.visibilityState === "visible" && fn());
  addEventListener("pageshow", (e) => e.persisted && fn());
  addEventListener("skoll-refresh", fn);
}

export const prefs = {
  get: (key, fallback = null) => call("prefs.get", { key }).then((v) => (v ?? fallback)),
  set: (key, value) => call("prefs.set", { key, value }),
};

export async function copy(text, what = "Copied") {
  if (isNative) await call("clipboard.write", { text });
  else await navigator.clipboard?.writeText(text).catch(() => {});
  toast(what);
}

// --- Mock backend (only without Skoll) ------------------------------------------------------

const CATALOG = {
  adBlocker: [
    { id: "ublock", name: "uBlock Origin Lite", developer: "Raymond Hill", detail: "Lightweight, efficient blocking", symbol: "checkerboard.shield", accent: "#8a1c1c", store: "macappstore://apps.apple.com/app/id6745342698" },
  ],
  passwords: [
    { id: "bitwarden", name: "Bitwarden", developer: "Bitwarden Inc.", detail: "Open-source password manager", symbol: "lock.shield", accent: "#175ddc", store: "macappstore://apps.apple.com/app/id1352778147" },
  ],
};

async function mockState() {
  const saved = localStorage.getItem("skoll-mock");
  if (saved) return JSON.parse(saved);
  // Previewed in an ordinary browser, the pages start empty, as a fresh Skoll does.
  const state = {
    folders: [{ id: "favorites", parent: null, title: "Favourites", special: "favorites" },
              { id: "unsorted", parent: null, title: "Unsorted", special: "unsorted" }],
    items: [],
    sites: [],
    installed: { adBlocker: ["ublock"], passwords: ["bitwarden"] },
    selected: { passwords: "bitwarden" },
    active: ["ublock"],
    prefs: {},
  };
  localStorage.setItem("skoll-mock", JSON.stringify(state));
  return state;
}

let nextID = Date.now();

async function mock(cmd, a) {
  const s = await mockState();
  s.active ??= ["adguard"];
  const save = () => localStorage.setItem("skoll-mock", JSON.stringify(s));
  const ok = (v = true) => (save(), v);
  switch (cmd) {
    case "bookmarks.get": return { folders: s.folders, items: s.items };
    case "bookmarks.add": {
      const item = { id: `m${nextID++}`, folder: a.folder || "unsorted", title: a.title, url: a.url, added: Date.now() };
      s.items.push(item);
      return ok(item);
    }
    case "bookmarks.update": {
      const item = s.items.find((i) => i.id === a.id);
      if (!item) return null;
      for (const k of ["title", "url", "folder"]) if (a[k] != null) item[k] = a[k];
      if ("before" in a) {
        s.items.splice(s.items.indexOf(item), 1);
        const at = a.before ? s.items.findIndex((i) => i.id === a.before) : -1;
        at < 0 ? s.items.push(item) : s.items.splice(at, 0, item);
      }
      return ok(item);
    }
    case "bookmarks.remove": s.items = s.items.filter((i) => !a.ids.includes(i.id)); return ok();
    case "folders.add": {
      const f = { id: `mf${nextID++}`, parent: a.parent || null, title: a.title, special: null };
      s.folders.push(f);
      return ok(f);
    }
    case "folders.update": Object.assign(s.folders.find((f) => f.id === a.id) || {}, a.title ? { title: a.title } : {}, "parent" in a ? { parent: a.parent } : {}); return ok();
    case "folders.remove": {
      const doomed = new Set([a.id]);
      let grew = true;
      while (grew) {
        grew = false;
        for (const f of s.folders) if (f.parent && doomed.has(f.parent) && !doomed.has(f.id)) doomed.add(f.id), (grew = true);
      }
      s.folders = s.folders.filter((f) => !doomed.has(f.id));
      s.items = s.items.filter((i) => !doomed.has(i.folder));
      return ok();
    }
    case "history.get": return { sites: s.sites };
    case "history.remove": s.sites = s.sites.filter((x) => !a.hosts.includes(x.host)); return ok();
    case "history.clear": {
      if (a.days == null) s.sites = [];
      else {
        const cutoff = dayKey(daysAgo(a.days - 1));
        for (const x of s.sites) for (const k of Object.keys(x.daily)) if (k >= cutoff) delete x.daily[k];
        s.sites = s.sites.filter((x) => Object.keys(x.daily).length);
      }
      return ok();
    }
    case "history.clearDay":
      for (const x of s.sites) delete x.daily[a.day];
      s.sites = s.sites.filter((x) => Object.keys(x.daily).length);
      return ok();
    case "providers.get": return {
      selected: a.kind === "adBlocker" ? s.active[0] || "none" : s.selected[a.kind] || "none",
      active: a.kind === "adBlocker" ? s.active : [],
      options: CATALOG[a.kind].map((o) => ({ ...o, installed: s.installed[a.kind].includes(o.id) })),
    };
    case "providers.select": s.selected[a.kind] = a.id; return ok();
    case "providers.activate": if (!s.active.includes(a.id)) s.active.push(a.id); return ok();
    case "providers.deactivate": s.active = s.active.filter((x) => x !== a.id); return ok();
    case "providers.getApp": return true;
    case "prefs.get": return s.prefs[a.key] ?? null;
    case "prefs.set": s.prefs[a.key] = a.value; return ok();
    case "clipboard.write": return true;
    case "privacy.get": return { "settings.fraudWarning": true, "settings.httpsOnly": false, "settings.blockCookies": false, "settings.clearOnQuit": false, ...s.privacy };
    case "privacy.set": s.privacy = { ...s.privacy, [a.key]: a.value }; return true;
    case "privacy.sites": return (s.sites ??= [{ name: "github.com", kinds: ["Cookies", "Storage"] }, { name: "reddit.com", kinds: ["Cookies", "Cache"] }]);
    case "privacy.remove": s.sites = (s.sites || []).filter((x) => !a.names.includes(x.name)); return true;
    case "privacy.clearAll": s.sites = []; return true;
    case "containers.get": return (s.containers ??= { groups: [{ id: "google", on: true, edited: false }, { id: "meta", on: true, edited: false }], containers: [
      { id: "1", name: "Gmail", sites: ["mail.google.com", "gmail.com"], group: "google" }, { id: "2", name: "YouTube", sites: ["youtube.com", "youtu.be"], group: "google" }] });
    case "containers.outside": return ["google.com"];
    case "containers.isolate": s.containers.groups.find((g) => g.id === a.group).on = a.value; return true;
    case "containers.save": return a.name ? { id: a.id ?? "9" } : { error: "Give the container a name" };
    case "window.isPrivate": return false;
    case "background.get": return { kind: "solid", color: a.dark ? [0.09, 0.09, 0.1] : [0.96, 0.96, 0.95] };
    case "open": a.newTab ? window.open(a.url) : (location.href = a.url); return true;
    default: console.warn("mock: unknown", cmd); return null;
  }
}
