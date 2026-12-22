"""A second implementation of every stat, in plain Python and exact fractions,
for test_against_oracle.py. It shares no code with the server: the Helsinki
clock is computed from the EU rule (last Sundays of March and October,
01:00 UTC) instead of zoneinfo."""
import math
from collections import Counter, defaultdict
from datetime import date, datetime, timedelta, timezone
from fractions import Fraction as F

DAY = timedelta(days=1)


def _last_sunday(year, month):
    d = date(year, month, 31)
    return d - timedelta(days=(d.weekday() + 1) % 7)


def helsinki(ts):
    """(date, hour, ISO weekday) in Helsinki, valid from 1996 on."""
    utc = datetime(1970, 1, 1) + timedelta(microseconds=round(ts * 1e6))
    y = utc.year
    a, b = _last_sunday(y, 3), _last_sunday(y, 10)
    summer = datetime(y, 3, a.day, 1) <= utc < datetime(y, 10, b.day, 1)
    t = utc + timedelta(hours=3 if summer else 2)
    return t.date(), t.hour, t.weekday() + 1


def is_listen(ms, dur):
    if ms is None or ms < 30_000:
        return False
    if dur is None or dur <= 0 or ms >= 240_000:
        return True
    return F(ms, dur) >= F(1, 2)


def classify(p):
    d, h, w = helsinki(p["started_at"])
    listen = is_listen(p.get("ms_played"), p.get("duration_ms"))
    skip = not listen and p.get("end_reason") in ("skipped_next", "skipped_prev")
    return {**p, "date": d, "hour": h, "weekday": w, "listen": listen, "skip": skip}


def bstart(d, b):
    return d - timedelta(days=d.weekday()) if b == "week" else date(d.year, d.month, 1) if b == "month" else d


def buckets(a, z, b):
    return sorted({bstart(a + timedelta(days=i), b) for i in range((z - a).days + 1)})


def auto(a, z):
    n = (z - a).days + 1
    return "day" if n <= 31 else "week" if n <= 400 else "month"


def minutes(ps):
    return F(sum(p.get("ms_played") or 0 for p in ps), 60_000)


class Oracle:
    def __init__(self, plays, tracks, today, count, start, end, previous):
        """plays: raw plays. tracks: {id: {artists: [ids], album: id or None, ...}}."""
        self.every = [classify(p) for p in plays]
        self.tracks, self.today = tracks, today
        self.counted_all = [p for p in self.every if p["listen"] or count == "all"]
        self.a, self.z, self.prev = start, end, previous

    def within(self, ps, a=None, z=None):
        return [p for p in ps if (a or self.a) <= p["date"] <= (z or self.z)]

    def ids(self, p, group):
        t = self.tracks.get(p["track_id"], {})
        if group == "tracks":
            return [p["track_id"]]
        if group == "albums":
            return [t["album"]] if t.get("album") else []
        return sorted(set(t.get("artists") or []))

    def tag_weights(self, ps, kind):
        out = Counter()
        for p in ps:
            tags = self.tracks.get(p["track_id"], {}).get(kind) or []
            for g in tags:
                out[g] += F(1, len(tags))
        return out

    def totals(self, a, z):
        every, counted = self.within(self.every, a, z), self.within(self.counted_all, a, z)
        skips = sum(p["skip"] for p in every)
        return {"listens": len(counted), "minutes": minutes(counted), "plays": len(every), "skips": skips,
                "tracks": len({p["track_id"] for p in counted}),
                "artists": len({x for p in counted for x in self.ids(p, "artists")}),
                "albums": len({x for p in counted for x in self.ids(p, "albums")}),
                "skip_rate": F(skips, len(every)) if every else None,
                "active_days": len({p["date"] for p in counted}),
                "minutes_per_day": minutes(counted) / ((z - a).days + 1)}

    def summary(self):
        out = self.totals(self.a, self.z)
        out["previous"] = self.totals(*self.prev) if self.prev else None
        return out

    def timeline(self, b, member=None):
        every = [p for p in self.within(self.every) if member is None or member(p)]
        ids = {id(p) for p in self.counted_all}
        rows = []
        for t in buckets(self.a, self.z, b):
            e = [p for p in every if bstart(p["date"], b) == t]
            c = [p for p in e if id(p) in ids]
            rows.append({"t": t.isoformat(), "listens": len(c), "minutes": minutes(c), "plays": len(e),
                         "skips": sum(p["skip"] for p in e)})
        return rows

    def heatmap(self):
        ps = self.within(self.counted_all)
        return [{"weekday": d, "hour": h, "listens": len(c), "minutes": minutes(c)}
                for d in range(1, 8) for h in range(24)
                for c in [[p for p in ps if p["weekday"] == d and p["hour"] == h]]]

    def streaks(self):
        days = {p["date"] for p in self.counted_all}
        cur, d = 0, self.today if self.today in days else self.today - DAY
        while d in days:
            cur, d = cur + 1, d - DAY
        inside = sorted(x for x in days if self.a <= x <= self.z)
        best = (0, None, None)
        for x in inside:
            n = 1
            while x + n * DAY in days and x + n * DAY <= self.z:
                n += 1
            if x - DAY not in inside and n >= best[0]:
                best = (n, x, x + (n - 1) * DAY)
        return {"current_days": cur, "current_start": (d + DAY).isoformat() if cur else None,
                "longest_days": best[0], "longest_start": best[1] and best[1].isoformat(),
                "longest_end": best[2] and best[2].isoformat(),
                "active_days": len(inside), "days": (self.z - self.a).days + 1}

    def discovery(self, b):
        rows = {t: Counter() for t in buckets(self.a, self.z, b)}
        for name, group in (("new_tracks", "tracks"), ("new_artists", "artists"), ("new_albums", "albums")):
            first = {}
            for p in self.counted_all:
                for x in self.ids(p, group):
                    first[x] = min(first.get(x, p["date"]), p["date"])
            for d in first.values():
                if self.a <= d <= self.z:
                    rows[bstart(d, b)][name] += 1
        return [{"t": t.isoformat(), **{k: c[k] for k in ("new_tracks", "new_artists", "new_albums")}}
                for t, c in rows.items()]

    def breakdown(self, by):
        groups = defaultdict(list)
        for p in self.within(self.counted_all):
            v = (p.get("context") or {}).get("type") if by == "context_type" else p.get(by)
            groups["unknown" if v is None else v].append(p)
        total = sum(map(len, groups.values()))
        return [{"value": v, "listens": len(c), "minutes": minutes(c), "share": F(len(c), total)}
                for v, c in sorted(groups.items(), key=lambda kv: (-len(kv[1]), kv[0]))]

    def grouped(self, group, ps):
        out = defaultdict(list)
        for p in ps:
            for x in self.ids(p, group):
                out[x].append(p)
        return out

    def series(self, ps, a, z):
        b = auto(a, z)
        c = Counter(bstart(p["date"], b) for p in ps)
        return [{"t": t.isoformat(), "listens": c[t]} for t in buckets(a, z, b)]

    def top(self, group):
        """Every item, unsorted."""
        return {x: {"listens": len(c), "minutes": minutes(c), "first_played": min(p["date"] for p in c).isoformat(),
                    "last_played": max(p["date"] for p in c).isoformat(), "series": self.series(c, self.a, self.z)}
                for x, c in self.grouped(group, self.within(self.counted_all)).items()}

    def trends(self, group, rising, limit):
        if not self.prev:
            return []
        now = self.grouped(group, self.within(self.counted_all))
        old = self.grouped(group, self.within(self.counted_all, *self.prev))
        rows = []
        for x in set(now) | set(old):
            n, o = len(now.get(x, [])), len(old.get(x, []))
            if (n > o) if rising else (n < o):
                rows.append({"id": x, "listens": n, "previous_listens": o, "change": n - o,
                             "change_pct": F(100 * (n - o), o) if o else None,
                             "series": self.series(now.get(x, []) + old.get(x, []), self.prev[0], self.z)})
        return sorted(rows, key=lambda r: (-abs(r["change"]), -r["listens"], r["id"]))[:limit]

    def skips(self, group, min_plays):
        out = {}
        for x, c in self.grouped(group, self.within(self.every)).items():
            s = sum(p["skip"] for p in c)
            if s and len(c) >= min_plays:
                out[x] = {"plays": len(c), "skips": s, "listens": sum(p["listen"] for p in c), "skip_rate": F(s, len(c))}
        return out

    def skip_positions(self):
        c = Counter()
        for p in self.within(self.every):
            if p["skip"] and (p.get("duration_ms") or 0) > 0 and p.get("ms_played") is not None:
                at = F((p.get("start_position_ms") or 0) + p["ms_played"], p["duration_ms"])
                c[min(9, max(0, math.floor(at * 10)))] += 1
        n = sum(c.values())
        return [{"from_pct": b * 10, "to_pct": b * 10 + 10, "skips": c[b], "share": F(c[b], n) if n else F(0)}
                for b in range(10)]

    def coverage(self, kind):
        ps = self.within(self.counted_all)
        return F(sum(bool(self.tracks.get(p["track_id"], {}).get(kind)) for p in ps), len(ps)) if ps else None

    def top_tags(self, kind):
        ps = self.within(self.counted_all)
        w = self.tag_weights(ps, kind)
        total, b, out = sum(w.values()), auto(self.a, self.z), {}
        for g in w:
            mine = [p for p in ps if g in (self.tracks.get(p["track_id"], {}).get(kind) or [])]
            n = lambda p: len(self.tracks[p["track_id"]][kind])
            series = Counter()
            for p in mine:
                series[bstart(p["date"], b)] += F(1, n(p))
            out[g] = {"weighted_listens": w[g], "minutes": sum(F(p["ms_played"] or 0, 60_000 * n(p)) for p in mine),
                      "share": w[g] / total, "series": [{"t": t.isoformat(), "listens": series[t]}
                                                        for t in buckets(self.a, self.z, b)]}
        return out

    def genre_mix(self, b):
        ps = self.within(self.counted_all)
        return {t: self.tag_weights([p for p in ps if bstart(p["date"], b) == t], "genres")
                for t in buckets(self.a, self.z, b)}

    def genre_trends(self):
        if not self.prev:
            return {}
        now = self.tag_weights(self.within(self.counted_all), "genres")
        old = self.tag_weights(self.within(self.counted_all, *self.prev), "genres")
        if not now or not old:
            return {}
        n, o = sum(now.values()), sum(old.values())
        return {g: {"weighted_listens": now[g], "share": now[g] / n, "previous_share": old[g] / o,
                    "share_change": 100 * (now[g] / n - old[g] / o)} for g in set(now) | set(old)}

    def sessions(self, b):
        ps = sorted(self.within(self.counted_all), key=lambda p: p["started_at"])
        found, end = [], None
        for p in ps:
            stop = p.get("ended_at")
            if stop is None:
                stop = p["started_at"] + ((p.get("ms_played") or 0) + (p.get("paused_ms") or 0)) / 1000
            if end is not None and p["started_at"] - end <= 1200:
                found[-1].append(p)
                end = max(end, stop)
            else:
                found.append([p])
                end = stop
        rows = []
        for t in buckets(self.a, self.z, b):
            mine = [s for s in found if bstart(s[0]["date"], b) == t]
            m = sum((minutes(s) for s in mine), F(0))
            rows.append({"t": t.isoformat(), "sessions": len(mine), "minutes": m,
                         "average_minutes": m / len(mine) if mine else F(0)})
        lengths = [minutes(s) for s in found]
        return rows, {"total": len(found), "average_minutes": sum(lengths) / len(found) if found else None,
                      "longest_minutes": max(lengths, default=None)}

    def familiarity(self, b):
        first = {}
        for p in self.counted_all:
            first[p["track_id"]] = min(first.get(p["track_id"], p["date"]), p["date"])
        rows = []
        for t in buckets(self.a, self.z, b):
            c = [p for p in self.within(self.counted_all) if bstart(p["date"], b) == t]
            new = sum(bstart(first[p["track_id"]], b) == t for p in c)
            rows.append({"t": t.isoformat(), "new_listens": new, "familiar_listens": len(c) - new,
                         "new_share": F(new, len(c)) if c else None})
        return rows

    def on_repeat(self, limit):
        per = defaultdict(Counter)
        for p in self.within(self.counted_all):
            per[p["track_id"]][p["date"]] += 1
        rows = []
        for t, c in per.items():
            n, d = max((n, d) for d, n in c.items())
            if n > 1:
                rows.append({"id": t, "date": d.isoformat(), "listens": n})
        rows.sort(key=lambda r: r["id"])
        rows.sort(key=lambda r: (r["listens"], r["date"]), reverse=True)
        return rows[:limit]
