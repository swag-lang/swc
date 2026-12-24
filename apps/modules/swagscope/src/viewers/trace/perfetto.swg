#global internal
#global namespace Viewers.Trace

using Core, Core.Errors

const PerfettoExecutableVariable = "SWAG_SCOPE_TRACE_PROCESSOR"
private const LegacyPerfettoExecutableVariable = "SWAG_PRISM_TRACE_PROCESSOR"

func configuredTraceProcessor()->String
{
    let configured = Env.variable(PerfettoExecutableVariable)
    return configured.isEmpty() ? Env.variable(LegacyPerfettoExecutableVariable) : configured
}

private const Query = """
    SELECT lane, hex(group_name), hex(track_name), start_ns, end_ns, hex(event_name), sample, hex(unit) AS unit_hex, node_id
    FROM (
      SELECT 's' || slice.track_id AS lane,
             coalesce(process.name, 'Slices') AS group_name,
             coalesce(track.name, thread.name, 'Track ' || slice.track_id) AS track_name,
             slice.ts AS start_ns, slice.ts + max(0, slice.dur) AS end_ns,
             coalesce(slice.name, '') AS event_name, '' AS sample, '' AS unit, slice.id AS node_id
      FROM slice JOIN track ON track.id = slice.track_id
      LEFT JOIN thread_track ON thread_track.id = slice.track_id
      LEFT JOIN thread USING (utid)
      LEFT JOIN process ON process.upid = thread.upid
      UNION ALL
      SELECT 'p' || sched.cpu, 'CPU scheduling', 'CPU ' || sched.cpu,
             sched.ts, sched.ts + max(0, sched.dur),
             coalesce(thread.name, 'TID ' || thread.tid), '', '', ''
      FROM sched JOIN thread USING (utid) WHERE thread.tid != 0
      UNION ALL
      SELECT 'c' || counter.track_id, 'Counters',
             coalesce(counter_track.name, 'Track ' || counter.track_id),
             counter.ts, counter.ts, coalesce(counter_track.name, ''), cast(counter.value AS text), coalesce(counter_track.unit, ''), ''
      FROM counter JOIN counter_track ON counter_track.id = counter.track_id
      UNION ALL
      SELECT 'flow', '', '', slice_out, slice_in, '', '', '', '' FROM flow
    ) LIMIT 10000001
    """

func isPerfettoPath(fileName: string)->bool
{
    let extension = String.toLower(Path.extension(fileName) orelse "")
    return extension == ".perfetto-trace" or extension == ".pftrace"
}

private func unhex(cell: string)->String fail
{
    func digit(byte: u8)->u8 fail
    {
        if byte >= '0' and byte <= '9'
        {
            return byte - '0'
        }

        if byte >= 'A' and byte <= 'F'
        {
            return byte - 'A' + 10
        }

        fail InvalidFormatError{texts().err_Invalid}
    }

    var result: String
    if cell.count % 2
    {
        fail InvalidFormatError{texts().err_Invalid}
    }

    result.reserve(cell.count / 2)
    for index in cell.count / 2
    {
        let high = try digit(cell[index * 2])
        let low  = try digit(cell[index * 2 + 1])
        result.append(cast(u8, (high << 4) | low))
    }

    return result
}

private func csvCell(field: string)->string
{
    return field.count >= 2 and field[0] == '"' and field[field.count - 1] == '"' ? field[1 until field.count - 1] : field
}

func parsePerfettoCsv(source: string)->Document fail
{
    var builder:     Builder
    var lineNumber:  u64
    var header, hasUnit, hasNodes: bool
    var connections: Array!{FlowConnection}
    var origin:      s64
    for line in Tokenize.splitLines(source)
    {
        if not (lineNumber & 1023)
        {
            try checkCancelled()
        }

        lineNumber += 1
        if not Latin1.trim(line).count
        {
            continue
        }

        if not header
        {
            if not Utf8.startsWith(line, "\"lane\",") and not Utf8.startsWith(line, "lane,")
            {
                fail InvalidFormatError{texts().err_Invalid}
            }

            hasUnit  = Utf8.contains(line, "unit_hex")
            hasNodes = Utf8.contains(line, "node_id")
            header   = true
            continue
        }

        var fields:   [9] string = ["", "", "", "", "", "", "", "", ""]
        let columns = hasNodes ? 9 : hasUnit ? 8 : 7
        var position: u64
        for index in columns - 1
        {
            let end = Utf8.indexOf(line, ','_rune, position)
            if end == Swag.U64.Max
            {
                fail InvalidFormatError{texts().err_Invalid}
            }

            fields[index] = csvCell(line[position until end])
            position      = end + 1
        }

        fields[columns - 1] = csvCell(Latin1.trim(line[position to]))
        if hasNodes and fields[0] == "flow"
        {
            if connections.count >= EventLimit
            {
                fail UnsupportedFormatError{texts().err_TooManyEvents}
            }

            connections.add({try StrConv.toU32(fields[3]), try StrConv.toU32(fields[4])})
            continue
        }

        let start = try StrConv.toS64(fields[3])
        let end   = try StrConv.toS64(fields[4])
        if not builder.document.count
        {
            origin = start
        }

        let group = try unhex(fields[1])
        let track = builder.track(builder.intern(fields[0]), builder.intern(group), fields[0])
        if builder.document.tracks[track].group.isEmpty()
        {
            let lane = ref builder.document.tracks[track]
            lane.group = group
            lane.label = try unhex(fields[2])
            lane.role  = Utf8.startsWith(fields[0], "c") ? .Counter : .Named
            if lane.role == .Counter
            {
                lane.counter.field = "value"
                lane.counter.unit  = try unhex(fields[7])
            }
        }

        let name     = try unhex(fields[5])
        let value    = fields[6].count ? (catch StrConv.toF64(fields[6]) orelse Swag.F64.NaN) : Swag.F64.NaN
        let offset   = nanosBetween(origin, start)
        let duration = Math.max(0.0, nanosBetween(start, end))
        let node     = fields[8].count ? try StrConv.toU32(fields[8]) : NoIndex
        try builder.add(track, {start: offset * 0.001, end: (offset + duration) * 0.001,
                                name: builder.intern(name), value: value, flowNode: node})
    }

    if not header
    {
        fail InvalidFormatError{texts().err_Invalid}
    }

    try builder.document.finish()
    try builder.document.indexFlows(connections.toSlice())
    return #move builder.document
}

private func nanosBetween(first, last: s64)->f64
{
    if last < first
    {
        return -nanosBetween(last, first)
    }

    return cast(f64, (cast #wrap (u64, last)) - #wrap (cast #wrap (u64, first)))
}

private func processorPath()->String
{
    let configured = configuredTraceProcessor()
    if not configured.isEmpty()
    {
        if Path.isValidPathName(configured) and Path.isRooted(configured)
        {
            return configured
        }

        return {}
    }

    const Windows   = #os == Swag.TargetOs.Windows
    const Name      = Windows ? "trace_processor_shell.exe" : "trace_processor_shell"
    const Separator = Windows ? ';'_u8 : ':'_u8
    let path = Env.variable("PATH")
    for folder in Tokenize.split(path, Separator) where Path.isValidPathName(folder) and Path.isRooted(folder)
    {
        let candidate = Path.combine(folder, Name)
        if File.exists(candidate)
        {
            return candidate
        }
    }

    return {}
}

func loadPerfetto(fileName: string)->Document fail
{
    let executable = processorPath()
    if executable.isEmpty()
    {
        fail UnsupportedFormatError{texts().err_NeedPerfetto}
    }

    let arguments: [?] string = ["query", "--format", "csv", "--no-progress", fileName, Query]
    var child = catch Env.startProcess(Env.StartInfo{fileName: executable, arguments: arguments,
                                                     standardInput: .Discard, standardOutput: .Pipe, standardError: .Discard, consoleWindow: false})
    {
        fail UnsupportedFormatError{texts().err_NeedPerfetto}
    }

    defer #fail
    {
        if child.isRunning()
        {
            catch child.kill()
            discard catch child.waitForExit()
        }
    }

    const OutputLimit = 640 * 1024 * 1024_u64
    let start = Time.monotonicMilliseconds()
    while not (try child.tryWaitForExit(Time.Duration.fromMilliseconds(20)))
    {
        try checkCancelled()
        if child.standardOutput().count > OutputLimit or Time.monotonicMilliseconds() - start > 120_000
        {
            fail UnsupportedFormatError{texts().err_TooLarge}
        }
    }

    if child.exitCode() != 0

    {
        fail InvalidFormatError{texts().err_Invalid}
    }

    if child.standardOutput().count > OutputLimit
    {
        fail UnsupportedFormatError{texts().err_TooLarge}
    }

    return try parsePerfettoCsv(child.standardOutput())
}
