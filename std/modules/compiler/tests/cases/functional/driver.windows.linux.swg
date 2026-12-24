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

// The time that a `#run` keeps is not taken for a number made from an address, although two evaluations never give the same.
#test
{
    const Source = #raw """
        #[Swag.Foreign(module: "kernel32", link: "kernel32", callconv: .C)]
        func GetLocalTime(time: *[8] u16)
        func isHigh(time: *[8] u16)->bool => (cast(u64, time) >> 4) == 0
        const Milliseconds = #run
        {
            var first, last: [8] u16
            GetLocalTime(ref first)
            last = first
            while last[7] == first[7]
            {
                GetLocalTime(ref last)
            }

            return isHigh(ref last) ? 0_u16 : last[7]
        }
        #main { Swag.print(Milliseconds) }
        """
    let built = buildForWindows(Source, "-bc devmode")
    Swag.require(built.contains("exit 0\n"), built.toString())
}

// The modules that a `#run` needs have started, as far as this machine can. What a library of Windows would have given a
// value is refused where the `#run` reaches it, and only there.
#test
{
    const Setup = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .%\n    cfg.moduleNamespace = \"%\"\n}\n"

    func build(run: string)->String
    {
        var work: DriverWorkspace
        work.add("w/modules/lib/module.swg", Format.toString(Setup, "SharedLibrary", "Lib"))
        work.add("w/modules/app/module.swg", String.join("#import(\"lib\")\n", Format.toString(Setup, "Executable", "App")))
        work.add("w/modules/lib/src/a.swg", #raw """
            #[Swag.Foreign(module: "kernel32", link: "kernel32", callconv: .C)]
            {
                func QueryPerformanceFrequency(value: *u64)->s32
                func VirtualAlloc(address: maybe *void, size: u64, kind, protection: u32)->maybe *void
            }
            var g_Frequency: u64
            var g_Ready:     s32
            #init { discard QueryPerformanceFrequency(ref g_Frequency) }
            #init
            {
                let page = cast([*] u8, unwrap VirtualAlloc(null, 4096, 0x3000, 4))
                page[0] = 7
                g_Ready = page[0] + 1
            }
            public func frequency()->u64 => g_Frequency
            public func ready()->s32 => g_Ready
            """)
        work.add("w/modules/app/src/a.swg", Format.toString("var sum: s32\n#run { % }\n#main { Swag.print(sum) }\n", run))
        return work.run("build -w w -m app --os windows -od out")
    }

    let started = build("sum = Lib.ready(); Swag.require(sum == 8)")
    Swag.require(started.contains("exit 0\n"), started.toString())
    let unused = build("sum = Lib.ready() == 8 ? 1 : cast(s32, Lib.frequency()); Swag.require(sum == 1)")
    Swag.require(unused.contains("exit 0\n"), unused.toString())
    let refused = build("sum = cast(s32, Lib.frequency())")
    Swag.require(refused.contains("it uses 'g_Frequency', whose value only the running program computes"), refused.toString())
}
