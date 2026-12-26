"""Inert transports only. These tests do not read credentials or contact ASC."""
import contextlib
import io
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
import urllib.error

import asc_sync_gamecenter_images as images

with patch.dict(sys.modules, {"jwt": Mock(), "requests": Mock(Session=object, HTTPError=RuntimeError)}):
    import import_achievements as importer


class GameCenterTests(unittest.TestCase):
    def test_dry_run_with_missing_detail_never_writes(self):
        calls = []

        def read(method, url, token, **kwargs):
            calls.append(method)
            self.assertEqual(method, "GET")
            if "/apps?" in url:
                return 200, b'{"data":[{"id":"app"}]}'
            return 200, b'{"data":null}'

        with patch.object(images, "http_request", read), patch.object(images, "make_jwt_es256", return_value="fake"), \
             patch.object(images, "autodetect_p8_and_key_id", return_value=(None, None)), \
             patch.object(sys, "argv", ["sync", "--issuer-id", "fake", "--dry-run", "--force"]):
            self.assertEqual(images.main(), 0)
        self.assertEqual(calls, ["GET", "GET"])

    def test_key_filename(self):
        with tempfile.TemporaryDirectory() as directory:
            key = Path(directory) / "AuthKey_123456789A.p8"
            key.touch()
            with patch.object(images, "REPO_ROOT", key.parent):
                for explicit in (str(key), None):
                    self.assertEqual(images.autodetect_p8_and_key_id(explicit, None)[1], "123456789A")

    def test_upload_diagnostics(self):
        url = "https://example.invalid/?private-token"
        for destination in [None, url, "private-token"]:
            operation = {"url": destination, "headers": [{"name": "Test", "value": "private-token"}]}
            error = urllib.error.HTTPError(url, 403, "private-token", {}, None)
            with patch.object(images.urllib.request, "urlopen", side_effect=error), \
                 contextlib.redirect_stderr(io.StringIO()) as output, self.assertRaises(SystemExit):
                images.upload_via_operations(b"x", [operation])
            self.assertNotIn("private-token", output.getvalue())

    def test_later_page_failure_is_not_restarted(self):
        first, second, session = Mock(), Mock(), Mock()
        first.json.return_value = {"links": {"next": "next"}}
        second.raise_for_status.side_effect = RuntimeError("page unavailable")
        session.get.side_effect = [first, second]
        with self.assertRaisesRegex(RuntimeError, "page unavailable"):
            importer.list_existing_achievements(session, "detail")
        self.assertEqual(session.get.call_count, 2)

    def test_repeated_achievement_does_not_post_any_children(self):
        payload = {"achievements": [{"vendorIdentifier": "a"}],
                   "achievementLocalizations": {"a": [{"locale": "en-US"}]}}
        session = Mock()
        with patch.dict(os.environ, {"ASC_ISSUER_ID": "fake", "ASC_KEY_ID": "fake", "ASC_PRIVATE_KEY_PATH": __file__}), \
             patch.object(sys, "argv", ["import", "--json", __file__, "--bundle-id", "fake", "--create-release"]), \
             patch.multiple(importer, make_jwt=Mock(), asc_session=Mock(return_value=session), get_app_id=Mock(),
                            get_or_create_game_center_detail=Mock(),
                            list_existing_achievements=Mock(return_value={"a": "id"})), \
             patch.object(importer.json, "load", return_value=payload):
            importer.main()
        session.post.assert_not_called()


if __name__ == "__main__":
    unittest.main()
