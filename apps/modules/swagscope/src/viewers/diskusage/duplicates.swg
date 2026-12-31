#global #[Swag.StrictSafety]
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

private struct DuplicateSize
{
    head:  u32 = NoEntry
    count: u32
}

private struct DuplicateMember
{
    bytes:          u64
    previous:       u32 = NoEntry
    following:      u32 = NoEntry
    digest:         u32 = NoEntry
    digestPosition: u32
    revision:       u32
    tracked:        bool
    queued:         bool
    skipped:        bool
}

private struct DuplicateDigest
{
    key:      String
    members:  Array!{u32}
    position: u32 = NoEntry
}

private struct DuplicateTicket
{
    id:       u32
    revision: u32
}

// The size buckets and the current file's digest survive a switch to another tab.
struct DuplicateScan
{
    cursor:      u64
    sizes:       HashTable!{u64, DuplicateSize}
    members:     Array!{DuplicateMember}
    pending:     Array!{DuplicateTicket}
    next:        u64
    matches:     HashTable!{String, u32}
    digests:     Array!{DuplicateDigest}
    freeDigests: Array!{u32}
    groups:      Array!{u32}
    skipped:     u64
    active:      bool
    version:     File.Version
    offset:      u64
    digest:      Hash.Sha256
    buffer:      Array!{u8}
}

impl DuplicateScan
{
    mtd const hasMore(model: *const Model)->bool => .cursor < model.entries.count or .next < .pending.count

    mtd const groupCount()->u64 => .groups.count

    mtd const groupMembers(index: u64)->[..] const u32 => .digests[.groups[index]].members.toSlice()

    mtd invalidate(model: *const Model, id: u32)
        where ends .pending
        where ends .digests
        where ends .sizes
        where ends .freeDigests
        where ends .groups
    {
        if id >= .cursor
        {
            return
        }

        let member = ref .members[id]
        if member.tracked
        {
            let size = unwrap .sizes.tryFind(member.bytes)
            if member.previous != NoEntry
            {
                .members[member.previous].following = member.following
            }
            else
            {
                size.value.head = member.following
            }

            if member.following != NoEntry
            {
                .members[member.following].previous = member.previous
            }

            size.value.count -= 1
            if not size.value.count
            {
                .sizes.remove(member.bytes)
            }

            .removeDigest(id)
            if member.skipped
            {
                .skipped -= 1
            }
        }

        if .active and .pending[.next].id == id
        {
            .completeCandidate()
        }

        deref member = {revision: member.revision + 1}
        .track(id, ref model.entries[id])
    }

    private mtd track(id: u32, entry: *const Entry)
    {
        if entry.removed or entry.directory or entry.link or entry.sharedAllocation
        {
            return
        }

        let member = ref .members[id]
        let size   = .sizes.add(entry.bytes, DuplicateSize{}, updateValue: false)
        member.tracked   = true
        member.bytes     = entry.bytes
        member.following = size.value.head
        if size.value.head != NoEntry
        {
            .members[size.value.head].previous = id
        }

        if size.value.count == 1
        {
            .enqueue(size.value.head)
        }

        size.value.head  = id
        size.value.count += 1
        if size.value.count >= 2
        {
            .enqueue(id)
        }
    }

    private mtd enqueue(id: u32)
    {
        let member = ref .members[id]
        if not member.queued and member.digest == NoEntry and not member.skipped
        {
            member.queued = true
            .pending.add({id, member.revision})
        }
    }

    mtd advance(model: *const Model)
        where ends .members
        where ends .pending
        where ends .buffer
        where ends .sizes
        where ends .digests
        where ends .freeDigests
        where ends .groups
        where ends .matches
    {
        let last = Math.min(model.entries.count, .cursor + 2048)
        while .cursor < last and not Swag.isCancelled()
        {
            let id = cast(u32, .cursor)
            .members.resize(.cursor + 1)
            .cursor += 1
            .track(id, ref model.entries[id])
        }

        let deadline = Time.monotonicMicroseconds() + 16_000
        var budget   = 4 * 1024 * 1024_u64
        while .next < .pending.count and
              budget and
              not Swag.isCancelled() and
              Time.monotonicMicroseconds() < deadline
        {
            let ticket = .pending[.next]
            let member = ref .members[ticket.id]
            if member.revision != ticket.revision
            {
                .next += 1
                continue
            }

            let size = unwrap .sizes.tryFind(member.bytes)
            if size.value.count < 2 and not .active
            {
                .completeCandidate()
                continue
            }

            catch .readCandidate(ticket.id, ref model.entries[ticket.id], ref budget, deadline)
            {
                .skipCandidate()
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
        var stream  = try File.openReadRegular(file.path)
        let version = try stream.version()
        if not .active
        {
            if version.size() != file.bytes
            {
                .skipCandidate()
                return
            }

            .version = version
            .active  = true
        }
        else if not version.sameVersion(.version)
        {
            .skipCandidate()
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

        while .offset < file.bytes and
              deref budget and
              not Swag.isCancelled() and
              Time.monotonicMicroseconds() < deadline
        {
            let wanted = Math.min(Math.min(.buffer.count, deref budget), file.bytes - .offset)
            let count  = try stream.read(.buffer.toSlice()[until wanted])
            if not count
            {
                .skipCandidate()
                return
            }

            .digest.update(.buffer.toSlice()[until count])
            .offset      += count
            deref budget -= count
        }

        if .offset != file.bytes or Swag.isCancelled()
        {
            return
        }

        if not (try stream.version()).sameVersion(.version)
        {
            .skipCandidate()
            return
        }

        let key = Format.toString("%/%", file.bytes, digestText(ref .digest))
        .addDigest(id, key)
        .completeCandidate()
    }

    private mtd addDigest(id: u32, key: string)
    {
        var group: u32
        if let match = .matches.tryFind(String.from(key))
        {
            group = match.value
        }
        else
        {
            group = .freeDigests.isEmpty() ? cast(u32, .digests.count) : .freeDigests.popBack()
            if group == .digests.count
            {
                .digests.resize(.digests.count + 1)
            }

            .digests[group].key = key
            discard .matches.add(String.from(key), group)
        }

        let bucket = ref .digests[group]
        let member = ref .members[id]
        member.digest         = group
        member.digestPosition = cast(u32, bucket.members.count)
        bucket.members.add(id)
        if bucket.members.count == 2
        {
            bucket.position = cast(u32, .groups.count)
            .groups.add(group)
        }
    }

    private mtd removeDigest(id: u32)
    {
        let member = ref .members[id]
        if member.digest == NoEntry
        {
            return
        }

        let bucket = ref .digests[member.digest]
        let last   = bucket.members.back()
        bucket.members.removeAt(member.digestPosition)
        .members[last].digestPosition = member.digestPosition
        if bucket.members.count == 1 and bucket.position != NoEntry
        {
            let finalGroup = .groups.back()
            .groups.removeAt(bucket.position)
            .digests[finalGroup].position = bucket.position
            bucket.position = NoEntry
        }
        else if bucket.members.isEmpty()
        {
            .matches.remove(bucket.key)
            deref bucket = {}
            .freeDigests.add(member.digest)
        }
    }

    private mtd skipCandidate()
    {
        .members[.pending[.next].id].skipped = true
        .skipped += 1
        .completeCandidate()
    }

    private mtd completeCandidate()
    {
        .active = false
        .members[.pending[.next].id].queued = false
        .next   += 1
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
