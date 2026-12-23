#global internal

using Core

// Holds the machine code of a module, which does not depend on where it goes in memory.
//
// Another process of the same machine can load it too, when no constant of the module is an address.
struct JitImage
{
    layout:       X64.Layout
    code:         Array!{u8}
    pool:         Array!{u64}          // Constants, with the places of the addresses of the host functions
    data:         Array!{u8}           // Data of the module before it runs, without its long runs of zeros
    blocks:       Array!{JitBlock}     // Places of `data` in the module
    dataSize:     u64                  // Size of the data in the module
    links:        Array!{JitLink}
    entries:      Array!{u32}     // Offset of the entry of each function
    sites:        Array!{X64.TrapSite}
    lines:        Array!{Native.LineRow}     // Where the code comes from, for a program that guards its memory
    unwind:       u32     // Offset of [[X64.Routine.Unwind]]
    stackSize:    u64
    guardsMemory: bool
    isOpen:       bool     // It calls foreign functions, which can start other threads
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
}

impl JitImage
{
    // Compiles every function of `module`. The addresses of its host functions are not used.
    func make(module: *const IrModule, options: JitOptions, abi: X64.Abi = X64.abiOf(#os == Swag.TargetOs.Windows ? .Windows : .SystemV))->JitImage fail
    {
        var emitter = X64.Emitter{module: module, abi: abi, checkStack: options.stackSize != 0, contractFloats: options.contractFloats, hasPlaces: options.guardsMemory}
        for ref host in module.hosts
        {
            emitter.isOpen = emitter.isOpen or host.library.length != 0 or host.isIndirect or host.isWindows
        }

        emitter.begin()
        X64.emitFunctions(ref emitter, options.workers)

        emitter.asm.finish()
        var result: #returntype
        result.layout = try X64.layOut(ref emitter, ExecutableMemory.pageSize())
        X64.link(ref emitter, result.layout)
        result.stackSize = options.stackSize
        result.isOpen    = emitter.isOpen
        result.entries.reserve(module.functions.count)
        for i in module.functions.count
        {
            result.entries.add(emitter.stubOf(cast(u32, i)))
        }

        let start = result.layout.data + cast(u32, #sizeof(X64.Context))
        result.links.reserve(module.relocations.count)
        for ref relocation in module.relocations
        {
            let target = cast(u32, relocation.target)
            result.links.add({cast(u32, relocation.offset), relocation.isFunction ? emitter.stubOf(target) : start + target})
        }

        result.addData(module.data.toSlice())
        result.code         = #move emitter.asm.code
        result.pool         = #move emitter.pool
        result.sites        = #move emitter.sites
        result.lines        = #move emitter.map.lines
        result.unwind       = emitter.routines[cast(u8, X64.Routine.Unwind)]
        result.guardsMemory = options.guardsMemory
        return result
    }

    // Keeps the pages that hold something. The memory of a program is zero at the start.
    private mtd addData(data: [..] const u8)
    {
        const PageSize = 4096_u64
        .dataSize = data.count
        var at = 0_u64
        while at < data.count
        {
            let end = Math.min(at + PageSize, data.count)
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

// Returns whether every byte is zero.
private func isZero(bytes: [..] const u8)->bool => bytes[0] == 0 and Memory.compare(bytes.buffer, bytes.buffer + 1, bytes.count - 1) == 0
