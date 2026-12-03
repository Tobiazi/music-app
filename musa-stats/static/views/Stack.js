// Stack(series, label, value): one column per bucket, split into the shares of
// a nested list, such as the genre mix of each week. Each name keeps its color
// across columns.
Musa.views.Stack = function (el, data, view, ctx) {
  const M = Musa;
  const rows = M.rows(data, view);
  if (!rows.some((r) => (r[view.series] || []).some((p) => p[view.value] > 0))) {
    return el.append(M.h("p", { class: "msg" }, "Nothing in this period"));
  }
  const bucket = M.bucket(data);
  const names = [];
  for (const r of rows) for (const p of r[view.series] || []) if (!names.includes(p[view.label])) names.push(p[view.label]);
  const color = (name) => (name === "other" ? "var(--other)" : M.series(names.indexOf(name)));
  const width = Math.max(240, el.clientWidth || 600);
  const height = view.height || 220;
  const left = 36, right = 6, top = 10, bottom = 24;
  const plotW = width - left - right, plotH = height - top - bottom;
  const svg = M.chart(width, height);
  for (const v of [0, 0.5, 1]) {
    const y = top + plotH - v * plotH;
    svg.append(
      M.s("line", { class: v === 0 ? "axis" : "grid", x1: left, x2: width - right, y1: y, y2: y }),
      M.s("text", { x: left - 6, y: y + 4, "text-anchor": "end" }, `${v * 100} %`),
    );
  }
  const slot = plotW / rows.length;
  const barW = Math.max(1, Math.min(28, slot - (slot > 6 ? 2 : 0)));
  const labelEvery = Math.max(1, Math.ceil(rows.length / Math.max(2, Math.floor(plotW / 64))));
  const when = (s) => (bucket === "week" ? `Week of ${M.date(s)}` : M.date(s, bucket === "month" ? "month" : "day"));
  rows.forEach((r, i) => {
    const x0 = left + slot * i + (slot - barW) / 2;
    let y = top + plotH;
    const parts = (r[view.series] || []).filter((p) => p[view.value] > 0);
    for (const p of parts) {
      const h = p[view.value] * plotH;
      y -= h;
      svg.append(M.s("rect", { x: x0, y, width: barW, height: Math.max(0, h), style: { fill: color(p[view.label]) } }));
    }
    const hit = M.s("rect", { x: left + slot * i, y: top, width: slot, height: plotH, style: { fill: "transparent" } });
    const lines = parts.map((p) => `${M.esc(p[view.label])}: ${M.fmt(p[view.value], { unit: "ratio" })}`);
    M.hover(hit, `<b>${M.esc(when(r.t))}</b><br>${lines.join("<br>") || "No listens"}`);
    svg.append(hit);
    if (i % labelEvery === 0) {
      const s = bucket === "month" ? M.date(r.t, "month").replace(/ \d+$/, "") : M.date(r.t, "short");
      svg.append(M.s("text", { x: left + slot * i + slot / 2, y: height - 6, "text-anchor": "middle" }, s));
    }
  });
  const legend = M.h("div", { class: "legend" });
  for (const name of names) legend.append(M.h("span", null, M.h("i", { style: { background: color(name) } }), name));
  el.append(svg, legend);
};
