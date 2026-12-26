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

    // The data starts on a page, for the alignment of its values, and the context ends there. It has its first pages for
    // itself, because the code cannot be written.
    let page = cast(u32, pageSize)
    let open = Memory.align(end, page)
    let data = Memory.align(open + #sizeof(Context), page) - #sizeof(Context)
    let size = data + #sizeof(Context) + emitter.module.data.count
    if size > cast(u64, Swag.S32.Max)
    {
        fail Swag.SystemError{"the module does not fit in two gigabytes"}
    }

    return Layout{cast(u32, pool), cast(u32, pool), cast(u32, data), size}
}

// Writes in the code how far its parts are from each other, which does not depend on where the program goes.
func link(emitter: *Emitter, layout: Layout)
{
    let code = emitter.asm.code.storage()
    for ref fixup in emitter.asm.fixups
    {
        let field = cast(*u32, code + fixup.at)
        if fixup.kind == .CodeSize
        {
            deref field = layout.code
            continue
        }

        // The field holds the addend, and counts from the end of its instruction.
        let origin = fixup.at + 4 + fixup.trail
        deref field = deref field + #wrap targetOf(emitter, layout, fixup) - #wrap origin
    }
}

private func targetOf(emitter: *const Emitter, layout: Layout, fixup: *const Fixup)->u32
{
    let outer = emitter.outer
    if outer != null
    {
        // The addresses count from this part, which comes after the other one.
        switch fixup.kind
        {
        case .Stub where outer.entryOf(fixup.target) != NoValue: return outer.entryOf(fixup.target) - #wrap outer.start
        case .Label where fixup.target == CodeStart: return 0 - #wrap outer.start
        case .Context: return outer.data - #wrap outer.start
        case .Data:    return outer.data + cast(u32, #sizeof(Context)) - #wrap outer.start
        default:       break
        }
    }

    switch fixup.kind
    {
    case .Function: return emitter.functions[fixup.target]
    case .Stub:     return emitter.stubOf(fixup.target)
    case .Label:    return fixup.target == CodeStart ? 0 : emitter.routines[fixup.target]
    case .Pool:     return layout.pool
    case .Context:  return layout.data
    case .Data:     return layout.data + cast(u32, #sizeof(Context))
    case .Host:     return layout.pool + (FirstHost + fixup.target) * 8
    case .None, .Site, .Caller, .CodeSize, .FixedData, .FixedCode: return 0
    }
}
