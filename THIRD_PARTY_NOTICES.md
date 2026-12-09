# Third-party dependencies

The MIT license in `LICENSE` applies to the original SegmentPlayer source code only. It does not replace licenses of linked libraries or their dependencies. The source archive does not include third-party binary frameworks.

| Dependency | Pinned version | Source / license |
|---|---|---|
| MobileVLCKit | 3.7.5 | [VideoLAN VLCKit](https://code.videolan.org/videolan/VLCKit), [pinned VLCKit source](https://github.com/videolan/vlckit/tree/a213fd113c5c014556b40765966e77d439f0ddf9), VLC `6de05adc`. The LGPL-2.1-or-later library is built using `Scripts/vlc_core.py` and `Scripts/build_vlckit.py`, with the upstream MLP exclusions reversed and TrueHD enabled. The recipe retains upstream VLC patches and the upstream COPYING file. Bundled contrib libraries retain their respective licenses. |
| AMSMB2 | 4.0.3 | [AMSMB2](https://github.com/amosavian/AMSMB2/tree/4.0.3), [license](https://github.com/amosavian/AMSMB2/blob/4.0.3/LICENSE). The project uses LGPL-2.1 because it links libsmb2. |
| libsmb2 | AMSMB2 4.0.3 submodule revision | [libsmb2](https://github.com/sahlberg/libsmb2), LGPL-2.1; fetched by the Swift package manager through AMSMB2. |

The workflow builds a signed IPA for personal testing. Before distributing compiled binaries, retain the applicable notices and fulfill the corresponding license requirements for the exact dependencies and linked binary distribution.
