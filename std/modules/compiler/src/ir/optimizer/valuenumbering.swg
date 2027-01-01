#global internal

using Core

// Gives a number to each distinct result, and rewrites the function with fewer computations.
//
// One walk of the dominator tree does it all: constants are folded, operations simplified, copies
// forwarded, repeated computations and loads replaced by the value that already holds their result,
// and branches with a known condition turned into jumps. Two reads get the same number only when
// they are equal on every path, so a variable takes a new number at each of its merges.
//
// The instructions that became useless stay, for [[Compiler.DeadCodeEliminator]] to remove.
struct ValueNumbering
{
    isForDevice: bool     // A choice between two truth values is one: a device keeps each of them in a mask

    private
    {
        learnsGuardedMasks: bool

        function:    maybe *IrFunction
        module:      maybe *const IrModule
        addresses:   maybe *const ConstantAddresses     // Those that its constants hold
        signatures:  maybe *const Signatures
        places:      [..] const KeptPlace = []     // Where the variables of the module are
        definitions: maybe *const Definitions
        variables:   [..] const bool      = []     // Tells which values are written more than once, as [[Compiler.Definitions]]
        placer:      MergePlacer
        walk:        TreeWalk

        facts:       Array!{Fact}     // What is known of each number
        current:     Array!{u32}      // Number each value holds at this point
        buckets:     Array!{u32}      // Table of the expressions available at this point
        undo:        Array!{Undo}
        firstOwn:    u32     // From this number on, nothing reads a number once the walk leaves the block
        memory:      u32     // Number that stands for the content of the memory, but for the slots of `own`
        ownMemory:   u32     // The same for these slots, that only the function can reach
        own:         PrivateSlots
        callees:     CalleeUses
        context:     u32     // Number that stands for the calls that can change the context of the thread
        recentLoads: [RecentLoadCount] u32     // Last loads and stores of the block, by number
        recentCount: u32
        zeros:       [ZeroCount] ZeroRange     // Memory of the block that was cleared and not written since
        zeroCount:   u32
        unread:      [RecentStoreCount] UnreadStore     // Stores of the block that nothing read yet
        unreadCount: u32

        code:     Array!{IrInst}     // New code, in the order of the walk
        blocks:   Array!{IrBlock}
        sorted:   Array!{IrInst}
        position: u32
    }
}

// Holds the types of the parameters of the functions, which another thread can be changing.
struct Signatures
{
    first: Array!{u32}
    types: Array!{IrType}
}

impl Signatures
{
    mtd start(module: *const IrModule)
        where ends .first
        where ends .types
    {
        .first.clear()
        .types.clear()
        for ref function in module.functions
        {
            .first.add(cast(u32, .types.count))
            .types.add(rangeOf(ref function.values, 0, function.paramCount))
        }

        .first.add(cast(u32, .types.count))
    }

    mtd const paramsOf(function: u32)->[..] const IrType => .types.toSlice()[.first[function] until .first[function + 1]]
}

// Describes one number: the operation that computes it, on other numbers.
private struct Fact
{
    imm:    u64
    a:      u32
    b:      u32
    op:     IrOp              // `Nop` when the operation says nothing, as for a parameter
    type:   IrType            // Type of the operation
    result: IrType            // Type of the number
    isBool: bool              // The number is 0 or 1
    known:  u8                // One plus the value that the branches taken so far imply, or zero
    guard:  u8                // The value of a loop entry test, recorded only for masks
    power:  u8                // Exponent when this subtraction computes a remainder modulo a power of two
    holder: u32 = NoValue     // Value that held the number first, which may have changed since
    spare:  u32 = NoValue     // Another one, that never changes
    next:   u32 = NoValue     // Next fact of the same bucket
    stored: u32 = NoValue     // Number of the content, for a load whose place was just written
    equal:  u32 = NoValue     // Constant that the branches taken so far imply
    root:   u32 = NoValue     // Slot that the number is an address in, or `ModuleRoot` plus the index of a variable of the module, when that is known
}

private enum UndoKind: u8
{
    Current     // `index` is a value
    Holder      // `index` is a number, as below
    Spare
    Known
    Guard
    Equal
    Bucket        // `index` is a bucket
    Memory        // The content of the memory
    OwnMemory     // The content of the slots that only the function can reach
    Context       // The context of the thread
}

private struct Undo
{
    kind:  UndoKind
    index: u32
    old:   u32
}

// Holds a store that nothing could read since: the next one at the same place makes it useless.
private struct UnreadStore
{
    at:     u32     // Its instruction in the new code
    base:   u32     // Number of the address, without `offset`
    offset: u64
    size:   u32
}

// Holds bytes that are known to be zeros.
private struct ZeroRange
{
    base:   u32     // Number of the address, without `offset`
    offset: u64
    size:   u64
}

private const ModuleRoot       = 0x8000_0000_u32
private const ZeroCount        = 8
private const RecentLoadCount  = 16
private const RecentStoreCount = 16

impl ValueNumbering
{
    // Rewrites `function`, a function of `module`. `graph` and `definitions` must be built.
    mtd run(module: *const IrModule, function: *IrFunction, graph: *FlowGraph, definitions: *const Definitions, signatures: *const Signatures, callees: CalleeUses = {}, addresses: maybe *const ConstantAddresses = null, places: [..] const KeptPlace = [], learnsGuardedMasks = false)
    {
        .learnsGuardedMasks = learnsGuardedMasks
        .callees     = callees
        .module      = module
        .addresses   = addresses
        .places      = places
        .signatures  = signatures
        .function    = function
        .variables   = definitions.isVariable.toSlice()
        .definitions = definitions
        .own.find(function, graph, definitions, ref .callees)
        .prepare(function, graph, definitions.hasVariables)
        var isSorted  = true
        var following = 0_u32
        .walk.start()
        while .walk.next(graph)
        {
            if .walk.leaves
            {
                .restore(.walk.mark)
                continue
            }

            .walk.mark = cast(u32, .undo.count)
            .enterBlock(graph, .walk.block)
            .visitBlock(.walk.block)
            isSorted  = isSorted and .walk.block == following
            following += 1
        }

        if isSorted and following == .blocks.count
        {
            function.exchangeBlocks(ref .code, ref .blocks)
            return
        }

        // The walk did not follow the order of the blocks.
        .sorted.clear()
        for ref block, i in .blocks
        {
            let first = cast(u32, .sorted.count)
            .sorted.add(.code[block.first until block.first + block.count])
            function.blocks[i] = IrBlock{first, block.count}
        }

        swap(ref function.code, ref .sorted)
    }
}

private impl ValueNumbering
{
    mtd prepare(function: *IrFunction, graph: *FlowGraph, hasVariables: bool)
    {
        // The content of the memory is a variable of its own, after the values, then the context of the thread, and
        // what the slots of `own` hold.
        let memoryVariable  = cast(u32, function.values.count)
        let contextVariable = memoryVariable + 1
        let ownVariable     = memoryVariable + 2
        graph.findFrontiers()
        let hasMerges = graph.hasMerges()
        .placer.start(function.blocks.count, hasMerges ? function.values.count + 3 : 0)
        for ref block, i in function.blocks where hasMerges
        {
            var changesMemory  = false
            var changesOwn     = false
            var changesContext = false
            for at in block.first until block.first + block.count
            {
                let inst   = ref function.code[at]
                let traits = traitsOf(inst.op)
                if hasVariables and traits & .Writes and inst.dst != NoValue and .variables[inst.dst]
                {
                    .placer.addDefinition(inst.dst, cast(u32, i))
                }

                if traits & .Effect
                {
                    changesMemory  = changesMemory or .changesMemory(inst)
                    changesOwn     = changesOwn or .changesOwn(inst)
                    changesContext = changesContext or .changesContext(inst)
                }
            }

            if changesMemory
            {
                .placer.addDefinition(memoryVariable, cast(u32, i))
            }

            if changesOwn
            {
                .placer.addDefinition(ownVariable, cast(u32, i))
            }

            if changesContext
            {
                .placer.addDefinition(contextVariable, cast(u32, i))
            }
        }

        .placer.place(graph, onlyLive: false)

        var bucketCount = 64_u64
        while bucketCount < function.code.count
        {
            bucketCount *= 2
        }

        reset(ref .buckets, bucketCount, NoValue)
        reset(ref .current, function.values.count, NoValue)
        reset(ref .blocks, function.blocks.count, IrBlock{0, 0})
        .facts.clear()
        .undo.clear()
        .code.clear()
        .memory    = .newNumber(.Void)
        .context   = .newNumber(.Void)
        .ownMemory = .newNumber(.Void)
        for i in function.paramCount
        {
            discard .numberOf(cast(u32, i))
        }
    }

    // Goes back to what was known at `mark`.
    mtd restore(mark: u32)
    {
        while .undo.count > mark
        {
            let it = .undo.popBack()
            switch it.kind
            {
            case .Current:   .current[it.index] = it.old
            case .Holder:    .facts[it.index].holder = it.old
            case .Spare:     .facts[it.index].spare = it.old
            case .Known:     .facts[it.index].known = cast(u8, it.old)
            case .Guard:     .facts[it.index].guard = cast(u8, it.old)
            case .Equal:     .facts[it.index].equal = it.old
            case .Bucket:    .buckets[it.index] = it.old
            case .Memory:    .memory = it.old
            case .OwnMemory: .ownMemory = it.old
            case .Context:   .context = it.old
            }
        }
    }

    // Adds a number about which nothing is known.
    mtd newNumber(result: IrType)->u32
    {
        deref append(ref .facts) = Fact{op: .Nop, type: .Void, result: result}
        return cast(u32, .facts.count - 1)
    }

    // Returns the number `value` holds.
    #[Swag.Inline]
    mtd numberOf(value: u32)->u32
    {
        let number = .current[value]
        return number != NoValue ? number : .numberOfUnknown(value)
    }

    mtd numberOfUnknown(value: u32)->u32
    {
        let number = .newNumber(.function!.values[value])
        .facts[number].holder = value
        .current[value]       = number

        // The value keeps the number when the walk leaves the block.
        .firstOwn = number + 1
        return number
    }

    #[Swag.Inline]
    mtd isVariable(value: u32)->bool => value < .variables.count and .variables[value]

    // Makes `value` hold `number` from now on.
    #[Swag.Inline]
    mtd setCurrent(value, number: u32)
    {
        // A value written once is only read below its definition, so nothing has to be restored.
        if .isVariable(value)
        {
            deref append(ref .undo) = Undo{.Current, value, .current[value]}
        }

        .current[value] = number
    }

    // Returns a value that holds `number` here, or `NoValue`.
    mtd holderOf(number: u32)->u32
    {
        let fact = ref .facts[number]
        if fact.holder != NoValue and .current[fact.holder] == number
        {
            return fact.holder
        }

        return fact.spare
    }

    // Records that `value`, which was just given `number`, can be read instead of computing it again.
    mtd offerHolder(number, value: u32)
    {
        let fact = ref .facts[number]
        if fact.holder == NoValue or .current[fact.holder] != number
        {
            if number < .firstOwn
            {
                deref append(ref .undo) = Undo{.Holder, number, fact.holder}
            }

            fact.holder = value
        }
        else if fact.spare == NoValue and .isVariable(fact.holder) and not .isVariable(value)
        {
            deref append(ref .undo) = Undo{.Spare, number, fact.spare}
            fact.spare = value
        }
    }

    // Returns the constant that `number` is known to be.
    #[Swag.Inline]
    mtd constantOf(number: u32)->Folded
    {
        let fact = ref .facts[number]
        if fact.op == .Const
        {
            return {true, fact.imm}
        }

        if fact.equal != NoValue
        {
            return {true, .facts[fact.equal].imm}
        }

        if fact.known != 0
        {
            return {true, fact.known - 1}
        }

        // A selection evaluated before the branch can still take on a known value below it.
        if .learnsGuardedMasks and fact.op == .Select and isInteger(fact.result)
        {
            let condition = ref .facts[cast(u32, fact.imm)]
            if condition.guard != 0
            {
                let yes = ref .facts[fact.a]
                let no  = ref .facts[fact.b]
                if yes.op == .Const and no.op == .Const and
                   (yes.imm == 0 and no.imm == maskOf(fact.result) or no.imm == 0 and yes.imm == maskOf(fact.result))
                {
                    return {true, condition.guard == 2 ? yes.imm : no.imm}
                }
            }
        }

        return {}
    }

    // Finds the number of an expression, whose operands are numbers, or creates it.
    mtd numberOfExpression(op: IrOp, type, result: IrType, a: u32, b: u32 = 0, imm: u64 = 0)->u32
    {
        var left  = a
        var right = b
        if traitsOf(op) & .Commutes and a > b
        {
            left  = b
            right = a
        }

        // This runs for every instruction of every pass, so it only spreads the bits that the bucket takes.
        var hash = cast(u64, op) | (cast(u64, type) << 8) | (cast(u64, left) << 32)
        hash = (hash ^ imm) * #wrap 0x9E37_79B9_7F4A_7C15
        hash = (hash ^ (hash >> 32) ^ right) * #wrap 0x9E37_79B9_7F4A_7C15
        let bucket = (hash >> 40) & (.buckets.count - 1)

        let head = .buckets[bucket]
        var at   = head
        while at != NoValue
        {
            let fact = ref .facts[at]
            if fact.op == op and
               fact.a == left and
               fact.b == right and
               fact.imm == imm and
               fact.type == type and
               fact.result == result
            {
                return at
            }

            at = fact.next
        }

        let number = cast(u32, .facts.count)
        deref append(ref .facts) = Fact{imm, left, right, op, type, result, isBool: .isBoolean(op, left, right, imm), next: head, root: .rootOf(op, left, right, imm)}
        deref append(ref .undo)  = Undo{.Bucket, cast(u32, bucket), head}
        .buckets[bucket]         = number
        return number
    }

    // Returns the variable that an expression is an address in, when that is known. See [[Compiler.PlaceFinder.placeOf]].
    mtd rootOf(op: IrOp, a, b: u32, imm: u64)->u32
    {
        switch op
        {
        case .SlotAddress:
            return a

        case .GlobalAddress:
            let place = a == WholeData or imm == 0 ? NoValue : KeptCode.findPlace(.places, imm)
            return place == NoValue ? NoValue : ModuleRoot + place

        case .Add:
            return .facts[a].root != NoValue ? .facts[a].root : .facts[b].root

        case .Sub:
            return .facts[a].root

        default:
            return NoValue
        }
    }

    // Tells whether only the function can reach what is at an address with number `base`.
    #[Swag.Inline]
    mtd isOwn(base: u32)->bool => .own.hasAny and .own.holds(.facts[base].root)

    mtd isBoolean(op: IrOp, a, b: u32, imm: u64)->bool
    {
        switch op
        {
        case .Const:    return imm <= 1
        case .And:      return .facts[a].isBool or .facts[b].isBool
        case .Or, .Xor: return .facts[a].isBool and .facts[b].isBool
        case .ExtendU:  return .facts[a].isBool
        default:        return traitsOf(op) & .Compares != .Zero
        }
    }

    mtd numberOfConstant(type: IrType, bits: u64)->u32 => .numberOfExpression(.Const, type, type, 0, 0, bits & maskOf(type))

    #[Swag.Inline]
    mtd emit(inst: IrInst) { addAt(ref .code, inst, .position) }

    // Returns a value that holds `number`, emitting it when it is a constant that nothing holds.
    mtd materialize(number: u32)->u32
    {
        let holder = .holderOf(number)
        if holder != NoValue
        {
            return holder
        }

        let fact = .facts[number]
        let type = fact.result
        Swag.assert(fact.op == .Const)
        let value = .function!.addValue(type)
        .current.add(number)
        .emit({op: .Const, type: type, dst: value, imm: fact.imm})
        .offerHolder(number, value)
        return value
    }

    // Emits an operation on values that hold the numbers `a` and `b`, and returns its number.
    mtd compute(op: IrOp, type: IrType, a, b: u32)->u32
    {
        let number = .numberOfExpression(op, type, type, a, b)
        if .holderOf(number) == NoValue
        {
            let left  = .materialize(a)
            let right = .materialize(b)
            let value = .function!.addValue(type)
            .current.add(number)
            .emit({op: op, type: type, dst: value, a: left, b: right})
            .offerHolder(number, value)
        }

        return number
    }

    mtd enterBlock(graph: *const FlowGraph, block: u32)
    {
        .recentCount = 0
        .zeroCount   = 0
        .unreadCount = 0
        .firstOwn    = cast(u32, .facts.count)
        var merge = .placer.head[block]
        while merge != NoValue
        {
            let variable = .placer.merges[merge].value
            if variable == .variables.count
            {
                .changeMemory()
            }
            else if variable == .variables.count + 2
            {
                .changeOwnMemory()
            }
            else if variable == .variables.count + 1
            {
                .changeContext()
            }
            else if .definitions!.isConstant[variable]
            {
                // The same constant comes from every way.
                let source = .function!.code[.definitions.at[variable]]
                .setCurrent(variable, .numberOfConstant(source.type, source.imm))
            }
            else
            {
                let number = .newNumber(.function!.values[variable])
                .setCurrent(variable, number)
                .facts[number].holder = variable
            }

            merge = .placer.merges[merge].next
        }

        // The only way to get here tells the condition of the branch it ends with.
        let predecessors = graph.predecessorsOf(block)
        if predecessors.count == 0
        {
            return
        }

        let entry = predecessors.count == 1 ? predecessors[0] : graph.dominator[block]
        let from  = .blocks[entry]
        let last  = .code[from.first + from.count - 1]
        if last.op != .Branch or last.a == last.b or (last.a != block and last.b != block)
        {
            return
        }

        if predecessors.count != 1
        {
            // A loop's other predecessors are back edges. Its only entry established the same
            // value of a condition that the loop does not write.
            if not .learnsGuardedMasks or .isVariable(last.dst)
            {
                return
            }

            for before in predecessors where before != entry and not graph.dominates(block, before)
            {
                return
            }

            let condition = .numberOf(last.dst)
            .undo.add(Undo{.Guard, condition, .facts[condition].guard})
            .facts[condition].guard = last.a == block ? 2 : 1
            return
        }

        .learn(.numberOf(last.dst), last.a == block, 0)
    }

    // Records what the value of a condition tells about the numbers it comes from.
    mtd learn(condition: u32, isTrue: bool, depth: u32)
    {
        const MaxDepth = 4_u32
        let fact = .facts[condition]
        if fact.op == .Const or fact.known != 0 or depth == MaxDepth
        {
            return
        }

        .undo.add(Undo{.Known, condition, fact.known})
        .facts[condition].known = isTrue ? 2 : 1
        switch fact.op
        {
        case .Eq, .Ne:

            // The operands of a commutative operation are sorted by number.
            let isLeft   = .facts[fact.a].op == .Const
            let constant = isLeft ? fact.a : fact.b
            let other    = isLeft ? fact.b : fact.a
            if .facts[constant].op != .Const or .facts[other].op == .Const
            {
                break
            }

            let isEqual = (fact.op == .Eq) == isTrue
            let bits    = .facts[constant].imm
            if .facts[other].isBool
            {
                if bits <= 1
                {
                    .learn(other, (bits == 1) == isEqual, depth + 1)
                }
            }
            else if isEqual and .facts[other].equal == NoValue
            {
                .undo.add(Undo{.Equal, other, NoValue})
                .facts[other].equal = constant
            }

        case .And, .Or:
            if (fact.op == .And) == isTrue and .facts[fact.a].isBool and .facts[fact.b].isBool
            {
                .learn(fact.a, isTrue, depth + 1)
                .learn(fact.b, isTrue, depth + 1)
            }

        default:
            break
        }
    }

    // Gives the memory a content about which nothing is known.
    mtd changeMemory()
    {
        deref append(ref .undo) = Undo{.Memory, 0, .memory}
        .memory = .newNumber(.Void)
    }

    mtd changeOwnMemory()
    {
        deref append(ref .undo) = Undo{.OwnMemory, 0, .ownMemory}
        .ownMemory = .newNumber(.Void)
    }

    // Forgets the context that a call gave.
    mtd changeContext()
    {
        deref append(ref .undo) = Undo{.Context, 0, .context}
        .context = .newNumber(.Void)
    }

    // Returns whether another search for the context of the thread could give another one after `inst`.
    mtd changesContext(inst: *const IrInst)->bool
    {
        return isCall(inst.op) and not .findsContext(inst) and not onlyChecks(inst)
    }

    mtd findsContext(inst: *const IrInst)->bool => inst.op == .Call and .module!.functions[inst.a].findsContext

    mtd visitBlock(index: u32)
    {
        let function = unwrap .function
        let first    = cast(u32, .code.count)
        let block    = function.blocks[index]
        for at in block.first until block.first + block.count
        {
            let inst = ref function.code[at]
            .position = inst.position
            .visit(inst)
        }

        .blocks[index] = IrBlock{first, cast(u32, .code.count) - first}
    }

    mtd visit(inst: *IrInst)
    {
        // Reads the first value that holds each operand.
        let function = unwrap .function
        visitReads(function, inst)
        {
            let number = .numberOf(deref operand)
            let holder = .holderOf(number)
            if holder != NoValue
            {
                deref operand = holder
            }
            else if .facts[number].op == .Const
            {
                // A merge gives its constant to a variable that one of the ways may not have written, and the
                // operands of a selection are read whatever its condition: the constant itself is always there.
                deref operand = .materialize(number)
            }
            else
            {
                .offerHolder(number, deref operand)
            }
        }

        switch inst.op
        {
        case .Nop:
            break

        case .Load:
            .visitLoad(inst)

        case .Store:
            .visitStore(inst)

        case .Branch:
            .visitBranch(inst)

        case .CallIndirect:
            .visitIndirectCall(inst)

        case .MemCopy, .MemZero:
            if inst.imm != 0 and not .own.isUseless(inst.a)
            {
                if inst.op == .MemCopy
                {
                    .keepUnread(.numberOf(inst.b))
                }

                .emit(deref inst)
                let address = .splitAddress(inst.a, 0)
                .forgetWritten(address, inst.imm)
                if inst.op == .MemZero
                {
                    .addZeros({address.base, address.offset, inst.imm})
                }
            }

        case .MemEqual:
            .visitMemEqual(inst)

        case .LoadThread:
            .emit(deref inst)
            .defineUnknown(inst.dst)

        case .Call, .CallHost:
            .visitCall(inst)

        case .AtomicLoad, .AtomicStore, .AtomicAdd, .AtomicAnd, .AtomicOr,
             .AtomicXor, .AtomicExchange, .AtomicCompare, .Vector:

            // Another thread can change the memory: what follows reads it again.
            .visitCall(inst)

        case .Device:

            // Other invocations can change the memory there too, unless it only follows a ray.
            if onlyFollowsRay(inst)
            {
                .emit(deref inst)
                if inst.dst != NoValue
                {
                    .defineUnknown(inst.dst)
                }
            }
            else
            {
                .visitCall(inst)
            }

        case .Return:

            // Nothing reads the slots of the function after it.
            for i in .unreadCount where .isOwn(.unread[i].base)
            {
                .code[.unread[i].at] = IrInst{op: .Nop, dst: NoValue}
            }

            .emit(deref inst)

        case .Jump, .Trap, .Prefetch, .Breakpoint:
            .emit(deref inst)

        default:
            .visitComputation(inst)
        }
    }

    // Compares one or two scalars when these hold the bytes.
    mtd visitMemEqual(inst: *IrInst)
    {
        let size = .constantOf(.numberOf(cast(u32, inst.imm)))
        if (size.isKnown and size.bits == 0) or .numberOf(inst.a) == .numberOf(inst.b)
        {
            .define(inst.dst, .numberOfConstant(.I8, 1))
            return
        }

        if size.isKnown and size.bits <= 16
        {
            const Types = [IrType.I8, .I16, .I32, .I64]
            let type  = Types[Swag.min(63 - Math.leadingZeros(size.bits), 3)]
            let left  = .loadPart(inst.a, type, 0)
            let right = .loadPart(inst.b, type, 0)
            var equal = IrInst{op: .Eq, type: type, dst: inst.dst, a: left, b: right}
            let rest  = size.bits - sizeOf(type)
            if rest != 0
            {
                // The second scalar can start inside the first one.
                let first  = .computed({op: .Xor, type: type, a: left, b: right})
                let second = .computed({op: .Xor, type: type, a: .loadPart(inst.a, type, rest), b: .loadPart(inst.b, type, rest)})
                equal.a = .computed({op: .Or, type: type, a: first, b: second})
                equal.b = .computed({op: .Const, type: type})
            }

            .visit(ref equal)
            return
        }

        // The processor compares a number of bytes that is known with fewer instructions.
        if size.isKnown
        {
            inst.imm = .constant(.I64, size.bits)
        }

        .keepUnread(.numberOf(inst.a))
        .keepUnread(.numberOf(inst.b))
        .emit(deref inst)
        .defineUnknown(inst.dst)
        .facts[.current[inst.dst]].isBool = true
    }

    mtd loadPart(address: u32, type: IrType, offset: u64)->u32
    {
        return .computed({op: .Load, type: type, a: address, imm: offset})
    }

    // Visits `inst`, which writes a new value, and returns this value.
    mtd computed(inst: IrInst)->u32
    {
        var added = inst
        added.dst = .function!.addValue(inst.type)
        .current.add(NoValue)
        .visit(ref added)
        return added.dst
    }

    // Forgets the content of the slots of `own`, of the others, or both.
    mtd forgetMemory(isOther = true, isOwn = true)
    {
        if isOther
        {
            .changeMemory()
        }

        if isOwn
        {
            .changeOwnMemory()
        }

        var kept = 0_u32
        for i in .recentCount
        {
            let load = .recentLoads[i]
            if not (.isOwn(.facts[load].a) ? isOwn : isOther)
            {
                .recentLoads[kept] = load
                kept += 1
            }
        }

        .recentCount = kept
    }

    // Forgets the stores that a read at an address with number `base`, of any size, can find.
    mtd keepUnread(base: u32)
    {
        let root = .facts[base].root
        var kept = 0_u32
        for i in .unreadCount
        {
            let store = .unread[i]
            let other = .facts[store.base].root
            if other != root and (.own.hasAny and (.own.holds(other) or .own.holds(root)))
            {
                .unread[kept] = store
                kept += 1
            }
        }

        .unreadCount = kept
    }

    // Tells whether `inst` can write to what other functions can reach.
    mtd changesMemory(inst: *const IrInst)->bool
    {
        let isKnown = inst.op == .Store or inst.op == .MemCopy or inst.op == .MemZero
        return inst.op >= .Store and
               inst.op <= .CallIndirect and
               traitsOf(inst.op) & .Effect and
               not onlyFollowsRay(inst) and
               not onlyChecks(inst) and
               not (isKnown and .own.hasAny and .own.of(inst.a) != NoValue)
    }

    // Tells whether `inst` can write to the slots that only the function can reach.
    mtd changesOwn(inst: *const IrInst)->bool
    {
        if not .own.hasAny
        {
            return false
        }

        switch inst.op
        {
        case .Store, .MemCopy, .MemZero:
            return .own.of(inst.a) != NoValue

        case .Call where not onlyChecks(inst):
            for value, i in .function!.argumentsOf(inst) where .own.holds(.rootOfValue(value)) and .callees.ofArgument(inst, i).isWritten
            {
                return true
            }

            return false

        default:
            return false
        }
    }

    // Tells whether a call can write to `slot`, that only the function can reach.
    mtd writesSlot(inst: *const IrInst, slot: u32)->bool
    {
        if inst.op != .Call
        {
            return false
        }

        for value, i in .function!.argumentsOf(inst) where .rootOfValue(value) == slot and .callees.ofArgument(inst, i).isWritten
        {
            return true
        }

        return false
    }

    // Returns the slot that `value` is an address in. A value of the new code only has its number.
    mtd rootOfValue(value: u32)->u32
    {
        if value < .own.roots.count
        {
            return .own.roots[value]
        }

        return .facts[.numberOf(value)].root
    }

    // Forgets the stores that a call can read.
    mtd keepUnreadByCall(inst: *const IrInst)
    {
        var kept = 0_u32
        for i in .unreadCount
        {
            let store = .unread[i]
            let root  = .facts[store.base].root
            if not .own.hasAny or not .own.holds(root)
            {
                continue
            }

            var isRead: bool
            if inst.op == .Call
            {
                for value, k in .function!.argumentsOf(inst) where .facts[.numberOf(value)].root == root
                {
                    isRead = isRead or .callees.ofArgument(inst, k).isRead
                }
            }

            if not isRead
            {
                .unread[kept] = store
                kept += 1
            }
        }

        .unreadCount = kept
    }

    mtd visitCall(inst: *IrInst)
    {
        // It only writes what the program does not read.
        if .findsContext(inst) and inst.dst != NoValue
        {
            let number = .numberOfExpression(.Call, inst.type, inst.type, inst.a, .context)
            if .holderOf(number) == NoValue
            {
                .emit(deref inst)
                .unreadCount = 0
                .setCurrent(inst.dst, number)
                .offerHolder(number, inst.dst)
            }
            else
            {
                .define(inst.dst, number)
            }

            return
        }

        if onlyChecks(inst)
        {
            // The stores before it can be seen when it stops the program.
            .unreadCount = 0
            .emit(deref inst)
            .defineUnknown(inst.dst)
            return
        }

        if isCall(inst.op)
        {
            .changeContext()
        }

        .keepUnreadByCall(inst)
        let isOwn = .changesOwn(inst)
        let loads = .recentLoads
        let count = .recentCount
        .emit(deref inst)
        .forgetMemory(isOwn: isOwn)
        var zeroCount = 0_u32
        for i in .zeroCount
        {
            let range = .zeros[i]
            if .isOwn(range.base) and not .writesSlot(inst, .facts[range.base].root)
            {
                .zeros[zeroCount] = range
                zeroCount         += 1
            }
        }

        .zeroCount = zeroCount
        for i in count where isOwn
        {
            // The other slots keep their content.
            let load = .facts[loads[i]]
            if .isOwn(load.a) and not .writesSlot(inst, .facts[load.a].root)
            {
                .keepContent(loads[i])
            }
        }

        if inst.dst != NoValue
        {
            .defineUnknown(inst.dst)
        }
    }

    // A call whose address is the one of a known function calls it directly.
    mtd visitIndirectCall(inst: *IrInst)
    {
        let address   = .facts[.numberOf(inst.a)]
        let module    = unwrap .module
        let arguments = .function!.argumentsOf(inst)
        if address.op == .FuncAddress
        {
            // It can be called with more than it takes, whether it needs an error or not.
            let callee = ref module.functions[address.a]
            let params = .signatures!.paramsOf(address.a)
            let extra  = arguments.count > params.count ? arguments.count - params.count : 0
            if .matches(inst, arguments[0 until arguments.count - extra], callee.returnType, params)
            {
                inst.op  = .Call
                inst.a   = address.a
                inst.imm = params.count
            }
        }
        else if address.op == .HostAddress
        {
            let callee = ref module.hosts[address.a]
            if .matches(inst, arguments, callee.returnType, callee.params.toSlice())
            {
                inst.op = .CallHost
                inst.a  = address.a
            }
        }

        .visitCall(inst)
    }

    mtd matches(inst: *const IrInst, arguments: [..] const u32, returnType: IrType, params: [..] const IrType)->bool
    {
        if inst.type != returnType or arguments.count != params.count
        {
            return false
        }

        for value, i in arguments where .function!.values[value] != params[i]
        {
            return false
        }

        return true
    }

    mtd visitBranch(inst: *IrInst)
    {
        let condition = .constantOf(.numberOf(inst.dst))
        if condition.isKnown
        {
            .emit({op: .Jump, dst: NoValue, a: condition.bits != 0 ? inst.a : inst.b})
        }
        else
        {
            .emit(deref inst)
        }
    }

    // Makes `value` hold a new number, that it holds alone.
    mtd defineUnknown(value: u32)
    {
        let number = .newNumber(.function!.values[value])
        .setCurrent(value, number)
        .facts[number].holder = value
    }

    // Makes `value` hold `number`, which another value may already hold.
    mtd define(value, number: u32)
    {
        // Every read of a variable that only a merge gives this constant to reads the constant instead.
        if .current[value] == number and .isVariable(value)
        {
            return
        }

        let holder = .materialize(number)
        .setCurrent(value, number)

        // Every read of a value written once can read the other one, if that one never changes.
        if .isVariable(value) or .isVariable(holder)
        {
            .emit({op: .Copy, type: .function!.values[value], dst: value, a: holder})
            .offerHolder(number, value)
        }
    }

    mtd visitComputation(inst: *IrInst)
    {
        let number = .simplify(inst)
        if number != NoValue and .canMaterialize(number)
        {
            .define(inst.dst, number)
            return
        }

        let result = .function!.values[inst.dst]
        let found  = .expressionOf(inst, result)
        if inst.op == .Copy or .holderOf(found) != NoValue
        {
            .define(inst.dst, found)
            return
        }

        // A division can stop the program, and what it wrote before must be there.
        if traitsOf(inst.op) & .Divides
        {
            let divisor = .constantOf(.numberOf(inst.b))
            if not divisor.isKnown or divisor.bits == 0
            {
                .unreadCount = 0
            }
        }

        .emit(deref inst)
        .setCurrent(inst.dst, found)
        .offerHolder(found, inst.dst)
    }

    // Returns the number of what `inst` computes, whatever its type and operands.
    mtd expressionOf(inst: *IrInst, result: IrType)->u32
    {
        let traits = traitsOf(inst.op)
        switch inst.op
        {
        case .Const:
            return .numberOfConstant(inst.type, inst.imm)

        case .SlotAddress, .FuncAddress, .HostAddress, .GlobalAddress:
            let index = inst.op != .GlobalAddress ? inst.a : inst.a == WholeData ? WholeData : inst.detail
            let imm   = inst.op == .SlotAddress or inst.op == .GlobalAddress ? inst.imm : 0
            return .numberOfExpression(inst.op, .I64, .I64, index, 0, imm)

        case .Packed:
            let third = .numberOf(cast(u32, inst.imm))
            return .numberOfExpression(inst.op, inst.type, result, .numberOf(inst.a), .numberOf(inst.b), third | cast(u64, inst.detail) << 32)

        case .Each:
            let third = .numberOf(cast(u32, inst.imm))
            return .numberOfExpression(inst.op, inst.type, result, .numberOf(inst.a), .numberOf(inst.b), third | cast(u64, inst.detail) << 32)

        case .Extract, .Insert, .Shuffle, .ResourceAddress:
            let second = traits & .ReadsB ? .numberOf(inst.b) : 0_u32
            return .numberOfExpression(inst.op, inst.type, result, .numberOf(inst.a), second, inst.detail)

        case .Compute:

            // Its name tells how many arguments it has.
            const MaxNumber = 1_u32 << 28
            var given: [4] u32
            if inst.imm > given.count
            {
                return .newNumber(result)
            }

            for i in inst.imm
            {
                given[i] = .numberOf(.function!.arguments[inst.b + i])
            }

            // The last two share the constant with the name.
            if given[2] >= MaxNumber or given[3] >= MaxNumber
            {
                return .newNumber(result)
            }

            return .numberOfExpression(inst.op, inst.type, result, given[0], given[1], given[2] | cast(u64, given[3]) << 28 | cast(u64, inst.detail & 0xFF) << 56)

        case .DivU, .RemU:

            // What is known of the dividend holds where the source divides, and not for the same division elsewhere.
            return .numberOfExpression(inst.op, inst.type, result, .numberOf(inst.a), .numberOf(inst.b), inst.detail)

        case .Select, .MulAddF:
            return .numberOfExpression(inst.op, inst.type, result, .numberOf(inst.a), .numberOf(inst.b), .numberOf(cast(u32, inst.imm)))

        default:

            // A float that must be rounded is not the same as one that the backend can leave exact, nor an index the same
            // as a number that can be negative.
            let b    = traits & .ReadsB ? .numberOf(inst.b) : 0
            let form = isRounded(inst) ? RoundedFloat : inst.op == .ExtendS ? cast(u64, inst.detail) : 0
            return .numberOfExpression(inst.op, inst.type, result, .numberOf(inst.a), b, form)
        }
    }

    // Separates the address `value` in an address nothing was added to, and an offset.
    //
    // This address is the start of a variable when it is known, or the start of all the data.
    mtd splitAddress(value: u32, offset: u64)->struct {base: u32, offset: u64}
    {
        var number = .numberOf(value)
        var total  = offset
        for
        {
            let fact = .facts[number]
            if fact.op == .Add
            {
                // The operands of a commutative operation are sorted by number.
                let left  = .constantOf(fact.a)
                let right = .constantOf(fact.b)
                if not left.isKnown and not right.isKnown
                {
                    break
                }

                total  += #wrap left.isKnown ? left.bits : right.bits
                number = left.isKnown ? fact.b : fact.a
            }
            else if fact.op == .GlobalAddress and fact.root != NoValue
            {
                let start = .places[fact.root - ModuleRoot].offset
                total  += #wrap fact.imm - #wrap start
                number = fact.imm == start ? number : .numberOfExpression(fact.op, .I64, .I64, fact.a, 0, start)
                break
            }
            else if (fact.op == .SlotAddress or fact.op == .GlobalAddress) and fact.imm != 0
            {
                total  += #wrap fact.imm
                number = .numberOfExpression(fact.op, .I64, .I64, fact.a, 0, 0)
            }
            else
            {
                break
            }
        }

        return {number, total}
    }

    // Reads and writes at the address without its constant part, when a value holds it.
    mtd simplifyAddress(inst: *IrInst)
    {
        var number = .numberOf(inst.a)
        var offset = inst.imm
        for
        {
            let fact  = .facts[number]
            let left  = fact.op == .Add ? .constantOf(fact.a) : Folded{}
            let right = fact.op == .Add ? .constantOf(fact.b) : Folded{}
            if not left.isKnown and not right.isKnown
            {
                return
            }

            offset += #wrap left.isKnown ? left.bits : right.bits
            number = left.isKnown ? fact.b : fact.a

            let holder = .holderOf(number)
            if holder != NoValue
            {
                inst.a   = holder
                inst.imm = offset
            }
        }
    }

    // Returns the number of what a load of type `type` finds now.
    mtd numberInMemory(type: IrType, base: u32, offset: u64)->u32
    {
        return .numberOfExpression(.Load, type, type, base, .isOwn(base) ? .ownMemory : .memory, offset)
    }

    // Forgets what a write of `size` bytes at `address` can change. The places that it cannot touch keep their content.
    mtd forgetWritten(address: struct {base: u32, offset: u64}, size: u64)
    {
        let loads = .recentLoads
        let count = .recentCount
        let isOwn = .isOwn(address.base)
        .forgetMemory(isOther: not isOwn, isOwn: isOwn)
        for i in count
        {
            let load = .facts[loads[i]]
            if .isOwn(load.a) == isOwn and
               .areDisjoint(load.a, load.imm, sizeOf(load.type), address.base, address.offset, size)
            {
                .keepContent(loads[i])
            }
        }

        let zeros     = .zeros
        let zeroCount = .zeroCount
        .zeroCount = 0
        for i in zeroCount
        {
            let range = zeros[i]
            if .areDisjoint(range.base, range.offset, range.size, address.base, address.offset, size)
            {
                .addZeros(range)
            }
            else if range.base == address.base
            {
                // The write splits the range.
                let before = address.offset - #wrap range.offset
                let after  = range.offset + #wrap range.size - #wrap (address.offset + #wrap size)
                if before < range.size
                {
                    .addZeros({range.base, range.offset, before})
                }

                if after < range.size
                {
                    .addZeros({range.base, address.offset + #wrap size, after})
                }
            }
        }
    }

    mtd addZeros(range: ZeroRange)
    {
        if .zeroCount < ZeroCount and range.size != 0
        {
            .zeros[.zeroCount] = range
            .zeroCount         += 1
        }
    }

    mtd isZero(base: u32, offset: u64, size: u64)->bool
    {
        for i in .zeroCount
        {
            let range = .zeros[i]
            let start = offset - #wrap range.offset
            if range.base == base and start < range.size and size <= range.size - start
            {
                return true
            }
        }

        return false
    }

    // States that the place of the load `number`, of the memory before, has the same content in the one after.
    mtd keepContent(number: u32)
    {
        let load    = .facts[number]
        let content = .contentOf(number)
        let kept    = .numberInMemory(load.type, load.a, load.imm)
        .facts[kept].stored = content
        .remember(kept)
    }

    mtd remember(number: u32)
    {
        if .recentCount < RecentLoadCount
        {
            .recentLoads[.recentCount] = number
            .recentCount += 1
        }
    }

    mtd visitLoad(inst: *IrInst)
    {
        .simplifyAddress(inst)
        let address = .splitAddress(inst.a, inst.imm)
        let base    = ref .facts[address.base]
        var isFixed = base.op == .GlobalAddress and base.a == 1
        let inData  = address.offset + #wrap base.imm     // From the start of the data
        if base.op == .GlobalAddress and base.a == 2 and .addresses
        {
            // Such a constant holds addresses, which are only known with the place of everything.
            let links = .addresses.within(inData, sizeOf(inst.type))
            isFixed = links.count == 0
            if links.count == 1 and
               inst.type == .I64 and
               links[0].offset == inData and
               not links[0].isFunction and
               links[0].parts == 0xFF
            {
                var name = IrInst{op: .GlobalAddress, type: .I64, dst: inst.dst, a: NoValue, b: NoValue, imm: links[0].target, detail: links[0].leadsToFix ? 1 : 0, position: inst.position}
                .visitComputation(ref name)
                return
            }
        }

        if isFixed and not isVector(inst.type) and .hasData(inData, sizeOf(inst.type))
        {
            var bits = 0_u64
            Swag.memcpy(cast(*u8, ref bits), .module!.data.storage() + inData, sizeOf(inst.type))
            .define(inst.dst, .numberOfConstant(inst.type, bits))
            return
        }

        if isFixed and
           isVector(inst.type) and
           not hasLanes(inst.type) and
           inst.imm == 0 and
           .hasData(inData, sizeOf(inst.type))
        {
            // What a constant holds does not depend on the memory.
            var constant = constantVector(ref .module!.data, inst.a, inData, inst.type)
            constant.dst = inst.dst
            .visitComputation(ref constant)
            return
        }

        let number = .numberInMemory(inst.type, address.base, address.offset)
        let known  = .contentOf(number)
        if .canMaterialize(known)
        {
            .define(inst.dst, known)
            return
        }

        if known == number and
           not isVector(inst.type) and
           .isZero(address.base, address.offset, sizeOf(inst.type))
        {
            .define(inst.dst, .numberOfConstant(inst.type, 0))
            return
        }

        .emit(deref inst)
        .setCurrent(inst.dst, known)
        .offerHolder(known, inst.dst)
        .remember(number)

        // The stores that this load can read must stay.
        let size = sizeOf(inst.type)
        var kept = 0_u32
        for i in .unreadCount
        {
            let store = .unread[i]
            if .areDisjoint(store.base, store.offset, store.size, address.base, address.offset, size)
            {
                .unread[kept] = store
                kept += 1
            }
        }

        .unreadCount = kept
    }

    // Removes the store that the last one writes over, and waits for the next one there.
    mtd replaceStore(base: u32, offset: u64, size: u32)
    {
        let store = UnreadStore{cast(u32, .code.count - 1), base, offset, size}
        for i in .unreadCount
        {
            let old = .unread[i]
            if old.base == base and old.offset == offset and old.size <= size
            {
                .code[old.at] = IrInst{op: .Nop, dst: NoValue}
                .unread[i]    = store
                return
            }
        }

        if .unreadCount < RecentStoreCount
        {
            .unread[.unreadCount] = store
            .unreadCount += 1
        }
    }

    // The data of a module that runs in the compiler can be elsewhere.
    mtd hasData(offset, size: u64)->bool => offset < .module!.data.count and size <= .module.data.count - offset

    mtd canMaterialize(number: u32)->bool => .facts[number].op == .Const or .holderOf(number) != NoValue

    // Returns the number of what is in memory where the load `number` reads.
    mtd contentOf(number: u32)->u32
    {
        let stored = .facts[number].stored
        return stored != NoValue ? stored : number
    }

    mtd visitStore(inst: *IrInst)
    {
        if .own.isUseless(inst.a)
        {
            return
        }

        .simplifyAddress(inst)
        let address = .splitAddress(inst.a, inst.imm)
        let value   = .numberOf(inst.b)
        if .contentOf(.numberInMemory(inst.type, address.base, address.offset)) == value
        {
            return
        }

        .emit(deref inst)

        .forgetWritten(address, sizeOf(inst.type))
        let written = .numberInMemory(inst.type, address.base, address.offset)
        .facts[written].stored = value
        .remember(written)
        .replaceStore(address.base, address.offset, sizeOf(inst.type))
    }

    // Tells whether two accesses are known not to share a byte.
    mtd areDisjoint(baseA: u32, offsetA: u64, sizeA: u64, baseB: u32, offsetB: u64, sizeB: u64)->bool
    {
        if baseA == baseB
        {
            return offsetB - #wrap offsetA >= sizeA and offsetA - #wrap offsetB >= sizeB
        }

        // Two variables are separate objects.
        let a = ref .facts[baseA]
        let b = ref .facts[baseB]
        if a.root != b.root and a.root != NoValue and b.root != NoValue
        {
            return true
        }

        if a.root != b.root and (.isOwn(baseA) or .isOwn(baseB))
        {
            return true
        }

        // The start of all the data leads to every variable.
        return isObject(a.op) and
               isObject(b.op) and
               (a.op != b.op or a.a != b.a and a.a != WholeData and b.a != WholeData)
    }

    // Rewrites `inst` as a cheaper operation, or returns the number of its result when a value or a
    // constant already has it.
    mtd simplify(inst: *IrInst)->u32
    {
        let traits = traitsOf(inst.op)
        if inst.op == .Copy
        {
            return .numberOf(inst.a)
        }

        if inst.op == .Select
        {
            return .simplifySelect(inst)
        }

        if inst.op == .MulAddF
        {
            return .simplifyMulAdd(inst)
        }

        if inst.op == .Packed
        {
            return .simplifyPacked(inst)
        }

        if inst.op >= .Each and inst.op <= .ResourceAddress
        {
            return .simplifyLanes(inst)
        }

        if traits & .ReadsB
        {
            return .simplifyBinary(inst)
        }

        return traits & .ReadsA ? .simplifyUnary(inst) : NoValue
    }

    mtd simplifySelect(inst: *IrInst)->u32
    {
        let a         = .numberOf(inst.a)
        let b         = .numberOf(inst.b)
        let condition = .numberOf(cast(u32, inst.imm))
        let known     = .constantOf(condition)
        if known.isKnown
        {
            return known.bits != 0 ? a : b
        }

        if a == b
        {
            return a
        }

        // A sum of flagged amounts need not wait for a running total at each test.
        let sum = .facts[a]
        if not .isForDevice and
           (inst.type == .I32 or inst.type == .I64) and
           sum.op == .Add and
           (sum.a == b or sum.b == b) and
           (.facts[b].op == .Add or .facts[b].op == .ShrS or .facts[b].op == .ShrU) and
           .testsFlag(condition)
        {
            let amount = .holderOf(sum.a == b ? sum.b : sum.a)
            if amount != NoValue and not .constantOf(.numberOf(amount)).isKnown
            {
                .addSelected(inst, amount, condition)
                return NoValue
            }
        }

        // A selection between 1 and 0 is the condition itself.
        let whenTrue  = .constantOf(a)
        let whenFalse = .constantOf(b)
        if isInteger(inst.type) and .facts[condition].isBool and whenTrue.isKnown and whenFalse.isKnown
        {
            if whenTrue.bits == 1 and whenFalse.bits == 0
            {
                if inst.type != .facts[condition].result
                {
                    deref inst = {op: .ExtendU, type: inst.type, dst: inst.dst, a: cast(u32, inst.imm)}
                    return .simplifyUnary(inst)
                }

                return condition
            }

            if inst.type == .I8 and whenTrue.bits == 0 and whenFalse.bits == 1
            {
                let holder = cast(u32, inst.imm)
                deref inst = {op: .Eq, type: .I8, dst: inst.dst, a: holder, b: .constant(.I8, 0)}
                return .simplifyBinary(inst)
            }
        }

        // `c ? 1 : b` is `c or b`, and `c ? a : 0` is `c and a`.
        if .isForDevice and
           inst.type == .I8 and
           .facts[condition].isBool and
           (whenTrue.isKnown and whenTrue.bits == 1 and .facts[b].isBool or whenFalse.isKnown and whenFalse.bits == 0 and .facts[a].isBool)
        {
            let isOr = whenTrue.isKnown and whenTrue.bits == 1
            deref inst = {op: isOr ? .Or : .And, type: .I8, dst: inst.dst, a: cast(u32, inst.imm), b: isOr ? inst.b : inst.a, position: inst.position}
            return .simplifyBinary(inst)
        }

        return NoValue
    }

    // Finds where the lanes that an operation takes come from.
    mtd simplifyLanes(inst: *IrInst)->u32
    {
        switch inst.op
        {
        case .Extract:
            return .simplifyExtract(inst)

        case .Spread:
            let known = .constantOf(.numberOf(inst.a))
            return known.isKnown ? .numberOfConstant(inst.type, known.bits) : NoValue

        case .Shuffle:
            let first = .numberOf(inst.a)
            let count = laneCount(inst.type)
            var isAll = .facts[first].result == inst.type
            for i in count
            {
                isAll = isAll and shuffledLane(inst.detail, i) == i
            }

            return isAll ? first : NoValue

        case .Each:

            // The same lane everywhere gives the same result everywhere.
            let op    = eachOpOf(inst.detail)
            let left  = .constantOf(.numberOf(inst.a))
            let right = .constantOf(.numberOf(inst.b))
            let type  = .facts[.numberOf(inst.a)].result
            if left.isKnown and
               right.isKnown and
               traitsOf(op) & .ReadsB and
               not (traitsOf(op) & .ReadsImm)
            {
                let known = foldBinary(op, laneOf(type), left.bits, right.bits)
                let bits  = traitsOf(op) & .Compares and known.isKnown and known.bits != 0 ? cast(u64, Swag.U32.Max) : known.bits
                return known.isKnown ? .numberOfConstant(inst.type, bits) : NoValue
            }

            if op == .DivF and right.isKnown
            {
                let inverse = .inverseFor(inst, laneOf(type), right.bits)
                if inverse
                {
                    inst.detail = (inst.detail & RoundedEach) | cast(u32, IrOp.MulF)
                    inst.b      = .constant(type, inverse)
                }
            }

            return NoValue

        default:
            return NoValue
        }
    }

    // Reads the number that was written in a lane, behind the operations that only move lanes.
    mtd simplifyExtract(inst: *IrInst)->u32
    {
        var number = .numberOf(inst.a)
        var lane   = inst.detail
        for
        {
            let fact = .facts[number]
            switch fact.op
            {
            case .Const:
                return .numberOfConstant(inst.type, fact.imm)

            case .Spread:
                return .canMaterialize(fact.a) ? fact.a : NoValue

            case .Insert where fact.imm == lane:
                return .canMaterialize(fact.b) ? fact.b : NoValue

            case .Insert:
                number = fact.a

            case .Shuffle:
                let count = laneCount(.facts[fact.a].result)
                let place = shuffledLane(cast(u32, fact.imm), lane)
                number = place < count ? fact.a : fact.b
                lane   = place < count ? place : place - count

            default:
                return NoValue
            }

            if .canMaterialize(number)
            {
                inst.a      = .materialize(number)
                inst.detail = lane
            }
        }
    }

    // Simplifies an operation on the integer lanes of a vector, where every 8 bytes of a constant are the same.
    mtd simplifyPacked(inst: *IrInst)->u32
    {
        let op    = vectorOpOf(inst.detail)
        let lane  = packedLane(inst.detail)
        let isInt = lane >= .I8 and lane <= .I64
        if op == .Splat
        {
            if isInt
            {
                let value = .constantOf(.numberOf(inst.a))
                if value.isKnown and not value.bits
                {
                    return .numberOfConstant(inst.type, 0)
                }
            }

            // The bits of a float are already in a vector register.
            let fact   = .facts[.numberOf(inst.a)]
            let source = fact.op == .BitCast ? .holderOf(fact.a) : NoValue
            if source != NoValue and .facts[fact.a].result != lane
            {
                inst.a      = source
                inst.b      = source
                inst.imm    = source
                inst.detail = packedDetail(.Splat, .facts[fact.a].result, isWideVector(inst.detail))
            }

            return NoValue
        }

        if not isInt or op == .Extract or op == .Insert or op == .Constant
        {
            return NoValue
        }

        let a     = .numberOf(inst.a)
        let b     = .numberOf(inst.b)
        let left  = .constantOf(a)
        let right = .constantOf(b)
        switch op
        {
        case .And:
            if left.isKnown and left.bits == 0 or right.isKnown and right.bits == Swag.U64.Max
            {
                return a
            }

            if right.isKnown and right.bits == 0 or left.isKnown and left.bits == Swag.U64.Max or a == b
            {
                return b
            }

        case .Or, .Xor, .Add:
            if left.isKnown and left.bits == 0
            {
                return b
            }

            if right.isKnown and right.bits == 0
            {
                return a
            }

        case .Shl, .ShrU:
            let width = cast(u64, sizeOf(lane)) * 8
            if right.isKnown and right.bits == 0
            {
                return a
            }

            // No bit that can be one stays.
            if lane == .I64 and
               right.isKnown and
               (right.bits >= width or op == .ShrU and .bitsOf(a) >> right.bits == 0)
            {
                return .numberOfConstant(inst.type, 0)
            }

        case .MulWideU:
            if .bitsOf(a) & 0xFFFF_FFFF == 0 or .bitsOf(b) & 0xFFFF_FFFF == 0
            {
                return .numberOfConstant(inst.type, 0)
            }

            // Only the low half of each lane is read.
            .dropLowMask(ref inst.a)
            .dropLowMask(ref inst.b)
            inst.imm = inst.a

        default:
            break
        }

        return NoValue
    }

    // Returns the bits of the 64-bit lanes of a vector that can be one.
    mtd bitsOf(number: u32)->u64
    {
        let known = .constantOf(number)
        if known.isKnown
        {
            return known.bits
        }

        let fact = .facts[number]
        if fact.op != .Packed
        {
            return Swag.U64.Max
        }

        let detail = cast(u32, fact.imm >> 32)
        let right  = .constantOf(fact.b)
        if not right.isKnown
        {
            return Swag.U64.Max
        }

        switch vectorOpOf(detail)
        {
        case .And:  return right.bits
        case .ShrU: return packedLane(detail) != .I64 ? Swag.U64.Max : right.bits < 64 ? Swag.U64.Max >> right.bits : 0
        default:    return Swag.U64.Max
        }
    }

    // Reads a vector before the mask that keeps the low half of its 64-bit lanes at least.
    mtd dropLowMask(value: *u32)
    {
        let fact = .facts[.numberOf(deref value)]
        if fact.op != .Packed or vectorOpOf(cast(u32, fact.imm >> 32)) != .And
        {
            return
        }

        let mask = .constantOf(fact.b)
        if mask.isKnown and mask.bits & 0xFFFF_FFFF == 0xFFFF_FFFF
        {
            let source = .holderOf(fact.a)
            deref value = source == NoValue ? deref value : source
        }
    }

    mtd simplifyMulAdd(inst: *IrInst)->u32
    {
        let a = .constantOf(.numberOf(inst.a))
        let b = .constantOf(.numberOf(inst.b))
        let c = .constantOf(.numberOf(cast(u32, inst.imm)))
        if not a.isKnown or not b.isKnown or not c.isKnown
        {
            // A square can be +0 but never -0. Keep its rounding before the next addition.
            if c.isKnown and c.bits == 0 and inst.a == inst.b
            {
                inst.op  = .MulF
                inst.imm = RoundedFloat
            }

            return NoValue
        }

        let folded = foldMulAdd(inst.type, a.bits, b.bits, c.bits)
        return folded.isKnown ? .numberOfConstant(inst.type, folded.bits) : NoValue
    }

    // Returns a value that holds a constant.
    mtd constant(type: IrType, bits: u64)->u32 => .materialize(.numberOfConstant(type, bits))

    mtd simplifyUnary(inst: *IrInst)->u32
    {
        let a       = .numberOf(inst.a)
        let from    = .function!.values[inst.a]
        let operand = .constantOf(a)
        if operand.isKnown
        {
            let folded = foldUnary(inst.op, inst.type, from, operand.bits)
            if folded.isKnown
            {
                return .numberOfConstant(inst.type, folded.bits)
            }
        }

        let fact   = .facts[a]
        let source = traitsOf(fact.op) & .ReadsA ? .holderOf(fact.a) : NoValue
        switch inst.op
        {
        case .Neg, .Not, .NegF, .SwapBytes:
            if fact.op == inst.op
            {
                return fact.a
            }

            // The sign mask is zero or all ones. Negating its low bit restores it.
            if inst.op == .Neg and fact.op == .And
            {
                let left = .constantOf(fact.a)
                let mask = left.isKnown ? left : .constantOf(fact.b)
                let sign = left.isKnown ? fact.b : fact.a
                let shift = .facts[sign]
                if mask.isKnown and mask.bits == 1 and shift.op == .ShrS
                {
                    let bits = .constantOf(shift.b)
                    if bits.isKnown and bits.bits == cast(u64, sizeOf(inst.type)) * 8 - 1
                    {
                        return sign
                    }
                }
            }

        case .IntToFloatU:

            // The machine converts signed numbers. An unsigned one of 64 bits rounds twice to become an `F32`.
            if (from != .I64 or inst.type == .F64) and .isNotNegative(fact)
            {
                inst.op = .IntToFloatS
            }

        case .BitCast:
            if from == inst.type
            {
                return a
            }

            if fact.op == .BitCast and .facts[fact.a].result == inst.type
            {
                return fact.a
            }

        case .ExtendS, .ExtendU:

            // Extending twice is extending once, and an unsigned number has no sign to extend.
            if source != NoValue and (fact.op == inst.op or fact.op == .ExtendU)
            {
                inst.op = fact.op
                inst.a  = source
            }

        case .Truncate:

            // Only the bits kept by the truncation matter, regardless of which operand is the mask.
            let bitwise = fact.op == .And or fact.op == .Or or fact.op == .Xor
            let first   = bitwise ? .constantOf(fact.a) : Folded{}
            let mask    = bitwise and not first.isKnown ? .constantOf(fact.b) : first
            let value   = first.isKnown ? fact.b : fact.a
            let low     = maskOf(inst.type)

            // The low bits of `extend(x) & c` are `x & c`, which needs no wider register.
            let wide = mask.isKnown and fact.op == .And ? .facts[value] : Fact{}
            if mask.isKnown and
               (wide.op == .ExtendU or wide.op == .ExtendS) and
               .facts[wide.a].result == inst.type
            {
                let narrow = .holderOf(wide.a)
                if narrow != NoValue
                {
                    deref inst = {op: .And, type: inst.type, dst: inst.dst, a: narrow, b: .constant(inst.type, mask.bits & low)}
                    return .simplifyBinary(inst)
                }
            }

            if mask.isKnown and (mask.bits & low) == (fact.op == .And ? low : 0)
            {
                let plain = .holderOf(value)
                if plain != NoValue
                {
                    inst.a = plain
                    return NoValue
                }
            }

            if source == NoValue or fact.op != .ExtendS and fact.op != .ExtendU and fact.op != .Truncate
            {
                break
            }

            let original = .facts[fact.a].result
            inst.a = source
            if original == inst.type
            {
                return fact.a
            }

            if sizeOf(original) < sizeOf(inst.type)
            {
                inst.op = fact.op
            }

        default:
            break
        }

        return NoValue
    }

    // Returns whether the first bit of an integer is known to be zero.
    mtd isNotNegative(fact: Fact)->bool
    {
        switch fact.op
        {
        case .ExtendU, .CountOnes, .LeadingZeros, .TrailingZeros:
            return true

        case .And, .ShrU:
            let right = .constantOf(fact.b)
            return right.isKnown and (fact.op == .ShrU ? right.bits != 0 : signedOf(right.bits, fact.result) >= 0)

        default:
            return false
        }
    }

    mtd simplifyBinary(inst: *IrInst)->u32
    {
        const MaxSteps = 4
        let result = .function!.values[inst.dst]
        for _ in MaxSteps
        {
            let a     = .numberOf(inst.a)
            let b     = .numberOf(inst.b)
            let left  = .constantOf(a)
            let right = .constantOf(b)
            if left.isKnown and right.isKnown
            {
                let folded = foldBinary(inst.op, inst.type, left.bits, right.bits)
                return folded.isKnown ? .numberOfConstant(result, folded.bits) : NoValue
            }

            // Neither zero nor one can carry a product into its upper word.
            if inst.op == .MulHigh and (left.isKnown and left.bits <= 1 or right.isKnown and right.bits <= 1)
            {
                return .numberOfConstant(result, 0)
            }

            if isFloat(inst.type)
            {
                .simplifyFloat(inst, left, right)
                .regroupConstants(inst)
                return NoValue
            }

            if left.isKnown != right.isKnown and traitsOf(inst.op) & .Compares
            {
                let number = left.isKnown ? b : a
                let bits   = left.isKnown ? left.bits : right.bits
                if .facts[number].op == .Select
                {
                    let previous = deref inst
                    let answer   = .compareSelection(inst, number, bits, left.isKnown)
                    if answer != NoValue
                    {
                        return answer
                    }

                    if inst.op != previous.op or inst.a != previous.a or inst.b != previous.b
                    {
                        continue
                    }
                }
                else if .facts[number].op == .Sub
                {
                    let previous = inst.a
                    let order    = .simplifyOrder(inst, number, bits, left.isKnown)
                    if order != NoValue
                    {
                        return order
                    }

                    if inst.a != previous
                    {
                        continue
                    }
                }
            }

            // A constant goes last, where the rules below and the backends expect it.
            if left.isKnown and traitsOf(inst.op) & .Commutes
            {
                let first = inst.a
                inst.a = inst.b
                inst.b = first
                continue
            }

            let before = deref inst
            let number = right.isKnown ? .simplifyWithConstant(inst, a, right.bits) : .simplifyValues(inst, a, b, left)
            if number != NoValue
            {
                return number
            }

            if traitsOf(inst.op) & .ReadsB and (before.op != inst.op or before.a != inst.a or before.b != inst.b)
            {
                continue
            }

            break
        }

        return NoValue
    }

    // A comparison with a nested choice is constant when it holds for every possible result or for none.
    mtd compareArm(inst: *const IrInst, number: u32, bits: u64, isLeft: bool, depth = 0_u32)->Folded
    {
        const MaxDepth = 3_u32
        let value = .constantOf(number)
        if value.isKnown
        {
            return foldBinary(inst.op, inst.type, isLeft ? bits : value.bits, isLeft ? value.bits : bits)
        }

        let choice = .facts[number]
        if choice.op != .Select or depth == MaxDepth
        {
            return {}
        }

        let yes = .compareArm(inst, choice.a, bits, isLeft, depth + 1)
        if not yes.isKnown
        {
            return {}
        }

        let no = .compareArm(inst, choice.b, bits, isLeft, depth + 1)
        return no.isKnown and yes.bits == no.bits ? yes : Folded{}
    }

    // A loop starting at zero needs no entry test when all possible limits are positive.
    mtd compareSelection(inst: *IrInst, number: u32, bits: u64, isLeft: bool)->u32
    {
        let choice = .facts[number]
        let yes    = .compareArm(inst, choice.a, bits, isLeft)
        let no     = .compareArm(inst, choice.b, bits, isLeft)
        if not yes.isKnown or not no.isKnown
        {
            return NoValue
        }

        if yes.bits == no.bits
        {
            return .numberOfConstant(.I8, yes.bits)
        }

        let condition = cast(u32, choice.imm)
        if not .facts[condition].isBool
        {
            return NoValue
        }

        return yes.bits == 1 ? condition : .invert(inst, condition)
    }

    // Compares two values in place of their order, `(y < x) - (x < y)`, and a constant.
    //
    // `order` is minus one, zero or one, so that three answers tell what the comparison asks.
    mtd simplifyOrder(inst: *IrInst, order: u32, bits: u64, isLeft: bool)->u32
    {
        let sum   = .facts[order]
        let above = .conditionOf(sum.a)
        let below = .conditionOf(sum.b)
        if above == NoValue or below == NoValue
        {
            return NoValue
        }

        let first  = .facts[above]
        let second = .facts[below]
        if first.op != second.op or
           first.type != second.type or
           first.a != second.b or
           first.b != second.a
        {
            return NoValue
        }

        var answers = 0_u32
        for i in 3_u32
        {
            let value  = cast #bit (u64, cast(s64, i) - 1) & maskOf(inst.type)
            let answer = foldBinary(inst.op, inst.type, isLeft ? bits : value, isLeft ? value : bits)
            answers |= cast(u32, answer.bits) << i
        }

        if answers == 0 or answers == 7
        {
            return .numberOfConstant(.I8, answers & 1)
        }

        if answers == 1 or answers == 4
        {
            return answers == 1 ? below : above
        }

        // With a float that is not a number, none of the other comparisons is the same.
        let x = .holderOf(second.a)
        let y = .holderOf(second.b)
        if isFloat(first.type) or x == NoValue or y == NoValue
        {
            return NoValue
        }

        let isSigned = first.op == .LtS
        inst.op   = answers == 2 ? .Eq : answers == 5 ? .Ne : isSigned ? .LeS : .LeU
        inst.type = first.type
        inst.a    = answers == 6 ? y : x
        inst.b    = answers == 6 ? x : y
        return NoValue
    }

    // Returns the number of the strict comparison whose truth value `number` is, or `NoValue`.
    mtd conditionOf(number: u32)->u32
    {
        let fact      = .facts[number]
        let condition = fact.op == .ExtendU ? fact.a : number
        let op        = .facts[condition].op
        return op == .LtS or op == .LtU or op == .LtF ? condition : NoValue
    }

    // Returns the bits of what to multiply by instead of dividing by the constant `bits`, or zero to keep the division.
    mtd inverseFor(inst: *const IrInst, type: IrType, bits: u64)->u64
    {
        let exact = inverseOf(type, bits)
        if exact or not .isApproximate(inst) or type != .F32
        {
            return exact
        }

        let near = foldBinary(.DivF, type, cast #bit(u32, 1.0_f32), bits)
        return near.isKnown and isNormal(type, bits) and isNormal(type, near.bits) ? near.bits : 0
    }

    // Rewrites a product or a quotient as a cheaper operation that rounds in the same way, or almost for a device.
    mtd simplifyFloat(inst: *IrInst, left, right: Folded)
    {
        let two = inst.type == .F64 ? cast #bit (u64, 2.0_f64) : cast(u64, cast #bit (u32, 2.0_f32))
        if inst.op == .MulF and (right.isKnown and right.bits == two or left.isKnown and left.bits == two)
        {
            inst.op = .AddF
            inst.a  = right.isKnown ? inst.a : inst.b
            inst.b  = inst.a
        }
        else if inst.op == .DivF and right.isKnown
        {
            let inverse = .inverseFor(inst, inst.type, right.bits)
            if inverse
            {
                inst.op = .MulF
                inst.b  = .constant(inst.type, inverse)
            }
        }
    }

    // Tells whether the last digit of a float operation is left to the device, as a shader has it by default.
    mtd isApproximate(inst: *const IrInst)->bool => .isForDevice and not .function!.isStrictFloat and not isRounded(inst)

    // Merges the constant of a product or a quotient with the one of the product that it reads, for a device: `(x * 2) * 3`,
    // and `3 / (x * 4)`. A division by a constant is already a product.
    mtd regroupConstants(inst: *IrInst)
    {
        if (inst.op != .MulF and inst.op != .DivF) or not .isApproximate(inst)
        {
            return
        }

        let left       = .constantOf(.numberOf(inst.a))
        let right      = .constantOf(.numberOf(inst.b))
        let isQuotient = inst.op == .DivF
        if left.isKnown == right.isKnown or isQuotient and right.isKnown
        {
            return
        }

        let fact = .facts[.numberOf(left.isKnown ? inst.b : inst.a)]
        if fact.op != .MulF or fact.imm == RoundedFloat
        {
            return
        }

        let first  = .constantOf(fact.a)
        let second = .constantOf(fact.b)
        let other  = first.isKnown ? fact.b : fact.a
        if first.isKnown == second.isKnown or not .canMaterialize(other)
        {
            return
        }

        // The operation before multiplies by 2 or by 4 for nothing, and the inverse of a number is one operation.
        const One  = cast #bit(u32, 1.0_f32)
        const Two  = cast #bit(u32, 2.0_f32)
        const Four = cast #bit(u32, 4.0_f32)
        let outer = left.isKnown ? left.bits : right.bits
        let inner = first.isKnown ? first.bits : second.bits
        if isQuotient and outer == One and (inner == Two or inner == Four)
        {
            return
        }

        let merged = foldBinary(inst.op, inst.type, outer, inner)
        if merged.isKnown and isNormal(inst.type, merged.bits)
        {
            inst.a = isQuotient ? .constant(inst.type, merged.bits) : .materialize(other)
            inst.b = isQuotient ? .materialize(other) : .constant(inst.type, merged.bits)
        }
    }

    // Simplifies an integer operation on two numbers, the first of which may be a constant.
    mtd simplifyValues(inst: *IrInst, a, b: u32, left: Folded)->u32
    {
        let type = inst.type
        if a == b
        {
            switch inst.op
            {
            case .Sub, .Xor:      return .numberOfConstant(type, 0)
            case .And, .Or:       return a
            case .Eq, .LeS, .LeU: return .numberOfConstant(.I8, 1)
            case .Ne, .LtS, .LtU: return .numberOfConstant(.I8, 0)
            default:              break
            }
        }

        let factA = .facts[a]
        let factB = .facts[b]
        switch inst.op
        {
        case .Sub:

            // `(x + y) - y`, and `0 - x`.
            if factA.op == .Add and (factA.a == b or factA.b == b)
            {
                return factA.a == b ? factA.b : factA.a
            }

            if left.isKnown and left.bits == 0
            {
                inst.op = .Neg
                inst.a  = inst.b
                inst.b  = NoValue
                return .simplifyUnary(inst)
            }

            // `x - (x & -8)` is `x & 7`.
            let mask = factB.op == .And and (factB.a == a or factB.b == a) ? .constantOf(factB.a == a ? factB.b : factB.a) : Folded{}
            if mask.isKnown
            {
                inst.op = .And
                inst.b  = .constant(type, ~mask.bits & maskOf(type))
            }

        case .Add:

            // `(x - y) + y`
            if factA.op == .Sub and factA.b == b
            {
                return factA.a
            }

            if factB.op == .Sub and factB.b == a
            {
                return factB.a
            }

        case .Shl, .ShrS, .ShrU:
            if left.isKnown and left.bits == 0
            {
                return a
            }

            if inst.op == .Shl and left.bits == 1
            {
                .shiftFromTop(inst, b)
            }

        case .LtU:

            // `0 < x`
            if left.isKnown and left.bits == 0
            {
                inst.op = .Ne
                inst.b  = inst.a
                inst.a  = .materialize(b)
            }

        case .LeU:
            if left.isKnown and left.bits == 0
            {
                return .numberOfConstant(.I8, 1)
            }

        default:
            break
        }

        return NoValue
    }

    // Makes `1 << (31 - x)` the last bit shifted to the right by `x`, with the bits of the count that matter.
    mtd shiftFromTop(inst: *IrInst, count: u32)
    {
        let width = cast(u64, sizeOf(inst.type)) * 8
        let outer = .facts[count]
        if outer.op != .And
        {
            return
        }

        // The operands of the key are in no order of their own.
        let isFirst = .constantOf(outer.a).isKnown
        let mask    = .constantOf(isFirst ? outer.a : outer.b)
        if not mask.isKnown or mask.bits != width - 1
        {
            return
        }

        let sub  = .facts[isFirst ? outer.b : outer.a]
        let from = sub.op == .Sub ? .constantOf(sub.a) : Folded{}
        if from.isKnown and (from.bits & mask.bits) == mask.bits and .canMaterialize(sub.b)
        {
            inst.op = .ShrU
            inst.a  = .constant(inst.type, 1_u64 << (width - 1))
            inst.b  = .materialize(.compute(.And, outer.result, sub.b, .numberOfConstant(outer.result, mask.bits)))
        }
    }

    // Tests whether the condition reads a single bit.
    mtd testsFlag(condition: u32)->bool
    {
        let test = .facts[condition]
        if test.op != .Ne
        {
            return false
        }

        let left = .facts[test.a].op == .And
        let bits = .facts[left ? test.a : test.b]
        let zero = .constantOf(left ? test.b : test.a)
        if bits.op != .And or not zero.isKnown or zero.bits != 0
        {
            return false
        }

        let first = .constantOf(bits.a)
        let mask  = first.isKnown ? first : .constantOf(bits.b)
        return mask.isKnown and isPowerOfTwo(mask.bits)
    }

    // Replace `c ? x + y : x` by `x + (c ? y : 0)`. The original addition, including
    // any overflow test using its result, stays where it was as long as it is needed.
    mtd addSelected(inst: *IrInst, amount, condition: u32)
    {
        let type   = inst.type
        let zero   = .numberOfConstant(type, 0)
        let number = .numberOfExpression(.Select, type, type, .numberOf(amount), zero, condition)
        if .holderOf(number) == NoValue
        {
            let none  = .materialize(zero)
            let value = .function!.addValue(type)
            .current.add(number)
            .emit({op: .Select, type: type, dst: value, a: amount, b: none, imm: inst.imm})
            .offerHolder(number, value)
        }

        deref inst = {op: .Add, type: type, dst: inst.dst, a: inst.b, b: .materialize(number)}
    }

    // Setting unrelated flags cannot change a masked value.
    mtd skipFlags(inst: *IrInst, number: u32, mask: u64)
    {
        var current = number
        for _ in 8
        {
            let choice = .facts[current]
            if choice.op != .Select
            {
                return
            }

            let added = .facts[choice.a]
            if added.op != .Or or (added.a != choice.b and added.b != choice.b)
            {
                return
            }

            let flags = .constantOf(added.a == choice.b ? added.b : added.a)
            if not flags.isKnown or (flags.bits & mask) != 0
            {
                return
            }

            current = choice.b
            let holder = .holderOf(current)
            if holder != NoValue
            {
                inst.a = holder
            }
        }
    }

    // Simplifies an integer operation whose last operand is a constant.
    mtd simplifyWithConstant(inst: *IrInst, a: u32, bits: u64)->u32
    {
        let type  = inst.type
        let ones  = maskOf(type)
        let width = cast(u64, sizeOf(type)) * 8
        let fact  = .facts[a]
        switch inst.op
        {
        case .Sub:
            inst.op = .Add
            inst.b  = .constant(type, 0_u64 - #wrap bits)

        case .Add, .Or, .Xor, .And, .Mul:

            if inst.op == .And and fact.op == .Select and isPowerOfTwo(bits) and not .isForDevice
            {
                let before = inst.a
                .skipFlags(inst, a, bits)
                if before != inst.a
                {
                    return NoValue
                }
            }

            // `(32 - x) & 31` is `-x & 31`.
            let from = inst.op == .And and fact.op == .Sub ? .constantOf(fact.a) : Folded{}
            if from.isKnown and
               from.bits != 0 and
               (from.bits & bits) == 0 and
               isPowerOfTwo(bits + #wrap 1) and
               .canMaterialize(fact.b)
            {
                inst.a = .materialize(.compute(.Sub, type, .numberOfConstant(type, 0), fact.b))
                return NoValue
            }

            return .simplifyAssociative(inst, a, bits, ones)

        case .Shl, .ShrU, .ShrS:
            if bits == 0
            {
                return a
            }

            // Two shifts in the same direction are one.
            let previous = fact.op == inst.op ? .constantOf(fact.b) : Folded{}
            let source   = fact.op == inst.op ? .holderOf(fact.a) : NoValue
            if previous.isKnown and
               source != NoValue and
               previous.bits < width and
               bits < width and
               previous.bits + bits < width
            {
                inst.a = source
                inst.b = .constant(type, previous.bits + bits)
            }

        case .DivU:
            if bits == 1
            {
                return a
            }

            if isPowerOfTwo(bits)
            {
                inst.op = .ShrU
                inst.b  = .constant(type, Swag.trailingZeros(bits))
            }

        case .RemU:
            if isPowerOfTwo(bits)
            {
                inst.op = .And
                inst.b  = .constant(type, bits - 1)
            }

        case .DivS, .RemS:
            if bits == 1
            {
                return inst.op == .DivS ? a : .numberOfConstant(type, 0)
            }

            // The lowest number is a power of two as bits, but it is negative.
            if isPowerOfTwo(bits) and signedOf(bits, type) > 0
            {
                return .divideByPowerOfTwo(inst.op, type, a, Swag.trailingZeros(bits), width)
            }

        default:
            return .simplifyComparison(inst, a, bits, ones)
        }

        return NoValue
    }

    // Computes a signed division or remainder with shifts, which round toward zero once the
    // dividend, when it is negative, is increased by the divisor minus one.
    mtd divideByPowerOfTwo(op: IrOp, type: IrType, a: u32, shift, width: u64)->u32
    {
        let sign   = .compute(.ShrS, type, a, .numberOfConstant(type, width - 1))
        let bias   = .compute(.ShrU, type, sign, .numberOfConstant(type, width - shift))
        let biased = .compute(.Add, type, a, bias)
        if op == .DivS
        {
            return .compute(.ShrS, type, biased, .numberOfConstant(type, shift))
        }

        let rounded   = .compute(.And, type, biased, .numberOfConstant(type, 0_u64 - #wrap (1_u64 << shift)))
        let remainder = .compute(.Sub, type, a, rounded)
        .facts[remainder].power = cast(u8, shift)
        return remainder
    }

    mtd simplifyAssociative(inst: *IrInst, a: u32, bits, ones: u64)->u32
    {
        let type = inst.type
        switch inst.op
        {
        case .Add:
            if bits == 0
            {
                return a
            }

        case .Or:
            if bits == 0 or bits == ones
            {
                return bits == 0 ? a : .numberOfConstant(type, ones)
            }

        case .And:
            if bits == 0 or bits == ones
            {
                return bits == 0 ? .numberOfConstant(type, 0) : a
            }

            if bits == 1 and .facts[a].isBool
            {
                return a
            }

        case .Xor:
            if bits == 0
            {
                return a
            }

            if bits == ones
            {
                inst.op = .Not
                inst.b  = NoValue
                return .simplifyUnary(inst)
            }

            if bits == 1 and type == .I8 and .facts[a].isBool
            {
                inst.op = .Eq
                inst.b  = .constant(.I8, 0)
                return NoValue
            }

        default:
            if bits <= 1
            {
                return bits == 0 ? .numberOfConstant(type, 0) : a
            }

            if bits == ones
            {
                inst.op = .Neg
                inst.b  = NoValue
                return .simplifyUnary(inst)
            }

            if isPowerOfTwo(bits)
            {
                inst.op = .Shl
                inst.b  = .constant(type, Swag.trailingZeros(bits))
                return NoValue
            }
        }

        // `(x op c1) op c2` is `x op (c1 op c2)`.
        let fact = .facts[a]
        if fact.op != inst.op
        {
            // `(x << c1) * c2` is `x * (c2 << c1)`.
            let shift = inst.op == .Mul and fact.op == .Shl ? .constantOf(fact.b) : Folded{}
            let moved = shift.isKnown ? .holderOf(fact.a) : NoValue
            if moved != NoValue and shift.bits < cast(u64, sizeOf(type)) * 8
            {
                inst.a = moved
                inst.b = .constant(type, bits << shift.bits & ones)
            }

            return NoValue
        }

        let left   = .constantOf(fact.a)
        let right  = .constantOf(fact.b)
        let source = .holderOf(left.isKnown ? fact.b : fact.a)
        if (left.isKnown or right.isKnown) and source != NoValue
        {
            inst.a = source
            inst.b = .constant(type, foldBinary(inst.op, type, left.isKnown ? left.bits : right.bits, bits).bits)
        }

        return NoValue
    }

    mtd simplifyComparison(inst: *IrInst, a: u32, bits, ones: u64)->u32
    {
        let type    = inst.type
        let lowest  = (ones >> 1) + 1
        let highest = ones >> 1
        let fact    = .facts[a]
        switch inst.op
        {
        case .Eq, .Ne:

            // The high bits have to match the low part extended the same way.
            // A sign extension tagged as an index can leave a negative input unspecified.
            let widened = fact.op == .ExtendU or fact.op == .ExtendS and not fact.imm
            let inner   = ref .facts[widened ? fact.a : a]
            var low     = bits
            if widened
            {
                low &= maskOf(inner.result)
                let extended = fact.op == .ExtendU ? low : cast #bit(u64, signedOf(low, inner.result)) & ones
                if extended != bits
                {
                    return .numberOfConstant(.I8, inst.op == .Ne ? 1 : 0)
                }
            }

            // A zero remainder depends only on the low bits of the dividend.
            // Positive powers already became subtractions. Negative ones are still remainders.
            if bits == 0 and not widened and (fact.power or fact.op == .RemS)
            {
                var divisor = 1_u64 << fact.power
                if fact.op == .RemS
                {
                    let right = .constantOf(fact.b)
                    divisor = right.isKnown ? (0_u64 - #wrap right.bits) & ones : 0
                }

                if divisor > 1 and isPowerOfTwo(divisor) and .canMaterialize(fact.a)
                {
                    let masked = .compute(.And, type, fact.a, .numberOfConstant(type, divisor - 1))
                    inst.a = .materialize(masked)
                    return NoValue
                }
            }

            // OR forces the bits in its mask, AND clears those outside it.
            // A comparison that disagrees on any forced bit is already decided.
            if inner.op == .And or inner.op == .Or
            {
                let first = .constantOf(inner.a)
                let mask  = first.isKnown ? first : .constantOf(inner.b)
                if mask.isKnown and (low & mask.bits) != (inner.op == .Or ? mask.bits : low)
                {
                    return .numberOfConstant(.I8, inst.op == .Ne ? 1 : 0)
                }

                // The high bit is set exactly when a signed comparison finds the value below zero.
                if not widened and
                   inner.op == .And and
                   mask.isKnown and
                   mask.bits == lowest and
                   (bits == 0 or bits == lowest)
                {
                    let source = .holderOf(first.isKnown ? inner.b : inner.a)
                    if source != NoValue
                    {
                        let negative = (inst.op == .Ne) == (bits == 0)
                        let zero     = .constant(type, 0)
                        inst.op = negative ? .LtS : .LeS
                        inst.a  = negative ? source : zero
                        inst.b  = negative ? zero : source
                        return NoValue
                    }
                }
            }

            // Nothing the program declares is at address zero.
            if bits == 0 and
               (isObject(fact.op) or fact.op == .FuncAddress) and
               fact.imm <= Swag.S32.Max
            {
                return .numberOfConstant(.I8, inst.op == .Ne ? 1 : 0)
            }

            // `x == true` is `x`, and `x == false` the opposite comparison.
            let condition = fact.op == .ExtendU ? fact.a : a
            if fact.isBool and bits <= 1 and .facts[condition].result == .I8
            {
                if (inst.op == .Eq) == (bits == 1)
                {
                    return condition
                }

                return .invert(inst, condition)
            }

        case .LtU:
            if bits == 0
            {
                return .numberOfConstant(.I8, 0)
            }

            if bits == 1
            {
                inst.op = .Eq
                inst.b  = .constant(type, 0)
            }

        case .LeU:
            if bits == ones
            {
                return .numberOfConstant(.I8, 1)
            }

            inst.op = .LtU
            inst.b  = .constant(type, bits + 1)

        case .LtS:
            if bits == lowest
            {
                return .numberOfConstant(.I8, 0)
            }

            // The lane of a mask, which is `-1` or `0`, is below zero where its comparison holds.
            let widened = fact.op == .Neg ? .facts[fact.a] : fact
            if bits == 0 and fact.op == .Neg and widened.op == .ExtendU and .facts[widened.a].isBool
            {
                return widened.a
            }

        case .LeS:
            if bits == highest
            {
                return .numberOfConstant(.I8, 1)
            }

            inst.op = .LtS
            inst.b  = .constant(type, bits + #wrap 1)

        default:
            break
        }

        return NoValue
    }

    // Rewrites `inst` as the opposite of the condition `a`, when a comparison gives it.
    mtd invert(inst: *IrInst, a: u32)->u32
    {
        let fact  = .facts[a]
        let left  = traitsOf(fact.op) & .Compares ? .holderOf(fact.a) : NoValue
        let right = traitsOf(fact.op) & .Compares ? .holderOf(fact.b) : NoValue
        if left == NoValue or right == NoValue
        {
            return NoValue
        }

        var op = IrOp.Nop
        switch fact.op
        {
        case .Eq:  op = .Ne
        case .Ne:  op = .Eq
        case .EqF: op = .NeF
        case .NeF: op = .EqF
        case .LtS: op = .LeS
        case .LeS: op = .LtS
        case .LtU: op = .LeU
        case .LeU: op = .LtU
        default:   return NoValue
        }

        // The opposite of `a < b` is `b <= a`.
        let swaps = not (traitsOf(op) & .Commutes)
        inst.op   = op
        inst.type = fact.type
        inst.a    = swaps ? right : left
        inst.b    = swaps ? left : right
        return NoValue
    }
}

#[Swag.Inline]
{
    private func isObject(op: IrOp)->bool => op == .SlotAddress or op == .GlobalAddress
}

// Tells whether the bits of a float are those of a number that has all its digits.
private func isNormal(type: IrType, bits: u64)->bool
{
    let shift = type == .F64 ? 52_u32 : 23
    let most  = type == .F64 ? 2047_u64 : 255
    let power = bits >> shift & most
    return power != 0 and power != most
}

// Returns the bits of the exact inverse of a power of two, or zero for another number or when a product
// by it could round differently.
private func inverseOf(type: IrType, bits: u64)->u64
{
    let shift = type == .F64 ? 52_u32 : 23
    let most  = type == .F64 ? 2047_u64 : 255
    let power = bits >> shift & most
    if bits & ((1_u64 << shift) - 1) or power < 2 or power > most - 3
    {
        return 0
    }

    let sign = bits >> shift & (most + 1)
    return (sign | (most - 1 - power)) << shift
}
