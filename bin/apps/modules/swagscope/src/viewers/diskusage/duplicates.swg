#global internal
#global namespace Viewers.DiskUsage

using Core

struct DuplicateCandidate
{
    entry:   u32
    path:    String
    version: File.Version
}

struct DuplicateGroup
{
    entries: Array!{u32}
}

struct DuplicateReport
{
    groups:  Array!{DuplicateGroup}
    skipped: u64
}

private struct DuplicateMatch
{
    first: u32
    group: u32 = NoEntry
}

// The size buckets and the current file's digest survive a switch to another tab.
struct DuplicateScan
{
    cursor: u64
    sizes: HashTable!{u64, u32}
    pending: Array!{u32}
    next: u64
    matches: HashTable!{String, DuplicateMatch}
    links: HashSet!{String}
    report: DuplicateReport
    active: bool
    version: File.Version
    offset: u64
    digest: Hash.Sha256
    buffer: Array!{u8}
}

impl DuplicateScan
{
    mtd const hasMore(model: *const Model)->bool => .cursor < model.entries.count or .next < .pending.count

    mtd advance(model: *const Model)
    {
        let last = Math.min(model.entries.count, .cursor + 2048)
        while .cursor < last and not Swag.isCancelled()
        {
            let id = cast(u32, .cursor)
            let entry = ref model.entries[id]
            .cursor += 1
            if entry.directory or entry.link
            {
                continue
            }

            if let first = .sizes.tryFind(entry.bytes)
            {
                if first.value != NoEntry
                {
                    .pending.add(first.value)
                    first.value = NoEntry
                }
                .pending.add(id)
            }
            else
            {
                .sizes.add(entry.bytes, id)
            }
        }

        let deadline = Time.monotonicMicroseconds() + 16_000
        var budget = 4 * 1024 * 1024_u64
        while .next < .pending.count and budget and not Swag.isCancelled() and Time.monotonicMicroseconds() < deadline
        {
            let id = .pending[.next]
            let file = ref model.entries[id]
            catch .readCandidate(id, file, ref budget, deadline)
            {
                .report.skipped += 1
                .completeCandidate()
            }
        }

        if .next == .pending.count
        {
            .pending.clear()
            .next = 0
        }
    }

    private mtd readCandidate(id: u32, file: *const Entry, budget: *u64, deadline: u64) fail
    {
        var stream = try File.openReadRegular(file.path)
        let version = try stream.version()
        let linked = version.hardLinkKey()
        if not .active
        {
            if version.size() != file.bytes
            {
                .report.skipped += 1
                .completeCandidate()
                return
            }

            if linked.count and .links.contains(linked)
            {
                .completeCandidate()
                return
            }
            .version = version
            .active = true
        }
        else if not version.sameVersion(.version)
        {
            .report.skipped += 1
            .completeCandidate()
            return
        }

        if .buffer.isEmpty()
        {
            .buffer.resize(256 * 1024)
        }
        if .offset
        {
            discard try stream.seek(.Begin, .offset)
        }
        while .offset < file.bytes and deref budget and not Swag.isCancelled() and Time.monotonicMicroseconds() < deadline
        {
            let wanted = Math.min(Math.min(.buffer.count, deref budget), file.bytes - .offset)
            let count = try stream.read(.buffer.toSlice()[until wanted])
            if not count
            {
                .report.skipped += 1
                .completeCandidate()
                return
            }

            .digest.update(.buffer.toSlice()[until count])
            .offset += count
            deref budget -= count
        }
        if .offset != file.bytes or Swag.isCancelled()
        {
            return
        }

        if not (try stream.version()).sameVersion(.version)
        {
            .report.skipped += 1
            .completeCandidate()
            return
        }

        if linked.count
        {
            .links.add(linked)
        }
        let key = Format.toString("%/%", file.bytes, digestText(ref .digest))
        if let match = .matches.tryFind(key)
        {
            if match.value.group == NoEntry
            {
                match.value.group = cast(u32, .report.groups.count)
                .report.groups.resize(.report.groups.count + 1)
                .report.groups.backPtr().entries.add(match.value.first)
            }
            .report.groups[match.value.group].entries.add(id)
        }
        else
        {
            .matches.add(key, {first: id})
        }

        .completeCandidate()
    }

    private mtd completeCandidate()
    {
        .active = false
        .next += 1
        .offset = 0
        .digest = {}
    }
}

func findDuplicates(candidates: [..] const DuplicateCandidate)->DuplicateReport fail
{
    var sizes: HashTable!{u64, u64}
    for ref candidate in candidates
    {
        let bytes = candidate.version.size()
        if let count = sizes.tryFind(bytes)
        {
            count.value += 1
        }
        else
        {
            sizes.add(bytes, 1)
        }
    }

    var report: #returntype
    var hashes: HashTable!{String, u64}
    var links:  HashSet!{String}
    var buffer: Array!{u8}
    buffer.resize(256 * 1024)
    for ref candidate in candidates
    {
        if Swag.isCancelled()
        {
            break
        }

        let bytes = candidate.version.size()
        if sizes.find(bytes).value < 2
        {
            continue
        }

        let linked = candidate.version.hardLinkKey()
        if linked.count and links.contains(linked)
        {
            continue
        }

        let digest = catch hashCandidate(candidate, buffer.toSlice())
        {
            report.skipped += 1
            continue
        }

        if digest.isEmpty()
        {
            report.skipped += 1
            continue
        }

        if linked.count
        {
            links.add(linked)
        }

        let key = Format.toString("%/%", bytes, digest)
        if let group = hashes.tryFind(key)
        {
            report.groups[group.value].entries.add(candidate.entry)
        }
        else
        {
            hashes.add(key, report.groups.count)
            var group: DuplicateGroup
            group.entries.add(candidate.entry)
            report.groups.add(#move group)
        }
    }

    var index = report.groups.count
    while index
    {
        index -= 1
        if report.groups[index].entries.count < 2
        {
            report.groups.removeAtOrdered(index)
        }
    }

    return report
}

private func hashCandidate(candidate: *const DuplicateCandidate, buffer: [..] u8)->String fail
{
    var stream = try File.openReadRegular(candidate.path)
    let before = try stream.version()
    if not before.sameVersion(candidate.version)
    {
        return {}
    }

    var digest: Hash.Sha256
    var remaining = before.size()
    while remaining and not Swag.isCancelled()
    {
        let count = try stream.read(buffer[until Math.min(buffer.count, remaining)])
        if not count
        {
            return {}
        }

        digest.update(buffer[until count])
        remaining -= count
    }

    if remaining or not (try stream.version()).sameVersion(before)
    {
        return {}
    }

    return digestText(ref digest)
}

private func digestText(digest: *Hash.Sha256)->String
{
    var text: String
    for word in digest.finalize()
    {
        text += Format.toString("%{X08}", word)
    }

    return text
}
