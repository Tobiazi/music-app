"""Writes a recorded session of a made-up account, for the smoke test.

Usage: python3 make_session.py OUT.jsonl.gz
"""
import base64
import gzip
import json
import struct
import sys
import zlib

API = "https://openapi.tidal.com/v2/"
SERVER = "http://127.0.0.1:8765/cover.tidal.com/"
entries = [{"kind": "start", "t": 0, "id": "smoke", "app": "0", "build": "0", "system": "26", "model": "x",
            "width": 390, "height": 844, "userId": 1, "countryCode": "FI"}]


def http(url, **body):
    entries.append({"kind": "http", "t": 0, "method": "GET", "url": url, "status": 200,
                    "contentType": "application/vnd.api+json", **body})


def answer(path, data, included=(), cursor=None):
    links = {"meta": {"nextCursor": cursor}} if cursor else {}
    http(API + path, body=json.dumps({"data": data, "included": list(included), "links": links}))


def png(red, green, blue, size=320):
    rows = b"".join(b"\0" + bytes(sum(([(red * x // size) % 256, (green * y // size) % 256, blue] for x in range(size)), []))
                    for y in range(size))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def link(kind, *ids):
    return {"data": [{"id": i, "type": kind} for i in ids]}


arts, artists, albums, tracks, playlists = {}, {}, {}, {}, {}
for n in range(12):
    http(f"https://cover.tidal.com/{n}.png", contentType="image/png",
         bodyBase64=base64.b64encode(png(40 + n * 53 % 215, 40 + n * 97 % 215, n * 67 % 256)).decode())
    arts[n] = {"id": f"art{n}", "type": "artworks", "attributes": {"mediaType": "IMAGE", "files": [
        {"href": f"{SERVER}{n}.png", "meta": {"width": width}} for width in (1080, 640, 320, 160)]}}
for n in range(1, 7):
    artists[n] = {"id": str(300 + n), "type": "artists", "attributes": {"name": f"Artist {n:02}"},
                  "relationships": {"profileArt": link("artworks", f"art{n}")}}
for n in range(1, 25):
    albums[n] = {"id": str(200 + n), "type": "albums",
                 "attributes": {"title": f"Album {n:02}", "releaseDate": f"20{n:02}-05-0{n % 9 + 1}", "numberOfTrackItems": 10,
                                "duration": "PT35M", "albumType": "ALBUM"},
                 "relationships": {"artists": link("artists", str(301 + n % 6)), "coverArt": link("artworks", f"art{n % 12}")}}
for n in range(1, 66):
    tracks[n] = {"id": str(1000 + n), "type": "tracks",
                 "attributes": {"title": f"Song {n:03}", "duration": f"PT3M{n % 60}S", "isrc": f"XX{n:010}", "explicit": n % 7 == 0,
                                "availability": ["STREAM", "DJ"], "mediaTags": ["LOSSLESS"]},
                 "relationships": {"artists": link("artists", str(301 + n % 6)), "albums": link("albums", str(201 + n % 24)),
                                   "lyrics": link("lyrics", f"ly{n}")}}
for n in range(1, 6):
    playlists[n] = {"id": f"pl{n}", "type": "playlists",
                    "attributes": {"name": f"Playlist {n}", "numberOfTrackItems": 65, "duration": "PT3H", "playlistType": "USER",
                                   "lastModifiedAt": "2026-12-01T10:00:00Z", "accessType": "PUBLIC"},
                    "relationships": {"coverArt": link("artworks", f"art{n}")}}
everything = [*arts.values(), *artists.values(), *albums.values()]


def pages(path, query, resources, more=()):
    """A list in pages of 20, with its details in `included`."""
    items = list(resources.values())
    for start in range(0, max(len(items), 1), 20):
        part = items[start:start + 20]
        cursor = f"c{start + 20}" if start + 20 < len(items) else None
        page = f"&page[cursor]=c{start}" if start else ""
        answer(f"{path}?{query}{page}", [{"id": r["id"], "type": r["type"], "meta": {"itemId": f"i{r['id']}"}} for r in part],
               part + everything + list(more), cursor)


pages("userCollectionTracks/me/relationships/items", "include=items", tracks)
pages("userCollectionAlbums/me/relationships/items", "include=items", albums)
pages("userCollectionArtists/me/relationships/items", "include=items", artists)
pages("userCollectionPlaylists/me/relationships/items", "include=items", playlists)
answer("playlists?filter[owners.id]=me&include=coverArt", list(playlists.values()), everything)
answer("users/me", {"id": "1", "type": "users", "attributes": {"username": "sample", "country": "FI"}})
for playlist in playlists.values():
    answer(f"playlists/{playlist['id']}?include=coverArt", playlist, everything)
    pages(f"playlists/{playlist['id']}/relationships/items", "include=items", tracks)
for n, album in albums.items():
    answer(f"albums/{album['id']}?include=coverArt", album, everything)
    pages(f"albums/{album['id']}/relationships/items", "include=items", {k: t for k, t in tracks.items() if k % 24 == n % 24 - 1})
for artist in artists.values():
    answer(f"artists/{artist['id']}?include=profileArt", artist, everything)
    pages(f"artists/{artist['id']}/relationships/tracks", "include=tracks", {k: tracks[k] for k in range(1, 11)})
    pages(f"artists/{artist['id']}/relationships/albums", "include=albums", {k: albums[k] for k in range(1, 9)})
for n, track in tracks.items():
    lines = "\n".join(f"[00:{s:02}.00]Line {s // 3 + 1} of song {n}" for s in range(1, 58, 3))
    answer(f"tracks/{track['id']}?include=lyrics", track,
           everything + [{"id": f"ly{n}", "type": "lyrics", "attributes": {"lrcText": lines, "text": lines, "provider": {"name": "SAMPLE"}}}])

with gzip.open(sys.argv[1], "wt") as file:
    for entry in entries:
        file.write(json.dumps(entry) + "\n")
print(f"{len(entries)} answers")
