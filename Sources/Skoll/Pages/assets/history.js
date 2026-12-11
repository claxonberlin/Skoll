import { call, esc, sym, fav, loadSites, siteName, fmt, plural, onShow, menu, confirmDialog, toast, dayKey, daysAgo, dayLabel, timeOf, startOfDay, DAY, $, $$, DATE_LOCALE } from "./common.js";

let sites = [];
let range = 7;
let query = "";
let shownDays = 10;

$("#search").addEventListener("input", (e) => {
  query = e.target.value.trim().toLowerCase();
  shownDays = 10;
  renderTimeline();
});
for (const b of $$("#range button")) {
  b.onclick = () => {
    range = +b.dataset.days;
    shownDays = 10;
    $$("#range button").forEach((x) => x.classList.toggle("on", x === b));
    renderTimeline();
  };
}
$("#clear").onclick = (e) => menu(e.currentTarget, [
  { label: "Clear Today", action: () => clear(1, "today") },
  { label: "Clear Today and Yesterday", action: () => clear(2, "today and yesterday") },
  { label: "Clear Last 7 Days", action: () => clear(7, "the last 7 days") },
  "-",
  { label: "Clear All History…", danger: true, action: () => clear(null, "all history") },
]);

onShow(load);

async function load() {
  await loadSites();
  ({ sites } = await call("history.get"));
  // Visits recorded before Skoll kept daily counts only know their last day.
  for (const s of sites) if (!s.daily || !Object.keys(s.daily).length) s.daily = { [dayKey(s.lastVisit)]: s.visits };
  renderSummary();
  renderOverview();
  renderTimeline();
}

function visitsOn(key) {
  return sites.reduce((n, s) => n + (s.daily[key] || 0), 0);
}

function renderSummary() {
  const total = sites.reduce((n, s) => n + Object.values(s.daily).reduce((a, b) => a + b, 0), 0);
  const days = new Set(sites.flatMap((s) => Object.keys(s.daily)));
  $("#summary").textContent = sites.length
    ? `${plural(total, "visit")} to ${plural(sites.length, "site")} over ${plural(days.size, "day")}`
    : "Nothing yet";
}

function renderOverview() {
  if (!sites.length) {
    $("#overview").innerHTML = "";
    return;
  }
  // Last 14 days of visits.
  const days = Array.from({ length: 14 }, (_, i) => {
    const ms = daysAgo(13 - i);
    return { ms, n: visitsOn(dayKey(ms)) };
  });
  const max = Math.max(...days.map((d) => d.n), 1);
  const thisWeek = days.slice(7).reduce((a, d) => a + d.n, 0);
  const lastWeek = days.slice(0, 7).reduce((a, d) => a + d.n, 0);
  const change = lastWeek ? Math.round(((thisWeek - lastWeek) / lastWeek) * 100) : 0;

  // Most visited in the last 7 days.
  const week = new Set(days.slice(7).map((d) => dayKey(d.ms)));
  const top = sites
    .map((s) => ({ s, n: Object.entries(s.daily).reduce((a, [k, v]) => a + (week.has(k) ? v : 0), 0) }))
    .filter((x) => x.n)
    .sort((a, b) => b.n - a.n)
    .slice(0, 6);
  const topMax = top[0]?.n || 1;

  const weekday = (ms) => new Date(ms).toLocaleDateString(DATE_LOCALE, { weekday: "narrow" });
  $("#overview").innerHTML = `
    <div class="card glass">
      <div class="top"><div><div class="caps">Last 7 days</div><div class="big">${fmt(thisWeek)} <span class="sub" style="font: 500 12px var(--font)">visits</span></div></div>
        <span class="badge ${change >= 0 ? "accent" : ""}">${change >= 0 ? "▲" : "▼"} ${Math.abs(change)}% vs. the week before</span></div>
      <div class="chart">
        <div class="bars">${days.map((d, i) => `<span class="${i < 7 ? "dim" : ""}" style="height:${Math.max(3, (d.n / max) * 100)}%" title="${esc(dayLabel(d.ms))}: ${plural(d.n, "visit")}"></span>`).join("")}</div>
        <div class="labels">${days.map((d) => `<span>${weekday(d.ms)}</span>`).join("")}</div>
      </div>
    </div>
    <div class="card glass">
      <div class="caps">Most visited this week</div>
      <div class="top-sites">${top.map(({ s, n }) => `
        <a class="top-site" href="${esc(s.url)}" title="${esc(s.host)}">${fav(s.host, 16)}<span class="truncate">${esc(siteName(s.host))}</span>
        <span class="meter"><i style="width:${(n / topMax) * 100}%"></i></span><span class="n">${fmt(n)}</span></a>`).join("")}</div>
    </div>`;
}

function renderTimeline() {
  const el = $("#timeline");
  const matches = (s) => !query || s.host.includes(query) || siteName(s.host).toLowerCase().includes(query);
  const cutoff = range ? dayKey(daysAgo(range - 1)) : "0000";
  // Group by day: each site appears on every day it was visited.
  const byDay = new Map();
  for (const s of sites) {
    if (!matches(s)) continue;
    for (const [key, n] of Object.entries(s.daily)) {
      if (key < cutoff) continue;
      if (!byDay.has(key)) byDay.set(key, []);
      byDay.get(key).push({ s, n });
    }
  }
  const keys = [...byDay.keys()].sort().reverse();
  if (!keys.length) {
    el.innerHTML = `<div class="empty">${sym(query ? "magnifyingglass" : "clock", 44)}<div><h3>${query ? "No matching sites" : "No history"}</h3>
      <p class="sub">${query ? "Try part of the site’s address." : "Sites you visit show up here, one entry per site and day."}</p></div></div>`;
    return;
  }
  const spark = sparklines();
  el.innerHTML = keys.slice(0, shownDays).map((key) => {
    const entries = byDay.get(key).sort((a, b) => (isLast(b.s, key) ? b.s.lastVisit : 0) - (isLast(a.s, key) ? a.s.lastVisit : 0) || b.n - a.n);
    const ms = new Date(key + "T12:00").getTime();
    const total = entries.reduce((a, e) => a + e.n, 0);
    const full = new Date(ms).toLocaleDateString(DATE_LOCALE, { weekday: "long", day: "numeric", month: "long" });
    const label = dayLabel(ms);
    return `<section class="day glass">
      <div class="day-head"><h3>${esc(label)}</h3><span class="sub">${label === full ? "" : esc(full) + " · "}${plural(entries.length, "site")} · ${plural(total, "visit")}</span>
        <button class="btn small plain clear" data-clear-day="${key}">Clear Day</button></div>
      ${entries.map(({ s, n }) => `
        <a class="visit" href="${esc(s.url)}" title="${esc(s.url)}">
          <span class="time">${isLast(s, key) ? esc(timeOf(s.lastVisit)) : ""}</span>
          ${fav(s.host, 16)}
          <span class="t"><span class="name">${esc(siteName(s.host))}</span><span class="host truncate">${esc(s.host)}</span></span>
          ${spark(s)}
          <span class="count">${plural(n, "visit")}</span>
          <button class="remove" data-remove="${esc(s.host)}" title="Remove ${esc(s.host)} from history">${sym("xmark", 12)}</button>
        </a>`).join("")}
    </section>`;
  }).join("") + (keys.length > shownDays ? `<div class="more"><button class="btn" id="older">Show Older</button></div>` : "");

  $("#older")?.addEventListener("click", () => {
    shownDays += 10;
    renderTimeline();
  });
  for (const b of $$("[data-remove]", el)) {
    b.onclick = async (e) => {
      e.preventDefault();
      e.stopPropagation();
      await call("history.remove", { hosts: [b.dataset.remove] });
      toast(`Removed ${b.dataset.remove}`, "trash");
      load();
    };
  }
  for (const b of $$("[data-clear-day]", el)) {
    b.onclick = async () => {
      await call("history.clearDay", { day: b.dataset.clearDay });
      toast(`Cleared ${dayLabel(new Date(b.dataset.clearDay + "T12:00").getTime())}`, "trash");
      load();
    };
  }
}

const isLast = (s, key) => dayKey(s.lastVisit) === key;

/** 14-day sparkline per site, scaled to that site's busiest day. */
function sparklines() {
  const keys = Array.from({ length: 14 }, (_, i) => dayKey(daysAgo(13 - i)));
  return (s) => {
    const values = keys.map((k) => s.daily[k] || 0);
    const max = Math.max(...values, 1);
    const w = 84, h = 18;
    const pts = values.map((v, i) => [(i / 13) * w, h - 1 - (v / max) * (h - 2)]);
    const line = pts.map((p, i) => `${i ? "L" : "M"}${p[0].toFixed(1)},${p[1].toFixed(1)}`).join("");
    return `<svg class="spark" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}" aria-hidden="true"><path class="area" d="${line}L${w},${h}L0,${h}Z"/><path d="${line}"/></svg>`;
  };
}

async function clear(days, what) {
  if (days == null && !(await confirmDialog("Clear all history?", "Every site you visited will be forgotten, along with the suggestions they give in the address field.", "Clear History"))) return;
  await call("history.clear", { days });
  toast(`Cleared ${what}`, "trash");
  load();
}
