#global #[Swag.StrictSafety, Swag.NeverLocks]
#global namespace Swag

// Reads the eight aggregate CPU counters after the "cpu " prefix. Guest counters are already
// included in user and nice. A missing field or overflowing sum leaves the sample invalid.
internal func __readProcCpuPressure(line: [..] const u8, sample: *WorkPressure)->bool
{
    var offset = 0_u64
    for index in 8_u32
    {
        let (value, present) = procUnsigned(line, ref offset)
        if not present or
           value > Swag.U64.Max - sample.totalTicks or
           ((index == 3 or index == 4) and value > Swag.U64.Max - sample.idleTicks)
        {
            return false
        }

        sample.totalTicks += value
        if index == 3 or index == 4
        {
            sample.idleTicks += value
        }
    }

    return true
}

// Reads the physical and commit counters from a /proc/meminfo snapshot. A missing or unreadable
// counter leaves the memory sample invalid.
internal func __readProcMemoryPressure(memory: [..] const u8, sample: *WorkPressure)
{
    var lineStart = 0_u64
    var fields    = 0_u32
    var committed = 0_u64
    while lineStart < memory.count
    {
        var lineEnd = lineStart
        while lineEnd < memory.count and memory[lineEnd] != 10
        {
            lineEnd += 1
        }

        let line = memory[lineStart until lineEnd]
        const Names = ["MemTotal:", "MemAvailable:", "CommitLimit:", "Committed_AS:"]
        for name, index in Names
        {
            if line.count < name.count or cast(string, line[until name.count]) != name
            {
                continue
            }

            var offset         = name.count
            let (value, valid) = procUnsigned(line, ref offset)
            if not valid or value > Swag.U64.Max / 1024
            {
                break
            }

            fields |= 1_u32 << cast(u32, index)
            switch index
            {
            case 0: sample.physicalBytes = value * 1024
            case 1: sample.availableBytes = value * 1024
            case 2: sample.commitBytes = value * 1024
            case 3: committed = value * 1024
            }

            break
        }

        lineStart = lineEnd + 1
    }

    sample.memoryValid = fields == 15
    sample.availableCommitBytes = committed < sample.commitBytes ? sample.commitBytes - committed : 0
}

private func procUnsigned(bytes: [..] const u8, offset: *u64)->(u64, bool)
{
    while deref offset < bytes.count and (bytes[deref offset] == 32 or bytes[deref offset] == 9)
    {
        deref offset += 1
    }

    let start = deref offset
    var value = 0_u64
    while deref offset < bytes.count
    {
        let digit = bytes[deref offset]
        if digit < 48 or digit > 57
        {
            break
        }

        let number = cast(u64, digit - 48)
        if value > (Swag.U64.Max - number) / 10_u64
        {
            return (0, false)
        }

        value        = value * 10_u64 + number
        deref offset += 1
    }

    let terminated = deref offset == bytes.count or bytes[deref offset] == 32 or bytes[deref offset] == 9
    return (value, deref offset != start and terminated)
}

#static if #command == Swag.CompilerCommand.Test
{
    func testProcCpuPressure(line: string)->WorkPressure
    {
        var sample: WorkPressure
        sample.cpuValid = __readProcCpuPressure(cast([..] const u8, line), ref sample)
        return sample
    }

    func testProcMemoryPressure(text: string)->WorkPressure
    {
        var sample: WorkPressure
        __readProcMemoryPressure(cast([..] const u8, text), ref sample)
        return sample
    }
}
