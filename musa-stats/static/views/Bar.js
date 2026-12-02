// Bar(x, y): one column per row, in order. x is usually a date bucket.
Musa.views.Bar = function (el, data, view, ctx) {
  const M = Musa;
  const rows = M.rows(data, view);
  if (!rows.length) return el.append(M.h("p", { class: "msg" }, "Nothing in this period"));
  const bucket = view.x === "t" ? M.bucket(data) : "day";
  const xSpec = M.field(ctx, view.x), ySpec = M.field(ctx, view.y);
  const isDate = xSpec.type === "date";
  const axisLabel = (s) => {
    if (!isDate) return M.fmt(s, xSpec);
    if (bucket === "month") return M.date(s, "month").replace(/ \d+$/, "");
    return M.date(s, "short");
  };
  const tipLabel = (s) => {
    if (!isDate) return M.fmt(s, xSpec);
    if (bucket === "week") return `Week of ${M.date(s)}`;
    return M.date(s, bucket === "month" ? "month" : "day");
  };
  M.columns(el, rows.map((r) => ({
    value: r[view.y] || 0,
    axis: axisLabel(r[view.x]),
    tip: `<b>${M.esc(tipLabel(r[view.x]))}</b><br>${M.label(view.y)}: ${M.esc(M.fmt(r[view.y], ySpec))}` +
      (view.y !== "minutes" && r.minutes != null ? `<br>Minutes: ${M.esc(M.fmt(r.minutes, M.field(ctx, "minutes")))}` : "") +
      (r.skips != null && view.y !== "skips" ? `<br>Skips: ${M.num(r.skips)}` : ""),
  })), { height: view.height || 200 });
};
