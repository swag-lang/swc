# PDF CPU benchmark

The harness measures PDF open, page load and BGRA rendering separately on Linux. It uses
one Swag worker and measures process CPU time in both engines. The comparison shuffles
pages and engine order with a fixed seed. Each batch starts a fresh process for each
engine and page, runs one warm-up, and keeps the remaining samples. Errors and bitmap
dimensions are recorded alongside the timings.

## Build and run

Run these commands from the repository root with a Release Linux compiler built from
the checkout. Keep the executable, the corpus and the reports in an external directory.
Use Python 3.11 or later with `pypdfium2` installed. Each report records the
loaded PDFium and `pypdfium2` versions.

```sh
export SWAG_PATH="$PWD/bin"
compiler=/absolute/path/to/swc
bench=$(mktemp -d)
python3 -m pip install pypdfium2
"$compiler" build -d "$PWD/tools/pdf-benchmark/src" \
  --module-file "$PWD/tools/pdf-benchmark/module.swg" -n pdfrastercpu -bc release -j 1 \
  --out-dir "$bench/out" --work-dir "$bench/work"
python3 tools/pdf-benchmark/run.py prepare --corpus "$bench/corpus"
python3 tools/pdf-benchmark/run.py compare --corpus "$bench/corpus" \
  --candidate "$bench/out/pdfrastercpu" --side 1200 --batches 3 --samples 2 \
  --output "$bench/1200.json"
```

Pass `--cpu N` to restrict the processes to an allowed logical CPU. Repeat `--file name.pdf`
to select files during download or measurement. `--first-pages` measures the first listed
page for each selected file. Build a second driver from an earlier checkout to pass its
executable as `--baseline`. Keep the selected CPU, PDFium build, size and sample counts
consistent when comparing reports.

## Corpus

The manifest has pinned URLs and SHA-256 digests for 140 public PDFs. The three FileSamples
PDFs are optional. Add their directory with `prepare --filesamples /absolute/path`.
The manifest also recognizes six optional generated controls. Recreate the two JPEG
2000 PDFs with `python3 tools/pdf-benchmark/prepare_jpx_fixtures.py /absolute/path`,
then use `prepare --local-fixtures /absolute/path` to add them to the corpus.

The report contains medians, raw phase durations in nanoseconds, bitmap dimensions and
checksums. The report flags differences in the presence of ink on a 32 by 32 sample grid.
Compare checksums between Swag builds to detect raster changes. Review pixels
separately when comparing visual output with PDFium. A successful timing alone can also
cover a fallback path, so check the returned object and ink counts when adding a case.
