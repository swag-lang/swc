#global internal
#global namespace X64

using Core

// Tells when a flag test holds. A float comparison also needs the parity flag, set by a NaN.
struct FlagTest
{
    cond:   Cond
    parity: ParityRule
}

// Holds the code of the comparison that the branch at the end of `block` tests.
struct TestCode
{
    block: u32 = NoValue
    count: u32
    bytes: [MaxTestBytes] u8
}

private const MaxTestBytes = 8_u32

enum ParityRule: u8
{
    Ignored
    AndClear     // `cond` and no parity
    OrSet        // `cond` or parity
}

// Compares two values, and keeps the result, counts it, or chooses between two values by the flags of the processor.
private impl Emitter
{
    func invertTest(test: FlagTest)->FlagTest
    {
        switch test.parity
        {
        case .Ignored:  return {invert(test.cond), .Ignored}
        case .AndClear: return {invert(test.cond), .OrSet}
        case .OrSet:    return {invert(test.cond), .AndClear}
        }
    }

    // Writes comparison `inst` and returns the flags that tell its result. An equality of floats swaps its operands when
    // `isReversed` is set.
    mtd emitCompare(inst: *const Inst, isReversed = false)->FlagTest
    {
        const LastImmediates: [4] s32 = [0x7F, 0x7FFF, 0x7FFF_FFFF, 0x7FFF_FFFF]

        if traits(inst.op) & .Float
        {
            return .emitCompareFloat(inst, isReversed)
        }

        if inst.form == .Carry
        {
            return FlagTest{inst.op == .Ne ? .Below : .AboveEqual, .Ignored}
        }

        if inst.form == .Overflow
        {
            return FlagTest{inst.op == .Ne ? .Overflow : .NoOverflow, .Ignored}
        }

        if inst.form == .Bit
        {
            .asm.testBit(sizeLog2(inst.type), .registerOf(inst.a, R10), .registerOf(inst.b, R11))
            return FlagTest{inst.op == .Ne ? .Below : .AboveEqual, .Ignored}
        }

        if .isCarryTest(inst)
        {
            return FlagTest{.Below, .Ignored}
        }

        let size = sizeLog2(inst.type)
        let swap = (inst.flags & .Swapped) == .Swapped
        var left = (inst.flags & .MemA) ? memOperand(.addressOf(inst.c)) : .source(inst.a, R10)
        if inst.flags & .ImmB
        {
            // A register can use test against itself for zero.
            if not inst.imm and not (inst.flags & .MemA)
            {
                left = .kept(left, inst.a)
            }

            let imm = cast(s32, cast #bit(s64, inst.imm))
            if inst.form == .None and
               inst.op == (swap ? .LtU : .LeU) and
               imm >= 0 and
               imm != 0x7F and
               imm != LastImmediates[size]
            {
                // `x <= 9` is `x < 10`, which only reads the carry: a select or a truth value then costs one step less.
                .asm.compareImm(size, left, imm + 1)
                return FlagTest{swap ? .AboveEqual : .Below, .Ignored}
            }

            if inst.form == .Mask
            {
                .asm.testImm(size, .registerOf(inst.a, R10), imm)
            }
            else if not imm and left.reg != NoReg
            {
                // Only the sign flag matters for a comparison with zero, even when the sum overflowed.
                if size == .zeroSize and
                   inst.op == (swap ? .LeS : .LtS) and
                   .hasZeroFlag(inst.a, left.reg)
                {
                    return FlagTest{swap ? .NoSign : .Sign, .Ignored}
                }

                let isEquality = inst.op == .Eq or inst.op == .Ne
                if not isEquality or not .hasZeroFlag(inst.a, left.reg)
                {
                    .asm.testSelf(size, left.reg)
                }
            }
            else
            {
                .asm.compareImm(size, left, imm)
            }
        }
        else if inst.form == .Mask
        {
            .asm.testBoth(size, .registerOf(inst.a, R10), .registerOf(inst.b, R11))
        }
        else if inst.flags & .MemA
        {
            // The address needs r11 at most, once it is known.
            .asm.compareStore(size, left.mem, .registerOf(inst.b, R10))
        }
        else
        {
            var right = .second(inst)
            left = .kept(left, inst.a)
            if left.reg != NoReg and not (inst.flags & .MemB)
            {
                right = .kept(right, inst.b)
            }

            if left.reg == NoReg and right.reg != NoReg
            {
                .asm.compareStore(size, left.mem, right.reg)
            }
            else
            {
                if left.reg == NoReg
                {
                    .load(R10, inst.a)
                    left = regOperand(R10)
                }

                .asm.compare(size, left.reg, right)
            }
        }

        return FlagTest{swap ? swappedCond(inst.op) : condOf(inst.op), .Ignored}
    }

    func condOf(op: IrOp)->Cond
    {
        switch op
        {
        case .Eq:  return .Equal
        case .Ne:  return .NotEqual
        case .LtS: return .Less
        case .LeS: return .LessEqual
        case .LtU: return .Below
        default:   return .BelowEqual
        }
    }

    func swappedCond(op: IrOp)->Cond
    {
        switch op
        {
        case .Eq:  return .Equal
        case .Ne:  return .NotEqual
        case .LtS: return .Greater
        case .LeS: return .GreaterEqual
        case .LtU: return .Above
        default:   return .AboveEqual
        }
    }

    mtd emitCompareFloat(inst: *const Inst, isReversed: bool)->FlagTest
    {
        let double  = inst.type == .F64
        let scratch = .abi.floatScratch
        if inst.op == .LtF or inst.op == .LeF
        {
            // `a < b` is `b` above `a`, which a NaN never makes true.
            let left  = (inst.flags & .MemA) ? memOperand(.addressOf(inst.c)) : .source(inst.a, scratch)
            var right = .body.values[inst.b].remat ? NoReg : .regOf(inst.b)
            if right == NoReg
            {
                right = scratch + 1
                .load(right, inst.b)
            }

            .asm.ucomis(double, right, left)
            return FlagTest{inst.op == .LtF ? .Above : .AboveEqual, .Ignored}
        }

        let right = .second(inst)
        var left  = .body.values[inst.a].remat ? NoReg : .regOf(inst.a)
        if left == NoReg
        {
            left = scratch
            .load(left, inst.a)
        }

        if isReversed
        {
            .asm.ucomis(double, right.reg, regOperand(left))
        }
        else
        {
            .asm.ucomis(double, left, right)
        }

        return inst.op == .EqF ? FlagTest{.Equal, .AndClear} : FlagTest{.NotEqual, .OrSet}
    }

    // Forgets the comparison written since `start` when the only branch that leads to its block did the same one.
    //
    // The code of both must be equal, so the flags are. `a < b` before `a == b` only takes one comparison then.
    mtd reuseTest(inst: *const Inst, start: u32)
    {
        let compare = ref .body.insts[inst.c]
        let count   = .asm.size() - start
        if .isCopying or
           compare.flags & (.MemA | .MemB) or
           count == 0 or
           count > MaxTestBytes or
           not .isInRegister(compare.a) or
           not (compare.flags & .ImmB) and
           not .isInRegister(compare.b)
        {
            return
        }

        // A copy of the previous branch can come just after an operation that gives the zero flag, and compare nothing.
        if compare.flags & .ImmB and not compare.imm
        {
            return
        }

        var code: TestCode
        code.block = .block
        code.count = count
        Memory.copy(ref code.bytes[0], .asm.code.storage() + start, count)
        if start == .labels[.block] and
           count == .tested.count and
           Memory.compare(ref code.bytes[0], ref .tested.bytes[0], count) == 0 and
           .onlyFollows(.block, .tested.block)
        {
            .asm.truncate(start, .asm.fixups.count)
        }

        if inst.op == .Branch
        {
            .tested = code
        }
    }

    // Tells whether the branch at the end of `previous` is the only way to `block`.
    mtd onlyFollows(block, previous: u32)->bool
    {
        let branch = ref .body.insts[.body.blocks[previous].end - 1]
        if branch.op != .Branch or (branch.a == block) == (branch.b == block)
        {
            return false
        }

        if .arrivals.isEmpty()
        {
            .arrivals.resize(.body.blocks.count)
            .arrivals[0] = 1
            for ref it in .body.blocks
            {
                let last = ref .body.insts[it.end - 1]

                // The default edge of a table goes to last.a, outside its entries.
                if last.op == .Branch or last.op == .Jump
                {
                    .arrivals[last.a] += 1
                }

                if last.op == .Branch
                {
                    .arrivals[last.b] += 1
                }
            }

            for target in .body.tableEntries
            {
                .arrivals[target] += 1
            }
        }

        return .arrivals[block] == 1
    }

    // Tells whether a block after the equality that `branch` tests starts by asking which float is the smallest. The
    // machine compares the second one with the first for this, so the equality does it too.
    mtd const isReversed(branch: *const Inst)->bool
    {
        const MaxDistance = 4_u32

        let equality = ref .body.insts[branch.c]
        if (equality.op != .EqF and equality.op != .NeF) or equality.flags & (.MemA | .MemB)
        {
            return false
        }

        for target in [branch.a, branch.b]
        {
            let block = ref .body.blocks[target]
            if block.predecessors != 1
            {
                continue
            }

            for at in block.first until Math.min(block.end, block.first + MaxDistance)
            {
                let inst = ref .body.insts[at]
                if (inst.op != .Select and inst.op != .Branch) or not (inst.flags & .Fused)
                {
                    continue
                }

                let order = ref .body.insts[inst.c]
                if (order.op == .LtF or order.op == .LeF) and
                   not (order.flags & (.MemA | .MemB)) and
                   order.a == equality.a and
                   order.b == equality.b
                {
                    return .isInRegister(order.a) and .isInRegister(order.b)
                }

                break
            }
        }

        return false
    }

    // Writes the test of the condition of a `Branch` or of a `Select`.
    mtd emitCondition(inst: *const Inst)->FlagTest
    {
        var test = FlagTest{.NotEqual, .Ignored}
        if inst.form == .SameFlags
        {
            test = .flags
        }
        else if inst.flags & .Fused
        {
            let start = .asm.size()
            test   = .emitCompare(ref .body.insts[inst.c], inst.op == .Branch and .isReversed(inst))
            .flags = test
            .reuseTest(inst, start)
        }
        else if inst.c == .equalValue
        {
            test        = FlagTest{inst.form == .Count ? .Below : .Equal, .Ignored}
            .equalValue = NoValue
        }
        else
        {
            let value = .source(inst.c, R10)
            if value.reg != NoReg
            {
                if not .hasZeroFlag(inst.c, value.reg)
                {
                    .asm.testSelf(0, value.reg)
                }
            }
            else
            {
                .asm.compareImm(0, value, 0)
            }
        }

        return (inst.flags & .Invert) ? invertTest(test) : test
    }

    // Writes a comparison whose result is kept as a value.
    mtd emitTruth(inst: *const Inst)
    {
        let dst = .regOf(inst.dst)
        if dst != NoReg and
           not .readsPlace(inst, dst) and
           not (traits(inst.op) & .Float) and
           not .isCarryTest(inst)
        {
            .asm.movImm(dst, 0)
            .flags = .emitCompare(inst)
            .asm.setcc(.flags.cond, dst)
            return
        }

        let test   = .emitCompare(inst)
        let target = .intTarget(inst.dst)
        .flags = test
        .asm.setcc(test.cond, target)
        if test.parity != .Ignored
        {
            let isAnd = test.parity == .AndClear
            .asm.setcc(isAnd ? .NoParity : .Parity, R11)
            .asm.alu(isAnd ? .And : .Or, false, target, regOperand(R11))
        }

        .asm.extend(false, 0, false, target, regOperand(target))
        .storePlace(inst.dst, target)
    }

    // Returns whether `inst` reads a value that lives in `reg`.
    mtd const readsPlace(inst: *const Inst, reg: Reg)->bool
    {
        var uses: UseList
        .body.collectUses(inst, ref uses)
        for i in uses.count
        {
            if .allocator.places[uses.items[i]] == reg
            {
                return true
            }
        }

        return false
    }

    // Adds a condition to an integer.
    mtd emitCount(inst: *const Inst)
    {
        let wide       = inst.type == .I64
        let target     = .intTarget(inst.dst)
        let isInverted = (inst.flags & .Invert) == .Invert
        if inst.flags & .Fused or inst.c == .equalValue
        {
            let test = .emitCondition(inst)
            if target != .regOf(inst.b)
            {
                .load(target, inst.b)
            }

            if test.cond == .Below
            {
                .asm.aluImm(.Adc, wide, regOperand(target), 0)
            }
            else if test.cond == .AboveEqual
            {
                .asm.aluImm(.Sbb, wide, regOperand(target), -1)
            }
            else
            {
                .asm.setcc(test.cond, R11)
                .asm.extend(false, 0, false, R11, regOperand(R11))
                .asm.alu(.Add, wide, target, regOperand(R11))
            }

            .storePlace(inst.dst, target)
            return
        }

        // The truth value fills its register, unless something else left bits there.
        let truth = .registerOf(inst.c, R11)
        if isInverted
        {
            // The carry tells that it is zero.
            .asm.compareImm(0, regOperand(truth), 1)
            .load(target, inst.b)
            .asm.aluImm(.Adc, wide, regOperand(target), 0)
            .storePlace(inst.dst, target)
            return
        }

        if .body.values[inst.c].dirty
        {
            .asm.extend(false, 0, false, R11, regOperand(truth))
        }

        let added = .body.values[inst.c].dirty ? R11 : truth
        if added == target
        {
            .asm.alu(.Add, wide, target, .source(inst.b, R10))
        }
        else
        {
            .load(target, inst.b)
            .asm.alu(.Add, wide, target, regOperand(added))
        }

        .storePlace(inst.dst, target)
    }

    mtd emitSelect(inst: *const Inst, at: u32)
    {
        if inst.form == .Count
        {
            .emitCount(inst)
            return
        }

        if isFloat(inst.type)
        {
            if not .emitMaskedSelect(inst, at)
            {
                .emitSelectFloat(inst, .emitCondition(inst))
            }

            return
        }

        var test = .emitCondition(inst)

        // A selection between zero and one needs no constants in
        // registers. Neither instruction disturbs a following test.
        var yes, no: u64
        if test.parity == .Ignored and
           .body.constantOf(inst.a, ref yes) and
           .body.constantOf(inst.b, ref no) and
           ((yes == 1 and no == 0) or (yes == 0 and no == 1))
        {
            let target = .intTarget(inst.dst)
            .asm.setcc(yes == 1 ? test.cond : invertTest(test).cond, target)
            .asm.extend(false, 0, false, target, regOperand(target))
            .storePlace(inst.dst, target)
            return
        }

        // A test that needs both flags is false when either move applies.
        var chosen = inst.a
        var other  = inst.b
        if test.parity == .AndClear
        {
            test   = invertTest(test)
            chosen = inst.b
            other  = inst.a
        }

        let wide  = inst.type == .I64
        let dst   = .regOf(inst.dst)
        var from  = chosen
        var start = other
        if test.parity == .Ignored and dst != NoReg and .livesIn(chosen, dst)
        {
            test  = invertTest(test)
            from  = other
            start = chosen
        }

        let right  = .source(from, R11)
        let target = dst == NoReg or right.reg == dst ? R10 : dst
        .load(target, start)
        .asm.cmov(test.cond, wide, target, right)
        if test.parity == .OrSet
        {
            .asm.cmov(.Parity, wide, target, right)
        }

        .storePlace(inst.dst, target)
    }

    #[Swag.Inline]
    mtd const livesIn(value: u32, reg: Reg)->bool => .allocator.places[value] == reg and not .body.values[value].remat

    // Chooses between two floats without a jump, when the condition compares floats of the same type.
    mtd emitMaskedSelect(inst: *const Inst, at: u32)->bool
    {
        if inst.form == .SameFlags or not (inst.flags & .Fused)
        {
            return false
        }

        let compare = ref .body.insts[inst.c]
        if not (traits(compare.op) & .Float) or compare.type != inst.type
        {
            return false
        }

        // The scratch registers hold the mask and one value.
        let double     = inst.type == .F64
        let scratch    = .abi.floatScratch
        let target     = .floatTarget(inst.dst)
        let isInverted = (inst.flags & .Invert) == .Invert
        let yes        = isInverted ? inst.b : inst.a
        let no         = isInverted ? inst.a : inst.b
        let isPlain    = not (compare.flags & (.MemA | .MemB))
        let isMin      = yes == compare.a and no == compare.b
        let isMax      = yes == compare.b and no == compare.a
        let isExtreme  = compare.op == .LtF and isPlain and (isMin or isMax)
        if not isExtreme and not .isInRegister(yes) and not .isInRegister(no)
        {
            return false
        }

        // Another test can read the flags of this one. `at` is not in the block that is copied.
        if .isCopying or .sharesFlags(at)
        {
            discard .emitCondition(inst)
        }

        // `a < b ? a : b` is the minimum of the machine, which gives its second operand with a NaN or two
        // zeros. The maximum does the same for `b > a ? b : a`.
        if isExtreme
        {
            let left = .registerOf(yes, scratch)
            .asm.scalar(double, isMin ? 0x5D : 0x5F, target, left, .source(no, scratch + 1))
            .storePlace(inst.dst, target)
            return true
        }

        // Fill the scratch register with ones or zeros, then take the bits of either value.
        var code: u8
        switch compare.op
        {
        case .EqF: code = 0
        case .NeF: code = 4
        case .LtF: code = 1
        default:   code = 2
        }

        var left = scratch
        if compare.flags & .MemA
        {
            .asm.movFloat(double, scratch, memOperand(.addressOf(compare.c)))
        }
        else
        {
            left = .registerOf(compare.a, scratch)
        }

        let right = (compare.flags & .MemB) ? memOperand(.addressOf(compare.c)) : .source(compare.b, scratch + 1)
        .asm.vex(false, double ? .PF2 : .PF3, .Op0F, 0xC2, scratch, left, right, trail: 1)
        .asm.byte(code)
        let first  = .registerOf(no, scratch + 1)
        let second = .registerOf(yes, scratch + 1)
        .asm.vex(false, .P66, .Op0F3A, double ? 0x4B : 0x4A, target, first, regOperand(second))
        .asm.byte((scratch - FirstXmm) << 4)
        .storePlace(inst.dst, target)
        return true
    }

    mtd const isInRegister(value: u32)->bool => not .body.values[value].remat and .regOf(value) != NoReg

    // Returns whether an instruction after `at` reads the flags that the one there tests.
    mtd const sharesFlags(at: u32)->bool
    {
        const MaxDistance = 8_u32

        let end = .body.blocks[.block].end
        for i in at + 1 until Math.min(end, at + 1 + MaxDistance)
        {
            let next = ref .body.insts[i]
            if (next.op == .Select or next.op == .Branch) and next.form == .SameFlags
            {
                return true
            }

            if not .body.keepsFlags(next)
            {
                return false
            }
        }

        return true
    }

    mtd emitSelectFloat(inst: *const Inst, test: FlagTest)
    {
        let dst      = .regOf(inst.dst)
        let isSecond = dst != NoReg and .livesIn(inst.b, dst)
        let target   = isSecond ? .abi.floatScratch : .floatTarget(inst.dst)

        // Load the first value, and the second over it when the test fails.
        .load(target, inst.a)
        switch test.parity
        {
        case .Ignored:
            let done = .asm.skipIf(test.cond)
            .load(target, inst.b)
            .asm.bind(done)

        case .OrSet:
            let done = .asm.skipIf(test.cond)
            let nan  = .asm.skipIf(.Parity)
            .load(target, inst.b)
            .asm.bind(done)
            .asm.bind(nan)

        case .AndClear:
            let nan  = .asm.skipIf(.Parity)
            let done = .asm.skipIf(test.cond)
            .asm.bind(nan)
            .load(target, inst.b)
            .asm.bind(done)
        }

        .storePlace(inst.dst, target)
    }
}
