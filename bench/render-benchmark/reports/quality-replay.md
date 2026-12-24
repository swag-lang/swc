# Prism rendering quality and regression checks

Compiler: `swc-cpp` 0.1.1194, the version of its sources when this report was added. Not measured again with `swc`.

Produced by [`bench/render-benchmark`](../README.md).

The local companion archive is `../bench/render-benchmark/quality-2026-12-16` relative to the
swc checkout. Copy that entire directory when moving the benchmark. The archive is local to
the workstation. Git carries the [replay tool](../replay_quality.py),
the [generated test-fixture inventory](../../../bin/std/modules/prism/tests/README.md) and this protocol.
The [reference inventory](quality-reference.csv) pins the input and three output hashes
for every view. Fixture paths start at the checkout or, for external variants, at
`scene3d/`. The SHA-256 of the archived `SHA256SUMS` file is
`68148baa175c30df58946a9e2d4b964b3af2f75b3f68aedc1636911941b512ef`.
The images, Unreal project, HDR maps and third-party sample collection stay in the companion
archive. Check the asset licenses before sharing it.

## What to open

- `reports/bilan-2026-12-16/report.html` compares 59 views at the end of the campaign
  (`c0e42bae18`). It has a Prism/Cycles wipe, two camera paths and convergence captures.
  The three `resume-*.png` boards compare each lot's starting point with that final revision.
- `reports/index.html` links to the original per-change comparisons. The older reports use
  their own camera, resolution and settings. The numbers there describe that change in isolation.
- `fixtures.csv` maps archived inputs to Git and FileSamples. The SHA-256 column identifies
  the captured GLB. The tea, silk and foliage tests share binary data between glTF files.
  The olive dish test stores three cameras in a single GLB. Some import variants exist only in
  FileSamples and the archive. Keep `protocols/Night/Inputs` intact to avoid re-exporting any model.
- `reports/bilan-2026-12-16/mesures.csv` gives the reference file for each row and the original
  Prism GPU median. The logs under `measurements` retain the pass timings. Read the
  [open issues](../../../backlog/std.prism.md) before interpreting differences.

## Reproduce the final matrix on Windows

Use Python 3.10 or later with Pillow. Run these commands from the swc checkout with the
trusted local archive. Verification reads the entire archive and recalculates image scores.

```powershell
$archive = '../bench/render-benchmark/quality-2026-12-16'
$replay = 'bench/render-benchmark/replay_quality.py'
python $replay $archive --verify-only
python tools/tool.py compiler --configuration release
python $replay $archive --scene ShadeWarm --scene ShadeBlack --scene RelaySilver
python $replay $archive
```

The replay builds the archived camera driver against the current checkout using `swc.exe`
and `-bc release`. Each invocation prints a new temporary directory containing the captures,
per-view logs and `scores.csv`. Keep that directory with the candidate's commit ID when
triaging a regression. The driver uses 960 × 720, one upload frame and 48 measured frames,
one sample, GI, screen-space effects and antialiasing on, PBR Neutral, local strength zero,
and a neutral color background (0.055 per channel). The input manifest selects the camera.
An authored light list, including an empty one, disables the HDR sky. Otherwise Cannon
Exterior is used at intensity one. Camera pose, FOV, clipping and light data are in
`protocols/Night/Inputs/comparison-inputs.json` and the GLBs.

Mean absolute error is the average absolute difference of all RGB bytes over the entire
image, from 0 to 255. A positive increase means the candidate moved farther from Cycles.
Inspect the separate difference from the previous Prism image too. A bright and a dark
region can change in opposite directions while the Cycles score stays similar.
Repeat noisy views before setting an optional `--max-increase` in RGB units. A threshold
is a local decision, not a universal pass criterion. Time comparisons require the same
hardware, driver, workload and warmed pipelines. The captured timings cover Prism only.

## Investigation map

The issue numbers below refer to `std.prism` unless another owner is named. Each folder
is under `reports/`. Keep the dark or opaque control when comparing a change.

| Area | Boards and controls | Source anchors | Remaining work |
|---|---|---|---|
| Scope defaults, HDR choice, Bistro import | prism-lumen-cycles, bistro, bistro/diagnostic-nanite, bistro/feuillage | 2e813499ce | app.scope.model.009–010 |
| Sky leaks, cascades and contact shadows | bistro/lighting, contacts, gi, macro, materiaux | c22b524320, c5fac8bca7, cf6e63f07a, 7b935fe684, 4a6940da85, a0ba7c4add | 064–065, 071 |
| Reflection horizon and rough metal | silhouettes, forge, forge-arc | ddd30f8d85, bec498831f, 1ec591332f | 065, 074 |
| Dynamic placement, indoor/outdoor transitions and first frames | night, courtyard, startup | aa1340b7ea, 29f482d353, d4f787262f | 066 |
| Cloth, blended geometry, diffuse sheets | fabric, paper, porcelain | d3afb59c42, 4da603c8fe, 9a7e0b5f2e | 067–068 |
| Refraction, exits and clear shells | glass-exits, olive-dish | efee48345b, 77546601a1 | 069–070 |
| Wall visibility, cell scale and sky distance | light-well, depot, beam-visibility, sky-visibility | 4a07173f99, f5e4703ea3, 02cfccf495, 1f24c3f981 | 071–072 |
| Concealed emitters and indirect energy | salon, salon-bounce, Cove and Ribbons | 5a0b48757f, 1a5cd5d89d | 073 |
| Local shadow near plane | studio, workshop | 6627907020 | 075 |
| Reflected sky, strips, spots and indirect coves | periscope, arcade, uplink, relay, black panels | bb17a705c0, 109c15fc93, 3dadc8cfdb, 91ffe02920 | 076 |
| Close foliage and contact | foliage, FernBack and FernDay | 94fe803d4d | 077 |
| Two panes, absorption and filtered shadows | canopy, canopy-linear, pendant, sunroom, dyes, duo | 3fce1dbab3, 85a9672cc0, 5dfe987abb, 67bdb13ae4 | 078 |
| Mesh sampling and optional direct ReSTIR | hall, hall-direct | 9f7949de3b, 9a1e3c50d3 | 079 |
| Compact probe grids | exhibit | b84b4bea33 | 080 |
| Enclosed area lights and visible sheets | shades, shades-visible, ShadeBlack | 15642ddde6, b460c8ed1b | 081 |

## Other renderers and moving cameras

Use a disposable copy of `protocols/Night` for reference generation. Preserve the originals.
The historical scripts also include one-off preparation steps with machine-specific paths.
Do not run preparation scripts over the archive. The replay above uses only the frozen
inputs, benchmark driver and images. The reference renderers are optional for a regression check.

- Blender 5.3.1 Cycles uses the embedded comparison camera and Khronos PBR Neutral.
  From the copy, use `blender -b -P cycles.py -- HallPin` for ordinary scenes. Use
  `papercycles.py` for paper and shades (32 samples, translucent lobe), `gelcycles.py`
  for pendant filters, `dyecycles.py` and `duocycles.py` for volume absorption.
  The latter two use transparent interfaces at unit IOR and Beer–Lambert coefficients.
  For other experimental boards consult their local settings, including `canopy-linear`.
- Unreal 5.9 uses the copied `PrismLumen.uproject`, Config, Inputs, `render-lumen.py`
  and `start-captures.ps1 -SoftwareLumen`. Use a fresh project copy with empty Content
  and Captures directories. Existing captures are skipped. The launcher prints the editor
  PID and log path. Wait for the process to exit and inspect the log and output images.
  The sofa uses LeatherPng for Unreal. Unreal's importer omits diffuse transmission
  on the panels, and its tone curve differs. A black capture is not a GI benchmark by itself.
- `protocols/Night/walk/src/prismbench.swg` records 401 frames at 480 × 360 without
  resetting probes. Use its own module and build script with the same compiler.
  `checkwalk.py final Vestibule Atrium` uses that binary. Compare the stops at indices
  48 and 400, and inspect motion between them. The trajectories cover 16 m and 11.3 m
  each way. `trajets.csv` contains all frames. `convergence.csv` uses independent
  fixed-camera runs, counting the upload frame as image one.

## Test boundaries

Run `python tools/tool.py tests functional -bc release --keep-going` for Windows functional
coverage. It does not exercise the opt-in GPU integrations. For a Vulkan check use
`python tools/tool.py std test prism -bc release --test-tag integration.renderer.vulkan --test-file integration/probeemission.swg`.
Repeat with `probefocus`, `probeocclusion`, `probelightwell`, `probetraversal`,
`globalillumination` and `tracedreflections` as appropriate. The separate 131 × 127
rear-glass equality failure in `integration/transmission.swg` is tracked under 070.
Keep its original comparison intact. The Intel Arc 7D55 driver workaround and its limits
are described in [the ray query report](intel-arc-ray-queries.md).
