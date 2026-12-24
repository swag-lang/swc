#global internal

using Core

// Holds the machine code of a module, which does not depend on where it goes in memory.
//
// Another process of the same machine can load it too, when no constant of the module is an address.
struct JitImage
{
    layout:     X64.Layout
    code:       Array!{u8}
    pool:       Array!{u64}          // Constants, with the places of the addresses of the host functions
    data:       Array!{u8}           // Data of the module before it runs, without its long runs of zeros
    blocks:     Array!{JitBlock}     // Places of `data` in the module
    dataSize:   u64                  // Size of the data in the module
    links:      Array!{JitLink}
    entries:    Array!{u32}     // Offset of the entry of each function
    sites:      Array!{X64.TrapSite}
    lines:      Array!{Native.LineRow}     // Where the code comes from
    first:      u32     // Range of the functions
    end:        u32
    routine:    u32     // Offset of the routine that stops the program
    site:       u32     // Number of the trap site that receives the place of a fault
    stackSize:  u64
    isOpen:     bool     // It calls foreign functions, which can start other threads
    second:     u32      // Place of the second part of a program that starts without it, or zero
    frames:     u32      // Offset of the table that tells Windows how to leave each function
    frameCount: u32      // Entries of this table, after which the descriptions come
}

// Unit of the data that an image leaves out when it is all zeros.
internal const DataPage = 4096_u64

// Asks for a program that starts before all of its functions are compiled.
struct JitSplit
{
    slots:    [..] const u32      // Slot of each function plus one, or zero for one that never changes
    isAbsent: [..] const bool     // Its code comes later
    slotData: u64                 // Offset in the data of the addresses of the functions, by slot
    dataRoom: u64                 // Bytes to keep for the data that comes later
    codeRoom: u64                 // The same for the code

    // Function of the host that waits for the one of a slot: `func(context, slot: u64)`, with the C convention.
    await:   *const void
    context: u64
}

// Tells the second part of a program where the first one is.
struct JitPlaces
{
    start:   u32     // Offset of the second part in the memory of the program
    size:    u32     // Bytes of the whole program
    data:    u32     // Offset of the [[X64.Context]] and of the data
    entries: [..] const u32     // Entry in the first part of each function that has one, or `NoValue`
    sites:   *const Array!{X64.TrapSite}
}

impl JitPlaces
{
    mtd const entryOf(function: u32)->u32 => function < .entries.count ? .entries[function] : NoValue
}

// Tells where some bytes of the data go.
struct JitBlock
{
    at:   u32     // Offset in the module
    size: u32
}

// Asks for an address in the data.
struct JitLink
{
    at:     u32     // Offset in the data
    target: u32     // Offset in the memory of the program
    parts:  u8      // Bytes of the address that are written
}

impl JitImage
{
    // Compiles every function of `module`. The addresses of its host functions are not used.
    //
    // With `split`, some functions can come later. With `outer`, the result is what comes, for [[JitProgram.extend]].
    // Without `holdsData`, [[JitProgram.load]] needs the data of the module.
    func make(module: *const IrModule, options: JitOptions, abi: X64.Abi = X64.abiOf(#os == Swag.TargetOs.Windows ? .Windows : .SystemV), split: maybe *const JitSplit = null, outer: maybe *const JitPlaces = null, holdsData = true)->JitImage fail
    {
        var emitter = X64.Emitter{module: module, abi: abi, checkStack: options.stackSize != 0, hasPlaces: true, split: split, outer: outer}
        for ref host in module.hosts
        {
            emitter.isOpen = emitter.isOpen or host.library.length != 0 or host.isIndirect or host.isWindows
        }

        emitter.begin()
        if outer != null
        {
            // The numbers of the sites follow those of the first part.
            emitter.sites = deref outer.sites
        }

        X64.emitFunctions(ref emitter, options.workers)

        // The last site is for the faults of the processor.
        let end  = emitter.asm.size()
        let site = cast(u32, emitter.sites.count + 1)
        emitter.sites.add(X64.TrapSite{.Trap, 0, 0, 0})
        emitter.asm.finish()
        var result: #returntype
        var table:  Pe.UnwindTable
        let tableAt = emitter.pool.count
        if abi.kind == .Windows
        {
            var code: Native.Code
            code.map.frames = #move emitter.map.frames
            code.functions.reserve(module.functions.count)
            for i in module.functions.count
            {
                code.functions.add(Native.Range{emitter.functions[i], emitter.sizes[i]})
            }

            table = Pe.buildUnwind(ref code)
            result.frameCount = cast(u32, table.entries.count)
            emitter.pool.resize(tableAt + (table.entries.count * #sizeof(Pe.UnwindEntry) + table.bytes.count + 7) / 8)
        }

        result.layout = try X64.layOut(ref emitter, ExecutableMemory.pageSize())
        if split != null
        {
            result.second      = cast(u32, ExecutableMemory.toPages(result.layout.size + split.dataRoom))
            result.layout.size = result.second + split.codeRoom
            result.layout.code = cast(u32, result.layout.size)
        }
        else if outer != null
        {
            result.layout.code = outer.size
        }

        X64.link(ref emitter, result.layout)
        if result.frameCount != 0
        {
            // Every place counts from the start of the code.
            let entries = cast([*] Pe.UnwindEntry, emitter.pool.storage() + tableAt)
            let infos   = table.entries.count * #sizeof(Pe.UnwindEntry)
            result.frames = result.layout.pool + cast(u32, tableAt * 8)
            for ref it, i in table.entries
            {
                entries[i] = Pe.UnwindEntry{it.start, it.end, result.frames + cast(u32, infos) + it.info}
            }

            Memory.copy(cast([*] u8, entries) + infos, table.bytes.storage(), table.bytes.count)
        }

        result.stackSize = options.stackSize
        result.isOpen    = emitter.isOpen
        result.entries.reserve(module.functions.count)
        for i in module.functions.count
        {
            result.entries.add(emitter.stubOf(cast(u32, i)))
        }

        let start = (outer != null ? outer.data - #wrap outer.start : result.layout.data) + #wrap cast(u32, #sizeof(X64.Context))
        result.links.reserve(module.relocations.count)
        for ref relocation in module.relocations
        {
            let target = cast(u32, relocation.target)
            var place  = start + #wrap target
            if relocation.isFunction
            {
                let known = outer != null ? outer.entryOf(target) : NoValue
                place = known != NoValue ? known - #wrap outer!.start : emitter.stubOf(target)
            }

            result.links.add({cast(u32, relocation.offset), place, relocation.parts})
        }

        result.dataSize = module.data.count
        if holdsData
        {
            result.addData(module.data.toSlice())
        }

        result.code    = #move emitter.asm.code
        result.pool    = #move emitter.pool
        result.sites   = #move emitter.sites
        result.lines   = #move emitter.map.lines
        result.first   = module.functions.count ? emitter.functions[0] : end
        result.end     = end
        result.routine = emitter.routines[cast(u8, module.trapped != NoValue ? X64.Routine.Raise : X64.Routine.Trap)]
        result.site    = site
        return result
    }

    // Keeps the pages that hold something. The memory of a program is zero at the start.
    private mtd addData(data: [..] const u8)
    {
        var at = 0_u64
        while at < data.count
        {
            let end = Math.min(at + DataPage, data.count)
            if not isZero(data[at until end])
            {
                if not .blocks.isEmpty() and .blocks.back().at + .blocks.back().size == at
                {
                    .blocks[.blocks.count - 1].size += cast(u32, end - at)
                }
                else
                {
                    .blocks.add({cast(u32, at), cast(u32, end - at)})
                }

                .data.add(data[at until end])
            }

            at = end
        }
    }
}
