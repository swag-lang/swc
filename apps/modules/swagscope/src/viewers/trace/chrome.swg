#global internal
#global namespace Viewers.Trace

using Core, Core.Errors

private const TraceArray = "traceEvents"

private struct ChromeFlowStep
{
    time:      f64
    key, node: u32
    incoming, outgoing: bool
}

private struct ChromeTrace
{
    builder:    Builder
    processes:  HashTable!{u32, String}
    threads:    HashTable!{u32, Array!{Event}}
    asyncSpans: HashTable!{String, Event}
    flowSteps:  Array!{ChromeFlowStep}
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

private func readCounterText(reader: *Serialization.Read.Json, property: string)->String fail
{
    let source = (try reader.objectPropertySource(property)) orelse ""
    return source.count and source[0] == '"' ? try readText(reader, property) : String{}
}

private func readNumber!{T}(reader: *Serialization.Read.Json, property: string, defaultValue: T)->T fail
{
    if try reader.beginElement({name: property})
    {
        return try reader.readNative!{T}()
    }

    return defaultValue
}

private func canonicalFlowId(identity: string)->String
{
    // Producers can write the same number in decimal or hexadecimal.
    let number = catch StrConv.toU64(identity)
    {
        return String.from(identity)
    }

    return Format.toString("%", number)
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
        if .flowSteps.count
        {
            let connections = try .connectFlows()
            try .builder.document.indexFlows(connections.toSlice())
        }

        return #move .builder.document
    }

    private mtd readEvent(reader: *Serialization.Read.Json) fail
    {
        if not (.seen & 1023)
        {
            try checkCancelled()
        }

        .seen += 1
        if .seen > eventLimit() * 3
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

    private mtd readCounters(reader: *Serialization.Read.Json, name: string, start: f64) fail
    {
        let raw = (try reader.objectPropertySource("args")) orelse ""
        if not raw.count or raw[0] != '{'
        {
            return
        }

        let pid           = try readId(reader, "pid")
        let source        = pid.isEmpty() ? try readId(reader, "tid") : pid
        let process       = .builder.intern(source)
        let id            = (try reader.objectPropertySource("id2")) orelse ((try reader.objectPropertySource("id")) orelse "")
        let scopeName     = try readText(reader, "scope")
        let unit          = try readCounterText(reader, "unit")
        let interpolation = try readCounterText(reader, "interpolation")
        var args:        Serialization.Read.Json
        let nodes         = try args.indexValues(raw, eventLimit() + 1)
        var fieldReader: Serialization.Read.Json
        var unitMap:     Serialization.Read.Json
        try args.startRead(raw)
        try args.beginSection(.Unordered)
        let seriesUnits = (try args.objectPropertySource("units")) orelse ""
        if seriesUnits.count and seriesUnits[0] == '{'
        {
            try unitMap.startRead(seriesUnits)
            try unitMap.beginSection(.Unordered)
        }

        let defaultUnit = unit.isEmpty() ? try readCounterText(ref args, "unit") : unit
        let mode        = interpolation.isEmpty() ? try readCounterText(ref args, "interpolation") : interpolation
        let nameId      = .builder.intern(name)
        let scopeId     = .builder.intern(scopeName)
        let streamId    = .builder.intern(id)
        for ref node in nodes where node.parent == 0 and (node.kind == .Number or node.kind == .Null)
        {
            try fieldReader.startRead(raw[node.keyStart until node.keyEnd])
            let field = try fieldReader.readNative!{String}()
            if node.kind == .Null and (field == "unit" or field == "units" or field == "interpolation")
            {
                continue
            }

            let fieldId = .builder.intern(field)

            // Counter series occupy their own key space alongside ordinary event tracks.
            let series = Format.toString("%/%/%/%/%", process, nameId, scopeId, streamId, fieldId)
            let key    = (1_u64 << 63) | cast(u64, .builder.intern(series))
            let index  = .builder.track(key, process, "")
            let track  = ref .builder.document.tracks[index]
            if track.role != .Counter
            {
                let title = name.count ? name : texts().ui_CounterSeries
                track.role          = .Counter
                track.label         = field == "value" ? String.from(title) : Format.toString("% · %", title, field)
                track.counter.field = field
            }

            var fieldUnit = defaultUnit
            if seriesUnits.count and seriesUnits[0] == '{'
            {
                let item = try readCounterText(ref unitMap, field)
                if not item.isEmpty()
                {
                    fieldUnit = item
                }
            }

            if not fieldUnit.isEmpty() and not track.counter.unitConflict
            {
                if track.counter.unit.isEmpty()
                {
                    track.counter.unit = fieldUnit
                }
                else if track.counter.unit != fieldUnit
                {
                    track.counter.unit.clear()
                    track.counter.unitConflict = true
                }
            }

            if not mode.isEmpty() and not track.counter.interpolationConflict
            {
                let style = mode == "linear" ? CounterInterpolation.Linear :
                            mode == "step" or mode == "step-after" ? CounterInterpolation.Step : CounterInterpolation.Samples
                if track.counter.interpolationSet and track.counter.interpolation != style
                {
                    track.counter.interpolation         = .Samples
                    track.counter.interpolationConflict = true
                }
                else
                {
                    track.counter.interpolation    = style
                    track.counter.interpolationSet = true
                }
            }

            let value = node.kind == .Number ? (catch StrConv.toF64(raw[node.start until node.end]) orelse Swag.F64.NaN) : Swag.F64.NaN
            try .builder.add(index, {start: start, end: start, name: .builder.intern(track.label), value: value})
        }

        if seriesUnits.count and seriesUnits[0] == '{'
        {
            try unitMap.endSection()
        }

        try args.endSection()
    }

    private mtd readFlow(reader: *Serialization.Read.Json, event: *Event, phase, name, category: string) fail
    {
        let marker   = phase == "s" or phase == "t" or phase == "f"
        var identity = try readId(reader, marker ? "id" : "bind_id")
        if not marker and identity.isEmpty()
        {
            return
        }

        let incoming = marker ? phase != "s" : (try reader.objectPropertySource("flow_in")) == "true"
        let outgoing = marker ? phase != "f" : (try reader.objectPropertySource("flow_out")) == "true"
        if not (incoming or outgoing)
        {
            return
        }

        let scopeName = try readText(reader, "scope")
        var process   = NoIndex
        if marker
        {
            let scoped = (try reader.objectPropertySource("id2")) orelse ""
            if scoped.count and scoped[0] == '{'
            {
                var ids: Serialization.Read.Json
                try ids.startRead(scoped)
                try ids.beginSection(.Unordered)
                identity = try readId(ref ids, "global")
                if identity.isEmpty()
                {
                    identity = try readId(ref ids, "local")
                    process  = .builder.intern(try readId(reader, "pid"))
                }

                try ids.endSection()
            }
        }

        if identity.isEmpty() or identity == "null"
        {
            return
        }

        // Separate legacy flow name/category and process-local IDs from bound slice IDs.
        let key = Format.toString("%/%/%/%/%/%", marker, process, .builder.intern(scopeName), marker ? .builder.intern(category) : NoIndex, marker ? .builder.intern(name) : NoIndex, .builder.intern(canonicalFlowId(identity)))
        event.flowNode = cast(u32, .seen - 1)
        .flowSteps.add({event.start, .builder.intern(key), event.flowNode, incoming, outgoing})
    }

    private mtd connectFlows()->Array!{FlowConnection} fail
    {
        .flowSteps.sort(func(a, b)
        {
            return a.time != b.time ? (a.time < b.time ? -1 : 1) : a.node <=> b.node
        })

        var result: Array!{FlowConnection}
        var active: HashTable!{u32, u32}
        for ref step, index in .flowSteps
        {
            if not (index & 1023)
            {
                try checkCancelled()
            }

            let previous = active.getOrDefault(step.key, NoIndex)
            if step.incoming
            {
                result.add({previous, step.node})
                active.remove(step.key)
            }
            else if previous != NoIndex
            {
                result.add({source: previous})
            }

            if step.outgoing
            {
                active[step.key] = step.node
            }
        }

        // Emit missing destinations in the same order as the captured starts.
        for ref step in .flowSteps where step.outgoing and active.getOrDefault(step.key, NoIndex) == step.node
        {
            result.add({source: step.node})
        }

        return result
    }

    private mtd readTiming(reader: *Serialization.Read.Json, phase: string) fail
    {
        let start = try readNumber(reader, "ts", Swag.F64.NaN)
        if not Math.isFinite(start) or Math.abs(start) > 1e18
        {
            return
        }

        let name = try readText(reader, "name")
        if phase == "C"
        {
            try .readCounters(reader, name, start)
            return
        }

        let category = try readText(reader, "cat")
        let track    = try .track(reader)
        var event    = Event{start: start, end: start, name: .builder.intern(name)}
        if phase != "E" and phase != "e"
        {
            try .readFlow(reader, ref event, phase, name, category)
        }

        var cpu, opening: bool
        for tag in Tokenize.split(category.toString(), ','_u8)
        {
            switch Latin1.trim(tag)
            {
            case "frame":
                event.isFrame = phase == "X" or
                                phase == "B" or
                                phase == "b" or
                                phase == "i" or
                                phase == "I" or
                                phase == "R"

            case "gpu":
                event.gpuWork = true

            case "wait":
                event.wait = true

            case "cpu":
                cpu = true

            case "opening":
                opening = true
            }
        }

        let args = (try reader.objectPropertySource("args")) orelse ""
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
                    let deviation    = catch readNumber(reader, "gpu_clock_deviation_ns", Swag.U64.Max) orelse Swag.U64.Max
                    let hasDeviation = deviation != Swag.U64.Max

                    // This recorded metadata combination describes the Prism submission span.
                    event.submissionEnd = event.frame >= 0 and
                                          hasDeviation and
                                          (try reader.objectPropertySource("dropped_jobs")) != null
                    event.clockIndex = cast(u32, .builder.document.frameClocks.count)
                    let kind = mode == "true" ? FrameGpuClock.Calibrated : FrameGpuClock.Estimated
                    .builder.document.frameClocks.add({kind, hasDeviation ? deviation : 0, hasDeviation})
                }
            }

            if cpu and not event.wait
            {
                event.wait = catch readNumber(reader, "waits", false) orelse false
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
            if .openCount >= eventLimit()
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
                if .asyncSpans.count >= eventLimit()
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
