import { call, esc, sym, fav, loadSites, siteName, hostOf, prettyURL, fmt, plural, onShow, form, confirmDialog, menu, toast, shortDate, longDate, prefs, $, $$ } from "./common.js";

let data = { folders: [], items: [] };
let view = "list";
let sort = "manual";
let query = "";

const SPECIAL = {
  all: { title: "All Bookmarks", symbol: "books.vertical" },
  favorites: { symbol: "star" },
  unsorted: { symbol: "tray" },
};

const current = () => decodeURIComponent(location.hash.slice(1)) || "favorites";
const folderByID = (id) => data.folders.find((f) => f.id === id);
const children = (id) => data.folders.filter((f) => (f.parent || null) === id && !f.special);
const itemsIn = (id) => data.items.filter((i) => i.folder === id);

/** Folder path for display ("Developer › Web"). */
function folderPath(id) {
  const parts = [];
  for (let f = folderByID(id); f; f = folderByID(f.parent)) parts.unshift(f.title);
  return parts.join(" › ");
}

/** Every folder in tree order, with its depth: for the sidebar and the folder pickers. */
function tree() {
  const out = [];
  const visit = (parent, depth) => {
    for (const f of children(parent)) {
      out.push({ folder: f, depth });
      visit(f.id, depth + 1);
    }
  };
  visit(null, 0);
  return out;
}

function folderOptions() {
  const specials = data.folders.filter((f) => f.special).map((f) => ({ value: f.id, label: f.title }));
  return [...specials, ...tree().map(({ folder, depth }) => ({ value: folder.id, label: " ".repeat(depth) + folder.title }))];
}

// --- Loading --------------------------------------------------------------------------------

addEventListener("hashchange", render);
$("#search").addEventListener("input", (e) => {
  query = e.target.value.trim().toLowerCase();
  render();
});
$("#sort").addEventListener("change", (e) => {
  sort = e.target.value;
  prefs.set("bookmarks.sort", sort);
  render();
});
for (const b of $$("#view button")) {
  b.onclick = () => {
    view = b.dataset.view;
    prefs.set("bookmarks.view", view);
    render();
  };
}
$("#add").onclick = () => addBookmark();
$("#new-folder").onclick = () => newFolder(null);
$("#more").onclick = (e) => folderMenu(e.currentTarget);

(async () => {
  view = await prefs.get("bookmarks.view", "list");
  sort = await prefs.get("bookmarks.sort", "manual");
  $("#sort").value = sort;
  onShow(load);
})();

async function load() {
  await loadSites();
  // Favorites are edited here; the New Tab page shows them.
  data = await call("bookmarks.get");
  render();
}

// --- Rendering ------------------------------------------------------------------------------

function render() {
  const id = current();
  if (id !== "all" && !folderByID(id)) {
    location.replace("#favorites");
    return;
  }
  renderSidebar(id);
  for (const b of $$("#view button")) b.classList.toggle("on", b.dataset.view === view);

  const searching = query.length > 0;
  const folder = folderByID(id);
  const title = searching ? "Search" : id === "all" ? SPECIAL.all.title : folder.title;
  const symbol = searching ? "magnifyingglass" : id === "all" ? SPECIAL.all.symbol : SPECIAL[folder?.special]?.symbol || "folder";
  $("#title").innerHTML = `${sym(symbol, 20, "muted")}<span>${esc(title)}</span>`;

  let items = searching
    ? data.items.filter((i) => i.title.toLowerCase().includes(query) || i.url.toLowerCase().includes(query))
    : id === "all" ? data.items : itemsIn(id);
  const subfolders = searching || id === "all" ? [] : children(id);
  items = sorted(items);

  $("#subtitle").textContent = searching
    ? `${plural(items.length, "result")} for “${query}”`
    : [subfolders.length && plural(subfolders.length, "folder"), plural(items.length, "bookmark")].filter(Boolean).join(", ");
  document.title = searching || id === "all" ? "Bookmarks" : `Bookmarks | ${title}`;

  const showWhere = searching || id === "all";
  const content = $("#content");
  if (!items.length && !subfolders.length) {
    content.innerHTML = `<div class="empty">${sym(searching ? "magnifyingglass" : "bookmark", 44)}<div><h3>${searching ? "No bookmarks found" : "No bookmarks here yet"}</h3>
      <p class="sub">${searching ? "Try another word, or part of the address." : "Add one with the Add button, or drag bookmarks here from another folder."}</p></div></div>`;
    return;
  }
  if (view === "grid") {
    content.innerHTML = `<div class="grid">${subfolders.map(folderCard).join("")}${items.map((i) => itemCard(i, showWhere)).join("")}</div>`;
  } else {
    content.innerHTML = `<div class="list glass">${subfolders.map(folderRow).join("")}${items.map((i) => itemRow(i, showWhere)).join("")}</div>`;
  }
  wireItems(content);
}

function sorted(items) {
  const list = [...items];
  if (sort === "name") list.sort((a, b) => a.title.localeCompare(b.title));
  else if (sort === "added") list.sort((a, b) => b.added - a.added);
  else if (sort === "site") list.sort((a, b) => hostOf(a.url).localeCompare(hostOf(b.url)) || a.title.localeCompare(b.title));
  return list;
}

function renderSidebar(selected) {
  // A folder's count includes its subfolders.
  const count = (id) => itemsIn(id).length + children(id).reduce((n, f) => n + count(f.id), 0) || "";
  const row = (id, title, symbol, depth = 0, n) =>
    `<a class="folder ${id === selected && !query ? "on" : ""}" href="#${esc(id)}" data-folder="${esc(id)}" style="--depth:${depth}">${sym(symbol, 14)}<span class="truncate">${esc(title)}</span><span class="count">${n ?? ""}</span></a>`;
  const specials = data.folders.filter((f) => f.special);
  const folders = tree();
  $("#folders").innerHTML =
    `<div class="folder-list glass">${row("all", SPECIAL.all.title, SPECIAL.all.symbol, 0, data.items.length) +
      specials.map((f) => row(f.id, f.title, SPECIAL[f.special].symbol, 0, count(f.id))).join("")}</div>` +
    (folders.length ? `<div class="caps">Folders</div><div class="folder-list glass">${
      folders.map(({ folder, depth }) => row(folder.id, folder.title, "folder", depth, count(folder.id))).join("")}</div>` : "");

  for (const el of $$("#folders .folder")) {
    if (el.dataset.folder === "all") continue;
    el.addEventListener("dragover", (e) => {
      if (!e.dataTransfer.types.includes("text/x-skoll-bookmark")) return;
      e.preventDefault();
      el.classList.add("drop");
    });
    el.addEventListener("dragleave", () => el.classList.remove("drop"));
    el.addEventListener("drop", async (e) => {
      e.preventDefault();
      el.classList.remove("drop");
      const id = e.dataTransfer.getData("text/x-skoll-bookmark");
      if (!id) return;
      await call("bookmarks.update", { id, folder: el.dataset.folder, before: null });
      toast(`Moved to ${folderByID(el.dataset.folder)?.title}`, "folder.fill");
      load();
    });
  }
}

function folderRow(f) {
  return `<a class="row subfolder" href="#${esc(f.id)}">${sym("folder.fill", 16, "folder-glyph")}<span class="t"><span class="title truncate">${esc(f.title)}</span><span class="url">${plural(itemsIn(f.id).length, "bookmark")}</span></span><span></span><span></span><span></span></a>`;
}

function folderCard(f) {
  return `<a class="card-item glass" href="#${esc(f.id)}"><span class="sym s32" style="--sym:url('/_symbol/folder.fill.png'); color: var(--accent)"></span><span class="title">${esc(f.title)}</span><span class="url">${plural(itemsIn(f.id).length, "bookmark")}</span></a>`;
}

const tools = (id) => `<span class="tools"><button data-edit="${id}" title="Edit">${sym("pencil", 14)}</button><button data-menu="${id}" title="More">${sym("ellipsis", 14)}</button></span>`;

function itemRow(item, showWhere) {
  const host = hostOf(item.url);
  return `<a class="row item" href="${esc(item.url)}" data-id="${item.id}" draggable="true" title="${esc(item.url)}">
    ${fav(host, 20, item.title)}
    <span class="t"><span class="title truncate">${esc(item.title)}</span><span class="url truncate">${esc(prettyURL(item.url))}</span></span>
    ${showWhere ? `<span class="where">${sym(SPECIAL[folderByID(item.folder)?.special]?.symbol || "folder", 12)}${esc(folderPath(item.folder))}</span>` : "<span></span>"}
    <span class="date" title="Added ${esc(longDate(item.added))}">${esc(shortDate(item.added))}</span>
    ${tools(item.id)}</a>`;
}

function itemCard(item, showWhere) {
  const host = hostOf(item.url);
  return `<a class="card-item item glass" href="${esc(item.url)}" data-id="${item.id}" draggable="true" title="${esc(item.url)}">
    ${fav(host, 32, item.title)}<span class="title">${esc(item.title)}</span>
    <span class="url truncate">${esc(showWhere ? folderPath(item.folder) : prettyURL(item.url))}</span>
    <span class="tools"><button data-menu="${item.id}" title="More">${sym("ellipsis", 14)}</button></span></a>`;
}

function wireItems(root) {
  const manual = sort === "manual" && !query && current() !== "all";
  for (const el of $$(".item", root)) {
    const id = el.dataset.id;
    el.addEventListener("dragstart", (e) => {
      const item = data.items.find((i) => i.id === id);
      e.dataTransfer.setData("text/x-skoll-bookmark", id);
      e.dataTransfer.setData("text/uri-list", item.url);
      e.dataTransfer.setData("text/plain", item.url);
      e.dataTransfer.effectAllowed = "copyMove";
      el.classList.add("dragging");
    });
    el.addEventListener("dragend", () => el.classList.remove("dragging"));
    if (manual) {
      el.addEventListener("dragover", (e) => {
        if (!e.dataTransfer.types.includes("text/x-skoll-bookmark")) return;
        e.preventDefault();
        $$(".drop-before").forEach((x) => x.classList.remove("drop-before"));
        el.classList.add("drop-before");
      });
      el.addEventListener("dragleave", () => el.classList.remove("drop-before"));
      el.addEventListener("drop", async (e) => {
        e.preventDefault();
        el.classList.remove("drop-before");
        const moving = e.dataTransfer.getData("text/x-skoll-bookmark");
        if (!moving || moving === id) return;
        await call("bookmarks.update", { id: moving, folder: current(), before: id });
        load();
      });
    }
  }
  for (const b of $$("[data-edit]", root)) {
    b.onclick = (e) => {
      e.preventDefault();
      e.stopPropagation();
      edit(b.dataset.edit);
    };
  }
  for (const b of $$("[data-menu]", root)) {
    b.onclick = (e) => {
      e.preventDefault();
      e.stopPropagation();
      itemMenu(b, b.dataset.menu);
    };
  }
}

// --- Actions --------------------------------------------------------------------------------

function itemMenu(anchor, id) {
  const item = data.items.find((i) => i.id === id);
  const row = anchor.closest(".item");
  row?.classList.add("menu-open");
  const m = menu(anchor, [
    { label: "Open in New Tab", symbol: "plus.square.on.square", action: () => call("open", { url: item.url, newTab: true }) },
    { label: "Copy Address", symbol: "link", action: () => call("clipboard.write", { text: item.url }).then(() => toast("Address copied")) },
    "-",
    { label: "Edit…", symbol: "pencil", action: () => edit(id) },
    item.folder === "favorites"
      ? { label: "Remove from Favourites", symbol: "star.slash", action: () => move(id, "unsorted") }
      : { label: "Add to Favourites", symbol: "star", action: () => move(id, "favorites") },
    "-",
    { label: "Delete", symbol: "trash", danger: true, action: () => remove(id) },
  ]);
  const observer = new MutationObserver(() => {
    if (!m.isConnected) {
      row?.classList.remove("menu-open");
      observer.disconnect();
    }
  });
  observer.observe(document.body, { childList: true });
}

async function move(id, folder) {
  await call("bookmarks.update", { id, folder, before: null });
  toast(folder === "favorites" ? "Added to Favourites" : `Moved to ${folderByID(folder)?.title}`, folder === "favorites" ? "star.fill" : "folder.fill");
  load();
}

async function remove(id) {
  const item = data.items.find((i) => i.id === id);
  await call("bookmarks.remove", { ids: [id] });
  toast(`Deleted “${item.title}”`, "trash");
  load();
}

async function edit(id) {
  const item = data.items.find((i) => i.id === id);
  const values = await form({
    title: "Edit Bookmark",
    fields: [
      { name: "title", label: "Name", value: item.title, required: true },
      { name: "url", label: "Address", value: item.url, required: true },
      { name: "folder", label: "Folder", type: "select", value: item.folder, options: folderOptions() },
    ],
    danger: "Delete",
  });
  if (values === "delete") return remove(id);
  if (!values) return;
  const change = { id, title: values.title.trim() || item.title, url: normalizeURL(values.url) || item.url };
  if (values.folder !== item.folder) Object.assign(change, { folder: values.folder, before: null });
  await call("bookmarks.update", change);
  load();
}

async function addBookmark() {
  const here = current();
  const values = await form({
    title: "Add Bookmark",
    fields: [
      { name: "url", label: "Address", placeholder: "example.com", required: true },
      { name: "title", label: "Name", placeholder: "Optional — taken from the site" },
      { name: "folder", label: "Folder", type: "select", value: here === "all" ? "unsorted" : here, options: folderOptions() },
    ],
    submit: "Add",
  });
  if (!values) return;
  const url = normalizeURL(values.url);
  if (!url) return;
  await call("bookmarks.add", { url, title: values.title.trim() || siteName(hostOf(url)), folder: values.folder });
  toast("Bookmark added", "bookmark.fill");
  load();
}

async function newFolder(parent) {
  const values = await form({
    title: parent ? `New Folder in “${folderByID(parent).title}”` : "New Folder",
    fields: [{ name: "title", label: "Name", value: "Untitled Folder", required: true }],
    submit: "Create",
  });
  if (!values?.title?.trim()) return;
  const folder = await call("folders.add", { title: values.title.trim(), parent });
  await load();
  location.replace(`#${folder.id}`);
}

function folderMenu(anchor) {
  const id = current();
  const folder = folderByID(id);
  const items = query ? [] : id === "all" ? data.items : itemsIn(id);
  const entries = [
    { label: `Open ${plural(Math.min(items.length, 20), "Bookmark")} in Tabs`, symbol: "plus.square.on.square", action: () => openAll(items.slice(0, 20)) },
  ];
  if (folder && !folder.special) {
    entries.push("-",
      { label: "Rename Folder…", symbol: "pencil", action: () => renameFolder(folder) },
      { label: "New Subfolder…", symbol: "folder.badge.plus", action: () => newFolder(folder.id) },
      "-",
      { label: "Delete Folder", symbol: "trash", danger: true, action: () => deleteFolder(folder) });
  } else if (folder) {
    entries.push("-", { label: "New Folder…", symbol: "folder.badge.plus", action: () => newFolder(null) });
  }
  menu(anchor, entries);
}

async function openAll(items) {
  for (const item of items) await call("open", { url: item.url, newTab: true, background: true });
  toast(`Opened ${plural(items.length, "tab")}`, "plus.square.on.square");
}

async function renameFolder(folder) {
  const values = await form({ title: "Rename Folder", fields: [{ name: "title", label: "Name", value: folder.title, required: true }] });
  if (!values?.title?.trim()) return;
  await call("folders.update", { id: folder.id, title: values.title.trim() });
  load();
}

async function deleteFolder(folder) {
  const ids = new Set([folder.id]);
  for (const { folder: f } of tree()) if (f.parent && ids.has(f.parent)) ids.add(f.id);
  const count = data.items.filter((i) => ids.has(i.folder)).length;
  const ok = await confirmDialog(`Delete “${folder.title}”?`, count ? `Its ${plural(count, "bookmark")}${ids.size > 1 ? " and subfolders" : ""} will be deleted too.` : "The folder is empty.");
  if (!ok) return;
  await call("folders.remove", { id: folder.id });
  location.replace(`#${folder.parent || "favorites"}`);
  toast(`Deleted “${folder.title}”`, "trash");
  load();
}

function normalizeURL(text) {
  let url = text.trim();
  if (!url) return null;
  if (!/^[a-z][a-z0-9+.-]*:/i.test(url)) url = "https://" + url;
  try {
    return new URL(url).href;
  } catch {
    return null;
  }
}
