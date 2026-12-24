# Video benchmark

This Swag CLI decodes every picture of a stream through `Video.Reader` and prints the elapsed
nanoseconds of the timed rounds. `run.py` generates synthetic 1080p H.264, HEVC, MPEG-2,
MPEG-4 Part 2, VP8 and VP9 streams with FFmpeg (`libx264`, `libx265` and `libvpx` required; `--stream` selects some), runs
the CLI with one runtime worker and single-thread FFmpeg in alternating passes, and prints the best
milliseconds per picture of each side.

Build the CLI from the repository root with the compiler of the active checkout:

```sh
bench=/absolute/path/outside/the/checkout
tools/compiler/swc/.output/release/swc build --module bench/video-benchmark --build-cfg release \
  --out-dir "$bench/bin" --work-dir "$bench/work"
python3 bench/video-benchmark/run.py --exe "$bench/bin/video-benchmark" --work-dir "$bench/corpus"
```

The streams are noisy test patterns, so absolute times differ from camera footage; compare the
ratio and the same machine only. Use alternating passes to separate a change from drift: this
host's single-pass variation is several percent.

The last results are in [reports/results.md](reports/results.md).
