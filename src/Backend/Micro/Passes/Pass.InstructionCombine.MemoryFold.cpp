#include "pch.h"
#include "Backend/Encoder/Immediate.X64.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroReg.h"
#include "Backend/Micro/Passes/Pass.InstructionCombine.Internal.h"

// Load / modify / store triple folding.
//
//     LoadRegMem   vt, [b+o]
//     OpBinaryRegImm/OpBinaryRegReg/OpUnaryReg vt, ...
//     LoadMemReg   [b+o], vt
//   ->
//     OpBinaryMemImm / OpBinaryMemReg / OpUnaryMem [b+o], ...

SWC_BEGIN_NAMESPACE();

namespace InstructionCombine
{
    namespace
    {
        using MicroOptimizationLimits::InstructionCombineMemoryFold::K_MAX_FOLD_WINDOW;
        using MicroOptimizationLimits::InstructionCombineMemoryFold::K_MAX_SLP_STORE_WINDOW;

        bool hasPotentialWordStoreGroup(Context& ctx, MicroInstrRef loadRef)
        {
            // Address-mode folding may not have exposed a common base and
            // adjacent offsets yet. Four word stores in one straight-line
            // window are enough to defer this fold until SLP has checked them.
            uint32_t   stores    = 0;
            const auto noteStore = [&](const MicroInstr& inst) {
                if (inst.op != MicroInstrOpcode::LoadMemReg)
                    return;
                const MicroInstrOperand* ops = inst.ops(*ctx.operands);
                if (ops && ops[2].opBits == MicroOpBits::B32)
                    ++stores;
            };

            MicroStorage::Iterator forward{ctx.storage, loadRef};
            ++forward;
            const auto end = ctx.storage->view().end();
            for (uint32_t step = 0; step < K_MAX_SLP_STORE_WINDOW && forward != end; ++step, ++forward)
            {
                if (MicroPassHelpers::endsStraightLine(*forward))
                    break;
                noteStore(*forward);
                if (stores >= 4)
                    return true;
            }

            MicroStorage::Iterator backward{ctx.storage, loadRef};
            const auto             begin = ctx.storage->view().begin();
            for (uint32_t step = 0; step < K_MAX_SLP_STORE_WINDOW && backward != begin; ++step)
            {
                --backward;
                if (MicroPassHelpers::endsStraightLine(*backward))
                    break;
                noteStore(*backward);
                if (stores >= 4)
                    return true;
            }
            return false;
        }

        struct MiddleInfo
        {
            MicroInstrRef     ref;
            const MicroInstr* inst = nullptr;
        };

        struct TripleInfo
        {
            bool        middleIsRegImm = false;
            bool        middleIsRegReg = false;
            bool        middleIsUnary  = false;
            MicroOp     microOp        = MicroOp::Add;
            MicroOpBits opBits         = MicroOpBits::Zero;
            uint64_t    opImm          = 0;
            MicroReg    rhsReg         = MicroReg::invalid();
        };

        bool extractMiddleOperands(TripleInfo& out, const MicroInstr& mid, const MicroInstrOperand* opOps)
        {
            if (!opOps)
                return false;

            out.middleIsRegImm = mid.op == MicroInstrOpcode::OpBinaryRegImm;
            out.middleIsRegReg = mid.op == MicroInstrOpcode::OpBinaryRegReg;
            out.middleIsUnary  = mid.op == MicroInstrOpcode::OpUnaryReg;
            if (!out.middleIsRegImm && !out.middleIsRegReg && !out.middleIsUnary)
                return false;

            out.opBits  = out.middleIsRegReg ? opOps[2].opBits : opOps[1].opBits;
            out.microOp = out.middleIsRegReg ? opOps[3].microOp : opOps[2].microOp;
            out.opImm   = out.middleIsRegImm ? opOps[3].valueU64 : 0;
            out.rhsReg  = out.middleIsRegReg ? opOps[1].reg : MicroReg::invalid();
            return true;
        }

        bool storeMatches(const MicroInstr& store, const MicroInstrOperand* storeOps, MicroReg base, MicroReg vt, MicroOpBits loadBits, uint64_t loadOff)
        {
            if (store.op != MicroInstrOpcode::LoadMemReg || !storeOps)
                return false;
            return storeOps[0].reg == base &&
                   storeOps[1].reg == vt &&
                   storeOps[2].opBits == loadBits &&
                   storeOps[3].valueU64 == loadOff;
        }

        void emitFoldedTriple(Context& ctx, MicroInstrRef loadRef, MicroInstrRef midRef, MicroInstrRef storeRef, MicroReg base, uint64_t loadOff, const TripleInfo& tri)
        {
            MicroInstrOperand newOps[5];
            if (tri.middleIsUnary)
            {
                // OpUnaryMem: [memReg, opBits, microOp, memOffset].
                newOps[0].reg      = base;
                newOps[1].opBits   = tri.opBits;
                newOps[2].microOp  = tri.microOp;
                newOps[3].valueU64 = loadOff;
                ctx.emitRewrite(midRef, MicroInstrOpcode::OpUnaryMem, std::span{newOps, 4}, /*allocNewBlock=*/true);
            }
            else if (tri.middleIsRegReg)
            {
                // OpBinaryMemReg: [memReg, reg, opBits, microOp, memOffset].
                newOps[0].reg      = base;
                newOps[1].reg      = tri.rhsReg;
                newOps[2].opBits   = tri.opBits;
                newOps[3].microOp  = tri.microOp;
                newOps[4].valueU64 = loadOff;
                ctx.emitRewrite(midRef, MicroInstrOpcode::OpBinaryMemReg, newOps, /*allocNewBlock=*/true);
            }
            else
            {
                // OpBinaryMemImm: [memReg, opBits, microOp, memOffset, imm].
                newOps[0].reg      = base;
                newOps[1].opBits   = tri.opBits;
                newOps[2].microOp  = tri.microOp;
                newOps[3].valueU64 = loadOff;
                newOps[4].valueU64 = tri.opImm;
                ctx.emitRewrite(midRef, MicroInstrOpcode::OpBinaryMemImm, newOps, /*allocNewBlock=*/true);
            }
            ctx.emitErase(loadRef);
            ctx.emitErase(storeRef);
        }

    }

    bool tryMemoryFoldTriple(Context& ctx, MicroInstrRef loadRef, const MicroInstr& loadInst)
    {
        if (ctx.isClaimed(loadRef) || !ctx.ssa)
            return false;

        const MicroInstrOperand* loadOps = loadInst.ops(*ctx.operands);
        if (!loadOps)
            return false;

        const MicroReg    vt       = loadOps[0].reg;
        const MicroReg    base     = loadOps[1].reg;
        const MicroOpBits loadBits = loadOps[2].opBits;
        const uint64_t    loadOff  = loadOps[3].valueU64;
        if (!vt.isVirtualInt())
            return false;

        // A frame slot updated inside a loop stays a load and a store for slot
        // promotion. A global has no such client: its update is one
        // instruction-pointer-relative read-modify-write, unless its words may
        // still form a packed group.
        const bool frameBase = isFrameDerivedAddress(ctx, base, loadRef);
        if (frameBase && ctx.isInsideLoop(loadRef))
            return false;

        MicroStorage::Iterator walker{ctx.storage, loadRef};
        ++walker;

        const auto    endIt = ctx.storage->view().end();
        MiddleInfo    mid;
        MicroReg      valueReg = vt;
        MicroInstrRef copyRef  = MicroInstrRef::invalid();
        bool          foundMid = false;

        for (uint32_t step = 0; step < K_MAX_FOLD_WINDOW && walker != endIt; ++step, ++walker)
        {
            const MicroInstr& w = *walker;

            // Match the store first: it writes memory, so the generic
            // writesMemory abort below would otherwise reject it.
            if (foundMid)
            {
                const MicroInstrOperand* sOps = w.ops(*ctx.operands);
                if (!storeMatches(w, sOps, base, valueReg, loadBits, loadOff))
                    return false;

                TripleInfo               tri;
                const MicroInstrOperand* opOps = mid.inst->ops(*ctx.operands);
                if (!extractMiddleOperands(tri, *mid.inst, opOps))
                    return false;

                if (tri.opBits != loadBits ||
                    (tri.middleIsUnary ? (tri.microOp != MicroOp::BitwiseNot && tri.microOp != MicroOp::Negate) : !isMemFoldableOp(tri.microOp)) ||
                    (tri.middleIsRegImm && opOps[3].hasWideImmediateValue()))
                    return false;
                if (ctx.passContext->deferXorMemoryFoldForSlp && loadBits == MicroOpBits::B32 &&
                    (tri.microOp == MicroOp::Xor || (!frameBase && isRelocatedAddress(ctx, base, loadRef) && ctx.isInsideLoop(loadRef))) &&
                    hasPotentialWordStoreGroup(ctx, loadRef))
                {
                    ctx.passContext->deferredXorMemoryFold = true;
                    return false;
                }
                if (tri.middleIsRegReg && (tri.rhsReg == base || tri.rhsReg == valueReg || tri.rhsReg == vt))
                    return false;

                // Accepting the copy already proved the loaded value has one use.
                if (!valueHasSingleUse(*ctx.ssa, valueReg, copyRef.isValid() ? copyRef : loadRef))
                    return false;
                if (!valueHasSingleUse(*ctx.ssa, valueReg, mid.ref))
                    return false;

                const MicroInstrRef storeRef = walker.current;
                if (copyRef.isValid() ? !ctx.claimAll({loadRef, copyRef, mid.ref, storeRef}) : !ctx.claimAll({loadRef, mid.ref, storeRef}))
                    return false;

                emitFoldedTriple(ctx, loadRef, mid.ref, storeRef, base, loadOff, tri);
                if (copyRef.isValid())
                    ctx.emitErase(copyRef);
                return true;
            }

            if (MicroPassHelpers::endsStraightLine(w) || writesMemory(w))
                return false;

            const auto* useDef   = ctx.ssa->instrUseDef(walker.current);
            const bool  defsVt   = useDef && microRegSpanContains(useDef->defs, valueReg);
            const bool  defsBase = useDef && microRegSpanContains(useDef->defs, base);
            const bool  usesVt   = useDef && microRegSpanContains(useDef->uses, valueReg);

            if (defsBase)
                return false;

            if (!copyRef.isValid() && w.op == MicroInstrOpcode::LoadRegReg)
            {
                const MicroInstrOperand* copyOps = w.ops(*ctx.operands);
                if (copyOps && copyOps[1].reg == vt && copyOps[0].reg.isVirtualInt() &&
                    copyOps[0].reg != vt && copyOps[0].reg != base && copyOps[2].opBits == loadBits &&
                    valueHasSingleUse(*ctx.ssa, vt, loadRef))
                {
                    copyRef  = walker.current;
                    valueReg = copyOps[0].reg;
                    continue;
                }
            }

            if (usesVt || defsVt)
            {
                if (w.op == MicroInstrOpcode::OpUnaryReg ||
                    w.op == MicroInstrOpcode::OpBinaryRegImm ||
                    w.op == MicroInstrOpcode::OpBinaryRegReg)
                {
                    const MicroInstrOperand* wOps = w.ops(*ctx.operands);
                    if (wOps && wOps[0].reg == valueReg)
                    {
                        mid.ref  = walker.current;
                        mid.inst = &w;
                        foundMid = true;
                        continue;
                    }
                }
                return false;
            }
        }

        return false;
    }

    namespace
    {
        // Whether `reg`, where `atRef` reads it, was read from memory. Such an
        // index never becomes a constant, so no slot promotion awaits the element
        // it selects, as in the `counts[byte] += 1` of a histogram.
        bool isLoadedValue(const Context& ctx, MicroReg reg, MicroInstrRef atRef)
        {
            const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(reg, atRef);
            if (!def.isInstruction())
                return false;
            switch (def.inst->op)
            {
                case MicroInstrOpcode::LoadRegMem:
                case MicroInstrOpcode::LoadAmcRegMem:
                case MicroInstrOpcode::LoadZeroExtRegMem:
                case MicroInstrOpcode::LoadZeroExtAmcRegMem:
                case MicroInstrOpcode::LoadSignedExtRegMem:
                case MicroInstrOpcode::LoadSignedExtAmcRegMem:
                    return true;
                default:
                    return false;
            }
        }
    }

    // The indexed form of the same load/modify/store fold. Its address is
    // already one atomic Micro operand, so matching the load and store exactly
    // proves that the single x64 read-modify-write touches the same bytes.
    bool tryMemoryFoldAmcTriple(Context& ctx, MicroInstrRef loadRef, const MicroInstr& loadInst)
    {
        if (ctx.isClaimed(loadRef) || !ctx.ssa)
            return false;
        const MicroInstrOperand* loadOps = loadInst.ops(*ctx.operands);
        if (!loadOps || loadInst.op != MicroInstrOpcode::LoadAmcRegMem)
            return false;

        const MicroReg value = loadOps[0].reg;
        const MicroReg base  = loadOps[1].reg;
        const MicroReg index = loadOps[2].reg;
        // Indexed accesses are opaque to SLP even inside a loop. A matched
        // single-use triple therefore has no scalar lanes to preserve for it:
        // only a frame array in a loop stays apart, for slot promotion.
        if (!value.isVirtualInt() || !base.isVirtualInt() || !index.isVirtualInt() ||
            value == base || value == index || !valueHasSingleUse(*ctx.ssa, value, loadRef))
            return false;
        if (isFrameDerivedAddress(ctx, base, loadRef) && ctx.isInsideLoop(loadRef) && !isLoadedValue(ctx, index, loadRef))
            return false;

        MicroReg               opValue    = value;
        MicroInstrRef          preCopyRef = MicroInstrRef::invalid();
        MicroStorage::Iterator patternIt{ctx.storage, loadRef};
        ++patternIt;
        if (!patternIt.current.isValid())
            return false;
        MicroInstrRef     opRef          = patternIt.current;
        const MicroInstr* firstAfterLoad = &*patternIt;
        if (firstAfterLoad && firstAfterLoad->op == MicroInstrOpcode::LoadRegReg)
        {
            const MicroInstrOperand* copyOps = firstAfterLoad->ops(*ctx.operands);
            if (!copyOps || copyOps[1].reg != value || !copyOps[0].reg.isVirtualInt() ||
                copyOps[0].reg == value || copyOps[0].reg == base || copyOps[0].reg == index ||
                getNumBytes(copyOps[2].opBits) < getNumBytes(loadOps[3].opBits) ||
                copyOps[2].opBits > MicroOpBits::B64)
                return false;
            opValue    = copyOps[0].reg;
            preCopyRef = opRef;
            ++patternIt;
            if (!patternIt.current.isValid())
                return false;
            opRef = patternIt.current;
        }
        const MicroInstr* op = &*patternIt;
        if (!op || (op->op != MicroInstrOpcode::OpBinaryRegReg && op->op != MicroInstrOpcode::OpBinaryRegImm && op->op != MicroInstrOpcode::OpUnaryReg))
            return false;
        const MicroInstrOperand* opOps = op->ops(*ctx.operands);
        if (!opOps || opOps[0].reg != opValue ||
            (preCopyRef.isValid() && !valueHasSingleUse(*ctx.ssa, opValue, preCopyRef)) ||
            !valueHasSingleUse(*ctx.ssa, opValue, opRef))
            return false;

        const bool immediateUpdate   = op->op == MicroInstrOpcode::OpBinaryRegImm;
        const bool directUnaryUpdate = op->op == MicroInstrOpcode::OpUnaryReg;
        if (preCopyRef.isValid() && !immediateUpdate && !directUnaryUpdate)
            return false;
        MicroOpBits immediateFoldBits   = loadOps[3].opBits;
        uint64_t    immediateFoldValue  = 0;
        uint64_t    immediateFoldOffset = loadOps[6].valueU64;
        if (immediateUpdate)
        {
            if ((opOps[2].microOp != MicroOp::Add && opOps[2].microOp != MicroOp::Subtract &&
                 opOps[2].microOp != MicroOp::And && opOps[2].microOp != MicroOp::Or && opOps[2].microOp != MicroOp::Xor &&
                 opOps[2].microOp != MicroOp::ShiftLeft && opOps[2].microOp != MicroOp::ShiftArithmeticLeft &&
                 opOps[2].microOp != MicroOp::ShiftRight && opOps[2].microOp != MicroOp::ShiftArithmeticRight &&
                 opOps[2].microOp != MicroOp::RotateLeft && opOps[2].microOp != MicroOp::RotateRight) ||
                opOps[3].hasWideImmediateValue())
                return false;

            const uint64_t immediate  = opOps[3].valueU64;
            const bool     widenedAnd = loadOps[3].opBits == MicroOpBits::B64 && opOps[1].opBits == MicroOpBits::B32 && opOps[2].microOp == MicroOp::And && immediate <= 0x7FFFFFFF;
            if (opOps[1].opBits != loadOps[3].opBits && !widenedAnd)
                return false;

            immediateFoldValue = immediate;
            if (opOps[2].microOp == MicroOp::Or || opOps[2].microOp == MicroOp::Xor)
            {
                const uint64_t widthMask    = opOps[1].opBits == MicroOpBits::B8 ? 0xFF : opOps[1].opBits == MicroOpBits::B16 ? 0xFFFF
                                                                                      : opOps[1].opBits == MicroOpBits::B32   ? 0xFFFFFFFF
                                                                                                                              : UINT64_MAX;
                const uint64_t masked       = immediate & widthMask;
                uint32_t       nonzeroBytes = 0;
                uint32_t       byteIndex    = 0;
                for (uint32_t i = 0; i < getNumBytes(opOps[1].opBits); ++i)
                {
                    if (((masked >> (i * 8)) & 0xFF) == 0)
                        continue;
                    byteIndex = i;
                    ++nonzeroBytes;
                }

                const int64_t narrowedOffset = static_cast<int64_t>(loadOps[6].valueU64) + byteIndex;
                if (nonzeroBytes == 1 && narrowedOffset >= INT32_MIN && narrowedOffset <= INT32_MAX)
                {
                    immediateFoldBits   = MicroOpBits::B8;
                    immediateFoldValue  = (masked >> (byteIndex * 8)) & 0xFF;
                    immediateFoldOffset = static_cast<uint64_t>(narrowedOffset);
                }
            }

            const bool shiftUpdate = opOps[2].microOp == MicroOp::ShiftLeft || opOps[2].microOp == MicroOp::ShiftArithmeticLeft ||
                                     opOps[2].microOp == MicroOp::ShiftRight || opOps[2].microOp == MicroOp::ShiftArithmeticRight ||
                                     opOps[2].microOp == MicroOp::RotateLeft || opOps[2].microOp == MicroOp::RotateRight;
            const bool immediateFits = shiftUpdate ? immediateFoldValue <= 0x7F : immediateFoldBits == MicroOpBits::B8 ? immediateFoldValue <= 0xFF
                                                                              : immediateFoldBits == MicroOpBits::B16  ? immediateFoldValue <= 0xFFFF
                                                                              : immediateFoldBits == MicroOpBits::B32  ? immediateFoldValue <= 0xFFFFFFFF
                                                                                                                       : X64Immediate::canEncodeSigned32(immediateFoldValue);
            if (!immediateFits)
                return false;
        }
        else if (directUnaryUpdate)
        {
            if (opOps[1].opBits != loadOps[3].opBits ||
                (opOps[2].microOp != MicroOp::BitwiseNot && opOps[2].microOp != MicroOp::Negate))
                return false;
        }
        else if (!opOps[1].reg.isVirtualInt() || opOps[1].reg == value || opOps[1].reg == base || opOps[1].reg == index ||
                 opOps[2].opBits != loadOps[3].opBits ||
                 (opOps[3].microOp != MicroOp::Add && opOps[3].microOp != MicroOp::Subtract &&
                  opOps[3].microOp != MicroOp::And && opOps[3].microOp != MicroOp::Or && opOps[3].microOp != MicroOp::Xor &&
                  opOps[3].microOp != MicroOp::ShiftLeft && opOps[3].microOp != MicroOp::ShiftArithmeticLeft &&
                  opOps[3].microOp != MicroOp::ShiftRight && opOps[3].microOp != MicroOp::ShiftArithmeticRight &&
                  opOps[3].microOp != MicroOp::MultiplySigned))
        {
            return false;
        }

        MicroReg      storedValue = opValue;
        MicroInstrRef copyRef     = MicroInstrRef::invalid();
        ++patternIt;
        if (!patternIt.current.isValid())
            return false;
        MicroInstrRef     storeRef  = patternIt.current;
        const MicroInstr* maybeCopy = &*patternIt;
        if (maybeCopy && maybeCopy->op == MicroInstrOpcode::LoadRegReg)
        {
            const MicroInstrOperand* copyOps = maybeCopy->ops(*ctx.operands);
            const MicroOpBits        opBits  = immediateUpdate || directUnaryUpdate ? opOps[1].opBits : opOps[2].opBits;
            if (!copyOps || copyOps[1].reg != opValue || copyOps[2].opBits != opBits || !copyOps[0].reg.isVirtualInt() ||
                copyOps[0].reg == base || copyOps[0].reg == index || !valueHasSingleUse(*ctx.ssa, copyOps[0].reg, storeRef))
                return false;
            storedValue = copyOps[0].reg;
            copyRef     = storeRef;
            ++patternIt;
            if (!patternIt.current.isValid())
                return false;
            storeRef = patternIt.current;
        }

        const MicroInstr* store = &*patternIt;
        if (!store || store->op != MicroInstrOpcode::LoadAmcMemReg)
            return false;
        const MicroInstrOperand* storeOps = store->ops(*ctx.operands);
        if (!storeOps || storeOps[0].reg != base || storeOps[1].reg != index || storeOps[2].reg != storedValue ||
            storeOps[3].opBits != loadOps[4].opBits || storeOps[4].opBits != loadOps[3].opBits ||
            storeOps[5].valueU64 != loadOps[5].valueU64 || storeOps[6].valueU64 != loadOps[6].valueU64)
            return false;

        const bool registerMultiply = !immediateUpdate && !directUnaryUpdate && opOps[3].microOp == MicroOp::MultiplySigned;
        if (registerMultiply)
        {
            // The multiply overwrites its right operand, so that value must
            // have no reader but this multiply: the next element of an
            // unrolled update multiplies by the same factor.
            const MicroSsaState::ReachingDef factor = ctx.ssa->reachingDef(opOps[1].reg, opRef);
            if (copyRef.isValid() || loadOps[3].opBits == MicroOpBits::B8 || !factor.valid() ||
                singleDirectInstructionUse(*ctx.ssa, factor.valueId) != opRef)
                return false;
        }
        const bool claimed = preCopyRef.isValid() && copyRef.isValid() ? ctx.claimAll({loadRef, preCopyRef, opRef, copyRef, storeRef}) : preCopyRef.isValid() ? ctx.claimAll({loadRef, preCopyRef, opRef, storeRef})
                                                                                                                                     : copyRef.isValid()      ? ctx.claimAll({loadRef, opRef, copyRef, storeRef})
                                                                                                                                                              : ctx.claimAll({loadRef, opRef, storeRef});
        if (!claimed)
            return false;

        if (registerMultiply)
        {
            // IMUL has a register destination and an indexed memory source.
            // Reuse the dead right operand as that destination, then store it.
            MicroInstrOperand multiply[8]       = {};
            multiply[0]                         = opOps[1];
            multiply[1]                         = loadOps[1];
            multiply[2]                         = loadOps[2];
            multiply[3]                         = loadOps[3];
            multiply[4]                         = loadOps[4];
            multiply[5]                         = loadOps[5];
            multiply[6]                         = loadOps[6];
            multiply[7]                         = opOps[3];
            MicroInstrOperand rewrittenStore[7] = {storeOps[0], storeOps[1], storeOps[2], storeOps[3], storeOps[4], storeOps[5], storeOps[6]};
            rewrittenStore[2]                   = opOps[1];
            ctx.emitRewrite(opRef, MicroInstrOpcode::OpBinaryRegAmcMem, multiply, /*allocNewBlock=*/true);
            ctx.emitRewrite(storeRef, MicroInstrOpcode::LoadAmcMemReg, rewrittenStore, /*allocNewBlock=*/true);
            ctx.emitErase(loadRef);
            return true;
        }

        // Flag liveness only chooses the form of an accepted update. A
        // missing store or a claimed instruction needs no such analysis.
        const bool unaryUpdate = immediateUpdate && opOps[3].valueU64 == 1 &&
                                 (opOps[2].microOp == MicroOp::Add || opOps[2].microOp == MicroOp::Subtract) &&
                                 ctx.areCpuFlagsDeadAfter(opRef);
        MicroInstrOperand update[8] = {};
        update[0]                   = loadOps[1];
        update[1]                   = loadOps[2];
        if (unaryUpdate || directUnaryUpdate)
        {
            update[3] = loadOps[4];
            update[4] = loadOps[3];
            update[5] = loadOps[5];
            update[6] = loadOps[6];
            update[7] = opOps[2];
            ctx.emitRewrite(opRef, MicroInstrOpcode::OpUnaryAmcMem, update, /*allocNewBlock=*/true);
        }
        else if (immediateUpdate)
        {
            update[2].opBits   = immediateFoldBits;
            update[3]          = loadOps[4];
            update[4]          = loadOps[5];
            update[5].valueU64 = immediateFoldOffset;
            update[6].valueU64 = immediateFoldValue;
            update[7]          = opOps[2];
            ctx.emitRewrite(opRef, MicroInstrOpcode::OpBinaryAmcMemImm, update, /*allocNewBlock=*/true);
        }
        else
        {
            update[2] = opOps[1];
            update[3] = loadOps[4];
            update[4] = loadOps[3];
            update[5] = loadOps[5];
            update[6] = loadOps[6];
            update[7] = opOps[3];
            ctx.emitRewrite(opRef, MicroInstrOpcode::OpBinaryAmcMemReg, update, /*allocNewBlock=*/true);
        }
        ctx.emitErase(loadRef);
        if (preCopyRef.isValid())
            ctx.emitErase(preCopyRef);
        if (copyRef.isValid())
            ctx.emitErase(copyRef);
        ctx.emitErase(storeRef);
        return true;
    }

    // Reuse an indexed value when clearing its lowest set bit:
    //
    //     a = [address]; a -= 1
    //     b = [address]; b &= a
    // ->
    //     b = [address]
    //     a = b - 1 (LEA); b &= a
    //
    // LEA preserves the original value in b, so the second read disappears.
    bool tryReuseAmcLoadForClearLowestBit(Context& ctx, MicroInstrRef loadRef, const MicroInstr& loadInst)
    {
        if (ctx.isClaimed(loadRef) || !ctx.ssa || loadInst.op != MicroInstrOpcode::LoadAmcRegMem)
            return false;
        const MicroInstrOperand* loadOps = loadInst.ops(*ctx.operands);
        if (!loadOps || !loadOps[0].reg.isVirtualInt() ||
            (loadOps[3].opBits != MicroOpBits::B32 && loadOps[3].opBits != MicroOpBits::B64))
            return false;

        MicroStorage::Iterator patternIt{ctx.storage, loadRef};
        ++patternIt;
        if (!patternIt.current.isValid() || patternIt->op != MicroInstrOpcode::OpBinaryRegImm)
            return false;
        const MicroInstrRef      decrementRef = patternIt.current;
        const MicroInstr*        decrement    = &*patternIt;
        const MicroInstrOperand* decrementOps = decrement->ops(*ctx.operands);
        if (!decrementOps || decrementOps[0].reg != loadOps[0].reg || decrementOps[1].opBits != loadOps[3].opBits ||
            decrementOps[2].microOp != MicroOp::Subtract || decrementOps[3].hasWideImmediateValue() || decrementOps[3].valueU64 != 1)
            return false;

        ++patternIt;
        if (!patternIt.current.isValid() || patternIt->op != MicroInstrOpcode::LoadAmcRegMem)
            return false;
        const MicroInstrRef      reloadRef = patternIt.current;
        const MicroInstr*        reload    = &*patternIt;
        const MicroInstrOperand* reloadOps = reload->ops(*ctx.operands);
        if (!reloadOps || !reloadOps[0].reg.isVirtualInt() || reloadOps[0].reg == loadOps[0].reg)
            return false;
        if (reloadOps[1].reg != loadOps[1].reg || reloadOps[2].reg != loadOps[2].reg ||
            reloadOps[3].opBits != loadOps[3].opBits || reloadOps[4].opBits != loadOps[4].opBits ||
            reloadOps[5].valueU64 != loadOps[5].valueU64 || reloadOps[6].valueU64 != loadOps[6].valueU64)
            return false;

        ++patternIt;
        if (!patternIt.current.isValid() || patternIt->op != MicroInstrOpcode::OpBinaryRegReg)
            return false;
        const MicroInstrRef      andRef  = patternIt.current;
        const MicroInstr*        andInst = &*patternIt;
        const MicroInstrOperand* andOps  = andInst->ops(*ctx.operands);
        if (!andOps || andOps[0].reg != reloadOps[0].reg || andOps[1].reg != loadOps[0].reg ||
            andOps[2].opBits != loadOps[3].opBits || andOps[3].microOp != MicroOp::And ||
            !valueHasSingleUse(*ctx.ssa, loadOps[0].reg, loadRef) ||
            !valueHasSingleUse(*ctx.ssa, loadOps[0].reg, decrementRef) ||
            !valueHasSingleUse(*ctx.ssa, reloadOps[0].reg, reloadRef) ||
            !ctx.claimAll({loadRef, decrementRef, reloadRef, andRef}))
            return false;

        MicroInstrOperand reusedLoad[7]   = {loadOps[0], loadOps[1], loadOps[2], loadOps[3], loadOps[4], loadOps[5], loadOps[6]};
        reusedLoad[0]                     = reloadOps[0];
        MicroInstrOperand decrementLea[4] = {};
        decrementLea[0]                   = loadOps[0];
        decrementLea[1]                   = reloadOps[0];
        decrementLea[2]                   = loadOps[3];
        decrementLea[3].valueU64          = UINT64_MAX;
        ctx.emitRewrite(loadRef, MicroInstrOpcode::LoadAmcRegMem, reusedLoad, /*allocNewBlock=*/true);
        ctx.emitRewrite(decrementRef, MicroInstrOpcode::LoadAddrRegMem, decrementLea, /*allocNewBlock=*/true);
        ctx.emitErase(reloadRef);
        return true;
    }
}

SWC_END_NAMESPACE();
