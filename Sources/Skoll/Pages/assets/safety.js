// Safety: password managers, blockers and Skoll's own safety settings. The pane on the left lists
// them, with the Security switches in a section of their own; the right side shows only the selected
// item: an extension's own page (laid over #app by Skoll), or Skoll's Websites view (permissions and stored data).
//
// The address picks what's selected: #bitwarden, #ublock (an extension), #passwords or #blockers
// (that kind's active extension), #data, #containers, or #security / #get-more (scroll to that section).
// Tabs saved as skoll://passwords/ or skoll://privacy/ open here on passwords or blockers.

import { call, esc, sym, fav, onShow, toast, confirmDialog, plural, $, $$ } from "./common.js";
import { glyph } from "./providers.js";

const KINDS = {
  passwords: { caps: "Passwords", none: "No password manager is active: Skoll won’t fill or save passwords." },
  adBlocker: { caps: "Blockers", none: "No blocker is active: pages load everything, ads and trackers included." },
};
const OWN = [
  { id: "data", name: "Websites", symbol: "globe" },
  { id: "containers", name: "Containers", symbol: "shippingbox.fill" },
];

let S = null; // what load() fetched
let selected = null; // "ext:<id>", "data" or "containers"
let lastHash = null;

onShow(load);
addEventListener("hashchange", load);

async function load() {
  // The website count waits on WebKit's data store: the pane and the selected page don't.
  const sitesLoaded = call("privacy.sites");
  const [permissions, history] = await Promise.all([call("privacy.permissions"), call("history.get")]);
  const [pw, ad, settings, containers] = await Promise.all([
    call("providers.get", { kind: "passwords" }), call("providers.get", { kind: "adBlocker" }), call("privacy.get"), call("containers.get")]);
  const options = [
    ...pw.options.map((o) => ({ ...o, kind: "passwords" })),
    ...ad.options.map((o) => ({ ...o, kind: "adBlocker" })),
  ];
  const active = new Set([pw.selected, ...(ad.active || [])].filter((id) => id && id !== "none"));
  S = { options, active, settings, permissions, containers, outside: S?.outside ?? [], history: history.sites || [], sites: S?.sites ?? null };
  pickFromAddress();
  renderPane();
  await renderMain();
  S.sites = await sitesLoaded;
  renderPane();
  if (selected === "data") renderMain();
}

const option = (id) => S.options.find((o) => o.id === id);
const isActive = (o) => S.active.has(o.id);
const installed = (kind) => S.options.filter((o) => o.kind === kind && o.installed);

/** Follows the address when it changed (a menu, a link), else keeps the selection. */
function pickFromAddress() {
  const host = location.hostname;
  const asked = location.hash.slice(1) || (host === "passwords" ? "passwords" : host === "privacy" ? "blockers" : "");
  const changed = asked !== lastHash;
  lastHash = asked;
  const firstOf = (kind) => installed(kind).find(isActive) || installed(kind)[0];
  // #data=reddit.com (a tab's Manage Permissions…): Websites, searched for the site, matches unfolded.
  if (changed && asked.startsWith("data=")) {
    selected = "data";
    filter = decodeURIComponent(asked.slice(5));
    show = "all";
    unfoldMatches = true;
  } else if (changed && asked) {
    const o = option(asked);
    if (o?.installed) selected = `ext:${o.id}`;
    else if (asked === "passwords" || asked === "blockers") {
      const first = firstOf(asked === "passwords" ? "passwords" : "adBlocker");
      selected = first ? `ext:${first.id}` : selected;
    } else if (OWN.some((x) => x.id === asked)) selected = asked;
  }
  if (!selected) selected = localStorage.getItem("safety.selected");
  // Something that's no longer there (an extension's app deleted) gives way to the first item.
  const valid = (id) => OWN.some((x) => x.id === id) || (id?.startsWith("ext:") && option(id.slice(4))?.installed);
  if (!valid(selected)) {
    const first = firstOf("passwords") || firstOf("adBlocker");
    selected = first ? `ext:${first.id}` : "data";
  }
  if (changed && (asked === "get-more" || asked === "security")) requestAnimationFrame(() => $(`#${asked}`)?.scrollIntoView({ block: "center" }));
}

/** Puts what the page shows in its address, without reloading: Skoll only reacts to a new address,
 * so a tab's Manage Permissions… for a site asked about before must still differ from it. */
function setHash(hash) {
  if (lastHash === hash) return;
  lastHash = hash;
  history.replaceState(null, "", `#${hash}`);
}

function select(id) {
  if (id === selected) return;
  selected = id;
  setHash(id.startsWith("ext:") ? id.slice(4) : id);
  localStorage.setItem("safety.selected", id);
  for (const r of $$("[data-select]")) r.classList.toggle("selected", r.dataset.select === id);
  renderMain();
}

// --- The pane -------------------------------------------------------------------------------------

function renderPane() {
  const el = $("#skoll");
  const extRow = (o) => `
    <div class="choice pick ${selected === `ext:${o.id}` ? "selected" : ""}" data-select="ext:${esc(o.id)}">
      ${glyph(o)}
      <span class="meta"><span class="name truncate">${esc(o.name)}</span><span class="detail truncate">${isActive(o) ? "Extension active" : "Off"}</span></span>
      <span class="end">${isActive(o)
        ? `<button class="btn small plain remove" data-off="${esc(o.id)}">Turn Off</button>`
        : `<button class="btn small" data-on="${esc(o.id)}">Activate</button>`}</span>
    </div>`;
  const kindSection = (kind) => {
    const list = installed(kind);
    return `<section>
      <div class="caps">${KINDS[kind].caps}</div>
      <div class="choice-list">${list.map(extRow).join("") || `<div class="choice-empty">${KINDS[kind].none}</div>`}</div>
    </section>`;
  };
  const count = S.sites?.length;
  const boxes = activeContainers().length;
  const ownDetail = (id) => id === "containers" ? (boxes ? plural(boxes, "container") : "Off")
    : count == null ? "Counting websites…" : count ? `${plural(count, "website")}` : "None stored";
  const available = S.options.filter((o) => !o.installed);

  el.innerHTML = `
    <div>
      <h1 class="with-glyph"><span class="title-glyph" style="--c: var(--green)">${sym("checkmark.shield.fill", 16)}</span>Safety</h1>
      <p class="intro">Content blocking, Passwords, Privacy, and Security.</p>
    </div>
    ${kindSection("passwords")}
    ${kindSection("adBlocker")}
    <section>
      <div class="caps">Data &amp; Permissions</div>
      <div class="choice-list">${OWN.map((x) => `
        <div class="choice pick ${selected === x.id ? "selected" : ""}" data-select="${x.id}">
          <span class="app-glyph skoll">${sym(x.symbol, 16)}</span>
          <span class="meta"><span class="name truncate">${x.name}</span><span class="detail truncate">${esc(ownDetail(x.id))}</span></span>
        </div>`).join("")}
        ${switches(COOKIES, `
        <button class="setting folds" id="perm-fold" aria-expanded="${permsOpen}">
          <span class="meta"><span>Default permissions</span><span class="detail">For websites without their own</span></span>
          <span class="chev">${sym("chevron.right", 10)}</span></button>
        <div class="fold" ${permsOpen ? "" : "hidden"}><div><div class="perm-defaults">
          ${S.permissions.kinds.map((k) => `
          <div class="perm-default"><span class="kind-glyph">${kindIcon(k.id)}</span><span class="label">${esc(k.title)}</span>
            ${decisionSelect(`data-perm-default="${k.id}"`, k.default, k.defaults)}</div>`).join("")}
          <div class="perm-default" title="For every website, in tabs opened from now on"><span class="kind-glyph">${sym("play.fill", 16)}</span><span class="label">Autoplay</span>
            ${decisionSelect(`data-autoplay`, S.settings["settings.autoplay"], ["muted", "allow", "never"], AUTOPLAY)}</div>
        </div></div></div>`)}</div>
    </section>
    <section id="security">
      <div class="caps">Security</div>
      ${switches(SECURITY)}
    </section>
    ${available.length ? `<section id="get-more">
      <div class="caps">Get more</div>
      <div class="choice-list">${available.map((o) => `
        <div class="choice">
          ${glyph(o)}
          <span class="meta"><span class="name truncate">${esc(o.name)}</span><span class="detail truncate" title="${esc(o.detail)}">${o.kind === "passwords" ? "Password manager" : "Blocker"}</span></span>
          <span class="end"><button class="btn small" data-get="${esc(o.id)}">Get</button></span>
        </div>`).join("")}</div>
    </section>` : ""}`;

  bindSwitches(el);
  $("#perm-fold", el).onclick = (e) => {
    const row = e.currentTarget;
    const fold = row.nextElementSibling;
    permsOpen = !permsOpen;
    row.setAttribute("aria-expanded", permsOpen);
    fold.classList.remove("opening", "closing");
    if (permsOpen) fold.hidden = false;
    fold.classList.add(permsOpen ? "opening" : "closing");
    fold.onanimationend = () => { fold.hidden = !permsOpen; fold.classList.remove("opening", "closing"); };
  };
  const autoplay = $("[data-autoplay]", el);
  if (autoplay) autoplay.onchange = async () => {
    await call("privacy.setAutoplay", { value: autoplay.value });
    S.settings["settings.autoplay"] = autoplay.value;
    toast("Autoplay changes in tabs opened from now on", "play.fill");
  };
  for (const sel of $$("[data-perm-default]", el)) sel.onchange = async () => {
    await call("privacy.setPermission", { kind: sel.dataset.permDefault, decision: sel.value });
    S.permissions.kinds.find((k) => k.id === sel.dataset.permDefault).default = sel.value;
    if (selected === "data") renderMain(); // "Default (Ask)" in the unfolded sites
  };
  for (const r of $$("[data-select]", el)) r.onclick = (e) => { if (!e.target.closest("button")) select(r.dataset.select); };
  for (const b of $$("[data-on]", el)) b.onclick = () => activate(option(b.dataset.on));
  for (const b of $$("[data-off]", el)) b.onclick = () => turnOff(option(b.dataset.off));
  // Getting an extension is getting its app; Skoll finds the extension at the next launch.
  for (const b of $$("[data-get]", el)) b.onclick = () => { const o = option(b.dataset.get); call("providers.getApp", { kind: o.kind, id: o.id }); };
}

async function activate(o) {
  if (o.kind === "passwords") await call("providers.select", { kind: o.kind, id: o.id });
  else await call("providers.activate", { kind: o.kind, id: o.id });
  selected = `ext:${o.id}`;
  localStorage.setItem("safety.selected", selected);
  await load();
  toast(`${o.name} is on`, o.kind === "passwords" ? "key.fill" : "checkmark.shield.fill");
}

async function turnOff(o) {
  if (o.kind === "passwords") await call("providers.select", { kind: o.kind, id: "none" });
  else await call("providers.deactivate", { kind: o.kind, id: o.id });
  await load();
  toast(`${o.name} is off`, o.kind === "passwords" ? "key.slash" : "shield.slash");
}

// --- The right side: only what's selected ---------------------------------------------------------

async function renderMain() {
  const el = $("#app");
  const o = selected.startsWith("ext:") ? option(selected.slice(4)) : null;
  if (o && isActive(o) && (await placeExtension(o.id))) {
    el.className = "ext";
    el.innerHTML = "";
    trackExtension();
    return;
  }
  await hideExtension();
  if (o) {
    el.className = "ext idle";
    el.innerHTML = `<div class="empty idle-state">${glyph(o, true)}
      <div><h3>${esc(o.name)} isn’t active</h3><p class="sub">${o.kind === "passwords" ? "Skoll won’t fill or save passwords. " : ""}Its own page opens here once it’s running.</p></div>
      <button class="btn primary" id="activate">Activate</button></div>`;
    $("#activate").onclick = () => activate(o);
    return;
  }
  el.className = "ext view";
  if (selected === "containers") {
    renderContainers(el);
    S.outside = await call("containers.outside");
    // Only its own notice: a container being edited is left alone.
    if (selected === "containers") renderOutside();
  } else renderData(el);
}

const SECURITY = [
  { key: "settings.fraudWarning", label: "Warn about fraudulent websites" },
  { key: "settings.httpsOnly", label: "Only connect over HTTPS" },
  // WebKit's tracking prevention has no off switch for apps: shown on, and greyed out.
  { label: "Prevent cross-site tracking", detail: "Always on", locked: true },
];
const COOKIES = [
  { key: "settings.blockCookies", label: "Block all cookies", detail: "Logs you out of most sites" },
  { key: "settings.clearOnQuit", label: "Clear history and website data on quit" },
];

let permsOpen = false;

/** Rows with a switch; `lead` is markup for rows above them. */
const switches = (list, lead = "") => `<div class="setting-list">${lead}${list.map((s) => `
  <label class="setting ${s.locked ? "locked" : ""}"><span class="meta"><span>${esc(s.label)}</span>${s.detail ? `<span class="detail">${esc(s.detail)}</span>` : ""}</span>
    <span class="toggle"><input type="checkbox" ${s.locked ? "checked disabled" : `data-setting="${esc(s.key)}" ${S.settings[s.key] ? "checked" : ""}`}><i></i></span></label>`).join("")}</div>`;

function bindSwitches(el) {
  for (const input of $$("[data-setting]", el)) {
    input.onchange = async () => {
      await call("privacy.set", { key: input.dataset.setting, value: input.checked });
      S.settings[input.dataset.setting] = input.checked;
    };
  }
}

// --- Containers -----------------------------------------------------------------------------------

let openBox = null; // the unfolded container's id, or "new"
const GROUPS = {
  google: { name: "Google", label: "Isolate Google services", detail: "Gmail, YouTube, Search, Maps and Docs each get a container" },
  meta: { name: "Meta", label: "Isolate Meta services", detail: "Facebook, Instagram and WhatsApp each get a container" },
};
const groupOn = (id) => S.containers.groups.find((g) => g.id === id)?.on;
const activeContainers = () => S.containers.containers.filter((c) => !c.group || groupOn(c.group));
/** A website to take the container's icon from: mail.google.com, or google.com for "www.google.*". */
const iconHost = (c) => (c.sites[0] || "").split("/")[0].replace(/\.\*$/, ".com");

function boxEditor(c) {
  return `<div class="box-edit" data-box-edit="${esc(c.id)}">
    <label>Name<input class="field" name="name" value="${esc(c.name)}" spellcheck="false" autocomplete="off"></label>
    <label>Websites, one per line<textarea class="field" name="sites" rows="${Math.min(8, Math.max(3, c.sites.length + 1))}" spellcheck="false" placeholder="facebook.com">${esc(c.sites.join("\n"))}</textarea></label>
    <div class="error"></div>
    <div class="buttons"><button class="btn small primary" data-box-save>${c.id === "new" ? "Add" : "Save"}</button>
      ${c.id === "new" ? `<button class="btn small" data-box-cancel>Cancel</button>` : `<span class="spacer"></span>
      <button class="btn small" data-box-clear>Delete Data…</button><button class="btn small" data-box-remove>Remove…</button>`}</div>
  </div>`;
}

function renderContainers(el) {
  const list = openBox === "new" ? [...activeContainers(), { id: "new", name: "", sites: [] }] : activeContainers();
  el.innerHTML = `<div class="view-body">
    <header><h2>Containers</h2><p>Websites in a container keep their cookies, storage and cache to themselves. They can’t see that you’re logged in anywhere else, and you log in once per container.</p>
      <p>A website still knows you while you’re logged in to it, and using one account in several containers links them. Containers don’t hide your IP address.</p></header>
    <section><div class="setting-list">
      ${S.containers.groups.map((g) => `<label class="setting"><span class="meta"><span>${GROUPS[g.id].label}</span><span class="detail">${GROUPS[g.id].detail}</span></span>
        <span class="toggle"><input type="checkbox" data-isolate="${g.id}" ${g.on ? "checked" : ""}><i></i></span></label>`).join("")}
      <div id="outside"></div>
    </div></section>
    <section>
      <div class="setting-list">${list.map((c) => `
        <div class="site-row ${openBox === c.id ? "open" : ""}" data-box="${esc(c.id)}">
          <div class="site-head"><span class="chev">${sym("chevron.right", 10)}</span>
            ${c.id === "new" ? sym("shippingbox.fill", 16) : fav(iconHost(c), 16)}
            <span class="meta"><span class="truncate">${esc(c.name || "New Container")}</span></span>
            <span class="site-end"><span class="detail truncate">${c.id === "new" ? "" : esc(c.sites[0] + (c.sites.length > 1 ? ` and ${c.sites.length - 1} more` : ""))}</span></span>
          </div>
          ${openBox === c.id ? `<div class="fold"><div>${boxEditor(c)}</div></div>` : ""}
        </div>`).join("") || `<div class="site-empty">No containers</div>`}</div>
      <p class="list-note">“example.com” includes its subdomains, “example.com/shop” is only that part, and “example.*” is every country’s version. Signing in to other websites with an account from a container of your own may not work.</p>
      <div class="box-foot"><button class="btn" id="add-box" ${openBox === "new" ? "disabled" : ""}>${sym("plus", 12)} Add Container</button>
        ${S.containers.groups.filter((g) => g.on && g.edited).map((g) => `<button class="btn" data-reset="${g.id}">Restore ${GROUPS[g.id].name} Defaults</button>`).join("")}</div>
    </section>
  </div>`;
  renderOutside();

  const changed = async (message) => {
    S.containers = await call("containers.get");
    renderPane();
    await renderMain();
    if (message) toast(message, "shippingbox.fill");
  };
  for (const input of $$("[data-isolate]", el)) input.onchange = async () => {
    await call("containers.isolate", { group: input.dataset.isolate, value: input.checked });
    openBox = null;
    await changed("Open tabs follow when you reload them");
  };
  for (const head of $$(".site-head", el)) head.onclick = () => {
    const id = head.parentElement.dataset.box;
    openBox = openBox === id ? null : id;
    renderContainers(el);
  };
  $("#add-box", el).onclick = () => { openBox = "new"; renderContainers(el); $("[name=name]", el).focus(); };
  for (const b of $$("[data-reset]", el)) b.onclick = async () => {
    const group = b.dataset.reset;
    await call("containers.reset", { group });
    openBox = null;
    await changed(`${GROUPS[group].name} containers restored`);
  };

  const edit = $("[data-box-edit]", el);
  if (!edit) return;
  const id = edit.dataset.boxEdit;
  const box = list.find((c) => c.id === id);
  $("[data-box-save]", edit).onclick = async () => {
    const result = await call("containers.save", { ...(id === "new" ? {} : { id }),
      name: $("[name=name]", edit).value, sites: $("[name=sites]", edit).value.split(/[\n,]/) });
    if (result.error) { $(".error", edit).textContent = result.error; return; }
    openBox = null;
    await changed("Open tabs follow when you reload them");
  };
  const cancel = $("[data-box-cancel]", edit);
  if (cancel) cancel.onclick = () => { openBox = null; renderContainers(el); };
  const clear = $("[data-box-clear]", edit);
  if (clear) clear.onclick = async () => {
    const { ok } = await confirmDialog(`Delete ${box.name}’s data?`, "Its cookies, storage and cache are deleted, so you’re logged out of the websites in this container.", "Delete");
    if (!ok) return;
    await call("containers.clear", { id });
    await changed(`${box.name}’s data deleted`);
    reloadSites();
  };
  const remove = $("[data-box-remove]", edit);
  if (remove) remove.onclick = async () => {
    const { ok } = await confirmDialog(`Remove ${box.name}?`, "The container and its data are deleted, so you’re logged out of its websites there. They open like any other website from then on.", "Remove");
    if (!ok) return;
    await call("containers.remove", { id });
    openBox = null;
    await changed(`${box.name} removed`);
    reloadSites();
  };
}

/** Data that websites with a container left outside it, such as a login from before. */
function renderOutside() {
  const el = $("#outside");
  if (!el) return;
  const names = S.outside || [];
  el.className = names.length ? "setting" : "";
  el.innerHTML = names.length ? `<span class="meta"><span>${esc(names.slice(0, 2).join(", "))}${names.length > 2 ? ` and ${names.length - 2} more` : ""} also ${names.length === 1 ? "has" : "have"} data outside containers</span>
    <span class="detail">From before, or from signing in to another website with Google or Facebook</span></span><button class="btn small" id="clear-outside">Delete…</button>` : "";
  const button = $("#clear-outside", el);
  if (button) button.onclick = async () => {
    const { ok } = await confirmDialog("Delete the data outside containers?", `Cookies, storage and cache of ${names.join(", ")} outside containers are deleted. Containers keep theirs.`, "Delete");
    if (!ok) return;
    await call("containers.clearOutside");
    S.outside = await call("containers.outside");
    renderOutside();
    reloadSites();
    toast("Data outside containers deleted", "trash");
  };
}

async function reloadSites() {
  S.sites = await call("privacy.sites");
  renderPane();
}

let filter = "";

/** Websites: stored data and permissions, merged per site. A permission joins the data site its host
 * belongs to (meet.jit.si under jit.si), or gets a row of its own. A row's own origin (https://jit.si)
 * holds the site-wide choices, which cover its subdomains; a subdomain's own choice is listed apart.
 * Rows carry when you last visited the site, from history, to list the recent ones first. */
const bareHost = (origin) => origin.replace(/^https?:\/\//, "").replace(/:\d+$/, "");
const hostOfOrigin = (origin) => origin.replace(/^https:\/\//, "");
const under = (host, site) => host === site || host.endsWith(`.${site}`);

function websiteRows() {
  const rows = new Map((S.sites || []).map((x) => [x.name, { name: x.name, host: x.name, kinds: x.kinds, containers: x.containers, origin: `https://${x.name}`, perms: [] }]));
  for (const p of S.permissions.sites) {
    const host = hostOfOrigin(p.origin);
    const bare = bareHost(p.origin);
    const home = [...rows.values()].find((r) => r.kinds && under(bare, r.name));
    const row = home || rows.get(host) || rows.set(host, { name: host, host: bare, kinds: null, origin: p.origin, perms: [] }).get(host);
    if (home && bare === home.name) row.origin = p.origin; // http://localhost:8765 for the "localhost" data
    row.perms.push(p);
  }
  // www.openstreetmap.org is the site itself: its choice shows as the site's own (and is edited
  // where it's saved), unless the site has a choice of its own for that kind too.
  for (const row of rows.values()) {
    for (const p of row.perms) {
      p.siteWide = p.origin === row.origin || (bareHost(p.origin) === `www.${row.host}`
        && !row.perms.some((o) => o.origin === row.origin && o.kind === p.kind));
    }
  }
  for (const row of rows.values()) {
    row.last = Math.max(0, ...S.history.filter((h) => under(h.host, row.host)).map((h) => h.lastVisit || 0));
  }
  return [...rows.values()].sort((x, y) => (y.last - x.last) || x.name.localeCompare(y.name));
}

const kindOf = (id) => S.permissions.kinds.find((k) => k.id === id);
const ICON = { camera: "video", microphone: "mic", location: "location", notifications: "bell" };
const kindIcon = (id, denied = false, size = 16) => sym(`${ICON[id]}${denied ? ".slash" : ""}.fill`, size);
const DECISION = { ask: "Ask", allow: "Allow", deny: "Deny" };
const AUTOPLAY = { muted: "Muted Only", allow: "Allow", never: "Never" };
const decisionSelect = (attrs, value, options, labels = DECISION) => `<span class="select"><select class="field small" ${attrs}>${options.map((o) =>
  `<option value="${o}" ${o === value ? "selected" : ""}>${labels[o]}</option>`).join("")}</select></span>`;
const expanded = new Set();
let justOpened = null;
/** What "Other data" can be: WebKit's kinds besides cookies, storage and cache. */
const OTHER_INFO = `<span class="info">${sym("info.circle", 10)}<span class="pop">
  <b>Other data</b> is anything besides cookies, storage and cache:
  <span>Recent searches in the site’s search fields</span>
  <span>Media keys: licences for copy-protected video and music</span>
  <span>Device ID salt: keeps the camera and microphone IDs a site sees unique to it</span>
  <span>Screen Time records</span>
  <span>WebKit’s own records, such as tracking prevention noting the site was loaded inside another</span>
</span></span>`; // the row that animates open on this render
let unfoldMatches = false;
let show = "all"; // all, permissions

/** A folded row's choices as icons: the kind's symbol when allowed, crossed out when denied. */
function permIcons(row) {
  return row.perms.map((p) => {
    const k = kindOf(p.kind);
    const where = p.siteWide ? "" : ` on ${hostOfOrigin(p.origin)}`;
    return `<span class="perm-icon ${p.decision}" title="${esc(`${k.title} ${p.decision === "allow" ? "allowed" : "denied"}${where}`)}">${kindIcon(p.kind, p.decision === "deny", 10)}</span>`;
  }).join("");
}

/** An unfolded row: every permission for the site, then its subdomains' own choices. */
function permEditor(row) {
  const own = (kind) => row.perms.find((p) => p.siteWide && p.kind === kind.id);
  const others = row.perms.filter((p) => !p.siteWide);
  const select = (origin, kind, value) => decisionSelect(`data-perm-origin="${esc(origin)}" data-perm-kind="${kind.id}"`, value,
    ["ask", "allow", "deny"], { ...DECISION, ask: `Default (${DECISION[kind.default]})` });
  return `<div class="perm-grid">
      <span class="kind">${sym("internaldrive.fill", 16)}Data</span>
      ${row.kinds ? `<button class="btn small" data-remove-data="${esc(row.name)}">Delete</button>` : `<span class="none">None</span>`}
      ${S.permissions.kinds.map((k) => `
      <span class="kind">${kindIcon(k.id)}${esc(k.title)}</span>${select(own(k)?.origin ?? row.origin, k, own(k)?.decision ?? "ask")}`).join("")}
    ${others.map((p) => {
      const k = kindOf(p.kind);
      return `<span class="kind">${kindIcon(k.id)}${esc(k.title)} · ${esc(hostOfOrigin(p.origin))}</span>${select(p.origin, k, p.decision)}`;
    }).join("")}</div>`;
}

function renderData(el) {
  const sites = S.sites;
  const q = filter.trim().toLowerCase();
  const all = sites ? websiteRows() : [];
  const shown = all
    .filter((x) => show === "all" || x.perms.length)
    .filter((x) => x.name.toLowerCase().includes(q) || x.perms.some((p) => p.origin.toLowerCase().includes(q)));
  if (unfoldMatches && sites) {
    unfoldMatches = false;
    for (const x of shown) expanded.add(x.name);
  }
  const narrowed = q || show !== "all";
  const tab = (id, label) => `<button class="${show === id ? "on" : ""}" data-show="${id}">${label}</button>`;
  el.innerHTML = `<div class="view-body">
    <header><h2>Websites</h2><p>Manage each website’s data and permissions.</p>
      <p>A website’s data is its cookies, storage and cache. Delete All also resets every permission, and can clear the sites from history.</p></header>
    <section>
      <div class="data-head">
        <label class="search">${sym("magnifyingglass", 14)}<input class="field" id="filter" type="search" placeholder="Search websites" spellcheck="false" autocomplete="off" value="${esc(filter)}" ${all.length ? "" : "disabled"}></label>
        <span class="seg"><span class="filter-glyph">${sym("line.3.horizontal.decrease", 14)}</span>${tab("all", "All")}${tab("permissions", "Permissions")}</span>
        ${narrowed ? (shown.length ? `<button class="btn" id="remove-shown">${sym("trash", 12)}Delete These</button>` : "")
          : all.length ? `<button class="btn" id="clear-data">${sym("trash", 12)}Delete All…</button>` : ""}
      </div>
      <div class="setting-list">${!sites ? `<div class="site-empty">Counting websites…</div>`
        : shown.map((x) => `
          <div class="site-row ${expanded.has(x.name) ? "open" : ""}" data-site="${esc(x.name)}">
            <div class="site-head">
              <span class="chev">${sym("chevron.right", 10)}</span>
              ${fav(x.host, 16)}
              <span class="meta"><span class="truncate">${esc(x.name)}</span></span>
              <span class="site-end"><span class="detail" title="${esc(x.containers?.length ? `In containers: ${x.containers.join(", ")}` : "")}">${esc(x.kinds ? x.kinds.join(", ") || "Other data" : "No data stored")}${x.perms.length && !(x.kinds && !x.kinds.length) ? "," : ""}</span>
                ${x.kinds && !x.kinds.length ? `${OTHER_INFO}${x.perms.length ? `<span class="detail comma">,</span>` : ""}` : ""}
                ${x.perms.length ? `<span class="perm-icons">${permIcons(x)}</span>` : ""}</span>
            </div>
            ${expanded.has(x.name) ? `<div class="fold ${justOpened === x.name ? "opening" : ""}"><div>${permEditor(x)}</div></div>` : ""}
          </div>`).join("")
        || `<div class="site-empty">${all.length ? "No matching websites" : "No websites yet"}</div>`}</div>
    </section>
  </div>`;
  for (const b of $$("[data-show]", el)) b.onclick = () => { show = b.dataset.show; setHash("data"); renderData(el); };
  for (const head of $$(".site-head", el)) head.onclick = (e) => {
    if (e.target.closest("button")) return;
    const row = head.parentElement;
    const name = row.dataset.site;
    setHash("data");
    if (expanded.has(name)) {
      const fold = $(".fold", row);
      row.classList.remove("open");
      fold.classList.add("closing");
      fold.addEventListener("animationend", () => { expanded.delete(name); renderData(el); }, { once: true });
    } else {
      expanded.add(name);
      justOpened = name;
      renderData(el);
      justOpened = null;
    }
  };
  for (const sel of $$("[data-perm-origin]", el)) sel.onchange = async () => {
    const { permOrigin: origin, permKind: kind } = sel.dataset;
    await call("privacy.setPermission", { origin, kind, decision: sel.value });
    // Default forgets the site's own choice.
    S.permissions.sites = S.permissions.sites.filter((p) => !(p.origin === origin && p.kind === kind));
    if (sel.value !== "ask") S.permissions.sites.push({ origin, kind, decision: sel.value });
    renderData(el);
  };
  const input = $("#filter", el);
  input.oninput = () => {
    filter = input.value;
    setHash("data");
    const at = input.selectionStart;
    renderData(el);
    const again = $("#filter", el);
    again.focus();
    again.setSelectionRange(at, at);
  };
  for (const b of $$("[data-remove-data]", el)) b.onclick = () => removeData(b.dataset.removeData);
  const removeShown = $("#remove-shown", el);
  if (removeShown) removeShown.onclick = () => removeSites(shown);
  const clear = $("#clear-data", el);
  if (clear) clear.onclick = clearData;
}

/** One website's data (cookies, storage, cache); its permissions stay. */
async function removeData(name) {
  await call("privacy.remove", { names: [name] });
  S.sites = S.sites.filter((x) => x.name !== name); // its permissions, if any, get a row of their own
  renderPane();
  renderMain();
}

/** Removes the rows' data and forgets their permissions (subdomains' own choices included). */
async function removeSites(rows) {
  const names = rows.filter((x) => x.kinds).map((x) => x.name);
  const perms = rows.flatMap((x) => x.perms);
  if (names.length) await call("privacy.remove", { names });
  await forget(perms);
  S.sites = S.sites.filter((x) => !names.includes(x.name));
  renderPane();
  renderMain();
}

async function clearData() {
  const { ok, checked: alsoHistory } = await confirmDialog("Delete all websites?",
    "Every website’s cookies, storage, cache and permissions are deleted, so websites forget your logins and preferences. Extensions keep their own data.",
    "Delete All", { checkbox: "Also clear these sites from history" });
  if (!ok) return;
  if (alsoHistory) {
    // The history of every site listed, subdomains included (www.reddit.com under reddit.com).
    const listed = websiteRows().map((x) => x.host);
    const hosts = S.history.map((h) => h.host).filter((h) => listed.some((site) => under(h, site)));
    if (hosts.length) await call("history.remove", { hosts });
    S.history = S.history.filter((h) => !hosts.includes(h.host));
  }
  await call("privacy.clearAll");
  await forget(S.permissions.sites);
  filter = "";
  S.sites = await call("privacy.sites");
  renderPane();
  renderMain();
  toast("Websites deleted", "trash");
}

async function forget(perms) {
  for (const p of perms) await call("privacy.setPermission", { origin: p.origin, kind: p.kind, decision: "ask" });
  const gone = new Set(perms);
  S.permissions.sites = S.permissions.sites.filter((p) => !gone.has(p));
}

// --- The selected extension's own page, laid over #app ---------------------------------------------

let extensionShown = null;
let placing;

async function placeExtension(id) {
  const r = $("#app").getBoundingClientRect();
  const placed = (await call("extension.place", { id, x: r.left, y: r.top, width: r.width, height: r.height })) === true;
  extensionShown = placed ? id : null;
  return placed;
}

function trackExtension() {
  if (placing) return;
  placing = () => extensionShown && placeExtension(extensionShown);
  new ResizeObserver(placing).observe($("#app"));
  addEventListener("resize", placing);
  addEventListener("scroll", placing, { passive: true });
}

async function hideExtension() {
  if (!extensionShown) return;
  extensionShown = null;
  await call("extension.remove");
}
