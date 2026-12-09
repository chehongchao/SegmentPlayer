#!/usr/bin/env python3
"""Build and export SegmentPlayer for registered iOS devices on a macOS CI runner."""

import base64
import binascii
import datetime as dt
import hashlib
import os
from pathlib import Path
import plistlib
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import uuid

from build_vlckit import BuildError as VLCBuildError, verify_decoder_binary, verify_subtitle_position_binary

DEFAULT_BUNDLE_ID = "org.segmentplayer.ios"
ROOT = Path(__file__).resolve().parents[1]
CLOUD_SERVICES = "com.apple.developer.icloud-services"
CLOUD_IDS = "com.apple.developer.icloud-container-identifiers"
UBIQUITY_IDS = "com.apple.developer.ubiquity-container-identifiers"


class SigningError(RuntimeError):
    pass


def require(condition, message):
    if not condition:
        raise SigningError(message)


def secret_bytes(name):
    value = os.environ.pop(name, "")
    try:
        result = base64.b64decode("".join(value.split()), validate=True)
    except (binascii.Error, ValueError):
        raise SigningError(f"{name} is not valid Base64.") from None
    require(result, f"{name} is missing or empty.")
    return result


def run(label, *args, capture=False, log=None, cwd=ROOT):
    """Do not echo command arguments (security import receives the password)."""
    command = list(map(str, args))
    if log is not None:
        with Path(log).open("w", encoding="utf-8") as out:
            with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                  text=True, errors="replace", cwd=cwd) as proc:
                for line in proc.stdout:
                    out.write(line)
                    print(line, end="", flush=True)
                status = proc.wait()
        require(status == 0, f"{label} failed (exit {status}); see {Path(log).name}.")
        return None
    proc = subprocess.run(command, cwd=cwd, stdout=subprocess.PIPE if capture else None,
                          check=False)
    require(proc.returncode == 0, f"{label} failed (exit {proc.returncode}).")
    return proc.stdout


def profile_allows(pattern, value):
    return pattern == value or (pattern.endswith("*") and "*" not in pattern[:-1]
                                and value.startswith(pattern[:-1]))


def resolve_bundle_id(pattern, default_bundle_id):
    """An explicit profile supplies the app ID; a wildcard must authorize the app default."""
    _, separator, authorized = pattern.partition(".")
    require(bool(separator and authorized), "Provisioning profile has no authorized Bundle ID.")
    bundle_id = default_bundle_id if "*" in authorized else authorized
    require(isinstance(bundle_id, str) and re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*", bundle_id),
            "Provisioning profile has an invalid Bundle ID.")
    require(profile_allows(authorized, bundle_id),
            f"Provisioning profile does not authorize Bundle ID {bundle_id}.")
    return bundle_id


def cloud_config(entitlements, bundle_id, explicit_app_id):
    """Use only a concrete container authorized for Documents by both entitlement lists.

    Do not invent/register containers or enable CloudKit. Wildcard App IDs, wildcard-only
    container lists and ambiguous unrelated containers cannot establish this capability.
    """
    def strings(key):
        values = entitlements.get(key, [])
        return [v for v in values if isinstance(v, str)] if isinstance(values, list) else []

    if not explicit_app_id or "CloudDocuments" not in strings(CLOUD_SERVICES):
        return {}
    cloud, ubiquity = strings(CLOUD_IDS), strings(UBIQUITY_IDS)
    candidates = {v for v in cloud + ubiquity
                  if re.fullmatch(r"iCloud\.[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*", v)
                  and any(profile_allows(p, v) for p in cloud)
                  and any(profile_allows(p, v) for p in ubiquity)}
    preferred = f"iCloud.{bundle_id}"
    if preferred in candidates:
        container = preferred
    elif len(candidates) == 1:
        container = next(iter(candidates))
    else:
        return {}
    return {CLOUD_SERVICES: ["CloudDocuments"], CLOUD_IDS: [container], UBIQUITY_IDS: [container]}


def cloud_container(config):
    return config["cloud_entitlements"].get(UBIQUITY_IDS, [""])[0]


def verify_cloud_signing(info, signed, config):
    expected = config["cloud_entitlements"]
    require(info.get("SegmentPlayerCloudContainer", "") == cloud_container(config),
            "Exported IPA iCloud container setting is incorrect.")
    for key in (CLOUD_SERVICES, CLOUD_IDS, UBIQUITY_IDS):
        actual = signed.get(key, [])
        require(isinstance(actual, list) and all(isinstance(x, str) for x in actual)
                and set(actual) == set(expected.get(key, [])),
                f"Signed iCloud entitlement does not match authorized configuration: {key}")


def profile_config(profile, default_bundle_id=DEFAULT_BUNDLE_ID, now=None):
    """Read only the fields needed for manual Xcode signing; do not log device IDs."""
    now = now or dt.datetime.now(dt.timezone.utc)
    expires = profile.get("ExpirationDate")
    require(isinstance(expires, dt.datetime), "Provisioning profile has no expiration date.")
    expires = expires.replace(tzinfo=expires.tzinfo or dt.timezone.utc)
    require(expires > now, "Provisioning profile has expired.")
    require("iOS" in profile.get("Platform", []), "Provisioning profile is not for iOS.")
    require(bool(profile.get("ProvisionedDevices")) and not profile.get("ProvisionsAllDevices"),
            "A registered-device (Ad Hoc or Development) profile is required.")
    ent = profile.get("Entitlements", {})
    teams = profile.get("TeamIdentifier", [])
    team = ent.get("com.apple.developer.team-identifier")
    require(isinstance(team, str) and re.fullmatch(r"[A-Z0-9]{10}", team) and team in teams,
            "Cannot determine the profile's signing team.")
    pattern = ent.get("application-identifier", "")
    require(isinstance(pattern, str), "Provisioning profile has an invalid application identifier.")
    prefix = pattern.partition(".")[0]
    require(bool(prefix) and prefix in profile.get("ApplicationIdentifierPrefix", []),
            "Provisioning profile has an invalid App ID prefix.")
    bundle_id = resolve_bundle_id(pattern, default_bundle_id)
    app_id = f"{prefix}.{bundle_id}"
    debugging = ent.get("get-task-allow")
    require(isinstance(debugging, bool), "Provisioning profile has no valid get-task-allow value.")
    profile_uuid = profile.get("UUID", "")
    try:
        uuid.UUID(profile_uuid)
    except (ValueError, TypeError, AttributeError):
        raise SigningError("Provisioning profile has no valid UUID.") from None
    require(re.fullmatch(r"[0-9A-Fa-f-]{36}", profile_uuid), "Invalid provisioning profile UUID.")
    certs = profile.get("DeveloperCertificates", [])
    require(bool(certs), "Provisioning profile contains no signing certificates.")
    return {"team": team, "uuid": profile_uuid, "bundle_id": bundle_id, "app_id": app_id, "debugging": debugging,
            "method": "debugging" if debugging else "release-testing",
            "cloud_entitlements": cloud_config(ent, bundle_id, "*" not in pattern),
            "certificate_hashes": {hashlib.sha1(cert).hexdigest().upper() for cert in certs}}


def select_identity(config, identities):
    """Match a valid installed private-key identity to the profile's allowed certificates."""
    matches = re.findall(r'^\s*\d+\)\s+([0-9A-Fa-f]{40})\s+"([^"\r\n]+)"',
                         identities, re.MULTILINE)
    available = [(fingerprint.upper(), name) for fingerprint, name in matches
                 if fingerprint.upper() in config["certificate_hashes"]]
    require(bool(available), "P12 has no valid private-key signing identity matching the provisioning profile.")
    return available[0]


def export_options(config, identity):
    return {"method": config["method"], "destination": "export", "signingStyle": "manual",
            "teamID": config["team"], "signingCertificate": identity,
            "provisioningProfiles": {config["bundle_id"]: config["uuid"]},
            "manageAppVersionAndBuildNumber": False, "stripSwiftSymbols": True}


def archive_signing_settings(config, identity_name, entitlements_path=None):
    require(not config["cloud_entitlements"] or entitlements_path is not None,
            "iCloud authorization requires an app entitlements file.")
    return [f"SEGMENT_SIGNING_BUNDLE_ID={config['bundle_id']}",
            f"SEGMENT_SIGNING_TEAM={config['team']}",
            f"SEGMENT_SIGNING_IDENTITY={identity_name}",
            f"SEGMENT_SIGNING_PROFILE={config['uuid']}",
            f"SEGMENT_CLOUD_CONTAINER={cloud_container(config)}",
            f"SEGMENT_CLOUD_ENTITLEMENTS={entitlements_path or ''}"]


def decode_profile(path):
    return plistlib.loads(run("Decode provisioning profile", "security", "cms", "-D", "-i", path,
                              capture=True))


def verify_app(app, config, identity, version, work):
    info = plistlib.loads((app / "Info.plist").read_bytes())
    require(info.get("CFBundleIdentifier") == config["bundle_id"], "Exported IPA Bundle ID is incorrect.")
    require(info.get("CFBundleShortVersionString") == version, "Exported IPA version is incorrect.")
    profile = decode_profile(app / "embedded.mobileprovision")
    require(profile.get("UUID", "").lower() == config["uuid"].lower(),
            "Exported IPA contains an unexpected provisioning profile.")
    frameworks = app / "Frameworks"
    binaries = [app / "SegmentPlayer", frameworks / "MobileVLCKit.framework/MobileVLCKit",
                frameworks / "AMSMB2.framework/AMSMB2"]
    for binary in binaries:
        require(binary.is_file(), f"Missing runtime binary: {binary.name}")
        run("Check ARM64", "/usr/bin/lipo", binary, "-verify_arch", "arm64")
        deps = run("Check runtime dependencies", "/usr/bin/otool", "-L", binary, capture=True).decode()
        print(deps, end="", flush=True)
        for dep in re.findall(r'^\s+@rpath/(\S+)', deps, re.MULTILINE):
            # Swift runtime libraries can be supplied by iOS itself.
            require(dep.startswith("libswift") or (frameworks / dep).is_file(),
                    f"Missing runtime dependency: {dep}")
    try:
        verify_decoder_binary(frameworks / "MobileVLCKit.framework/MobileVLCKit")
        verify_subtitle_position_binary(frameworks / "MobileVLCKit.framework/MobileVLCKit")
    except VLCBuildError as exc:
        raise SigningError(str(exc)) from exc
    run("Verify app and nested signatures", "codesign", "--verify", "--deep", "--strict", app)
    for framework in frameworks.glob("*.framework"):
        run("Verify framework signature", "codesign", "--verify", "--strict", framework)
    signed = plistlib.loads(run("Read signed entitlements", "codesign", "--display", "--entitlements", "-",
                                "--xml", app, capture=True))
    require(signed.get("application-identifier") == config["app_id"], "Signed application identifier is incorrect.")
    require(signed.get("com.apple.developer.team-identifier") == config["team"], "Signed team identifier is incorrect.")
    require(signed.get("get-task-allow", False) == config["debugging"], "Signed profile type is incorrect.")
    verify_cloud_signing(info, signed, config)
    verify_signer(app, identity, work)


def verify_signer(app, identity, work):
    # The optional prefix must not be passed as a separate positional argument.
    # Use codesign's documented default: codesign0 (leaf certificate) in cwd.
    run("Extract public signer certificate", "codesign", "--display", "--extract-certificates",
        app.resolve(), cwd=work)
    signer = work / "codesign0"
    require(signer.is_file(), "codesign did not extract the leaf signing certificate.")
    require(hashlib.sha1(signer.read_bytes()).hexdigest().upper() == identity,
            "Exported IPA was not signed by the selected certificate.")


def build():
    require(sys.platform == "darwin", "This build script requires a macOS Xcode runner.")
    version = os.environ.get("VERSION", "")
    require(re.fullmatch(r"\d+\.\d+\.\d+", version), "VERSION must be set by the workflow.")
    runner = Path(os.environ["RUNNER_TEMP"])
    # Read the secrets once and remove them from the environment inherited by Xcode and its scripts.
    cert_data = secret_bytes("BUILD_CERTIFICATE_BASE64")
    profile_data = secret_bytes("BUILD_PROVISION_PROFILE_BASE64")
    password = os.environ.pop("P12_PASSWORD", "")  # Empty is valid for some P12 files.
    with tempfile.TemporaryDirectory(prefix="segment-signing-", dir=runner) as temp:
        work = Path(temp)
        keychain = work / "signing.keychain-db"
        keychain_password = uuid.uuid4().hex + uuid.uuid4().hex
        installed_profile = None
        previous_keychains = None
        try:
            cert = work / "certificate.p12"
            profile_path = work / "profile.mobileprovision"
            cert.write_bytes(cert_data)
            profile_path.write_bytes(profile_data)
            del cert_data, profile_data
            config = profile_config(decode_profile(profile_path))
            print(f"Provisioning profile is compatible; Bundle ID: {config['bundle_id']}; "
                  f"Xcode export method: {config['method']}.", flush=True)
            cloud_entitlements = None
            if config["cloud_entitlements"]:
                cloud_entitlements = work / "SegmentPlayer.entitlements"
                cloud_entitlements.write_bytes(plistlib.dumps(config["cloud_entitlements"]))
                print("iCloud Documents authorized; enabling automatic backups.", flush=True)
            else:
                print("No unambiguous authorized iCloud Documents container; manual backup remains available.", flush=True)
            previous_keychains = shlex.split(run("Read keychain search list", "security", "list-keychains", "-d", "user", capture=True).decode())
            run("Create temporary keychain", "security", "create-keychain", "-p", keychain_password, keychain)
            run("Set keychain lifetime", "security", "set-keychain-settings", "-lut", "21600", keychain)
            run("Unlock keychain", "security", "unlock-keychain", "-p", keychain_password, keychain)
            run("Import P12 certificate and private key", "security", "import", cert, "-P", password,
                "-A", "-t", "cert", "-f", "pkcs12", "-k", keychain)
            cert.unlink()
            del password
            run("Allow Xcode key access", "security", "set-key-partition-list", "-S", "apple-tool:,apple:",
                "-s", "-k", keychain_password, keychain, capture=True)
            run("Set temporary keychain search list", "security", "list-keychains", "-d", "user", "-s", keychain, *previous_keychains)
            identities = run("Find valid signing identities", "security", "find-identity", "-v", "-p", "codesigning",
                             keychain, capture=True).decode()
            identity, identity_name = select_identity(config, identities)
            profiles = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"
            profiles.mkdir(parents=True, exist_ok=True)
            destination = profiles / f"{config['uuid']}.mobileprovision"
            require(not destination.exists(), "A profile with the same UUID is already installed on this runner.")
            installed_profile = destination
            shutil.copyfile(profile_path, installed_profile)
            options = work / "ExportOptions.plist"
            options.write_bytes(plistlib.dumps(export_options(config, identity)))
            archive = work / "SegmentPlayer.xcarchive"
            export = work / "export"
            print("Archive SegmentPlayer with manual signing…", flush=True)
            run("Xcode archive", "xcodebuild", "-workspace", "SegmentPlayer.xcworkspace", "-scheme", "SegmentPlayer",
                "-configuration", "Release", "-sdk", "iphoneos", "-destination", "generic/platform=iOS",
                "-clonedSourcePackagesDirPath", runner / "SegmentPackages", "-derivedDataPath", runner / "SegmentBuild",
                "-archivePath", archive, "ENABLE_USER_SCRIPT_SANDBOXING=NO", "COMPILER_INDEX_STORE_ENABLE=NO",
                "ONLY_ACTIVE_ARCH=NO", *archive_signing_settings(config, identity_name, cloud_entitlements),
                "archive", log=runner / "xcodebuild.log")
            require((archive / "Products/Applications/SegmentPlayer.app/Frameworks/AMSMB2.framework/AMSMB2").is_file(),
                    "AMSMB2 was not embedded by the Xcode Embed Frameworks phase.")
            run("Xcode export", "xcodebuild", "-exportArchive", "-archivePath", archive,
                "-exportPath", export, "-exportOptionsPlist", options, log=runner / "export.log")
            ipas = list(export.glob("*.ipa"))
            require(len(ipas) == 1, "Xcode did not export exactly one IPA.")
            ipa = ipas[0]
            run("Check IPA ZIP integrity", "unzip", "-tq", ipa)
            unpack = work / "verified"
            run("Extract exported IPA", "ditto", "-x", "-k", ipa, unpack)
            verify_app(unpack / "Payload/SegmentPlayer.app", config, identity, version, work)
            dist = ROOT / "dist"
            dist.mkdir(exist_ok=True)
            output = dist / f"SegmentPlayer-{version}-signed.ipa"
            shutil.copyfile(ipa, output)
            print(f"Verified signed IPA: {output.name}", flush=True)
        finally:
            # Only touch files and keychains created by this invocation.
            if installed_profile is not None:
                installed_profile.unlink(missing_ok=True)
            if previous_keychains is not None:
                subprocess.run(["security", "list-keychains", "-d", "user", "-s", *previous_keychains], check=False)
            if keychain.exists():
                subprocess.run(["security", "delete-keychain", str(keychain)], check=False)


if __name__ == "__main__":
    try:
        build()
    except (SigningError, OSError, ValueError, KeyError, plistlib.InvalidFileException) as exc:
        sys.exit(f"Signing/build failed: {exc}")
