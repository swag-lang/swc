#global internal
#global namespace X64

using Core

// States facts about an IR operation that hold for all its uses.
#[Swag.EnumFlags]
enum OpTrait: u8
{
    Zero        = 0x00
    Commutes    = 0x01     // The operands can be exchanged
    Pure        = 0x02     // Computing it has no effect other than its result
    Compare     = 0x04     // Gives a truth value, of operands of its type
    Float       = 0x08     // Works on floats
    TwoOperands = 0x10     // Reads the values `a` and `b`
    Writes      = 0x20     // May write memory
    Address     = 0x40     // Its result is the same wherever it is computed again
}

private func traitsOf(op: IrOp)->OpTrait
{
    switch op
    {
    case .Add, .Mul, .MulHigh, .And, .Or, .Xor: return .Commutes | .Pure | .TwoOperands
    case .Sub, .Shl, .ShrS, .ShrU:              return .Pure | .TwoOperands
    case .DivS, .DivU, .RemS, .RemU:            return .TwoOperands
    case .AddF, .MulF:                          return .Commutes | .Pure | .TwoOperands | .Float
    case .SubF, .DivF:                          return .Pure | .TwoOperands | .Float
    case .Eq, .Ne, .LtS, .LeS, .LtU, .LeU:      return .Pure | .TwoOperands | .Compare
    case .EqF, .NeF, .LtF, .LeF:                return .Pure | .TwoOperands | .Compare | .Float
    case .Select:                               return .Pure | .TwoOperands
    case .Const, .SlotAddress, .GlobalAddress:  return .Pure | .Address
    case .FuncAddress, .HostAddress:            return .Pure | .Address
    case .Store, .MemCopy, .MemZero:            return .Writes
    case .Call, .CallHost, .CallIndirect:       return .Writes
    case .Prefetch, .Breakpoint, .AtomicLoad:   return .Writes
    case .AtomicStore, .AtomicAdd, .AtomicAnd:  return .Writes | .TwoOperands
    case .AtomicOr, .AtomicXor:                 return .Writes | .TwoOperands
    case .AtomicExchange, .AtomicCompare:       return .Writes | .TwoOperands
    case .Vector:                               return .Writes | .TwoOperands
    case .MemEqual, .LoadThread:                return .Zero
    case .Nop, .Jump, .Branch, .Return, .Trap:  return .Zero
    default:                                    return .Pure
    }
}

private const Traits: [256] OpTrait = #run {
    var table: [256] OpTrait
    for op in IrOp
    {
        table[cast(u8, op)] = traitsOf(op)
    }

    return table
}

func traits(op: IrOp)->OpTrait
    where never writes => Traits[cast(u8, op)]

// Tells whether a value of type `type` lives in a vector register.
func isInXmm(type: IrType)->bool => type >= .F32

// Returns the base-two logarithm of the size of `type`.
func sizeLog2(type: IrType)->u8
    where never writes
{
    switch type
    {
    case .I8:        return 0
    case .I16:       return 1
    case .I32, .F32: return 2
    case .V128:      return 4
    case .V256:      return 5
    default:         return 3
    }
}

// Returns `bits` read as a signed integer of type `type`.
func signExtend(type: IrType, bits: u64)->s64
{
    let unused = cast(u32, 64 - (8_u32 << sizeLog2(type)))
    return cast #bit(s64, bits << unused) >> unused
}

// Returns `bits` without what does not fit `type`.
func zeroExtend(type: IrType, bits: u64)->u64
{
    let unused = cast(u32, 64 - (8_u32 << sizeLog2(type)))
    return (bits << unused) >> unused
}

// States how an instruction departs from the IR operation it comes from.
#[Swag.EnumFlags]
enum InstFlags: u8
{
    Zero    = 0x00
    ImmB    = 0x01     // The second operand is `imm`
    MemA    = 0x02     // The first operand is read at address `c`
    MemB    = 0x04     // The second operand is read at address `c`
    Fused   = 0x08     // Computed where it is used; on `Branch` and `Select`, `c` is the comparison
    Invert  = 0x10     // `Branch` and `Select`: the condition is the opposite
    Swapped = 0x20     // A comparison whose operands were exchanged
    NonZero = 0x40     // A division whose divisor is known not to be zero
    Vector  = 0x80     // A `Nop` that stands for part `form` of vector loop `a`
}

// Tells what an instruction does when no IR operation says it.
enum InstForm: u8
{
    None            // What its operation says
    Setup           // Part of a vector loop: fills the registers that keep a value through the loop
    Step            // Part of a vector loop: runs the operations once
    Total           // Part of a vector loop: reduces accumulator `position` to a scalar
    Found           // Part of a vector loop: takes the iteration of the element that the total just before found
    Leave           // Part of a vector loop: forgets the high half of the vector registers
    Pack            // Does the work of several stores on vectors, with the operations of [[PackOp]]
    MulAdd          // `a * c + b`, with `-a` for flag `Invert` and `-b` for flag `Swapped`, rounded once; with flag `MemB`, `c` is an address
    Mask            // `Eq` and `Ne`: compares `a & b` with zero
    Bit             // `Eq` and `Ne`: compares with zero bit `b` of `a`
    Carry           // `Eq` and `Ne`: compares with zero the last bit that the shift before threw away
    SameFlags       // `Branch` and `Select`: the flags still tell the condition the previous one tested
    Rotate          // `Shl` and `ShrU`: the bits that go out come back on the other side
    AndNot          // `And`: `~a & b`
    FlipSign        // `NegF`: `a`, with the other sign when the highest bit of integer `b` is set
    FloatAbs        // `BitCast`: the floating-point value `a` without its sign
    Count           // `Select`: `b`, plus one when the condition `c` holds
    LowHalf         // `And`: the low 32 bits of `a`
    LowBits         // `And`: the low bits of `a`, as many as the low bits of `b` tell
    LowestBit       // `And`: the lowest bit of `a` that is set, alone
    NoLowestBit     // `And`: `a` without the lowest bit that is set
    Field           // `And`: one or two bytes of `a`, from bit `imm >> 16` on, with `imm` as their mask
    Last            // `Call`: the function ends by a jump to this one; `Return`: the call before did it
    Packed          // `Packed`: `a`, `b` and `c` are vector values, or `NoValue` when it does not read them
    Scaled          // `Add`: `a + (b << imm)`
    SwapBytes       // `Load` and `Store`: the first byte is the highest one
    RoundShift      // Signed right shift that rounds toward zero
    BoundedDiv      // The divisor cannot be minus one
    ShortDiv        // Both operands fit an unsigned 32-bit integer
    CheckedDiv      // Trap at position `imm` if signed division overflows
    Checked         // `Add`, `Sub` and `Mul`: a test after it reads its flags
    Overflow        // `Eq` and `Ne`: compares with zero what a signed `Checked` operation lost; `Carry` does it for an unsigned one
    Update          // `Store`: does operation `width`, an [[Compiler.IrOp]], between the integer there and `b`
    Table           // `Jump`: goes where table `b` tells for integer `c`, or to `a` when it is not there
}

// Holds one instruction being compiled.
//
// It is an [[Compiler.IrInst]] whose operands were resolved:
//
// - `Load`, `AtomicLoad`, `Store`, `MemZero`, `Prefetch` and `SlotAddress` work on address `c`, and `MemCopy` reads from
//   address `a`. `Store` keeps `imm` for its value.
// - `MemEqual` compares `c` bytes, or `imm` of them with `ImmB`. An inline vector comparison reads
//   addresses `a` and `c` directly.
// - `AtomicCompare` expects `c`. The other ones that change memory have no `dst` when nothing reads it.
// - `Vector` reads address `c` too, and `imm` tells what it does.
// - `Branch` and `Select` test `c`, a value or a fused comparison.
// - A part of a vector loop reads `imm` values from argument `b`, like a call.
struct Inst
{
    op:       IrOp
    type:     IrType
    flags:    InstFlags
    form:     InstForm
    width:    u8     // Low bits of the dividend that can be set, for a division, or zero; operation of form `Update`
    dst:      u32
    a:        u32
    b:        u32
    c:        u32
    position: u32
    imm:      u64
}

impl Inst
{
    // Tells whether the instruction is computed where it is used, and does nothing where it stands.
    #[Swag.Inline]
    mtd const isFused()->bool => (.flags & .Fused) and .op != .Branch and .op != .Select
}

// Names what an [[Address]] starts from.
enum AddressBase: u8
{
    Value     // The value `base`
    Slot      // The stack slot `base`
    Data      // The module data
}

// Describes a place in memory: `base + index << scale + disp`.
struct Address
{
    kind:   AddressBase
    scale:  u8
    base:   u32
    index:  u32 = NoValue
    object: u32     // In the module data, the variable that it starts from plus one, or zero
    disp:   s64
}

impl Address
{
    // Tells whether both only differ by their offset.
    mtd const isNear(other: *const Address)->bool
    {
        return .kind == other.kind and
               .base == other.base and
               .index == other.index and
               .scale == other.scale
    }

    // Tells whether both are the same one.
    mtd const isSame(other: *const Address)->bool => .isNear(other) and .disp == other.disp
}

// Holds one block, in the order of the machine code.
struct Block
{
    first:        u32
    end:          u32
    depth:        u32     // Number of loops around it
    predecessors: u32
    from:         u32      // One of its predecessors, until some of the blocks change
    isLoop:       bool     // A loop without another inside starts there
    isAligned:    bool     // That loop calls nothing, and its place counts
    isShort:      bool     // That loop has few instructions, and starts on a multiple of 32 or 64 bytes instead of 16
    hasFewTurns:  bool     // At most one jump back, so no padding on entry
    hasFewTerms:  bool     // A short scalar product needs at most 32-byte alignment
    loopEnd:      u32      // Block that ends that loop
}

// Holds what is known of one value. Positions count instructions from one; zero is the entry.
struct ValueInfo
{
    type:       IrType
    isParam:    bool
    isKept:     bool     // An address or a constant to hold in a register rather than compute again
    remat:      bool     // Holds no register: it is computed again where it is used
    givesFlags: bool     // A test reads the flags of the comparison that writes it
    dirty:      bool     // The register may hold rubbish above the type
    defs:       u32      // Number of instructions that write it, plus one for a parameter
    uses:       u32      // Number of operands that read it
    lastDef:    u32
    lastRef:    u32
    depth:      u32     // Number of loops around its last definition
}

// Collects the values an instruction reads.
struct UseList
{
    items: [8] u32
    count: u32
}

impl UseList
{
    #[Swag.Inline]
    mtd add(value: u32)
    {
        if value != NoValue
        {
            .items[.count] = value
            .count         += 1
        }
    }
}

// Holds the instructions of one function, ready for register allocation.
//
// Building it lays the blocks out, forwards copies, folds constants, addresses, loads and
// comparisons into the instructions that use them, and drops what is left unused.
struct Body
{
    insts:     Array!{Inst}
    blocks:    Array!{Block}
    addresses: Array!{Address}
    arguments: Array!{u32}
    values:    Array!{ValueInfo}

    vectorOps:   Array!{VectorOp}
    vectorLoops: Array!{VectorLoop}     // The packs too, whose operations are in `packOps`
    packOps:     Array!{PackOp}

    tables:       Array!{JumpTable}
    tableEntries: Array!{u32}     // Blocks that the tables lead to

    isFixed:    bool             // An instruction can add an index to an address in the module data
    hasVectors: bool             // Some values are vectors
    hasWide:    bool             // Some of them have 32 bytes
    held:       u32              // Registers that a parameter arrives in, and that no code of the function writes
    wideBlocks: Array!{bool}     // The blocks where the high half of a vector register can be in use, if any

    private
    {
        vectorizer: Vectorizer
        unroller:   Unroller
        packer:     Packer
        joiner:     StoreJoiner
        switcher:   Switcher
        splitter:   TestSplitter
        combiner:   Combiner
        zeroJoiner: ZeroJoiner
        rootPairer: RootPairer
        overflows:  OverflowFlags
        latches:    LatchCopier
        products:   ProductScaler
        stepper:    IndexStepper
        updater:    StoreUpdater
        widths:     ValueWidths
        module:     maybe *const IrModule
        order:      Array!{u32}     // IR block at each position of the layout
        placed:     Array!{u32}     // Position of each IR block in the layout, plus one
        pending:    Array!{u32}
        blockAt:    Array!{u32}
        current:    u32             // Block being optimized
        first:      u32             // First instruction of the block being optimized
        depth:      u32             // Number of loops around it
        tests:      Array!{u32}     // Tests of truth values, for [[repeatCompares]]
        shifts:     Array!{u32}     // For [[scaleIndexes]], the uses of each shift that no address does, plus one
        dataBase:   u32             // Value that the last address in the module data comes from
        lastWrite:  u32             // Position of the last instruction that may write memory
        function:   u32             // Index of the function
        sum:        u32             // What the calls turned into loops add to the result, if any
        isLoop:     bool            // Some calls of the function to itself are jumps to its start
    }
}

impl Body
{
    // Replaces the content with the code of `function`.
    mtd build(module: *const IrModule, index: u32)
        where .module keeps module
    {
        let function = ref module.functions[index]
        .function = index
        .module   = module
        .insts.clear()
        .blocks.clear()
        .addresses.clear()
        .arguments.clear()
        .values.clear()
        .vectorOps.clear()
        .vectorLoops.clear()
        .packOps.clear()
        .tables.clear()
        .tableEntries.clear()
        .lastWrite  = 0
        .hasVectors = false
        .hasWide    = false

        .arguments.add(function.arguments.toSlice())
        .values.resize(function.values.count)
        for i in function.values.count
        {
            .hasVectors = .hasVectors or function.values[i] >= .V128
            .hasWide    = .hasWide or function.values[i] == .V256
            with .values[i]
            {
                .type = function.values[i]
                if i < function.paramCount
                {
                    .isParam = true
                    .defs    = 1
                }
            }
        }

        .findTailCalls(function)
        .layOut(function)
        .copyCode(function)
        .findLoops()

        for i in .blocks.count
        {
            .optimizeBlock(cast(u32, i))
        }

        .packer.setTarget(me, function.hasNewResult)
        .joiner.run(me, ref .packer, isLast: false)
        .combiner.run(me, isEarly: true)
        .vectorizer.run(me)
        .rootPairer.run(me, ref .packer)
        .packer.run()
        .joiner.run(me, ref .packer, isLast: true)
        for block in .blocks
        {
            for at in block.first until block.end where .insts[at].op == .ShrS
            {
                .roundShift(at, block.first)
            }
        }

        .unroller.run(me)
        .switcher.run(me)
        .splitter.run(me)
        .combiner.run(me)
        .zeroJoiner.run(me)
        .stepper.run(me)
        .updater.run(me)
        .loadBases()
        .scaleIndexes()
        .overflows.run(me)
        .latches.run(me)
        .findInnerLoops()
        .markRecomputed()
        .removeUnused()
        .products.run(me)
        .shareFlags()
        .repeatCompares()
        .findDirty()
        .widths.run(me)
        if .hasWide
        {
            .findWideBlocks()
        }
    }

    // Adds the values `inst` reads to `uses`, except the arguments of a call.
    mtd const collectUses(inst: *const Inst, uses: *UseList)
    {
        let isMemory = inst.flags & (.MemA | .MemB)
        switch inst.op
        {
        case .Nop, .Const, .GlobalAddress, .FuncAddress,
             .HostAddress, .Trap, .Breakpoint, .Call, .CallHost:
            return

        case .Jump:
            if inst.form == .Table
            {
                uses.add(inst.c)
            }

        case .Load, .AtomicLoad, .SlotAddress, .MemZero, .Prefetch:
            .addressUses(inst.c, uses)

        case .Store:
            .addressUses(inst.c, uses)
            if not (inst.flags & .ImmB)
            {
                uses.add(inst.b)
            }

        case .MemEqual:
            if usesTwoAddresses(inst)
            {
                .addressUses(inst.a, uses)
                .addressUses(inst.c, uses)
                return
            }

            uses.add(inst.a)
            uses.add(inst.b)
            if not (inst.flags & .ImmB)
            {
                uses.add(inst.c)
            }

        case .AtomicCompare, .Vector:
            uses.add(inst.a)
            uses.add(inst.b)
            uses.add(inst.c)

        case .MemCopy:
            .addressUses(inst.a, uses)
            .addressUses(inst.c, uses)

        case .Branch, .Select:
            if inst.op == .Select
            {
                uses.add(inst.a)
                uses.add(inst.b)
            }

            if inst.flags & .Fused
            {
                .collectUses(ref .insts[inst.c], uses)
            }
            else
            {
                uses.add(inst.c)
            }

        default:
            if inst.form != .None
            {
                uses.add(inst.a)
                uses.add(inst.b)
                if isMemory
                {
                    .addressUses(inst.c, uses)
                }
                else
                {
                    uses.add(inst.c)
                }

                return
            }

            if not (inst.flags & .MemA)
            {
                uses.add(inst.a)
            }

            if (traits(inst.op) & .TwoOperands) and not (inst.flags & (.ImmB | .MemB))
            {
                uses.add(inst.b)
            }

            if isMemory
            {
                .addressUses(inst.c, uses)
            }
        }
    }

    // Returns the instruction that computes `value`, which has only one.
    mtd const definition(value: u32)->*const Inst => ref .insts[.values[value].lastDef - 1]

    // Returns the position of `inst`, the only one that computes its value.
    #[Swag.Inline]
    mtd const indexOf(inst: *const Inst)->u32 => .values[inst.dst].lastDef - 1

    // Returns the instruction that computes `value` for its only use, when it is at `first` or after it, before `at` and at
    // most `reach` instructions from there.
    mtd innerDef(value, first, at, reach: u32)->maybe *Inst
    {
        if value == NoValue
        {
            return null
        }

        let info = ref .values[value]
        if info.uses != 1 or
           info.defs != 1 or
           info.lastDef <= first or
           info.lastDef > at or
           at - info.lastDef > reach
        {
            return null
        }

        let def = ref .insts[info.lastDef - 1]
        return def.dst == value ? def : null
    }

    // Copies to `insts` the instructions from `first` until `end`, and keeps in `moved` their new positions plus one.
    mtd copyInsts(insts: *Array!{Inst}, moved: *Array!{u32}, first, end: u32)
        where ends insts
    {
        for i in first until end
        {
            var inst = .insts[i]
            moved[i] = cast(u32, insts.count) + 1
            if (inst.op == .Branch or inst.op == .Select) and (inst.flags & .Fused)
            {
                inst.c = moved[inst.c] - 1
            }

            insts.add(inst)
        }
    }

    // Changes the definition of each value for its new position plus one, that `moved` gives.
    mtd moveDefs(moved: *const Array!{u32})
    {
        for ref info in .values where info.lastDef != 0
        {
            // A value that nothing computes any more can still name an instruction that is gone.
            info.lastDef = info.lastDef <= moved.count ? moved[info.lastDef - 1] : 0
        }
    }

    // Exchanges the code for the one that a pass wrote. `newIndex` gives the new number of each block, and `moved` the new positions.
    mtd replaceCode(insts: *Array!{Inst}, blocks: *Array!{Block}, moved: *const Array!{u32}, newIndex: [..] const u32)
    {
        for ref block in .tableEntries
        {
            deref block = newIndex[deref block]
        }

        .moveDefs(moved)
        swap(ref .insts, insts)
        swap(ref .blocks, blocks)
    }

    private mtd const addressUses(index: u32, uses: *UseList)
    {
        let address = ref .addresses[index]
        if address.kind == .Value
        {
            uses.add(address.base)
        }

        uses.add(address.index)
    }
}

// Layout.
private impl Body
{
    // Returns the block control reaches when it jumps to `block`, skipping the ones that only jump.
    mtd const resolveJump(function: *const IrFunction, block: u32)->u32
    {
        var target = block
        for _ in 8
        {
            let info = function.blocks[target]
            let inst = ref function.code[info.first]
            if info.count != 1 or inst.op != .Jump
            {
                break
            }

            target = inst.a
        }

        return target
    }

    mtd visitBlock(block: u32)
    {
        if not .placed[block]
        {
            .placed[block] = 1
            .pending.add(block)
        }
    }

    // Orders the reachable blocks as the source has them, the ones that end by a trap last.
    mtd layOut(function: *const IrFunction)
    {
        let blocks = ref function.blocks
        .placed.clear()
        .placed.resize(blocks.count)
        .pending.clear()
        .visitBlock(0)
        while .pending.count
        {
            let block = blocks[.pending.popBack()]
            let last  = ref function.code[block.first + block.count - 1]
            switch last.op
            {
            case .Jump:
                .visitBlock(.resolveJump(function, last.a))

            case .Branch:
                .visitBlock(.resolveJump(function, last.a))
                .visitBlock(.resolveJump(function, last.b))

            default:
                break
            }
        }

        .blockAt.clear()
        .blockAt.resize(function.code.count)
        for i in blocks.count
        {
            if .placed[i]
            {
                .blockAt[blocks[i].first] = cast(u32, i) + 1
            }
        }

        .order.clear()
        .order.add(0)
        .blockAt[blocks[0].first] = 0
        for cold in 2
        {
            for i in .blockAt.count where .blockAt[i] != 0
            {
                let index  = .blockAt[i] - 1
                let block  = blocks[index]
                let isCold = function.code[block.first + block.count - 1].op == .Trap
                if isCold == (cold == 1)
                {
                    .order.add(index)
                }
            }
        }

        // A function that loops to its start needs a block that runs once, before it.
        let offset = .isLoop ? 2_u32 : 1
        for i in .order.count
        {
            .placed[.order[i]] = cast(u32, i) + offset
        }
    }

    // Finds the calls of `function` to itself that only their result separates from its end.
    //
    // `return f(...)` becomes a jump to the start, and so does `return x + f(...)`, which first
    // adds `x` to a sum that every other end of the function returns.
    mtd findTailCalls(function: *const IrFunction)
    {
        .isLoop = false
        .sum    = NoValue
        if not function.slots.isEmpty()
        {
            return
        }

        for ref block in function.blocks
        {
            switch .tailCallSize(function, block)
            {
            case 0: continue
            case 3: .sum = 0
            }

            .isLoop = true
        }

        if .sum != NoValue
        {
            .values.add(ValueInfo{type: function.returnType})
            .sum = cast(u32, .values.count - 1)
        }
    }

    // Returns the number of instructions a jump to the start replaces at the end of `block`.
    mtd const tailCallSize(function: *const IrFunction, block: *const IrBlock)->u32
    {
        if block.count < 2
        {
            return 0
        }

        let last  = ref function.code[block.first + block.count - 1]
        let inner = ref function.code[block.first + block.count - 2]
        if last.op != .Return
        {
            return 0
        }

        if .isSelfCall(inner)
        {
            return last.type == .Void or last.a == inner.dst ? 2 : 0
        }

        if block.count < 3 or IrType.isFloat(function.returnType)
        {
            return 0
        }

        let call  = ref function.code[block.first + block.count - 3]
        let isSum = inner.op == .Add and inner.dst == last.a and inner.type == function.returnType
        return isSum and .isSelfCall(call) and (inner.a == call.dst) != (inner.b == call.dst) ? 3 : 0
    }

    mtd const isSelfCall(inst: *const IrInst)->bool
    {
        return inst.op == .Call and inst.a == .function
    }

    mtd copyCode(function: *const IrFunction)
    {
        let offset = .isLoop ? 1_u32 : 0
        .blocks.resize(.order.count + offset)
        .insts.reserve(function.code.count)
        if .isLoop
        {
            if .sum != NoValue
            {
                .copyInst(function, IrInst{.Const, function.returnType, .sum, NoValue, NoValue, 0})
            }

            .insts.add(Inst{op: .Jump, dst: NoValue, a: 1})
            .blocks[0].end = cast(u32, .insts.count)
        }

        for i in .order.count
        {
            let source = function.blocks[.order[i]]
            let block  = ref .blocks[i + offset]
            let ending = .lastCallOf(function, source)
            let tail   = .isLoop ? .tailCallSize(function, source) : 0
            block.first = cast(u32, .insts.count)
            for k in source.count - tail
            {
                let inst = ref function.code[source.first + k]
                if ending != 0 and k + 1 == ending
                {
                    .copyInst(function, inst)
                    .copyInst(function, IrInst{.Return, function.returnType, NoValue, inst.dst, NoValue, inst.position})
                    break
                }

                if inst.op == .Return and .sum != NoValue
                {
                    .copySumReturn(function, inst)
                }
                else if inst.op != .Nop
                {
                    .copyInst(function, inst)
                }
            }

            if tail
            {
                .copyTailCall(function, source, tail)
            }

            block.end = cast(u32, .insts.count)
        }
    }

    // Returns the number of instructions of `block` up to a call, when what comes next only returns what it gave, or zero.
    mtd const lastCallOf(function: *const IrFunction, block: IrBlock)->u32
    {
        let last = ref function.code[block.first + block.count - 1]
        if block.count < 2 or last.op != .Jump or .sum != NoValue
        {
            return 0
        }

        // What the call gave can have another name there.
        var count = block.count - 1
        var call  = ref function.code[block.first + block.count - 2]
        var name  = call.dst
        if call.op == .Copy and block.count > 2
        {
            let source = call.a
            count -= 1
            call  = ref function.code[block.first + block.count - 3]
            if call.dst != source
            {
                return 0
            }
        }

        let target = function.blocks[.resolveJump(function, last.a)]
        let end    = ref function.code[target.first]
        if call.op != .Call or
           target.count != 1 or
           end.op != .Return or
           (end.type != .Void and end.a != name)
        {
            return 0
        }

        return count
    }

    // Returns the sum of the calls turned into loops with the value of `inst`.
    mtd copySumReturn(function: *const IrFunction, inst: *const IrInst)
    {
        let total = .addTemporary(inst.type)
        .copyInst(function, IrInst{.Add, inst.type, total, .sum, inst.a, inst.position})
        .copyInst(function, IrInst{.Return, inst.type, NoValue, total, NoValue, inst.position})
    }

    // Starts the function again with the arguments of the call that ends `block`.
    mtd copyTailCall(function: *const IrFunction, block: IrBlock, size: u32)
    {
        let call = ref function.code[block.first + block.count - size]
        if size == 3
        {
            let add   = ref function.code[block.first + block.count - 2]
            let other = add.a == call.dst ? add.b : add.a
            .copyInst(function, IrInst{.Add, add.type, .sum, .sum, other, add.position})
        }

        // An argument can be a parameter that another one replaces: read them all first.
        let first = cast(u32, .values.count)
        for i in function.paramCount
        {
            let type = function.values[i]
            .copyInst(function, IrInst{.Copy, type, .addTemporary(type), function.arguments[call.b + i], NoValue, call.position})
        }

        for i in function.paramCount
        {
            .copyInst(function, IrInst{.Copy, function.values[i], i, first + i, NoValue, call.position})
        }

        .insts.add(Inst{op: .Jump, dst: NoValue, a: 1})
    }

    internal mtd addTemporary(type: IrType)->u32
        where ends .values
    {
        return addIndexed(ref .values, ValueInfo{type: type})
    }

    mtd copyInst(function: *const IrFunction, inst: *const IrInst)
    {
        var copy = Inst{inst.op, inst.type, .Zero, .None, 0, inst.dst, inst.a, inst.b, NoValue, inst.position, inst.imm}
        switch inst.op
        {
        case .Jump:
            copy.dst = NoValue
            copy.a   = .placed[.resolveJump(function, inst.a)] - 1

        case .Branch:
            copy.dst = NoValue
            copy.c   = inst.dst
            copy.a   = .placed[.resolveJump(function, inst.a)] - 1
            copy.b   = .placed[.resolveJump(function, inst.b)] - 1
            .values[copy.c].uses += 1

        case .Return:
            copy.dst = NoValue
            if inst.type == .Void
            {
                copy.a = NoValue
            }
            else
            {
                .values[copy.a].uses += 1
            }

        case .Store, .MemCopy:
            copy.dst = NoValue
            .values[copy.a].uses += 1
            .values[copy.b].uses += 1

        case .MemZero, .Prefetch:
            copy.dst = NoValue
            .values[copy.a].uses += 1

        case .MulAddF:
            copy.op              = .AddF
            copy.form            = .MulAdd
            copy.b               = cast(u32, inst.imm)
            copy.c               = inst.b
            .values[copy.a].uses += 1
            .values[copy.b].uses += 1
            .values[copy.c].uses += 1

        case .DivS, .RemS:
            if inst.detail == PositiveDivisor
            {
                copy.flags |= .NonZero
                copy.form  = .BoundedDiv
            }

            .values[copy.a].uses += 1
            .values[copy.b].uses += 1

        case .DivU, .RemU:
            copy.width = cast(u8, inst.detail)
            .values[copy.a].uses += 1
            .values[copy.b].uses += 1

        case .Select, .MemEqual, .AtomicCompare, .Vector:
            copy.c               = cast(u32, inst.imm)
            copy.imm             = inst.op == .Vector ? inst.detail : inst.imm
            .values[copy.a].uses += 1
            .values[copy.b].uses += 1
            .values[copy.c].uses += 1

        case .Call, .CallHost, .CallIndirect:
            if inst.op == .CallIndirect
            {
                .values[copy.a].uses += 1
            }

            for i in cast(u32, inst.imm)
            {
                .values[.arguments[inst.b + i]].uses += 1
            }

        case .Packed:
            let op = vectorOpOf(inst.detail)
            copy.form = .Packed
            copy.b    = isUnary(op) ? NoValue : inst.b
            copy.c    = readsTarget(op) ? cast(u32, inst.imm) : NoValue
            copy.imm  = inst.detail
            .values[copy.a].uses += 1
            for value in [copy.b, copy.c] where value != NoValue
            {
                .values[value].uses += 1
            }

        case .Trap, .Breakpoint:
            copy.dst = NoValue

        case .Const:

            // A constant holds only the bits of its type.
            copy.imm = inst.type >= .V128 ? inst.imm : zeroExtend(inst.type, inst.imm)

        case .SlotAddress, .GlobalAddress, .FuncAddress, .HostAddress:
            copy.type = .I64

        default:
            .values[copy.a].uses += 1
            if traits(inst.op) & .TwoOperands
            {
                .values[copy.b].uses += 1
            }
        }

        if copy.dst != NoValue
        {
            .values[copy.dst].defs += 1
        }

        deref append(ref .insts) = copy
    }

    // Counts the loops around each block, taking the blocks between a jump back and its target as the loop.
    mtd findLoops()
    {
        for i in .blocks.count
        {
            visitTargets(ref .insts[.blocks[i].end - 1])
            {
                .addEdge(cast(u32, i), deref target)
            }
        }
    }

    mtd findInnerLoops()
    {
        // Its code takes about two fetches of 32 bytes. In a longer one, a fetch less is not worth the padding.
        const ShortLoop = 16_u32

        // A loop that holds another one ends after it and starts before it.
        var latest = 0_u32
        for i in .blocks.count
        {
            let last = ref .insts[.blocks[i].end - 1]
            if last.op != .Jump and last.op != .Branch
            {
                continue
            }

            for target in [last.a, last.op == .Branch ? last.b : last.a]
            {
                if target <= i and target >= latest
                {
                    // A cold check can rejoin a loop just after its first test.
                    // Another alignment there would insert padding in every turn.
                    var rejoins = false
                    if last.op == .Branch and target > latest and target <= .blocks[latest].loopEnd and .blocks[latest].isAligned
                    {
                        let test = .insts[.blocks[target - 1].end - 1]
                        if test.op == .Branch and (test.a == target or test.b == target)
                        {
                            let side  = test.a == target ? test.b : test.a
                            let other = .blocks[last.a == target ? last.b : last.a]
                            rejoins = side > .blocks[latest].loopEnd and side <= i and
                                      other.end > other.first and .insts[other.end - 1].op == .Trap
                        }
                    }

                    .blocks[target].isLoop    = true
                    .blocks[target].isAligned = not rejoins and not .blocks[target].hasFewTurns and not .hasCall(target, cast(u32, i))
                    .blocks[target].isShort   = .countWritten(target, cast(u32, i)) <= ShortLoop
                    .blocks[target].loopEnd   = cast(u32, i)
                    latest = target
                }
            }
        }
    }

    // Returns the number of instructions of blocks `first` to `last` that give code of their own.
    mtd const countWritten(first, last: u32)->u32
    {
        var count = 0_u32
        for i in .blocks[first].first until .blocks[last].end
        {
            let inst = ref .insts[i]
            count += inst.op != .Nop and not (inst.flags & .Fused) ? 1_u32 : 0
        }

        return count
    }

    // Tells whether an instruction from `first` until `last` can write memory.
    internal mtd const hasWrite(first, last: u32)->bool
    {
        for i in first until last
        {
            let inst = ref .insts[i]
            if traits(inst.op) & .Writes or inst.flags & .Vector
            {
                return true
            }
        }

        return false
    }

    // Tells whether blocks `first` to `last` call a function.
    internal mtd const hasCall(first, last: u32)->bool
    {
        for i in .blocks[first].first until .blocks[last].end
        {
            let op = .insts[i].op
            if op == .Call or op == .CallHost or op == .CallIndirect
            {
                return true
            }
        }

        return false
    }

    mtd addEdge(from, target: u32)
    {
        .blocks[target].predecessors += 1
        .blocks[target].from         = from
        if target <= from
        {
            for i in target to from
            {
                .blocks[i].depth += 1
            }
        }
    }
}

// Folding.
private impl Body
{
    // CVTTSS2SI and CVTTSD2SI return the most negative integer for a NaN
    // or an out-of-range input. That sentinel fails the narrowing test
    // for every narrower target. Reuse the low bits on success.
    mtd checkFloatCast(at, index: u32)
    {
        let jump = .insts[at + 4]
        if jump.op != .Branch or jump.b <= index
        {
            return
        }

        let next   = .blocks[jump.b]
        let narrow = ref .insts[next.first]
        if next.predecessors > 2 or
           narrow.op != .FloatToIntS and
           narrow.op != .FloatToIntU or
           narrow.type != .I8 and
           narrow.type != .I16 and
           narrow.type != .I32 or
           not .matchesFloatCast(at, .first, jump.b, narrow)
        {
            return
        }

        // A peeled iteration and the loop latch may guard the same cast.
        // Check both paths before giving their low bits a common destination.
        let result = .insts[at + 1].dst
        if next.predecessors == 2
        {
            let other = .blocks[next.from]
            if next.from <= index or
               other.end - other.first < 5 or
               not .matchesFloatCast(other.end - 5, other.first, jump.b, narrow)
            {
                return
            }

            .lowerFloatCast(other.end - 5, narrow, result)
        }

        .lowerFloatCast(at, narrow, result)
        .values[result].defs = next.predecessors
        .values[result].uses = next.predecessors + 1
        narrow.op            = .Copy
        narrow.a             = result
    }

    mtd matchesFloatCast(at, first, target: u32, narrow: *const Inst)->bool
    {
        let low  = ref .insts[at]
        let high = ref .insts[at + 1]
        let both = ref .insts[at + 2]
        let test = ref .insts[at + 3]
        let jump = ref .insts[at + 4]
        if low.op != .LtF or
           low.type != .F64 or
           high.op != .LtF or
           high.a != low.b or
           both.op != .And or
           both.a != low.dst or
           both.b != high.dst or
           test.op != .Eq or
           test.a != both.dst or
           jump.op != .Branch or
           jump.c != test.dst or
           jump.b != target
        {
            return false
        }

        // The front end widens an f32 to make both limits exact.
        if narrow.a != low.b
        {
            if at == first
            {
                return false
            }

            let wide = .insts[at - 1]
            if wide.op != .FloatToFloat or wide.a != narrow.a or wide.dst != low.b
            {
                return false
            }
        }

        let least = .onlyDef(low.a)
        let most  = .onlyDef(high.b)
        let zero  = .onlyDef(test.b)
        if not least or
           least.op != .Const or
           not most or
           most.op != .Const or
           not zero or
           zero.op != .Const or
           zero.imm != 0
        {
            return false
        }

        let signed = narrow.op == .FloatToIntS
        let bits   = cast(u32, sizeOf(narrow.type)) * 8
        let power  = cast(f64, 1_u64 << (signed ? bits - 1 : bits))
        let lower  = signed ? -power - 1 : -1_f64
        if least.imm != cast #bit (u64, lower) or most.imm != cast #bit (u64, power)
        {
            return false
        }

        for value in [low.dst, high.dst, both.dst]
        {
            if .values[value].defs != 1 or .values[value].uses != 1
            {
                return false
            }
        }

        return true
    }

    mtd lowerFloatCast(at: u32, narrow: *const Inst, result: u32)
    {
        let low    = ref .insts[at]
        let high   = ref .insts[at + 1]
        let both   = ref .insts[at + 2]
        let test   = ref .insts[at + 3]
        let signed = narrow.op == .FloatToIntS
        let full   = narrow.type == .I32 ? IrType.I64 : .I32
        if high.dst != result
        {
            .values[high.dst].defs = 0
            .values[high.dst].uses = 0
            .values[narrow.a].uses += 1
            high.dst = result
        }

        // The two comparisons become the conversion and its low bits.
        // Extend those bits back and branch if the value changed.
        .values[low.a].uses    -= 1
        .values[high.b].uses   -= 1
        .values[low.b].uses    -= 2
        .values[test.b].uses   -= 1
        .values[low.dst].type  = full
        .values[low.dst].uses  = 2
        .values[high.dst].type = narrow.type
        .values[both.dst].type = full
        low.op                 = .FloatToIntS
        low.type               = full
        low.a                  = narrow.a
        low.b                  = NoValue
        high.op                = .Truncate
        high.type              = narrow.type
        high.a                 = low.dst
        high.b                 = NoValue
        both.op                = signed ? .ExtendS : .ExtendU
        both.type              = full
        both.a                 = high.dst
        both.b                 = NoValue
        test.op                = .Ne
        test.type              = full
        test.b                 = low.dst
    }

    mtd optimizeBlock(index: u32)
    {
        let block = .blocks[index]
        .current = index
        .first   = block.first
        .depth   = block.depth
        for i in block.first until block.end
        {
            let inst = ref .insts[i]
            if inst.op == .LtF and i + 5 == block.end
            {
                .checkFloatCast(i, index)
            }

            .resolve(inst)
            .simplify(inst, index)

            // Record what the instruction reads and writes, now that its operands are final.
            var uses: UseList
            .collectUses(inst, ref uses)
            for k in uses.count
            {
                let info = ref .values[uses.items[k]]
                info.lastRef = i + 1
                if info.depth < block.depth and .deservesRegister(inst, uses.items[k])
                {
                    info.isKept = true
                }
            }

            switch inst.op
            {
            case .Call, .CallHost, .CallIndirect:
                for k in cast(u32, inst.imm)
                {
                    .values[.arguments[inst.b + k]].lastRef = i + 1
                }

            default:
                break
            }

            if traits(inst.op) & .Writes
            {
                .lastWrite = i + 1
            }

            if inst.dst != NoValue
            {
                let info = ref .values[inst.dst]
                info.lastDef = i + 1
                info.lastRef = i + 1
                info.depth   = block.depth
            }
        }

        let last   = ref .insts[block.end - 1]
        let target = .nonZeroTarget(last)
        if target != 0 and target <= index and .blocks[target].predecessors == 2
        {
            .checkLoopDivisor(target, index)
        }
    }

    // Returns whether `value` is a constant that `inst`, in a loop, cannot hold itself.
    mtd deservesRegister(inst: *const Inst, value: u32)->bool
    {
        let def = .onlyDef(value)
        if not def or def.op != .Const
        {
            return false
        }

        // The other operand of a vector operation can be in memory.
        if def.type >= .V128
        {
            return false
        }

        if not isFloat(def.type)
        {
            return not fits32(signExtend(def.type, def.imm))
        }

        switch inst.op
        {
        case .LtF, .LeF:   return def.imm != 0
        case .SubF, .DivF: return def.imm != 0 and value == inst.a
        default:           return false
        }
    }

    // Returns the only instruction that computes `value`, or null when there are several or none yet.
    #[Swag.Inline]
    internal mtd onlyDef(value: u32)->maybe *Inst
        where never writes
    {
        let info = ref .values[value]
        return info.defs == 1 and info.lastDef ? ref .insts[info.lastDef - 1] : null
    }

    // Returns the instruction that computed `value` for the one being optimized, or null when it is not
    // known. Another instruction can compute the same value in another block.
    mtd latestDef(value: u32)->maybe *Inst
    {
        let info = ref .values[value]
        return info.lastDef > .first ? ref .insts[info.lastDef - 1] : .onlyDef(value)
    }

    // Returns whether `value` still holds what it held at position `since`.
    mtd isStable(value: u32, since: u32)->bool
    {
        if value == NoValue
        {
            return true
        }

        let info = ref .values[value]
        if info.defs == 1
        {
            if info.isParam
            {
                return true
            }

            if info.lastDef and
               (traits(.insts[info.lastDef - 1].op) & .Address) and
               .isRecomputable(ref .insts[info.lastDef - 1])
            {
                return true
            }
        }

        return since > .first and info.lastDef < since
    }

    // Tells whether two accesses are known not to share a byte.
    internal mtd areApart(first, firstSize, second, secondSize: u32)->bool => .packer.areDisjoint(first, firstSize, second, secondSize)

    internal mtd const isRecomputable(inst: *const Inst)->bool
    {
        if inst.op == .SlotAddress and inst.c != NoValue
        {
            let address = ref .addresses[inst.c]
            return address.kind != .Value and address.index == NoValue
        }

        return true
    }

    mtd isAddressStable(index: u32, since: u32)->bool
    {
        let address = ref .addresses[index]
        return .isStable(address.index, since) and (address.kind != .Value or .isStable(address.base, since))
    }

    // Reads the constant `value` holds, if it is one.
    internal mtd constantOf(value: u32, bits: *u64)->bool
    {
        let def = .onlyDef(value)
        if not def or def.op != .Const
        {
            return false
        }

        deref bits = def.imm
        return true
    }

    // Replaces a value that is a copy by the value it was copied from.
    mtd forward(value: *u32)
    {
        let def = .onlyDef(deref value)
        if not def or def.op != .Copy or not .isStable(def.a, .values[deref value].lastDef)
        {
            return
        }

        let source = def.a
        .values[source].uses += 1
        .release(deref value)
        deref value = source
    }

    // Takes one use away from `value`, and its instruction when nothing uses it any more.
    internal mtd release(value: u32)
    {
        let info = ref .values[value]
        info.uses -= 1
        if info.uses
        {
            return
        }

        let def = .onlyDef(value)
        if def and (traits(def.op) & .Pure)
        {
            info.defs = 0
            .remove(def)
        }
    }

    // Drops `inst`, whose result is unused.
    internal mtd remove(inst: *Inst)
    {
        var uses: UseList
        .collectUses(inst, ref uses)
        if inst.op == .Select and (inst.flags & .Fused)
        {
            .insts[inst.c].op = .Nop
        }

        deref inst = Inst{op: .Nop, dst: NoValue}
        for i in uses.count
        {
            .release(uses.items[i])
        }
    }

    mtd resolve(inst: *Inst)
    {
        switch inst.op
        {
        case .Nop, .Const, .SlotAddress, .GlobalAddress,
             .FuncAddress, .HostAddress, .Jump, .Trap, .Breakpoint:
            return

        case .Branch:
            .forward(ref inst.c)

        case .Return:
            if inst.a != NoValue
            {
                .forward(ref inst.a)
            }

        case .Call, .CallHost, .CallIndirect:
            if inst.op == .CallIndirect
            {
                .forward(ref inst.a)
            }

            for i in cast(u32, inst.imm)
            {
                .forward(ref .arguments[inst.b + i])
            }

        case .MemZero, .Prefetch:
            .forward(ref inst.a)

        case .Store, .MemCopy:
            .forward(ref inst.a)
            .forward(ref inst.b)

        case .Select, .MemEqual, .AtomicCompare, .Vector:
            .forward(ref inst.a)
            .forward(ref inst.b)
            .forward(ref inst.c)

        case .Packed:
            .forward(ref inst.a)
            if inst.b != NoValue
            {
                .forward(ref inst.b)
            }

            if inst.c != NoValue
            {
                .forward(ref inst.c)
            }

        default:
            .forward(ref inst.a)
            if traits(inst.op) & .TwoOperands
            {
                .forward(ref inst.b)
            }

            if inst.form != .None and inst.c != NoValue
            {
                .forward(ref inst.c)
            }
        }
    }

    // Folds what computes the operands of `inst` into it.
    mtd simplify(inst: *Inst, block: u32)
    {
        switch inst.op
        {
        case .SlotAddress:
            inst.c = .addAddress(Address{kind: .Slot, base: inst.a, disp: cast #bit(s64, inst.imm)})

        case .GlobalAddress:

            // What a program adds to the address of a variable stays in it, so only this address counts, as for
            // [[Compiler.PlaceFinder]]. The start of the data can stand for all of them.
            let object = inst.a == WholeData or inst.imm == 0 ? 0_u32 : valueAt(unwrap .module, inst.imm)
            inst.op = .SlotAddress
            inst.c  = .addAddress(Address{kind: .Data, object: object, disp: cast #bit(s64, inst.imm)})

        case .Packed:
            .simplifyPacked(inst)

        case .Load:
            inst.c = .foldAddress(inst.a, cast #bit(s64, inst.imm))

        // These memory operations stay in place; only their addresses are folded.
        case .AtomicLoad, .MemZero, .Prefetch:
            inst.c = .foldAddress(inst.a, 0)

        case .MulHigh:
            .foldLoads(inst)

        case .MemEqual:
            var size: u64
            if .constantOf(inst.c, ref size)
            {
                .release(inst.c)
                inst.flags |= .ImmB
                inst.c     = NoValue
                inst.imm   = size
                if usesTwoAddresses(inst)
                {
                    inst.a = .foldAddress(inst.a, 0)
                    inst.c = .foldAddress(inst.b, 0)
                    inst.b = NoValue
                }
            }

        case .MemCopy:
            inst.c = .foldAddress(inst.a, 0)
            inst.a = .foldAddress(inst.b, 0)

        case .Store:
            .simplifyStore(inst)

        case .Copy:
            .simplifyCopy(inst)

        case .Branch, .Select:
            .fuseCondition(inst)

        case .AtomicAdd, .AtomicAnd, .AtomicOr, .AtomicXor:

            // Without its result, the operation is one instruction.
            if not .values[inst.dst].uses and .values[inst.dst].defs == 1
            {
                .values[inst.dst].defs = 0
                inst.dst = NoValue
            }

        case .DivS, .DivU, .RemS, .RemU:
            .simplifyDivision(inst, block)
            if inst.op == .Copy
            {
                .simplifyCopy(inst)
            }

        case .AddF, .SubF:
            if inst.form != .None
            {
                .foldFactor(inst, inst.type)
            }
            else
            {
                .foldLoads(inst)
            }

        case .MulF, .DivF, .EqF, .NeF:
            .foldLoads(inst)

        case .LtF, .LeF:

            // The machine only tells "above" apart from a NaN, so the first operand can be in memory.
            inst.c = .foldLoad(inst.a, inst.type)
            if inst.c != NoValue
            {
                inst.flags |= .MemA
            }

        case .ExtendS, .ExtendU, .Truncate:
            .simplifyExtension(inst)

        case .BitCast:
            .foldFloatAbs(inst)

        case .CountOnes, .LeadingZeros, .TrailingZeros, .SwapBytes:
            inst.c = .foldLoad(inst.a, inst.type)
            if inst.c != NoValue
            {
                inst.flags |= .MemA
            }

        case .CallIndirect:
            .simplifyCall(inst)

        case .Eq, .Ne, .LtS, .LeS, .LtU, .LeU:
            .simplifyCompare(inst)

        case .Add, .Sub, .Mul, .And, .Or, .Xor, .Shl, .ShrS, .ShrU:
            .simplifyInteger(inst)
            if inst.op == .Copy
            {
                .simplifyCopy(inst)
            }

        default:
            break
        }
    }

    internal mtd addAddress(address: Address)->u32
        where ends .addresses
    {
        return addIndexed(ref .addresses, address)
    }

    // After vectorization, replace (x + ((x >> sign) >>> (width - k))) >> k.
    // The correction need only be selected for a negative input.
    mtd roundShift(at, first: u32)
    {
        let inst = ref .insts[at]
        if inst.form != .None or
           inst.flags != .ImmB or
           inst.imm == 0 or
           inst.imm > 31 or
           (inst.type != .I32 and inst.type != .I64)
        {
            return
        }

        let add = .onlyDef(inst.a)
        if not add or
           add.dst != inst.a or
           add.op != .Add or
           add.flags != .Zero or
           add.form != .None or
           add.type != inst.type or
           .values[inst.a].uses != 1
        {
            return
        }

        let width = sizeOf(inst.type) * 8
        for swapped in [false, true]
        {
            let value      = swapped ? add.b : add.a
            let bias       = swapped ? add.a : add.b
            let correction = .onlyDef(bias)
            if not correction or
               correction.dst != bias or
               correction.op != .ShrU or
               correction.imm != width - inst.imm or
               correction.form != .None or
               correction.flags != .ImmB or
               correction.type != inst.type or
               .values[bias].uses != 1
            {
                continue
            }

            let sign = .onlyDef(correction.a)
            if not sign or
               sign.dst != correction.a or
               sign.op != .ShrS or
               sign.imm != width - 1 or
               sign.form != .None or
               sign.flags != .ImmB or
               sign.a != value or
               sign.type != inst.type or
               .values[correction.a].uses != 1 or
               .values[correction.a].lastDef <= first
            {
                continue
            }

            // The input can be a loop variable. Neither the add nor the
            // final shift may read a different value from the sign test.
            let start = .values[correction.a].lastDef
            if start >= .values[bias].lastDef or
               .values[bias].lastDef >= .values[inst.a].lastDef or
               .values[inst.a].lastDef > at or
               at - start > 16
            {
                return
            }

            for i in start until at where .insts[i].dst == value
            {
                return
            }

            .values[value].uses += 1
            if inst.imm == 1
            {
                // For division by two the correction is just the original sign bit.
                .release(correction.a)
                correction.a = value
                return
            }

            .release(inst.a)
            inst.a    = value
            inst.form = .RoundShift
            return
        }
    }

    mtd simplifyExtension(inst: *Inst)
    {
        let from = .values[inst.a].type
        var bits: u64
        if .constantOf(inst.a, ref bits)
        {
            .release(inst.a)
            let value = inst.op == .ExtendS ? cast #bit(u64, signExtend(from, bits)) : bits
            inst.op  = .Const
            inst.a   = NoValue
            inst.imm = zeroExtend(inst.type, value)
        }
        else if inst.op == .ExtendS
        {
            inst.c = .foldLoad(inst.a, from)
            if inst.c != NoValue
            {
                inst.flags |= .MemA
            }
        }
    }

    // Calls directly a function whose address is known, and reads from memory the address of another one.
    mtd simplifyCall(inst: *Inst)
    {
        let def = .onlyDef(inst.a)
        if def and (def.op == .FuncAddress or def.op == .HostAddress)
        {
            let target = def.a
            inst.op = def.op == .FuncAddress ? .Call : .CallHost
            .release(inst.a)
            inst.a = target
            return
        }

        inst.c = .foldLoad(inst.a, .I64)
        if inst.c != NoValue
        {
            inst.flags |= .MemA
        }
    }

    // Exchanges the operands of `inst` when that puts a constant second.
    mtd constantLast(inst: *Inst)->bool
    {
        var bits: u64
        if not .constantOf(inst.a, ref bits) or .constantOf(inst.b, ref bits)
        {
            return false
        }

        let a = inst.a
        inst.a = inst.b
        inst.b = a
        return true
    }

    // Makes a constant second operand an immediate, when it fits the field of an instruction.
    mtd foldImmediate(inst: *Inst)->bool
    {
        var bits: u64
        if not .constantOf(inst.b, ref bits)
        {
            return false
        }

        let value = signExtend(inst.type, bits)
        if not fits32(value)
        {
            return false
        }

        .release(inst.b)
        inst.b     = NoValue
        inst.imm   = cast #bit(u64, value)
        inst.flags |= .ImmB
        return true
    }

    mtd simplifyInteger(inst: *Inst)
    {
        if .foldConstants(inst)
        {
            return
        }

        if traits(inst.op) & .Commutes
        {
            discard .constantLast(inst)
        }

        if not .foldImmediate(inst)
        {
            if inst.op == .Shl or inst.op == .ShrS or inst.op == .ShrU
            {
                .dropCountMask(inst)
            }

            if inst.op == .Add and inst.type == .I64
            {
                .foldSum(inst)
            }

            if not (inst.op == .Shl or inst.op == .ShrS or inst.op == .ShrU or inst.op == .SlotAddress)
            {
                .foldLoads(inst)
            }

            return
        }

        // A subtraction of a constant is an addition, which merges with others.
        if inst.op == .Sub and fits32(0 - #wrap cast #bit(s64, inst.imm))
        {
            inst.op  = .Add
            inst.imm = cast #bit(u64, signExtend(inst.type, 0 - #wrap inst.imm))
        }

        let imm = zeroExtend(inst.type, inst.imm)
        switch inst.op
        {
        case .Add:
            .mergeSum(inst)
            if not inst.imm
            {
                inst.op = .Copy
            }
            else if inst.type == .I64
            {
                .foldSum(inst)
            }

        case .Or, .Xor:
            if not imm
            {
                inst.op = .Copy
            }

        case .Shl, .ShrS, .ShrU:
            inst.imm &= (8_u64 << sizeLog2(inst.type)) - 1
            if not inst.imm
            {
                inst.op = .Copy
            }

        case .Mul:
            if imm == 1
            {
                inst.op = .Copy
            }
            else if Math.isPowerOf2(imm)
            {
                inst.op  = .Shl
                inst.imm = Math.trailingZeros(imm)
            }

        default:
            break
        }

        if inst.op == .Copy
        {
            inst.flags = .Zero
        }
    }

    // Keeps a floating-point sign mask in the vector registers instead of crossing to integer registers.
    mtd foldFloatAbs(inst: *Inst)
    {
        if inst.type != .F32 and inst.type != .F64
        {
            return
        }

        let masked = .onlyDef(inst.a)
        if not masked or
           masked.op != .And or
           masked.form != .None or
           .values[inst.a].uses != 1 or
           .values[inst.a].lastDef <= .first
        {
            return
        }

        let integer  = inst.type == .F32 ? IrType.I32 : .I64
        let expected = inst.type == .F32 ? 0x7FFF_FFFF_u64 : 0x7FFF_FFFF_FFFF_FFFF_u64
        if masked.type != integer or masked.flags & ~InstFlags.ImmB
        {
            return
        }

        var mask = masked.imm
        if not (masked.flags & .ImmB) and (masked.b == NoValue or not .constantOf(masked.b, ref mask))
        {
            return
        }

        if mask != expected or .values[masked.a].uses != 1 or .values[masked.a].lastDef <= .first
        {
            return
        }

        let casted = .onlyDef(masked.a)
        if not casted or
           casted.op != .BitCast or
           casted.type != integer or
           .values[casted.a].type != inst.type or
           not .isStable(casted.a, .values[masked.a].lastDef)
        {
            return
        }

        let source = casted.a
        .values[source].uses += 1
        .release(inst.a)
        inst.a    = source
        inst.form = .FloatAbs
    }

    // Takes the count of a shift before it was cut to the bits that the machine reads.
    mtd dropCountMask(inst: *Inst)
    {
        let count = inst.type == .I64 ? 63_u64 : 31
        var def   = .onlyDef(inst.b)
        if def and
           (def.op == .Truncate or def.op == .ExtendU) and
           def.flags == .Zero and
           .isStable(def.a, .values[inst.b].lastDef)
        {
            // The type of the count does not matter, only its low bits.
            def = .onlyDef(def.a)
        }

        if not def or
           def.op != .And or
           not (def.flags & .ImmB) or
           (def.imm & count) != count or
           (inst.type != .I32 and inst.type != .I64) or
           not .isStable(def.a, .values[def.dst].lastDef)
        {
            return
        }

        let source = def.a
        .values[source].uses += 1
        .release(inst.b)
        inst.b = source
    }

    // Computes an operation on two constants.
    mtd foldConstants(inst: *Inst)->bool
    {
        var a, b: u64
        if not .constantOf(inst.a, ref a) or not .constantOf(inst.b, ref b)
        {
            return false
        }

        var result: u64
        switch inst.op
        {
        case .Add: result = a + #wrap b
        case .Sub: result = a - #wrap b
        case .Mul: result = a * #wrap b
        case .And: result = a & b
        case .Or:  result = a | b
        case .Xor: result = a ^ b
        case .Shl: result = a << cast(u32, b & 63)
        default:   return false
        }

        .release(inst.a)
        .release(inst.b)
        inst.op  = .Const
        inst.a   = NoValue
        inst.b   = NoValue
        inst.imm = zeroExtend(inst.type, result)
        return true
    }

    // Turns `(x + c1) + c2` into `x + (c1 + c2)`.
    mtd mergeSum(inst: *Inst)
    {
        let def = .onlyDef(inst.a)
        if not def or def.op != .Add or not (def.flags & .ImmB) or def.type != inst.type
        {
            return
        }

        let sum = signExtend(inst.type, def.imm + #wrap inst.imm)
        if fits32(sum) and .isStable(def.a, .values[inst.a].lastDef)
        {
            let source = def.a
            .values[source].uses += 1
            .release(inst.a)
            inst.a   = source
            inst.imm = cast #bit(u64, sum)
        }
    }

    // Makes an address computation one instruction when the machine has one for it.
    mtd foldSum(inst: *Inst)
    {
        let hasImm  = inst.flags & .ImmB
        var address = Address{base: inst.a}
        if hasImm
        {
            address.disp = cast #bit(s64, inst.imm)
        }
        else
        {
            address.index = inst.b
        }

        .flatten(ref address, isMemory: false)
        let isComplex = address.scale or address.kind != .Value or (address.disp and address.index != NoValue)
        if not isComplex or not fits32(address.disp)
        {
            return
        }

        .keepBase(ref address)
        let index = .useAddress(address)
        .release(inst.a)
        if not hasImm
        {
            .release(inst.b)
        }

        inst.op    = .SlotAddress
        inst.flags = .Zero
        inst.c     = index
    }

    // Returns the address `disp` bytes after `value`, in the place of one use of `value`.
    mtd foldAddress(value: u32, disp: s64)->u32
    {
        var address = Address{base: value, disp: disp}
        if fits32(disp)
        {
            .flatten(ref address, isMemory: true)
            .keepBase(ref address)
        }

        let index = .useAddress(address)
        .release(value)
        return index
    }

    // Takes the start of an array of the module data from a register when a loop indexes it: an
    // instruction cannot add an index to an address relative to itself. It can when the program has a fixed address.
    mtd keepBase(address: *Address)
    {
        if address.kind != .Data or
           .isFixed or
           address.index == NoValue or
           .dataBase == NoValue or
           .values[.dataBase].depth >= .depth
        {
            return
        }

        address.kind = .Value
        address.base = .dataBase
        address.disp -= .addresses[.definition(.dataBase).c].disp
        .values[.dataBase].isKept = true
    }

    mtd useAddress(address: Address)->u32
    {
        if address.kind == .Value
        {
            .values[address.base].uses += 1
        }

        if address.index != NoValue
        {
            .values[address.index].uses += 1
        }

        return .addAddress(address)
    }

    // Replaces the parts of `address` by the sums and the shifts they come from, as far as one
    // address can hold them.
    mtd flatten(address: *Address, isMemory: bool)
    {
        for _ in 8
        {
            if not .flattenBase(address, isMemory) and not .flattenIndex(address)
            {
                break
            }
        }
    }

    // A single load or store can use the loop index after a short branch rejoins.
    // The last definition rules out a write in the intervening blocks.
    // Every incoming edge after the address must be a forward edge from this region.
    mtd holdsIndex(index, since: u32)->bool
    {
        if since > .first or .values[index].lastDef >= since
        {
            return false
        }

        const MaxBlocks = 6

        var incoming, forward: u32
        var i = .current
        for _ in MaxBlocks
        {
            if not i
            {
                return false
            }

            incoming += .blocks[i].predecessors
            i        -= 1
            let block = .blocks[i]
            let last  = ref .insts[block.end - 1]
            if (last.op == .Jump or last.op == .Branch) and last.a > i and last.a <= .current
            {
                forward += 1
            }

            if last.op == .Branch and last.b > i and last.b <= .current
            {
                forward += 1
            }

            if since > block.first
            {
                return incoming == forward and incoming > .current - i
            }
        }

        return false
    }

    mtd flattenBase(address: *Address, isMemory: bool)->bool
    {
        if address.kind != .Value
        {
            return false
        }

        let def   = .latestDef(address.base)
        let since = .values[address.base].lastDef
        let defs  = Math.max(.values[address.base].defs, 1)
        let uses  = (.values[address.base].uses + defs - 1) / defs     // Of each computation
        if not def or def.type != .I64
        {
            return false
        }

        switch def.op
        {
        case .SlotAddress:
            let inner    = .addresses[def.c]
            let disp     = address.disp + inner.disp
            let hasIndex = inner.index != NoValue
            if not fits32(disp) or
               not .isAddressStable(def.c, since) and
               not (isMemory and
                    .isFixed and
                    .depth and
                    uses == 1 and
                    hasIndex and
                    inner.kind == .Data and
                    .values[inner.index].defs > 1 and
                    .holdsIndex(inner.index, since))
            {
                return false
            }

            // With a fixed address, one more displacement takes no time.
            let maxUses = isMemory and .isFixed and inner.kind == .Data and not inner.scale ? 4_u32 : isMemory ? 2 : 1
            if hasIndex and (address.index != NoValue or uses > maxUses)
            {
                return false
            }

            if inner.kind == .Data
            {
                .dataBase = hasIndex or defs > 1 ? NoValue : address.base
            }

            address.kind   = inner.kind
            address.base   = inner.base
            address.object = inner.object
            address.disp   = disp
            if hasIndex
            {
                address.index = inner.index
                address.scale = inner.scale
            }

            return true

        case .Add:
            if def.flags & .MemB or not .isStable(def.a, since)
            {
                return false
            }

            if def.flags & .ImmB
            {
                let disp = address.disp + cast #bit(s64, def.imm)
                if not fits32(disp)
                {
                    return false
                }

                address.base = def.a
                address.disp = disp
                return true
            }

            // The reads and writes of two neighboring fields can become one packed load and store.
            let maxUses = not isMemory ? 1_u32 : .depth ? 4 : 2
            if address.index != NoValue or uses > maxUses or not .isStable(def.b, since)
            {
                return false
            }

            address.base  = def.a
            address.index = def.b
            return true

        case .Mul:

            // Three, five and nine times a value.
            let isScale = (def.flags & .ImmB) and (def.imm == 3 or def.imm == 5 or def.imm == 9)
            if not isScale or uses > 1 or address.index != NoValue or not .isStable(def.a, since)
            {
                return false
            }

            address.base  = def.a
            address.index = def.a
            address.scale = def.imm == 3 ? 1 : def.imm == 5 ? 2 : 3
            return true

        case .Shl:

            // Only the index can be scaled.
            if address.index != NoValue and not address.scale and (def.flags & .ImmB) and def.imm <= 3
            {
                let index = address.index
                address.index = address.base
                address.base  = index
                let indexDef = .onlyDef(index)
                return .flattenIndex(address) or (indexDef and indexDef.op != .Shl)
            }

        default:
            break
        }

        return false
    }

    mtd flattenIndex(address: *Address)->bool
    {
        if address.index == NoValue
        {
            return false
        }

        let def   = .latestDef(address.index)
        let since = .values[address.index].lastDef
        if not def or def.type != .I64
        {
            return false
        }

        switch def.op
        {
        case .Shl:
            if not (def.flags & .ImmB) or def.imm + address.scale > 3 or not .isStable(def.a, since)
            {
                return false
            }

            address.index = def.a
            address.scale += cast(u8, def.imm)
            return true

        case .Add:
            if not (def.flags & .ImmB) or not .isStable(def.a, since)
            {
                return false
            }

            let disp = address.disp + (cast #bit(s64, def.imm) << address.scale)
            if not fits32(disp)
            {
                return false
            }

            address.index = def.a
            address.disp  = disp
            return true

        case .SlotAddress:

            // A stack slot or module data is a base.
            if address.scale or address.kind != .Value or not .isRecomputable(def)
            {
                return false
            }

            let index = address.index
            address.index = address.base
            address.base  = index
            return true

        default:
            break
        }

        return false
    }

    // Reads a factor of a fused operation from memory instead of loading it first.
    mtd foldFactor(inst: *Inst, type: IrType)
    {
        if inst.a == inst.c or inst.b == inst.c
        {
            return
        }

        let address = .foldLoad(inst.c, type)
        if address != NoValue
        {
            inst.c     = address
            inst.flags |= .MemB
        }
    }

    // Reads an operand of `inst` from memory instead of loading it first.
    mtd foldLoads(inst: *Inst)
    {
        let isCompare = traits(inst.op) & .Compare
        if not isCompare and (inst.type == .I8 or inst.type == .I16)
        {
            return
        }

        if inst.flags & .ImmB
        {
            if isCompare
            {
                inst.c = .foldLoad(inst.a, inst.type)
                if inst.c != NoValue
                {
                    inst.flags |= .MemA
                }
            }

            return
        }

        if inst.a == inst.b
        {
            return
        }

        inst.c = .foldLoad(inst.b, inst.type)
        if inst.c != NoValue
        {
            inst.flags |= .MemB
            return
        }

        if traits(inst.op) & .Commutes
        {
            inst.c = .foldLoad(inst.a, inst.type)
            if inst.c != NoValue
            {
                inst.a     = inst.b
                inst.flags |= .MemB
            }
        }
    }

    // Returns the address `value` is loaded from when its only use can read it there instead.
    mtd foldLoad(value: u32, type: IrType)->u32
    {
        let info = ref .values[value]
        let def  = .onlyDef(value)
        if not def or def.op != .Load or def.type != type or info.uses != 1
        {
            return NoValue
        }

        if info.lastDef <= .first or
           .lastWrite > info.lastDef or
           not .isAddressStable(def.c, info.lastDef)
        {
            return NoValue
        }

        let address = def.c
        deref def = Inst{op: .Nop, dst: NoValue}
        info.defs = 0
        info.uses = 0
        return address
    }

    mtd simplifyStore(inst: *Inst)
    {
        inst.c   = .foldAddress(inst.a, cast #bit(s64, inst.imm))
        inst.imm = 0

        var bits: u64
        if inst.type >= .V128 or not .constantOf(inst.b, ref bits)
        {
            return
        }

        switch inst.type
        {
        case .F32:
            inst.type = .I32

        case .F64:
            if bits
            {
                return
            }

            inst.type = .I64

        default:
            break
        }

        discard .foldImmediate(inst)
    }

    mtd simplifyCompare(inst: *Inst)
    {
        if .constantLast(inst)
        {
            inst.flags |= .Swapped
        }

        discard .foldImmediate(inst)
        .foldLoads(inst)
    }

    mtd simplifyDivision(inst: *Inst, block: u32)
    {
        var bits: u64
        if .constantOf(inst.b, ref bits) and not bits
        {
            return
        }

        if inst.type == .I64 and bits and not fits32(cast #bit(s64, bits)) and not Math.isPowerOf2(bits)
        {
            // The division multiplies by another number, whatever the size of this one.
            .release(inst.b)
            inst.b     = NoValue
            inst.imm   = bits
            inst.flags |= .ImmB | .NonZero
            return
        }

        if not .foldImmediate(inst)
        {
            if (inst.op == .DivS or inst.op == .RemS) and
               (inst.type == .I32 or inst.type == .I64) and
               inst == ref .insts[.first]
            {
                .foldDivisionGuard(inst, block)
            }

            if inst.type == .I64 or inst.type == .I32
            {
                let most = .boundDivisor(inst)
                if inst.type == .I64 and
                   most <= Swag.U32.Max and
                   .divisionBound(inst.a, .I64) <= Swag.U32.Max
                {
                    inst.form = .ShortDiv
                }
                else if (inst.op == .DivS or inst.op == .RemS) and most < maskOf(inst.type)
                {
                    inst.form = .BoundedDiv
                }
            }

            if not (inst.flags & .NonZero) and .isCheckedDivisor(inst.b, block)
            {
                inst.flags |= .NonZero
            }

            return
        }

        inst.flags |= .NonZero
        let imm = zeroExtend(inst.type, inst.imm)
        if Math.isPowerOf2(imm)
        {
            if imm == 1
            {
                let isQuotient = inst.op == .DivU or inst.op == .DivS
                inst.op    = isQuotient ? .Copy : .And
                inst.imm   = 0
                inst.flags = isQuotient ? .Zero : .ImmB
            }
            else if inst.op == .DivU
            {
                inst.op  = .ShrU
                inst.imm = Math.trailingZeros(imm)
            }
            else if inst.op == .RemU
            {
                let mask = imm - 1
                if fits32(cast #bit(s64, mask))
                {
                    inst.op  = .And
                    inst.imm = mask
                }
            }
        }
    }

    // Rotating a loop can duplicate a widening at entry and on the back edge.
    // Count every definition before using their common unsigned bound.
    mtd divisionBound(value: u32, type: IrType)->u64
    {
        let info = .values[value]
        if info.defs <= 1
        {
            return .mostUnsigned(value, type)
        }

        let mask = maskOf(type)
        if info.isParam or
           .insts.count > 1024 or
           not info.lastDef or
           .insts[info.lastDef - 1].op != .ExtendU
        {
            return mask
        }

        var count: u32
        var most:  u64
        for ref def in .insts where def.dst == value
        {
            if def.op != .ExtendU or def.form != .None or def.flags != .Zero or def.type != type
            {
                return mask
            }

            most  = Swag.max(most, maskOf(.values[def.a].type))
            count += 1
        }

        return count == info.defs ? most : mask
    }

    // A single mask, shift or widening may bound the value even when its input is unknown.
    internal mtd mostUnsigned(value: u32, type: IrType)->u64
    {
        let mask = zeroExtend(type, Swag.U64.Max)
        let def  = .onlyDef(value)
        if not def or def.form != .None or def.type != type
        {
            return mask
        }

        if def.op == .ExtendU and def.flags == .Zero
        {
            return zeroExtend(.values[def.a].type, Swag.U64.Max)
        }

        if def.flags == .ImmB
        {
            if def.op == .And
            {
                return def.imm & mask
            }

            if def.op == .ShrU and def.imm < sizeOf(type) * 8
            {
                return mask >> cast(u32, def.imm)
            }
        }

        return mask
    }

    // Return an unsigned upper bound. Mark the divisor nonzero separately:
    // an OR forces a bit even if the addition used for its bound would wrap.
    mtd boundDivisor(inst: *Inst)->u64
    {
        let type = inst.type
        let def  = .onlyDef(inst.b)
        if not def or def.form != .None or def.type != type
        {
            return .divisionBound(inst.b, type)
        }

        let mask = maskOf(type)
        if (def.op == .Add or def.op == .Or) and def.flags == .ImmB
        {
            let constant = def.imm & mask
            let most     = .mostUnsigned(def.a, type)
            let fits     = most <= mask - constant
            if constant and (def.op == .Or or fits)
            {
                inst.flags |= .NonZero
            }

            return fits ? constant + most : mask
        }

        var constant: u64
        if def.op == .Sub and def.flags == .Zero and .constantOf(def.a, ref constant)
        {
            constant &= mask
            if .mostUnsigned(def.b, type) < constant
            {
                inst.flags |= .NonZero
                return constant
            }

            return mask
        }

        // Widening preserves the low bits forced by an OR.
        if (def.op == .ExtendU or def.op == .ExtendS) and def.flags == .Zero
        {
            let from = .onlyDef(def.a)
            if from and
               from.op == .Or and
               from.flags == .ImmB and
               from.form == .None and
               (from.imm & maskOf(from.type))
            {
                inst.flags |= .NonZero
            }
        }

        return .mostUnsigned(inst.b, type)
    }

    // Division by -1 already negates the dividend. Test overflow on that negation.
    // The only predecessor checks these same operands immediately before the division.
    mtd foldDivisionGuard(inst: *Inst, block: u32)
    {
        let info = .blocks[block]
        if info.predecessors != 1 or info.from >= block
        {
            return
        }

        let from = .blocks[info.from]
        let last = ref .insts[from.end - 1]
        if last.op != .Branch or
           last.b != block or
           last.a == block or
           last.flags != .Zero or
           last.form != .None
        {
            return
        }

        let stop = .blocks[last.a]
        if stop.end != stop.first + 1
        {
            return
        }

        let trap = .insts[stop.first]
        if trap.op != .Trap or trap.imm != cast(u8, IrTrap.Overflow)
        {
            return
        }

        let both = .onlyDef(last.c)
        if not both or
           both.op != .And or
           both.type != .I8 or
           both.flags != .Zero or
           both.form != .None or
           .values[last.c].lastDef <= from.first
        {
            return
        }

        let mask    = maskOf(inst.type)
        let minimum = (mask >> 1) + 1
        for side in 2
        {
            if .testsDivisionOperand(side == 0 ? both.a : both.b, inst.a, inst.type, minimum, from.first) and
               .testsDivisionOperand(side == 0 ? both.b : both.a, inst.b, inst.type, mask, from.first)
            {
                // A proven positive divisor cannot be -1. Keep that proof when removing the explicit check.
                if inst.form != .BoundedDiv
                {
                    inst.form = .CheckedDiv
                    inst.imm  = trap.position
                }

                .release(last.c)
                deref last = Inst{op: .Jump, dst: NoValue, a: block, b: NoValue, position: last.position}
                return
            }
        }
    }

    mtd testsDivisionOperand(condition, value: u32, type: IrType, bits: u64, first: u32)->bool
    {
        let test = .onlyDef(condition)
        let at   = .values[condition].lastDef
        if not test or
           test.op != .Eq or
           test.type != type or
           test.a != value or
           test.form != .None or
           at <= first or
           .values[value].lastDef >= at
        {
            return false
        }

        var other: u64
        return test.flags == .ImmB ? zeroExtend(type, test.imm) == bits :
               test.flags == .Zero and
               .constantOf(test.b, ref other) and
               zeroExtend(type, other) == bits
    }

    // A rotated loop tests the divisor on entry and again on its back edge.
    // Once the latch has been folded, both tests and the copies they check are known.
    mtd checkLoopDivisor(head, back: u32)
    {
        // A folded overflow guard can leave one empty block before the division.
        var current = head
        for _ in 2
        {
            let block = .blocks[current]
            for at in block.first until block.end where .insts[at].op != .Nop
            {
                let inst = ref .insts[at]
                if inst.op == .Jump and
                   inst.a > current and
                   inst.a <= back and
                   .blocks[inst.a].predecessors == 1
                {
                    current = inst.a
                    break
                }

                if inst.op >= .DivS and
                   inst.op <= .RemU and
                   inst.flags == .Zero and
                   .checksDivisorOnEdge(back, head, inst.b) and
                   .checksDivisorOnEdge(head - 1, head, inst.b)
                {
                    inst.flags |= .NonZero
                }

                return
            }
        }
    }

    // Returns the successor on which the tested value is nonzero.
    mtd nonZeroTarget(last: *const Inst)->u32
    {
        if last.op != .Branch or last.a == last.b or not (last.flags & .Fused)
        {
            return NoValue
        }

        let test = ref .insts[last.c]
        if test.op != .Eq and test.op != .Ne or test.form != .None or test.flags != (.ImmB | .Fused) or test.imm != 0
        {
            return NoValue
        }

        let isZero = (test.op == .Eq) != ((last.flags & .Invert) == .Invert)
        return isZero ? last.b : last.a
    }

    mtd checksDivisorOnEdge(from, target, value: u32)->bool
    {
        let block = .blocks[from]
        let last  = ref .insts[block.end - 1]
        if .nonZeroTarget(last) != target
        {
            return false
        }

        let test = ref .insts[last.c]
        if test.a == value
        {
            return true
        }

        // A predecessor can copy the tested value to the loop variable.
        const MaxDistance = 12_u32
        var at = block.end - 1
        while at > block.first and block.end - at <= MaxDistance
        {
            at -= 1
            let inst = ref .insts[at]
            if inst.dst == test.a
            {
                return false
            }

            if inst.dst == value
            {
                return inst.op == .Copy and inst.a == test.a and inst.flags == .Zero and inst.form == .None
            }
        }

        return false
    }

    // Returns whether every way to `block` found that `value` is not zero.
    mtd isCheckedDivisor(value: u32, block: u32)->bool
    {
        var current = block
        for _ in 8
        {
            let info = ref .blocks[current]
            if info.predecessors != 1 or info.from >= current
            {
                return false
            }

            let from   = info.from
            let last   = ref .insts[.blocks[from].end - 1]
            let target = .nonZeroTarget(last)
            if target != NoValue and .insts[last.c].a == value
            {
                return target == current and .values[value].lastDef <= last.c
            }

            current = from
        }

        return false
    }

    mtd simplifyCopy(inst: *Inst)
    {
        if inst.a == inst.dst
        {
            .values[inst.a].uses -= 1
            .values[inst.a].defs -= 1
            deref inst = Inst{op: .Nop, dst: NoValue}
            return
        }

        let source = ref .values[inst.a]
        let def    = .onlyDef(inst.a)
        if not def
        {
            return
        }

        // Compute a constant or an address again rather than keep it in a register.
        if traits(def.op) & .Address and .isRecomputable(def) and def.op != .Copy
        {
            source.uses -= 1
            let dst      = inst.dst
            let position = inst.position
            deref inst    = deref def
            inst.dst      = dst
            inst.position = position
            return
        }

        // Write the result where the copy would put it.
        let target = ref .values[inst.dst]
        if source.uses != 1 or
           source.lastDef <= .first or
           source.type != target.type or
           target.lastRef > source.lastDef
        {
            return
        }

        def.dst        = inst.dst
        target.lastDef = source.lastDef
        target.lastRef = Math.max(target.lastRef, source.lastDef)
        source.defs    = 0
        source.uses    = 0
        deref inst     = Inst{op: .Nop, dst: NoValue}
    }

    // Makes `inst` test a comparison itself rather than its result.
    mtd fuseCondition(inst: *Inst)
    {
        for
        {
            let value = inst.c
            let info  = ref .values[value]
            let def   = .onlyDef(value)
            if not def or info.lastDef <= .first or not (traits(def.op) & .Compare)
            {
                return
            }

            // A comparison with zero either keeps a truth value or inverts it.
            let testsZero = (def.op == .Eq or def.op == .Ne) and
                            def.type == .I8 and
                            (def.flags & .ImmB) and
                            not (def.flags & .MemA) and
                            not def.imm
            if testsZero and .isTruth(def.a) and .isStable(def.a, info.lastDef)
            {
                let source = def.a
                let invert = def.op == .Eq
                .values[source].uses += 1
                .release(value)
                inst.c = source
                if invert
                {
                    inst.flags ^= .Invert
                }

                continue
            }

            if info.uses != 1 or
               not .isStable(def.a, info.lastDef) or
               not .isStable(def.b, info.lastDef)
            {
                return
            }

            if def.flags & (.MemA | .MemB)
            {
                if .lastWrite > info.lastDef or not .isAddressStable(def.c, info.lastDef)
                {
                    return
                }
            }

            def.flags  |= .Fused
            inst.c     = info.lastDef - 1
            inst.flags |= .Fused
            info.uses  = 0
            return
        }
    }

    // Returns whether `value` is zero or one.
    mtd isTruth(value: u32)->bool
    {
        let def = .onlyDef(value)
        return def and (def.op == .MemEqual or traits(def.op) & .Compare)
    }
}

// Cleaning.
private impl Body
{
    // Finds the values that are cheaper to compute again than to keep.
    // Repeats the comparisons with a constant where they are tested, when nothing else reads the truth value.
    //
    // It takes no more code than a test of the truth value, which needs no register any more.
    mtd repeatCompares()
    {
        .tests.clear()
        for ref inst, i in .insts
        {
            if (inst.op == .Branch or inst.op == .Select) and
               inst.form == .None and
               not (inst.flags & .Fused)
            {
                if inst.c != NoValue and .isRepeatable(inst.c)
                {
                    .tests.add(cast(u32, i))
                }
            }
        }

        // The tests of one comparison must be all its uses.
        for at in .tests
        {
            .values[.insts[at].c].uses -= 1
        }

        for at in .tests
        {
            let test  = ref .insts[at]
            let info  = ref .values[test.c]
            let index = info.lastDef - 1
            if info.uses
            {
                continue
            }

            let compare = ref .insts[index]
            if compare.flags & .Fused
            {
                .values[compare.a].uses += 1
            }

            compare.flags |= .Fused
            test.c        = index
            test.flags    |= .Fused
        }

        for at in .tests where not (.insts[at].flags & .Fused)
        {
            .values[.insts[at].c].uses += 1
        }
    }

    // Returns whether `value` tells how an integer that keeps its value compares with a constant.
    mtd isRepeatable(value: u32)->bool
    {
        let def = .onlyDef(value)
        if not def or
           not (traits(def.op) & .Compare) or
           def.form != .None or
           def.flags != .ImmB or
           isFloat(def.type)
        {
            return false
        }

        if .values[value].givesFlags
        {
            return false
        }

        let source = ref .values[def.a]
        return source.defs == 1 and not source.depth and not source.remat
    }

    mtd markRecomputed()
    {
        for i in .insts.count
        {
            let inst = ref .insts[i]
            if inst.dst == NoValue or not (traits(inst.op) & .Address)
            {
                continue
            }

            let info = ref .values[inst.dst]
            if info.defs == 1 and not info.isKept and .isRecomputable(inst)
            {
                info.remat   = true
                info.lastDef = cast(u32, i) + 1
                inst.flags   |= .Fused
            }
        }
    }

    // Makes the conditions that test the same truth value use the flags of one comparison.
    mtd shareFlags()
    {
        for block in .blocks
        {
            for i in block.first until block.end
            {
                let inst = ref .insts[i]
                if inst.op == .Branch or inst.op == .Select
                {
                    if (inst.flags & .Fused) and inst.form == .None
                    {
                        .foldFirstLoad(inst.c, i, block.first)
                        .foldMask(inst.c, i, block.first)
                    }
                }
                else if (traits(inst.op) & .Compare) and not (inst.flags & .Fused)
                {
                    .shareCompare(i, block.end)
                    if not (inst.flags & .Fused)
                    {
                        .foldMask(i, i, block.first)
                    }
                }
            }
        }
    }

    // Finds what tests the result of the comparison at `at`, before `end`.
    //
    // When nothing else reads the result, the comparison moves to the first test. It is written
    // again for a test that comes once other instructions changed the flags, unless it reads memory.
    mtd shareCompare(at, end: u32)
    {
        const MaxDistance = 32_u32

        let compare = ref .insts[at]
        let value   = compare.dst
        let info    = ref .values[value]
        if info.defs != 1
        {
            .shareVariable(at, end)
            return
        }

        // See whether the result has to be a value, first.
        let limit    = Math.min(end, at + MaxDistance)
        let isMemory = (compare.flags & (.MemA | .MemB)) != .Zero
        var tests    = 0_u32
        for isCommit in [false, true]
        {
            let isValue  = isCommit and tests != info.uses
            var hasFlags = isValue and (compare.op != .EqF and compare.op != .NeF)
            var isStable = not isValue
            var isMoved  = false
            for i in at + 1 until limit
            {
                let inst   = ref .insts[i]
                let isTest = (inst.op == .Branch or inst.op == .Select) and inst.form != .Count
                if isTest and not (inst.flags & .Fused) and inst.c == value
                {
                    if not hasFlags and (not isStable or (isMemory and isMoved))
                    {
                        break
                    }

                    if not isCommit
                    {
                        tests += 1
                    }
                    else if hasFlags
                    {
                        inst.form       = .SameFlags
                        inst.c          = NoValue
                        info.givesFlags = true
                        info.uses       -= 1
                    }
                    else
                    {
                        inst.flags |= .Fused
                        inst.c     = at
                    }

                    hasFlags = true
                    isMoved  = true
                }
                else if not .keepsFlags(inst)
                {
                    hasFlags = false
                }

                isStable = isStable and not .changesOperand(inst, compare)
                if not hasFlags and not isStable
                {
                    break
                }
            }

            if isCommit and not isValue
            {
                .countCopies(at, limit)
            }

            if not tests
            {
                return
            }
        }
    }

    // Makes the first tests of a variable read the flags of the comparison at `at`, which gives it a new content.
    mtd shareVariable(at, end: u32)
    {
        let compare = ref .insts[at]
        let value   = compare.dst
        if compare.op == .EqF or compare.op == .NeF
        {
            return
        }

        for i in at + 1 until end
        {
            let inst = ref .insts[i]
            if (inst.op == .Branch or inst.op == .Select) and
               inst.form == .None and
               not (inst.flags & .Fused) and
               inst.c == value
            {
                inst.form                 = .SameFlags
                inst.c                    = NoValue
                .values[value].givesFlags = true
                .values[value].uses       -= 1
            }

            if inst.dst == value or not .keepsFlags(inst)
            {
                return
            }
        }
    }

    // Counts what the comparison at `at` reads once for each of the tests that hold it.
    mtd countCopies(at, end: u32)
    {
        let compare = ref .insts[at]
        var uses: UseList
        .collectUses(compare, ref uses)
        var copies = 0_u32
        for i in at + 1 until end
        {
            let inst   = ref .insts[i]
            let isTest = inst.op == .Branch or inst.op == .Select
            if isTest and (inst.flags & .Fused) and inst.c == at
            {
                copies += 1
            }
        }

        for i in uses.count
        {
            .values[uses.items[i]].uses += copies - 1
        }

        .values[compare.dst].uses = 0
        compare.flags |= .Fused
    }

    // Returns whether the code of `inst` leaves the flags of the machine alone.
    internal mtd const keepsFlags(inst: *const Inst)->bool
    {
        switch inst.op
        {
        case .Select, .Branch: return inst.form == .SameFlags
        case .Copy, .ExtendU, .ExtendS, .Truncate: return true
        case .Load, .Store:    return inst.form != .Update and fits32(.addresses[inst.c].disp)
        case .Nop:             return not (inst.flags & .Vector)
        default:               return (inst.flags & .Fused) == .Fused
        }
    }

    // Returns whether `inst` changes what `compare` reads.
    internal mtd const changesOperand(inst, compare: *const Inst)->bool
    {
        if (traits(inst.op) & .Writes) and (compare.flags & (.MemA | .MemB))
        {
            return true
        }

        if inst.dst == NoValue
        {
            return false
        }

        var uses: UseList
        .collectUses(compare, ref uses)
        for i in uses.count
        {
            if uses.items[i] == inst.dst
            {
                return true
            }
        }

        return false
    }

    // Tests a mask or a shift against zero by testing the bits it keeps.
    //
    // The instruction at `user` holds the comparison `index`, in the block that starts at `first`.
    mtd foldMask(index, user, first: u32)
    {
        const MaxDistance = 32_u32

        let compare = ref .insts[index]
        if (compare.op != .Eq and compare.op != .Ne) or
           (compare.flags & (.ImmB | .MemA | .MemB)) != .ImmB or
           compare.form != .None
        {
            return
        }

        let mask = .onlyDef(compare.a)
        if compare.imm
        {
            // `x & 4 == 4` is `x & 4 != 0`.
            if not mask or
               mask.op != .And or
               mask.form != .None or
               not (mask.flags & .ImmB) or
               mask.imm != compare.imm or
               not Math.isPowerOf2(zeroExtend(compare.type, compare.imm))
            {
                return
            }

            compare.op  = compare.op == .Eq ? .Ne : .Eq
            compare.imm = 0
        }

        if .values[compare.a].uses != 1
        {
            return
        }

        if not mask
        {
            return
        }

        let at = .values[compare.a].lastDef - 1
        if mask.form != .None or
           mask.type != compare.type or
           mask.flags & (.MemA | .MemB) or
           at < first or
           at > user or
           user - at > MaxDistance
        {
            return
        }

        var bits = mask.imm
        var isSign: bool
        if mask.op != .And
        {
            if not (mask.flags & .ImmB) or (mask.op != .Shl and mask.op != .ShrS and mask.op != .ShrU)
            {
                return
            }

            // A signed shift also keeps the sign bit. The high half of a 64-bit mask must repeat bit 31.
            let all   = zeroExtend(mask.type, Swag.U64.Max)
            let count = cast(u32, mask.imm)
            bits   = mask.op == .Shl ? all >> count : all & (all << count)
            isSign = mask.op != .Shl and count + 1 == (8_u32 << sizeLog2(mask.type))
            if mask.type == .I32
            {
                bits = cast #bit(u64, signExtend(.I32, bits))
            }
            else if not isSign and not fits32(cast #bit(s64, bits))
            {
                return
            }
        }

        for i in at + 1 until user
        {
            if .changesOperand(ref .insts[i], mask)
            {
                return
            }
        }

        .values[compare.a].uses = 0
        .values[compare.a].defs = 0
        compare.a               = mask.a
        compare.b               = mask.b
        compare.imm             = bits
        compare.form            = .Mask
        compare.flags           = (compare.flags & ~InstFlags.ImmB) | (mask.flags & .ImmB)
        deref mask              = Inst{op: .Nop, dst: NoValue}
        if isSign
        {
            // Testing the sign itself needs no immediate mask, even for bit 63.
            let isNegative = compare.op == .Ne
            compare.op    = isNegative ? .LtS : .LeS
            compare.form  = .None
            compare.flags = isNegative ? compare.flags & ~InstFlags.Swapped : compare.flags | .Swapped
            compare.imm   = 0
        }
        else if user != index and .followsShift(compare, user, first)
        {
            .release(compare.a)
            compare.a     = NoValue
            compare.form  = .Carry
            compare.flags &= ~InstFlags.ImmB
        }
    }

    // Returns whether the bit that `compare` tests is the last one that a shift, whose flags nothing
    // changes before `user`, throws away.
    mtd const followsShift(compare: *const Inst, user, first: u32)->bool
    {
        if not (compare.flags & .ImmB)
        {
            return false
        }

        var at = user
        while at > first
        {
            at -= 1
            let inst = ref .insts[at]
            if .keepsFlags(inst) and inst.dst != compare.a
            {
                continue
            }

            let isShift = inst.op == .ShrU or inst.op == .ShrS
            return isShift and
                   inst.form != .RoundShift and
                   (inst.flags & .ImmB) and
                   inst.a == compare.a and
                   inst.dst != compare.a and
                   inst.type == compare.type and
                   zeroExtend(inst.type, compare.imm) == 1_u64 << cast(u32, inst.imm - 1)
        }

        return false
    }

    // The flags replace the other reads in an overflow calculation. Its
    // arithmetic can now take a single-use operand directly from memory.
    internal mtd foldCheckedLoad(inst: *Inst, first: u32)
    {
        if inst.flags or (inst.op != .Add and inst.op != .Sub and inst.op != .Mul) or inst.a == inst.b
        {
            return
        }

        let at      = .indexOf(inst)
        var address = .foldDelayedLoad(inst.b, inst.type, at, first, needsWork: true)
        if address == NoValue and inst.op != .Sub
        {
            address = .foldDelayedLoad(inst.a, inst.type, at, first, needsWork: true)
            if address != NoValue
            {
                inst.a = inst.b
            }
        }

        if address != NoValue
        {
            inst.b      = NoValue
            inst.c      = address
            inst.flags |= .MemB
        }
    }

    // Reads the first operand of a comparison of integers from memory.
    // The instruction at `user` holds the comparison `index`.
    mtd foldFirstLoad(index, user, first: u32)
    {
        let compare = ref .insts[index]
        if compare.flags & (.ImmB | .MemA | .MemB) or
           (traits(compare.op) & .Float) or compare.a == compare.b
        {
            return
        }

        let address = .foldDelayedLoad(compare.a, compare.type, user, first)
        if address != NoValue
        {
            compare.a      = NoValue
            compare.c      = address
            compare.flags |= .MemA
        }
    }

    // Takes the place of a local load when its only use still reads the same bytes.
    mtd foldDelayedLoad(value: u32, type: IrType, user, first: u32, needsWork = false)->u32
    {
        const MaxDistance = 32_u32
        if value == NoValue or .values[value].uses != 1
        {
            return NoValue
        }

        let load = .onlyDef(value)
        if not load
        {
            return NoValue
        }

        let at = .values[value].lastDef - 1
        if load.op != .Load or load.form != .None or load.type != type or
           at < first or at > user or user - at > MaxDistance
        {
            return NoValue
        }

        var work = 0
        for i in at + 1 until user
        {
            let between = ref .insts[i]
            if (traits(between.op) & .Writes) or .changesOperand(between, load)
            {
                return NoValue
            }

            if needsWork and not between.isFused() and
               (between.op == .Add or between.op == .Sub or between.op == .Mul or
                between.op == .And or between.op == .Or or between.op == .Xor)
            {
                work += 1
            }
        }

        // Keep a nearby load so the two operand reads can start independently.
        const MinWork = 2
        if needsWork and work < MinWork
        {
            return NoValue
        }

        let address = load.c
        .values[value].uses = 0
        .values[value].defs = 0
        deref load = Inst{op: .Nop, dst: NoValue}
        return address
    }

    mtd removeUnused()
    {
        var i = .insts.count
        while i
        {
            i -= 1
            let inst = ref .insts[i]
            if inst.dst == NoValue or .values[inst.dst].uses or not (traits(inst.op) & .Pure)
            {
                continue
            }

            if inst.op == .Select or not (inst.flags & .Fused)
            {
                .remove(inst)
            }
        }
    }

    // Finds the blocks that work on 32 bytes, and the ones that can run after them.
    mtd findWideBlocks()
    {
        .wideBlocks.clear()
        .wideBlocks.resize(.blocks.count)
        .pending.clear()
        for i in cast(u32, .blocks.count)
        {
            for at in .blocks[i].first until .blocks[i].end
            {
                let inst = ref .insts[at]
                if inst.type == .V256 or inst.op == .Packed and isWideVector(cast(u32, inst.imm))
                {
                    .addWide(i)
                    break
                }
            }
        }

        while .pending.count
        {
            let last = ref .insts[.blocks[.pending.popBack()].end - 1]
            if last.op != .Jump and last.op != .Branch
            {
                continue
            }

            .addWide(last.a)
            if last.op == .Branch
            {
                .addWide(last.b)
            }

            if last.form == .Table
            {
                let table = .tables[last.b]
                for i in table.entryCount
                {
                    .addWide(.tableEntries[table.firstEntry + i])
                }
            }
        }
    }

    mtd addWide(block: u32)
    {
        if not .wideBlocks[block]
        {
            .wideBlocks[block] = true
            .pending.add(block)
        }
    }

    // Finds the integers whose register may not be clear above their type.
    mtd findDirty()
    {
        for i in .values.count where .values[i].isParam
        {
            .values[i].dirty = true
        }

        .pending.clear()
        for i in .insts.count
        {
            let inst = ref .insts[i]
            if inst.dst == NoValue
            {
                continue
            }

            if inst.op == .Copy
            {
                .pending.add(cast(u32, i))
            }
            else if inst.op == .And or inst.op == .Or or inst.op == .Xor
            {
                if inst.type != .I32 and inst.type != .I64
                {
                    .pending.add(cast(u32, i))
                }
            }
            else if .leavesDirt(inst)
            {
                .values[inst.dst].dirty = true
            }
        }

        var changed = true
        while changed
        {
            changed = false
            for at in .pending
            {
                let inst = ref .insts[at]
                if not .values[inst.dst].dirty and .keepsDirt(inst)
                {
                    .values[inst.dst].dirty = true
                    changed = true
                }
            }
        }
    }

    // Returns whether a copy or an operation bit by bit gives what its operands have above the type.
    mtd const keepsDirt(inst: *const Inst)->bool
    {
        let isFirst  = .values[inst.a].dirty
        let isSecond = inst.flags & .ImmB ? cast #bit(s64, inst.imm) < 0
                       : inst.flags & .MemB ? true
                       : inst.b != NoValue and .values[inst.b].dirty
        if inst.form == .AndNot
        {
            return isSecond
        }

        switch inst.op
        {
        case .Copy: return isFirst
        case .And:  return isFirst and isSecond
        default:    return isFirst or isSecond
        }
    }

    mtd leavesDirt(inst: *const Inst)->bool
    {
        switch inst.op
        {
        case .Call, .CallHost, .CallIndirect, .Truncate, .FloatToIntU, .AtomicCompare: return true
        case .AtomicLoad, .MemEqual: return false
        case .Const, .Load, .ExtendU, .ShrU, .DivU, .RemU: return false
        default: break
        }

        return inst.type != .I32 and inst.type != .I64 and not (traits(inst.op) & .Compare)
    }
}
