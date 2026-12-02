// Histogram(x, x2, value): touching bins from x to x2, such as 0 to 10 %.
Musa.views.Histogram = function (el, data, view, ctx) {
  const M = Musa;
  const rows = M.rows(data, view);
  const total = rows.reduce((a, r) => a + (r[view.value] || 0), 0);
  if (!total) return el.append(M.h("p", { class: "msg" }, "Nothing in this period"));
  const spec = M.field(ctx, view.value);
  const unit = M.field(ctx, view.x).unit === "percent" ? "%" : "";
  M.columns(el, rows.map((r) => ({
    value: r[view.value] || 0,
    axis: `${r[view.x]}${unit}`,
    tip: `<b>${r[view.x]}–${r[view.x2]}${unit}</b><br>${M.label(view.value)}: ${M.esc(M.fmt(r[view.value], spec))}` +
      (r.share != null ? ` (${M.fmt(r.share, { unit: "ratio" })})` : ""),
  })), { height: view.height || 200, gap: 2, maxBar: 1000, labelWidth: 40 });
};
