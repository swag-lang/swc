#global #[Swag.StrictSafety]
using Core

// States what an IR operation reads, writes and may do besides computing its result.
//
// Every pass asks this table instead of listing operations, so an operation is described once.
#[Swag.EnumFlags]
enum IrTraits: u16
{
    Zero = 0
    ReadsA          // `a` is a value
    ReadsB          // `b` is a value
    ReadsImm        // `imm` is a value
    ReadsDst        // `dst` is a value the operation reads
    ReadsList       // Reads `imm` call arguments at `b`
    Writes          // `dst` is the value it writes
    Commutes        // `a` and `b` can be swapped
    Compares        // Its result is an `I8`, 0 or 1
    Ends            // Ends a block
    LoadsMemory     // Its result depends on memory
    Effect          // Must run even when its result is not used
    Divides         // Traps on some operands
}

private func buildTraits()->[#typeof(IrOp).values.count] IrTraits
{
    const Unary  = IrTraits.Writes | IrTraits.ReadsA
    const Binary = Unary | IrTraits.ReadsB

    var table: #returntype
    for op in IrOp
    {
        var traits = IrTraits.Zero
        switch op
        {
        case .Nop:                                                             break
        case .Const, .SlotAddress, .GlobalAddress, .FuncAddress, .HostAddress: traits = .Writes
        case .Copy, .Neg, .Not, .NegF, .SqrtF:                                 traits = Unary
        case .FloorF, .CeilF, .TruncF, .RoundF:                                traits = Unary
        case .CountOnes, .LeadingZeros, .TrailingZeros, .SwapBytes:            traits = Unary
        case .ExtendS, .ExtendU, .Truncate, .IntToFloatS, .IntToFloatU:        traits = Unary
        case .FloatToIntS, .FloatToIntU, .FloatToFloat, .BitCast:              traits = Unary
        case .Sub, .Shl, .ShrS, .ShrU:                                         traits = Binary
        case .AddF, .SubF, .MulF, .DivF:                                       traits = Binary
        case .Add, .Mul, .MulHigh, .And, .Or, .Xor:                            traits = Binary | IrTraits.Commutes
        case .DivS, .DivU, .RemS, .RemU:                                       traits = Binary | IrTraits.Divides
        case .Eq, .Ne, .EqF, .NeF:                                             traits = Binary | IrTraits.Compares | IrTraits.Commutes
        case .LtS, .LeS, .LtU, .LeU, .LtF, .LeF:                               traits = Binary | IrTraits.Compares
        case .MulAddF:                                                         traits = Binary | IrTraits.ReadsImm
        case .Select:                                                          traits = Binary | IrTraits.ReadsImm
        case .Load, .LoadThread:                                               traits = Unary | IrTraits.LoadsMemory
        case .MemEqual:                                                        traits = Binary | IrTraits.ReadsImm | IrTraits.LoadsMemory
        case .Store, .MemCopy:                                                 traits = IrTraits.ReadsA | IrTraits.ReadsB | IrTraits.Effect
        case .MemZero, .Prefetch:                                              traits = IrTraits.ReadsA | IrTraits.Effect
        case .Breakpoint:                                                      traits = IrTraits.Effect
        case .AtomicLoad:                                                      traits = Unary | IrTraits.LoadsMemory | IrTraits.Effect
        case .AtomicStore:                                                     traits = IrTraits.ReadsA | IrTraits.ReadsB | IrTraits.Effect
        case .AtomicAdd, .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicExchange:   traits = Binary | IrTraits.LoadsMemory | IrTraits.Effect
        case .AtomicCompare:                                                   traits = Binary | IrTraits.ReadsImm | IrTraits.LoadsMemory | IrTraits.Effect
        case .Packed:                                                          traits = Binary | IrTraits.ReadsImm
        case .Vector:                                                          traits = IrTraits.ReadsA | IrTraits.ReadsB | IrTraits.ReadsImm | IrTraits.Effect
        case .Each:                                                            traits = Binary | IrTraits.ReadsImm
        case .Extract, .Spread, .ResourceAddress:                              traits = Unary
        case .Insert, .Shuffle:                                                traits = Binary
        case .Compute:                                                         traits = IrTraits.Writes | IrTraits.ReadsList
        case .Device:                                                          traits = IrTraits.Writes | IrTraits.ReadsList | IrTraits.LoadsMemory | IrTraits.Effect
        case .Call, .CallHost:                                                 traits = IrTraits.Writes | IrTraits.ReadsList | IrTraits.Effect
        case .CallIndirect:                                                    traits = Unary | IrTraits.ReadsList | IrTraits.Effect
        case .Jump, .Trap:                                                     traits = IrTraits.Ends | IrTraits.Effect
        case .Branch:                                                          traits = IrTraits.Ends | IrTraits.Effect | IrTraits.ReadsDst
        case .Return:                                                          traits = IrTraits.Ends | IrTraits.Effect | IrTraits.ReadsA
        }

        table[cast(u8, op)] = traits
    }

    return table
}

// Tells whether `inst` is an operation on floats that [[Compiler.RoundedFloat]] or [[Compiler.RoundedEach]] marks.
#[Swag.Inline]
func isRounded(inst: *const IrInst)->bool
    => inst.op >= .AddF and inst.op <= .DivF ? inst.imm == RoundedFloat : inst.op == .Each and inst.detail & RoundedEach != 0

private const Traits: [#typeof(IrOp).values.count] IrTraits = #run buildTraits()

private const TypeSizes: [15] u8  = [0, 1, 2, 4, 8, 4, 8, 16, 32, 8, 12, 16, 8, 12, 16]
private const TypeMasks: [15] u64 = [0,
                                     0xFF,
                                     0xFFFF,
                                     0xFFFF_FFFF,
                                     0xFFFF_FFFF_FFFF_FFFF,
                                     0xFFFF_FFFF,
                                     0xFFFF_FFFF_FFFF_FFFF,
                                     0xFFFF_FFFF_FFFF_FFFF,
                                     0xFFFF_FFFF_FFFF_FFFF,
                                     0xFFFF_FFFF,
                                     0xFFFF_FFFF,
                                     0xFFFF_FFFF,
                                     0xFFFF_FFFF,
                                     0xFFFF_FFFF,
                                     0xFFFF_FFFF]

#[Swag.Inline]
{
    // Returns the traits of `op`. A `Return` reads nothing when its type is `Void`.
    func traitsOf(op: IrOp)->IrTraits
        where never writes => Traits[cast(u8, op)]

    // Returns the traits of `inst`, with the operands it really has.
    func traitsOf(inst: *const IrInst)->IrTraits
        where never writes
    {
        if inst.op == .Return and inst.type == .Void
        {
            return IrTraits.Ends | IrTraits.Effect
        }

        return Traits[cast(u8, inst.op)]
    }

    // Returns the size of a value of type `type`, in bytes.
    func sizeOf(type: IrType)->u32
        where never writes => TypeSizes[cast(u8, type)]

    // Returns the bits a value of type `type` can use.
    func maskOf(type: IrType)->u64 => TypeMasks[cast(u8, type)]

    func isInteger(type: IrType)->bool
        where never writes => type >= .I8 and type <= .I64
    func isFloat(type: IrType)->bool => type == .F32 or type == .F64
    func isVector(type: IrType)->bool
        where never writes => type >= .V128
}

// Reads `bits`, the value of an integer of type `type`, as a signed number.
#[Swag.Inline]
func signedOf(bits: u64, type: IrType)->s64
{
    let unused = 64 - sizeOf(type) * 8
    return cast #bit (s64, bits << unused) >> unused
}

// Tells whether all that `inst` changes is the variable of a ray, which no load reads.
#[Swag.Inline]
func onlyFollowsRay(inst: *const IrInst)->bool => inst.op == .Device and followsRay(deviceCallOf(inst.detail))

// Tells whether `inst` is the check of a write, which stops the program or changes nothing that it reads.
//
// What is in memory stays known after it. The stores stay on their side of it, since a program that it stops shows what was
// written before, and an access that it protects does not come before it.
#[Swag.Inline]
func onlyChecks(inst: *const IrInst)->bool => inst.op == .Call and inst.detail - #wrap GuardCall <= GuardQuery - GuardCall

// Tells whether `op` runs another function.
#[Swag.Inline]
func isCall(op: IrOp)->bool => op == .Call or op == .CallHost or op == .CallIndirect

// Tells whether `op` tests that an integer is less than another one, and not equal to it.
#[Swag.Inline]
func isIntegerLess(op: IrOp)->bool => op == .LtS or op == .LtU

// Tells whether `op` accesses memory at once, for the other threads.
#[Swag.Inline]
func isAtomic(op: IrOp)->bool => op >= .AtomicLoad and op <= .AtomicCompare

// Returns the name of an operation, of a type or of a trap, as the sources spell it.
func nameOf(op: IrOp)->string     => unwrap #typeof(IrOp).values[cast(u8, op)].name
func nameOf(type: IrType)->string => unwrap #typeof(IrType).values[cast(u8, type)].name
func nameOf(trap: IrTrap)->string => unwrap #typeof(IrTrap).values[cast(u8, trap)].name

// Visits the values that `inst` reads. `operand` points to each one, and a new value can be written there.
#[Swag.Macro]
func visitReads(function: *IrFunction, inst: *IrInst, stmt: #code(operand: *u32))
{
    let traits = traitsOf(inst)
    if traits & .ReadsA
    {
        #inject(stmt, operand = ref inst.a)
    }

    if traits & .ReadsB
    {
        #inject(stmt, operand = ref inst.b)
    }

    // Few operations read anything else.
    if traits & (.ReadsImm | .ReadsDst | .ReadsList)
    {
        if traits & .ReadsImm
        {
            var condition = cast(u32, inst.imm)
            #inject(stmt, operand = ref condition)
            inst.imm = condition
        }

        if traits & .ReadsDst
        {
            #inject(stmt, operand = ref inst.dst)
        }

        if traits & .ReadsList
        {
            for i in inst.imm
            {
                #inject(stmt, operand = ref function.arguments[inst.b + i])
            }
        }
    }
}

// Writes the code of `function` again in `code`, which is empty: `stmt` adds there what replaces each block. The instructions of
// the function stay readable until the last one.
#[Swag.Macro]
func rewriteBlocks(function: *IrFunction, code: *Array!{IrInst}, stmt: #code(block: *IrBlock, index: u64))
{
    for ref it, i in function.blocks
    {
        let first = cast(u32, code.count)
        #inject(stmt, block = it, index = i)
        deref it = IrBlock{first, cast(u32, code.count) - first}
    }

    swap(ref function.code, code)
}

// Does the same with a list of its own for the blocks, `blocks`: those of the function stay readable too. Both lists are emptied first.
#[Swag.Macro]
func rebuildBlocks(function: *IrFunction, code: *Array!{IrInst}, blocks: *Array!{IrBlock}, stmt: #code(block: *const IrBlock, index: u64))
{
    code.clear()
    blocks.clear()
    for ref it, i in function.blocks
    {
        let first = cast(u32, code.count)
        #inject(stmt, block = it, index = i)
        blocks.add(IrBlock{first, cast(u32, code.count) - first})
    }

    swap(ref function.code, code)
    swap(ref function.blocks, blocks)
}

// Visits the blocks that `inst`, the last one of its block, goes to. `target` points to each one, and another block can be
// written there. It is an instruction of the code, or one of the backend.
#[Swag.Macro]
func visitTargets!{T}(inst: *T, stmt: #code(target: *u32))
{
    if inst.op == .Jump or inst.op == .Branch
    {
        #inject(stmt, target = ref inst.a)
    }

    if inst.op == .Branch
    {
        #inject(stmt, target = ref inst.b)
    }
}

#[Swag.Inline]
{
    // Tells whether `inst` writes a value.
    func writesValue(inst: *const IrInst)->bool => traitsOf(inst.op) & .Writes and inst.dst != NoValue
}

// Ends the block that `code` holds from `first` on, whose last instruction still names the old blocks. `target` points to
// each one, for the new index to be written there.
#[Swag.Macro]
func closeBlock(code: *Array!{IrInst}, blocks: *Array!{IrBlock}, first: u32, stmt: #code(target: *u32))
{
    let last = code.backPtr()
    visitTargets(last)
    {
        #inject(stmt, target = target)
    }

    blocks.add(IrBlock{first, cast(u32, code.count) - first})
}

// Replaces the values that `inst` reads by their new names. A value of `names` without one is `NoValue`.
func renameReads(function: *IrFunction, inst: *IrInst, names: *const Array!{u32})
{
    visitReads(function, inst)
    {
        if deref operand < names.count and names[deref operand] != NoValue
        {
            deref operand = names[deref operand]
        }
    }
}

// Gives `inst`, a copy, a list of arguments of its own when it reads one.
func separateArguments(function: *IrFunction, inst: *IrInst)
    where ends function.arguments
{
    if traitsOf(inst.op) & .ReadsList
    {
        let from = inst.b
        inst.b = cast(u32, function.arguments.count)
        for i in inst.imm
        {
            let value = function.arguments[from + i]
            function.arguments.add(value)
        }
    }
}

// Tells whether a block of `loop` writes `value`.
func isWrittenIn(function: *const IrFunction, graph: *const FlowGraph, loop, value: u32)->bool
{
    for ref block, i in function.blocks where graph.isInLoop(cast(u32, i), loop)
    {
        for ref inst in function.code.toSlice()[block.first until block.first + block.count] where writesValue(inst) and inst.dst == value
        {
            return true
        }
    }

    return false
}
