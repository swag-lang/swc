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
