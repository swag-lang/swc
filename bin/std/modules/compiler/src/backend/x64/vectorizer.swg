#global internal
#global namespace X64

using Core

// Tells how to write a vector operation.
struct VectorCode
{
    prefix: VexPrefix
    map:    VexMap
    opcode: u16
}

// Names the shapes of vector operations.
enum VectorShape: u8
{
    Constant        // The bits `imm` in every eight bytes, through the loop
    Broadcast       // The scalar `scalar` in every lane, through the loop
    Accumulator     // Partial results that `Accumulate` operations add to; starts with `scalar`
    Load            // Reads `from` lanes at address `address`, extended to `type`
    Store           // Writes `a` at address `address`, the low `from` of each lane; `b` is the mask of these bits
    Unary           // `code` on `a`
    Binary          // `code` on `a` and `b`
    Compare         // `code` on `a` and `b` with predicate `imm`
    Shift           // `code` on `a` by `imm`, with opcode extension `b`
    MulHigh         // High half of the 64-bit products of `a` and `b`, which is the same in every lane
    MulAdd          // `code` on the product of `a` and `b`, and on `c`
    Blend           // The lanes of `a` where mask `c` is set, those of `b` elsewhere
    Accumulate      // `code` on accumulator `a` and `b`
}

// Copies of each operation in one step of a vector loop, at most.
const MaxCopies = 4_u32

// Fields of an array element that a loop can treat alike, at most.
private const MaxFields = 4_u32

const VectorBytes = 32_u32

// Holds one operation on vectors of 32 bytes. The operands are indices of operations.
struct VectorOp
{
    shape:    VectorShape
    type:     IrType     // Type of a lane
    from:     IrType     // Type of a lane in memory
    isSigned: bool       // `Load`: the extension keeps the sign; `MulHigh`: the lanes are signed
    isRead:   bool       // Another operation has it as an operand
    isSplit:  bool       // `Accumulator`: the start counts once, not in every lane
    code:     VectorCode
    a:        u32 = NoValue
    b:        u32 = NoValue
    c:        u32 = NoValue
    address:  u32 = NoValue
    scalar:   u32 = NoValue
    imm:      u64
    fields:   u32     // Bit set of the fields it computes
    last:     u32     // Last operation that reads it
    regs:     [MaxCopies] Reg
    temp:     Reg     // `MulHigh`: a register it can change
}

// Holds one vector loop.
struct VectorLoop
{
    first:    u32     // Its operations in [[Body.vectorOps]]
    end:      u32
    copies:   u32     // Vectors that each operation works on
    clobbers: u32     // Registers it uses
}

// Returns the code of `op` on two vectors of `type`, with opcode zero when there is none.
func vectorCodeOf(op: IrOp, type: IrType)->VectorCode
{
    let size   = cast(u16, sizeLog2(type))
    let isWide = type == .F64
    switch op
    {
    case .Add:
        return VectorCode{.P66, .Op0F, size == 3 ? 0xD4 : 0xFC + size}

    case .Sub:
        return VectorCode{.P66, .Op0F, 0xF8 + size}

    case .And:
        return VectorCode{.P66, .Op0F, 0xDB}

    case .Or:
        return VectorCode{.P66, .Op0F, 0xEB}

    case .Xor:
        return VectorCode{.P66, .Op0F, 0xEF}

    case .AddF:
        return VectorCode{isWide ? .P66 : .None, .Op0F, 0x58}

    case .MulF:
        return VectorCode{isWide ? .P66 : .None, .Op0F, 0x59}

    case .SubF:
        return VectorCode{isWide ? .P66 : .None, .Op0F, 0x5C}

    case .DivF:
        return VectorCode{isWide ? .P66 : .None, .Op0F, 0x5E}

    case .Eq:
        return size == 3 ? VectorCode{.P66, .Op0F38, 0x29} : VectorCode{.P66, .Op0F, 0x74 + size}

    case .LtS:
        return size == 3 ? VectorCode{.P66, .Op0F38, 0x37} : VectorCode{.P66, .Op0F, 0x64 + size}

    case .Mul:
        switch type
        {
        case .I16: return VectorCode{.P66, .Op0F, 0xD5}
        case .I32: return VectorCode{.P66, .Op0F38, 0x40}
        default:   return VectorCode{}
        }

    default:
        return VectorCode{}
    }
}

// Returns the code of the minimum or the maximum of two vectors of `type`, with opcode zero when
// there is none.
func extremumCodeOf(type: IrType, isSigned, isMax: bool)->VectorCode
{
    switch type
    {
    case .F32:
        return VectorCode{.None, .Op0F, isMax ? 0x5F : 0x5D}

    case .F64:
        return VectorCode{.P66, .Op0F, isMax ? 0x5F : 0x5D}

    case .I8:
        if isSigned
        {
            return VectorCode{.P66, .Op0F38, isMax ? 0x3C : 0x38}
        }

        return VectorCode{.P66, .Op0F, isMax ? 0xDE : 0xDA}

    case .I16:
        if isSigned
        {
            return VectorCode{.P66, .Op0F, isMax ? 0xEE : 0xEA}
        }

        return VectorCode{.P66, .Op0F38, isMax ? 0x3E : 0x3A}

    case .I32:
        return VectorCode{.P66, .Op0F38, (isMax ? 0x3D_u16 : 0x39) + (isSigned ? 0_u16 : 2)}

    default:
        return VectorCode{}
    }
}

// Returns the opcode of a fused operation on vectors, `dst = a * dst + b`. The scalar one is next.
func mulAddCodeOf(form: InstForm)->u16
{
    switch form
    {
    case .MulSub:    return 0xAA
    case .NegMulAdd: return 0xAC
    default:         return 0xA8
    }
}

// Returns `bits`, a lane of type `type`, repeated over eight bytes.
func repeatLane(type: IrType, bits: u64)->u64
{
    switch sizeLog2(type)
    {
    case 0:  return (bits & 0xFF) * 0x0101_0101_0101_0101
    case 1:  return (bits & 0xFFFF) * 0x0001_0001_0001_0001
    case 2:  return (bits & 0xFFFF_FFFF) * 0x0000_0001_0000_0001
    default: return bits
    }
}

// Tells how a value of a loop changes from one iteration to the next.
private enum FactKind: u8
{
    None          // Not computed yet
    Invariant     // The same in every iteration
    Linear        // Grows by `step`
    Vector        // Operation `index` computes it
    Partial       // What accumulator `index` holds after `phase` operations
}

// Holds a scalar known before the loop, folded as far as possible.
private struct Known
{
    kind:    KnownKind
    value:   u32
    bits:    u64         // The constant, sign-extended
    address: Address     // The place, without a base value nor an index
}

private enum KnownKind: u8
{
    Value
    Constant
    Place     // An address in a slot or in the module data
}

private struct Fact
{
    kind:   FactKind
    defs:   u32     // Instructions of the loop that write it
    uses:   u32     // Operands of the loop that read it
    index:  u32
    phase:  u32
    field:  u32     // Field that a vector computes
    step:   s64
    grows:  u32      // An induction value: position of the instruction that makes it grow, plus one
    needed: bool     // Its first value is computed before the loop
    start:  Known
}

// Gathers the accesses whose distance is known: they differ by their offset only.
private struct AccessGroup
{
    address: Address     // Address of the first one
    step:    u32         // Bytes from one iteration to the next
    start:   Address     // The same address in the first iteration, without an index
}

private struct Access
{
    op:      u32
    group:   u32
    disp:    s64     // Offset from the address of the group
    isStore: bool
    at:      [MaxFields] u32     // Instruction that reads or writes each field
}

// Requires that value `source`, extended by an instruction, does not wrap during the loop.
private struct ExtendGuard
{
    source:   u32
    step:     s64
    isSigned: bool
}

private struct Accumulated
{
    value: u32            // The value carried from one iteration to the next
    phase: u32            // Operations so far
    group: VectorCode     // Operation that merges two partial results
}

// Stands, as the target of a jump, for the scalar loop that finishes the work.
private const ScalarLoop = 0x7FFF_FFFF_u32

// Marks the target of a jump as an index of the new blocks.
private const IsNew = 0x8000_0000_u32

// Turns the innermost loops that work on arrays into loops on vectors.
//
// The scalar loop stays, to run the last iterations and those of a run that is too short or whose
// arrays overlap. The vector loop comes before it:
//
// ```text
// guards     compute the number of iterations, and jump to the scalar loop when something is wrong
// setup      fill the vectors that live through the loop
// step       work on `lanes * copies` iterations, and again
// totals     reduce the accumulators, then go to the scalar loop or past it
// ```
//
// When the elements of the arrays have several fields, and the loop does the same work on each, the
// fields are the lanes: three vectors hold eight elements of three floats.
//
// It never changes a result: an operation on floats keeps its order, so that a sum of floats stays
// scalar.
struct Vectorizer
{
    private
    {
        target:   maybe *Body
        facts:    Array!{Fact}
        touched:  Array!{u32}     // Values whose fact is not empty
        growing:  Array!{u32}     // Induction values
        groups:   Array!{AccessGroup}
        accesses: Array!{Access}
        guards:   Array!{ExtendGuard}
        totals:   Array!{Accumulated}
        insts:    Array!{Inst}      // The new instructions
        blocks:   Array!{Block}     // The new blocks
        entries:  Array!{u32}       // New index of each block, for a jump from outside its loop
        moved:    Array!{u32}       // New position of each instruction
        fresh:    Array!{u32}       // New blocks written here
        block:    u32               // Loop being converted
        first:    u32               // Its instructions
        end:      u32
        firstOp:  u32
        fields:   u32     // Fields of an element
        field:    u32     // Field that the current instruction works on, or `NoValue`
        stride:   u32     // Fields that the addresses suggest, or zero
        hasStore: bool

        // Control of the loop
        counter:        u32
        limit:          u32     // Value it is compared to, or `NoValue` for `limitImm`
        limitImm:       u64
        type:           IrType
        isSigned:       bool
        isInclusive:    bool
        isRanged:       bool     // The counter must start below the limit
        needsScalar:    bool     // The scalar loop must run last
        isScalarUsed:   bool
        depth:          u32
        firstTemporary: u32     // First value added here
    }
}

impl Vectorizer
{
    // Converts the loops of `body`, whose instructions were folded.
    mtd run(body: *Body)
    {
        .target         = body
        .firstTemporary = cast(u32, body.values.count)
        var isStarted = false
        for k in body.blocks.count
        {
            let index = cast(u32, k)
            if .isCandidate(index) and (.analyze(index, 1) or (.stride and .analyze(index, .stride)))
            {
                if not isStarted
                {
                    isStarted = true
                    .insts.clear()
                    .blocks.clear()
                    .fresh.clear()
                    .entries.clear()
                    .moved.clear()
                    .moved.resize(body.insts.count)
                    for i in index
                    {
                        .appendBlock(i, NoValue)
                    }
                }

                let entry  = cast(u32, .blocks.count)
                let copies = Math.max(.fields, 2)
                if .build(copies) or (.fields != 3 and .build(copies / 2))
                {
                    .appendLoop(index, entry)
                    continue
                }
            }

            if isStarted
            {
                .appendBlock(index, NoValue)
            }
        }

        if isStarted
        {
            .finish()
        }
    }
}

// Analysis.
private impl Vectorizer
{
    #[Swag.Inline]
    {
        mtd const body()->*Body => unwrap .target
        mtd lastInst()->*Inst   => ref .insts[.insts.count - 1]
        mtd lastBlock()->*Block => ref .blocks[.blocks.count - 1]
    }

    // Returns whether `block` is a loop of one block.
    mtd isCandidate(block: u32)->bool
    {
        const MaxInstructions = 400_u32

        let info = .body().blocks[block]
        let last = ref .body().insts[info.end - 1]
        return last.op == .Branch and
               (last.flags & .Fused) == .Fused and
               last.a != last.b and
               (last.a == block or last.b == block) and
               info.end - info.first <= MaxInstructions
    }

    // Finds the operations of loop `block`, whose elements have `fields` fields.
    mtd analyze(block, fields: u32)->bool
    {
        for value in .touched
        {
            .facts[value] = Fact{}
        }

        .touched.clear()
        .growing.clear()
        .groups.clear()
        .accesses.clear()
        .guards.clear()
        .totals.clear()
        .facts.resize(.body().values.count)
        .block       = block
        .first       = .body().blocks[block].first
        .end         = .body().blocks[block].end
        .depth       = .body().blocks[block].depth
        .firstOp     = cast(u32, .body().vectorOps.count)
        .fields      = fields
        .stride      = 0
        .hasStore    = false
        .needsScalar = false
        if not .countReferences() or not .findCount()
        {
            return false
        }

        if fields > 1
        {
            .findGroups()
        }

        for i in .first until .end - 1
        {
            let inst = ref .body().insts[i]
            if inst.op == .Nop or ((inst.flags & .Fused) and inst.op != .Select)
            {
                continue
            }

            if inst.dst != NoValue and .facts[inst.dst].grows == i + 1
            {
                continue
            }

            .field = fields == 1 ? 0 : NoValue
            if not .classify(inst, i)
            {
                .body().vectorOps.resize(.firstOp)
                return false
            }
        }

        if .body().vectorOps.count == .firstOp or
           not .checkResults() or
           not .haveSameSize() or
           not .haveAllFields()
        {
            .body().vectorOps.resize(.firstOp)
            return false
        }

        return true
    }

    // Counts the definitions and the uses inside the loop, and finds the induction values.
    mtd countReferences()->bool
    {
        for i in .first until .end
        {
            let inst = ref .body().insts[i]
            switch inst.op
            {
            case .Call, .CallHost, .CallIndirect, .MemCopy, .MemZero, .Prefetch:
                return false

            case .AtomicLoad, .AtomicStore, .AtomicAdd, .AtomicAnd, .AtomicOr,
                 .AtomicXor, .AtomicExchange, .AtomicCompare, .Vector:
                return false

            case .DivS, .DivU, .RemS, .RemU:
                if not (inst.flags & .ImmB) or (inst.type != .I32 and inst.type != .I16)
                {
                    return false
                }

            case .Store:
                .hasStore = true

            default:
                break
            }

            if inst.op == .Nop or ((inst.flags & .Fused) and inst.op != .Branch and inst.op != .Select)
            {
                continue
            }

            var uses: UseList
            .body().collectUses(inst, ref uses)
            for u in uses.count
            {
                .touch(uses.items[u])
                .facts[uses.items[u]].uses += 1
            }

            if inst.dst == NoValue
            {
                continue
            }

            .touch(inst.dst)
            let fact = ref .facts[inst.dst]
            fact.defs += 1
            if fact.defs > 1
            {
                return false
            }

            let isSum = inst.op == .Add and (inst.flags & .ImmB) and inst.a == inst.dst
            if isSum and (inst.type == .I32 or inst.type == .I64)
            {
                fact.kind  = .Linear
                fact.step  = cast #bit(s64, inst.imm)
                fact.grows = i + 1
                .growing.add(inst.dst)
            }
        }

        return true
    }

    mtd touch(value: u32)
    {
        let fact = ref .facts[value]
        if not fact.defs and not fact.uses
        {
            .touched.add(value)
        }
    }

    // Finds what the loop counts, and up to what.
    mtd findCount()->bool
    {
        let last    = ref .body().insts[.end - 1]
        let compare = ref .body().insts[last.c]
        if compare.flags & (.MemA | .MemB)
        {
            return false
        }

        let hasImm    = (compare.flags & .ImmB) == .ImmB
        let isSwapped = (compare.flags & .Swapped) == .Swapped
        let isSecond  = not hasImm and .isCounter(compare.b, last.c)
        .counter  = isSecond ? compare.b : compare.a
        .limit    = hasImm ? NoValue : isSecond ? compare.a : compare.b
        .limitImm = compare.imm
        .type     = compare.type
        if not .isCounter(.counter, last.c) or (.limit != NoValue and .facts[.limit].defs)
        {
            return false
        }

        // Read the condition as what holds when the loop goes on.
        let isFirst    = isSecond == isSwapped
        let isPositive = (last.a == .block) != ((last.flags & .Invert) == .Invert)
        .isRanged = true
        switch compare.op
        {
        case .LtS, .LtU:
            .isSigned    = compare.op == .LtS
            .isInclusive = not isFirst
            if isFirst != isPositive
            {
                return false
            }

        case .LeS, .LeU:
            .isSigned    = compare.op == .LeS
            .isInclusive = isFirst
            if isFirst != isPositive
            {
                return false
            }

        case .Eq, .Ne:
            .isSigned    = false
            .isRanged    = false
            .isInclusive = false
            if (compare.op == .Ne) != isPositive
            {
                return false
            }

        default:
            return false
        }

        // Past the greatest integer, the counter would start again.
        if .isInclusive
        {
            let greatest = zeroExtend(.type, Swag.U64.Max) >> (.isSigned ? 1_u32 : 0)
            return .limit == NoValue and zeroExtend(.type, .limitImm) != greatest
        }

        return true
    }

    // Returns whether `value` grows by one before position `at`.
    mtd isCounter(value, at: u32)->bool
    {
        let fact = ref .facts[value]
        return fact.grows and fact.step == 1 and fact.grows <= at
    }

    // Returns what is known of `value` where instruction `at` reads it.
    mtd factOf(value, at: u32)->Fact
    {
        let fact = ref .facts[value]
        if not fact.defs
        {
            return Fact{kind: .Invariant}
        }

        if fact.grows and at >= fact.grows
        {
            return Fact{}
        }

        // Read before the loop writes it: it comes from the previous iteration.
        if fact.kind == .None and .body().values[value].defs > 1
        {
            let type = .body().values[value].type
            fact.kind  = .Partial
            fact.index = .addOp(VectorOp{shape: .Accumulator, type: type, scalar: value, imm: .totals.count})
            .totals.add(Accumulated{value: value})
        }

        return deref fact
    }

    // Returns the operation `op`, which another field may have added.
    mtd addOp(op: VectorOp)->u32
    {
        let index = .findOp(op)
        if index != NoValue
        {
            .body().vectorOps[index].fields |= 1_u32 << .field
            return index
        }

        .body().vectorOps.add(op)
        if .field != NoValue
        {
            .body().vectorOps.backPtr().fields = 1_u32 << .field
        }

        return cast(u32, .body().vectorOps.count - 1)
    }

    mtd findOp(op: VectorOp)->u32
    {
        if .fields == 1 or .field == NoValue
        {
            return NoValue
        }

        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let other = ref .body().vectorOps[i]
            if other.shape == op.shape and
               other.type == op.type and
               other.code.opcode == op.code.opcode and
               other.code.map == op.code.map and
               other.code.prefix == op.code.prefix and
               other.a == op.a and
               other.b == op.b and
               other.c == op.c and
               other.scalar == op.scalar and
               other.imm == op.imm and
               op.shape != .Load and
               op.shape != .Store and
               not (other.fields & 1_u32 << .field)
            {
                return i
            }
        }

        return NoValue
    }

    // Makes the current instruction work on `field`. Returns false when it already mixes another.
    mtd setField(field: u32)->bool
    {
        if .field == NoValue
        {
            .field = field
        }

        return .field == field
    }

    mtd constantOp(type: IrType, bits: u64)->u32
    {
        let pattern = repeatLane(type, bits)
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let op = ref .body().vectorOps[i]
            if op.shape == .Constant and op.imm == pattern and sizeLog2(op.type) == sizeLog2(type)
            {
                return i
            }
        }

        return .addOp(VectorOp{shape: .Constant, type: type, imm: pattern})
    }

    mtd broadcastOp(type: IrType, value: u32)->u32
    {
        var bits: u64
        if .body().constantOf(value, ref bits)
        {
            return .constantOp(type, bits)
        }

        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let op = ref .body().vectorOps[i]
            if op.shape == .Broadcast and op.scalar == value and sizeLog2(op.type) == sizeLog2(type)
            {
                return i
            }
        }

        return .addOp(VectorOp{shape: .Broadcast, type: type, scalar: value})
    }

    // Returns the operation that gives `value` in vectors of `type`, or `NoValue`.
    mtd operand(value: u32, type: IrType, at: u32)->u32
    {
        let fact = .factOf(value, at)
        switch fact.kind
        {
        case .Invariant:
            return .broadcastOp(type, value)

        case .Vector:
            if not .setField(fact.field)
            {
                return NoValue
            }

            let op = ref .body().vectorOps[fact.index]
            op.isRead = true
            return sizeLog2(op.type) == sizeLog2(type) ? fact.index : NoValue

        default:
            return NoValue
        }
    }

    // Returns the operation that gives the second operand of `inst`.
    mtd secondOperand(inst: *const Inst, at: u32)->u32
    {
        if inst.flags & .ImmB
        {
            return .constantOp(inst.type, inst.imm)
        }

        return (inst.flags & .MemB) ? .loadOp(inst.c, inst.type, at) : .operand(inst.b, inst.type, at)
    }

    mtd firstOperand(inst: *const Inst, at: u32)->u32
    {
        return (inst.flags & .MemA) ? .loadOp(inst.c, inst.type, at) : .operand(inst.a, inst.type, at)
    }

    mtd setVector(value, op: u32)->bool
    {
        let fact = ref .facts[value]
        fact.kind  = .Vector
        fact.index = op
        fact.field = .field
        return op != NoValue
    }

    mtd classify(inst: *const Inst, at: u32)->bool
    {
        switch inst.op
        {
        case .Store:
            return .classifyStore(inst, at)

        case .Copy:
            let source = .factOf(inst.a, at)
            let fact   = ref .facts[inst.dst]
            fact.kind  = source.kind
            fact.index = source.index
            fact.phase = source.phase
            fact.field = source.field
            fact.step  = source.step
            return source.kind != .None

        case .Select:
            return .classifySelect(inst, at)

        case .Load:
            if .addressStep(inst.c, at) == 0 and not .hasStore
            {
                .facts[inst.dst].kind = .Invariant
                return true
            }

            return .setVector(inst.dst, .loadOp(inst.c, inst.type, at))

        default:
            break
        }

        if inst.op >= .DivS and inst.op <= .RemU
        {
            return .classifyDivision(inst, at)
        }

        let traits = traits(inst.op)
        if not (traits & .Pure) or (traits & .Compare)
        {
            return false
        }

        if inst.flags & (.MemA | .MemB)
        {
            return .classifyVector(inst, at)
        }

        // Without a vector among its operands, a value is the same everywhere or grows steadily.
        var uses:     UseList
        var isVector: bool
        var isLinear: bool
        .body().collectUses(inst, ref uses)
        for u in uses.count
        {
            switch .factOf(uses.items[u], at).kind
            {
            case .None:             return false
            case .Vector, .Partial: isVector = true
            case .Linear:           isLinear = true
            case .Invariant:        break
            }
        }

        if isVector
        {
            return .classifyVector(inst, at)
        }

        .facts[inst.dst].kind = isLinear ? .Linear : .Invariant
        return not isLinear or .classifyLinear(inst, at)
    }

    // Finds how much a sum of values that grow steadily grows itself.
    mtd classifyLinear(inst: *const Inst, at: u32)->bool
    {
        let fact   = ref .facts[inst.dst]
        let hasImm = (inst.flags & .ImmB) == .ImmB
        switch inst.op
        {
        case .SlotAddress:
            fact.step = .addressStep(inst.c, at)
            return true

        case .Add:
            fact.step = .factOf(inst.a, at).step + (hasImm ? 0 : .factOf(inst.b, at).step)

        case .Sub:
            fact.step = .factOf(inst.a, at).step - (hasImm ? 0 : .factOf(inst.b, at).step)

        case .Mul:
            if not hasImm
            {
                return false
            }

            fact.step = .factOf(inst.a, at).step * #wrap cast #bit(s64, inst.imm)

        case .Shl:
            if not hasImm
            {
                return false
            }

            fact.step = .factOf(inst.a, at).step << cast(u32, inst.imm)

        case .Truncate:
            fact.step = .factOf(inst.a, at).step

        case .ExtendS, .ExtendU:
            let step     = .factOf(inst.a, at).step
            let isSigned = inst.op == .ExtendS
            if .body().values[inst.a].type != .I32 or inst.type != .I64 or step < 0
            {
                return false
            }

            // The test of the loop keeps the counter itself in its range.
            fact.step = step
            if inst.a != .counter or not .isRanged or isSigned != .isSigned
            {
                .guards.add(ExtendGuard{inst.a, step, isSigned})
            }

            return true

        default:
            return false
        }

        if inst.type != .I32 and inst.type != .I64
        {
            return false
        }

        fact.step = signExtend(inst.type, cast #bit(u64, fact.step))
        return true
    }

    // Returns the bytes address `index` moves by at each iteration, or a negative number when unknown.
    mtd addressStep(index, at: u32)->s64
    {
        let address = .body().addresses[index]
        var step    = 0_s64
        if address.kind == .Value
        {
            let fact = .factOf(address.base, at)
            switch fact.kind
            {
            case .Invariant: break
            case .Linear:    step = fact.step
            default:         return -1
            }
        }

        if address.index != NoValue
        {
            let fact = .factOf(address.index, at)
            switch fact.kind
            {
            case .Invariant: break
            case .Linear:    step += fact.step << address.scale
            default:         return -1
            }
        }

        return step
    }

    // Finds the groups before the operations, with the lowest address of each: the first field.
    mtd findGroups()
    {
        for i in .first until .end - 1
        {
            let inst = ref .body().insts[i]
            if inst.op != .Load and inst.op != .Store and not (inst.flags & (.MemA | .MemB))
            {
                continue
            }

            let address = .body().addresses[inst.c]
            let group   = ref .groups[.groupOf(address, 0)]
            group.address.disp = Math.min(group.address.disp, address.disp)
        }
    }

    // Returns the group of an address, which it creates when needed.
    mtd groupOf(address: Address, step: u32)->u32
    {
        var group = 0_u32
        while group < .groups.count
        {
            let known = ref .groups[group].address
            if known.kind == address.kind and
               known.base == address.base and
               known.index == address.index and
               known.scale == address.scale
            {
                break
            }

            group += 1
        }

        if group == .groups.count
        {
            .groups.add(AccessGroup{address: address, step: step})
        }

        return group
    }

    // Returns the operation that reads or writes address `index`, or `NoValue`.
    mtd accessOp(op: VectorOp, index, at: u32)->u32
    {
        // The address must move by one element at each iteration.
        let isStore = op.shape == .Store
        let size    = 1_u32 << sizeLog2(op.from)
        let step    = .addressStep(index, at)
        if step != size * .fields
        {
            if .fields == 1 and step > size and step <= size * MaxFields and not (step & (size - 1))
            {
                .stride = cast(u32, step) >> sizeLog2(op.from)
            }

            return NoValue
        }

        let address = .body().addresses[index]
        let group   = .groupOf(address, cast(u32, step))
        let known   = ref .groups[group]
        var disp    = address.disp - known.address.disp
        if .fields > 1
        {
            let field = cast(u32, disp % step) >> sizeLog2(op.from)
            if (disp & (size - 1)) or not .setField(field)
            {
                return NoValue
            }

            disp       -= field * size
            known.step = cast(u32, step)

            // Another field may have added the operation.
            for ref access in .accesses
            {
                let other = ref .body().vectorOps[access.op]
                if access.group == group and
                   access.disp == disp and
                   access.isStore == isStore and
                   other.from == op.from and
                   other.a == op.a and
                   not (other.fields & 1_u32 << field)
                {
                    other.fields     |= 1_u32 << field
                    access.at[field] = at
                    return access.op
                }
            }
        }

        let result = .addOp(op)
        .accesses.add(Access{result, group, disp, isStore})
        .accesses.backPtr().at[.field] = at
        return result
    }

    mtd loadOp(address: u32, type: IrType, at: u32)->u32
    {
        return .accessOp(VectorOp{shape: .Load, type: type, from: type}, address, at)
    }

    mtd classifyStore(inst: *const Inst, at: u32)->bool
    {
        let value = .storedOperand(inst, at)
        if value == NoValue
        {
            return .classifyNarrowStore(inst, at)
        }

        let store = VectorOp{shape: .Store, type: inst.type, from: inst.type, a: value}
        return .accessOp(store, inst.c, at) != NoValue
    }

    // Stores the low bits of lanes that are wider than the elements in memory.
    mtd classifyNarrowStore(inst: *const Inst, at: u32)->bool
    {
        if inst.flags & .ImmB
        {
            return false
        }

        let fact = .factOf(inst.b, at)
        if fact.kind != .Vector or not .setField(fact.field)
        {
            return false
        }

        let op   = ref .body().vectorOps[fact.index]
        let type = op.type
        if isFloat(type) or
           isFloat(inst.type) or
           sizeLog2(type) <= sizeLog2(inst.type) or
           (type == .I64 and inst.type != .I32)
        {
            return false
        }

        // Taking one half of the bits of a pair of lanes needs no mask.
        op.isRead = true
        let mask  = type == .I64 ? NoValue : .constantOp(type, Swag.U64.Max >> (64 - (8_u32 << sizeLog2(inst.type))))
        let store = VectorOp{shape: .Store, type: type, from: inst.type, a: fact.index, b: mask}
        return .accessOp(store, inst.c, at) != NoValue
    }

    mtd storedOperand(inst: *const Inst, at: u32)->u32
    {
        return (inst.flags & .ImmB) ? .constantOp(inst.type, inst.imm) : .operand(inst.b, inst.type, at)
    }

    mtd classifyVector(inst: *const Inst, at: u32)->bool
    {
        switch inst.op
        {
        case .ExtendS, .ExtendU:
            return .classifyExtension(inst, at)

        case .Truncate:

            // The lanes keep all the bits, and only a store can take the low ones.
            let fact = .factOf(inst.a, at)
            if (inst.flags & .MemA) or fact.kind != .Vector or not .setField(fact.field)
            {
                return false
            }

            .body().vectorOps[fact.index].isRead = true
            return .setVector(inst.dst, fact.index)

        case .Shl, .ShrS, .ShrU:
            let size = cast(u16, sizeLog2(inst.type))
            if not (inst.flags & .ImmB) or not size or (size == 3 and inst.op == .ShrS)
            {
                return false
            }

            let a = .operand(inst.a, inst.type, at)
            return a != NoValue and .setVector(inst.dst, .shiftOp(inst.op, inst.type, a, inst.imm))

        case .Neg:
            let a = .operand(inst.a, inst.type, at)
            return a != NoValue and .addBinary(inst.dst, inst.type, .Sub, .constantOp(inst.type, 0), a)

        case .Not:
            let a = .operand(inst.a, inst.type, at)
            return a != NoValue and .addBinary(inst.dst, inst.type, .Xor, a, .constantOp(inst.type, Swag.U64.Max))

        case .NegF:
            let a    = .operand(inst.a, inst.type, at)
            let sign = inst.type == .F64 ? 0x8000_0000_0000_0000_u64 : 0x8000_0000
            return a != NoValue and .addBinary(inst.dst, inst.type, .Xor, a, .constantOp(inst.type, sign))

        case .SqrtF:
            return .addUnary(inst, inst.type, VectorCode{inst.type == .F64 ? .P66 : .None, .Op0F, 0x51}, at)

        case .IntToFloatS:
            return inst.type == .F32 and .addUnary(inst, .I32, VectorCode{.None, .Op0F, 0x5B}, at)

        case .FloatToIntS:
            return inst.type == .I32 and .addUnary(inst, .F32, VectorCode{.PF3, .Op0F, 0x5B}, at)

        case .AddF, .SubF, .MulF, .DivF:
            if inst.form != .None
            {
                return .classifyMulAdd(inst, at)
            }

        case .Add, .Sub, .Mul, .And, .Or, .Xor:
            break

        default:
            return false
        }

        // An accumulator takes the other operand.
        if not (inst.flags & .MemA)
        {
            let left = .factOf(inst.a, at)
            if left.kind == .Partial
            {
                return .accumulate(inst, left, .secondOperand(inst, at))
            }
        }

        if not (inst.flags & (.ImmB | .MemB))
        {
            let right = .factOf(inst.b, at)
            if right.kind == .Partial
            {
                return (traits(inst.op) & .Commutes) and .accumulate(inst, right, .operand(inst.a, inst.type, at))
            }
        }

        let a = .firstOperand(inst, at)
        let b = .secondOperand(inst, at)
        return a != NoValue and b != NoValue and .addBinary(inst.dst, inst.type, inst.op, a, b)
    }

    // Divides by a constant like the scalar code: through the high half of a product.
    mtd classifyDivision(inst: *const Inst, at: u32)->bool
    {
        let type = inst.type
        if (inst.flags & .MemA) or .factOf(inst.a, at).kind != .Vector
        {
            return false
        }

        let a = .operand(inst.a, type, at)
        if a == NoValue
        {
            return false
        }

        let isSigned = inst.op == .DivS or inst.op == .RemS
        let bits     = 8_u32 << sizeLog2(type)
        let divisor  = isSigned ? cast #bit (u64, signExtend(type, inst.imm)) : zeroExtend(type, inst.imm)
        if isSigned and (divisor == 1 or divisor == Swag.U64.Max)
        {
            return false
        }

        let magic    = isSigned ? signedMagic(divisor, bits) : unsignedMagic(divisor, bits)
        let factor   = .constantOp(type, magic.factor)
        var quotient = type == .I32
                       ? .addOp(VectorOp{shape: .MulHigh, type: type, isSigned: isSigned, a: a, b: factor})
                       : .addOp(VectorOp{shape: .Binary, type: type, code: VectorCode{.P66, .Op0F, isSigned ? 0xE5 : 0xE4}, a: a, b: factor})
        if isSigned
        {
            let isDivisorNegative = cast #bit (s64, divisor) < 0
            let isFactorNegative  = signExtend(type, magic.factor) < 0
            if isDivisorNegative != isFactorNegative
            {
                quotient = .binaryOp(isFactorNegative ? .Add : .Sub, type, quotient, a)
            }

            quotient = .shiftOp(.ShrS, type, quotient, magic.shift)

            // Add one to a negative quotient, to round toward zero.
            quotient = .binaryOp(.Add, type, quotient, .shiftOp(.ShrU, type, quotient, bits - 1))
        }
        else if magic.needsAdd
        {
            // ((n - high) / 2 + high) >> (shift - 1)
            let half = .shiftOp(.ShrU, type, .binaryOp(.Sub, type, a, quotient), 1)
            quotient = .shiftOp(.ShrU, type, .binaryOp(.Add, type, half, quotient), magic.shift - 1)
        }
        else
        {
            quotient = .shiftOp(.ShrU, type, quotient, magic.shift)
        }

        if inst.op == .RemS or inst.op == .RemU
        {
            quotient = .binaryOp(.Sub, type, a, .binaryOp(.Mul, type, quotient, .constantOp(type, divisor)))
        }

        return .setVector(inst.dst, quotient)
    }

    mtd binaryOp(op: IrOp, type: IrType, a, b: u32)->u32
    {
        return .addOp(VectorOp{shape: .Binary, type: type, code: vectorCodeOf(op, type), a: a, b: b})
    }

    // Shifts each lane of `a` by `amount` bits.
    mtd shiftOp(op: IrOp, type: IrType, a: u32, amount: u64)->u32
    {
        let field = op == .Shl ? 6_u32 : op == .ShrS ? 4 : 2
        let code  = VectorCode{.P66, .Op0F, 0x70 + cast(u16, sizeLog2(type))}
        return amount == 0 ? a : .addOp(VectorOp{shape: .Shift, type: type, code: code, a: a, b: field, imm: amount})
    }

    mtd classifyMulAdd(inst: *const Inst, at: u32)->bool
    {
        let a      = .operand(inst.a, inst.type, at)
        let b      = (inst.flags & .MemB) ? .loadOp(inst.c, inst.type, at) : .operand(inst.c, inst.type, at)
        let addend = .operand(inst.b, inst.type, at)
        let code   = VectorCode{.P66, .Op0F38, mulAddCodeOf(inst.form)}
        return a != NoValue and
               b != NoValue and
               addend != NoValue and
               .setVector(inst.dst, .addOp(VectorOp{shape: .MulAdd, type: inst.type, code: code, a: a, b: b, c: addend}))
    }

    mtd addBinary(dst: u32, type: IrType, op: IrOp, a, b: u32)->bool
    {
        let code = vectorCodeOf(op, type)
        return code.opcode != 0 and .setVector(dst, .addOp(VectorOp{shape: .Binary, type: type, code: code, a: a, b: b}))
    }

    mtd addUnary(inst: *const Inst, from: IrType, code: VectorCode, at: u32)->bool
    {
        if .body().values[inst.a].type != from
        {
            return false
        }

        let a = .operand(inst.a, from, at)
        return a != NoValue and .setVector(inst.dst, .addOp(VectorOp{shape: .Unary, type: inst.type, code: code, a: a}))
    }

    // An extension belongs to the load it follows.
    mtd classifyExtension(inst: *const Inst, at: u32)->bool
    {
        let from     = .body().values[inst.a].type
        let isSigned = inst.op == .ExtendS
        if inst.flags & .MemA
        {
            let index = .loadOp(inst.c, from, at)
            if index == NoValue
            {
                return false
            }

            .body().vectorOps[index].type     = inst.type
            .body().vectorOps[index].isSigned = isSigned
            return .setVector(inst.dst, index)
        }

        let fact = .factOf(inst.a, at)
        if fact.kind != .Vector
        {
            return false
        }

        let op = ref .body().vectorOps[fact.index]
        if op.shape != .Load or op.from != from
        {
            return false
        }

        if op.type != op.from
        {
            return op.type == inst.type and op.isSigned == isSigned and .setVector(inst.dst, fact.index)
        }

        if op.isRead
        {
            return false
        }

        op.type     = inst.type
        op.isSigned = isSigned
        return .setVector(inst.dst, fact.index)
    }

    // Adds operand `b` of `inst` to the accumulator of `partial`.
    mtd accumulate(inst: *const Inst, partial: Fact, b: u32)->bool
    {
        if traits(inst.op) & .Float or inst.op == .Mul or b == NoValue
        {
            return false
        }

        let isSplit = inst.op == .Add or inst.op == .Sub or inst.op == .Xor
        return .addPartial(inst.dst, inst.type, partial, b, vectorCodeOf(inst.op, inst.type), vectorCodeOf(inst.op == .Sub ? .Add : inst.op, inst.type), isSplit)
    }

    mtd addPartial(dst: u32, type: IrType, partial: Fact, b: u32, code, group: VectorCode, isSplit: bool)->bool
    {
        let op    = ref .body().vectorOps[partial.index]
        let total = ref .totals[op.imm]
        if .fields > 1 or
           b == NoValue or
           not code.opcode or
           not group.opcode or
           type != op.type or
           partial.phase != total.phase
        {
            return false
        }

        if not total.phase
        {
            total.group = group
            op.code     = group
            op.isSplit  = isSplit
        }
        else if total.group.opcode != group.opcode or total.group.map != group.map
        {
            return false
        }

        total.phase += 1
        let fact = ref .facts[dst]
        fact.kind  = .Partial
        fact.index = partial.index
        fact.phase = total.phase
        discard .addOp(VectorOp{shape: .Accumulate, type: type, code: code, a: partial.index, b: b})
        return true
    }

    mtd classifySelect(inst: *const Inst, at: u32)->bool
    {
        if not (inst.flags & .Fused)
        {
            return false
        }

        let compare  = ref .body().insts[inst.c]
        let position = inst.c
        let isFloat  = (traits(compare.op) & .Float) == .Float
        let isBelow  = compare.op == .LtS or
                       compare.op == .LtU or
                       compare.op == .LtF or
                       compare.op == .LeS or
                       compare.op == .LeU
        let isSigned = compare.op == .LtS or compare.op == .LeS

        // `x < y ? x : y`, with an accumulator on one side.
        let hasPlain = not (compare.flags & (.MemA | .MemB | .ImmB | .Swapped))
        if isBelow and hasPlain and inst.type == compare.type
        {
            let isSame    = inst.a == compare.a and inst.b == compare.b
            let isCrossed = inst.a == compare.b and inst.b == compare.a
            if isSame or isCrossed
            {
                let isMax = isSame == ((inst.flags & .Invert) == .Invert)
                let code  = extremumCodeOf(inst.type, isSigned, isMax)
                let left  = .factOf(inst.a, at)
                let right = .factOf(inst.b, at)
                if left.kind == .Partial or right.kind == .Partial
                {
                    let isLeft  = left.kind == .Partial
                    let partial = isLeft ? left : right
                    let other   = .operand(isLeft ? inst.b : inst.a, inst.type, at)
                    return not isFloat and .addPartial(inst.dst, inst.type, partial, other, code, code, false)
                }
            }
        }

        var x = .firstOperand(compare, position)
        var y = .secondOperand(compare, position)
        let a = .operand(inst.a, inst.type, at)
        let b = .operand(inst.b, inst.type, at)
        if x == NoValue or
           y == NoValue or
           a == NoValue or
           b == NoValue or
           sizeLog2(inst.type) != sizeLog2(compare.type)
        {
            return false
        }

        if compare.flags & .Swapped
        {
            let other = x
            x = y
            y = other
        }

        let isInverse = (inst.flags & .Invert) == .Invert
        let isExact   = not isFloat or compare.op == .LtF
        if isBelow and
           isExact and
           inst.type == compare.type and
           ((a == x and b == y) or (a == y and b == x))
        {
            // The machine gives the second operand when they are equal or not ordered.
            let isMax = (a == x) == isInverse
            let code  = extremumCodeOf(inst.type, isSigned, isMax)
            if code.opcode
            {
                let least = VectorOp{shape: .Binary, type: inst.type, code: code, a: isMax ? y : x, b: isMax ? x : y}
                return .setVector(inst.dst, .addOp(least))
            }
        }

        var isOpposite: bool
        let mask = .compareOp(compare.op, compare.type, x, y, ref isOpposite)
        if mask == NoValue
        {
            return false
        }

        let isKept = isOpposite == isInverse
        let blend  = VectorOp{shape: .Blend, type: inst.type, a: isKept ? a : b, b: isKept ? b : a, c: mask}
        return .setVector(inst.dst, .addOp(blend))
    }

    // Returns the mask of the lanes where `op` holds, or fails when `isOpposite` is set.
    mtd compareOp(op: IrOp, type: IrType, x, y: u32, isOpposite: *bool)->u32
    {
        var a = x
        var b = y
        var code:  VectorCode
        var least: bool
        switch op
        {
        case .EqF, .NeF, .LtF, .LeF:
            let predicate = op == .EqF ? 0_u64 : op == .NeF ? 4 : op == .LtF ? 0x11 : 0x12
            let packed    = VectorCode{type == .F64 ? .P66 : .None, .Op0F, 0xC2}
            return .addOp(VectorOp{shape: .Compare, type: type, code: packed, a: x, b: y, imm: predicate})

        case .Eq:
            code = vectorCodeOf(.Eq, type)

        case .Ne:
            code = vectorCodeOf(.Eq, type)
            deref isOpposite = true

        case .LtS:
            code = vectorCodeOf(.LtS, type)
            a    = y
            b    = x

        case .LeS:
            code = vectorCodeOf(.LtS, type)
            deref isOpposite = true

        case .LeU:
            least = true

        case .LtU:

            // `x < y` is the opposite of `y <= x`.
            least = true
            a     = y
            b     = x
            deref isOpposite = true

        default:
            return NoValue
        }

        if least
        {
            // `a <= b` when `a` is the least of them.
            let minimum = extremumCodeOf(type, false, false)
            if not minimum.opcode
            {
                return NoValue
            }

            b    = .addOp(VectorOp{shape: .Binary, type: type, code: minimum, a: a, b: b})
            code = vectorCodeOf(.Eq, type)
        }

        return .addOp(VectorOp{shape: .Binary, type: type, code: code, a: a, b: b})
    }

    // Checks what the loop leaves behind.
    mtd checkResults()->bool
    {
        for total in .totals
        {
            // The accumulator must hold in the end what the next iteration starts from.
            let fact = ref .facts[total.value]
            if fact.kind != .Partial or
               not total.phase or
               fact.phase != total.phase or
               .body().vectorOps[fact.index].scalar != total.value
            {
                return false
            }
        }

        for value in .touched
        {
            let fact = ref .facts[value]
            if not fact.defs or fact.grows or .body().values[value].uses == fact.uses
            {
                continue
            }

            // Only the scalar loop computes the last value of anything else.
            let isTotal = fact.kind == .Partial and fact.phase == .totals[.body().vectorOps[fact.index].imm].phase
            if not isTotal
            {
                .needsScalar = true
            }
        }

        return true
    }

    // Returns whether the operations work on lanes of one size.
    mtd haveSameSize()->bool
    {
        let size = sizeLog2(.body().vectorOps[.firstOp].type)
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let op = ref .body().vectorOps[i]
            if sizeLog2(op.type) != size
            {
                return false
            }
        }

        return true
    }

    // Returns whether each operation does its work on all the fields.
    mtd haveAllFields()->bool
    {
        let all = (1_u32 << .fields) - 1
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let op = ref .body().vectorOps[i]
            if op.shape != .Constant and
               op.shape != .Broadcast and
               op.shape != .Accumulator and
               op.shape != .Accumulate and
               op.fields != all
            {
                return false
            }
        }

        return .fields == 1 or not .totals.count
    }
}

// Registers.
private impl Vectorizer
{
    // Gives a register to each of the `copies` results of each operation. Returns false when there
    // are not enough.
    mtd assign(copies: u32, clobbers: *u32)->bool
    {
        let ops   = .body().vectorOps.storage()
        let count = cast(u32, .body().vectorOps.count)
        for i in .firstOp until count
        {
            ops[i].last = i
            for operand in [ops[i].a, ops[i].shape == .Shift ? NoValue : ops[i].b, ops[i].c]
            {
                if operand != NoValue
                {
                    ops[operand].last = i
                }
            }
        }

        // What lives through the loop comes first.
        var free = 0xFFFF_u32
        var used = 0_u32
        for i in .firstOp until count
        {
            let op = ref ops[i]
            switch op.shape
            {
            case .Constant, .Broadcast:
                op.last = NoValue
                if not .take(op, 0, ref free, ref used)
                {
                    return false
                }

                for c in 1 until copies
                {
                    op.regs[c] = op.regs[0]
                }

            case .Accumulator:

                // Merging the partial results takes two registers.
                op.last = NoValue
                for c in Math.max(copies, 2)
                {
                    if not .take(op, c, ref free, ref used)
                    {
                        return false
                    }
                }

            default:
                break
            }
        }

        for i in .firstOp until count
        {
            let op = ref ops[i]
            if op.shape == .Store and op.from != op.type
            {
                // Packing takes two registers, only here.
                for c in 2
                {
                    if not .take(op, c, ref free, ref used)
                    {
                        return false
                    }
                }

                for c in 2
                {
                    free |= 1_u32 << (op.regs[c] - FirstXmm)
                }
            }

            if op.shape == .MulHigh
            {
                if not .take(op, 0, ref free, ref used)
                {
                    return false
                }

                op.temp = op.regs[0]
            }

            for c in copies
            {
                for operand in [op.a, op.shape == .Shift ? NoValue : op.b, op.c]
                {
                    if operand != NoValue and ops[operand].last == i
                    {
                        free |= 1_u32 << (ops[operand].regs[c] - FirstXmm)
                    }
                }

                switch op.shape
                {
                case .Constant, .Broadcast, .Accumulator, .Store:
                    break

                case .Accumulate:
                    op.regs[c] = ops[op.a].regs[c]

                default:

                    // A fused operation writes one of its operands: prefer one that nothing needs.
                    var isTaken: bool
                    if op.shape == .MulAdd
                    {
                        for operand in [op.c, op.a, op.b] where not isTaken and ops[operand].last == i
                        {
                            isTaken    = true
                            op.regs[c] = ops[operand].regs[c]
                            free       &= ~(1_u32 << (op.regs[c] - FirstXmm))
                        }
                    }

                    if not isTaken and not .take(op, c, ref free, ref used)
                    {
                        return false
                    }

                    // A result that nothing reads.
                    if op.last == i
                    {
                        free |= 1_u32 << (op.regs[c] - FirstXmm)
                    }
                }
            }

            if op.shape == .MulHigh
            {
                free |= 1_u32 << (op.temp - FirstXmm)
            }
        }

        deref clobbers = used << FirstXmm
        return true
    }

    mtd take(op: *VectorOp, copy: u32, free, used: *u32)->bool
    {
        if not deref free
        {
            return false
        }

        let index = Math.trailingZeros(deref free)
        deref free    &= deref free - 1
        deref used    |= 1_u32 << cast(u32, index)
        op.regs[copy] = FirstXmm + cast(u8, index)
        return true
    }
}

// Values before the loop.
private impl Vectorizer
{
    mtd emit(inst: Inst)
    {
        .insts.add(inst)
        .lastBlock().end = cast(u32, .insts.count)
    }

    // Writes `op` on `a` and `b`, or on `a` and `imm` when `b` is absent, and returns its result.
    mtd compute(op: IrOp, type: IrType, a, b: u32, imm: u64 = 0)->Known
    {
        let dst    = .body().addTemporary(type)
        let hasImm = b == NoValue and (traits(op) & .TwoOperands)
        .emit(Inst{op: op, type: type, flags: hasImm ? .ImmB : .Zero, dst: dst, a: a, b: b, c: NoValue, imm: imm})
        return Known{value: dst}
    }

    func constant(type: IrType, bits: u64)->Known
    {
        return Known{kind: .Constant, bits: cast #bit(u64, signExtend(type, bits))}
    }

    // Returns a value that holds `known`.
    mtd valueOf(known: Known, type: IrType)->u32
    {
        switch known.kind
        {
        case .Value:    return known.value
        case .Constant: return .compute(.Const, type, NoValue, NoValue, zeroExtend(type, known.bits)).value
        case .Place:    return .pointerTo(known.address)
        }
    }

    // Returns a value that holds an address and stays in a register.
    mtd pointerTo(address: Address)->u32
    {
        let dst = .body().addTemporary(.I64)
        .body().values[dst].isKept = true
        .emit(Inst{op: .SlotAddress, type: .I64, dst: dst, a: NoValue, b: NoValue, c: .body().addAddress(address)})
        return dst
    }

    mtd binary(op: IrOp, type: IrType, x, y: Known)->Known
    {
        var a = x
        var b = y
        if a.kind == .Constant and b.kind != .Constant and (traits(op) & .Commutes)
        {
            a = y
            b = x
        }

        if b.kind != .Constant
        {
            return .compute(op, type, .valueOf(a, type), .valueOf(b, type))
        }

        if a.kind == .Constant
        {
            switch op
            {
            case .Add: return constant(type, a.bits + #wrap b.bits)
            case .Sub: return constant(type, a.bits - #wrap b.bits)
            case .Mul: return constant(type, a.bits * #wrap b.bits)
            case .And: return constant(type, a.bits & b.bits)
            case .Shl: return constant(type, a.bits << cast(u32, b.bits & 63))
            default:   break
            }
        }

        if op == .Sub
        {
            return .binary(.Add, type, a, constant(type, 0 - #wrap b.bits))
        }

        let imm = cast #bit(s64, b.bits)
        if op == .Add
        {
            if not imm
            {
                return a
            }

            if a.kind == .Place and fits32(a.address.disp + imm)
            {
                a.address.disp += imm
                return a
            }
        }

        if (op == .Mul and imm == 1) or (op == .Shl and not imm)
        {
            return a
        }

        if op == .Mul and imm > 0 and Math.isPowerOf2(b.bits)
        {
            return .compute(.Shl, type, .valueOf(a, type), NoValue, Math.trailingZeros(b.bits))
        }

        let left = .valueOf(a, type)
        return fits32(imm) ? .compute(op, type, left, NoValue, b.bits) : .compute(op, type, left, .valueOf(b, type))
    }

    mtd extend(x: Known, isSigned: bool)->Known
    {
        if x.kind == .Constant
        {
            return Known{kind: .Constant, bits: isSigned ? x.bits : zeroExtend(.I32, x.bits)}
        }

        return .compute(isSigned ? .ExtendS : .ExtendU, .I64, .valueOf(x, .I32), NoValue)
    }

    // Returns what `value` holds before the first iteration.
    mtd startOf(value: u32)->Known
    {
        let fact = ref .facts[value]
        if fact.defs
        {
            return fact.start
        }

        let def = .body().onlyDef(value)
        if def and def.op == .Const and not isFloat(def.type)
        {
            return constant(def.type, def.imm)
        }

        if def and def.op == .SlotAddress and .body().isRecomputable(def)
        {
            return Known{kind: .Place, address: .body().addresses[def.c]}
        }

        return Known{value: value}
    }

    // Returns the first value of `value`, which the loop makes grow.
    mtd firstValue(value: u32)->Known
    {
        let info = ref .body().values[value]
        if info.defs != 2
        {
            return Known{value: value}
        }

        // Walk back from the entry of the loop, as long as there is a single way.
        var from = NoValue
        for block, k in .body().blocks
        {
            let last    = ref .body().insts[block.end - 1]
            let isEntry = (last.op == .Jump or last.op == .Branch) and
                          (last.a == .block or (last.op == .Branch and last.b == .block))
            if isEntry and k != .block
            {
                if from != NoValue
                {
                    return Known{value: value}
                }

                from = cast(u32, k)
            }
        }

        for 8
        {
            if from == NoValue
            {
                break
            }

            let block = .body().blocks[from]
            var i     = block.end
            while i > block.first
            {
                i -= 1
                let inst = ref .body().insts[i]
                if inst.op != .Nop and inst.dst == value
                {
                    return inst.op == .Const ? constant(inst.type, inst.imm) : Known{value: value}
                }
            }

            if block.predecessors != 1 or block.from == from
            {
                break
            }

            from = block.from
        }

        return Known{value: value}
    }

    // Returns `address` in the first iteration.
    mtd startAddress(address: Address)->Address
    {
        var result = address
        if result.kind == .Value
        {
            let base = .startOf(result.base)
            if base.kind == .Place and fits32(result.disp + base.address.disp)
            {
                result.kind = base.address.kind
                result.base = base.address.base
                result.disp += base.address.disp
            }
            else
            {
                result.base = .valueOf(base, .I64)
            }
        }

        if result.index != NoValue
        {
            let index = .startOf(result.index)
            let disp  = result.disp + #wrap cast #bit(s64, index.bits << result.scale)
            if index.kind == .Constant and fits32(disp)
            {
                result.index = NoValue
                result.scale = 0
                result.disp  = disp
            }
            else
            {
                result.index = .valueOf(index, .I64)
            }
        }

        return result
    }

    // Computes again, before the loop, what instruction `inst` gives in the first iteration.
    mtd computeStart(inst: *const Inst)->Known
    {
        let hasImm = (inst.flags & .ImmB) == .ImmB
        switch inst.op
        {
        case .Copy:
            return .startOf(inst.a)

        case .Const:
            if not isFloat(inst.type)
            {
                return constant(inst.type, inst.imm)
            }

        case .Add, .Sub, .Mul, .Shl:
            return .binary(inst.op, inst.type, .startOf(inst.a), hasImm ? constant(.I64, inst.imm) : .startOf(inst.b))

        case .ExtendS, .ExtendU:
            if .body().values[inst.a].type == .I32 and inst.type == .I64 and not (inst.flags & .MemA)
            {
                return .extend(.startOf(inst.a), inst.op == .ExtendS)
            }

        case .Truncate:
            let source = .startOf(inst.a)
            if source.kind == .Constant
            {
                return constant(inst.type, source.bits)
            }

        case .SlotAddress:
            let address = .startAddress(.body().addresses[inst.c])
            if address.index == NoValue
            {
                if address.kind != .Value
                {
                    return Known{kind: .Place, address: address}
                }

                return .binary(.Add, .I64, Known{value: address.base}, constant(.I64, cast #bit(u64, address.disp)))
            }

            return Known{value: .pointerTo(address)}

        default:
            break
        }

        var copy = deref inst
        if inst.op == .Load
        {
            copy.c = .body().addAddress(.startAddress(.body().addresses[inst.c]))
        }
        else if not (traits(inst.op) & .Address)
        {
            copy.a = .valueOf(.startOf(inst.a), .body().values[inst.a].type)
            if (traits(inst.op) & .TwoOperands) and not hasImm
            {
                copy.b = .valueOf(.startOf(inst.b), .body().values[inst.b].type)
            }

            if inst.form != .None
            {
                copy.c = .valueOf(.startOf(inst.c), .body().values[inst.c].type)
            }
        }

        copy.dst = .body().addTemporary(.body().values[inst.dst].type)
        .emit(copy)
        return Known{value: copy.dst}
    }

    mtd need(value: u32)
    {
        if value != NoValue
        {
            .facts[value].needed = true
        }
    }

    // Computes the first value of everything the vector loop starts from.
    mtd computeStarts()
    {
        for value in .touched
        {
            .facts[value].needed = false
        }

        for ref group in .groups
        {
            .need(group.address.kind == .Value ? group.address.base : NoValue)
            .need(group.address.index)
        }

        for guard in .guards
        {
            .need(guard.source)
        }

        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            if .body().vectorOps[i].shape == .Broadcast
            {
                .need(.body().vectorOps[i].scalar)
            }
        }

        var i = .end
        while i > .first
        {
            i -= 1
            let inst = ref .body().insts[i]
            if inst.dst == NoValue or not .facts[inst.dst].needed or .facts[inst.dst].grows
            {
                continue
            }

            var uses: UseList
            .body().collectUses(inst, ref uses)
            for u in uses.count
            {
                .need(uses.items[u])
            }
        }

        for value in .growing
        {
            .facts[value].start = .firstValue(value)
        }

        for at in .first until .end
        {
            let inst = .body().insts[at]
            if inst.dst != NoValue and .facts[inst.dst].needed and not .facts[inst.dst].grows
            {
                .facts[inst.dst].start = .computeStart(ref inst)
            }
        }
    }
}

// Code of the vector loop.
private impl Vectorizer
{
    mtd beginBlock(depth: u32)
    {
        let first = cast(u32, .insts.count)
        .fresh.add(cast(u32, .blocks.count))
        .blocks.add(Block{first: first, end: first, depth: depth})
    }

    mtd branch(yes, no: u32)
    {
        .lastInst().flags |= .Fused
        let compare = cast(u32, .insts.count - 1)
        .emit(Inst{op: .Branch, type: .I8, flags: .Fused, dst: NoValue, a: yes, b: no, c: compare})
    }

    // Writes the comparison of two integers. Returns false, with its result in `isTrue`, when it is
    // known.
    mtd compare(op: IrOp, type: IrType, x, y: Known, isTrue: *bool)->bool
    {
        if x.kind == .Constant and y.kind == .Constant
        {
            let a = x.bits
            let b = y.bits
            switch op
            {
            case .LtS: deref isTrue = cast #bit(s64, a) < cast #bit(s64, b)
            case .LeS: deref isTrue = cast #bit(s64, a) <= cast #bit(s64, b)
            case .LtU: deref isTrue = zeroExtend(type, a) < zeroExtend(type, b)
            case .LeU: deref isTrue = zeroExtend(type, a) <= zeroExtend(type, b)
            default:   deref isTrue = a == b
            }

            return false
        }

        let isSwapped = x.kind == .Constant
        let other     = isSwapped ? x : y
        let hasImm    = other.kind == .Constant and fits32(cast #bit(s64, other.bits))
        let a         = .valueOf(isSwapped ? y : x, type)
        let b         = hasImm ? NoValue : .valueOf(other, type)
        discard .compute(op, .I8, a, b, hasImm ? other.bits : 0)
        with let last = .lastInst()
        {
            .type = type
            if isSwapped
            {
                .flags |= .Swapped
            }
        }

        return true
    }

    // Goes to the scalar loop unless the comparison holds. Returns false when it never does.
    mtd require(op: IrOp, type: IrType, x, y: Known)->bool
    {
        var isTrue: bool
        if not .compare(op, type, x, y, ref isTrue)
        {
            return isTrue
        }

        .branch(cast(u32, .blocks.count) | IsNew, ScalarLoop)
        .isScalarUsed = true
        .beginBlock(.depth - 1)
        return true
    }

    // Writes the vector loop, with `copies` vectors for each operation. Returns false, and writes
    // nothing, when it would not work.
    mtd build(copies: u32)->bool
    {
        let insts     = .insts.count
        let blocks    = .blocks.count
        let fresh     = .fresh.count
        let values    = .body().values.count
        let addresses = .body().addresses.count
        let arguments = .body().arguments.count
        var clobbers: u32
        if .assign(copies, ref clobbers) and .buildLoop(copies, clobbers)
        {
            return true
        }

        .insts.resize(insts)
        .blocks.resize(blocks)
        .fresh.resize(fresh)
        .body().values.resize(values)
        .body().addresses.resize(addresses)
        .body().arguments.resize(arguments)
        return false
    }

    mtd buildLoop(copies, clobbers: u32)->bool
    {
        let lanes = VectorBytes >> sizeLog2(.body().vectorOps[.firstOp].type)
        let width = lanes * copies / .fields
        .isScalarUsed = false
        .beginBlock(.depth - 1)
        .computeStarts()

        // Count the iterations.
        let start = .facts[.counter].start
        let limit = .limit == NoValue ? constant(.type, .limitImm) : .startOf(.limit)
        if .isRanged
        {
            let isBelow = .isInclusive ? (.isSigned ? IrOp.LeS : .LeU) : (.isSigned ? IrOp.LtS : .LtU)
            if not .require(isBelow, .type, start, limit)
            {
                return false
            }
        }

        var count = .binary(.Sub, .type, limit, start)
        if .type == .I32
        {
            count = .extend(count, false)
        }

        if .isInclusive
        {
            count = .binary(.Add, .I64, count, constant(.I64, 1))
        }

        let least = constant(.I64, width - (.needsScalar ? 0 : 1))
        if not .require(.LtU, .I64, least, count)
        {
            return false
        }

        for guard in .guards
        {
            let last = .binary(.Add, .I64, .extend(.startOf(guard.source), guard.isSigned), .binary(.Mul, .I64, count, constant(.I64, cast #bit(u64, guard.step))))
            let top  = constant(.I64, guard.isSigned ? 1_u64 << 31 : 1_u64 << 32)
            if not .require(guard.isSigned ? .LeS : .LeU, .I64, last, top)
            {
                return false
            }
        }

        for ref group in .groups
        {
            group.start = .startAddress(group.address)
            if group.start.index != NoValue
            {
                group.start = Address{base: .pointerTo(group.start)}
            }
        }

        let most   = .needsScalar ? .binary(.Sub, .I64, count, constant(.I64, 1)) : count
        let mask   = 0_u64 - #wrap width
        let rounds = .binary(.And, .I64, most, constant(.I64, mask))
        if not .checkOverlaps(width, rounds)
        {
            return false
        }

        .writeStep(copies, clobbers, width, rounds)
        .writeEnd(count, rounds)
        return true
    }

    // Goes to the scalar loop when an array that the loop writes overlaps another.
    mtd checkOverlaps(width: u32, rounds: Known)->bool
    {
        const MaxChecks = 12_u32

        var checks = 0_u32
        for k in .accesses.count
        {
            for i in k
            {
                let a = .accesses[i]
                let b = .accesses[k]
                if not a.isStore and not b.isStore
                {
                    continue
                }

                // Operation `a` runs before `b`, over all the lanes: `b` must not be where an earlier
                // lane was to write or read before `a`.
                let from  = .groups[a.group].start
                let into  = .groups[b.group].start
                let same  = .groups[a.group].step == .groups[b.group].step
                let bytes = cast(s64, width * .groups[a.group].step)
                if from.kind != .Value and
                   into.kind != .Value and
                   (from.kind != into.kind or (from.kind == .Slot and from.base != into.base))
                {
                    continue
                }

                let isKnown = from.kind == into.kind and (from.kind == .Data or from.base == into.base)
                if not .isOrdered(ref a, ref b)
                {
                    // Only elements that no iteration has in common can change order.
                    let distance = Math.abs(into.disp + b.disp - from.disp - a.disp)
                    if not same or not isKnown or distance < .groups[a.group].step
                    {
                        return false
                    }
                }

                if same and isKnown
                {
                    let distance = into.disp + b.disp - from.disp - a.disp
                    if distance > 0 and distance < bytes
                    {
                        return false
                    }

                    continue
                }

                if isKnown and rounds.kind == .Constant
                {
                    let distance = into.disp + b.disp - from.disp - a.disp
                    let before   = cast #bit(s64, rounds.bits) * .groups[a.group].step
                    let after    = cast #bit(s64, rounds.bits) * .groups[b.group].step
                    if distance < before and distance > -after
                    {
                        return false
                    }

                    continue
                }

                checks += 1
                if checks > MaxChecks
                {
                    return false
                }

                let first  = .addressValue(a)
                let second = .addressValue(b)
                if same
                {
                    let distance = .binary(.Sub, .I64, second, first)
                    let shifted  = .binary(.Add, .I64, distance, constant(.I64, Swag.U64.Max))
                    if not .require(.LeU, .I64, constant(.I64, cast(u64, bytes - 1)), shifted)
                    {
                        return false
                    }
                }
                else if not .requireApart(first, second, .groups[a.group].step, .groups[b.group].step, rounds)
                {
                    return false
                }
            }
        }

        return true
    }

    // Returns whether, in one iteration, `a` handles each field before `b` does it and the next ones.
    mtd isOrdered(a, b: *const Access)->bool
    {
        for i in .fields
        {
            for k in i until .fields
            {
                if a.at[i] > b.at[k]
                {
                    return false
                }
            }
        }

        return true
    }

    mtd addressValue(access: Access)->Known
    {
        let group = ref .groups[access.group]
        let disp  = constant(.I64, cast #bit(u64, access.disp))
        if group.start.kind != .Value
        {
            return .binary(.Add, .I64, Known{kind: .Place, address: group.start}, disp)
        }

        let base = .binary(.Add, .I64, Known{value: group.start.base}, constant(.I64, cast #bit(u64, group.start.disp)))
        return .binary(.Add, .I64, base, disp)
    }

    // Goes on only when two arrays do not touch at all.
    mtd requireApart(first, second: Known, firstStep, secondStep: u32, rounds: Known)->bool
    {
        let firstEnd  = .binary(.Add, .I64, first, .binary(.Mul, .I64, rounds, constant(.I64, firstStep)))
        let secondEnd = .binary(.Add, .I64, second, .binary(.Mul, .I64, rounds, constant(.I64, secondStep)))
        var isTrue: bool
        if .compare(.LeU, .I64, firstEnd, second, ref isTrue)
        {
            // Two blocks follow: the second test, and what comes next.
            let next = cast(u32, .blocks.count)
            .branch((next + 1) | IsNew, next | IsNew)
            .beginBlock(.depth - 1)
        }

        let count = .blocks.count
        if not .require(.LeU, .I64, secondEnd, first)
        {
            return false
        }

        if .blocks.count == count
        {
            .emit(Inst{op: .Jump, dst: NoValue, a: cast(u32, count) | IsNew})
            .beginBlock(.depth - 1)
        }

        return true
    }

    mtd addPart(part: InstForm, dst: u32, firstArgument: u64, position: u32 = 0)
    {
        .emit(Inst{
            op: .Nop,
            type: dst == NoValue ? .Void : .body().values[dst].type,
            flags: .Vector,
            form: part,
            dst: dst,
            a: cast(u32, .body().vectorLoops.count),
            b: cast(u32, firstArgument),
            position: position,
            imm: .body().arguments.count - firstArgument})
    }

    mtd writeStep(copies, clobbers, width: u32, rounds: Known)
    {
        // Fill the vectors that live through the loop.
        let setup = .body().arguments.count
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let op = ref .body().vectorOps[i]
            switch op.shape
            {
            case .Broadcast:
                op.address = .valueOf(.startOf(op.scalar), .body().values[op.scalar].type)
                .body().arguments.add(op.address)

            case .Accumulator:
                op.address = op.scalar
                .body().arguments.add(op.address)

            default:
                break
            }
        }

        // Put each address in one register, and index them all by the same counter.
        for ref group in .groups
        {
            if group.start.kind == .Data
            {
                group.start = Address{base: .pointerTo(group.start)}
            }
        }

        let elements = .binary(.Mul, .I64, rounds, constant(.I64, .fields))
        let bound    = .valueOrConstant(elements)
        let index    = .body().addTemporary(.I64)
        .emit(Inst{op: .Const, type: .I64, dst: index, a: NoValue, b: NoValue, c: NoValue})
        .addPart(.Setup, NoValue, setup)

        let step = .body().arguments.count
        .body().arguments.add(index)
        for ref access in .accesses
        {
            let group = ref .groups[access.group]
            var place = group.start
            place.index = index
            place.scale = cast(u8, Math.trailingZeros(group.step / .fields))
            place.disp  += access.disp
            .body().vectorOps[access.op].address = .body().addAddress(place)
            if place.kind == .Value
            {
                .body().arguments.add(place.base)
            }
        }

        // Jump to the next block, which is the loop.
        let loop = cast(u32, .blocks.count) | IsNew
        .emit(Inst{op: .Jump, dst: NoValue, a: loop})
        .beginBlock(.depth)
        .addPart(.Step, NoValue, step)
        .emit(Inst{op: .Add, type: .I64, flags: .ImmB, dst: index, a: index, b: NoValue, c: NoValue, imm: width * .fields})
        var isTrue: bool
        discard .compare(.LtU, .I64, Known{value: index}, bound, ref isTrue)
        .branch(loop, cast(u32, .blocks.count) | IsNew)
        .body().vectorLoops.add(VectorLoop{.firstOp, cast(u32, .body().vectorOps.count), copies, clobbers})
    }

    // Returns `known` in a form that an instruction of a loop can use.
    mtd valueOrConstant(known: Known)->Known
    {
        let isImmediate = known.kind == .Constant and fits32(cast #bit(s64, known.bits))
        return isImmediate ? known : Known{value: .valueOf(known, .I64)}
    }

    // Writes what follows the vector loop.
    mtd writeEnd(count, rounds: Known)
    {
        .beginBlock(.depth - 1)
        for total, k in .totals
        {
            .body().values[total.value].defs += 1
            .addPart(.Total, total.value, .body().arguments.count, cast(u32, k))
            .lastInst().a -= 1
        }

        .addPart(.Leave, NoValue, .body().arguments.count)
        .lastInst().a -= 1

        // Another name of a total has its value too.
        if not .needsScalar
        {
            for value in .touched
            {
                let fact = ref .facts[value]
                if fact.kind != .Partial or not fact.defs
                {
                    continue
                }

                let total = .body().vectorOps[fact.index].scalar
                if value != total and .body().values[value].uses != fact.uses
                {
                    .body().values[value].defs += 1
                    .emit(Inst{op: .Copy, type: .body().values[value].type, dst: value, a: total, b: NoValue, c: NoValue})
                }
            }
        }

        for value in .growing
        {
            .finishGrowing(value, rounds)
        }

        let last = ref .body().insts[.end - 1]
        let exit = last.a == .block ? last.b : last.a
        var isDone: bool
        if .needsScalar
        {
            .emit(Inst{op: .Jump, dst: NoValue, a: ScalarLoop})
            .isScalarUsed = true
        }
        else if .compare(.Eq, .I64, count, rounds, ref isDone)
        {
            .branch(exit, ScalarLoop)
            .isScalarUsed = true
        }
        else
        {
            .emit(Inst{op: .Jump, dst: NoValue, a: isDone ? exit : ScalarLoop})
            .isScalarUsed = .isScalarUsed or not isDone
        }
    }

    // Makes induction `value` hold what it has after `rounds` iterations.
    mtd finishGrowing(value: u32, rounds: Known)
    {
        let type  = .body().values[value].type
        let fact  = ref .facts[value]
        var steps = rounds
        if type == .I32
        {
            steps = rounds.kind == .Constant ? constant(.I32, rounds.bits)
                    : .compute(.Truncate, .I32, .valueOf(rounds, .I64), NoValue)
        }

        let grown = .binary(.Mul, type, steps, constant(type, cast #bit(u64, fact.step)))
        .body().values[value].defs += 1
        if fact.start.kind == .Constant and grown.kind == .Constant
        {
            let end = constant(type, fact.start.bits + #wrap grown.bits)
            .emit(Inst{op: .Const, type: type, dst: value, a: NoValue, b: NoValue, c: NoValue, imm: zeroExtend(type, end.bits)})
        }
        else if grown.kind == .Constant and fits32(cast #bit(s64, grown.bits))
        {
            .emit(Inst{op: .Add, type: type, flags: .ImmB, dst: value, a: value, b: NoValue, c: NoValue, imm: grown.bits})
        }
        else
        {
            .emit(Inst{op: .Add, type: type, dst: value, a: value, b: .valueOf(grown, type), c: NoValue})
        }
    }
}

// The new code.
private impl Vectorizer
{
    // Copies `block`, which the other ones enter at new block `entry`, or at itself by default.
    mtd appendBlock(block, entry: u32)
    {
        let source = .body().blocks[block]
        let index  = cast(u32, .blocks.count)
        let first  = cast(u32, .insts.count)
        while .entries.count <= block
        {
            .entries.add(0)
        }

        .entries[block] = entry == NoValue ? index : entry
        .blocks.add(source)
        with let last = .lastBlock()
        {
            .first = first
            .end   = first + (source.end - source.first)
        }

        for i in source.first until source.end
        {
            .moved[i] = first + (i - source.first)
            .insts.add(.body().insts[i])
            let inst = .lastInst()
            if (inst.op == .Branch or inst.op == .Select) and (inst.flags & .Fused)
            {
                inst.c = first + (inst.c - source.first)
            }
        }
    }

    // Copies loop `block` after the vector loop that starts at new block `entry`.
    mtd appendLoop(block, entry: u32)
    {
        let scalar = cast(u32, .blocks.count) | IsNew
        for i in entry until cast(u32, .blocks.count)
        {
            let last = ref .insts[.blocks[i].end - 1]
            if last.a == ScalarLoop
            {
                last.a = scalar
            }

            if last.op == .Branch and last.b == ScalarLoop
            {
                last.b = scalar
            }
        }

        .appendBlock(block, entry)
        .lastBlock().depth -= 1
        let last = .lastInst()
        if last.a == block
        {
            last.a = scalar
        }
        else
        {
            last.b = scalar
        }

        if not .isScalarUsed
        {
            .dropLast(block)
        }
    }

    // Removes the scalar loop, that nothing enters.
    mtd dropLast(block: u32)
    {
        let source = .body().blocks[block]
        for i in source.first until source.end
        {
            let inst = ref .body().insts[i]
            if inst.op == .Nop or ((inst.flags & .Fused) and inst.op != .Branch and inst.op != .Select)
            {
                continue
            }

            var uses: UseList
            .body().collectUses(inst, ref uses)
            for u in uses.count
            {
                .body().values[uses.items[u]].uses -= 1
            }

            if inst.dst != NoValue and .body().values[inst.dst].defs == 1
            {
                .body().values[inst.dst].defs = 0
            }
        }

        .insts.resize(.lastBlock().first)
        discard .blocks.popBack()
    }

    // Gives the new code to the body.
    mtd finish()
    {
        for ref block in .blocks
        {
            let last = ref .insts[block.end - 1]
            if last.op == .Jump or last.op == .Branch
            {
                last.a = .finalTarget(last.a)
            }

            if last.op == .Branch
            {
                last.b = .finalTarget(last.b)
            }
        }

        for ref info in .body().values where info.lastDef != 0
        {
            info.lastDef = .moved[info.lastDef - 1] + 1
        }

        let oldInsts  = #move .body().insts
        let oldBlocks = #move .body().blocks
        .body().insts  = #move .insts
        .body().blocks = #move .blocks
        .insts         = #move oldInsts
        .blocks        = #move oldBlocks

        // Count the references of the instructions written here.
        for index in .fresh
        {
            let block = .body().blocks[index]
            for i in block.first until block.end
            {
                .countNew(i)
            }
        }
    }

    mtd finalTarget(target: u32)->u32 => (target & IsNew) ? target & ~IsNew : .entries[target]

    mtd countNew(at: u32)
    {
        let inst = ref .body().insts[at]
        if inst.dst != NoValue
        {
            let info = ref .body().values[inst.dst]
            info.lastDef = at + 1
            if not (inst.flags & .Vector) and inst.dst >= .firstTemporary
            {
                info.defs += 1
            }
        }

        if inst.flags & .Vector
        {
            for i in cast(u32, inst.imm)
            {
                .body().values[.body().arguments[inst.b + i]].uses += 1
            }
        }

        if (inst.flags & .Fused) and inst.op != .Branch and inst.op != .Select
        {
            return
        }

        var uses: UseList
        .body().collectUses(inst, ref uses)
        for u in uses.count
        {
            .body().values[uses.items[u]].uses += 1
        }
    }
}
