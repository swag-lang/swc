#global internal
#global namespace X64

using Core

// Tells where the parts of a program go in its memory: the code, the constant pool, and on their
// own pages the [[Context]] and the module data.
struct Layout
{
    code: u32
    pool: u32
    data: u32     // Offset of the context
    size: u64
}

// Lays out the program `emitter` holds, over pages of `pageSize` bytes. Fails when it is
// too large for the 32-bit displacements of the machine.
func layOut(emitter: *const Emitter, pageSize: u64)->Layout fail
{
    let pool = (emitter.asm.code.count + 15) & ~15_u64
    let end  = pool + emitter.pool.count * 8
    let data = (end + pageSize - 1) & ~(pageSize - 1)
    let size = data + #sizeof(Context) + emitter.module.data.count
    if size > cast(u64, Swag.S32.Max)
    {
        fail Swag.SystemError{"the module does not fit in two gigabytes"}
    }

    return Layout{cast(u32, pool), cast(u32, pool), cast(u32, data), size}
}

// Writes the program in `memory`, which holds `layout.size` zero bytes.
func link(emitter: *const Emitter, layout: Layout, memory: [*] u8)
{
    let module = emitter.module
    Memory.copy(memory, emitter.asm.code.storage(), emitter.asm.code.count)
    Memory.copy(memory + layout.pool, emitter.pool.storage(), emitter.pool.count * 8)

    for ref fixup in emitter.asm.fixups
    {
        let field = cast(*u32, memory + fixup.at)
        if fixup.kind == .CodeSize
        {
            deref field = layout.code
            continue
        }

        // The field holds the addend, and counts from the end of its instruction.
        let origin = fixup.at + 4 + fixup.trail
        deref field = deref field + #wrap targetOf(emitter, layout, fixup) - #wrap origin
    }

    let data = memory + layout.data + #sizeof(Context)
    if module.data.count
    {
        Memory.copy(data, module.data.storage(), module.data.count)
    }

    for ref relocation in module.relocations
    {
        let target = relocation.isFunction ? memory + emitter.stubOf(cast(u32, relocation.target)) : data + relocation.target
        deref cast(*u64, data + relocation.offset) = cast(u64, target)
    }
}

private func targetOf(emitter: *const Emitter, layout: Layout, fixup: *const Fixup)->u32
{
    switch fixup.kind
    {
    case .Function:        return emitter.functions[fixup.target]
    case .Stub:            return emitter.stubOf(fixup.target)
    case .Label:           return fixup.target == CodeStart ? 0 : emitter.routines[fixup.target]
    case .Pool:            return layout.pool
    case .Context:         return layout.data
    case .Data:            return layout.data + cast(u32, #sizeof(Context))
    case .None, .CodeSize: return 0
    }
}
