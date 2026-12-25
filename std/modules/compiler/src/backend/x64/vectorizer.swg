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

// Tells how to round every lane to a whole number. A byte with the mode comes last.
func roundCodeOf(type: IrType)->VectorCode => VectorCode{.P66, .Op0F3A, type == .F64 ? 0x09 : 0x08}

// Returns the mode of the machine that rounds as `op`. That of `RoundF` drops the fraction, after an addition.
func roundModeOf(op: IrOp)->u8 => op == .FloorF ? 9 : op == .CeilF ? 10 : 11

// Returns the bits of the greatest number below one half.
func belowHalfOf(type: IrType)->u64 => type == .F64 ? 0x3FDF_FFFF_FFFF_FFFF_u64 : 0x3EFF_FFFF

func signBitOf(type: IrType)->u64 => type == .F64 ? 0x8000_0000_0000_0000_u64 : 0x8000_0000

// Names the shapes of vector operations.
enum VectorShape: u8
{
    Constant        // The bits `imm` in every eight bytes, through the loop
    Broadcast       // The scalar `scalar` in every lane, through the loop
    Index           // The number of the iteration, that constant `b` makes grow
    Accumulator     // Partial results that `Accumulate` and `Keep` change; starts with `scalar`
    Load            // Reads `from` lanes at address `address`, extended to `type`
    Spread          // Reads one lane at address `address`, which stays the same, into every lane
    Fetch           // Reads at address `address` the bytes that several `Pick` share, up to `offset` bytes further
    Pick            // Reads one of `imm` elements of type `from`, extended to `type` without a sign, or takes it from `Fetch` `a`, `offset` bytes further
    Store           // Writes `a` at address `address`, the low `from` of each lane; `b` is the mask of these bits; with `imm`, only the three low bytes
    Unary           // `code` on `a`
    Binary          // `code` on `a` and `b`
    Compare         // `code` on `a` and `b` with predicate `imm`
    Shift           // `code` on `a` by `imm`, with opcode extension `b`
    MulHigh         // High half of the 64-bit products of `a` and `b`, which is the same in every lane
    MulAdd          // `code` on the product of `a` and `b`, and on `c`
    Blend           // The lanes of `a` where mask `c` is set, those of `b` elsewhere
    Widen           // The lanes of `a`, extended to twice their size
    Narrow          // The low half of the lanes of `a`, or the high half of lanes of 64 bits when `offset` is not zero
    Accumulate      // `code` on accumulator `a` and `b`
    Keep            // Accumulator `a` takes the lanes of `b` where mask `c` is set
}

impl VectorShape
{
    // Returns whether one register serves all the copies.
    #[Swag.Inline]
    mtd const isShared()->bool => me == .Constant or me == .Broadcast
}

// Copies of each operation in one step of a vector loop, at most.
const MaxCopies = 4_u32

// Fields of an array element that a loop can treat alike, at most.
private const MaxFields = 4_u32

const VectorBytes = 32_u32

// Registers that one operation fills, at most.
const MaxVectors = 8_u32

const NoLevel = 0xFF_u8

// Opcodes that add up neighbor lanes: the distances between bytes, and the products of words.
const PairSumBytes = 0xF6_u16
const PairSumWords = 0xF5_u16

// Holds one operation on vectors of 32 bytes. The operands are indices of operations.
struct VectorOp
{
    shape:    VectorShape
    type:     IrType     // Type of a lane
    from:     IrType     // Type of a lane in memory
    isSigned: bool       // `Load`: the extension keeps the sign; `MulHigh`: the lanes are signed; `Keep`: it changes the lanes whose mask is not set
    isRead:   bool       // Another operation has it as an operand
    isSplit:  bool       // `Accumulator`: the start counts once, not in every lane; without `scalar`, it is zero
    isMax:    bool       // `Accumulator` of a search: the greatest element wins
    isLast:   bool       // `Accumulator` of a search: the last of equal elements wins
    isMask:   bool       // Each lane is all ones or all zeros
    isPooled: bool       // `Constant` and `Broadcast`: the operations read it from memory

    // `Widen` and `Narrow`: a wide value keeps the halves of each register apart. `Widen` then takes the
    // high half of its lanes from `b`.
    isInterleaved: bool

    offset:  u8     // In bytes
    level:   u8     // Each copy takes `1 << level` registers
    code:    VectorCode
    a:       u32 = NoValue
    b:       u32 = NoValue
    c:       u32 = NoValue
    address: u32 = NoValue
    scalar:  u32 = NoValue
    imm:     u64     // For a pooled `Broadcast`, its place in the frame
    max:     u64     // The greatest value of a lane, read without a sign
    fields:  u32     // Bit set of the fields it computes
    last:    u32     // Last operation that reads it
    regs:    [MaxVectors] Reg
    temp:    Reg     // `MulHigh`: a register it can change
}

impl VectorOp
{
    // Returns the number of registers that hold its result.
    #[Swag.Inline]
    mtd const registers(copies: u32)->u32 => .shape.isShared() ? (.isPooled ? 0_u32 : 1) : copies << .level

    // Returns the register that holds part `k` of its result.
    #[Swag.Inline]
    mtd const register(k: u32)->Reg => .regs[.shape.isShared() ? 0_u32 : k]
}

// Returns the operations that `op` reads.
func operandsOf(op: *const VectorOp)->[3] u32
{
    return [op.a, op.shape == .Shift ? NoValue : op.b, op.c]
}

// Returns the integer type whose size has logarithm `size`.
func integerOf(size: u8)->IrType
{
    switch size
    {
    case 0:  return .I8
    case 1:  return .I16
    case 2:  return .I32
    default: return .I64
    }
}

// Holds one vector loop.
struct VectorLoop
{
    first:    u32     // Its operations in [[Body.vectorOps]]
    end:      u32
    copies:   u32         // Vectors that each operation works on
    clobbers: u32         // Registers it uses
    spares:   [4] Reg     // Registers that are free after the loop, when a search needs them
    homes:    u32         // `Broadcast` operations that live in the frame, 32 bytes each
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

// Returns whether operation `code` on integers of `type` gives the same result when its operands trade places.
func isCommutative(code: VectorCode, type: IrType)->bool
{
    func isSame(a, b: VectorCode)->bool => a.opcode == b.opcode and a.map == b.map

    if isFloat(type) or not code.opcode
    {
        return false
    }

    for op in [IrOp.Add, .And, .Or, .Xor, .Eq, .Mul]
    {
        if isSame(code, vectorCodeOf(op, type))
        {
            return true
        }
    }

    for isMax in [false, true]
    {
        if isSame(code, extremumCodeOf(type, false, isMax)) or isSame(code, extremumCodeOf(type, true, isMax))
        {
            return true
        }
    }

    return code.opcode == PairSumWords and code.map == .Op0F
}

// Opcode of a fused operation on vectors, `dst = a * dst + b`. The scalar one is next.
const MulAddCode = 0xA8_u16

func greatestSigned(type: IrType)->u64 => zeroExtend(type, Swag.U64.Max) >> 1

func exchange(a, b: *u32)
{
    let first = deref a
    deref a = deref b
    deref b = first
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
    Partial       // What total `index` holds after `phase` operations
    Search        // Whether an element beats the best one, for search `index`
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

    // A truth value: the lanes hold a mask instead of one, or its opposite.
    isMask:    bool
    isInverse: bool

    start: Known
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
    before:  u32 = NoValue       // `at` of a joined store that writes its element later, though the store seems to come first
}

// Requires that value `source`, extended by an instruction, does not wrap during the loop.
private struct ExtendGuard
{
    source:   u32
    step:     s64
    isSigned: bool
}

// Holds the neighbor elements that a loop writes one by one at each iteration.
private struct Weave
{
    group:  u32
    stride: u32     // Elements
    type:   IrType
    count:  u32                 // Those found
    first:  u32                 // Instruction that writes the first one
    disps:  [MaxFields] s64     // Offset of each from the address of the group
    ats:    [MaxFields] u32     // Instruction that writes each
    places: [MaxFields] u32     // Address of each
    values: [MaxFields] u32     // Value that each takes, or `NoValue` for `imm`
    imms:   [MaxFields] u64
}

// Tells what a value carried from one iteration to the next holds in the end.
private enum TotalKind: u8
{
    Sum          // The merge of the partial results
    Best         // The best element that a search found
    Position     // What `linear` was in the iteration of this element
}

private struct Accumulated
{
    kind:      TotalKind
    value:     u32               // The value carried from one iteration to the next
    op:        u32               // Its accumulator, or `NoValue` when nothing uses it
    phase:     u32               // Operations so far
    group:     VectorCode        // Operation that merges two partial results
    side:      u32 = NoValue     // Accumulator of 32-bit lanes for small numbers added to a wider total
    sideCount: u32               // The most that one iteration adds to it
    search:    u32
    linear:    u32
}

// An operand to merge in a total. It waits for the end of the analysis when a condition can follow.
private struct Addend
{
    total:     u32
    phase:     u32
    type:      IrType
    code:      VectorCode     // How it is merged
    b:         u32
    mask:      u32 = NoValue     // Only the lanes set there count
    isInverse: bool     // Only those that are not set
    isAdd:     bool     // It is added, or subtracted with `isMinus`
    isMinus:   bool
    identity:  u64     // The operand that changes nothing
}

// Names the partial totals that a later choice made meaningless: it changed what they had added.
private struct StalePhases
{
    total: u32
    first: u32
    last:  u32
}

// Looks for the first or the last of the greatest or least elements of an array.
private struct Search
{
    best:       u32      // Total that holds the element
    value:      u32      // Operation that reads the elements
    mask:       u32      // Operation that compares them with the best one
    isInverse:  bool     // The mask holds the opposite
    isMax:      bool
    isLast:     bool     // Equal elements replace each other
    isFound:    bool     // The best element is updated, so the fields above are final
    isSigned:   bool
    isDirected: bool     // The next field is known
    isFlipped:  bool     // An element is taken when the comparison is false
    index:      u32 = NoValue     // Accumulator of the iterations
}

// Two accesses which tell whether the last step can work again on elements that the loop is done with.
private struct Overlap
{
    load:  u32     // Accesses
    store: u32
}

// Tells what is known of two accesses, one of which writes.
private enum AccessRelation: u8
{
    Apart       // Their order can change
    Mixed       // It cannot
    Unknown     // Only the addresses tell
}

// Holds the first address that some accesses touch, and the one that follows the last.
private struct Span
{
    first: Known
    end:   Known
}

// Steps that take as long as the end of a search, below which the scalar loop is faster.
private const SearchSteps = 3_u32

// Names the first two blocks that go to a block.
private struct Sources
{
    first:  u32 = NoValue
    second: u32 = NoValue
    isMany: bool     // There are other ones
}

private impl Sources
{
    mtd add(block: u32)
    {
        if .first == NoValue or .first == block
        {
            .first = block
        }
        else if .second == NoValue or .second == block
        {
            .second = block
        }
        else
        {
            .isMany = true
        }
    }
}

// Stands, as the target of a jump, for the scalar loop that finishes the work.
private const ScalarLoop = 0x7FFF_FFFF_u32

// Tells what stays in memory through a vector loop, when there are not enough registers.
private enum PoolLevel: u8
{
    None
    Constants
    Invariants     // The constants, and what is computed before the loop
}

// Stands for the step of an address that does not move steadily.
private const LessPredicate = 0x11_u64     // `vcmpps` for numbers that are ordered, without an exception
private const UnknownStep   = Swag.S64.Min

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

    // Makes the counter of a loop grow in place when the loop computes its next value apart:
    // `t = i + 1; ...; i = t; if t < n` becomes `...; i = i + 1; if i < n`.
    //
    // That comes from a loop that also reads the next element. The scalar loop saves a register too. The test can read
    // a number that is a constant away from it, as in `if t + 4 < n`.
    mtd restoreCounter(block: u32)
    {
        let info    = .body().blocks[block]
        let compare = ref .body().insts[.body().insts[info.end - 1].c]
        if compare.flags & (.MemA | .MemB)
        {
            return
        }

        for operand in [compare.a, (compare.flags & .ImmB) ? NoValue : compare.b] where operand != NoValue
        {
            // Only the copy and the comparison may read the next value.
            let shift = .shiftOf(operand, info.first, info.end)
            let next  = shift == NoValue ? operand : .body().insts[shift].a
            let value = .body().values[next]
            if value.defs != 1 or value.uses != 2
            {
                continue
            }

            var sum:   maybe *Inst
            var copy:  maybe *Inst
            var place: u32
            var isBad: bool
            for i in info.first until info.end
            {
                let inst = ref .body().insts[i]
                if inst.op == .Nop or inst.dst == NoValue
                {
                    continue
                }

                if inst.dst == next
                {
                    sum   = inst
                    isBad = inst.op != .Add or
                            not (inst.flags & .ImmB) or
                            (inst.flags & (.MemA | .Fused)) or
                            inst.a == next
                    if isBad
                    {
                        break
                    }
                }
                else if sum and inst.dst == sum.a
                {
                    isBad = copy != null or inst.op != .Copy or inst.a != next or inst.type != sum.type
                    copy  = inst
                    place = i
                    if isBad
                    {
                        break
                    }
                }
            }

            if isBad or not sum or not copy or compare.a == compare.b
            {
                continue
            }

            // Before the copy, the counter is one step behind.
            if shift != NoValue and (shift < place or .body().insts[shift].type != sum.type)
            {
                continue
            }

            // The counter loses no use: the comparison takes the one of the sum.
            let counter = sum.a
            copy.op    = .Add
            copy.a     = counter
            copy.imm   = sum.imm
            copy.flags = sum.flags
            sum.op     = .Nop
            sum.dst    = NoValue
            if shift != NoValue
            {
                .body().insts[shift].a = counter
            }
            else if compare.a == operand
            {
                compare.a = counter
            }
            else
            {
                compare.b = counter
            }

            .body().values[counter].uses += 1
            .body().values[next].uses    = 0
            .body().values[next].defs    = 0
            return
        }
    }

    // Returns the position of the instruction that adds a constant to another value to give `value`, which only one other
    // reads, or `NoValue`.
    mtd const shiftOf(value, first, end: u32)->u32
    {
        if .body().values[value].defs != 1 or .body().values[value].uses != 1
        {
            return NoValue
        }

        for i in first until end
        {
            let inst = ref .body().insts[i]
            if inst.op != .Nop and inst.dst == value
            {
                let isSum = inst.op == .Add and
                            (inst.flags & (.ImmB | .MemA | .Fused)) == .ImmB and
                            inst.a != value
                return isSum ? i : NoValue
            }
        }

        return NoValue
    }

    // Makes the counter of a loop grow just before the test, when only addresses read it in between:
    // `i = i + 1; x = a[i]; if i < n` becomes `x = a[i + 1]; i = i + 1; if i < n`.
    //
    // That comes from a loop that also reads the next element. Each access is then at a known place of the iteration.
    mtd delayCounter(block: u32)
    {
        let info    = .body().blocks[block]
        let test    = .body().insts[info.end - 1].c
        let compare = ref .body().insts[test]
        if compare.flags & (.MemA | .MemB)
        {
            return
        }

        for at in info.first until test
        {
            let sum = .body().insts[at]
            if sum.op != .Add or
               sum.type != .I64 or
               sum.dst != sum.a or
               (sum.flags & (.ImmB | .MemA | .Fused)) != .ImmB or
               (sum.dst != compare.a and ((compare.flags & .ImmB) or sum.dst != compare.b))
            {
                continue
            }

            let step = cast #bit(s64, sum.imm)
            var isKept: bool
            for i in at + 1 until test
            {
                isKept = isKept or not .canReadBefore(ref .body().insts[i], at, sum.dst, step)
            }

            if isKept
            {
                return
            }

            for i in at until test - 1
            {
                let inst = ref .body().insts[i]
                deref inst = .body().insts[i + 1]
                if .hasAddress(inst)
                {
                    inst.c = .body().addAddress(.addressBefore(inst.c, sum.dst, step))
                }
                else if inst.op == .Select and (inst.flags & .Fused)
                {
                    // The comparison moved too.
                    inst.c -= 1
                }
            }

            .body().insts[test - 1] = sum
            return
        }
    }

    // Returns whether operand `c` of `inst` is an address.
    mtd const hasAddress(inst: *const Inst)->bool
    {
        return inst.op == .Load or
               inst.op == .Store or
               inst.op == .SlotAddress or
               (inst.op != .Nop and inst.op != .MemCopy and (inst.flags & (.MemA | .MemB)))
    }

    // Returns address `index` as it is written before `counter` grows by `step`.
    mtd const addressBefore(index, counter: u32, step: s64)->Address
    {
        var address = .body().addresses[index]
        if address.kind == .Value and address.base == counter
        {
            address.disp += step
        }

        if address.index == counter
        {
            address.disp += step << address.scale
        }

        return address
    }

    // Returns whether `inst` can come before the instruction at `at`, which makes `counter` grow by `step`.
    mtd const canReadBefore(inst: *const Inst, at, counter: u32, step: s64)->bool
    {
        if inst.op == .Nop and not (inst.flags & .Vector)
        {
            return true
        }

        // The uses below leave out what a call or a vector reads.
        if inst.dst == counter or inst.op == .MemCopy or inst.op == .Nop or isCall(inst.op)
        {
            return false
        }

        // The comparison is an instruction too.
        if inst.op == .Select and (inst.flags & .Fused)
        {
            return inst.a != counter and inst.b != counter and inst.c > at
        }

        var uses: UseList
        .body().collectUses(inst, ref uses)
        var count = 0_u32
        for i in uses.count
        {
            count += uses.items[i] == counter ? 1 : 0
        }

        if not .hasAddress(inst)
        {
            return count == 0
        }

        // Only the address can change.
        let address = .addressBefore(inst.c, counter, step)
        let known   = (address.kind == .Value and address.base == counter ? 1_u32 : 0) + (address.index == counter ? 1 : 0)
        return count == known and fits32(address.disp)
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
                if not (inst.flags & .ImmB) or (inst.type != .I32 and inst.type != .I16)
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

    // Returns whether `copy`, at `at`, gives an induction value its next value, computed before with
    // `step`: `t = i + 1; ...; i = t`.
    mtd isNext(copy: *const Inst, at: u32, step: *u64)->bool
    {
        if not .isFlat or .body().values[copy.a].defs != 1 or not .facts[copy.a].defs
        {
            return false
        }

        for i in .first until at
        {
            let sum = ref .body().insts[i]
            if sum.op == .Add and sum.dst == copy.a
            {
                deref step   = sum.imm
                .next        = copy.a
                .nextCounter = copy.dst
                return (sum.flags & .ImmB) and not (sum.flags & .MemA) and sum.a == copy.dst
            }
        }

        return false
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
        let isSecond  = not hasImm and .counterOf(compare.b, last.c) != NoValue
        .counter  = .counterOf(isSecond ? compare.b : compare.a, last.c)
        .limit    = hasImm ? NoValue : isSecond ? compare.a : compare.b
        .limitImm = compare.imm
        .type     = compare.type
        if .counter == NoValue or (.limit != NoValue and .facts[.limit].defs)
        {
            return false
        }

        // Read the condition as what holds when the loop goes on. A counter that goes down is the greater one.
        .isDown = .facts[.counter].step < 0
        let isFirst    = (isSecond == isSwapped) != .isDown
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

        // Past the greatest integer, or the least one, the counter would start again. The vector loop tests a limit that
        // goes down, which is seldom a constant.
        if .isInclusive and not .isDown
        {
            let greatest = zeroExtend(.type, Swag.U64.Max) >> (.isSigned ? 1_u32 : 0)
            return .limit == NoValue and zeroExtend(.type, .limitImm) != greatest
        }

        return true
    }

    // Returns the counter that `value` is at position `at`, or `NoValue`. It can be a constant away from it.
    mtd counterOf(value, at: u32)->u32
    {
        let counter = value == .next and .next != NoValue ? .nextCounter : value
        if .isCounter(counter, at)
        {
            return counter
        }

        let index = .facts[value].defs == 1 ? .shiftOf(value, .first, at) : NoValue
        if index == NoValue
        {
            return NoValue
        }

        let sum    = ref .body().insts[index]
        let isNext = sum.a == .next and .next != NoValue
        let base   = isNext ? .nextCounter : sum.a
        if not .isCounter(base, at) or .body().values[base].type != sum.type
        {
            return NoValue
        }

        // Before the counter grows, it is one step behind what the test should read.
        .shifted = value
        .shift   = isNext or .facts[base].grows <= index ? sum.imm : sum.imm - #wrap cast #bit(u64, .facts[base].step)
        return base
    }

    // Returns whether `value` grows by one, or goes down by one, before position `at`.
    mtd isCounter(value, at: u32)->bool
    {
        let fact = ref .facts[value]
        return fact.grows and (fact.step == 1 or fact.step == -1) and fact.grows <= at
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

        case .Load, .Pick:
            return op.isSigned and op.type != op.from ? most : zeroExtend(op.from, Swag.U64.Max)

        case .Blend:
            return Math.max(a, b)

        case .Widen:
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
        let fact   = .facts[value]
        let step   = fact.step
        let isLong = type == .I64
        if .fields > 1 or .body().values[value].type != type or (type != .I32 and not isLong)
        {
            return NoValue
        }

        var number = NoValue
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let op = ref .body().vectorOps[i]
            if op.shape == .Index and op.type == type
            {
                number = i
            }
        }

        if number == NoValue
        {
            number = .addOp(VectorOp{shape: .Index, type: type})
        }

        if step != 1
        {
            if step <= 0 or (step & (step - 1)) != 0
            {
                return NoValue
            }

            number = .shiftOp(.Shl, type, number, Math.trailingZeros(cast(u64, step)))
        }

        let result = .binaryOp(.Add, type, number, .broadcastOp(type, value))
        return fact.grows and at >= fact.grows ? .binaryOp(.Add, type, result, .constantOp(type, cast(u64, step))) : result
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
            return .classifyStore(inst, at)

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
            return source.kind != .None

        case .Select:
            return .classifySelect(inst, at)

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
            return .classifyDivision(inst, at)
        }

        let traits = traits(inst.op)
        if not (traits & .Pure)
        {
            return false
        }

        if traits & .Compare
        {
            return .classifyCompare(inst, at)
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
            case .None, .Search:    return false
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

        return .accessOp(VectorOp{shape: .Load, type: type, from: type}, address, at)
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
            let isNear = from.kind == known.kind and
                         from.base == known.base and
                         from.index == known.index and
                         from.scale == known.scale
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
        return .addOp(VectorOp{shape: .Narrow, type: .I32, offset: isHigh ? 4_u8 : 0, a: pair})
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

            if op.shape != .Load or op.from != .I64
            {
                continue
            }

            for access in .accesses where access.op == i
            {
                let group = .groups[access.group].address
                if group.kind == address.kind and
                   group.base == address.base and
                   group.index == address.index and
                   group.scale == address.scale and
                   group.disp + access.disp == address.disp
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
        // The elements of half a register come from 16 bytes.
        let isPair = stride == 2
        if op.shape != .Load or sizeLog2(op.from) > (isPair ? 1_u8 : 0)
        {
            return op
        }

        let type = isPair and op.from == .I8 ? IrType.I16 : .I32
        return VectorOp{shape: .Pick, type: type, from: op.from, imm: stride}
    }

    // Returns the elements between two that `inst` writes, or zero when they are neighbors, or too far.
    mtd strideOf(inst: *const Inst, at: u32)->u32
    {
        let size = 1_u32 << sizeLog2(inst.type)
        let step = .addressStep(inst.c, at)
        if .fields > 1 or size > 2 or .mask != NoValue or step <= size or step > 4 or (step & (size - 1))
        {
            return 0
        }

        return cast(u32, step) / size
    }

    // Keeps one of the neighbor elements that the loop writes one by one, and writes them after the last.
    // The other accesses know the place of the first. In between, only a load can use an element of this iteration,
    // before the loop writes it.
    mtd classifyWeave(inst: *const Inst, stride, at: u32)->bool
    {
        let address = .body().addresses[inst.c]
        let size    = 1_u32 << sizeLog2(inst.type)
        let group   = .groupOf(address, stride * size)
        let disp    = address.disp - .groups[group].address.disp
        var found: maybe *Weave
        for ref weave in .weaves
        {
            if weave.group == group and
               weave.type == inst.type and
               weave.count < weave.stride and
               Math.abs(weave.disps[0] - disp) < stride * size
            {
                found = weave
            }
        }

        if not found
        {
            .weaves.add(Weave{group: group, stride: stride, type: inst.type, first: at})
            found = .weaves.backPtr()
        }

        // Each one once.
        let weave = found
        for i in weave.count where weave.disps[i] == disp or (Math.abs(weave.disps[i] - disp) & (size - 1))
        {
            return false
        }

        // Read the value here, since a later instruction can have the same name.
        var value = NoValue
        let lanes = stride * size == 2 ? IrType.I16 : .I32
        if not (inst.flags & .ImmB)
        {
            value = .elementOf(inst, lanes, at)
            if value == NoValue
            {
                return false
            }
        }

        let last = weave.count
        weave.disps[last]  = disp
        weave.ats[last]    = at
        weave.places[last] = inst.c
        weave.values[last] = value
        weave.imms[last]   = zeroExtend(inst.type, inst.imm)
        weave.count        += 1
        return weave.count < stride or .writeWeave(weave, lanes)
    }

    // Returns what `inst` writes, extended with zeros to lanes of type `lanes`, or repeated.
    mtd elementOf(inst: *const Inst, lanes: IrType, at: u32)->u32
    {
        let fact = .factOf(inst.b, at)
        if fact.kind != .Vector or not .setField(fact.field)
        {
            return fact.kind == .Invariant ? .broadcastOp(inst.type, inst.b) : NoValue
        }

        .body().vectorOps[fact.index].isRead = true
        return fact.isMask ? .numberOf(fact, lanes) : .extendLow(fact.index, inst.type, lanes, false)
    }

    // Writes the neighbor elements of `weave`, joined in lanes of type `lanes`.
    mtd writeWeave(weave: *const Weave, lanes: IrType)->bool
    {
        let bits  = 8_u32 << sizeLog2(weave.type)
        var least = 0_u32
        for i in 1 until weave.stride where weave.disps[i] < weave.disps[least]
        {
            least = i
        }

        var joined = NoValue
        var number = 0_u64
        for i in weave.stride
        {
            // Each is there once, so that the farthest one tells whether they are neighbors.
            let rank = cast(u32, weave.disps[i] - weave.disps[least]) >> sizeLog2(weave.type)
            if rank >= weave.stride
            {
                return false
            }

            var part = weave.values[i]
            if part == NoValue
            {
                number |= weave.imms[i] << (rank * bits)
                continue
            }

            if .body().vectorOps[part].shape == .Broadcast
            {
                part = .binaryOp(.And, lanes, part, .constantOp(lanes, zeroExtend(weave.type, Swag.U64.Max) << (rank * bits)))
            }
            else
            {
                part = .shiftOp(.Shl, lanes, part, rank * bits)
            }

            joined = joined == NoValue ? part : .binaryOp(.Or, lanes, joined, part)
        }

        // All the loads come before this store, which is right for those that read what the loop has not written yet.
        for ref access in .accesses where access.group == weave.group and not access.isStore
        {
            for i in weave.stride where weave.disps[i] == access.disp and access.at[0] < weave.ats[i]
            {
                let isWhole = .body().vectorOps[access.op].from == weave.type
                access.before = isWhole ? weave.first : access.before
            }
        }

        let constants = joined == NoValue or number != 0 ? .constantOp(lanes, number) : NoValue
        joined = joined == NoValue ? constants : constants == NoValue ? joined : .binaryOp(.Or, lanes, joined, constants)
        let store = VectorOp{shape: .Store, type: lanes, from: lanes, a: joined, imm: weave.stride == 3 ? 3_u64 : 0}
        return .accessOp(store, weave.places[least], weave.first) != NoValue
    }

    mtd classifyStore(inst: *const Inst, at: u32)->bool
    {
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

        case .IntToFloatS, .IntToFloatU:
            return .classifyIntToFloat(inst, at)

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

    // Multiplies by a constant with a shift and a sum, when one of each is enough: the processor takes ten cycles
    // for a product of 32 bits, and has none of 64 bits.
    mtd productOp(type: IrType, a: u32, factor: u64)->u32
    {
        if factor == 0 or type != .I32 and type != .I64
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

    // Counts the bits of each lane, or exchanges its bytes, which no instruction does.
    mtd bitsOp(op: IrOp, type: IrType, a: u32)->u32
    {
        const Pairs   = 0x5555_5555_5555_5555_u64
        const Nibbles = 0x3333_3333_3333_3333_u64
        const Bytes   = 0x0F0F_0F0F_0F0F_0F0F_u64
        const Even    = 0x00FF_00FF_00FF_00FF_u64
        const Words   = 0x0000_FFFF_0000_FFFF_u64

        let width = cast(u64, 8) << sizeLog2(type)
        var value = a
        if op == .SwapBytes
        {
            for step in [8_u64, 16, 32]
            {
                if step * 2 > width
                {
                    break
                }

                var low  = value
                var high = .shiftOp(.ShrU, type, value, step)
                if step * 2 < width
                {
                    let mask = .constantOp(type, step == 8 ? Even : Words)
                    low  = .binaryOp(.And, type, low, mask)
                    high = .binaryOp(.And, type, high, mask)
                }

                value = .binaryOp(.Or, type, .shiftOp(.Shl, type, low, step), high)
            }

            return value
        }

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

        // By groups of two, four, then eight, whose sums are added.
        let nibbles = .constantOp(type, Nibbles)
        value = .binaryOp(.Sub, type, value, .binaryOp(.And, type, .shiftOp(.ShrU, type, value, 1), .constantOp(type, Pairs)))
        value = .binaryOp(.Add, type, .binaryOp(.And, type, value, nibbles), .binaryOp(.And, type, .shiftOp(.ShrU, type, value, 2), nibbles))
        value = .binaryOp(.And, type, .binaryOp(.Add, type, value, .shiftOp(.ShrU, type, value, 4)), .constantOp(type, Bytes))
        for step in [8_u64, 16, 32] where step < width
        {
            value = .binaryOp(.Add, type, value, .shiftOp(.ShrU, type, value, step))
        }

        return .binaryOp(.And, type, value, .constantOp(type, 0x7F))
    }

    // Converts integers of at most 32 bits to floats of 32 bits.
    mtd classifyIntToFloat(inst: *const Inst, at: u32)->bool
    {
        const Convert   = VectorCode{.None, .Op0F, 0x5B}
        const LowStart  = 0x4B00_0000_u64     // 2^23, whose last bit is worth 1
        const HighStart = 0x5300_0000_u64     // 2^39, whose last bit is worth 2^16
        const BothStart = 0x5300_0080_u64     // Their sum

        let from = .body().values[inst.a].type
        if inst.type != .F32 or from == .I64
        {
            return false
        }

        let isSigned = inst.op == .IntToFloatS
        let a        = .widen(.operand(inst.a, from, at), .I32, isSigned)
        if a == NoValue
        {
            return false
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
        let field = op == .Shl ? 6_u32 : op == .ShrS ? 4 : 2
        let code  = VectorCode{.P66, .Op0F, 0x70 + cast(u16, sizeLog2(type))}
        return amount == 0 ? a : .addOp(VectorOp{shape: .Shift, type: type, code: code, a: a, b: field, imm: amount})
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

    mtd addBinary(dst: u32, type: IrType, op: IrOp, a, b: u32)->bool
    {
        let code = vectorCodeOf(op, type)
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

    mtd classifyExtension(inst: *const Inst, at: u32)->bool
    {
        let from     = .body().values[inst.a].type
        let isSigned = inst.op == .ExtendS
        if inst.flags & .MemA
        {
            let index = .wideLoadOp(inst.c, from, at)
            if index == NoValue
            {
                return false
            }

            if not .hasOneSize()
            {
                return .setVector(inst.dst, .extendLow(index, from, inst.type, isSigned))
            }

            return .extendLoad(index, inst.type, isSigned) and .setVector(inst.dst, index)
        }

        let fact = .factOf(inst.a, at)
        if fact.kind != .Vector or not .setField(fact.field)
        {
            return false
        }

        if not .hasOneSize()
        {
            return .setVector(inst.dst, fact.isMask ? .numberOf(fact, inst.type) : .extendLow(fact.index, from, inst.type, isSigned))
        }

        // An extension belongs to the load it follows.
        let op = ref .body().vectorOps[fact.index]
        if (op.shape != .Load and op.shape != .Spread) or op.from != from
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

        return .extendLoad(fact.index, inst.type, isSigned) and .setVector(inst.dst, fact.index)
    }

    // Makes load `index` extend what it reads to `type`, which changes the values its lanes can hold.
    //
    // The other fields that it reads must be extended in the same way.
    mtd extendLoad(index: u32, type: IrType, isSigned: bool)->bool
    {
        let op = ref .body().vectorOps[index]
        if op.shape != .Load and op.shape != .Spread
        {
            return false
        }

        if .field != NoValue and
           (op.fields & ~(1_u32 << .field)) and
           (op.type != type or op.isSigned != isSigned)
        {
            return false
        }

        op.type     = type
        op.isSigned = isSigned
        op.max      = .greatestOf(deref op)
        return true
    }

    // Extends the low bits of `index`, those of type `from`, to type `type`.
    mtd extendLow(index: u32, from, type: IrType, isSigned: bool)->u32
    {
        let size = sizeLog2(.body().vectorOps[index].type)
        if size < sizeLog2(type) or size == sizeLog2(from) or (isSigned and type == .I64)
        {
            return .widen(.resize(index, from), type, isSigned)
        }

        let wide = .resize(index, type)
        if wide == NoValue
        {
            return NoValue
        }

        let most = zeroExtend(from, Swag.U64.Max)
        if .body().vectorOps[wide].max <= (isSigned ? greatestSigned(from) : most)
        {
            return wide
        }

        if not isSigned
        {
            return .binaryOp(.And, type, wide, .constantOp(type, most))
        }

        let unused = (8_u32 << sizeLog2(type)) - (8_u32 << sizeLog2(from))
        return .shiftOp(.ShrS, type, .shiftOp(.Shl, type, wide, unused), unused)
    }

    // Returns an operation of the loop with the same shape, type, operand and sign, or `NoValue`.
    mtd findTwin(op: VectorOp)->u32
    {
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let other = ref .body().vectorOps[i]
            if other.shape == op.shape and
               other.a == op.a and
               other.type == op.type and
               other.offset == op.offset and
               other.isSigned == op.isSigned
            {
                return i
            }
        }

        return NoValue
    }

    // Extends the lanes of operation `index` to integers of type `type`.
    mtd widen(index: u32, type: IrType, isSigned: bool)->u32
    {
        var at = index
        while at != NoValue and sizeLog2(.body().vectorOps[at].type) < sizeLog2(type)
        {
            let from = .body().vectorOps[at]
            if isFloat(from.type)
            {
                return NoValue
            }

            let next = integerOf(sizeLog2(from.type) + 1)
            if from.shape == .Constant
            {
                at = .constantOp(next, isSigned ? cast #bit(u64, signExtend(from.type, from.imm)) : from.max)
                continue
            }

            // The two extensions of a value without a sign are the same.
            let isKept = isSigned and not from.isMask and from.max > greatestSigned(from.type)
            let op     = VectorOp{shape: .Widen, type: next, isSigned: isKept, isMask: from.isMask, a: at}
            let twin   = .fields == 1 ? .findTwin(op) : NoValue
            at = twin != NoValue ? twin : .addOp(op)
        }

        return at
    }

    // Returns the low bits of operation `index` in the first of `types` whose lanes can compute them, or
    // `index` when none can.
    mtd lowOf(index: u32, types: [2] IrType)->u32
    {
        const MostSteps = 64_u32     // An operation read several times is visited as often

        if .hasOneSize()
        {
            return index
        }

        for type in types where not isFloat(type)
        {
            var steps = MostSteps
            let low   = .computeLow(index, type, ref steps)
            if low != NoValue
            {
                return low
            }
        }

        return index
    }

    // Returns the low 16 bits of the shift to the right, by `amount`, of the product `index` of numbers of
    // 16 bits, or `NoValue`. `field` is the one of the shift.
    mtd highProduct(index: u32, amount: u64, field: u32)->u32
    {
        let op   = .body().vectorOps[index]
        let code = vectorCodeOf(.Mul, .I32)
        if op.shape != .Binary or
           op.type != .I32 or
           op.code.opcode != code.opcode or
           op.code.map != code.map or
           amount == 0 or
           amount >= 32
        {
            return NoValue
        }

        for isSigned in [true, false]
        {
            let a = .wordOf(op.a, isSigned)
            let b = a == NoValue ? NoValue : .wordOf(op.b, isSigned)
            if b == NoValue
            {
                continue
            }

            let form = VectorCode{.P66, .Op0F, isSigned ? 0xE5_u16 : 0xE4}
            let high = .addOp(VectorOp{shape: .Binary, type: .I16, code: form, a: a, b: b})
            if amount >= 16
            {
                return .shiftOp(field == 4 ? .ShrS : .ShrU, .I16, high, amount - 16)
            }

            // The other bits come from the low half.
            let low = .shiftOp(.ShrU, .I16, .binaryOp(.Mul, .I16, a, b), amount)
            return .binaryOp(.Or, .I16, .shiftOp(.Shl, .I16, high, 16 - amount), low)
        }

        return NoValue
    }

    // Returns the lanes of 16 bits that operation `index` extends, with their sign or with zeros, or
    // `NoValue`.
    mtd wordOf(index: u32, isSigned: bool)->u32
    {
        let op = .body().vectorOps[index]
        if op.shape == .Constant
        {
            let isWord = isSigned ? op.max <= 0x7FFF or op.max >= 0xFFFF_8000 : op.max <= 0xFFFF
            return isWord ? .constantOp(.I16, op.imm) : NoValue
        }

        if op.shape != .Widen
        {
            return NoValue
        }

        let from = .body().vectorOps[op.a]
        if from.type == .I8 and (not op.isSigned or isSigned)
        {
            return .widen(op.a, .I16, op.isSigned)
        }

        return from.type == .I16 and (op.isSigned == isSigned or from.max <= 0x7FFF) ? op.a : NoValue
    }

    // Does what operation `index` does on lanes of type `type`, not larger than its own. Returns
    // `NoValue` when the low bits depend on others, or when that takes more than `steps` operations.
    mtd computeLow(index: u32, type: IrType, steps: *u32)->u32
    {
        let op = .body().vectorOps[index]
        if sizeLog2(op.type) <= sizeLog2(type)
        {
            return sizeLog2(op.type) == sizeLog2(type) ? index : NoValue
        }

        if not deref steps or isFloat(op.type)
        {
            return NoValue
        }

        deref steps -= 1
        switch op.shape
        {
        case .Constant:
            return .constantOp(type, op.imm)

        case .Pick:

            // Packing what was picked is cheap.
            let next = integerOf(sizeLog2(op.type) - 1)
            let half = VectorOp{shape: .Narrow, type: next, a: index}
            let twin = .findTwin(half)
            return .computeLow(twin != NoValue ? twin : .addOp(half), type, steps)

        case .Widen:
            if sizeLog2(.body().vectorOps[op.a].type) < sizeLog2(type)
            {
                return .widen(op.a, type, op.isSigned)
            }

            return .computeLow(op.a, type, steps)

        case .Shift:

            // A shift to the right needs every bit, and bytes have no shift.
            let isLeft = op.b == 6
            let high   = isLeft or type != .I16 ? NoValue : .highProduct(op.a, op.imm, op.b)
            if high != NoValue
            {
                return high
            }

            let most = zeroExtend(type, Swag.U64.Max) >> (op.b == 4 ? 1_u32 : 0)
            if type == .I8 or
               op.imm >= 8_u32 << sizeLog2(type) or
               (not isLeft and .body().vectorOps[op.a].max > most)
            {
                return NoValue
            }

            let a = .computeLow(op.a, type, steps)
            return a == NoValue ? NoValue : .shiftOp(isLeft ? .Shl : .ShrU, type, a, op.imm)

        case .Binary:
            for known in [IrOp.Add, .Sub, .Mul, .And, .Or, .Xor]
            {
                let code = vectorCodeOf(known, op.type)
                if code.opcode != op.code.opcode or
                   code.map != op.code.map or
                   not vectorCodeOf(known, type).opcode
                {
                    continue
                }

                let a = .computeLow(op.a, type, steps)
                let b = a == NoValue ? NoValue : .computeLow(op.b, type, steps)
                return b == NoValue ? NoValue : .binaryOp(known, type, a, b)
            }

            return NoValue

        default:
            return NoValue
        }
    }

    // Returns the low bits of the lanes of operation `index`, in lanes of the size of `type`, which is
    // not larger. A mask can become larger too.
    mtd resize(index: u32, type: IrType)->u32
    {
        let size = sizeLog2(type)
        var at   = index
        if at != NoValue and sizeLog2(.body().vectorOps[at].type) > size
        {
            at = .lowOf(at, [type, type])
        }

        while at != NoValue and sizeLog2(.body().vectorOps[at].type) > size
        {
            let from = .body().vectorOps[at]
            if .hasOneSize() or isFloat(from.type)
            {
                return NoValue
            }

            let next = integerOf(sizeLog2(from.type) - 1)
            if from.shape == .Widen
            {
                at = from.a
                continue
            }

            if from.shape == .Constant
            {
                at = .constantOp(next, from.imm)
                continue
            }

            let op   = VectorOp{shape: .Narrow, type: next, isMask: from.isMask, a: at}
            let twin = .fields == 1 ? .findTwin(op) : NoValue
            at = twin != NoValue ? twin : .addOp(op)
        }

        if at == NoValue or sizeLog2(.body().vectorOps[at].type) == size
        {
            return at
        }

        return .fields == 1 and .body().vectorOps[at].isMask ? .widen(at, integerOf(size), true) : NoValue
    }

    // Returns the zeros and ones, of type `type`, that the mask of `fact` stands for.
    mtd numberOf(fact: Fact, type: IrType)->u32
    {
        if .fields > 1 or isFloat(type)
        {
            return NoValue
        }

        let from = .body().vectorOps[fact.index].type
        let bits = .maskedOp(fact.index, fact.isInverse, .constantOp(from, 1))
        return sizeLog2(from) > sizeLog2(type) ? .resize(bits, type) : .widen(bits, type, false)
    }

    // Keeps the lanes of `value` where `mask`, of the same size, is set, or where it is not.
    mtd maskedOp(mask: u32, isInverse: bool, value: u32)->u32
    {
        let type = .body().vectorOps[mask].type
        let code = isInverse ? VectorCode{.P66, .Op0F, 0xDF} : vectorCodeOf(.And, type)
        return .addOp(VectorOp{shape: .Binary, type: type, code: code, a: mask, b: value})
    }

    // Classifies an operation between truth values that masks hold. Returns false when it is not one.
    mtd classifyTruth(inst: *const Inst, at: u32)->bool
    {
        if inst.type != .I8 or .fields > 1 or (inst.flags & (.MemA | .MemB))
        {
            return false
        }

        let isBitwise = inst.op == .And or inst.op == .Or or inst.op == .Xor
        if not isBitwise and inst.op != .Eq and inst.op != .Ne
        {
            return false
        }

        let left = .factOf(inst.a, at)
        if left.kind != .Vector or not left.isMask
        {
            return false
        }

        let fact = ref .facts[inst.dst]
        if inst.flags & .ImmB
        {
            let bit       = inst.imm & 0xFF
            let isKept    = (inst.op == .And or inst.op == .Eq) ? bit == 1 : (inst.op != .And and bit == 0)
            let isChanged = (inst.op == .Xor or inst.op == .Ne) ? bit == 1 : (inst.op == .Eq and bit == 0)
            if not isKept and not isChanged
            {
                return false
            }

            discard .setVector(inst.dst, left.index)
            fact.isMask    = true
            fact.isInverse = left.isInverse != isChanged
            return true
        }

        let right = .factOf(inst.b, at)
        if right.kind != .Vector or not right.isMask
        {
            return false
        }

        let both = .joinMasks(inst.op, left, right)
        discard .setVector(inst.dst, both.index)
        fact.isMask    = true
        fact.isInverse = both.isInverse
        return true
    }

    // Applies `And`, `Or`, `Xor`, `Eq` or `Ne` to two masks.
    mtd joinMasks(kind: IrOp, left, right: Fact)->Fact
    {
        // The narrower of the two costs less.
        let x    = ref .body().vectorOps[left.index]
        let y    = ref .body().vectorOps[right.index]
        let type = integerOf(Math.min(sizeLog2(x.type), sizeLog2(y.type)))
        var a    = .resize(left.index, type)
        var b    = .resize(right.index, type)
        var op   = VectorOp{shape: .Binary, type: type, isMask: true}
        var isInverse: bool
        if kind == .And or kind == .Or
        {
            // `not a or not b` is `not (a and b)`, and `not a and b` has its own operation.
            let isAnd = (kind == .And) != (left.isInverse and right.isInverse)
            if left.isInverse == right.isInverse
            {
                op.code   = vectorCodeOf(isAnd ? .And : .Or, type)
                isInverse = left.isInverse
            }
            else
            {
                op.code   = VectorCode{.P66, .Op0F, 0xDF}
                isInverse = kind == .Or
                if right.isInverse != isInverse
                {
                    exchange(ref a, ref b)
                }
            }
        }
        else
        {
            op.code   = vectorCodeOf(.Xor, type)
            isInverse = (left.isInverse != right.isInverse) != (kind == .Eq)
        }

        op.a = a
        op.b = b
        return Fact{kind: .Vector, index: .addOp(op), field: .field, isMask: true, isInverse: isInverse}
    }

    mtd classifyCompare(inst: *const Inst, at: u32)->bool
    {
        if .fields > 1
        {
            return false
        }

        var uses:     UseList
        var isVector: bool
        .body().collectUses(inst, ref uses)
        for u in uses.count
        {
            let kind = .factOf(uses.items[u], at).kind
            isVector = isVector or kind != .Invariant
        }

        let fact = ref .facts[inst.dst]
        if not isVector and not (inst.flags & (.MemA | .MemB))
        {
            fact.kind = .Invariant
            return true
        }

        if .classifyTruth(inst, at)
        {
            return true
        }

        let known = .conditionOf(inst, at)
        fact.kind      = known.kind
        fact.index     = known.index
        fact.field     = known.field
        fact.isMask    = known.isMask
        fact.isInverse = known.isInverse
        return known.kind != .None
    }

    // Returns what comparison `compare` gives: a mask, or the choices of a search.
    mtd conditionOf(compare: *const Inst, at: u32)->Fact
    {
        if not (compare.flags & (.MemA | .MemB | .ImmB))
        {
            let left  = .factOf(compare.a, at)
            let right = .factOf(compare.b, at)
            if (left.kind == .Partial) != (right.kind == .Partial)
            {
                return .startSearch(compare, left, right, at)
            }
        }

        var x: u32
        var y: u32
        return .comparedOperands(compare, at, ref x, ref y) ? .maskOf(compare, x, y) : Fact{}
    }

    // Finds what `compare` compares, in the order that its operation states.
    mtd comparedOperands(compare: *const Inst, at: u32, x, y: *u32)->bool
    {
        let first     = .firstOperand(compare, at)
        let second    = .secondOperand(compare, at)
        let isSwapped = (compare.flags & .Swapped) == .Swapped
        deref x = isSwapped ? second : first
        deref y = isSwapped ? first : second
        return first != NoValue and second != NoValue
    }

    mtd maskOf(compare: *const Inst, x, y: u32)->Fact
    {
        var isOpposite: bool
        let mask = .compareOp(compare.op, compare.type, x, y, ref isOpposite)
        return mask == NoValue ? Fact{} : Fact{kind: .Vector, index: mask, field: .field, isMask: true, isInverse: isOpposite}
    }

    // Starts the search of the greatest or least element, for a comparison with the best one so far.
    mtd startSearch(compare: *const Inst, left, right: Fact, at: u32)->Fact
    {
        let isBestLeft = left.kind == .Partial
        let isStrict   = compare.op == .LtS or compare.op == .LtU or compare.op == .LtF
        let isLast     = compare.op == .LeS or compare.op == .LeU or compare.op == .LeF
        let partial    = isBestLeft ? left : right
        let type       = compare.type
        if .fields > 1 or
           not (isStrict or isLast) or
           sizeLog2(type) < 2 or
           (type == .I64 and (compare.op == .LtU or compare.op == .LeU)) or
           .totals[partial.index].phase != 0 or
           .totals[partial.index].kind != .Sum
        {
            return Fact{}
        }

        let value = .operand(isBestLeft ? compare.b : compare.a, type, at)
        if value == NoValue
        {
            return Fact{}
        }

        let best    = .totals[partial.index].op
        let isFirst = isBestLeft != ((compare.flags & .Swapped) == .Swapped)
        var isOpposite: bool
        let mask    = .compareOp(compare.op, type, isFirst ? best : value, isFirst ? value : best, ref isOpposite)
        if mask == NoValue
        {
            return Fact{}
        }

        .totals[partial.index].kind   = .Best
        .totals[partial.index].search = cast(u32, .searches.count)
        .searches.add(Search{
            best: partial.index,
            value: value,
            mask: mask,
            isInverse: isOpposite,
            isSigned: compare.op == .LtS or compare.op == .LeS,
            isMax: isFirst,
            isLast: isLast})
        return Fact{kind: .Search, index: cast(u32, .searches.count - 1)}
    }

    // Classifies the choice between an element and the best one so far, or between their positions.
    mtd classifySearch(inst: *const Inst, condition: Fact, at: u32)->bool
    {
        let search    = ref .searches[condition.index]
        let left      = .factOf(inst.a, at)
        let right     = .factOf(inst.b, at)
        let isOldLeft = left.kind == .Partial
        if isOldLeft == (right.kind == .Partial)
        {
            return false
        }

        // An element that is not ordered is never taken.
        let isFlipped = isOldLeft != ((inst.flags & .Invert) == .Invert)
        let old       = isOldLeft ? left : right
        let new       = isOldLeft ? right : left
        let best      = ref .body().vectorOps[.totals[search.best].op]
        let type      = best.type
        if (isFlipped and isFloat(type)) or
           (search.isDirected and isFlipped != search.isFlipped) or
           old.phase != 0 or
           .totals[old.index].phase != 0
        {
            return false
        }

        search.isDirected = true
        search.isFlipped  = isFlipped
        let total = ref .totals[old.index]
        if old.index == search.best
        {
            if new.kind != .Vector or
               new.isMask or
               new.index != search.value or
               inst.type != type or
               search.isFound
            {
                return false
            }

            search.isFound   = true
            search.isInverse = search.isInverse != isFlipped
            search.isMax     = search.isMax != isFlipped
            search.isLast    = search.isLast != isFlipped
            let code = extremumCodeOf(type, search.isSigned, search.isMax)
            best.code = code

            // The lanes also remember the iteration, to know which of them won.
            let whole  = integerOf(sizeLog2(type))
            let number = .addOp(VectorOp{shape: .Index, type: whole})
            search.index = .addOp(VectorOp{shape: .Accumulator, type: whole})
            if type == .I32
            {
                // The extremum itself does not depend on which of equal elements wins.
                discard .addOp(VectorOp{shape: .Accumulate, type: type, code: code, a: total.op, b: search.value})
            }
            else
            {
                .keep(total.op, search.value, search)
            }

            .keep(search.index, number, search)
            .mostCount = Math.min(.mostCount, cast(u64, Swag.S32.Max))
        }
        else
        {
            if (new.kind != .Linear and new.kind != .Invariant) or
               total.kind != .Sum or
               (inst.type != .I32 and inst.type != .I64)
            {
                return false
            }

            total.kind   = .Position
            total.search = condition.index
            total.linear = isOldLeft ? inst.b : inst.a
        }

        total.phase = 1
        .setPartial(inst.dst, old.index, 1)
        return true
    }

    // Makes `total` take the lanes of `value` where `search` finds a better element.
    mtd keep(total, value: u32, search: *const Search)
    {
        let type = .body().vectorOps[total].type
        discard .addOp(VectorOp{shape: .Keep, type: type, isSigned: search.isInverse, a: total, b: value, c: search.mask})
    }

    mtd setPartial(dst, total, phase: u32)
    {
        let fact = ref .facts[dst]
        fact.kind  = .Partial
        fact.index = total
        fact.phase = phase
    }

    // Adds operand `b` of `inst` to the total of `partial`.
    mtd accumulate(inst: *const Inst, partial: Fact, b: u32)->bool
    {
        if traits(inst.op) & .Float or inst.op == .Mul or b == NoValue
        {
            return false
        }

        let isMinus = inst.op == .Sub
        let isAdd   = inst.op == .Add or isMinus
        let addend  = Addend{
            total: partial.index,
            type: inst.type,
            code: vectorCodeOf(inst.op, inst.type),
            b: b,
            isAdd: isAdd,
            isMinus: isMinus,
            identity: inst.op == .And ? Swag.U64.Max : 0_u64}
        return .addPartial(inst.dst, partial, addend, vectorCodeOf(isMinus ? .Add : inst.op, inst.type), isAdd or inst.op == .Xor)
    }

    // Records that `dst` holds the total of `partial` with `addend`.
    mtd addPartial(dst: u32, partial: Fact, addend: Addend, group: VectorCode, isSplit: bool)->bool
    {
        let total = ref .totals[partial.index]
        let op    = ref .body().vectorOps[total.op]
        if .fields > 1 or
           addend.b == NoValue or
           not addend.code.opcode or
           not group.opcode or
           addend.type != op.type or
           partial.phase != total.phase or
           total.kind != .Sum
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
        .setPartial(dst, partial.index, total.phase)
        var it = addend
        it.phase = total.phase
        if .isPatient
        {
            .addends.add(it)
        }
        else
        {
            .merge(it)
        }

        return true
    }

    // Classifies the choice between a total and what it was a few operations before.
    mtd classifyLateChoice(inst: *const Inst, condition, left, right: Fact)->bool
    {
        let isNewLeft = left.phase > right.phase
        let new       = isNewLeft ? left : right
        let old       = isNewLeft ? right : left
        let total     = ref .totals[new.index]
        if condition.kind != .Vector or
           not condition.isMask or
           left.index != right.index or
           left.phase == right.phase or
           new.phase != total.phase or
           total.kind != .Sum
        {
            return false
        }

        for it in .stale where it.total == old.index and old.phase >= it.first and old.phase <= it.last
        {
            return false
        }

        .stale.add(StalePhases{new.index, old.phase + 1, new.phase})
        for ref addend in .addends where addend.total == new.index and addend.phase > old.phase
        {
            var chosen = condition
            chosen.isInverse = (condition.isInverse != ((inst.flags & .Invert) == .Invert)) == isNewLeft
            if addend.mask != NoValue
            {
                chosen = .joinMasks(.And, Fact{kind: .Vector, index: addend.mask, isMask: true, isInverse: addend.isInverse}, chosen)
            }

            addend.mask      = chosen.index
            addend.isInverse = chosen.isInverse
        }

        total.phase += 1
        .setPartial(inst.dst, new.index, total.phase)
        return true
    }

    // Writes the operations that add `addend` to its total.
    mtd merge(addend: Addend)
    {
        if addend.isAdd and not isFloat(addend.type)
        {
            .mergeSum(addend)
            return
        }

        var b = addend.b
        if addend.mask != NoValue
        {
            let mask = .resize(addend.mask, addend.type)
            if addend.identity
            {
                let none = .constantOp(addend.type, addend.identity)
                b = .blend(mask, addend.isInverse ? none : b, addend.isInverse ? b : none)
            }
            else
            {
                b = .maskedOp(mask, addend.isInverse, b)
            }
        }

        let total = .totals[addend.total].op
        discard .addOp(VectorOp{shape: .Accumulate, type: addend.type, code: addend.code, a: total, b: b})
    }

    // Returns the lanes that `index` extends, as long as they have at least size `least`, and tells
    // whether the extension keeps a sign.
    mtd rootOf(index: u32, least: u8, isSigned: *bool)->u32
    {
        var at = index
        while true
        {
            let op = ref .body().vectorOps[at]
            if op.shape != .Widen or sizeLog2(.body().vectorOps[op.a].type) < least
            {
                return at
            }

            // Zeros put above a signed value are not an extension of it.
            if at != index and op.isSigned and not deref isSigned
            {
                return at
            }

            deref isSigned = op.isSigned
            at = op.a
        }
    }

    // Adds, in the narrowest lanes that hold it, an integer to its total.
    mtd mergeSum(addend: Addend)
    {
        var isMinus  = addend.isMinus
        var isSigned = false
        var root     = addend.b
        if addend.mask != NoValue
        {
            let least = sizeLog2(.body().vectorOps[addend.mask].type)
            let op    = .body().vectorOps[root]
            let from  = integerOf(least)
            let value = signExtend(addend.type, op.imm)
            if op.shape == .Constant and
               least < sizeLog2(addend.type) and
               Math.abs(value) <= cast(s64, greatestSigned(from))
            {
                isMinus = isMinus != (value < 0)
                root    = .constantOp(from, cast(u64, Math.abs(value)))
            }
            else
            {
                root = .rootOf(root, least, ref isSigned)
            }

            root = .maskedOp(.resize(addend.mask, .body().vectorOps[root].type), addend.isInverse, root)
        }
        else
        {
            root = .rootOf(root, 0, ref isSigned)
        }

        let pairs = .pairsOf(root, addend.type)
        if pairs != NoValue
        {
            .addTo(addend.total, addend.type, pairs, isMinus)
            return
        }

        let op    = .body().vectorOps[root]
        let width = sizeLog2(addend.type)
        isSigned = isSigned and op.max > greatestSigned(op.type)
        if sizeLog2(op.type) == width
        {
            .addTo(addend.total, addend.type, root, isMinus)
            return
        }

        switch op.type
        {
        case .I8:
            if not isSigned
            {
                .addTo(addend.total, addend.type, .pairOp(PairSumBytes, .I64, root, .constantOp(.I8, 0)), isMinus)
                return
            }

            if width >= 2
            {
                let pairs = .addOp(VectorOp{shape: .Binary, type: .I16, code: VectorCode{.P66, .Op0F38, 0x04}, a: .constantOp(.I8, 1), b: root})
                .addWide(addend, .pairOp(PairSumWords, .I32, pairs, .constantOp(.I16, 1)), true, isMinus)
                return
            }

        case .I16:
            if op.max <= greatestSigned(.I16) or isSigned
            {
                // A mask is minus one: its square counts.
                let mask = .countedMask(root)
                let pair = mask != NoValue ? mask : root
                let sum  = .pairOp(PairSumWords, .I32, pair, mask != NoValue ? mask : .constantOp(.I16, 1))
                if mask != NoValue
                {
                    .body().vectorOps[sum].max = 2
                }

                .addWide(addend, sum, isSigned, isMinus)
                return
            }

        case .I32:
            .addWide(addend, root, isSigned, isMinus)
            return

        default:
            break
        }

        .addTo(addend.total, addend.type, .widen(root, addend.type, isSigned), isMinus)
    }

    // Returns the sums of neighbor products of words, or of neighbor distances between bytes, when `index`
    // computes them, or `NoValue`.
    mtd pairsOf(index: u32, type: IrType)->u32
    {
        let op = .body().vectorOps[index]
        if op.type == .I32 and
           type == .I32 and
           op.shape == .Binary and
           op.code.map == .Op0F38 and
           op.code.opcode == 0x40
        {
            let a = .wordsOf(op.a)
            let b = .wordsOf(op.b)
            return a == NoValue or b == NoValue ? NoValue : .pairOp(PairSumWords, .I32, a, b)
        }

        let less = op.a == NoValue ? op : .body().vectorOps[op.a]
        if op.shape == .Unary and
           not isFloat(op.type) and
           sizeLog2(type) > 0 and
           sizeLog2(op.type) > 0 and
           less.shape == .Binary and
           less.code.map == .Op0F and
           less.code.opcode == vectorCodeOf(.Sub, less.type).opcode
        {
            var isSigned: bool
            let a = .rootOf(less.a, 0, ref isSigned)
            let x = isSigned ? NoValue : a
            isSigned = false
            let b = .rootOf(less.b, 0, ref isSigned)
            let y = isSigned ? NoValue : b
            if x != NoValue and
               y != NoValue and
               .body().vectorOps[x].type == .I8 and
               .body().vectorOps[y].type == .I8
            {
                return .pairOp(PairSumBytes, .I64, x, y)
            }
        }

        return NoValue
    }

    // Returns 16-bit lanes with the values, read with a sign, of the 32-bit lanes of `index`, or
    // `NoValue`.
    mtd wordsOf(index: u32)->u32
    {
        let op = .body().vectorOps[index]
        if op.shape == .Constant
        {
            let value = signExtend(.I32, op.max)
            return value == signExtend(.I16, op.max) ? .constantOp(.I16, op.max) : NoValue
        }

        if op.shape != .Widen
        {
            return NoValue
        }

        let from = .body().vectorOps[op.a]
        return from.type == .I16 and (op.isSigned or from.max <= greatestSigned(.I16)) ? op.a : NoValue
    }

    // Adds up neighbor lanes of the products of `a` and `b`, or of their differences.
    mtd pairOp(opcode: u16, type: IrType, a, b: u32)->u32
    {
        return .addOp(VectorOp{shape: .Binary, type: type, code: VectorCode{.P66, .Op0F, opcode}, a: a, b: b})
    }

    // Returns the mask whose lanes `index` turns into ones, or `NoValue`.
    mtd countedMask(index: u32)->u32
    {
        let op = .body().vectorOps[index]
        if op.shape != .Binary or op.b == NoValue or op.code.opcode != 0xDB or op.code.map != .Op0F
        {
            return NoValue
        }

        let one = ref .body().vectorOps[op.b]
        return .body().vectorOps[op.a].isMask and one.shape == .Constant and one.max == 1 ? op.a : NoValue
    }

    // Adds 32-bit lanes to a total of 32 or 64 bits.
    mtd addWide(addend: Addend, lanes: u32, isSigned, isMinus: bool)
    {
        const MostSide = 2_u64

        if addend.type != .I64
        {
            .addTo(addend.total, .I32, lanes, isMinus)
            return
        }

        let most = .body().vectorOps[lanes].max
        if most > MostSide
        {
            .addTo(addend.total, .I64, .widen(lanes, .I64, isSigned), isMinus)
            return
        }

        // Lanes of 32 bits can count as long as the loop is not too long.
        let total = ref .totals[addend.total]
        if total.side == NoValue
        {
            total.side = .addOp(VectorOp{shape: .Accumulator, type: .I32, isSplit: true, code: vectorCodeOf(.Add, .I32)})
        }

        total.sideCount += cast(u32, Math.max(most, 1))
        .mostCount      = Math.min(.mostCount, cast(u64, Swag.S32.Max) / total.sideCount)
        .addLanes(total.side, .I32, lanes, isMinus)
    }

    mtd addTo(total: u32, type: IrType, lanes: u32, isMinus: bool)
    {
        .addLanes(.totals[total].op, type, lanes, isMinus)
    }

    mtd addLanes(accumulator: u32, type: IrType, lanes: u32, isMinus: bool)
    {
        // To add one where a mask is set is to subtract the mask.
        let mask    = .countedMask(lanes)
        let isOther = mask != NoValue
        let code    = vectorCodeOf(isMinus != isOther ? .Sub : .Add, type)
        discard .addOp(VectorOp{shape: .Accumulate, type: type, code: code, a: accumulator, b: isOther ? mask : lanes})
    }

    // Returns `index` in lanes of half the size, when an extension that keeps the sign or not gives it
    // back, or `NoValue`.
    mtd halfOf(index: u32, isSigned: bool)->u32
    {
        let op = .body().vectorOps[index]
        if op.shape == .Widen
        {
            let isSame = op.isSigned == isSigned or
                         (not op.isSigned and .body().vectorOps[op.a].max <= greatestSigned(.body().vectorOps[op.a].type))
            return isSame ? op.a : NoValue
        }

        if op.shape != .Constant or op.type == .I8 or isFloat(op.type)
        {
            return NoValue
        }

        let type  = integerOf(sizeLog2(op.type) - 1)
        let value = isSigned ? zeroExtend(op.type, cast #bit(u64, signExtend(type, op.max))) : zeroExtend(type, op.max)
        return value == op.max ? .constantOp(type, op.max) : NoValue
    }

    mtd classifySelect(inst: *const Inst, at: u32)->bool
    {
        let isFused  = (inst.flags & .Fused) == .Fused
        let compare  = isFused ? ref .body().insts[inst.c] : inst
        let position = isFused ? inst.c : at
        let isFloat  = (traits(compare.op) & .Float) == .Float
        let isBelow  = compare.op == .LtS or
                       compare.op == .LtU or
                       compare.op == .LtF or
                       compare.op == .LeS or
                       compare.op == .LeU
        let isSigned = compare.op == .LtS or compare.op == .LeS

        // `x < y ? x : y`, with a total on one side.
        let hasPlain = isFused and not (compare.flags & (.MemA | .MemB | .ImmB | .Swapped))
        if isBelow and hasPlain and inst.type == compare.type and not isFloat
        {
            let isSame    = inst.a == compare.a and inst.b == compare.b
            let isCrossed = inst.a == compare.b and inst.b == compare.a
            if isSame or isCrossed
            {
                let isMax = isSame == ((inst.flags & .Invert) == .Invert)
                let code  = extremumCodeOf(inst.type, isSigned, isMax)
                let left  = .factOf(inst.a, at)
                let right = .factOf(inst.b, at)
                if code.opcode and (left.kind == .Partial or right.kind == .Partial)
                {
                    let isLeft   = left.kind == .Partial
                    let greatest = isSigned ? greatestSigned(inst.type) : zeroExtend(inst.type, Swag.U64.Max)
                    let addend   = Addend{
                        total: isLeft ? left.index : right.index,
                        type: inst.type,
                        code: code,
                        b: .operand(isLeft ? inst.b : inst.a, inst.type, at),
                        identity: not isMax ? greatest : isSigned ? greatest + 1 : 0}
                    return .addPartial(inst.dst, isLeft ? left : right, addend, code, false)
                }
            }
        }

        var condition: Fact
        if not isFused
        {
            condition = .factOf(inst.c, at)
        }
        else if hasPlain and (.factOf(compare.a, position).kind == .Partial or .factOf(compare.b, position).kind == .Partial)
        {
            condition = .conditionOf(compare, position)
        }
        else
        {
            var x: u32
            var y: u32
            if not .comparedOperands(compare, position, ref x, ref y)
            {
                return false
            }

            // The minimum or the maximum of two vectors.
            let a         = .operand(inst.a, inst.type, at)
            let b         = .operand(inst.b, inst.type, at)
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

            condition = .maskOf(compare, x, y)
        }

        if condition.kind == .Search
        {
            return .classifySearch(inst, condition, at)
        }

        if condition.kind != .Vector or not condition.isMask or not .setField(condition.field)
        {
            return false
        }

        let left  = .factOf(inst.a, at)
        let right = .factOf(inst.b, at)
        if left.kind == .Partial or right.kind == .Partial
        {
            return left.kind == right.kind and .classifyLateChoice(inst, condition, left, right)
        }

        let isKept = condition.isInverse == ((inst.flags & .Invert) == .Invert)
        let lanes  = .body().vectorOps[condition.index].type
        if .fields == 1 and (lanes == .I32 or lanes == .I16) and sizeLog2(lanes) > sizeLog2(inst.type)
        {
            // The low bits of a choice are the choice of the low bits, and the mask has the size of the lanes.
            let first  = .wideOperand(inst.a, inst.type, condition.index, at)
            let second = .wideOperand(inst.b, inst.type, condition.index, at)
            if first != NoValue and
               second != NoValue and
               (left.kind == .Vector or right.kind == .Vector)
            {
                return .setVector(inst.dst, .choose(condition.index, isKept ? first : second, isKept ? second : first))
            }
        }

        let a = .operand(inst.a, inst.type, at)
        let b = .operand(inst.b, inst.type, at)
        if a == NoValue or b == NoValue
        {
            return false
        }

        return .setVector(inst.dst, .choose(condition.index, isKept ? a : b, isKept ? b : a))
    }

    // Returns the lanes of type `lanes` whose low bits, of type `type`, are `value`, or `NoValue`.
    //
    // They are a constant, the one that `mask` compares when it has these bits, or what a truncation has left
    // as it was.
    mtd wideOperand(value: u32, type: IrType, mask, at: u32)->u32
    {
        let test  = .body().vectorOps[mask]
        let lanes = test.type
        let fact  = .factOf(value, at)
        if fact.kind == .Invariant
        {
            var bits: u64
            if not .body().constantOf(value, ref bits)
            {
                return NoValue
            }

            for operand in [test.a, test.b] where operand != NoValue
            {
                let known = .body().vectorOps[operand]
                if known.shape == .Constant and zeroExtend(type, known.max) == zeroExtend(type, bits)
                {
                    return operand
                }
            }

            return .constantOp(lanes, zeroExtend(type, bits))
        }

        if fact.kind != .Vector or fact.isMask or not .setField(fact.field)
        {
            return NoValue
        }

        let op = ref .body().vectorOps[fact.index]
        if op.type != lanes or op.shape == .Widen
        {
            return NoValue
        }

        op.isRead = true
        return fact.index
    }

    // Returns the lanes of `x` where `mask` is set, and those of `y` elsewhere.
    mtd choose(mask, x, y: u32)->u32
    {
        // Choose before an extension, not after it.
        var a        = x
        var b        = y
        let size     = sizeLog2(.body().vectorOps[mask].type)
        let type     = .body().vectorOps[a].type
        let isSigned = (.body().vectorOps[a].shape == .Widen and .body().vectorOps[a].isSigned) or
                       (.body().vectorOps[b].shape == .Widen and .body().vectorOps[b].isSigned)
        while .fields == 1 and sizeLog2(.body().vectorOps[a].type) > size
        {
            let left  = .halfOf(a, isSigned)
            let right = .halfOf(b, isSigned)
            if left == NoValue or right == NoValue
            {
                break
            }

            a = left
            b = right
        }

        let lanes = .body().vectorOps[a].type
        let bits  = .resize(mask, lanes)
        if bits == NoValue
        {
            return NoValue
        }

        var chosen = .clampOf(bits, a, b)
        if chosen == NoValue
        {
            chosen = .absoluteOf(bits, a, b)
        }

        if chosen == NoValue
        {
            chosen = .extremumOf(bits, a, b)
        }

        if chosen == NoValue
        {
            chosen = .blend(bits, a, b)
        }

        // What cannot be negative extends either way, and zeros cost less.
        let isKept = isSigned and .body().vectorOps[chosen].max > greatestSigned(lanes)
        return sizeLog2(lanes) == sizeLog2(type) ? chosen : .widen(chosen, type, isKept)
    }

    // Returns the operation that takes the lanes of `a` where `mask` is set, and those of `b` elsewhere.
    mtd blend(mask, a, b: u32)->u32
    {
        let type = .body().vectorOps[a].type
        if not isFloat(type)
        {
            if .isZero(b)
            {
                return .maskedOp(mask, false, a)
            }

            if .isZero(a)
            {
                return .maskedOp(mask, true, b)
            }
        }

        return .addOp(VectorOp{shape: .Blend, type: type, a: a, b: b, c: mask})
    }

    mtd isZero(index: u32)->bool
    {
        let op = ref .body().vectorOps[index]
        return op.shape == .Constant and op.max == 0
    }

    // Returns the extremum that `mask ? a : b` computes, or `NoValue`.
    mtd extremumOf(mask, a, b: u32)->u32
    {
        let test  = .body().vectorOps[mask]
        let type  = test.type
        let less  = vectorCodeOf(.LtS, type)
        let other = .unsignedExtremumOf(test, a, b)
        if other != NoValue
        {
            return other
        }

        if test.shape == .Compare and
           isFloat(.body().vectorOps[a].type) and
           test.imm == LessPredicate and
           ((a == test.a and b == test.b) or (a == test.b and b == test.a))
        {
            // The machine gives the second operand when they are equal or not ordered, and so does the comparison.
            let lanes = .body().vectorOps[a].type
            return .addOp(VectorOp{shape: .Binary, type: lanes, code: extremumCodeOf(lanes, false, a == test.b), a: a, b: b})
        }

        if sizeLog2(type) > 2 or
           test.shape != .Binary or
           test.code.opcode != less.opcode or
           test.code.map != less.map or
           isFloat(.body().vectorOps[a].type) or
           not ((a == test.a and b == test.b) or (a == test.b and b == test.a))
        {
            return NoValue
        }

        return .addOp(VectorOp{shape: .Binary, type: type, code: extremumCodeOf(type, true, a == test.a), a: a, b: b})
    }

    // Returns the extremum that `test ? a : b` computes when the test of numbers without a sign has an extremum of them too:
    // `x <= y` is `x == min(x, y)`. Returns `NoValue` for another test.
    mtd unsignedExtremumOf(test: VectorOp, a, b: u32)->u32
    {
        let type  = test.type
        let equal = vectorCodeOf(.Eq, type)
        if test.shape != .Binary or
           not test.isMask or
           test.code.opcode != equal.opcode or
           test.code.map != equal.map or
           isFloat(.body().vectorOps[a].type)
        {
            return NoValue
        }

        let least = .body().vectorOps[test.b]
        let code  = extremumCodeOf(type, false, false)
        if not code.opcode or
           least.shape != .Binary or
           least.code.opcode != code.opcode or
           least.code.map != code.map or
           not ((a == least.a and b == least.b) or (a == least.b and b == least.a)) or
           (test.a != a and test.a != b)
        {
            return NoValue
        }

        return .addOp(VectorOp{shape: .Binary, type: type, code: extremumCodeOf(type, false, test.a != a), a: a, b: b})
    }

    // Returns the extremum that `mask ? a : b` computes when `b` is already the other one, or `NoValue`:
    // `x < low ? low : min(x, high)` is `max(low, min(x, high))` when `low` is not above `high`.
    mtd clampOf(mask, a, b: u32)->u32
    {
        let test = .body().vectorOps[mask]
        let type = test.type
        let less = vectorCodeOf(.LtS, type)
        let ends = .body().vectorOps[b]
        if .fields > 1 or
           test.shape != .Binary or
           test.code.opcode != less.opcode or
           test.code.map != less.map or
           ends.shape != .Binary or
           .body().vectorOps[a].shape != .Constant or
           (a != test.a and a != test.b)
        {
            return NoValue
        }

        // The comparison is `test.a > test.b`.
        let isMax = a == test.a
        let x     = isMax ? test.b : test.a
        let inner = extremumCodeOf(type, true, not isMax)
        let other = ends.a == x ? ends.b : ends.a
        if (ends.a != x and ends.b != x) or
           ends.code.opcode != inner.opcode or
           ends.code.map != inner.map or
           .body().vectorOps[other].shape != .Constant
        {
            return NoValue
        }

        let first = signExtend(type, .body().vectorOps[a].max)
        let last  = signExtend(type, .body().vectorOps[other].max)
        let low   = isMax ? first : last
        let high  = isMax ? last : first
        if low > high
        {
            return NoValue
        }

        let result = .addOp(VectorOp{shape: .Binary, type: type, code: extremumCodeOf(type, true, isMax), a: a, b: b})
        if low >= 0
        {
            .body().vectorOps[result].max = cast(u64, high)
        }

        return result
    }

    // Returns the absolute value that `mask ? a : b` computes, or `NoValue`.
    mtd absoluteOf(mask, a, b: u32)->u32
    {
        let ops  = .body().vectorOps.storage()
        let test = ref ops[mask]
        let type = test.type
        let size = sizeLog2(type)
        if .fields > 1 or
           size > 2 or
           test.shape != .Binary or
           test.code.opcode != vectorCodeOf(.LtS, type).opcode or
           test.code.map != .Op0F
        {
            return NoValue
        }

        // `0 > x`, or `x > 0` and `x > -1`.
        let isNegative = ops[test.a].shape == .Constant and ops[test.a].max == 0
        let isPositive = ops[test.b].shape == .Constant and (ops[test.b].max == 0 or ops[test.b].max == zeroExtend(type, Swag.U64.Max))
        if isNegative == isPositive
        {
            return NoValue
        }

        let x        = isNegative ? test.b : test.a
        let opposite = isNegative ? a : b
        let less     = ref ops[opposite]
        if (isNegative ? b : a) != x or
           less.shape != .Binary or
           less.code.opcode != vectorCodeOf(.Sub, type).opcode or
           less.b != x or
           ops[less.a].shape != .Constant or
           ops[less.a].max != 0
        {
            return NoValue
        }

        let result = .addOp(VectorOp{shape: .Unary, type: type, code: VectorCode{.P66, .Op0F38, 0x1C + cast(u16, size)}, a: x})
        .body().vectorOps[result].max = greatestSigned(type) + 1
        return result
    }

    // Returns the mask of the lanes where `op` holds, or fails when `isOpposite` is set.
    mtd compareOp(op: IrOp, type: IrType, x, y: u32, isOpposite: *bool)->u32
    {
        let lanes = integerOf(sizeLog2(type))
        var a     = x
        var b     = y
        var code:  VectorCode
        var least: bool
        switch op
        {
        case .EqF, .NeF, .LtF, .LeF:
            let predicate = op == .EqF ? 0_u64 : op == .NeF ? 4 : op == .LtF ? LessPredicate : 0x12
            let packed    = VectorCode{type == .F64 ? .P66 : .None, .Op0F, 0xC2}
            return .addOp(VectorOp{shape: .Compare, type: lanes, isMask: true, code: packed, a: x, b: y, imm: predicate})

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
            if minimum.opcode
            {
                b    = .addOp(VectorOp{shape: .Binary, type: type, code: minimum, a: a, b: b})
                code = vectorCodeOf(.Eq, type)
            }
            else
            {
                // Without such an operation, move the numbers so that their signs order them.
                let sign = .constantOp(type, greatestSigned(type) + 1)
                a    = .binaryOp(.Xor, type, a, sign)
                b    = .binaryOp(.Xor, type, b, sign)
                code = vectorCodeOf(.LtS, type)
                deref isOpposite = op == .LeU
            }
        }

        return .addOp(VectorOp{shape: .Binary, type: lanes, isMask: true, code: code, a: a, b: b})
    }

    // Makes the elements that come from the same bytes share the instruction that reads them.
    mtd joinPicks()
    {
        const HalfBytes = VectorBytes / 2

        for access, i in .accesses
        {
            let first = .body().vectorOps[access.op]
            if first.shape != .Pick or first.scalar != NoValue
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
                if shape == .Load or shape == .Fetch or shape == .Pick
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
        if .fields > 1 or .laneSize != 0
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

            case .Fetch, .Pick, .MulHigh, .Index, .Keep:
                return false

            default:
                break
            }
        }

        return true
    }

    // Returns the number of copies to try first.
    mtd mostCopies()->u32
    {
        const Common = 32_u32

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
    // Leaves in memory what `level` tells and an instruction can read there, to free registers.
    mtd poolConstants(level: PoolLevel)
    {
        let ops   = .body().vectorOps.storage()
        let count = cast(u32, .body().vectorOps.count)
        for i in .firstOp until count
        {
            let op = ref ops[i]
            op.isPooled = op.shape == .Constant and level != .None and op.scalar == NoValue or op.shape == .Broadcast and level == .Invariants
        }

        for i in .firstOp until count where level != .None
        {
            // Only one operand can be in memory.
            let op = ref ops[i]
            if op.shape == .Binary and
               ops[op.a].isPooled and
               not ops[op.b].isPooled and
               isCommutative(op.code, op.type)
            {
                exchange(ref op.a, ref op.b)
            }

            var pooled = NoValue
            switch op.shape
            {
            case .Binary, .Compare:
                pooled = op.b

            case .Blend:
                pooled = op.a

            case .Store:
                pooled = op.from != op.type ? op.b : NoValue

            case .Widen:
                pooled = op.isInterleaved ? op.b : NoValue

            case .MulAdd:
                for operand in [op.c, op.b, op.a] where pooled == NoValue and ops[operand].isPooled
                {
                    pooled = operand
                }

            default:
                break
            }

            var isMet: bool
            for operand in operandsOf(op) where operand != NoValue
            {
                if operand != pooled or isMet
                {
                    ops[operand].isPooled = false
                }

                isMet = isMet or operand == pooled
            }
        }
    }

    // Gives a register to each of the results of each operation, with as little as possible in memory. Returns false when
    // there are not enough.
    mtd assign(copies: u32, clobbers: *u32)->bool
    {
        .homes = 0
        for level in [PoolLevel.None, .Constants, .Invariants]
        {
            .poolConstants(level)
            if .assignPooled(copies, clobbers)
            {
                if level == .Invariants
                {
                    .bringBack(copies, clobbers)
                }

                return true
            }
        }

        return false
    }

    // Gives back registers to the values computed before the loop, as long as there are some left.
    mtd bringBack(copies: u32, clobbers: *u32)
    {
        let ops = .body().vectorOps.storage()
        for i in .firstOp until cast(u32, .body().vectorOps.count) where ops[i].shape == .Broadcast and ops[i].isPooled
        {
            ops[i].isPooled = false
            if not .assignPooled(copies, clobbers)
            {
                ops[i].isPooled = true
                ops[i].imm      = .homes
                .homes          += 1
            }
        }

        discard .assignPooled(copies, clobbers)
    }

    // Gives registers to what `poolConstants` left out of memory.
    mtd assignPooled(copies: u32, clobbers: *u32)->bool
    {
        let ops   = .body().vectorOps.storage()
        let count = cast(u32, .body().vectorOps.count)
        for i in .firstOp until count
        {
            ops[i].last = i
            if ops[i].registers(copies) > MaxVectors
            {
                return false
            }

            for operand in operandsOf(ref ops[i]) where operand != NoValue
            {
                ops[operand].last = i
            }
        }

        // What lives through the loop comes first.
        var free = 0xFFFF_u32
        var used = 0_u32
        for i in .firstOp until count
        {
            let op = ref ops[i]
            if not op.shape.isShared() and op.shape != .Accumulator and op.shape != .Index
            {
                continue
            }

            // Merging the partial results takes two registers.
            op.last = NoValue
            for c in Math.max(op.registers(copies), op.shape == .Accumulator ? 2_u32 : 0)
            {
                if not .take(op, c, ref free, ref used)
                {
                    return false
                }
            }
        }

        // The end of a search takes other ones, and the loop uses them too.
        if .searches.count
        {
            var spare = free
            for ref reg in .spares
            {
                if not spare
                {
                    return false
                }

                deref reg = FirstXmm + cast(u8, Math.trailingZeros(spare))
                spare     &= spare - 1
                used      |= 1_u32 << (deref reg - FirstXmm)
            }
        }

        for i in .firstOp until count
        {
            let op = ref ops[i]
            if op.shape == .Store and (op.from != op.type or op.imm)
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

            let registers = op.registers(copies)
            switch op.shape
            {
            case .Constant, .Broadcast, .Accumulator, .Index:
                break

            case .Store, .Accumulate, .Keep:
                for k in MaxVectors
                {
                    .release(op, i, k, copies, ref free)
                }

            case .Widen:

                // The part written first may not replace what the other one reads.
                let first = op.isInterleaved ? 0_u32 : 1
                for k in registers / 2
                {
                    if not .take(op, k * 2 + first, ref free, ref used)
                    {
                        return false
                    }

                    .release(op, i, k, copies, ref free)
                    if not .take(op, k * 2 + 1 - first, ref free, ref used)
                    {
                        return false
                    }
                }

            case .Narrow:
                for k in registers
                {
                    .release(op, i, k * 2, copies, ref free)
                    .release(op, i, k * 2 + 1, copies, ref free)
                    if not .take(op, k, ref free, ref used)
                    {
                        return false
                    }
                }

            default:
                for k in registers
                {
                    .release(op, i, k, copies, ref free)

                    // A fused operation writes one of its operands: prefer one that nothing needs.
                    var isTaken: bool
                    if op.shape == .MulAdd
                    {
                        for operand in [op.c, op.a, op.b] where not isTaken and ops[operand].last == i
                        {
                            isTaken    = true
                            op.regs[k] = ops[operand].regs[k]
                            free       &= ~(1_u32 << (op.regs[k] - FirstXmm))
                        }
                    }

                    if not isTaken and not .take(op, k, ref free, ref used)
                    {
                        return false
                    }

                    // A result that nothing reads.
                    if op.last == i
                    {
                        free |= 1_u32 << (op.regs[k] - FirstXmm)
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

    // Gives back part `k` of the operands that operation `op`, at `index`, is the last one to read.
    mtd release(op: *const VectorOp, index, k, copies: u32, free: *u32)
    {
        for operand in operandsOf(op) where operand != NoValue
        {
            let from = ref .body().vectorOps[operand]
            if from.last == index and k < from.registers(copies)
            {
                deref free |= 1_u32 << (from.regs[k] - FirstXmm)
            }
        }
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

    // Finds the blocks that go to each block. A loop only has its entry and its last block.
    mtd findSources()
    {
        .sources.resize(.body().blocks.count)
        for block, k in .body().blocks
        {
            let last = ref .body().insts[block.end - 1]
            if last.op == .Jump or last.op == .Branch
            {
                .sources[last.a].add(cast(u32, k))
            }

            if last.op == .Branch
            {
                .sources[last.b].add(cast(u32, k))
            }
        }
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
        if .sources.isEmpty()
        {
            .findSources()
        }

        let sources = .sources[.block]
        if sources.isMany
        {
            return Known{value: value}
        }

        var from = sources.first == .latch ? sources.second : sources.first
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

        for total in .totals where total.kind == .Position
        {
            .need(total.linear)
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
        let width = (VectorBytes >> .laneSize) * copies / .fields
        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let op = .body().vectorOps[i]
            if op.shape == .Index
            {
                .body().vectorOps[op.b].imm = repeatLane(op.type, width)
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
        if .isRanged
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

        // A last step works on one copy, or on half of the only one.
        let hasRest = copies == 2 ? .fields == 1 : copies == 1 and .canHalve()
        let rest    = hasRest ? width / 2 : width
        let few     = .searches.isEmpty() ? rest : rest * SearchSteps
        let least   = constant(.I64, few - (.needsScalar ? 0 : 1))
        if not .require(.LtU, .I64, least, count)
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

        for guard in .guards
        {
            let from  = .extend(.startOf(guard.source), guard.isSigned)
            let step  = constant(.I64, cast #bit(u64, guard.step))
            let moves = guard.step < 0 ? .binary(.Sub, .I64, count, constant(.I64, 1)) : count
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

        .writeSteps(copies, clobbers, width, rounds, all, canRepeat ? count : all, rest)
        if not canRepeat
        {
            .writeEnd(count, all)
        }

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
                switch .relationOf(ref .accesses[i], ref .accesses[k], width, rounds)
                {
                case .Apart:   break
                case .Mixed:   return false
                case .Unknown: checks += 1
                }
            }
        }

        if checks > MaxChecks
        {
            return .checkGroups(width, rounds, MaxChecks)
        }

        for k in .accesses.count
        {
            for i in k
            {
                let a = .accesses[i]
                let b = .accesses[k]
                if .relationOf(ref a, ref b, width, rounds) != .Unknown
                {
                    continue
                }

                if .groups[a.group].step == .groups[b.group].step and .isOrdered(ref a, ref b)
                {
                    let bytes    = cast(u64, width * .groups[a.group].step)
                    let distance = .distanceTo(b, a)
                    let shifted  = .binary(.Add, .I64, distance, constant(.I64, Swag.U64.Max))
                    if not .require(.LeU, .I64, constant(.I64, bytes - 1), shifted)
                    {
                        return false
                    }
                }
                else if not .requireApart(.spanOf(a, a, rounds), .spanOf(b, b, rounds))
                {
                    return false
                }
            }
        }

        return true
    }

    // Does the same with fewer tests: each one compares all that two groups can touch.
    mtd checkGroups(width: u32, rounds: Known, most: u32)->bool
    {
        var checks = 0_u32
        for into in cast(u32, .groups.count)
        {
            for from in cast(u32, .groups.count)
            {
                var isNeeded: bool
                for ref a in .accesses where a.group == from
                {
                    for ref b in .accesses where b.group == into and b.isStore and (not a.isStore or from < into)
                    {
                        isNeeded = isNeeded or
                                   .relationOf(a, b, width, rounds) == .Unknown or
                                   .relationOf(b, a, width, rounds) == .Unknown
                    }
                }

                if not isNeeded
                {
                    continue
                }

                checks += 1
                if checks > most or
                   from == into or
                   not .requireApart(.groupSpan(from, rounds), .groupSpan(into, rounds))
                {
                    return false
                }
            }
        }

        return true
    }

    // Tells whether two accesses of `rounds` iterations can keep the order that vectors of `width` lanes give them, where
    // `a` comes before `b`.
    mtd relationOf(a, b: *const Access, width: u32, rounds: Known)->AccessRelation
    {
        if not a.isStore and not b.isStore or .areApart(a.group, b.group)
        {
            return .Apart
        }

        // Operation `a` runs before `b`, over all the lanes: `b` must not be where an earlier lane was to write or read
        // before `a`.
        let from    = .groups[a.group].start
        let into    = .groups[b.group].start
        let same    = .groups[a.group].step == .groups[b.group].step
        let bytes   = cast(s64, width * .groups[a.group].step)
        let isKnown = from.kind == into.kind and (from.kind == .Data or from.base == into.base)
        let first   = from.disp + a.disp
        let second  = into.disp + b.disp
        if not .isOrdered(a, b)
        {
            // Only elements that no iteration has in common can change order. Two other arrays must then not touch at
            // all.
            let distance = Math.abs(second - first)
            if (.fields > 1 or (same and isKnown)) and
               (not same or not isKnown or distance < .groups[a.group].step)
            {
                return .Mixed
            }
        }

        if same and isKnown
        {
            let distance = (second - first) * .way
            return distance > 0 and distance < bytes ? .Mixed : .Apart
        }

        if isKnown and rounds.kind == .Constant
        {
            let sizeA  = .sizeOf(a)
            let sizeB  = .sizeOf(b)
            let spanA  = (cast #bit(s64, rounds.bits) - 1) * .groups[a.group].step
            let spanB  = (cast #bit(s64, rounds.bits) - 1) * .groups[b.group].step
            let startA = .way < 0 ? first - spanA : first
            let startB = .way < 0 ? second - spanB : second
            return startB < startA + spanA + sizeA and startA < startB + spanB + sizeB ? .Mixed : .Apart
        }

        return .Unknown
    }

    // Returns whether two groups are in different variables. A caller cannot know the address of one of this function.
    mtd areApart(a, b: u32)->bool
    {
        let from = .groups[a].start
        let into = .groups[b].start
        if from.kind != .Value and into.kind != .Value
        {
            return from.kind != into.kind or (from.kind == .Slot and from.base != into.base)
        }

        return (from.kind == .Slot and .isArgument(b)) or (into.kind == .Slot and .isArgument(a))
    }

    // Returns whether the addresses of `group` come from the caller.
    mtd isArgument(group: u32)->bool
    {
        let address = ref .groups[group].address
        return address.kind == .Value and
               .body().values[address.base].isParam and
               .body().values[address.base].defs == 1
    }

    // Returns the bytes between two elements of an access, or those of its only one.
    mtd sizeOf(access: *const Access)->s64
    {
        let step = .groups[access.group].step
        return step ? cast(s64, step) : 1_s64 << sizeLog2(.body().vectorOps[access.op].from)
    }

    // Returns whether, in one iteration, `a` handles each field before `b` does it and the next ones.
    mtd isOrdered(a, b: *const Access)->bool
    {
        if b.isStore and a.before != NoValue and a.before == b.at[0]
        {
            return true
        }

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

    // Returns how far `access` is after `other`, in the direction of the loop, when their elements have one size.
    mtd distanceTo(access, other: Access)->Known
    {
        let place = .addressValue(access)
        let from  = .addressValue(other)
        return .way < 0 ? .binary(.Sub, .I64, from, place) : .binary(.Sub, .I64, place, from)
    }

    // Returns what `rounds` iterations touch from access `low` to access `high`, of the same group.
    mtd spanOf(low, high: Access, rounds: Known)->Span
    {
        let step = .groups[low.group].step
        let size = constant(.I64, cast(u64, .sizeOf(ref high)))
        let from = .addressValue(low)
        if step == 0
        {
            return Span{from, .binary(.Add, .I64, .addressValue(high), size)}
        }

        let moves = .binary(.Mul, .I64, rounds, constant(.I64, step))
        let last  = .addressValue(high)
        return .way > 0 ? Span{from, .binary(.Add, .I64, last, moves)}
               : Span{.binary(.Sub, .I64, .binary(.Add, .I64, from, size), moves), .binary(.Add, .I64, last, size)}
    }

    // Returns what all the accesses of `group` touch.
    mtd groupSpan(group: u32, rounds: Known)->Span
    {
        var low, high = NoValue
        for ref access, i in .accesses where access.group == group
        {
            if low == NoValue or access.disp < .accesses[low].disp
            {
                low = cast(u32, i)
            }

            if high == NoValue or access.disp + .sizeOf(access) > .accesses[high].disp + .sizeOf(ref .accesses[high])
            {
                high = cast(u32, i)
            }
        }

        return .spanOf(.accesses[low], .accesses[high], rounds)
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

    // Tells whether a last step on the `rest` last iterations gives the same result when some of them
    // were done before, and finds the accesses that must be compared for that.
    //
    // What an iteration loads must not be what this step, or an iteration of these, has stored.
    mtd canRepeat(rest: u32)->bool
    {
        const MaxOverlaps = 2

        if .fields != 1 or
           .needsScalar or
           not .hasStore or
           not .totals.isEmpty() or
           not .searches.isEmpty()
        {
            return false
        }

        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let shape = .body().vectorOps[i].shape
            if shape == .Accumulate or shape == .Index
            {
                return false
            }
        }

        .overlaps.clear()
        for ref store, k in .accesses where store.isStore
        {
            for ref load, i in .accesses where not load.isStore
            {
                let from = .groups[load.group].start
                let into = .groups[store.group].start
                let step = .groups[store.group].step
                if step != .groups[load.group].step or
                   (from.kind != .Value and
                    into.kind != .Value and
                    (from.kind != into.kind or (from.kind == .Slot and from.base != into.base)))
                {
                    // They never touch.
                    continue
                }

                if from.kind == into.kind and (from.kind == .Data or from.base == into.base)
                {
                    let distance = (into.disp + store.disp - from.disp - load.disp) * .way
                    if distance <= 0 and distance > -cast(s64, rest * step)
                    {
                        return false
                    }

                    continue
                }

                .overlaps.add(Overlap{cast(u32, i), cast(u32, k)})
            }
        }

        return .overlaps.count <= MaxOverlaps
    }

    // Writes the loop over the `rounds` first iterations, and the last step up to iteration `all`.
    //
    // When `count` is another number, writes the end too, with one more step for the last iterations.
    mtd writeSteps(copies, clobbers, width: u32, rounds, all, count: Known, rest: u32)
    {
        // A single step needs no counter.
        let isOnce  = rounds.kind == .Constant and rounds.bits == width
        let isAlone = isOnce and count.kind == .Constant and count.bits == width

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

        // An address cannot multiply its index by three.
        var triple = NoValue
        for access in .accesses where not isAlone and triple == NoValue and .groups[access.group].step / .fields == 3
        {
            triple = .body().addTemporary(.I64)
            .emit(Inst{op: .Const, type: .I64, dst: triple, a: NoValue, b: NoValue, c: NoValue})
        }

        .addPart(.Setup, NoValue, setup)

        let step = .body().arguments.count
        if not isAlone
        {
            .body().arguments.add(index)
        }

        if triple != NoValue
        {
            .body().arguments.add(triple)
        }

        for ref access in .accesses
        {
            let group    = ref .groups[access.group]
            var place    = group.start
            let isTriple = group.step / .fields == 3
            place.disp += access.disp - (.way < 0 ? cast(s64, (width - 1) * group.step) : 0)
            if group.step and not isAlone
            {
                place.index = isTriple ? triple : index
                place.scale = isTriple ? 0_u8 : cast(u8, Math.trailingZeros(group.step / .fields))
            }

            let op = ref .body().vectorOps[access.op]
            op.address = .body().addAddress(place)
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
        if isTested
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
            let load  = .accesses[overlap.load]
            let bytes = cast(u64, rest * .groups[load.group].step)
            let next  = cast(u32, .blocks.count + 1) | IsNew
            .beginBlock(.depth - 1)
            let distance = .distanceTo(.accesses[overlap.store], load)
            let shifted  = .binary(.Add, .I64, distance, constant(.I64, bytes - 1))
            discard .compare(.LtU, .I64, shifted, .valueOrConstant(constant(.I64, bytes)), ref isTrue)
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
        var sides, positions: Array!{u32}
        for .searches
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

    // Merges the partial results of accumulator `op` in `value`.
    mtd writeTotal(value, op: u32)
    {
        .body().values[value].defs += 1
        .addPart(.Total, value, .body().arguments.count, op)
        .lastInst().a -= 1
    }

    // Gives `total` what it held in iteration `at`, which a search chose.
    mtd writePosition(total: *const Accumulated, at: u32)
    {
        // A negative number tells that no element was better than the first best one.
        let type    = .body().values[total.value].type
        let isFound = .compute(.Ne, .I8, at, NoValue, Swag.U64.Max)
        .lastInst().type = .I32

        var chosen = .startOf(total.linear)
        let step   = .facts[total.linear].step
        if .facts[total.linear].kind == .Linear
        {
            let count = type == .I64 ? .extend(Known{value: at}, false) : Known{value: at}
            chosen = .binary(.Add, type, chosen, .binary(.Mul, type, count, constant(type, cast #bit(u64, step))))
        }

        .body().values[total.value].defs += 1
        .emit(Inst{
            op: .Select,
            type: type,
            dst: total.value,
            a: .valueOf(chosen, type),
            b: total.value,
            c: isFound.value})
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

        .insts.resize(.blocks[index].first)
        .blocks.resize(index)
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
