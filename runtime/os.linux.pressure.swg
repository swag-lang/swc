#global if #os == Swag.TargetOs.Linux

namespace __LinuxRT
{
    #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
    func sysconf(name: s32)->s64
}

private func __linuxReadProc(path: string, buffer: [..] u8, firstLine: bool = false)->u64
{
    let descriptor = __LinuxRT.open(path.buffer, __LinuxRT.CloseOnExec)
    if descriptor < 0
    {
        return 0
    }

    defer discard __LinuxRT.close(descriptor)
    var count = 0_u64
    while count < buffer.count
    {
        let amount = __LinuxRT.read(descriptor, ref buffer[count], buffer.count - count)
        if amount == 0
        {
            return count
        }

        if amount < 0
        {
            if deref __LinuxRT.__errno_location() != __LinuxRT.Interrupted
            {
                return 0
            }

            continue
        }

        let end = count + cast(u64, amount)
        if firstLine
        {
            for index in count until end where buffer[index] == 10
            {
                return index
            }
        }

        count = end
    }

    // A truncated snapshot is unavailable, not a low-pressure sample.
    return 0
}

// System and process CPU counters use USER_HZ ticks. Memory has an independent validity bit:
// inaccessible procfs never turns into fabricated free capacity or an idle CPU.
func __hostWorkPressure()->Swag.WorkPressure
    where never locks
{
    var result: Swag.WorkPressure
    var buffer: [8192] u8
    let cpuLength = __linuxReadProc("/proc/stat", buffer, firstLine: true)
    if cpuLength >= 4 and cast(string, buffer[until 4]) == "cpu "
    {
        let valid = Swag.__readProcCpuPressure(buffer[4 until cpuLength], ref result)

        var process: __LinuxRT.Timespec
        let frequency = __LinuxRT.sysconf(2)     // _SC_CLK_TCK
        if valid and frequency > 0 and __LinuxRT.clock_gettime(2, ref process) == 0
        {
            let ticksPerSecond    = cast(u64, frequency)
            let wholeSecondsTicks = cast(u64, process.seconds) * ticksPerSecond
            let subsecondTicks    = cast(u64, process.nanoseconds) * ticksPerSecond / 1_000_000_000_u64
            result.processTicks = wholeSecondsTicks + subsecondTicks
            result.cpuValid     = true
        }
    }

    let memoryLength = __linuxReadProc("/proc/meminfo", buffer)
    Swag.__readProcMemoryPressure(buffer[until memoryLength], ref result)
    return result
}
