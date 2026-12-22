#include "pch.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/Passes/Pass.InstructionCombine.Internal.h"

// Zero-extensions of values that are already zero-extended.
//
// A 32-bit integer write clears the upper half of its 64-bit register
// (MicroInstr.h states the contract). The lowering widens every `u32` it adds
// in 64 bits with an explicit `zero_extend b64 <- b32`, so a word loaded from
// memory and promoted for a 64-bit addition costs a load and a `mov r32, r32`
// that changes nothing, and masking the sum back with `& 0xFFFFFFFF` costs
// another where a 32-bit addition would have produced the masked value
// directly. ChaCha20's key-stream loop spent six of its twenty-five
// instructions that way.
//
// Two rules, both anchored on the extend:
//
//     zero_extend d, s, b64 <- b32          s defined by a 32-bit write
//   ->
//     d = s (b64)
//
//     op s, x, b64 ; zero_extend d, s, b64 <- b32
//   ->
//     op s, x, b32 ; d = s (b64)
//
// The second needs the operation's result read by the extend alone, and its
// low 32 bits to depend only on the low 32 bits of its inputs.

SWC_BEGIN_NAMESPACE();

namespace InstructionCombine
{
    namespace
    {
        using MicroOptimizationLimits::InstructionCombineZeroExtend::K_MAX_PHI_DEPTH;

        // Binary operations whose low 32 result bits are a function of their
        // operands' low 32 bits, so a 32-bit mask over the 64-bit result is
        // the 32-bit operation itself. Shifts are out: a 64-bit count reaches
        // bit 63 where a 32-bit one is masked to five bits.
        bool lowBitsDependOnLowBits(const MicroOp op)
        {
            switch (op)
            {
                case MicroOp::Add:
                case MicroOp::Subtract:
                case MicroOp::And:
                case MicroOp::Or:
                case MicroOp::Xor:
                case MicroOp::MultiplySigned:
                    return true;
                default:
                    return false;
            }
        }

        // Integer operations whose 32-bit form writes its whole destination.
        // The bit scans do not: they leave the destination untouched on a
        // zero source.
        bool writesWholeRegisterAt32(const MicroOp op)
        {
            switch (op)
            {
                case MicroOp::Add:
                case MicroOp::Subtract:
                case MicroOp::And:
                case MicroOp::Or:
                case MicroOp::Xor:
                case MicroOp::MultiplySigned:
                case MicroOp::MultiplyUnsigned:
                case MicroOp::DivideSigned:
                case MicroOp::DivideUnsigned:
                case MicroOp::ModuloSigned:
                case MicroOp::ModuloUnsigned:
                case MicroOp::ShiftLeft:
                case MicroOp::ShiftArithmeticLeft:
                case MicroOp::ShiftRight:
                case MicroOp::ShiftArithmeticRight:
                case MicroOp::RotateLeft:
                case MicroOp::RotateRight:
                case MicroOp::Negate:
                case MicroOp::BitwiseNot:
                case MicroOp::ByteSwap:
                case MicroOp::PopCount:
                case MicroOp::LeadingZeroCount:
                case MicroOp::TrailingZeroCount:
                    return true;
                default:
                    return false;
            }
        }

        bool extendLeavesUpperHalfZero(const MicroOpBits dstBits, const MicroOpBits srcBits)
        {
            if (dstBits == MicroOpBits::B32)
                return true;
            return dstBits == MicroOpBits::B64 && getNumBits(srcBits) <= 32;
        }

        // Whether the instruction defines `reg` with its upper 32 bits zero: a
        // 32-bit integer write, or a widening whose source is at most 32 bits.
        bool definesZeroExtended32(const MicroInstr& inst, const MicroInstrOperand* ops, const MicroReg reg)
        {
            if (!ops || ops[0].reg != reg)
                return false;

            switch (inst.op)
            {
                case MicroInstrOpcode::ClearReg:
                    return getNumBits(ops[1].opBits) >= 32;
                case MicroInstrOpcode::LoadRegImm:
                    return ops[1].opBits == MicroOpBits::B32 ||
                           (ops[1].opBits == MicroOpBits::B64 && !ops[2].hasWideImmediateValue() && ops[2].valueU64 <= UINT32_MAX);
                case MicroInstrOpcode::LoadRegReg:
                case MicroInstrOpcode::LoadRegMem:
                    return ops[2].opBits == MicroOpBits::B32;
                case MicroInstrOpcode::LoadCondRegReg:
                case MicroInstrOpcode::LoadAmcRegMem:
                case MicroInstrOpcode::LoadAddrAmcRegMem:
                    return ops[3].opBits == MicroOpBits::B32;
                // A 32-bit `lea` writes the whole register, like any 32-bit result.
                case MicroInstrOpcode::LoadAddrRegMem:
                    return ops[2].opBits == MicroOpBits::B32;
                case MicroInstrOpcode::LoadZeroExtRegReg:
                case MicroInstrOpcode::LoadZeroExtRegMem:
                    return extendLeavesUpperHalfZero(ops[2].opBits, ops[3].opBits);
                case MicroInstrOpcode::LoadZeroExtAmcRegMem:
                    return extendLeavesUpperHalfZero(ops[3].opBits, ops[4].opBits);
                case MicroInstrOpcode::LoadSignedExtRegReg:
                case MicroInstrOpcode::LoadSignedExtRegMem:
                    return ops[2].opBits == MicroOpBits::B32;
                case MicroInstrOpcode::OpBinaryRegReg:
                case MicroInstrOpcode::OpBinaryRegMem:
                    return ops[2].opBits == MicroOpBits::B32 && writesWholeRegisterAt32(ops[3].microOp);
                case MicroInstrOpcode::OpBinaryRegImm:
                case MicroInstrOpcode::OpUnaryReg:
                    return ops[1].opBits == MicroOpBits::B32 && writesWholeRegisterAt32(ops[2].microOp);
                default:
                    return false;
            }
        }

        // A value is zero-extended when its definition is, or when every input
        // of the phi that merges it is. A phi met again on the way is the
        // loop-carried copy of the value being decided, which its other inputs
        // settle.
        bool valueIsZeroExtended32(const Context& ctx, const uint32_t valueId, SmallVector<uint32_t>& visited, const uint32_t depth)
        {
            if (depth >= K_MAX_PHI_DEPTH)
                return false;
            const MicroSsaState::ValueInfo* value = ctx.ssa->valueInfo(valueId);
            if (!value)
                return false;

            if (value->isPhi())
            {
                if (depth >= K_MAX_PHI_DEPTH)
                    return false;
                if (std::ranges::find(visited, valueId) != visited.end())
                    return true;
                visited.push_back(valueId);

                const MicroSsaState::PhiInfo* phi = ctx.ssa->phiInfo(value->phiIndex);
                if (!phi || phi->incomingValueIds.empty())
                    return false;
                for (const uint32_t incoming : phi->incomingValueIds)
                {
                    if (!valueIsZeroExtended32(ctx, incoming, visited, depth + 1))
                        return false;
                }
                return true;
            }

            const MicroInstr* inst = ctx.storage->ptr(value->instRef);
            if (inst && inst->op == MicroInstrOpcode::LoadRegReg)
            {
                const auto* ops = inst->ops(*ctx.operands);
                if (ops && ops[2].opBits == MicroOpBits::B64)
                {
                    const auto source = ctx.ssa->reachingDef(ops[1].reg, value->instRef);
                    return source.valid() && valueIsZeroExtended32(ctx, source.valueId, visited, depth + 1);
                }
            }
            if (!inst)
                return false;
            const MicroInstrOperand* ops = inst->ops(*ctx.operands);
            if (definesZeroExtended32(*inst, ops, value->reg))
                return true;
            // A whole slot of a frame object that only ever holds zero-extended values.
            if (inst->op == MicroInstrOpcode::LoadRegMem && ops[2].opBits == MicroOpBits::B64)
                return ctx.isZeroExtendedFrameRead(ops[1].reg, value->instRef, ops[3].valueU64, 0);
            if (inst->op == MicroInstrOpcode::LoadAmcRegMem && ops[3].opBits == MicroOpBits::B64 && ops[4].opBits == MicroOpBits::B64)
                return ctx.isZeroExtendedFrameRead(ops[1].reg, value->instRef, ops[6].valueU64, ops[5].valueU64);
            return false;
        }

        bool isDwordToQwordExtend(const MicroInstrOperand* ops)
        {
            return ops &&
                   ops[0].reg.isVirtualInt() &&
                   ops[1].reg.isVirtualInt() &&
                   ops[2].opBits == MicroOpBits::B64 &&
                   ops[3].opBits == MicroOpBits::B32;
        }

        constexpr uint64_t K_UNBOUNDED = UINT64_MAX;

        uint64_t boundedAdd(uint64_t left, uint64_t right)
        {
            return left > K_UNBOUNDED - right ? K_UNBOUNDED : left + right;
        }

        uint64_t boundedMultiply(uint64_t left, uint64_t right)
        {
            return left && right > K_UNBOUNDED / left ? K_UNBOUNDED : left * right;
        }

        // All ones up to the highest set bit: the largest value an or or a xor
        // of values up to `value` can reach.
        uint64_t fillBelow(uint64_t value)
        {
            return value ? (UINT64_MAX >> std::countl_zero(value)) : 0;
        }

        // An upper bound on the unsigned value a definition leaves in its
        // register, or K_UNBOUNDED. Only operations whose result is exactly
        // the arithmetic one at their width are bounded: a sum that could
        // wrap is not.
        uint64_t valueUpperBound(const Context& ctx, uint32_t valueId, SmallVector<uint32_t>& visited, uint32_t depth);

        uint64_t regUpperBound(const Context& ctx, MicroReg reg, MicroInstrRef atRef, SmallVector<uint32_t>& visited, uint32_t depth)
        {
            if (!reg.isVirtualInt())
                return K_UNBOUNDED;
            const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(reg, atRef);
            return def.valid() ? valueUpperBound(ctx, def.valueId, visited, depth + 1) : K_UNBOUNDED;
        }

        // The whole register a dword or qword constant load leaves, through
        // dword and qword copies.
        bool regConstant(const Context& ctx, MicroReg reg, MicroInstrRef atRef, uint64_t& outValue)
        {
            using MicroOptimizationLimits::InstructionCombineZeroExtend::K_MAX_COPIES;

            uint64_t mask = UINT64_MAX;
            for (uint32_t step = 0; step <= K_MAX_COPIES && reg.isVirtualInt(); ++step)
            {
                const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(reg, atRef);
                if (!def.isInstruction())
                    return false;
                const MicroInstrOperand* ops = def.inst->ops(*ctx.operands);
                if (!ops)
                    return false;
                if (def.inst->op == MicroInstrOpcode::LoadRegImm)
                {
                    if (ops[2].hasWideImmediateValue() || (ops[1].opBits != MicroOpBits::B32 && ops[1].opBits != MicroOpBits::B64))
                        return false;
                    outValue = ops[2].valueU64 & getBitsMask(ops[1].opBits) & mask;
                    return true;
                }
                if (def.inst->op != MicroInstrOpcode::LoadRegReg || (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64))
                    return false;
                mask &= getBitsMask(ops[2].opBits);
                reg   = ops[1].reg;
                atRef = def.instRef;
            }
            return false;
        }

        // What the exit test of a counted loop says about the value it carries
        // back. The edge `k` of `phi` is the taken side of the `cmp V, L ; jb`
        // ending its predecessor, so V is below L there. A signed `jl` bounds
        // V only from above, so V must also be the phi itself advanced by
        // positive steps: it then starts at the phi's other inputs and only
        // grows, and `step` is that advance, for the caller to check that it
        // cannot wrap.
        struct GuardedEdge
        {
            uint64_t limit   = 0;
            uint64_t step    = 0;
            bool     signed_ = false;
            uint32_t width   = 0;
        };

        bool guardedCounterEdge(const Context& ctx, const MicroSsaState::PhiInfo& phi, size_t k, uint32_t phiValueId, GuardedEdge& out)
        {
            using MicroOptimizationLimits::InstructionCombineZeroExtend::K_MAX_COPIES;

            const uint32_t pred = phi.predecessorBlocks[k];
            // Blocks follow the layout, so the next block is the fall-through
            // edge; the phi must sit on the taken one.
            if (pred + 1 == phi.blockIndex)
                return false;
            const std::span<const MicroInstrRef> predRefs = ctx.ssa->blockInstructions(pred);
            const std::span<const MicroInstrRef> phiRefs  = ctx.ssa->blockInstructions(phi.blockIndex);
            if (predRefs.size() < 2 || phiRefs.empty())
                return false;
            const MicroInstr* jump  = ctx.storage->ptr(predRefs.back());
            const MicroInstr* cmp   = ctx.storage->ptr(predRefs[predRefs.size() - 2]);
            const MicroInstr* label = ctx.storage->ptr(phiRefs.front());
            if (!jump || !cmp || !label || jump->op != MicroInstrOpcode::JumpCond || cmp->op != MicroInstrOpcode::CmpRegImm || label->op != MicroInstrOpcode::Label)
                return false;
            const MicroInstrOperand* jumpOps  = jump->ops(*ctx.operands);
            const MicroInstrOperand* cmpOps   = cmp->ops(*ctx.operands);
            const MicroInstrOperand* labelOps = label->ops(*ctx.operands);
            if (!jumpOps || !cmpOps || !labelOps || jumpOps[2].valueU64 != labelOps[0].valueU64 || cmpOps[2].hasWideImmediateValue())
                return false;
            const MicroOpBits bits = cmpOps[1].opBits;
            if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                return false;
            const uint64_t mask = getBitsMask(bits);
            const uint64_t imm  = cmpOps[2].valueU64 & mask;
            switch (jumpOps[0].cpuCond)
            {
                case MicroCond::Below:
                    out.limit = imm;
                    break;
                case MicroCond::BelowOrEqual:
                    out.limit = imm + 1;
                    break;
                case MicroCond::Less:
                    out.limit   = imm;
                    out.signed_ = true;
                    break;
                case MicroCond::LessOrEqual:
                    out.limit   = imm + 1;
                    out.signed_ = true;
                    break;
                default:
                    return false;
            }
            // A limit of zero would leave the edge unreachable; keep it simple.
            if (out.limit == 0 || out.limit > (mask >> 1))
                return false;
            out.width = getNumBits(bits);

            const MicroSsaState::ReachingDef compared = ctx.ssa->reachingDef(cmpOps[0].reg, predRefs[predRefs.size() - 2]);
            if (!compared.valid() || compared.valueId != phi.incomingValueIds[k])
                return false;
            // A dword test sees the low half only; the register must hold nothing above it.
            if (bits == MicroOpBits::B32)
            {
                SmallVector<uint32_t> visited;
                if (!valueIsZeroExtended32(ctx, compared.valueId, visited, 0))
                    return false;
            }
            if (!out.signed_)
                return true;

            // The signed test also needs V = phi + steps, each step positive.
            uint32_t valueId = compared.valueId;
            for (uint32_t hop = 0; hop <= K_MAX_COPIES; ++hop)
            {
                if (valueId == phiValueId)
                    return out.step != 0;
                const MicroSsaState::ValueInfo* value = ctx.ssa->valueInfo(valueId);
                if (!value || value->isPhi())
                    return false;
                const MicroInstr* inst = ctx.storage->ptr(value->instRef);
                if (!inst)
                    return false;
                const MicroInstrOperand* ops = inst->ops(*ctx.operands);
                if (!ops || ops[0].reg != value->reg)
                    return false;
                MicroReg source = MicroReg::invalid();
                if (inst->op == MicroInstrOpcode::OpBinaryRegImm && ops[1].opBits == bits && ops[2].microOp == MicroOp::Add &&
                    !ops[3].hasWideImmediateValue() && ops[3].valueU64 > 0 && ops[3].valueU64 <= 0xFFFF)
                {
                    out.step += ops[3].valueU64;
                    source = ops[0].reg;
                }
                else if (inst->op == MicroInstrOpcode::LoadRegReg && ops[2].opBits == MicroOpBits::B64 && ops[1].reg.isVirtualInt())
                    source = ops[1].reg;
                else
                    return false;
                const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(source, value->instRef);
                if (!def.valid())
                    return false;
                valueId = def.valueId;
            }
            return false;
        }

        uint64_t valueUpperBound(const Context& ctx, uint32_t valueId, SmallVector<uint32_t>& visited, uint32_t depth)
        {
            if (depth >= K_MAX_PHI_DEPTH)
                return K_UNBOUNDED;
            const MicroSsaState::ValueInfo* value = ctx.ssa->valueInfo(valueId);
            if (!value)
                return K_UNBOUNDED;

            if (value->isPhi())
            {
                // A loop-carried value is not bounded by its first input.
                if (std::ranges::find(visited, valueId) != visited.end())
                    return K_UNBOUNDED;
                visited.push_back(valueId);
                const MicroSsaState::PhiInfo* phi = ctx.ssa->phiInfo(value->phiIndex);
                if (!phi || phi->incomingValueIds.empty())
                    return K_UNBOUNDED;
                // A loop counter is bounded by its exit test on the edge that
                // carries it back, and by its other inputs on entry.
                uint64_t bound        = 0;
                uint64_t guardedBound = 0;
                uint64_t signedStep   = 0;
                uint32_t signedWidth  = 0;
                for (size_t k = 0; k < phi->incomingValueIds.size(); ++k)
                {
                    GuardedEdge edge;
                    if (guardedCounterEdge(ctx, *phi, k, valueId, edge))
                    {
                        guardedBound = std::max(guardedBound, edge.limit - 1);
                        if (edge.signed_)
                        {
                            if (signedWidth && signedWidth != edge.width)
                                return K_UNBOUNDED;
                            signedWidth = edge.width;
                            signedStep  = std::max(signedStep, edge.step);
                        }
                        continue;
                    }
                    bound = std::max(bound, valueUpperBound(ctx, phi->incomingValueIds[k], visited, depth + 1));
                }
                if (signedWidth)
                {
                    // From non-negative entries, positive steps stay
                    // non-negative as long as no step can wrap past the sign.
                    const uint64_t signMax = getBitsMask(signedWidth == 32 ? MicroOpBits::B32 : MicroOpBits::B64) >> 1;
                    if (bound > signMax || std::max(bound, guardedBound) > signMax - signedStep)
                        return K_UNBOUNDED;
                }
                return std::max(bound, guardedBound);
            }

            const MicroInstr* inst = ctx.storage->ptr(value->instRef);
            if (!inst)
                return K_UNBOUNDED;
            const MicroInstrOperand* ops = inst->ops(*ctx.operands);
            if (!ops || ops[0].reg != value->reg)
                return K_UNBOUNDED;

            switch (inst->op)
            {
                case MicroInstrOpcode::ClearReg:
                    return getNumBits(ops[1].opBits) >= 32 ? 0 : K_UNBOUNDED;

                case MicroInstrOpcode::LoadRegImm:
                    return getNumBits(ops[1].opBits) < 32 || ops[2].hasWideImmediateValue() ? K_UNBOUNDED : ops[2].valueU64 & getBitsMask(ops[1].opBits);

                case MicroInstrOpcode::LoadZeroExtRegReg:
                case MicroInstrOpcode::LoadZeroExtRegMem:
                    return getNumBits(ops[2].opBits) >= 32 ? getBitsMask(ops[3].opBits) : K_UNBOUNDED;

                // A 32-bit move clears the upper half; a byte or word move keeps it.
                // A copy forwards one value without branching, so it does not
                // count against the depth: a value carried around a loop meets
                // several on its way back to the phi that merges it.
                case MicroInstrOpcode::LoadRegReg:
                {
                    if ((ops[2].opBits != MicroOpBits::B64 && ops[2].opBits != MicroOpBits::B32) || !ops[1].reg.isVirtualInt())
                        return K_UNBOUNDED;
                    const MicroSsaState::ReachingDef source = ctx.ssa->reachingDef(ops[1].reg, value->instRef);
                    if (!source.valid())
                        return K_UNBOUNDED;
                    const uint64_t bound = valueUpperBound(ctx, source.valueId, visited, depth);
                    return ops[2].opBits == MicroOpBits::B64 ? bound : std::min(bound, getBitsMask(MicroOpBits::B32));
                }

                case MicroInstrOpcode::LoadRegMem:
                    return ops[2].opBits == MicroOpBits::B32 ? getBitsMask(MicroOpBits::B32) : K_UNBOUNDED;

                // `lea d, [b + k]` adds a constant: `i + 1` as an index. Only
                // a small positive displacement, which cannot wrap a bounded base.
                case MicroInstrOpcode::LoadAddrRegMem:
                {
                    const MicroOpBits bits = ops[2].opBits;
                    if ((bits != MicroOpBits::B32 && bits != MicroOpBits::B64) || ops[3].valueU64 > 0x7FFFFFFFu)
                        return K_UNBOUNDED;
                    const uint64_t mask  = getBitsMask(bits);
                    const uint64_t input = std::min(regUpperBound(ctx, ops[1].reg, value->instRef, visited, depth), mask);
                    const uint64_t bound = boundedAdd(input, ops[3].valueU64);
                    return bound <= mask ? bound : K_UNBOUNDED;
                }

                case MicroInstrOpcode::LoadCondRegReg:
                {
                    if (getNumBits(ops[3].opBits) < 32)
                        return K_UNBOUNDED;
                    const uint64_t kept     = regUpperBound(ctx, ops[0].reg, value->instRef, visited, depth);
                    const uint64_t selected = regUpperBound(ctx, ops[1].reg, value->instRef, visited, depth);
                    return std::min(std::max(kept, selected), getBitsMask(ops[3].opBits));
                }

                case MicroInstrOpcode::OpBinaryRegImm:
                {
                    const MicroOpBits bits = ops[1].opBits;
                    if ((bits != MicroOpBits::B32 && bits != MicroOpBits::B64) || ops[3].hasWideImmediateValue())
                        return K_UNBOUNDED;
                    const uint64_t mask  = getBitsMask(bits);
                    const uint64_t imm   = ops[3].valueU64 & mask;
                    const uint64_t input = std::min(regUpperBound(ctx, ops[0].reg, value->instRef, visited, depth), mask);
                    uint64_t       bound = K_UNBOUNDED;
                    switch (ops[2].microOp)
                    {
                        case MicroOp::And:
                            return std::min(input, imm);
                        case MicroOp::ShiftRight:
                            return imm < getNumBits(bits) ? input >> imm : K_UNBOUNDED;
                        case MicroOp::ShiftLeft:
                            return imm < getNumBits(bits) && input <= (mask >> imm) ? input << imm : K_UNBOUNDED;
                        case MicroOp::DivideUnsigned:
                            return imm ? input / imm : K_UNBOUNDED;
                        // Whatever the dividend, a remainder stays below the
                        // divisor: a hash folded modulo a prime is bounded by
                        // that prime around its loop.
                        case MicroOp::ModuloUnsigned:
                            return imm ? std::min(input, imm - 1) : K_UNBOUNDED;
                        case MicroOp::Add:
                            bound = boundedAdd(input, imm);
                            break;
                        case MicroOp::Or:
                        case MicroOp::Xor:
                            bound = fillBelow(std::max(input, imm));
                            break;
                        case MicroOp::MultiplySigned:
                            if (input > mask >> 1 || imm > mask >> 1)
                                return K_UNBOUNDED;
                            bound = boundedMultiply(input, imm);
                            break;
                        case MicroOp::MultiplyUnsigned:
                            bound = boundedMultiply(input, imm);
                            break;
                        default:
                            return K_UNBOUNDED;
                    }
                    return bound <= mask ? bound : K_UNBOUNDED;
                }

                case MicroInstrOpcode::OpBinaryRegReg:
                {
                    const MicroOpBits bits = ops[2].opBits;
                    if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                        return K_UNBOUNDED;
                    const uint64_t mask  = getBitsMask(bits);
                    const uint64_t left  = std::min(regUpperBound(ctx, ops[0].reg, value->instRef, visited, depth), mask);
                    const uint64_t right = std::min(regUpperBound(ctx, ops[1].reg, value->instRef, visited, depth), mask);
                    uint64_t       bound = K_UNBOUNDED;
                    switch (ops[3].microOp)
                    {
                        case MicroOp::And:
                            return std::min(left, right);
                        // The divisor may still sit in a register the first
                        // sweep has not folded; a zero one faults instead.
                        case MicroOp::DivideUnsigned:
                        {
                            uint64_t divisor = 0;
                            if (!regConstant(ctx, ops[1].reg, value->instRef, divisor))
                                return left;
                            divisor &= mask;
                            return divisor ? left / divisor : K_UNBOUNDED;
                        }
                        case MicroOp::ModuloUnsigned:
                            return right ? std::min(left, right - 1) : K_UNBOUNDED;
                        case MicroOp::Add:
                            bound = boundedAdd(left, right);
                            break;
                        // `C - x` stays in 0..C when x cannot pass C.
                        case MicroOp::Subtract:
                        {
                            uint64_t constant = 0;
                            if (!regConstant(ctx, ops[0].reg, value->instRef, constant) || right > (constant & mask))
                                return K_UNBOUNDED;
                            bound = constant & mask;
                            break;
                        }
                        case MicroOp::Or:
                        case MicroOp::Xor:
                            bound = fillBelow(std::max(left, right));
                            break;
                        case MicroOp::MultiplySigned:
                            if (left > mask >> 1 || right > mask >> 1)
                                return K_UNBOUNDED;
                            bound = boundedMultiply(left, right);
                            break;
                        case MicroOp::MultiplyUnsigned:
                            bound = boundedMultiply(left, right);
                            break;
                        default:
                            return K_UNBOUNDED;
                    }
                    return bound <= mask ? bound : K_UNBOUNDED;
                }

                default:
                    return K_UNBOUNDED;
            }
        }

        // The definitions valueIsZeroExtended32 relied on for `valueId`.
        void collectZeroExtendDefinitions(const Context& ctx, uint32_t valueId, SmallVector<MicroInstrRef>& outRefs, SmallVector<uint32_t>& visited, uint32_t depth)
        {
            if (depth >= K_MAX_PHI_DEPTH || std::ranges::find(visited, valueId) != visited.end())
                return;
            visited.push_back(valueId);
            const MicroSsaState::ValueInfo* value = ctx.ssa->valueInfo(valueId);
            if (!value)
                return;
            if (value->isPhi())
            {
                if (const MicroSsaState::PhiInfo* phi = ctx.ssa->phiInfo(value->phiIndex))
                {
                    for (const uint32_t incoming : phi->incomingValueIds)
                        collectZeroExtendDefinitions(ctx, incoming, outRefs, visited, depth + 1);
                }
                return;
            }

            outRefs.push_back(value->instRef);
            const MicroInstr* inst = ctx.storage->ptr(value->instRef);
            if (!inst || inst->op != MicroInstrOpcode::LoadRegReg)
                return;
            const MicroInstrOperand* ops = inst->ops(*ctx.operands);
            if (!ops || ops[2].opBits != MicroOpBits::B64)
                return;
            const MicroSsaState::ReachingDef source = ctx.ssa->reachingDef(ops[1].reg, value->instRef);
            if (source.valid())
                collectZeroExtendDefinitions(ctx, source.valueId, outRefs, visited, depth + 1);
        }

        // Claims `ref` and what keeps the upper half of `valueId` clear: a
        // rewrite that reads the whole register must not meet a definition
        // widened in the same sweep because its readers only asked for the
        // low half. The low half itself keeps every bit its readers read.
        bool claimWithZeroExtendDefinitions(Context& ctx, MicroInstrRef ref, uint32_t valueId)
        {
            SmallVector<MicroInstrRef> refs;
            SmallVector<uint32_t>      visited;
            collectZeroExtendDefinitions(ctx, valueId, refs, visited, 0);
            for (const MicroInstrRef defRef : refs)
            {
                if (ctx.isClaimed(defRef) || ctx.isRelocated(defRef))
                    return false;
            }
            if (!ctx.claimAll({ref}))
                return false;
            for (const MicroInstrRef defRef : refs)
                ctx.claimed.insert(defRef.get());
            return true;
        }

        void emitExtendAsCopy(Context& ctx, const MicroInstrRef ref, const MicroReg dst, const MicroReg src)
        {
            if (dst == src)
            {
                ctx.emitErase(ref);
                return;
            }

            MicroInstrOperand moveOps[3];
            moveOps[0].reg    = dst;
            moveOps[1].reg    = src;
            moveOps[2].opBits = MicroOpBits::B64;
            ctx.emitRewrite(ref, MicroInstrOpcode::LoadRegReg, moveOps);
        }
    }

    bool isValueZeroExtended32(const Context& ctx, uint32_t valueId)
    {
        SmallVector<uint32_t> visited;
        return ctx.ssa && valueIsZeroExtended32(ctx, valueId, visited, 0);
    }

    uint64_t valueUpperBoundOf(const Context& ctx, uint32_t valueId)
    {
        SmallVector<uint32_t> visited;
        return ctx.ssa ? valueUpperBound(ctx, valueId, visited, 0) : K_UNBOUNDED;
    }

    namespace
    {
        constexpr uint32_t K_ALL_ZERO_BITS = 64;

        // A phi under evaluation and the number of low zero bits it is assumed to carry.
        struct TrailingZeroAssumption
        {
            uint32_t valueId = MicroSsaState::K_INVALID_VALUE;
            uint32_t bits    = K_ALL_ZERO_BITS;
        };

        struct TrailingZeroState
        {
            SmallVector<TrailingZeroAssumption> assumptions;
            uint32_t                            budget = MicroOptimizationLimits::InstructionCombineZeroExtend::K_MAX_TRAILING_ZERO_VISITS;
        };

        // The register a write of `bits` leaves, given `zeros` known low zero bits in
        // the result of its operation. A dword write clears the upper half, so a
        // zero low dword is a zero register; a byte or word write keeps stale upper
        // bits, which bound the proof at its width.
        uint32_t writtenTrailingZeros(const uint32_t zeros, const MicroOpBits bits)
        {
            const uint32_t width = getNumBits(bits);
            if (zeros < width)
                return zeros;
            return width >= 32 ? K_ALL_ZERO_BITS : width;
        }

        uint32_t constantTrailingZeros(const uint64_t value)
        {
            return value ? static_cast<uint32_t>(std::countr_zero(value)) : K_ALL_ZERO_BITS;
        }

        uint32_t valueTrailingZeros(const Context& ctx, uint32_t valueId, TrailingZeroState& state, uint32_t depth);

        uint32_t regTrailingZeros(const Context& ctx, const MicroReg reg, const MicroInstrRef atRef, TrailingZeroState& state, const uint32_t depth)
        {
            if (!reg.isVirtualInt())
                return 0;
            const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(reg, atRef);
            return def.valid() ? valueTrailingZeros(ctx, def.valueId, state, depth) : 0;
        }

        // The low bits a phi provably holds at zero. A loop-carried input meets the
        // phi again, which then answers with its current assumption. Starting from
        // all zero, the assumption drops to what its inputs prove until they agree
        // with it: every input then keeps the bits the phi was assumed to keep, so
        // every value the phi takes keeps them, as its first one does.
        uint32_t phiTrailingZeros(const Context& ctx, const uint32_t valueId, const MicroSsaState::PhiInfo& phi, TrailingZeroState& state, const uint32_t depth)
        {
            for (const TrailingZeroAssumption& assumption : state.assumptions)
            {
                if (assumption.valueId == valueId)
                    return assumption.bits;
            }

            const size_t slot = state.assumptions.size();
            state.assumptions.push_back({valueId, K_ALL_ZERO_BITS});
            uint32_t zeros = K_ALL_ZERO_BITS;
            while (true)
            {
                uint32_t merged = K_ALL_ZERO_BITS;
                for (const uint32_t incoming : phi.incomingValueIds)
                {
                    merged = std::min(merged, valueTrailingZeros(ctx, incoming, state, depth + 1));
                    if (!merged)
                        break;
                }
                if (merged >= zeros)
                    break;
                zeros                        = merged;
                state.assumptions[slot].bits = zeros;
            }
            state.assumptions.pop_back();
            return zeros;
        }

        // The number of low bits the value of `valueId` provably holds at zero, 64
        // for a zero register. Sums, differences and products of multiples of a
        // power of two stay its multiples, whatever they wrap to; this is what
        // keeps `off & 31` at zero when `off` starts at 0 and steps by 64.
        uint32_t valueTrailingZeros(const Context& ctx, const uint32_t valueId, TrailingZeroState& state, const uint32_t depth)
        {
            if (depth >= K_MAX_PHI_DEPTH || !state.budget)
                return 0;
            --state.budget;
            const MicroSsaState::ValueInfo* value = ctx.ssa->valueInfo(valueId);
            if (!value)
                return 0;

            if (value->isPhi())
            {
                const MicroSsaState::PhiInfo* phi = ctx.ssa->phiInfo(value->phiIndex);
                if (!phi || phi->incomingValueIds.empty())
                    return 0;
                return phiTrailingZeros(ctx, valueId, *phi, state, depth);
            }

            const MicroInstr* inst = ctx.storage->ptr(value->instRef);
            if (!inst)
                return 0;
            const MicroInstrOperand* ops = inst->ops(*ctx.operands);
            if (!ops || ops[0].reg != value->reg || !value->reg.isVirtualInt())
                return 0;

            const MicroInstrRef atRef = value->instRef;
            switch (inst->op)
            {
                case MicroInstrOpcode::ClearReg:
                    return writtenTrailingZeros(K_ALL_ZERO_BITS, ops[1].opBits);

                case MicroInstrOpcode::LoadRegImm:
                    if (ops[2].hasWideImmediateValue())
                        return 0;
                    return writtenTrailingZeros(constantTrailingZeros(ops[2].valueU64 & getBitsMask(ops[1].opBits)), ops[1].opBits);

                // A copy forwards one value, so it does not count against the depth.
                case MicroInstrOpcode::LoadRegReg:
                    return writtenTrailingZeros(regTrailingZeros(ctx, ops[1].reg, atRef, state, depth), ops[2].opBits);

                case MicroInstrOpcode::LoadZeroExtRegReg:
                {
                    const uint32_t srcWidth = getNumBits(ops[3].opBits);
                    uint32_t       zeros    = regTrailingZeros(ctx, ops[1].reg, atRef, state, depth + 1);
                    if (zeros >= srcWidth)
                        zeros = K_ALL_ZERO_BITS;
                    return writtenTrailingZeros(zeros, ops[2].opBits);
                }

                case MicroInstrOpcode::LoadAddrRegMem:
                {
                    const uint32_t base = regTrailingZeros(ctx, ops[1].reg, atRef, state, depth + 1);
                    return writtenTrailingZeros(std::min(base, constantTrailingZeros(ops[3].valueU64)), ops[2].opBits);
                }

                case MicroInstrOpcode::LoadAddrAmcRegMem:
                {
                    const uint64_t scale = ops[5].valueU64;
                    if (!ops[1].reg.isValid() || !ops[2].reg.isValid() || !std::has_single_bit(scale))
                        return 0;
                    const uint32_t base  = regTrailingZeros(ctx, ops[1].reg, atRef, state, depth + 1);
                    const uint32_t index = regTrailingZeros(ctx, ops[2].reg, atRef, state, depth + 1);
                    uint32_t       zeros = std::min(base, index + static_cast<uint32_t>(std::countr_zero(scale)));
                    zeros                = std::min(zeros, constantTrailingZeros(ops[6].valueU64));
                    return writtenTrailingZeros(std::min(zeros, K_ALL_ZERO_BITS), ops[3].opBits);
                }

                case MicroInstrOpcode::OpBinaryRegImm:
                case MicroInstrOpcode::OpBinaryRegReg:
                {
                    const bool        hasImm = inst->op == MicroInstrOpcode::OpBinaryRegImm;
                    const MicroOpBits bits   = hasImm ? ops[1].opBits : ops[2].opBits;
                    const MicroOp     op     = hasImm ? ops[2].microOp : ops[3].microOp;
                    if (hasImm && ops[3].hasWideImmediateValue())
                        return 0;
                    if (op != MicroOp::Add && op != MicroOp::Subtract && op != MicroOp::Or && op != MicroOp::Xor && op != MicroOp::And &&
                        op != MicroOp::MultiplySigned && op != MicroOp::MultiplyUnsigned && op != MicroOp::ShiftLeft)
                        return 0;

                    const uint32_t left = regTrailingZeros(ctx, ops[0].reg, atRef, state, depth + 1);
                    uint32_t       right;
                    if (op == MicroOp::ShiftLeft)
                    {
                        // The count is masked to five bits, or six at 64 bits.
                        if (!hasImm)
                            return writtenTrailingZeros(left, bits);
                        right = static_cast<uint32_t>(ops[3].valueU64 & (bits == MicroOpBits::B64 ? 63 : 31));
                    }
                    else if (hasImm)
                        right = constantTrailingZeros(ops[3].valueU64 & getBitsMask(bits));
                    else
                        right = regTrailingZeros(ctx, ops[1].reg, atRef, state, depth + 1);

                    uint32_t zeros = 0;
                    switch (op)
                    {
                        case MicroOp::And:
                            zeros = std::max(left, right);
                            break;
                        case MicroOp::MultiplySigned:
                        case MicroOp::MultiplyUnsigned:
                        case MicroOp::ShiftLeft:
                            zeros = std::min(left + right, K_ALL_ZERO_BITS);
                            break;
                        default:
                            zeros = std::min(left, right);
                            break;
                    }
                    return writtenTrailingZeros(zeros, bits);
                }

                default:
                    return 0;
            }
        }
    }

    uint32_t knownTrailingZeros(const Context& ctx, const MicroReg reg, const MicroInstrRef atRef)
    {
        if (!ctx.ssa)
            return 0;
        TrailingZeroState state;
        return regTrailingZeros(ctx, reg, atRef, state, 0);
    }

    namespace
    {
        using FrameAddress = Context::FrameAddress;

        // The stride two index steps leave an address in multiples of; zero is exact.
        uint64_t combinedStride(const uint64_t left, const uint64_t right)
        {
            return std::gcd(left, right);
        }

        // The frame address in a register: the frame base, the stack pointer where its
        // displacement from the base is known, or a single-definition copy, `lea` or indexed
        // `lea` of either.
        bool frameAddressOf(const Context& ctx, FrameAddress& out, const MicroReg reg, const MicroInstrRef ref)
        {
            if (reg == ctx.stackPointer)
            {
                const uint64_t* found = ctx.frameStackPointerOffsets ? ctx.frameStackPointerOffsets->find(ref.get()) : nullptr;
                if (!found)
                    return false;
                out = {.offset = *found};
                return true;
            }
            const FrameAddress* found = ctx.frameAddresses.find(reg.packed);
            if (!found)
                return false;
            out = *found;
            return true;
        }

        // A store's address and value, in either addressing shape: `stride` is zero for a
        // plain displacement, and a constant stands in for the value register when
        // `isImmediate`.
        struct FrameStore
        {
            MicroReg    base;
            uint64_t    displacement = 0;
            uint64_t    stride       = 0;
            MicroOpBits bits         = MicroOpBits::Zero;
            MicroReg    value;
            uint64_t    immediate   = 0;
            bool        isImmediate = false;
        };

        bool decodeFrameStore(FrameStore& out, const MicroInstr& inst, const MicroInstrOperand* ops)
        {
            switch (inst.op)
            {
                case MicroInstrOpcode::LoadMemReg:
                case MicroInstrOpcode::StoreVecMemReg:
                    out = {.base = ops[0].reg, .displacement = ops[3].valueU64, .bits = ops[2].opBits, .value = ops[1].reg};
                    return true;
                case MicroInstrOpcode::LoadAmcMemReg:
                    out = {.base = ops[0].reg, .displacement = ops[6].valueU64, .stride = ops[5].valueU64, .bits = ops[4].opBits, .value = ops[2].reg};
                    return true;
                case MicroInstrOpcode::LoadMemImm:
                    if (ops[3].hasWideImmediateValue())
                        return false;
                    out = {.base = ops[0].reg, .displacement = ops[2].valueU64, .bits = ops[1].opBits, .immediate = ops[3].valueU64, .isImmediate = true};
                    return true;
                case MicroInstrOpcode::LoadAmcMemImm:
                    if (ops[7].hasWideImmediateValue())
                        return false;
                    out = {.base = ops[0].reg, .displacement = ops[6].valueU64, .stride = ops[5].valueU64, .bits = ops[4].opBits, .immediate = ops[7].valueU64, .isImmediate = true};
                    return true;
                default:
                    return false;
            }
        }

        const MicroFrameObject* frameObjectAt(std::span<const MicroFrameObject> objects, const uint64_t offset)
        {
            for (const MicroFrameObject& object : objects)
            {
                if (offset >= object.offset && offset - object.offset < object.size)
                    return &object;
            }
            return nullptr;
        }

        // The frame object an access through `reg`, displaced by `displacement` and indexed in
        // steps of `stride`, reaches, with its offset and the stride of its slots. An exact
        // access names its object by the byte it touches, and touches none in a gap. An indexed
        // one stays in the object its base pointed at; the frame base and the stack pointer
        // point at no object, so an index from them could reach any. False when unknown.
        bool frameAccess(const Context& ctx, std::span<const MicroFrameObject> objects, const MicroFrameObject*& outObject, uint64_t& outOffset, uint64_t& outStride, const MicroReg reg, const MicroInstrRef ref, const uint64_t displacement, const uint64_t stride)
        {
            FrameAddress address;
            if (!frameAddressOf(ctx, address, reg, ref))
                return false;
            outOffset = address.offset + displacement;
            outStride = combinedStride(address.stride, stride);
            if (!outStride)
            {
                outObject = frameObjectAt(objects, outOffset);
                return true;
            }
            uint64_t anchor = address.anchor;
            if (!address.stride && reg != ctx.passContext->debugStackBaseVirtualReg && reg != ctx.stackPointer)
                anchor = address.offset;
            outObject = anchor == FrameAddress::K_NO_ANCHOR ? nullptr : frameObjectAt(objects, anchor);
            return outObject != nullptr;
        }

        // The frame objects whose every write is a 64-bit store of a value with a clear upper
        // half at a whole slot, or a store of zero. Frame objects are disjoint and an address
        // formed from one reaches that object alone, so an object is spoiled only by a write
        // that reaches it or by its address escaping: passed, stored, or computed on. A frame
        // address that cannot be followed spoils everything.
        void collectZeroExtendedFrameObjects(const Context& ctx)
        {
            ctx.zeroExtendedFrameObjects.clear();
            ctx.frameAddresses.clear();
            ctx.frameStackPointerOffsets.reset();
            if (!ctx.ssa || !ctx.passContext || !ctx.passContext->builder)
                return;
            const MicroPassContext& context   = *ctx.passContext;
            const MicroReg          frameBase = context.debugStackBaseVirtualReg;
            if (!frameBase.isVirtualInt())
                return;
            const std::span<const MicroFrameObject> objects = MicroPassHelpers::frameObjects(context);
            if (objects.empty())
                return;

            FlatKeyMap<uint32_t> definitions;
            MicroInstrRef        frameBaseRef = MicroInstrRef::invalid();
            uint64_t             frameBaseSp  = 0;
            for (auto it = ctx.storage->view().begin(), end = ctx.storage->view().end(); it != end; ++it)
            {
                const MicroInstrOperand* ops = it->ops(*ctx.operands);
                if (!ops)
                    continue;
                const auto modes = MicroInstr::info(it->op).resolvedRegModes(ops);
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if ((modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef) && ops[i].reg.isVirtualInt())
                        ++definitions.getOrInsert(ops[i].reg.packed);
                }
                if ((it->op == MicroInstrOpcode::LoadRegReg || it->op == MicroInstrOpcode::LoadAddrRegMem) &&
                    ops[0].reg == frameBase && ops[1].reg == ctx.stackPointer && ops[2].opBits == MicroOpBits::B64)
                {
                    frameBaseRef = it.current;
                    frameBaseSp  = it->op == MicroInstrOpcode::LoadAddrRegMem ? ops[3].valueU64 : 0;
                }
            }
            // A register with no definition has no entry: only a count of one qualifies.
            const auto definedOnce = [&](const MicroReg reg) {
                const uint32_t* count = definitions.find(reg.packed);
                return count && *count == 1;
            };
            if (frameBaseRef.isInvalid() || !definedOnce(frameBase))
                return;
            ctx.frameStackPointerOffsets                     = MicroPassHelpers::collectStackPointerOffsets(context, frameBaseRef, frameBaseSp);
            ctx.frameAddresses.getOrInsert(frameBase.packed) = {};

            // Single-definition copies, `lea`s and indexed `lea`s of known frame addresses, in
            // any order. The base of an indexed `lea` names the object; its index only steps
            // within it.
            const auto derivation = [&](FrameAddress& out, const MicroInstr& inst, const MicroInstrOperand* ops, const MicroInstrRef ref) {
                FrameAddress source;
                switch (inst.op)
                {
                    case MicroInstrOpcode::LoadRegReg:
                        if (ops[2].opBits != MicroOpBits::B64 || !frameAddressOf(ctx, source, ops[1].reg, ref))
                            return false;
                        out = source;
                        return true;
                    case MicroInstrOpcode::LoadAddrRegMem:
                        if (ops[2].opBits != MicroOpBits::B64 || !frameAddressOf(ctx, source, ops[1].reg, ref))
                            return false;
                        out = {.offset = source.offset + ops[3].valueU64, .stride = source.stride};
                        return true;
                    case MicroInstrOpcode::LoadAddrAmcRegMem:
                        if (ops[3].opBits != MicroOpBits::B64 || !frameAddressOf(ctx, source, ops[1].reg, ref))
                            return false;
                        out = {.offset = source.offset + ops[6].valueU64, .stride = combinedStride(source.stride, ops[5].valueU64 ? ops[5].valueU64 : 1), .anchor = source.anchor};
                        if (!source.stride)
                            out.anchor = ops[1].reg == frameBase || ops[1].reg == ctx.stackPointer ? FrameAddress::K_NO_ANCHOR : source.offset;
                        return true;
                    default:
                        return false;
                }
            };
            for (bool changed = true; changed;)
            {
                changed = false;
                for (auto it = ctx.storage->view().begin(), end = ctx.storage->view().end(); it != end; ++it)
                {
                    const MicroInstrOperand* ops = it->ops(*ctx.operands);
                    FrameAddress             address;
                    if (!ops || !ops[0].reg.isVirtualInt() || ops[0].reg == frameBase || !definedOnce(ops[0].reg) ||
                        ctx.frameAddresses.find(ops[0].reg.packed) || !derivation(address, *it, ops, it.current))
                        continue;
                    ctx.frameAddresses.getOrInsert(ops[0].reg.packed) = address;
                    changed                                           = true;
                }
            }

            FlatKeySet derived;
            MicroPassHelpers::collectFrameDerivedRegs(derived, *ctx.storage, *ctx.operands, ctx.stackPointer);
            std::vector<uint8_t> spoiled(objects.size());
            const auto           spoil = [&](const MicroReg reg, const MicroInstrRef ref) {
                const MicroFrameObject* object = nullptr;
                uint64_t                offset = 0;
                uint64_t                stride = 0;
                if (!frameAccess(ctx, objects, object, offset, stride, reg, ref, 0, 0))
                    return false;
                if (object)
                    spoiled[object - objects.data()] = 1;
                return true;
            };
            const auto isFrameAddress = [&](const MicroReg reg) {
                return reg == frameBase || reg == ctx.stackPointer || ctx.frameAddresses.find(reg.packed) || derived.contains(reg.packed);
            };

            for (auto it = ctx.storage->view().begin(), end = ctx.storage->view().end(); it != end; ++it)
            {
                const MicroInstr&        inst = *it;
                const MicroInstrOperand* ops  = inst.ops(*ctx.operands);
                if (!ops)
                    continue;
                const MicroInstrDef& info      = MicroInstr::info(inst.op);
                uint8_t              baseIndex = 0;
                const bool           hasBase   = MicroPassHelpers::dereferenceBaseOperandIndex(baseIndex, inst.op, info);
                const bool           recorded  = ops[0].reg != frameBase && ctx.frameAddresses.find(ops[0].reg.packed) &&
                                      (inst.op == MicroInstrOpcode::LoadRegReg || inst.op == MicroInstrOpcode::LoadAddrRegMem || inst.op == MicroInstrOpcode::LoadAddrAmcRegMem);

                // Every other appearance of a frame address is an escape.
                const auto modes = info.resolvedRegModes(ops);
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if (modes[i] != MicroInstrRegMode::Use && modes[i] != MicroInstrRegMode::UseDef)
                        continue;
                    const MicroReg reg = ops[i].reg;
                    if (reg == ctx.stackPointer || !isFrameAddress(reg) || (hasBase && i == baseIndex) || (recorded && i == 1))
                        continue;
                    if (!spoil(reg, it.current))
                        return;
                }
                if (!info.flags.has(MicroInstrFlagsE::WritesMemory))
                    continue;

                FrameStore store;
                if (!decodeFrameStore(store, inst, ops))
                {
                    if (hasBase && isFrameAddress(ops[baseIndex].reg) && !spoil(ops[baseIndex].reg, it.current))
                        return;
                    continue;
                }
                if (!isFrameAddress(store.base))
                    continue;
                const MicroFrameObject* object = nullptr;
                uint64_t                offset = 0;
                uint64_t                stride = 0;
                if (!frameAccess(ctx, objects, object, offset, stride, store.base, it.current, store.displacement, store.stride))
                    return;
                if (!object)
                    continue;

                bool zero = store.isImmediate && store.immediate == 0;
                bool kept = store.isImmediate && store.immediate <= UINT32_MAX;
                if (!store.isImmediate)
                {
                    const auto value = ctx.ssa->reachingDef(store.value, it.current);
                    if (value.isInstruction(MicroInstrOpcode::ClearReg))
                        zero = getNumBits(value.inst->ops(*ctx.operands)[1].opBits) >= getNumBits(store.bits);
                    else if (value.valid() && store.value.isVirtualInt())
                        kept = isValueZeroExtended32(ctx, value.valueId);
                }
                const bool wholeSlot = store.bits == MicroOpBits::B64 && (offset - object->offset) % 8 == 0 && stride % 8 == 0;
                if (!zero && !(kept && wholeSlot))
                    spoiled[object - objects.data()] = 1;
            }

            for (size_t i = 0; i < objects.size(); ++i)
            {
                if (!spoiled[i] && objects[i].size)
                    ctx.zeroExtendedFrameObjects.emplace_back(objects[i].offset, objects[i].offset + objects[i].size);
            }
        }
    }

    bool Context::isZeroExtendedFrameRead(const MicroReg base, const MicroInstrRef ref, const uint64_t displacement, const uint64_t scale) const
    {
        if (!zeroExtendedFrameReady)
        {
            // Ready before the walk: a store whose value is itself such a read asks again
            // and finds nothing proven yet.
            zeroExtendedFrameReady = true;
            collectZeroExtendedFrameObjects(*this);
        }
        if (zeroExtendedFrameObjects.empty())
            return false;
        const MicroFrameObject* object = nullptr;
        uint64_t                offset = 0;
        uint64_t                stride = 0;
        if (!frameAccess(*this, MicroPassHelpers::frameObjects(*passContext), object, offset, stride, base, ref, displacement, scale) || !object ||
            stride % 8 != 0 || (offset - object->offset) % 8 != 0 || (!stride && object->offset + object->size - offset < 8))
            return false;
        return std::ranges::binary_search(zeroExtendedFrameObjects, object->offset, {}, [](const auto& range) { return range.first; });
    }

    namespace
    {
        // A 32-bit or 64-bit count of bits writes its whole register with a value
        // no larger than 64, which fits a byte.
        bool isWholeRegisterBitCount(const Context& ctx, const MicroSsaState::ReachingDef& def)
        {
            if (def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::OpBinaryRegReg)
                return false;
            const MicroInstrOperand* ops = def.inst->ops(*ctx.operands);
            if (!ops || (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64))
                return false;
            const MicroOp op = ops[3].microOp;
            return op == MicroOp::PopCount || op == MicroOp::LeadingZeroCount || op == MicroOp::TrailingZeroCount;
        }
    }

    namespace
    {
        // Whether the value holds nothing above its low `bits` bits: a load that zero-extends a
        // byte or a word of at most that width, reached through plain copies of the register.
        // `outProof` receives the definitions that make it so: a rewrite that relies on the clear
        // bits claims them, or another rule of the same sweep narrows the extension to a copy.
        bool valueIsZeroAbove(const Context& ctx, const uint32_t valueId, const uint32_t bits, SmallVector<MicroInstrRef, 8>& outProof, const uint32_t depth)
        {
            if (depth >= 4)
                return false;
            const MicroSsaState::ValueInfo* value = ctx.ssa->valueInfo(valueId);
            if (!value || value->isPhi())
                return false;
            const MicroInstr* inst = ctx.storage->ptr(value->instRef);
            if (!inst)
                return false;
            const MicroInstrOperand* ops = inst->ops(*ctx.operands);
            if (!ops)
                return false;
            outProof.push_back(value->instRef);
            const auto widensTo32 = [bits](const MicroOpBits dstBits, const MicroOpBits srcBits) {
                return (dstBits == MicroOpBits::B32 || dstBits == MicroOpBits::B64) && getNumBits(srcBits) <= bits;
            };
            switch (inst->op)
            {
                case MicroInstrOpcode::LoadZeroExtRegMem:
                case MicroInstrOpcode::LoadZeroExtRegReg:
                    return ops[0].reg == value->reg && widensTo32(ops[2].opBits, ops[3].opBits);
                case MicroInstrOpcode::LoadZeroExtAmcRegMem:
                    return ops[0].reg == value->reg && widensTo32(ops[3].opBits, ops[4].opBits);
                case MicroInstrOpcode::LoadRegReg:
                {
                    if (ops[2].opBits != MicroOpBits::B64 || !ops[1].reg.isVirtualInt())
                        return false;
                    const auto source = ctx.ssa->reachingDef(ops[1].reg, value->instRef);
                    return source.valid() && valueIsZeroAbove(ctx, source.valueId, bits, outProof, depth + 1);
                }
                default:
                    return false;
            }
        }

        // `shr s, n, b8 ; zext d, s, b64 <- b8` on a byte that a zero-extending load produced:
        // the register above the byte is already clear, so the shift runs at 32 bits, writes the
        // whole register and the extension is a copy. This is how `token >> 4` lowers.
        bool tryWidenNarrowShiftBeforeExtend(Context& ctx, const MicroInstrRef ref, const MicroReg dst, const MicroReg src, const MicroOpBits srcBits, const MicroSsaState::ReachingDef& reaching)
        {
            if (reaching.isPhi || !reaching.inst || (srcBits != MicroOpBits::B8 && srcBits != MicroOpBits::B16))
                return false;
            const MicroInstrOperand* shiftOps = reaching.inst->ops(*ctx.operands);
            if (reaching.inst->op != MicroInstrOpcode::OpBinaryRegImm || !shiftOps || shiftOps[0].reg != src || shiftOps[1].opBits != srcBits ||
                shiftOps[2].microOp != MicroOp::ShiftRight || shiftOps[3].hasWideImmediateValue() || shiftOps[3].valueU64 >= getNumBits(srcBits))
                return false;
            const MicroSsaState::ReachingDef input = ctx.ssa->reachingDef(src, reaching.instRef);
            SmallVector<MicroInstrRef, 8>    claims;
            if (!input.valid() || !valueIsZeroAbove(ctx, input.valueId, getNumBits(srcBits), claims, 0))
                return false;
            claims.push_back(ref);
            claims.push_back(reaching.instRef);
            // The loads that prove the clear bits are only pinned, so one that a relocation
            // patches is as good as any other.
            if (!ctx.areCpuFlagsDeadAfter(reaching.instRef) || !ctx.claimAll(std::span<const MicroInstrRef>(claims.data(), claims.size()), true))
                return false;

            MicroInstrOperand wideOps[4];
            for (uint8_t i = 0; i < 4; ++i)
                wideOps[i] = shiftOps[i];
            wideOps[1].opBits = MicroOpBits::B32;
            ctx.emitRewrite(reaching.instRef, MicroInstrOpcode::OpBinaryRegImm, wideOps);
            emitExtendAsCopy(ctx, ref, dst, src);
            return true;
        }
    }

    bool tryDropRedundantZeroExtend(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        // The destination may be a physical register: the extension into the
        // return register of a `u32` function is the one every such function
        // ends with, and a full copy is what the allocator can fold away.
        if (!ops || !ops[0].reg.isAnyInt() || !ops[1].reg.isVirtualInt())
            return false;
        const MicroOpBits dstBits = ops[2].opBits;
        const MicroOpBits srcBits = ops[3].opBits;
        const bool        dword   = dstBits == MicroOpBits::B64 && srcBits == MicroOpBits::B32;
        // A byte or a word widened to 32 or 64 bits is already its own extension
        // when a count of bits wrote the whole register: a count of the bits of a
        // byte, widened to index or to accumulate, needs no movzx.
        const bool narrow = (dstBits == MicroOpBits::B32 || dstBits == MicroOpBits::B64) && (srcBits == MicroOpBits::B8 || srcBits == MicroOpBits::B16);
        if (!dword && !narrow)
            return false;

        const MicroReg dst = ops[0].reg;
        const MicroReg src = ops[1].reg;

        const MicroSsaState::ReachingDef reaching = ctx.ssa->reachingDef(src, ref);
        if (!reaching.valid())
            return false;

        SmallVector<uint32_t> visited;
        if (dword && !valueIsZeroExtended32(ctx, reaching.valueId, visited, 0))
            return false;
        if (narrow && !isWholeRegisterBitCount(ctx, reaching))
            return tryWidenNarrowShiftBeforeExtend(ctx, ref, dst, src, srcBits, reaching);

        // The copy reads the whole register, so the definition that clears it
        // must not be narrowed in the same sweep.
        if (narrow ? !ctx.claimAll({ref, reaching.instRef}) : !ctx.claimAll({ref}))
            return false;

        emitExtendAsCopy(ctx, ref, dst, src);
        return true;
    }

    // A dword whose sign bit is known clear, in a register whose upper half is
    // clear, is already its own sign extension: a count of booleans returned
    // as s32 needs no movsxd, as LLVM drops a sext of a known non-negative value.
    bool tryDropNonNegativeSignExtend(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || !ops[0].reg.isAnyInt() || !ops[1].reg.isVirtualInt() || ops[2].opBits != MicroOpBits::B64 || ops[3].opBits != MicroOpBits::B32)
            return false;

        const MicroSsaState::ReachingDef reaching = ctx.ssa->reachingDef(ops[1].reg, ref);
        if (!reaching.valid())
            return false;

        // The bound covers the whole register, so a value below 2^31 is
        // non-negative and clear above its low dword whatever wrote it: a
        // counter advanced in 64 bits and bounded by its exit test included.
        SmallVector<uint32_t> visited;
        if (valueUpperBound(ctx, reaching.valueId, visited, 0) > 0x7FFFFFFFu)
            return false;

        if (!ctx.claimAll({ref}))
            return false;
        emitExtendAsCopy(ctx, ref, ops[0].reg, ops[1].reg);
        return true;
    }

    // `movsxd r, (lea r32, [x + d])` with `x` bounded so that `x + d` stays in
    // the signed dword range is `lea r, [x + d]`: `g_A[i - 1]` behind a counter
    // advanced in 64 bits takes the qword form, which the address then absorbs
    // as a displacement, as gcc reads `-4(%r9,%rdx,4)`. The sum may be negative:
    // `0 - 1` sign-extends to the same -1 the qword form computes.
    bool tryWidenBoundedSignedOffset(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || !ops[0].reg.isAnyInt() || !ops[1].reg.isVirtualInt() || ops[2].opBits != MicroOpBits::B64 || ops[3].opBits != MicroOpBits::B32)
            return false;

        const MicroSsaState::ReachingDef reaching = ctx.ssa->reachingDef(ops[1].reg, ref);
        if (!reaching.valid())
            return false;
        const MicroSsaState::ValueInfo* value = ctx.ssa->valueInfo(reaching.valueId);
        if (!value || value->isPhi())
            return false;
        const MicroInstr* def = ctx.storage->ptr(value->instRef);
        if (!def || def->op != MicroInstrOpcode::LoadAddrRegMem)
            return false;
        const MicroInstrOperand* defOps = def->ops(*ctx.operands);
        if (!defOps || defOps[0].reg != ops[1].reg || defOps[2].opBits != MicroOpBits::B32 || !defOps[1].reg.isVirtualInt() || defOps[3].hasWideImmediateValue())
            return false;

        const auto displacement = static_cast<int64_t>(defOps[3].valueU64);
        if (displacement < -0x80000000LL || displacement > 0x7FFFFFFFLL)
            return false;

        // The base must still hold, at the extension, the value the sum read.
        const MicroReg                   base    = defOps[1].reg;
        const MicroSsaState::ReachingDef atSum   = ctx.ssa->reachingDef(base, value->instRef);
        const MicroSsaState::ReachingDef atWiden = ctx.ssa->reachingDef(base, ref);
        if (!atSum.valid() || !atWiden.valid() || atSum.valueId != atWiden.valueId)
            return false;

        // The bound covers the whole register, so the base is its own dword.
        SmallVector<uint32_t> visited;
        const uint64_t        bound = valueUpperBound(ctx, atSum.valueId, visited, 0);
        if (bound > 0x7FFFFFFFu || static_cast<int64_t>(bound) + displacement > 0x7FFFFFFFLL)
            return false;

        if (!ctx.claimAll({ref}))
            return false;

        MicroInstrOperand leaOps[4];
        leaOps[0].reg      = ops[0].reg;
        leaOps[1].reg      = base;
        leaOps[2].opBits   = MicroOpBits::B64;
        leaOps[3].valueU64 = defOps[3].valueU64;
        ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrRegMem, leaOps);
        return true;
    }

    // An unsigned division by a constant of a dividend with a known bound,
    // held in a register whose upper half is clear, needs only a multiply by
    // a dword constant and a shift, as LLVM picks the magic number from the
    // dividend's known bits: `(a * x + b * y) / 255` takes
    // `imul r, r, 16843010; shr r, 32`. With M = ceil(2^k / d) and
    // e = M * d - 2^k, `x * M >> k` is `x / d` for every x with x * e < 2^k.
    // The divisor may still sit in a register the first sweep has not folded.
    //
    // A remainder takes the same quotient in a fresh register and subtracts it
    // multiplied back: `(h * 31 + byte) % 1000003` around a hash loop becomes
    // three multiplies and a shift instead of a 64-bit multiply-high and its
    // fixup, the chain every trip waits on.
    bool tryDivideBoundedByConstant(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops)
            return false;
        const bool        immediate = inst.op == MicroInstrOpcode::OpBinaryRegImm;
        const MicroOpBits bits      = immediate ? ops[1].opBits : ops[2].opBits;
        const MicroOp     op        = immediate ? ops[2].microOp : ops[3].microOp;
        const bool        remainder = op == MicroOp::ModuloUnsigned;
        if ((op != MicroOp::DivideUnsigned && !remainder) || !ops[0].reg.isVirtualInt() || (bits != MicroOpBits::B32 && bits != MicroOpBits::B64))
            return false;

        uint64_t divisor = 0;
        if (immediate)
        {
            if (ops[3].hasWideImmediateValue())
                return false;
            divisor = ops[3].valueU64;
        }
        else if (ops[1].reg == ops[0].reg || !regConstant(ctx, ops[1].reg, ref, divisor))
        {
            return false;
        }
        divisor &= getBitsMask(bits);
        // The remainder multiplies the quotient back by the divisor as a
        // sign-extended dword immediate.
        if (divisor < 3 || std::has_single_bit(divisor) || divisor > (remainder ? 0x7FFFFFFFu : 0xFFFFFFFFu))
            return false;

        const MicroSsaState::ReachingDef reaching = ctx.ssa->reachingDef(ops[0].reg, ref);
        if (!reaching.valid())
            return false;
        // The bound is on the whole register: a qword dividend below 2^32 has
        // a clear upper half whatever defines it. A dword one is read on its
        // low half, so the definitions must clear the other one as well.
        SmallVector<uint32_t> visited;
        if (bits == MicroOpBits::B32 && !valueIsZeroExtended32(ctx, reaching.valueId, visited, 0))
            return false;
        visited.clear();
        const uint64_t bound = valueUpperBound(ctx, reaching.valueId, visited, 0);
        if (bound > 0xFFFFFFFFu)
            return false;

        uint32_t shift      = 0;
        uint64_t multiplier = 0;
        for (uint32_t k = 32; k < 64; ++k)
        {
            const uint64_t power     = 1ULL << k;
            const uint64_t candidate = power / divisor + (power % divisor ? 1 : 0);
            if (candidate > 0x7FFFFFFFu)
                break;
            const uint64_t error = candidate * divisor - power;
            if (error * bound < power)
            {
                shift      = k;
                multiplier = candidate;
                break;
            }
        }
        if (!shift)
            return false;

        if (!ctx.areCpuFlagsDeadAfter(ref))
            return false;
        if (remainder)
        {
            if (!ctx.ensureAvailableVirtualIntReg())
                return false;
        }
        if (!claimWithZeroExtendDefinitions(ctx, ref, reaching.valueId))
            return false;

        const MicroReg dividend = ops[0].reg;
        const MicroReg quotient = remainder ? MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++) : dividend;
        if (remainder)
        {
            MicroInstrOperand copyOps[3];
            copyOps[0].reg    = quotient;
            copyOps[1].reg    = dividend;
            copyOps[2].opBits = MicroOpBits::B64;
            ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadRegReg, copyOps);
        }

        MicroInstrOperand mulOps[4];
        mulOps[0].reg     = quotient;
        mulOps[1].opBits  = MicroOpBits::B64;
        mulOps[2].microOp = MicroOp::MultiplySigned;
        mulOps[3].setImmediateValue(ApInt(multiplier, 64));
        ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegImm, mulOps);

        MicroInstrOperand shiftOps[4];
        shiftOps[0].reg     = quotient;
        shiftOps[1].opBits  = MicroOpBits::B64;
        shiftOps[2].microOp = MicroOp::ShiftRight;
        shiftOps[3].setImmediateValue(ApInt(shift, 64));
        if (!remainder)
        {
            ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegImm, shiftOps);
            return true;
        }
        ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegImm, shiftOps);

        // The product of the quotient and the divisor never passes the
        // dividend, so the difference keeps the upper half clear.
        MicroInstrOperand backOps[4];
        backOps[0].reg     = quotient;
        backOps[1].opBits  = MicroOpBits::B64;
        backOps[2].microOp = MicroOp::MultiplySigned;
        backOps[3].setImmediateValue(ApInt(divisor, 64));
        ctx.emitInsertBefore(ref, MicroInstrOpcode::OpBinaryRegImm, backOps);

        MicroInstrOperand subOps[4];
        subOps[0].reg     = dividend;
        subOps[1].reg     = quotient;
        subOps[2].opBits  = MicroOpBits::B64;
        subOps[3].microOp = MicroOp::Subtract;
        ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegReg, subOps);
        return true;
    }

    // A remainder and a quotient of the same operands need one division: the
    // remainder is the dividend less the quotient multiplied back. The digit
    // loop of `StrConv.convertInt` takes `v % base` and then `v /= base`, and
    // paid two `div`s per digit for it, where gcc and clang issue one. A
    // division later in the same block, of the same dividend and divisor
    // values, moves up to the remainder and leaves a copy of its quotient
    // behind; an earlier one whose quotient still holds is reused as is.
    // Truncating division keeps `x - (x / y) * y == x % y` in both
    // signednesses, and the division that remains traps where the remainder
    // did on a zero divisor. A signed operation carries its own guard against
    // `MIN / -1`, which ends the block, so a signed pair meets here only once
    // range facts have dropped both guards. A constant divisor pairs the same
    // way once it is an immediate: each operation would otherwise become its
    // own multiply by the reciprocal, and a positive constant needs no guard,
    // so `i % W` and `i / W` meet in one block in both signednesses. A power
    // of two is left alone, as its remainder is a mask.
    bool tryPairRemainderWithDivision(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops)
            return false;
        const bool        byImmediate = inst.op == MicroInstrOpcode::OpBinaryRegImm;
        const MicroOp     op          = ops[byImmediate ? 2 : 3].microOp;
        const MicroOpBits bits        = ops[byImmediate ? 1 : 2].opBits;
        if ((op != MicroOp::ModuloUnsigned && op != MicroOp::ModuloSigned) || (bits != MicroOpBits::B32 && bits != MicroOpBits::B64))
            return false;
        const MicroReg dividend = ops[0].reg;
        const MicroReg divisor  = byImmediate ? MicroReg::invalid() : ops[1].reg;
        uint64_t       constant = 0;
        if (byImmediate)
        {
            if (!dividend.isVirtualInt() || ops[3].hasWideImmediateValue())
                return false;
            constant = ops[3].valueU64 & getBitsMask(bits);
            // The product back is a sign-extended dword immediate.
            if (constant <= 1 || constant > 0x7FFFFFFF || std::has_single_bit(constant))
                return false;
        }
        else
        {
            if (!dividend.isVirtualInt() || !divisor.isVirtualInt() || dividend == divisor)
                return false;
            // A constant register is folded into the immediate form first.
            if (regConstant(ctx, divisor, ref, constant))
                return false;
        }

        // The value a register holds at `at`, through the copies the lowering
        // puts in front of each operation: every operand is copied anew, and a
        // divisor may be widened by a dword copy. Two dword copies of one value
        // hold the same zero-extended value whatever its upper half was, so a
        // dword copy is followed and remembered in the key's top bit.
        constexpr uint64_t K_DWORD_COPY = 1ULL << 32;
        constexpr uint64_t K_NO_VALUE   = ~0ULL;
        const auto         rootValue    = [&](MicroReg reg, MicroInstrRef at) -> uint64_t {
            uint64_t dwordCopy = 0;
            uint32_t valueId   = MicroSsaState::K_INVALID_VALUE;
            for (uint32_t hop = 0; hop < 8; ++hop)
            {
                const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(reg, at);
                if (!def.valid())
                    return K_NO_VALUE;
                valueId = def.valueId;
                if (def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::LoadRegReg)
                    break;
                const MicroInstrOperand* copyOps = def.inst->ops(*ctx.operands);
                if (!copyOps || !copyOps[1].reg.isVirtualInt() || copyOps[1].reg == copyOps[0].reg ||
                    (copyOps[2].opBits != MicroOpBits::B64 && copyOps[2].opBits != MicroOpBits::B32))
                    break;
                if (copyOps[2].opBits == MicroOpBits::B32)
                    dwordCopy = K_DWORD_COPY;
                reg = copyOps[1].reg;
                at  = def.instRef;
            }
            return valueId | dwordCopy;
        };

        const uint64_t dividendValue = rootValue(dividend, ref);
        const uint64_t divisorValue  = byImmediate ? 0 : rootValue(divisor, ref);
        if (dividendValue == K_NO_VALUE || divisorValue == K_NO_VALUE)
            return false;
        const MicroOp divideOp = op == MicroOp::ModuloUnsigned ? MicroOp::DivideUnsigned : MicroOp::DivideSigned;

        // Whether a division at `at` divides the same values in the same width.
        const auto dividesSameValues = [&](const MicroInstrRef at, const MicroInstr& candidate) -> const MicroInstrOperand* {
            if (candidate.op != inst.op)
                return nullptr;
            const MicroInstrOperand* candidateOps = candidate.ops(*ctx.operands);
            if (!candidateOps || !candidateOps[0].reg.isVirtualInt())
                return nullptr;
            if (byImmediate)
            {
                if (candidateOps[2].microOp != divideOp || candidateOps[1].opBits != bits || candidateOps[3].hasWideImmediateValue() ||
                    (candidateOps[3].valueU64 & getBitsMask(bits)) != constant)
                    return nullptr;
            }
            else if (candidateOps[3].microOp != divideOp || candidateOps[2].opBits != bits || candidateOps[0].reg == candidateOps[1].reg ||
                     rootValue(candidateOps[1].reg, at) != divisorValue)
                return nullptr;
            if (rootValue(candidateOps[0].reg, at) != dividendValue)
                return nullptr;
            return candidateOps;
        };

        // An earlier division of the block whose quotient still holds here.
        MicroReg quotient = MicroReg::invalid();
        {
            MicroStorage::ConstIterator it{ctx.storage, ref};
            --it;
            for (uint32_t steps = 0; it.current.isValid() && steps < 64 && !MicroPassHelpers::endsStraightLine(*it); --it, ++steps)
            {
                const MicroInstrOperand* divideOps = dividesSameValues(it.current, *it);
                if (!divideOps)
                    continue;
                const MicroReg                   candidate = divideOps[0].reg;
                const MicroSsaState::ReachingDef held      = ctx.ssa->reachingDef(candidate, ref);
                if (held.valid() && !held.isPhi && held.instRef == it.current && candidate != dividend)
                    quotient = candidate;
                break;
            }
        }

        MicroInstrRef laterRef = MicroInstrRef::invalid();
        MicroReg      laterDst = MicroReg::invalid();
        if (!quotient.isValid())
        {
            MicroStorage::ConstIterator it{ctx.storage, ref};
            ++it;
            for (uint32_t steps = 0; it.current.isValid() && steps < 64 && !MicroPassHelpers::endsStraightLine(*it); ++it, ++steps)
            {
                const MicroInstrOperand* divideOps = dividesSameValues(it.current, *it);
                if (!divideOps)
                    continue;
                laterRef = it.current;
                laterDst = divideOps[0].reg;
                break;
            }
            if (!laterRef.isValid() || ctx.isClaimed(laterRef) || ctx.isRelocated(laterRef))
                return false;
        }

        // The quotient, when none is reused, and the product back.
        ctx.ensureVirtualIndices();
        if (ctx.nextVirtualIntRegIndex + 2 >= MicroReg::K_MAX_INDEX)
            return false;
        if (laterRef.isValid() ? !ctx.claimAll({ref, laterRef}) : !ctx.claimAll({ref}))
            return false;

        const MicroOpBits copyBits = MicroOpBits::B64;
        if (!quotient.isValid())
        {
            quotient = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
            MicroInstrOperand copyOps[3];
            copyOps[0].reg    = quotient;
            copyOps[1].reg    = dividend;
            copyOps[2].opBits = copyBits;
            ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadRegReg, copyOps);

            MicroInstrOperand divideOps[4];
            divideOps[0].reg = quotient;
            if (byImmediate)
            {
                divideOps[1].opBits  = bits;
                divideOps[2].microOp = divideOp;
                divideOps[3].setImmediateValue(ApInt(constant, getNumBits(bits)));
            }
            else
            {
                divideOps[1].reg     = divisor;
                divideOps[2].opBits  = bits;
                divideOps[3].microOp = divideOp;
            }
            ctx.emitInsertBefore(ref, inst.op, divideOps);

            MicroInstrOperand takeOps[3];
            takeOps[0].reg    = laterDst;
            takeOps[1].reg    = quotient;
            takeOps[2].opBits = copyBits;
            ctx.emitRewrite(laterRef, MicroInstrOpcode::LoadRegReg, takeOps);
        }

        const MicroReg    product = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
        MicroInstrOperand productCopyOps[3];
        productCopyOps[0].reg    = product;
        productCopyOps[1].reg    = quotient;
        productCopyOps[2].opBits = copyBits;
        ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadRegReg, productCopyOps);

        MicroInstrOperand mulOps[4];
        mulOps[0].reg = product;
        if (byImmediate)
        {
            mulOps[1].opBits  = bits;
            mulOps[2].microOp = MicroOp::MultiplySigned;
            mulOps[3].setImmediateValue(ApInt(constant, getNumBits(bits)));
        }
        else
        {
            mulOps[1].reg     = divisor;
            mulOps[2].opBits  = bits;
            mulOps[3].microOp = MicroOp::MultiplySigned;
        }
        ctx.emitInsertBefore(ref, inst.op, mulOps);

        MicroInstrOperand subOps[4];
        subOps[0].reg     = dividend;
        subOps[1].reg     = product;
        subOps[2].opBits  = bits;
        subOps[3].microOp = MicroOp::Subtract;
        ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegReg, subOps);
        return true;
    }

    bool tryNarrowMaskedArithmetic(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!isDwordToQwordExtend(ops))
            return false;

        const MicroReg dst = ops[0].reg;
        const MicroReg src = ops[1].reg;

        const MicroSsaState::ReachingDef reaching = ctx.ssa->reachingDef(src, ref);
        if (!reaching.isInstruction() || ctx.isClaimed(reaching.instRef))
            return false;

        const MicroInstr&        def    = *reaching.inst;
        const MicroInstrOperand* defOps = def.ops(*ctx.operands);
        if (!defOps || defOps[0].reg != src)
            return false;

        // A memory operand narrows with the operation: the low four bytes of
        // the word are the low 32 bits of the value.
        uint8_t bitsSlot = 0;
        uint8_t immSlot  = 0;
        MicroOp op       = MicroOp::Add;
        switch (def.op)
        {
            case MicroInstrOpcode::OpBinaryRegReg:
            case MicroInstrOpcode::OpBinaryRegMem:
                bitsSlot = 2;
                op       = defOps[3].microOp;
                break;
            case MicroInstrOpcode::OpBinaryRegImm:
                bitsSlot = 1;
                immSlot  = 3;
                op       = defOps[2].microOp;
                break;
            default:
                return false;
        }

        if (defOps[bitsSlot].opBits != MicroOpBits::B64 || !lowBitsDependOnLowBits(op))
            return false;

        // Every other reader of the result wants its upper half.
        if (singleDirectInstructionUse(*ctx.ssa, reaching.valueId) != ref)
            return false;

        // The narrower operation sets the flags at 32 bits.
        if (!ctx.areCpuFlagsDeadAfter(reaching.instRef))
            return false;

        if (!ctx.claimAll({reaching.instRef, ref}))
            return false;

        MicroInstrOperand narrowOps[Action::K_MAX_OPS] = {};
        for (uint8_t i = 0; i < def.numOperands; ++i)
            narrowOps[i] = defOps[i];
        narrowOps[bitsSlot].opBits = MicroOpBits::B32;
        if (immSlot)
            narrowOps[immSlot].valueU64 &= 0xFFFFFFFFu;
        ctx.emitRewrite(reaching.instRef, def.op, std::span{narrowOps, def.numOperands});

        emitExtendAsCopy(ctx, ref, dst, src);
        return true;
    }

    // A byte or word masked by a constant of its width, then widened, is the
    // same mask applied at 32 bits: the bits above the byte are cleared by the
    // mask instead of the extension, as LLVM's `zext(and x, C)` becomes
    // `and (zext x), C`. `popcount`-style `(x >> i) & 1` sums lose a move per
    // bit.
    bool tryWidenMaskedNarrowValue(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || !ops[0].reg.isVirtualInt() || !ops[1].reg.isVirtualInt() || getNumBits(ops[2].opBits) < 32 ||
            (ops[3].opBits != MicroOpBits::B8 && ops[3].opBits != MicroOpBits::B16))
            return false;

        const MicroReg dst = ops[0].reg;
        const MicroReg src = ops[1].reg;

        const MicroSsaState::ReachingDef reaching = ctx.ssa->reachingDef(src, ref);
        if (!reaching.isInstruction() || ctx.isClaimed(reaching.instRef) ||
            reaching.inst->op != MicroInstrOpcode::OpBinaryRegImm)
            return false;

        const MicroInstrOperand* andOps = reaching.inst->ops(*ctx.operands);
        if (!andOps || andOps[0].reg != src || andOps[1].opBits != ops[3].opBits || andOps[2].microOp != MicroOp::And ||
            andOps[3].hasWideImmediateValue() || (andOps[3].valueU64 & ~getBitsMask(ops[3].opBits)) != 0)
            return false;

        if (singleDirectInstructionUse(*ctx.ssa, reaching.valueId) != ref)
            return false;

        // The wider mask sets the sign flag from another bit.
        if (!ctx.areCpuFlagsDeadAfter(reaching.instRef))
            return false;

        if (!ctx.claimAll({reaching.instRef, ref}))
            return false;

        MicroInstrOperand wideOps[4];
        for (uint8_t i = 0; i < 4; ++i)
            wideOps[i] = andOps[i];
        wideOps[1].opBits = MicroOpBits::B32;
        wideOps[3].setImmediateValue(ApInt(andOps[3].valueU64, 32));
        ctx.emitRewrite(reaching.instRef, MicroInstrOpcode::OpBinaryRegImm, wideOps);

        emitExtendAsCopy(ctx, ref, dst, src);
        return true;
    }
}

SWC_END_NAMESPACE();
