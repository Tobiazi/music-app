// Calendar(date, value): one cell per day in week columns, darker for larger
// values. Covers the response's period, or the dates in the rows for
// period=all.
Musa.views.Calendar = function (el, data, view, ctx) {
  const M = Musa;
  const rows = M.rows(data, view);
  if (!rows.length) return el.append(M.h("p", { class: "msg" }, "Nothing in this period"));
  const byDate = new Map(rows.map((r) => [r[view.date], r]));
  const dates = rows.map((r) => r[view.date]).sort();
  let start = data.period && data.period.name !== "all" ? data.period.from : dates[0];
  const end = data.period ? data.period.to : dates[dates.length - 1];
  // Show at least 26 weeks so a short history still reads as a calendar.
  if ((M.parseDate(end) - M.parseDate(start)) / 864e5 < 181) start = M.addDays(end, -181);
  const monday = M.addDays(start, -((M.parseDate(start).getUTCDay() + 6) % 7));
  const weeks = Math.ceil(((M.parseDate(end) - M.parseDate(monday)) / 864e5 + 1) / 7);
  const max = Math.max(0, ...rows.map((r) => r[view.value] || 0));
  const cell = 13, gap = 2, left = 28, top = 16;
  const width = left + weeks * cell, height = top + 7 * cell + 4;
  const svg = M.chart(width, height);
  const vSpec = M.field(ctx, view.value);
  [0, 2, 4].forEach((d) => svg.append(M.s("text", { x: left - 4, y: top + d * cell + cell - 3, "text-anchor": "end" }, M.DAYS[d])));
  let lastMonth = -1;
  for (let w = 0; w < weeks; w++) {
    for (let d = 0; d < 7; d++) {
      const day = M.addDays(monday, w * 7 + d);
      if (day < start || day > end) continue;
      const month = M.parseDate(day).getUTCMonth();
      if (d === 0 || (w === 0 && lastMonth === -1)) {
        if (month !== lastMonth && w < weeks - 2) {
          svg.append(M.s("text", { x: left + w * cell, y: 11 }, M.MONTHS[month]));
        }
        lastMonth = month;
      }
      const r = byDate.get(day);
      const v = r ? r[view.value] || 0 : 0;
      const rect = M.s("rect", {
        x: left + w * cell + gap / 2, y: top + d * cell + gap / 2, width: cell - gap, height: cell - gap, rx: 2,
        style: { fill: M.seq(v, max) },
      });
      M.hover(rect, `<b>${M.esc(M.date(day))}</b><br>${M.label(view.value)}: ${M.esc(M.fmt(v, vSpec))}` +
        (r && r.minutes != null && view.value !== "minutes" ? `<br>Minutes: ${M.esc(M.minutes(r.minutes))}` : ""));
      svg.append(rect);
    }
  }
  const wrap = M.h("div", { class: "scroll-x" }, svg);
  el.append(wrap);
  requestAnimationFrame(() => (wrap.scrollLeft = wrap.scrollWidth));
  const total = rows.reduce((a, r) => a + (r[view.value] || 0), 0);
  el.append(M.h("div", { class: "legend" },
    M.h("span", null, `${M.num(rows.length)} days, ${M.fmt(total, vSpec)} ${view.value}`)));
};
