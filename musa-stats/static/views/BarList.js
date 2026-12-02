// BarList(label, sub, value, image, spark): a ranked list with a bar per row.
// label can be a list of field names; the first one present is used.
// spark names a series field drawn as a small line at the end of the row.
// field draws a nested list of an item response; kind overrides the item kind.
Musa.views.BarList = function (el, data, view, ctx) {
  const M = Musa;
  const rows = M.rows(data, view);
  if (!rows.length) return el.append(M.h("p", { class: "msg" }, "Nothing in this period"));
  const valueSpec = M.field(ctx, view.value);
  const max = Math.max(...rows.map((r) => Math.abs(r[view.value] || 0)), 1e-9);
  const kind = view.kind || data.kind;
  const second = view.value === "listens" ? "minutes" : view.value === "change" ? "listens" : view.value === "skip_rate" ? "plays" : null;
  const list = M.h("ol", { class: "barlist" });
  rows.forEach((r, i) => {
    const name = M.pick(r, view.label) || r.id;
    const sub = view.sub ? r[view.sub] : null;
    const v = r[view.value];
    let shown = M.fmt(v, valueSpec);
    if (view.value === "change" && v > 0) shown = "+" + shown;
    let secondText = null;
    if (second && r[second] != null) {
      if (second === "listens" && view.value === "change") secondText = `${M.num(r.previous_listens)} → ${M.num(r.listens)}`;
      else if (second === "plays") secondText = `${M.num(r.skips)} of ${M.num(r.plays)}`;
      else secondText = M.fmt(r[second], M.field(ctx, second));
    }
    const li = M.h("li", { class: (view.spark ? "spark " : "") + (ctx.open && kind && r.id ? "click" : "") },
      M.h("span", { class: "rank" }, i + 1),
      M.thumb(view.image ? r[view.image] : null, name, kind === "artist"),
      M.h("div", { class: "main" },
        M.h("div", { class: "name", title: name }, name, r.version ? M.h("span", { class: "sub" }, ` (${r.version})`) : null),
        sub && sub.length ? M.h("div", { class: "sub" }, Array.isArray(sub) ? sub.join(", ") : sub) : null,
        M.h("div", { class: "track" },
          M.h("div", { class: "fill" + (v < 0 ? " neg" : ""), style: { width: `${(Math.abs(v || 0) / max) * 100}%` } })),
      ),
      view.spark ? M.h("div", { class: "sparkcell", title: `Listens per ${M.bucket(data)}` }, M.sparkline(r[view.spark])) : null,
      M.h("div", { class: "val" }, shown, secondText ? M.h("small", null, secondText) : null),
    );
    if (ctx.open && kind && r.id) {
      li.tabIndex = 0;
      li.addEventListener("click", () => ctx.open(kind, r.id));
      li.addEventListener("keydown", (e) => e.key === "Enter" && ctx.open(kind, r.id));
    }
    list.append(li);
  });
  el.append(list);
};
