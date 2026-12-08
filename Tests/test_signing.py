#!/usr/bin/env python3
"""Offline tests for the registered-device signing configuration (no real certificate required)."""
import datetime as dt
import hashlib
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
from build_signed_ipa import BUNDLE_ID, SigningError, export_options, profile_config, select_identity, secret_bytes

TEAM = "ABCDEF1234"
UUID = "11111111-2222-3333-4444-555555555555"
CERT = b"fixture certificate bytes (not a real certificate)"
HASH = hashlib.sha1(CERT).hexdigest().upper()
NOW = dt.datetime(2026, 1, 1, tzinfo=dt.timezone.utc)


def profile(debugging=False, pattern=None):
    return {"UUID": UUID, "ExpirationDate": dt.datetime(2030, 1, 1),
            "Platform": ["iOS"], "TeamIdentifier": [TEAM], "ApplicationIdentifierPrefix": [TEAM],
            "ProvisionedDevices": ["fixture-device"], "DeveloperCertificates": [CERT],
            "Entitlements": {"application-identifier": pattern or f"{TEAM}.{BUNDLE_ID}",
                             "com.apple.developer.team-identifier": TEAM, "get-task-allow": debugging}}


class SigningConfigurationTests(unittest.TestCase):
    def test_ad_hoc(self):
        cfg = profile_config(profile(), now=NOW)
        self.assertEqual(cfg["method"], "release-testing")
        self.assertEqual(cfg["app_id"], f"{TEAM}.{BUNDLE_ID}")
        options = export_options(cfg, HASH)
        self.assertEqual(options["signingCertificate"], HASH)
        self.assertEqual(options["signingStyle"], "manual")
        self.assertEqual(options["teamID"], TEAM)
        self.assertEqual(options["provisioningProfiles"], {BUNDLE_ID: UUID})
        self.assertFalse(options["manageAppVersionAndBuildNumber"])

    def test_development(self):
        cfg = profile_config(profile(True), now=NOW)
        self.assertEqual(cfg["method"], "debugging")
        self.assertTrue(cfg["debugging"])

    def test_wildcards(self):
        for pattern in (f"{TEAM}.*", f"{TEAM}.org.segmentplayer.*"):
            with self.subTest(pattern=pattern):
                self.assertEqual(profile_config(profile(pattern=pattern), now=NOW)["app_id"], f"{TEAM}.{BUNDLE_ID}")
        for pattern in (f"{TEAM}.com.other.app", f"{TEAM}.org.other.*", f"{TEAM}.org.*.ios"):
            with self.subTest(pattern=pattern), self.assertRaisesRegex(SigningError, "does not authorize"):
                profile_config(profile(pattern=pattern), now=NOW)

    def test_distinct_app_prefix(self):
        p = profile(pattern=f"ZYXWV98765.{BUNDLE_ID}")
        p["ApplicationIdentifierPrefix"] = ["ZYXWV98765"]
        cfg = profile_config(p, now=NOW)
        self.assertEqual(cfg["app_id"], f"ZYXWV98765.{BUNDLE_ID}")
        self.assertEqual(cfg["team"], TEAM)

    def test_expired_and_invalid_profiles(self):
        cases = [({"ExpirationDate": dt.datetime(2025, 1, 1)}, "expired"),
                 ({"ProvisionedDevices": []}, "registered-device"),
                 ({"ProvisionsAllDevices": True}, "registered-device"),
                 ({"Platform": ["OSX"]}, "not for iOS"),
                 ({"DeveloperCertificates": []}, "no signing certificates"),
                 ({"TeamIdentifier": ["WRONGTEAM0"]}, "signing team"),
                 ({"UUID": "../invalid"}, "UUID")]
        for changes, message in cases:
            with self.subTest(changes=changes), self.assertRaisesRegex(SigningError, message):
                profile_config(profile() | changes, now=NOW)

    def test_select_identity(self):
        cfg = profile_config(profile(), now=NOW)
        text = f'  1) {"F"*40} "Apple Development: Other"\n  2) {HASH} "Apple Distribution: Test"\n     2 valid identities found\n'
        self.assertEqual(select_identity(cfg, text), (HASH, "Apple Distribution: Test"))
        with self.assertRaisesRegex(SigningError, "no valid private-key"):
            select_identity(cfg, '  0 valid identities found\n')
        with self.assertRaisesRegex(SigningError, "no valid private-key"):
            select_identity(cfg, f'  1) {"F"*40} "Apple Distribution: Other"\n')

    def test_secret_decode(self):
        with patch.dict(os.environ, {"TEST_SECRET": " YWJj\n "}):
            self.assertEqual(secret_bytes("TEST_SECRET"), b"abc")
            self.assertNotIn("TEST_SECRET", os.environ)
        for value in ("", "###"):
            with patch.dict(os.environ, {"TEST_SECRET": value}), self.assertRaises(SigningError):
                secret_bytes("TEST_SECRET")


if __name__ == "__main__":
    unittest.main(verbosity=2)
