// The stats page. It reads the catalog at /api/stats and shows one section
// per endpoint, drawn with the endpoint's prebuilt views or as a table.
// The period, the count mode and each section's choices live in the URL.
(function () {
  "use strict";
  const M = Musa;
  const PERIODS = [["7d", "7 days"], ["30d", "30 days"], ["90d", "90 days"], ["365d", "12 months"],
    ["year", String(new Date().getFullYear())], ["all", "All time"], ["custom", "Custom"]];
  const url = new URLSearchParams(location.search);
  const state = {
    period: url.get("from") || url.get("to") ? "custom" : url.get("period") || "30d",
    from: url.get("from") || "",
    to: url.get("to") || "",
    count: url.get("count") || "listens",
  };
  const cards = [];
  let catalog = null;

  function shared() {
    const p = new URLSearchParams();
    if (state.period === "custom") {
      if (state.from) p.set("from", state.from);
      if (state.to) p.set("to", state.to);
    } else p.set("period", state.period);
    if (state.count !== "listens") p.set("count", state.count);
    return p;
  }

  function saveURL() {
    const p = shared();
    for (const c of cards) {
      for (const [k, v] of Object.entries(c.params)) if (v !== c.defaults[k]) p.set(`${c.stat.name}.${k}`, v);
      if (c.viewIndex) p.set(`${c.stat.name}.view`, c.viewIndex);
    }
    const qs = p.toString();
    history.replaceState(null, "", qs ? `?${qs}` : location.pathname);
  }

  function pressed(group, attr, value) {
    for (const b of group.querySelectorAll("button")) b.setAttribute("aria-pressed", String(b.dataset[attr] === value));
  }

  // ---- Header controls ---------------------------------------------------
  const periods = document.getElementById("periods");
  const custom = document.getElementById("custom");
  const fromInput = document.getElementById("from"), toInput = document.getElementById("to");
  for (const [value, label] of PERIODS) {
    periods.append(M.h("button", { type: "button", "data-period": value, onclick: () => {
      state.period = value;
      if (value === "custom" && !state.from) {
        // The local date: toISOString is UTC, a day behind after midnight here.
        const now = new Date();
        const today = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, "0")}-${String(now.getDate()).padStart(2, "0")}`;
        state.from = M.addDays(today, -29);
        state.to = today;
      }
      syncControls();
      if (value !== "custom" || state.from) refresh();
    } }, label));
  }
  fromInput.addEventListener("change", () => { state.from = fromInput.value; refresh(); });
  toInput.addEventListener("change", () => { state.to = toInput.value; refresh(); });
  const countGroup = document.getElementById("count");
  for (const b of countGroup.querySelectorAll("button")) {
    b.addEventListener("click", () => { state.count = b.dataset.count; syncControls(); refresh(); });
  }
  function syncControls() {
    pressed(periods, "period", state.period);
    pressed(countGroup, "count", state.count);
    custom.classList.toggle("open", state.period === "custom");
    fromInput.value = state.from;
    toInput.value = state.to;
  }

  // ---- Sections ----------------------------------------------------------
  function makeCard(stat) {
    const views = stat.views.length ? stat.views : [];
    const choices = Object.entries(stat.params).filter(([, p]) => p.choices);
    const defaults = Object.fromEntries(Object.entries(stat.params).map(([k, p]) => [k, String(p.default)]));
    const params = {};
    for (const [k] of choices) params[k] = url.get(`${stat.name}.${k}`) || defaults[k];
    const allViews = [...views, { type: "Table" }];
    const card = {
      stat, params, defaults, views: allViews,
      viewIndex: Math.min(Number(url.get(`${stat.name}.view`)) || 0, allViews.length - 1),
      data: null,
    };
    const wide = views.some((v) => v.wide);
    const body = M.h("div", { class: "body" });
    const tools = M.h("div", { class: "card-tools" });
    for (const [k, p] of choices) {
      const select = M.h("select", { "aria-label": M.label(k), onchange: (e) => { params[k] = e.target.value; load(card); } },
        p.choices.map((c) => M.h("option", { value: c, selected: c === params[k] }, M.label(String(c)))));
      tools.append(select);
    }
    const tabs = M.h("div", { class: "tabs", role: "group", "aria-label": "View" });
    if (allViews.length > 1) {
      allViews.forEach((v, i) => tabs.append(M.h("button", {
        type: "button", "aria-pressed": String(i === card.viewIndex),
        onclick: () => { card.viewIndex = i; pressedIndex(tabs, i); render(card); saveURL(); },
      }, viewName(v, allViews))));
      tools.append(tabs);
    }
    const jsonLink = M.h("a", { target: "_blank" }, "JSON");
    const pageLink = M.h("a", { target: "_blank" }, "Open as page");
    card.el = M.h("section", { class: "card" + (wide ? " wide" : ""), id: `s-${stat.name}` },
      M.h("div", { class: "card-head" },
        M.h("div", { class: "titles" }, M.h("h2", null, stat.title), M.h("p", { class: "desc" }, stat.description)),
        tools),
      body,
      M.h("div", { class: "foot" }, M.h("span", { class: "note" }), M.h("span", null, pageLink, " · ", jsonLink)),
    );
    card.body = body;
    card.links = { json: jsonLink, page: pageLink };
    return card;
  }

  function viewName(v, all) {
    const names = { Bar: "Bars", Line: "Line", Tiles: "Tiles", BarList: "List", Heatmap: "Grid", Histogram: "Bars", Donut: "Donut", Calendar: "Calendar", Stack: "Mix", Table: "Table" };
    const base = names[v.type] || v.type;
    const same = all.filter((x) => x.type === v.type);
    return same.length > 1 ? `${base} (${v.y || v.value})` : base;
  }

  function pressedIndex(group, i) {
    [...group.querySelectorAll("button")].forEach((b, j) => b.setAttribute("aria-pressed", String(i === j)));
  }

  function query(card) {
    const p = shared();
    for (const [k, v] of Object.entries(card.params)) if (v !== card.defaults[k]) p.set(k, v);
    // Shorter lists than the API default keep the page compact.
    if ("limit" in card.stat.params) p.set("limit", 10);
    return p.toString();
  }

  async function load(card) {
    const qs = query(card);
    card.links.json.href = `/api/stats/${card.stat.name}?${qs}`;
    card.links.page.href = `/views/${card.stat.name}?${qs}`;
    card.body.classList.add("loading");
    const token = (card.token = {});
    saveURL();
    try {
      const data = await M.getJSON(`/api/stats/${card.stat.name}?${qs}`);
      if (card.token !== token) return;
      card.data = data;
      if (card.stat.name === "summary" || !document.getElementById("range").textContent) showRange(data.period);
      render(card);
    } catch (err) {
      if (card.token !== token) return;
      card.data = null;
      if (card.body._musaObserver) card.body._musaObserver.disconnect();
      card.body.replaceChildren(M.h("p", { class: "msg error" }, err.message));
    } finally {
      if (card.token === token) card.body.classList.remove("loading");
    }
  }

  function render(card) {
    if (!card.data) return;
    const view = card.views[card.viewIndex];
    M.draw(card.body, card.data, view, { stat: card.stat, open: openDetail });
    const note = card.el.querySelector(".note");
    const b = card.data.bucket || card.data.series_bucket;
    note.textContent = b ? `${card.data.bucket ? "Bucket" : "Sparkline"}: ${b}` : card.stat.counting ? "" : "Counts every play";
  }

  function showRange(period) {
    const days = period.days === 1 ? "1 day" : `${M.num(period.days)} days`;
    document.getElementById("range").textContent = `${M.range(period)} · ${days}`;
  }

  function refresh() {
    syncControls();
    document.getElementById("range").textContent = "";
    for (const c of cards) load(c);
    loadPlays(true);
  }

  // ---- Recent plays ------------------------------------------------------
  const plays = { el: null, list: null, more: null, before: null };
  function makePlaysCard() {
    plays.list = M.h("ol", { class: "plays" });
    plays.more = M.h("button", { type: "button", class: "more", onclick: () => loadPlays(false) }, "Show more");
    plays.el = M.h("section", { class: "card wide", id: "s-plays" },
      M.h("div", { class: "card-head" }, M.h("div", { class: "titles" },
        M.h("h2", null, "Recent plays"), M.h("p", { class: "desc" }, "Every play, newest first, from GET /api/plays."))),
      plays.list, plays.more);
    return plays.el;
  }
  async function loadPlays(reset) {
    if (!reset && plays.token) return; // a load is under way
    const token = (plays.token = {});
    if (reset) plays.before = plays.afterId = null;
    const qs = new URLSearchParams({ limit: 25 });
    if (plays.before) qs.set("before", plays.before);
    // Plays that started at the same moment as the last one shown come next.
    if (plays.afterId) qs.set("after_id", plays.afterId);
    try {
      const data = await M.getJSON(`/api/plays?${qs}`);
      if (plays.token !== token) return;
      if (reset) plays.list.replaceChildren();
      if (!data.items.length && reset) plays.list.append(M.h("li", { class: "msg" }, "No plays yet"));
      for (const p of data.items) {
        const status = p.is_listen ? ["listen", "Listen"] : p.is_skip ? ["skip", "Skipped"] : ["", "Partial"];
        const li = M.h("li", { class: "click", tabindex: 0 },
          M.h("div", { class: "when" }, p.local_time, M.h("br"), M.date(p.local_date, "short")),
          M.thumb(p.image, p.title),
          M.h("div", { class: "main", style: { minWidth: 0 } },
            M.h("div", { class: "name", style: { whiteSpace: "nowrap", overflow: "hidden", textOverflow: "ellipsis", fontWeight: 560 } }, p.title),
            M.h("div", { class: "sub", style: { whiteSpace: "nowrap", overflow: "hidden", textOverflow: "ellipsis", color: "var(--text-2)", fontSize: "13px" } },
              [(p.artist_names || []).join(", "), p.album_title].filter(Boolean).join(" · "))),
          M.h("span", { class: `chip ${status[0]}`, title: `${M.num(p.ms_played / 1000)} s played${p.end_reason ? ", " + p.end_reason.replace(/_/g, " ") : ""}` }, status[1]),
        );
        li.addEventListener("click", () => openDetail("track", p.track_id));
        plays.list.append(li);
      }
      plays.before = data.next_before;
      plays.afterId = data.next_after_id;
      plays.more.style.display = data.next_before ? "" : "none";
    } catch (err) {
      if (plays.token !== token) return;
      if (reset) plays.list.replaceChildren();
      plays.list.append(M.h("li", { class: "msg error" }, err.message));
    } finally {
      if (plays.token === token) plays.token = null;
    }
  }

  // ---- Item detail -------------------------------------------------------
  const dialog = document.getElementById("detail");
  dialog.addEventListener("click", (e) => { if (e.target === dialog) dialog.close(); });
  async function openDetail(kind, id, usePeriod) {
    const detailStats = catalog.endpoints.filter((e) => e.name.startsWith(`${kind}/<id>`));
    if (!detailStats.length) return;
    const p = usePeriod ? shared() : new URLSearchParams(state.count !== "listens" ? { count: state.count } : {});
    const qs = p.toString();
    const head = M.h("div", { class: "detail-head" });
    const body = M.h("div", { class: "detail-body" });
    dialog.replaceChildren(head, body);
    if (!dialog.open) dialog.showModal();
    const sections = detailStats.map((stat) => {
      const el = M.h("div", { class: "body" });
      body.append(M.h("section", { class: "card" },
        M.h("div", { class: "card-head" }, M.h("div", { class: "titles" }, M.h("h2", null, stat.title))), el));
      return { stat, el };
    });
    const path = (stat) => stat.name.replace("<id>", encodeURIComponent(id));
    await Promise.all(sections.map(async ({ stat, el }) => {
      try {
        const data = await M.getJSON(`/api/stats/${path(stat)}?${qs}`);
        if (stat.returns === "item" && !head.childElementCount) {
          const it = data.item;
          const name = it.title || it.name || id;
          const sub = [(it.artist_names || []).join(", "), it.album_title].filter(Boolean).join(" · ");
          const toggle = M.h("div", { class: "seg", role: "group" },
            M.h("button", { type: "button", "aria-pressed": String(!usePeriod), onclick: () => openDetail(kind, id, false) }, "All time"),
            M.h("button", { type: "button", "aria-pressed": String(!!usePeriod), onclick: () => openDetail(kind, id, true) }, "Selected period"));
          head.append(M.thumb(it.image, name, kind === "artist"),
            M.h("div", { style: { minWidth: 0 } }, M.h("h2", null, name, it.version ? ` (${it.version})` : ""),
              M.h("div", { class: "sub" }, `${M.label(kind)}${sub ? " · " + sub : ""}`),
              M.h("div", { class: "sub", style: { marginTop: "6px" } }, toggle)),
            M.h("button", { type: "button", class: "close", "aria-label": "Close", onclick: () => dialog.close() }, "×"));
        }
        const views = stat.views.length ? stat.views : [{ type: "Table" }];
        for (const v of views) {
          const box = M.h("div", { style: { marginBottom: "14px" } });
          el.append(box);
          M.draw(box, data, v, { stat, open: openDetail });
        }
      } catch (err) {
        el.append(M.h("p", { class: "msg error" }, err.message));
      }
    }));
  }

  // ---- Start -------------------------------------------------------------
  async function start() {
    syncControls();
    const sections = document.getElementById("sections");
    try {
      catalog = await M.getJSON("/api/stats");
    } catch (err) {
      sections.append(M.h("p", { class: "msg error" }, `Could not load the catalog: ${err.message}`));
      return;
    }
    for (const stat of catalog.endpoints) {
      if (stat.path_params.length) continue; // shown in the item detail
      const card = makeCard(stat);
      cards.push(card);
      sections.append(card.el);
    }
    sections.append(makePlaysCard());
    refresh();
  }
  start();
})();
