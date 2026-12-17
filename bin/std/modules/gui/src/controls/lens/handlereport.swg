#global public
#global namespace Lens

using Core

// How short the console can name one command, found by [[Gui.Lens.HandleReport.audit]].
//
// The console of the lens reads the last segments of a stable name as a handle, so
// `capture.screen.area` is reachable as `area` while no other command ends with `area`. A name
// that shares its last segment with another command needs a longer handle, and a name that needs
// all its segments has no short handle at all. A test of an application lists them to decide, for
// each, between an alias and a rename; a style rule over every name would be wider than the need.
struct HandleReport
{
    public
    {
        name:     String     // Stable name of the command.
        handle:   String     // Fewest last segments, joined by dots, that name this command alone.
        shared:   String     // Another command that ends with the same segment, or empty when `handle` is one segment.
        hasShort: bool       // Whether `handle` is shorter than `name`.
    }
}

impl HandleReport
{
    // Returns the fewest last segments of `name` that [[Gui.Lens.NameResolution]] reads as this
    // command among `names`, which is `name` itself when no shorter handle names it alone.
    func shortestHandle(name: string, names: [..] const string)->String
    {
        var segments: Array!{string}
        for part in Tokenize.split(name, '.'_u8) where part.count
        {
            segments.add(part)
        }

        var k = 1_u64
        while k < segments.count
        {
            var handle: String
            for i in segments.count - k until segments.count
            {
                if i != segments.count - k
                {
                    handle.append('.'_u8)
                }

                handle.append(segments[i])
            }

            let found = NameResolution.resolve(handle.toString(), names)
            if found.status == .Found and found.name == name
            {
                return handle
            }

            k += 1
        }

        return String.from(name)
    }

    // Reports, for each of `names`, its shortest handle and the command that stops a shorter one.
    func audit(names: [..] const string)->Array!{HandleReport}
    {
        var result: #returntype
        for name in names
        {
            var report: HandleReport
            report.name     = String.from(name)
            report.handle   = shortestHandle(name, names)
            report.hasShort = report.handle != name
            if Utf8.contains(report.handle.toString(), '.'_u8)
            {
                // The command that shares its last segment, which a single segment could not tell apart.
                let last = lastSegment(name)
                for other in names where other != name and lastSegment(other) == last
                {
                    report.shared = String.from(other)
                    break
                }
            }

            result.add(#move report)
        }

        return result
    }
}

private func lastSegment(name: string)->string
{
    var at = name.count
    while at > 0 and name[at - 1] != '.'
    {
        at -= 1
    }

    return name[at to]
}
