#global internal
#global namespace Semantic

using Core

// States what happens to a value of a type besides the copy of its bytes.
#[Swag.EnumFlags]
enum LifetimeFlags: u8
{
    Zero     = 0x00
    Drop     = 0x01     // `opDrop` runs at its end
    PostCopy = 0x02     // `opPostCopy` runs on a copy
    PostMove = 0x04     // `opPostMove` runs where it is moved
    Unique   = 0x08     // It cannot be copied
}

// Names why an entry of [[Compiler.Semantic.Body.defers]] runs when its block is left.
enum DeferKind: u8
{
    Statement     // A `defer` statement
    Local         // The end of a variable
    Temporary     // The end of a value without name, unless something takes it before
}

// ------------------------------------------------------------------------------------------------
// Types

// Returns what the lifetime of a value of a type involves, which its own functions and its fields tell.
func lifetimeOf(program: *Program, type: TypeId)->LifetimeFlags
{
    let record = deref program.types.get(type)
    switch record.kind
    {
    case .Array: return record.count == 0 ? .Zero : lifetimeOf(program, record.element)
    case .Struct, .Record: break
    default:     return .Zero
    }

    let known = program.lifetimes.tryFind(type)
    if known != null
    {
        return known.value
    }

    completeType(program, type)
    let layout = deref program.types.structOf(type)
    let open   = program.openLifetimes
    var result = LifetimeFlags.Zero
    for i in layout.fieldCount
    {
        result |= lifetimeOf(program, program.types.fields[layout.firstField + i].type)
    }

    if record.kind == .Struct
    {
        let verdict = applyConditions(program, layout.symbol)
        program.openLifetimes += verdict != .Told ? 1 : 0
        result |= hookOf(program, type, .Drop) != 0 ? .Drop : .Zero
        result |= hookOf(program, type, .PostCopy) != 0 ? .PostCopy : .Zero
        result |= hookOf(program, type, .PostMove) != 0 ? .PostMove : .Zero
        if verdict == .Allows and result & .Drop
        {
            // What is still unknown says how it is copied, unless something else forbids it.
            result |= program.symbols[layout.symbol].attributes.flags & .NoCopy ? .Unique : .PostCopy
        }
        else
        {
            result |= deniesCopy(program, type) ? .Unique : .Zero
        }
    }

    if layout.state == .Done and program.openLifetimes == open
    {
        program.lifetimes.add(type, result)
    }

    return result
}

// Returns whether the lifetime of the values of a type is known, and not only assumed.
func hasLifetime(program: *const Program, type: TypeId)->bool
{
    var item = type
    while program.types.kindOf(item) == .Array
    {
        item = program.types.get(item).element
    }

    let kind = program.types.kindOf(item)
    return kind != .Struct and kind != .Record or program.lifetimes.contains(item)
}

// Returns the name of the function a struct declares for a part of the lifetime of its values.
private func hookName(hook: LifetimeFlags)->string
{
    return hook == .Drop ? "opDrop" : hook == .PostCopy ? "opPostCopy" : "opPostMove"
}

// Returns whether a name is that of a function that takes part in the lifetime of a value.
func isLifetimeName(name: string)->bool
{
    return name == "opDrop" or name == "opPostCopy" or name == "opPostMove"
}

// Returns the function a struct declares itself for a part of the lifetime of its values, or zero.
func hookOf(program: *Program, type: TypeId, hook: LifetimeFlags)->SymbolId
    where ends program.names
{
    let owner = program.types.structOf(type).symbol
    let found = program.find(owner, program.names.intern(hookName(hook)))
    return found != 0 and program.symbols[found].kind == .Function ? found : 0
}

// Returns whether a struct refuses to be copied by its own declaration.
//
// One that releases something says what a copy owns with `opPostCopy`, or cannot be copied.
private func deniesCopy(program: *Program, type: TypeId)->bool
{
    let owner = program.types.structOf(type).symbol
    return cast(bool, program.symbols[owner].attributes.flags & .NoCopy) or
           hookOf(program, type, .Drop) != 0 and
           hookOf(program, type, .PostCopy) == 0
}

// Finds the type that makes another one impossible to copy.
private func copyDenial(program: *Program, type: TypeId)->TypeId
{
    let record = deref program.types.get(type)
    if record.kind == .Array
    {
        return copyDenial(program, record.element)
    }

    if record.kind == .Struct and deniesCopy(program, type)
    {
        return type
    }

    if record.kind == .Struct or record.kind == .Record
    {
        let layout = deref program.types.structOf(type)
        for i in layout.fieldCount
        {
            let field = program.types.fields[layout.firstField + i].type
            if lifetimeOf(program, field) & .Unique
            {
                return copyDenial(program, field)
            }
        }
    }

    return type
}

// Reports a value that would be copied although its type refuses it.
func rejectCopy(body: *Body, type: TypeId, node: NodeId)->Operand
{
    let program = body.program
    let culprit = copyDenial(program, type)
    let owner   = program.types.structOf(culprit).symbol
    let isAsked = cast(bool, program.symbols[owner].attributes.flags & .NoCopy)
    let isLent  = cast(bool, program.symbols[owner].attributes.flags & .Signal)
    let id      = isLent ? DiagnosticId.SemaErrCannotCopySignal : isAsked ? .SemaErrCannotCopyNocopy : .SemaErrCannotCopyOwning
    let name    = program.typeName(type)
    return culprit == type
           ? body.reject(id, node, {"type", name})
           : body.reject(id, node, {"type", name}, {"requested-type", program.typeName(culprit)})
}

// Checks the signature of the functions that take part in the lifetime of a value.
func checkLifetimeFunction(program: *Program, index: u32)
{
    let info   = deref program.function(index)
    let symbol = deref ref program.symbols[info.symbol]
    let self   = ReceiverName
    let name   = program.names.get(symbol.name)
    if info.receiver == Native.Invalid or not isLifetimeName(name) or info.isInferred and info.returnType == Native.Invalid
    {
        return
    }

    let isRight = info.paramCount == 1 and
                  (info.isMethod or program.params[info.firstParam].name == self) and
                  info.returnType == Native.Void and
                  not info.isFallible and
                  info.generic == 0
    if not isRight or program.types.kindOf(info.receiver) != .Struct
    {
        reportShape(program, info, name, Format.toString("mtd %()", name))
    }
}

// Ends the code that the compiler wrote in `body` for function `index`, and gives it to the module.
func finishFunction(body: *Body, index: u32)
{
    let program = body.program
    let info    = program.function(index)
    body.builder.finish()
    deref ref program.module.functions[info.target] = #move body.builder.target
    info.bodyState = .Done
}

// ------------------------------------------------------------------------------------------------
// Running the functions of a type

// Runs a part of the lifetime of the value in `place`, when its type has one.
func emitHook(body: *Body, hook: LifetimeFlags, place: Operand)
{
    let program = body.program
    if not (lifetimeOf(program, place.type) & hook) or body.builder.isDead
    {
        return
    }

    let target = hookTarget(program, place.type, hook)
    discard body.builder.call(.Call, .Void, target, [body.addressOf(place)])
    if hook == .Drop
    {
        body.builder.markEnd()
    }
    else
    {
        body.builder.markRenewal()
    }
}

// Returns the place in the module of the function that runs a part of the lifetime of a value.
func hookTarget(program: *Program, type: TypeId, hook: LifetimeFlags)->u32
{
    // A struct whose fields have nothing to do needs only its own function.
    let own    = program.types.kindOf(type) == .Struct ? hookOf(program, type, hook) : 0_u32
    var isBare = own != 0
    if isBare
    {
        let layout = deref program.types.structOf(type)
        for i in layout.fieldCount
        {
            isBare = isBare and not (lifetimeOf(program, program.types.fields[layout.firstField + i].type) & hook)
        }
    }

    if isBare
    {
        return targetOf(program, program.symbols[own].index)
    }

    let key   = cast(u64, type) << 8 | cast(u8, hook)
    let known = program.hooks.tryFind(key)
    if known != null
    {
        return program.function(known.value).target
    }

    let index = addFunction(program, {
        kind: .Hook,
        signatureState: .Done,
        container: RootSymbol,
        receiver: type,
        hook: hook,
        returnType: Native.Void})
    program.hooks.add(key, index)
    return program.function(index).target
}

// Writes the function that runs a part of the lifetime of a value, given by its address.
func lowerHook(program: *Program, index: u32)
{
    let info   = deref program.function(index)
    let hook   = info.hook
    let record = deref program.types.get(info.receiver)
    var body   = Body.forConstants(program, info.unit, info.container)
    let name   = Format.toString("%.%", program.typeName(info.receiver).toString(), hookName(hook))
    body.builder.start(name.toString(), .Void)
    let address = body.builder.newValue(.I64)
    body.builder.target.paramCount = 1
    if record.kind == .Array
    {
        // The elements are handled in order.
        let next     = body.builder.addBlock()
        let after    = body.builder.addBlock()
        let position = body.builder.newValue(.I64)
        let last     = body.builder.addressAt(address, record.size)
        body.builder.copyTo(position, address)
        body.builder.begin(next)
        emitHook(ref body, hook, Operand.place(record.element, position))
        body.builder.copyTo(position, body.builder.addressAt(position, body.sizeOf(record.element)))
        body.builder.branch(body.builder.compare(.LtU, .I64, position, last), next, after)
        body.builder.begin(after)
    }
    else
    {
        // What a value releases itself still sees its fields. The rest finds them repaired.
        let layout = deref program.types.structOf(info.receiver)
        let own    = record.kind == .Struct ? hookOf(program, info.receiver, hook) : 0_u32
        let isEnd  = hook == .Drop
        if own != 0 and isEnd
        {
            discard body.builder.call(.Call, .Void, targetOf(program, program.symbols[own].index), [address])
        }

        let tag = layout.tag != Native.Invalid ? body.scalar(Operand.place(layout.tag, address)) : NoValue
        for i in layout.fieldCount
        {
            let position = isEnd ? layout.fieldCount - 1 - i : i
            let field    = deref ref program.types.fields[layout.firstField + position]
            if not (lifetimeOf(program, field.type) & hook)
            {
                continue
            }

            // A tagged union only holds one of them.
            let next = body.builder.addBlock()
            if tag != NoValue
            {
                let held = body.builder.addBlock()
                body.builder.branch(holdsField(ref body, ref layout, tag, position), held, next)
                body.builder.begin(held)
            }

            emitHook(ref body, hook, Operand.place(field.type, address, field.offset))
            body.builder.begin(next)
        }

        if own != 0 and not isEnd
        {
            discard body.builder.call(.Call, .Void, targetOf(program, program.symbols[own].index), [address])
        }
    }

    body.builder.leave()
    finishFunction(ref body, index)
}

// ------------------------------------------------------------------------------------------------
// Values without name

// Makes the current statement the owner of the value just built in `place`.
//
// It ends with the statement, unless [[Compiler.Semantic.give]] takes it before.
func own(body: *Body, place: Operand)->Operand
{
    let flags = lifetimeOf(body.program, place.type)
    if flags == .Zero or place.kind != .Place
    {
        return place
    }

    var result = place
    result.flags = .Temporary | .Owned
    result.local = 0
    if flags & .Drop
    {
        body.defers.add(Deferred{kind: .Temporary, place: result})
    }

    return result
}

// Ends a value without name before its statement does, unless it already belongs to something else.
func endNow(body: *Body, value: Operand)
{
    if let item = cancelEnd(body, value)
    {
        endTemporary(body, item)
    }
}

// Forgets the end of a value without name, whose content now belongs to something else.
func release(body: *Body, value: Operand)
{
    discard cancelEnd(body, value)
}

// Makes a value without name keep its content at the end of its statement. Returns that end, or null when there is none.
private func cancelEnd(body: *Body, value: Operand)->maybe *Deferred
{
    for i in reversed(body.defers.count)
    {
        let item = ref body.defers[i]
        if item.kind == .Temporary and
           not item.isCancelled and
           item.place.first == value.first and
           item.place.bits == value.bits and
           item.place.type == value.type
        {
            item.isCancelled = true
            return item
        }
    }

    return null
}

// Ends the values without name built since there were `count` entries to run.
func finishTemporaries(body: *Body, count: u64)
{
    var kept = count
    for i in count until body.defers.count
    {
        kept += body.defers[i].kind == .Temporary ? 0 : 1
    }

    if kept == body.defers.count
    {
        return
    }

    for i in reversed(body.defers.count)
    {
        if i < count
        {
            break
        }

        let item = body.defers[i]
        if item.kind == .Temporary and not item.isCancelled
        {
            endTemporary(body, ref item)
        }
    }

    // The variables declared meanwhile stay.
    var place = count
    for i in count until body.defers.count
    {
        if body.defers[i].kind != .Temporary
        {
            body.defers[place] = body.defers[i]
            place += 1
        }
    }

    body.defers.resize(kept)
}

// Ends a value without name, on the paths that built it.
func endTemporary(body: *Body, item: *const Deferred)
{
    if item.guard == NoValue or body.builder.isDead
    {
        emitHook(body, .Drop, item.place)
        spoil(body, item.place)
        return
    }

    let builder = ref body.builder
    let isBuilt = builder.addBlock()
    let after   = builder.addBlock()
    builder.branch(item.guard, isBuilt, after)
    builder.begin(isBuilt)

    // The instruction that computed the address is on the path that built the value.
    builder.repeatAddress(item.place.first, 0)
    emitHook(body, .Drop, item.place)
    spoil(body, item.place)
    builder.begin(after)
}

// Takes away the values without name built since there were `count` entries, for [[joinTemporaries]].
func takeTemporaries(body: *Body, count: u64)->Array!{Deferred}
    where ends body.defers
{
    var result: Array!{Deferred}
    var place = count
    for i in count until body.defers.count
    {
        let item = body.defers[i]
        if item.kind != .Temporary
        {
            body.defers[place] = item
            place += 1
        }
        else if not item.isCancelled
        {
            result.add(item)
        }
    }

    body.defers.resize(Math.min(place, body.defers.count))
    return result
}

// Joins two paths, whose values without name end with the statement as the others do: what both paths
// give can refer to them.
//
// The code of the second path ends here, and the first one goes to `firstEnd`. The code that follows is
// in `after`.
func joinTemporaries(body: *Body, first, second: *Array!{Deferred}, firstEnd, after: u32)
{
    let builder      = ref body.builder
    let firstGuards  = newGuards(body, first)
    let secondGuards = newGuards(body, second)
    writeGuards(body, second, ref secondGuards, true)
    writeGuards(body, first, ref firstGuards, false)
    builder.jump(after)
    builder.begin(firstEnd)
    writeGuards(body, first, ref firstGuards, true)
    writeGuards(body, second, ref secondGuards, false)
    builder.begin(after)
    addGuarded(body, first, ref firstGuards)
    addGuarded(body, second, ref secondGuards)
}

// Makes a guard for each item. Those that a path always builds share one.
private func newGuards(body: *Body, items: *const Array!{Deferred})->Array!{IrValue}
{
    var result: Array!{IrValue}
    var shared = NoValue
    for ref item in items
    {
        if item.guard != NoValue or shared == NoValue
        {
            let guard = body.builder.newValue(.I8)
            shared = item.guard == NoValue ? guard : shared
            result.add(guard)
        }
        else
        {
            result.add(shared)
        }
    }

    return result
}

private func writeGuards(body: *Body, items: *const Array!{Deferred}, guards: *const Array!{IrValue}, isBuilt: bool)
{
    var last = NoValue
    for ref item, i in items where guards[i] != last
    {
        last = guards[i]
        let isKnown = not isBuilt or item.guard == NoValue
        body.store(Operand.value(Native.Bool, last), isKnown ? Operand.boolean(isBuilt) : Operand.value(Native.Bool, item.guard))
    }
}

private func addGuarded(body: *Body, items: *Array!{Deferred}, guards: *const Array!{IrValue})
{
    for i in items.count
    {
        var guarded = deref ref items[i]
        guarded.guard = guards[i]
        body.defers.add(guarded)
    }
}

// Takes away what must run for the values built since there were `count` entries, because the code
// that follows is not reached from there.
func setAside(body: *Body, count: u64)->Array!{Deferred}
    where ends body.defers
{
    var result: Array!{Deferred}
    if body.defers.count > count
    {
        result.add(body.defers.toSlice()[count until body.defers.count])
        body.defers.resize(count)
    }

    return result
}

// ------------------------------------------------------------------------------------------------
// Giving a value to a place

// Returns whether a value belongs to nothing else, so that its bytes can be taken as they are.
//
// A constant is a new value each time it is written.
func isFresh(value: Operand)->bool
{
    let isNamed = value.flags & (OperandFlags.Let | .Parameter) or value.local != 0
    return cast(bool, value.flags & .Owned) or value.kind == .Data and not isNamed
}

// Writes `value`, of the type of `target`, in the place `target`, which holds nothing yet.
//
// A value without name is taken, one behind `#move` is moved, and any other is copied.
func give(body: *Body, target, value: Operand, node: NodeId)->bool
{
    if value.isError() or target.isError()
    {
        return false
    }

    // What was built in its place is already there.
    let flags   = lifetimeOf(body.program, target.type)
    let isThere = value.kind == .Place and
                  target.kind == .Place and
                  value.first == target.first and
                  value.bits == target.bits
    if value.flags & .Owned
    {
        release(body, value)
        if not isThere
        {
            body.store(target, value)
            emitHook(body, .PostMove, target)
            markTaken(body, target, value, false)
        }

        return true
    }

    if isThere
    {
        return true
    }

    // The copy of a lock that a task holds stays held.
    if body.builder.isStrict and
       value.kind == .Place and
       not (value.flags & .Moved) and
       not isFresh(value) and
       holdsShared(body.program, target.type, 0)
    {
        markRaw(body, .CopyLock, node)
    }

    if flags == .Zero or isFresh(value)
    {
        var source = value
        source.flags &= ~OperandFlags.Moved
        body.store(target, source)
        leaveMoved(body, target, value, node)
        return true
    }

    if value.flags & .Moved
    {
        var source = value
        source.flags &= ~OperandFlags.Moved
        body.store(target, source)
        emitHook(body, .PostMove, target)
        markTaken(body, target, source, false)

        // What `#relocate` names is forgotten, unless its block still ends it.
        let isEnded = value.local != 0 and body.locals[value.local - 1].isOwner
        if value.flags & .Relocated and not isEnded or not (flags & .Drop)
        {
            leaveMoved(body, target, value, node)
            return true
        }

        return consume(body, source, node) or resetSource(body, source, node)
    }

    if flags & .Unique
    {
        discard rejectCopy(body, target.type, node)
        return false
    }

    body.store(target, value)
    emitHook(body, .PostCopy, target)
    markTaken(body, target, value, true)
    return true
}

// Tells the analysis of the views that `target` has the value of `source`, once what a copy or a move runs is done.
private func markTaken(body: *Body, target, source: Operand, isCopied: bool, isStale = false)
{
    if source.kind == .Place and target.kind == .Place
    {
        body.builder.markTake(source.first, source.bits, target.first, target.bits, body.sizeOf(target.type), isCopied, isStale)
    }
}

// Replaces the bytes of a value that was moved or dropped, where the program asks for `Lifecycle`, so that
// reading them shows.
//
// The value of a type with an identity keeps its bytes, since the identity is the one of the place.
func spoil(body: *Body, place: Operand)
{
    const Filling = 0xDDDD_DDDD_DDDD_DDDD_u64
    if not body.has(.Lifecycle) or
       place.kind != .Place or
       holdsIdentity(ref body.program.types, place.type)
    {
        return
    }

    let builder = ref body.builder
    let size    = body.sizeOf(place.type)
    var done    = 0_u64
    for step in [8_u64, 4, 2, 1]
    {
        // What is shorter than eight bytes is filled in pieces, and the rest from what is already there.
        if done + step <= Math.min(size, 8)
        {
            let type: IrType = step == 8 ? .I64 : step == 4 ? .I32 : step == 2 ? .I16 : .I8
            builder.store(type, place.first, place.bits + done, builder.constant(type, Filling >> (64 - step * 8)))
            done += step
        }
    }

    while done < size
    {
        let count = Math.min(done, size - done)
        builder.copyMemory(place.first, place.bits + done, place.first, place.bits, count)
        done += count
    }
}

// Ends the life of what `#move` names, once it is copied to `target`: it has no value any more.
func leaveMoved(body: *Body, target, value: Operand, node: NodeId)
{
    if not (value.flags & .Moved) or value.kind != .Place or target.kind != .Place
    {
        return
    }

    if body.has(.Lifecycle)
    {
        // Pointers can hide that a value is moved to itself.
        let builder = ref body.builder
        let isApart = builder.compare(.Ne, .I64, body.addressOf(value), body.addressOf(target))
        let apart   = builder.addBlock()
        let after   = builder.addBlock()
        builder.branch(isApart, apart, after)
        builder.begin(apart)
        spoil(body, value)
        builder.jump(after)
        builder.begin(after)
    }

    if body.builder.isStrict
    {
        // After what fills the place, which gives it no value. A relocation leaves its bytes, which another value now owns.
        let isStale = value.flags & .Relocated and lifetimeOf(body.program, value.type) & .Drop
        markTaken(body, target, value, false, isStale)
    }

    // Only a variable that the source names is abandoned: a pointer used to move a value can write another one.
    // The identity in a part of a variable is still read, to keep it.
    let program = body.program
    let known   = value.local != 0 ? body.locals[value.local - 1].value : Operand.nothing()
    let isWhole = value.type == known.type and value.bits == known.bits
    if known.kind != .Place or
       known.first != value.first or
       not isWhole and
       holdsIdentity(ref program.types, value.type)
    {
        return
    }

    // The message shows the variable, not the word before it.
    let source = movedNode(body, node)

    let name = body.locals[value.local - 1].name
    let size = cast(u32, body.sizeOf(value.type))
    body.builder.markMove(value.first, value.bits, target.first, target.bits, size, positionOf(program, body.unit, source), name)
}

// Returns whether a known value must still be written by the program, to run what a copy does.
func isCopied(body: *Body, value: Operand)->bool
{
    return value.kind == .Data and
           not isFresh(value) and
           cast(bool, lifetimeOf(body.program, value.type) & (LifetimeFlags.PostCopy | .Unique))
}

// Gives its default value to a place whose content was moved, when something will end it.
private func resetSource(body: *Body, source: Operand, node: NodeId)->bool
{
    if not (lifetimeOf(body.program, source.type) & .Drop)
    {
        return true
    }

    if needsValue(body, source.type)
    {
        body.report(.SemaErrMoveSourceNoDefault, node, {"type", body.program.typeName(source.type)})
        return false
    }

    initialize(body, keepIdentity(body, source))
    return true
}

// Returns the value a parameter receives: one that is handed over belongs to the statement or to
// the place `#move` names, and the function can take it.
func passValue(body: *Body, value: Operand, param: *const Parameter, node: NodeId)->Operand
{
    let flags = lifetimeOf(body.program, value.type)
    if value.isError() or not body.isAggregate(value.type)
    {
        return value
    }

    let isLent = value.flags & (OperandFlags.Moved | .Owned) == .Zero
    if param.isForward and not param.isMove and isLent and not isFresh(value) and flags & .Unique
    {
        return body.reject(.SemaErrFwdNotCopyable, node, {"type", body.program.typeName(value.type)})
    }

    if not param.isMove
    {
        return settleMove(body, value, node)
    }

    if isLent and not isFresh(value) and flags & .Unique
    {
        return body.reject(.SemaErrMoveArgNotCopyable, node, {"type", body.program.typeName(value.type)})
    }

    var result = isLent ? ownCopy(body, value, node) : value
    result.flags &= ~OperandFlags.Moved
    return result
}

// Returns whether the type of a parameter is written after `#fwd`.
func isForwarded(body: *Body, type: NodeId)->bool
{
    var first, last = NoToken
    if type != 0
    {
        body.program.extentOf(body.unit, type, ref first, ref last)
    }

    return first != NoToken and first != 0 and body.program.tokenKind(body.unit, first - 1) == .ModifierFwd
}

// Makes each field of a value without name end by itself, and returns whether it can.
func splitOwned(body: *Body, value: Operand)->bool
{
    let program = body.program
    let isOwn   = body.kindOf(value.type) == .Struct and (hookOf(program, value.type, .Drop) != 0 or isTagged(program, value.type))
    if not (value.flags & .Owned) or isOwn
    {
        return false
    }

    release(body, value)
    let layout = deref program.types.structOf(value.type)
    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        discard own(body, placeOfField(body, value, ref field))
    }

    return true
}

// Returns whether an expression names a value that its use takes.
func isTransfer(body: *Body, node: NodeId)->bool
{
    let tree = body.tree()
    let kind = tree.kindOf(node)
    return kind == .UnaryExpr and isMoveWord(body, node) or kind == .InitializerExpr or kind == .ParenExpr and isTransfer(body, tree.slot(node, 0))
}

// Returns a value that belongs to the current statement: `value` itself, or what was moved or
// copied from it.
func ownCopy(body: *Body, value: Operand, node: NodeId)->Operand
{
    if value.isError() or value.flags & .Owned
    {
        return value
    }

    let place = body.addStorage(value.type)
    return give(body, place, value, node) ? own(body, place) : Operand.error()
}

// Moves a value now, when its use does not do it.
func settleMove(body: *Body, value: Operand, node: NodeId)->Operand
{
    if not (value.flags & .Moved)
    {
        return value
    }

    var result = value
    result.flags &= ~OperandFlags.Moved
    return value.kind == .Place and lifetimeOf(body.program, value.type) != .Zero
           ? ownCopy(body, value, node)
           : result
}

// Evaluates a value for a place that will own it: what `#move` names is left for the place to take.
func evaluateGiven(body: *Body, node: NodeId, expected: TypeId = 0)->Operand
{
    let tree = body.tree()
    var item = node
    while tree.kindOf(item) == .ParenExpr and tree.node(item).modifiers == 0
    {
        item = tree.slot(item, 0)
    }

    let kind = tree.kindOf(item)
    if kind == .UnaryExpr and isMoveWord(body, item)
    {
        return evaluateMove(body, tree.slot(item, 0), expected)
    }

    return kind == .InitializerExpr
           ? evaluateWith(body, tree.slot(item, 0), expected, tree.node(item).modifiers)
           : evaluateValue(body, node, expected)
}

// Returns the first modifier of a set as it is written.
func wordOfModifier(modifiers: u16)->string
{
    return modifiers & NodeModifier.Complete != 0
           ? "#complete"
           : modifiers & NodeModifier.Wrap != 0
           ? "#wrap"
           : modifiers & NodeModifier.Promote != 0
           ? "#prom"
           : modifiers & NodeModifier.Bit != 0 ? "#bit" : modifiers & NodeModifier.UnConst != 0 ? "#unconst" : "this modifier"
}

// Returns the token of a modifier written before a value, or the first token of the value.
private func modifierBefore(body: *Body, node: NodeId, word: string)->TokenId
{
    var first, last = 0_u32
    body.program.extentOf(body.unit, node, ref first, ref last)
    for i in 1 to Math.min(first, 4)
    {
        if body.program.tokenText(body.unit, first - i) == word
        {
            return first - i
        }
    }

    return first
}

// Evaluates a value written after the modifiers of an assignment or of an initial value.
func evaluateWith(body: *Body, node: NodeId, expected: TypeId, modifiers: u16)->Operand
{
    const Transfers = NodeModifier.Move | NodeModifier.Relocate
    if modifiers & ~(Transfers | NodeModifier.NoDrop) != 0
    {
        let word = wordOfModifier(modifiers & ~(Transfers | NodeModifier.NoDrop))
        body.program.reportToken(body.unit, .SemaErrModifierUnsupported, modifierBefore(body, node, word), {"what", word}, {"tok", "="})
        return Operand.error()
    }

    if modifiers & NodeModifier.Relocate != 0 and modifiers != NodeModifier.Relocate
    {
        body.program.reportToken(body.unit, .SemaErrRelocateModifierConflict, modifierBefore(body, node, "#relocate"))
        return Operand.error()
    }

    if modifiers & Transfers == 0
    {
        return evaluateGiven(body, node, expected)
    }

    var result = evaluateMove(body, node, expected, true)
    result.flags |= modifiers & NodeModifier.Relocate != 0 and result.flags & .Moved ? .Relocated : .Zero
    return result
}

// Returns whether a unary expression is `#move`, or `#fwd` in the form of a function that moves.
//
// The parser leaves nothing for `#fwd` in the other form.
func isMoveWord(body: *Body, node: NodeId)->bool
{
    let word = body.operatorOf(node)
    return word == .ModifierMove or word == .ModifierFwd
}

// Returns the expression that a moved value comes from, without the parentheses, the braces and the words around it.
func movedNode(body: *Body, node: NodeId)->NodeId
{
    let tree   = body.tree()
    var source = node
    while tree.kindOf(source) == .ParenExpr or
          tree.kindOf(source) == .InitializerExpr or
          tree.kindOf(source) == .UnaryExpr and
          isMoveWord(body, source)
    {
        source = tree.slot(source, 0)
    }

    return source
}

// Evaluates what follows `#move`, and marks it for its next use to take.
//
// A value that was just computed can only be moved where a variable starts or changes, as the whole of it.
func evaluateMove(body: *Body, node: NodeId, expected: TypeId, isWhole = false)->Operand
{
    var value = evaluateGiven(body, node, expected)
    if value.isError() or value.flags & .Owned
    {
        return value
    }

    if not isWhole and value.flags & .Temporary and value.kind == .Place and value.local == 0
    {
        return body.reject(.SemaErrTakeAddressNotLvalue, node)
    }

    let isPointed = TypeTable.isAddress(body.kindOf(value.type)) and body.kindOf(value.type) != .Function
    let isShared  = body.expansion != 0 or body.function != NoValue and body.program.function(body.function).bindings != 0
    if isPointed and
       not isWhole and
       not isShared and
       expected != Native.Invalid and
       (value.local != 0 or value.kind == .Place)
    {
        // Either the pointer or what it points to could be what moves.
        return body.reject(.SemaErrUnaryOperandType, node, {"tok", "#move"}, {"type", body.program.typeName(value.type)})
    }

    if value.kind != .Place or not body.isAggregate(value.type)
    {
        value       = body.detach(value)
        value.flags |= value.kind == .Value ? .Moved : .Zero
        return value
    }

    // The caller still owns what it only lends.
    if value.flags & .Parameter and
       lifetimeOf(body.program, value.type) != .Zero and
       not guardsBorrows(body)
    {
        return body.unsupported(node, "moving a value that the caller keeps")
    }

    if value.local == 0 or value.flags & .Parameter
    {
        guardRange(body, body.addressOf(value), NoValue, body.sizeOf(value.type), node)
    }

    // Moving writes the source too. A variable of this function can be moved: what a closure captured, and what is reached through a
    // pointer, can be in use elsewhere.
    if value.local == 0 or value.flags & .Parameter or body.locals[value.local - 1].isCapture or body.locals[value.local - 1].isOuter
    {
        markOverwrite(body, value, node)
    }

    if body.builder.isStrict and not body.builder.isDead and holdsShared(body.program, value.type, 0)
    {
        body.builder.marks.syncMoves.add({cast(u32, body.builder.target.code.count), value.first, value.bits, cast(u32, body.sizeOf(value.type))})
    }

    value.flags &= ~OperandFlags.Mutable
    value.flags |= .Moved
    return value
}

// Evaluates `#move value` or `#copy value` where nothing waits for the value itself.
func evaluateTransfer(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    let operand = body.tree().slot(node, 0)
    if isMoveWord(body, node)
    {
        return settleMove(body, evaluateMove(body, operand, expected), node)
    }

    let value = evaluateValue(body, operand, expected)
    if value.isError() or not body.isAggregate(value.type)
    {
        return body.detach(value)
    }

    if lifetimeOf(body.program, value.type) & .Unique
    {
        return rejectCopy(body, value.type, node)
    }

    if value.isKnown()
    {
        return body.detach(value)
    }

    let result = ownCopy(body, value, node)
    if result.flags & .Temporary
    {
        nameResult(body, result)
    }

    return result
}

// ------------------------------------------------------------------------------------------------
// Variables

// Makes a variable just declared end with its block.
func ownLocal(body: *Body)
{
    nameLocal(body)
    let index = cast(u32, body.locals.count)
    let local = body.locals.backPtr()
    let flags = lifetimeOf(body.program, local.value.type)
    if local.value.kind != .Place or flags == .Zero
    {
        return
    }

    local.isOwner  = true
    local.unit     = body.unit
    local.siblings = body.statements
    if flags & .Drop
    {
        // What its end does is a use.
        local.isUsed = true
        body.defers.add(Deferred{kind: .Local, place: local.value, local: index})
        if local.isUnset
        {
            local.hasEnd = body.builder.newValue(.I8)
            body.builder.copyTo(local.hasEnd, body.builder.constant(.I8, 0))
            markVacant(body, index)
        }
    }
}

// Ends a variable, whose content must be known by then.
func endLocal(body: *Body, item: Deferred)
{
    if hasValueAt(body, item.local)
    {
        emitHook(body, .Drop, item.place)
        markChange(body, .End, item.place)
        spoil(body, item.place)
        return
    }

    if not body.builder.isDead
    {
        addEarlyUse(body, item.local, .SemaErrDefiniteInitDrop, 0)
    }
}

// Returns the variable of the function a value is, plus one, when its content can leave with the
// function: nothing else sees the variable after that.
func leavingLocal(body: *Body, value: Operand)->u32
{
    if value.kind != .Place or value.local == 0 or value.flags & .Owned
    {
        return 0
    }

    let local = ref body.locals[value.local - 1]
    if not local.isOwner or
       local.value.first != value.first or
       local.value.bits != value.bits or
       local.value.type != value.type
    {
        return 0
    }

    for ref item in body.defers
    {
        let unit = item.expansion == body.expansion ? body.unit : body.expansions[item.expansion].unit
        if item.kind == .Statement and
           item.modifiers != NodeModifier.Fail and
           mentions(body.program, unit, item.before + 1, item.body, local.name)
        {
            return 0
        }
    }

    return value.local
}

// Returns whether every `return` after a declaration, in its block, gives the variable `name` that it declares: this
// variable can then be the result itself.
//
// Names are not hidden by others, and what a `return` around gives has another name: no other such variable lives at the
// same time. A `defer` could change the result once it is given.
func isReturned(body: *Body, name: NameId, declaration: NodeId)->bool
{
    if name == 0 or body.statements.count == 0 or body.expansion != 0 or body.resultAddress == NoValue
    {
        return false
    }

    let tree   = body.tree()
    let last   = body.statements[body.statements.count - 1]
    var result = false
    for i in declaration + 1 to last
    {
        if tree.kindOf(i) == .DeferStmt and
           tree.node(i).modifiers != NodeModifier.Fail and
           leavesAfter(tree, i, last)
        {
            return false
        }

        if tree.kindOf(i) == .ReturnStmt
        {
            let value = tree.slot(i, 0)
            if tree.kindOf(value) != .Identifier or body.nameOf(value) != name
            {
                return false
            }

            result = true
        }
    }

    return result
}

// Returns whether a `return` follows a statement in its block. A node comes after those that it holds.
private func leavesAfter(tree: *const SyntaxTree, statement, last: NodeId)->bool
{
    var children: Array!{NodeId}
    for i in statement + 1 to last
    {
        if tree.kindOf(i) == .ReturnStmt
        {
            return true
        }

        children.clear()
        tree.children(i, ref children)
        if children.contains(statement)
        {
            return false
        }
    }

    return false
}

// Returns whether the nodes from `first` to `last` name something `name`.
private func mentions(program: *Program, unit: u32, first, last: NodeId, name: NameId)->bool
{
    let tree = program.treeOf(unit)
    for i in first to last
    {
        if tree.kindOf(i) == .Identifier and program.nameOf(unit, tree.node(i).token) == name
        {
            return true
        }
    }

    return false
}

// Moves a variable to the place of the result of the function, and returns the entry that would
// end it, or `Swag.U64.Max`.
func leaveWith(body: *Body, place, value: Operand, index: u32)->u64
{
    var source = value
    source.flags &= ~OperandFlags.Moved
    if source.first != place.first or source.bits != place.bits
    {
        body.store(place, source)
        emitHook(body, .PostMove, place)
        markTaken(body, place, source, false)
    }

    for ref item, i in body.defers
    {
        if item.kind == .Local and item.local == index and not item.isCancelled
        {
            item.isCancelled = true
            return i
        }
    }

    return Swag.U64.Max
}

// ------------------------------------------------------------------------------------------------
// Assignments

// Replaces the value of a place that holds one.
//
// The new value is complete before the old one ends, which can hold what it comes from.
func replace(body: *Body, target, value: Operand, node: NodeId, isDropped: bool)->bool
{
    return replaceKept(body, keepIdentity(body, target), value, node, isDropped)
}

private func replaceKept(body: *Body, target, value: Operand, node: NodeId, isDropped: bool)->bool
{
    let builder = ref body.builder
    let flags   = lifetimeOf(body.program, target.type)
    let isAlone = isFresh(value)
    let isKept  = not isDropped or not (flags & .Drop)
    if isAlone or value.kind == .Place and isDistinct(body, target, value)
    {
        if not isKept
        {
            emitHook(body, .Drop, target)
        }

        if value.kind != .Data
        {
            return give(body, target, value, node)
        }

        // A constant is built aside, then takes the place of the other value.
        body.store(target, value)
        emitHook(body, value.flags & .Constant and not (flags & .Unique) ? .PostCopy : .PostMove, target)
        return true
    }

    if flags & .Unique and not (value.flags & .Moved)
    {
        discard rejectCopy(body, target.type, node)
        return false
    }

    // Nothing happens to a value assigned to itself.
    let after     = builder.addBlock()
    let different = builder.addBlock()
    var goal      = target
    var source    = value
    goal.first   = body.addressOf(target)
    goal.bits    = 0
    source.flags &= ~OperandFlags.Moved
    source.first = body.addressOf(source)
    source.bits  = 0
    if not isDistinct(body, target, value)
    {
        builder.branch(builder.compare(.Eq, .I64, goal.first, source.first), after, different)
    }

    builder.begin(different)
    source.flags |= value.flags & (OperandFlags.Moved | .Relocated)
    if not isKept
    {
        // The language ends the previous value first, even when the other one is reached through it.
        emitHook(body, .Drop, goal)
    }

    let isDone = give(body, goal, source, node)
    builder.begin(after)
    return isDone
}

// Returns whether two places are certainly not the same.
private func isDistinct(body: *Body, left, right: Operand)->bool
{
    let isLeft  = left.local != 0 and body.locals[left.local - 1].isOwner
    let isRight = right.local != 0 and body.locals[right.local - 1].isOwner
    return isLeft and isRight and left.local != right.local
}

// Writes the value of an assignment in a place whose type has a lifetime. `left` names the place.
func assignOwned(body: *Body, target, value: Operand, left, node: NodeId, isDropped: bool)
{
    let builder = ref body.builder
    let path    = pathOf(body, left)
    let index   = path == 0 ? 0_u32 : rootOf(body, path)
    if index == 0 or
       not body.locals[index - 1].isUnset or
       hasValueAt(body, index) or
       isAssigned(body, path)
    {
        discard replace(body, target, value, node, isDropped)
        return
    }

    // The first value finds nothing to end. The code cannot leave open whether another path gave one.
    if isDropped and
       (path == 0 or
        body.paths[path - 1].parent == 0 or
        body.paths[body.paths[path - 1].parent - 1].parent == 0) and
       lifetimeOf(body.program, target.type) & .Drop and
       not body.isLooking and
       not isVacant(body, path)
    {
        addEarlyUse(body, index, .SemaErrDefiniteInitDrop, left)
    }

    let hasEnd  = body.locals[index - 1].hasEnd
    let isWhole = target.local == index
    if hasEnd != NoValue and isWhole and isDropped
    {
        let held  = builder.addBlock()
        let after = builder.addBlock()
        builder.branch(hasEnd, held, after)
        builder.begin(held)
        emitHook(body, .Drop, target)
        builder.begin(after)
    }

    discard give(body, target, value, node)
    if hasEnd != NoValue
    {
        builder.copyTo(hasEnd, builder.constant(.I8, 1))
    }
}

// ------------------------------------------------------------------------------------------------
// Values given to a part of a literal

// Checks that a value can be given to a part of a struct or of an array, which can neither be a parameter declared
// with `#move` without `#move`, nor take what `let` declares.
func givesElement(body: *Body, value: Operand, node: NodeId)->bool
{
    let tree  = body.tree()
    let inner = insideParens(tree, node)
    let local = tree.kindOf(inner) == .Identifier ? body.findLocal(body.nameOf(inner)) : 0_u32
    if local != 0 and body.locals[local - 1].isTaken and not (value.flags & .Moved)
    {
        body.report(.SemaErrMoveRefTypeContext, node, {"type", Format.toString("#move %", body.program.typeName(value.type))})
        return false
    }

    if not isTakenFromLet(value)
    {
        return true
    }

    let name = body.program.typeName(value.type)
    body.report(.SemaErrCannotCast, node, {"type", Format.toString("#move const %", name)}, {"requested-type", name})
    return false
}

// Returns whether `#move` names a value declared with `let`.
func isTakenFromLet(value: Operand)->bool
{
    return value.kind == .Place and
           value.flags & (OperandFlags.Moved | .Let | .Temporary) == OperandFlags.Moved | .Let
}
