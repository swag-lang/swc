#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global internal

using Core

// Samples the process's unified cgroup at the standard Linux mount.
func pipelineCgroupHeadroom()->u64
{
    const Prefix = "0::/"
    let membership = catch File.readAllText("/proc/self/cgroup") { return Swag.U64.Max }
    for line in Tokenize.splitLines(membership) where Utf8.startsWith(line, Prefix)
    {
        return cgroupMemoryHeadroom("/sys/fs/cgroup", line[Prefix.count until])
    }

    return Swag.U64.Max
}

// A group can allocate at most what remains under its own and its visible ancestors' limits.
// The maximum value represents a missing or unlimited bound.
func cgroupMemoryHeadroom(root, relative: string)->u64
{
    if Utf8.startsWith(relative, "/")
    {
        return Swag.U64.Max
    }

    // A group outside the current namespace can be named with parent components.
    for part in Tokenize.split(relative, '/'_u8) where part == ".." or part == "."
    {
        return Swag.U64.Max
    }

    let group = Path.combine(root, relative)
    if not Directory.exists(group)
    {
        return Swag.U64.Max
    }

    var path = relative
    var remaining = Swag.U64.Max
    for
    {
        let directory = Path.combine(root, path)
        let limit     = readCgroupMemoryCounter(Path.combine(directory, "memory.max"))
        if limit != Swag.U64.Max
        {
            let used = readCgroupMemoryCounter(Path.combine(directory, "memory.current"))
            if used != Swag.U64.Max
            {
                remaining = Math.min(remaining, used >= limit ? 0_u64 : limit - used)
            }
        }

        if not path.count
        {
            return remaining
        }

        let split = Utf8.lastIndexOf(path, "/")
        path = split == Swag.U64.Max ? "" : path[until split]
    }
}

// Finite cgroup counters are decimal bytes. An unlimited, absent or malformed counter
// cannot establish a memory bound.
private func readCgroupMemoryCounter(path: string)->u64
{
    let content = catch File.readAllText(path) { return Swag.U64.Max }
    let text    = Latin1.trim(content)
    for byte in text where byte < '0' or byte > '9'
    {
        return Swag.U64.Max
    }

    let value = catch StrConv.parseU64(text) { return Swag.U64.Max }
    return value.ovf ? Swag.U64.Max : value.value
}
