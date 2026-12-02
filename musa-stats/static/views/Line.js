// Line(x, y, field?): a line over time with a light area below it, a
// crosshair and a tooltip. field names a nested series of an item response.
Musa.views.Line = function (el, data, view, ctx) {
  const M = Musa;
  const rows = M.rows(data, view);
  if (rows.length < 2) return el.append(M.h("p", { class: "msg" }, "Not enough data for a line"));
  const bucket = M.bucket(data);
  const ySpec = M.field(ctx, view.y);
  const width = Math.max(240, el.clientWidth || 600);
  const height = view.height || 200;
  const left = 36, right = 10, top = 12, bottom = 24;
  const plotW = width - left - right, plotH = height - top - bottom;
  const values = rows.map((r) => r[view.y] || 0);
  const { max, step } = M.niceMax(Math.max(...values));
  const x = (i) => left + (i * plotW) / (rows.length - 1);
  const y = (v) => top + plotH - (v / max) * plotH;
  const svg = M.chart(width, height);
  for (let v = 0; v <= max + 1e-9; v += step) {
    svg.append(
      M.s("line", { class: v === 0 ? "axis" : "grid", x1: left, x2: width - right, y1: y(v), y2: y(v) }),
      M.s("text", { x: left - 6, y: y(v) + 4, "text-anchor": "end" }, M.compact(v)),
    );
  }
  const labelEvery = Math.max(1, Math.ceil(rows.length / Math.max(2, Math.floor(plotW / 64))));
  rows.forEach((r, i) => {
    if (i % labelEvery === 0) {
      const s = bucket === "month" ? M.date(r[view.x], "month").replace(/ \d+$/, "") : M.date(r[view.x], "short");
      svg.append(M.s("text", { x: x(i), y: height - 6, "text-anchor": i === 0 ? "start" : "middle" }, s));
    }
  });
  const d = values.map((v, i) => `${i ? "L" : "M"}${x(i).toFixed(1)},${y(v).toFixed(1)}`).join("");
  svg.append(
    M.s("path", { d: `${d}L${x(rows.length - 1)},${y(0)}L${x(0)},${y(0)}Z`, style: { fill: "var(--accent-wash)" } }),
    M.s("path", { d, style: { fill: "none", stroke: "var(--accent)", strokeWidth: 2, strokeLinejoin: "round", strokeLinecap: "round" } }),
  );
  const last = rows.length - 1;
  svg.append(
    M.s("circle", { cx: x(last), cy: y(values[last]), r: 4, style: { fill: "var(--accent)", stroke: "var(--surface)", strokeWidth: 2 } }),
  );
  const cross = M.s("line", { y1: top, y2: top + plotH, style: { stroke: "var(--axis)", strokeWidth: 1, display: "none" } });
  const dot = M.s("circle", { r: 4, style: { fill: "var(--accent)", stroke: "var(--surface)", strokeWidth: 2, display: "none" } });
  svg.append(cross, dot);
  const hit = M.s("rect", { x: left, y: top, width: plotW, height: plotH, style: { fill: "transparent" } });
  const when = (s) => (bucket === "week" ? `Week of ${M.date(s)}` : M.date(s, bucket === "month" ? "month" : "day"));
  hit.addEventListener("pointermove", (e) => {
    const box = svg.getBoundingClientRect();
    const px = ((e.clientX - box.left) / box.width) * width;
    const i = Math.max(0, Math.min(last, Math.round(((px - left) / plotW) * last)));
    cross.setAttribute("x1", x(i));
    cross.setAttribute("x2", x(i));
    dot.setAttribute("cx", x(i));
    dot.setAttribute("cy", y(values[i]));
    cross.style.display = dot.style.display = "";
    const r = rows[i];
    let html = `<b>${M.esc(when(r[view.x]))}</b><br>${M.label(view.y)}: ${M.esc(M.fmt(r[view.y], ySpec))}`;
    if (view.y !== "minutes" && r.minutes != null) html += `<br>Minutes: ${M.esc(M.minutes(r.minutes))}`;
    if (r.skips != null) html += `<br>Skips: ${M.num(r.skips)}`;
    M.tip.show(e, html);
  });
  hit.addEventListener("pointerleave", () => {
    cross.style.display = dot.style.display = "none";
    M.tip.hide();
  });
  svg.append(hit);
  el.append(svg);
};
