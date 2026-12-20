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

    var text: String
    for word in digest.finalize()
    {
        text += Format.toString("%{X08}", word)
    }

    return text
}
