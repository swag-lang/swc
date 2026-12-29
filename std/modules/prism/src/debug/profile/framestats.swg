#global #[Swag.StrictSafety]
#global public

using Core

// Summarizes one measure over the recent frames of a [[Prism.FrameProfiler]], in milliseconds.
//
// The zero value has no samples. A measure taken several times in one frame, such as two passes
// with the same name, counts as one sample: their sum.
struct TimingStats
{
    public
    {
        minimum: f64     // Smallest sample.
        median:  f64     // Middle sample, or the mean of the two middle ones.
        p95:     f64     // Sample that 95 percent of the samples do not exceed.
        maximum: f64     // Largest sample.
        mean:    f64     // Average of the samples.
        samples: u32     // Frames summarized, at most [[Prism.FrameProfiler.HistoryFrames]].
    }
}

// Time one GPU pass of a frame took, measured by timestamp queries.
//
// The pass is the one its render graph declared under `name`. Its time starts before the
// barriers that precede it and ends after those that follow it, so the passes of one queue add
// up to the GPU time of the frame.
struct PassTiming
{
    public
    {
        name:     string = ""            // Name the render graph gave the pass; valid while its profiler lives.
        queue:    QueueKind              // Queue the pass ran on.
        startMs:  f64                    // Start, from the start of the first pass of the frame.
        endMs:    f64                    // End, from the start of the first pass of the frame.
        gpuMs:    f64                    // Duration on the GPU.
        recent:   TimingStats            // Durations of the passes of this name over the recent frames.
        pipeline: PipelineStatistics     // Work counted for the pass when pipeline statistics are enabled.
    }
}

// Time one CPU job of a frame took, from [[Prism.FrameProfiler.beginJob]] to
// [[Prism.FrameProfiler.endJob]].
//
// Enable [[Core.Threading.TaskGraph.setRunnableTiming]] on the host graph before it starts
// to sample when each scheduled command-list piece and the submission job became runnable.
// Add `startMs` to [[Prism.FrameStats.startNs]] in the same units, then subtract `readyNs`
// to measure the dispatch interval. Submission dispatch is a zero-duration mark before
// any in-place recording. The `submit` scope still measures submission work.
// The trace gives the same readiness timestamp as `ready_us` in trace time.
struct JobTiming
{
    public
    {
        name:     string = ""     // Name of the job; valid while its profiler lives.
        thread:   u64             // Identifier of the thread that ran it.
        parent:   u32             // One more than the index of the job it belongs to, zero for a frame job.
        waits:    bool            // Whether the job waits rather than works ([[Prism.FrameProfiler.beginWait]]).
        readyNs:  u64             // Monotonic nanoseconds when the job became runnable, zero without a sample.
        startMs:  f64             // Start, from the start of the frame.
        endMs:    f64             // End, from the start of the frame.
        cpuMs:    f64             // Duration.
        critical: bool            // Whether the job is on the critical path of the frame.
        recent:   TimingStats     // Durations of the jobs of this name and parent kind over the recent frames.
    }
}

// Device memory the transient resources of one frame take, returned by
// [[Prism.Renderer.transientMemoryStats]].
//
// The render graph gives each transient target, texture and buffer of a frame a physical
// resource. With [[Prism.RenderSettings.aliasTransients]], resources whose lifetimes within the
// frame do not overlap share the memory of a heap, so `transientBytes` falls toward `peakBytes`;
// without it, only resources of the same description share one.
struct TransientMemoryStats
{
    public
    {
        resources:      u32     // Transient resources the frame used.
        placed:         u32     // Of them, those placed in a heap the graph shares among them.
        resourceBytes:  u64     // Sum of the memory of every transient resource, each counted alone.
        peakBytes:      u64     // Largest sum of the memory of the transient resources one pass sees alive: the least aliasing can reach.
        transientBytes: u64     // Memory the transient resources took: the ranges of heaps they spanned, and each resource of its own memory once.
        heapBytes:      u64     // Memory of every heap the graph keeps for transient resources, frames and views together.
    }
}

// What one frame cost, job by job on the CPU and pass by pass on the GPU.
//
// A [[Prism.FrameProfiler]] fills it when the GPU results of the frame have come back, a few
// frames after its submission; [[Prism.Renderer.frameStats]] and [[Prism.View.frameStats]]
// return the last one complete.
//
// A frame starts when the previous one ends, at the submission of its work. Its CPU critical
// path counts the time covered by working jobs with no parent. Overlapping jobs share that time.
// A job waiting for the GPU or for a frame slot contributes to the wait time. The frame's critical
// path adds the GPU time after submission to the CPU critical path.
struct FrameStats
{
    public
    {
        frameIndex:       u64    // Number of frames the profiler ended before this one.
        submissionSerial: u64    // [[Prism.ViewSubmission]] serial. Zero for standalone frames.

        frameMs:        f64                     // From the end of the previous frame to the end of this one; zero for the first.
        cpuMs:          f64                     // From the start of the first job to the end of the last.
        jobsMs:         f64                     // Sum of the frame jobs, those without a parent, that work.
        waitMs:         f64                     // Sum of the frame jobs that wait.
        gpuMs:          f64                     // From the start of the first pass to the end of the last.
        passesMs:       f64                     // Sum of the passes.
        criticalPathMs: f64                     // Time covered by working frame jobs, then the GPU time.
        gpuTimed:       bool                    // Whether the passes were timed: the device has timestamps and profiling is on.
        droppedJobs:    u32                     // Jobs not recorded because the frame held [[Prism.FrameProfiler.MaxJobs]].
        startNs:        u64                     // Profiler clock at the start of the frame, in nanoseconds.
        submitNs:       u64                     // Profiler clock when the frame was submitted, in nanoseconds.
        gpuStart:       CalibratedTimestamp     // First GPU pass on the CPU clock, when calibrated.
        jobs:           Array!{JobTiming}       // Jobs in the order they started.
        passes:         Array!{PassTiming}      // Timed passes in the order they ran.

        recentFrame:        TimingStats     // `frameMs` over the recent frames.
        recentCpu:          TimingStats     // `cpuMs` over the recent frames.
        recentGpu:          TimingStats     // `gpuMs` over the recent frames.
        recentCriticalPath: TimingStats     // `criticalPathMs` over the recent frames.

        simulationTick: SimulationTick     // Host tick of the measured inputs, when supplied.
        tickets:        [3] SubmitTicket    // Latest ticket per [[Prism.QueueKind]] for this frame.
        frameRequest:   u64                 // Serial of the [[Prism.View]] request measured, zero for direct renderer calls.
        originRevision: u64                 // Coordinate-origin revision of the measured world, zero when unspecified.
    }
}

impl FrameStats
{
    // Returns the summed GPU time of recorded samples for passes named `name`, in milliseconds.
    //
    // `valid` says whether the frame has a timing sample for the named pass. A valid sample
    // can have a duration of zero.
    mtd const timedPassMs(name: string)->struct {milliseconds: f64, valid: bool}
    {
        var result: #returntype
        for pass in .passes where pass.name == name
        {
            result.milliseconds += pass.gpuMs
            result.valid = true
        }

        return result
    }

    // Returns the summed GPU time of the passes named `name`, zero when no timing is available.
    mtd const passMs(name: string)->f64 => .timedPassMs(name).milliseconds

    // Returns the summed CPU time of the jobs named `name`, zero when none ran.
    mtd const jobMs(name: string)->f64
    {
        var result: f64 = 0
        for job in .jobs where job.name == name
        {
            result += job.cpuMs
        }

        return result
    }

    // Replaces the content with a copy of `other`, reusing the storage already held.
    mtd copyFrom(other: *const FrameStats)
        where ends .jobs
        where ends .passes
        where .jobs keeps other.jobs
        where .passes keeps other.passes
    {
        .jobs.clear()
        .passes.clear()
        .jobs.add(other.jobs.toSlice())
        .passes.add(other.passes.toSlice())
        .frameIndex         = other.frameIndex
        .submissionSerial   = other.submissionSerial
        .simulationTick     = other.simulationTick
        .tickets            = other.tickets
        .frameRequest       = other.frameRequest
        .originRevision     = other.originRevision
        .frameMs            = other.frameMs
        .cpuMs              = other.cpuMs
        .jobsMs             = other.jobsMs
        .waitMs             = other.waitMs
        .gpuMs              = other.gpuMs
        .passesMs           = other.passesMs
        .criticalPathMs     = other.criticalPathMs
        .gpuTimed           = other.gpuTimed
        .droppedJobs        = other.droppedJobs
        .startNs            = other.startNs
        .submitNs           = other.submitNs
        .gpuStart           = other.gpuStart
        .recentFrame        = other.recentFrame
        .recentCpu          = other.recentCpu
        .recentGpu          = other.recentGpu
        .recentCriticalPath = other.recentCriticalPath
    }
}
