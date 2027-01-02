#global internal
#global namespace Semantic

using Core

// A value given by address stays the one of the caller while the call runs. `Swag.SafetyWhat.ValueBorrow` asks the
// program to find what writes in it meanwhile: the runtime knows the values that the calls hold, and each write
// asks it first.

// What the program adds over the functions of the runtime, for [[Compiler.Semantic.loadContext]].
const BorrowText = """

    namespace Swag
    {
    // Holds what the runtime keeps of a value that a call uses. Its end gives the value back.
    struct __BorrowRecord { words: [7] u64 }
    impl __BorrowRecord
    {
    mtd opDrop()
    {
    if __isInterpreted != 0 { __leaveHeld(me) } else { __valueBorrowLeave(me) }
    }
    }

    // The registry of the runtime needs the process. The code that the compiler runs has a single thread, and a list
    // of what its calls hold: the record before, the address, the size and the location.
    var __held: u64
    func __holdValue(record: *__BorrowRecord, address: *void, size: u64, location: *const SourceCodeLocation)
    {
    record.words[0] = __held
    record.words[1] = cast(u64, address)
    record.words[2] = size
    record.words[3] = cast(u64, location)
    __held          = cast(u64, record)
    __freeGuard     = ref __guardFree
    __forgetBorrows = ref __forgetHeld
    }

    func __forgetHeld() { __held = 0 }

    func __leaveHeld(record: *__BorrowRecord)
    {
    var place = ref __held
    while deref place != 0 and deref place != cast(u64, record)
    {
    place = ref (cast(*__BorrowRecord, deref place)).words[0]
    }

    if deref place != 0 { deref place = record.words[0] }
    }

    func __guardHeld(address, size: u64, location: *const SourceCodeLocation)
    {
    var item = __held
    while item != 0 and size != 0
    {
    let record = cast(*const __BorrowRecord, item)
    let start  = record.words[1]
    if address < start ? start - address < size : address - start < record.words[2]
    {
    __reportHeld(address, size, start, record.words[2], record.words[3], location)
    }

    item = record.words[0]
    }
    }

    func __guardFree(address, size: u64, location: SourceCodeLocation) { __guardHeld(address, size, ref location) }
    func __guardRelease(address, size: u64, location: SourceCodeLocation) { __valueBorrowWrite(cast(*void, address), size, ref location) }
    func __openBorrow(record: *__BorrowRecord, address: *void, size: u64, location: *const SourceCodeLocation)
    {
    if __isInterpreted != 0 { __holdValue(record, address, size, location) }
    else
    {
    // Every thread reads them: writing them again at each call would take them from the other processors.
    if __freeGuard != ref __guardRelease
    {
    __forgetBorrows = ref __valueBorrowForget
    __freeGuard     = ref __guardRelease
    }

    __valueBorrowEnter(record, address, size, location)
    }
    }

    // Returns whether no call holds anything from the address to the end of the next block of 64 bytes. The writes that
    // follow in these bytes use the answer, see [[shareWriteGuards]].
    //
    // Without a location, it only returns whether no call holds one of the bytes of the range, for the writes of a loop.
    #[Swag.NoInline]
    func __guardWrite(address: *void, size: u64, location: maybe *const SourceCodeLocation)->bool
    {
    if size <= __ValueBorrowShortLimit { return __guardWriteSmall(address, size, location) }
    if __isInterpreted == 0
    {
    if __valueBorrowIsApartLarge(address, size) { return true }
    return __valueBorrowStore(address, size, location)
    }

    if not location { return false }
    __guardHeld(cast(u64, address), size, location)
    return false
    }

    // The caller has proved that the write fits in the short filter's covered range.
    #[Swag.NoInline]
    func __guardWriteSmall(address: *void, size: u64, location: maybe *const SourceCodeLocation)->bool
    {
    if __isInterpreted == 0
    {
    if __valueBorrowIsApartSmall(address) { return true }
    return __valueBorrowStore(address, size, location)
    }

    if not location { return false }
    __guardHeld(cast(u64, address), size, location)
    return false
    }

    func __guardRange(address: *void, size: u64, location: *const SourceCodeLocation, isFixed: bool)
    {
    if __isInterpreted != 0 { __guardHeld(cast(u64, address), size, location) }
    else if not isFixed or not __valueBorrowIsApart(address, size) { __valueBorrowWrite(address, size, location) }
    }

    }

    """

// Tells which instructions of a function write what a call can hold.
struct GuardRange
{
    at:       u32      // First instruction
    isActive: bool     // They ask the runtime first
}

// Returns the functions of the module that make these checks, which give back what they note of a value.
//
// The program is written: one that it does not use has no code. The writes are looked for even where no call holds a value.
func borrowChecks(program: *Program)->Array!{u32}
{
    var result: #returntype
    if program.library.contextUnit == 0
    {
        return result
    }

    for name in ["__openBorrow", "__guardWrite", "__guardRange"]
    {
        let index = program.symbols[runtimeSymbol(program, name)].index
        if program.function(index).target != NoValue
        {
            result.add(targetOf(program, index))
        }
    }

    if program.holdsValues
    {
        result.add(hookTarget(program, libraryType(program, "__BorrowRecord"), .Drop))
    }

    return result
}

// Returns whether the code being written makes these checks.
func guardsBorrows(body: *Body)->bool
{
    return body.checks & .ValueBorrow != .Zero and
           asksBorrows(body.program) and
           not body.program.hasRuntime and
           not body.program.units[body.unit].isOwn
}

// Returns a function that the checks need, once the runtime is read.
private func borrowFunction(program: *Program, name: string)->u32
{
    discard loadContext(program)
    return targetOf(program, runtimeFunction(program, name))
}

// Returns the functions that ask whether a write is free, or `NoValue` for one that the program does not use.
func writeGuards(program: *Program)->[2] u32
    where ends program.names
{
    var result = [NoValue, NoValue]
    if program.library.contextUnit != 0
    {
        for name, i in ["__guardWrite", "__guardRange"]
        {
            result[i] = program.function(program.symbols[runtimeSymbol(program, name)].index).target
        }
    }

    return result
}

// A program that runs alone can leave out its write checks when no call can publish a borrow.
//
// Look at all the functions after settleBorrows, including callbacks and the code of other threads.
// Only the runtime can make calls outside the program, and a library can share its registry with its caller.
func freeWrites(program: *Program)->[3] u32
{
    let keep = [NoValue, NoValue, NoValue]
    if program.isLoaded or
       program.meetsOthers or
       program.hasRuntime or
       program.library.contextUnit == 0
    {
        return keep
    }

    // A cached import can include unused functions that prevent this proof
    // in one build but not the next. Keep the allocator's direct calls in
    // both builds when other modules contribute code.
    let checks   = writeGuards(program)
    let registry = program.modules.count <= 1 ? runtimeEntry(program, "__valueBorrowWrite") : NoValue
    let guards   = [checks[0], checks[1], registry]
    if guards == keep
    {
        return keep
    }

    let open  = runtimeEntry(program, "__openBorrow")
    let enter = runtimeEntry(program, "__valueBorrowEnter")
    for ref it in program.module.relocations where it.isFunction and (it.target == open or it.target == enter)
    {
        return keep
    }

    for ref code, i in program.module.functions where i != open
    {
        let own = i < program.owners.count and program.units[program.functions[program.owners[i]].unit].isOwn
        for ref inst in code.code
        {
            switch inst.op
            {
            case .Call, .FuncAddress where inst.a == open or inst.a == enter: return keep
            case .CallIndirect, .HostAddress where not own: return keep
            case .CallHost where not own and not Slice.contains(program.runtimeHosts, inst.a + 1): return keep
            default: break
            }
        }
    }

    return guards
}

// Tells the runtime that a call holds `value`, which the parameter `param` of the function `index` receives by address.
//
// Returns the value at an address of its own register, which [[Compiler.Semantic.settleBorrows]] looks for.
func openBorrow(body: *Body, value: Operand, param: *const Parameter, index: u32, node: NodeId, opened: *Array!{Operand})->Operand
{
    let kind   = body.kindOf(value.type)
    let isPair = TypeTable.isPair(kind) and kind != .Variadic
    if value.kind != .Place or
       kind != .Struct and
       kind != .Record and
       kind != .Closure and
       not isPair or
       param.isMove or
       body.builder.isDead or
       body.sizeOf(value.type) == 0
    {
        return value
    }

    let program = body.program
    let enter   = borrowFunction(program, "__openBorrow")
    program.holdsValues = true
    let type  = libraryType(program, "__BorrowRecord")
    let token = body.tree().node(node).token
    let owner = program.function(index).symbol
    var name  = String.from("a value argument")
    if param.name != 0
    {
        name = Format.toString("parameter '%' of '%'", program.names.get(param.name), owner == 0 ? "?" : program.fullName(owner).toString())
    }

    let builder = ref body.builder
    let place   = tokenLocation(program, body.unit, token, name.toString())
    let address = builder.compute(.Copy, .I64, body.addressOf(value))
    let record  = body.addStorage(type)
    body.locate(node)
    discard builder.call(.Call,
                         .Void,
                         enter,
                         [body.addressOf(record), address, builder.constant(.I64, body.sizeOf(value.type)), body.addressOf(place)])
    opened.add(own(body, record))
    var result = value
    result.first = address
    result.bits  = 0
    return result
}

// Gives back the values that a call held, the last one first.
func closeBorrows(body: *Body, opened: *const Array!{Operand})
{
    for i in reversed(opened.count)
    {
        endNow(body, opened[i])
    }
}

// Asks the runtime whether `count` values of `unit` bytes at `address` can be written.
//
// A size that no memory has stays larger than any other. Unlike the calls of [[Compiler.Semantic.guardWrites]], this one
// counts as a write, which the code can leave out.
func guardRange(body: *Body, address, count: IrValue, unit: u64, node: NodeId)
{
    if not guardsBorrows(body) or body.builder.isDead or unit == 0
    {
        return
    }

    let builder = ref body.builder
    let place   = tokenLocation(body.program, body.unit, body.tree().node(node).token, "")
    var size    = builder.constant(.I64, unit)
    if count != NoValue
    {
        let limit  = builder.constant(.I64, Swag.U64.Max / unit)
        let isLong = builder.compare(.LtU, .I64, limit, count)
        let whole  = builder.compute(.Mul, .I64, count, size)
        size = builder.compute(.Select, .I64, builder.constant(.I64, Swag.U64.Max), whole, isLong)
    }

    // Inline the short store test only when the size is known. A variable count would
    // require another branch and a cache lookup even for a long copy.
    let fixed = builder.constant(.I8, count == NoValue ? 1 : 0)
    discard builder.call(.Call, .Void, borrowFunction(body.program, "__guardRange"), [address, size, body.addressOf(place), fixed])
}

// ------------------------------------------------------------------------------------------------
// Writes

// Tells where the addresses of a function come from.
struct AddressRoots
{
    roots: Array!{u32}     // For each value, the stack variable or the parameter that it is an address in, or one of the next ones
}

// The value is not known yet.
private const UnknownRoot = Swag.U32.Max

// The value can be any address.
const AnyRoot = Swag.U32.Max - 1

// First number of the parameters, after those of the stack variables.
const ParamRoots = 0x4000_0000_u32

impl AddressRoots
{
    // Finds them, for a value that an instruction moves as for one that it takes as it is.
    mtd find(code: *const IrFunction)
        where ends .roots
    {
        .roots.resize(code.values.count)
        for ref root, i in .roots
        {
            deref root = i < code.paramCount ? ParamRoots + cast(u32, i) : UnknownRoot
        }

        // The code is read again when a value was read before its root was known, or before the root changed.
        var hasChanged = true
        var isEarly    = true
        while hasChanged and isEarly
        {
            hasChanged = false
            isEarly    = false
            for ref inst in code.code where inst.dst != NoValue and inst.op != .Branch
            {
                var found = AnyRoot
                switch inst.op
                {
                case .SlotAddress:
                    found = inst.a

                case .Copy, .And:
                    found = .roots[inst.a]

                case .Add, .Sub:

                    // The other operand is a distance.
                    let left  = .roots[inst.a]
                    let right = .roots[inst.b]
                    found = left == UnknownRoot or right == UnknownRoot
                            ? UnknownRoot
                            : left == AnyRoot ? (right < ParamRoots ? right : AnyRoot) : right == AnyRoot or inst.op == .Sub ? left : AnyRoot

                case .Select:
                    let left = .roots[inst.a]
                    found = left == .roots[inst.b] ? left : left == UnknownRoot or .roots[inst.b] == UnknownRoot ? UnknownRoot : AnyRoot

                default:
                    break
                }

                let before = .roots[inst.dst]
                let after  = before == UnknownRoot ? found : found == UnknownRoot or found == before ? before : AnyRoot
                isEarly = isEarly or found == UnknownRoot
                if after != before
                {
                    isEarly          = isEarly or before != UnknownRoot
                    .roots[inst.dst] = after
                    hasChanged       = true
                }
            }
        }
    }

    // Returns the number of what a value is an address in, which is no number of a variable or parameter when nothing tells it.
    mtd const rootOf(value: IrValue)->u32 => .roots[value]

    // Returns the stack variable that a value is an address in, or `NoValue`.
    mtd const slotOf(value: IrValue)->u32 => .roots[value] < ParamRoots ? .roots[value] : NoValue

    // Returns the parameter that a value is an address in, or `NoValue`.
    mtd const paramOf(value: IrValue)->u32
    {
        let root = .roots[value]
        return root >= ParamRoots and root < AnyRoot ? root - ParamRoots : NoValue
    }
}

// Returns whether an instruction writes memory at its first operand.
func writesMemory(op: IrOp)->bool
{
    switch op
    {
    case .Store, .MemCopy, .MemZero, .AtomicStore, .AtomicAdd, .AtomicAnd,
         .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare, .Vector:
        return true

    default: return false
    }
}

private func sizeOfWrite(inst: IrInst)->u64
{
    switch inst.op
    {
    case .MemCopy, .MemZero:
        return inst.imm

    case .Vector:
        return 0

    default:
        switch inst.type
        {
        case .I8:        return 1
        case .I16:       return 2
        case .I32, .F32: return 4
        case .V128:      return 16
        case .V256:      return 32
        default:         return 8
        }
    }
}

// Puts, before each write of a function that asks for it, a call that finds whether a call holds what it writes.
//
// What is on the stack of the function is known to be free, unless one of its own calls holds it.
func guardWrites(body: *Body)
{
    let builder = ref body.builder
    if builder.guards.isEmpty() or body.program.hasRuntime
    {
        return
    }

    let program = body.program
    let guard   = borrowFunction(program, "__guardWrite")
    let enter   = borrowFunction(program, "__openBorrow")
    let target  = ref builder.target
    var origins: AddressRoots
    origins.find(target)

    var lent: Array!{bool}
    lent.resize(target.slots.count)
    for ref inst in target.code where inst.op == .Call and inst.a == enter
    {
        let slot = origins.slotOf(target.arguments[inst.b + 1])
        if slot != NoValue
        {
            lent[slot] = true
        }
    }

    var written: Array!{IrInst}
    var places:  Array!{u32}
    var next     = 0_u64
    var isActive = false
    var position = NoValue
    var location = Operand.nothing()
    written.reserve(target.code.count * 2)
    places.reserve(target.code.count + 1)
    let count = target.code.count
    for i in count
    {
        places.add(cast(u32, written.count))
        while next < builder.guards.count and builder.guards[next].at <= i
        {
            isActive = builder.guards[next].isActive
            next     += 1
        }

        let inst = target.code[i]
        let size = isActive and writesMemory(inst.op) ? sizeOfWrite(inst) : 0_u64
        let slot = size != 0 ? origins.slotOf(inst.a) : NoValue
        if size == 0 or
           slot != NoValue and
           not lent[slot] or
           target.hasNewResult and
           origins.paramOf(inst.a) == 0
        {
            written.add(inst)
            continue
        }

        if inst.position != position
        {
            position = inst.position
            location = locationAt(program, body.unit, position)
        }

        let first   = cast(u32, target.arguments.count)
        var address = inst.a
        let isMoved = inst.op == .Store and inst.imm != 0
        if isMoved
        {
            let offset = target.addValue(.I64)
            address = target.addValue(.I64)
            written.add(IrInst{op: .Const, type: .I64, dst: offset, a: NoValue, b: NoValue, position: position, imm: inst.imm})
            written.add(IrInst{op: .Add, type: .I64, dst: address, a: inst.a, b: offset, position: position})
        }

        var bytes  = target.addValue(.I64)
        let source = target.addValue(.I64)
        written.add(IrInst{op: .Const, type: .I64, dst: bytes, a: NoValue, b: NoValue, position: position, imm: size})
        if inst.op == .AtomicCompare
        {
            // It only writes where it finds the value that it expects.
            let found  = target.addValue(inst.type)
            let isSame = target.addValue(.I8)
            let none   = target.addValue(.I64)
            let chosen = target.addValue(.I64)
            written.add(IrInst{op: .AtomicLoad, type: inst.type, dst: found, a: inst.a, b: NoValue, position: position})
            written.add(IrInst{op: .Eq, type: inst.type, dst: isSame, a: found, b: cast(u32, inst.imm), position: position})
            written.add(IrInst{op: .Const, type: .I64, dst: none, a: NoValue, b: NoValue, position: position})
            written.add(IrInst{op: .Select, type: .I64, dst: chosen, a: bytes, b: none, position: position, imm: isSame})
            bytes = chosen
        }

        written.add(IrInst{op: .GlobalAddress, type: .I64, dst: source, a: NoValue, b: NoValue, position: position, imm: location.bits})
        target.arguments.add(address)
        target.arguments.add(bytes)
        target.arguments.add(source)
        written.add(IrInst{op: .Call, type: .I8, dst: target.addValue(.I8), a: guard, b: first, position: position, detail: GuardCall, imm: 3})
        written.add(inst)
    }

    places.add(cast(u32, written.count))
    target.code = #move written
    for ref block in target.blocks
    {
        let last = block.first + block.count
        block.first = places[block.first]
        block.count = places[last] - block.first
    }

    builder.marks.moveTo(places.toSlice())
}

// ------------------------------------------------------------------------------------------------
// Values that nothing can write

// Longest chain of functions that give each other a parameter, for the calls that hold it.
private const DeepestForward = 64_u32

// Extra instructions inspected per caller when comparing the locations of reads and writes.
private const LocationBudget = 16384_u64

// Tells what the functions of a program write, to know the values that a call holds for nothing.
private struct BorrowReview
{
    program: *Program
    sources: Array!{AddressRoots}      // Origins of the addresses, shared by all the calls to the same function
    missing: HashSet!{u32}             // Functions of the module whose code comes later, about which nothing is known
    writes:  Array!{bool}              // For each function of the module, whether it can write what its caller sees
    uses:    AddressUses               // What they do with the addresses that they receive
    early:   HashTable!{u64, bool}     // What is known of the parameters, by function and by number
    indexed: u32 = NoValue             // Caller whose definitions are known
    sites:   Array!{u32}               // Sole definition of each value of that caller
    depth:   u32                       // Number of functions being looked at
    enter:   u32                       // The function that tells the runtime that a call holds a value
    guard:   u32                       // The one that asks whether a write is free
    range:   u32                       // The one that checks an explicit memory range
    leave:   u32                       // The one that gives a value back
    relays:  maybe *BorrowRelays       // Receives the borrows that depend on the callers of a function

    // Bytes that a call protects, by function and by value that it gives. Empty unless `relays` is there.
    //
    // A value here has to stand for one call: any call that gets it counts as protected. [[openBorrow]] ensures it, as it
    // copies the address in a new register for each borrow, which only the call that holds the value reads.
    lent: HashTable!{u64, u64}
}

private impl BorrowReview
{
    // Returns whether a call only concerns these checks.
    mtd const isCheck(inst: IrInst)->bool => inst.op == .Call and (inst.a == .enter or inst.a == .guard or inst.a == .leave)

    // Returns whether an instruction can write what the caller of its function sees.
    mtd const writesOutside(code: *const IrFunction, origins: *const AddressRoots, inst: IrInst)->bool
    {
        if writesMemory(inst.op)
        {
            return origins.slotOf(inst.a) == NoValue and not (code.hasNewResult and origins.paramOf(inst.a) == 0)
        }

        switch inst.op
        {
        case .CallHost, .CallIndirect:
            return true

        case .Call where not .isCheck(inst):
            if .writes[inst.a]
            {
                return true
            }

            // Its result can go anywhere.
            let called = ref .program.module.functions[inst.a]
            return called.hasNewResult and
                   origins.slotOf(code.arguments[inst.b]) == NoValue and
                   origins.paramOf(code.arguments[inst.b]) != 0

        default:
            return false
        }
    }

    // Finds which functions write, from the ones they call.
    mtd findWrites()
    {
        let functions = ref .program.module.functions
        .sources.resize(functions.count)
        .writes.resize(functions.count)
        for ref code, i in functions
        {
            // One without code is not known.
            .writes[i] = code.code.isEmpty() or .missing.contains(cast(u32, i))
            .sources[i].find(code)
        }

        var isMissing: Array!{bool}
        isMissing.reserve(functions.count)
        for ref code, i in functions
        {
            isMissing.add(.writes[i] or code.isReplaced)
        }

        .uses.build(functions.toSlice(), .sources.toSlice(), isMissing.toSlice(), [.enter, .guard, .range, .leave])
        var hasChanged = true
        while hasChanged
        {
            hasChanged = false
            for ref code, i in functions where not .writes[i]
            {
                for ref inst in code.code where .writesOutside(code, ref .sources[i], inst)
                {
                    .writes[i] = true
                    hasChanged = true
                    break
                }
            }
        }
    }

    // Returns whether a function of the module reads its parameter `param` only before anything that it runs can write.
    mtd readsEarly(target, param: u32)->bool
    {
        let key   = (cast(u64, target) << 32) | param
        let known = .early.tryFind(key)
        if known
        {
            return known.value
        }

        if .program.keptParams.contains(key) or
           .program.latest.contains(target) or
           .missing.contains(target)
        {
            return false
        }

        // One that calls itself is not followed, nor a chain that is too long.
        .early.add(key, false)
        .depth += 1
        let result = .depth <= DeepestForward and .looksEarly(ref .program.module.functions[target], ref .sources[target], param)
        .depth -= 1
        .early.add(key, result)
        return result
    }

    mtd looksEarly(code: *const IrFunction, roots: *const AddressRoots, param: u32)->bool
    {
        var after: Array!{bool}
        after.resize(code.blocks.count)
        var hasChanged = true
        while hasChanged
        {
            hasChanged = false
            for ref block, i in code.blocks
            {
                var isLate = after[i]
                for j in block.first until block.first + block.count
                {
                    let inst      = code.code[j]
                    let isWriting = .writesOutside(code, roots, inst)

                    // A copy ends with the value read, even onto itself.
                    let isCopy = inst.op == .MemCopy and not isLate and roots.paramOf(inst.a) != param
                    if (isLate or isWriting or inst.op != .Load and inst.op != .Call) and
                       not isCopy and
                       .uses(code, roots, inst, param, isLate)
                    {
                        return false
                    }

                    isLate = isLate or isWriting
                }

                if block.count == 0 or not isLate
                {
                    continue
                }

                for next in successorsOf(code.lastOf(block))
                {
                    if not after[next]
                    {
                        after[next] = true
                        hasChanged  = true
                    }
                }
            }
        }

        return true
    }

    // Returns whether an instruction does something with the value of a parameter, other than computing an address in it.
    mtd uses(code: *const IrFunction, origins: *const AddressRoots, inst: IrInst, param: u32, isLate: bool)->bool
    {
        switch inst.op
        {
        case .Copy, .Add, .Sub, .Select:
            return origins.paramOf(inst.dst) != param and
                   (origins.paramOf(inst.a) == param or inst.b != NoValue and inst.op != .Copy and origins.paramOf(inst.b) == param)

        case .Load, .MemZero, .AtomicLoad, .Return:
            return inst.a != NoValue and origins.paramOf(inst.a) == param

        case .Call:
            if .isCheck(inst)
            {
                return false
            }

            // Another function can read it early too.
            for i in cast(u32, inst.imm) where origins.paramOf(code.arguments[inst.b + i]) == param
            {
                if isLate or not .readsEarly(inst.a, i)
                {
                    return true
                }
            }

            return false

        case .CallHost, .CallIndirect:
            for i in cast(u32, inst.imm) where origins.paramOf(code.arguments[inst.b + i]) == param
            {
                return true
            }

            return inst.op == .CallIndirect and origins.paramOf(inst.a) == param

        case .Nop, .Const, .SlotAddress, .GlobalAddress, .FuncAddress,
             .HostAddress, .Jump, .Branch, .Trap, .Breakpoint, .LoadThread:
            return false

        case .Store where origins.slotOf(inst.a) != NoValue and
                          code.slots[origins.slotOf(inst.a)].isCopy and
                          inst.type == .I64:

            // It tells a debugger where the parameter is.
            return false

        default:
            return origins.paramOf(inst.a) == param or inst.b != NoValue and origins.paramOf(inst.b) == param
        }
    }

    // Returns whether nothing writes from the instruction `first` to the one that gives back the record of a call.
    mtd const isQuiet(code: *const IrFunction, origins: *const AddressRoots, first: u64, record: u32)->bool
    {
        for i in first until code.code.count
        {
            let inst = code.code[i]
            if .isCheck(inst) and inst.a == .leave and origins.slotOf(code.arguments[inst.b]) == record
            {
                return true
            }

            if inst.op == .Jump or
               inst.op == .Branch or
               inst.op == .Return or
               .writesOutside(code, origins, inst)
            {
                return false
            }
        }

        return false
    }

    // Returns whether nothing can write in a stack variable while a call holds it, from the instruction `first` to those
    // that give back `record`.
    //
    // Only the function and what it calls know the address of the variable when it does not escape.
    mtd const isUntouched(code: *const IrFunction, origins: *const AddressRoots, first: u64, record, slot: u32)->bool
    {
        // Blocks to follow. A value is given back soon after the call, on each of its ways out.
        const MaxBlocks = 32
        var blocks: Array!{u32}
        for ref block, i in code.blocks where first >= block.first and first - block.first < block.count
        {
            blocks.add(cast(u32, i))
            break
        }

        for var i = 0_u64; i < blocks.count; i += 1
        {
            let block   = ref code.blocks[blocks[i]]
            var isEnded = false
            for at in (i == 0 ? first : cast(u64, block.first)) until block.first + block.count
            {
                let inst = code.code[at]
                if inst.op == .Call and
                   inst.a == .leave and
                   origins.slotOf(code.arguments[inst.b]) == record
                {
                    isEnded = true
                    break
                }

                if .uses.writesSlot(code, origins, inst, slot)
                {
                    return false
                }
            }

            if isEnded
            {
                continue
            }

            for next in successorsOf(code.lastOf(block))
            {
                if next == blocks[0]
                {
                    return false
                }

                if not Slice.contains(blocks.toSlice(), next)
                {
                    blocks.add(next)
                }
            }

            if blocks.count > MaxBlocks
            {
                return false
            }
        }

        return blocks.count != 0
    }

    // Look up the addresses and sizes of all the calls in one pass over the caller.
    // Review replaces only calls with no result, so these sites stay valid.
    mtd indexCaller(code: *const IrFunction, caller: u32)
    {
        if caller == .indexed
        {
            return
        }

        .indexed = caller
        reset(ref .sites, code.values.count, NoValue)
        for ref inst, i in code.code where inst.dst != NoValue and inst.op != .Branch
        {
            .sites[inst.dst] = .sites[inst.dst] == NoValue ? cast(u32, i) : cast(u32, code.code.count)
        }
    }

    // Returns a value's only definition, or a Nop when it cannot be established within the budget.
    mtd const definition(code: *const IrFunction, value: u32, left: *u64)->IrInst
    {
        if value < code.paramCount or value >= code.values.count or code.code.count > deref left
        {
            return {}
        }

        if .indexed != NoValue and code == ref .program.module.functions[.indexed]
        {
            let at = .sites[value]
            return at < code.code.count ? code.code[at] : IrInst{}
        }

        deref left -= code.code.count
        var result: IrInst
        for ref inst in code.code where inst.dst == value and inst.op != .Branch
        {
            if result.op != .Nop
            {
                return {}
            }

            result = inst
        }

        return result
    }

    // A checked element can move within its array, but never into another variable. Include the
    // whole access in the proof, even when it is a field or goes through a cast.
    mtd const globalOf(target, value: u32, offset, size: u64, left: *u64)->u32
    {
        let module = ref .program.module
        let code   = ref module.functions[target]
        var base   = .definition(code, value, left)
        var span   = 0_u64
        if base.op == .Add and target < .program.marks.count
        {
            let room = .program.marksOf(target).roomOf(value, true)
            if room == 0
            {
                return NoValue
            }

            span = room - 1
            base = .definition(code, base.a, left)
        }

        if base.op != .GlobalAddress or size == 0
        {
            return NoValue
        }

        let index = findVariable(module, base.imm)
        if index == NoValue
        {
            return NoValue
        }

        let variable = ref module.variables[index]
        let bytes    = variable.size - 1 - (base.imm - variable.offset)
        return offset <= bytes and span <= bytes - offset and size <= bytes - offset - span ? index : NoValue
    }

    // Only lend from constant data: a mutable global can have a writer on another thread. Check
    // that every write targets a variable, even through casts. Placing data can merge constants.
    mtd const apart(caller, target, base: u32, size: u64, left: *u64)->bool
    {
        let held = .globalOf(caller, base, 0, size, left)
        if held == NoValue or not .program.module.variables[held].isConstant
        {
            return false
        }

        for ref inst in .program.module.functions[target].code
        {
            if isAtomic(inst.op) or isCall(inst.op) and (inst.op != .Call or inst.a != .guard)
            {
                return false
            }

            if writesMemory(inst.op)
            {
                let owner = .globalOf(target, inst.a, inst.op == .Store ? inst.imm : 0, sizeOfWrite(inst), left)
                if owner == NoValue or .program.module.variables[owner].isConstant
                {
                    return false
                }
            }
        }

        return true
    }

    // Two fields must have known offsets to prove they are apart. A write to a
    // private slot only needs an upper bound: a checked array index can reach
    // at most the last element, even when the array itself is a field.
    mtd const fieldOffset(code: *const IrFunction, value, slot: u32, left: *u64, maximum = false)->u64
    {
        const MaxSteps = 8
        let bytes  = cast(u64, code.slots[slot].size)
        var at     = value
        var offset = 0_u64
        for _ in MaxSteps
        {
            let base = .definition(code, at, left)
            switch base.op
            {
            case .SlotAddress:
                return base.a == slot and base.imm <= bytes - offset ? base.imm + offset : Swag.U64.Max

            case .Copy:
                break

            case .Add:
                let distance = .definition(code, base.b, left)
                var step     = distance.imm
                if distance.op != .Const
                {
                    if not maximum or .indexed >= .program.marks.count
                    {
                        return Swag.U64.Max
                    }

                    let room = .program.marksOf(.indexed).roomOf(at, true)
                    if room == 0
                    {
                        return Swag.U64.Max
                    }

                    step = room - 1
                }

                if step > bytes - offset
                {
                    return Swag.U64.Max
                }

                offset += step

            default:
                return Swag.U64.Max
            }

            at = base.a
        }

        return Swag.U64.Max
    }

    // A replacement or a body supplied later can use the argument differently.
    mtd const knowsParam(target, param: u32)->bool
    {
        let code = ref .program.module.functions[target]
        return not code.isReplaced and
               not code.code.isEmpty() and
               param < code.paramCount and
               not .missing.contains(target) and
               not .program.latest.contains(target) and
               not .program.keptParams.contains((cast(u64, target) << 32) | param)
    }

    // A parameter showing the slot can read it or write directly into another field.
    // Forwarding is limited to four levels and shares the instruction budget of the caller.
    mtd const keepsField(target, param: u32, offset, bytes, first, end: u64, left: *u64, depth = 0_u32)->bool
    {
        let code = ref .program.module.functions[target]
        let from = ref .sources[target]
        if not .knowsParam(target, param) or
           offset >= bytes or
           from.paramOf(param) != param or
           code.code.count > deref left
        {
            return false
        }

        deref left -= code.code.count
        for ref inst, at in code.code
        {
            if inst.dst == param and inst.op != .Branch
            {
                return false
            }

            switch inst.op
            {
            case .Load:
                continue

            case .Call where inst.a == .guard or inst.a == .range:
                continue

            // The input addresses of a memory vector operation are only read.
            case .Vector where from.paramOf(inst.a) != param:
                continue

            // Forward a whole private slot only to readers. Members may be at
            // different offsets in the next call, so any write there must fail.
            case .Call where first == 0 and end == bytes:
                for k in cast(u32, inst.imm) where from.paramOf(code.arguments[inst.b + k]) == param
                {
                    if inst.a == .enter
                    {
                        // A nested borrow records the address only for the duration of this call.
                        if not .shortBorrow(code, at, k)
                        {
                            return false
                        }
                    }
                    else if depth >= 4 or not .keepsField(inst.a, k, 0, bytes, 0, bytes, left, depth + 1)
                    {
                        return false
                    }
                }

                continue

            case .MemCopy where from.paramOf(inst.a) != param:
                continue

            case .Copy, .Add where from.paramOf(inst.dst) == param:
                continue

            // The immediate is a displacement for a store, but the
            // number of bytes for a fixed copy or clear.
            case .Store, .MemZero, .MemCopy where inst.a == param and (inst.op != .Store or from.paramOf(inst.b) != param):
                let distance = inst.op == .Store ? inst.imm : 0_u64
                if distance > bytes - offset
                {
                    return false
                }

                let start = offset + distance
                let size  = sizeOfWrite(inst)
                if size > bytes - start or start < end and first < start + size
                {
                    return false
                }

                continue

            default:
                break
            }

            visitReads(code, inst)
            {
                if from.paramOf(deref operand) == param
                {
                    return false
                }
            }
        }

        return true
    }

    // A caller can pass a private slot for the result of a constructor when
    // the constructor only writes into it and never exports its address.
    mtd const fillsResult(target: u32, left: *u64)->bool
    {
        let code = ref .program.module.functions[target]
        let from = ref .sources[target]
        if not .knowsParam(target, 0) or from.paramOf(0) != 0 or code.code.count > deref left
        {
            return false
        }

        deref left -= code.code.count
        for ref inst in code.code
        {
            switch inst.op
            {
            case .MemCopy, .MemZero, .Load: continue
            case .Store where from.paramOf(inst.b) != 0:        continue
            case .Copy, .Add where from.paramOf(inst.dst) == 0: continue
            default: break
            }

            visitReads(code, inst)
            {
                if from.paramOf(deref operand) == 0
                {
                    return false
                }
            }
        }

        return true
    }

    // Setting up a later argument may start another borrow. The only other calls accepted
    // around the one under review are the ones that give those values back.
    mtd const holdsAcross(code: *const IrFunction, at, next: u64)->bool
    {
        for i in at + 1 until next
        {
            let inst = code.code[i]
            switch inst.op
            {
            case .Const, .SlotAddress, .GlobalAddress, .Copy, .Load, .Add: continue
            case .Call where inst.a == .enter: continue
            default: return false
            }
        }

        let record = code.arguments[code.code[at].b]

        // A failing call tests the error slot before it drops the records on either edge.
        if next + 4 < code.code.count
        {
            let load   = code.code[next + 1]
            let zero   = code.code[next + 2]
            let test   = code.code[next + 3]
            let branch = code.code[next + 4]
            if load.dst != record and
               zero.dst != record and
               test.dst != record and
               load.op == .Load and
               zero.op == .Const and
               zero.imm == 0 and
               test.op == .Ne and
               test.a == load.dst and
               test.b == zero.dst and
               branch.op == .Branch and
               branch.dst == test.dst
            {
                for block in [branch.a, branch.b]
                {
                    let drop = code.code[code.blocks[block].first]
                    if drop.op != .Call or drop.a != .leave or code.arguments[drop.b] != record
                    {
                        return false
                    }
                }

                return true
            }
        }

        for i in next + 1 until code.code.count
        {
            let inst = code.code[i]
            if inst.op != .Call or inst.a != .leave
            {
                return false
            }

            if code.arguments[inst.b] == record
            {
                return true
            }
        }

        return false
    }

    // A record local to the next call cannot publish the address to another caller.
    mtd const shortBorrow(code: *const IrFunction, at: u64, argument: u32)->bool
    {
        if argument != 1
        {
            return false
        }

        // Other arguments can be prepared after this one. Stop at
        // the first ordinary call and check the whole interval.
        const MaxSetup = 16_u64
        let end = Swag.min(code.code.count, at + 1 + MaxSetup)
        for i in at + 1 until end
        {
            let inst = code.code[i]
            if inst.op == .Call and inst.a != .enter
            {
                return .holdsAcross(code, at, i)
            }
        }

        return false
    }

    // A verified result writer can initialize the slot before the call. Once the unnecessary
    // borrows are gone, also recognize slots that never leave the frame.
    mtd const keepsSlot(code: *IrFunction, origins: *const AddressRoots, slot: u32, left: *u64, at: u64 = Swag.U64.Max, next: u64 = Swag.U64.Max)->bool
    {
        let bytes = cast(u64, code.slots[slot].size)
        for ref inst, i in code.code
        {
            switch inst.op
            {
            case .SlotAddress where inst.a == slot and origins.slotOf(inst.dst) != slot:
                return false

            case .Call where i == next or inst.a == .guard or inst.a == .range or i >= at and i < next and inst.a == .enter:
                continue

            case .Call where inst.imm != 0 and
                             .program.module.functions[inst.a].hasNewResult and
                             origins.slotOf(code.arguments[inst.b]) == slot:
                for k in 1 until cast(u32, inst.imm) where origins.slotOf(code.arguments[inst.b + k]) == slot
                {
                    return false
                }

                if not .fillsResult(inst.a, left)
                {
                    return false
                }

                continue

            // Other calls cannot publish the slot. A live record still
            // prevents freeSlots from dropping the guards on the caller's writes.
            case .Call:
                for k in cast(u32, inst.imm) where origins.slotOf(code.arguments[inst.b + k]) == slot
                {
                    if inst.a == .enter
                    {
                        if next == Swag.U64.Max or not .shortBorrow(code, i, k)
                        {
                            return false
                        }
                    }
                    else if inst.a == .leave
                    {
                        return false
                    }
                    else if not .keepsField(inst.a, k, 0, bytes, 0, bytes, left)
                    {
                        // This call is outside the reviewed interval, or freeSlots
                        // verifies that no borrow of the slot remains. Check
                        // direct writes against the slot with no protected bytes.
                        // Only the last possible start has to fit in this case.
                        let offset = .fieldOffset(code, code.arguments[inst.b + k], slot, left, maximum: true)
                        if not .keepsField(inst.a, k, offset, bytes, 0, 0, left)
                        {
                            return false
                        }
                    }
                }

                continue

            case .Load, .MemCopy, .MemZero:
                continue

            case .Store where origins.slotOf(inst.b) != slot:
                continue

            case .Copy, .Add where origins.slotOf(inst.dst) == slot:
                continue

            default:
                break
            }

            visitReads(code, inst)
            {
                if origins.slotOf(deref operand) == slot
                {
                    return false
                }
            }
        }

        return true
    }

    // A leaf whose only calls guard direct stores through one parameter.
    // In particular it cannot open a borrow through a different argument.
    mtd const writerParam(code: *const IrFunction)->u32
    {
        var param = NoValue
        for ref inst, i in code.code
        {
            switch inst.op
            {
            case .CallHost, .CallIndirect:
                return NoValue

            case .Call:
                if inst.a != .guard or inst.imm != 3 or i < 2 or i + 1 == code.code.count
                {
                    return NoValue
                }

                let store = code.code[i + 1]
                if (store.op != .Store and store.op != .MemZero and store.op != .MemCopy) or
                   store.a >= code.paramCount or
                   param != NoValue and
                   param != store.a
                {
                    return NoValue
                }

                // Match the exact address and size emitted by guardWrites.
                let size = code.code[i - 2]
                if size.op != .Const or
                   size.imm != sizeOfWrite(store) or
                   size.dst != code.arguments[inst.b + 1]
                {
                    return NoValue
                }

                let address = code.arguments[inst.b]
                if store.op == .Store and store.imm != 0
                {
                    if i < 4
                    {
                        return NoValue
                    }

                    let distance = code.code[i - 4]
                    let add      = code.code[i - 3]
                    if distance.op != .Const or
                       distance.imm != store.imm or
                       add.op != .Add or
                       add.a != store.a or
                       add.b != distance.dst or
                       add.dst != address
                    {
                        return NoValue
                    }
                }
                else if address != store.a
                {
                    return NoValue
                }

                param = store.a

            default:
                break
            }
        }

        return param
    }

    // Keep one proof per call site. Only the native program can decide
    // whether these are all the calls after it adds its entry points.
    mtd findWriters(writers: *Array!{PrivateWriter})
    {
        const MaxLeaf = 64
        var params: Array!{u32}
        params.reserve(.program.module.functions.count)
        for ref code in .program.module.functions
        {
            params.add(code.paramCount != 0 and code.code.count <= MaxLeaf ? .writerParam(code) : NoValue)
        }

        for ref code, caller in .program.module.functions
        {
            var left    = LocationBudget
            let origins = ref .sources[caller]
            for ref call, at in code.code where call.op == .Call and params[call.a] < call.imm
            {
                if left < code.code.count
                {
                    break
                }

                let param = params[call.a]
                let value = code.arguments[call.b + param]
                let slot  = origins.slotOf(value)
                if slot == NoValue
                {
                    continue
                }

                .indexCaller(code, cast(u32, caller))
                left -= code.code.count
                let offset = .fieldOffset(code, value, slot, ref left, maximum: true)
                let bytes  = cast(u64, code.slots[slot].size)
                if .keepsField(call.a, param, offset, bytes, 0, 0, ref left) and .keepsSlot(code, origins, slot, ref left)
                {
                    writers.add({caller: cast(u32, caller), at: cast(u32, at), target: call.a, guard: .guard})
                }
            }
        }
    }

    // A guard installed before the calls were known may now protect a private stack variable.
    mtd const freeSlots(code: *IrFunction, origins: *const AddressRoots)
    {
        var left = LocationBudget
        var privateSlots: Array!{bool}
        for ref inst in code.code where inst.op == .Call and (inst.a == .guard or inst.a == .range)
        {
            if left < code.code.count
            {
                return
            }

            let address = code.arguments[inst.b]
            let slot    = origins.slotOf(address)
            if slot == NoValue
            {
                continue
            }

            let bytes  = cast(u64, code.slots[slot].size)
            let offset = .fieldOffset(code, address, slot, ref left, maximum: true)
            let size   = .definition(code, code.arguments[inst.b + 1], ref left)
            if offset >= bytes or size.op != .Const or size.imm > bytes - offset
            {
                continue
            }

            if privateSlots.isEmpty()
            {
                privateSlots.resize(code.slots.count)
            }

            if not privateSlots[slot]
            {
                if left < code.code.count
                {
                    return
                }

                left -= code.code.count
                if not .keepsSlot(code, origins, slot, ref left)
                {
                    continue
                }

                privateSlots[slot] = true
            }

            deref inst = IrInst{op: .Nop, dst: NoValue, a: NoValue, b: NoValue, position: inst.position}
        }
    }

    // The function can write before its last read if it writes elsewhere.
    mtd isSeparate(code: *IrFunction, caller: u32, at, next: u64, place: u32, left: *u64)->bool
    {
        let open    = code.code[at]
        let call    = code.code[next]
        let address = code.arguments[open.b + 1]
        let size    = code.arguments[open.b + 2]
        let origins = ref .sources[caller]
        let slot    = origins.slotOf(address)
        let callee  = ref .program.module.functions[call.a]
        let cost    = code.code.count + callee.code.count
        if .program.machine.isDevice or
           not .knowsParam(call.a, place) or
           cost > deref left
        {
            return false
        }

        deref left -= cost
        if not .holdsAcross(code, at, next)
        {
            return false
        }

        .indexCaller(code, caller)

        // openBorrow copies the address into a fresh register.
        let copy  = .definition(code, address, left)
        let count = .definition(code, size, left)
        if copy.op != .Copy or count.op != .Const
        {
            return false
        }

        if slot == NoValue
        {
            return .apart(caller, call.a, copy.a, count.imm, left)
        }

        let bytes  = cast(u64, code.slots[slot].size)
        let offset = .fieldOffset(code, copy.a, slot, left)
        let fixed  = offset != Swag.U64.Max
        let last   = fixed ? offset : .fieldOffset(code, copy.a, slot, left, maximum: true)
        if code.arguments[call.b + place] != address or last >= bytes or count.imm > bytes - last
        {
            return false
        }

        if not .keepsSlot(code, origins, slot, left, at, next)
        {
            return false
        }

        // A second argument can expose another part of the same slot. For a
        // variable index, protect the whole slot so each such argument must
        // be read-only even when the elements coincide.
        let first = fixed ? offset : 0_u64
        let end   = fixed ? offset + count.imm : bytes
        for i in cast(u32, call.imm)
        {
            let argument = code.arguments[call.b + i]
            if origins.slotOf(argument) == slot
            {
                let start = i == place ? last : .fieldOffset(code, argument, slot, left)
                if not .keepsField(call.a, i, start, bytes, first, end, left)
                {
                    return false
                }
            }
        }

        return true
    }

    // Returns the number of bytes that a call holds, or the largest number when it is not a constant.
    mtd heldSize(code: *const IrFunction, caller, size: u32)->u64
    {
        .indexCaller(code, caller)
        var left  = Swag.U64.Max
        let bytes = .definition(code, size, ref left)
        return bytes.op == .Const ? bytes.imm : Swag.U64.Max
    }

    // Returns how many bytes of the stack variable `slot` follow an address in it, wherever a checked index leads. It is zero
    // when the address can be outside.
    mtd roomIn(code: *const IrFunction, caller, address, slot: u32)->u64
    {
        .indexCaller(code, caller)
        var left   = Swag.U64.Max
        let offset = .fieldOffset(code, address, slot, ref left, maximum: true)
        let size   = cast(u64, code.slots[slot].size)
        return offset < size ? size - offset : 0
    }

    // Forgets that a call protects `value`: something can still write there once the call has read it.
    mtd forgetLoan(caller, value: u32)
    {
        if .relays
        {
            discard .lent.remove((cast(u64, caller) << 32) | value)
        }
    }

    // Notes the borrows left in a function that hold a part of one of its parameters.
    mtd findRelays(code: *const IrFunction, caller: u32)
    {
        let relays = .relays
        if not relays
        {
            return
        }

        let roots = ref .sources[caller]
        for ref inst, i in code.code where inst.op == .Call and inst.a == .enter
        {
            let param = roots.paramOf(code.arguments[inst.b + 1])
            if param == NoValue
            {
                continue
            }

            .indexCaller(code, caller)
            let bytes = .lent.tryFind((cast(u64, caller) << 32) | code.arguments[inst.b + 1])
            let start = .paramOffset(code, code.arguments[inst.b + 1], param)
            if not bytes or bytes.value == 0 or start > Swag.U64.Max - bytes.value
            {
                continue
            }

            let record = roots.slotOf(code.arguments[inst.b])
            var relay  = ParamRelay{function: caller, at: cast(u32, i), param: param, firstEnd: cast(u32, relays.ends.count), bytes: start + bytes.value}
            for ref last, at in code.code where last.op == .Call and last.a == .leave and roots.slotOf(code.arguments[last.b]) == record
            {
                relays.ends.add(cast(u32, at))
            }

            relay.endCount = cast(u32, relays.ends.count) - relay.firstEnd
            relays.relays.add(relay)
        }
    }

    // Returns the constant distance from the parameter `param` to an address in it, or the largest number.
    mtd const paramOffset(code: *const IrFunction, value, param: u32)->u64
    {
        const MaxSteps = 8
        var at     = value
        var offset = 0_u64
        var left   = Swag.U64.Max
        for _ in MaxSteps
        {
            if at == param
            {
                return .sites[param] == NoValue ? offset : Swag.U64.Max
            }

            let base = .definition(code, at, ref left)
            let step = base.op == .Add ? .definition(code, base.b, ref left) : IrInst{op: .Const}
            if base.op != .Copy and base.op != .Add or step.op != .Const or step.imm > Swag.U32.Max
            {
                break
            }

            offset += step.imm
            at     = base.a
        }

        return Swag.U64.Max
    }

    // Finds the calls that protect the parameters of `relays`: those that hold the value, and those that give a stack
    // variable which nothing can write meanwhile.
    mtd findLoans()
    {
        let relays = .relays
        if not relays
        {
            return
        }

        var isRelayed: Array!{bool}
        isRelayed.resize(.uses.paramCount())
        for ref it in relays.relays
        {
            isRelayed[.uses.indexOf(it.function, it.param)] = true
        }

        for ref code, caller in .program.module.functions
        {
            let roots    = ref .sources[caller]
            var hasSlots = false
            for ref inst, at in code.code where inst.op == .Call and not .isCheck(inst)
            {
                for param in cast(u32, inst.imm) where isRelayed[.uses.indexOf(inst.a, param)]
                {
                    let value = code.arguments[inst.b + param]
                    let known = .lent.tryFind((cast(u64, caller) << 32) | value)
                    var bytes = known ? known.value : 0_u64
                    let slot  = roots.slotOf(value)
                    if bytes == 0 and slot != NoValue
                    {
                        if not hasSlots
                        {
                            hasSlots = true
                            .uses.readSlots(code, roots)
                        }

                        bytes = .uses.slotEscapes[slot] or .uses.writesSlot(code, roots, inst, slot) ? 0_u64 : .roomIn(code, cast(u32, caller), value, slot)
                    }

                    if bytes != 0
                    {
                        relays.loans.add({cast(u32, caller), cast(u32, at), inst.a, param, bytes})
                    }
                }
            }
        }
    }

    // Takes away what a function asks of the runtime for the values that nothing can write meanwhile.
    mtd review(code: *IrFunction, caller: u32)
    {
        let roots    = ref .sources[caller]
        var free: Array!{u32}
        var left     = LocationBudget
        var hasRange = false
        var hasSlots = false     // `uses` knows the stack variables of this function
        for i in code.code.count where code.code[i].op == .Call
        {
            let opening = code.code[i]
            if opening.a != .enter
            {
                hasRange = hasRange or opening.a == .range
                continue
            }

            let address = code.arguments[opening.b + 1]
            let record  = roots.slotOf(code.arguments[opening.b])
            let held    = roots.slotOf(address)
            if .relays
            {
                let size = .heldSize(code, caller, code.arguments[opening.b + 2])
                .lent.add((cast(u64, caller) << 32) | address, size == Swag.U64.Max ? 0 : size)
            }

            if held != NoValue and not hasSlots
            {
                hasSlots = true
                .uses.readSlots(code, roots)
            }

            if .isQuiet(code, roots, i + 1, record) or
               held != NoValue and
               not .uses.slotEscapes[held] and
               .roomIn(code, caller, address, held) >= .heldSize(code, caller, code.arguments[opening.b + 2]) and
               .isUntouched(code, roots, i + 1, record, held)
            {
                free.add(record)
                code.code[i] = IrInst{op: .Nop, dst: NoValue, a: NoValue, b: NoValue, position: opening.position}
                continue
            }

            // The words of a string, a slice, an `any` or an interface travel instead of its address.
            var word   = address
            var isPair = false
            var place  = NoValue
            var j      = i + 1
            while j < code.code.count
            {
                let inst = code.code[j]
                if inst.op == .Load and inst.a == address and inst.imm == 0 and inst.type == .I64
                {
                    word   = inst.dst
                    isPair = true
                }

                if inst.op == .Call or inst.op == .CallIndirect
                {
                    for k in cast(u32, inst.imm) where code.arguments[inst.b + k] == word
                    {
                        place = k
                        break
                    }
                }

                if place != NoValue or .writesOutside(code, roots, inst)
                {
                    break
                }

                j += 1
            }

            // What is run meanwhile writes nothing: the function called is the only one that can.
            if place == NoValue or code.code[j].op != .Call
            {
                continue
            }

            let target  = code.code[j].a
            let isFree  = not .writes[target]
            let isEarly = not isFree and
                          .readsEarly(target, place) and
                          (not isPair or .readsEarly(target, place + 1))
            if isFree or isEarly or .isSeparate(code, caller, i, j, place, ref left)
            {
                if isEarly
                {
                    .forgetLoan(caller, address)
                }

                free.add(record)
                code.code[i] = IrInst{op: .Nop, dst: NoValue, a: NoValue, b: NoValue, position: opening.position}
            }
        }

        for ref inst in code.code where not free.isEmpty() and inst.op == .Call and inst.a == .leave
        {
            if free.contains(roots.slotOf(code.arguments[inst.b]))
            {
                deref inst = IrInst{op: .Nop, dst: NoValue, a: NoValue, b: NoValue, position: inst.position}
            }
        }

        .findRelays(code, caller)
        if (hasRange or not free.isEmpty()) and not .program.machine.isDevice
        {
            .indexCaller(code, caller)
            .freeSlots(code, roots)
        }
    }
}

// A call that writes only to a private argument, pending the final caller check.
struct PrivateWriter
{
    caller, at, target, guard: u32
}

// Holds what lets a program leave out the borrow of a parameter that a function gives to another one, because each call of
// the function already protects it.
//
// A call that holds a value holds it until the function returns, and so during all the calls that the function makes. A
// write in the value then stops the program at the same instruction with the borrow of the first call alone. When nothing
// at all can write in the value during the first call, no borrow has anything to find.
//
// Only the native program knows all the calls of a function, once it has its entry points. See [[Compiler.dropRelays]].
struct BorrowRelays
{
    loans:  Array!{ParamLoan}
    relays: Array!{ParamRelay}
    ends:   Array!{u32}       // Calls that give back the values of `relays`
    enter:  u32 = NoValue     // The function that tells the runtime that a call holds a value
    leave:  u32 = NoValue     // The one that gives it back
}

// A call whose argument `param` is protected until it returns.
struct ParamLoan
{
    caller, at, target, param: u32
    bytes: u64     // Those that are protected, from the argument on
}

// A call that holds a part of the parameter `param` of its function, up to its byte `bytes`.
struct ParamRelay
{
    function, at, param, firstEnd, endCount: u32
    bytes: u64
}

// Forgets the values that a call holds while nothing can write them, once all the functions are known.
//
// `writers` and `relays` receive the checks that depend on all the calls of a function.
func settleBorrows(program: *Program, writers: maybe *Array!{PrivateWriter} = null, relays: maybe *BorrowRelays = null)
{
    if not program.holdsValues
    {
        return
    }

    var judge = BorrowReview{program: program}
    judge.enter = borrowFunction(program, "__openBorrow")
    judge.guard = borrowFunction(program, "__guardWrite")
    judge.range = writeGuards(program)[1]
    judge.leave = hookTarget(program, libraryType(program, "__BorrowRecord"), .Drop)
    for index in program.later.items where program.function(index).bodyState == .Waiting
    {
        discard judge.missing.add(program.function(index).target)
    }

    for ref end in program.ends where end.waiting != 0
    {
        discard judge.missing.add(program.function(end.function).target)
    }

    if relays and program.isFile and not program.hasRuntime and not program.machine.isDevice
    {
        relays.enter = judge.enter
        relays.leave = judge.leave
        judge.relays = relays
    }

    judge.findWrites()
    for ref code, i in program.module.functions
    {
        judge.review(code, cast(u32, i))
    }

    judge.findLoans()
    if writers and
       program.isFile and
       not program.isLoaded and
       not program.meetsOthers and
       not program.hasRuntime and
       not program.machine.isDevice
    {
        judge.findWriters(writers)
    }
}
