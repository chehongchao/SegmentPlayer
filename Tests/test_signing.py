#!/usr/bin/env python3
"""Offline tests for the registered-device signing configuration (no real certificate required)."""
import datetime as dt
import hashlib
import os
from pathlib import Path
import sys
import subprocess
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
from build_signed_ipa import (DEFAULT_BUNDLE_ID, SigningError, archive_signing_settings,
                              export_options, profile_config, select_identity, secret_bytes, verify_app, verify_signer,
                              cloud_config, cloud_container, verify_cloud_signing, CLOUD_SERVICES, CLOUD_IDS, UBIQUITY_IDS)
import plistlib
import tempfile

TEAM = "ABCDEF1234"
UUID = "11111111-2222-3333-4444-555555555555"
CERT = b"fixture certificate bytes (not a real certificate)"
HASH = hashlib.sha1(CERT).hexdigest().upper()
NOW = dt.datetime(2026, 1, 1, tzinfo=dt.timezone.utc)


def profile(debugging=False, pattern=None):
    return {"UUID": UUID, "ExpirationDate": dt.datetime(2030, 1, 1),
            "Platform": ["iOS"], "TeamIdentifier": [TEAM], "ApplicationIdentifierPrefix": [TEAM],
            "ProvisionedDevices": ["fixture-device"], "DeveloperCertificates": [CERT],
            "Entitlements": {"application-identifier": pattern or f"{TEAM}.{DEFAULT_BUNDLE_ID}",
                             "com.apple.developer.team-identifier": TEAM, "get-task-allow": debugging}}


class SigningConfigurationTests(unittest.TestCase):
    def test_no_icloud_permissions(self):
        cfg = profile_config(profile(), now=NOW)
        self.assertEqual(cfg["cloud_entitlements"], {})
        self.assertEqual(cloud_container(cfg), "")
        self.assertIn("SEGMENT_CLOUD_ENTITLEMENTS=", archive_signing_settings(cfg, "Identity"))
        self.assertIn("SEGMENT_CLOUD_CONTAINER=", archive_signing_settings(cfg, "Identity"))
        verify_cloud_signing({}, {}, cfg)

    def test_cloud_documents_permissions(self):
        p = profile()
        container = f"iCloud.{DEFAULT_BUNDLE_ID}"
        p["Entitlements"].update({CLOUD_SERVICES: ["CloudDocuments", "CloudKit"], CLOUD_IDS: [container], UBIQUITY_IDS: [container]})
        cfg = profile_config(p, now=NOW)
        expected = {CLOUD_SERVICES: ["CloudDocuments"], CLOUD_IDS: [container], UBIQUITY_IDS: [container]}
        self.assertEqual(cfg["cloud_entitlements"], expected)
        self.assertEqual(cloud_container(cfg), container)
        with self.assertRaises(SigningError):
            archive_signing_settings(cfg, "Identity")
        args = archive_signing_settings(cfg, "Identity", Path("/tmp/App.entitlements"))
        self.assertIn("SEGMENT_CLOUD_ENTITLEMENTS=/tmp/App.entitlements", args)
        self.assertIn(f"SEGMENT_CLOUD_CONTAINER={container}", args)
        verify_cloud_signing({"SegmentPlayerCloudContainer": container}, expected, cfg)

    def test_cloudkit_only_or_missing_container_is_not_documents(self):
        c = "iCloud.example.test"
        cases = [{CLOUD_SERVICES: ["CloudKit"], CLOUD_IDS: [c], UBIQUITY_IDS: [c]},
                 {CLOUD_SERVICES: ["CloudDocuments"], CLOUD_IDS: [c]},
                 {CLOUD_SERVICES: ["CloudDocuments"], UBIQUITY_IDS: [c]},
                 {CLOUD_SERVICES: ["CloudDocuments"], CLOUD_IDS: [c], UBIQUITY_IDS: ["iCloud.different"]},
                 {CLOUD_SERVICES: "CloudDocuments", CLOUD_IDS: [c], UBIQUITY_IDS: [c]}]
        for ent in cases:
            with self.subTest(ent=ent):
                self.assertEqual(cloud_config(ent, DEFAULT_BUNDLE_ID, True), {})

    def test_cloud_wildcard_is_not_a_concrete_container(self):
        c = "iCloud.example.test"
        ent = {CLOUD_SERVICES: ["CloudDocuments"], CLOUD_IDS: ["iCloud.*"], UBIQUITY_IDS: ["iCloud.*"]}
        self.assertEqual(cloud_config(ent, DEFAULT_BUNDLE_ID, True), {})
        ent[UBIQUITY_IDS] = [c]
        self.assertEqual(cloud_config(ent, DEFAULT_BUNDLE_ID, True)[CLOUD_IDS], [c])
        self.assertEqual(cloud_config(ent, DEFAULT_BUNDLE_ID, False), {})

    def test_cloud_prefers_matching_bundle_container(self):
        preferred = f"iCloud.{DEFAULT_BUNDLE_ID}"
        ent = {CLOUD_SERVICES: ["CloudDocuments"], CLOUD_IDS: ["iCloud.other", preferred], UBIQUITY_IDS: [preferred, "iCloud.other"]}
        self.assertEqual(cloud_config(ent, DEFAULT_BUNDLE_ID, True)[CLOUD_IDS], [preferred])
        # Without a preferred match, don't silently select among unrelated containers.
        self.assertEqual(cloud_config(ent, "different.bundle", True), {})

    def test_cloud_verify_rejects_missing_wrong_or_unexpected_entitlements(self):
        p = profile()
        container = f"iCloud.{DEFAULT_BUNDLE_ID}"
        p["Entitlements"].update({CLOUD_SERVICES: ["CloudDocuments"], CLOUD_IDS: [container], UBIQUITY_IDS: [container]})
        cfg = profile_config(p, now=NOW)
        info = {"SegmentPlayerCloudContainer": container}
        signed = cfg["cloud_entitlements"]
        for wrong in ({}, signed | {UBIQUITY_IDS: ["iCloud.other"]}, signed | {CLOUD_SERVICES: ["CloudKit"]}):
            with self.subTest(wrong=wrong), self.assertRaisesRegex(SigningError, "Signed iCloud entitlement"):
                verify_cloud_signing(info, wrong, cfg)
        with self.assertRaisesRegex(SigningError, "container setting"):
            verify_cloud_signing({}, signed, cfg)
        with self.assertRaisesRegex(SigningError, "Signed iCloud entitlement"):
            verify_cloud_signing({}, signed, profile_config(profile(), now=NOW))

    def test_ad_hoc(self):
        cfg = profile_config(profile(), now=NOW)
        self.assertEqual(cfg["method"], "release-testing")
        self.assertEqual(cfg["app_id"], f"{TEAM}.{DEFAULT_BUNDLE_ID}")
        options = export_options(cfg, HASH)
        self.assertEqual(options["signingCertificate"], HASH)
        self.assertEqual(options["signingStyle"], "manual")
        self.assertEqual(options["teamID"], TEAM)
        self.assertEqual(options["provisioningProfiles"], {DEFAULT_BUNDLE_ID: UUID})
        self.assertFalse(options["manageAppVersionAndBuildNumber"])

    def test_development(self):
        cfg = profile_config(profile(True), now=NOW)
        self.assertEqual(cfg["method"], "debugging")
        self.assertTrue(cfg["debugging"])

    def test_wildcards(self):
        for pattern in (f"{TEAM}.*", f"{TEAM}.org.segmentplayer.*"):
            with self.subTest(pattern=pattern):
                self.assertEqual(profile_config(profile(pattern=pattern), now=NOW)["app_id"], f"{TEAM}.{DEFAULT_BUNDLE_ID}")
        for pattern in (f"{TEAM}.org.other.*", f"{TEAM}.org.*.ios"):
            with self.subTest(pattern=pattern), self.assertRaisesRegex(SigningError, "does not authorize"):
                profile_config(profile(pattern=pattern), now=NOW)

    def test_explicit_profile_controls_all_signing_stages(self):
        bundle_id = "app.example.registered-device"
        p = profile(pattern=f"{TEAM}.{bundle_id}")
        for debugging in (False, True):
            p["Entitlements"]["get-task-allow"] = debugging
            cfg = profile_config(p, now=NOW)
            self.assertEqual(cfg["bundle_id"], bundle_id)
            self.assertEqual(cfg["app_id"], f"{TEAM}.{bundle_id}")
            self.assertEqual(export_options(cfg, HASH)["provisioningProfiles"], {bundle_id: UUID})
            settings = archive_signing_settings(cfg, "Test Identity")
            self.assertIn(f"SEGMENT_SIGNING_BUNDLE_ID={bundle_id}", settings)
            self.assertIn(f"SEGMENT_SIGNING_PROFILE={UUID}", settings)
            self.assertIn(f"SEGMENT_SIGNING_TEAM={TEAM}", settings)
            self.assertIn("SEGMENT_SIGNING_IDENTITY=Test Identity", settings)

    def test_export_verifies_resolved_bundle_id(self):
        bundle_id = "app.example.registered-device"
        cfg = profile_config(profile(pattern=f"{TEAM}.{bundle_id}"), now=NOW)
        with tempfile.TemporaryDirectory() as temp:
            app = Path(temp) / "SegmentPlayer.app"
            app.mkdir()
            for actual_id, expected_error in ((DEFAULT_BUNDLE_ID, "Bundle ID is incorrect"),
                                               (bundle_id, "version is incorrect")):
                (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": actual_id,
                                                                 "CFBundleShortVersionString": "0.0.0"}))
                with self.assertRaisesRegex(SigningError, expected_error):
                    verify_app(app, cfg, HASH, "2.3.0", Path(temp))

    def test_invalid_explicit_identifier(self):
        for suffix in ("", "app..example", "app/example", "app.example ", "app.例子"):
            with self.subTest(suffix=suffix), self.assertRaisesRegex(SigningError, "Bundle ID"):
                profile_config(profile(pattern=f"{TEAM}.{suffix}"), now=NOW)

    def test_release_target_uses_signing_bundle_setting(self):
        project = (Path(__file__).resolve().parents[1] / "SegmentPlayer.xcodeproj/project.pbxproj").read_text()
        release = next(line for line in project.splitlines() if "CODE_SIGN_STYLE = Manual;" in line)
        self.assertIn('PRODUCT_BUNDLE_IDENTIFIER = "$(SEGMENT_SIGNING_BUNDLE_ID)";', release)
        self.assertIn(f"SEGMENT_SIGNING_BUNDLE_ID = {DEFAULT_BUNDLE_ID};", release)
        self.assertIn('CODE_SIGN_ENTITLEMENTS = "$(SEGMENT_CLOUD_ENTITLEMENTS)";', release)
        self.assertIn('SEGMENT_CLOUD_CONTAINER = "";', release)

    def test_distinct_app_prefix(self):
        p = profile(pattern=f"ZYXWV98765.{DEFAULT_BUNDLE_ID}")
        p["ApplicationIdentifierPrefix"] = ["ZYXWV98765"]
        cfg = profile_config(p, now=NOW)
        self.assertEqual(cfg["app_id"], f"ZYXWV98765.{DEFAULT_BUNDLE_ID}")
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

    def test_verify_signer_extracts_leaf_in_temporary_directory(self):
        with tempfile.TemporaryDirectory() as temp:
            work = Path(temp)
            app = work / "verified/Payload/SegmentPlayer.app"
            app.mkdir(parents=True)

            def simulate_codesign(command, *, cwd, stdout, check):
                self.assertEqual(command, ["codesign", "--display", "--extract-certificates", str(app.resolve())])
                self.assertEqual(cwd, work)
                # The default filename for the leaf is codesign0, not signer0.
                (cwd / "codesign0").write_bytes(CERT)
                (cwd / "codesign1").write_bytes(b"intermediate certificate")
                return subprocess.CompletedProcess(command, 0)

            with patch("build_signed_ipa.subprocess.run", side_effect=simulate_codesign) as mock_run:
                verify_signer(app, HASH, work)
                mock_run.assert_called_once()

    def test_verify_signer_rejects_missing_or_wrong_leaf(self):
        for data, message in ((None, "did not extract"), (b"other certificate", "selected certificate")):
            with self.subTest(data=data), tempfile.TemporaryDirectory() as temp:
                work = Path(temp)
                app = work / "SegmentPlayer.app"
                app.mkdir()
                if data is not None:
                    (work / "codesign0").write_bytes(data)
                    (work / "codesign1").write_bytes(CERT)
                with patch("build_signed_ipa.subprocess.run", return_value=subprocess.CompletedProcess([], 0)):
                    with self.assertRaisesRegex(SigningError, message):
                        verify_signer(app, HASH, work)

    def test_verify_signer_rejects_command_failure(self):
        with tempfile.TemporaryDirectory() as temp:
            work = Path(temp)
            app = work / "SegmentPlayer.app"
            app.mkdir()
            with patch("build_signed_ipa.subprocess.run", return_value=subprocess.CompletedProcess([], 1)):
                with self.assertRaisesRegex(SigningError, "Extract public signer certificate failed"):
                    verify_signer(app, HASH, work)

    def test_secret_decode(self):
        with patch.dict(os.environ, {"TEST_SECRET": " YWJj\n "}):
            self.assertEqual(secret_bytes("TEST_SECRET"), b"abc")
            self.assertNotIn("TEST_SECRET", os.environ)
        for value in ("", "###"):
            with patch.dict(os.environ, {"TEST_SECRET": value}), self.assertRaises(SigningError):
                secret_bytes("TEST_SECRET")


if __name__ == "__main__":
    unittest.main(verbosity=2)
