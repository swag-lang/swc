#include "pch.h"
#include "Backend/Encoder/Immediate.X64.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/Passes/Pass.PreRAPeephole.Internal.h"

SWC_BEGIN_NAMESPACE();

namespace PreRaPeephole
{
    namespace
    {
        bool isEncodableAmcScale(const uint64_t scale)
        {
            return scale == 1 || scale == 2 || scale == 4 || scale == 8;
        }

        // An address can remain live through a short conversion chain before
        // its store. Keep the search bounded while covering that straight line.
        using MicroOptimizationLimits::PreRAPeepholeAddressForward::K_MAX_ADDR_FORWARD_COPIES;

        // The first reader of the address on the straight line after its
        // definition - the candidate consumer for the lea. Folding the lea into
        // that consumer (rewriting it to base+index, leaving the lea for any
        // other uses) is sound as long as base/index hold the same value there.
        // Lowering materializes every operand address before the loads
        // (`lea a; lea b; load [a]; load [b]`), so the walk crosses copies and
        // any other instruction that neither reads the address nor writes
        // addrReg/base/index; it bails at a label, a jump, a call or a return,
        // at an instruction another rule already claimed, and after the budget.
        // The crossed instructions are returned so the caller can claim them:
        // a rule rewriting one of them in the same sweep (retargeting a
        // producer onto an input, say) would break the equality this relies on.
        // What one instruction does to a forwarded address: whether it reads
        // the address register, and whether it writes that register or one of
        // the inputs the address was computed from.
        struct AddressEffect
        {
            bool readsAddr    = false;
            bool changesInput = false;
        };

        AddressEffect addressEffectOf(const Context& ctx, const MicroInstr& inst, MicroReg addrReg, MicroReg inputA, MicroReg inputB)
        {
            AddressEffect        effect;
            const MicroInstrDef& info = MicroInstr::info(inst.op);
            if (ctx.encoder && info.flags.has(MicroInstrFlagsE::EncoderRegUseDef))
            {
                const MicroInstrUseDef useDef = inst.collectUseDef(*ctx.operands, ctx.encoder);
                effect.readsAddr              = std::ranges::find(useDef.uses, addrReg) != useDef.uses.end();
                for (const MicroReg def : useDef.defs)
                    effect.changesInput |= def == addrReg || def == inputA || (inputB.isValid() && def == inputB);
            }
            else if (const MicroInstrOperand* ops = inst.ops(*ctx.operands))
            {
                const auto modes = info.resolvedRegModes(ops);
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if (modes[i] == MicroInstrRegMode::None)
                        continue;
                    const MicroReg reg = ops[i].reg;
                    if (modes[i] == MicroInstrRegMode::Use || modes[i] == MicroInstrRegMode::UseDef)
                        effect.readsAddr |= reg == addrReg;
                    if (modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef)
                        effect.changesInput |= reg == addrReg || reg == inputA || (inputB.isValid() && reg == inputB);
                }
            }
            return effect;
        }

        // `ioSteps` counts the instructions walked since the definition, the
        // readers already rewritten included: the reach of one address is
        // bounded from its definition, however many readers take it.
        MicroInstrRef skipCopiesToConsumer(const Context& ctx, MicroInstrRef fromRef, MicroReg addrReg, MicroReg inputA, MicroReg inputB, SmallVector<MicroInstrRef, K_MAX_ADDR_FORWARD_COPIES>& outCrossed, uint32_t& ioSteps)
        {
            outCrossed.clear();
            auto walker = MicroStorage::Iterator{ctx.storage, fromRef};
            ++walker;
            for (; ioSteps < K_MAX_ADDR_FORWARD_COPIES && walker.current.isValid(); ++ioSteps)
            {
                const MicroInstrRef cur = walker.current;
                const MicroInstr*   w   = &*walker;
                if (ctx.isClaimed(cur))
                    return MicroInstrRef::invalid();

                const MicroInstrDef& info = MicroInstr::info(w->op);
                if (w->op == MicroInstrOpcode::Label || info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                    info.flags.has(MicroInstrFlagsE::JumpInstruction) || info.flags.has(MicroInstrFlagsE::TerminatorInstruction))
                    return MicroInstrRef::invalid();

                const AddressEffect effect = addressEffectOf(ctx, *w, addrReg, inputA, inputB);
                if (w->op != MicroInstrOpcode::LoadRegReg && effect.readsAddr)
                {
                    ++ioSteps;
                    return cur; // candidate consumer.
                }

                if (effect.changesInput)
                    return MicroInstrRef::invalid(); // an addressing input changed.

                outCrossed.push_back(cur);
                ++walker;
            }
            return MicroInstrRef::invalid();
        }

        bool claimConsumerAndCrossed(Context& ctx, MicroInstrRef consumerRef, std::span<const MicroInstrRef> crossed)
        {
            if (!ctx.claimAll({consumerRef}))
                return false;
            for (const MicroInstrRef ref : crossed)
                ctx.claimed.insert(ref.get());
            return true;
        }

        struct ConsumerRewrite
        {
            MicroInstrOpcode  newOp                  = MicroInstrOpcode::Nop;
            uint8_t           numOps                 = 0;
            MicroInstrOperand ops[Action::K_MAX_OPS] = {};
            bool              allocOps               = false;
        };

        void copyOperands(ConsumerRewrite& out, const MicroInstr& consumer, const MicroInstrOperand* ops)
        {
            out.newOp  = consumer.op;
            out.numOps = consumer.numOperands;
            for (uint8_t idx = 0; idx < consumer.numOperands; ++idx)
                out.ops[idx] = ops[idx];
        }

        // A forwarded displacement adds to the reader's own and must still fit
        // the signed 32 bits an x86-64 address encodes; otherwise the reader stays.
        bool buildAddrRewrite(ConsumerRewrite& out, const MicroInstr& consumer, const MicroInstrOperand* ops, MicroReg addrReg, MicroReg baseReg, uint64_t addrOff)
        {
            if (!ops)
                return false;

            if (addrOff == 0)
            {
                Action substitute;
                if (buildUseOnlyRegRewrite(substitute, consumer, ops, addrReg, baseReg))
                {
                    out.newOp  = substitute.newOp;
                    out.numOps = substitute.numOps;
                    for (uint8_t idx = 0; idx < substitute.numOps; ++idx)
                        out.ops[idx] = substitute.ops[idx];
                    return true;
                }
            }

            switch (consumer.op)
            {
                case MicroInstrOpcode::LoadRegReg:
                    if (ops[1].reg == addrReg)
                    {
                        out.newOp           = MicroInstrOpcode::LoadAddrRegMem;
                        out.numOps          = 4;
                        out.allocOps        = true;
                        out.ops[0].reg      = ops[0].reg;
                        out.ops[1].reg      = baseReg;
                        out.ops[2].opBits   = ops[2].opBits;
                        out.ops[3].valueU64 = addrOff;
                        return true;
                    }
                    return false;

                case MicroInstrOpcode::LoadRegMem:
                case MicroInstrOpcode::LoadVecRegMem:
                case MicroInstrOpcode::VecUnaryRegMem:
                case MicroInstrOpcode::LoadAddrRegMem:
                    if (ops[1].reg == addrReg)
                    {
                        copyOperands(out, consumer, ops);
                        out.ops[1].reg      = baseReg;
                        out.ops[3].valueU64 = ops[3].valueU64 + addrOff;
                        return X64Immediate::canEncodeSigned32(out.ops[3].valueU64);
                    }
                    return false;

                case MicroInstrOpcode::StoreVecMemReg:
                case MicroInstrOpcode::LoadMemReg:
                case MicroInstrOpcode::CmpMemReg:
                case MicroInstrOpcode::OpUnaryMem:
                case MicroInstrOpcode::OpBinaryMemImm:
                    if (ops[0].reg == addrReg)
                    {
                        copyOperands(out, consumer, ops);
                        out.ops[0].reg      = baseReg;
                        out.ops[3].valueU64 = ops[3].valueU64 + addrOff;
                        return X64Immediate::canEncodeSigned32(out.ops[3].valueU64);
                    }
                    return false;

                case MicroInstrOpcode::LoadSignedExtRegMem:
                case MicroInstrOpcode::LoadZeroExtRegMem:
                case MicroInstrOpcode::OpBinaryRegMem:
                    if (ops[1].reg == addrReg)
                    {
                        copyOperands(out, consumer, ops);
                        out.ops[1].reg      = baseReg;
                        out.ops[4].valueU64 = ops[4].valueU64 + addrOff;
                        return X64Immediate::canEncodeSigned32(out.ops[4].valueU64);
                    }
                    return false;

                case MicroInstrOpcode::LoadMemImm:
                case MicroInstrOpcode::CmpMemImm:
                    if (ops[0].reg == addrReg)
                    {
                        copyOperands(out, consumer, ops);
                        out.ops[0].reg      = baseReg;
                        out.ops[2].valueU64 = ops[2].valueU64 + addrOff;
                        return X64Immediate::canEncodeSigned32(out.ops[2].valueU64);
                    }
                    return false;

                case MicroInstrOpcode::OpBinaryMemReg:
                    if (ops[0].reg == addrReg)
                    {
                        copyOperands(out, consumer, ops);
                        out.ops[0].reg      = baseReg;
                        out.ops[4].valueU64 = ops[4].valueU64 + addrOff;
                        return X64Immediate::canEncodeSigned32(out.ops[4].valueU64);
                    }
                    return false;

                case MicroInstrOpcode::LoadAmcRegMem:
                case MicroInstrOpcode::LoadAddrAmcRegMem:
                    if (ops[1].reg == addrReg)
                    {
                        copyOperands(out, consumer, ops);
                        out.ops[1].reg      = baseReg;
                        out.ops[6].valueU64 = ops[6].valueU64 + addrOff;
                        return X64Immediate::canEncodeSigned32(out.ops[6].valueU64);
                    }
                    return false;

                case MicroInstrOpcode::LoadAmcMemReg:
                case MicroInstrOpcode::LoadAmcMemImm:
                    if (ops[0].reg == addrReg)
                    {
                        copyOperands(out, consumer, ops);
                        out.ops[0].reg      = baseReg;
                        out.ops[6].valueU64 = ops[6].valueU64 + addrOff;
                        return X64Immediate::canEncodeSigned32(out.ops[6].valueU64);
                    }
                    return false;

                default:
                    return false;
            }
        }

        // As above, the summed displacement must fit in 32 signed bits.
        bool buildAddrAmcRewrite(ConsumerRewrite& out, const Context& ctx, const MicroInstr& consumer, const MicroInstrOperand* ops, MicroReg addrReg, MicroReg baseReg, MicroReg indexReg, MicroOpBits addrBits, uint64_t scale, uint64_t add)
        {
            if (!ops)
                return false;
            // A constrained base, such as the frame base kept in a persistent
            // register, keeps its constraint when it gains a reader.
            if (hasVirtualForbiddenPhysRegs(ctx, addrReg) || hasVirtualForbiddenPhysRegs(ctx, indexReg))
                return false;

            // The indexed form of a consumer whose register destination stays ops[0].
            const auto setRegDestination = [&](MicroInstrOpcode newOp, uint64_t displacement) {
                out.newOp           = newOp;
                out.numOps          = 8;
                out.allocOps        = true;
                out.ops[0].reg      = ops[0].reg;
                out.ops[1].reg      = baseReg;
                out.ops[2].reg      = indexReg;
                out.ops[3].opBits   = ops[2].opBits;
                out.ops[4].opBits   = addrBits;
                out.ops[5].valueU64 = scale;
                out.ops[6].valueU64 = displacement;
            };

            // The indexed form of a consumer that writes memory from the register in ops[1].
            const auto setMemDestination = [&](MicroInstrOpcode newOp, uint64_t displacement) {
                out.newOp           = newOp;
                out.numOps          = 8;
                out.allocOps        = true;
                out.ops[0].reg      = baseReg;
                out.ops[1].reg      = indexReg;
                out.ops[2].reg      = ops[1].reg;
                out.ops[3].opBits   = addrBits;
                out.ops[4].opBits   = ops[2].opBits;
                out.ops[5].valueU64 = scale;
                out.ops[6].valueU64 = displacement;
            };

            switch (consumer.op)
            {
                case MicroInstrOpcode::LoadRegReg:
                    if (ops[1].reg == addrReg)
                    {
                        setRegDestination(MicroInstrOpcode::LoadAddrAmcRegMem, add);
                        return true;
                    }
                    return false;

                // The vector load takes the same indexed form as the
                // scalar one; the encoder writes the 128-bit move.
                case MicroInstrOpcode::LoadRegMem:
                case MicroInstrOpcode::LoadVecRegMem:
                    if (ops[1].reg == addrReg)
                    {
                        if (!isEncodableAmcScale(scale))
                            return false;
                        setRegDestination(MicroInstrOpcode::LoadAmcRegMem, add + ops[3].valueU64);
                        return X64Immediate::canEncodeSigned32(out.ops[6].valueU64);
                    }
                    return false;

                case MicroInstrOpcode::VecUnaryRegMem:
                    // The memory widening has its indexed form too.
                    if (ops[1].reg == addrReg)
                    {
                        if (!isEncodableAmcScale(scale))
                            return false;
                        setRegDestination(MicroInstrOpcode::VecUnaryAmcRegMem, add + ops[3].valueU64);
                        out.ops[7].microOp = ops[4].microOp;
                        return X64Immediate::canEncodeSigned32(out.ops[6].valueU64);
                    }
                    return false;

                case MicroInstrOpcode::StoreVecMemReg:
                case MicroInstrOpcode::LoadMemReg:
                    if (ops[0].reg == addrReg)
                    {
                        if (!isEncodableAmcScale(scale))
                            return false;
                        setMemDestination(MicroInstrOpcode::LoadAmcMemReg, add + ops[3].valueU64);
                        return X64Immediate::canEncodeSigned32(out.ops[6].valueU64);
                    }
                    return false;

                case MicroInstrOpcode::LoadMemImm:
                    if (ops[0].reg == addrReg)
                    {
                        if (!isEncodableAmcScale(scale))
                            return false;
                        out.newOp           = MicroInstrOpcode::LoadAmcMemImm;
                        out.numOps          = 8;
                        out.allocOps        = true;
                        out.ops[0].reg      = baseReg;
                        out.ops[1].reg      = indexReg;
                        out.ops[3].opBits   = addrBits;
                        out.ops[4].opBits   = ops[1].opBits;
                        out.ops[5].valueU64 = scale;
                        out.ops[6].valueU64 = add + ops[2].valueU64;
                        out.ops[7]          = ops[3];
                        return X64Immediate::canEncodeSigned32(out.ops[6].valueU64);
                    }
                    return false;

                case MicroInstrOpcode::OpBinaryMemReg:
                    if (ops[0].reg == addrReg)
                    {
                        if (!isEncodableAmcScale(scale))
                            return false;
                        // Both memory forms encode these updates with one
                        // register source. Exchange also writes that register,
                        // which the indexed form does not model as a def.
                        const MicroOp op = ops[3].microOp;
                        if (op != MicroOp::Add && op != MicroOp::Subtract && op != MicroOp::And &&
                            op != MicroOp::Or && op != MicroOp::Xor)
                            return false;
                        setMemDestination(MicroInstrOpcode::OpBinaryAmcMemReg, add + ops[4].valueU64);
                        out.ops[7].microOp = ops[3].microOp;
                        return X64Immediate::canEncodeSigned32(out.ops[6].valueU64);
                    }
                    return false;

                // An update of a counter or a flag in place, such as the
                // `counts[byte] += 1` of a histogram, keeps its immediate.
                case MicroInstrOpcode::OpBinaryMemImm:
                    if (ops[0].reg == addrReg)
                    {
                        if (!isEncodableAmcScale(scale))
                            return false;
                        const MicroOp op = ops[2].microOp;
                        if (op != MicroOp::Add && op != MicroOp::Subtract && op != MicroOp::And &&
                            op != MicroOp::Or && op != MicroOp::Xor)
                            return false;
                        // Legalization splits an immediate the instruction cannot
                        // encode only in the plain memory form: keep that form.
                        if (ops[4].hasWideImmediateValue() ||
                            (ops[1].opBits == MicroOpBits::B64 && !X64Immediate::canEncodeSigned32(ops[4].valueU64)))
                            return false;
                        out.newOp           = MicroInstrOpcode::OpBinaryAmcMemImm;
                        out.numOps          = 8;
                        out.allocOps        = true;
                        out.ops[0].reg      = baseReg;
                        out.ops[1].reg      = indexReg;
                        out.ops[2].opBits   = ops[1].opBits;
                        out.ops[3].opBits   = addrBits;
                        out.ops[4].valueU64 = scale;
                        out.ops[5].valueU64 = add + ops[3].valueU64;
                        out.ops[6]          = ops[4];
                        out.ops[7].microOp  = op;
                        return X64Immediate::canEncodeSigned32(out.ops[5].valueU64);
                    }
                    return false;

                case MicroInstrOpcode::OpUnaryMem:
                    if (ops[0].reg == addrReg)
                    {
                        if (!isEncodableAmcScale(scale))
                            return false;
                        const MicroOp op = ops[2].microOp;
                        if (op != MicroOp::Add && op != MicroOp::Subtract && op != MicroOp::BitwiseNot && op != MicroOp::Negate)
                            return false;
                        out.newOp           = MicroInstrOpcode::OpUnaryAmcMem;
                        out.numOps          = 8;
                        out.allocOps        = true;
                        out.ops[0].reg      = baseReg;
                        out.ops[1].reg      = indexReg;
                        out.ops[3].opBits   = addrBits;
                        out.ops[4].opBits   = ops[1].opBits;
                        out.ops[5].valueU64 = scale;
                        out.ops[6].valueU64 = add + ops[3].valueU64;
                        out.ops[7].microOp  = op;
                        return X64Immediate::canEncodeSigned32(out.ops[6].valueU64);
                    }
                    return false;

                case MicroInstrOpcode::LoadAddrRegMem:
                    if (ops[1].reg == addrReg)
                    {
                        setRegDestination(MicroInstrOpcode::LoadAddrAmcRegMem, add + ops[3].valueU64);
                        return X64Immediate::canEncodeSigned32(out.ops[6].valueU64);
                    }
                    return false;

                // A test of an indexed byte or word, such as the `flags[i] == 0`
                // of a sieve, reads memory once instead of after a separate lea.
                // A 64-bit memory compare sign-extends a 32-bit immediate; a wider
                // one keeps the plain form, which legalization splits.
                case MicroInstrOpcode::CmpMemImm:
                    if (ops[0].reg == addrReg)
                    {
                        if (!isEncodableAmcScale(scale) || ops[3].hasWideImmediateValue())
                            return false;
                        if (ops[1].opBits == MicroOpBits::B64 && !X64Immediate::canEncodeSigned32(ops[3].valueU64))
                            return false;
                        out.newOp           = MicroInstrOpcode::CmpAmcImm;
                        out.numOps          = 7;
                        out.allocOps        = true;
                        out.ops[0].reg      = baseReg;
                        out.ops[1].reg      = indexReg;
                        out.ops[2].opBits   = ops[1].opBits;
                        out.ops[3].opBits   = addrBits;
                        out.ops[4].valueU64 = scale;
                        out.ops[5].valueU64 = add + ops[2].valueU64;
                        out.ops[6]          = ops[3];
                        return X64Immediate::canEncodeSigned32(out.ops[5].valueU64);
                    }
                    return false;

                case MicroInstrOpcode::CmpMemReg:
                    if (ops[0].reg == addrReg && ops[1].reg != addrReg && ops[1].reg.isAnyInt())
                    {
                        if (!isEncodableAmcScale(scale))
                            return false;
                        out.newOp           = MicroInstrOpcode::CmpAmcReg;
                        out.numOps          = 7;
                        out.allocOps        = true;
                        out.ops[0].reg      = baseReg;
                        out.ops[1].reg      = indexReg;
                        out.ops[2].reg      = ops[1].reg;
                        out.ops[3].opBits   = addrBits;
                        out.ops[4].opBits   = ops[2].opBits;
                        out.ops[5].valueU64 = scale;
                        out.ops[6].valueU64 = add + ops[3].valueU64;
                        return X64Immediate::canEncodeSigned32(out.ops[6].valueU64);
                    }
                    return false;

                default:
                    return false;
            }
        }
    }

    bool tryForwardLoadAddr(Context& ctx, const MicroInstrRef defRef, const MicroInstr& defInst)
    {
        if (defInst.op != MicroInstrOpcode::LoadAddrRegMem || ctx.isClaimed(defRef))
            return false;

        const MicroInstrOperand* defOps = defInst.ops(*ctx.operands);
        // Folding a truncated address into a memory operand would restore
        // discarded high bits and could access a different cell.
        if (!defOps || defOps[2].opBits != MicroOpBits::B64)
            return false;

        const MicroReg addrReg = defOps[0].reg;
        const MicroReg baseReg = defOps[1].reg;
        if (!addrReg.isVirtualInt() || !baseReg.isAnyInt())
            return false;
        if (hasVirtualForbiddenPhysRegs(ctx, addrReg) || hasVirtualForbiddenPhysRegs(ctx, baseReg))
            return false;

        // `lea r, [r + C]` steps a pointer in place. Its base is the value
        // before the step, which no consumer can read any more: forwarding it
        // would add the step to an address that already holds it, once per
        // sweep, and the loop would never settle.
        if (addrReg == baseReg)
            return false;

        // Every reader on the straight line takes the address in this run. One
        // reader a run costs a sweep of the whole optimization loop per reader,
        // and an unrolled loop leaves as many readers as it had trips.
        SmallVector<MicroInstrRef, K_MAX_ADDR_FORWARD_COPIES> crossed;
        bool                                                  forwarded = false;
        uint32_t                                              steps     = 0;
        for (MicroInstrRef fromRef = defRef;;)
        {
            const MicroInstrRef consumerRef = skipCopiesToConsumer(ctx, fromRef, addrReg, baseReg, MicroReg::invalid(), crossed, steps);
            if (!consumerRef.isValid() || ctx.isClaimed(consumerRef))
                break;

            const MicroInstr* consumer = ctx.instruction(consumerRef);
            if (!consumer)
                break;

            // An indexed access stays inside the object its base points at,
            // which is how scalar promotion bounds it: the displacement may
            // carry a constant moved out of the index, `[a + i*8 - 8]` for
            // `a[i - 1]`. A frame address displaced from its base can point at
            // another frame object than that base, and forwarding it would
            // leave the indexed access anchored on the wrong object.
            MicroPassHelpers::AmcLayout indexedLayout;
            if (defOps[3].valueU64 && MicroPassHelpers::amcLayoutFor(indexedLayout, consumer->op) && ctx.isFrameDerived(baseReg))
                break;

            ConsumerRewrite rewrite;
            if (!buildAddrRewrite(rewrite, *consumer, ctx.operandsFor(consumerRef), addrReg, baseReg, defOps[3].valueU64))
                break;

            if (!claimConsumerAndCrossed(ctx, consumerRef, crossed))
                break;

            const std::span rewrittenOps(rewrite.ops, rewrite.numOps);
            ctx.emitRewrite(consumerRef, rewrite.newOp, rewrittenOps, rewrite.allocOps);
            forwarded = true;

            // A reader that also writes the base ends the line for the rest.
            if (addressEffectOf(ctx, *consumer, addrReg, baseReg, MicroReg::invalid()).changesInput)
                break;
            fromRef = consumerRef;
        }

        return forwarded;
    }

    // `lea r, [s]` is `mov r, s`, which the copy passes then fold away; the
    // lea form stays opaque to them.
    bool tryFoldZeroDisplacementLoadAddr(Context& ctx, const MicroInstrRef defRef, const MicroInstr& defInst)
    {
        if (defInst.op != MicroInstrOpcode::LoadAddrRegMem || ctx.isClaimed(defRef))
            return false;

        const MicroInstrOperand* defOps = defInst.ops(*ctx.operands);
        if (!defOps || defOps[3].valueU64 != 0 || defOps[2].opBits != MicroOpBits::B64)
            return false;
        if (!defOps[0].reg.isVirtualInt() || !defOps[1].reg.isVirtualInt() || defOps[0].reg == defOps[1].reg)
            return false;
        if (!ctx.claimAll({defRef}))
            return false;

        MicroInstrOperand ops[3];
        ops[0].reg    = defOps[0].reg;
        ops[1].reg    = defOps[1].reg;
        ops[2].opBits = MicroOpBits::B64;
        ctx.emitRewrite(defRef, MicroInstrOpcode::LoadRegReg, std::span<const MicroInstrOperand>(ops, 3), true);
        return true;
    }

    bool tryForwardLoadAddrAmc(Context& ctx, const MicroInstrRef defRef, const MicroInstr& defInst)
    {
        if (defInst.op != MicroInstrOpcode::LoadAddrAmcRegMem || ctx.isClaimed(defRef))
            return false;

        const MicroInstrOperand* defOps = defInst.ops(*ctx.operands);
        if (!defOps || defOps[3].opBits != MicroOpBits::B64)
            return false;

        const MicroReg addrReg = defOps[0].reg;
        if (!addrReg.isVirtualInt())
            return false;
        if (hasVirtualForbiddenPhysRegs(ctx, addrReg) || hasVirtualForbiddenPhysRegs(ctx, defOps[2].reg))
            return false;
        if (addrReg == defOps[1].reg || addrReg == defOps[2].reg)
            return false;

        // As above: every reader on the straight line, in one run.
        SmallVector<MicroInstrRef, K_MAX_ADDR_FORWARD_COPIES> crossed;
        bool                                                  forwarded = false;
        uint32_t                                              steps     = 0;
        for (MicroInstrRef fromRef = defRef;;)
        {
            const MicroInstrRef consumerRef = skipCopiesToConsumer(ctx, fromRef, addrReg, defOps[1].reg, defOps[2].reg, crossed, steps);
            if (!consumerRef.isValid() || ctx.isClaimed(consumerRef))
                break;

            const MicroInstr* consumer = ctx.instruction(consumerRef);
            if (!consumer)
                break;

            ConsumerRewrite rewrite;
            if (!buildAddrAmcRewrite(rewrite, ctx, *consumer, ctx.operandsFor(consumerRef), addrReg, defOps[1].reg, defOps[2].reg, defOps[4].opBits, defOps[5].valueU64, defOps[6].valueU64))
                break;

            if (!claimConsumerAndCrossed(ctx, consumerRef, crossed))
                break;

            const std::span rewrittenOps(rewrite.ops, rewrite.numOps);
            ctx.emitRewrite(consumerRef, rewrite.newOp, rewrittenOps, rewrite.allocOps);
            forwarded = true;

            if (addressEffectOf(ctx, *consumer, addrReg, defOps[1].reg, defOps[2].reg).changesInput)
                break;
            fromRef = consumerRef;
        }

        return forwarded;
    }
}

SWC_END_NAMESPACE();
