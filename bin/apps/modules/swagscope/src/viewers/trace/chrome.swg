#global internal
#global namespace Viewers.Trace

using Core, Core.Errors

private const TraceArray = "traceEvents"

private struct ChromeTrace
{
    builder:    Builder
    processes:  HashTable!{u32, String}
    threads:    HashTable!{u32, Array!{Event}}
    asyncSpans: HashTable!{String, Event}
    openCount:  u64
    seen:       u64
}

func jsonBytes(bytes: [..] const u8)->[..] const u8
{
    if bytes.count >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
    {
        return bytes[3 to]
    }

    return bytes
}

private func readText(reader: *Serialization.Read.Json, property: string)->String fail
{
    if try reader.beginElement({name: property})
    {
        return try reader.readNative!{String}()
    }

    return {}
}

private func readNumber!{T}(reader: *Serialization.Read.Json, property: string, defaultValue: T)->T fail
{
    if try reader.beginElement({name: property})
    {
        return try reader.readNative!{T}()
    }

    return defaultValue
}

private func readId(reader: *Serialization.Read.Json, property: string)->String fail
{
    let source = (try reader.objectPropertySource(property)) orelse ""
    if source.count and source[0] == '"'
    {
        return try readText(reader, property)
    }

    return String.from(source)
}

// The probe can stop as soon as it sees an event. A truncated head is never treated as the file.
func isTraceJson(bytes: [..] const u8)->bool
{
    var input = jsonBytes(bytes)
    if not Utf8.isValid(input)
    {
        for removed in 1 until Math.min(4, input.count + 1)
        {
            let prefix = input[until input.count - removed]
            if Utf8.isValid(prefix)
            {
                input = prefix
                break
            }
        }
    }

    let text = Latin1.trim(cast(string, input))
    if not text.count or (text[0] != '{' and text[0] != '[')
    {
        return false
    }

    var recognized, visited: bool
    var reader: Serialization.Read.Json
    let present = catch reader.visitArray(input, TraceArray, func|found = ref recognized, sawEvent = ref visited|(event) fail
    {
        deref sawEvent = true
        try event.beginSection(.Unordered)
        let phase = try readText(event, "ph")
        let name  = try readText(event, "name")
        let time  = try readNumber(event, "ts", Swag.F64.NaN)
        if phase == "M"
        {
            deref found = name == "process_name" or name == "thread_name"
        }
        else
        {
            deref found = phase.count == 1 and
                          Utf8.contains("XBEiIRCbensft", phase.toString()) and
                          Math.isFinite(time) and
                          ((try event.objectPropertySource("pid")) != null or (try event.objectPropertySource("tid")) != null)
        }

        try event.endSection()
        return not deref found
    }) orelse false
    return recognized or (present and not visited and text[0] == '{')
}

impl ChromeTrace
{
    mtd read(input: [..] const u8)->Document fail
    {
        var reader: Serialization.Read.Json
        let present = try reader.visitArray(jsonBytes(input), TraceArray, func|trace = me|(event) fail
        {
            try trace.readEvent(event)
            return true
        })
        if not present
        {
            fail InvalidFormatError{texts().err_Invalid}
        }

        for ref track in .builder.document.tracks
        {
            if let group = .processes.tryFind(track.process)
            {
                track.group = group.value
            }
            else
            {
                let id = .builder.document.names[track.process].toString()
                if id.count
                {
                    track.group = Format.toString(texts().ui_Process, id)
                }
            }
        }

        try .builder.document.finish()
        return #move .builder.document
    }

    private mtd readEvent(reader: *Serialization.Read.Json) fail
    {
        if not (.seen & 1023)
        {
            try checkCancelled()
        }

        .seen += 1
        if .seen > EventLimit * 3
        {
            fail UnsupportedFormatError{texts().err_TooManyEvents}
        }

        try reader.beginSection(.Unordered)
        let phase = try readText(reader, "ph")
        switch phase.toString()
        {
        case "M": try .readMetadata(reader)
        case "X", "B", "E", "i", "I", "R", "C", "b", "e", "n", "s", "t", "f": try .readTiming(reader, phase)
        }

        try reader.endSection()
    }

    private mtd track(reader: *Serialization.Read.Json)->u32 fail
    {
        let pid     = try readId(reader, "pid")
        let tid     = try readId(reader, "tid")
        let process = .builder.intern(pid)
        let thread  = .builder.intern(tid)
        let key     = (cast(u64, process) << 32) | cast(u64, thread)
        return .builder.track(key, process, tid)
    }

    private mtd readMetadata(reader: *Serialization.Read.Json) fail
    {
        let kind = try readText(reader, "name")
        if kind != "process_name" and kind != "thread_name"
        {
            return
        }

        let track = kind == "thread_name" ? try .track(reader) : NoIndex
        let pid   = try readId(reader, "pid")
        let args  = (try reader.objectPropertySource("args")) orelse ""
        if not args.count or args[0] != '{'
        {
            return
        }

        discard try reader.beginElement({name: "args"})
        try reader.beginSection(.Unordered)
        var name = try readText(reader, "name")
        try reader.endSection()

        if track != NoIndex
        {
            .builder.document.tracks[track].label = #move name
        }
        else
        {
            let process = .builder.intern(pid)
            .processes[process] = #move name
        }
    }

    private mtd readTiming(reader: *Serialization.Read.Json, phase: string) fail
    {
        let start = try readNumber(reader, "ts", Swag.F64.NaN)
        if not Math.isFinite(start) or Math.abs(start) > 1e18
        {
            return
        }

        let name     = try readText(reader, "name")
        let category = try readText(reader, "cat")
        let track    = try .track(reader)
        var event    = Event{start: start, end: start, name: .builder.intern(name)}
        var cpu, opening: bool
        for tag in Tokenize.split(category.toString(), ','_u8)
        {
            switch Latin1.trim(tag)
            {
            case "frame":   event.isFrame = phase == "X" or phase == "B" or phase == "b" or phase == "i" or phase == "I" or phase == "R"
            case "gpu":     event.gpuWork = true
            case "wait":    event.wait = true
            case "cpu":     cpu     = true
            case "opening": opening = true
            }
        }
        let args     = (try reader.objectPropertySource("args")) orelse ""
        if args.count and args[0] == '{'
        {
            if args.count > 2 and phase != "E" and phase != "e"
            {
                let store = ref .builder.document.arguments
                event.argsOffset = cast(u32, store.count)
                event.argsSize   = cast(u32, args.count)
                store.add(args)
            }

            discard try reader.beginElement({name: "args"})
            try reader.beginSection(.Unordered)
            event.frame = catch readNumber(reader, "frame_index", -1_s64) orelse -1_s64
            if event.isFrame
            {
                let mode = (try reader.objectPropertySource("gpu_calibrated")) orelse ""
                if mode == "true" or mode == "false"
                {
                    let deviation = catch readNumber(reader, "gpu_clock_deviation_ns", Swag.U64.Max) orelse Swag.U64.Max
                    let hasDeviation = deviation != Swag.U64.Max
                    // This recorded metadata combination describes the Prism submission span.
                    event.submissionEnd = event.frame >= 0 and hasDeviation and (try reader.objectPropertySource("dropped_jobs")) != null
                    event.clockIndex = cast(u32, .builder.document.frameClocks.count)
                    let kind = mode == "true" ? FrameGpuClock.Calibrated : FrameGpuClock.Estimated
                    .builder.document.frameClocks.add({kind, hasDeviation ? deviation : 0, hasDeviation})
                }
            }

            if cpu and not event.wait
            {
                event.wait = catch readNumber(reader, "waits", false) orelse false
            }

            if phase == "C"
            {
                event.value = catch readNumber(reader, "value", Swag.F64.NaN) orelse Swag.F64.NaN
                if not Math.isFinite(event.value)
                {
                    event.value = catch readNumber(reader, "count", Swag.F64.NaN) orelse Swag.F64.NaN
                }
            }

            try reader.endSection()
        }

        if event.gpuWork and not event.isFrame
        {
            .builder.document.tracks[track].role = .Queue
        }
        else if opening
        {
            .builder.document.tracks[track].role = .Opening
        }

        switch phase
        {
        case "X":
            let duration = try readNumber(reader, "dur", 0.0_f64)
            if Math.isFinite(duration) and duration >= 0 and duration <= 1e18
            {
                event.end += duration
                try .builder.add(track, event)
            }

        case "B":
            if .openCount >= EventLimit
            {
                fail UnsupportedFormatError{texts().err_TooManyEvents}
            }

            .threads.findOrAdd(track).value.add(event)
            .openCount += 1

        case "E":
            if let pending = .threads.tryFind(track) where pending.value.count
            {
                event      = pending.value.popBack()
                .openCount -= 1
                event.end  = Math.max(start, event.start)
                try .builder.add(track, event)
            }

        case "b", "e":
            let identity = try readId(reader, "id")
            let scoped   = (try reader.objectPropertySource("id2")) orelse ""
            if not identity.count and not scoped.count
            {
                return
            }

            let pid       = try readId(reader, "pid")
            let scopeName = try readText(reader, "scope")
            let key       = Format.toString("%/%/%/%/%/%",
                                            .builder.intern(pid),
                                            .builder.intern(category),
                                            .builder.intern(name),
                                            .builder.intern(scopeName),
                                            .builder.intern(identity),
                                            .builder.intern(scoped))
            if phase == "b"
            {
                if .asyncSpans.count >= EventLimit
                {
                    fail UnsupportedFormatError{texts().err_TooManyEvents}
                }

                // Keep the begin track even when an async span ends on another thread.
                event.row        = track
                .asyncSpans[key] = event
            }
            else if let begin = .asyncSpans.tryFind(key)
            {
                event = begin.value
                .asyncSpans.remove(key)
                event.end = Math.max(start, event.start)
                try .builder.add(event.row, event)
            }

        default:
            try .builder.add(track, event)
        }
    }
}

func loadChrome(input: [..] const u8)->Document fail
{
    var trace: ChromeTrace
    return try trace.read(input)
}
