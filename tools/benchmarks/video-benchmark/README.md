# Video benchmark

This Swag CLI decodes every picture of an H.264 or HEVC stream through `Video.Reader` and prints
the elapsed nanoseconds of the timed rounds. `run.py` generates two synthetic 1080p streams with
FFmpeg (`libx264` and `libx265` required), runs the CLI with one runtime worker and single-thread
FFmpeg in alternating passes, and prints the best milliseconds per picture of each side.

Build the CLI from the repository root with the compiler of the active checkout:

```sh
bench=/absolute/path/outside/the/checkout
SWAG_PATH="$PWD/bin" bin/swc build --module tools/benchmarks/video-benchmark --build-cfg release \
  --out-dir "$bench/bin" --work-dir "$bench/work"
python3 tools/benchmarks/video-benchmark/run.py --exe "$bench/bin/video-benchmark" --work-dir "$bench/corpus"
```

The streams are noisy test patterns, so absolute times differ from camera footage; compare the
ratio and the same machine only. Use alternating passes to separate a change from drift: this
host's single-pass variation is several percent.
