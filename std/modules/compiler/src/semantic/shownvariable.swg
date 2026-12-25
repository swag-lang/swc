#global internal
#global namespace Semantic

using Core, Swag

// States which variables of the function being written a debugger shows.
struct ShownCode
{
    isOn:  bool     // The names declared next belong to the function
    unit:  u32      // Source that holds it
    first: u32      // Position of its first token
    last:  u32      // Position of its last token
}

// Refers to a variable in registers, which is also written in a stack variable for a debugger.
struct ShownRegister
{
    first: IrValue     // Its first register
    shown: u32         // Place in the shown variables of the function
}

// Starts showing the variables of a function, whose code is `content`. Its parameters come first.
func openShown(body: *Body, info: FunctionInfo, content: NodeId, firstLocal: u64)
{
    let program = body.program
    if not program.showsVariables or content == 0 or program.units[info.unit].isOwn
    {
        return
    }

    var first, last = 0_u32
    program.extentOf(info.unit, content, ref first, ref last)
    let tokens = ref program.units[info.unit].syntax.tokens
    if tokens.items[first].kind == .SymLeftCurly
    {
        var depth = 0
        for i in first until cast(u32, tokens.items.count)
        {
            depth += tokens.items[i].kind == .SymLeftCurly ? 1 : tokens.items[i].kind == .SymRightCurly ? -1 : 0
            last  = i
            if depth == 0
            {
                break
            }
        }
    }

    let base  = program.units[info.unit].base
    let start = positionOf(program, info.unit, info.node)
    body.shown = ShownCode{true, info.unit, start, base + tokens.items[last].start}

    let builder = ref body.builder
    builder.target.shownFirst  = body.shown.first
    builder.target.shownLast   = body.shown.last
    builder.target.shownResult = body.returnType
    for i in firstLocal until body.locals.count
    {
        let local = ref body.locals[i]
        showLocal(body, local)
        if local.shown
        {
            let it = ref builder.target.shown[local.shown - 1]
            it.isParameter = local.isParam
            it.last        = body.shown.last
        }
    }
}

// Lets a debugger find the value of a name just declared.
//
// A name in memory has its own place, or the address of one. Another one is copied in the stack each time it changes.
func showLocal(body: *Body, local: *Local)
{
    // What a macro declares for itself is not in the source of the function.
    let shown = ref body.shown
    let value = deref ref local.value
    if not shown.isOn or
       local.name == 0 or
       local.token == NoToken or
       local.source != shown.unit or
       not value.isValue() or
       body.sizeOf(value.type) == 0
    {
        return
    }

    let source   = ref body.program.units[local.source]
    let position = source.base + source.syntax.tokens.items[local.token].start
    if position < shown.first or position > shown.last
    {
        return
    }

    let builder    = ref body.builder
    let isIndirect = value.kind == .Place or body.isAggregate(value.type)
    let own        = isIndirect and value.kind == .Place ? ownSlot(builder, value.first) : NoValue
    let isDirect   = own != NoValue and value.bits < Swag.U32.Max
    var index      = NoValue
    for ref it, i in builder.target.shown where it.position == position and it.type == value.type
    {
        // The same source comes again, for a `defer` or for the code given to a macro.
        index = cast(u32, i)
    }

    if index == NoValue
    {
        let size  = isIndirect ? 8 : cast(u32, body.sizeOf(value.type))
        let align = isIndirect ? 8 : Math.max(cast(u32, body.typeOf(value.type).align), 1)
        let slot  = isDirect ? own : builder.target.addSlot(size, Math.min(align, 16))
        index = cast(u32, builder.target.shown.count)
        builder.target.slots[slot].isShown = true
        builder.target.slots[slot].isCopy  = not isDirect
        builder.target.shown.add(IrShownVariable{
            name: String.from(body.program.names.get(local.name)),
            type: value.type,
            slot: slot,
            offset: isDirect ? cast(u32, value.bits) : 0,
            isIndirect: isIndirect and not isDirect,
            position: position,
            last: position})
    }

    let it = ref builder.target.shown[index]
    local.shown   = index + 1
    local.shownAt = cast(u32, builder.target.code.count)
    if it.isIndirect
    {
        let slot = builder.compute(.SlotAddress, .I64, it.slot)
        builder.store(.I64, slot, 0, body.addressOf(value))
        return
    }

    if isIndirect
    {
        return
    }

    // A variable without a value yet is copied when it gets one.
    if value.kind != .Value or
       value.first < builder.target.paramCount or
       not (value.flags & .Variable) or
       isWritten(builder, value.first)
    {
        storeShown(body, index, value)
    }

    if value.kind == .Value and value.flags & .Variable
    {
        builder.shadows.add(ShownRegister{value.first, index})
    }
}

// Copies a variable in registers for the debugger, just after it was written.
func updateShown(body: *Body, value: Operand)
{
    let shadows = ref body.builder.shadows
    for i in reversed(shadows.count) where shadows[i].first == value.first
    {
        storeShown(body, shadows[i].shown, value)
        return
    }
}

// Ends the variables that are declared from `count` on, whose scope is the code written since.
func closeShown(body: *Body, count: u64)
{
    if not body.shown.isOn
    {
        return
    }

    let target = ref body.builder.target
    var last   = 0_u32
    var isRead = false
    for i in count until body.locals.count
    {
        let local = ref body.locals[i]
        if not local.shown
        {
            continue
        }

        if not isRead
        {
            isRead = true
            for at in local.shownAt until cast(u32, target.code.count)
            {
                let position = target.code[at].position
                if position >= body.shown.first and position <= body.shown.last
                {
                    last = Math.max(last, position)
                }
            }
        }

        let it = ref target.shown[local.shown - 1]
        it.last = Math.max(it.last, last)
    }
}

private func storeShown(body: *Body, index: u32, value: Operand)
{
    let slot = body.builder.target.shown[index].slot
    body.store(Operand.place(value.type, body.builder.compute(.SlotAddress, .I64, slot)), value)
}

// Returns the stack variable that starts at `address`, or `NoValue`.
private func ownSlot(builder: *const FunctionBuilder, address: IrValue)->u32
{
    if address < builder.target.paramCount
    {
        return NoValue
    }

    for i in reversed(builder.target.code.count)
    {
        let inst = ref builder.target.code[i]
        if inst.dst == address and writesValue(inst)
        {
            return inst.op == .SlotAddress ? inst.a : NoValue
        }
    }

    return NoValue
}

private func isWritten(builder: *const FunctionBuilder, value: IrValue)->bool
{
    for i in reversed(builder.target.code.count)
    {
        let inst = ref builder.target.code[i]
        if inst.dst == value and writesValue(inst)
        {
            return true
        }
    }

    return false
}
