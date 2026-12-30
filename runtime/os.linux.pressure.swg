#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux

namespace __LinuxRT
{
    #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
    func sysconf(name: s32)->s64
}

private enum ProcPressureFile
{
    Cpu
    Memory
}

private func __linuxReadProc(file: ProcPressureFile, buffer: [..] u8)->u64
{
    let path = file == .Cpu ? "/proc/stat" : "/proc/meminfo"
    var descriptor: s32
    #[Swag.Trusted("Both path literals end with a zero, and open reads the path only during the call")]
    {
        descriptor = __LinuxRT.open(path.buffer, __LinuxRT.CloseOnExec)
    }

    if descriptor < 0
    {
        return 0
    }

    defer
    {
        #[Swag.Trusted("This function owns the open descriptor, and close only takes its number")]
        {
            discard __LinuxRT.close(descriptor)
        }
    }

    var count = 0_u64
    while count < buffer.count
    {
        let remaining = buffer[count until]
        var amount: s64
        #[Swag.Trusted("Linux read writes at most the bytes of this slice during the call")]
        {
            amount = __LinuxRT.read(descriptor, remaining.buffer, remaining.count)
        }

        if amount == 0
        {
            return count
        }

        if amount < 0
        {
            var error: s32
            #[Swag.Trusted("The C library returns the address of this thread's errno, read here before another call")]
            {
                error = deref __LinuxRT.__errno_location()
            }

            if error != __LinuxRT.Interrupted
            {
                return 0
            }

            continue
        }

        let length = cast(u64, amount)
        if length > remaining.count
        {
            return 0
        }

        if file == .Cpu
        {
            for byte, index in remaining[until length] where byte == 10
            {
                return count + index
            }
        }

        count += length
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
    let cpuLength = __linuxReadProc(.Cpu, buffer)
    if cpuLength >= 4 and cast(string, buffer[until 4]) == "cpu "
    {
        let valid = Swag.__readProcCpuPressure(buffer[4 until cpuLength], ref result)

        var frequency: s64
        #[Swag.Trusted("The C library reads the numerical query and returns one number")]
        {
            frequency = __LinuxRT.sysconf(2)     // _SC_CLK_TCK
        }

        if valid and frequency > 0
        {
            var process: __LinuxRT.Timespec
            var sampled: bool
            #[Swag.Trusted("The process clock writes one timespec and retains no address")]
            {
                sampled = __LinuxRT.clock_gettime(2, ref process) == 0     // CLOCK_PROCESS_CPUTIME_ID
            }

            if sampled
            {
                let ticksPerSecond    = cast(u64, frequency)
                let wholeSecondsTicks = cast(u64, process.seconds) * ticksPerSecond
                let subsecondTicks    = cast(u64, process.nanoseconds) * ticksPerSecond / 1_000_000_000_u64
                result.processTicks = wholeSecondsTicks + subsecondTicks
                result.cpuValid     = true
            }
        }
    }

    let memoryLength = __linuxReadProc(.Memory, buffer)
    Swag.__readProcMemoryPressure(buffer[until memoryLength], ref result)
    return result
}
