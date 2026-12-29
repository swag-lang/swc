# Prism host scheduling replay

The replay compares synchronous `Renderer.renderViews` with `Renderer.scheduleViews` in a
host task graph. Both paths start after the same simulation commit. They share the runtime
pool with independent route jobs and submit from the caller thread.

Each tick computes the next targets for 8,192 bodies in eight animation partitions. Each
physics partition springs toward its animation targets and writes only its own bodies.
The commit publishes one in eight placements to the render world. Twelve route jobs
each score 16,384 cells and can finish independently. Prism records a main view every tick
and a small second view every sixth tick. The recording device measures host work without
driver or GPU execution.

## Run

Build the checkout's Release compiler. From the repository root, run the replay on a quiet
host with a fixed CPU set.

```sh
taskset -c 0-3 python3 bench/render-benchmark/host/run.py \
  tools/compiler/swc/.output/release/swc /tmp/prism-host-replay \
  --workers 3 --rounds 8
```

The runner writes the build log and samples to the output directory. Each round discards
32 warm-up ticks per mode and samples 144 ticks. It reverses the mode order on alternate
rounds. For each tick it checks that the modes record the same indexed instance count and
finish with matching position and route-cost totals. List counts are recorded and may
vary with the scheduler. Each result is the median of the individual runs' p50s or p99s.

- Animation delay is the largest interval from the release job to the start of an
  animation partition on that tick.
- Physics delay is the largest interval from the end of an animation partition's work
  to the start of its physics partition.
- Simulation ends when the commit publishes the placements.
- Render tail spans the commit through the CPU observation of completed submissions.
- Whole tick spans release through the completion of both the rendering and route jobs.

The two delay metrics include handoff overhead from the prerequisite job. The worker
ceiling limits the runtime pool. The report gives the observed worker count. The shared modes compare Prism allowances of
one, two and the default, with a second default run at background priority. This workload
makes scheduling effects repeatable and has no GPU or presentation timings.

## Native scheduling

Use `--native-scheduling` to run the same tick and worker-allowance sequence on headless Vulkan.
The runner enables the view and partition traces, compares simulation totals and direct-draw
instance counts within the Vulkan run, and checks that every view returns its expected submission
serial. It retires the tickets after joining the host graph, before reusing the targets. The CPU
measurements end before the ticket wait.

```sh
taskset -c 0-3 python3 bench/render-benchmark/host/run.py \
  tools/compiler/swc/.output/release/swc /tmp/prism-native-host \
  --native-scheduling --workers 3 --rounds 4
```

The native table measures time from the simulation commit to three events. The last list
recorded is the latest end of a command-list recording job across the batch. The recording
scope closes in the submission job, after any delay dispatching that job. Ticket observation
includes the host graph join and any remaining GPU work. The logs keep all three intervals
for each sample. Earlier traces include the scope end and ticket observation. Set
`SWAG_PRISM_VALIDATION=1` to also check for validation messages.

Two Release rounds on Lavapipe with validation enabled used four pinned EPYC 7763 logical CPUs,
three runtime workers and two software raster workers. The two mode orders matched 1,440 measured
ticks and recorded no validation failures. These are medians of run p99s, in milliseconds.

| Mode | Simulation | Animation dispatch | Render tail | Recording scope end | Tickets observed |
| --- | ---: | ---: | ---: | ---: | ---: |
| Standalone | 2.58 | 1.06 | 23.68 | 23.08 | 44.66 |
| Shared one | 5.72 | 1.22 | 32.65 | 24.51 | 45.17 |
| Shared two | 7.70 | 1.73 | 30.37 | 26.76 | 64.99 |
| Shared automatic | 4.51 | 1.28 | 26.40 | 25.59 | 72.73 |
| Shared background | 7.21 | 1.41 | 57.64 | 40.90 | 67.05 |

## Paired submission comparison

```sh
python3 bench/render-benchmark/host/run.py \
  tools/compiler/swc/.output/release/swc /tmp/prism-submit-pairs \
  --compare-submission-executors --workers 3 --worker-occupancy 50
```

A block runs caller, executor, executor and caller controls in that order. The first pair
runs the scheduling modes forward and the second reverses them. Each run warms for 120 ticks
and measures 600 ticks per mode. The comparison defaults to one block and zero held workers.
Add `--native-scheduling` for headless Vulkan or `--changing-allowance` for the varying quota.
Every run has its own `compare-*.log` file.

The report matches simulation totals and indexed instance counts at each mode and tick. It
also counts differences in submission counts. The host tick ends at the task-graph join.
Whole-tick differences subtract the caller measurement from its paired executor measurement
before calculating percentiles. Native timing starts at simulation commit and includes the
last list recorded, recording scope end, last submit scope end, graph join and ticket
observation. The paired native tables compare the intervals between those boundaries on
the same ticks, with separate rows for ticks that draw only the main view and ticks that
also draw the map. The final column compares the full commit-to-observation interval.
The host observes the tickets after joining the graph and waiting for their uses. The view
tables separate ready-to-start delay from CPU submission work. Standalone frames control
for timing variation because they use the same path in both runs.

The `host submit boundary` row carries the mode, tick, last submit scope end and graph join,
in nanoseconds from simulation commit. Earlier logs can be read with their recorded
boundaries.

## Occupied host workers

Use an extended scheduling replay to hold a fixed number of pool workers while the
simulation, route jobs and rendering share the remaining workers.

```sh
for share in 0 50 90; do
  taskset -c 0-10 python3 bench/render-benchmark/host/run.py \
    tools/compiler/swc/.output/release/swc "/tmp/prism-occupancy-$share" \
    --workers 10 --rounds 4 --worker-occupancy "$share"
done
```

The held jobs wait on an event for the whole replay. The remaining workers run the same
route work on each tick. The example uses eleven logical CPUs. The held share is rounded
down to whole workers, and the report gives the observed count. Each mode discards 120
warm-up ticks and measures 600 ticks per round. The report gives the median of run p50,
p95 and p99 for each delay. The replay compares simulation and recorded draw totals on
every measured tick.

On an EPYC 7763 cloud worker with four pool workers and a four-CPU quota, four Release
rounds per share matched 36,000 measured ticks across the five scheduling modes. The
90% setting held three of four workers. Times below are in milliseconds. Simulation
and render tail use p99. Whole tick gives p50, p95 and p99.

| Held workers | Mode | Simulation p99 | Render tail p99 | Whole tick |
| ---: | --- | ---: | ---: | ---: |
| 0/4 | Standalone | 1.44 | 2.95 | 1.43 / 1.92 / 4.06 |
| 0/4 | Shared default | 2.45 | 5.21 | 1.41 / 2.11 / 6.41 |
| 2/4 | Standalone | 2.15 | 5.32 | 1.68 / 3.01 / 6.93 |
| 2/4 | Shared default | 1.22 | 1.43 | 1.54 / 1.86 / 3.18 |
| 3/4 | Standalone | 2.24 | 3.03 | 1.80 / 3.22 / 5.08 |
| 3/4 | Shared default | 1.50 | 1.52 | 2.13 / 2.38 / 3.51 |

## Changing worker allowance

Use `--changing-allowance` to add a hosted mode that rotates through one, two and the
automatic allowance every five ticks. A run uses the same workload and view cadence for
the five fixed controls and the changing mode. It warms up for 120 ticks and measures 600
ticks per mode. Each five-tick block is shorter than a 12-observation tuning epoch, so
the changing mode accumulates observations for each allowance across several blocks.

```sh
taskset -c 0-3 python3 bench/render-benchmark/host/run.py \
  tools/compiler/swc/.output/release/swc /tmp/prism-allowance \
  --workers 3 --rounds 4 --changing-allowance --worker-occupancy 50
```

The runner checks the allowance sequence as well as equivalent indexed work and simulation
totals on each tick. The log records the requested allowance and its effective count after
capping it by the pool size plus the caller. A requested zero selects that full count.
`--worker-occupancy` holds a share of the same pool throughout the replay. The report gives
the median of run p50, p95 and p99 for each delay.

Four Release rounds per occupancy on an AMD EPYC 7763 used four logical CPUs and three
pool workers. All 28,800 measured ticks matched the simulation and indexed instance totals.
Times below are in milliseconds. Simulation and render tail use p99. Whole tick gives
p50, p95 and p99.

| Held workers | Mode | Simulation p99 | Render tail p99 | Whole tick |
| ---: | --- | ---: | ---: | ---: |
| 0/3 | Shared two | 1.41 | 2.27 | 1.41 / 1.95 / 3.47 |
| 0/3 | Shared automatic | 1.89 | 4.32 | 1.53 / 2.80 / 5.28 |
| 0/3 | Shared changing | 2.35 | 4.41 | 1.57 / 2.88 / 5.76 |
| 1/3 | Shared two | 1.08 | 1.37 | 1.62 / 1.96 / 2.33 |
| 1/3 | Shared automatic | 1.68 | 2.59 | 1.55 / 2.63 / 4.04 |
| 1/3 | Shared changing | 1.61 | 2.62 | 1.56 / 2.24 / 3.73 |

The matched-tick tables compare each allowance used by the changing mode with its fixed control.
Both columns use the same tick indices and therefore the same simulation phase. The effective
allowance includes the caller and reflects the runtime ceiling, including when some pool workers
are held. The main table still reports every sampled tick for each mode.

Two Release rounds on four logical CPUs with one of three workers held matched 7,200 simulation
and drawing samples across the six modes. Each matched comparison used 400 ticks per mode. The
median of the whole-tick p99s, in milliseconds, was as follows.

| Requested allowance | Fixed | Changing |
| --- | ---: | ---: |
| One | 2.42 | 10.32 |
| Two | 9.73 | 4.25 |
| Automatic | 3.26 | 3.41 |

## View preparation trace

Run a scheduling round with `--trace-views` to include phase times for each sampled tick
containing two views. Each `host stages` line contains the mode index, host tick, view index, submission
serial, start of camera setup, end of culling, view entry and end of submission. The last
four values are monotonic milliseconds on a common clock, so they can be compared across views.

The two-view table counts how often map culling finishes by the main view's submission. It reports
map cull-to-entry time and main-submit-to-map-entry time separately on the same ticks. The second
interval is negative if the map enters before the main submission completes. The runner matches
both stage rows and their submission serials for every sampled tick containing the map.

The two Lavapipe rounds above captured 240 two-view ticks. In every case, map culling finished by
the main submission. With the automatic host allowance the map's cull-to-entry p50 and p99 were
2.26 and 6.65 ms. The interval beginning at main submission was 20.6 µs at p50 and 25.7 µs at p99.

The same option emits a `host partition` row for each measured tick and simulation partition.
It lists the mode, tick and partition, then the ready, start and end timestamps of animation
and physics. The timestamps use the frequency in `host clock`. A `host workers` row lists the
same mode, tick and partition, followed by the animation and physics thread IDs.

The partition report takes the maximum ready-to-start delay in each tick and sums the
start-to-end intervals across the eight partitions. It gives the median of run p50, p95 and
p99 for animation and physics. The worker table counts partitions whose physics job ran on
a different thread from their animation job. Trace rows cover the fixed modes and the
optional `--changing-allowance` mode.

Four Release rounds per occupancy on an AMD EPYC 7763 used four logical CPUs and three
pool workers. The trace covered 230,400 partitions across all modes, with matched simulation
and indexed instance totals. The changing allowance gave these p95 times in microseconds.

| Held workers | Animation dispatch | Physics dispatch | Animation work | Physics work | Thread changes |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 0/3 | 649.6 | 27.0 | 181.4 | 155.1 | 1,502 / 19,200 |
| 1/3 | 771.9 | 26.3 | 191.3 | 147.8 | 732 / 19,200 |

Each `host recording` row identifies the mode, host tick, view, submission serial, timed
command-list pieces, dropped profiler jobs, the largest ready-to-record delay, and total
recording CPU time for the timed pieces. Times are in microseconds. The delay spans a
piece becoming runnable through the start of its recording measurement. The CPU total
adds work across workers, so pieces recorded in parallel can add up to more than the
elapsed recording span. Rows with zero timed pieces have no readiness sample. The
standalone control uses a separate task graph, and single-list views record in place.

The command recording table groups frames by scheduling mode and view. It counts timed
frames and command-list pieces, frames without readiness samples, and incomplete captures
with dropped profiler jobs. The dispatch and CPU columns give the median of run p50, p95
and p99 across complete frames with a readiness sample.

The `host submission` rows identify the same view serial and report where the submission job
ran, dropped profiler jobs, ready-to-start delay and CPU time within `submit`. Add
`--submission-executor` to pin hosted views to a dedicated executor. Run with and without
this option at the same worker ceiling and occupancy to compare the two paths. The trace
counts complete and incomplete frames by view. Standalone frames report submit work but
have no readiness sample. All timings in the submission table are microseconds.

The eight scheduling rounds above supplied 33,600 view submissions. Hosted modes supplied
28,000 complete timed views and 84,000 timed lists. The standalone control supplied 5,600
untimed views. The changing allowance had these p95 times in microseconds.

| Held workers | Main dispatch | Main CPU work | Map dispatch | Map CPU work |
| ---: | ---: | ---: | ---: | ---: |
| 0/3 | 72.0 | 35.9 | 43.5 | 8.6 |
| 1/3 | 64.6 | 39.6 | 39.6 | 7.3 |

The prediction table uses the lists left in the graph by the final view on each sampled tick.
Their stored scheduling estimates come from the layout of those exact lists. Observed CPU work
sums recording time and native command translation where the device reports it. Median error is
observed work minus the prediction. Absolute error uses p95. The observed-work columns also
include timed lists whose estimates are still zero.

Two recording-device rounds with one worker held compared 14,400 mature list estimates and
recorded another 7,200 output lists with a zero prediction. In the changing mode, absolute error
p95 for forward recording was 19.0 µs in the main view and 2.2 µs in the map. One validation-enabled
Lavapipe round collected 2,160 lists. The 720 output lists with zero predictions took a pooled
median of 68.8 µs to record and encode, with p95 at 150.4 µs.

## Sparse world replication

This replay places 128 live instances at the high end of pre-sized worlds with 131,072 or a
million slots. It publishes the same source to one, two or four independent CPU mirrors.
It measures publication of all packets and receipt by all mirrors as separate stages, with
every packet ready before receipt starts.

```sh
taskset -c 0 python3 bench/render-benchmark/host/run.py \
  tools/compiler/swc/.output/release/swc /tmp/prism-sparse-world \
  --scenario sparse-world --workers 1 --rounds 8
```

Each round measures one cold snapshot per case. Warm frames alternate a move at the highest
slot with 128 moves in scattered order. The replay discards eight ticks of each edit size
and measures 100 more. It verifies live handles, transforms and cursor agreement after
receipt. The warm check also compares the ordered journal on every mirror against the source.

Reserved bytes cover the slot columns and change ring of the source and all mirrors. Cold
payload covers the copied entries of those columns and the ring. Delta payload counts the
slot records and ordered entries carried by the packets. The cold table gives medians
across rounds. The delta table gives the median of run p50, p95 and p99 for each stage.

Eight Release rounds on one AMD EPYC 7763 logical CPU verified 48 cold snapshots and
9,600 warm samples. At one million slots, the source and each mirror held 217.23 MiB
in the measured columns and ring. Warm timings below use the 128-edit frames.

| Mirrors | Cold payload MiB | Cold publish ms | Cold receive µs | Warm publish p95 µs | Warm receive p95 µs |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 217.23 | 82.58 | 1.99 | 3.9 | 2.8 |
| 2 | 434.45 | 164.67 | 3.20 | 7.6 | 5.9 |
| 4 | 868.90 | 483.53 | 4.31 | 17.4 | 14.4 |

The one-edit frames carried 244 bytes per mirror. At 131,072 slots, a mirror held
28.38 MiB in the same columns and ring. The four-mirror cold publish median was 40.60 ms.

### Sparse mirror reader cadence

Add `--sparse-reader-cadence` to poll four CPU mirrors every 1, 2, 4 and 8 source
ticks in the same replay. The source alternates between one edit and 128 scattered
edits. It attempts publication to all four mirrors before any reader polls. Each
handoff can retain two unread packets. When both are pending, the next successful
publication carries the edits since the previous accepted packet.

The replay skips eight warm ticks and measures 128 more per world size. For every
accepted packet it checks the ordered journal and current records. On every poll
it checks the received tick, cursor, journal and transforms. After the last tick
it publishes once more to each mirror that still trails the source and checks that
all four mirrors match, including the live handles at high slots.

Peak age is the largest difference between the source tick and the latest applied
tick after the scheduled polls. Publish timings distinguish accepted packets from
full queues. Receive timings include all packets drained on that poll. Recovery
measures one extra publication and receipt with no new edits.

Four Release rounds on one AMD EPYC 7763 logical CPU verified 4,096 measured
publication attempts and 16 final catch-ups. At one million slots:

| Reader period (ticks) | Accepted | Full | Peak age (ticks) | Peak delta (bytes) | Publish p95 µs | Receive p95 µs |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 128 | 0 | 0 | 31,232 | 4.1 | 2.9 |
| 2 | 128 | 0 | 1 | 31,232 | 4.0 | 3.9 |
| 4 | 64 | 64 | 5 | 31,240 | 4.5 | 6.8 |
| 8 | 32 | 96 | 13 | 32,272 | 12.4 | 7.6 |

Counts are per round. Timings are the median of run p95 for accepted publications
and scheduled receipts. The two lagging mirrors were two and six ticks behind
after the last poll. Their final catch-up copied 31,236 and 32,268 bytes.

## View families

The recording-device replay submits one, two, four or eight views of the same 8,192
placements. The fixed-total layout divides a 128 × 128 pixel budget among the views. The
fixed-per-view layout uses 128 × 128 pixels for each. View modes compare independent cameras,
the same cameras submitted in reverse, a chain where each view samples the previous target,
and independent cameras with the same overlay object. All modes submit the same indexed work
and finish with increasing serials. The view chain and shared overlay add their own recording
work. The two independent orders match each camera's projection and ordered draw identities
after the measured batches. Every submission report is also checked against its logical camera.

```sh
taskset -c 0-3 python3 bench/render-benchmark/host/run.py \
  tools/compiler/swc/.output/release/swc /tmp/prism-host-family \
  --scenario family --workers 3 --rounds 4
```

Add `--native-family` to replay the same camera sets and workloads on headless Vulkan.
Set `SWAG_PRISM_VALIDATION=1` and `VK_LAYER_VALIDATE_SYNC=1` to check synchronization with
Khronos validation. The native replay collects 60 samples per case after the same warm-up.
It waits on each view report after timing CPU submission, then checks the corresponding
profiler samples. **Tickets observed** measures from batch start until the host has observed
all those tickets, including CPU submission and the waits. **Parallel list translations**
is the native encoder's count of lists translated in parallel. Native comparisons check the
device's direct draw instance count within each view count and viewport layout.

Each recording-device round discards 12 warm-up frames and records 100 samples for each case. Alternate
rounds reverse the case order. The table gives the median of the runs' p50, p95 and p99
in microseconds, the median list count and the maximum transient heap size reported by
the recording device.

- Batch time covers the CPU call through the last view's submission report.
- Cull to entry measures from the end of culling to acquisition of the shared renderer state.
- Submit to next entry measures the interval from a view's submission to the next view's entry.
- Early culls counts the share of secondary views whose culling ended before the immediately
  preceding view submitted. Both interval columns use the maximum among those views per batch.

Four Release rounds on an AMD EPYC 7763 cloud worker used four logical CPUs and three
runtime pool workers. The 8,000 sampled batches matched indexed work across the modes.
Each view sees the same number of placements at either viewport size. Increasing the
view count increases total draw work, even at a fixed pixel budget.

The fixed-total layout produced these timings. Batch and interval columns are p50 /
p95 / p99 in milliseconds.

| Views | Mode | Batch | Cull to entry | Submit to next entry | Early culls |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1 | Independent | 0.64 / 1.93 / 4.21 | — | — | — |
| 2 | Independent | 1.35 / 3.03 / 6.62 | 0.60 / 1.49 / 2.69 | 0.10 / 0.24 / 0.48 | 97.5% |
| 4 | Independent | 2.40 / 4.98 / 5.61 | 1.63 / 4.04 / 4.82 | 0.12 / 0.76 / 2.10 | 99.4% |
| 8 | Independent | 5.31 / 10.81 / 16.44 | 4.21 / 8.94 / 13.26 | 0.18 / 1.55 / 2.71 | 99.7% |
| 8 | Producer chain | 5.01 / 11.67 / 16.72 | 4.09 / 10.19 / 10.84 | 0.16 / 1.41 / 2.39 | 99.7% |
| 8 | Shared overlay | 5.39 / 11.74 / 13.92 | 4.25 / 10.01 / 12.27 | 0.18 / 1.47 / 2.46 | 99.6% |

At fixed size per view, the eight-camera batch medians were 4.67, 4.87 and 4.54 ms in the
same mode order. Every case used a peak transient heap of 1 MiB. The shared overlay added
one recorded list per view. The replay measures the CPU handoff and submission reports
with a recording device.

A later comparison ran four Release rounds each with one and three workers for 20,800
measured batches. The forward and reverse runs matched 224 pairs of per-camera projections
and ordered draw lists. For eight cameras at fixed total pixels, batch p95 was 7.81 ms forward
and 5.27 ms reversed with one worker, and 4.90 ms forward and 5.19 ms reversed with three.
At fixed per-view size, p95 was 5.27 and 5.30 ms with one worker and 5.06 and 5.39 ms with
three. Both orders held the eight-camera peak heap at 1 MiB and submitted 24 lists per batch.

## Secondary view cadence

The cadence replay drives a 60 Hz main view, four 15 Hz monitors with staggered starts and
one 5 Hz map for 360 host ticks. It compares drawing every visible view with admitting the
main view and up to two due secondary views per tick. The scheduler chooses the due feed
whose displayed sample expires first. Secondary capacity is zero for two ticks so the replay
can observe missed refreshes and stale outputs.

```sh
python3 bench/render-benchmark/host/run.py \
  tools/compiler/swc/.output/release/swc /tmp/prism-host-cadence --scenario cadence
```

The recording device makes submitted work available at the next simulated display tick.
Add `--native-cadence` to run a headless Vulkan device at 60 Hz and poll its submission
tickets. Each feed has two targets. It keeps the last completed output while the next draw
uses the other target. A feed with work still in flight cannot start another draw.
Sample age is the number of ticks since the host tick carried by the completed submission. A missed refresh means an
active feed was due at its configured cadence and had no submission that tick. A stale tick
has a displayed sample older than the feed's maximum age. An unavailable tick has no valid
sample. The counters exclude time when a feed is invisible.

One monitor is suspended for 120 ticks. On resumption the host resets the view's history,
cuts its camera to another location and waits for the first new output before sampling it.
The host passes the elapsed time since the last draw to each scheduled view. The native run
warms its pipelines before timing. It uses a headless presentation clock and counts readiness
from tickets. It excludes window composition and scanout.

Add `--cadence-gaps` to skip host wakes at ticks 48 through 51 and 216 through 218.
Simulation tick numbering carries across the gaps. A visible feed that was due on a
skipped tick counts a missed refresh. Sample age is measured at the wakes where the host
can observe a completed submission. The resumed feed must sample a ticket accepted after
its camera cut even when competing feeds draw first.

With these seven skipped wakes, the recording-device control makes 353 main submissions,
and the oldest observed main sample is five ticks old. Cadence admits 358 secondary
submissions, compared with 1,645 at full rate. Secondary stale samples rise from four to
23. Three Lavapipe runs also admit 358 secondary submissions each. The main view
submits 348 to 353 times with cadence, with oldest sample age of five ticks in each run.

Add `--cadence-contention` to align the secondary deadlines and allow one secondary view
per host wake. The replay compares choosing the first due feed in declaration order with
choosing the due feed whose current output expires first. Both policies use the same
60 Hz main view, monitor and map periods, pause, camera cut and capacity limits. This case
also accepts `--cadence-gaps` and `--native-cadence`.

With the recording device and no gaps, expiry order reduces the map's oldest sample from
152 to 13 ticks and its unavailable time from 100 to five ticks. The four monitors together
have 85 stale ticks, up from 12, and the map falls from 140 to 18. The main view presents
with the same one-tick maximum age. With skipped host wakes the map's oldest sample falls
from 152 to 16 ticks, and the main view reaches five ticks under both policies.

Add `--cadence-budget-pause` to suspend paced secondary submissions for ticks 240 through
263. The main view continues to receive every host wake. The second table counts draws in
that window and measures ticks from budget restoration to the first observed sample from a
new draw. A dash means no fresh sample was observed before the replay ended. The full-rate
control continues issuing secondary draws during the same window.

Add `--cadence-budget-bursts` to compare one slot per wake with two slots every other
wake. The two-slot schedule starts on the second wake in the alternate-wake case and on the
first wake in the aligned case. All three schedules align secondary deadlines and admit the
feeds whose current output expires first. The budget table reports slots offered and views
admitted. This option combines with `--cadence-budget-pause` and `--cadence-gaps`.

With the 24-tick pause on the recording device, all three schedules offer 336 slots and admit
316 secondary draws. Main submits all 360 frames and its oldest sample stays one tick old.
Regular slots, alternate bursts and aligned bursts miss 281, 360 and 199 secondary refreshes,
respectively. Aligning the bursts reduces map recovery from six ticks to five. Both burst
schedules draw 26 map frames and leave the map stale for 50 ticks. Regular slots draw 28 map
frames with 39 stale ticks and the same five-tick recovery as aligned bursts. Skipped wakes
can remove unequal numbers of slots, and the budget table reports the slots actually offered.

Use `--cadence-recovery-bursts` to concentrate capacity around the end of the 24-tick pause.
All three policies offer eight secondary slots across ticks 264 through 271 and use earliest
expiry. One slot per wake spreads the budget evenly. The burst policies offer two slots per
wake in the first or last four wakes of that window. They offer one slot per wake after the
window. The recovery table reports the first fresh sample for each feed, including the last
feed to recover. `--cadence-gaps` applies the same earlier skipped wakes to all three budgets.

## Reconciling view requests at presentation

```sh
python3 bench/render-benchmark/host/run.py \
  tools/compiler/swc/.output/release/swc /tmp/prism-view-retirement --scenario view-retirement
```

This recording-device replay drives a 60 Hz simulation and wakes the presenter at 30,
60 or 120 Hz. After 120 warm-up ticks it checks another 600 simulation ticks per case.
The steady control issues one request per simulation tick. The burst case replaces a
pending request and delays a copy completion once every 12 ticks. The view then sees
two completed copies in the same poll. The presenter takes the latest CPU image on each
wake and otherwise keeps displaying the last one.

The replay accounts for every request serial through `View.status` and `View.takeFrame`.
It checks that each serial is presented once, replaced before drawing, skipped in a batch
of completed copies, or published and replaced before the presenter takes it. Delay is
measured from the request to presentation in simulated
1/120-second steps. The recording device controls copy completion explicitly, and the
replay exercises CPU publication and presentation without running a renderer or a window.

Add `--retirement-stalls` to suspend view admissions for three simulation ticks every
12 ticks. Two requests arrive before the first admission after each stall. The replay
matches every replacement edge in the capture to the new request's timestamp, including
two replacements between status reads. Each presented image is matched to its host
notification and to the first request in its replacement chain.

Each presentation rate checks 650 requests and 50 complete chains of four replacements.
The newest request arrives one half-tick before presentation, and the first request in its
chain arrives seven half-ticks before presentation. At 30 Hz, 50 presentation wakes keep
the previous image and 250 wake with a new one. The 60 and 120 Hz cases each present 450
new images.

## Final minimap frame after simulation stops

The native Vulkan replay fills both available world packets before the final producer call.
A minimap reader resumes, drains the two old ticks and either keeps its mirror or replaces
it after the final delta is queued. A replacement discards that delta and receives a full
snapshot of the same tick. The two paths verify the final camera, origin revision and the
world's 1,024 placements, including 64 changed transforms. No later simulation update or
render request arrives before the presenter takes the final image.

```sh
taskset -c 0-3 python3 bench/render-benchmark/host/run.py \
  tools/compiler/swc/.output/release/swc /tmp/prism-host-handoff \
  --scenario handoff --workers 3 --rounds 8
```

The 48 × 48 headless view uses Vulkan's selected adapter. Set `SWAG_PRISM_VALIDATION=1`
for a separate run with the Khronos validation layer. Each round discards eight warm-up
samples per mode and times 100 paired samples, alternating which mirror mode runs first.
Each table cell gives the median of the runs' p50 and p99 in microseconds.

- Receipt begins when the reader resumes and ends when the final snapshot is applied. The
  waiting reader yields while polling for published packets, with no scheduled polling delay.
- Render submission covers the CPU call that submits the minimap and returns its report.
- Presentation begins at render return and includes the target transition, the final graphics
  wait and taking the completed image from the same-device exchange. This measures a headless
  presenter's access to the borrowed image. It excludes window composition and scanout.

Eight Release rounds on Mesa Lavapipe used an AMD EPYC 7763 cloud worker pinned to four
logical CPUs and three runtime pool workers. The modes completed all 1,600 timed samples.
A separate 200-sample run passed with Vulkan validation enabled.

| Mode | Receipt | Render submission | Presentation |
| --- | ---: | ---: | ---: |
| Keep mirror | 82.6 / 647.9 | 557.5 / 3,182.3 | 2,293.4 / 7,929.9 |
| Replace mirror | 101.4 / 1,488.8 | 550.0 / 4,235.9 | 2,238.8 / 11,672.1 |

The full resend raised median receipt by 18.8 µs. Render submission medians differed
by 7.5 µs and presentation medians by 54.6 µs on this software Vulkan device.

## Publishing transforms from simulation

This fixed-step replay animates 32,768 bodies across eight partitions. Each physics job
integrates its own bodies for four spring substeps and records the ones that moved. Two
independent route jobs compete for the same workers. The caller publishes transforms and
Prism records one view on a recording device. The dirty density switches between 1%, 13%,
50% and 100% every eight ticks.

```sh
taskset -c 0-3 python3 bench/render-benchmark/host/run.py \
  tools/compiler/swc/.output/release/swc /tmp/prism-host-transforms \
  --scenario transforms --workers 3 --rounds 8
```

Each mode warms up for 32 ticks and samples 64 ticks per density. Alternate rounds reverse
the mode order. Individual writes construct matrices on the caller and publish each edit.
The caller column builds the same rows on the caller and publishes the batch. The worker
column builds complete rows during physics. The caller copies those preallocated slices
into a reusable ordered column and publishes the batch. The runner compares the transform
checksum, indexed instances, route results and journal count on every matched tick.

Simulation runs from release through the start of the caller commit. Commit includes any
column construction or copying on the caller and the world updates. Whole tick also
includes route jobs and CPU rendering. The report gives median run p50 and p99 and the
median publication throughput over each density's ticks. At 64 ticks per density, the
nearest-rank p99 is the slowest tick in that round.

Every publication writes one journal row for each changed slot. Individual calls perform
one atomic journal increment and three atomic operations for the placement and depth
revisions per edit. A nonempty batch replaces these with one journal store and three
revision operations for the whole column. These counts follow the world publication
code and exclude task scheduling. The replay verifies the journal and depth revision
advances directly.

Eight Release rounds on an AMD EPYC 7763 pinned to four logical CPUs with three runtime
workers matched all 6,144 measured ticks. Times below are in milliseconds. Each cell
gives the median of the runs' p50 and p99.

| Density | Mode | Simulation | Commit | Whole tick | Commit million edits/s |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1% | Individual | 0.28 / 1.06 | 0.05 / 0.18 | 2.15 / 5.17 | 6.34 |
| 1% | Caller column | 0.29 / 1.30 | 0.05 / 0.12 | 2.07 / 4.48 | 6.88 |
| 1% | Worker column | 0.30 / 1.09 | 0.05 / 1.65 | 2.11 / 7.74 | 7.16 |
| 13% | Individual | 0.31 / 1.99 | 0.83 / 2.75 | 3.87 / 8.40 | 5.16 |
| 13% | Caller column | 0.32 / 0.67 | 0.56 / 1.62 | 3.58 / 13.55 | 7.60 |
| 13% | Worker column | 0.33 / 1.42 | 0.49 / 1.98 | 3.45 / 8.44 | 8.65 |
| 50% | Individual | 0.36 / 1.63 | 2.04 / 4.90 | 5.87 / 32.58 | 8.04 |
| 50% | Caller column | 0.38 / 2.35 | 1.22 / 3.31 | 5.04 / 21.41 | 13.43 |
| 50% | Worker column | 0.40 / 1.71 | 1.00 / 3.71 | 4.86 / 24.17 | 16.40 |
| 100% | Individual | 0.42 / 2.04 | 4.04 / 17.71 | 8.93 / 26.60 | 8.11 |
| 100% | Caller column | 0.44 / 2.57 | 2.37 / 6.51 | 7.29 / 15.65 | 13.80 |
| 100% | Worker column | 0.53 / 1.71 | 1.96 / 3.90 | 6.99 / 12.57 | 16.69 |

Worker assembly raises the dense median simulation time by 0.11 ms and saves 2.08 ms
from the caller's publication. At 1% it leaves the median close to individual writes and
raises the observed tail. The caller column shows a lower p99 at 1% and 50% in this run.

Eight more rounds set `--workers 1` and matched all 6,144 samples again. At 100% density,
individual writes, caller columns and worker columns all showed a whole-tick p50 between
9.54 and 9.83 ms. The worker-column whole-tick p99 rose from the individual path's
18.64 ms to 38.49 ms. With one worker at 13% density, the worker column saved 0.26 ms in
median whole-tick time and 1.38 ms at p99. The worker ceiling and density both affect the
choice of where to assemble the column.

## Discovering affected rigs

The CPU replay drives 1,024 rigs with 32 joints each, either with one skin per rig or with
32 rigs sharing each skin. Both layouts use the same joint transforms and limits. A host
animation job updates the joints, the caller refreshes the render world, and two independent
route jobs compete for the same workers. The load switches between an unrelated node, the
last joint of one group, the last joint of every group, and the last 16, 24 or 32 joints of
every group. The runner matches joint palettes, bounds, journal counts and route results
between layouts for all 192 measured ticks per layout and round.

```sh
taskset -c 0-3 python3 bench/render-benchmark/host/run.py \
  tools/compiler/swc/.output/release/swc /tmp/prism-host-deformation \
  --scenario deformation --workers 3 --rounds 8
```

The report measures full extraction separately from refresh and whole-tick timing. It also
measures extraction of 10,000 rigs sharing one 100-joint skin. Index bytes cover the allocated
joint offsets and entries and the groups and node lists used by shared skins, excluding the
palettes and the per-node refresh stamps common to both implementations.

| Layout | Previous joint entries | Grouped joint entries | Previous index bytes | Grouped index bytes |
| --- | ---: | ---: | ---: | ---: |
| 1,024 unique skins | 32,768 | 32,768 | 139,272 | 139,272 |
| 32 shared skins | 32,768 | 1,024 | 139,272 | 16,904 |
| One shared skin, 10,000 rigs | 1,000,000 | 100 | 4,040,408 | 80,824 |

Eight paired Release rounds on an EPYC 7763 pinned to four logical CPUs with three runtime
workers matched all 6,144 sampled ticks. Fresh extraction medians for the 1,024-rig shared
layout were 4.77 and 3.25 ms. At 10,000 rigs they were 143.01 and 149.00 ms. The unique
layout's extraction medians were 4.79 and 4.59 ms. Times below are milliseconds, using the
median of round p50 and p99. Each round's p99 is its slowest tick for that load.

| Skin layout | Load | Previous refresh | Grouped refresh | Previous tick | Grouped tick |
| --- | --- | ---: | ---: | ---: | ---: |
| Unique | Sparse | 0.06 / 0.31 | 0.06 / 0.13 | 0.21 / 1.73 | 0.25 / 1.46 |
| Unique | Last joint each | 1.95 / 4.60 | 2.04 / 3.93 | 2.11 / 4.78 | 2.21 / 4.19 |
| Unique | All | 2.09 / 4.81 | 2.18 / 5.71 | 2.25 / 4.96 | 2.33 / 5.85 |
| Shared | Sparse | 0.06 / 0.14 | 0.06 / 0.30 | 0.22 / 1.22 | 0.23 / 1.80 |
| Shared | Last joint each | 1.99 / 3.91 | 1.98 / 5.71 | 2.17 / 4.08 | 2.15 / 6.47 |
| Shared | All | 2.08 / 4.28 | 2.11 / 4.99 | 2.23 / 4.44 | 2.28 / 6.25 |

For the crossover measurement, two scratch builds ran this same replay with either the
per-rig scan or the joint index selected for every tick. Eight interleaved Release rounds
matched another 6,144 samples. The table gives refresh p50 and p99 in microseconds.

| Skin layout | Load | Per-rig scan | Joint index |
| --- | --- | ---: | ---: |
| Unique | Unrelated | 31.9 / 233.9 | 0.5 / 1.4 |
| Unique | Sparse | 88.3 / 285.5 | 57.6 / 409.7 |
| Unique | Half | 2,054.4 / 4,100.5 | 2,091.5 / 3,439.7 |
| Unique | All | 2,105.5 / 3,993.0 | 2,186.4 / 7,392.1 |
| Shared | Unrelated | 29.5 / 91.3 | 0.6 / 1.2 |
| Shared | Sparse | 85.1 / 194.1 | 56.6 / 149.5 |
| Shared | Half | 2,010.9 / 4,174.2 | 1,970.8 / 3,692.3 |
| Shared | All | 2,064.2 / 4,489.0 | 2,051.1 / 4,330.3 |

Sparse changes benefit from the joint index. The dense scan gives the lower tail when
all joints change under unique skins. Results for densely shared skins are close. The
current crossover still selects the per-rig scan beyond half the indexed dependencies.

## Publishing known morph changes

The replay gives 4,096 placed nodes 128 morph weights each. It compares automatic weight
scanning with `RenderWorld.refresh(scene, nodes, morphNodes)` when the host already knows
which nodes changed. Both paths apply the same weights and the runner matches palettes,
bounds and journal counts on each tick. The automatic path receives the same placement input.

```sh
taskset -c 0-3 python3 bench/render-benchmark/host/run.py \
  tools/compiler/swc/.output/release/swc /tmp/prism-host-morphs \
  --scenario morphs --rounds 8
```

Each mode warms up for 20 ticks and samples 32 ticks per density. Alternate rounds reverse
the mode order. Eight Release rounds on the same four logical CPUs matched all 2,560
samples. Times are the median of run p50 and p99 in microseconds.

| Changed nodes | Automatic scan | Explicit list |
| ---: | ---: | ---: |
| 0 | 472.0 / 2,004.3 | 0.4 / 1.5 |
| 1 | 488.9 / 1,525.6 | 1.3 / 3.8 |
| 16 | 476.3 / 2,635.7 | 10.5 / 85.4 |
| 128 | 540.1 / 1,348.0 | 78.1 / 317.7 |
| 4,096 | 2,044.7 / 4,079.6 | 2,713.1 / 6,465.6 |

The explicit list saves the scan for sparse writes. At full density, the explicit list
follows the host's mutation order and the automatic scan follows world order. The automatic
scan has the lower median and tail in this replay.

## Submitting at a queue boundary

The headless Vulkan replay records two dependent copies with the normal render-graph
barriers. The last recorder alternates an immediate copy and a 20 ms pause. The join
controls use normal graph submission. The early controls submit the same complete lists
once each from caller jobs. Each frame checks the copied value and the queue tickets,
then reads calibrated GPU timestamps. A separate rejected-tail check waits for the
accepted prefix and submits a new pair on the same device. The cancellation control stops
the graph after the first native submission. It verifies that the dependent copy never
records, the prior output keeps its bytes, and a retry copies the new input on the same device.
A recording overflow control writes two records into a tail list that reserved one. It verifies
that only the prefix submits, the prior output keeps its bytes, and the next pair copies the
new input. These controls use separate queue families when available and two graphics batches
on a shared family. The readback buffer stays in the copy-destination state between runs.
Neither interruption nor its retry may add state mismatches to the timing replay.

```sh
taskset -c 0-3 python3 bench/render-benchmark/host/run.py \
  tools/compiler/swc/.output/release/swc /tmp/prism-queue-boundary \
  --scenario queue-boundary --workers 3 --rounds 8
```

Run on a Vulkan device exposing calibrated timestamps with the validation layer
available. The report indicates whether compute has a distinct native queue. On a shared
queue, the compute role uses the same Vulkan queue and the test isolates the effect of
reusing its graph boundary. The graphics join has one batch. The graphics early controls
add a batch. All compute-boundary controls have two batches.

The `early` cases let the tail record as soon as the frame is released. The `prefix first`
cases make the first submission a prerequisite of recording the tail. CPU and GPU
timestamps are relative to the release job. CPU submit covers translation and the device
submission call for all batches. A missed window means the prefix was ready before the
tail finished and the first native submission started after the tail finished. The report
counts how many of those windows put the tail recorder on the submitting thread.

Eight Release rounds on Mesa Lavapipe used an EPYC 7763 pinned to four logical CPUs with
three runtime workers. All 3,840 sampled frames passed the copy and ticket checks. The
adapter ran both roles on one physical queue. Each timing cell gives the median of the
runs' p50 and p95 in milliseconds.

| Tail delay | Mode | Batches | GPU first | GPU last | CPU submit | GPU ahead of tail |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 0 ms | Graphics join | 1 | 0.22 / 1.13 | 0.58 / 2.49 | 0.15 / 0.62 | 0/320 |
| 0 ms | Graphics early | 2 | 0.17 / 0.61 | 0.51 / 1.90 | 0.18 / 0.60 | 1/320 |
| 0 ms | Queue join | 2 | 0.17 / 0.51 | 0.47 / 2.12 | 0.18 / 0.44 | 0/320 |
| 0 ms | Queue prefix first | 2 | 0.17 / 0.42 | 0.55 / 1.88 | 0.21 / 0.52 | 82/320 |
| 20 ms | Graphics join | 1 | 20.57 / 22.01 | 21.19 / 23.76 | 0.30 / 0.97 | 0/320 |
| 20 ms | Graphics early | 2 | 20.40 / 21.03 | 20.86 / 24.74 | 0.39 / 1.86 | 117/320 |
| 20 ms | Queue join | 2 | 20.54 / 21.86 | 21.04 / 24.26 | 0.35 / 0.84 | 0/320 |
| 20 ms | Queue early | 2 | 20.45 / 22.10 | 20.87 / 26.25 | 0.39 / 1.29 | 67/320 |
| 20 ms | Graphics prefix first | 2 | 0.12 / 0.38 | 20.71 / 22.44 | 0.52 / 1.87 | 320/320 |
| 20 ms | Queue prefix first | 2 | 0.13 / 0.39 | 20.68 / 22.15 | 0.48 / 1.45 | 320/320 |

With concurrent recording and the 20 ms delay, the caller recorded the tail on all 203
missed graphics windows and all 253 missed queue windows. Ordering the prefix first used
the existing queue boundary and increased the median first-to-last GPU span from 0.41 to
20.50 ms because the GPU waited for the tail. Prism uses the joined path in production.

## Sizing CPU graph record ranges

The replay measures direct record reservation, writing and flushing separately from full
render-graph setup, recording and submission. It uses a recording device with fixed list
cuts and no rendering workload. Each sample checks the first and last record of every
writer, the number of reserved slots and the bytes flushed. Reported range bytes are
the retained capacity of the CPU range table.

```sh
taskset -c 2,3 python3 bench/render-benchmark/host/run.py \
  tools/compiler/swc/.output/release/swc /tmp/prism-graph-record-layout \
  --scenario record-layout --workers 2 --rounds 8
```

The low-level replay takes 512 samples per shape after 16 warmups. The graph replay
takes 96 per shape and also warms up for 16 frames. An EPYC 7763 run used two logical
CPUs and one pool worker alongside the caller. Alternate runs interleaved the baseline
and trial executables on the same CPUs. The recording device kept the work and flush
ranges equal in each pair.

A trial with a separate index and compact range array below one writer per eight lists
used 65,632 bytes of CPU metadata for 16,384 lists with four writers, down from 393,216.
The median of run p95 for low-level setup fell from 9.74 to 1.49 µs and the flush fell
from 23.03 to 0.05 µs. Full-graph setup and submission medians rose in the 4,096-list
control, and recording p95 at 512 dense writers rose from 243.06 to 288.09 µs. An
earlier one-in-two cutoff also slowed the 256-writer low-level case. A separate trial
that skipped the array only for graphs with zero writers reduced their initialization
and flush to below 0.1 µs in isolation. Its dense graph recording p95 rose from 236.88
to 265.11 µs. These trials favor the existing contiguous range array for the mixed
workload.

## Release replay on Linux

The eight-round run used an AMD EPYC 7763 cloud worker pinned to four logical CPUs. The
runtime ran three pool workers, with the caller on the same CPU set. All 5,760 sampled
ticks matched the work checks in the runner.

Each cell gives the median of the runs' p50 and p99 in microseconds.

| Mode | Animation delay | Physics delay | Simulation | Render tail | Whole tick |
| --- | ---: | ---: | ---: | ---: | ---: |
| Standalone | 484 / 1,467 | 4 / 185 | 713 / 4,701 | 815 / 4,516 | 1,553 / 7,630 |
| Shared, allowance 1 | 505 / 960 | 3 / 68 | 742 / 3,184 | 774 / 4,574 | 1,504 / 6,737 |
| Shared, allowance 2 | 465 / 1,026 | 3 / 62 | 659 / 2,102 | 762 / 3,063 | 1,462 / 4,598 |
| Shared, default | 460 / 1,157 | 2 / 52 | 677 / 2,506 | 773 / 3,196 | 1,478 / 4,726 |
| Shared, background | 531 / 980 | 2 / 56 | 745 / 2,069 | 829 / 4,152 | 1,576 / 4,930 |

With an allowance of two, whole-tick p99 fell from 7.63 to 4.60 ms. Background scheduling
reduced simulation p99 slightly further in this workload and raised render-tail p99 from
3.20 to 4.15 ms compared with the shared default.

## Native command translation with occupied workers

The `native-encoding` scenario sends fixed command lists to a headless Vulkan graphics queue.
It measures 1, 4 and 16 lists with 1,023, 1,024, 1,025 and 8,192 commands per submission.
Each list begins and ends an empty 4 × 4 pass and sets scissors between those commands.
The targets are created once. The replay creates no pipelines and issues no draws. Each
submission completes before the next sample begins.

```sh
for share in 0 50 90; do
  taskset -c 0-3 python3 bench/render-benchmark/host/run.py \
    tools/compiler/swc/.output/release/swc "/tmp/prism-encoding-$share" \
    --scenario native-encoding --workers 3 --rounds 4 --worker-occupancy "$share"
done
```

The held jobs wait on an event so the replay isolates the availability of runtime workers.
The percentages round down to whole workers. With three workers the requested levels hold
zero, one and two. The replay alternates three encoding thresholds across rounds. Serial
forces one lane, threshold 1,024 matches the current production setting, and parallel uses
one lane per list for every submission with multiple lists. The replay checks the number
of lists translated through the parallel path and discards 16 warm-up submissions per
shape and mode. It records 100 samples after warm-up.

- CPU submit includes translation, the driver queue call and submission bookkeeping.
- Before first list runs from entry into `submit` to the first recorded translation start.
- Translation span runs from the first list's start to the last list's end.
- Longest list uses the longest individual `Gpu.ListTiming`. It includes command buffer
  setup and translation for that list.

The report identifies the adapter and whether validation was enabled. Run a separate
untimed check with `SWAG_PRISM_VALIDATION=1` and `VK_LAYER_VALIDATE_SYNC=1` when the Khronos
validation layer is installed.

### Lavapipe control

Four paired Release rounds on an EPYC 7763, pinned to four logical CPUs with three
runtime workers, recorded 43,200 samples on llvmpipe with LLVM 19.1.7. Validation was
disabled for this measurement. A separate synchronization-validation run with two workers
held checked all 3,600 samples on the same adapter.

The table gives median run p50 / p95 / p99 CPU submit times in microseconds at 8,192 commands.

| Lists | Held workers | Serial | Threshold 1,024 |
| ---: | ---: | ---: | ---: |
| 4 | 0 | 632.9 / 921.1 / 1,371.7 | 414.6 / 928.3 / 1,797.9 |
| 4 | 1 | 630.9 / 913.6 / 1,202.3 | 473.3 / 842.2 / 1,752.7 |
| 4 | 2 | 616.7 / 780.5 / 1,107.7 | 485.7 / 908.1 / 1,128.1 |
| 16 | 0 | 603.5 / 797.4 / 1,409.8 | 530.6 / 820.5 / 953.6 |
| 16 | 1 | 672.4 / 930.8 / 1,872.1 | 597.6 / 1,085.6 / 1,758.5 |
| 16 | 2 | 643.8 / 804.4 / 956.2 | 599.7 / 956.4 / 1,126.4 |

For four lists without occupied workers, the median interval before the first list rose
from 0.7 to 16.8 µs, while the translation span fell from 595.5 to 355.6 µs. With two
workers held, the intervals were 0.7 and 10.3 µs, and the spans were 590.8 and 434.6 µs.
Above the threshold, the threshold and forced-parallel controls take the same encoder
path. Their measured tails varied substantially across the replay. At 1,023 commands,
forcing parallel encoding for four lists raised the median submit time from 116.4 to
123.7 µs without occupied workers and from 92.7 to 97.1 µs with two workers held.
