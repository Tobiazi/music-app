// Table(fields?): every row with its scalar fields. A click on a header sorts
// by that column. The stats page uses it for endpoints without a view.
Musa.views.Table = function (el, data, view, ctx) {
  const M = Musa;
  const rows = M.rows(data, view);
  if (!rows.length) return el.append(M.h("p", { class: "msg" }, "Nothing in this period"));
  const fields = view.fields || Object.keys(rows[0]).filter((k) => {
    const v = rows.find((r) => r[k] != null);
    const x = v ? v[k] : null;
    return k !== "image" && k !== "album_id" && (x == null || typeof x !== "object" || (Array.isArray(x) && typeof x[0] !== "object"));
  });
  const specs = Object.fromEntries(fields.map((f) => [f, M.field(ctx, f)]));
  const numeric = (f) => ["integer", "number"].includes(specs[f].type) || typeof (rows[0] || {})[f] === "number";
  let sortKey = null, dir = 1;
  const kind = data.kind;
  const tbody = M.h("tbody");
  const ths = fields.map((f) => {
    const th = M.h("th", { class: numeric(f) ? "num" : "", scope: "col", title: specs[f].description || "" }, M.label(f));
    th.addEventListener("click", () => {
      dir = sortKey === f ? -dir : numeric(f) ? -1 : 1;
      sortKey = f;
      ths.forEach((t) => t.removeAttribute("aria-sort"));
      th.setAttribute("aria-sort", dir > 0 ? "ascending" : "descending");
      fill();
    });
    return th;
  });
  const fill = () => {
    const sorted = sortKey == null ? rows : [...rows].sort((a, b) => {
      const x = a[sortKey], y = b[sortKey];
      if (x == null) return 1;
      if (y == null) return -1;
      return (x > y ? 1 : x < y ? -1 : 0) * dir;
    });
    tbody.replaceChildren(...sorted.map((r) => {
      const tr = M.h("tr", { class: ctx.open && kind && r.id ? "click" : "" },
        fields.map((f) => M.h("td", { class: numeric(f) ? "num" : "", title: String(r[f] ?? "") }, M.fmt(r[f], specs[f], M.bucket(data)))));
      if (ctx.open && kind && r.id) tr.addEventListener("click", () => ctx.open(kind, r.id));
      return tr;
    }));
  };
  fill();
  el.append(M.h("div", { class: "table-wrap" }, M.h("table", { class: "data" }, M.h("thead", null, M.h("tr", null, ths)), tbody)));
};
