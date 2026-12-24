"""Genres, moods and the sound of the music: taste over time, release years,
tempo, keys and popularity.

Genres and moods come from POST /api/tracks, which Musa sends after it looks
the tracks up on Tidal. A track can have several genres. Each listen is split
evenly among its track's genres, so a genre's `weighted_listens` add up to the
listens that have a genre, and shares add up to 1.
"""
import math
from collections import defaultdict
from decimal import ROUND_HALF_UP, Decimal

from .core import Bar, BarList, Donut, Histogram, Line, ParamError, Query, Stack, Tiles, stat

BUCKET_CHOICES = ["auto", "day", "week", "month"]
TAGS = {"genres": ("track_genres", "genre"), "moods": ("track_moods", "mood")}


def half_up(value, digits):
    """Rounds like SQLite's ROUND: the exact stored value, halves away from zero."""
    return float(Decimal(value).quantize(Decimal(1).scaleb(-digits), ROUND_HALF_UP))


# A listen's weight is the double 1.0 / n. As a whole number of these units
# every sum is exact, so it doesn't matter in which order the plays add up.
UNIT = 2 ** 64


class Heard(dict):
    """The plays of one tag: {number of tags of the track: [plays, ms]}. `ms`
    is None when no play has a length."""

    def add(self, tags, plays, ms):
        part = self.setdefault(tags, [0, None])
        part[0] += plays
        if ms is not None:
            part[1] = (part[1] or 0) + ms

    @property
    def listens(self):
        """The plays, each split evenly among its track's tags."""
        return sum(plays * int(1.0 / tags * UNIT) for tags, (plays, _) in self.items()) / UNIT

    @property
    def minutes(self):
        parts = [ms / tags for tags, (_, ms) in self.items() if ms is not None]
        return half_up(math.fsum(parts) / 60000, 1) if parts else None


def tag_mix(q: Query, table, column, bucket=None, start=None, end=None):
    """{bucket: {tag: Heard}}, both in order. Plays are counted per bucket and
    track first, so each track's tags are read once per bucket and not once
    per play. Without a bucket the only key is None."""
    t = q.bucket_sql(bucket) if bucket else "NULL"
    out = defaultdict(lambda: defaultdict(Heard))
    for t, tag, tags, plays, ms in q.conn.execute(
        f"""WITH heard AS MATERIALIZED (
                SELECT {t} AS t, p.track_id, COUNT(*) AS plays, SUM(p.ms_played) AS ms,
                       (SELECT COUNT(*) FROM {table} c WHERE c.track_id = p.track_id) AS tags
                FROM {q.plays} p WHERE {q.between(start or q.start, end or q.end)} GROUP BY 1, 2)
            SELECT h.t, tg.{column}, h.tags, SUM(h.plays), SUM(h.ms)
            FROM heard h JOIN {table} tg ON tg.track_id = h.track_id
            GROUP BY 1, 2, 3 ORDER BY 1, 2, 3"""
    ):
        out[t][tag].add(tags, plays, ms)
    return out


def coverage(q: Query, table, start=None, end=None):
    """Share of the counted plays in the period whose track has a tag, or None without plays."""
    row = q.one(
        f"""SELECT COUNT(*) AS plays,
                   SUM(EXISTS (SELECT 1 FROM {table} tg WHERE tg.track_id = p.track_id)) AS tagged
            FROM {q.plays} p WHERE {q.between(start or q.start, end or q.end)}"""
    )
    return round(row["tagged"] / row["plays"], 3) if row["plays"] else None


def shares(q: Query, table, column, start=None, end=None):
    """{tag: weighted listens} for a date range."""
    return {tag: heard.listens for tag, heard in tag_mix(q, table, column, None, start, end)[None].items()}


def shares_by_bucket(q: Query, bucket):
    """{bucket: {genre: weighted listens}}, and the same for the whole period."""
    per_bucket, whole = {}, defaultdict(Heard)
    for t, mix in tag_mix(q, "track_genres", "genre", bucket).items():
        per_bucket[t] = {genre: heard.listens for genre, heard in mix.items()}
        for genre, heard in mix.items():
            for tags, (plays, ms) in heard.items():
                whole[genre].add(tags, plays, ms)
    return per_bucket, {genre: whole[genre].listens for genre in sorted(whole)}


def bucket_for(q: Query, bucket):
    if bucket == "auto":
        return q.auto_bucket()
    if bucket not in BUCKET_CHOICES:
        raise ParamError(f"bucket must be one of {', '.join(BUCKET_CHOICES)}")
    return bucket


def top_tags(q: Query, kind, limit):
    table, column = TAGS[kind]
    q.info["coverage"] = coverage(q, table)
    bucket = q.auto_bucket()
    q.info["series_bucket"] = bucket
    whole, found = defaultdict(Heard), defaultdict(list)
    for t, mix in tag_mix(q, table, column, bucket).items():
        for tag, heard in mix.items():
            found[tag].append({"t": t, "listens": half_up(heard.listens, 1)})
            for tags, (plays, ms) in heard.items():
                whole[tag].add(tags, plays, ms)
    weights = {tag: whole[tag].listens for tag in sorted(whole)}
    total = sum(weights.values())
    ranked = sorted(weights.items(), key=lambda kv: (-kv[1], kv[0]))[:min(limit, 500)]
    return [{column: tag, "weighted_listens": half_up(w, 1), "minutes": whole[tag].minutes,
             "share": round(w / total, 3), "series": q.fill(found[tag], bucket, {"listens": 0})}
            for tag, w in ranked]


@stat(
    "top-genres",
    title="Top genres",
    params={"limit": int},
    fields="genre weighted_listens minutes share series",
    view=[BarList(label="genre", value="weighted_listens", spark="series"),
          Donut(label="genre", value="weighted_listens")],
)
def top_genres(q: Query, limit=20):
    """The genres you listened to most. A listen is split evenly among its track's genres.

    `coverage` is the share of listens whose track has a genre.
    """
    return top_tags(q, "genres", limit)


@stat(
    "top-moods",
    title="Top moods",
    params={"limit": int},
    fields="mood weighted_listens minutes share series",
    view=[BarList(label="mood", value="weighted_listens", spark="series"),
          Donut(label="mood", value="weighted_listens")],
)
def top_moods(q: Query, limit=20):
    """The moods (Tidal's tone tags) of what you listened to, split like genres."""
    return top_tags(q, "moods", limit)


@stat(
    "genre-timeline",
    title="Genres over time",
    params={"bucket": BUCKET_CHOICES, "top": int},
    fields="t weighted_listens genres",
    view=Stack(series="genres", label="genre", value="share", wide=True),
)
def genre_timeline(q: Query, bucket="auto", top=6):
    """Each bucket's mix of genres: the period's top genres and "other", as shares that add up to 1."""
    bucket = bucket_for(q, bucket)
    q.info["bucket"] = bucket
    q.info["coverage"] = coverage(q, "track_genres")
    per_bucket, overall = shares_by_bucket(q, bucket)
    names = [g for g, _ in sorted(overall.items(), key=lambda kv: (-kv[1], kv[0]))[:max(top, 1)]]
    q.info["genres"] = names + (["other"] if len(overall) > len(names) else [])
    out = []
    for t in q.buckets(bucket):
        mix = per_bucket.get(t, {})
        total = sum(mix.values())
        parts = [(g, mix.get(g, 0.0)) for g in names]
        other = total - sum(v for _, v in parts)
        if "other" in q.info["genres"]:
            parts.append(("other", other))
        out.append({
            "t": t,
            "weighted_listens": round(total, 1),
            "genres": [{"genre": g, "weighted_listens": round(v, 1),
                        "share": round(v / total, 3) if total else 0.0} for g, v in parts],
        })
    return out


@stat(
    "genre-trends",
    title="Genre trends",
    params={"direction": ["rising", "falling"], "limit": int},
    fields="genre weighted_listens share previous_share share_change",
    view=BarList(label="genre", value="share_change"),
)
def genre_trends(q: Query, direction="rising", limit=10):
    """Genres whose share of your listening grew or shrank most against the
    previous period of equal length, in percentage points. Empty for period=all."""
    if not q.previous:
        return []
    now = shares(q, "track_genres", "genre")
    before = shares(q, "track_genres", "genre", *q.previous)
    total_now, total_before = sum(now.values()), sum(before.values())
    if not total_now or not total_before:
        return []
    rows = []
    for genre in set(now) | set(before):
        share = now.get(genre, 0) / total_now
        previous = before.get(genre, 0) / total_before
        change = round(100 * (share - previous), 1)
        if (change > 0) if direction == "rising" else (change < 0):
            rows.append({"genre": genre, "weighted_listens": round(now.get(genre, 0), 1),
                         "share": round(share, 3), "previous_share": round(previous, 3),
                         "share_change": change})
    rows.sort(key=lambda r: (-abs(r["share_change"]), r["genre"]))
    return rows[:min(limit, 500)]


def entropy(weights, outcomes):
    """Shannon entropy of the weights, divided by its maximum for `outcomes` outcomes: 0 to 1."""
    total = sum(weights)
    if total <= 0 or outcomes <= 1:
        return 0.0
    h = -sum(w / total * math.log(w / total) for w in weights if w > 0)
    return round(h / math.log(outcomes), 3)


def cosine(a, b):
    keys = set(a) | set(b)
    dot = sum(a.get(k, 0) * b.get(k, 0) for k in keys)
    na = math.sqrt(sum(v * v for v in a.values()))
    nb = math.sqrt(sum(v * v for v in b.values()))
    return round(dot / (na * nb), 3) if na and nb else None


@stat(
    "taste-shifts",
    title="Taste shifts",
    params={"bucket": BUCKET_CHOICES},
    fields="t weighted_listens top_genre top_share genre_count diversity similarity",
    view=[Line(x="t", y="similarity", wide=True), Line(x="t", y="diversity", wide=True)],
)
def taste_shifts(q: Query, bucket="auto"):
    """How your genre mix changes from one bucket to the next.

    `similarity` compares a bucket's genre mix with the last bucket before it
    that had listens: 1 is the same mix, 0 has no genre in common. `diversity`
    is 0 when one genre has every listen and 1 when every genre of the period
    has the same share. `switches` lists the buckets where the top genre changed.
    """
    bucket = bucket_for(q, bucket)
    q.info["bucket"] = bucket
    q.info["coverage"] = coverage(q, "track_genres")
    per_bucket, _ = shares_by_bucket(q, bucket)
    genres_in_period = len({g for mix in per_bucket.values() for g in mix})
    out, previous, switches = [], None, []
    for t in q.buckets(bucket):
        mix = per_bucket.get(t, {})
        total = sum(mix.values())
        top_genre, top_weight = (min(mix.items(), key=lambda kv: (-kv[1], kv[0])) if mix else (None, 0))
        row = {
            "t": t,
            "weighted_listens": round(total, 1),
            "top_genre": top_genre,
            "top_share": round(top_weight / total, 3) if total else None,
            "genre_count": len(mix),
            "diversity": entropy(list(mix.values()), genres_in_period) if mix else None,
            "similarity": cosine(previous[1], mix) if mix and previous else None,
        }
        if mix:
            if previous and previous[2] != top_genre:
                switches.append({"t": t, "from": previous[2], "to": top_genre})
            previous = (t, mix, top_genre)
        out.append(row)
    q.info["switches"] = switches
    sims = [r["similarity"] for r in out if r["similarity"] is not None]
    q.info["average_similarity"] = round(sum(sims) / len(sims), 3) if sims else None
    return out


@stat(
    "release-years",
    title="Release years",
    params={"by": ["decade", "year"]},
    fields="value listens minutes share",
    view=Bar(x="value", y="listens"),
)
def release_years(q: Query, by="decade"):
    """Listens by the release year or decade of the album. `median_year` is the
    middle release year of your listens."""
    year = "CAST(substr(al.release_date, 1, 4) AS INTEGER)"
    label = f"({year} / 10 * 10) || 's'" if by == "decade" else f"CAST({year} AS TEXT)"
    base = f"""FROM {q.plays} p JOIN tracks t ON t.id = p.track_id JOIN albums al ON al.id = t.album_id
               WHERE {q.where} AND al.release_date GLOB '[0-9][0-9][0-9][0-9]*'"""
    years = q.conn.execute(
        f"SELECT {year}, COUNT(*), COALESCE(SUM(p.ms_played), 0) {base} GROUP BY 1 ORDER BY 1").fetchall()
    total = sum(n for _, n, _ in years)
    groups, seen, median = {}, 0, None
    for y, n, ms in years:
        value = f"{y // 10 * 10}s" if by == "decade" else str(y)
        row = groups.setdefault(value, [0, 0])
        row[0] += n
        row[1] += ms
        if median is None and seen + n > total // 2:
            median = y
        seen += n
    q.info["median_year"] = median
    return [{"value": v, "listens": n, "minutes": half_up(ms / 60000, 1), "share": round(n / total, 3)}
            for v, (n, ms) in groups.items()]


@stat(
    "tempo",
    title="Tempo",
    fields="from_bpm to_bpm listens share",
    view=Histogram(x="from_bpm", x2="to_bpm", value="listens"),
)
def tempo(q: Query):
    """Listens by the track's tempo, in 10 BPM buckets from 50 to 200.
    `average_bpm` is the average over listens with a known tempo."""
    rows = q.rows(
        f"""SELECT MIN(190, MAX(50, CAST(t.bpm / 10 AS INTEGER) * 10)) AS from_bpm, COUNT(*) AS listens
            FROM {q.plays} p JOIN tracks t ON t.id = p.track_id
            WHERE {q.where} AND t.bpm > 0 GROUP BY 1"""
    )
    found = {r["from_bpm"]: r["listens"] for r in rows}
    total = sum(found.values())
    q.info["average_bpm"] = q.value(
        f"""SELECT ROUND(AVG(t.bpm)) FROM {q.plays} p JOIN tracks t ON t.id = p.track_id
            WHERE {q.where} AND t.bpm > 0""")
    return [{"from_bpm": b, "to_bpm": b + 10, "listens": found.get(b, 0),
             "share": round(found.get(b, 0) / total, 3) if total else 0.0}
            for b in range(50, 200, 10)]


def key_name(key, scale):
    if not key:
        return "unknown"
    name = key.replace("Sharp", "♯").replace("Flat", "♭")
    if len(name) == 2 and name[1] in "b#":
        name = name[0] + {"b": "♭", "#": "♯"}[name[1]]
    return f"{name} {scale.lower()}" if scale else name


@stat(
    "keys",
    title="Keys",
    fields="value listens minutes share",
    view=[Donut(label="value", value="listens"), BarList(label="value", value="listens")],
)
def keys(q: Query):
    """Listens by the musical key of the track, such as F♯ minor. `minor_share`
    is the share of listens with a known key that are in a minor key."""
    rows = q.rows(
        f"""SELECT t.key AS k, t.key_scale AS s, COUNT(*) AS listens,
                   ROUND(COALESCE(SUM(p.ms_played), 0) / 60000.0, 1) AS minutes
            FROM {q.plays} p JOIN tracks t ON t.id = p.track_id
            WHERE {q.where} AND t.key IS NOT NULL AND t.key != '' GROUP BY 1, 2
            ORDER BY 3 DESC, 1, 2"""
    )
    total = sum(r["listens"] for r in rows)
    minor = sum(r["listens"] for r in rows if (r["s"] or "").upper() == "MINOR")
    q.info["minor_share"] = round(minor / total, 3) if total else None
    return [{"value": key_name(r["k"], r["s"]), "listens": r["listens"], "minutes": r["minutes"],
             "share": round(r["listens"] / total, 3)} for r in rows]


@stat(
    "popularity",
    title="Mainstream score",
    params={"bucket": BUCKET_CHOICES},
    fields="t popularity listens",
    view=Line(x="t", y="popularity", wide=True),
)
def popularity(q: Query, bucket="auto"):
    """The average Tidal popularity (0 to 1) of the tracks you listened to, per
    bucket. Higher means more mainstream. `average` covers the whole period."""
    bucket = bucket_for(q, bucket)
    q.info["bucket"] = bucket
    base = f"""FROM {q.plays} p JOIN tracks t ON t.id = p.track_id
               WHERE {q.where} AND t.popularity IS NOT NULL"""
    q.info["average"] = q.value(f"SELECT ROUND(AVG(t.popularity), 3) {base}")
    rows = q.rows(
        f"""SELECT {q.bucket_sql(bucket)} AS t, ROUND(AVG(t.popularity), 3) AS popularity,
                   COUNT(*) AS listens {base} GROUP BY 1"""
    )
    return q.fill(rows, bucket, {"popularity": None, "listens": 0})


@stat(
    "variety",
    title="Variety",
    fields="listens tracks artists genre_count top_artist_share top5_artist_share repeat_rate diversity",
    returns="item",
    view=Tiles(fields=["tracks", "artists", "genre_count", "top_artist_share", "top5_artist_share",
                       "repeat_rate", "diversity"]),
)
def variety(q: Query):
    """How spread out your listening is: how much your top artists take, how
    often tracks repeat and how evenly your genres share the listens."""
    listens = q.value(f"SELECT COUNT(*) FROM {q.plays} p WHERE {q.where}") or 0
    tracks = q.value(f"SELECT COUNT(DISTINCT p.track_id) FROM {q.plays} p WHERE {q.where}") or 0
    artist_counts = [r["n"] for r in q.rows(
        f"""SELECT COUNT(*) AS n FROM {q.plays} p JOIN track_artists pa ON pa.track_id = p.track_id
            WHERE {q.where} GROUP BY pa.artist_id ORDER BY 1 DESC""")]
    artist_total = sum(artist_counts)
    mix = shares(q, "track_genres", "genre")
    return {
        "listens": listens,
        "tracks": tracks,
        "artists": len(artist_counts),
        "genre_count": len(mix),
        "top_artist_share": round(artist_counts[0] / artist_total, 3) if artist_total else None,
        "top5_artist_share": round(sum(artist_counts[:5]) / artist_total, 3) if artist_total else None,
        "repeat_rate": round(listens / tracks, 2) if tracks else None,
        "diversity": entropy(list(mix.values()), len(mix)) if mix else None,
    }
