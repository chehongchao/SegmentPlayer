#!/usr/bin/env python3
"""Offline regression tests for the pinned VLC build recipe and artifact gate."""
import json
import os
import plistlib
import shutil
import subprocess
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
import build_vlckit as vlc
import vlc_core as core

RULES = """FFMPEGCONF = --enable-static \\
 --disable-decoder=mlp \\
 --disable-demuxer=mlp \\
 --disable-parser=mlp \\
 --disable-debug
"""
SCRIPT = r'''SDK_MIN=9.0
TESTEDHASH="6de05adc"
case $OPTION in
    f)
        BUILD_DEVICE=yes
        BUILD_SIMULATOR=yes
        ;;
    a)
        BUILD_DEVICE=yes
        BUILD_SIMULATOR=yes
        BUILD_DYNAMIC_FRAMEWORK=yes
        FARCH=$OPTARG
        ;;
esac
contrib_bootstrap() {
    ./bootstrap \
        --disable-ncurses \
        --enable-soxr
}
configure_target() {
    ${VLCROOT}/configure \
        --prefix="${PREFIX}" \
        --with-contrib="${VLCROOT}/contrib/${OSSTYLE}${PLATFORM_IDENTIFIER}-${HOST_TRIPLET}-${ARCH}" \
        --disable-qt --disable-skins2 \
        --enable-libass
}
'''


def write_bundle(path, libraries, marker=True):
    path.mkdir(parents=True)
    (path / "Info.plist").write_bytes(plistlib.dumps({"AvailableLibraries": libraries}))
    for lib in libraries:
        folder = path / lib["LibraryIdentifier"] / lib["LibraryPath"]
        folder.mkdir(parents=True)
        (folder / "Headers").mkdir()
        (folder / "Modules").mkdir()
        (folder / "Headers/MobileVLCKit.h").write_text("// public header\n")
        (folder / "Modules/module.modulemap").write_text("// module map\n")
        (folder / "MobileVLCKit").write_bytes(b"binary\0" + (core.DECODER_MARKER if marker else b"no decoder") + b"\0" + core.SUBTITLE_POSITION_OPTION.encode())


DEVICE = {"SupportedPlatform": "ios", "SupportedArchitectures": ["arm64"],
          "LibraryIdentifier": "ios-arm64", "LibraryPath": "MobileVLCKit.framework"}
SIM = {**DEVICE, "LibraryIdentifier": "ios-arm64-simulator", "SupportedPlatformVariant": "simulator"}


class VLCKitBuildTests(unittest.TestCase):
    def test_parallel_environment_prefers_modern_make_and_clears_parent_jobserver(self):
        with tempfile.TemporaryDirectory() as temp:
            make_bin = Path(temp)
            (make_bin / "make").touch()
            base = {"PATH": "/usr/bin:/bin", "VLC_PATH": "/old",
                    "MAKEFLAGS": "--jobserver-fds=3,4 -j", "MFLAGS": "-j",
                    "GNUMAKEFLAGS": "--jobserver-style=pipe", "MAKELEVEL": "2",
                    "MAKEOVERRIDES": "test", "MAKE": "/usr/bin/make", "OTHER": "keep"}
            env = core.parallel_build_environment(base, make_bin)
            self.assertEqual(env["MAKEFLAGS"], "--jobserver-style=fifo")
            self.assertEqual(env["PATH"], str(make_bin) + os.pathsep + base["PATH"])
            self.assertEqual(env["VLC_PATH"], env["PATH"])
            self.assertEqual(env["OTHER"], "keep")
            self.assertEqual(base["MAKEFLAGS"], "--jobserver-fds=3,4 -j")
            for key in ("MFLAGS", "GNUMAKEFLAGS", "MAKELEVEL", "MAKEOVERRIDES", "MAKE"):
                self.assertNotIn(key, env)

    def test_parallel_environment_rejects_missing_make(self):
        with tempfile.TemporaryDirectory() as temp:
            with self.assertRaisesRegex(vlc.BuildError, "GNU Make not found"):
                core.parallel_build_environment({}, Path(temp))

    def test_minimum_make_and_ninja_versions(self):
        core.require_tool_version("GNU Make 4.4.1\nBuilt for arm64", (4, 4), "GNU Make")
        core.require_tool_version("1.13.2", (1, 13), "Ninja")
        for text, minimum in (("GNU Make 3.81", (4, 4)), ("GNU Make 4.3", (4, 4)),
                              ("1.12.1", (1, 13)), ("", (4, 4))):
            with self.subTest(text=text), self.assertRaises(vlc.BuildError):
                core.require_tool_version(text, minimum, "tool")

    def test_fifo_preflight_rejects_old_or_pipe_jobserver(self):
        for outputs in (["GNU Make 3.81"], ["GNU Make 4.4.1", "--jobserver-fds=3,4 -j"]):
            with self.subTest(outputs=outputs), patch.object(core, "run", side_effect=outputs):
                with self.assertRaises(vlc.BuildError):
                    core.verify_fifo_jobserver({})

    def test_real_fifo_jobserver_when_modern_make_available(self):
        make = shutil.which("gmake") or shutil.which("make")
        if not make:
            self.skipTest("GNU Make not installed")
        version = subprocess.check_output([make, "--version"], text=True)
        try:
            core.require_tool_version(version, (4, 4), "GNU Make")
        except vlc.BuildError:
            self.skipTest("GNU Make 4.4+ not installed")
        with tempfile.TemporaryDirectory() as temp:
            make_bin = Path(temp)
            (make_bin / "make").symlink_to(Path(make).resolve())
            env = core.parallel_build_environment(os.environ, make_bin)
            core.verify_fifo_jobserver(env)

    def test_reenable_exact_ffmpeg_flags(self):
        result = core.patch_ffmpeg_rules(RULES)
        for option in core.MLP_OPTIONS:
            self.assertIn("--enable-" + option, result)
            self.assertNotIn("--disable-" + option, result)
        self.assertIn("--enable-decoder=truehd", result)
        self.assertIn("--disable-debug", result)

    def test_reject_missing_changed_or_duplicate_exclusions(self):
        for rules in (RULES.replace("--disable-parser=mlp", "--disable-parser=mlp2"),
                      RULES + "\n--disable-parser=mlp\n", RULES + "\n--disable-decoder=truehd\n"):
            with self.subTest(rules=rules), self.assertRaises(vlc.BuildError):
                core.patch_ffmpeg_rules(rules)

    def test_patch_upstream_deployment_and_arch_option(self):
        result = core.patch_build_script(SCRIPT)
        self.assertIn("SDK_MIN=17.0", result)
        self.assertIn("f)\n        BUILD_DEVICE=yes\n        BUILD_SIMULATOR=yes", result)
        self.assertIn("a)\n        BUILD_DEVICE=yes\n        BUILD_SIMULATOR=no", result)
        self.assertIn('TESTEDHASH="6de05adc"', result)

    def test_reject_changed_upstream_script(self):
        for text in (SCRIPT.replace("6de05adc", "00000000"), SCRIPT.replace("SDK_MIN=9.0", "SDK_MIN=18.0"),
                     SCRIPT.replace("    a)", "    z)")):
            with self.subTest(text=text), self.assertRaises(vlc.BuildError):
                core.patch_build_script(text)

    def test_target_configure_disables_ncurses_not_just_contrib(self):
        result = core.patch_build_script(SCRIPT)
        before, target = result.split("configure_target() {", 1)
        self.assertEqual(before.count("--disable-ncurses"), 1)
        self.assertEqual(target.count("--disable-ncurses"), 1)
        self.assertIn("--disable-qt --disable-skins2", target)
        self.assertIn("--enable-libass", target)
        self.assertIn('PKG_CONFIG_PATH="" PKG_CONFIG_LIBDIR="${VLCROOT}/contrib/', target)
        self.assertNotIn("PKG_CONFIG_LIBDIR=", before)

    def test_reject_changed_target_configure_context(self):
        for text in (SCRIPT.replace("${VLCROOT}/configure", "./configure"),
                     SCRIPT.replace("--disable-qt --disable-skins2", "--disable-qt"),
                     SCRIPT.replace("--with-contrib=", "--without-contrib=")):
            with self.subTest(text=text), self.assertRaises(vlc.BuildError):
                core.patch_build_script(text)

    @unittest.skipUnless(shutil.which("pkg-config") and shutil.which("bash"),
                         "pkg-config and bash required for target isolation test")
    def test_real_target_pkg_config_isolation(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            host = root / "host"
            target = root / "contrib/iPhoneOS-aarch64-apple-darwin-aarch64/lib/pkgconfig"
            shared = target.parent.parent / "share/pkgconfig"
            for path in (host, target, shared):
                path.mkdir(parents=True)
            for folder, name in ((host, "segment-host-only"), (target, "segment-target-only"),
                                 (shared, "segment-target-shared")):
                (folder / (name + ".pc")).write_text(
                    f"Name: {name}\nDescription: isolation test\nVersion: 1.0\nLibs: -ltest\n")
            configure = root / "configure"
            configure.write_text("""#!/bin/bash
set -eu
# Mimic configure.ac prepending the target contrib path.
export PKG_CONFIG_PATH="${PKG_CONFIG_LIBDIR%%:*}:$PKG_CONFIG_PATH"
pkg-config --exists segment-target-only segment-target-shared
if pkg-config --exists segment-host-only; then exit 9; fi
for arg in "$@"; do
    if [ "$arg" = "--disable-ncurses" ]; then exit 0; fi
done
exit 10
""")
            configure.chmod(0o755)
            env = {**os.environ, "VLCROOT": str(root), "OSSTYLE": "iPhone",
                   "PLATFORM_IDENTIFIER": "OS", "HOST_TRIPLET": "aarch64-apple-darwin",
                   "ARCH": "aarch64", "PREFIX": str(root / "install"),
                   "PKG_CONFIG_PATH": str(host), "PKG_CONFIG_LIBDIR": str(host)}
            subprocess.run(["pkg-config", "--exists", "segment-host-only"], env=env, check=True)
            script = core.patch_build_script(SCRIPT) + "\nconfigure_target\n"
            subprocess.run(["bash", "-c", script], env=env, check=True)

    def test_apple_uses_libtool_without_changing_other_hosts(self):
        original = """AS_CASE([$host],
    [*-*-linux*|*-*-freebsd*], [pic_options='-fPIC'],
    [*-apple-darwin*],         [pic_options='-fno-common'],
    [*mingw*|*nacl*],          [pic_options=''],
    [*],                       [dolt_supported=no]
)
AS_IF([test x$dolt_supported = xno], [
    AC_MSG_RESULT([no, falling back to libtool])
], [
    AC_MSG_RESULT([yes, replacing libtool])
])
"""
        result = core.patch_dolt_for_apple(original)
        self.assertEqual(result, original.replace(
            "[*-apple-darwin*],         [pic_options='-fno-common']",
            "[*-apple-darwin*],         [dolt_supported=no]"))
        self.assertIn("falling back to libtool", result)
        # The native branch remains enabled for GNU/Linux and FreeBSD.
        self.assertIn("[*-*-linux*|*-*-freebsd*], [pic_options='-fPIC']", result)

    def test_reject_missing_changed_or_duplicate_dolt_context(self):
        old = "    [*-apple-darwin*],         [pic_options='-fno-common'],"
        selection = "AS_IF([test x$dolt_supported = xno], [\n    AC_MSG_RESULT([no, falling back to libtool])\n])"
        for text in (selection, old, old + "\n" + old + "\n" + selection,
                     old + "\n" + selection.replace("falling back to libtool", "changed")):
            with self.subTest(text=text), self.assertRaises(vlc.BuildError):
                core.patch_dolt_for_apple(text)

    def test_compiled_decoder_and_parser_symbols(self):
        output = "\n".join("00000000 D _" + name for name in vlc.CODEC_SYMBOLS)
        core.verify_codec_symbols(output)
        for name in vlc.CODEC_SYMBOLS:
            with self.subTest(name=name), self.assertRaisesRegex(vlc.BuildError, name):
                core.verify_codec_symbols(output.replace("D _" + name, "U _" + name))

    def test_binary_decoder_marker(self):
        with tempfile.TemporaryDirectory() as temp:
            binary = Path(temp) / "MobileVLCKit"
            binary.write_bytes(b"\0" + core.DECODER_MARKER + b"\0")
            vlc.verify_decoder_binary(binary)
            binary.write_bytes(b"TrueHD Audio")  # codec name alone is not evidence of decoder code
            with self.assertRaisesRegex(vlc.BuildError, "implementation absent"):
                vlc.verify_decoder_binary(binary)
            binary.unlink()
            with self.assertRaisesRegex(vlc.BuildError, "Missing framework binary"):
                vlc.verify_decoder_binary(binary)

    def test_subtitle_position_patch(self):
        module = '    add_integer_with_range( "sub-text-scale", 100, 10, 500,'
        renderer = '\n'.join([
            '    int     margin;                    /**< force position of a subpicture */',
            'static subpicture_t *SpuRenderSubpictures(spu_t *spu,',
            '        for (region = subpic->p_region; region != NULL; region = region->p_next) {',
            '        if (subpic->b_subtitle && subpic->p_region)',
            '            subpic->b_absolute = true;',
            '    sys->margin = var_InheritInteger(spu, "sub-margin");',
            '        spu->p->input = input;',
            '        spu->p->input = NULL;',
        ])
        patched_module, patched_renderer = core.patch_subtitle_position(module, renderer)
        self.assertIn('"segment-subtitle-position", -1, -1, 94', patched_module)
        self.assertIn('var_InheritInteger(input, "segment-subtitle-position")', patched_renderer)
        self.assertIn('if (subpic->b_subtitle && !sys->force_crop)', patched_renderer)
        self.assertIn('SegmentPlaceSubtitleGroup(*segment_group', patched_renderer)
        self.assertIn('spu->p->segment_subtitle_position = -1;', patched_renderer)
        with self.assertRaises(vlc.BuildError):
            core.patch_subtitle_position(module, renderer.replace('spu->p->input = input;', ''))

    def test_subtitle_position_binary_marker(self):
        with tempfile.TemporaryDirectory() as temp:
            binary = Path(temp) / "MobileVLCKit"
            binary.write_bytes(core.DECODER_MARKER)
            with self.assertRaisesRegex(vlc.BuildError, "subtitle position option absent"):
                vlc.verify_subtitle_position_binary(binary)
            binary.write_bytes(core.DECODER_MARKER + b"\0" + core.SUBTITLE_POSITION_OPTION.encode())
            vlc.verify_subtitle_position_binary(binary)

    @unittest.skipUnless(shutil.which("cc"), "C compiler is required for native layout tests")
    def test_native_subtitle_group_layout(self):
        # Compile the exact helper inserted into the pinned VLC renderer, with
        # a minimal stand-in for the upstream region struct.
        source = r"""
#include <stdint.h>
#include <limits.h>
#include <stddef.h>
#include <assert.h>
typedef struct subpicture_region_t {
    struct { unsigned i_visible_width, i_visible_height; } fmt;
    int i_x, i_y;
    struct subpicture_region_t *p_next;
} subpicture_region_t;
""" + core.SUBTITLE_GROUP_HELPER + r"""
int main(void) {
    subpicture_region_t b = {{100, 20}, 80, 770, NULL};
    subpicture_region_t a = {{100, 30}, 10, 720, &b};
    SegmentPlaceSubtitleGroup(&a, 1000, 86);
    assert(a.i_y == 825 && b.i_y == 875 && a.i_x == 10 && b.i_x == 80);
    SegmentPlaceSubtitleGroup(&a, 1000, 86);
    assert(a.i_y == 825 && b.i_y == 875);
    SegmentPlaceSubtitleGroup(&a, 1000, 6);
    assert(a.i_y == 25 && b.i_y == 75);
    SegmentPlaceSubtitleGroup(&a, 100, 94); // tall composition: preserve
    assert(a.i_y == 25 && b.i_y == 75);
    SegmentPlaceSubtitleGroup(&a, 1000, -1); // disabled
    assert(a.i_y == 25 && b.i_y == 75);
    b.i_y = 30; b.fmt.i_visible_height = 180;
    a.i_y = 10;
    SegmentPlaceSubtitleGroup(&a, 1000, 94);
    assert(a.i_y == 800 && b.i_y == 820);
    SegmentPlaceSubtitleGroup(&a, 1000, 6);
    assert(a.i_y == 0 && b.i_y == 20);
    SegmentPlaceSubtitleGroup(NULL, 1000, 86);
    return 0;
}
"""
        with tempfile.TemporaryDirectory() as temp:
            c = Path(temp) / "layout.c"
            executable = Path(temp) / "layout"
            c.write_text(source)
            subprocess.run(["cc", "-std=c99", "-Wall", "-Wextra", "-Werror", str(c), "-o", str(executable)], check=True)
            subprocess.run([str(executable)], check=True)

    def test_select_device_slice_not_simulator(self):
        with tempfile.TemporaryDirectory() as temp:
            bundle = Path(temp) / vlc.FRAMEWORK
            write_bundle(bundle, [SIM, DEVICE])
            self.assertEqual(vlc.device_binary(bundle), bundle / "ios-arm64/MobileVLCKit.framework/MobileVLCKit")

    def test_reject_missing_device_slice(self):
        with tempfile.TemporaryDirectory() as temp:
            bundle = Path(temp) / vlc.FRAMEWORK
            write_bundle(bundle, [SIM])
            with self.assertRaisesRegex(vlc.BuildError, "device slice"):
                vlc.device_binary(bundle)

    def test_require_dynamic_arm64_binary(self):
        with tempfile.TemporaryDirectory() as temp:
            bundle = Path(temp) / vlc.FRAMEWORK
            write_bundle(bundle, [DEVICE])
            with patch.object(vlc, "run", side_effect=[None, "ARM64 DYLIB"]) as run:
                self.assertEqual(vlc.verify_framework(bundle), {"device": vlc.sha256(vlc.device_binary(bundle))})
                self.assertEqual(run.call_args_list[0].args, ("xcrun", "lipo", vlc.device_binary(bundle), "-verify_arch", "arm64"))
            with patch.object(vlc, "run", side_effect=[None, "ARM64 EXECUTE"]):
                with self.assertRaisesRegex(vlc.BuildError, "dynamic framework"):
                    vlc.verify_framework(bundle)

    def test_cache_requires_exact_recipe_and_verified_hash(self):
        with tempfile.TemporaryDirectory() as temp, patch.object(vlc, "VENDOR", Path(temp)):
            vendor = Path(temp)
            identity = {"recipe": "current"}
            manifest = {"identity": identity, "components": list(vlc.CODEC_SYMBOLS), "binaries": {"device": "abc"}}
            (vendor / "COPYING").write_text("license")
            (vendor / vlc.MANIFEST).write_text(json.dumps(manifest))
            with patch.object(vlc, "verify_framework", return_value={"device": "abc"}):
                self.assertTrue(vlc.validate_cached(identity))
                self.assertFalse(vlc.validate_cached({"recipe": "old"}))
            with patch.object(vlc, "verify_framework", return_value={"device": "changed"}):
                self.assertFalse(vlc.validate_cached(identity))
            with patch.object(vlc, "verify_framework", side_effect=vlc.BuildError("invalid")):
                self.assertFalse(vlc.validate_cached(identity))

    def test_native_phase_excludes_upstream_packaging_tail(self):
        boundary = '\nDEVICEARCHS=""\nSIMULATORARCHS=""\n'
        original = '#!/bin/bash\nprintf "%s\\n" "native compile"\n' + boundary + 'exit 91\n'
        patched = core.compile_only_script(original)
        self.assertNotIn("exit 91", patched)
        with self.assertRaises(core.BuildError):
            core.compile_only_script(original.replace("SIMULATORARCHS", "OTHER"))
        if shutil.which("bash"):
            output = subprocess.check_output(["bash", "-c", patched], text=True)
            self.assertEqual(output.splitlines(), ["native compile", "VLC native compilation complete."])

    @staticmethod
    def native_fixture(prefix, plugin_count=5, contrib_count=1):
        names = list(core.CORE_ARCHIVES) + [str(core.CONTRIB_DIR / "libavcodec.a")]
        names += [str(core.CONTRIB_DIR / f"libcontrib{i}.a") for i in range(contrib_count - 1)]
        names += [str(core.PLUGIN_DIR / name) for name in core.REQUIRED_PLUGINS]
        names += [str(core.PLUGIN_DIR / f"libfixture{i}_plugin.a")
                  for i in range(plugin_count - len(core.REQUIRED_PLUGINS))]
        for name in names:
            p = prefix / name
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(b"!<arch>\nfixture-" + name.encode())
        return core.native_libraries(prefix)

    def test_native_cache_reuse_and_archive_integrity(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            prefix = root / "source"
            cache = root / "cache"
            self.native_fixture(prefix)
            identity = {"recipe": "native-a", "sdk": "test"}
            with patch.object(core, "NATIVE_CACHE", cache), patch.object(core, "run", side_effect=AssertionError("checkpoint must not call external tools")):
                core.publish_native(prefix, identity)
                self.assertTrue(core.validate_native(identity))
                self.assertFalse(core.validate_native({**identity, "recipe": "native-b"}))
                # An optional archive's bytes are covered too.
                (cache / "arm64" / core.CONTRIB_DIR / "libavcodec.a").write_bytes(b"changed")
                self.assertFalse(core.validate_native(identity))
                core.publish_native(prefix, identity)
                (cache / "arm64" / core.PLUGIN_DIR / core.REQUIRED_PLUGINS[0]).unlink()
                self.assertFalse(core.validate_native(identity))

    def test_native_architecture_check_uses_apple_lipo_file_first(self):
        with tempfile.TemporaryDirectory(prefix="segment path ") as temp:
            prefix = Path(temp)
            archives = self.native_fixture(prefix, contrib_count=2)
            (prefix / "lib/libvlccore.a").write_bytes(b"!<arch>\n" + core.SUBTITLE_POSITION_OPTION.encode())
            checked = []
            def strict_apple_tools(*args, **kwargs):
                if args[:2] == ("xcrun", "lipo"):
                    # Model the documented Apple parser: every token after
                    # -verify_arch is an architecture, never an input path.
                    self.assertEqual(len(args), 5)
                    self.assertTrue(isinstance(args[2], Path))
                    self.assertTrue(args[2].is_file())
                    self.assertEqual(args[3:], ("-verify_arch", "arm64"))
                    checked.append(args[2])
                elif args[:3] == ("xcrun", "nm", "-U"):
                    self.assertEqual(args[3], prefix / core.CONTRIB_DIR / "libavcodec.a")
                    return "\n".join(f"0000000000000000 D _{symbol}" for symbol in core.CODEC_SYMBOLS)
                else:
                    self.fail(f"Unexpected tool command {args}")
            with patch.object(vlc, "run", side_effect=strict_apple_tools):
                vlc.verify_native(prefix)
            expected = [a for a in archives if a.parent != prefix / core.CONTRIB_DIR or a.name == "libavcodec.a"]
            self.assertEqual(checked, expected)

    @unittest.skipUnless(sys.platform == "darwin", "requires Apple Xcode tools")
    def test_real_apple_arm64_archive_tools(self):
        # CI executes the production commands against a real Mach-O archive
        # before compiling any upstream dependencies.
        vlc.preflight_native_tools()

    def test_native_tool_preflight_runs_before_compile(self):
        events = []
        with patch.object(core, "native_identity", return_value={}), \
                patch.object(vlc, "build_identity", return_value={}), \
                patch.object(vlc, "validate_cached", return_value=False), \
                patch.object(vlc, "preflight_native_tools", side_effect=lambda: events.append("preflight")), \
                patch.object(core, "prepare_native", side_effect=lambda identity: events.append("compile")):
            vlc.prepare()
        self.assertEqual(events, ["preflight", "compile"])

    def test_native_checkpoint_survives_packaging_validation_failure(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            prefix = root / "source"
            cache = root / "cache"
            self.native_fixture(prefix)
            identity = {"recipe": "native-fixed"}
            with patch.object(core, "NATIVE_CACHE", cache):
                core.publish_native(prefix, identity)
                with patch.object(core, "native_identity", return_value=identity), \
                        patch.object(vlc, "build_identity", return_value={}), \
                        patch.object(vlc, "validate_cached", return_value=False), \
                        patch.object(vlc, "verify_native", side_effect=core.BuildError("diagnostic failed")), \
                        patch.object(core, "clone_sources") as clone:
                    with self.assertRaisesRegex(core.BuildError, "diagnostic failed"):
                        vlc.package()
                    clone.assert_not_called()
                self.assertTrue(core.validate_native(identity))
                # Invalid archive magic is not a valid checkpoint even before
                # the independent architecture/codec checks are run.
                (prefix / "lib/libvlc.a").write_bytes(b"not an archive")
                with self.assertRaisesRegex(core.BuildError, "Invalid static archive"):
                    core.publish_native(prefix, identity)
                self.assertTrue(core.validate_native(identity))

    def test_plugin_entry_rejects_missing_and_ambiguous_symbols(self):
        archive = Path("libtest_plugin.a")
        self.assertEqual(vlc.plugin_entry("archive(member.o):\n_other\n_vlc_entry__codec_test\n", archive),
                         "vlc_entry__codec_test")
        for output in ("_other", "_vlc_entry__a\n_vlc_entry__b", "_vlc_entry__bad-name"):
            with self.subTest(output=output), self.assertRaises(core.BuildError):
                vlc.plugin_entry(output, archive)

    def test_generate_large_plugin_registration_and_link_list(self):
        # Latest native build had 241 plugin libraries and 309 total link inputs.
        # Use an equivalent-size synthetic fixture, not proprietary binaries.
        with tempfile.TemporaryDirectory(prefix="segment path ") as temp:
            kit = Path(temp)
            archives = self.native_fixture(kit / core.INSTALL_REL, plugin_count=241, contrib_count=65)
            self.assertEqual(len(archives), 309)
            def fake_nm(*args, **kwargs):
                self.assertEqual(args[:4], ("xcrun", "nm", "-gUj", "-arch"))
                return "archive(member.o):\n_vlc_entry__" + args[-1].stem + "\n"
            with patch.object(vlc, "run", side_effect=fake_nm) as nm:
                self.assertEqual(vlc.generate_plugin_files(kit), archives)
                self.assertEqual(nm.call_count, 241)
            folder = kit / "Resources/MobileVLCKit"
            header = folder / "vlc-plugins-iPhone.h"
            config = folder / "vlc-plugins-iPhone.xcconfig"
            self.assertNotIn(r"\n", header.read_text())
            self.assertNotIn(r"\n", config.read_text())
            self.assertEqual(len(config.read_text().splitlines()), 3)
            if shutil.which("cc"):
                subprocess.run(["cc", "-x", "c", "-include", "stddef.h", "-fsyntax-only", str(header)], check=True)
            # Verify an Xcode settings result, including a path with spaces.
            import shlex
            flags = " ".join(shlex.quote(str(archive)) for archive in archives)
            settings = [{"target": "StaticLibVLC", "buildSettings": {"OTHER_LIBTOOLFLAGS": flags}}]
            vlc.verify_xcode_link_settings(json.dumps(settings), kit, archives)
            settings[0]["buildSettings"]["OTHER_LIBTOOLFLAGS"] += " nVLC_PLUGINS_SIMULATOR_LDFLAGS="
            with self.assertRaises(core.BuildError):
                vlc.verify_xcode_link_settings(json.dumps(settings), kit, archives)
            # Reproduce the original literal-newline corruption at the file boundary.
            entries = ["vlc_entry__" + a.stem for a in archives if a.parent.name == "plugins"]
            config.write_text(config.read_text().replace("\nVLC_PLUGINS_SIMULATOR", r"\nVLC_PLUGINS_SIMULATOR"))
            with self.assertRaisesRegex(core.BuildError, "Literal newline"):
                vlc.verify_plugin_files(kit, archives, entries)

    def test_package_has_independent_native_cache_and_xcode_preflight(self):
        with patch.object(core, "native_identity", return_value={"recipe": "native-fixed"}), \
                patch.object(vlc, "validate_cached", return_value=True), \
                patch.object(core, "prepare_native") as prepare:
            vlc.prepare()
            vlc.package()
            prepare.assert_not_called()
        workflow = (vlc.ROOT / ".github/workflows/build-ipa.yml").read_text()
        self.assertLess(workflow.index("Save compiled native VLC archive cache"),
                        workflow.index("Validate native archives and package MobileVLCKit"))
        self.assertIn("hashFiles('Scripts/vlc_core.py')", workflow)
        self.assertIn("Scripts/build_vlckit.py prepare", workflow)
        self.assertIn("Scripts/build_vlckit.py package", workflow)

    def test_build_config_uses_local_pod_and_verification(self):
        root = vlc.ROOT
        pod = (root / "Podfile").read_text()
        self.assertIn(":path => 'Vendor/MobileVLCKit'", pod)
        self.assertNotIn("pod 'MobileVLCKit', '3.7.5'", pod)
        spec = (root / "Vendor/MobileVLCKit/MobileVLCKit.podspec").read_text()
        self.assertIn(core.VLCKIT_COMMIT, spec)
        self.assertIn(vlc.FRAMEWORK, spec)
        workflow = (root / ".github/workflows/build-ipa.yml").read_text()
        self.assertLess(workflow.index("Scripts/build_vlckit.py package 2>&1"), workflow.index("pod install |"))
        self.assertIn("actions/cache/restore@v4", workflow)
        self.assertIn("actions/cache/save@v4", workflow)
        self.assertIn('verify_decoder_binary(frameworks / "MobileVLCKit.framework/MobileVLCKit")',
                      (root / "Scripts/build_signed_ipa.py").read_text())


if __name__ == "__main__":
    unittest.main(verbosity=2)
