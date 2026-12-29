#global if #os == Swag.TargetOs.Linux
#global private
#global #[Swag.StrictSafety]

using Core

func memoryCounters(directory, limit, current: string)
{
    discard expect File.writeAllText(Path.combine(directory, "memory.max"), limit)
    discard expect File.writeAllText(Path.combine(directory, "memory.current"), current)
}

// An unlimited leaf still shares a finite ancestor's headroom. Exhausted capacity stays zero,
// while missing and malformed counters leave the closest valid limits in effect.
#test
{
    let root  = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("pipeline-memory-%", Guid128.random()))
    let group = Path.combine(root, "parent")
    let leaf  = Path.combine(group, "view")
    expect Directory.create(leaf, recurse: true)
    defer catch Directory.delete(root, recurse: true)

    memoryCounters(root, "max\n", "200\n")
    memoryCounters(group, "1200\n", "200\n")
    memoryCounters(leaf, "max\n", "60\n")
    Swag.require(cgroupMemoryHeadroom(root, "parent/view") == 1000)

    memoryCounters(root, "1100\n", "1060\n")
    Swag.require(cgroupMemoryHeadroom(root, "parent/view") == 40)
    memoryCounters(leaf, "10\n", "11\n")
    Swag.require(cgroupMemoryHeadroom(root, "parent/view") == 0)

    memoryCounters(leaf, "0x0\n", "0\n")
    Swag.require(cgroupMemoryHeadroom(root, "parent/view") == 40)
    memoryCounters(root, "18446744073709551616\n", "1060\n")
    Swag.require(cgroupMemoryHeadroom(root, "parent/view") == 1000)

    expect File.delete(Path.combine(group, "memory.current"))
    Swag.require(cgroupMemoryHeadroom(root, "parent/view") == Swag.U64.Max)
    Swag.require(cgroupMemoryHeadroom(root, "../other") == Swag.U64.Max)
    Swag.require(cgroupMemoryHeadroom(root, "/other") == Swag.U64.Max)
}
