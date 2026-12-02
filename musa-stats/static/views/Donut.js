// Donut(label, value): shares of a whole. Six largest parts get their own
// color, the rest fold into "Other".
Musa.views.Donut = function (el, data, view, ctx) {
  const M = Musa;
  let rows = M.rows(data, view).filter((r) => r[view.value] > 0);
  if (!rows.length) return el.append(M.h("p", { class: "msg" }, "Nothing in this period"));
  if (rows.length > 7) {
    const rest = rows.slice(6);
    rows = rows.slice(0, 6).concat([{ [view.label]: `Other (${rest.length})`, [view.value]: rest.reduce((a, r) => a + r[view.value], 0), other: true }]);
  }
  const total = rows.reduce((a, r) => a + r[view.value], 0);
  const size = 168, r0 = 56, r1 = 80, c = size / 2;
  const svg = M.chart(size, size);
  const gapAngle = rows.length > 1 ? 0.02 : 0;
  let angle = -Math.PI / 2;
  const vSpec = M.field(ctx, view.value);
  const color = (r, i) => (r.other ? "var(--other)" : M.series(i));
  rows.forEach((r, i) => {
    const sweep = (r[view.value] / total) * Math.PI * 2;
    const a0 = angle + gapAngle / 2, a1 = angle + Math.max(sweep - gapAngle / 2, gapAngle / 2 + 0.001);
    angle += sweep;
    const p = (rad, a) => `${(c + rad * Math.cos(a)).toFixed(2)},${(c + rad * Math.sin(a)).toFixed(2)}`;
    const large = a1 - a0 > Math.PI ? 1 : 0;
    const d = rows.length === 1
      ? `M${c},${c - r1}A${r1},${r1} 0 1 1 ${c - 0.01},${c - r1}ZM${c},${c - r0}A${r0},${r0} 0 1 0 ${c + 0.01},${c - r0}Z`
      : `M${p(r1, a0)}A${r1},${r1} 0 ${large} 1 ${p(r1, a1)}L${p(r0, a1)}A${r0},${r0} 0 ${large} 0 ${p(r0, a0)}Z`;
    const seg = M.s("path", { d, style: { fill: color(r, i) }, "fill-rule": "evenodd" });
    M.hover(seg, `<b>${M.esc(r[view.label])}</b><br>${M.label(view.value)}: ${M.esc(M.fmt(r[view.value], vSpec))} (${M.fmt(r[view.value] / total, { unit: "ratio" })})`);
    svg.append(seg);
  });
  svg.append(
    M.s("text", { x: c, y: c + 2, "text-anchor": "middle", class: "label-strong", style: { fontSize: "20px" } }, M.compact(total)),
    M.s("text", { x: c, y: c + 20, "text-anchor": "middle" }, view.value),
  );
  const legend = M.h("div", { class: "legend" });
  rows.forEach((r, i) => {
    legend.append(M.h("span", null, M.h("i", { style: { background: color(r, i) } }), r[view.label], M.h("b", null, M.fmt(r[view.value] / total, { unit: "ratio" }))));
  });
  el.append(M.h("div", { class: "donut-wrap" }, svg, legend));
};
