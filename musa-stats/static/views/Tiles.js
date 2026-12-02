// Tiles(fields=[...], compare="previous"): one number per tile. With compare,
// each tile shows the change against item[compare][field].
Musa.views.Tiles = function (el, data, view, ctx) {
  const M = Musa;
  const item = data.item || (data.items || [])[0];
  if (!item) return el.append(M.h("p", { class: "msg" }, "No data"));
  const prev = view.compare ? item[view.compare] : null;
  const fields = view.fields || Object.keys(item).filter((k) => typeof item[k] === "number");
  const grid = M.h("div", { class: "tiles" });
  for (const name of fields) {
    const spec = M.field(ctx, name);
    const value = item[name];
    let shown = M.fmt(value, spec);
    let unit = null;
    const m = /^(.*) (min|h)$/.exec(shown);
    if (m) [shown, unit] = [m[1], m[2]];
    if (spec.unit === "days" && value != null) unit = value === 1 ? "day" : "days";
    let delta = null;
    if (prev && prev[name] != null && value != null) {
      const diff = value - prev[name];
      const lowerBetter = M.LOWER_IS_BETTER.has(name);
      const cls = diff === 0 ? "" : (diff > 0) !== lowerBetter ? (diff > 0 ? "up-good" : "down-good") : diff > 0 ? "up-bad" : "down-bad";
      let text;
      if (spec.unit === "ratio") text = `${diff >= 0 ? "+" : "−"}${M.num(Math.abs(diff) * 100, 1)} pt`;
      else if (prev[name] === 0) text = diff === 0 ? "no change" : `+${M.fmt(diff, spec)}`;
      else { const pct = Math.abs((diff / prev[name]) * 100); text = `${diff >= 0 ? "+" : "−"}${M.num(pct, pct < 10 ? 1 : 0)}%`; }
      const arrow = diff > 0 ? "▲ " : diff < 0 ? "▼ " : "";
      delta = M.h("div", { class: "delta", title: `Previous period: ${M.fmt(prev[name], spec)}` },
        M.h("span", { class: cls }, arrow + text), " vs previous");
    }
    grid.append(
      M.h("div", { class: "tile", title: spec.description || "" },
        M.h("div", { class: "label" }, M.label(name)),
        M.h("div", { class: "value" }, shown, unit ? M.h("small", null, unit) : null),
        delta,
      ),
    );
  }
  el.append(grid);
};
