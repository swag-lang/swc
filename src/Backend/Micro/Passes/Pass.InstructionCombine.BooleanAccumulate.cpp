#include "pch.h"
#include "Backend/Micro/MicroStorage.h"
#include "Backend/Micro/Passes/Pass.InstructionCombine.Internal.h"

// A boolean counted into an accumulator is added to it, not selected.
//
// `if a != b { count += 1 }` lowers its condition to a 0/1 register and
// branch simplification turns the arm into a select of `count + 1`:
//
//     B = setne ; zext B             B = setne ; zext B
//     P = setp  ; zext P             P = setp  ; zext P
//     B |= P                         B |= P
//     cmp   B, 0               ->    count += B
//     T = lea [count + 1]
//     cmovne count, T
//
// The register already holds the amount to add. The select reads it through
// a compare and carries `count` through a `lea` and a `cmov`, two dependent
// steps per arm where the addition takes one.
//
// When that boolean only says how a float compare came out, the compare
// itself can produce it. `cmpps` answers any of the sixteen ways the four
// outcomes of a comparison (greater, less, equal, unordered) can be grouped,
// as an all-ones or all-zeros lane, and that lane subtracted counts what the
// boolean added:
//
//     ucomiss a, b                   M = cmpps.neq_uq(a, b)
//     B = setne ; zext B             X = movd M
//     P = setp  ; zext P       ->    count -= X
//     B |= P
//     count += B
//
// The predicate is read from the conditions the boolean tests, outcome by
// outcome, so a NaN operand counts exactly as the flags counted it: `!=`
// answers true for it, `==` and the ordered relations false. The quiet
// predicates raise no exception the unordered compare did not.

SWC_BEGIN_NAMESPACE();

namespace InstructionCombine
{
    namespace
    {
        constexpr uint32_t K_MAX_BOOLEAN_DEPTH = 8;
        constexpr uint32_t K_MAX_FLAGS_SCAN    = 16;

        // The outcomes of an unordered float compare, one bit each.
        constexpr uint8_t K_GREATER   = 1;
        constexpr uint8_t K_LESS      = 2;
        constexpr uint8_t K_EQUAL     = 4;
        constexpr uint8_t K_UNORDERED = 8;
        constexpr uint8_t K_ALL       = K_GREATER | K_LESS | K_EQUAL | K_UNORDERED;

        // The instruction whose flags `ref` reads: the nearest flag definition
        // before it in the same straight-line run.
        MicroInstrRef flagsProducer(const Context& ctx, MicroInstrRef ref)
        {
            MicroInstrRef scanRef = ctx.previousRef(ref);
            for (uint32_t step = 0; step < K_MAX_FLAGS_SCAN && scanRef.isValid(); ++step)
            {
                const MicroInstr* scan = ctx.instruction(scanRef);
                if (!scan || scan->op == MicroInstrOpcode::Label)
                    return MicroInstrRef::invalid();
                const MicroInstrFlags flags = MicroInstr::info(scan->op).flags;
                if (flags.has(MicroInstrFlagsE::TerminatorInstruction) || flags.has(MicroInstrFlagsE::JumpInstruction) || flags.has(MicroInstrFlagsE::IsCallInstruction))
                    return MicroInstrRef::invalid();
                if (MicroPassHelpers::instructionMayDefineCpuFlags(*scan, *ctx.operands))
                    return scanRef;
                scanRef = ctx.previousRef(scanRef);
            }
            return MicroInstrRef::invalid();
        }

        // The outcomes of `ucomis a, b` for which `cond` holds. The compare
        // leaves ZF,PF,CF at 000 greater, 001 less, 100 equal, 111 unordered,
        // and clears OF and SF.
        bool floatOutcomes(uint8_t& out, MicroCond cond)
        {
            switch (cond)
            {
                case MicroCond::Equal:
                case MicroCond::Zero:
                    out = K_EQUAL | K_UNORDERED;
                    return true;
                case MicroCond::NotEqual:
                case MicroCond::NotZero:
                    out = K_GREATER | K_LESS;
                    return true;
                case MicroCond::Below:
                    out = K_LESS | K_UNORDERED;
                    return true;
                case MicroCond::AboveOrEqual:
                    out = K_GREATER | K_EQUAL;
                    return true;
                case MicroCond::BelowOrEqual:
                case MicroCond::NotAbove:
                    out = K_LESS | K_EQUAL | K_UNORDERED;
                    return true;
                case MicroCond::Above:
                    out = K_GREATER;
                    return true;
                case MicroCond::Parity:
                case MicroCond::EvenParity:
                    out = K_UNORDERED;
                    return true;
                case MicroCond::NotParity:
                case MicroCond::NotEvenParity:
                    out = K_GREATER | K_LESS | K_EQUAL;
                    return true;
                default:
                    return false;
            }
        }

        // Two conditions on the flags of the float compare (possibly the same
        // one twice) that hold together on exactly these outcomes.
        bool coverOutcomes(MicroCond& outFirst, MicroCond& outSecond, uint8_t outcomes)
        {
            static constexpr MicroCond K_CONDITIONS[] = {MicroCond::Equal, MicroCond::NotEqual, MicroCond::Below, MicroCond::AboveOrEqual, MicroCond::BelowOrEqual, MicroCond::Above, MicroCond::Parity, MicroCond::NotParity};
            for (const MicroCond first : K_CONDITIONS)
            {
                uint8_t firstOutcomes = 0;
                floatOutcomes(firstOutcomes, first);
                if (firstOutcomes & ~outcomes)
                    continue;
                for (const MicroCond second : K_CONDITIONS)
                {
                    uint8_t secondOutcomes = 0;
                    floatOutcomes(secondOutcomes, second);
                    if (!(secondOutcomes & ~outcomes) && (firstOutcomes | secondOutcomes) == outcomes)
                    {
                        outFirst  = first;
                        outSecond = second;
                        return true;
                    }
                }
            }
            return false;
        }

        // The quiet packed compare predicate that holds on exactly these
        // outcomes. All sixteen groupings have one; the constant answers are
        // left to constant folding.
        bool outcomesPredicate(uint8_t& out, uint8_t outcomes)
        {
            static constexpr uint8_t K_PREDICATES[16] = {
                0xFF, // none
                0x1E, // GT_OQ
                0x11, // LT_OQ
                0x0C, // NEQ_OQ
                0x00, // EQ_OQ
                0x1D, // GE_OQ
                0x12, // LE_OQ
                0x07, // ORD_Q
                0x03, // UNORD_Q
                0x16, // NLE_UQ
                0x19, // NGE_UQ
                0x04, // NEQ_UQ
                0x08, // EQ_UQ
                0x15, // NLT_UQ
                0x1A, // NGT_UQ
                0xFF, // all
            };
            out = K_PREDICATES[outcomes & K_ALL];
            return out != 0xFF;
        }

        // A value that is 0 or 1, and how many low bits of its register that
        // covers: 8 for a byte write, which keeps the bits above it, 64 for a
        // write of 32 bits or more, which clears them.
        struct BooleanValue
        {
            uint32_t cleanBits = 0;

            // Filled only for a boolean that reads one float compare alone.
            MicroInstrRef              cmpRef   = MicroInstrRef::invalid();
            uint8_t                    outcomes = 0;
            SmallVector<MicroInstrRef> nodes;
        };

        uint32_t cleanBitsOfWrite(MicroOpBits bits)
        {
            return getNumBits(bits) >= 32 ? 64 : (bits == MicroOpBits::B8 ? 8 : 0);
        }

        // Whether `reg`, read at `atRef`, is 0 or 1. With `float` set, the
        // value must also be built from the flags of a single float compare,
        // every step of it read once, so that a mask of that compare can
        // replace it whole; `out` then carries the outcomes it answers true for.
        bool resolveBoolean(Context& ctx, BooleanValue& out, MicroReg reg, MicroInstrRef atRef, bool fromFloat, uint32_t depth);

        bool resolveBooleanValue(Context& ctx, BooleanValue& out, const MicroSsaState::ReachingDef& def, bool fromFloat, uint32_t depth)
        {
            if (!def.valid() || depth >= K_MAX_BOOLEAN_DEPTH)
                return false;
            if (def.isPhi || !def.inst)
                return false;
            if (fromFloat && ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                return false;

            const MicroInstrOperand*        ops  = def.inst->ops(*ctx.operands);
            const MicroSsaState::ValueInfo* info = ctx.ssa->valueInfo(def.valueId);
            if (!ops || !info || ops[0].reg != info->reg)
                return false;
            if (fromFloat)
                out.nodes.push_back(def.instRef);

            switch (def.inst->op)
            {
                case MicroInstrOpcode::SetCondReg:
                {
                    out.cleanBits = 8;
                    if (!fromFloat)
                        return true;
                    const MicroInstrRef cmpRef = flagsProducer(ctx, def.instRef);
                    const MicroInstr*   cmp    = cmpRef.isValid() ? ctx.instruction(cmpRef) : nullptr;
                    if (!cmp || cmp->op != MicroInstrOpcode::CmpRegReg || (out.cmpRef.isValid() && out.cmpRef != cmpRef))
                        return false;
                    const MicroInstrOperand* cmpOps = cmp->ops(*ctx.operands);
                    if (!cmpOps || !cmpOps[0].reg.isVirtualFloat() || !cmpOps[1].reg.isVirtualFloat() ||
                        (cmpOps[2].opBits != MicroOpBits::B32 && cmpOps[2].opBits != MicroOpBits::B64))
                        return false;
                    out.cmpRef = cmpRef;
                    return floatOutcomes(out.outcomes, ops[1].cpuCond);
                }

                case MicroInstrOpcode::LoadRegImm:
                case MicroInstrOpcode::ClearReg:
                {
                    if (fromFloat)
                        return false;
                    const MicroOpBits bits = ops[1].opBits;
                    if (def.inst->op == MicroInstrOpcode::LoadRegImm && (ops[2].hasWideImmediateValue() || (ops[2].valueU64 & getBitsMask(bits)) > 1))
                        return false;
                    out.cleanBits = cleanBitsOfWrite(bits);
                    return out.cleanBits != 0;
                }

                case MicroInstrOpcode::LoadZeroExtRegReg:
                {
                    if (ops[3].opBits != MicroOpBits::B8 || !ops[1].reg.isVirtualInt() || !resolveBoolean(ctx, out, ops[1].reg, def.instRef, fromFloat, depth + 1))
                        return false;
                    out.cleanBits = cleanBitsOfWrite(ops[2].opBits);
                    return out.cleanBits != 0;
                }

                case MicroInstrOpcode::LoadRegReg:
                {
                    const MicroOpBits bits = ops[2].opBits;
                    if (!ops[1].reg.isVirtualInt() || !resolveBoolean(ctx, out, ops[1].reg, def.instRef, fromFloat, depth + 1) ||
                        out.cleanBits < getNumBits(bits))
                        return false;
                    out.cleanBits = cleanBitsOfWrite(bits);
                    return out.cleanBits != 0;
                }

                case MicroInstrOpcode::OpBinaryRegReg:
                {
                    const MicroOp     op   = ops[3].microOp;
                    const MicroOpBits bits = ops[2].opBits;
                    if ((op != MicroOp::Or && op != MicroOp::And && op != MicroOp::Xor) || !ops[1].reg.isVirtualInt() || ops[1].reg == ops[0].reg)
                        return false;

                    // The destination's previous value is the left operand.
                    if (!resolveBoolean(ctx, out, ops[0].reg, def.instRef, fromFloat, depth + 1))
                        return false;
                    BooleanValue right;
                    right.cmpRef = out.cmpRef;
                    if (!resolveBoolean(ctx, right, ops[1].reg, def.instRef, fromFloat, depth + 1))
                        return false;
                    const uint32_t leftBits     = out.cleanBits;
                    const uint8_t  leftOutcomes = out.outcomes;
                    for (const MicroInstrRef node : right.nodes)
                        out.nodes.push_back(node);

                    const uint32_t needed = bits == MicroOpBits::B8 ? 8 : 32;
                    if (leftBits < needed || right.cleanBits < needed)
                        return false;
                    out.cleanBits = cleanBitsOfWrite(bits);
                    if (op == MicroOp::Or)
                        out.outcomes = leftOutcomes | right.outcomes;
                    else if (op == MicroOp::And)
                        out.outcomes = leftOutcomes & right.outcomes;
                    else
                        out.outcomes = leftOutcomes ^ right.outcomes;
                    return out.cleanBits != 0;
                }

                default:
                    return false;
            }
        }

        bool resolveBoolean(Context& ctx, BooleanValue& out, MicroReg reg, MicroInstrRef atRef, bool fromFloat, uint32_t depth)
        {
            const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(reg, atRef);
            return resolveBooleanValue(ctx, out, def, fromFloat, depth);
        }
    }

    // A select of `count + 1` or `count - 1` on a 0/1 register being nonzero
    // adds or subtracts that register:
    //
    //     cmp B, 0 ; T = lea [count + 1] ; cmovne count, T   ->   count += B
    //
    // The addition writes the flags the select left alone, so nothing may
    // read them afterwards. A boolean byte the setcc left in its register is
    // widened first: `setcc ; movzx ; add` is still one step shorter.
    bool tryAddSelectedBoolean(Context& ctx, MicroInstrRef selectRef, const MicroInstr& selectInst)
    {
        if (ctx.isClaimed(selectRef) || !ctx.ssa)
            return false;
        const MicroInstrOperand* ops = selectInst.ops(*ctx.operands);
        if (!ops || !ops[0].reg.isVirtualInt() || !ops[1].reg.isVirtualInt() || ops[0].reg == ops[1].reg ||
            (ops[2].cpuCond != MicroCond::NotEqual && ops[2].cpuCond != MicroCond::NotZero) ||
            (ops[3].opBits != MicroOpBits::B32 && ops[3].opBits != MicroOpBits::B64))
            return false;
        const MicroReg count = ops[0].reg;
        const MicroReg step  = ops[1].reg;

        // T = lea [count +- 1], read by the select alone. A 32-bit step moved
        // whole is the 32-bit addition when the count's upper half is zero.
        const MicroSsaState::ReachingDef stepDef = ctx.ssa->reachingDef(step, selectRef);
        if (!stepDef.valid() || stepDef.isPhi || !stepDef.inst || stepDef.inst->op != MicroInstrOpcode::LoadAddrRegMem ||
            ctx.isClaimed(stepDef.instRef) || ctx.isRelocated(stepDef.instRef))
            return false;
        const MicroInstrOperand* lea = stepDef.inst->ops(*ctx.operands);
        if (!lea || lea[1].reg != count || getNumBits(lea[2].opBits) > getNumBits(ops[3].opBits))
            return false;
        const MicroOpBits bits = lea[2].opBits;
        if (bits != ops[3].opBits && (bits != MicroOpBits::B32 || !isValueZeroExtended32(ctx, ctx.ssa->reachingValueId(count, selectRef))))
            return false;
        const uint64_t offset = lea[3].valueU64 & getBitsMask(bits);
        if (offset != 1 && offset != getBitsMask(bits))
            return false;
        if (ctx.ssa->transitiveInstructionUseCount(stepDef.valueId, 2) != 1 || !ctx.ssa->sameValueAt(count, stepDef.instRef, selectRef))
            return false;

        // cmp B, 0 or test B, B, with B a 0/1 register.
        const MicroInstrRef testRef = flagsProducer(ctx, selectRef);
        const MicroInstr*   test    = testRef.isValid() ? ctx.instruction(testRef) : nullptr;
        if (!test)
            return false;
        const MicroInstrOperand* testOps = test->ops(*ctx.operands);
        if (!testOps)
            return false;
        MicroReg    boolean  = MicroReg::invalid();
        MicroOpBits testBits = MicroOpBits::Zero;
        if (test->op == MicroInstrOpcode::CmpRegImm && !testOps[2].hasWideImmediateValue() && testOps[2].valueU64 == 0)
        {
            boolean  = testOps[0].reg;
            testBits = testOps[1].opBits;
        }
        else if (test->op == MicroInstrOpcode::TestRegReg && testOps[0].reg == testOps[1].reg)
        {
            boolean  = testOps[0].reg;
            testBits = testOps[2].opBits;
        }
        if (!boolean.isVirtualInt() || boolean == count || boolean == step || !ctx.ssa->sameValueAt(boolean, testRef, selectRef))
            return false;
        BooleanValue value;
        // The test must read no bit the boolean leaves unknown.
        if (!resolveBoolean(ctx, value, boolean, testRef, false, 0) || value.cleanBits < getNumBits(testBits))
            return false;
        if (!ctx.areCpuFlagsDeadAfter(selectRef))
            return false;

        const bool widen = value.cleanBits < getNumBits(bits);
        if (widen && !ctx.ensureAvailableVirtualIntReg())
            return false;
        if (!ctx.claimAll({stepDef.instRef, selectRef}))
            return false;

        MicroReg amount = boolean;
        if (widen)
        {
            amount = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
            MicroInstrOperand extendOps[4];
            extendOps[0].reg    = amount;
            extendOps[1].reg    = boolean;
            extendOps[2].opBits = MicroOpBits::B32;
            extendOps[3].opBits = MicroOpBits::B8;
            ctx.emitInsertBefore(selectRef, MicroInstrOpcode::LoadZeroExtRegReg, extendOps);
        }

        MicroInstrOperand addOps[4];
        addOps[0].reg     = count;
        addOps[1].reg     = amount;
        addOps[2].opBits  = bits;
        addOps[3].microOp = offset == 1 ? MicroOp::Add : MicroOp::Subtract;
        ctx.emitErase(stepDef.instRef);
        ctx.emitRewrite(selectRef, MicroInstrOpcode::OpBinaryRegReg, addOps);
        return true;
    }

    // A whole 0/1 register merged from several setcc, tested against zero and
    // set again from the test, is itself:
    //
    //     B = setne ; zext ; P = setp ; zext ; B |= P
    //     cmp B, 0 ; D = setne               ->   D = B
    //
    // `count += a != b` starting from zero folds the addition away and leaves
    // this retest. A single setcc is left to the branch fusions, which fold
    // its byte back onto the flags it read.
    bool tryForwardMergedBooleanRetest(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (ctx.isClaimed(cmpRef) || !ctx.ssa)
            return false;
        const MicroInstrOperand* cmp = cmpInst.ops(*ctx.operands);
        if (!cmp || !cmp[0].reg.isVirtualInt() || cmp[2].hasWideImmediateValue() || cmp[2].valueU64 != 0)
            return false;
        const MicroInstrRef      setRef = ctx.nextRef(cmpRef);
        const MicroInstr*        set    = setRef.isValid() ? ctx.instruction(setRef) : nullptr;
        const MicroInstrOperand* setOps = set ? set->ops(*ctx.operands) : nullptr;
        if (!set || set->op != MicroInstrOpcode::SetCondReg || !setOps || !setOps[0].reg.isVirtualInt() ||
            (setOps[1].cpuCond != MicroCond::NotEqual && setOps[1].cpuCond != MicroCond::NotZero) ||
            ctx.isClaimed(setRef) || ctx.isRelocated(setRef) || !ctx.areCpuFlagsDeadAfter(setRef))
            return false;

        const MicroSsaState::ReachingDef tested = ctx.ssa->reachingDef(cmp[0].reg, cmpRef);
        if (!tested.valid() || tested.isPhi || !tested.inst || tested.inst->op != MicroInstrOpcode::OpBinaryRegReg)
            return false;
        BooleanValue value;
        if (!resolveBooleanValue(ctx, value, tested, false, 0) || value.cleanBits < 32 || !ctx.claimAll({cmpRef, setRef}))
            return false;

        ctx.emitErase(cmpRef);
        if (setOps[0].reg == cmp[0].reg)
        {
            ctx.emitErase(setRef);
            return true;
        }
        MicroInstrOperand copyOps[3];
        copyOps[0].reg    = setOps[0].reg;
        copyOps[1].reg    = cmp[0].reg;
        copyOps[2].opBits = MicroOpBits::B8;
        ctx.emitRewrite(setRef, MicroInstrOpcode::LoadRegReg, copyOps);
        return true;
    }

    // A byte zero-extension of a register that already holds 0 or 1 in full
    // changes nothing: `B |= P ; zext B` after two widened setcc.
    bool tryDropBooleanZeroExtend(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;
        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || !ops[0].reg.isVirtualInt() || !ops[1].reg.isVirtualInt() || ops[3].opBits != MicroOpBits::B8 ||
            (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64))
            return false;
        const MicroSsaState::ReachingDef source = ctx.ssa->reachingDef(ops[1].reg, ref);
        if (!source.valid() || source.isPhi || !source.inst || source.inst->op != MicroInstrOpcode::OpBinaryRegReg)
            return false;
        BooleanValue value;
        if (!resolveBooleanValue(ctx, value, source, false, 0) || value.cleanBits < 64 || !ctx.claimAll({ref}))
            return false;
        if (ops[0].reg == ops[1].reg)
        {
            ctx.emitErase(ref);
            return true;
        }
        MicroInstrOperand copyOps[3];
        copyOps[0].reg    = ops[0].reg;
        copyOps[1].reg    = ops[1].reg;
        copyOps[2].opBits = MicroOpBits::B64;
        ctx.emitRewrite(ref, MicroInstrOpcode::LoadRegReg, copyOps);
        return true;
    }

    // A select on a boolean built from one float compare reads the compare's
    // flags instead, one conditional move per condition the boolean joined:
    //
    //     ucomisd a, b                         ucomisd a, b
    //     B = setne ; zext ; P = setp ; zext   cmovne  x, y
    //     B |= P                         ->    cmovp   x, y
    //     cmp B, 0
    //     cmovne x, y
    //
    // The compare that tested the boolean compares the floats again, and the
    // first one falls to dead-code elimination with the boolean. When the
    // outcomes that keep the old value are the ones two conditions cover, as
    // `a != b ? x : y` keeps it on `==`, the select builds its result from the
    // other value instead:
    //
    //     R = y ; cmovne R, x ; cmovp R, x ; x = R
    bool trySelectOnFloatCompareFlags(Context& ctx, MicroInstrRef selectRef, const MicroInstr& selectInst)
    {
        if (ctx.isClaimed(selectRef) || !ctx.ssa)
            return false;
        const MicroInstrOperand* ops = selectInst.ops(*ctx.operands);
        if (!ops || !ops[0].reg.isVirtualInt() || !ops[1].reg.isVirtualInt() || ops[0].reg == ops[1].reg ||
            (ops[3].opBits != MicroOpBits::B32 && ops[3].opBits != MicroOpBits::B64))
            return false;
        const MicroCond cond = ops[2].cpuCond;
        if (cond != MicroCond::NotEqual && cond != MicroCond::NotZero && cond != MicroCond::Equal && cond != MicroCond::Zero)
            return false;
        const MicroReg    kept   = ops[0].reg;
        const MicroReg    chosen = ops[1].reg;
        const MicroOpBits bits   = ops[3].opBits;

        // A count of the outcomes is the compare mask's to add, in fewer steps.
        const MicroSsaState::ReachingDef chosenDef = ctx.ssa->reachingDef(chosen, selectRef);
        if (chosenDef.valid() && !chosenDef.isPhi && chosenDef.inst && chosenDef.inst->op == MicroInstrOpcode::LoadAddrRegMem)
        {
            const MicroInstrOperand* lea = chosenDef.inst->ops(*ctx.operands);
            if (lea && lea[1].reg == kept)
                return false;
        }

        const MicroInstrRef testRef = flagsProducer(ctx, selectRef);
        const MicroInstr*   test    = testRef.isValid() ? ctx.instruction(testRef) : nullptr;
        if (!test || ctx.isClaimed(testRef))
            return false;
        const MicroInstrOperand* testOps = test->ops(*ctx.operands);
        if (!testOps)
            return false;
        MicroReg    boolean  = MicroReg::invalid();
        MicroOpBits testBits = MicroOpBits::Zero;
        if (test->op == MicroInstrOpcode::CmpRegImm && !testOps[2].hasWideImmediateValue() && testOps[2].valueU64 == 0)
        {
            boolean  = testOps[0].reg;
            testBits = testOps[1].opBits;
        }
        else if (test->op == MicroInstrOpcode::TestRegReg && testOps[0].reg == testOps[1].reg)
        {
            boolean  = testOps[0].reg;
            testBits = testOps[2].opBits;
        }
        if (!boolean.isVirtualInt())
            return false;

        BooleanValue value;
        if (!resolveBoolean(ctx, value, boolean, testRef, true, 0) || value.cleanBits < getNumBits(testBits))
            return false;

        // The outcomes that move the chosen value in, and two conditions
        // covering them or the outcomes that keep the old one.
        const bool    onTrue = cond == MicroCond::NotEqual || cond == MicroCond::NotZero;
        const uint8_t moving = onTrue ? value.outcomes : static_cast<uint8_t>(~value.outcomes & K_ALL);
        if (moving == 0 || moving == K_ALL)
            return false;
        MicroCond  first   = MicroCond::Unconditional;
        MicroCond  second  = MicroCond::Unconditional;
        const bool inPlace = coverOutcomes(first, second, moving);
        if (!inPlace && !coverOutcomes(first, second, static_cast<uint8_t>(~moving & K_ALL)))
            return false;

        // The floats are compared again where the boolean was tested, so they
        // must still hold their values there, and the select must be the only
        // reader of that test.
        const MicroInstrOperand* cmpOps = ctx.operandsFor(value.cmpRef);
        const MicroReg           left   = cmpOps[0].reg;
        const MicroReg           right  = cmpOps[1].reg;
        const MicroOpBits        lane   = cmpOps[2].opBits;
        if (!ctx.ssa->sameValueAt(left, value.cmpRef, testRef) || !ctx.ssa->sameValueAt(right, value.cmpRef, testRef))
            return false;
        for (MicroInstrRef scanRef = ctx.nextRef(testRef); scanRef.isValid() && scanRef != selectRef; scanRef = ctx.nextRef(scanRef))
        {
            const MicroInstr* scan = ctx.instruction(scanRef);
            if (!scan || MicroInstr::info(scan->op).flags.has(MicroInstrFlagsE::UsesCpuFlags))
                return false;
        }
        if (!ctx.areCpuFlagsDeadAfter(selectRef))
            return false;

        const MicroInstrRef nextRef = ctx.nextRef(selectRef);
        if (!inPlace && (!nextRef.isValid() || ctx.isClaimed(nextRef) || ctx.isRelocated(nextRef) || !ctx.ensureAvailableVirtualIntReg()))
            return false;
        value.nodes.push_back(testRef);
        value.nodes.push_back(selectRef);
        if (!inPlace)
            value.nodes.push_back(nextRef);
        if (!ctx.claimAll(std::span<const MicroInstrRef>(value.nodes.data(), value.nodes.size())))
            return false;

        MicroInstrOperand compareOps[3];
        compareOps[0].reg    = left;
        compareOps[1].reg    = right;
        compareOps[2].opBits = lane;
        ctx.emitRewrite(testRef, MicroInstrOpcode::CmpRegReg, compareOps);

        const MicroReg    result   = inPlace ? kept : MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
        const MicroReg    incoming = inPlace ? chosen : kept;
        MicroInstrOperand selectOps[4];
        selectOps[0].reg    = result;
        selectOps[1].reg    = incoming;
        selectOps[3].opBits = bits;
        if (!inPlace)
        {
            MicroInstrOperand copyOps[3];
            copyOps[0].reg    = result;
            copyOps[1].reg    = chosen;
            copyOps[2].opBits = bits;
            ctx.emitInsertBefore(selectRef, MicroInstrOpcode::LoadRegReg, copyOps);
        }
        if (first != second)
        {
            selectOps[2].cpuCond = first;
            ctx.emitInsertBefore(selectRef, MicroInstrOpcode::LoadCondRegReg, selectOps);
        }
        selectOps[2].cpuCond = second;
        ctx.emitRewrite(selectRef, MicroInstrOpcode::LoadCondRegReg, selectOps);
        if (!inPlace)
        {
            MicroInstrOperand copyOps[3];
            copyOps[0].reg    = kept;
            copyOps[1].reg    = result;
            copyOps[2].opBits = bits;
            ctx.emitInsertBefore(nextRef, MicroInstrOpcode::LoadRegReg, copyOps);
        }
        return true;
    }

    // A 0/1 register built from one float compare and added to (or subtracted
    // from) an accumulator is that compare's mask subtracted (or added).
    bool tryAccumulateFloatCompareMask(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;
        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || (ops[3].microOp != MicroOp::Add && ops[3].microOp != MicroOp::Subtract) ||
            (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64) ||
            !ops[0].reg.isVirtualInt() || !ops[1].reg.isVirtualInt() || ops[0].reg == ops[1].reg)
            return false;
        const MicroReg    count = ops[0].reg;
        const MicroReg    added = ops[1].reg;
        const MicroOpBits bits  = ops[2].opBits;

        // Only a register a boolean step wrote can qualify; look no further otherwise.
        const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(added, ref);
        if (!def.valid() || def.isPhi || !def.inst ||
            (def.inst->op != MicroInstrOpcode::LoadZeroExtRegReg && def.inst->op != MicroInstrOpcode::OpBinaryRegReg))
            return false;

        BooleanValue value;
        if (!resolveBooleanValue(ctx, value, def, true, 0) || value.cleanBits < getNumBits(bits))
            return false;
        uint8_t predicate = 0;
        if (!outcomesPredicate(predicate, value.outcomes))
            return false;

        const MicroInstrOperand* cmpOps = ctx.operandsFor(value.cmpRef);
        const MicroReg           left   = cmpOps[0].reg;
        const MicroReg           right  = cmpOps[1].reg;
        const MicroOpBits        lane   = cmpOps[2].opBits;
        if (!ctx.ssa->sameValueAt(left, value.cmpRef, ref) || !ctx.ssa->sameValueAt(right, value.cmpRef, ref))
            return false;
        if (!ctx.areCpuFlagsDeadAfter(ref))
            return false;

        ctx.ensureVirtualIndices();
        if (ctx.nextVirtualIntRegIndex >= MicroReg::K_MAX_INDEX || ctx.nextVirtualFloatRegIndex >= MicroReg::K_MAX_INDEX)
            return false;
        value.nodes.push_back(ref);
        if (!ctx.claimAll(std::span<const MicroInstrRef>(value.nodes.data(), value.nodes.size())))
            return false;

        const MicroReg mask = MicroReg::virtualFloatReg(ctx.nextVirtualFloatRegIndex++);
        const MicroReg ones = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);

        MicroInstrOperand compareOps[6];
        compareOps[0].reg      = mask;
        compareOps[1].reg      = left;
        compareOps[2].reg      = right;
        compareOps[3].opBits   = MicroOpBits::B128;
        compareOps[4].microOp  = lane == MicroOpBits::B32 ? MicroOp::VecCmpF32 : MicroOp::VecCmpF64;
        compareOps[5].valueU64 = predicate;
        ctx.emitInsertBefore(ref, MicroInstrOpcode::OpTernaryRegRegRegImm, compareOps);

        // A lane narrower than the accumulator is sign-extended to all ones.
        const MicroOpBits moved = getNumBits(lane) < getNumBits(bits) ? lane : bits;
        MicroInstrOperand moveOps[3];
        moveOps[0].reg    = ones;
        moveOps[1].reg    = mask;
        moveOps[2].opBits = moved;
        ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadRegReg, moveOps);
        if (moved != bits)
        {
            MicroInstrOperand extendOps[4];
            extendOps[0].reg    = ones;
            extendOps[1].reg    = ones;
            extendOps[2].opBits = bits;
            extendOps[3].opBits = moved;
            ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadSignedExtRegReg, extendOps);
        }

        MicroInstrOperand accumulateOps[4];
        accumulateOps[0].reg     = count;
        accumulateOps[1].reg     = ones;
        accumulateOps[2].opBits  = bits;
        accumulateOps[3].microOp = ops[3].microOp == MicroOp::Add ? MicroOp::Subtract : MicroOp::Add;
        ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegReg, accumulateOps);
        return true;
    }
}

SWC_END_NAMESPACE();
