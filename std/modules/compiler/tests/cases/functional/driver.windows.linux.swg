#global if #os == Swag.TargetOs.Linux
#global private

using Core

// Builds `source` for Windows on this machine, and returns what the compiler prints.
private func buildForWindows(source, options: string)->String
{
    var work: DriverWorkspace
    work.add("a.swg", source)
    return work.run(Format.toString("build -f a.swg --os windows -od out %", options))
}

// A `#run` can read the clock, take a lock and allocate pages, although the libraries of Windows are not here.
#test
{
    const Source = #raw """
        #[Swag.Foreign(module: "kernel32", link: "kernel32", callconv: .C)]
        {
            func GetLocalTime(time: *[8] u16)
            func AcquireSRWLockExclusive(lock: *u64)
            func TryAcquireSRWLockExclusive(lock: *u64)->u8
            func VirtualAlloc(address: maybe *void, size: u64, kind, protection: u32)->maybe *void
            func VirtualFree(address: maybe *void, size: u64, kind: u32)->s32
            func TlsAlloc()->u32
            func TlsSetValue(slot: u32, value: u64)->s32
            func TlsGetValue(slot: u32)->u64
        }
        const Year = #run
        {
            var time: [8] u16
            GetLocalTime(ref time)
            return time[0]
        }
        #assert(Year >= 2024 and Year < 10000)
        const Kept = #run
        {
            var lock: u64
            AcquireSRWLockExclusive(ref lock)
            let locked = TryAcquireSRWLockExclusive(ref lock)
            let slot   = TlsAlloc()
            discard TlsSetValue(slot, 40)
            let pages = cast([*] u8, unwrap VirtualAlloc(null, 0x4000_0000, 0x3000, 4))
            let first = pages[5]
            pages[0x3FFF_FFFF] = 1
            discard VirtualFree(pages, 4096, 0x4000)
            let result = cast(s32, TlsGetValue(slot)) + locked + first + pages[0x3FFF_FFFF]
            discard VirtualFree(pages, 0, 0x8000)
            return result
        }
        #assert(Kept == 42)
        #main { Swag.print(Year, Kept) }
        """
    for config in ["devmode", "release"]
    {
        let built = buildForWindows(Source, Format.toString("-bc %", config))
        Swag.require(Utf8.contains(cast([..] const u8, built), "exit 0\n"), built.toString())
    }
}

// What else belongs to the system is refused.
#test
{
    const Source = #raw """
        #[Swag.Foreign(module: "kernel32", link: "kernel32", callconv: .C)]
        func GetTickCount()->u32
        const Ticks = #run GetTickCount()
        #main { Swag.print(Ticks) }
        """
    let built = buildForWindows(Source, "")
    Swag.require(Utf8.contains(cast([..] const u8, built), "it calls 'GetTickCount', which only the running program has"), built.toString())
}

// Such a `#run` can be as long as one that has machine code, which nothing gives it here.
#test
{
    const Source = #raw """
        #[Swag.Foreign(module: "kernel32", link: "kernel32", callconv: .C)]
        func GetLocalTime(time: *[8] u16)
        func mix(count: u64)->u64
        {
            var sum: u64
            for i in count { sum ^= i * 3 + (sum >> 3) }
            return sum
        }
        const Mixed = #run
        {
            var time: [8] u16
            GetLocalTime(ref time)
            return mix(130_000_000) ^ time[7]
        }
        #main { Swag.print(Mixed) }
        """
    let built = buildForWindows(Source, "-bc devmode")
    Swag.require(Utf8.contains(cast([..] const u8, built), "exit 0\n"), built.toString())
}
