import json
import unittest
from threading import Thread
from unittest.mock import patch
from urllib.request import Request, urlopen

from lddc_fetch_core.models import Artist, Song, Source
from lddc_fetch_core.server import Handler, ThreadingHTTPServer


class SearchDurationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        worker = Thread(target=server.serve_forever)
        worker.start()
        cls.addClassCleanup(server.server_close)
        cls.addClassCleanup(worker.join)
        cls.addClassCleanup(server.shutdown)
        cls.url = f"http://127.0.0.1:{server.server_port}/search"

    def search_ids(self, *durations, **query):
        songs = [
            Song(
                source=Source.LRCLIB,
                id=str(index),
                title="Same title",
                artist=Artist("Same artist"),
                duration_ms=duration,
            )
            for index, duration in enumerate(durations)
        ]
        body = {
            "title": "Same title",
            "artist": "Same artist",
            "sources": ["LRCLIB"],
            "limit_per_source": 1,
            **query,
        }
        request = Request(
            self.url,
            data=json.dumps(body).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        with patch("lddc_fetch_core.server._get_provider") as get_provider:
            get_provider.return_value.search.return_value = songs
            with urlopen(request, timeout=5) as response:
                payload = json.load(response)
        self.assertNotIn("errors", payload)
        return [result["id"] for result in payload["results"]]

    def test_exact_duration_beats_41_second_mismatch_before_limit(self):
        self.assertEqual(self.search_ids(264_000, 223_000, duration_ms=223_000), ["1"])

    def test_closer_duration_breaks_metadata_tie_within_tolerance(self):
        self.assertEqual(self.search_ids(263_000, 224_000, duration_ms=223_000), ["1"])

    def test_missing_duration_ranks_ahead_of_known_mismatch(self):
        self.assertEqual(self.search_ids(264_000, None, duration_ms=223_000), ["1"])

    def test_missing_duration_ranks_ahead_of_twenty_second_mismatch(self):
        self.assertEqual(self.search_ids(243_000, None, duration_ms=223_000), ["1"])

    def test_known_match_ranks_ahead_of_missing_duration(self):
        self.assertEqual(self.search_ids(None, 223_000, duration_ms=223_000), ["1"])

    def test_request_without_duration_keeps_provider_order_for_metadata_ties(self):
        self.assertEqual(self.search_ids(264_000, 223_000), ["0"])

    def test_explicit_language_version_wins_before_provider_limit(self):
        songs = [
            Song(source=Source.LRCLIB, id="cantonese", title="Song (粤语版)", artist=Artist("Artist")),
            Song(source=Source.LRCLIB, id="mandarin", title="Song (国语版)", artist=Artist("Artist")),
        ]
        request = Request(
            self.url,
            data=json.dumps({
                "title": "Song (国语版)", "artist": "Artist",
                "sources": ["LRCLIB"], "limit_per_source": 1,
            }).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        with patch("lddc_fetch_core.server._get_provider") as get_provider:
            get_provider.return_value.search.return_value = songs
            with urlopen(request, timeout=5) as response:
                payload = json.load(response)
        self.assertEqual([result["id"] for result in payload["results"]], ["mandarin"])

    def test_exact_language_version_wins_over_nearby_other_version(self):
        songs = [
            Song(source=Source.LRCLIB, id="cantonese", title="Song (粤语版)", artist=Artist("Artist"), duration_ms=223_000),
            Song(source=Source.LRCLIB, id="mandarin", title="Song (国语版)", artist=Artist("Artist"), duration_ms=224_000),
        ]
        request = Request(
            self.url,
            data=json.dumps({
                "title": "Song (国语版)", "artist": "Artist", "duration_ms": 223_000,
                "sources": ["LRCLIB"], "limit_per_source": 1,
            }).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        with patch("lddc_fetch_core.server._get_provider") as get_provider:
            get_provider.return_value.search.return_value = songs
            with urlopen(request, timeout=5) as response:
                payload = json.load(response)
        self.assertEqual([result["id"] for result in payload["results"]], ["mandarin"])

    def test_full_width_language_version_wins_over_other_version(self):
        songs = [
            Song(source=Source.LRCLIB, id="cantonese", title="Song (粤语版)", artist=Artist("Artist")),
            Song(source=Source.LRCLIB, id="mandarin", title="Song (国语版)", artist=Artist("Artist")),
        ]
        request = Request(
            self.url,
            data=json.dumps({
                "title": "Song（国语版）", "artist": "Artist",
                "sources": ["LRCLIB"], "limit_per_source": 1,
            }).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        with patch("lddc_fetch_core.server._get_provider") as get_provider:
            get_provider.return_value.search.return_value = songs
            with urlopen(request, timeout=5) as response:
                payload = json.load(response)
        self.assertEqual([result["id"] for result in payload["results"]], ["mandarin"])

    def test_exact_version_with_unknown_duration_beats_other_version(self):
        songs = [
            Song(source=Source.LRCLIB, id="cantonese", title="Song (粤语版)", artist=Artist("Artist"), duration_ms=223_000),
            Song(source=Source.LRCLIB, id="mandarin", title="Song (国语版)", artist=Artist("Artist")),
        ]
        request = Request(
            self.url,
            data=json.dumps({
                "title": "Song (国语版)", "artist": "Artist", "duration_ms": 223_000,
                "sources": ["LRCLIB"], "limit_per_source": 1,
            }).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        with patch("lddc_fetch_core.server._get_provider") as get_provider:
            get_provider.return_value.search.return_value = songs
            with urlopen(request, timeout=5) as response:
                payload = json.load(response)
        self.assertEqual([result["id"] for result in payload["results"]], ["mandarin"])

    def test_known_duration_conflict_cannot_displace_unknown_match(self):
        songs = [
            Song(source=Source.LRCLIB, id="wrong", title="Song", artist=Artist("Artist"), duration_ms=235_001),
            Song(source=Source.LRCLIB, id="unknown", title="Song (Remastered)", artist=Artist("Artist")),
        ]
        request = Request(
            self.url,
            data=json.dumps({
                "title": "Song", "artist": "Artist", "duration_ms": 223_000,
                "sources": ["LRCLIB"], "limit_per_source": 1,
            }).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        with patch("lddc_fetch_core.server._get_provider") as get_provider:
            get_provider.return_value.search.return_value = songs
            with urlopen(request, timeout=5) as response:
                payload = json.load(response)
        self.assertEqual([result["id"] for result in payload["results"]], ["unknown"])


if __name__ == "__main__":
    unittest.main()
