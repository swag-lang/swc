#global internal
#global namespace Semantic

using Core

// What a `const` view leads to. The storage that a value owns is as `const` as the value, and a function that writes it is refused, so
// that its callers can share the value. A field that shows something else can let write it: a call that receives such a value counts
// as a write there, unless the callee `never writes`.

// Finds these writes in a function.
struct WayChecker
{
    private
    {
        origins: ThreadOrigins
        found:   Array!{ThreadOrigin}
    }
}

impl WayChecker
{
    mtd check(function: *const StrictFunction, findings: *Array!{StrictFinding})
        where ends findings
    {
        let code = function.code
        if not canRead(function)
        {
            return
        }

        .origins.read(code, function.info, function.effects.testCalls())
        .origins.readWays(function.info, function.marks.fields)
        for ref inst, i in code.code
        {
            switch inst.op
            {
            case .Store, .MemCopy, .MemZero, .Vector:
                if not .isGuarded(function, cast(u32, i), inst)
                {
                    .judge(function, inst.a, inst.position, findings)
                }

            case .Call:
                .judgeCall(function, inst, findings)

            default:
                break
            }
        }

        .origins.forgetWays()
    }
}

private impl WayChecker
{
    mtd const isGuarded(function: *const StrictFunction, at: u32, inst: *const IrInst)->bool
    {
        let field = .origins.fieldRead(at, inst)
        return field != null and field.uses != 0 and isOfLock(function.program, field.uses)
    }

    mtd judge(function: *const StrictFunction, address: IrValue, position: u32, findings: *Array!{StrictFinding})
        where ends findings
    {
        if .origins.places.placeOf(address).root == .Slot
        {
            return
        }

        .found.clear()
        .origins.find(function.program, function.signatures, address, ref .found)
        for ref origin in .found where origin.isBelow and not origin.isThread
        {
            addFinding(findings, function, .StrictErrUnguardedStorage, position, {"param", String.from(nameOfRoot(function, origin))})
            return
        }
    }

    mtd judgeCall(function: *const StrictFunction, inst: *const IrInst, findings: *Array!{StrictFinding})
        where ends findings
    {
        let program = function.program
        let callee  = program.owners[inst.a]
        let info    = ref program.functions[callee]
        let call    = function.effects.callOf(callee)
        if call != .None and call != .Once
        {
            return
        }

        for i in info.paramCount
        {
            let type   = program.params[info.firstParam + i].type
            let record = program.types.get(program.types.plainOf(type))
            if record.kind != .Pointer and record.kind != .BlockPointer and record.kind != .Slice or record.flags & .Const != .Zero or function.effects.isShareable(program, record.element)
            {
                continue
            }

            .judge(function, .origins.places.argumentOf(inst, argumentOf(program, info, i)), inst.position, findings)
        }
    }
}

// Returns whether a call can write what a parameter that is a `const` view leads to through a view that is not `const`: the signature of
// the callee does not tell which one it writes.
func writesBehind(program: *const Program, signatures: *const StrictSignatures, info: *const FunctionInfo, type: TypeId)->bool
{
    return not (info.never & .Writes) and
           isConstView(program, type) and
           leadsToWrites(program, signatures, type)
}

// Returns whether a type leads to storage that it does not own and lets write. What it owns is as `const` as itself.
func leadsToWrites(program: *const Program, signatures: *const StrictSignatures, type: TypeId)->bool
{
    var seen: Array!{TypeId}
    return hasWay(program, signatures, type, ref seen)
}

private func hasWay(program: *const Program, signatures: *const StrictSignatures, type: TypeId, seen: *Array!{TypeId})->bool
    where ends seen
{
    let types  = ref program.types
    let plain  = types.plainOf(type)
    let record = types.get(plain)
    switch record.kind
    {
    case .Pointer, .BlockPointer, .Slice:
        return not isSharedType(program, record.element) and
               (not (record.flags & .Const) or hasWay(program, signatures, record.element, seen))

    case .Any, .Interface, .Closure:
        return not staysAlways(types, plain, signatures.structs.allocator)

    case .Array:
        return hasWay(program, signatures, record.element, seen)

    case .Struct, .Record:
        if seen.contains(plain) or isSharedType(program, plain)
        {
            return false
        }

        seen.add(plain)
        let layout = types.structOf(plain)
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = ref types.fields[i]
            if field.uses != 0 and isOfLock(program, field.uses)
            {
                continue
            }

            // The address of something that never ends, or of what the value owns.
            let use     = signatures.structs.useOf(i)
            let item    = types.get(types.plainOf(field.type))
            let isShown = item.kind == .Pointer or item.kind == .BlockPointer or item.kind == .Slice
            if isShown and use == .None
            {
                continue
            }

            if hasWay(program, signatures, isShown and use == .Owned ? item.element : field.type, seen)
            {
                return true
            }
        }

        return false

    default:
        return false
    }
}

// Returns whether every task can use a type of the runtime at the same time.
private func isSharedType(program: *const Program, type: TypeId)->bool
{
    let types = ref program.types
    let plain = types.plainOf(type)
    if types.kindOf(plain) != .Struct
    {
        return false
    }

    let layout = types.structOf(plain)
    return layout.symbol != 0 and
           moduleOf(program, program.symbols[layout.symbol].unit) == RuntimeModule and
           isSharedName(program.names.get(program.symbols[layout.symbol].name))
}

// Returns the name of the parameter or of the captured value that something comes from.
private func nameOfRoot(function: *const StrictFunction, origin: *const ThreadOrigin)->string
{
    let program = function.program
    if origin.root == .Capture
    {
        return nameOfCapture(function, origin.index)
    }

    let param = origin.root == .Value ? paramAt(program, function.info, origin.index) : NoValue
    return param == NoValue ? "it" : program.names.get(program.params[function.info.firstParam + param].name)
}

impl StructFacts
{
    // Returns what the address in a field that the code reads means for its struct.
    mtd const useAt(program: *const Program, mark: *const FieldMark)->AddressUse
    {
        let types = ref program.types
        let plain = types.plainOf(mark.owner)
        let kind  = types.kindOf(plain)
        if kind != .Struct and kind != .Record
        {
            return .Unknown
        }

        let layout = types.structOf(plain)
        for i in layout.firstField until layout.firstField + layout.fieldCount where types.fields[i].offset == mark.place and types.fields[i].name == mark.name
        {
            return .useOf(i)
        }

        return .Unknown
    }
}

// Returns whether a call gives a view that lets write, from a value that its callee can only read.
private func givesWay(program: *const Program, info: *const FunctionInfo)->bool
{
    let kind = program.types.kindOf(info.returnType)
    if kind != .Slice and not TypeTable.isAddress(kind) or isConstView(program, info.returnType)
    {
        return false
    }

    return receivesConstView(program, info)
}

private func receivesConstView(program: *const Program, info: *const FunctionInfo)->bool
{
    for i in info.paramCount where isConstView(program, program.params[info.firstParam + i].type)
    {
        return true
    }

    return false
}

// Returns whether a function has something that it can only read, and reads what a value owns, itself or by a call, to write there.
private func canRead(function: *const StrictFunction)->bool
{
    let program = function.program
    let info    = function.info
    let kind    = info.kind
    if kind == .View or
       kind == .Preset or
       kind == .Equal or
       kind == .Fields or
       kind == .Hook or
       kind == .Entry or
       kind == .End or
       kind == .Judged
    {
        return false
    }

    var isConst = info.captureCount != 0 or receivesConstView(program, info)
    var isWay   = false
    for ref mark in function.marks.fields
    {
        let shown = program.types.kindOf(mark.type)
        if shown != .Slice and not TypeTable.isAddress(shown)
        {
            continue
        }

        let isView = isConstView(program, mark.type)
        isConst = isConst or isView
        isWay   = isWay or
                  (not isView and
                   shown != .Slice and
                   function.signatures.structs.useAt(program, mark) == .Owned)
        if isConst and isWay
        {
            return true
        }
    }

    for ref inst in function.code.code where inst.op == .Call
    {
        let callee = ref program.functions[program.owners[inst.a]]
        isConst = isConst or isConstView(program, callee.returnType)
        isWay   = isWay or givesWay(program, callee)
        if isConst and isWay
        {
            return true
        }
    }

    return false
}

// Returns whether an attribute says who can use a field at a time: a lock or an executor.
func isOfLock(program: *const Program, uses: u32)->bool
{
    var item = uses
    while item != 0
    {
        let use = ref program.attributeUses[item - 1]
        if use.known != 0
        {
            let name = program.names.get(use.known)
            if name == "GuardedBy" or name == "BoundTo"
            {
                return true
            }
        }

        item = use.previous
    }

    return false
}
