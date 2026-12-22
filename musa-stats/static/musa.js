// Shared helpers for the view types in static/views/ and the pages.
// A view type is one function: Musa.views.Name = (el, data, view, ctx) => {...}
// el: the element to draw into. data: the endpoint's JSON response.
// view: the view spec from the catalog, such as {type: "BarList", label: "title"}.
// ctx: {stat: catalog entry, open(kind, id): show an item, or null}.
(function () {
  "use strict";
  const M = (window.Musa = { views: {} });
  const SVG_NS = "http://www.w3.org/2000/svg";

  function append(node, kids) {
    for (const kid of kids.flat()) {
      if (kid == null || kid === false) continue;
      node.append(kid instanceof Node ? kid : String(kid));
    }
    return node;
  }

  function setAttrs(node, attrs, isSvg) {
    for (const [k, v] of Object.entries(attrs || {})) {
      if (v == null || v === false) continue;
      if (k === "style" && typeof v === "object") Object.assign(node.style, v);
      else if (k.startsWith("on")) node.addEventListener(k.slice(2), v);
      else if (k === "class" && !isSvg) node.className = v;
      else if (k === "text") node.textContent = v;
      else node.setAttribute(k, v === true ? "" : v);
    }
  }

  M.h = (tag, attrs, ...kids) => {
    const node = document.createElement(tag);
    setAttrs(node, attrs, false);
    return append(node, kids);
  };
  M.s = (tag, attrs, ...kids) => {
    const node = document.createElementNS(SVG_NS, tag);
    setAttrs(node, attrs, true);
    return append(node, kids);
  };
  M.chart = (width, height) =>
    M.s("svg", { class: "chart", viewBox: `0 0 ${width} ${height}`, width, height, role: "img" });

  // Colors are CSS variables, so dark mode needs no redraw.
  M.series = (i) => `var(--series-${(i % 8) + 1})`;
  M.seq = (v, max) => {
    if (!v || !max) return "var(--seq-0)";
    return `var(--seq-${Math.min(6, 1 + Math.floor((v / max) * 5.999))})`;
  };

  // ---- Formatting --------------------------------------------------------
  const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  const DAYS = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
  M.MONTHS = MONTHS;
  M.DAYS = DAYS;

  M.num = (v, digits = 0) =>
    v == null || Number.isNaN(v)
      ? "–"
      : Number(v).toLocaleString("en-US", { maximumFractionDigits: digits });
  M.compact = (v, step) => {
    const a = Math.abs(v);
    // An axis label needs the decimals of its step: 0.25, not 0.3.
    if (step && step < 1) return M.num(v, 3 - Math.floor(Math.log10(step)));
    if (a >= 1e6) return M.num(v / 1e6, 1) + "M";
    if (a >= 1e4) return M.num(v / 1e3, 0) + "K";
    return M.num(v, a < 10 && v % 1 ? 1 : 0);
  };
  M.parseDate = (s) => {
    const [y, m, d] = s.split("-").map(Number);
    return new Date(Date.UTC(y, m - 1, d));
  };
  M.iso = (d) => d.toISOString().slice(0, 10);
  M.addDays = (s, n) => {
    const d = M.parseDate(s);
    d.setUTCDate(d.getUTCDate() + n);
    return M.iso(d);
  };
  M.date = (s, style = "day") => {
    if (!s) return "–";
    const d = M.parseDate(s);
    const day = d.getUTCDate(), mon = MONTHS[d.getUTCMonth()], year = d.getUTCFullYear();
    if (style === "month") return `${mon} ${year}`;
    if (style === "short") return `${day} ${mon}`;
    return `${day} ${mon} ${year}`;
  };
  M.range = (period) => {
    if (!period) return "";
    const a = M.parseDate(period.from), b = M.parseDate(period.to);
    const sameYear = a.getUTCFullYear() === b.getUTCFullYear();
    return `${sameYear ? M.date(period.from, "short") : M.date(period.from)} – ${M.date(period.to)}`;
  };
  M.minutes = (v) => {
    if (v == null) return "–";
    if (Math.abs(v) >= 600) return M.num(v / 60, 0) + " h";
    return M.num(v, Math.abs(v) < 10 ? 1 : 0) + " min";
  };
  M.label = (name) => {
    const s = name.replace(/_/g, " ");
    return s.charAt(0).toUpperCase() + s.slice(1);
  };
  // Lower is better for these fields, which flips the color of a change.
  M.LOWER_IS_BETTER = new Set(["skips", "skip_rate"]);

  // Format a value by its field spec from the catalog: type and unit.
  M.fmt = (value, spec, bucket) => {
    if (value == null) return "–";
    spec = spec || {};
    if (Array.isArray(value)) return value.join(", ");
    if (spec.unit === "ratio") return M.num(value * 100, value < 0.1 && value > 0 ? 1 : 0) + "%";
    if (spec.unit === "percent") return (value > 0 ? "+" : "") + M.num(value, 0) + "%";
    if (spec.unit === "minutes") return M.minutes(value);
    if (spec.unit === "ISO weekday") return DAYS[value - 1] || value;
    if (spec.type === "date") return M.date(value, bucket === "month" ? "month" : "day");
    if (spec.type === "integer" || spec.type === "number") return M.num(value, spec.type === "number" ? 1 : 0);
    if (spec.type === "boolean") return value ? "yes" : "no";
    return String(value);
  };
  M.field = (ctx, name) => (ctx && ctx.stat && ctx.stat.fields && ctx.stat.fields[name]) || {};
  M.pick = (obj, keys) => {
    for (const k of [].concat(keys || [])) if (obj && obj[k] != null) return obj[k];
    return null;
  };

  // The rows a view draws: a nested field of the item, the items, or the item.
  M.rows = (data, view) => {
    if (view.field) return (data.item || {})[view.field] || [];
    if (Array.isArray(data.items)) return data.items;
    return data.item ? [data.item] : [];
  };
  M.bucket = (data) => data.bucket || data.series_bucket || "day";

  // ---- Scales ------------------------------------------------------------
  M.niceMax = (max, ticks = 4) => {
    if (!(max > 0)) return { max: 1, step: 1 };
    const raw = max / ticks;
    const mag = Math.pow(10, Math.floor(Math.log10(raw)));
    const step = [1, 2, 2.5, 5, 10].map((m) => m * mag).find((s) => s >= raw);
    return { max: Math.ceil(max / step) * step, step };
  };
  M.thumb = (src, name, round) => {
    if (src) return M.h("img", { class: "thumb" + (round ? " round" : ""), src, alt: "", loading: "lazy" });
    const initials = String(name || "?").split(/\s+/).slice(0, 2).map((w) => w[0]).join("").toUpperCase();
    return M.h("div", { class: "thumb" + (round ? " round" : ""), "aria-hidden": "true" }, initials);
  };
  M.sparkline = (series, width = 72, height = 24, key = "listens") => {
    const svg = M.chart(width, height);
    if (!series || series.length < 2) return svg;
    const max = Math.max(1, ...series.map((p) => p[key]));
    const x = (i) => 2 + (i * (width - 4)) / (series.length - 1);
    const y = (v) => height - 3 - (v / max) * (height - 6);
    const d = series.map((p, i) => `${i ? "L" : "M"}${x(i).toFixed(1)},${y(p[key]).toFixed(1)}`).join("");
    svg.append(
      M.s("path", { d: `${d}L${x(series.length - 1)},${height}L${x(0)},${height}Z`, style: { fill: "var(--accent-wash)" } }),
      M.s("path", { d, style: { fill: "none", stroke: "var(--accent)", strokeWidth: 1.5, strokeLinejoin: "round", strokeLinecap: "round" } }),
    );
    return svg;
  };

  // ---- Tooltip -----------------------------------------------------------
  let tipEl = null;
  M.tip = {
    show(evt, html) {
      if (!tipEl) tipEl = M.h("div", { class: "tip", role: "tooltip" });
      // An open dialog covers everything outside it.
      const parent = document.querySelector("dialog[open]") || document.body;
      if (tipEl.parentNode !== parent) parent.append(tipEl);
      tipEl.innerHTML = html;
      tipEl.classList.add("show");
      const pad = 14, r = tipEl.getBoundingClientRect();
      let left = evt.clientX + pad, top = evt.clientY + pad;
      if (left + r.width > innerWidth - 8) left = evt.clientX - r.width - pad;
      if (top + r.height > innerHeight - 8) top = evt.clientY - r.height - pad;
      tipEl.style.left = Math.max(8, left) + "px";
      tipEl.style.top = Math.max(8, top) + "px";
    },
    hide() {
      if (tipEl) tipEl.classList.remove("show");
    },
  };
  M.esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
  M.hover = (node, html) => {
    node.addEventListener("pointermove", (e) => M.tip.show(e, typeof html === "function" ? html(e) : html));
    node.addEventListener("pointerleave", M.tip.hide);
    return node;
  };

  // ---- Drawing -----------------------------------------------------------
  // Draw one view into el and redraw it when el changes width.
  M.draw = (el, data, view, ctx) => {
    const fn = M.views[view.type];
    if (el._musaObserver) el._musaObserver.disconnect();
    const render = () => {
      el.replaceChildren();
      if (!fn) {
        el.append(M.h("p", { class: "msg error" }, `Unknown view type ${view.type}`));
        return;
      }
      try {
        fn(el, data, view, ctx || {});
      } catch (err) {
        console.error(err);
        el.replaceChildren(M.h("p", { class: "msg error" }, `Could not draw this view: ${err.message}`));
      }
    };
    render();
    let width = el.clientWidth;
    el._musaObserver = new ResizeObserver(() => {
      if (Math.abs(el.clientWidth - width) > 8) {
        width = el.clientWidth;
        render();
      }
    });
    el._musaObserver.observe(el);
  };

  M.getJSON = async (url) => {
    const res = await fetch(url, { headers: { Accept: "application/json" } });
    let body = null;
    try {
      body = await res.json();
    } catch (e) {
      /* not JSON */
    }
    if (!res.ok) throw new Error((body && body.error) || `${res.status} ${res.statusText}`);
    return body;
  };

  // Shared column chart, used by the Bar and Histogram view types.
  M.columns = (el, points, opts) => {
    // points: [{label, value, tip}] in order; opts: {height, axisLabel(i)}.
    const width = Math.max(240, el.clientWidth || 600);
    const height = opts.height || 200;
    const left = 36, right = 6, top = 10, bottom = 24;
    const plotW = width - left - right, plotH = height - top - bottom;
    const svg = M.chart(width, height);
    const maxV = Math.max(0, ...points.map((p) => p.value));
    const { max, step } = M.niceMax(maxV);
    const y = (v) => top + plotH - (v / max) * plotH;
    for (let v = 0; v <= max + 1e-9; v += step) {
      svg.append(
        M.s("line", { class: v === 0 ? "axis" : "grid", x1: left, x2: width - right, y1: y(v), y2: y(v) }),
        M.s("text", { x: left - 6, y: y(v) + 4, "text-anchor": "end" }, M.compact(v, step)),
      );
    }
    const n = points.length || 1;
    const slot = plotW / n;
    const gap = opts.gap != null ? opts.gap : slot > 6 ? 2 : slot > 2.5 ? 1 : 0;
    const barW = Math.max(1, Math.min(opts.maxBar || 24, slot - gap));
    const labelEvery = Math.max(1, Math.ceil(n / Math.max(2, Math.floor(plotW / (opts.labelWidth || 64)))));
    points.forEach((p, i) => {
      const cx = left + slot * i + slot / 2;
      const h = Math.max(0, y(0) - y(p.value));
      const x0 = cx - barW / 2;
      if (h > 0) {
        const r = Math.min(4, barW / 2, h);
        const yTop = y(0) - h;
        svg.append(
          M.s("path", {
            d: `M${x0},${y(0)}V${yTop + r}Q${x0},${yTop} ${x0 + r},${yTop}H${x0 + barW - r}Q${x0 + barW},${yTop} ${x0 + barW},${yTop + r}V${y(0)}Z`,
            style: { fill: "var(--accent)" },
          }),
        );
      }
      const hit = M.s("rect", { x: left + slot * i, y: top, width: slot, height: plotH, style: { fill: "transparent" } });
      M.hover(hit, p.tip);
      hit.addEventListener("pointerenter", () => hit.style.setProperty("fill", "var(--accent-wash)"));
      hit.addEventListener("pointerleave", () => hit.style.setProperty("fill", "transparent"));
      svg.insertBefore(hit, svg.firstChild);
      if (i % labelEvery === 0) {
        svg.append(M.s("text", { x: cx, y: height - 6, "text-anchor": "middle" }, p.axis != null ? p.axis : p.label));
      }
    });
    el.append(svg);
  };
})();
