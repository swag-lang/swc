#global internal
#global namespace X64

using Core

// Fields of an array element that a loop can treat alike, at most.
const MaxFields = 4_u32

func exchange(a, b: *u32)
{
    let first = deref a
    deref a = deref b
    deref b = first
}

// Tells how a value of a loop changes from one iteration to the next.
private enum FactKind: u8
{
    None          // Not computed yet
    Invariant     // The same in every iteration
    Linear        // Grows by `step`
    Halved        // Grows by `step` every other iteration, as the half of value `index`, which grows by one
    Vector        // Operation `index` computes it
    Partial       // What total `index` holds after `phase` operations
    Search        // Whether an element beats the best one, for search `index`
}

struct Fact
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

    // A truth value: the lanes hold a mask instead of one, or its opposite.
    isMask:    bool
    isInverse: bool
    isSigned:  bool     // A half: the shift keeps the sign

    start: Known
}

// Gathers the accesses whose distance is known: they differ by their offset only.
private struct AccessGroup
{
    address:  Address     // Address of the first one
    step:     u32         // Bytes from one iteration to the next
    start:    Address     // The same address in the first iteration, without an index
    isHalved: bool        // Two iterations read the same element
}

struct Access
{
    op:      u32
    group:   u32
    disp:    s64     // Offset from the address of the group
    isStore: bool
    at:      [MaxFields] u32     // Instruction that reads or writes each field
    before:  u32 = NoValue       // `at` of a joined store that writes its element later, though the store seems to come first
}

// Requires that value `source`, extended by an instruction, does not wrap during the loop.
struct ExtendGuard
{
    source:   u32
    step:     s64
    isSigned: bool
}

// Steps that take as long as the end of a search, below which the scalar loop is faster.
private const SearchSteps = 3_u32

// Stands, as the target of a jump, for the scalar loop that finishes the work.
private const ScalarLoop = 0x7FFF_FFFF_u32

// Stands for the step of an address that does not move steadily.
const UnknownStep = Swag.S64.Min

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
// rest       work on `lanes` iterations once, when there are enough of them left
// again      work on the last `lanes` iterations when some are left, if doing one twice changes nothing
// totals     reduce the accumulators, then go to the scalar loop or past it
// ```
//
// When the elements of the arrays have several fields, and the loop does the same work on each, the
// fields are the lanes: three vectors hold eight elements of three floats.
//
// It never changes a result: an operation on floats keeps its order, so that a sum of floats stays
// scalar.
//
// A loop can also go down an array. Its vectors then hold the elements in the order of the memory, so that the first
// lane is the last iteration of a step. No instruction has to turn them over, but all the addresses must go down.
struct Vectorizer
{
    private
    {
        target:    maybe *Body
        facts:     Array!{Fact}
        touched:   Array!{u32}     // Values whose fact is not empty
        growing:   Array!{u32}     // Induction values
        groups:    Array!{AccessGroup}
        accesses:  Array!{Access}
        guards:    Array!{ExtendGuard}
        halves:    Array!{u32}     // Values that must start even
        totals:    Array!{Accumulated}
        addends:   Array!{Addend}
        stale:     Array!{StalePhases}
        searches:  Array!{Search}
        weaves:    Array!{Weave}
        lowering:  VectorLowering
        flattener: LoopFlattener
        insts:     Array!{Inst}        // The new instructions
        blocks:    Array!{Block}       // The new blocks
        entries:   Array!{u32}         // New index of each block, for a jump from outside its loop
        moved:     Array!{u32}         // New position of each instruction
        spares:    [4] Reg             // Registers for the end of a search
        homes:     u32                 // Values computed before the loop that stay in memory
        overlaps:  Array!{Overlap}     // What must be apart to work twice on some elements
        order:     Array!{u32}         // A better order of the operations
        placeOf:   Array!{u32}         // Place of each one in it
        fresh:     Array!{u32}         // New blocks written here
        sources:   Array!{Sources}     // Blocks that go to each block, once they are needed
        block:     u32                 // Loop being converted, or its first block
        latch:     u32                 // Its last block
        isFlat:    bool                // The analysis reads a copy made by `flattener`
        isTwice:   bool                // The loop writes the same value several times
        isWoven:   bool                // Neighbor elements can be written together
        isMixed:   bool                // The lanes of an element with several fields can have several sizes
        isShort:   bool                // The lanes are as large as the largest elements, for a loop that has few turns
        hasWeave:  bool                // The loop writes elements apart from each other
        mask:      u32                 // Truth value on which the current instruction depends, or `NoValue`
        first:     u32                 // Its instructions
        end:       u32
        firstOp:   u32
        fields:    u32     // Fields of an element
        field:     u32     // Field that the current instruction works on, or `NoValue`
        stride:    u32     // Fields that the addresses suggest, or zero
        way:       s8      // 1 when the addresses grow, -1 when they go down, zero before the first access
        hasStore:  bool
        isWordDot: bool     // A total sums word products in 64 bits
        isPatient: bool     // A condition can apply to what a total merged
        laneSize:  u8       // Size of the lanes that fill one register
        mostCount: u64      // The vector loop is right up to this number of iterations

        // Control of the loop
        counter:        u32
        next:           u32     // Value that `nextCounter` takes at the end of the iteration, or `NoValue`
        nextCounter:    u32
        shifted:        u32     // What the loop compares when it is `shift` past the counter, or `NoValue`
        shift:          u64
        limit:          u32     // Value it is compared to, or `NoValue` for `limitImm`
        limitImm:       u64
        type:           IrType
        isSigned:       bool
        isInclusive:    bool
        isRanged:       bool     // The counter must start below the limit
        isDown:         bool     // The counter goes down, to a limit below it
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
        .sources.clear()
        var isStarted = false
        var index     = 0_u32
        while index < cast(u32, body.blocks.count)
        {
            let latch       = LoopFlattener.findLatch(body, index)
            let last        = latch != NoValue ? latch : index
            let isCandidate = (latch != NoValue or .isCandidate(index)) and not .hasVectorValues(index, last)
            .block  = index
            .latch  = latch != NoValue ? latch : index
            .isFlat = latch != NoValue
            if isCandidate and not .isFlat
            {
                .restoreCounter(index)
                .delayCounter(index)
            }

            if isCandidate and .analyzeAny()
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

                let entry   = cast(u32, .blocks.count)
                let copies  = .fields == 1 or .isMixed ? .mostCopies() : .fields
                var isBuilt = .build(copies) or (.fields != 3 and copies > 1 and .build(copies / 2))
                if not isBuilt and .separatePicks()
                {
                    isBuilt = .build(copies)
                }

                if not isBuilt and .delayLoads()
                {
                    isBuilt = .build(copies) or (.fields != 3 and copies > 1 and .build(copies / 2))
                }

                if not isBuilt and .analyzeShort()
                {
                    isBuilt = .build(1)
                }

                if .isFlat
                {
                    .flattener.drop(isBuilt)
                }

                if isBuilt
                {
                    .appendLoop(entry)
                    index = .latch + 1
                    continue
                }
            }

            if isStarted
            {
                .appendBlock(index, NoValue)
            }

            index += 1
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

    // Tells whether the blocks from `first` to `last` already work on vectors.
    mtd const hasVectorValues(first, last: u32)->bool
    {
        if not .body().hasVectors
        {
            return false
        }

        for i in .body().blocks[first].first until .body().blocks[last].end
        {
            let inst = ref .body().insts[i]
            if inst.op == .Packed or inst.type >= .V128
            {
                return true
            }
        }

        return false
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

    // Tries each way to analyze the loop from `block` to `latch`.
    mtd analyzeAny()->bool
    {
        .isTwice  = false
        .isWoven  = false
        .isMixed  = false
        .isShort  = false
        .hasWeave = false
        .stride   = 0
        if .analyzeLoop(1) or (not .isFlat and .stride and .analyzeFields(.stride))
        {
            return true
        }

        // The copy gives each write its own name.
        .isFlat = .isFlat or .isTwice
        if .isTwice and .analyzeLoop(1)
        {
            return true
        }

        .isWoven = .hasWeave
        return .isWoven and .analyzeLoop(1)
    }

    // Analyzes again a loop that had too few turns for lanes of several sizes.
    mtd analyzeShort()->bool
    {
        if .fields > 1 or .isFlat or .laneSize > 1
        {
            return false
        }

        .body().vectorOps.resize(.firstOp)
        .isShort = true
        return .analyzeLoop(1)
    }

    // Returns whether an operation keeps the size of the lanes, whatever the elements in memory have.
    #[Swag.Inline]
    mtd const hasOneSize()->bool => .isShort or (.fields > 1 and not .isMixed)

    // Analyzes the loop on elements of `fields` fields.
    mtd analyzeFields(fields: u32)->bool
    {
        let isFound = .analyzeLoop(fields)
        if (isFound and not .hasNarrowMemory()) or not Math.isPowerOf2(fields)
        {
            return isFound
        }

        // Lanes as narrow as the elements in memory do more at once.
        .body().vectorOps.resize(.firstOp)
        .isMixed = true
        if .analyzeLoop(fields)
        {
            return true
        }

        .isMixed = false
        return isFound and .analyzeLoop(fields)
    }

    // Returns whether the loop reads or writes elements that are smaller than its lanes.
    mtd hasNarrowMemory()->bool
    {
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let op = ref .body().vectorOps[i]
            if (op.shape == .Load or op.shape == .Store) and sizeLog2(op.from) < sizeLog2(op.type)
            {
                return true
            }
        }

        return false
    }

    // Analyzes the loop from `block` to `latch`. Its copy, if any, stays on success.
    mtd analyzeLoop(fields: u32)->bool
    {
        if not .isFlat
        {
            let info = .body().blocks[.block]
            return .analyze(info.first, info.end, fields)
        }

        if not .flattener.run(.body(), .block, .latch)
        {
            return false
        }

        if not .analyze(cast(u32, .flattener.firstInst()), cast(u32, .body().insts.count), fields)
        {
            .flattener.drop()
            return false
        }

        return true
    }

    // Finds the operations of the loop in instructions `first` to `end`, whose elements have `fields` fields.
    mtd analyze(first, end, fields: u32)->bool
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
        .halves.clear()
        .totals.clear()
        .addends.clear()
        .stale.clear()
        .searches.clear()
        .weaves.clear()
        .facts.resize(.body().values.count)
        .first       = first
        .end         = end
        .depth       = .body().blocks[.block].depth
        .next        = NoValue
        .shifted     = NoValue
        .shift       = 0
        .mask        = NoValue
        .firstOp     = cast(u32, .body().vectorOps.count)
        .fields      = fields
        .stride      = 0
        .way         = 0
        .hasStore    = false
        .isWordDot   = false
        .needsScalar = false
        .isPatient   = false
        .mostCount   = Swag.U64.Max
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

            if inst.dst != NoValue and (.facts[inst.dst].grows == i + 1 or inst.dst == .shifted)
            {
                continue
            }

            .field = fields == 1 ? 0 : NoValue
            .mask  = .isFlat ? .flattener.maskOf(i) : NoValue
            if not .classify(inst, i)
            {
                .body().vectorOps.resize(.firstOp)
                return false
            }
        }

        .field = fields == 1 ? 0 : NoValue
        .mask  = NoValue
        for addend in .addends
        {
            // The condition can be on lanes of another size.
            if .hasOneSize() and addend.mask != NoValue
            {
                .body().vectorOps.resize(.firstOp)
                return false
            }

            .merge(addend)
        }

        if .body().vectorOps.count == .firstOp or
           not .checkResults() or
           not (.isShort ? .haveSameSize() : fields == 1 ? .lower() : .haveAllFields() and (.isMixed ? .lower() : .haveSameSize()))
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
            case .Call, .CallHost, .CallIndirect, .MemCopy, .MemZero, .Prefetch, .Breakpoint:
                return false

            case .AtomicLoad, .AtomicStore, .AtomicAdd, .AtomicAnd, .AtomicOr,
                 .AtomicXor, .AtomicExchange, .AtomicCompare, .Vector:
                return false

            case .DivS, .DivU, .RemS, .RemU:
                if inst.type != .I64 and not (inst.flags & .ImmB)
                {
                    return false
                }

            case .Store:
                .hasStore = true

            case .Select:
                .isPatient = true

            default:
                break
            }

            if inst.op == .Nop or inst.isFused()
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
                .isTwice = not .isFlat
                return false
            }

            let isSum   = inst.op == .Add and (inst.flags & .ImmB) and inst.a == inst.dst
            let isWhole = inst.type == .I32 or inst.type == .I64
            var step    = inst.imm
            if (isSum or (inst.op == .Copy and .isNext(inst, i, ref step))) and isWhole
            {
                fact.kind  = .Linear
                fact.step  = cast #bit(s64, step)
                fact.grows = i + 1
                .growing.add(inst.dst)
            }
        }

        // Only the references outside the copy matter later.
        if .isFlat
        {
            for value in .touched
            {
                .facts[value].uses = .flattener.usesOf(value)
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
            fact.index = cast(u32, .totals.count)
            .totals.add(Accumulated{value: value, op: .addOp(VectorOp{shape: .Accumulator, type: type, scalar: value})})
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
        .body().vectorOps.backPtr().max = .greatestOf(op)
        if .field != NoValue
        {
            .body().vectorOps.backPtr().fields = 1_u32 << .field
        }

        return cast(u32, .body().vectorOps.count - 1)
    }

    // Returns the greatest value that a lane of `op` can hold, read without a sign.
    mtd greatestOf(op: VectorOp)->u64
    {
        let most = zeroExtend(op.type, Swag.U64.Max)
        if isFloat(op.type) or op.isMask
        {
            return most
        }

        let a = op.a == NoValue ? most : .body().vectorOps[op.a].max
        let b = op.b == NoValue or op.shape == .Shift ? most : .body().vectorOps[op.b].max
        switch op.shape
        {
        case .Constant:
            return zeroExtend(op.type, op.imm)

        case .Narrow:
            return Math.min(a, most)

        case .Load, .Twice, .Pick:
            return op.isSigned and op.type != op.from ? most : zeroExtend(op.from, Swag.U64.Max)

        case .Blend:
            return Math.max(a, b)

        case .Widen:
            if op.b != NoValue
            {
                return most
            }

            return a <= greatestSigned(.body().vectorOps[op.a].type) or not op.isSigned ? a : most

        case .MulHigh:
            return op.isSigned ? most : (a * b) >> 32

        case .Shift:
            let count = cast(u32, op.imm)
            if op.b == 6
            {
                return a <= most >> count ? a << count : most
            }

            return op.b == 2 or a <= greatestSigned(op.type) ? a >> count : most

        case .Binary:
            break

        default:
            return most
        }

        if op.code.map == .Op0F38
        {
            switch op.code.opcode
            {
            case 0x3A, 0x3B: return Math.min(a, b)
            case 0x3E, 0x3F: return Math.max(a, b)
            case 0x40:       return a == 0 or b <= most / a ? a * b : most
            case 0x3C, 0x3D: return greatestWithSign(op.type, a, b, true)
            case 0x38, 0x39: return greatestWithSign(op.type, a, b, false)
            default:         return most
            }
        }

        switch op.code.opcode
        {
        case 0xDB, 0xDA:
            return Math.min(a, b)

        case 0xDE:
            return Math.max(a, b)

        case 0xEE:
            return greatestWithSign(op.type, a, b, true)

        case 0xEA:
            return greatestWithSign(op.type, a, b, false)

        case 0xDF:
            return b

        case 0xFC, 0xFD, 0xFE, 0xD4:
            return a <= most - b ? a + b : most

        case 0xD5:
            return a == 0 or b <= most / a ? a * b : most

        case 0xE4:
            return (a * b) >> 16

        case PairSumBytes:
            return 8 * 255

        case PairSumWords:
            return a <= greatestSigned(.I16) and b <= greatestSigned(.I16) ? 2 * a * b : most

        case 0xEB, 0xEF:

            // No bit is set above the highest one.
            let bits = 64 - Math.leadingZeros(a | b)
            return bits >= 64 ? most : (1_u64 << cast(u32, bits)) - 1

        case 0xF8, 0xF9, 0xFA, 0xFB:
            return .body().vectorOps[op.a].shape == .Constant and b <= a ? a : most

        default:
            return most
        }
    }

    // Returns the same for the signed maximum or minimum of lanes that hold at most `a` and `b`.
    func greatestWithSign(type: IrType, a, b: u64, isMax: bool)->u64
    {
        let least = Math.min(a, b)
        let most  = Math.max(a, b)
        if most <= greatestSigned(type)
        {
            return isMax ? most : least
        }

        return isMax and least <= greatestSigned(type) ? greatestSigned(type) : zeroExtend(type, Swag.U64.Max)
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
               other.offset == op.offset and
               other.isSigned == op.isSigned and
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
        if .facts[value].defs and .facts[value].kind == .Linear
        {
            return .linearOp(value, type, at)
        }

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

            if fact.isMask
            {
                return .numberOf(fact, type)
            }

            .body().vectorOps[fact.index].isRead = true
            return .resize(fact.index, type)

        default:
            return NoValue
        }
    }

    // Returns the operation that gives what `value`, which grows steadily, is at position `at` in each
    // lane.
    mtd linearOp(value: u32, type: IrType, at: u32)->u32
    {
        let fact = .facts[value]
        let step = fact.step
        if .fields > 1 or .body().values[value].type != type or (type != .I32 and type != .I64)
        {
            return NoValue
        }

        // A packed product of 64-bit lanes does not exist on AVX2. For both widths
        // start with scaled indices and advance by the number of lanes times the step.
        if not step
        {
            return NoValue
        }

        let scale  = step == 1 ? 0_u64 : cast #bit(u64, step)
        let base   = .broadcastOp(type, value)
        var number = NoValue
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let op = ref .body().vectorOps[i]
            if op.shape == .Index and op.type == type and op.imm == scale and op.a == base
            {
                number = i
            }
        }

        if number == NoValue
        {
            number = .addOp(VectorOp{shape: .Index, type: type, imm: scale, a: base})
        }

        return fact.grows and at >= fact.grows ? .binaryOp(.Add, type, number, .constantOp(type, zeroExtend(type, cast #bit(u64, step)))) : number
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
        fact.kind   = .Vector
        fact.index  = op
        fact.field  = .field
        fact.isMask = false
        return op != NoValue
    }

    mtd classify(inst: *const Inst, at: u32)->bool
    {
        switch inst.op
        {
        case .Store:
            return .computeHalves(inst, at) and .classifyStore(inst, at)

        case .Copy:
            let source = .factOf(inst.a, at)
            let fact   = ref .facts[inst.dst]
            fact.kind      = source.kind
            fact.index     = source.index
            fact.phase     = source.phase
            fact.field     = source.field
            fact.step      = source.step
            fact.isMask    = source.isMask
            fact.isInverse = source.isInverse
            fact.isSigned  = source.isSigned
            return source.kind != .None

        case .Select:
            return .computeHalves(inst, at) and .classifySelect(inst, at)

        case .Load:
            if .addressStep(inst.c, at) == 0 and not .hasStore and .mask == NoValue
            {
                .facts[inst.dst].kind = .Invariant
                return true
            }

            return .setVector(inst.dst, .wideLoadOp(inst.c, inst.type, at))

        default:
            break
        }

        if inst.op >= .DivS and inst.op <= .RemU
        {
            return .computeHalves(inst, at) and .classifyDivision(inst, at)
        }

        let traits = traits(inst.op)
        if not (traits & .Pure)
        {
            return false
        }

        if traits & .Compare
        {
            return .computeHalves(inst, at) and .classifyCompare(inst, at)
        }

        if inst.flags & (.MemA | .MemB)
        {
            return .computeHalves(inst, at) and .classifyVector(inst, at)
        }

        // Without a vector among its operands, a value is the same everywhere or grows steadily.
        var uses:     UseList
        var isVector: bool
        var isLinear: bool
        var isHalved: bool
        .body().collectUses(inst, ref uses)
        for u in uses.count
        {
            switch .factOf(uses.items[u], at).kind
            {
            case .None, .Search:    return false
            case .Vector, .Partial: isVector = true
            case .Linear:           isLinear = true
            case .Halved:           isHalved = true
            case .Invariant:        break
            }
        }

        if isHalved
        {
            return (not isLinear and not isVector and .classifyHalved(inst, at)) or (.computeHalves(inst, at) and .classifyVector(inst, at))
        }

        if isVector
        {
            return .classifyVector(inst, at)
        }

        if isLinear and .startsHalf(inst, at)
        {
            return true
        }

        .facts[inst.dst].kind = isLinear ? .Linear : .Invariant
        return not isLinear or .classifyLinear(inst, at) or .classifyVector(inst, at)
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
            if .body().values[inst.a].type != .I32 or inst.type != .I64
            {
                return false
            }

            // The test of the loop keeps the counter itself in its range.
            fact.step = step
            if inst.a != .counter or .shift or not .isRanged or isSigned != .isSigned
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

    // Returns the bytes address `index` moves by at each iteration, or `UnknownStep`.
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
            default:         return UnknownStep
            }
        }

        if address.index != NoValue
        {
            let fact = .factOf(address.index, at)
            switch fact.kind
            {
            case .Invariant: break
            case .Linear:    step += fact.step << address.scale
            default:         return UnknownStep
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
            if .groups[group].address.isNear(ref address)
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
        // The address must move by one element at each iteration, in the same direction as the others.
        let isStore = op.shape == .Store
        let size    = op.shape == .Store and op.imm ? cast(u32, op.imm) : 1_u32 << sizeLog2(op.from)
        let move    = .addressStep(index, at)
        let isDown  = move == -cast(s64, size) and .fields == 1
        let step    = isDown ? cast(s64, size) : move
        var added   = op
        if step == 0 and op.shape == .Load and op.type == op.from and .fields == 1 and .mask == NoValue
        {
            // The loop writes too, and only the addresses tell that it is somewhere else.
            let address = .body().addresses[index]
            let group   = .groupOf(address, 0)
            let result  = .addOp(VectorOp{shape: .Spread, type: op.type, from: op.from})
            .accesses.add(Access{result, group, address.disp - .groups[group].address.disp, false})
            .accesses.backPtr().at[0] = at
            return result
        }

        if step != size * .fields
        {
            if .fields > 1 or step <= size or step > size * MaxFields or (step & (size - 1))
            {
                return NoValue
            }

            .stride = cast(u32, step) >> sizeLog2(op.from)
            added   = pickOf(op, .stride)
            if added.shape != .Pick
            {
                return NoValue
            }
        }

        let way = isDown ? -1_s8 : 1
        if .way and .way != way
        {
            return NoValue
        }

        .way = way
        if .mask != NoValue and not .addMask(ref added, at)
        {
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

        let result = .addOp(added)
        .accesses.add(Access{result, group, disp, isStore})
        .accesses.backPtr().at[.field] = at
        return result
    }

    mtd loadOp(address: u32, type: IrType, at: u32)->u32 => .resize(.wideLoadOp(address, type, at), type)

    // Does the same, but elements apart from each other can come in larger lanes.
    mtd wideLoadOp(address: u32, type: IrType, at: u32)->u32
    {
        if sizeLog2(type) == 2 and .fields == 1 and .mask == NoValue and .addressStep(address, at) == 8
        {
            return .halfOfPair(address, at)
        }

        if sizeLog2(type) < 2 and .fields == 1 and .mask == NoValue and .addressStep(address, at) == 8
        {
            return .partOfEight(address, type, at)
        }

        if .halvedStep(address, at) == 1_s64 << sizeLog2(type)
        {
            return .twiceOp(address, type, at)
        }

        return .accessOp(VectorOp{shape: .Load, type: type, from: type}, address, at)
    }

    // Returns the operation that reads one byte, or two, of each element of eight, in lanes of four bytes.
    //
    // The element is read whole, once for all its parts.
    mtd partOfEight(address: u32, type: IrType, at: u32)->u32
    {
        // It starts with the first part that the loop reads, or that it has read when a condition can skip the others.
        var start = .body().addresses[address]
        let place = start.disp
        let size  = 1_s64 << sizeLog2(type)
        var isWhole: bool
        for ref access in .accesses where .isFlat
        {
            let op = ref .body().vectorOps[access.op]
            if op.shape != .Load or op.from != .I64 or op.c != NoValue
            {
                continue
            }

            let known = ref .groups[access.group].address
            let disp  = known.disp + access.disp
            if known.isNear(ref start) and disp <= place and place + size <= disp + 8
            {
                start.disp = disp
            }
        }

        for isEnd in [false, true] where not .isFlat
        {
            for i in .first until .end - 1
            {
                let inst = ref .body().insts[i]
                if inst.op != .Load and not (inst.flags & (.MemA | .MemB))
                {
                    continue
                }

                let from = .body().addresses[inst.c]
                if not from.isNear(ref start)
                {
                    continue
                }

                if isEnd
                {
                    let end = from.disp + (1_s64 << sizeLog2(inst.type))
                    isWhole = isWhole or (from.disp < start.disp + 8 and end >= start.disp + 8)
                }
                else if from.disp <= place and from.disp > place - 8
                {
                    start.disp = Math.min(start.disp, from.disp)
                }
            }
        }

        // A part cannot go past the end of the element.
        let offset = place - start.disp
        if offset % size != 0 or offset + size > 8
        {
            return NoValue
        }

        var pair = .pairAt(start)
        if pair == NoValue
        {
            pair = .accessOp(VectorOp{shape: .Load, type: .I64, from: .I64}, .body().addAddress(start), at)
        }

        if pair == NoValue
        {
            return NoValue
        }

        // Without a read of its last byte, the last iteration would go past the end.
        .needsScalar = .needsScalar or not isWhole
        .body().vectorOps[pair].isRead = true
        let half = .halfOf(pair, offset >= 4 ? 4_u8 : 0)
        let bits = cast(u32, offset & 3) * 8
        let part = bits ? .shiftOp(.ShrU, .I32, half, bits) : half
        return .binaryOp(.And, .I32, part, .constantOp(.I32, zeroExtend(type, Swag.U64.Max)))
    }

    // Returns the half, at `offset`, of the lanes of eight bytes of operation `pair`.
    mtd halfOf(pair: u32, offset: u8)->u32
    {
        for i in pair + 1 until cast(u32, .body().vectorOps.count)
        {
            let op = ref .body().vectorOps[i]
            if op.shape == .Narrow and op.type == .I32 and op.a == pair and op.offset == offset
            {
                return i
            }
        }

        return .addOp(VectorOp{shape: .Narrow, type: .I32, offset: offset, a: pair})
    }

    // Returns the operation that reads one element of four bytes in two, as a half of lanes of eight bytes.
    mtd halfOfPair(address: u32, at: u32)->u32
    {
        // The other half can come from an element that the loop reads too.
        let known = .body().addresses[address]
        var other = NoValue
        var isHigh: bool
        for i in .first until .end - 1
        {
            let inst = ref .body().insts[i]
            if .isFlat or
               (inst.op != .Load and not (inst.flags & (.MemA | .MemB))) or
               sizeLog2(inst.type) != 2
            {
                continue
            }

            let from   = .body().addresses[inst.c]
            let isNear = from.isNear(ref known)
            if isNear and from.disp == known.disp - 4
            {
                other  = inst.c
                isHigh = true
            }
            else if isNear and from.disp == known.disp + 4 and not isHigh
            {
                other = inst.c
            }
        }

        // Without it, the last iteration would read past the end.
        .needsScalar = .needsScalar or other == NoValue
        let index = isHigh ? other : address
        var pair  = .pairAt(.body().addresses[index])
        if pair == NoValue
        {
            pair = .accessOp(VectorOp{shape: .Load, type: .I64, from: .I64}, index, at)
        }

        if pair == NoValue
        {
            return NoValue
        }

        .body().vectorOps[pair].isRead = true
        return .halfOf(pair, isHigh ? 4_u8 : 0)
    }

    // Returns the operation that has read eight bytes at `address`, when nothing was written since.
    mtd pairAt(address: Address)->u32
    {
        var i = cast(u32, .body().vectorOps.count)
        while i > .firstOp
        {
            i -= 1
            let op = ref .body().vectorOps[i]
            if op.shape == .Store
            {
                break
            }

            if op.shape != .Load or op.from != .I64 or op.c != NoValue
            {
                continue
            }

            for access in .accesses where access.op == i
            {
                let group = .groups[access.group].address
                if group.isNear(ref address) and group.disp + access.disp == address.disp
                {
                    return i
                }
            }
        }

        return NoValue
    }

    // Makes memory operation `op` work on the lanes that the current condition selects.
    mtd addMask(op: *VectorOp, at: u32)->bool
    {
        // Only larger lanes have such an instruction.
        let size = sizeLog2(op.type)
        let fact = .factOf(.mask, at)
        if size < 2 or
           op.from != op.type or
           op.shape == .Pick or
           fact.kind != .Vector or
           not fact.isMask
        {
            return false
        }

        let mask = .resize(fact.index, integerOf(size))
        if mask == NoValue
        {
            return false
        }

        op.c = fact.isInverse ? .maskedOp(mask, true, .constantOp(integerOf(size), Swag.U64.Max)) : mask
        return true
    }

    // Returns the operation that loads one of `stride` elements, or `op` when shuffles do not do it.
    func pickOf(op: VectorOp, stride: u32)->VectorOp
    {
        let isPair = stride == 2
        if op.shape == .Load and isPair and sizeLog2(op.from) == 3
        {
            return VectorOp{shape: .Pick, type: op.from, from: op.from, imm: stride}
        }

        // The smaller elements of half a register come from 16 bytes.
        if op.shape != .Load or sizeLog2(op.from) > (isPair ? 1_u8 : 0)
        {
            return op
        }

        let type = isPair and op.from == .I8 ? IrType.I16 : .I32
        return VectorOp{shape: .Pick, type: type, from: op.from, imm: stride}
    }

    mtd classifyStore(inst: *const Inst, at: u32)->bool
    {
        if inst.form == .SwapBytes
        {
            let value = .operand(inst.b, inst.type, at)
            if value == NoValue
            {
                return false
            }

            let swapped = .bitsOp(.SwapBytes, inst.type, value)
            let store   = VectorOp{shape: .Store, type: inst.type, from: inst.type, a: swapped}
            return .accessOp(store, inst.c, at) != NoValue
        }

        let stride = .strideOf(inst, at)
        if stride
        {
            .hasWeave = true
            if .isWoven
            {
                return .classifyWeave(inst, stride, at)
            }
        }

        var value = NoValue
        if inst.flags & .ImmB
        {
            value = .constantOp(inst.type, inst.imm)
        }
        else
        {
            let fact = .factOf(inst.b, at)
            if .mask == NoValue and
               fact.kind == .Vector and
               sizeLog2(.body().vectorOps[fact.index].type) > sizeLog2(inst.type)
            {
                return .classifyNarrowStore(inst, fact, at)
            }

            value = .operand(inst.b, inst.type, at)
        }

        let store = VectorOp{shape: .Store, type: inst.type, from: inst.type, a: value}
        return value != NoValue and .accessOp(store, inst.c, at) != NoValue
    }

    // Stores the low bits of lanes that are wider than the elements in memory.
    mtd classifyNarrowStore(inst: *const Inst, fact: Fact, at: u32)->bool
    {
        if not .setField(fact.field)
        {
            return false
        }

        var value = fact.index
        if fact.isMask
        {
            value = .numberOf(fact, .body().vectorOps[value].type)
        }

        // Go back to what was extended.
        while .body().vectorOps[value].shape == .Widen and sizeLog2(.body().vectorOps[value].type) > sizeLog2(inst.type)
        {
            value = .body().vectorOps[value].a
        }

        // A store takes a half or a quarter of the lanes.
        if value != NoValue and .body().vectorOps[value].type == .I64 and inst.type != .I32
        {
            value = .resize(value, .I32)
        }

        if value == NoValue
        {
            return false
        }

        value = .lowOf(value, inst.type == .I8 ? [IrType.I8, .I16] : [inst.type, inst.type])
        let op   = ref .body().vectorOps[value]
        let type = op.type
        op.isRead = true
        if sizeLog2(type) == sizeLog2(inst.type)
        {
            return .accessOp(VectorOp{shape: .Store, type: inst.type, from: inst.type, a: value}, inst.c, at) != NoValue
        }

        if isFloat(type) or isFloat(inst.type)
        {
            return false
        }

        // Packing saturates, except for one half of the bits of a pair of lanes.
        let most  = zeroExtend(inst.type, Swag.U64.Max)
        let mask  = type == .I64 or op.max <= most ? NoValue : .constantOp(type, most)
        let store = VectorOp{shape: .Store, type: type, from: inst.type, a: value, b: mask}
        return .accessOp(store, inst.c, at) != NoValue
    }

    mtd classifyVector(inst: *const Inst, at: u32)->bool
    {
        if .classifyTruth(inst, at)
        {
            return true
        }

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
            if not (inst.flags & .ImmB)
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

        case .CountOnes, .LeadingZeros, .TrailingZeros, .SwapBytes:
            let a = inst.flags & .MemA ? .loadOp(inst.c, inst.type, at) : .operand(inst.a, inst.type, at)
            return a != NoValue and .setVector(inst.dst, .bitsOp(inst.op, inst.type, a))

        case .BitCast:

            // The lanes have the same bits.
            let a = .operand(inst.a, .body().values[inst.a].type, at)
            return a != NoValue and .setVector(inst.dst, a)

        case .NegF:
            let a    = .operand(inst.a, inst.type, at)
            let sign = inst.type == .F64 ? 0x8000_0000_0000_0000_u64 : 0x8000_0000
            return a != NoValue and .addBinary(inst.dst, inst.type, .Xor, a, .constantOp(inst.type, sign))

        case .SqrtF:
            return .addUnary(inst, inst.type, VectorCode{inst.type == .F64 ? .P66 : .None, .Op0F, 0x51}, at)

        case .FloorF, .CeilF, .TruncF:
            return .addUnary(inst, inst.type, roundCodeOf(inst.type), at, roundModeOf(inst.op))

        case .RoundF:
            let a = .operand(inst.a, inst.type, at)
            if a == NoValue
            {
                return false
            }

            // The halves have the sign of the lanes.
            let sign = .binaryOp(.And, inst.type, a, .constantOp(inst.type, signBitOf(inst.type)))
            let half = .binaryOp(.Or, inst.type, sign, .constantOp(inst.type, belowHalfOf(inst.type)))
            let sum  = .binaryOp(.AddF, inst.type, a, half)
            return .setVector(inst.dst, .addOp(VectorOp{shape: .Unary, type: inst.type, code: roundCodeOf(inst.type), a: sum, imm: roundModeOf(.TruncF)}))

        case .FloatToFloat, .FloatToIntS:
            if inst.type == .F64
            {
                return .convertWidth(inst, at, .F32)
            }

            if .body().values[inst.a].type == .F64 and
               (inst.type == .F32 or inst.type == .I32)
            {
                return .convertWidth(inst, at, .F64)
            }

            return inst.type == .I32 and .addUnary(inst, .F32, VectorCode{.PF3, .Op0F, 0x5B}, at)

        case .IntToFloatS, .IntToFloatU:
            return .classifyIntToFloat(inst, at)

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
        if inst.op == .Mul and (inst.flags & .ImmB) and a != NoValue
        {
            let product = .productOp(inst.type, a, zeroExtend(inst.type, inst.imm))
            if product != NoValue
            {
                return .setVector(inst.dst, product)
            }
        }

        let b = .secondOperand(inst, at)
        return a != NoValue and b != NoValue and .addBinary(inst.dst, inst.type, inst.op, a, b)
    }

    // Signed powers need only the bias for truncation toward zero. A negative
    // divisor reverses the quotient and leaves the remainder unchanged.
    mtd divideByPower(inst: *const Inst, a, bits, shift: u32, isNegative: bool)->bool
    {
        let type     = inst.type
        let sign     = .shiftOp(.ShrS, type, a, bits - 1)
        let bias     = .shiftOp(.ShrU, type, sign, bits - shift)
        let adjusted = .binaryOp(.Add, type, a, bias)
        if inst.op == .RemS
        {
            let mask    = Swag.U64.Max << shift
            let rounded = .binaryOp(.And, type, adjusted, .constantOp(type, mask))
            return .setVector(inst.dst, .binaryOp(.Sub, type, a, rounded))
        }

        if isNegative and type == .I64
        {
            // Reverse the subtraction that restores the sign of a shifted qword.
            let low  = .shiftOp(.ShrU, type, adjusted, shift)
            let high = .constantOp(type, 1_u64 << (63 - shift))
            return .setVector(inst.dst, .binaryOp(.Sub, type, high, .binaryOp(.Xor, type, low, high)))
        }

        let quotient = .shiftOp(.ShrS, type, adjusted, shift)
        return .setVector(inst.dst, isNegative ? .binaryOp(.Sub, type, .constantOp(type, 0), quotient) : quotient)
    }

    // With byte operands the reciprocal rounded up to 16 fractional bits gives the
    // exact quotient. Its error times the dividend is below 255 / 65536, smaller
    // than the distance 1 / divisor between two consecutive fractions.
    mtd divideBytes(inst: *const Inst, a: u32, divisor: u64, isSigned: bool)->bool
    {
        let below     = isSigned and cast #bit(s64, divisor) < 0
        let magnitude = below ? 0_u64 - #wrap divisor : divisor
        let wide      = .widen(a, .I16, isSigned)
        if magnitude <= 1 or wide == NoValue
        {
            return false
        }

        let factor   = .constantOp(.I16, (65535 / magnitude) + 1)
        let code     = VectorCode{.P66, .Op0F, isSigned ? 0xE5 : 0xE4}
        var quotient = .addOp(VectorOp{shape: .Binary, type: .I16, code: code, a: wide, b: factor})
        if isSigned
        {
            // Powers of two took the shift path. The reciprocal is strictly above
            // the exact one, so each negative product rounds down one too far.
            quotient = .binaryOp(.Add, .I16, quotient, .shiftOp(.ShrU, .I16, wide, 15))
        }

        if inst.op == .RemS or inst.op == .RemU
        {
            let product = .binaryOp(.Mul, .I16, quotient, .constantOp(.I16, magnitude))
            quotient = .binaryOp(.Sub, .I16, wide, product)
        }
        else if below
        {
            quotient = .binaryOp(.Sub, .I16, .constantOp(.I16, 0), quotient)
        }

        let result = .resize(quotient, .I8)
        return result != NoValue and .setVector(inst.dst, result)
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

        // The scalar path keeps some qword divisors in registers, including the minimum.
        var raw = inst.imm
        if not (inst.flags & .ImmB) and ((inst.flags & .MemB) or not .body().constantOf(inst.b, ref raw))
        {
            return false
        }

        let isSigned = inst.op == .DivS or inst.op == .RemS
        let bits     = 8_u32 << sizeLog2(type)
        let divisor  = isSigned ? cast #bit(u64, signExtend(type, raw)) : zeroExtend(type, raw)
        if divisor == 0 or isSigned and (divisor == 1 or divisor == Swag.U64.Max)
        {
            return false
        }

        if isSigned
        {
            let below     = cast #bit(s64, divisor) < 0
            let magnitude = below ? 0_u64 - #wrap divisor : divisor
            if Math.isPowerOf2(magnitude)
            {
                return .divideByPower(inst, a, bits, cast(u32, Math.trailingZeros(magnitude)), below)
            }
        }

        if type == .I8
        {
            return .divideBytes(inst, a, divisor, isSigned)
        }

        if type == .I64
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

    // Multiplies by a constant with a shift and a sum, when one of each is enough: the processor takes ten cycles
    // for a product of 32 bits, and has none of 64 bits.
    mtd productOp(type: IrType, a: u32, factor: u64)->u32
    {
        if factor == 0 or type != .I8 and type != .I32 and type != .I64
        {
            return NoValue
        }

        let size = maskOf(type)
        for op in [IrOp.Add, .Sub]
        {
            let power = op == .Add ? factor - 1 : (factor + #wrap 1) & size
            if factor != 1 and power != 0 and Math.isPowerOf2(power)
            {
                return .binaryOp(op, type, .shiftOp(.Shl, type, a, Math.trailingZeros(power)), a)
            }
        }

        return Math.isPowerOf2(factor) ? .shiftOp(.Shl, type, a, Math.trailingZeros(factor)) : NoValue
    }

    // Each half of a shuffle reads the same sixteen bytes.
    mtd byteTable(type: IrType, low: u64, step: u8)->u32
    {
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let op = ref .body().vectorOps[i]
            if op.shape == .ByteTable and op.type == type and op.imm == low and op.offset == step
            {
                return i
            }
        }

        return .addOp(VectorOp{shape: .ByteTable, type: type, imm: low, offset: step})
    }

    // Counts bits or exchanges bytes within each lane.
    mtd bitsOp(op: IrOp, type: IrType, a: u32)->u32
    {
        const Shuffle = VectorCode{.P66, .Op0F38, 0x00}
        if op == .SwapBytes
        {
            let order = type == .I16 ? 0x0607_0405_0203_0001_u64 : type == .I32 ? 0x0405_0607_0001_0203_u64 : 0x0001_0203_0405_0607_u64
            return .addOp(VectorOp{shape: .Binary, type: type, code: Shuffle, a: a, b: .byteTable(type, order, 8)})
        }

        let width = cast(u64, 8) << sizeLog2(type)
        var value = a
        if op == .TrailingZeros
        {
            // The bits below the lowest one.
            let ones = .constantOp(type, Swag.U64.Max)
            value = .binaryOp(.And, type, .binaryOp(.Xor, type, value, ones), .binaryOp(.Add, type, value, ones))
        }
        else if op == .LeadingZeros
        {
            // The bits above the highest one.
            for step in [1_u64, 2, 4, 8, 16, 32] where step < width
            {
                value = .binaryOp(.Or, type, value, .shiftOp(.ShrU, type, value, step))
            }

            value = .binaryOp(.Xor, type, value, .constantOp(type, Swag.U64.Max))
        }

        // A nibble from 8 to 15 has one more set bit than the corresponding one from 0 to 7.
        let counts = .byteTable(type, 0x0302_0201_0201_0100, 1)
        let mask   = .constantOp(type, 0x0F0F_0F0F_0F0F_0F0F)
        let low    = .binaryOp(.And, type, value, mask)
        let high   = .binaryOp(.And, type, .shiftOp(.ShrU, type, value, 4), mask)
        let left   = .addOp(VectorOp{shape: .Binary, type: type, code: Shuffle, a: counts, b: low})
        let right  = .addOp(VectorOp{shape: .Binary, type: type, code: Shuffle, a: counts, b: high})
        let bytes  = .binaryOp(.Add, type, left, right)
        if type == .I64
        {
            return .pairOp(PairSumBytes, type, bytes, .constantOp(type, 0))
        }

        // Each byte holds at most eight, so neither the addition above nor either pair sum can overflow.
        let ones  = .constantOp(type, 0x0101_0101)
        let words = .addOp(VectorOp{shape: .Binary, type: type, code: VectorCode{.P66, .Op0F38, 0x04}, a: bytes, b: ones})
        let total = .pairOp(PairSumWords, type, words, .constantOp(type, 0x0001_0001))
        .body().vectorOps[total].isByteSum = true
        .body().vectorOps[total].max       = 32
        return total
    }

    // A load used once can widen in memory. Otherwise pair two registers
    // of doubles with one of dwords. A broadcast has no second register.
    mtd convertWidth(inst: *const Inst, at: u32, from: IrType)->bool
    {
        if inst.type == .F64 and .convertLoad(inst, at, from)
        {
            return true
        }

        if .hasOneSize()
        {
            return false
        }

        let input = .operand(inst.a, from, at)
        if input == NoValue or .body().vectorOps[input].shape.isShared()
        {
            return false
        }

        let shape = inst.type == .F64 ? VectorShape.ToDouble : .FromDouble
        return .setVector(inst.dst, .addOp(VectorOp{shape: shape, from: from, type: inst.type, a: input}))
    }

    // The conversion to doubles takes exactly half a vector from memory.
    mtd convertLoad(inst: *const Inst, at: u32, from: IrType)->bool
    {
        if inst.type != .F64 or .fields != 1 or .body().values[inst.a].uses != 1
        {
            return false
        }

        let load = .body().onlyDef(inst.a)
        if not load or load.op != .Load or load.type != from
        {
            return false
        }

        let fact = .factOf(inst.a, at)
        if fact.kind != .Vector
        {
            return false
        }

        let op = ref .body().vectorOps[fact.index]
        return op.shape == .Load and
               op.from == from and
               op.type == from and
               not op.isRead and
               op.c == NoValue and
               .setField(fact.field) and
               .extendLoad(fact.index, .F64, false) and
               .setVector(inst.dst, fact.index)
    }

    // Each low bit is worth 1 at 2^52 and 2^32 at 2^84. Split the input at
    // bit 32 and place the two halves in those ranges. The high bias includes
    // the low one, so the subtraction is exact and only the final sum rounds.
    mtd integerToDouble(a: u32, isSigned: bool)->u32
    {
        const Low      = 0x4330_0000_0000_0000_u64
        const High     = 0x4530_0000_0000_0000_u64
        const Together = 0x4530_0000_0010_0000_u64

        let lower = .binaryOp(.And, .I64, a, .constantOp(.I64, 0xFFFF_FFFF))
        let low   = .binaryOp(.Or, .I64, lower, .constantOp(.I64, Low))
        let upper = .shiftOp(.ShrU, .I64, a, 32)

        // Flipping the original sign bit adds 2^63, which the bias removes.
        let sign = isSigned ? 0x8000_0000_u64 : 0
        let bits = .binaryOp(.Xor, .I64, upper, .constantOp(.I64, High | sign))
        let high = .binaryOp(.SubF, .F64, bits, .constantOp(.F64, Together | sign))
        return .binaryOp(.AddF, .F64, high, low)
    }

    // Converts integers to floats.
    mtd classifyIntToFloat(inst: *const Inst, at: u32)->bool
    {
        const Convert   = VectorCode{.None, .Op0F, 0x5B}
        const LowStart  = 0x4B00_0000_u64     // 2^23, whose last bit is worth 1
        const HighStart = 0x5300_0000_u64     // 2^39, whose last bit is worth 2^16
        const BothStart = 0x5300_0080_u64     // Their sum

        let from = .body().values[inst.a].type
        if from == .I64
        {
            // The unsigned scalar conversion rounds to a double first.
            // Signed inputs round once, directly to a single.
            if inst.type == .F32 and (inst.op == .IntToFloatS or .hasOneSize())
            {
                return false
            }

            let value = .operand(inst.a, from, at)
            if value == NoValue
            {
                return false
            }

            let wide = .integerToDouble(value, inst.op == .IntToFloatS)
            if inst.type == .F64
            {
                return .setVector(inst.dst, wide)
            }

            return .setVector(inst.dst, .addOp(VectorOp{shape: .FromDouble, from: .F64, type: .F32, a: wide}))
        }

        if inst.op == .IntToFloatS and from == .I32 and inst.type == .F64
        {
            return .convertWidth(inst, at, .I32)
        }

        let isSigned = inst.op == .IntToFloatS
        let a        = .widen(.operand(inst.a, from, at), inst.type == .F64 ? .I64 : .I32, isSigned)
        if a == NoValue
        {
            return false
        }

        if inst.type == .F64
        {
            // At 2^52 each bit pattern advances by one. The extra 2^31 covers
            // negative inputs, so both signed and unsigned sums stay in that range.
            let bias = .constantOp(.I64, 0x4330_0000_8000_0000)
            let bits = .binaryOp(.Add, .I64, a, bias)
            return .setVector(inst.dst, .binaryOp(.SubF, .F64, bits, bias))
        }

        if isSigned or .body().vectorOps[a].max <= greatestSigned(.I32)
        {
            return .setVector(inst.dst, .addOp(VectorOp{shape: .Unary, type: .F32, code: Convert, a: a}))
        }

        // Put each half in the low bits of a float. Both are exact and only the last addition rounds.
        let low   = .binaryOp(.And, .I32, a, .constantOp(.I32, 0xFFFF))
        let first = .binaryOp(.Or, .I32, low, .constantOp(.I32, LowStart))
        let high  = .binaryOp(.Or, .I32, .shiftOp(.ShrU, .I32, a, 16), .constantOp(.I32, HighStart))
        let rest  = .binaryOp(.SubF, .F32, high, .constantOp(.I32, BothStart))
        return .setVector(inst.dst, .binaryOp(.AddF, .F32, rest, first))
    }

    // Shifts each lane of `a` by `amount` bits.
    mtd shiftOp(op: IrOp, type: IrType, a: u32, amount: u64)->u32
    {
        if amount == 0
        {
            return a
        }

        if type == .I8
        {
            if op == .Shl and amount == 1
            {
                return .binaryOp(.Add, type, a, a)
            }

            if op == .ShrS and amount == 7
            {
                return .addOp(VectorOp{shape: .Binary, type: type, code: vectorCodeOf(.LtS, type), a: .constantOp(type, 0), b: a})
            }

            // Clear every bit that would cross the byte boundary during a word shift.
            let isLeft = op == .Shl
            let mask   = isLeft ? 0xFF_u64 >> amount : (0xFF_u64 << amount) & 0xFF
            let source = .binaryOp(.And, type, a, .constantOp(type, mask))
            let low    = .addOp(VectorOp{shape: .Shift, type: type, code: VectorCode{.P66, .Op0F, 0x71}, a: source, b: isLeft ? 6_u32 : 2, imm: amount})
            if op != .ShrS
            {
                return low
            }

            let sign = .constantOp(type, 1_u64 << (7 - amount))
            return .binaryOp(.Sub, type, .binaryOp(.Xor, type, low, sign), sign)
        }

        // AVX2 can shift qwords logically. Flip the surviving sign bit and subtract its
        // weight to extend it again. A shift to the sign alone takes one comparison.
        if op == .ShrS and type == .I64
        {
            if amount >= 63
            {
                return .addOp(VectorOp{shape: .Binary, type: type, code: vectorCodeOf(.LtS, type), a: .constantOp(type, 0), b: a})
            }

            let low  = .shiftOp(.ShrU, type, a, amount)
            let sign = .constantOp(type, 1_u64 << (63 - amount))
            return .binaryOp(.Sub, type, .binaryOp(.Xor, type, low, sign), sign)
        }

        let field = op == .Shl ? 6_u32 : op == .ShrS ? 4 : 2
        let code  = VectorCode{.P66, .Op0F, 0x70 + cast(u16, sizeLog2(type))}
        return .addOp(VectorOp{shape: .Shift, type: type, code: code, a: a, b: field, imm: amount})
    }

    mtd classifyMulAdd(inst: *const Inst, at: u32)->bool
    {
        let a      = .operand(inst.a, inst.type, at)
        let b      = (inst.flags & .MemB) ? .loadOp(inst.c, inst.type, at) : .operand(inst.c, inst.type, at)
        let addend = .operand(inst.b, inst.type, at)
        let code   = VectorCode{.P66, .Op0F38, MulAddCode}
        return a != NoValue and
               b != NoValue and
               addend != NoValue and
               .setVector(inst.dst, .addOp(VectorOp{shape: .MulAdd, type: inst.type, code: code, a: a, b: b, c: addend}))
    }

    mtd fitsSignedDword(index: u32)->bool
    {
        let op = ref .body().vectorOps[index]
        return op.max <= greatestSigned(.I32) or
               (op.isSigned and (op.shape == .Widen or (op.shape == .Load and op.from != .I64))) or
               .differenceFits(index, .I32)
    }

    // Subtracting two values between zero and the signed maximum cannot reach the signed minimum.
    mtd differenceFits(index: u32, type: IrType)->bool
    {
        let op = ref .body().vectorOps[index]
        return op.shape == .Binary and
               op.code.map == .Op0F and
               op.code.opcode == vectorCodeOf(.Sub, op.type).opcode and
               .body().vectorOps[op.a].max <= greatestSigned(type) and
               .body().vectorOps[op.b].max <= greatestSigned(type)
    }

    // A word product has the correct low byte. For the other byte, zero the
    // low half of one factor and copy the high byte of the other to its low half.
    mtd byteProduct(a, b: u32)->u32
    {
        let lowMask = .byteTable(.I8, 0x00FF_00FF_00FF_00FF, 0)
        let product = vectorCodeOf(.Mul, .I16)
        let pair    = .addOp(VectorOp{shape: .Binary, type: .I8, code: product, a: a, b: b})
        let low     = .binaryOp(.And, .I8, pair, lowMask)
        let odd     = .addOp(VectorOp{shape: .Binary, type: .I8, code: VectorCode{.P66, .Op0F, 0xDF}, a: lowMask, b: a})
        var factor  = b
        let other   = ref .body().vectorOps[b]
        if other.shape != .Constant and other.shape != .Broadcast
        {
            let places = .byteTable(.I8, 0x0707_0505_0303_0101, 8)
            factor = .addOp(VectorOp{shape: .Binary, type: .I8, code: VectorCode{.P66, .Op0F38, 0x00}, a: b, b: places})
        }

        let high = .addOp(VectorOp{shape: .Binary, type: .I8, code: product, a: odd, b: factor})
        return .binaryOp(.Or, .I8, low, high)
    }

    mtd lowProduct(a, b: u32)->u32
    {
        return .addOp(VectorOp{shape: .Binary, type: .I64, code: wideProductCode(false), a: a, b: b})
    }

    // Only the two cross products contribute beyond the product of low halves.
    // The high halves multiplied together start at bit 64 and disappear.
    mtd fullProduct(a, b: u32)->u32
    {
        let low   = .lowProduct(a, b)
        let most  = maskOf(.I32)
        var cross = NoValue
        if .body().vectorOps[a].max > most
        {
            cross = .lowProduct(.shiftOp(.ShrU, .I64, a, 32), b)
        }

        if a != b and .body().vectorOps[b].max > most
        {
            let other = .lowProduct(a, .shiftOp(.ShrU, .I64, b, 32))
            cross = cross == NoValue ? other : .binaryOp(.Add, .I64, cross, other)
        }

        return .binaryOp(.Add, .I64, low, .shiftOp(.Shl, .I64, cross, a == b ? 33 : 32))
    }

    mtd addBinary(dst: u32, type: IrType, op: IrOp, a, b: u32)->bool
    {
        if op == .Mul and type == .I8
        {
            return .setVector(dst, .byteProduct(a, b))
        }

        var code = vectorCodeOf(op, type)
        if op == .Mul and type == .I64
        {
            // Both factors must fit the same interpretation of their low 32 bits.
            let most = zeroExtend(.I32, Swag.U64.Max)
            if .body().vectorOps[a].max <= most and .body().vectorOps[b].max <= most
            {
                code = wideProductCode(false)
            }
            else if .fitsSignedDword(a) and .fitsSignedDword(b)
            {
                code = wideProductCode(true)
            }
            else
            {
                return .setVector(dst, .fullProduct(a, b))
            }
        }

        return code.opcode != 0 and .setVector(dst, .addOp(VectorOp{shape: .Binary, type: type, code: code, a: a, b: b}))
    }

    mtd addUnary(inst: *const Inst, from: IrType, code: VectorCode, at: u32, imm: u8 = 0)->bool
    {
        if .body().values[inst.a].type != from
        {
            return false
        }

        let a = .operand(inst.a, from, at)
        return a != NoValue and .setVector(inst.dst, .addOp(VectorOp{shape: .Unary, type: inst.type, code: code, a: a, imm: imm}))
    }

    // Makes the elements that come from the same bytes share the instruction that reads them.
    mtd joinPicks()
    {
        const HalfBytes = VectorBytes / 2

        for access, i in .accesses
        {
            let first = .body().vectorOps[access.op]
            if first.shape != .Pick or first.scalar != NoValue or sizeLog2(first.from) == 3
            {
                continue
            }

            // Nothing may write there in between.
            var end = i
            while end < .accesses.count and not .accesses[end].isStore
            {
                end += 1
            }

            var least = access.disp
            for other in .accesses[i until end] where other.group == access.group
            {
                let op = ref .body().vectorOps[other.op]
                if op.shape == .Pick and op.scalar == NoValue
                {
                    least = Math.min(least, other.disp)
                }
            }

            let size  = 1_u32 << sizeLog2(first.from)
            let count = HalfBytes >> sizeLog2(first.type)
            let reach = cast(u32, first.imm) * size * (count - 1) + size
            for other in .accesses[i until end] where other.group == access.group and other.disp - least <= cast(s64, HalfBytes - reach)
            {
                let op = ref .body().vectorOps[other.op]
                if op.shape == .Pick and
                   op.scalar == NoValue and
                   op.type == first.type and
                   op.from == first.from and
                   op.imm == first.imm
                {
                    op.scalar = access.op
                    op.offset = cast(u8, other.disp - least)
                }
            }
        }
    }

    // Undoes this, which takes registers. Returns whether there was something to undo.
    mtd separatePicks()->bool
    {
        var isDone: bool
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let op = ref .body().vectorOps[i]
            if op.shape == .Pick and op.a != NoValue
            {
                .body().vectorOps[op.a].address = NoValue
                op.a      = NoValue
                op.offset = 0
                isDone    = true
            }
        }

        return isDone
    }

    // Computes each operand just before the first operation that reads it, which takes fewer registers. No load goes
    // past a store. Returns whether the order changed.
    mtd delayLoads()->bool
    {
        if not .totals.isEmpty() or not .searches.isEmpty()
        {
            return false
        }

        let count = cast(u32, .body().vectorOps.count) - .firstOp
        .order.clear()
        .placeOf.clear()
        .placeOf.resize(count)
        .placeOf.fill(NoValue)
        for i in count where .body().vectorOps[.firstOp + i].shape == .Store
        {
            for operand in operandsOf(ref .body().vectorOps[.firstOp + i]) where operand != NoValue
            {
                .orderOp(operand - .firstOp)
            }

            for k in i
            {
                let shape = .body().vectorOps[.firstOp + k].shape
                if shape == .Load or shape == .Twice or shape == .Fetch or shape == .Pick
                {
                    .orderOp(k)
                }
            }

            .orderOp(i)
        }

        var isSame = true
        for i, at in .order
        {
            isSame = isSame and i == at
        }

        if isSame or .order.count != count
        {
            return false
        }

        var ops: Array!{VectorOp}
        for i in .order
        {
            var op = .body().vectorOps[.firstOp + i]
            op.a = .newPlace(op.a)
            op.b = op.shape == .Shift ? op.b : .newPlace(op.b)
            op.c = .newPlace(op.c)
            ops.add(op)
        }

        .body().vectorOps.resize(.firstOp)
        .body().vectorOps.add(ops.toSlice())
        for ref access in .accesses
        {
            access.op = .newPlace(access.op)
        }

        return true
    }

    // Adds an operation to the order, after its operands.
    mtd orderOp(index: u32)
    {
        if .placeOf[index] != NoValue
        {
            return
        }

        for operand in operandsOf(ref .body().vectorOps[.firstOp + index]) where operand != NoValue
        {
            .orderOp(operand - .firstOp)
        }

        .placeOf[index] = cast(u32, .order.count)
        .order.add(index)
    }

    mtd const newPlace(op: u32)->u32 => op == NoValue ? NoValue : .firstOp + .placeOf[op - .firstOp]

    // Fits the operations to registers.
    mtd lower()->bool
    {
        .joinPicks()
        if not .lowering.run(.body(), .firstOp, ref .laneSize)
        {
            return false
        }

        // Follow the operations where they went.
        var kept = 0_u32
        for access in .accesses
        {
            let op = .lowering.newIndex(access.op)
            if op != NoValue
            {
                .accesses[kept]    = access
                .accesses[kept].op = op
                kept += 1
            }
        }

        .accesses.resize(kept)
        for ref total in .totals
        {
            total.op   = .lowering.newIndex(total.op)
            total.side = .lowering.newIndex(total.side)
        }

        // Each accumulator of a search knows the other one.
        for ref search in .searches
        {
            search.index = .lowering.newIndex(search.index)
            let op    = .totals[search.best].op
            let best  = ref .body().vectorOps[op]
            let index = ref .body().vectorOps[search.index]
            best.b        = search.index
            index.b       = op
            best.isSigned = search.isSigned
            best.isMax    = search.isMax
            best.isLast   = search.isLast
            index.isLast  = search.isLast
        }

        return .body().vectorOps.count != .firstOp
    }

    // Returns whether a step can work on the low halves of the registers, the others being zero.
    mtd canHalve()->bool
    {
        // Larger lanes leave few iterations to the scalar loop.
        if .fields > 1 or (.laneSize != 0 and not .usesWordStep())
        {
            return false
        }

        var isInterleaved: bool
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            isInterleaved = isInterleaved or .body().vectorOps[i].isInterleaved
        }

        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let op = ref .body().vectorOps[i]
            switch op.shape
            {
            case .Load, .Store:
                if isInterleaved and (op.level or op.type != op.from)
                {
                    return false
                }

            case .Accumulate:
                if op.level and not isInterleaved
                {
                    // The step uses fewer registers, which are whole.
                    continue
                }

                // Zero must not change the total, and a constant has no zero.
                var isFound: bool
                for known in [IrOp.Add, .Sub, .Or, .Xor] where not .body().vectorOps[op.b].shape.isShared()
                {
                    let code = vectorCodeOf(known, op.type)
                    isFound = isFound or (code.opcode == op.code.opcode and code.map == op.code.map)
                }

                if not isFound
                {
                    return false
                }

            case .Twice, .Fetch, .Pick, .MulHigh, .Index, .Keep:
                return false

            default:
                break
            }
        }

        return true
    }

    // One register of words already gives sixteen products and takes several accumulators.
    // Finish with a half step to leave at most seven products to the scalar loop.
    mtd usesWordStep()->bool => .isWordDot and .laneSize == 1 and .fields == 1 and not .hasStore

    // Returns the number of copies to try first.
    mtd mostCopies()->u32
    {
        const Common = 32_u32
        if .usesWordStep()
        {
            return 1
        }

        // Lanes of several sizes come with more elements at once, which a short loop does not have.
        let lanes = VectorBytes >> .laneSize
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let op = ref .body().vectorOps[i]
            if op.level or op.code.opcode == PairSumBytes or op.code.opcode == PairSumWords
            {
                return lanes * 2 > Common ? 1_u32 : 2
            }
        }

        return 2
    }

    // Checks what the loop leaves behind.
    mtd checkResults()->bool
    {
        for ref weave in .weaves where weave.count != weave.stride
        {
            return false
        }

        for total in .totals
        {
            // The accumulator must hold in the end what the next iteration starts from.
            let fact = ref .facts[total.value]
            if fact.kind != .Partial or
               not total.phase or
               fact.phase != total.phase or
               .totals[fact.index].value != total.value
            {
                return false
            }
        }

        for search in .searches where not search.isFound or .way < 0
        {
            return false
        }

        // The numbers of the iterations would be in the other order.
        for i in .firstOp until cast(u32, .body().vectorOps.count) where .way < 0
        {
            if .body().vectorOps[i].shape == .Index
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
            let isTotal = fact.kind == .Partial and fact.phase == .totals[fact.index].phase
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

        // Each step adds the number of iterations, known later. Nothing shares this constant.
        let ops = .body().vectorOps
        for i in .firstOp until cast(u32, ops.count) where ops[i].shape == .Index
        {
            .body().vectorOps[i].b = cast(u32, .body().vectorOps.count)
            .body().vectorOps.add(VectorOp{shape: .Constant, type: ops[i].type, scalar: 0})
        }

        .laneSize = size
        return true
    }

    // Returns whether each operation does its work on all the fields.
    mtd haveAllFields()->bool
    {
        let all = (1_u32 << .fields) - 1
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let op = ref .body().vectorOps[i]
            if not op.shape.isShared() and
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

// Code of the vector loop.
private impl Vectorizer
{
    mtd emit(inst: Inst)
    {
        .insts.add(inst)
        .lastBlock().end = cast(u32, .insts.count)
    }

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
            last.type = type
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

    // The limit may never reach the vector loop, for example after masking a count.
    mtd mostTurns(count: Known)->u64
    {
        if count.kind == .Constant
        {
            return count.bits
        }

        if count.kind == .Value and count.value < .firstTemporary
        {
            // The loop can count in 64 bits after widening a masked 32-bit limit.
            var type  = IrType.I64
            var value = count.value
            var def   = .body().onlyDef(value)
            if def and
               def.op == .ExtendU and
               def.form == .None and
               def.flags == .Zero and
               .body().values[def.a].type == .I32
            {
                type  = .I32
                value = def.a
                def   = .body().onlyDef(value)
            }

            var a, b: u64
            if def and
               def.op == .Select and
               def.form != .Count and
               .body().constantOf(def.a, ref a) and
               .body().constantOf(def.b, ref b)
            {
                return Math.max(a, b)
            }

            if def and def.type == type and def.form == .None
            {
                if def.op == .Sub and
                   def.flags == .Zero and
                   .body().constantOf(def.a, ref a) and
                   .body().mostUnsigned(def.b, type) <= a
                {
                    return a
                }

                if def.op == .Add and def.flags == .ImmB
                {
                    let most = .body().mostUnsigned(def.a, type)
                    if most <= Swag.U64.Max - def.imm
                    {
                        return most + def.imm
                    }
                }

                return .body().mostUnsigned(value, type)
            }
        }

        return Swag.U64.Max
    }

    mtd buildLoop(copies, clobbers: u32)->bool
    {
        let width = (VectorBytes >> .laneSize) * copies / .fields
        var hasWideProduct: bool
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let op = .body().vectorOps[i]
            if op.shape == .Index
            {
                .body().vectorOps[op.b].imm = repeatLane(op.type, op.imm ? op.imm * #wrap width : width)
            }
            else if op.shape == .Binary and op.type == .I64
            {
                hasWideProduct = hasWideProduct or isWideProduct(op.code)
            }
        }

        .isScalarUsed = false
        .beginBlock(.depth - 1)
        .computeStarts()

        // Count the iterations.
        var start = .facts[.counter].start
        if .shift
        {
            start = .binary(.Add, .type, start, constant(.type, zeroExtend(.type, .shift)))
        }

        let limit = .limit == NoValue ? constant(.type, .limitImm) : .startOf(.limit)
        let low   = .isDown ? limit : start
        let high  = .isDown ? start : limit

        // The minimum count below already excludes an empty unsigned range starting at zero.
        if .isRanged and (.isSigned or low.kind != .Constant or low.bits)
        {
            let isBelow = .isInclusive ? (.isSigned ? IrOp.LeS : .LeU) : (.isSigned ? IrOp.LtS : .LtU)
            if not .require(isBelow, .type, low, high)
            {
                return false
            }
        }

        if .isInclusive and .isDown
        {
            // Below the least integer, the counter would start again from the greatest.
            let least = constant(.type, .isSigned ? 1_u64 << (sizeLog2(.type) == 3 ? 63_u32 : 31) : 0)
            if not .require(.isSigned ? .LtS : .LtU, .type, least, limit)
            {
                return false
            }
        }

        var count = .binary(.Sub, .type, high, low)
        if .type == .I32
        {
            count = .extend(count, false)
        }

        var lastTurn = count
        if .isInclusive
        {
            count = .binary(.Add, .I64, count, constant(.I64, 1))
        }

        if count.kind == .Value and .growing.contains(count.value)
        {
            // A counter that goes down to zero holds the count, but not after the vectors.
            let kept = .body().addTemporary(.I64)
            .emit(Inst{op: .Copy, type: .I64, dst: kept, a: count.value, b: NoValue, c: NoValue})
            count = Known{value: kept}
        }

        // A wide dot product needs several vectors to pay for testing the length and
        // reducing the accumulators. Keep a single loop and let the scalar code finish.
        const MinProductCount = 32_u32
        let isDot = hasWideProduct and not .totals.isEmpty() and count.kind != .Constant

        // A last step works on one copy, or on half of the only one.
        let hasRest = copies == 2 ? .fields == 1 : copies == 1 and .canHalve()
        let rest    = hasRest and not isDot ? width / 2 : width
        let minimum = isDot or (.usesWordStep() and count.kind != .Constant) ? Math.max(rest, MinProductCount) : rest
        let few     = .searches.isEmpty() ? minimum : Math.max(minimum, rest * SearchSteps)
        let least   = constant(.I64, few - (.needsScalar ? 0 : 1))
        let turns   = .mostTurns(count)
        if turns <= least.bits
        {
            // A short scalar dot can fetch more padding on entry than the entire loop body.
            if turns <= 16 and isDot
            {
                .body().blocks[.block].hasFewTerms = true
            }

            if turns > 0 and turns <= 2 and .isRanged
            {
                .body().blocks[.block].hasFewTurns = true
            }

            return false
        }

        if not .copySmall(count, least) and not .require(.LtU, .I64, least, count)
        {
            return false
        }

        if .mostCount < (.type == .I32 ? zeroExtend(.I32, Swag.U64.Max) : Swag.U64.Max)
        {
            if not .require(.LeU, .I64, count, constant(.I64, .mostCount))
            {
                return false
            }
        }

        // A decreasing index makes count - 1 moves before the last
        // access. With an inclusive limit the difference already gives it.
        var hasLastTurn = .isInclusive
        for guard in .guards
        {
            // A signed countdown to a nonnegative limit stays
            // nonnegative on every access before it decrements.
            if .isRanged and
               .isSigned and
               .isDown and
               not .shift and
               guard.step == -1 and
               guard.source == .counter and
               not guard.isSigned and
               low.kind == .Constant and
               low.bits <= 0x7FFF_FFFF
            {
                continue
            }

            if guard.step < 0 and not hasLastTurn
            {
                lastTurn    = .binary(.Sub, .I64, count, constant(.I64, 1))
                hasLastTurn = true
            }

            let from = .extend(.startOf(guard.source), guard.isSigned)
            if guard.step == -1 and not guard.isSigned
            {
                // Starting at u32(from), we can take at most from
                // steps back without crossing zero.
                if not .require(.LeU, .I64, lastTurn, from)
                {
                    return false
                }

                continue
            }

            let step  = constant(.I64, cast #bit(u64, guard.step))
            let moves = guard.step < 0 ? lastTurn : count
            let last  = .binary(.Add, .I64, from, .binary(.Mul, .I64, moves, step))
            let edge  = guard.step < 0 ? (guard.isSigned ? -0x8000_0000_s64 : 0) : guard.isSigned ? 0x8000_0000_s64 : 0x1_0000_0000
            let bound = constant(.I64, cast #bit(u64, edge))
            let isIn  = guard.step < 0 ? .require(.LeS, .I64, bound, last)
                        : .require(guard.isSigned ? .LeS : .LeU, .I64, last, bound)
            if not isIn
            {
                return false
            }
        }

        for value in .halves
        {
            let type = .body().values[value].type
            if not .require(.Eq, type, .binary(.And, type, .startOf(value), constant(type, 1)), constant(type, 0))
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
        let rounds = .binary(.And, .I64, most, constant(.I64, 0_u64 - #wrap width))
        if rounds.kind == .Constant and not rounds.bits
        {
            return false
        }

        let all       = rest == width ? rounds : .binary(.And, .I64, most, constant(.I64, 0_u64 - #wrap rest))
        let isWhole   = count.kind == .Constant and count.bits == all.bits
        let canRepeat = not isWhole and .canRepeat(rest)
        if not .checkOverlaps(width, canRepeat ? count : all)
        {
            return false
        }

        .writeSteps(copies, clobbers, width, rounds, all, canRepeat ? count : all, rest, few)
        if not canRepeat
        {
            .writeEnd(count, all)
        }

        return true
    }

    // Cover a short copy by its first and last words, or by three bytes when a word would not fit.
    // Test the full vector length first so that long copies still enter with a single comparison.
    mtd copySmall(count, least: Known)->bool
    {
        if least.bits < 8 or
           count.kind != .Value or
           not .isRanged or
           .fields != 1 or
           .way != 1 or
           .type != .I64 or
           .isDown or
           .shift or
           .isInclusive or
           .needsScalar or
           .isFlat or
           .mostCount < 8 or
           not .guards.isEmpty() or
           not .halves.isEmpty() or
           .accesses.count != 2 or
           not .totals.isEmpty() or
           not .searches.isEmpty() or
           .body().vectorOps.count != .firstOp + 2
        {
            return false
        }

        let load  = .accesses[0]
        let store = .accesses[1]
        let read  = .body().vectorOps[load.op]
        let write = .body().vectorOps[store.op]
        if read.shape != .Load or
           write.shape != .Store or
           write.a != load.op or
           write.b != NoValue or
           read.c != NoValue or
           write.c != NoValue or
           read.from != .I8 or
           write.from != .I8 or
           write.imm or
           load.disp or
           store.disp or
           .groups[load.group].step != 1 or
           .groups[store.group].step != 1
        {
            return false
        }

        // The five blocks below check the size and distance, select the width and copy at either width.
        var ignored: bool
        discard .compare(.LtU, .I64, least, count, ref ignored)
        let next = cast(u32, .blocks.count) | IsNew
        .branch(next + 5, next)
        .beginBlock(.depth - 1)
        let delta = .binary(.Sub, .I64, count, constant(.I64, 1))
        discard .require(.LeU, .I64, delta, constant(.I64, 7))

        // A destination below the source is safe. For a destination at or above the source,
        // require at least eight bytes of distance or keep the forward scalar loop.
        let src      = .pointerTo(.startAddress(.groups[load.group].address))
        let dst      = .pointerTo(.startAddress(.groups[store.group].address))
        let distance = .compute(.Sub, .I64, dst, src)
        discard .require(.LeU, .I64, constant(.I64, 8), distance)
        discard .compare(.LtU, .I64, count, constant(.I64, 4), ref ignored)
        .branch(next + 3, next + 4)

        .beginBlock(.depth - 1)
        let middle = .compute(.ShrU, .I64, count.value, NoValue, 1)
        .copyParts(count, src, dst, .I8, [NoValue, middle.value, delta.value])

        .beginBlock(.depth - 1)
        let tail = .binary(.Sub, .I64, count, constant(.I64, 4))
        .copyParts(count, src, dst, .I32, [NoValue, tail.value])
        .beginBlock(.depth - 1)
        return true
    }

    // Read every part before the first write. When the destination precedes
    // the source, the first write could otherwise overwrite part of the last word.
    mtd copyParts(count: Known, src, dst: u32, type: IrType, offsets: [..] const u32)
    {
        var items: [3] u32
        for offset, i in offsets
        {
            items[i] = .body().addTemporary(type)
            let place = .body().addAddress(Address{base: src, index: offset})
            .emit(Inst{op: .Load, type: type, dst: items[i], a: NoValue, b: NoValue, c: place})
        }

        for offset, i in offsets
        {
            let place = .body().addAddress(Address{base: dst, index: offset})
            .emit(Inst{op: .Store, type: type, dst: NoValue, a: NoValue, b: items[i], c: place})
        }

        for value in .growing
        {
            .finishGrowing(value, count)
        }

        let last = ref .body().insts[.end - 1]
        .emit(Inst{op: .Jump, dst: NoValue, a: last.a == .block ? last.b : last.a})
    }

    // Goes on only when `a` and `b` do not touch at all.
    mtd requireApart(a, b: Span)->bool
    {
        var isTrue: bool
        if .compare(.LeU, .I64, a.end, b.first, ref isTrue)
        {
            // Two blocks follow: the second test, and what comes next.
            let next = cast(u32, .blocks.count)
            .branch((next + 1) | IsNew, next | IsNew)
            .beginBlock(.depth - 1)
        }

        let count = .blocks.count
        if not .require(.LeU, .I64, b.end, a.first)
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

    // Tells whether the code writes the variable at `place` by vectors of 16 bytes. A read of two that have just been
    // written waits until both are in the cache.
    mtd hasHalves(place: Address)->bool
    {
        for ref inst in .body().insts where place.kind == .Slot and inst.op == .Store and inst.type == .V128
        {
            let written = .body().addresses[inst.c]
            if written.kind == .Slot and written.base == place.base
            {
                return true
            }
        }

        return false
    }

    // Make an extra counter when the addressing mode cannot scale the common one by `stride`.
    mtd strideIndex(stride: u32)->u32
    {
        for access in .accesses where .groups[access.group].step / .fields == stride
        {
            let extra = .body().addTemporary(.I64)
            .emit(Inst{op: .Const, type: .I64, dst: extra, a: NoValue, b: NoValue, c: NoValue})
            return extra
        }

        return NoValue
    }

    // A broadcast used by one operation of a single step needs no round trip
    // through the frame if the result register is free before that operation.
    mtd directBroadcasts()
    {
        let ops   = .body().vectorOps.storage()
        let count = cast(u32, .body().vectorOps.count)

        // Shared operands leave register allocation with no last use.
        for i in .firstOp until count
        {
            let op = ref ops[i]
            for operand in operandsOf(op) where operand != NoValue
            {
                let source = ref ops[operand]
                if source.shape == .Broadcast and source.isPooled
                {
                    source.isDirect = source.last == NoValue and
                                      op.shape == .Binary and
                                      not op.level and
                                      operand == op.b and
                                      source.type == .I32 and
                                      op.regs[0] != ops[op.a].regs[0]
                    source.last = i
                }
            }
        }

        .homes = 0
        for i in .firstOp until count where ops[i].shape == .Broadcast and ops[i].isPooled and not ops[i].isDirect
        {
            ops[i].imm = .homes
            .homes     += 1
        }
    }

    // Writes the loop over the `rounds` first iterations, and the last step up to iteration `all`.
    //
    // When `count` is another number, writes the end too, with one more step for the last iterations.
    mtd writeSteps(copies, clobbers, width: u32, rounds, all, count: Known, rest, minimum: u32)
    {
        // A single step needs no counter.
        let isOnce  = rounds.kind == .Constant and rounds.bits == width
        let isAlone = isOnce and count.kind == .Constant and count.bits == width

        let canDelay = isAlone and copies == 1 and .homes != 0
        if canDelay
        {
            .directBroadcasts()
        }

        // Fill the vectors that live through the loop.
        let setup = .body().arguments.count
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let op = ref .body().vectorOps[i]
            switch op.shape
            {
            case .Broadcast:
                op.address = .valueOf(.startOf(op.scalar), .body().values[op.scalar].type)
                if not op.isDirect
                {
                    .body().arguments.add(op.address)
                }

            case .Accumulator:
                if op.scalar != NoValue and op.isSplit and not isFloat(op.type)
                {
                    let start = .firstValue(op.scalar)
                    op.scalar = start.kind == .Constant and not start.bits ? NoValue : op.scalar
                }

                op.address = op.scalar
                if op.address != NoValue
                {
                    .body().arguments.add(op.address)
                }

            default:
                break
            }
        }

        // Put each address in one register, and index them all by the same counter.
        for ref group in .groups
        {
            if group.start.kind == .Data and group.step and not isAlone
            {
                group.start = Address{base: .pointerTo(group.start)}
            }
        }

        let isBack   = .way < 0
        let elements = .binary(.Mul, .I64, rounds, constant(.I64, isBack ? Swag.U64.Max : .fields))
        let bound    = .valueOrConstant(elements)
        let index    = .body().addTemporary(.I64)
        if not isAlone
        {
            .emit(Inst{op: .Const, type: .I64, dst: index, a: NoValue, b: NoValue, c: NoValue})
        }

        let triple = isAlone ? NoValue : .strideIndex(3)
        let wide   = isAlone ? NoValue : .strideIndex(16)

        // Nor can an address divide its index.
        var half = NoValue
        for access in .accesses where not isAlone and half == NoValue and .groups[access.group].isHalved
        {
            half = .body().addTemporary(.I64)
            .emit(Inst{op: .Const, type: .I64, dst: half, a: NoValue, b: NoValue, c: NoValue})
        }

        .addPart(.Setup, NoValue, setup)

        let step = .body().arguments.count
        if canDelay
        {
            for i in .firstOp until cast(u32, .body().vectorOps.count) where .body().vectorOps[i].isDirect
            {
                .body().arguments.add(.body().vectorOps[i].address)
            }
        }

        if not isAlone
        {
            .body().arguments.add(index)
        }

        for extra in [triple, wide, half] where extra != NoValue
        {
            .body().arguments.add(extra)
        }

        for ref access in .accesses
        {
            let group    = ref .groups[access.group]
            var place    = group.start
            let stride   = group.step / .fields
            place.disp += access.disp - (.way < 0 ? cast(s64, (width - 1) * group.step) : 0)
            if group.step and not isAlone
            {
                place.index = group.isHalved ? half : stride == 3 ? triple : stride == 16 ? wide : index
                place.scale = stride == 3 ? 0_u8 : stride == 16 ? 3 : cast(u8, Math.trailingZeros(stride))
            }

            let op = ref .body().vectorOps[access.op]
            op.address = .body().addAddress(place)
            op.isSplit = op.isSplit or (isAlone and op.shape == .Load and .hasHalves(place))
            if op.shape == .Pick and op.a != NoValue and not op.offset
            {
                .body().vectorOps[op.a].address = op.address
            }

            if place.kind == .Value
            {
                .body().arguments.add(place.base)
            }
        }

        // Without enough iterations for the loop, go straight to the last step, two blocks after it.
        let loop      = cast(u32, .blocks.count) | IsNew
        let isKnown   = rounds.kind == .Constant and all.kind == .Constant
        let hasRest   = isKnown ? rounds.bits != all.bits : rounds.value != all.value
        let isTested  = hasRest and not isKnown
        let arguments = .body().arguments.count - step
        var isTrue: bool
        if isTested and minimum < width
        {
            discard .compare(.Eq, .I64, rounds, constant(.I64, 0), ref isTrue)
            .branch((loop + 2) | IsNew, loop)
        }
        else
        {
            .emit(Inst{op: .Jump, dst: NoValue, a: loop})
        }

        .beginBlock(isOnce ? .depth - 1 : .depth)
        .addPart(.Step, NoValue, step, copies)
        if triple != NoValue and (not isOnce or hasRest)
        {
            .emit(Inst{op: .Add, type: .I64, flags: .ImmB, dst: triple, a: triple, b: NoValue, c: NoValue, imm: width * 3})
        }

        if wide != NoValue and (not isOnce or hasRest)
        {
            .emit(Inst{op: .Add, type: .I64, flags: .ImmB, dst: wide, a: wide, b: NoValue, c: NoValue, imm: width * 2})
        }

        if half != NoValue and (not isOnce or hasRest)
        {
            .emit(Inst{op: .Add, type: .I64, flags: .ImmB, dst: half, a: half, b: NoValue, c: NoValue, imm: width / 2})
        }

        if not isOnce or hasRest
        {
            .emit(Inst{op: .Add, type: .I64, flags: .ImmB, dst: index, a: index, b: NoValue, c: NoValue, imm: isBack ? 0_u64 - #wrap width : width * .fields})
        }

        if isOnce
        {
            .emit(Inst{op: .Jump, dst: NoValue, a: cast(u32, .blocks.count) | IsNew})
        }
        else
        {
            discard .compare(isBack ? .Ne : .LtU, .I64, Known{value: index}, bound, ref isTrue)
            .branch(loop, cast(u32, .blocks.count) | IsNew)
        }

        .body().vectorLoops.add(VectorLoop{.firstOp, cast(u32, .body().vectorOps.count), copies, clobbers, .spares, .homes})
        if hasRest
        {
            if isTested
            {
                .beginBlock(.depth - 1)
                discard .compare(.Eq, .I64, rounds, all, ref isTrue)
                .branch((loop + 3) | IsNew, (loop + 2) | IsNew)
            }

            .beginBlock(.depth - 1)
            if isBack
            {
                // The addresses are those of a whole step.
                .emit(Inst{op: .Add, type: .I64, flags: .ImmB, dst: index, a: index, b: NoValue, c: NoValue, imm: width - rest})
            }

            .addPart(.Step, NoValue, step, copies / 2)
            with let part = .lastInst()
            {
                .a   -= 1
                .imm = arguments
            }

            .emit(Inst{op: .Jump, dst: NoValue, a: cast(u32, .blocks.count) | IsNew})
        }

        if count.kind == all.kind and count.value == all.value and count.bits == all.bits
        {
            return
        }

        // Compare the addresses before a step that works again on some elements.
        let checks = cast(u32, .overlaps.count)
        let test   = cast(u32, .blocks.count) | IsNew
        let end    = test + checks + 2
        .beginBlock(.depth - 1)
        if .compare(.Eq, .I64, count, all, ref isTrue)
        {
            .branch(end, test + 1)
        }
        else
        {
            .emit(Inst{op: .Jump, dst: NoValue, a: test + 1})
        }

        for overlap in .overlaps
        {
            var load = .accesses[overlap.load]
            load.disp = overlap.start
            let bytes = cast(u64, rest * .groups[load.group].step)
            let next  = cast(u32, .blocks.count + 1) | IsNew
            .beginBlock(.depth - 1)
            let shifted = .distanceTo(.accesses[overlap.store], load, bytes - 1)
            discard .compare(.LtU, .I64, shifted, .valueOrConstant(constant(.I64, bytes + overlap.extra)), ref isTrue)
            .branch(end + 1, next)
        }

        .beginBlock(.depth - 1)
        let first = isBack ? .binary(.Sub, .I64, constant(.I64, width), count) : .binary(.Sub, .I64, count, constant(.I64, rest))
        .emit(Inst{op: .Copy, type: .I64, dst: index, a: .valueOf(first, .I64), b: NoValue, c: NoValue})
        if triple != NoValue
        {
            let tripled = .binary(.Mul, .I64, first, constant(.I64, 3))
            .emit(Inst{op: .Copy, type: .I64, dst: triple, a: .valueOf(tripled, .I64), b: NoValue, c: NoValue})
        }

        if wide != NoValue
        {
            let twice = .binary(.Mul, .I64, first, constant(.I64, 2))
            .emit(Inst{op: .Copy, type: .I64, dst: wide, a: .valueOf(twice, .I64), b: NoValue, c: NoValue})
        }

        .addPart(.Step, NoValue, step, rest == width ? copies : copies / 2)
        with let part = .lastInst()
        {
            .a   -= 1
            .imm = arguments
        }

        .emit(Inst{op: .Jump, dst: NoValue, a: end})
        .writeEnd(count, count)
        if checks != 0
        {
            .writeEnd(count, all)
        }
    }

    // Writes what follows the vector loop.
    mtd writeEnd(count, rounds: Known)
    {
        .beginBlock(.depth - 1)
        var sides, positions: Array!{u32}
        for _ in .searches
        {
            positions.add(.body().addTemporary(.I32))
        }

        for ref total, i in .totals where total.kind != .Position
        {
            if total.op != NoValue
            {
                .writeTotal(total.value, total.op)
            }

            // The iteration right after the element, whose code finds it too.
            for ref search, k in .searches where search.best == i
            {
                .writeTotal(positions[k], search.index)
                .lastInst().form = .Found
            }

            if total.side != NoValue
            {
                sides.add(.body().addTemporary(.I32))
                .writeTotal(sides.back(), total.side)
            }
        }

        // Nothing but the parts above may run before the end of the vector code.
        .addPart(.Leave, NoValue, .body().arguments.count)
        .lastInst().a -= 1
        var next = 0_u32
        for ref total in .totals
        {
            if total.side != NoValue
            {
                let wide = .extend(Known{value: sides[next]}, true)
                .body().values[total.value].defs += 1
                .emit(Inst{op: .Add, type: .I64, dst: total.value, a: total.value, b: wide.value, c: NoValue})
                next += 1
            }

            if total.kind == .Position
            {
                .writePosition(total, positions[total.search])
            }
        }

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

                let total = .totals[fact.index].value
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
        else if count.kind == .Value and rounds.kind == .Value and count.value == rounds.value
        {
            .emit(Inst{op: .Jump, dst: NoValue, a: exit})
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

        .body().values[value].defs += 1
        if fact.step == -1 and steps.kind != .Constant
        {
            .emit(Inst{op: .Sub, type: type, dst: value, a: value, b: .valueOf(steps, type), c: NoValue})
            return
        }

        let grown = .binary(.Mul, type, steps, constant(type, cast #bit(u64, fact.step)))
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
            last.first = first
            last.end   = first + (source.end - source.first)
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
    mtd appendLoop(entry: u32)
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

        for block in .block until .latch + 1
        {
            .appendBlock(block, block == .block ? entry : NoValue)
            .lastBlock().depth -= 1
        }

        let last = .lastInst()
        if last.a == .block
        {
            last.a = scalar
        }
        else
        {
            last.b = scalar
        }

        if not .isScalarUsed
        {
            .dropScalar(scalar & ~IsNew)
        }
    }

    // Removes the scalar loop, that nothing enters.
    mtd dropScalar(index: u32)
    {
        for i in .body().blocks[.block].first until .body().blocks[.latch].end
        {
            let inst = ref .body().insts[i]
            if inst.op == .Nop or inst.isFused()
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

        .insts.resize(.blocks[index].first)
        .blocks.resize(index)
    }

    // Gives the new code to the body.
    mtd finish()
    {
        for ref block in .blocks
        {
            let last = ref .insts[block.end - 1]
            visitTargets(last)
            {
                deref target = .finalTarget(deref target)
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

        if inst.isFused()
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
