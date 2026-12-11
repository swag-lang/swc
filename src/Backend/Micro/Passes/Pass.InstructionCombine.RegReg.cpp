#include "pch.h"
#include "Backend/Encoder/Immediate.X64.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroStorage.h"
#include "Backend/Micro/Passes/Pass.InstructionCombine.Internal.h"

// OpBinaryRegReg combiner: idempotent self-ops (v op v).

SWC_BEGIN_NAMESPACE();

namespace InstructionCombine
{
    namespace
    {
        using MicroOptimizationLimits::InstructionCombineRegReg::K_MAX_INPLACE_WINDOW;

        bool isInPlaceBinaryOp(MicroInstrOpcode op)
        {
            return op == MicroInstrOpcode::OpBinaryRegReg ||
                   op == MicroInstrOpcode::OpBinaryRegImm ||
                   op == MicroInstrOpcode::OpBinaryRegMem;
        }

        bool isBlockBoundary(const MicroInstr& inst)
        {
            const MicroInstrDef& info = MicroInstr::info(inst.op);
            return inst.op == MicroInstrOpcode::Label ||
                   info.flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                   info.flags.has(MicroInstrFlagsE::JumpInstruction) ||
                   info.flags.has(MicroInstrFlagsE::IsCallInstruction);
        }

        struct ZeroComparisonBoolean
        {
            MicroReg      comparedReg;
            MicroOpBits   comparedBits = MicroOpBits::Zero;
            MicroCond     cond         = MicroCond::Unconditional;
            MicroInstrRef compareRef;
            MicroInstrRef setRef;
            MicroInstrRef copyRef;
        };

        bool matchZeroComparisonBoolean(Context& ctx, MicroReg reg, MicroInstrRef useRef, ZeroComparisonBoolean& out)
        {
            auto def = ctx.ssa->reachingDef(reg, useRef);
            if (!def.valid() || def.isPhi || !def.inst)
                return false;
            if (def.inst->op == MicroInstrOpcode::LoadRegReg)
            {
                const auto* copy = def.inst->ops(*ctx.operands);
                if (!copy || copy[0].reg != reg || copy[2].opBits != MicroOpBits::B8 ||
                    ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                    return false;
                out.copyRef = def.instRef;
                reg         = copy[1].reg;
                def         = ctx.ssa->reachingDef(reg, out.copyRef);
            }
            if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::SetCondReg ||
                ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                return false;
            const auto* set = def.inst->ops(*ctx.operands);
            if (!set || set[0].reg != reg)
                return false;

            const MicroInstrRef compareRef = ctx.previousRef(def.instRef);
            const MicroInstr*   compare    = ctx.instruction(compareRef);
            if (!compare || compare->op != MicroInstrOpcode::CmpRegImm)
                return false;
            const auto* cmp = compare->ops(*ctx.operands);
            if (!cmp || (cmp[1].opBits != MicroOpBits::B32 && cmp[1].opBits != MicroOpBits::B64) ||
                cmp[2].hasWideImmediateValue() || cmp[2].valueU64 != 0)
                return false;

            out.comparedReg  = cmp[0].reg;
            out.comparedBits = cmp[1].opBits;
            out.cond         = set[1].cpuCond;
            out.compareRef   = compareRef;
            out.setRef       = def.instRef;
            return true;
        }

        // A non-zero test combined with the standard clear-lowest-bit test is
        // exactly a population count of one:
        //
        //     x != 0 && (x & (x - 1)) == 0  ->  popcnt(x) == 1
        //
        // Branch simplification exposes the boolean AND. Requiring the whole
        // single-use chain keeps the replacement local and lets the indexed
        // load fold directly into POPCNT on the following combine sweep.
        bool tryFoldPowerOfTwoBoolean(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            if (!ctx.ssa || ops[3].microOp != MicroOp::And || ops[2].opBits != MicroOpBits::B8 ||
                !ops[1].reg.isVirtualInt() || !ctx.areCpuFlagsDeadAfter(ref))
                return false;

            ZeroComparisonBoolean left;
            ZeroComparisonBoolean right;
            if (!matchZeroComparisonBoolean(ctx, ops[0].reg, ref, left) ||
                !matchZeroComparisonBoolean(ctx, ops[1].reg, ref, right))
                return false;

            for (uint32_t nonZeroSide = 0; nonZeroSide < 2; ++nonZeroSide)
            {
                const ZeroComparisonBoolean& nonZero = nonZeroSide ? right : left;
                const ZeroComparisonBoolean& zero    = nonZeroSide ? left : right;
                if ((nonZero.cond != MicroCond::NotEqual && nonZero.cond != MicroCond::NotZero) ||
                    (zero.cond != MicroCond::Equal && zero.cond != MicroCond::Zero) ||
                    nonZero.comparedBits != zero.comparedBits)
                    continue;

                const auto maskDef = ctx.ssa->reachingDef(zero.comparedReg, zero.compareRef);
                if (!maskDef.valid() || maskDef.isPhi || !maskDef.inst || maskDef.inst->op != MicroInstrOpcode::OpBinaryRegReg ||
                    ctx.ssa->transitiveInstructionUseCount(maskDef.valueId, 2) != 1)
                    continue;
                const auto* mask = maskDef.inst->ops(*ctx.operands);
                if (!mask || mask[0].reg != zero.comparedReg || mask[2].opBits != zero.comparedBits ||
                    mask[3].microOp != MicroOp::And || !mask[1].reg.isVirtualInt())
                    continue;

                const auto sourceCopy = ctx.ssa->reachingDef(mask[0].reg, maskDef.instRef);
                if (!sourceCopy.valid() || sourceCopy.isPhi || !sourceCopy.inst || sourceCopy.inst->op != MicroInstrOpcode::LoadRegReg ||
                    ctx.ssa->transitiveInstructionUseCount(sourceCopy.valueId, 2) != 1)
                    continue;
                const auto* sourceCopyOps = sourceCopy.inst->ops(*ctx.operands);
                if (!sourceCopyOps || sourceCopyOps[2].opBits != zero.comparedBits)
                    continue;

                const auto decrement = ctx.ssa->reachingDef(mask[1].reg, maskDef.instRef);
                if (!decrement.valid() || decrement.isPhi || !decrement.inst || decrement.inst->op != MicroInstrOpcode::LoadAddrRegMem ||
                    ctx.ssa->transitiveInstructionUseCount(decrement.valueId, 2) != 1)
                    continue;
                const auto* decrementOps = decrement.inst->ops(*ctx.operands);
                if (!decrementOps || decrementOps[2].opBits != zero.comparedBits || decrementOps[3].hasWideImmediateValue() ||
                    (decrementOps[3].valueU64 & getBitsMask(zero.comparedBits)) != getBitsMask(zero.comparedBits))
                    continue;

                const MicroReg source = nonZero.comparedReg;
                if (source != sourceCopyOps[1].reg || source != decrementOps[1].reg)
                    continue;
                const uint32_t sourceValue = ctx.ssa->reachingValueId(source, nonZero.compareRef);
                if (sourceValue == MicroSsaState::K_INVALID_VALUE || ctx.ssa->reachingValueId(source, sourceCopy.instRef) != sourceValue ||
                    ctx.ssa->reachingValueId(source, decrement.instRef) != sourceValue ||
                    ctx.ssa->reachingValueId(source, ref) != sourceValue)
                    continue;

                ctx.ensureVirtualIndices();
                if (ctx.nextVirtualIntRegIndex >= MicroReg::K_MAX_INDEX ||
                    !ctx.claimAll({ref, nonZero.compareRef, nonZero.setRef, nonZero.copyRef.isValid() ? nonZero.copyRef : ref,
                                   zero.compareRef, zero.setRef, zero.copyRef.isValid() ? zero.copyRef : ref,
                                   maskDef.instRef, sourceCopy.instRef, decrement.instRef}))
                    continue;

                const MicroReg    temporary = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
                MicroInstrOperand count[4];
                count[0].reg     = temporary;
                count[1].reg     = source;
                count[2].opBits  = zero.comparedBits;
                count[3].microOp = MicroOp::PopCount;
                ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegReg, count);

                MicroInstrOperand compare[3];
                compare[0].reg      = temporary;
                compare[1].opBits   = zero.comparedBits;
                compare[2].valueU64 = 1;
                ctx.emitInsertBefore(ref, MicroInstrOpcode::CmpRegImm, compare);

                MicroInstrOperand set[2];
                set[0].reg     = ops[0].reg;
                set[1].cpuCond = MicroCond::Equal;
                ctx.emitRewrite(ref, MicroInstrOpcode::SetCondReg, set);
                ctx.emitErase(nonZero.compareRef);
                ctx.emitErase(nonZero.setRef);
                if (nonZero.copyRef.isValid())
                    ctx.emitErase(nonZero.copyRef);
                ctx.emitErase(zero.compareRef);
                ctx.emitErase(zero.setRef);
                if (zero.copyRef.isValid())
                    ctx.emitErase(zero.copyRef);
                ctx.emitErase(maskDef.instRef);
                ctx.emitErase(sourceCopy.instRef);
                ctx.emitErase(decrement.instRef);
                return true;
            }
            return false;
        }

        // A doubling with dead flags is one address computation. Read the
        // uncopied input when the two add operands name the same SSA value.
        bool tryDoubleInput(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            if (ops[3].microOp != MicroOp::Add || !ops[1].reg.isVirtualInt())
                return false;
            const MicroOpBits bits = ops[2].opBits;
            if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                return false;
            MicroInstrRef copyRef;
            if (ops[0].reg != ops[1].reg)
            {
                if (!ctx.ssa)
                    return false;
                const auto def = ctx.ssa->reachingDef(ops[0].reg, ref);
                if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::LoadRegReg)
                    return false;
                const auto* copy = def.inst->ops(*ctx.operands);
                if (!copy || copy[1].reg != ops[1].reg || getNumBits(copy[2].opBits) < getNumBits(bits))
                    return false;
                if (!ctx.ssa->sameValueAt(ops[1].reg, def.instRef, ref))
                    return false;
                copyRef = def.instRef;
            }
            if (!ctx.areCpuFlagsDeadAfter(ref) ||
                !ctx.claimAll({ref, copyRef.isValid() ? copyRef : ref}))
                return false;
            MicroInstrOperand address[8] = {};
            address[0].reg               = ops[0].reg;
            address[1].reg               = ops[1].reg;
            address[2].reg               = ops[1].reg;
            address[3].opBits            = bits;
            address[4].opBits            = MicroOpBits::B64;
            address[5].valueU64          = 1;
            ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrAmcRegMem, address, true);
            return true;
        }

        // Reassociation puts two additions on y's dependency chain instead
        // of one. Keep loop-carried or computed addends on their original
        // path; a load, constant or incoming value is the supported leaf.
        bool isLeafScaledAddend(Context& ctx, MicroReg reg, MicroInstrRef atRef, MicroOpBits bits)
        {
            for (uint32_t depth = 0; depth < MicroOptimizationLimits::InstructionCombineRegReg::K_MAX_FACTOR_COPY_DEPTH; ++depth)
            {
                if (!reg.isVirtualInt())
                    return reg.isInt();
                const auto value = ctx.ssa->reachingDef(reg, atRef);
                if (!value.valid() || value.isPhi)
                    return false;
                if (!value.inst)
                    return true;
                const auto* input = value.inst->ops(*ctx.operands);
                if (!input)
                    return false;
                MicroOpBits definedBits = MicroOpBits::Zero;
                switch (value.inst->op)
                {
                    case MicroInstrOpcode::LoadRegReg:
                        if (getNumBits(input[2].opBits) < getNumBits(bits) && input[2].opBits != MicroOpBits::B32)
                            return false;
                        if (getNumBits(input[2].opBits) < getNumBits(bits))
                            bits = input[2].opBits;
                        reg   = input[1].reg;
                        atRef = value.instRef;
                        continue;
                    case MicroInstrOpcode::LoadZeroExtRegReg:
                    case MicroInstrOpcode::LoadSignedExtRegReg:
                        if (getNumBits(input[2].opBits) < getNumBits(bits) && input[2].opBits != MicroOpBits::B32)
                            return false;
                        bits  = input[3].opBits;
                        reg   = input[1].reg;
                        atRef = value.instRef;
                        continue;
                    case MicroInstrOpcode::ClearReg:
                    case MicroInstrOpcode::LoadRegImm:
                    case MicroInstrOpcode::LoadRegPtrImm:
                    case MicroInstrOpcode::LoadRegPtrReloc:
                        definedBits = input[1].opBits;
                        break;
                    case MicroInstrOpcode::LoadRegMem:
                    case MicroInstrOpcode::LoadZeroExtRegMem:
                    case MicroInstrOpcode::LoadSignedExtRegMem:
                        definedBits = input[2].opBits;
                        break;
                    case MicroInstrOpcode::LoadAmcRegMem:
                    case MicroInstrOpcode::LoadZeroExtAmcRegMem:
                    case MicroInstrOpcode::LoadSignedExtAmcRegMem:
                        definedBits = input[3].opBits;
                        break;
                    default:
                        return false;
                }
                return getNumBits(definedBits) >= getNumBits(bits) || definedBits == MicroOpBits::B32;
            }
            return false;
        }

        struct AffineStage
        {
            MicroInstrRef multiplyRef;
            MicroInstrRef addRef;
            MicroInstrRef productCopy;
            MicroReg      input;
            MicroReg      addend;
            uint64_t      coefficient  = 0;
            uint64_t      addendWeight = 1;
        };

        std::optional<AffineStage> matchAffineStage(Context& ctx, MicroInstrRef ref, MicroOpBits bits)
        {
            const auto* inst = ctx.storage->ptr(ref);
            const auto* add  = inst ? inst->ops(*ctx.operands) : nullptr;
            if (!inst || inst->op != MicroInstrOpcode::OpBinaryRegReg || !add ||
                add[2].opBits != bits || add[3].microOp != MicroOp::Add)
                return {};
            for (const uint32_t side : {0u, 1u})
            {
                auto          product = ctx.ssa->reachingDef(add[side].reg, ref);
                MicroInstrRef copy;
                if (!skipSingleUseIntCopy(ctx, product, copy, bits) || !product.valid() || product.isPhi ||
                    !product.inst || product.inst->op != MicroInstrOpcode::OpBinaryRegImm ||
                    ctx.ssa->transitiveInstructionUseCount(product.valueId, 2) != 1)
                    continue;
                const auto* multiply = product.inst->ops(*ctx.operands);
                if (!multiply || multiply[1].opBits != bits || multiply[3].hasWideImmediateValue() ||
                    (multiply[2].microOp != MicroOp::MultiplySigned && multiply[2].microOp != MicroOp::MultiplyUnsigned))
                    continue;
                const uint64_t coefficient = multiply[3].valueU64 & getBitsMask(bits);
                if (coefficient <= 9 || !std::has_single_bit(coefficient - 1) ||
                    !isLeafScaledAddend(ctx, add[1 - side].reg, ref, bits) ||
                    !ctx.areCpuFlagsDeadAfter(product.instRef) || !ctx.areCpuFlagsDeadAfter(ref))
                    continue;
                return AffineStage{product.instRef, ref, copy, multiply[0].reg, add[1 - side].reg, coefficient, 1};
            }
            return {};
        }

        struct AffineChainEmitter
        {
            Context*    context;
            MicroOpBits bits;

            MicroReg term(MicroReg source, uint64_t weight, MicroInstrRef at) const
            {
                const MicroReg    value = MicroReg::virtualIntReg(context->nextVirtualIntRegIndex++);
                MicroInstrOperand copy[3];
                copy[0].reg    = value;
                copy[1].reg    = source;
                copy[2].opBits = bits;
                context->emitInsertBefore(at, MicroInstrOpcode::LoadRegReg, copy);
                if (weight != 1)
                {
                    MicroInstrOperand multiply[4];
                    multiply[0].reg     = value;
                    multiply[1].opBits  = bits;
                    multiply[2].microOp = MicroOp::MultiplySigned;
                    multiply[3].setImmediateValue(ApInt(weight, getNumBits(bits)));
                    context->emitInsertBefore(at, MicroInstrOpcode::OpBinaryRegImm, multiply);
                }
                return value;
            }

            void add(MicroReg left, MicroReg right, MicroInstrRef at) const
            {
                MicroInstrOperand ops[4];
                ops[0].reg     = left;
                ops[1].reg     = right;
                ops[2].opBits  = bits;
                ops[3].microOp = MicroOp::Add;
                context->emitInsertBefore(at, MicroInstrOpcode::OpBinaryRegReg, ops);
            }
        };

        bool isClosedAffineRoot(Context& ctx, MicroInstrRef root, MicroOpBits bits)
        {
            const auto* rootOps = ctx.storage->ptr(root)->ops(*ctx.operands);
            uint32_t    valueId = MicroSsaState::K_INVALID_VALUE;
            if (!ctx.ssa->defValue(rootOps[0].reg, root, valueId))
                return false;
            for (uint32_t depth = 0; depth < MicroOptimizationLimits::InstructionCombineRegReg::K_MAX_FACTOR_COPY_DEPTH; ++depth)
            {
                const MicroInstrRef use  = singleDirectInstructionUse(*ctx.ssa, valueId);
                const auto*         inst = use.isValid() ? ctx.storage->ptr(use) : nullptr;
                const auto*         ops  = inst ? inst->ops(*ctx.operands) : nullptr;
                if (!ops)
                    return false;
                if (inst->op == MicroInstrOpcode::LoadRegReg && ops[2].opBits == bits && ops[0].reg.isVirtualInt())
                {
                    if (!ctx.ssa->defValue(ops[0].reg, use, valueId))
                        return false;
                    continue;
                }
                MicroOp operation;
                if (inst->op == MicroInstrOpcode::OpBinaryRegImm)
                    operation = ops[2].microOp;
                else if (inst->op == MicroInstrOpcode::OpBinaryRegReg)
                    operation = ops[3].microOp;
                else
                    return true;
                switch (operation)
                {
                    case MicroOp::MultiplySigned:
                    case MicroOp::MultiplyUnsigned:
                    case MicroOp::MultiplyHighSigned:
                    case MicroOp::MultiplyHighUnsigned:
                        return false;
                    case MicroOp::DivideSigned:
                    case MicroOp::DivideUnsigned:
                    case MicroOp::ModuloSigned:
                    case MicroOp::ModuloUnsigned:
                        // Other divisors will introduce another multiply later.
                        return inst->op == MicroInstrOpcode::OpBinaryRegImm && !ops[3].hasWideImmediateValue() &&
                               std::has_single_bit(ops[3].valueU64 & getBitsMask(ops[1].opBits));
                    default:
                        return true;
                }
            }
            return false;
        }

        // Keep the balanced tree within the multiplier throughput budget. The final
        // pair remains eligible for the local parallel shift/add rule; the two
        // larger coefficients retain one immediate multiply each.
        bool tryBalanceAffineChain(Context& ctx, MicroInstrRef root, MicroOpBits bits)
        {
            using namespace MicroOptimizationLimits::InstructionCombineRegReg;
            SmallVector<AffineStage, K_MAX_AFFINE_STAGES>       stages;
            SmallVector<MicroInstrRef, K_MAX_AFFINE_STAGES * 4> refs;
            MicroInstrRef                                       cursor = root;
            MicroInstrRef                                       connector;
            for (uint32_t depth = 0; depth < K_MAX_AFFINE_STAGES; ++depth)
            {
                const auto stage = matchAffineStage(ctx, cursor, bits);
                if (!stage)
                    break;
                if (connector.isValid())
                    refs.push_back(connector);
                refs.push_back(stage->multiplyRef);
                refs.push_back(stage->addRef);
                if (stage->productCopy.isValid())
                    refs.push_back(stage->productCopy);
                stages.push_back(*stage);

                auto input = ctx.ssa->reachingDef(stage->input, stage->multiplyRef);
                connector  = MicroInstrRef::invalid();
                if (!skipSingleUseIntCopy(ctx, input, connector, bits) || !input.valid() || input.isPhi || !input.inst ||
                    input.inst->op != MicroInstrOpcode::OpBinaryRegReg ||
                    ctx.ssa->transitiveInstructionUseCount(input.valueId, 2) != 1)
                    break;
                cursor = input.instRef;
            }
            if (stages.size() < K_MIN_AFFINE_STAGES ||
                !isLeafScaledAddend(ctx, stages.back().input, stages.back().multiplyRef, bits) ||
                !isClosedAffineRoot(ctx, root, bits))
                return false;

            uint64_t inputWeight = 1;
            for (AffineStage& stage : stages)
            {
                stage.addendWeight = inputWeight;
                if (stage.coefficient > INT32_MAX / inputWeight)
                    return false;
                inputWeight *= stage.coefficient;
            }
            if (std::has_single_bit(inputWeight - 1))
                return false;

            const AffineStage& first = stages.back();
            auto               scan  = MicroStorage::Iterator{ctx.storage, first.multiplyRef};
            for (uint32_t step = 0; step < K_MAX_INPLACE_WINDOW && scan.current.isValid() && scan.current != root; ++step, ++scan)
            {
                if (isBlockBoundary(*scan) || MicroInstr::info(scan->op).flags.has(MicroInstrFlagsE::WritesMemory) || ctx.isClaimed(scan.current))
                    return false;
            }
            if (scan.current != root || !ctx.claimAll(std::span<const MicroInstrRef>(refs.data(), refs.size())))
                return false;

            ctx.ensureVirtualIndices();
            const AffineChainEmitter emitter{&ctx, bits};

            const MicroReg firstTerm = emitter.term(first.input, inputWeight, first.multiplyRef);
            MicroReg       middle    = MicroReg::invalid();
            for (size_t index = stages.size(); index-- > 1;)
            {
                const AffineStage& stage = stages[index];
                const MicroReg     term  = emitter.term(stage.addend, stage.addendWeight, stage.addRef);
                if (index == stages.size() - 1)
                    emitter.add(firstTerm, term, stage.addRef);
                else if (!middle.isValid())
                    middle = term;
                else
                    emitter.add(middle, term, stage.addRef);
            }
            const MicroReg lastTerm = emitter.term(stages.front().addend, 1, root);
            emitter.add(middle, lastTerm, root);
            emitter.add(firstTerm, middle, root);
            const auto*       rootOps = ctx.storage->ptr(root)->ops(*ctx.operands);
            MicroInstrOperand result[3];
            result[0]        = rootOps[0];
            result[1].reg    = firstTerm;
            result[2].opBits = bits;
            ctx.emitRewrite(root, MicroInstrOpcode::LoadRegReg, result, true);
            for (const MicroInstrRef ref : refs)
                if (ref != root)
                    ctx.emitErase(ref);
            return true;
        }

        // x * (2^k + 1) + y = (x + y) + (x << k). The shift and
        // the first addition are independent, replacing the serial multiply
        // and addition without duplicating a product. Keep coefficients an
        // address scale already handles and any observed arithmetic flags.
        bool tryParallelizeScaledAdd(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            if (!ctx.ssa || ops[3].microOp != MicroOp::Add || !ops[1].reg.isVirtualInt())
                return false;
            const MicroOpBits bits = ops[2].opBits;
            if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                return false;
            for (const uint32_t side : {0u, 1u})
            {
                auto          product = ctx.ssa->reachingDef(ops[side].reg, ref);
                MicroInstrRef copyRef;
                if (!skipSingleUseIntCopy(ctx, product, copyRef, bits) || !product.valid() || product.isPhi ||
                    !product.inst || product.inst->op != MicroInstrOpcode::OpBinaryRegImm ||
                    ctx.ssa->transitiveInstructionUseCount(product.valueId, 2) != 1)
                    continue;
                const auto* multiply = product.inst->ops(*ctx.operands);
                if (!multiply || multiply[1].opBits != bits || multiply[3].hasWideImmediateValue() ||
                    (multiply[2].microOp != MicroOp::MultiplySigned && multiply[2].microOp != MicroOp::MultiplyUnsigned))
                    continue;
                const uint64_t coefficient = multiply[3].valueU64 & getBitsMask(bits);
                const uint64_t scale       = coefficient - 1;
                if (scale <= 8 || !std::has_single_bit(scale) || !isLeafScaledAddend(ctx, ops[1 - side].reg, ref, bits))
                    continue;
                auto scan = MicroStorage::Iterator{ctx.storage, product.instRef};
                for (uint32_t step = 0; step < K_MAX_INPLACE_WINDOW && scan.current.isValid() && scan.current != ref; ++step, ++scan)
                {
                    if (isBlockBoundary(*scan))
                        break;
                }
                if (scan.current != ref || !ctx.areCpuFlagsDeadAfter(product.instRef) || !ctx.areCpuFlagsDeadAfter(ref))
                    continue;
                if (side == 0)
                {
                    const auto addend = ctx.ssa->reachingDef(ops[1].reg, ref);
                    if (!addend.valid() || singleDirectInstructionUse(*ctx.ssa, addend.valueId) != ref ||
                        (copyRef.isValid() && !ctx.ssa->sameValueAt(multiply[0].reg, copyRef, ref)))
                        continue;
                }
                if (!ctx.claimAll({ref, product.instRef, copyRef.isValid() ? copyRef : ref}))
                    continue;

                MicroInstrOperand add[4];
                std::copy_n(ops, 4, add);
                MicroInstrOperand shift[4];
                shift[0].reg      = ops[side].reg;
                shift[1].opBits   = bits;
                shift[2].microOp  = MicroOp::ShiftLeft;
                shift[3].valueU64 = std::countr_zero(scale);
                if (side == 0)
                {
                    // Consume the unscaled input before its shift. Delay
                    // its copy until after that last read, so allocation can
                    // keep the shift in the input's own register.
                    add[0] = ops[1];
                    add[1] = multiply[0];
                    ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegReg, add);
                    if (copyRef.isValid())
                    {
                        MicroInstrOperand copy[3];
                        copy[0]        = ops[0];
                        copy[1]        = multiply[0];
                        copy[2].opBits = bits;
                        ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadRegReg, copy);
                        ctx.emitErase(copyRef);
                    }
                    ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegImm, shift);
                }
                else
                {
                    // The product has no other reader, so its register can
                    // hold the shifted input after the first addition.
                    ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegReg, add);
                    ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegImm, shift);
                }
                ctx.emitErase(product.instRef);
                return true;
            }
            return false;
        }

        // Multiplication by the same small constant can follow an add/subtract.
        // Keep each input read at its original address-computation position.
        bool tryFactorScaledInputs(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            if (!ctx.ssa || !ops[1].reg.isVirtualInt() || ops[2].opBits != MicroOpBits::B64 ||
                (ops[3].microOp != MicroOp::Add && ops[3].microOp != MicroOp::Subtract))
                return false;
            std::array                              defs{ctx.ssa->reachingDef(ops[0].reg, ref), ctx.ssa->reachingDef(ops[1].reg, ref)};
            std::array                              copies{MicroInstrRef::invalid(), MicroInstrRef::invalid()};
            std::array<const MicroInstrOperand*, 2> addresses;
            for (uint32_t i = 0; i < 2; ++i)
            {
                if (defs[i].valid() && !defs[i].isPhi && defs[i].inst && defs[i].inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = defs[i].inst->ops(*ctx.operands);
                    if (!copy || copy[2].opBits != MicroOpBits::B64 || !copy[1].reg.isVirtualInt() ||
                        ctx.ssa->transitiveInstructionUseCount(defs[i].valueId, 2) != 1)
                        return false;
                    copies[i] = defs[i].instRef;
                    defs[i]   = ctx.ssa->reachingDef(copy[1].reg, copies[i]);
                }
                if (!defs[i].valid() || defs[i].isPhi || !defs[i].inst || defs[i].inst->op != MicroInstrOpcode::LoadAddrAmcRegMem ||
                    ctx.ssa->transitiveInstructionUseCount(defs[i].valueId, 2) != 1)
                    return false;
                addresses[i]        = defs[i].inst->ops(*ctx.operands);
                const auto* address = addresses[i];
                if (!address || !address[1].reg.isVirtualInt() || address[1].reg != address[2].reg ||
                    address[3].opBits != MicroOpBits::B64 || address[4].opBits != MicroOpBits::B64 || address[6].valueU64 != 0 ||
                    (address[5].valueU64 != 1 && address[5].valueU64 != 2 && address[5].valueU64 != 4 && address[5].valueU64 != 8))
                    return false;
                auto scanIt = MicroStorage::Iterator{ctx.storage, defs[i].instRef};
                for (uint32_t step = 0; step < K_MAX_INPLACE_WINDOW && scanIt.current.isValid() && scanIt.current != ref; ++step, ++scanIt)
                {
                    if (isBlockBoundary(*scanIt))
                        return false;
                }
                if (scanIt.current != ref)
                    return false;
            }
            if (defs[0].instRef == defs[1].instRef || !ctx.areCpuFlagsDeadAfter(ref))
                return false;

            if (addresses[0][5].valueU64 != addresses[1][5].valueU64 && addresses[0][1].reg == addresses[1][1].reg)
            {
                const uint64_t leftFactor  = addresses[0][5].valueU64 + 1;
                const uint64_t rightFactor = addresses[1][5].valueU64 + 1;
                const uint64_t factor      = ops[3].microOp == MicroOp::Add ? leftFactor + rightFactor : leftFactor > rightFactor ? leftFactor - rightFactor
                                                                                                                                  : 0;
                const bool     encodable   = factor == 1 || factor == 2 || factor == 3 || factor == 5 || factor == 9;
                const MicroReg source      = addresses[0][1].reg;
                const uint32_t sourceValue = ctx.ssa->reachingValueId(source, defs[0].instRef);
                if (!encodable || sourceValue == MicroSsaState::K_INVALID_VALUE || ctx.ssa->reachingValueId(source, defs[1].instRef) != sourceValue ||
                    ctx.ssa->reachingValueId(source, ref) != sourceValue ||
                    !ctx.claimAll({ref, defs[0].instRef, defs[1].instRef,
                                   copies[0].isValid() ? copies[0] : ref, copies[1].isValid() ? copies[1] : ref}))
                    return false;

                if (factor == 1)
                {
                    const MicroInstrOperand copy[3] = {ops[0], addresses[0][1], addresses[0][3]};
                    ctx.emitRewrite(ref, MicroInstrOpcode::LoadRegReg, copy);
                }
                else
                {
                    MicroInstrOperand combined[8] = {};
                    combined[0]                   = ops[0];
                    combined[1]                   = addresses[0][1];
                    combined[2]                   = addresses[0][1];
                    combined[3]                   = addresses[0][3];
                    combined[4]                   = addresses[0][4];
                    combined[5].valueU64          = factor - 1;
                    ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrAmcRegMem, combined, true);
                }
                ctx.emitErase(defs[0].instRef);
                ctx.emitErase(defs[1].instRef);
                return true;
            }

            if (addresses[0][5].valueU64 != addresses[1][5].valueU64 ||
                !ctx.claimAll({ref, defs[0].instRef, defs[1].instRef,
                               copies[0].isValid() ? copies[0] : ref, copies[1].isValid() ? copies[1] : ref}))
                return false;
            for (uint32_t i = 0; i < 2; ++i)
            {
                const MicroInstrOperand copy[3] = {addresses[i][0], addresses[i][1], addresses[i][3]};
                ctx.emitRewrite(defs[i].instRef, MicroInstrOpcode::LoadRegReg, copy);
            }
            MicroInstrOperand combined[8];
            std::copy_n(addresses[0], 8, combined);
            combined[0].reg = ops[0].reg;
            combined[1].reg = ops[0].reg;
            combined[2].reg = ops[0].reg;
            ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegReg, std::span{ops, 4});
            ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrAmcRegMem, combined, true);
            return true;
        }

        // Distribute a common shift through a single-use integer combination.
        // Addition/subtraction commute only with left shifts; bitwise operations
        // commute with either direction, including arithmetic right shifts.
        bool tryFactorCommonShifts(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            if (!ctx.ssa || !ops[1].reg.isVirtualInt())
                return false;
            const MicroOp outer    = ops[3].microOp;
            const bool    leftOnly = outer == MicroOp::Add || outer == MicroOp::Subtract;
            if (!leftOnly && outer != MicroOp::And && outer != MicroOp::Or && outer != MicroOp::Xor)
                return false;
            const MicroOpBits bits = ops[2].opBits;
            if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                return false;
            std::array                              regs{ops[0].reg, ops[1].reg};
            std::array                              defs{ctx.ssa->reachingDef(regs[0], ref), ctx.ssa->reachingDef(regs[1], ref)};
            std::array                              copies{MicroInstrRef::invalid(), MicroInstrRef::invalid()};
            std::array<const MicroInstrOperand*, 2> shifts;
            for (uint32_t i = 0; i < 2; ++i)
            {
                if (defs[i].valid() && !defs[i].isPhi && defs[i].inst && defs[i].inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = defs[i].inst->ops(*ctx.operands);
                    if (!copy || copy[2].opBits != bits || !copy[1].reg.isVirtualInt() ||
                        ctx.ssa->transitiveInstructionUseCount(defs[i].valueId, 2) != 1)
                        return false;
                    copies[i] = defs[i].instRef;
                    regs[i]   = copy[1].reg;
                    defs[i]   = ctx.ssa->reachingDef(regs[i], copies[i]);
                }
                if (!defs[i].valid() || defs[i].isPhi || !defs[i].inst || defs[i].inst->op != MicroInstrOpcode::OpBinaryRegImm ||
                    ctx.ssa->transitiveInstructionUseCount(defs[i].valueId, 2) != 1)
                    return false;
                shifts[i] = defs[i].inst->ops(*ctx.operands);
                if (!shifts[i] || shifts[i][1].opBits != bits || shifts[i][3].hasWideImmediateValue() ||
                    shifts[i][3].valueU64 == 0 || shifts[i][3].valueU64 >= getNumBits(bits))
                    return false;
                const MicroOp shift = shifts[i][2].microOp;
                if (shift != MicroOp::ShiftLeft && shift != MicroOp::ShiftArithmeticLeft &&
                    (leftOnly || (shift != MicroOp::ShiftRight && shift != MicroOp::ShiftArithmeticRight)))
                    return false;
                if (!ctx.areCpuFlagsDeadAfter(defs[i].instRef))
                    return false;
                auto scanIt = MicroStorage::Iterator{ctx.storage, defs[i].instRef};
                for (uint32_t step = 0; step < K_MAX_INPLACE_WINDOW && scanIt.current.isValid() && scanIt.current != ref; ++step, ++scanIt)
                {
                    if (isBlockBoundary(*scanIt))
                        return false;
                }
                if (scanIt.current != ref)
                    return false;
            }

            const bool leftShift0 = shifts[0][2].microOp == MicroOp::ShiftLeft || shifts[0][2].microOp == MicroOp::ShiftArithmeticLeft;
            const bool leftShift1 = shifts[1][2].microOp == MicroOp::ShiftLeft || shifts[1][2].microOp == MicroOp::ShiftArithmeticLeft;
            if (leftOnly && leftShift0 && leftShift1 && shifts[0][3].valueU64 != shifts[1][3].valueU64)
            {
                std::array<MicroSsaState::ReachingDef, 2> initial;
                std::array<const MicroInstrOperand*, 2>   initialCopies;
                for (uint32_t i = 0; i < 2; ++i)
                {
                    initial[i] = ctx.ssa->reachingDef(regs[i], defs[i].instRef);
                    if (!initial[i].valid() || initial[i].isPhi || !initial[i].inst || initial[i].inst->op != MicroInstrOpcode::LoadRegReg)
                        return false;
                    initialCopies[i] = initial[i].inst->ops(*ctx.operands);
                    if (!initialCopies[i] || !initialCopies[i][1].reg.isVirtualInt() || initialCopies[i][2].opBits != bits)
                        return false;
                }

                const MicroReg source      = initialCopies[0][1].reg;
                const uint32_t sourceValue = ctx.ssa->reachingValueId(source, initial[0].instRef);
                if (source != initialCopies[1][1].reg || sourceValue == MicroSsaState::K_INVALID_VALUE ||
                    ctx.ssa->reachingValueId(source, initial[1].instRef) != sourceValue ||
                    ctx.ssa->reachingValueId(source, ref) != sourceValue)
                    return false;

                const uint64_t shift0  = shifts[0][3].valueU64;
                const uint64_t shift1  = shifts[1][3].valueU64;
                const uint32_t lowSide = shift0 < shift1 ? 0 : 1;
                const uint64_t delta   = shift0 > shift1 ? shift0 - shift1 : shift1 - shift0;
                uint64_t       factor  = 0;
                if (delta <= 3)
                {
                    if (outer == MicroOp::Add)
                        factor = (1ull << delta) + 1;
                    else if (shift0 > shift1)
                        factor = (1ull << delta) - 1;
                }
                if ((factor != 2 && factor != 3 && factor != 5 && factor != 9) ||
                    ctx.ssa->reachingValueId(regs[lowSide], ref) != defs[lowSide].valueId ||
                    !ctx.areCpuFlagsDeadAfter(ref) ||
                    !ctx.claimAll({ref, defs[0].instRef, defs[1].instRef,
                                   copies[0].isValid() ? copies[0] : ref, copies[1].isValid() ? copies[1] : ref}))
                    return false;

                MicroInstrOperand combined[8] = {};
                combined[0]                   = ops[0];
                combined[1].reg               = regs[lowSide];
                combined[2].reg               = regs[lowSide];
                combined[3].opBits            = bits;
                combined[4].opBits            = MicroOpBits::B64;
                combined[5].valueU64          = factor - 1;
                ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrAmcRegMem, combined, true);
                ctx.emitErase(defs[1 - lowSide].instRef);
                if (copies[0].isValid())
                    ctx.emitErase(copies[0]);
                if (copies[1].isValid())
                    ctx.emitErase(copies[1]);
                return true;
            }

            if (defs[0].instRef == defs[1].instRef || shifts[0][2].microOp != shifts[1][2].microOp ||
                shifts[0][3].valueU64 != shifts[1][3].valueU64 ||
                !ctx.areCpuFlagsDeadAfter(ref) ||
                !ctx.claimAll({ref, defs[0].instRef, defs[1].instRef,
                               copies[0].isValid() ? copies[0] : ref, copies[1].isValid() ? copies[1] : ref}))
                return false;
            const MicroInstrOperand shifted[4] = {ops[0], shifts[0][1], shifts[0][2], shifts[0][3]};
            ctx.emitErase(defs[0].instRef);
            ctx.emitErase(defs[1].instRef);
            ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegReg, std::span{ops, 4});
            ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegImm, shifted);
            return true;
        }

        // Variable scalar shifts already mask their count to five or six bits.
        // Bypass a source mask only when it preserves all those low count bits.
        bool tryBypassShiftCountMaskImpl(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
        {
            if (ctx.isClaimed(ref) || !ctx.ssa)
                return false;
            const auto*    ops        = inst.ops(*ctx.operands);
            const uint32_t countIndex = inst.op == MicroInstrOpcode::OpBinaryRegRegReg ? 2 : 1;
            if (!ops || !ops[0].reg.isVirtualInt() || !ops[countIndex].reg.isVirtualInt() ||
                (ops[countIndex + 1].opBits != MicroOpBits::B32 && ops[countIndex + 1].opBits != MicroOpBits::B64))
                return false;
            if (!MicroPassHelpers::isVariableScalarShiftOp(ops[countIndex + 2].microOp))
                return false;
            auto          mask = ctx.ssa->reachingDef(ops[countIndex].reg, ref);
            MicroInstrRef copyRef;
            if (mask.valid() && !mask.isPhi && mask.inst && mask.inst->op == MicroInstrOpcode::LoadRegReg)
            {
                const auto* copy = mask.inst->ops(*ctx.operands);
                if (!copy || !copy[1].reg.isVirtualInt() || getNumBits(copy[2].opBits) < 32)
                    return false;
                copyRef = mask.instRef;
                mask    = ctx.ssa->reachingDef(copy[1].reg, copyRef);
            }
            if (!mask.valid() || mask.isPhi || !mask.inst || mask.inst->op != MicroInstrOpcode::OpBinaryRegImm)
                return false;
            const auto*    masked    = mask.inst->ops(*ctx.operands);
            const uint64_t countMask = getNumBits(ops[countIndex + 1].opBits) - 1;
            if (!masked || masked[2].microOp != MicroOp::And || masked[3].hasWideImmediateValue() ||
                getNumBits(masked[1].opBits) < 32 || (masked[3].valueU64 & countMask) != countMask)
                return false;
            const auto input = ctx.ssa->reachingDef(masked[0].reg, mask.instRef);
            if (!input.valid() || input.isPhi || !input.inst || input.inst->op != MicroInstrOpcode::LoadRegReg)
                return false;
            const auto* copied = input.inst->ops(*ctx.operands);
            if (!copied || !copied[1].reg.isVirtualInt() || getNumBits(copied[2].opBits) < 32)
                return false;
            if (!ctx.ssa->sameValueAt(copied[1].reg, input.instRef, ref) ||
                !ctx.claimAll({ref, mask.instRef, input.instRef, copyRef.isValid() ? copyRef : ref}))
                return false;
            MicroInstrOperand shift[5];
            std::copy_n(ops, inst.numOperands, shift);
            shift[countIndex].reg = copied[1].reg;
            ctx.emitRewrite(ref, inst.op, std::span{shift, inst.numOperands});
            return true;
        }

        // Opposite variable shifts with counts c and -c form a rotation.
        // The three-operand shift form keeps both input snapshots explicit.
        bool tryFoldVariableRotate(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            if (!ctx.ssa || ops[3].microOp != MicroOp::Or || !ops[1].reg.isVirtualInt() ||
                (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64) ||
                !ctx.areCpuFlagsDeadAfter(ref))
                return false;
            const MicroOpBits                       bits = ops[2].opBits;
            std::array                              defs{ctx.ssa->reachingDef(ops[0].reg, ref), ctx.ssa->reachingDef(ops[1].reg, ref)};
            std::array<MicroInstrRef, 2>            copies;
            std::array<const MicroInstrOperand*, 2> shifts;
            for (uint32_t side = 0; side < 2; ++side)
            {
                auto& def = defs[side];
                if (def.valid() && !def.isPhi && def.inst && def.inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = def.inst->ops(*ctx.operands);
                    if (!copy || getNumBits(copy[2].opBits) < getNumBits(bits) || !copy[1].reg.isVirtualInt() ||
                        ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                        return false;
                    copies[side] = def.instRef;
                    def          = ctx.ssa->reachingDef(copy[1].reg, copies[side]);
                }
                if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::OpBinaryRegRegReg ||
                    ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                    return false;
                shifts[side] = def.inst->ops(*ctx.operands);
                if (!shifts[side] || shifts[side][3].opBits != bits || !shifts[side][1].reg.isVirtualInt() || !shifts[side][2].reg.isVirtualInt() ||
                    (shifts[side][4].microOp != MicroOp::ShiftLeft && shifts[side][4].microOp != MicroOp::ShiftRight))
                    return false;
            }
            const MicroReg sourceReg = shifts[0][1].reg;
            const uint32_t source    = ctx.ssa->reachingValueId(sourceReg, defs[0].instRef);
            if (shifts[0][4].microOp == shifts[1][4].microOp || sourceReg != shifts[1][1].reg || source == MicroSsaState::K_INVALID_VALUE ||
                ctx.ssa->reachingValueId(sourceReg, defs[1].instRef) != source ||
                ctx.ssa->reachingValueId(sourceReg, ref) != source)
                return false;
            for (uint32_t negativeSide = 0; negativeSide < 2; ++negativeSide)
            {
                auto          negative = ctx.ssa->reachingDef(shifts[negativeSide][2].reg, defs[negativeSide].instRef);
                MicroInstrRef negativeCopy;
                if (negative.valid() && !negative.isPhi && negative.inst && negative.inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = negative.inst->ops(*ctx.operands);
                    if (!copy || !copy[1].reg.isVirtualInt() || getNumBits(copy[2].opBits) < 32)
                        continue;
                    negativeCopy = negative.instRef;
                    negative     = ctx.ssa->reachingDef(copy[1].reg, negativeCopy);
                }
                if (!negative.valid() || negative.isPhi || !negative.inst)
                    continue;
                const auto*   negOps = negative.inst->ops(*ctx.operands);
                MicroReg      count;
                MicroInstrRef countRef = negative.instRef;
                MicroInstrRef zeroRef;
                MicroInstrRef inputCopy;
                // `width - n` counts like `0 - n`: the shift masks its count to the width.
                if (negative.inst->op == MicroInstrOpcode::OpBinaryRegReg && negOps && negOps[3].microOp == MicroOp::Subtract &&
                    getNumBits(negOps[2].opBits) >= 32)
                {
                    const auto zero = ctx.ssa->reachingDef(negOps[0].reg, negative.instRef);
                    if (!zero.valid() || zero.isPhi || !zero.inst)
                        continue;
                    const auto* zeroOps = zero.inst->ops(*ctx.operands);
                    if (!zeroOps || (zero.inst->op != MicroInstrOpcode::ClearReg && zero.inst->op != MicroInstrOpcode::LoadRegImm) ||
                        getNumBits(zeroOps[1].opBits) < 32 ||
                        (zero.inst->op != MicroInstrOpcode::ClearReg &&
                         (zero.inst->op != MicroInstrOpcode::LoadRegImm || zeroOps[2].hasWideImmediateValue() || zeroOps[2].valueU64 % getNumBits(bits) != 0)))
                        continue;
                    zeroRef = zero.instRef;
                    count   = negOps[1].reg;
                }
                else if (negative.inst->op == MicroInstrOpcode::OpUnaryReg && negOps && negOps[2].microOp == MicroOp::Negate &&
                         getNumBits(negOps[1].opBits) >= 32)
                {
                    const auto input = ctx.ssa->reachingDef(negOps[0].reg, negative.instRef);
                    if (!input.valid() || input.isPhi || !input.inst || input.inst->op != MicroInstrOpcode::LoadRegReg)
                        continue;
                    const auto* copy = input.inst->ops(*ctx.operands);
                    if (!copy || getNumBits(copy[2].opBits) < 32)
                        continue;
                    count     = copy[1].reg;
                    countRef  = input.instRef;
                    inputCopy = input.instRef;
                }
                else
                    continue;
                const uint32_t positiveSide  = 1 - negativeSide;
                MicroReg       positiveCount = shifts[positiveSide][2].reg;
                MicroInstrRef  positiveRef   = defs[positiveSide].instRef;
                MicroInstrRef  positiveCopy;
                if (positiveCount != count)
                {
                    const auto positive = ctx.ssa->reachingDef(positiveCount, positiveRef);
                    if (!positive.valid() || positive.isPhi || !positive.inst || positive.inst->op != MicroInstrOpcode::LoadRegReg)
                        continue;
                    const auto* copy = positive.inst->ops(*ctx.operands);
                    if (!copy || getNumBits(copy[2].opBits) < 32)
                        continue;
                    positiveCount = copy[1].reg;
                    positiveRef   = positive.instRef;
                    positiveCopy  = positive.instRef;
                }
                if (positiveCount != count || !count.isVirtualInt() || count == ops[0].reg)
                    continue;
                const uint32_t countValue = ctx.ssa->reachingValueId(count, countRef);
                if (countValue == MicroSsaState::K_INVALID_VALUE || ctx.ssa->reachingValueId(count, positiveRef) != countValue ||
                    ctx.ssa->reachingValueId(count, ref) != countValue ||
                    !ctx.claimAll({ref, defs[0].instRef, defs[1].instRef, negative.instRef,
                                   copies[0].isValid() ? copies[0] : ref, copies[1].isValid() ? copies[1] : ref,
                                   negativeCopy.isValid() ? negativeCopy : ref, zeroRef.isValid() ? zeroRef : ref,
                                   inputCopy.isValid() ? inputCopy : ref, positiveCopy.isValid() ? positiveCopy : ref}))
                    continue;
                MicroInstrOperand copy[3];
                copy[0].reg    = ops[0].reg;
                copy[1].reg    = sourceReg;
                copy[2].opBits = bits;
                ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadRegReg, copy);
                MicroInstrOperand rotate[4];
                rotate[0].reg     = ops[0].reg;
                rotate[1].reg     = count;
                rotate[2].opBits  = bits;
                rotate[3].microOp = shifts[positiveSide][4].microOp == MicroOp::ShiftLeft ? MicroOp::RotateLeft : MicroOp::RotateRight;
                ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegReg, rotate);
                return true;
            }
            return false;
        }

        // Complementary logical shifts of one value form a rotate. Keep the
        // input reads and the left result's copies at their original positions.
        // A byte or word rotate keeps the upper bits the byte or word `or` kept:
        // `(x << 8) | (x >> 8)` on a word is `rol ax, 8`.
        bool tryFoldRotate(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            if (!ctx.ssa || ops[3].microOp != MicroOp::Or || !ops[1].reg.isVirtualInt())
                return false;
            const MicroOpBits bits = ops[2].opBits;
            if (bits != MicroOpBits::B8 && bits != MicroOpBits::B16 && bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                return false;
            std::array                                regs{ops[0].reg, ops[1].reg};
            std::array                                defs{ctx.ssa->reachingDef(regs[0], ref), ctx.ssa->reachingDef(regs[1], ref)};
            std::array                                copies{MicroInstrRef::invalid(), MicroInstrRef::invalid()};
            std::array<MicroSsaState::ReachingDef, 2> inputs;
            std::array<const MicroInstrOperand*, 2>   shifts;
            std::array<const MicroInstrOperand*, 2>   inputOps;
            for (uint32_t i = 0; i < 2; ++i)
            {
                if (defs[i].valid() && !defs[i].isPhi && defs[i].inst && defs[i].inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = defs[i].inst->ops(*ctx.operands);
                    if (!copy || (copy[2].opBits != bits && copy[2].opBits != MicroOpBits::B64) ||
                        !copy[1].reg.isVirtualInt() || ctx.ssa->transitiveInstructionUseCount(defs[i].valueId, 2) != 1)
                        return false;
                    copies[i] = defs[i].instRef;
                    regs[i]   = copy[1].reg;
                    defs[i]   = ctx.ssa->reachingDef(regs[i], copies[i]);
                }
                if (!defs[i].valid() || defs[i].isPhi || !defs[i].inst || defs[i].inst->op != MicroInstrOpcode::OpBinaryRegImm ||
                    ctx.ssa->transitiveInstructionUseCount(defs[i].valueId, 2) != 1)
                    return false;
                shifts[i] = defs[i].inst->ops(*ctx.operands);
                if (!shifts[i] || shifts[i][3].hasWideImmediateValue() ||
                    (shifts[i][2].microOp != MicroOp::ShiftLeft && shifts[i][2].microOp != MicroOp::ShiftRight) ||
                    shifts[i][3].valueU64 == 0 || shifts[i][3].valueU64 >= getNumBits(bits))
                    return false;
                inputs[i] = ctx.ssa->reachingDef(regs[i], defs[i].instRef);
                if (!inputs[i].valid() || inputs[i].isPhi || !inputs[i].inst || inputs[i].inst->op != MicroInstrOpcode::LoadRegReg)
                    return false;
                inputOps[i] = inputs[i].inst->ops(*ctx.operands);
                if (!inputOps[i] || getNumBits(inputOps[i][2].opBits) < getNumBits(shifts[i][1].opBits) || !inputOps[i][1].reg.isVirtualInt() ||
                    !ctx.areCpuFlagsDeadAfter(defs[i].instRef))
                    return false;
            }
            if (regs[0] == regs[1] || shifts[0][1].opBits != shifts[1][1].opBits ||
                shifts[0][2].microOp == shifts[1][2].microOp ||
                shifts[0][3].valueU64 + shifts[1][3].valueU64 != getNumBits(bits) ||
                inputOps[0][1].reg != inputOps[1][1].reg)
                return false;
            const uint32_t source = ctx.ssa->reachingValueId(inputOps[0][1].reg, inputs[0].instRef);
            if (source == MicroSsaState::K_INVALID_VALUE || ctx.ssa->reachingValueId(inputOps[1][1].reg, inputs[1].instRef) != source)
                return false;
            if (shifts[0][1].opBits != bits &&
                (bits != MicroOpBits::B32 || shifts[0][1].opBits != MicroOpBits::B64 || !isValueZeroExtended32(ctx, source)))
                return false;
            if (!ctx.areCpuFlagsDeadAfter(ref))
                return false;
            bool seenSecond = false;
            auto walker     = MicroStorage::Iterator{ctx.storage, defs[0].instRef};
            for (uint32_t step = 0; step < K_MAX_INPLACE_WINDOW && walker.current.isValid() && walker.current != ref; ++step, ++walker)
            {
                const auto*         current = &*walker;
                const MicroInstrRef cursor  = walker.current;
                if (isBlockBoundary(*current))
                    return false;
                seenSecond |= cursor == defs[1].instRef;
            }
            if (walker.current != ref || !seenSecond ||
                !ctx.claimAll({ref, defs[0].instRef, defs[1].instRef, inputs[0].instRef, inputs[1].instRef,
                               copies[0].isValid() ? copies[0] : ref, copies[1].isValid() ? copies[1] : ref}))
                return false;
            MicroInstrOperand rotate[4];
            rotate[0].reg     = regs[0];
            rotate[1].opBits  = bits;
            rotate[2].microOp = shifts[0][2].microOp == MicroOp::ShiftLeft ? MicroOp::RotateLeft : MicroOp::RotateRight;
            rotate[3]         = shifts[0][3];
            ctx.emitRewrite(defs[0].instRef, MicroInstrOpcode::OpBinaryRegImm, rotate);
            ctx.emitErase(defs[1].instRef);
            if (copies[1].isValid())
                ctx.emitErase(copies[1]);
            ctx.emitErase(ref);
            return true;
        }

        struct MaskedInput
        {
            MicroReg      reg;
            MicroReg      rawSource;
            MicroReg      source;
            MicroInstrRef defRef;
            MicroInstrRef copyRef;
            MicroInstrRef sourceCopyRef;
            MicroInstrRef sourceRef;
            uint64_t      mask = 0;
        };

        bool readMaskedInput(MaskedInput& out, const Context& ctx, MicroReg reg, MicroInstrRef ref, MicroOpBits bits)
        {
            auto def = ctx.ssa->reachingDef(reg, ref);
            if (def.valid() && !def.isPhi && def.inst && def.inst->op == MicroInstrOpcode::LoadRegReg)
            {
                const auto* copy = def.inst->ops(*ctx.operands);
                if (!copy || !copy[1].reg.isVirtualInt() || getNumBits(copy[2].opBits) < getNumBits(bits) ||
                    ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                    return false;
                out.copyRef = def.instRef;
                reg         = copy[1].reg;
                def         = ctx.ssa->reachingDef(reg, out.copyRef);
            }
            if (!def.valid() || def.isPhi || !def.inst || ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                return false;
            const auto* ops = def.inst->ops(*ctx.operands);
            if (!ops)
                return false;
            out.reg       = reg;
            out.defRef    = def.instRef;
            out.rawSource = reg;
            if (def.inst->op == MicroInstrOpcode::OpBinaryRegImm)
            {
                if (ops[1].opBits != bits || ops[2].microOp != MicroOp::And || ops[3].hasWideImmediateValue())
                    return false;
                out.mask = ops[3].valueU64 & getBitsMask(bits);
                if (!ctx.areCpuFlagsDeadAfter(def.instRef))
                    return false;
            }
            else if (def.inst->op == MicroInstrOpcode::LoadZeroExtRegReg)
            {
                if (ops[2].opBits != bits || !ops[1].reg.isVirtualInt() ||
                    ops[3].opBits == MicroOpBits::Zero || getNumBits(ops[3].opBits) > getNumBits(bits))
                    return false;
                out.mask      = getBitsMask(ops[3].opBits);
                out.rawSource = ops[1].reg;
            }
            else
                return false;

            out.source    = out.rawSource;
            out.sourceRef = out.defRef;
            if (out.reg == out.rawSource)
            {
                const auto input = ctx.ssa->reachingDef(out.source, out.sourceRef);
                if (input.valid() && !input.isPhi && input.inst && input.inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = input.inst->ops(*ctx.operands);
                    if (copy && copy[1].reg.isVirtualInt() && getNumBits(copy[2].opBits) >= getNumBits(bits))
                    {
                        out.source        = copy[1].reg;
                        out.sourceRef     = input.instRef;
                        out.sourceCopyRef = input.instRef;
                    }
                }
            }
            return true;
        }

        // (a & M) op (a & N) = a & (M op N). Zero-extensions are masks
        // too, so canonicalizing a byte mask early must not hide this fold.
        bool tryCombineBitMasks(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            const MicroOp op = ops[3].microOp;
            if (!ctx.ssa || (op != MicroOp::And && op != MicroOp::Or && op != MicroOp::Xor) || !ops[1].reg.isVirtualInt())
                return false;
            const MicroOpBits bits = ops[2].opBits;
            if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                return false;
            MaskedInput lhs;
            MaskedInput rhs;
            if (!readMaskedInput(lhs, ctx, ops[0].reg, ref, bits) || !readMaskedInput(rhs, ctx, ops[1].reg, ref, bits) ||
                lhs.source != rhs.source || lhs.defRef == rhs.defRef)
                return false;
            if (!ctx.ssa->sameValueAt(lhs.source, lhs.sourceRef, rhs.sourceRef))
                return false;
            if (!ctx.claimAll({ref, lhs.defRef, rhs.defRef, lhs.copyRef.isValid() ? lhs.copyRef : ref, rhs.copyRef.isValid() ? rhs.copyRef : ref,
                               lhs.sourceCopyRef.isValid() ? lhs.sourceCopyRef : ref, rhs.sourceCopyRef.isValid() ? rhs.sourceCopyRef : ref}))
                return false;

            // Keep the left input snapshot where the original mask read it.
            if (lhs.reg == lhs.rawSource)
                ctx.emitErase(lhs.defRef);
            else
            {
                MicroInstrOperand copy[3];
                copy[0].reg    = lhs.reg;
                copy[1].reg    = lhs.rawSource;
                copy[2].opBits = bits;
                ctx.emitRewrite(lhs.defRef, MicroInstrOpcode::LoadRegReg, copy);
            }
            ctx.emitErase(rhs.defRef);
            if (rhs.copyRef.isValid())
                ctx.emitErase(rhs.copyRef);
            MicroInstrOperand combined[4];
            combined[0].reg      = ops[0].reg;
            combined[1].opBits   = bits;
            combined[2].microOp  = MicroOp::And;
            combined[3].valueU64 = op == MicroOp::And ? lhs.mask & rhs.mask : op == MicroOp::Or ? lhs.mask | rhs.mask
                                                                                                : lhs.mask ^ rhs.mask;
            ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegImm, combined);
            return true;
        }

        // ~a ^ ~b = a ^ b. Erasing the two single-use complements keeps
        // their input reads in place. NOT preserves flags, and the final XOR
        // computes the same result and flags even when a branch reads them.
        bool tryCancelBitwiseComplements(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            if (!ctx.ssa || ops[3].microOp != MicroOp::Xor || !ops[1].reg.isVirtualInt())
                return false;
            const MicroOpBits bits = ops[2].opBits;
            if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                return false;
            std::array defs{ctx.ssa->reachingDef(ops[0].reg, ref), ctx.ssa->reachingDef(ops[1].reg, ref)};
            std::array copies{MicroInstrRef::invalid(), MicroInstrRef::invalid()};
            for (uint32_t i = 0; i < 2; ++i)
            {
                if (defs[i].valid() && !defs[i].isPhi && defs[i].inst && defs[i].inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = defs[i].inst->ops(*ctx.operands);
                    if (!copy || !copy[1].reg.isVirtualInt() || getNumBits(copy[2].opBits) < getNumBits(bits) ||
                        ctx.ssa->transitiveInstructionUseCount(defs[i].valueId, 2) != 1)
                        return false;
                    copies[i] = defs[i].instRef;
                    defs[i]   = ctx.ssa->reachingDef(copy[1].reg, copies[i]);
                }
                if (!defs[i].valid() || defs[i].isPhi || !defs[i].inst || defs[i].inst->op != MicroInstrOpcode::OpUnaryReg ||
                    ctx.ssa->transitiveInstructionUseCount(defs[i].valueId, 2) != 1)
                    return false;
                const auto* unary = defs[i].inst->ops(*ctx.operands);
                if (!unary || unary[1].opBits != bits || unary[2].microOp != MicroOp::BitwiseNot)
                    return false;
            }
            if (defs[0].instRef == defs[1].instRef ||
                !ctx.claimAll({ref, defs[0].instRef, defs[1].instRef, copies[0].isValid() ? copies[0] : ref, copies[1].isValid() ? copies[1] : ref}))
                return false;
            ctx.emitErase(defs[0].instRef);
            ctx.emitErase(defs[1].instRef);
            return true;
        }

        // a + (-b) = a - b; a - (-b) = a + b. Removing the single-use
        // negation preserves its input snapshot through any intervening copy.
        bool tryFoldNegatedRhs(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            if (!ctx.ssa || (ops[3].microOp != MicroOp::Add && ops[3].microOp != MicroOp::Subtract) ||
                !ops[1].reg.isVirtualInt())
                return false;
            const MicroOpBits bits = ops[2].opBits;
            if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                return false;
            auto          def = ctx.ssa->reachingDef(ops[1].reg, ref);
            MicroInstrRef copyRef;
            if (!skipSingleUseIntCopy(ctx, def, copyRef, bits))
                return false;
            if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::OpUnaryReg ||
                ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                return false;
            const auto* unary = def.inst->ops(*ctx.operands);
            if (!unary || unary[1].opBits != bits || unary[2].microOp != MicroOp::Negate ||
                !ctx.areCpuFlagsDeadAfter(def.instRef) ||
                !ctx.areCpuFlagsDeadAfter(ref) ||
                !ctx.claimAll({ref, def.instRef, copyRef.isValid() ? copyRef : ref}))
                return false;
            MicroInstrOperand binary[4];
            std::ranges::copy(std::span{ops, 4}, binary);
            binary[3].microOp = ops[3].microOp == MicroOp::Add ? MicroOp::Subtract : MicroOp::Add;
            ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegReg, binary);
            ctx.emitErase(def.instRef);
            return true;
        }

        // (-a) - b = -(a + b). Move the single-use negation after the
        // arithmetic while retaining both original operand snapshots.
        bool tryFoldNegatedLhs(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            if (!ctx.ssa || ops[3].microOp != MicroOp::Subtract ||
                !ops[1].reg.isVirtualInt())
                return false;
            const MicroOpBits bits = ops[2].opBits;
            if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                return false;
            auto          def = ctx.ssa->reachingDef(ops[0].reg, ref);
            MicroInstrRef copyRef;
            if (!skipSingleUseIntCopy(ctx, def, copyRef, bits))
                return false;
            if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::OpUnaryReg ||
                ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                return false;
            const auto* unary = def.inst->ops(*ctx.operands);
            if (!unary || unary[1].opBits != bits || unary[2].microOp != MicroOp::Negate ||
                !ctx.areCpuFlagsDeadAfter(def.instRef) ||
                !ctx.areCpuFlagsDeadAfter(ref) ||
                !ctx.claimAll({ref, def.instRef, copyRef.isValid() ? copyRef : ref}))
                return false;
            MicroInstrOperand binary[4];
            std::ranges::copy(std::span{ops, 4}, binary);
            binary[3].microOp = MicroOp::Add;
            ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegReg, binary);
            MicroInstrOperand negate[3];
            negate[0].reg     = ops[0].reg;
            negate[1].opBits  = bits;
            negate[2].microOp = MicroOp::Negate;
            ctx.emitRewrite(ref, MicroInstrOpcode::OpUnaryReg, negate);
            ctx.emitErase(def.instRef);
            return true;
        }

        // a ^ ~b = ~(a ^ b). Keep both input snapshots, but let the XOR
        // consume the original value so the complemented temporary can die.
        bool tryMoveXorComplement(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            if (!ctx.ssa || ops[3].microOp != MicroOp::Xor || !ops[1].reg.isVirtualInt())
                return false;
            const MicroOpBits bits = ops[2].opBits;
            if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                return false;
            for (uint32_t side = 0; side < 2; ++side)
            {
                auto          def = ctx.ssa->reachingDef(ops[side].reg, ref);
                MicroInstrRef copyRef;
                if (def.valid() && !def.isPhi && def.inst && def.inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = def.inst->ops(*ctx.operands);
                    if (!copy || !copy[1].reg.isVirtualInt() || getNumBits(copy[2].opBits) < getNumBits(bits) ||
                        ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                        continue;
                    copyRef = def.instRef;
                    def     = ctx.ssa->reachingDef(copy[1].reg, copyRef);
                }
                if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::OpUnaryReg ||
                    ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                    continue;
                const auto* unary = def.inst->ops(*ctx.operands);
                if (!unary || unary[1].opBits != bits || unary[2].microOp != MicroOp::BitwiseNot ||
                    !ctx.areCpuFlagsDeadAfter(ref) ||
                    !ctx.claimAll({ref, def.instRef, copyRef.isValid() ? copyRef : ref}))
                    continue;
                ctx.emitErase(def.instRef);
                ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegReg, std::span{ops, 4});
                MicroInstrOperand complement[3];
                complement[0].reg     = ops[0].reg;
                complement[1].opBits  = bits;
                complement[2].microOp = MicroOp::BitwiseNot;
                ctx.emitRewrite(ref, MicroInstrOpcode::OpUnaryReg, complement);
                return true;
            }
            return false;
        }

        // Both masked arms wait for the mask, but only one waits for either data
        // operand. An arm that depends on both other inputs pays an extra link
        // in the XOR/AND/XOR form. Inspect a bounded local SSA slice to identify it.
        bool lateBitwiseSelectArm(const Context& ctx, MicroInstrRef ref, MicroReg a, MicroReg b, MicroReg mask)
        {
            using MicroOptimizationLimits::InstructionCombineRegReg::K_MAX_BITWISE_SELECT_PREDECESSORS;
            const uint32_t aValue    = ctx.ssa->reachingValueId(a, ref);
            const uint32_t bValue    = ctx.ssa->reachingValueId(b, ref);
            const uint32_t maskValue = ctx.ssa->reachingValueId(mask, ref);
            const uint32_t lateArm   = std::max(aValue, bValue);
            const uint32_t earlyArm  = std::min(aValue, bValue);
            if (lateArm == MicroSsaState::K_INVALID_VALUE || maskValue >= lateArm || earlyArm == lateArm || maskValue == earlyArm)
                return false;

            // SSA assigns value identities in instruction order within one block.
            const MicroSsaState::ValueInfo* late  = ctx.ssa->valueInfo(lateArm);
            const uint32_t                  block = late->blockIndex;
            if (ctx.ssa->valueInfo(earlyArm)->blockIndex != block || ctx.ssa->valueInfo(maskValue)->blockIndex != block)
                return false;

            const uint32_t                                           firstInput = std::min(earlyArm, maskValue);
            SmallVector<uint32_t, K_MAX_BITWISE_SELECT_PREDECESSORS> pending{lateArm};
            bool                                                     dependsOnArm  = false;
            bool                                                     dependsOnMask = false;
            for (size_t index = 0; index < pending.size(); ++index)
            {
                const auto* value  = ctx.ssa->valueInfo(pending[index]);
                const auto* useDef = ctx.ssa->instrUseDef(value->instRef);
                if (!useDef || value->blockIndex != block)
                    continue;
                for (const MicroReg input : useDef->uses)
                {
                    const uint32_t inputValue = ctx.ssa->reachingValueId(input, value->instRef);
                    if (inputValue == earlyArm)
                        dependsOnArm = true;
                    else if (inputValue == maskValue)
                        dependsOnMask = true;
                    else if (inputValue > firstInput && inputValue < pending[index] &&
                             pending.size() < K_MAX_BITWISE_SELECT_PREDECESSORS && !std::ranges::contains(pending, inputValue))
                        pending.push_back(inputValue);
                }
                if (dependsOnArm && dependsOnMask)
                    return true;
            }
            return false;
        }

        // (a & mask) | (b & ~mask) = b ^ ((a ^ b) & mask).
        // Rebuild only the final value, after proving all three inputs survive
        // there. Dead-code elimination then removes the old single-use arms.
        bool tryFoldBitwiseSelect(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            if (!ctx.ssa || (ops[3].microOp != MicroOp::Or && ops[3].microOp != MicroOp::Xor) || !ops[1].reg.isVirtualInt())
                return false;
            const MicroOpBits bits = ops[2].opBits;
            if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                return false;
            std::array                                  regs{ops[0].reg, ops[1].reg};
            std::array                                  defs{ctx.ssa->reachingDef(regs[0], ref), ctx.ssa->reachingDef(regs[1], ref)};
            std::array<MicroInstrRef, 2>                copies;
            std::array<MicroSsaState::ReachingDef, 2>   initial;
            std::array<std::array<MicroReg, 2>, 2>      inputs;
            std::array<std::array<MicroInstrRef, 2>, 2> inputRefs;
            for (uint32_t side = 0; side < 2; ++side)
            {
                auto& def = defs[side];
                if (def.valid() && !def.isPhi && def.inst && def.inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = def.inst->ops(*ctx.operands);
                    if (!copy || !copy[1].reg.isVirtualInt() || getNumBits(copy[2].opBits) < getNumBits(bits) ||
                        ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                        return false;
                    copies[side] = def.instRef;
                    regs[side]   = copy[1].reg;
                    def          = ctx.ssa->reachingDef(regs[side], copies[side]);
                }
                if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::OpBinaryRegReg ||
                    ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                    return false;
                const auto* binary = def.inst->ops(*ctx.operands);
                if (!binary || binary[2].opBits != bits || binary[3].microOp != MicroOp::And || !binary[1].reg.isVirtualInt())
                    return false;
                initial[side]     = ctx.ssa->reachingDef(regs[side], def.instRef);
                const auto& start = initial[side];
                if (!start.valid() || start.isPhi || !start.inst || start.inst->op != MicroInstrOpcode::LoadRegReg)
                    return false;
                const auto* copy = start.inst->ops(*ctx.operands);
                if (!copy || !copy[1].reg.isVirtualInt() || getNumBits(copy[2].opBits) < getNumBits(bits) ||
                    !ctx.areCpuFlagsDeadAfter(def.instRef))
                    return false;
                inputs[side]    = {copy[1].reg, binary[1].reg};
                inputRefs[side] = {start.instRef, def.instRef};
            }
            if (defs[0].instRef == defs[1].instRef)
                return false;

            for (uint32_t invertedSide = 0; invertedSide < 2; ++invertedSide)
            {
                const uint32_t normalSide = 1 - invertedSide;
                for (uint32_t invertedMask = 0; invertedMask < 2; ++invertedMask)
                {
                    MicroReg      inverse    = inputs[invertedSide][invertedMask];
                    auto          inverseDef = ctx.ssa->reachingDef(inverse, inputRefs[invertedSide][invertedMask]);
                    MicroInstrRef inverseCopy;
                    if (inverseDef.valid() && !inverseDef.isPhi && inverseDef.inst && inverseDef.inst->op == MicroInstrOpcode::LoadRegReg)
                    {
                        const auto* copy = inverseDef.inst->ops(*ctx.operands);
                        if (!copy || !copy[1].reg.isVirtualInt() || getNumBits(copy[2].opBits) < getNumBits(bits))
                            continue;
                        inverseCopy = inverseDef.instRef;
                        inverse     = copy[1].reg;
                        inverseDef  = ctx.ssa->reachingDef(inverse, inverseCopy);
                    }
                    if (!inverseDef.valid() || inverseDef.isPhi || !inverseDef.inst || inverseDef.inst->op != MicroInstrOpcode::OpUnaryReg)
                        continue;
                    const auto* unary = inverseDef.inst->ops(*ctx.operands);
                    if (!unary || unary[1].opBits != bits || unary[2].microOp != MicroOp::BitwiseNot)
                        continue;
                    const auto inverseInput = ctx.ssa->reachingDef(inverse, inverseDef.instRef);
                    if (!inverseInput.valid() || inverseInput.isPhi || !inverseInput.inst || inverseInput.inst->op != MicroInstrOpcode::LoadRegReg)
                        continue;
                    const auto* maskCopy = inverseInput.inst->ops(*ctx.operands);
                    if (!maskCopy || !maskCopy[1].reg.isVirtualInt() || getNumBits(maskCopy[2].opBits) < getNumBits(bits))
                        continue;
                    const MicroReg mask = maskCopy[1].reg;
                    for (uint32_t normalMask = 0; normalMask < 2; ++normalMask)
                    {
                        if (mask != inputs[normalSide][normalMask])
                            continue;
                        const auto maskValue = ctx.ssa->reachingDef(mask, inverseInput.instRef);
                        if (!maskValue.valid() || ctx.ssa->reachingValueId(mask, inputRefs[normalSide][normalMask]) != maskValue.valueId ||
                            ctx.ssa->reachingValueId(mask, ref) != maskValue.valueId)
                            continue;
                        const MicroReg a = inputs[normalSide][1 - normalMask];
                        const MicroReg b = inputs[invertedSide][1 - invertedMask];
                        if (ops[0].reg == a || ops[0].reg == b || ops[0].reg == mask ||
                            !ctx.ssa->sameValueAt(a, inputRefs[normalSide][1 - normalMask], ref) ||
                            !ctx.ssa->sameValueAt(b, inputRefs[invertedSide][1 - invertedMask], ref))
                            continue;
                        if (lateBitwiseSelectArm(ctx, ref, a, b, mask))
                            return false;
                        if (!ctx.claimAll({ref, defs[0].instRef, defs[1].instRef, initial[0].instRef, initial[1].instRef,
                                           inverseDef.instRef, inverseInput.instRef, inverseCopy.isValid() ? inverseCopy : ref,
                                           copies[0].isValid() ? copies[0] : ref, copies[1].isValid() ? copies[1] : ref}))
                            continue;
                        MicroInstrOperand copy[3];
                        copy[0].reg    = ops[0].reg;
                        copy[1].reg    = a;
                        copy[2].opBits = bits;
                        ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadRegReg, copy);
                        MicroInstrOperand binary[4];
                        binary[0].reg     = ops[0].reg;
                        binary[1].reg     = b;
                        binary[2].opBits  = bits;
                        binary[3].microOp = MicroOp::Xor;
                        ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegReg, binary);
                        binary[1].reg     = mask;
                        binary[3].microOp = MicroOp::And;
                        ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegReg, binary);
                        binary[1].reg     = b;
                        binary[3].microOp = MicroOp::Xor;
                        ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegReg, binary);
                        return true;
                    }
                }
            }
            return false;
        }

        // (a | b) - (a & b) = a ^ b: the subtrahend only contains bits
        // already set in the minuend, so no borrow can cross a bit position.
        bool tryFoldBitwiseDifference(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            if (!ctx.ssa || ops[3].microOp != MicroOp::Subtract || !ops[1].reg.isVirtualInt() ||
                (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64) ||
                !ctx.areCpuFlagsDeadAfter(ref))
                return false;
            const MicroOpBits                           bits = ops[2].opBits;
            std::array                                  regs{ops[0].reg, ops[1].reg};
            std::array                                  defs{ctx.ssa->reachingDef(regs[0], ref), ctx.ssa->reachingDef(regs[1], ref)};
            std::array<MicroInstrRef, 2>                copies;
            std::array<MicroSsaState::ReachingDef, 2>   initial;
            std::array<std::array<MicroReg, 2>, 2>      inputs;
            std::array<std::array<MicroInstrRef, 2>, 2> inputRefs;
            for (uint32_t side = 0; side < 2; ++side)
            {
                auto& def = defs[side];
                if (def.valid() && !def.isPhi && def.inst && def.inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = def.inst->ops(*ctx.operands);
                    if (!copy || copy[2].opBits != bits || !copy[1].reg.isVirtualInt() ||
                        ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                        return false;
                    copies[side] = def.instRef;
                    regs[side]   = copy[1].reg;
                    def          = ctx.ssa->reachingDef(regs[side], copies[side]);
                }
                if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::OpBinaryRegReg ||
                    ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                    return false;
                const auto* binary = def.inst->ops(*ctx.operands);
                if (!binary || binary[2].opBits != bits || binary[3].microOp != (side == 0 ? MicroOp::Or : MicroOp::And) ||
                    !binary[1].reg.isVirtualInt() ||
                    !ctx.areCpuFlagsDeadAfter(def.instRef))
                    return false;
                initial[side] = ctx.ssa->reachingDef(regs[side], def.instRef);
                if (!initial[side].valid() || initial[side].isPhi || !initial[side].inst || initial[side].inst->op != MicroInstrOpcode::LoadRegReg)
                    return false;
                const auto* copy = initial[side].inst->ops(*ctx.operands);
                if (!copy || copy[2].opBits != bits || !copy[1].reg.isVirtualInt())
                    return false;
                inputs[side]    = {copy[1].reg, binary[1].reg};
                inputRefs[side] = {initial[side].instRef, def.instRef};
            }
            for (uint32_t order = 0; order < 2; ++order)
            {
                bool equal = true;
                for (uint32_t input = 0; input < 2; ++input)
                {
                    const MicroReg reg   = inputs[0][input];
                    const uint32_t value = ctx.ssa->reachingValueId(reg, inputRefs[0][input]);
                    equal &= value != MicroSsaState::K_INVALID_VALUE && reg == inputs[1][input ^ order] &&
                             ctx.ssa->reachingValueId(reg, inputRefs[1][input ^ order]) == value &&
                             ctx.ssa->reachingValueId(reg, ref) == value;
                }
                if (!equal || ops[0].reg == inputs[0][1] ||
                    !ctx.claimAll({ref, defs[0].instRef, defs[1].instRef, initial[0].instRef, initial[1].instRef,
                                   copies[0].isValid() ? copies[0] : ref, copies[1].isValid() ? copies[1] : ref}))
                    continue;
                MicroInstrOperand copy[3];
                copy[0].reg    = ops[0].reg;
                copy[1].reg    = inputs[0][0];
                copy[2].opBits = bits;
                ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadRegReg, copy);
                MicroInstrOperand binary[4];
                binary[0].reg     = ops[0].reg;
                binary[1].reg     = inputs[0][1];
                binary[2].opBits  = bits;
                binary[3].microOp = MicroOp::Xor;
                ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegReg, binary);
                return true;
            }
            return false;
        }

        // Two addresses of the same base value differ by their displacements.
        // Replacing only the subtraction also preserves other address users.
        bool tryFoldAddressDifference(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            if (!ctx.ssa || ops[3].microOp != MicroOp::Subtract || !ops[1].reg.isVirtualInt() ||
                (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64) ||
                !ctx.areCpuFlagsDeadAfter(ref))
                return false;
            const MicroOpBits bits = ops[2].opBits;
            for (uint32_t side = 0; side < 2; ++side)
            {
                auto          address = ctx.ssa->reachingDef(ops[side].reg, ref);
                MicroInstrRef addressCopy;
                if (address.valid() && !address.isPhi && address.inst && address.inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = address.inst->ops(*ctx.operands);
                    if (!copy || copy[2].opBits != bits || !copy[1].reg.isVirtualInt())
                        continue;
                    addressCopy = address.instRef;
                    address     = ctx.ssa->reachingDef(copy[1].reg, addressCopy);
                }
                if (!address.valid() || address.isPhi || !address.inst || address.inst->op != MicroInstrOpcode::LoadAddrRegMem)
                    continue;
                const auto* lea = address.inst->ops(*ctx.operands);
                if (!lea || lea[2].opBits != bits || !lea[1].reg.isVirtualInt() || lea[3].hasWideImmediateValue())
                    continue;
                MicroReg      other    = ops[1 - side].reg;
                MicroInstrRef otherRef = ref;
                MicroInstrRef otherCopy;
                uint64_t      otherDisplacement = 0;
                if (other != lea[1].reg)
                {
                    auto value = ctx.ssa->reachingDef(other, ref);
                    if (value.valid() && !value.isPhi && value.inst && value.inst->op == MicroInstrOpcode::LoadRegReg)
                    {
                        const auto* copy = value.inst->ops(*ctx.operands);
                        if (!copy || copy[2].opBits != bits)
                            continue;
                        other     = copy[1].reg;
                        otherRef  = value.instRef;
                        otherCopy = value.instRef;
                        value     = ctx.ssa->reachingDef(other, otherRef);
                    }
                    if (other != lea[1].reg)
                    {
                        if (!value.valid() || value.isPhi || !value.inst || value.inst->op != MicroInstrOpcode::LoadAddrRegMem)
                            continue;
                        const auto* otherLea = value.inst->ops(*ctx.operands);
                        if (!otherLea || otherLea[1].reg != lea[1].reg || otherLea[2].opBits != bits || otherLea[3].hasWideImmediateValue())
                            continue;
                        other             = otherLea[1].reg;
                        otherRef          = value.instRef;
                        otherDisplacement = otherLea[3].valueU64;
                    }
                }
                if (!ctx.ssa->sameValueAt(other, address.instRef, otherRef) ||
                    !ctx.claimAll({ref, address.instRef, otherRef, addressCopy.isValid() ? addressCopy : ref, otherCopy.isValid() ? otherCopy : ref}))
                    continue;
                const uint64_t    difference = lea[3].valueU64 - otherDisplacement;
                MicroInstrOperand result[3];
                result[0].reg      = ops[0].reg;
                result[1].opBits   = bits;
                result[2].valueU64 = (side == 0 ? difference : 0ull - difference) & getBitsMask(bits);
                ctx.emitRewrite(ref, MicroInstrOpcode::LoadRegImm, result);
                return true;
            }
            return false;
        }

        // a ^ (a | b) = ~a & b; a & (a ^ b) = a & ~b.
        // Reconstruct the result only when both original inputs still reach it.
        bool tryFoldRepeatedBitwiseComplement(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            const MicroOp outer = ops[3].microOp;
            if (!ctx.ssa || (outer != MicroOp::And && outer != MicroOp::Xor) || !ops[1].reg.isVirtualInt())
                return false;
            const MicroOpBits bits = ops[2].opBits;
            if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                return false;
            const MicroOp inner = outer == MicroOp::And ? MicroOp::Xor : MicroOp::Or;

            for (uint32_t side = 0; side < 2; ++side)
            {
                MicroReg      innerReg = ops[side].reg;
                auto          def      = ctx.ssa->reachingDef(innerReg, ref);
                MicroInstrRef resultCopy;
                if (def.valid() && !def.isPhi && def.inst && def.inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = def.inst->ops(*ctx.operands);
                    if (!copy || !copy[1].reg.isVirtualInt() || getNumBits(copy[2].opBits) < getNumBits(bits) ||
                        ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                        continue;
                    resultCopy = def.instRef;
                    innerReg   = copy[1].reg;
                    def        = ctx.ssa->reachingDef(innerReg, resultCopy);
                }
                if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::OpBinaryRegReg ||
                    ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                    continue;
                const auto* binary = def.inst->ops(*ctx.operands);
                if (!binary || binary[2].opBits != bits || binary[3].microOp != inner || !binary[1].reg.isVirtualInt())
                    continue;
                const auto initial = ctx.ssa->reachingDef(innerReg, def.instRef);
                if (!initial.valid() || initial.isPhi || !initial.inst || initial.inst->op != MicroInstrOpcode::LoadRegReg)
                    continue;
                const auto* input = initial.inst->ops(*ctx.operands);
                if (!input || !input[1].reg.isVirtualInt() || getNumBits(input[2].opBits) < getNumBits(bits))
                    continue;

                const std::array inputs{input[1].reg, binary[1].reg};
                const std::array inputRefs{initial.instRef, def.instRef};
                for (uint32_t common = 0; common < 2; ++common)
                {
                    MicroReg      other    = ops[1 - side].reg;
                    MicroInstrRef otherRef = ref;
                    MicroInstrRef otherCopy;
                    if (other != inputs[common])
                    {
                        const auto reaching = ctx.ssa->reachingDef(other, ref);
                        if (!reaching.valid() || reaching.isPhi || !reaching.inst || reaching.inst->op != MicroInstrOpcode::LoadRegReg)
                            continue;
                        const auto* copy = reaching.inst->ops(*ctx.operands);
                        if (!copy || getNumBits(copy[2].opBits) < getNumBits(bits))
                            continue;
                        other     = copy[1].reg;
                        otherRef  = reaching.instRef;
                        otherCopy = reaching.instRef;
                    }
                    if (other != inputs[common])
                        continue;
                    if (!ctx.ssa->sameValueAt(other, inputRefs[common], otherRef))
                        continue;
                    const uint32_t negatedIndex = outer == MicroOp::Xor ? common : 1 - common;
                    const MicroReg negated      = inputs[negatedIndex];
                    const MicroReg normal       = inputs[1 - negatedIndex];
                    if (!ctx.ssa->sameValueAt(negated, inputRefs[negatedIndex], ref) ||
                        !ctx.ssa->sameValueAt(normal, inputRefs[1 - negatedIndex], ref) ||
                        !ctx.areCpuFlagsDeadAfter(ref))
                        continue;
                    ctx.ensureVirtualIndices();
                    if (ctx.nextVirtualIntRegIndex >= MicroReg::K_MAX_INDEX ||
                        !ctx.claimAll({ref, def.instRef, initial.instRef, resultCopy.isValid() ? resultCopy : ref, otherCopy.isValid() ? otherCopy : ref}))
                        continue;
                    const MicroReg    temporary = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
                    MicroInstrOperand copy[3];
                    copy[0].reg    = temporary;
                    copy[1].reg    = negated;
                    copy[2].opBits = bits;
                    ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadRegReg, copy);
                    MicroInstrOperand complement[3];
                    complement[0].reg     = temporary;
                    complement[1].opBits  = bits;
                    complement[2].microOp = MicroOp::BitwiseNot;
                    ctx.emitInsertBefore(ref, MicroInstrOpcode::OpUnaryReg, complement);
                    MicroInstrOperand binaryAnd[4];
                    binaryAnd[0].reg     = temporary;
                    binaryAnd[1].reg     = normal;
                    binaryAnd[2].opBits  = bits;
                    binaryAnd[3].microOp = MicroOp::And;
                    ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegReg, binaryAnd);
                    copy[0].reg = ops[0].reg;
                    copy[1].reg = temporary;
                    ctx.emitRewrite(ref, MicroInstrOpcode::LoadRegReg, copy);
                    return true;
                }
            }
            return false;
        }

        // Repeated bitwise inputs absorb or cancel; addition and subtraction
        // cancel as (a + b) - a = b and (a - b) + b = a.
        // The inner value must belong to this expression alone. Keep the reads
        // at the final operation only when their original values still reach it.
        bool tryFoldRepeatedInput(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            const MicroOp outer = ops[3].microOp;
            if (!ctx.ssa || (outer != MicroOp::And && outer != MicroOp::Or && outer != MicroOp::Xor && outer != MicroOp::Add && outer != MicroOp::Subtract) || !ops[1].reg.isVirtualInt())
                return false;
            const MicroOpBits bits = ops[2].opBits;
            if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                return false;
            const bool    arithmetic = outer == MicroOp::Add || outer == MicroOp::Subtract;
            const MicroOp inner      = arithmetic ? (outer == MicroOp::Add ? MicroOp::Subtract : MicroOp::Add) : (outer == MicroOp::And ? MicroOp::Or : outer == MicroOp::Or ? MicroOp::And
                                                                                                                                                                             : MicroOp::Xor);

            for (uint32_t side = 0; side < (outer == MicroOp::Subtract ? 1u : 2u); ++side)
            {
                MicroReg      innerReg = ops[side].reg;
                auto          def      = ctx.ssa->reachingDef(innerReg, ref);
                MicroInstrRef resultCopy;
                if (def.valid() && !def.isPhi && def.inst && def.inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = def.inst->ops(*ctx.operands);
                    if (!copy || !copy[1].reg.isVirtualInt() || getNumBits(copy[2].opBits) < getNumBits(bits) ||
                        ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                        continue;
                    resultCopy = def.instRef;
                    innerReg   = copy[1].reg;
                    def        = ctx.ssa->reachingDef(innerReg, resultCopy);
                }
                if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::OpBinaryRegReg ||
                    ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                    continue;
                const auto* binary    = def.inst->ops(*ctx.operands);
                const bool  foldOrXor = binary && outer == MicroOp::Or && binary[3].microOp == MicroOp::Xor;
                if (!binary || binary[2].opBits != bits || (binary[3].microOp != inner && !foldOrXor) || !binary[1].reg.isVirtualInt())
                    continue;
                const auto initial = ctx.ssa->reachingDef(innerReg, def.instRef);
                if (!initial.valid() || initial.isPhi || !initial.inst || initial.inst->op != MicroInstrOpcode::LoadRegReg)
                    continue;
                const auto* input = initial.inst->ops(*ctx.operands);
                if (!input || !input[1].reg.isVirtualInt() || getNumBits(input[2].opBits) < getNumBits(bits))
                    continue;

                const std::array inputs{input[1].reg, binary[1].reg};
                const std::array inputRefs{initial.instRef, def.instRef};
                for (uint32_t common = 0; common < 2; ++common)
                {
                    // Subtraction's right input is the only one an outer add cancels.
                    if (outer == MicroOp::Add && common != 1)
                        continue;
                    MicroReg      other    = ops[1 - side].reg;
                    MicroInstrRef otherRef = ref;
                    MicroInstrRef otherCopy;
                    if (other != inputs[common])
                    {
                        const auto reaching = ctx.ssa->reachingDef(other, ref);
                        if (!reaching.valid() || reaching.isPhi || !reaching.inst || reaching.inst->op != MicroInstrOpcode::LoadRegReg)
                            continue;
                        const auto* copy = reaching.inst->ops(*ctx.operands);
                        if (!copy || getNumBits(copy[2].opBits) < getNumBits(bits))
                            continue;
                        other     = copy[1].reg;
                        otherRef  = reaching.instRef;
                        otherCopy = reaching.instRef;
                    }
                    if (other != inputs[common])
                        continue;
                    if (!ctx.ssa->sameValueAt(other, inputRefs[common], otherRef))
                        continue;
                    const uint32_t resultIndex = (outer == MicroOp::Xor || arithmetic) ? 1 - common : common;
                    const MicroReg result      = inputs[resultIndex];
                    if (!ctx.ssa->sameValueAt(result, inputRefs[resultIndex], ref))
                        continue;
                    if (!ctx.areCpuFlagsDeadAfter(ref) ||
                        !ctx.areCpuFlagsDeadAfter(def.instRef))
                        continue;
                    if (!ctx.claimAll({ref, def.instRef, initial.instRef, resultCopy.isValid() ? resultCopy : ref, otherCopy.isValid() ? otherCopy : ref}))
                        continue;

                    MicroInstrOperand copy[3];
                    copy[0].reg    = ops[0].reg;
                    copy[2].opBits = bits;
                    if (foldOrXor)
                    {
                        MicroInstrOperand absorbed[4];
                        std::copy_n(binary, 4, absorbed);
                        absorbed[3].microOp = MicroOp::Or;
                        ctx.emitRewrite(def.instRef, MicroInstrOpcode::OpBinaryRegReg, absorbed);
                        copy[1].reg = innerReg;
                    }
                    else
                    {
                        copy[1].reg = result;
                        ctx.emitErase(def.instRef);
                    }
                    ctx.emitRewrite(ref, MicroInstrOpcode::LoadRegReg, copy);
                    if (resultCopy.isValid())
                        ctx.emitErase(resultCopy);
                    return true;
                }
            }
            return false;
        }

        // q + (a - 3q) is a - 2q. Strength reduction commonly exposes this
        // shape when quotient and remainder by three are combined. Keep the
        // subtraction in place and reduce its single-use address product.
        bool tryReduceAddedScaledDifference(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            if (!ctx.ssa || ops[3].microOp != MicroOp::Add || ops[2].opBits != MicroOpBits::B64 || !ops[1].reg.isVirtualInt())
                return false;

            for (uint32_t quotientSide = 0; quotientSide < 2; ++quotientSide)
            {
                MicroReg      quotient     = ops[quotientSide].reg;
                auto          quotientDef  = ctx.ssa->reachingDef(quotient, ref);
                MicroInstrRef quotientCopy = MicroInstrRef::invalid();
                if (quotientDef.valid() && !quotientDef.isPhi && quotientDef.inst && quotientDef.inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = quotientDef.inst->ops(*ctx.operands);
                    if (!copy || copy[2].opBits != MicroOpBits::B64 || !copy[1].reg.isVirtualInt() ||
                        ctx.ssa->transitiveInstructionUseCount(quotientDef.valueId, 2) != 1)
                        continue;
                    quotientCopy = quotientDef.instRef;
                    quotient     = copy[1].reg;
                    quotientDef  = ctx.ssa->reachingDef(quotient, quotientCopy);
                }
                if (!quotientDef.valid())
                    continue;

                const MicroReg remainder    = ops[1 - quotientSide].reg;
                const auto     remainderDef = ctx.ssa->reachingDef(remainder, ref);
                if (!remainderDef.valid() || remainderDef.isPhi || !remainderDef.inst || remainderDef.inst->op != MicroInstrOpcode::OpBinaryRegReg ||
                    ctx.ssa->transitiveInstructionUseCount(remainderDef.valueId, 2) != 1)
                    continue;
                const auto* subtract = remainderDef.inst->ops(*ctx.operands);
                if (!subtract || subtract[0].reg != remainder || subtract[2].opBits != MicroOpBits::B64 || subtract[3].microOp != MicroOp::Subtract)
                    continue;

                const auto productDef = ctx.ssa->reachingDef(subtract[1].reg, remainderDef.instRef);
                if (!productDef.valid() || productDef.isPhi || !productDef.inst || productDef.inst->op != MicroInstrOpcode::LoadAddrAmcRegMem ||
                    ctx.ssa->transitiveInstructionUseCount(productDef.valueId, 2) != 1)
                    continue;
                const auto* product = productDef.inst->ops(*ctx.operands);
                if (!product || product[1].reg != quotient || product[2].reg != quotient ||
                    product[3].opBits != MicroOpBits::B64 || product[4].opBits != MicroOpBits::B64 ||
                    product[5].valueU64 != 2 || product[6].valueU64 != 0)
                    continue;
                const uint32_t productQuotient = ctx.ssa->reachingValueId(quotient, productDef.instRef);
                if (productQuotient == MicroSsaState::K_INVALID_VALUE || productQuotient != quotientDef.valueId ||
                    ctx.ssa->reachingValueId(quotient, ref) != quotientDef.valueId)
                    continue;

                bool                            foldLogicalHalf = false;
                const MicroInstrOperand*        shift           = nullptr;
                const MicroSsaState::ValueInfo* quotientInfo    = ctx.ssa->valueInfo(quotientDef.valueId);
                if (!quotientDef.isPhi && quotientDef.inst && quotientDef.inst->op == MicroInstrOpcode::OpBinaryRegImm && quotientInfo)
                {
                    shift           = quotientDef.inst->ops(*ctx.operands);
                    foldLogicalHalf = shift && shift[0].reg == quotient && shift[1].opBits == MicroOpBits::B64 &&
                                      shift[2].microOp == MicroOp::ShiftRight && !shift[3].hasWideImmediateValue() && shift[3].valueU64 == 1;
                    for (const auto& use : quotientInfo->uses)
                    {
                        foldLogicalHalf &= !use.isPhi() &&
                                           (use.instRef == productDef.instRef || use.instRef == quotientCopy);
                    }
                    foldLogicalHalf &= ctx.areCpuFlagsDeadAfter(quotientDef.instRef);
                }
                if (!ctx.areCpuFlagsDeadAfter(ref) ||
                    !ctx.areCpuFlagsDeadAfter(remainderDef.instRef) ||
                    !ctx.claimAll({ref, remainderDef.instRef, productDef.instRef, quotientCopy.isValid() ? quotientCopy : ref,
                                   foldLogicalHalf ? quotientDef.instRef : ref}))
                    continue;

                if (foldLogicalHalf)
                {
                    MicroInstrOperand masked[4];
                    std::copy_n(shift, 4, masked);
                    masked[2].microOp = MicroOp::And;
                    masked[3].setImmediateValue(ApInt(UINT64_MAX - 1, 64));
                    ctx.emitRewrite(quotientDef.instRef, MicroInstrOpcode::OpBinaryRegImm, masked);
                    const MicroInstrOperand productCopy[3] = {product[0], product[1], product[3]};
                    ctx.emitRewrite(productDef.instRef, MicroInstrOpcode::LoadRegReg, productCopy);
                }
                else
                {
                    MicroInstrOperand reducedProduct[8];
                    std::copy_n(product, 8, reducedProduct);
                    reducedProduct[5].valueU64 = 1;
                    ctx.emitRewrite(productDef.instRef, MicroInstrOpcode::LoadAddrAmcRegMem, reducedProduct, true);
                }

                MicroInstrOperand copy[3];
                copy[0].reg    = ops[0].reg;
                copy[1].reg    = remainder;
                copy[2].opBits = MicroOpBits::B64;
                ctx.emitRewrite(ref, MicroInstrOpcode::LoadRegReg, copy);
                return true;
            }
            return false;
        }

        struct ProductBit
        {
            MicroReg      reg      = MicroReg::invalid();
            uint32_t      index    = 0;
            MicroInstrRef shiftRef = MicroInstrRef::invalid();
            MicroInstrRef copyRef  = MicroInstrRef::invalid();
        };

        // Recover the original bit when its shifted value is used only by
        // this mask. Other consumers retain the shift and its existing value.
        void recoverProductBit(const Context& ctx, ProductBit& bit, MicroInstrRef inputRef, MicroInstrRef productRef)
        {
            const auto shifted = ctx.ssa->reachingDef(bit.reg, inputRef);
            if (!shifted.valid() || shifted.isPhi || !shifted.inst || shifted.inst->op != MicroInstrOpcode::OpBinaryRegImm)
                return;
            const auto* shift = shifted.inst->ops(*ctx.operands);
            if (!shift || (shift[2].microOp != MicroOp::ShiftRight && shift[2].microOp != MicroOp::ShiftArithmeticRight) ||
                (shift[1].opBits != MicroOpBits::B32 && shift[1].opBits != MicroOpBits::B64) || shift[3].hasWideImmediateValue())
                return;
            const uint32_t index = static_cast<uint32_t>(shift[3].valueU64 & (getNumBits(shift[1].opBits) - 1));
            // TEST can reach the low dword with an immediate, or the top bit
            // of the full register through its sign flag.
            if ((index >= 32 && index != 63) || ctx.ssa->transitiveInstructionUseCount(shifted.valueId, 2) != 1)
                return;
            const auto initial = ctx.ssa->reachingDef(bit.reg, shifted.instRef);
            if (!initial.valid() || initial.isPhi || !initial.inst || initial.inst->op != MicroInstrOpcode::LoadRegReg)
                return;
            const auto* copy = initial.inst->ops(*ctx.operands);
            if (!copy || !copy[1].reg.isVirtualInt() || getNumBits(copy[2].opBits) <= index)
                return;
            if (!ctx.ssa->sameValueAt(copy[1].reg, initial.instRef, productRef) ||
                !ctx.areCpuFlagsDeadAfter(shifted.instRef))
                return;
            bit.reg      = copy[1].reg;
            bit.index    = index;
            bit.shiftRef = shifted.instRef;
            bit.copyRef  = initial.instRef;
        }

        // A single extracted bit is a zero/one multiplier. Select the other input
        // directly and leave the original mask input available to other users.
        bool trySelectLowBitProduct(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            const MicroOpBits bits = ops[2].opBits;
            if (!ctx.ssa || ops[3].microOp != MicroOp::MultiplySigned || !ops[1].reg.isVirtualInt() ||
                (bits != MicroOpBits::B32 && bits != MicroOpBits::B64))
                return false;
            for (uint32_t side = 0; side < 2; ++side)
            {
                MicroReg      maskReg       = ops[side].reg;
                auto          mask          = ctx.ssa->reachingDef(maskReg, ref);
                MicroInstrRef maskCopy      = MicroInstrRef::invalid();
                uint32_t      maskCopyValue = 0;
                if (mask.valid() && !mask.isPhi && mask.inst && mask.inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = mask.inst->ops(*ctx.operands);
                    if (!copy || !copy[1].reg.isVirtualInt() || getNumBits(copy[2].opBits) < getNumBits(bits))
                        continue;
                    maskCopyValue = mask.valueId;
                    maskCopy      = mask.instRef;
                    maskReg       = copy[1].reg;
                    mask          = ctx.ssa->reachingDef(maskReg, maskCopy);
                }
                if (!mask.valid() || mask.isPhi || !mask.inst || mask.inst->op != MicroInstrOpcode::OpBinaryRegImm)
                    continue;
                const auto* masked = mask.inst->ops(*ctx.operands);
                if (!masked || masked[3].hasWideImmediateValue() ||
                    (masked[1].opBits != MicroOpBits::B32 && masked[1].opBits != MicroOpBits::B64))
                    continue;
                const uint32_t topBit   = getNumBits(masked[1].opBits) - 1;
                const bool     topShift = masked[2].microOp == MicroOp::ShiftRight && (masked[3].valueU64 & topBit) == topBit;
                if (!topShift && (masked[2].microOp != MicroOp::And || masked[3].valueU64 != 1))
                    continue;
                if (ctx.ssa->transitiveInstructionUseCount(mask.valueId, 2) != 1 ||
                    (maskCopy.isValid() && ctx.ssa->transitiveInstructionUseCount(maskCopyValue, 2) != 1))
                    continue;
                const auto initial = ctx.ssa->reachingDef(maskReg, mask.instRef);
                if (!initial.valid() || initial.isPhi || !initial.inst || initial.inst->op != MicroInstrOpcode::LoadRegReg)
                    continue;
                const auto* copied = initial.inst->ops(*ctx.operands);
                if (!copied || !copied[1].reg.isVirtualInt() || (topShift && getNumBits(copied[2].opBits) <= topBit))
                    continue;
                // A single-use computed factor can already carry the product
                // in its own result register. A zero plus CMOV then adds work.
                auto factor = ctx.ssa->reachingDef(ops[1 - side].reg, ref);
                for (uint32_t depth = 0; depth < MicroOptimizationLimits::InstructionCombineRegReg::K_MAX_FACTOR_COPY_DEPTH && factor.valid() && !factor.isPhi && factor.inst && factor.inst->op == MicroInstrOpcode::LoadRegReg; ++depth)
                {
                    const auto* copy = factor.inst->ops(*ctx.operands);
                    if (!copy || !copy[1].reg.isVirtualInt())
                        break;
                    factor = ctx.ssa->reachingDef(copy[1].reg, factor.instRef);
                }
                if (factor.valid() && !factor.isPhi && factor.inst && factor.inst->op != MicroInstrOpcode::LoadRegReg &&
                    ctx.ssa->transitiveInstructionUseCount(factor.valueId, 2) == 1)
                    continue;
                const MicroReg input = copied[1].reg;
                if (!ctx.ssa->sameValueAt(input, initial.instRef, ref) ||
                    !ctx.areCpuFlagsDeadAfter(mask.instRef) ||
                    !ctx.areCpuFlagsDeadAfter(ref))
                    continue;
                ProductBit bit{.reg = input, .index = topShift ? topBit : 0};
                if (!topShift)
                    recoverProductBit(ctx, bit, initial.instRef, ref);
                ctx.ensureVirtualIndices();
                if (ctx.nextVirtualIntRegIndex >= MicroReg::K_MAX_INDEX ||
                    !ctx.claimAll({ref, mask.instRef, initial.instRef, maskCopy.isValid() ? maskCopy : ref, bit.shiftRef.isValid() ? bit.shiftRef : ref, bit.copyRef.isValid() ? bit.copyRef : ref}))
                    continue;

                const MicroReg    temporary = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
                MicroInstrOperand clear[2]  = {};
                clear[0].reg                = temporary;
                clear[1].opBits             = MicroOpBits::B32;
                ctx.emitInsertBefore(ref, MicroInstrOpcode::ClearReg, clear);
                const bool        sign     = bit.index == 7 || bit.index == 15 || bit.index == 31 || bit.index == 63;
                const MicroOpBits testBits = sign ? microOpBitsFromBitWidth(bit.index + 1) : bit.index < 8 ? MicroOpBits::B8
                                                                                         : bit.index < 16  ? MicroOpBits::B16
                                                                                                           : MicroOpBits::B32;
                MicroInstrOperand test[3]  = {};
                test[0].reg                = bit.reg;
                if (sign)
                {
                    test[1].reg    = bit.reg;
                    test[2].opBits = testBits;
                    ctx.emitInsertBefore(ref, MicroInstrOpcode::TestRegReg, test);
                }
                else
                {
                    test[1].opBits   = testBits;
                    test[2].valueU64 = 1ull << bit.index;
                    ctx.emitInsertBefore(ref, MicroInstrOpcode::TestRegImm, test);
                }
                MicroInstrOperand select[4] = {};
                select[0].reg               = temporary;
                select[1]                   = ops[1 - side];
                select[2].cpuCond           = sign ? MicroCond::Sign : MicroCond::NotZero;
                select[3].opBits            = bits;
                ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadCondRegReg, select);
                MicroInstrOperand copy[3] = {};
                copy[0]                   = ops[0];
                copy[1].reg               = temporary;
                copy[2]                   = ops[2];
                ctx.emitRewrite(ref, MicroInstrOpcode::LoadRegReg, copy);
                ctx.emitErase(mask.instRef);
                if (bit.shiftRef.isValid())
                    ctx.emitErase(bit.shiftRef);
                if (maskCopy.isValid())
                    ctx.emitErase(maskCopy);
                return true;
            }
            return false;
        }

        // The unmultiplied input is a product with an implicit factor of one.
        // Rebuild at the final operation only after both input values survive.
        bool tryFactorSingleProduct(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            const MicroOp     outer = ops[3].microOp;
            const MicroOpBits bits  = ops[2].opBits;
            if (!ctx.ssa || (outer != MicroOp::Add && outer != MicroOp::Subtract) || !ops[1].reg.isVirtualInt() ||
                (bits != MicroOpBits::B32 && bits != MicroOpBits::B64))
                return false;
            for (uint32_t side = 0; side < (outer == MicroOp::Add ? 2u : 1u); ++side)
            {
                MicroReg      productReg  = ops[side].reg;
                auto          product     = ctx.ssa->reachingDef(productReg, ref);
                MicroInstrRef productCopy = MicroInstrRef::invalid();
                if (product.valid() && !product.isPhi && product.inst && product.inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    const auto* copy = product.inst->ops(*ctx.operands);
                    if (!copy || !copy[1].reg.isVirtualInt() || getNumBits(copy[2].opBits) < getNumBits(bits) ||
                        ctx.ssa->transitiveInstructionUseCount(product.valueId, 2) != 1)
                        continue;
                    productCopy = product.instRef;
                    productReg  = copy[1].reg;
                    product     = ctx.ssa->reachingDef(productReg, productCopy);
                }
                if (!product.valid() || product.isPhi || !product.inst || product.inst->op != MicroInstrOpcode::OpBinaryRegReg ||
                    ctx.ssa->transitiveInstructionUseCount(product.valueId, 2) != 1)
                    continue;
                const auto* multiply = product.inst->ops(*ctx.operands);
                if (!multiply || multiply[3].microOp != MicroOp::MultiplySigned || multiply[2].opBits != bits || !multiply[1].reg.isVirtualInt())
                    continue;
                const auto initial = ctx.ssa->reachingDef(productReg, product.instRef);
                if (!initial.valid() || initial.isPhi || !initial.inst || initial.inst->op != MicroInstrOpcode::LoadRegReg)
                    continue;
                const auto* copied = initial.inst->ops(*ctx.operands);
                if (!copied || !copied[1].reg.isVirtualInt() || getNumBits(copied[2].opBits) < getNumBits(bits))
                    continue;
                const std::array inputs{copied[1].reg, multiply[1].reg};
                const std::array inputRefs{initial.instRef, product.instRef};
                for (uint32_t common = 0; common < 2; ++common)
                {
                    MicroReg      other     = ops[1 - side].reg;
                    MicroInstrRef otherRef  = ref;
                    MicroInstrRef otherCopy = MicroInstrRef::invalid();
                    if (other != inputs[common])
                    {
                        const auto reaching = ctx.ssa->reachingDef(other, ref);
                        if (!reaching.valid() || reaching.isPhi || !reaching.inst || reaching.inst->op != MicroInstrOpcode::LoadRegReg)
                            continue;
                        const auto* copy = reaching.inst->ops(*ctx.operands);
                        if (!copy || getNumBits(copy[2].opBits) < getNumBits(bits))
                            continue;
                        other     = copy[1].reg;
                        otherRef  = reaching.instRef;
                        otherCopy = reaching.instRef;
                    }
                    if (other != inputs[common])
                        continue;
                    const uint32_t commonValue = ctx.ssa->reachingValueId(other, inputRefs[common]);
                    const MicroReg factor      = inputs[1 - common];
                    const uint32_t factorValue = ctx.ssa->reachingValueId(factor, inputRefs[1 - common]);
                    if (commonValue == MicroSsaState::K_INVALID_VALUE || factorValue == MicroSsaState::K_INVALID_VALUE ||
                        ctx.ssa->reachingValueId(other, otherRef) != commonValue ||
                        ctx.ssa->reachingValueId(other, ref) != commonValue ||
                        ctx.ssa->reachingValueId(factor, ref) != factorValue)
                        continue;
                    if (!ctx.areCpuFlagsDeadAfter(ref) ||
                        !ctx.areCpuFlagsDeadAfter(product.instRef))
                        continue;
                    ctx.ensureVirtualIndices();
                    if (ctx.nextVirtualIntRegIndex >= MicroReg::K_MAX_INDEX ||
                        !ctx.claimAll({ref, product.instRef, initial.instRef, productCopy.isValid() ? productCopy : ref, otherCopy.isValid() ? otherCopy : ref}))
                        continue;
                    const MicroReg    temporary   = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
                    MicroInstrOperand adjusted[4] = {};
                    adjusted[0].reg               = temporary;
                    adjusted[1].reg               = factor;
                    adjusted[2].opBits            = bits;
                    adjusted[3].valueU64          = outer == MicroOp::Add ? 1 : UINT64_MAX;
                    ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadAddrRegMem, adjusted);
                    MicroInstrOperand result[4] = {};
                    result[0].reg               = temporary;
                    result[1].reg               = other;
                    result[2].opBits            = bits;
                    result[3].microOp           = MicroOp::MultiplySigned;
                    ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegReg, result);
                    MicroInstrOperand copy[3] = {};
                    copy[0].reg               = ops[0].reg;
                    copy[1].reg               = temporary;
                    copy[2].opBits            = bits;
                    ctx.emitRewrite(ref, MicroInstrOpcode::LoadRegReg, copy);
                    ctx.emitErase(product.instRef);
                    if (productCopy.isValid())
                        ctx.emitErase(productCopy);
                    return true;
                }
            }
            return false;
        }

        // Factor bitwise operations and low products over addition/subtraction. Keep the two non-common
        // inputs at their original read positions and move only the common
        // input, after proving that its value survives to the final operation.
        bool tryFactorCommonInputs(Context& ctx, MicroInstrRef ref, const MicroInstrOperand* ops)
        {
            const MicroOp outer      = ops[3].microOp;
            const bool    arithmetic = outer == MicroOp::Add || outer == MicroOp::Subtract;
            if (!ctx.ssa || (!arithmetic && outer != MicroOp::Xor && outer != MicroOp::Or && outer != MicroOp::And) || !ops[1].reg.isVirtualInt())
                return false;
            const MicroOp     inner = arithmetic ? MicroOp::MultiplySigned : outer == MicroOp::And ? MicroOp::Or
                                                                                                   : MicroOp::And;
            const MicroOpBits bits  = ops[2].opBits;
            if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                return false;
            if (arithmetic && !ctx.areCpuFlagsDeadAfter(ref))
                return false;

            std::array    regs{ops[0].reg, ops[1].reg};
            std::array    defs{ctx.ssa->reachingDef(regs[0], ref), ctx.ssa->reachingDef(regs[1], ref)};
            MicroInstrRef lhsCopy = MicroInstrRef::invalid();
            if (defs[0].valid() && !defs[0].isPhi && defs[0].inst && defs[0].inst->op == MicroInstrOpcode::LoadRegReg)
            {
                const MicroInstrOperand* copied = defs[0].inst->ops(*ctx.operands);
                if (!copied || copied[2].opBits != bits || !copied[1].reg.isVirtualInt() ||
                    ctx.ssa->transitiveInstructionUseCount(defs[0].valueId, 2) != 1)
                    return false;
                lhsCopy = defs[0].instRef;
                regs[0] = copied[1].reg;
                defs[0] = ctx.ssa->reachingDef(regs[0], lhsCopy);
            }
            if (regs[0] == regs[1])
                return false;
            std::array<MicroSsaState::ReachingDef, 2> initial;
            std::array<const MicroInstrOperand*, 2>   binaryOps;
            std::array<const MicroInstrOperand*, 2>   copyOps;
            for (uint32_t i = 0; i < 2; ++i)
            {
                if (!defs[i].valid() || defs[i].isPhi || !defs[i].inst || defs[i].inst->op != MicroInstrOpcode::OpBinaryRegReg)
                    return false;
                binaryOps[i] = defs[i].inst->ops(*ctx.operands);
                if (!binaryOps[i] || binaryOps[i][2].opBits != bits || binaryOps[i][3].microOp != inner ||
                    ctx.ssa->transitiveInstructionUseCount(defs[i].valueId, 2) != 1)
                    return false;
                initial[i] = ctx.ssa->reachingDef(regs[i], defs[i].instRef);
                if (!initial[i].valid() || initial[i].isPhi || !initial[i].inst || initial[i].inst->op != MicroInstrOpcode::LoadRegReg)
                    return false;
                copyOps[i] = initial[i].inst->ops(*ctx.operands);
                if (!copyOps[i] || copyOps[i][2].opBits != bits || !copyOps[i][1].reg.isVirtualInt() ||
                    binaryOps[i][1].reg == regs[0] || binaryOps[i][1].reg == regs[1] || binaryOps[i][1].reg == ops[0].reg)
                    return false;
                if (!ctx.areCpuFlagsDeadAfter(defs[i].instRef))
                    return false;
            }

            const MicroReg common = copyOps[0][1].reg;
            if (common != copyOps[1][1].reg || common == regs[0] || common == regs[1] || common == ops[0].reg)
                return false;
            const uint32_t commonValue = ctx.ssa->reachingValueId(common, initial[0].instRef);
            if (commonValue == MicroSsaState::K_INVALID_VALUE || ctx.ssa->reachingValueId(common, initial[1].instRef) != commonValue ||
                ctx.ssa->reachingValueId(common, ref) != commonValue)
                return false;

            bool seenSecond = false;
            auto walker     = MicroStorage::Iterator{ctx.storage, defs[0].instRef};
            for (uint32_t step = 0; step < K_MAX_INPLACE_WINDOW && walker.current.isValid() && walker.current != ref; ++step, ++walker)
            {
                const MicroInstr*   current = &*walker;
                const MicroInstrRef cursor  = walker.current;
                if (isBlockBoundary(*current))
                    return false;
                seenSecond |= cursor == defs[1].instRef;
                if (cursor == lhsCopy && !seenSecond)
                    return false;
            }
            if (walker.current != ref || !seenSecond || !ctx.claimAll({ref, defs[0].instRef, defs[1].instRef, initial[0].instRef, initial[1].instRef, lhsCopy.isValid() ? lhsCopy : ref}))
                return false;

            MicroInstrOperand first[3];
            first[0].reg    = regs[0];
            first[1].reg    = binaryOps[0][1].reg;
            first[2].opBits = bits;
            ctx.emitRewrite(defs[0].instRef, MicroInstrOpcode::LoadRegReg, first);

            MicroInstrOperand factored[4];
            factored[0].reg     = regs[0];
            factored[1].reg     = binaryOps[1][1].reg;
            factored[2].opBits  = bits;
            factored[3].microOp = outer;
            ctx.emitRewrite(defs[1].instRef, MicroInstrOpcode::OpBinaryRegReg, factored);
            factored[0].reg     = ops[0].reg;
            factored[1].reg     = common;
            factored[3].microOp = inner;
            ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegReg, factored);
            return true;
        }
    }

    // Collapse the in-place-update copy round-trip that `acc op= x` lowers to once
    // mem2reg has promoted `acc` to a (loop-carried) virtual register:
    //
    //     T = A          (LoadRegReg, T a fresh temp, A the accumulator)
    //     T = T op C     (the anchored in-place op; C may be reg/imm/mem)
    //     A = T          (LoadRegReg, write the result back to A)
    //   ->
    //     A = A op C
    //
    // T only mirrors A across the update, so operating in place on A is identical
    // and removes a two-move recurrence on the loop's critical path. Copy
    // elimination cannot do this: it forwards *uses* of a copy, but the op's
    // destination is a use+def it must skip, and A is a preserved/loop-carried
    // value it must not rewrite. This changes only how A is defined and leaves its
    // observed value unchanged. Operates on virtual registers (unique temps), so
    // there is no physical-register-reuse hazard. Uses transitive-instruction-use
    // counts (not raw use-list sizes) so dead loop-header phis don't hide the
    // single-consumer shape.
    void runBalancedAffineChains(Context& ctx)
    {
        if (!ctx.ssa || !ctx.ssa->isValid())
            return;
        const auto view  = ctx.storage->view();
        const auto begin = view.begin();
        for (auto it = view.end(); it != begin;)
        {
            --it;
            if (it->op != MicroInstrOpcode::OpBinaryRegReg || ctx.isClaimed(it.current))
                continue;
            const auto* ops = it->ops(*ctx.operands);
            if (ops && ops[3].microOp == MicroOp::Add && (ops[2].opBits == MicroOpBits::B32 || ops[2].opBits == MicroOpBits::B64))
                tryBalanceAffineChain(ctx, it.current, ops[2].opBits);
        }
    }

    bool tryFuseInPlaceUpdate(Context& ctx, MicroInstrRef opRef, const MicroInstr& opInst)
    {
        if (ctx.isClaimed(opRef) || !ctx.ssa)
            return false;
        if (!isInPlaceBinaryOp(opInst.op))
            return false;

        const MicroInstrOperand* ops = opInst.ops(*ctx.operands);
        if (!ops)
            return false;

        const MicroReg t = ops[0].reg;
        if (!t.isVirtualInt())
            return false;

        // The op must update t in place: t is read and written and is its only
        // def. A source operand equal to t would dangle once the init copy is
        // erased, so reject those.
        const auto modes = MicroInstr::info(opInst.op).resolvedRegModes(ops);
        if (modes[0] != MicroInstrRegMode::UseDef || modes[1] == MicroInstrRegMode::UseDef)
            return false;
        if ((opInst.op == MicroInstrOpcode::OpBinaryRegReg || opInst.op == MicroInstrOpcode::OpBinaryRegMem) && ops[1].reg == t)
            return false;

        // The value t holds entering the op must come from `t = A`, consumed only
        // by this op.
        const auto reachT = ctx.ssa->reachingDef(t, opRef);
        if (!reachT.valid() || reachT.isPhi)
            return false;
        const MicroInstrRef initRef  = reachT.instRef;
        const MicroInstr*   initInst = ctx.storage->ptr(initRef);
        if (!initInst || initInst->op != MicroInstrOpcode::LoadRegReg)
            return false;
        const MicroInstrOperand* initOps = initInst->ops(*ctx.operands);
        if (!initOps || initOps[0].reg != t)
            return false;
        const MicroReg a = initOps[1].reg;
        if (!a.isVirtualInt() || a == t)
            return false;
        if (singleDirectInstructionUse(*ctx.ssa, reachT.valueId) != opRef)
            return false;

        // The op's result must be consumed only by the writeback `A = t`.
        uint32_t resultValueId = 0;
        if (!ctx.ssa->defValue(t, opRef, resultValueId))
            return false;
        const MicroInstrRef writebackRef = singleDirectInstructionUse(*ctx.ssa, resultValueId);
        if (!writebackRef.isValid())
            return false;
        const MicroInstr* wbInst = ctx.storage->ptr(writebackRef);
        if (!wbInst || wbInst->op != MicroInstrOpcode::LoadRegReg)
            return false;
        const MicroInstrOperand* wbOps = wbInst->ops(*ctx.operands);
        if (!wbOps || wbOps[1].reg != t || wbOps[0].reg != a)
            return false;

        // A must hold the same value at the init, the op (which will now read it),
        // and the writeback: it must not be redefined across the region.
        const uint32_t reachAInit = ctx.ssa->reachingValueId(a, initRef);
        if (reachAInit == MicroSsaState::K_INVALID_VALUE ||
            ctx.ssa->reachingValueId(a, opRef) != reachAInit ||
            ctx.ssa->reachingValueId(a, writebackRef) != reachAInit)
            return false;

        // Confine init/op/writeback to one basic block and confirm A is not read
        // between the op and the writeback â€” the rewrite defines A at the op's
        // position, earlier than the original writeback, so an intervening reader
        // of A would otherwise observe the new value instead of the old one.
        const auto             endIt = ctx.storage->view().end();
        MicroStorage::Iterator it{ctx.storage, initRef};

        bool seenOp    = false;
        bool reachedWb = false;
        for (uint32_t step = 0; step < K_MAX_INPLACE_WINDOW && it != endIt; ++step, ++it)
        {
            const MicroInstrRef cur = it.current;
            if (cur == writebackRef)
            {
                reachedWb = true;
                break;
            }
            const MicroInstr& w = *it;
            if (cur != initRef && cur != opRef && isBlockBoundary(w))
                return false;
            if (seenOp && cur != opRef)
            {
                const MicroInstrUseDef* useDef = ctx.ssa->instrUseDef(cur);
                if (!useDef || microRegSpanContains(useDef->uses, a))
                    return false;
            }
            if (cur == opRef)
                seenOp = true;
        }
        if (!reachedWb || !seenOp)
            return false;

        if (!ctx.claimAll({initRef, opRef, writebackRef}))
            return false;

        MicroInstrOperand newOps[Action::K_MAX_OPS] = {};
        const uint8_t     numOps                    = opInst.numOperands;
        if (numOps > Action::K_MAX_OPS)
            return false;
        for (uint8_t i = 0; i < numOps; ++i)
            newOps[i] = ops[i];
        newOps[0].reg = a;

        ctx.emitRewrite(opRef, opInst.op, std::span<const MicroInstrOperand>(newOps, numOps));
        ctx.emitErase(initRef);
        ctx.emitErase(writebackRef);
        return true;
    }

    bool tryBypassShiftCountMask(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        return tryBypassShiftCountMaskImpl(ctx, ref, inst);
    }

    // The usual branchless absolute-value expansion uses a sign mask:
    //
    //     result = value                     result = value
    //     mask = value                       neg result
    //     sar mask, bits - 1          ->     cmovs result, value
    //     xor result, mask
    //     sub result, mask
    //
    // Negation sets SF from the candidate magnitude. It is set exactly when
    // the original nonnegative value must be restored, including the minimum
    // signed value where both representations are the same bit pattern.
    bool tryFoldAbsoluteValueSignMask(Context& ctx, MicroInstrRef subRef, const MicroInstr& subInst)
    {
        if (ctx.isClaimed(subRef) || !ctx.ssa || subInst.op != MicroInstrOpcode::OpBinaryRegReg)
            return false;
        const MicroInstrOperand* subOps = subInst.ops(*ctx.operands);
        if (!subOps || subOps[3].microOp != MicroOp::Subtract ||
            (subOps[2].opBits != MicroOpBits::B32 && subOps[2].opBits != MicroOpBits::B64) ||
            !subOps[0].reg.isVirtualInt() || !subOps[1].reg.isVirtualInt() || subOps[0].reg == subOps[1].reg)
            return false;
        const MicroOpBits bits   = subOps[2].opBits;
        const MicroReg    result = subOps[0].reg;
        const MicroReg    mask   = subOps[1].reg;

        auto walker = MicroStorage::Iterator{ctx.storage, subRef};
        --walker;
        const MicroInstrRef      xorRef  = walker.current;
        const MicroInstr*        xorInst = xorRef.isValid() ? &*walker : nullptr;
        const MicroInstrOperand* xorOps  = xorInst && xorInst->op == MicroInstrOpcode::OpBinaryRegReg ? xorInst->ops(*ctx.operands) : nullptr;
        if (!xorOps || xorOps[0].reg != result || xorOps[1].reg != mask || xorOps[2].opBits != bits || xorOps[3].microOp != MicroOp::Xor)
            return false;

        --walker;
        const MicroInstrRef      shiftRef = walker.current;
        const MicroInstr*        shift    = shiftRef.isValid() ? &*walker : nullptr;
        const MicroInstrOperand* shiftOps = shift && shift->op == MicroInstrOpcode::OpBinaryRegImm ? shift->ops(*ctx.operands) : nullptr;
        if (!shiftOps || shiftOps[0].reg != mask || shiftOps[1].opBits != bits || shiftOps[2].microOp != MicroOp::ShiftArithmeticRight ||
            shiftOps[3].hasWideImmediateValue() || shiftOps[3].valueU64 != getNumBits(bits) - 1)
            return false;

        --walker;
        const MicroInstrRef      maskCopyRef = walker.current;
        const MicroInstr*        maskCopy    = maskCopyRef.isValid() ? &*walker : nullptr;
        const MicroInstrOperand* maskCopyOps = maskCopy && maskCopy->op == MicroInstrOpcode::LoadRegReg ? maskCopy->ops(*ctx.operands) : nullptr;
        --walker;
        const MicroInstrRef      resultCopyRef = walker.current;
        const MicroInstr*        resultCopy    = resultCopyRef.isValid() ? &*walker : nullptr;
        const MicroInstrOperand* resultCopyOps = resultCopy && resultCopy->op == MicroInstrOpcode::LoadRegReg ? resultCopy->ops(*ctx.operands) : nullptr;
        if (!maskCopyOps || !resultCopyOps || maskCopyOps[0].reg != mask || resultCopyOps[0].reg != result ||
            maskCopyOps[1].reg != resultCopyOps[1].reg || !maskCopyOps[1].reg.isVirtualInt() ||
            getNumBits(maskCopyOps[2].opBits) < getNumBits(bits) || getNumBits(resultCopyOps[2].opBits) < getNumBits(bits))
            return false;

        if (!ctx.ssa->sameValueAt(resultCopyOps[1].reg, resultCopyRef, maskCopyRef))
            return false;
        const MicroSsaState::ReachingDef maskAtXor = ctx.ssa->reachingDef(mask, xorRef);
        if (!maskAtXor.valid() || maskAtXor.valueId != ctx.ssa->reachingValueId(mask, subRef) ||
            maskAtXor.instRef != shiftRef || ctx.ssa->transitiveInstructionUseCount(maskAtXor.valueId, 3) != 2 ||
            !ctx.areCpuFlagsDeadAfter(subRef) ||
            !ctx.claimAll({resultCopyRef, maskCopyRef, shiftRef, xorRef, subRef}))
            return false;

        MicroInstrOperand negate[3];
        negate[0].reg     = result;
        negate[1].opBits  = bits;
        negate[2].microOp = MicroOp::Negate;

        MicroInstrOperand select[4];
        select[0].reg     = result;
        select[1].reg     = resultCopyOps[1].reg;
        select[2].cpuCond = MicroCond::Sign;
        select[3].opBits  = bits;

        ctx.emitErase(maskCopyRef);
        ctx.emitErase(shiftRef);
        ctx.emitRewrite(xorRef, MicroInstrOpcode::OpUnaryReg, negate);
        ctx.emitRewrite(subRef, MicroInstrOpcode::LoadCondRegReg, select);
        return true;
    }

    bool tryOpBinaryRegReg(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref))
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || !ops[0].reg.isVirtualInt())
            return false;
        if (tryFoldPowerOfTwoBoolean(ctx, ref, ops))
            return true;
        if (tryDoubleInput(ctx, ref, ops))
            return true;
        if (ops[0].reg != ops[1].reg)
            return tryFoldNegatedRhs(ctx, ref, ops) || tryFoldNegatedLhs(ctx, ref, ops) || tryFoldVariableRotate(ctx, ref, ops) || tryFoldRotate(ctx, ref, ops) || tryFactorCommonShifts(ctx, ref, ops) || tryParallelizeScaledAdd(ctx, ref, ops) || tryFactorScaledInputs(ctx, ref, ops) || tryCombineBitMasks(ctx, ref, ops) || tryCancelBitwiseComplements(ctx, ref, ops) || tryMoveXorComplement(ctx, ref, ops) || tryFoldBitwiseSelect(ctx, ref, ops) || tryFoldBitwiseDifference(ctx, ref, ops) || tryFoldAddressDifference(ctx, ref, ops) || tryFoldRepeatedBitwiseComplement(ctx, ref, ops) || tryFoldRepeatedInput(ctx, ref, ops) || tryReduceAddedScaledDifference(ctx, ref, ops) || trySelectLowBitProduct(ctx, ref, ops) || tryFactorSingleProduct(ctx, ref, ops) || tryFactorCommonInputs(ctx, ref, ops);

        const MicroReg    dst    = ops[0].reg;
        const MicroOpBits opBits = ops[2].opBits;
        const MicroOp     op     = ops[3].microOp;

        switch (op)
        {
            case MicroOp::And:
            case MicroOp::Or:
                // v op v == v. Rewriting to a self-copy buys nothing pre-RA,
                // so only drop when the result is unused afterward.
                if (ctx.ssa && !ctx.ssa->isRegUsedAfter(dst, ref))
                {
                    if (!ctx.claimAll({ref}))
                        return false;
                    ctx.emitErase(ref);
                    return true;
                }
                return false;

            case MicroOp::Subtract:
            case MicroOp::Xor:
                return ctx.emitClearReg(ref, dst, opBits);

            default:
                return false;
        }
    }

    // A shift of a value that is still needed afterwards:
    //
    //     copy d, s; d <<= c      ->      d = s << c
    //
    // The machine has a shift that names its source, its count and its result
    // separately, and takes the count from any register. Written the other
    // way it costs the copy above, and a move of the count into the one
    // register the legacy form reads it from. It writes no flags, so it only
    // stands where nothing reads them after the shift.
    bool tryThreeOperandShift(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (!ctx.ssa || ctx.isClaimed(ref) || ctx.isRelocated(ref))
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops)
            return false;

        // ops: [0] dst (read and written), [1] count, [2] opBits, [3] microOp
        const MicroOp op = ops[3].microOp;
        if (op != MicroOp::ShiftLeft && op != MicroOp::ShiftRight && op != MicroOp::ShiftArithmeticRight && op != MicroOp::ShiftArithmeticLeft)
            return false;
        if (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64)
            return false;

        const MicroReg dst   = ops[0].reg;
        const MicroReg count = ops[1].reg;
        if (!dst.isVirtualInt() || !count.isVirtualInt() || dst == count)
            return false;

        // The copy that put the value where the shift could destroy it.
        const auto reaching = ctx.ssa->reachingDef(dst, ref);
        if (!reaching.valid() || reaching.isPhi || !reaching.inst)
            return false;
        if (reaching.inst->op != MicroInstrOpcode::LoadRegReg)
            return false;

        const MicroInstrOperand* copyOps = reaching.inst->ops(*ctx.operands);
        if (!copyOps || copyOps[0].reg != dst || copyOps[2].opBits != ops[2].opBits)
            return false;

        const MicroReg src = copyOps[1].reg;
        if (!src.isVirtualInt() || src == count || src == dst)
            return false;
        if (ctx.ssa->transitiveInstructionUseCount(reaching.valueId, 2) != 1)
            return false;

        // The legacy shift writes the flags and this form does not.
        if (!ctx.areCpuFlagsDeadAfter(ref))
            return false;

        if (!ctx.claimAll({ref, reaching.instRef}))
            return false;

        MicroInstrOperand newOps[5] = {};
        newOps[0].reg               = dst;
        newOps[1].reg               = src;
        newOps[2].reg               = count;
        newOps[3].opBits            = ops[2].opBits;
        newOps[4].microOp           = op;
        ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegRegReg, std::span<const MicroInstrOperand>(newOps, 5), true);
        ctx.emitErase(reaching.instRef);
        return true;
    }
    namespace
    {
        using MicroOptimizationLimits::InstructionCombineRegReg::K_MAX_BSWAP_DEPTH;
        constexpr int8_t K_BIT_ZERO = -1;

        // Where each bit of a value comes from: a bit of one leaf value, or
        // zero. LLVM's recognizeBSwapOrBitReverseIdiom tracks the same thing.
        struct BitSources
        {
            uint32_t leafValue = 0;
            MicroReg leafReg   = MicroReg::invalid();
            bool     hasLeaf   = false;
            // Every successful trace fills all positions before a caller reads them.
            int8_t bits[64];
        };

        bool mergeLeaf(BitSources& into, const BitSources& from)
        {
            if (!from.hasLeaf)
                return true;
            if (into.hasLeaf && into.leafValue != from.leafValue)
                return false;
            into.hasLeaf   = true;
            into.leafValue = from.leafValue;
            into.leafReg   = from.leafReg;
            return true;
        }

        bool traceBitSources(const Context& ctx, const MicroReg reg, const MicroInstrRef atRef, const uint32_t depth, BitSources& out)
        {
            const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(reg, atRef);
            if (!def.valid())
                return false;

            const auto leaf = [&] {
                out.hasLeaf   = true;
                out.leafValue = def.valueId;
                out.leafReg   = reg;
                for (int8_t i = 0; i < 64; ++i)
                    out.bits[i] = i;
                return true;
            };
            if (def.isPhi || !def.inst || depth >= K_MAX_BSWAP_DEPTH)
                return leaf();

            const MicroInstrOperand* ops = def.inst->ops(*ctx.operands);
            if (!ops || ops[0].reg != reg)
                return leaf();

            switch (def.inst->op)
            {
                case MicroInstrOpcode::LoadRegReg:
                {
                    if (!ops[1].reg.isVirtualInt() || (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64))
                        return leaf();
                    if (!traceBitSources(ctx, ops[1].reg, def.instRef, depth + 1, out))
                        return false;
                    if (ops[2].opBits == MicroOpBits::B32)
                    {
                        for (uint32_t i = 32; i < 64; ++i)
                            out.bits[i] = K_BIT_ZERO;
                    }
                    return true;
                }

                case MicroInstrOpcode::OpBinaryRegImm:
                {
                    const MicroOpBits bits = ops[1].opBits;
                    const MicroOp     op   = ops[2].microOp;
                    if ((bits != MicroOpBits::B32 && bits != MicroOpBits::B64) || ops[3].hasWideImmediateValue() ||
                        (op != MicroOp::ShiftRight && op != MicroOp::ShiftLeft && op != MicroOp::And))
                        return leaf();
                    const uint32_t width = getNumBits(bits);
                    const uint64_t imm   = ops[3].valueU64;
                    if (op != MicroOp::And && imm >= width)
                        return leaf();

                    BitSources input;
                    if (!traceBitSources(ctx, reg, def.instRef, depth + 1, input))
                        return false;
                    out.leafValue = input.leafValue;
                    out.leafReg   = input.leafReg;
                    out.hasLeaf   = input.hasLeaf;
                    for (uint32_t i = 0; i < 64; ++i)
                    {
                        int8_t source = K_BIT_ZERO;
                        if (i < width)
                        {
                            if (op == MicroOp::ShiftRight)
                                source = i + imm < width ? input.bits[i + imm] : K_BIT_ZERO;
                            else if (op == MicroOp::ShiftLeft)
                                source = i >= imm ? input.bits[i - imm] : K_BIT_ZERO;
                            else
                                source = (imm >> i) & 1 ? input.bits[i] : K_BIT_ZERO;
                        }
                        out.bits[i] = source;
                    }
                    return true;
                }

                case MicroInstrOpcode::OpBinaryRegReg:
                {
                    const MicroOpBits bits = ops[2].opBits;
                    if (ops[3].microOp != MicroOp::Or || (bits != MicroOpBits::B32 && bits != MicroOpBits::B64) || !ops[1].reg.isVirtualInt())
                        return leaf();
                    BitSources left;
                    BitSources right;
                    if (!traceBitSources(ctx, reg, def.instRef, depth + 1, left) ||
                        !traceBitSources(ctx, ops[1].reg, def.instRef, depth + 1, right))
                        return false;
                    const uint32_t width = getNumBits(bits);
                    out.leafValue        = 0;
                    out.leafReg          = MicroReg::invalid();
                    out.hasLeaf          = false;
                    for (uint32_t i = 0; i < 64; ++i)
                    {
                        if (i >= width)
                        {
                            out.bits[i] = K_BIT_ZERO;
                            continue;
                        }
                        if (left.bits[i] != K_BIT_ZERO && right.bits[i] != K_BIT_ZERO)
                            return false;
                        out.bits[i] = left.bits[i] != K_BIT_ZERO ? left.bits[i] : right.bits[i];
                    }
                    // Only the sides that contribute a bit name the leaf.
                    bool leftUsed  = false;
                    bool rightUsed = false;
                    for (uint32_t i = 0; i < width; ++i)
                    {
                        leftUsed |= left.bits[i] != K_BIT_ZERO;
                        rightUsed |= right.bits[i] != K_BIT_ZERO;
                    }
                    return (!leftUsed || mergeLeaf(out, left)) && (!rightUsed || mergeLeaf(out, right));
                }

                default:
                    return leaf();
            }
        }
    }

    // The bytes of a value reassembled in reverse order by shifts, masks and
    // ors are its byte swap, as LLVM's bswap idiom recognizer finds:
    //
    //     (x >> 24) | ((x >> 8) & 0xFF00) | ((x << 8) & 0xFF0000) | (x << 24)
    //   ->
    //     t = x; bswap t
    //
    // Every bit of the result must come from the one source the byte swap
    // puts there, and that source must still hold its value at the root.
    bool tryRecognizeByteSwap(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;
        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || ops[3].microOp != MicroOp::Or || (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64))
            return false;
        const MicroReg dst = ops[0].reg;
        if (!dst.isVirtualInt() || !ops[1].reg.isVirtualInt())
            return false;

        BitSources left;
        BitSources right;
        if (!traceBitSources(ctx, dst, ref, 1, left) || !traceBitSources(ctx, ops[1].reg, ref, 1, right))
            return false;
        if (!left.hasLeaf || !right.hasLeaf || left.leafValue != right.leafValue)
            return false;

        const uint32_t width = getNumBits(ops[2].opBits);
        const uint32_t bytes = width / 8;
        for (uint32_t i = 0; i < width; ++i)
        {
            if (left.bits[i] != K_BIT_ZERO && right.bits[i] != K_BIT_ZERO)
                return false;
            const int8_t   source   = left.bits[i] != K_BIT_ZERO ? left.bits[i] : right.bits[i];
            const uint32_t expected = (bytes - 1 - i / 8) * 8 + i % 8;
            if (source != static_cast<int8_t>(expected))
                return false;
        }

        const uint32_t leafAtRoot = ctx.ssa->reachingValueId(left.leafReg, ref);
        if (leafAtRoot == MicroSsaState::K_INVALID_VALUE || leafAtRoot != left.leafValue || left.leafReg == dst)
            return false;
        if (!ctx.areCpuFlagsDeadAfter(ref))
            return false;
        if (!ctx.claimAll({ref}))
            return false;

        MicroInstrOperand copy[3];
        copy[0].reg    = dst;
        copy[1].reg    = left.leafReg;
        copy[2].opBits = ops[2].opBits;
        ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadRegReg, copy);

        MicroInstrOperand swap[3];
        swap[0].reg     = dst;
        swap[1].opBits  = ops[2].opBits;
        swap[2].microOp = MicroOp::ByteSwap;
        ctx.emitRewrite(ref, MicroInstrOpcode::OpUnaryReg, swap);
        return true;
    }

    namespace
    {
        struct PackedByteLoad
        {
            MicroInstrRef ref        = MicroInstrRef::invalid();
            MicroReg      base       = MicroReg::invalid();
            MicroReg      index      = MicroReg::invalid();
            uint32_t      baseValue  = 0;
            uint32_t      indexValue = 0;
            uint64_t      scale      = 0;
            uint64_t      offset     = 0;
        };

        // Strip address copies and constant additions, retaining a register
        // whose SSA value can still address the fused load at the OR.
        bool normalizeByteIndex(const Context& ctx, MicroReg reg, MicroInstrRef at, MicroInstrRef root, uint64_t& offset, MicroReg& outReg, uint32_t& outValue)
        {
            for (uint32_t depth = 0; depth < MicroOptimizationLimits::InstructionCombineRegReg::K_MAX_BYTE_INDEX_DEPTH; ++depth)
            {
                const auto def = ctx.ssa->reachingDef(reg, at);
                if (!def.valid() || (def.inst && (ctx.isClaimed(def.instRef) || ctx.isRelocated(def.instRef))))
                    return false;
                const auto* ops = def.inst ? def.inst->ops(*ctx.operands) : nullptr;
                if (!def.isPhi && ops && ops[0].reg == reg &&
                    def.inst->op == MicroInstrOpcode::LoadRegReg && ops[2].opBits == MicroOpBits::B64 &&
                    ops[1].reg.isVirtualInt())
                {
                    reg = ops[1].reg;
                    at  = def.instRef;
                }
                else if (!def.isPhi && ops && ops[0].reg == reg &&
                         def.inst->op == MicroInstrOpcode::LoadAddrRegMem && ops[2].opBits == MicroOpBits::B64)
                {
                    offset += ops[3].valueU64;
                    reg = ops[1].reg;
                    at  = def.instRef;
                }
                else if (!def.isPhi && ops && ops[0].reg == reg &&
                         def.inst->op == MicroInstrOpcode::OpBinaryRegImm && ops[1].opBits == MicroOpBits::B64 &&
                         ops[2].microOp == MicroOp::Add && !ops[3].hasWideImmediateValue())
                {
                    offset += ops[3].valueU64;
                    at = def.instRef;
                }
                else
                {
                    if (ctx.ssa->reachingValueId(reg, root) != def.valueId)
                        return false;
                    outReg   = reg;
                    outValue = def.valueId;
                    return true;
                }
            }
            return false;
        }

        bool tracePackedByte(const Context& ctx, MicroReg reg, MicroInstrRef at, uint32_t shift, uint32_t depth, std::array<PackedByteLoad, 4>& loads, uint32_t& found)
        {
            if (depth >= MicroOptimizationLimits::InstructionCombineRegReg::K_MAX_PACKED_BYTE_DEPTH || shift > 24)
                return false;
            const auto def = ctx.ssa->reachingDef(reg, at);
            if (!def.valid() || def.isPhi || !def.inst || ctx.isClaimed(def.instRef) || ctx.isRelocated(def.instRef))
                return false;
            const auto* ops = def.inst->ops(*ctx.operands);
            if (!ops || ops[0].reg != reg)
                return false;

            if (def.inst->op == MicroInstrOpcode::LoadRegReg)
                return (ops[2].opBits == MicroOpBits::B32 || ops[2].opBits == MicroOpBits::B64) &&
                       tracePackedByte(ctx, ops[1].reg, def.instRef, shift, depth + 1, loads, found);
            if (def.inst->op == MicroInstrOpcode::OpBinaryRegImm)
            {
                if ((ops[1].opBits != MicroOpBits::B32 && ops[1].opBits != MicroOpBits::B64) ||
                    ops[2].microOp != MicroOp::ShiftLeft || ops[3].hasWideImmediateValue() ||
                    ops[3].valueU64 > 24 - shift)
                    return false;
                return tracePackedByte(ctx, reg, def.instRef, shift + static_cast<uint32_t>(ops[3].valueU64), depth + 1, loads, found);
            }
            if (def.inst->op == MicroInstrOpcode::OpBinaryRegReg)
            {
                if ((ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64) ||
                    ops[3].microOp != MicroOp::Or || !ops[1].reg.isVirtualInt())
                    return false;
                return tracePackedByte(ctx, reg, def.instRef, shift, depth + 1, loads, found) &&
                       tracePackedByte(ctx, ops[1].reg, def.instRef, shift, depth + 1, loads, found);
            }
            if (def.inst->op != MicroInstrOpcode::LoadZeroExtAmcRegMem || shift % 8 ||
                (ops[3].opBits != MicroOpBits::B32 && ops[3].opBits != MicroOpBits::B64) ||
                ops[4].opBits != MicroOpBits::B8 || !ops[1].reg.isVirtualInt() || !ops[2].reg.isVirtualInt())
                return false;

            const uint32_t lane = shift / 8;
            if ((found & (1u << lane)) || ops[5].valueU64 != 1)
                return false;
            const uint32_t baseValue = ctx.ssa->reachingValueId(ops[1].reg, def.instRef);
            if (baseValue == MicroSsaState::K_INVALID_VALUE || baseValue != ctx.ssa->reachingValueId(ops[1].reg, at))
                return false;
            auto& load     = loads[lane];
            load.ref       = def.instRef;
            load.base      = ops[1].reg;
            load.baseValue = baseValue;
            load.scale     = ops[5].valueU64;
            load.offset    = ops[6].valueU64;
            // The caller makes the final availability check at its root.
            load.index = ops[2].reg;
            found |= 1u << lane;
            return true;
        }
    }

    // Four independent byte loads assembled in network order can be read as
    // one unaligned dword and swapped. Every byte must have the same address
    // origin, with consecutive displacements and no intervening memory write.
    bool tryPackAdjacentByteLoads(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;
        const auto* ops = inst.ops(*ctx.operands);
        if (!ops || ops[3].microOp != MicroOp::Or ||
            (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64) ||
            !ops[0].reg.isVirtualInt() || !ops[1].reg.isVirtualInt())
            return false;

        std::array<PackedByteLoad, 4> loads;
        uint32_t                      found = 0;
        if (!tracePackedByte(ctx, ops[0].reg, ref, 0, 0, loads, found) ||
            !tracePackedByte(ctx, ops[1].reg, ref, 0, 0, loads, found) || found != 0xF)
            return false;

        for (auto& load : loads)
        {
            const uint32_t baseAtRoot = ctx.ssa->reachingValueId(load.base, ref);
            if (baseAtRoot == MicroSsaState::K_INVALID_VALUE || baseAtRoot != load.baseValue ||
                !normalizeByteIndex(ctx, load.index, load.ref, ref, load.offset, load.index, load.indexValue))
                return false;
        }
        const auto& first = loads[3]; // The most significant result byte has the lowest address.
        if (!X64Immediate::canEncodeSigned32(first.offset))
            return false;
        for (uint32_t i = 0; i < 4; ++i)
        {
            const auto& load = loads[3 - i];
            if (load.baseValue != first.baseValue || load.indexValue != first.indexValue ||
                load.scale != first.scale || load.offset != first.offset + i)
                return false;
        }
        // Four references must occur on one straight line. Moving the read to
        // the root then preserves every byte observed by the original loads.
        uint32_t seen   = 0;
        auto     scanIt = MicroStorage::Iterator{ctx.storage, ref};
        --scanIt;
        for (uint32_t step = 0; scanIt.current.isValid() && step < MicroOptimizationLimits::InstructionCombineRegReg::K_MAX_PACKED_BYTE_SCAN && seen != 0xF; ++step, --scanIt)
        {
            const auto*         between = &*scanIt;
            const MicroInstrRef scan    = scanIt.current;
            if (ctx.isClaimed(scan) || isControlOrCall(*between) || writesMemory(*between) ||
                between->op == MicroInstrOpcode::LoadVolatileRegMem)
                return false;
            for (uint32_t i = 0; i < 4; ++i)
                if (scan == loads[i].ref)
                    seen |= 1u << i;
        }
        if (seen != 0xF || !ctx.areCpuFlagsDeadAfter(ref) ||
            !ctx.claimAll({ref}))
            return false;

        MicroInstrOperand wideLoad[7] = {};
        wideLoad[0].reg               = ops[0].reg;
        wideLoad[1].reg               = first.base;
        wideLoad[2].reg               = first.index;
        wideLoad[3].opBits            = MicroOpBits::B32;
        wideLoad[4].opBits            = MicroOpBits::B64;
        wideLoad[5].valueU64          = first.scale;
        wideLoad[6].valueU64          = first.offset;
        ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadAmcRegMem, wideLoad);
        MicroInstrOperand swap[3] = {};
        swap[0].reg               = ops[0].reg;
        swap[1].opBits            = MicroOpBits::B32;
        swap[2].microOp           = MicroOp::ByteSwap;
        ctx.emitRewrite(ref, MicroInstrOpcode::OpUnaryReg, swap);
        return true;
    }

    // A square lowers to a copy of x and a product with x, which keeps x
    // alive across the product and stops copy elimination from merging the
    // two registers. When nothing else reads x, the product can run on x
    // itself and the copy take its result:
    //
    //     T = x ; T *= x        ->        x *= x ; T = x
    //
    // Copy elimination then merges T into x, as LLVM squares in place with
    // `imul r8d, r8d`. Reading the copy instead (`T *= T`) would not do: copy
    // elimination forwards that read back to x.
    bool tryReadCopyInSelfOperation(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops)
            return false;
        const MicroReg    dst  = ops[0].reg;
        const MicroReg    src  = ops[1].reg;
        const MicroOpBits bits = ops[2].opBits;
        const MicroOp     op   = ops[3].microOp;
        if (!dst.isVirtualInt() || !src.isVirtualInt() || dst == src || (bits != MicroOpBits::B32 && bits != MicroOpBits::B64))
            return false;
        if (op != MicroOp::MultiplySigned && op != MicroOp::MultiplyUnsigned && op != MicroOp::Add)
            return false;

        // T holds x, for the product alone.
        const MicroSsaState::ReachingDef dstDef = ctx.ssa->reachingDef(dst, ref);
        if (!dstDef.valid() || dstDef.isPhi || !dstDef.inst || dstDef.inst->op != MicroInstrOpcode::LoadRegReg)
            return false;
        const MicroInstrOperand* copyOps = dstDef.inst->ops(*ctx.operands);
        if (!copyOps || copyOps[0].reg != dst || copyOps[1].reg != src || getNumBits(copyOps[2].opBits) < getNumBits(bits))
            return false;
        const MicroSsaState::ValueInfo* copyValue = ctx.ssa->valueInfo(dstDef.valueId);
        if (!copyValue || copyValue->uses.size() != 1 || copyValue->uses[0].isPhi() ||
            copyValue->uses[0].instRef != ref)
            return false;

        // x keeps its value from the copy to the product, which are its only
        // readers: the product may overwrite it.
        const uint32_t srcAtCopy = ctx.ssa->reachingValueId(src, dstDef.instRef);
        if (srcAtCopy == MicroSsaState::K_INVALID_VALUE || srcAtCopy != ctx.ssa->reachingValueId(src, ref))
            return false;
        const MicroSsaState::ValueInfo* srcValue = ctx.ssa->valueInfo(srcAtCopy);
        if (!srcValue)
            return false;
        bool readByCopy = false;
        bool readByOp   = false;
        for (const MicroSsaState::UseSite& use : srcValue->uses)
        {
            if (use.isPhi())
                return false;
            if (use.instRef == dstDef.instRef)
                readByCopy = true;
            else if (use.instRef == ref)
                readByOp = true;
            else
                return false;
        }
        if (!readByCopy || !readByOp)
            return false;

        if (!ctx.claimAll({dstDef.instRef, ref}))
            return false;

        MicroInstrOperand selfOps[4];
        selfOps[0].reg     = src;
        selfOps[1].reg     = src;
        selfOps[2].opBits  = bits;
        selfOps[3].microOp = op;
        MicroInstrOperand resultOps[3];
        resultOps[0].reg    = dst;
        resultOps[1].reg    = src;
        resultOps[2].opBits = MicroOpBits::B64;
        ctx.emitErase(dstDef.instRef);
        ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegReg, selfOps);
        ctx.emitRewrite(ref, MicroInstrOpcode::LoadRegReg, resultOps);
        return true;
    }
}

SWC_END_NAMESPACE();
