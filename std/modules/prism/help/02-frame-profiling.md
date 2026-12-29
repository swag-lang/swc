# Measuring frames

Every frame a [[Prism.Renderer]] draws is measured by its [[Prism.FrameProfiler]]: the CPU jobs
of the frame, and each GPU pass of its render graph. [[Prism.Renderer.frameStats]] returns a
[[Prism.FrameStats]], the last frame whose GPU results came back, and [[Prism.View.frameStats]]
returns a copy of it for a user interface on another thread. A change to a hot path is judged by
these measures.

## CPU jobs

A job is a scoped mark: [[Prism.FrameProfiler.beginJob]] returns a [[Prism.ProfileJob]] that
[[Prism.FrameProfiler.endJob]] closes. Marks take no lock and allocate nothing, so a job of a
task graph running on a worker marks itself; each job records the thread that ran it. A job given
a parent belongs to it, as the recording of each pass belongs to the `record` job that runs them
in parallel. [[Prism.FrameProfiler.beginWait]] marks a job that waits rather than works, for the
GPU or for another thread: it is reported, but left out of the critical path.

The renderer marks `cull` (with a `cull batch` per parallel batch), `sort`, `deformation upload`,
`lights` (with `light grid` and `shadow culling`), the wait `frame wait` (for a frame slot the GPU
still runs), `declare passes`, `compile graph`, `record` (with one job per pass) and `submit`.
The code that drives the frame marks the rest: a [[Prism.View]] marks `extract`, `upload`,
`animation` and the wait `readback`. Jobs marked before [[Prism.Renderer.render]] belong to the frame it
ends.

For host view batches, compare `camera setup` and `cull` with `enter view` to see how much
camera work finishes before the view takes the renderer's shared state. `camera setup` is
recorded when the camera is prepared by a task. `prepare view batch`
marks the shared work on the first view's report. Match each report to its
[[Prism.ViewSubmission]] by [[Prism.FrameStats.submissionSerial]] when frames complete later.

`compile graph` contains queue selection, pass pruning, transient lifetime analysis, heap
placement when aliasing is enabled, pass binding and barrier planning, and command-list layout.
Use its child spans to measure each phase before evaluating topology reuse.

## GPU passes

The render graph writes a timestamp before the barriers of each live pass and another after the
barriers that follow it, so the passes of one queue add up to the GPU time of the frame. The
queries of a frame live in a pool of its own, one per frame in flight; the profiler reads them once
the frame's submissions are complete, which [[Prism.FrameRing]] guarantees when it hands the slot
to a new frame, and never waits for the GPU. The statistics of a frame are therefore published a
frame or two after it. A device without timestamps ([[Prism.DeviceFeatures.timestamps]]) reports
CPU jobs only, and passes on the copy queue are not timed because that queue cannot reset queries.
Timestamps wrap past the bits the queue writes; a frame whose timestamps wrapped keeps its CPU part
only.

## The frame report

A frame starts when the previous one ends, at its submission. [[Prism.FrameStats]] gives the frame
period, the CPU busy span, the sums of the frame jobs that work and of those that wait, the GPU
time and the sum of the passes. The critical path is the frame jobs that work, one after another,
each through its longest child, followed by the GPU time: the latency of a frame whose CPU and GPU work do not overlap. Each job and pass, and each
total, carries a [[Prism.TimingStats]] of its recent frames: minimum, median, 95th percentile,
maximum and mean.

[[Prism.FrameTrace]] collects frames into the Trace Event Format that `chrome://tracing` and
Perfetto open. Jobs appear on one track per thread and passes on one track per queue. When the
device can sample its clock alongside the CPU's monotonic clock, [[Prism.FrameStats.gpuStart]]
gives the estimated start of the first GPU pass and the deviation of the clock sample. Otherwise
the trace uses the frame submission as its GPU start.

A view's timeline capture keeps each measurement the profiler publishes, including when several
frames' GPU results arrive together. Match the measurements to host request and presentation
events by [[Prism.FrameStats.frameRequest]].
An owned view polls for timings when it retires a readback. If another queue is still busy,
its worker continues polling until the remaining measurements are ready. A borrowed view polls
on the owner's [[Prism.View.drawBorrowedRequest]] step, even with no request waiting. Both can
collect the last frame's GPU result without rendering another frame.

[[Prism.FrameProfiler.setPipelineStatistics]] requests per-pass counts of primitives and shader
invocations on devices with [[Prism.DeviceFeatures.pipelineStatistics]]. The profiler adds the
counts across all recorded parts of a split pass. A pass whose counters were collected sets
[[Prism.PipelineStatistics.measured]], including when a counter is zero. Use
`prism.view.pipelineStatistics.set enabled: true` to capture counters on subsequent view frames
and `prism.view.frameStats` to read them. Capture timings with the counters off when comparing
performance, since the queries can change GPU scheduling.

```swag
var trace: Prism.FrameTrace
for _ in 60
{
    try renderer.render(world, camera, target, background)
    trace.add(renderer.frameStats())
}

try File.writeAllBytes("frames.json", trace.toJson())
```

[[Prism.FrameProfiler.setEnabled]] and [[Prism.View.setProfiling]] turn measuring off: a mark then
costs one test and the graph writes no timestamp.
