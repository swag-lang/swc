#global public

using Core

// Gathers measured frames into a trace that `chrome://tracing` and Perfetto open.
//
// Each frame added puts a `frame` span and its CPU jobs in the process "Prism CPU", one track per
// thread, and its GPU passes in the process "Prism GPU", one track per queue. The passes start
// at [[Prism.FrameStats.gpuStart]] when the clocks are calibrated and at
// [[Prism.FrameStats.submitNs]] otherwise. Times are microseconds from the
// start of the first frame added. Event arguments carry the frame index, job relationships,
// and whether the GPU clock was calibrated. A frame is added once: adding it again, or an older frame, as
// when the latest statistics did not change between two renders, adds nothing.
//
// ```swag
// var trace: Prism.FrameTrace
// for 30
// {
//     try renderer.render(world, camera, target, background)
//     trace.add(renderer.frameStats())
// }
//
// try File.writeAllBytes("frames.json", trace.toJson())
// ```
struct FrameTrace
{
    events:    String     // Events of the frames added, separated by commas.
    origin:    u64        // Profiler clock at the start of the first frame added.
    frames:    u32
    lastFrame: u64     // Index of the last frame added.
}

impl FrameTrace
{
    // Adds the jobs and passes of `stats` to the trace.
    mtd add(stats: *const FrameStats)
    {
        if not .frames
        {
            .origin = stats.startNs
        }
        else if stats.frameIndex <= .lastFrame
        {
            return
        }

        .frames    += 1
        .lastFrame = stats.frameIndex
        let frameStart = .microseconds(stats.startNs)
        let submitted  = .microseconds(stats.submitNs)
        .event(Format.toString("frame %", stats.frameIndex),
               "frame",
               1,
               0,
               frameStart,
               submitted - frameStart,
               Format.toString("{\"frame_index\":%,\"gpu_calibrated\":%,\"gpu_clock_deviation_ns\":%,\"dropped_jobs\":%}",
                               stats.frameIndex,
                               stats.gpuStart.isValid(),
                               stats.gpuStart.maxDeviationNs,
                               stats.droppedJobs))
        for job, index in stats.jobs
        {
            .event(job.name,
                   "cpu",
                   1,
                   job.thread,
                   frameStart + job.startMs * 1000,
                   job.cpuMs * 1000,
                   Format.toString("{\"frame_index\":%,\"job\":%,\"parent\":%,\"waits\":%,\"critical\":%}",
                                   stats.frameIndex,
                                   index + 1,
                                   job.parent,
                                   job.waits,
                                   job.critical))
        }

        let gpuStart = stats.gpuStart.isValid() ? .microseconds(stats.gpuStart.monotonicNs) : submitted
        for pass in stats.passes
        {
            .event(pass.name,
                   "gpu",
                   2,
                   cast(u64, pass.queue) + 1,
                   gpuStart + pass.startMs * 1000,
                   pass.gpuMs * 1000,
                   Format.toString("{\"frame_index\":%}", stats.frameIndex))
        }
    }

    // Returns the number of frames added.
    mtd const frameCount()->u32 => .frames

    // Returns the trace as a JSON document of the Trace Event Format.
    mtd const toJson()->String
    {
        var result = String.from("{\"displayTimeUnit\":\"ms\",\"traceEvents\":[\n")
        result += metadata("process_name", 1, 0, "Prism CPU")
        result += ",\n"
        result += metadata("process_name", 2, 0, "Prism GPU")
        result += ",\n"
        result += metadata("thread_name", 1, 0, "frames")
        for queue, index in ["graphics queue", "compute queue", "copy queue"]
        {
            result += ",\n"
            result += metadata("thread_name", 2, index + 1, queue)
        }

        if .events.length
        {
            result += ",\n"
            result += .events
        }

        result += "\n]}\n"
        return result
    }
}

private impl FrameTrace
{
    // Converts a time of the profiler clock to microseconds from the first frame.
    mtd const microseconds(nanoseconds: u64)->f64 => (cast(f64, nanoseconds) - cast(f64, .origin)) / 1000

    // Appends a complete event of `duration` microseconds.
    mtd event(name: string, category: string, process: u32, thread: u64, start, duration: f64, args: string)
    {
        if .events.length
        {
            .events += ",\n"
        }

        .events += "{\"name\":"
        appendQuoted(ref .events, name)
        .events += Format.toString(",\"cat\":\"%\",\"ph\":\"X\",\"pid\":%,\"tid\":%,\"ts\":%{f3},\"dur\":%{f3},\"args\":%}",
                                   category,
                                   process,
                                   thread,
                                   start,
                                   Math.max(duration, 0.0),
                                   args)
    }
}

// Returns a metadata event naming the process or thread `thread` of `process`.
private func metadata(kind: string, process: u32, thread: u64, name: string)->String
{
    var result = Format.toString("{\"name\":\"%\",\"ph\":\"M\",\"pid\":%,\"tid\":%,\"args\":{\"name\":", kind, process, thread)
    appendQuoted(ref result, name)
    result += "}}"
    return result
}

// Appends `text` to `output` as a JSON string.
private func appendQuoted(output: *String, text: string)
{
    const Hex = "0123456789abcdef"
    output.append('"'_u8)
    for byte in cast([..] const u8, text)
    {
        switch byte
        {
        case '"', '\\':
            output.append('\\'_u8)
            output.append(byte)

        case 0 to 0x1F:
            output.append("\\u00")
            output.append(Hex[byte >> 4])
            output.append(Hex[byte & 0xF])

        default:
            output.append(byte)
        }
    }

    output.append('"'_u8)
}
