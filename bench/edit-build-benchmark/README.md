# Edit-build benchmark

Measures the three builds a developer repeats all day on the standard `core` module, so a
compiler revision that slows one of them down is visible:

| Scenario | What happens before the build |
| --- | --- |
| `clean` | Workspace outputs are removed and the build passes `--rebuild`, which also discards this compiler's machine-code cache |
| `unchanged` | Nothing: the same build again |
| `edit` | The body of one private, non-inline function of `core` changes (`formatShortestGeneral` in `text/dtoa.swg`) |

Each compiler is staged under its own directory with a copy of the same `bin/runtime` and
`bin/std`. A staged copy has its own path and timestamp, which is part of the compiler cache
identity, so two compilers never share machine-code cache entries. Rounds interleave the
compilers and reverse their order every round, so a drift of the host load reaches all of them.

For every build the script records the wall time and the peak resident memory of the compiler
process (`ru_maxrss` from `wait4`), and whether the workspace held outputs before it ran. The
compilers' `info` output and SHA-256 identify them in `results.json`.

```sh
python3 bench/edit-build-benchmark/run.py --compiler base=/abs/old/swc --compiler new=/abs/new/swc \
    --control --rounds 5 --build-cfg release --num-cores 4
```

`--control` stages the first compiler a second time. The spread between the two copies of the
same binary is the noise floor: a difference between revisions smaller than it is not a result.
Compare Release and DevMode compilers in separate runs, since their costs differ by design. Use
`--build-cfg` to select the configuration of the module being built and `--output-dir` to keep the
staged sources, the build log and `results.json` in a chosen directory outside the checkout.

Run it on a quiet host. Pin the run with `taskset` when the host has other work, and keep
`--num-cores` identical across the runs being compared.

The last results are in [reports/results.md](reports/results.md).
