#global public

using Core

// Gathers measured frames into a trace that `chrome://tracing` and Perfetto open.
//
// Each frame added puts a `frame` span and its CPU jobs in the process "Prism CPU", one track per
// thread, and its GPU passes in the process "Prism GPU", one track per queue. The passes start
// at [[Prism.FrameStats.gpuStart]] when the clocks are calibrated and at
// [[Prism.FrameStats.submitNs]] otherwise. Times are microseconds from the
// start of the first frame added. Frame events carry the batch submission serial, the view
// request serial, the simulation tick, the coordinate-origin revision, and the queue tickets
// when available. Other arguments describe job relationships and GPU clock calibration.
// Each trace accepts frames with increasing indices from one profiler.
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
    mtd add(stats: *const FrameStats)->void => .addFrame(stats, false)

    internal mtd addTimelineFrame(stats: *const FrameStats, shadows: maybe *const VirtualShadowStats = null) => .addFrame(stats, true, shadows)

    internal mtd addStreamingSpan(span: *const StreamingSpan)
    {
        let start = .microseconds(span.start)
        let end   = .microseconds(span.end)
        if span.proxyBatch.count
        {
            let batch = span.proxyBatch
            let args  = Format.toString("{\"proxy_count\":%,\"triangles\":%,\"fast_build_count\":%,\"opaque_build_count\":%,\"budget_us\":%{f3},\"admission_us\":%{f3},\"predicted_us\":%{f3},\"build_us\":%{f3},\"gpu_timed\":%}",
                                        batch.count,
                                        batch.triangles,
                                        batch.fastBuilds,
                                        batch.opaqueBuilds,
                                        batch.budgetNs / 1000,
                                        batch.admissionNs / 1000,
                                        batch.predictedNs / 1000,
                                        batch.elapsedNs / 1000,
                                        batch.gpuTimed ? "true" : "false")
            .event(span.name, "streaming", 1, span.thread, start, end - start, args)
            return
        }

        let bytes = span.transfer ? "transfer_bytes" : "read_bytes"
        let kind  = cast(string, span.assetType)
        let asset = not span.asset.isEmpty()
        var label: String
        var args = String.from("{")
        if asset
        {
            label = kind.count ? Format.toString("% · %: %", span.name, kind, span.asset) : Format.toString("% · %", span.name, span.asset)
            args += "\"asset\":"
            appendQuoted(ref args, span.asset)
            args += Format.toString(",\"%\":%", bytes, span.bytes)
            if kind.count
            {
                args += ",\"asset_type\":"
                appendQuoted(ref args, kind)
            }
        }
        else if span.bytes
        {
            args += Format.toString("\"%\":%", bytes, span.bytes)
        }

        if span.loadId
        {
            if args.length > 1
            {
                args += ","
            }

            args += Format.toString("\"load_id\":\"%\"", span.loadId)
        }

        args += "}"
        .event(asset ? label.toString() : span.name, "streaming", 1, span.thread, start, end - start, args)
        if not asset
        {
            return
        }

        for phase in span.phases
        {
            let phaseStart = .microseconds(phase.interval.start)
            let phaseEnd   = .microseconds(phase.interval.end)
            let phaseLabel = Format.toString("% · %: %", phase.name, kind, span.asset)
            var phaseArgs  = String.from(args.toString()[0 until args.length - 1])
            if phase.hashTicks
            {
                let hashUs = cast(f64, Gpu.monotonicTicksToNanoseconds(phase.hashTicks)) / 1000
                phaseArgs += Format.toString(",\"hash_us\":%{f3}", hashUs)
            }

            phaseArgs += "}"
            .event(phaseLabel, "streaming.detail", 1, span.thread, phaseStart, phaseEnd - phaseStart, phaseArgs)
        }
    }

    internal mtd addWaitSpan(span: *const StreamingSpan)
    {
        let start = .microseconds(span.start)
        let end   = .microseconds(span.end)
        .event(span.name, "wait", 1, span.thread, start, end - start, "{}")
    }

    internal mtd addStartupSpan(span: *const StreamingSpan)
    {
        let start = .microseconds(span.start)
        let end   = .microseconds(span.end)
        .event(span.name, "startup", 1, span.thread, start, end - start, "{}")
    }

    internal mtd addOpeningMark(stage: OpeningStage, time: u64)
    {
        const Names = ["Model opening started", "Scene import complete", "First frame presented", "Opening streaming settled"]
        .addNamedOpeningMark(Names[cast(u64, stage)], time)
    }

    internal mtd addNamedOpeningMark(name: string, time: u64)
        => .event(name, "opening", 4, 0, .microseconds(time), 0, "{}", instant: true)

    internal mtd addRequest(request, nanoseconds: u64)
    {
        let args = Format.toString("{\"frame_request\":%}", request)
        .event("Host requested frame", "request", 3, 2, .microseconds(nanoseconds), 0, args, instant: true)
    }

    internal mtd addReplacement(request, replacement, nanoseconds, requested: u64)
    {
        var args = Format.toString("{\"frame_request\":%,\"replacement_request\":%", request, replacement)
        if requested
        {
            args += Format.toString(",\"requested_us\":%", .microseconds(requested))
        }

        args += "}"
        .event("Host replaced pending frame", "request_replaced", 3, 2, .microseconds(nanoseconds), 0, args, instant: true)
    }

    internal mtd addRetiredRequests(reason: ProfileRetirementReason, first, last, nanoseconds: u64)
    {
        let startup  = reason == .StartupFailure
        let name     = startup ? "Startup failed for frame requests" : "Device loss retired frame requests"
        let category = startup ? "request_startup_failed" : "request_device_lost"
        let args     = Format.toString("{\"frame_request\":%,\"last_frame_request\":%}", first, last)
        .event(name, category, 3, 2, .microseconds(nanoseconds), 0, args, instant: true)
    }

    internal mtd addPublication(request, nanoseconds: u64)
    {
        let args = Format.toString("{\"frame_request\":%}", request)
        .event("Frame result published", "publication", 3, 3, .microseconds(nanoseconds), 0, args, instant: true)
    }

    internal mtd addTake(request, nanoseconds: u64)
    {
        let args = Format.toString("{\"frame_request\":%}", request)
        .event("Presenter took frame", "take", 3, 4, .microseconds(nanoseconds), 0, args, instant: true)
    }

    // Marks the first part of the capture, where newer measures replaced older ones: a gap there is not a time
    // without work.
    internal mtd addIncompletePart(start, completeFrom, frames, spans: u64)
    {
        let args     = Format.toString("{\"replaced_frame_timings\":%,\"replaced_streaming_spans\":%}", frames, spans)
        let duration = .microseconds(completeFrom) - .microseconds(start)
        .event("Incomplete: older measures replaced", "capture", 3, 5, .microseconds(start), duration, args)
    }

    internal mtd addPresentation(request, nanoseconds: u64)
    {
        let args = Format.toString("{\"frame_request\":%}", request)
        .event("Host presented frame", "presentation", 3, 1, .microseconds(nanoseconds), 0, args, instant: true)
    }

    private mtd addFrame(stats: *const FrameStats, timeline: bool, shadows: maybe *const VirtualShadowStats = null)
    {
        if not .frames
        {
            if not timeline
            {
                .origin = stats.startNs
            }
        }
        else if stats.frameIndex <= .lastFrame
        {
            return
        }

        .frames    += 1
        .lastFrame = stats.frameIndex
        let frameStart = .microseconds(stats.startNs)
        let submitted  = .microseconds(stats.submitNs)
        var frameArgs  = Format.toString("{\"frame_index\":%,\"gpu_timed\":%,\"gpu_calibrated\":%,\"gpu_clock_deviation_ns\":%,\"dropped_jobs\":%",
                                         stats.frameIndex,
                                         stats.gpuTimed,
                                         stats.gpuStart.isValid(),
                                         stats.gpuStart.maxDeviationNs,
                                         stats.droppedJobs)
        if stats.submissionSerial
        {
            frameArgs += Format.toString(",\"submission_serial\":%", stats.submissionSerial)
        }

        if stats.frameRequest
        {
            frameArgs += Format.toString(",\"frame_request\":%", stats.frameRequest)
        }

        if stats.simulationTick.known
        {
            frameArgs += Format.toString(",\"simulation_tick\":%", stats.simulationTick.value)
        }

        if stats.originRevision
        {
            frameArgs += Format.toString(",\"origin_revision\":%", stats.originRevision)
        }

        const TicketNames = ["graphics_ticket", "compute_ticket", "transfer_ticket"]
        for ticket, queue in stats.tickets where ticket.isValid()
        {
            frameArgs += Format.toString(",\"%\":%", TicketNames[queue], ticket.value)
        }

        if shadows
        {
            frameArgs += Format.toString(",\"shadow_pages_requested\":%,\"shadow_pages_invalidated\":%,\"shadow_pages_new\":%,\"shadow_pages_redrawn\":%,\"shadow_pages_cached\":%,\"shadow_pages_waiting\":%,\"shadow_pages_waiting_stale\":%",
                                         shadows.requested,
                                         shadows.invalidated,
                                         shadows.drawn - shadows.redrawn,
                                         shadows.redrawn,
                                         shadows.cached,
                                         shadows.waiting,
                                         shadows.stale)
            frameArgs += Format.toString(",\"shadow_slots\":%,\"shadow_moving_slots\":%,\"shadow_changed_casters\":%,\"shadow_view_draws\":%,\"shadow_caster_draws\":%,\"shadow_repeated_feedback\":%",
                                         shadows.slots,
                                         shadows.movingSlots,
                                         shadows.changedCasters,
                                         shadows.viewDraws,
                                         shadows.casterDraws,
                                         shadows.repeatedFeedback)
        }

        frameArgs += "}"
        .event(Format.toString("frame %", stats.frameIndex), "frame", timeline ? 3 : 1, 0, frameStart, submitted - frameStart, frameArgs)
        var parallelJobs: BitArray
        if timeline
        {
            parallelJobs.resize(stats.jobs.count)
            for job in stats.jobs where job.parent and
                                        job.parent <= stats.jobs.count and
                                        stats.jobs[job.parent - 1].thread != job.thread
            {
                parallelJobs[job.parent - 1] = true
            }
        }

        for job, index in stats.jobs where not timeline or not parallelJobs[index]
        {
            let label = timeline ? cpuJobLabel(job.name) : job.name
            var args  = Format.toString("{\"frame_index\":%,\"job\":%,\"parent\":%,\"waits\":%,\"critical\":%",
                                        stats.frameIndex,
                                        index + 1,
                                        job.parent,
                                        job.waits,
                                        job.critical)
            if job.readyNs
            {
                args += Format.toString(",\"ready_us\":%", .microseconds(job.readyNs))
            }

            if label != job.name
            {
                args += ",\"job_name\":"
                appendQuoted(ref args, job.name)
            }

            args += "}"
            .event(label,
                   timeline and job.waits ? "wait" : "cpu",
                   1,
                   job.thread,
                   frameStart + job.startMs * 1000,
                   job.cpuMs * 1000,
                   args)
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
    mtd const toJson()->String => .document(null)

    internal mtd const toTimelineJson(names: *const HashTable!{u64, String})->String => .document(names)

    private mtd const document(names: maybe *const HashTable!{u64, String})->String
    {
        var result = String.from("{\"displayTimeUnit\":\"ms\",\"traceEvents\":[\n")
        result += metadata("process_name", 1, 0, "Prism CPU")
        result += ",\n"
        result += metadata("process_name", 2, 0, "Prism GPU")
        result += ",\n"
        if let threads = names
        {
            result += metadata("process_name", 3, 0, "Frames")
            result += ",\n"
            result += metadata("thread_name", 3, 0, "Frames")
            result += ",\n"
            result += metadata("thread_name", 3, 1, "Host presentation")
            result += ",\n"
            result += metadata("thread_name", 3, 2, "Host requests")
            result += ",\n"
            result += metadata("thread_name", 3, 3, "Host publication")
            result += ",\n"
            result += metadata("thread_name", 3, 4, "Presenter take")
            result += ",\n"
            result += metadata("thread_name", 3, 5, "Capture")
            result += ",\n"
            result += metadata("process_name", 4, 0, "Opening")
            result += ",\n"
            result += metadata("thread_name", 4, 0, "Opening")
            appendCpuThreadMetadata(ref result, threads)
        }
        else
        {
            result += metadata("thread_name", 1, 0, "frames")
        }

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

private func appendCpuThreadMetadata(output: *String, names: *const HashTable!{u64, String})
{
    struct Thread
    {
        id:   u64
        name: string
    }

    var threads: Array!{Thread}
    for tid, name in names
    {
        threads.add({tid, name.toString()})
    }

    threads.sort(func(left, right: Thread)->s32
    {
        let leftUnnamed  = left.name == ""
        let rightUnnamed = right.name == ""
        if leftUnnamed != rightUnnamed
        {
            return leftUnnamed ? 1 : -1
        }

        let byName = Utf8.compare(left.name, right.name, .Latin1NoCase)
        return byName != 0 ? byName : left.id <=> right.id
    })

    for thread, index in threads
    {
        if thread.name != ""
        {
            output.append(",\n")
            output.append(metadata("thread_name", 1, thread.id, thread.name))
        }

        output.append(Format.toString(",\n{\"name\":\"thread_sort_index\",\"ph\":\"M\",\"pid\":1,\"tid\":%,\"args\":{\"sort_index\":%}}", thread.id, index))
    }
}

private func cpuJobLabel(name: string)->string
{
    switch name
    {
    case "animation":      return "Evaluate scene animation"
    case "compile graph":  return "Compile render passes"
    case "cull":           return "Cull visible instances"
    case "cull batch":     return "Cull instance batch"
    case "declare passes": return "Declare render passes"
    case "environment":    return "Bake environment lighting"
    case "extract":        return "Extract scene and bind animation"
    case "frame wait":     return "Wait for a GPU frame slot"
    case "light grid":     return "Build spatial light grid"
    case "light upload":   return "Upload light and shadow data"
    case "lights":         return "Prepare scene lighting"
    case "plan shadows":   return "Plan shadow views"
    case "readback":       return "Wait for frame readback"
    case "receive":        return "Apply world handoff"
    case "record":         return "Record GPU commands"
    case "relay":          return "Apply world changes to frame"
    case "sort":           return "Sort draw commands"
    case "submit":         return "Submit GPU commands"
    case "upload":         return "Upload scene resources"
    default:               return name
    }
}

private impl FrameTrace
{
    // Converts a time of the profiler clock to microseconds from the first frame.
    mtd const microseconds(nanoseconds: u64)->f64 => (cast(f64, nanoseconds) - cast(f64, .origin)) / 1000

    // Appends a complete event of `duration` microseconds.
    mtd event(name: string, category: string, process: u32, thread: u64, start, duration: f64, args: string, instant = false)
    {
        if .events.length
        {
            .events += ",\n"
        }

        .events += "{\"name\":"
        appendQuoted(ref .events, name)
        if instant
        {
            .events += Format.toString(",\"cat\":\"%\",\"ph\":\"I\",\"s\":\"t\",\"pid\":%,\"tid\":%,\"ts\":%{f3},\"args\":%}",
                                       category,
                                       process,
                                       thread,
                                       start,
                                       args)
            return
        }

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
