import datetime as dt
import io
import plistlib
import unittest
import tempfile
import contextlib
from pathlib import Path
from unittest.mock import patch
from zipfile import ZipFile

from verify_glucose_ipa import (
    PHONE, WATCH, PHONE_WIDGET, WATCH_WIDGET, TARGETS, PROJECT,
    VerificationError, read_targets, verify_info, verify_entitlements, verify_profile,
    verify_local_profiles, PROFILE_FILES, verify_profile_certificate,
)

TEAM = "TESTTEAM01"
VERSION = "1.2.3"
BUILD = "123"
NOW = dt.datetime(2026, 1, 1, tzinfo=dt.timezone.utc)
APP = "Payload/Runner.app"
WATCH_APP = APP + "/Watch/CaregiverWatch.app"
PATHS = {PHONE: APP, WATCH: WATCH_APP, PHONE_WIDGET: APP + "/PlugIns/Glucose.appex",
         WATCH_WIDGET: WATCH_APP + "/PlugIns/Glucose.appex"}


def info(identifier):
    result = {"CFBundleIdentifier": identifier, "CFBundleShortVersionString": VERSION,
              "CFBundleVersion": BUILD, "GlanceFirebaseProjectId": PROJECT}
    if identifier == PHONE:
        result["ITSAppUsesNonExemptEncryption"] = False
    elif identifier == WATCH:
        result["WKCompanionAppBundleIdentifier"] = PHONE
    else:
        result["NSExtension"] = {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"}
    return result


def archive_targets(skip=None, modify=None):
    data = io.BytesIO()
    with ZipFile(data, "w") as archive:
        for identifier, path in PATHS.items():
            if identifier != skip:
                metadata = info(identifier)
                if modify:
                    modify(identifier, metadata)
                archive.writestr(path + "/Info.plist", plistlib.dumps(metadata))
    with ZipFile(data) as archive:
        return read_targets(archive)


def entitlements(identifier):
    group, push = TARGETS[identifier]
    result = {"application-identifier": TEAM + "." + identifier,
              "com.apple.developer.team-identifier": TEAM,
              "com.apple.security.application-groups": [group],
              "get-task-allow": False}
    if push:
        result["aps-environment"] = "production"
    if identifier == PHONE:
        result["com.apple.developer.devicecheck.appattest-environment"] = "production"
    return result


class VerifyTests(unittest.TestCase):
    def test_all_four_targets(self):
        verify_info(archive_targets(), VERSION, BUILD)

    def test_missing_widget(self):
        for identifier in (PHONE_WIDGET, WATCH_WIDGET):
            with self.assertRaises(VerificationError):
                archive_targets(skip=identifier)

    def test_wrong_project_version_companion_or_extension(self):
        for identifier, key, value in (
            (WATCH_WIDGET, "GlanceFirebaseProjectId", "synthetic-staging"),
            (PHONE_WIDGET, "CFBundleVersion", "999"),
            (WATCH, "WKCompanionAppBundleIdentifier", "wrong"),
            (PHONE_WIDGET, "NSExtension", {}),
        ):
            def modify(candidate, metadata):
                if candidate == identifier:
                    metadata[key] = value
            with self.subTest(identifier=identifier, key=key), self.assertRaises(VerificationError):
                verify_info(archive_targets(modify=modify), VERSION, BUILD)

    def test_required_signed_entitlements(self):
        for identifier in TARGETS:
            verify_entitlements(entitlements(identifier), identifier, TEAM, signed=True)
        for key, value in (
            ("aps-environment", "development"),
            ("com.apple.security.application-groups", []),
            ("get-task-allow", True),
            ("application-identifier", TEAM + ".wrong"),
            ("com.apple.developer.team-identifier", "OTHERTEAM1"),
        ):
            candidate = entitlements(WATCH_WIDGET)
            candidate[key] = value
            with self.subTest(key=key), self.assertRaises(VerificationError):
                verify_entitlements(candidate, WATCH_WIDGET, TEAM, signed=True)

    def test_profile_expiry_and_distribution_type(self):
        profile = {"Entitlements": entitlements(PHONE_WIDGET), "TeamIdentifier": [TEAM],
                   "ExpirationDate": NOW + dt.timedelta(days=5)}
        verify_profile(profile, PHONE_WIDGET, TEAM, NOW)
        for mutation in (
            {"ExpirationDate": NOW},
            {"ProvisionedDevices": ["synthetic"]},
            {"ProvisionsAllDevices": True},
            {"TeamIdentifier": ["OTHERTEAM1"]},
        ):
            with self.assertRaises(VerificationError):
                verify_profile({**profile, **mutation}, PHONE_WIDGET, TEAM, NOW)

    def test_signing_certificate_must_belong_to_profile(self):
        profile = {"DeveloperCertificates": [b"authorized"]}
        verify_profile_certificate(profile, b"authorized", PHONE_WIDGET)
        for leaf in (b"different", b"", None):
            with self.assertRaises(VerificationError):
                verify_profile_certificate(profile, leaf, PHONE_WIDGET)
        with self.assertRaises(VerificationError):
            verify_profile_certificate({}, b"authorized", PHONE_WIDGET)

    def test_preflight_four_profiles_without_printing_material(self):
        with tempfile.TemporaryDirectory() as directory:
            for name in PROFILE_FILES.values():
                (Path(directory) / name).write_bytes(b"synthetic")
            def decode(_command, identifier, _description):
                return {"Entitlements": entitlements(identifier), "TeamIdentifier": [TEAM],
                        "ExpirationDate": dt.datetime.now(dt.timezone.utc) + dt.timedelta(days=5),
                        "DeveloperCertificates": [b"private-profile-marker"]}
            output = io.StringIO()
            with patch("verify_glucose_ipa.command_plist", side_effect=decode), contextlib.redirect_stdout(output):
                verify_local_profiles(Path(directory), TEAM)
            self.assertIn("All four profiles verified", output.getvalue())
            self.assertNotIn("private-profile-marker", output.getvalue())
            (Path(directory) / PROFILE_FILES[WATCH_WIDGET]).unlink()
            with patch("verify_glucose_ipa.command_plist", side_effect=decode), contextlib.redirect_stdout(output):
                with self.assertRaises(VerificationError):
                    verify_local_profiles(Path(directory), TEAM)


if __name__ == "__main__":
    unittest.main()
