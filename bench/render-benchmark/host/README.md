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

## View preparation trace

Run a scheduling round with `--trace-views` to include phase times for each sampled tick
containing two views. Each `host stages` line contains the mode index, host tick, view index, submission
serial, start of camera setup, end of culling, view entry and end of submission. The last
four values are monotonic milliseconds on a common clock, so they can be compared across views.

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
Sample age is the number of ticks since that output was drawn. A missed refresh means an
active feed was due at its configured cadence and had no submission that tick. A stale tick
has a displayed sample older than the feed's maximum age. An unavailable tick has no valid
sample. The counters exclude time when a feed is invisible.

One monitor is suspended for 120 ticks. On resumption the host resets the view's history,
cuts its camera to another location and waits for the first new output before sampling it.
The host passes the elapsed time since the last draw to each scheduled view. The replay
measures cadence and output age on a recording device with a fixed completion delay.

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
