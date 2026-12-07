#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 \
  SegmentPlayer/Core/MediaModels.swift \
  SegmentPlayer/Core/Timecode.swift \
  SegmentPlayer/Core/AppConfig.swift \
  SegmentPlayer/Core/ConfigDisk.swift \
  SegmentPlayer/Core/ConfigBackup.swift \
  SegmentPlayer/Images/ImageModels.swift \
  SegmentPlayer/Segments/Segment.swift \
  SegmentPlayer/Segments/SegmentLibrary.swift \
  SegmentPlayer/Segments/SegmentQueue.swift \
  SegmentPlayer/Segments/ABLoop.swift \
  SegmentPlayer/Subtitles/SubtitleTrack.swift \
  SegmentPlayer/Subtitles/SubtitleParser.swift \
  SegmentPlayer/Player/PlaybackClock.swift \
  SegmentPlayer/Browser/WatchPresentation.swift \
  SegmentPlayer/Browser/VideoCoverKey.swift \
  Tests/main.swift -o "$work/segment-tests"
"$work/segment-tests"
