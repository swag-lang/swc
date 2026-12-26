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
        program: maybe *const Program
        lets:    MarkTable     // By type: whether a value of it lets write something that it does not own
    }
}

// Tells which types the values of another one lead to, each question once.
//
// An address leads to what its type says. The object can be the start of a larger one, but only trusted code goes from one to the other.
struct TypeInsides
{
    private
    {
        program: maybe *const Program
        facts:   maybe *const StructFacts
        known:   MarkTable     // By type and type inside: zero when it has none
        seen:    MarkTable
        waiting: Array!{TypeId}
        views:   Array!{u8}     // By type: 1 when it can show something that it does not own, 2 when it cannot
    }
}

impl TypeInsides
{
    mtd start(program: *const Program, facts: *const StructFacts)
        where .facts keeps facts
        where .program keeps program
    {
        if .program != program
        {
            .known.clear()
            .views.clear()
        }

        .views.resize(program.types.records.count)
        .program = program
        .facts   = facts
    }

    // Returns whether a value of `type` has one of type `item` inside, or leads to one. A type that is not known leads to everything.
    mtd has(type, item: TypeId)->bool
        where ends .waiting
    {
        let types  = ref .program!.types
        let goal   = types.plainOf(item)
        let first  = types.plainOf(type)
        let key    = cast(u64, first) << 32 | goal
        let answer = .known.find(key)
        if answer != Swag.U64.Max
        {
            return answer != 0
        }

        let result = .search(first, goal)
        .known.set(key, result ? 1_u64 : 0)
        return result
    }

    // Returns whether a parameter is the address of something that can keep a view.
    mtd canKeep(param: u32)->bool
        where ends .waiting
    {
        let program = unwrap .program
        let type    = program.params[param].type
        return TypeTable.isAddress(program.types.kindOf(type)) and .showsOthers(program.types.get(type).element)
    }

    // Returns whether a value of `type`, or what it owns, can show something that it does not own. A copy of numbers does not.
    mtd showsOthers(type: TypeId)->bool
        where ends .waiting
    {
        let first = .program!.types.plainOf(type)
        if .views[first] == 0
        {
            .views[first] = .searchView(first) ? 1 : 2
        }

        return .views[first] == 1
    }

    private mtd searchView(type: TypeId)->bool
        where ends .waiting
    {
        let types = ref .program!.types
        let facts = unwrap .facts
        .seen.clear()
        .waiting.clear()
        .waiting.add(type)
        while not .waiting.isEmpty()
        {
            let item = .waiting.popBack()
            if .seen.contains(item)
            {
                continue
            }

            .seen.set(item, 0)
            let record = types.get(item)
            switch record.kind
            {
            case .Pointer, .BlockPointer, .Slice, .Variadic, .String, .CString:
                return true

            case .Array:
                .waiting.add(types.plainOf(record.element))

            case .Any, .Interface, .Closure:
                if not staysAlways(types, item, facts.allocator)
                {
                    return true
                }

            case .Struct, .Record:
                let layout = types.structOf(item)
                for i in layout.firstField until layout.firstField + layout.fieldCount
                {
                    let field = types.plainOf(types.fields[i].type)
                    let shown = types.get(field).element
                    if facts.useOf(i) != .Owned or not TypeTable.isAddress(types.kindOf(field)) and types.kindOf(field) != .Slice
                    {
                        .waiting.add(field)
                    }
                    else if shown == Native.Invalid or shown == Native.Void
                    {
                        return true
                    }
                    else
                    {
                        .waiting.add(types.plainOf(shown))
                    }
                }

            default:
                break
            }
        }

        return false
    }

    private mtd search(type, goal: TypeId)->bool
        where ends .waiting
    {
        let types = ref .program!.types
        let facts = unwrap .facts
        if goal == Native.Invalid or goal == Native.Void
        {
            return true
        }

        .seen.clear()
        .waiting.clear()
        .waiting.add(type)
        while not .waiting.isEmpty()
        {
            let item = .waiting.popBack()
            if item == goal
            {
                return true
            }

            if .seen.contains(item)
            {
                continue
            }

            .seen.set(item, 0)
            let record = types.get(item)
            switch record.kind
            {
            case .Pointer, .BlockPointer, .Slice, .Array, .Variadic:
                if record.element == Native.Invalid or record.element == Native.Void
                {
                    return true
                }

                .waiting.add(types.plainOf(record.element))

            case .String, .CString:
                .waiting.add(Native.U8)

            case .Any, .Interface, .Closure:
                if not staysAlways(types, item, facts.allocator)
                {
                    return true
                }

            case .Struct, .Record:
                let layout = types.structOf(item)
                for i in layout.firstField until layout.firstField + layout.fieldCount
                {
                    // The address of something that never ends leads to nothing that a program writes.
                    let field = types.plainOf(types.fields[i].type)
                    let kind  = types.kindOf(field)
                    if facts.useOf(i) != .None or not TypeTable.isAddress(kind) and kind != .Slice and kind != .Interface and kind != .Any
                    {
                        .waiting.add(field)
                    }
                }

            default:
                break
            }
        }

        return false
    }
}

impl WayChecker
{
    mtd check(function: *const StrictFunction, findings: *Array!{StrictFinding})
        where ends findings
    {
        let code = function.code
        if .program != function.program
        {
            .lets.clear()
            .program = function.program
        }

        if not .canRead(function)
        {
            return
        }

        .origins.read(code, function.info, function.effects.testCalls())
        .origins.readWays(function.program, ref function.signatures.structs, function.info, function.marks.fields)
        for ref inst, i in code.code
        {
            switch inst.op
            {
            case .Store, .MemCopy, .MemZero, .Vector:
                let field = .origins.fieldRead(cast(u32, i), inst)
                if field == null or field.uses == 0 or not isOfLock(function.program, field.uses)
                {
                    .judge(function, inst.a, field != null ? field.owner : 0, inst.position, findings)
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
    // Returns whether a function has something that it can only read, and reads what a value owns, itself or by a call, to write there.
    mtd canRead(function: *const StrictFunction)->bool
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
            isWay   = isWay or .givesWay(function, callee)
            if isConst and isWay
            {
                return true
            }
        }

        return false
    }

    // Returns whether a call gives a view that lets write, alone or in a value, from something that its callee can only read.
    mtd givesWay(function: *const StrictFunction, info: *const FunctionInfo)->bool
    {
        let program = function.program
        let type    = program.types.plainOf(info.returnType)
        let kind    = program.types.kindOf(type)
        if not receivesConstView(program, info)
        {
            return false
        }

        if kind == .Slice or TypeTable.isAddress(kind)
        {
            return not isConstView(program, info.returnType)
        }

        if kind != .Struct and kind != .Record and kind != .Array
        {
            return false
        }

        var known = .lets.find(type)
        if known == Swag.U64.Max
        {
            known = leadsToWrites(program, function.signatures, type) ? 1_u64 : 0
            .lets.set(type, known)
        }

        return known != 0
    }

    // Judges a write in a value of type `written`, or in anything when it is zero.
    mtd judge(function: *const StrictFunction, address: IrValue, written: TypeId, position: u32, findings: *Array!{StrictFinding})
        where ends findings
    {
        if .origins.places.placeOf(address).root == .Slot
        {
            return
        }

        .found.clear()
        .origins.find(function.program, function.signatures, address, ref .found)
        for ref origin in .found where origin.isBelow and
                                       not origin.isThread and
                                       (written == 0 or .origins.canHave(function.program, origin, written))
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

            .judge(function, .origins.places.argumentOf(inst, argumentOf(program, info, i)), record.element, inst.position, findings)
        }
    }
}

// Finds the calls that write behind a `const` view: see [[Compiler.Semantic.writesBehind]].
//
// The signature of a function that writes its result somewhere cannot say that it leaves its `const` parameters alone. The body of a
// function that only its source can call, and that says nothing, answers for it, with those of the functions like it that it calls.
struct BehindReader
{
    private
    {
        origins: ThreadOrigins
        found:   Array!{ThreadOrigin}
        program: maybe *const Program
        known:   HashTable!{u64, bool}     // By function and parameter
        waiting: Array!{u64}     // The same, for the bodies that have to be read
    }
}

impl BehindReader
{
    // Returns whether a call that a function makes writes behind its argument for `param`.
    mtd writes(function: *const StrictFunction, callee, param: u32)->bool
        where .program keeps function
        where ends .known
    {
        let program = function.program
        let info    = ref program.functions[callee]
        if not writesBehind(program, function.signatures, info, program.params[info.firstParam + param].type)
        {
            return false
        }

        if not .isReadable(function, callee)
        {
            return true
        }

        if .program != program
        {
            .program = program
            .known.clear()
        }

        let first  = cast(u64, callee) << 32 | param
        let answer = .known.tryFind(first)
        if answer != null
        {
            return answer.value
        }

        // The functions that a body calls are read after it, each one once. When none of them writes, this holds for each one.
        .waiting.clear()
        .waiting.add(first)
        var next = 0_u64
        while next < .waiting.count
        {
            let key = .waiting[next]
            next += 1
            if .search(function, cast(u32, key >> 32), cast(u32, key & Swag.U32.Max))
            {
                .known.add(key, true)
                if key != first
                {
                    .known.add(first, true)
                }

                return true
            }
        }

        for key in .waiting
        {
            .known.add(key, false)
        }

        return false
    }

    // Returns whether a function that a body calls can be read too: it says nothing itself, and only this source can call it.
    private mtd const isReadable(function: *const StrictFunction, callee: u32)->bool
    {
        let program = function.program
        let info    = ref program.functions[callee]
        return info.unit == function.info.unit and
               info.bodyState == .Done and
               info.target < program.module.functions.count and
               not info.isLambda and
               hasFoundClauses(program, info)
    }

    // Returns whether the body of a function writes behind a parameter by itself. What it gives to a function that can be read too waits for
    // its turn. Something that comes from nowhere can be what is behind the parameter.
    private mtd search(function: *const StrictFunction, callee, param: u32)->bool
        where ends .waiting
    {
        let program = function.program
        let effects = function.effects
        let info    = ref program.functions[callee]
        let code    = ref program.module.functions[info.target]
        let index   = argumentOf(program, info, param)
        .origins.read(code, info, effects.testCalls())
        for ref inst in code.code
        {
            switch inst.op
            {
            case .Store, .MemCopy, .MemZero, .Vector, .AtomicStore, .AtomicAdd,
                 .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare:

                // An address that goes to the storage of someone else can be written through there.
                let isKept = (inst.op == .Store and inst.type == .I64 or inst.op == .MemCopy and inst.imm >= #sizeof(u64)) and
                             .origins.places.placeOf(inst.a).root != .Slot
                if .comesFrom(function, inst.a, index, false) or isKept and .comesFrom(function, inst.b, index, false)
                {
                    return true
                }

            case .CallHost, .CallIndirect:
                for i in cast(u32, inst.imm)
                {
                    if .comesFrom(function, code.arguments[inst.b + i], index, true)
                    {
                        return true
                    }
                }

            case .Call:
                let inner   = program.owners[inst.a]
                let called  = ref program.functions[inner]
                let isPlain = effects.callOf(inner) == .None
                if effects.callOf(inner) == .Test
                {
                    continue
                }

                if returnsInMemory(program, called.returnType) and .comesFrom(function, .origins.places.argumentOf(inst, 0), index, false)
                {
                    return true
                }

                for i in called.paramCount
                {
                    let type = program.params[called.firstParam + i].type
                    if not TypeTable.isAggregate(program.types.storageKind(type)) and not function.signatures.isView(program, type)
                    {
                        continue
                    }

                    let canChange = canWrite(program, type) or
                                    not (called.never & .Writes) and
                                    leadsToWrites(program, function.signatures, type)
                    if not canChange and isPlain or not .comesFrom(function, .origins.places.argumentOf(inst, argumentOf(program, called, i)), index, true)
                    {
                        continue
                    }

                    // A function that only has a `const` view can be read in turn.
                    if not isPlain or not isConstView(program, type) or not .isReadable(function, inner)
                    {
                        return true
                    }

                    let key    = cast(u64, inner) << 32 | i
                    let answer = .known.tryFind(key)
                    if answer != null ? answer.value : false
                    {
                        return true
                    }

                    if answer == null and not .waiting.contains(key)
                    {
                        .waiting.add(key)
                    }
                }

            default:
                break
            }
        }

        return false
    }

    // Returns whether a value of the body can lead to what an argument of its caller leads to, itself or by what it shows.
    private mtd comesFrom(function: *const StrictFunction, value, index: u32, isDeep: bool)->bool
    {
        .found.clear()
        .origins.find(function.program, function.signatures, value, ref .found)
        if isDeep
        {
            .origins.findShown(function.program, function.signatures, ref .found)
        }

        for ref origin in .found
        {
            if origin.root == .Unknown and not origin.isThread or origin.root == .Value and origin.index == index
            {
                return true
            }
        }

        return false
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

private func receivesConstView(program: *const Program, info: *const FunctionInfo)->bool
{
    for i in info.paramCount where isConstView(program, program.params[info.firstParam + i].type)
    {
        return true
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
