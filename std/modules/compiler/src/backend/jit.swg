#global public

using Core

// States why a compiled program stopped before its function returned.
enum JitStop: u8
{
    None     // It did not: the function returned
    Trap     // It ran a [[Compiler.IrOp.Trap]], divided an integer by zero, or used memory that it does not own
    StackOverflow     // It used more stack than [[Compiler.JitOptions.stackSize]]
    Host     // The host asked for it with [[Compiler.JitProgram.stop]]
}

// Reports where a compiled program stopped, and why.
struct JitTrap
{
    public reason:   JitStop     // Why it stopped
    public code:     IrTrap      // What went wrong; only meaningful for a `Trap` and a `Host` stop
    public function: u32         // Index of the function in the module, zero for a `Host` stop
    public position: u32         // Byte offset in the source, zero except for a `Trap`
}

// Selects how a module is compiled.
struct JitOptions
{
    // Stack in bytes that one call from the host may use, or zero for no limit.
    //
    // Keep it below what the calling thread has left: past it, the system stops the process.
    public stackSize: u64 = 512 * 1024

    // Largest number of threads that compile, or zero for one per processor. The code does not depend on it.
    public workers: u32 = 1

    // The data of the module only has its size: the caller writes it in the program, which starts with zeros.
    internal skipsData: bool
}

// Holds a module compiled to machine code, in memory it owns.
//
// Every function can be called through [[Compiler.JitProgram.address]] with the C convention of
// the platform. A program that traps does not stop the process: the call returns zero at once, and
// [[Compiler.JitProgram.trap]] tells what happened.
//
// ```swag
// #[Swag.CallingConvention(.C)]
// alias Square = func(s64)->s64
//
// let program = try JitProgram.compile(ref module)
// let square  = cast(Square, program.address(0))
// let result  = square(12)
// let trap    = program.trap()
// if trap.reason != .None
// {
//     Console.println("stopped at ", trap.position)
// }
// ```
//
// A program has one copy of its global variables, and one thread of the host at a time can call it. The
// program can give the address of a function to the system, which calls it on other threads meanwhile:
// their stack has no limit but its own, and a trap there ends the call and is reported like any other.
// The addresses it gave are no longer valid once it is dropped.
#[Swag.NoCopy]
struct JitProgram
{
    private
    {
        memory:   ExecutableMemory
        context:  maybe *X64.Context
        entries:  Array!{u32}     // Offset of the entry of each function
        sites:    Array!{X64.TrapSite}
        faults:   Array!{Faults.FaultMap}     // One for each part, at an address that does not change
        dataSize: u64
        codeSize: u64
        isOpen:   bool     // It calls foreign functions, which can start other threads
        second:   u32      // Place of the second part, or zero
        later:    maybe *JitImage     // Second part, once it is there
    }
}

// Every trap, by number.
private const TrapCodes: [14] IrTrap = [
    .Unreachable, .Assert, .Bounds, .DivideByZero, .Overflow, .NullAddress, .InvalidCast, .Domain, .WrongCase,
    .Breakpoint, .Uncaught, .BadAddress, .BadShift, .BadCount]

// Marks a stop asked by the host, above the numbers of the trap sites.
private const HostStop = 0x8000_0000_u32

impl JitProgram
{
    // Compiles every function of `module`, which is not needed afterwards.
    //
    // Fails when a host function has no address, when the program does not fit in two gigabytes, or
    // when the system refuses the memory. The module must be well formed: nothing checks it.
    func compile(module: *const IrModule, options: JitOptions = {})->JitProgram fail
    {
        return try compileFor(module, options, X64.abiOf(#os == Swag.TargetOs.Windows ? .Windows : .SystemV))
    }

    // Keeps the memory when other threads can still run the program: one that stopped did not wait for them.
    mtd opDrop()
    {
        for ref map in .faults
        {
            Faults.forget(map)
        }

        let context = .context
        if not .isOpen or context == null
        {
            return
        }

        if context.pending != 0 or Swag.atomicLoad(ref context.running) != 0
        {
            .memory.forget()
        }
    }

    // Takes the right to run from the code, for a program that other threads can still run and that is never dropped.
    //
    // They sleep from their next instruction on. On Windows, they go on.
    internal mtd abandon()
    {
        #static if #os == Swag.TargetOs.Linux
        {
            for ref map in .faults
            {
                Swag.atomicStore(ref map.isAbandoned, 1)
                Faults.takeSignals(map.code, map.code + map.end)
            }

            .memory.disarm(cast(u64, unwrap .context) - cast(u64, unwrap .memory.pages))
        }
    }

    // Returns the address of function `index`, to be called with the C convention.
    mtd const address(index: u32)->*const void => unwrap .memory.pages + .entries[index]

    // Returns the address of byte `offset` of the module data, where the global variables live.
    mtd const dataAddress(offset: u64)->*void
    {
        Swag.assert(offset <= .dataSize)
        return cast([*] u8, unwrap .context) + #sizeof(X64.Context) + offset
    }

    // Returns the size in bytes of the machine code, constants included.
    mtd const machineCodeSize()->u64 => .codeSize

    // Returns what stopped the last call from the host, if anything did.
    //
    // The next call forgets it, except for a call made while another one is running.
    mtd const trap()->JitTrap
    {
        let context = unwrap .context
        let pending = context.pending
        if not pending
        {
            return {}
        }

        if pending & HostStop
        {
            return JitTrap{.Host, TrapCodes[pending & 0xFF], 0, 0}
        }

        let later = .later
        let site  = pending <= .sites.count or later == null ? .sites[pending - 1] : later.sites[pending - 1]
        return JitTrap{site.reason == .StackOverflow ? .StackOverflow : .Trap, TrapCodes[site.code], site.function, site.position}
    }

    // Stops the program as soon as the running host function returns to it.
    //
    // This is how a function that the program calls reports an error. It has no effect outside of
    // such a call.
    mtd stop(code: IrTrap)
    {
        let context = unwrap .context
        if context.entry and not context.pending
        {
            context.pending = HostStop | cast(u32, code)
        }
    }

    // Compiles for the calling convention `abi`, which the host must then use for every call.
    internal func compileFor(module: *const IrModule, options: JitOptions, abi: X64.Abi)->JitProgram fail
    {
        for ref host in module.hosts
        {
            if not host.address and not host.isIndirect and not host.isWindows
            {
                fail Swag.SystemError{"a host function of the module has no address"}
            }
        }

        let image = try JitImage.make(module, options, abi, holdsData: false)
        var addresses: Array!{maybe *const void}
        for ref host in module.hosts
        {
            addresses.add(host.address)
        }

        return try load(image, addresses.toSlice(), options.skipsData ? [] : module.data.toSlice())
    }

    // Puts an image in memory, with the address of each of its host functions. `bytes` holds the data when the image
    // does not.
    internal func load(image: *const JitImage, hosts: [..] const maybe *const void, bytes: [..] const u8 = [])->JitProgram fail
    {
        let layout = image.layout
        var result: #returntype
        result.memory = try ExecutableMemory.reserve(layout.size)
        let pages = unwrap result.memory.pages
        Memory.copy(pages, image.code.storage(), image.code.count)
        Memory.copy(pages + layout.pool, image.pool.storage(), image.pool.count * 8)
        for address, i in hosts
        {
            deref cast(*u64, pages + layout.pool + (X64.FirstHost + i) * 8) = cast(u64, address)
        }

        let data  = pages + layout.data + #sizeof(X64.Context)
        var first = 0_u64
        for block in image.blocks
        {
            Memory.copy(data + block.at, image.data.storage() + first, block.size)
            first += block.size
        }

        // The memory of a program is zero at the start, and a page that nothing writes stays out of it.
        var at = 0_u64
        while at < bytes.count
        {
            let end = Math.min(at + DataPage, bytes.count)
            if not isZero(bytes[at until end])
            {
                Memory.copy(data + at, bytes.buffer + at, end - at)
            }

            at = end
        }

        for link in image.links
        {
            let word = cast(*u64, data + link.at)
            deref word = wordOfParts(link.parts, cast(u64, pages + link.target), deref word)
        }

        try result.memory.protect(layout.data & ~cast(u32, ExecutableMemory.pageSize() - 1))
        result.memory.describe(0, image.frames, image.frameCount)
        result.context  = cast(*X64.Context, pages + layout.data)
        result.context.stackSize = image.stackSize
        result.dataSize = image.dataSize
        result.codeSize = layout.pool + image.pool.count * 8
        result.isOpen   = image.isOpen
        result.entries  = image.entries
        result.sites    = image.sites
        result.second   = image.second
        result.faults.reserve(2)
        result.watch(image, cast(u64, pages), ref result.sites)
        return result
    }

    // Tells the second part of the program where the first one is. `entries` holds the entry of each function in the
    // second module, from [[entryOf]].
    internal mtd const places(entries: [..] const u32)->JitPlaces
        where result from me or entries
    {
        let start = cast(u64, unwrap .memory.pages)
        return {.second, cast(u32, .memory.size), cast(u32, cast(u64, unwrap .context) - start), entries, ref .sites}
    }

    // Returns the place of the entry of a function in the memory of the program.
    internal mtd const entryOf(function: u32)->u32 => .entries[function]

    // Adds the second part of a program that runs, which must stay alive as long as it. Nothing leads to its functions
    // yet.
    //
    // `changes` lists the words of the first data that are not the same any more. The program can have written in the
    // others.
    internal mtd extend(image: *JitImage, hosts: [..] const maybe *const void, data: [..] const u8, changes: *const JitChanges) fail
        where .later keeps image
        where ends .faults
        where ends .memory
    {
        let layout = image.layout
        let size   = layout.pool + image.pool.count * 8
        let room   = .second - (cast(u64, unwrap .context) - cast(u64, unwrap .memory.pages)) - #sizeof(X64.Context)
        if size > .memory.size - .second or data.count > room
        {
            fail Swag.SystemError{"the rest of the program is too large"}
        }

        let pages = .memory.pages + .second
        Memory.copy(pages, image.code.storage(), image.code.count)
        Memory.copy(pages + layout.pool, image.pool.storage(), image.pool.count * 8)
        for address, i in hosts
        {
            deref cast(*u64, pages + layout.pool + (X64.FirstHost + i) * 8) = cast(u64, address)
        }

        let start = cast([*] u8, .context) + #sizeof(X64.Context)
        Memory.copy(start + .dataSize, data.buffer + .dataSize, data.count - .dataSize)
        for word in changes.words
        {
            Memory.copy(start + word, data.buffer + word, 8)
        }

        for link in image.links where link.at >= .dataSize or changes.links.contains(link.at)
        {
            let word    = cast(*u64, start + link.at)
            let address = cast(u64, pages) + #wrap cast #wrap (u64, cast(s64, cast #bit (s32, link.target)))
            Swag.atomicStore(word, wordOfParts(link.parts, address, deref word))
        }

        try .memory.protect(ExecutableMemory.toPages(size), .second)
        .memory.describe(.second, image.frames, image.frameCount)
        .dataSize = data.count
        .codeSize += size
        .later    = image
        .isOpen   = .isOpen or image.isOpen
        .watch(image, cast(u64, pages), ref image.sites)
    }

    // Lets the program stop on the faults of an image whose code is at `code`. `sites` must not move.
    private mtd watch(image: *const JitImage, code: u64, sites: *Array!{X64.TrapSite})
    {
        .faults.add(Faults.FaultMap{image.lines, code, image.first, image.end, image.routine, image.site, ref sites[image.site - 1], image.entries, cast(u64, .context)})
        Faults.remember(ref .faults[.faults.count - 1])
    }

    // Makes the program call function `index` of the second part instead of the one of a slot.
    internal mtd fill(slot: u64, index: u32)
    {
        let image = unwrap .later
        let body  = unwrap .memory.pages + .second + image.entries[index] + X64.StubSize
        Swag.atomicStore(cast(*u64, .dataAddress(slot)), cast(u64, body))
    }
}

// Lists what a program changes in the data that it had when it started.
struct JitChanges
{
    words: Array!{u64}       // Offsets of the words with other bytes
    links: HashSet!{u32}     // Offsets of the addresses that lead elsewhere
}

impl JitChanges
{
    // Compares the module of a program that started with the same one later.
    func between(before, after: *const IrModule)->JitChanges
    {
        const BlockSize = 4096_u64
        var result: #returntype
        var at = 0_u64
        while at < before.data.count
        {
            let size = Math.min(BlockSize, before.data.count - at)
            if Memory.compare(before.data.storage() + at, after.data.storage() + at, size) != 0
            {
                for i in size / 8 where Memory.compare(before.data.storage() + at + i * 8, after.data.storage() + at + i * 8, 8) != 0
                {
                    result.words.add(at + i * 8)
                }
            }

            at += size
        }

        // A list of addresses only grows, except when a plain value replaces one.
        var others: HashTable!{u64, u64}
        for i in before.relocations.count
        {
            if i >= after.relocations.count or not isSame(before.relocations[i], after.relocations[i])
            {
                others.add(before.relocations[i].offset, i)
            }
        }

        for ref item, i in after.relocations where item.offset < before.data.count
        {
            if Memory.compare(before.data.storage() + item.offset, after.data.storage() + item.offset, 8) != 0
            {
                // Copying the word loses the address.
                result.links.add(cast(u32, item.offset))
                continue
            }

            if i < before.relocations.count and isSame(before.relocations[i], item)
            {
                continue
            }

            let known = others.tryFind(item.offset)
            if known == null or not isSame(before.relocations[known.value], item)
            {
                result.links.add(cast(u32, item.offset))
            }
        }

        return result
    }

    private func isSame(a, b: IrRelocation)->bool => a.offset == b.offset and
                                                     a.target == b.target and
                                                     a.isFunction == b.isFunction and
                                                     a.parts == b.parts
}
