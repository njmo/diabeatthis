#!/usr/bin/env python3
"""Verify the four DiabeatThis release targets and their actual signed entitlements.

Does not upload an IPA or print private signing material.
"""
import argparse
import datetime as dt
import plistlib
import re
import subprocess
import tempfile
from pathlib import Path
from zipfile import ZipFile

PHONE = "pl.diabeatthis.app"
WATCH = PHONE + ".watchkitapp"
PHONE_WIDGET = PHONE + ".glucosewidget"
WATCH_WIDGET = WATCH + ".glucosewidget"
PHONE_GROUP = "group.pl.diabeatthis.app.glucose-glance"
WATCH_GROUP = "group.pl.diabeatthis.app.watch.glucose-glance"
PROJECT = "diabeatthis-e634c"
PROFILE_FILES = {
    PHONE: "diabeatthis-ios.mobileprovision",
    WATCH: "diabeatthis-watch.mobileprovision",
    PHONE_WIDGET: "diabeatthis-ios-widget.mobileprovision",
    WATCH_WIDGET: "diabeatthis-watch-widget.mobileprovision",
}
TARGETS = {
    PHONE: (PHONE_GROUP, True),
    WATCH: (WATCH_GROUP, False),
    PHONE_WIDGET: (PHONE_GROUP, True),
    WATCH_WIDGET: (WATCH_GROUP, True),
}


class VerificationError(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise VerificationError(message)


def read_targets(archive):
    """Require exactly one correctly nested bundle for each expected target."""
    names = archive.namelist()
    require(len(names) == len(set(names)), "Duplicate IPA archive entries")
    root = [n for n in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
    require(len(root) == 1, "Expected exactly one iOS app")
    app = root[0].rsplit("/", 1)[0]
    watch = [n for n in names if re.fullmatch(re.escape(app) + r"/Watch/[^/]+\.app/Info\.plist", n)]
    require(len(watch) == 1, "Expected exactly one embedded watchOS app")
    watch_app = watch[0].rsplit("/", 1)[0]

    def widget_path(parent, identifier):
        candidates = [n for n in names if re.fullmatch(re.escape(parent) + r"/PlugIns/[^/]+\.appex/Info\.plist", n)]
        matches = [n for n in candidates if plistlib.loads(archive.read(n)).get("CFBundleIdentifier") == identifier]
        require(len(matches) == 1, f"Expected exactly one embedded {identifier}")
        return matches[0]

    paths = {
        PHONE: root[0],
        WATCH: watch[0],
        PHONE_WIDGET: widget_path(app, PHONE_WIDGET),
        WATCH_WIDGET: widget_path(watch_app, WATCH_WIDGET),
    }
    return {identifier: (path.rsplit("/", 1)[0], plistlib.loads(archive.read(path)))
            for identifier, path in paths.items()}


def verify_info(targets, version, build, project=PROJECT):
    require(set(targets) == set(TARGETS), "Missing release target")
    for identifier, (_, info) in targets.items():
        require(info.get("CFBundleIdentifier") == identifier, f"{identifier}: bundle ID mismatch")
        require((info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")) == (version, build),
                f"{identifier}: wrong version/build")
        require(info.get("GlanceFirebaseProjectId") == project, f"{identifier}: wrong Firebase project")
        if identifier in (PHONE_WIDGET, WATCH_WIDGET):
            require(info.get("NSExtension", {}).get("NSExtensionPointIdentifier") == "com.apple.widgetkit-extension",
                    f"{identifier}: not a WidgetKit extension")
    require(targets[WATCH][1].get("WKCompanionAppBundleIdentifier") == PHONE, "Wrong watch companion")
    require(targets[PHONE][1].get("ITSAppUsesNonExemptEncryption") is False, "Missing export compliance declaration")


def verify_entitlements(ent, identifier, team, *, signed):
    group, push = TARGETS[identifier]
    require(ent.get("application-identifier") == team + "." + identifier,
            f"{identifier}: application identifier mismatch")
    require(ent.get("com.apple.developer.team-identifier") == team,
            f"{identifier}: team identifier mismatch")
    require(group in ent.get("com.apple.security.application-groups", []),
            f"{identifier}: missing required App Group")
    require(not ent.get("get-task-allow", False), f"{identifier}: development entitlement in release")
    if push:
        require(ent.get("aps-environment") == "production", f"{identifier}: missing production push entitlement")
    if identifier == PHONE and signed:
        require(ent.get("com.apple.developer.devicecheck.appattest-environment") == "production",
                f"{identifier}: wrong signed App Attest entitlement")


def verify_profile(profile, identifier, team, now):
    verify_entitlements(profile.get("Entitlements", {}), identifier, team, signed=False)
    require(team in profile.get("TeamIdentifier", []), f"{identifier}: profile team mismatch")
    expiry = profile.get("ExpirationDate")
    if isinstance(expiry, dt.datetime) and expiry.tzinfo is None:
        expiry = expiry.replace(tzinfo=dt.timezone.utc)
    require(isinstance(expiry, dt.datetime) and expiry > now, f"{identifier}: expired or missing profile")
    require(not profile.get("ProvisionedDevices") and not profile.get("ProvisionsAllDevices", False),
            f"{identifier}: not an App Store profile")


def verify_profile_certificate(profile, leaf, identifier):
    require(isinstance(leaf, bytes) and bool(leaf) and leaf in profile.get("DeveloperCertificates", []),
            f"{identifier}: signing certificate is not authorized by embedded profile")


def command_plist(command, identifier, description):
    result = subprocess.run(command, capture_output=True, check=False)
    require(result.returncode == 0, f"{identifier}: {description} failed")
    try:
        return plistlib.loads(result.stdout)
    except (plistlib.InvalidFileException, ValueError) as error:
        raise VerificationError(f"{identifier}: invalid {description} plist") from error


def verify_signatures(ipa, targets, team):
    with tempfile.TemporaryDirectory(prefix="glucose-ipa-") as directory:
        # Xcode's own archive has platform bundle modes and symlinks. macOS
        # ditto preserves them for codesign verification.
        subprocess.run(["ditto", "-x", "-k", str(ipa), directory], check=True, capture_output=True)
        for identifier, (relative, _) in targets.items():
            path = Path(directory) / relative
            # Require a trusted Apple-issued signature for the specified team,
            # not merely a self-declared team entitlement.
            requirement = f'anchor apple generic and certificate leaf[subject.OU] = "{team}"'
            result = subprocess.run(["codesign", "--verify", "--strict", "-R=" + requirement, str(path)],
                                    capture_output=True)
            require(result.returncode == 0, f"{identifier}: invalid code signature or signing team")
            entitlements = command_plist(["codesign", "-d", "--entitlements", ":-", str(path)],
                                         identifier, "signed entitlements")
            verify_entitlements(entitlements, identifier, team, signed=True)
            profile = command_plist(["security", "cms", "-D", "-i", str(path / "embedded.mobileprovision")],
                                    identifier, "embedded profile")
            verify_profile(profile, identifier, team, dt.datetime.now(dt.timezone.utc))
            prefix = Path(directory) / (identifier + "-cert-")
            result = subprocess.run(["codesign", "-d", "--extract-certificates=" + str(prefix), str(path)],
                                    capture_output=True)
            require(result.returncode == 0, f"{identifier}: could not read signing certificate")
            verify_profile_certificate(profile, Path(str(prefix) + "0").read_bytes(), identifier)
            print(f"{identifier}: signature, profile certificate and App Group verified")


def verify_local_profiles(directory, expected_team=None):
    now = dt.datetime.now(dt.timezone.utc)
    team = expected_team
    common_certs = None
    for identifier, filename in PROFILE_FILES.items():
        path = directory / filename
        require(path.is_file(), f"Missing {filename}")
        profile = command_plist(["security", "cms", "-D", "-i", str(path)], identifier, "profile")
        if team is None:
            ids = profile.get("TeamIdentifier", [])
            require(len(ids) == 1 and re.fullmatch(r"[A-Z0-9]{10}", ids[0]), "Invalid team identifier")
            team = ids[0]
        verify_profile(profile, identifier, team, now)
        certificates = {cert for cert in profile.get("DeveloperCertificates", []) if isinstance(cert, bytes) and cert}
        require(certificates, f"{filename}: no signing certificates")
        common_certs = certificates if common_certs is None else common_certs & certificates
        print(f"{filename}: correct App ID, team, App Group and distribution profile")
    require(common_certs, "The four profiles do not authorize a common distribution certificate")
    print("All four profiles verified; no profile contents were printed.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path, nargs="?")
    parser.add_argument("--profiles-dir", type=Path, help="Preflight four downloaded App Store profiles without an IPA")
    parser.add_argument("--team")
    parser.add_argument("--version")
    parser.add_argument("--build")
    args = parser.parse_args()
    if (args.ipa is None) == (args.profiles_dir is None):
        parser.error("Choose an IPA or --profiles-dir")
    try:
        if args.team is not None:
            require(re.fullmatch(r"[A-Z0-9]{10}", args.team), "Invalid team identifier")
        if args.profiles_dir is not None:
            verify_local_profiles(args.profiles_dir, args.team)
            return
        require(args.team and args.version and args.build, "IPA mode requires team, version and build")
        with ZipFile(args.ipa) as archive:
            targets = read_targets(archive)
        verify_info(targets, args.version, args.build)
        verify_signatures(args.ipa, targets, args.team)
    except (VerificationError, OSError, subprocess.SubprocessError, plistlib.InvalidFileException) as error:
        raise SystemExit(f"Signing verification failed: {error}") from None
    print(f"Verified signed IPA version {args.version} ({args.build}) and all four targets")


if __name__ == "__main__":
    main()
