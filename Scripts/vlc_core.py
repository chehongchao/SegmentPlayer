#!/usr/bin/env python3
"""Compile the pinned arm64 iOS VLC core and cache its verified static libraries."""
from __future__ import annotations

import hashlib
import json
import mmap
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
VLCKIT_COMMIT = "a213fd113c5c014556b40765966e77d439f0ddf9"
# TESTEDHASH in the pinned VLCKit buildMobileVLCKit.sh (3.7.5).
VLC_COMMIT = "6de05adcbaf2e8b85fe86aad4169393098628119"
MIN_IOS = "17.0"
MLP_OPTIONS = ("decoder=mlp", "demuxer=mlp", "parser=mlp")
CODEC_SYMBOLS = ("ff_truehd_decoder", "ff_mlp_decoder", "ff_mlp_parser")
# FFmpeg mlpdec.c (the implementation shared by MLP and TrueHD).
DECODER_MARKER = b"MLP only supports up to 2 substreams"


class BuildError(RuntimeError):
    pass


def require(condition, message):
    if not condition:
        raise BuildError(message)


def run(*args, cwd=None, env=None, capture=False):
    command = list(map(str, args))
    print("+", " ".join(command), flush=True)
    proc = subprocess.run(command, cwd=cwd, env=env, check=True,
                          stdout=subprocess.PIPE if capture else None)
    return proc.stdout.decode("utf-8", errors="replace").strip() if capture else None


def patch_ffmpeg_rules(text: str) -> str:
    """Undo the three explicit MLP exclusions in upstream patch 0003.

    Modify the final rules.mak after *all* upstream patches are applied,
    not the patch file (which would invalidate later patch contexts).
    """
    for option in MLP_OPTIONS:
        disabled = "--disable-" + option
        enabled = "--enable-" + option
        # Exact token match, not a substring of a future similarly named codec.
        pattern = rf"(?<!\S){re.escape(disabled)}(?=\s|$)"
        text, count = re.subn(pattern, enabled, text)
        require(count == 1, f"Expected one upstream {disabled}; found {count}.")
    text = text.replace("--enable-decoder=mlp", "--enable-decoder=mlp --enable-decoder=truehd", 1)
    require(not re.search(r"(?<!\S)--disable-decoder=truehd(?=\s|$)", text),
            "Unexpected explicit TrueHD exclusion in FFmpeg rules.")
    return text


def patch_build_script(text: str) -> str:
    require(f'TESTEDHASH="{VLC_COMMIT[:8]}"' in text, "Pinned VLCKit/VLC revision mismatch.")
    # Xcode's current SDKs no longer accept the original iOS 9 target.
    require(text.count("SDK_MIN=9.0") == 1, "Unexpected upstream deployment target.")
    text = text.replace("SDK_MIN=9.0", f"SDK_MIN={MIN_IOS}", 1)
    # The upstream -a aarch64 option builds device and simulator contribs,
    # but its packaging condition archives only the device. Skip the unused
    # simulator build: SegmentPlayer is installed on physical iOS devices.
    pattern = r"(?m)^(\s*a\)\s*\n\s*BUILD_DEVICE=yes\s*\n\s*BUILD_SIMULATOR=)yes(?=\s*$)"
    text, count = re.subn(pattern, r"\g<1>no", text)
    require(count == 1, "Unexpected upstream -a build option.")
    return patch_target_configure(text)


def patch_target_configure(text: str) -> str:
    """Keep VLC's configure probes on target dependencies, not host Homebrew.

    Upstream disables ncurses in contrib/bootstrap, but not in VLC's own
    configure. A host ncursesw.pc can therefore enable an unusable module.
    Scope pkg-config isolation to the VLC configure invocation so native
    build-tool and contrib configuration still work as upstream intended.
    """
    anchor = '    ${VLCROOT}/configure ' + chr(92)
    contrib = '${VLCROOT}/contrib/${OSSTYLE}${PLATFORM_IDENTIFIER}-${HOST_TRIPLET}-${ARCH}'
    require(text.count(anchor) == 1 and f'--with-contrib="{contrib}"' in text,
            "Unexpected upstream VLC configure command.")
    # PKG_CONFIG_LIBDIR replaces pkg-config's default host search directories.
    # configure.ac adds the target lib/pkgconfig to PKG_CONFIG_PATH itself.
    prefix = ('    PKG_CONFIG_PATH="" '
              f'PKG_CONFIG_LIBDIR="{contrib}/lib/pkgconfig:{contrib}/share/pkgconfig" ' + chr(92))
    text = text.replace(anchor, prefix + "\n" + anchor, 1)
    ui = "        --disable-qt --disable-skins2 " + chr(92)
    require(text.count(ui) == 1, "Unexpected upstream VLC desktop interface options.")
    return text.replace(ui, ui + "\n        --disable-ncurses " + chr(92), 1)


def patch_dolt_for_apple(text: str) -> str:
    """Keep Apple builds on GNU Libtool, including its Objective-C tags.

    Automake with Libtool 2.6 emits --tag=OBJC. VLC's old Dolt wrapper
    accepts only C/C++ and forwards the tag to doltcompile as a command.
    Select the existing non-Dolt branch before autoreconf/configure rather
    than rewriting generated Makefiles or disabling VideoToolbox.
    """
    old = "    [*-apple-darwin*],         [pic_options='-fno-common'],"
    new = "    [*-apple-darwin*],         [dolt_supported=no],"
    require(text.count(old) == 1, "Pinned VLC Dolt host selection changed.")
    require("AS_IF([test x$dolt_supported = xno], [" in text
            and "falling back to libtool" in text,
            "Pinned VLC Dolt/Libtool selection changed.")
    return text.replace(old, new, 1)


# Keep this patch alongside the pinned build recipe so a change automatically
# invalidates both the GitHub cache key and the framework's build manifest.
SUBTITLE_POSITION_OPTION = "segment-subtitle-position"

# Work on rendered regions only: their positions are in destination pixels.
# A PGS subtitle may consist of multiple images; move the group by one delta.
# Tall, screen-spanning compositions retain their author-defined coordinates.
SUBTITLE_GROUP_HELPER = r"""
static void SegmentPlaceSubtitleGroup(subpicture_region_t *first,
                                      int height, int percent)
{
    if (!first || height <= 0 || percent < 6 || percent > 94)
        return;
    int top = INT_MAX, bottom = INT_MIN;
    for (subpicture_region_t *r = first; r; r = r->p_next) {
        if (!r->fmt.i_visible_height || !r->fmt.i_visible_width)
            continue;
        if (r->i_y < top) top = r->i_y;
        const int end = r->i_y + (int)r->fmt.i_visible_height;
        if (end > bottom) bottom = end;
    }
    if (top == INT_MAX || bottom <= top)
        return;
    const int span = bottom - top;
    if (span > height / 2)
        return;
    const int target = (int)(((int64_t)height * percent + 50) / 100);
    int y = target - span / 2;
    if (y < 0) y = 0;
    if (y > height - span) y = height - span;
    const int delta = y - top;
    for (subpicture_region_t *r = first; r; r = r->p_next)
        r->i_y += delta;
}
"""


def replace_exact(text: str, old: str, new: str) -> str:
    require(text.count(old) == 1, "Pinned VLC subtitle patch context changed: " + old[:100])
    return text.replace(old, new, 1)


def patch_subtitle_position(module: str, renderer: str) -> tuple[str, str]:
    # The input option is inherited by spu_Attach. -1 leaves previews and
    # other VLC consumers untouched. Only playback requests supply 6...94.
    option_anchor = '    add_integer_with_range( "sub-text-scale", 100, 10, 500,'
    module = replace_exact(module, option_anchor,
        '    add_integer_with_range( "segment-subtitle-position", -1, -1, 94,\n'
        '                 "SegmentPlayer subtitle position", "Subtitle group center, percent from top", true )\n'
        '        change_safe()\n' + option_anchor)
    field = '    int     margin;                    /**< force position of a subpicture */'
    renderer = replace_exact(renderer, field, field + '\n    int     segment_subtitle_position;')
    helper_anchor = 'static subpicture_t *SpuRenderSubpictures(spu_t *spu,'
    renderer = replace_exact(renderer, helper_anchor, SUBTITLE_GROUP_HELPER + '\n' + helper_anchor)
    loop = '        for (region = subpic->p_region; region != NULL; region = region->p_next) {'
    renderer = replace_exact(renderer, loop,
        '        subpicture_region_t **segment_group = output_last_ptr;\n' + loop)
    end = '        if (subpic->b_subtitle && subpic->p_region)\n            subpic->b_absolute = true;'
    renderer = replace_exact(renderer, end,
        '        if (subpic->b_subtitle && !sys->force_crop)\n'
        '            SegmentPlaceSubtitleGroup(*segment_group, fmt_dst->i_visible_height,\n'
        '                                      sys->segment_subtitle_position);\n' + end)
    init = '    sys->margin = var_InheritInteger(spu, "sub-margin");'
    renderer = replace_exact(renderer, init, init + '\n    sys->segment_subtitle_position = -1;')
    attach = '        spu->p->input = input;'
    renderer = replace_exact(renderer, attach, attach + '\n'
        '        spu->p->segment_subtitle_position = var_InheritInteger(input, "segment-subtitle-position");')
    detach = '        spu->p->input = NULL;'
    renderer = replace_exact(renderer, detach, detach + '\n        spu->p->segment_subtitle_position = -1;')
    return module, renderer


def verify_subtitle_position_binary(binary: Path):
    require(binary.is_file() and binary.stat().st_size > 0, f"Missing framework binary: {binary}")
    with binary.open("rb") as file, mmap.mmap(file.fileno(), 0, access=mmap.ACCESS_READ) as data:
        require(data.find(SUBTITLE_POSITION_OPTION.encode("ascii")) >= 0,
                f"Global subtitle position option absent from linked binary: {binary}")

def verify_codec_symbols(output: str):
    # nm -U lists only defined symbols. The parser is a data symbol, not a
    # function, so do not restrict checks to the text section.
    defined = {fields[-1].lstrip("_") for line in output.splitlines()
               if len(fields := line.split()) >= 3 and fields[-2] != "U"}
    missing = [name for name in CODEC_SYMBOLS if name not in defined]
    require(not missing, "FFmpeg archive lacks compiled components: " + ", ".join(missing))


def verify_decoder_binary(binary: Path):
    """Independent linked-code check (also used for the exported IPA)."""
    require(binary.is_file() and binary.stat().st_size > 0, f"Missing framework binary: {binary}")
    with binary.open("rb") as file, mmap.mmap(file.fileno(), 0, access=mmap.ACCESS_READ) as data:
        require(data.find(DECODER_MARKER) >= 0,
                f"TrueHD/MLP decoder implementation absent from linked binary: {binary}")


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as file:
        for chunk in iter(lambda: file.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def checkout_pinned(path: Path, repository: str, commit: str):
    path.mkdir(parents=True)
    run("git", "init", path)
    run("git", "-C", path, "remote", "add", "origin", repository)
    run("git", "-C", path, "fetch", "--depth=1", "origin", commit)
    run("git", "-C", path, "checkout", "--detach", "FETCH_HEAD")
    require(run("git", "-C", path, "rev-parse", "HEAD", capture=True) == commit,
            f"Unexpected source checkout: {path.name}.")


def clone_sources(work: Path):
    kit = work / "VLCKit"
    checkout_pinned(kit, "https://github.com/videolan/vlckit.git", VLCKIT_COMMIT)
    build_script = kit / "buildMobileVLCKit.sh"
    build_script.write_text(compile_only_script(patch_build_script(build_script.read_text())))
    print("VLC configure: target-only pkg-config search; ncurses interface disabled.", flush=True)
    vlc = kit / "libvlc/vlc"
    # Exact source from the official VideoLAN mirrors. Apply the complete
    # VLCKit patch series before our targeted change.
    checkout_pinned(vlc, "https://github.com/videolan/vlc.git", VLC_COMMIT)
    run("git", "-C", vlc, "config", "user.name", "SegmentPlayer Build")
    run("git", "-C", vlc, "config", "user.email", "build@segmentplayer.invalid")
    run("git", "-C", vlc, "config", "commit.gpgsign", "false")
    patches = sorted((kit / "libvlc/patches").glob("*.patch"))
    require(any(p.name == "0003-Enable-System-DL.patch" for p in patches), "Missing upstream patch series.")
    run("git", "-C", vlc, "am", *patches)
    # Apply before the upstream bootstrap generates configure and Makefiles.
    dolt = vlc / "m4/dolt.m4"
    dolt.write_text(patch_dolt_for_apple(dolt.read_text()))
    print("Apple builds use GNU Libtool directly (Dolt disabled).", flush=True)
    rules = vlc / "contrib/src/ffmpeg/rules.mak"
    rules.write_text(patch_ffmpeg_rules(rules.read_text()))
    module = vlc / "src/libvlc-module.c"
    renderer = vlc / "src/video_output/vout_subpictures.c"
    module_text, renderer_text = patch_subtitle_position(module.read_text(), renderer.read_text())
    module.write_text(module_text)
    renderer.write_text(renderer_text)
    run("git", "-C", vlc, "diff", "--", "contrib/src/ffmpeg/rules.mak",
        "src/libvlc-module.c", "src/video_output/vout_subpictures.c", "m4/dolt.m4")
    return kit, vlc


def parallel_build_environment(base: dict[str, str], make_bin: Path) -> dict[str, str]:
    """Use the same modern GNU Make for every nested VLC build."""
    require((make_bin / "make").is_file(),
            f"GNU Make not found at {make_bin}; install Homebrew make.")
    env = base.copy()
    # Do not inherit a jobserver from a parent process: its file descriptors
    # may be closed. Start a fresh FIFO jobserver at each top-level make.
    for key in ("MAKEFLAGS", "MFLAGS", "GNUMAKEFLAGS", "MAKELEVEL", "MAKEOVERRIDES", "MAKE"):
        env.pop(key, None)
    env["MAKEFLAGS"] = "--jobserver-style=fifo"
    env["PATH"] = os.pathsep.join((str(make_bin), base.get("PATH", "")))
    # VLCKit rebuilds PATH internally. VLC_PATH is the upstream hook that
    # keeps the Homebrew gnubin directory ahead of /usr/bin.
    env["VLC_PATH"] = env["PATH"]
    return env


def require_tool_version(output: str, minimum: tuple[int, int], tool: str):
    match = re.search(r"(\d+)\.(\d+)", output.splitlines()[0] if output else "")
    require(match is not None and tuple(map(int, match.groups())) >= minimum,
            f"{tool} {minimum[0]}.{minimum[1]} or newer required; got {output!r}.")


def verify_fifo_jobserver(env: dict[str, str]):
    """Fail early if the selected make cannot expose a FIFO to child recipes."""
    version = run("make", "--version", env=env, capture=True)
    require(version.startswith("GNU Make "), "The VLC build requires GNU Make.")
    require_tool_version(version, (4, 4), "GNU Make")
    with tempfile.TemporaryDirectory(prefix="segment-make-") as folder:
        makefile = Path(folder) / "Makefile"
        makefile.write_text('all:\n\t@printf "%s\\n" "$$MAKEFLAGS"\n')
        flags = run("make", "-f", makefile, "-j2", cwd=folder, env=env, capture=True)
        require("--jobserver-auth=fifo:" in flags,
                f"GNU Make did not expose a FIFO jobserver: {flags}")
    print("GNU Make FIFO jobserver verified.", flush=True)


# The upstream driver performs native compilation first, then generates the
# plugin header and invokes Xcode. Stop at that boundary; the packaging stage
# is deterministic Python and no longer depends on shell echo semantics.
def compile_only_script(text: str) -> str:
    boundary = '\nDEVICEARCHS=""\nSIMULATORARCHS=""\n'
    require(text.count(boundary) == 1, "Pinned VLCKit compile/packaging boundary changed.")
    return text.split(boundary, 1)[0] + '\nprintf "%s\\n" "VLC native compilation complete."\n'


NATIVE_CACHE = ROOT / "build/vlckit-core"
NATIVE_MANIFEST = "manifest.json"
INSTALL_REL = Path("libvlc/vlc/install-iPhoneOS/arm64")
CORE_ARCHIVES = ("lib/libvlc.a", "lib/libvlccore.a", "lib/vlc/libcompat.a")
PLUGIN_DIR = Path("lib/vlc/plugins")
CONTRIB_DIR = Path("contribs/lib")
REQUIRED_PLUGINS = ("libavcodec_plugin.a", "libpacketizer_mlp_plugin.a",
                    "libvideotoolbox_plugin.a", "libaudiounit_ios_plugin.a",
                    "libvout_ios_plugin.a")


def native_identity() -> dict:
    return {
        "vlckit": VLCKIT_COMMIT, "vlc": VLC_COMMIT, "deploymentTarget": MIN_IOS,
        "recipe": sha256(Path(__file__)),
        "xcode": run("xcodebuild", "-version", capture=True),
        "sdk": run("xcrun", "--sdk", "iphoneos", "--show-sdk-version", capture=True),
        "osBuild": run("sw_vers", "-buildVersion", capture=True),
        "host": run("uname", "-m", capture=True),
    }


def native_libraries(prefix: Path) -> list[Path]:
    # Preserve upstream ordering: core, contrib, plugins. Its shell builds
    # the latter two lists by prepending to the sorted filenames.
    contrib = sorted((prefix / CONTRIB_DIR).glob("*.a"), reverse=True)
    plugins = sorted((prefix / PLUGIN_DIR).glob("*.a"), reverse=True)
    require(contrib and plugins, "Missing installed contrib or VLC plugin archives.")
    files = [prefix / name for name in CORE_ARCHIVES] + contrib + plugins
    for file in files:
        require(file.is_file() and file.stat().st_size > 0,
                f"Missing or empty VLC archive: {file}")
        require(re.fullmatch(r"[A-Za-z0-9_.+-]+", file.name) is not None,
                f"Unexpected archive filename: {file.name}")
    for name in REQUIRED_PLUGINS:
        require(prefix / PLUGIN_DIR / name in files, f"Required VLC plugin missing: {name}")
    require(prefix / CONTRIB_DIR / "libavcodec.a" in files, "Missing FFmpeg codec archive.")
    return files


def native_hashes(prefix: Path) -> dict[str, str]:
    return {file.relative_to(prefix).as_posix(): sha256(file) for file in native_libraries(prefix)}


def verify_native(prefix: Path):
    # Every link input must be a real static archive. Optional contrib
    # libraries may be intentionally empty archives, so require arm64 on
    # all core libraries, plugin archives and the actual FFmpeg decoder.
    archives = native_libraries(prefix)
    for archive in archives:
        with archive.open("rb") as file:
            require(file.read(8) == b"!<arch>\n", f"Invalid static archive: {archive}")
        if archive.parent != prefix / CONTRIB_DIR or archive.name == "libavcodec.a":
            run("xcrun", "lipo", "-verify_arch", "arm64", archive)
    verify_codec_symbols(run("xcrun", "nm", "-U", prefix / CONTRIB_DIR / "libavcodec.a", capture=True))
    verify_subtitle_position_binary(prefix / "lib/libvlccore.a")


def validate_native(identity: dict) -> bool:
    try:
        manifest = json.loads((NATIVE_CACHE / NATIVE_MANIFEST).read_text())
        return (manifest["identity"] == identity and
                manifest["archives"] == native_hashes(NATIVE_CACHE / "arm64"))
    except (OSError, ValueError, KeyError, TypeError, BuildError):
        return False


def publish_native(prefix: Path, identity: dict):
    verify_native(prefix)
    # Retain only the archives used by the upstream device framework, not
    # object files, duplicate plugin subdirectories or build-host executables.
    # Resolve contrib aliases when copying so cached paths remain portable.
    if NATIVE_CACHE.exists():
        shutil.rmtree(NATIVE_CACHE)
    destination = NATIVE_CACHE / "arm64"
    for file in native_libraries(prefix):
        target = destination / file.relative_to(prefix)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(file, target)
    manifest = {"identity": identity, "archives": native_hashes(destination)}
    (NATIVE_CACHE / NATIVE_MANIFEST).write_text(json.dumps(manifest, indent=2) + "\n")
    require(validate_native(identity), "Published native VLC archive cache is invalid.")


def prepare_native(identity: dict):
    require(sys.platform == "darwin", "MobileVLCKit must be built on macOS with Xcode.")
    if validate_native(identity):
        print("Using verified VLC native archive cache.", flush=True)
        return
    if os.environ.get("GITHUB_ACTIONS") == "true":
        run("brew", "install", "make", "autoconf", "automake", "libtool", "pkgconf", "cmake",
            "meson", "ninja", "nasm", "gettext", "ragel")
    make_bin = Path(run("brew", "--prefix", "make", capture=True)) / "libexec/gnubin"
    env = parallel_build_environment(os.environ, make_bin)
    gettext = Path(run("brew", "--prefix", "gettext", capture=True)) / "bin"
    env["PATH"] += os.pathsep + str(gettext)
    env["VLC_PATH"] = env["PATH"]
    verify_fifo_jobserver(env)
    require_tool_version(run("ninja", "--version", env=env, capture=True), (1, 13), "Ninja")
    work = ROOT / "build/vlckit-src"
    if work.exists():
        shutil.rmtree(work)
    work.mkdir(parents=True)
    kit, _ = clone_sources(work)
    env["ac_cv_func_pipe2"] = "no"
    env["ac_cv_prog_cc_c23"] = "no"
    env["MAKE_JOBS"] = str(min(os.cpu_count() or 4, 8))
    run("bash", kit / "buildMobileVLCKit.sh", "-n", "-a", "aarch64", "-v", cwd=kit, env=env)
    publish_native(kit / INSTALL_REL, identity)
    # No packaging input depends on intermediate object files or the host tools.
    shutil.rmtree(work)
    print("Verified native VLC archives ready for framework packaging.", flush=True)
