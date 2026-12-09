#!/usr/bin/env python3
"""Package verified native VLC archives as the single local MobileVLCKit pod.

Native compilation and Xcode packaging have independent cache identities.
Use `prepare` and `package` in CI, or no arguments for a complete local build.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

import vlc_core as core
from vlc_core import (BuildError, CODEC_SYMBOLS, MIN_IOS, ROOT, require, run, sha256,
                      verify_decoder_binary, verify_subtitle_position_binary)

VENDOR = ROOT / "Vendor/MobileVLCKit"
FRAMEWORK = "MobileVLCKit.xcframework"
MANIFEST = "build-manifest.json"

def device_binary(bundle: Path) -> Path:
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    matches = [lib for lib in info["AvailableLibraries"]
               if lib["SupportedPlatform"] == "ios"
               and not lib.get("SupportedPlatformVariant")
               and "arm64" in lib["SupportedArchitectures"]]
    require(len(matches) == 1, "Expected exactly one arm64 iOS device slice.")
    library = matches[0]
    folder = bundle / library["LibraryIdentifier"] / library["LibraryPath"]
    require(folder.name == "MobileVLCKit.framework", f"Unexpected framework: {folder}")
    return folder / "MobileVLCKit"


def verify_arm64(binary: Path):
    # Apple's lipo consumes every argument after -verify_arch as an
    # architecture name. The input path MUST come before that option.
    run("xcrun", "lipo", binary, "-verify_arch", "arm64")


def verify_native(prefix: Path):
    archives = core.native_libraries(prefix)
    for archive in archives:
        # Some optional contrib archives contain no objects. Require arm64
        # for all core/plugin libraries and the actual FFmpeg decoder.
        if archive.parent != prefix / core.CONTRIB_DIR or archive.name == "libavcodec.a":
            verify_arm64(archive)
    avcodec = prefix / core.CONTRIB_DIR / "libavcodec.a"
    core.verify_codec_symbols(run("xcrun", "nm", "-U", avcodec, capture=True))
    verify_subtitle_position_binary(prefix / "lib/libvlccore.a")
    print("VLC native architecture, decoder and subtitle checks passed.", flush=True)


def verify_framework(bundle: Path) -> dict[str, str]:
    binary = device_binary(bundle)
    require((binary.parent / "Headers/MobileVLCKit.h").is_file() and
            (binary.parent / "Modules/module.modulemap").is_file(),
            "Framework lacks public headers or module map.")
    verify_decoder_binary(binary)
    verify_subtitle_position_binary(binary)
    verify_arm64(binary)
    # The app's existing signing path expects an embedded dynamic framework.
    header = run("xcrun", "otool", "-hv", binary, capture=True)
    require(re.search(r"\bDYLIB\b", header), f"Not a dynamic framework: {binary}")
    return {"device": sha256(binary)}


def build_identity(native: dict) -> dict:
    return {"native": native, "packaging": sha256(Path(__file__)),
            "podspec": sha256(VENDOR / "MobileVLCKit.podspec")}


def validate_cached(identity: dict) -> bool:
    try:
        manifest = json.loads((VENDOR / MANIFEST).read_text())
        if manifest["identity"] != identity or not (VENDOR / "COPYING").is_file():
            return False
        if manifest["components"] != list(CODEC_SYMBOLS):
            return False
        return manifest["binaries"] == verify_framework(VENDOR / FRAMEWORK)
    except (OSError, ValueError, KeyError, TypeError, BuildError, subprocess.CalledProcessError, plistlib.InvalidFileException):
        return False


def plugin_entry(output: str, archive: Path) -> str:
    # Apple nm -gUj emits only defined external symbol names, one per line
    # (plus archive/member labels). Never turn an absent symbol into invalid C.
    names = {line.strip()[1:] for line in output.splitlines()
             if re.fullmatch(r"_vlc_entry__[A-Za-z0-9_]+", line.strip())}
    require(len(names) == 1, f"Expected one static module entry in {archive.name}: {sorted(names)}")
    return next(iter(names))


def preflight_native_tools():
    """Exercise the actual Apple tools on a tiny iOS arm64 archive first.

    Unit-test mocks cannot detect changes in lipo/nm command syntax. Run this
    before an expensive native build, and share the production check helpers.
    """
    with tempfile.TemporaryDirectory(prefix="segment-vlc-tools-") as folder:
        directory = Path(folder)
        source = directory / "probe.c"
        obj = directory / "probe.o"
        archive = directory / "libprobe.a"
        source.write_text(
            "int ff_truehd_decoder = 1;\n"
            "int ff_mlp_decoder = 1;\n"
            "int ff_mlp_parser = 1;\n"
            "int vlc_entry__segment_preflight(void) { return 0; }\n"
        )
        run("xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios" + MIN_IOS,
            "-c", source, "-o", obj)
        run("xcrun", "--sdk", "iphoneos", "ar", "rcs", archive, obj)
        verify_arm64(archive)
        core.verify_codec_symbols(run("xcrun", "nm", "-U", archive, capture=True))
        entry = plugin_entry(run("xcrun", "nm", "-gUj", "-arch", "arm64", archive, capture=True), archive)
        require(entry == "vlc_entry__segment_preflight", "Apple nm preflight returned the wrong symbol.")
    print("Apple arm64 archive tool preflight passed.", flush=True)


def generate_plugin_files(kit: Path) -> list[Path]:
    prefix = kit / core.INSTALL_REL
    archives = core.native_libraries(prefix)
    entries = [plugin_entry(run("xcrun", "nm", "-gUj", "-arch", "arm64", archive, capture=True), archive)
               for archive in archives if archive.parent == prefix / core.PLUGIN_DIR]
    require(len(entries) == len(set(entries)), "Duplicate VLC static plugin entry symbol.")
    folder = kit / "Resources/MobileVLCKit"
    folder.mkdir(parents=True, exist_ok=True)
    # These are the same device-only declarations and module array expected
    # by VLCLibrary.m. No ARMv7 NEON or simulator slice is built by this project.
    header = "// Generated by SegmentPlayer (arm64 iOS).\n\n"
    header += "\n".join(f"int {entry}(int (*)(void *, void *, int, ...), void *);" for entry in entries)
    header += "\n\nconst void *vlc_static_modules[] = {\n"
    header += "".join(f"    {entry},\n" for entry in entries) + "    NULL\n};\n"
    # Xcode expands PROJECT_DIR, then tokenizes quoted paths (including spaces).
    flags = " ".join('"$(PROJECT_DIR)/' + file.relative_to(kit).as_posix() + '"' for file in archives)
    config = "// Generated by SegmentPlayer (arm64 iOS).\n"
    config += f"VLC_PLUGINS_DEVICE_LDFLAGS = {flags}\nVLC_PLUGINS_SIMULATOR_LDFLAGS =\n"
    (folder / "vlc-plugins-iPhone.h").write_text(header)
    (folder / "vlc-plugins-iPhone.xcconfig").write_text(config)
    verify_plugin_files(kit, archives, entries)
    print(f"Generated and checked {len(entries)} static module entries and {len(archives)} archive paths.", flush=True)
    return archives


def verify_plugin_files(kit: Path, archives: list[Path], entries: list[str]):
    folder = kit / "Resources/MobileVLCKit"
    config = (folder / "vlc-plugins-iPhone.xcconfig").read_text()
    header = (folder / "vlc-plugins-iPhone.h").read_text()
    require("\\n" not in config and "\\n" not in header, "Literal newline escape in generated VLC files.")
    lines = [line for line in config.splitlines() if not line.startswith("//")]
    require(len(lines) == 2 and lines[0].startswith("VLC_PLUGINS_DEVICE_LDFLAGS = ")
            and lines[1] == "VLC_PLUGINS_SIMULATOR_LDFLAGS =", "Malformed VLC link settings.")
    flags = shlex.split(lines[0].split("=", 1)[1])
    expected = ["$(PROJECT_DIR)/" + file.relative_to(kit).as_posix() for file in archives]
    require(flags == expected and len(flags) == len(set(flags)), "Invalid or duplicate VLC archive link paths.")
    require(all(file.is_file() for file in archives), "Generated VLC link list references missing archives.")
    declarations = re.findall(r"(?m)^int (vlc_entry__\w+)\(", header)
    registered = re.findall(r"(?m)^    (vlc_entry__\w+),$", header)
    require(declarations == entries == registered, "Static module declarations and registration array disagree.")


def xcode_environment() -> dict[str, str]:
    env = os.environ.copy()
    for key in ("CC", "CFLAGS", "CPPFLAGS", "CXX", "CXXFLAGS", "CXXCPPFLAGS", "OBJC", "OBJCXX",
                "OBJCFLAGS", "LD", "LDFLAGS", "STRIP", "PKG_CONFIG_PATH", "PKG_CONFIG_LIBDIR",
                "SDKROOT", "XCODE_XCCONFIG_FILE"):
        env.pop(key, None)
    return env


def preflight_xcode(kit: Path, archives: list[Path], env: dict[str, str], settings: list[str]):
    # Confirm the generated header is valid C for the iOS target and that
    # Xcode resolves the exact archive list on the StaticLibVLC target.
    run("xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios" + MIN_IOS,
        "-fsyntax-only", "-x", "c", "-include", "stddef.h",
        kit / "Resources/MobileVLCKit/vlc-plugins-iPhone.h", cwd=kit, env=env)
    output = run("xcodebuild", "-project", "MobileVLCKit.xcodeproj", "-target", "StaticLibVLC",
                 "-sdk", "iphoneos", "-configuration", "Release", *settings,
                 "-showBuildSettings", "-json", cwd=kit, env=env, capture=True)
    verify_xcode_link_settings(output, kit, archives)


def verify_xcode_link_settings(output: str, kit: Path, archives: list[Path]):
    targets = json.loads(output)
    selected = [item["buildSettings"] for item in targets if item.get("target") == "StaticLibVLC"]
    require(len(selected) == 1, "Xcode did not resolve the StaticLibVLC target settings.")
    settings = selected[0]
    flags = settings.get("OTHER_LIBTOOLFLAGS", "")
    if isinstance(flags, str):
        flags = shlex.split(flags)
    require(isinstance(flags, list), "Unexpected Xcode OTHER_LIBTOOLFLAGS format.")
    # Xcode usually emits absolute paths, but a displayed PROJECT_DIR
    # variable is also resolvable from the same target's settings.
    resolved = []
    for flag in flags:
        flag = flag.replace("$(PROJECT_DIR)", settings.get("PROJECT_DIR", str(kit)))
        resolved.append(Path(flag).resolve())
    require(resolved == [archive.resolve() for archive in archives],
            "Xcode StaticLibVLC link flags do not match the verified archive list.")
    print("Xcode StaticLibVLC link settings verified before archive.", flush=True)


def archive_framework(kit: Path, archives: list[Path]) -> Path:
    output = kit / "build"
    output.mkdir(exist_ok=True)
    archive = output / "MobileVLCKit-iphoneos.xcarchive"
    settings = ["ARCHS=arm64", "ONLY_ACTIVE_ARCH=NO", f"IPHONEOS_DEPLOYMENT_TARGET={MIN_IOS}",
                "BITCODE_GENERATION_MODE=none", "ENABLE_BITCODE=NO", "SKIP_INSTALL=NO",
                "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO"]
    env = xcode_environment()
    preflight_xcode(kit, archives, env, settings)
    run("xcodebuild", "archive", "-project", "MobileVLCKit.xcodeproj", "-sdk", "iphoneos",
        "-configuration", "Release", "-scheme", "MobileVLCKit", "-destination", "generic/platform=iOS",
        "-archivePath", archive, *settings, cwd=kit, env=env)
    framework = archive / "Products/Library/Frameworks/MobileVLCKit.framework"
    require((framework / "MobileVLCKit").is_file(), f"Xcode archive lacks framework: {framework}")
    require((framework / "Headers/MobileVLCKit.h").is_file() and
            (framework / "Modules/module.modulemap").is_file(), "Archived framework lacks public headers or module map.")
    bundle = output / FRAMEWORK
    args = ["xcodebuild", "-create-xcframework", "-framework", framework]
    dsym = archive / "dSYMs/MobileVLCKit.framework.dSYM"
    if (dsym / "Contents/Resources/DWARF/MobileVLCKit").is_file():
        args += ["-debug-symbols", dsym]
    run(*args, "-output", bundle, cwd=kit, env=env)
    return bundle


def prepare():
    native = core.native_identity()
    if validate_cached(build_identity(native)):
        print("Using validated TrueHD-enabled MobileVLCKit framework cache.", flush=True)
        return
    preflight_native_tools()
    core.prepare_native(native)


def package():
    native = core.native_identity()
    identity = build_identity(native)
    if validate_cached(identity):
        print("Using validated TrueHD-enabled MobileVLCKit framework cache.", flush=True)
        return
    require(core.validate_native(native), "Native VLC cache unavailable; run prepare first.")
    # CI has already saved the content-checked checkpoint. If a diagnostic
    # command or framework packaging fails, the next run can reuse it.
    verify_native(core.NATIVE_CACHE / "arm64")
    # A fresh pinned source checkout provides all headers and the upstream
    # Xcode project; the compiled archive cache does not need build-host tools.
    work = ROOT / "build/vlckit-package"
    if work.exists():
        shutil.rmtree(work)
    work.mkdir(parents=True)
    kit, _ = core.clone_sources(work)
    prefix = kit / core.INSTALL_REL
    prefix.parent.mkdir(parents=True, exist_ok=True)
    prefix.symlink_to(core.NATIVE_CACHE / "arm64", target_is_directory=True)
    archives = generate_plugin_files(kit)
    bundle = archive_framework(kit, archives)
    hashes = verify_framework(bundle)
    manifest = {"identity": identity, "components": list(CODEC_SYMBOLS), "binaries": hashes}
    VENDOR.mkdir(parents=True, exist_ok=True)
    (VENDOR / MANIFEST).unlink(missing_ok=True)
    if (VENDOR / FRAMEWORK).exists():
        shutil.rmtree(VENDOR / FRAMEWORK)
    shutil.copytree(bundle, VENDOR / FRAMEWORK, symlinks=True)
    shutil.copyfile(kit / "COPYING", VENDOR / "COPYING")
    (VENDOR / MANIFEST).write_text(json.dumps(manifest, indent=2) + "\n")
    require(validate_cached(identity), "Generated local framework failed final validation.")
    print("TrueHD-enabled MobileVLCKit ready for CocoaPods.", flush=True)


if __name__ == "__main__":
    try:
        require(sys.platform == "darwin", "MobileVLCKit must be built on macOS with Xcode.")
        stage = sys.argv[1:] or ["all"]
        require(stage in (["all"], ["prepare"], ["package"]), "Usage: build_vlckit.py [prepare|package]")
        if stage[0] in ("all", "prepare"):
            prepare()
        if stage[0] in ("all", "package"):
            package()
    except (BuildError, OSError, subprocess.CalledProcessError, ValueError, KeyError) as exc:
        sys.exit(f"MobileVLCKit build failed: {exc}")
