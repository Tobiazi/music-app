// Heatmap(x, y, value): a grid of cells, darker for larger values.
// Made for weekday rows and hour columns.
Musa.views.Heatmap = function (el, data, view, ctx) {
  const M = Musa;
  const rows = M.rows(data, view);
  const xs = [...new Set(rows.map((r) => r[view.x]))].sort((a, b) => a - b);
  const ys = [...new Set(rows.map((r) => r[view.y]))].sort((a, b) => a - b);
  const max = Math.max(0, ...rows.map((r) => r[view.value] || 0));
  const width = Math.max(280, el.clientWidth || 600);
  const left = 34, top = 4, bottom = 20, gap = 2;
  const cell = Math.max(6, Math.min(34, (width - left) / xs.length));
  const cellH = Math.min(cell, 26);
  const height = top + ys.length * cellH + bottom;
  const svg = M.chart(Math.min(width, left + cell * xs.length), height);
  const xSpec = M.field(ctx, view.x), ySpec = M.field(ctx, view.y), vSpec = M.field(ctx, view.value);
  const byKey = new Map(rows.map((r) => [`${r[view.x]}:${r[view.y]}`, r]));
  ys.forEach((yv, j) => {
    svg.append(M.s("text", { x: left - 6, y: top + j * cellH + cellH / 2 + 4, "text-anchor": "end" }, M.fmt(yv, ySpec)));
    xs.forEach((xv, i) => {
      const r = byKey.get(`${xv}:${yv}`) || {};
      const v = r[view.value] || 0;
      const rect = M.s("rect", {
        x: left + i * cell + gap / 2, y: top + j * cellH + gap / 2,
        width: cell - gap, height: cellH - gap, rx: 3,
        style: { fill: M.seq(v, max) },
      });
      const hour = xSpec.unit === "hour" ? `${String(xv).padStart(2, "0")}:00–${String((xv + 1) % 24).padStart(2, "0")}:00` : M.fmt(xv, xSpec);
      M.hover(rect, `<b>${M.esc(M.fmt(yv, ySpec))} ${M.esc(hour)}</b><br>${M.label(view.value)}: ${M.esc(M.fmt(v, vSpec))}` +
        (r.minutes != null && view.value !== "minutes" ? `<br>Minutes: ${M.esc(M.minutes(r.minutes))}` : ""));
      svg.append(rect);
    });
  });
  const every = cell < 14 ? 6 : 3;
  xs.forEach((xv, i) => {
    if (i % every === 0) svg.append(M.s("text", { x: left + i * cell + cell / 2, y: height - 5, "text-anchor": "middle" }, xv));
  });
  el.append(svg);
  // Legend: the ramp from none to the maximum.
  const legend = M.h("div", { class: "legend" }, M.h("span", null, "Less"));
  for (let k = 0; k <= 6; k++) legend.append(M.h("i", { style: { background: `var(--seq-${k})` } }));
  legend.append(M.h("span", null, `More (max ${M.fmt(max, vSpec)})`));
  legend.style.gap = "4px";
  legend.style.alignItems = "center";
  el.append(legend);
};
