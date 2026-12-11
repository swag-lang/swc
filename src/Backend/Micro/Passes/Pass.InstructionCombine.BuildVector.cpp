#include "pch.h"
#include "Backend/Encoder/Encoder.h"
#include "Backend/Encoder/Immediate.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroInstrInfo.h"
#include "Backend/Micro/MicroLabelHelpers.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroReg.h"
#include "Backend/Micro/MicroSsaState.h"
#include "Backend/Micro/Passes/Pass.InstructionCombine.Internal.h"
#include "Support/Core/SmallVector.h"

// A vector literal built through the frame.
//
//     LoadMemReg   [fb+o],    a, b16        (a store per lane, from registers
//     LoadMemReg   [fb+o+2],  a, b16         and immediates, in any order)
//     ...
//     LoadMemReg   [fb+o+14], b, b16
//     LoadRegMem   v, [fb+o], b128
//   ->
//     LoadRegReg            t0, a, b32           movd:   a . . . . . . .
//     OpTernaryRegRegRegImm t1, t0, b, 1, ins16  pinsrw: a b . . . . . .
//     OpBinaryRegRegReg     t2, t1, t1, unpkLo16         a a b b . . . .
//     OpBinaryRegRegReg     v,  t2, t2, unpkLo16         a a a a b b b b
//
// The front end builds a vector from scalars by storing every lane into a
// frame temporary and loading the whole: a store per lane, a load, and a
// store-forwarding stall on the wide load behind the narrow stores. The same
// vector comes out of the register file. A scalar move supplies the first
// lane and inserts supply the others; a lane repeated over its neighbor comes from
// interleaving the half-built vector with itself, and a unit that repeats
// across the vector is built once and broadcast. Nothing else may read the
// bytes the stores wrote, since the stores go with the load.

SWC_BEGIN_NAMESPACE();

namespace InstructionCombine
{
    namespace
    {
        using MicroOptimizationLimits::InstructionCombineBuildVector::K_MAX_BUILD_WINDOW;

        struct Lane
        {
            bool     isImm   = false;
            uint64_t imm     = 0;
            MicroReg reg     = MicroReg::invalid();
            uint32_t valueId = 0;
            // The lane keeps what a whole vector stored before it holds.
            bool fromWhole = false;
        };

        bool sameLane(const Lane& a, const Lane& b)
        {
            if (a.isImm != b.isImm)
                return false;
            return a.isImm ? a.imm == b.imm : a.valueId == b.valueId;
        }

        bool isZeroLane(const Lane& lane)
        {
            return lane.isImm && lane.imm == 0;
        }

        // Treat an unclassified access as sixteen bytes unless its operands
        // describe a full 256-bit access.
        uint32_t accessBytes(const MicroInstr& inst, const MicroInstrOperand* ops)
        {
            switch (inst.op)
            {
                case MicroInstrOpcode::LoadRegMem:
                case MicroInstrOpcode::LoadVecRegMem:
                case MicroInstrOpcode::LoadMemReg:
                case MicroInstrOpcode::StoreVecMemReg:
                    return getNumBytes(ops[2].opBits);
                case MicroInstrOpcode::LoadMemImm:
                    return getNumBytes(ops[1].opBits);
                default:
                    return inst.packedOperandBits(ops) == MicroOpBits::B256 ? 32 : 16;
            }
        }

        bool rangesOverlap(const uint64_t aBegin, const uint64_t aBytes, const uint64_t bBegin, const uint64_t bBytes)
        {
            return aBegin < bBegin + bBytes && bBegin < aBegin + aBytes;
        }

        // A store that reads nothing from memory: what it writes to the slot
        // outside the walk has no bearing on the value the load sees.
        bool isPureStore(const MicroInstrOpcode op)
        {
            switch (op)
            {
                case MicroInstrOpcode::LoadMemReg:
                case MicroInstrOpcode::LoadMemImm:
                case MicroInstrOpcode::StoreVecMemReg:
                case MicroInstrOpcode::LoadAmcMemReg:
                case MicroInstrOpcode::LoadAmcMemImm:
                    return true;
                default:
                    return false;
            }
        }

        // Whether the register holds a cleared vector where `atRef` reads it.
        bool isClearedVectorAt(const Context& ctx, const MicroReg reg, const MicroInstrRef atRef)
        {
            if (!reg.isVirtualFloat())
                return false;
            const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(reg, atRef);
            if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::ClearReg)
                return false;
            const MicroInstrOperand* ops = def.inst->ops(*ctx.operands);
            return ops && ops[1].opBits == MicroOpBits::B128;
        }

        // A store through an address the function formed from the slot's own
        // base - `%a = &[base + k]`, then `[%a + d] = x` - writes at base
        // offset `k + d`. A local's default is written that way: the front
        // end takes the local's address, then clears through it.
        bool resolveBaseAlias(const Context& ctx, const MicroReg reg, const MicroReg base, const MicroInstrRef atRef, const MicroInstrRef loadRef, uint64_t& outOffset)
        {
            const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(reg, atRef);
            if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::LoadAddrRegMem)
                return false;
            const MicroInstrOperand* ops = def.inst->ops(*ctx.operands);
            if (!ops || ops[1].reg != base)
                return false;
            if (!ctx.ssa->sameValueAt(base, def.instRef, loadRef))
                return false;
            outOffset = ops[3].valueU64;
            return true;
        }

        // Whether every use of the address `lea` defines is the base of one of
        // the stores the rewrite removes, never the value one of them stores.
        bool addressFeedsOnlyStores(const Context& ctx, const MicroInstrRef leaRef, const MicroReg dst, const SmallVector<MicroInstrRef, 16>& storeRefs)
        {
            uint32_t valueId = MicroSsaState::K_INVALID_VALUE;
            if (!ctx.ssa->defValue(dst, leaRef, valueId))
                return false;
            const MicroSsaState::ValueInfo* info = ctx.ssa->valueInfo(valueId);
            if (!info || info->uses.empty())
                return false;
            for (const MicroSsaState::UseSite& use : info->uses)
            {
                if (use.isPhi() || std::ranges::find(storeRefs, use.instRef) == storeRefs.end())
                    return false;
                const MicroInstr*        store = ctx.storage->ptr(use.instRef);
                const MicroInstrOperand* ops   = store ? store->ops(*ctx.operands) : nullptr;
                if (!ops || ops[0].reg != dst || (store->op != MicroInstrOpcode::LoadMemImm && ops[1].reg == dst))
                    return false;
            }
            return true;
        }

        bool hasExactFrameObject(const MicroPassContext& context, const uint64_t offset, const uint64_t size)
        {
            const auto objects = MicroPassHelpers::frameObjects(context);
            const auto object  = std::ranges::lower_bound(objects, offset, {}, &MicroFrameObject::offset);
            return object != objects.end() && object->offset == offset && object->size == size;
        }

        // Whether any instruction other than the load and its stores reads
        // the slot's bytes, or could: a read through the base at an
        // overlapping offset, an indexed read through the base at an unknown
        // offset, or an address that may reach the slot escaping - the
        // address of the slot itself, or of anything before it, since the
        // slot may be an element of a larger object whose address is what
        // escapes (the fourth vector of a cipher state, passed as a whole to
        // the rounds); the base as a plain value is the address of the first
        // local. An address computed after the slot cannot reach back into
        // it, and neither can the address of a frame local the lowered
        // function says ends before the slot starts. Stores elsewhere do not
        // matter - the walk already refused any between the lane stores and
        // the load.
        bool slotHasOtherReaders(const Context& ctx, const MicroReg base, const uint64_t slotOffset, const uint64_t slotBytes, const MicroInstrRef loadRef, const SmallVector<MicroInstrRef, 16>& storeRefs)
        {
            thread_local std::vector<std::pair<uint64_t, uint64_t>> extents;
            bool                                                    extentsReady = false;
            const auto                                              reachesSlot  = [&](const uint64_t offset) {
                if (!ctx.passContext || ctx.passContext->debugStackBaseVirtualReg != base)
                    return true;
                if (!extentsReady)
                {
                    MicroPassHelpers::collectFrameVariableExtents(extents, *ctx.passContext, base);
                    extentsReady = true;
                }
                for (const auto& [lo, hi] : extents)
                {
                    if (offset >= lo && offset < hi)
                        return !(hi <= slotOffset || slotOffset + slotBytes <= lo);
                }
                return true;
            };

            const auto view  = ctx.storage->view();
            const auto endIt = view.end();
            // The collectors walk backward from the load, so consume their references from
            // the end while this scan walks the instruction stream forward.
            size_t nextStoreIndex = storeRefs.size();
            for (auto it = view.begin(); it != endIt; ++it)
            {
                const MicroInstrRef ref     = it.current;
                const bool          isStore = nextStoreIndex && storeRefs[nextStoreIndex - 1] == ref;
                if (isStore)
                    --nextStoreIndex;
                if (ref == loadRef || isStore)
                    continue;
                const MicroInstrUseDef* useDef = ctx.ssa->instrUseDef(ref);
                if (!useDef || std::ranges::find(useDef->uses, base) == useDef->uses.end())
                    continue;

                const MicroInstr&        inst = *it;
                const MicroInstrOperand* ops  = inst.ops(*ctx.operands);
                if (!ops)
                    return true;
                const MicroInstrDef& info = MicroInstr::info(inst.op);

                MicroPassHelpers::AmcLayout layout;
                if (MicroPassHelpers::amcLayoutFor(layout, inst.op) || inst.op == MicroInstrOpcode::LoadAddrAmcRegMem)
                    return true;
                if (inst.op == MicroInstrOpcode::LoadAddrRegMem)
                {
                    // ops: [0] dst, [1] base, [2] opBits, [3] offset
                    if (ops[1].reg == base && addressFeedsOnlyStores(ctx, ref, ops[0].reg, storeRefs))
                        continue;
                    if (ops[1].reg != base || (ops[3].valueU64 < slotOffset + slotBytes && reachesSlot(ops[3].valueU64)))
                        return true;
                    continue;
                }

                // The base read anywhere but as the memory base - copied,
                // compared, stored, added to - is the address of the frame's
                // first local escaping.
                const bool asMemBase = info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) && ops[info.memBaseOperandIndex].reg == base;
                uint32_t   baseReads = 0;
                for (const MicroReg use : useDef->uses)
                    baseReads += use == base ? 1 : 0;
                if (!asMemBase || baseReads > 1)
                {
                    if (reachesSlot(0))
                        return true;
                    if (!asMemBase)
                        continue;
                }
                if (isPureStore(inst.op))
                    continue;
                if (rangesOverlap(ops[info.memOffsetOperandIndex].valueU64, accessBytes(inst, ops), slotOffset, slotBytes))
                    return true;
            }
            return false;
        }

        // The stores covering the slot, walked backwards from the load in a
        // straight line. The latest store to a lane wins; every lane must be
        // written once the walk is over, with one width for all of them.
        bool collectStores(const Context& ctx, const MicroInstrRef loadRef, const MicroReg base, const uint64_t slotOffset, SmallVector<Lane, 16>& outLanes, uint32_t& outLaneBytes, SmallVector<MicroInstrRef, 16>& outStoreRefs, MicroReg& outWhole)
        {
            outWhole              = MicroReg::invalid();
            bool     covered[16]  = {};
            uint32_t coveredBytes = 0;
            outLaneBytes          = 0;

            MicroStorage::Iterator it{ctx.storage, loadRef};
            --it;
            for (uint32_t step = 0; it.current.isValid() && step < K_MAX_BUILD_WINDOW && coveredBytes < 16; ++step, --it)
            {
                const MicroInstrRef ref  = it.current;
                const MicroInstr*   inst = &*it;
                if (isControlOrCall(*inst))
                    return false;
                const MicroInstrOperand* ops = inst->ops(*ctx.operands);
                if (!ops)
                    return false;

                const MicroInstrUseDef* useDef = ctx.ssa->instrUseDef(ref);
                if (useDef && std::ranges::find(useDef->defs, base) != useDef->defs.end())
                    return false;

                const bool storeReg = inst->op == MicroInstrOpcode::LoadMemReg || inst->op == MicroInstrOpcode::StoreVecMemReg;
                const bool storeImm = inst->op == MicroInstrOpcode::LoadMemImm;
                if (!storeReg && !storeImm)
                {
                    if (writesMemory(*inst))
                        return false;
                    continue;
                }

                // LoadMemReg, StoreVecMemReg: [0] base, [1] src, [2] opBits, [3] offset
                // LoadMemImm:                [0] base, [1] opBits, [2] offset, [3] imm
                const MicroReg    storeBase = ops[0].reg;
                const MicroOpBits bits      = storeReg ? ops[2].opBits : ops[1].opBits;
                uint64_t          offset    = storeReg ? ops[3].valueU64 : ops[2].valueU64;
                const uint32_t    bytes     = getNumBytes(bits);
                uint64_t          aliasAt   = 0;
                if (storeBase != base && resolveBaseAlias(ctx, storeBase, base, ref, loadRef, aliasAt))
                    offset += aliasAt;
                else if (storeBase != base)
                {
                    // Another frame object, or memory this store may alias:
                    // only a store into the frame elsewhere is harmless.
                    if (!isFrameDerivedAddress(ctx, storeBase, ref))
                        return false;
                    continue;
                }
                if (!rangesOverlap(offset, bytes, slotOffset, 16))
                    continue;

                // The whole slot cleared before the lanes were stored: the
                // lanes no store wrote are zero. The front end clears an
                // aggregate before filling the lanes it names.
                if (bytes == 16 && offset == slotOffset && storeReg && isClearedVectorAt(ctx, ops[1].reg, ref))
                {
                    if (outLaneBytes == 0)
                        return false; // no lane stored yet: a cleared vector alone is another rule's
                    for (uint32_t laneIndex = 0; laneIndex < outLanes.size(); ++laneIndex)
                    {
                        if (covered[laneIndex])
                            continue;
                        outLanes[laneIndex]       = Lane{};
                        outLanes[laneIndex].isImm = true;
                        covered[laneIndex]        = true;
                        coveredBytes += outLaneBytes;
                    }
                    outStoreRefs.push_back(ref);
                    continue;
                }

                // A whole vector stored before the lanes were: the lanes no
                // store wrote keep its value, and the written ones are
                // inserted into it. The register must still hold that vector
                // where the load stood.
                if (bytes == 16 && offset == slotOffset && storeReg && outLaneBytes != 0 && ops[1].reg.isVirtualFloat())
                {
                    if (!ctx.ssa->sameValueAt(ops[1].reg, ref, loadRef))
                        return false;
                    for (uint32_t laneIndex = 0; laneIndex < outLanes.size(); ++laneIndex)
                    {
                        if (covered[laneIndex])
                            continue;
                        outLanes[laneIndex]           = Lane{};
                        outLanes[laneIndex].fromWhole = true;
                        covered[laneIndex]            = true;
                        coveredBytes += outLaneBytes;
                    }
                    outWhole = ops[1].reg;
                    outStoreRefs.push_back(ref);
                    continue;
                }
                if (offset < slotOffset || offset + bytes > slotOffset + 16 || bytes == 0 || bytes > 8)
                    return false;
                if (outLaneBytes == 0)
                {
                    outLaneBytes = bytes;
                    outLanes.resize(16 / bytes);
                }
                if (bytes != outLaneBytes || (offset - slotOffset) % bytes != 0)
                    return false;

                const uint32_t laneIndex = static_cast<uint32_t>((offset - slotOffset) / bytes);
                if (covered[laneIndex])
                    continue; // an earlier store to a lane a later one overwrote

                Lane lane;
                if (storeImm)
                {
                    lane.isImm = true;
                    lane.imm   = bytes == 8 ? ops[3].valueU64 : ops[3].valueU64 & ((1ULL << (bytes * 8)) - 1);
                }
                else
                {
                    lane.reg = ops[1].reg;
                    if (!lane.reg.isVirtualInt())
                        return false;
                    const uint32_t atStore = ctx.ssa->reachingValueId(lane.reg, ref);
                    if (atStore == MicroSsaState::K_INVALID_VALUE || atStore != ctx.ssa->reachingValueId(lane.reg, loadRef))
                        return false;
                    lane.valueId = atStore;
                }
                outLanes[laneIndex] = lane;
                covered[laneIndex]  = true;
                coveredBytes += bytes;
                outStoreRefs.push_back(ref);
            }
            return coveredBytes == 16;
        }

        // The instructions that build the vector, each defining a fresh
        // register the next reads; the last one is rewritten onto the load.
        struct Step
        {
            MicroInstrOpcode  op     = MicroInstrOpcode::Nop;
            uint8_t           numOps = 0;
            MicroInstrOperand ops[6] = {};
        };

        struct Plan
        {
            Context&              ctx;
            uint32_t              laneBytes;
            SmallVector<Step, 24> steps;
            bool                  failed = false;

            MicroReg freshFloat()
            {
                if (ctx.nextVirtualFloatRegIndex >= MicroReg::K_MAX_INDEX)
                    failed = true;
                return MicroReg::virtualFloatReg(ctx.nextVirtualFloatRegIndex++);
            }

            MicroReg freshInt()
            {
                if (ctx.nextVirtualIntRegIndex >= MicroReg::K_MAX_INDEX)
                    failed = true;
                return MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
            }

            MicroOp insertOp() const { return laneBytes == 1 ? MicroOp::VecInsert8 : laneBytes == 2 ? MicroOp::VecInsert16
                                                                                 : laneBytes == 4   ? MicroOp::VecInsert32
                                                                                                    : MicroOp::VecInsert64; }
            MicroOp unpackOp(const uint32_t bytes) const { return bytes == 1 ? MicroOp::VecUnpackLo8 : bytes == 2 ? MicroOp::VecUnpackLo16
                                                                                                   : bytes == 4   ? MicroOp::VecUnpackLo32
                                                                                                                  : MicroOp::VecUnpackLo64; }

            // The lane's scalar in an integer register: the register it came
            // from, or an immediate materialized.
            MicroReg scalarReg(const Lane& lane)
            {
                if (!lane.isImm)
                    return lane.reg;
                const MicroReg reg = freshInt();
                Step&          s   = steps.emplace_back();
                s.op               = MicroInstrOpcode::LoadRegImm;
                s.numOps           = 3;
                s.ops[0].reg       = reg;
                s.ops[1].opBits    = laneBytes == 8 ? MicroOpBits::B64 : MicroOpBits::B32;
                s.ops[2].setImmediateValue(ApInt(lane.imm, laneBytes == 8 ? 64 : 32));
                return reg;
            }

            MicroReg clear()
            {
                const MicroReg reg = freshFloat();
                Step&          s   = steps.emplace_back();
                s.op               = MicroInstrOpcode::ClearReg;
                s.numOps           = 2;
                s.ops[0].reg       = reg;
                s.ops[1].opBits    = MicroOpBits::B128;
                return reg;
            }

            MicroReg moveFirstLane(const Lane& lane)
            {
                const MicroReg src = scalarReg(lane);
                const MicroReg reg = freshFloat();
                Step&          s   = steps.emplace_back();
                s.op               = MicroInstrOpcode::LoadRegReg;
                s.numOps           = 3;
                s.ops[0].reg       = reg;
                s.ops[1].reg       = src;
                s.ops[2].opBits    = laneBytes == 8 ? MicroOpBits::B64 : MicroOpBits::B32;
                return reg;
            }

            MicroReg insert(const MicroReg into, const Lane& lane, const uint32_t laneIndex)
            {
                const MicroReg src = scalarReg(lane);
                const MicroReg reg = freshFloat();
                Step&          s   = steps.emplace_back();
                s.op               = MicroInstrOpcode::OpTernaryRegRegRegImm;
                s.numOps           = 6;
                s.ops[0].reg       = reg;
                s.ops[1].reg       = into;
                s.ops[2].reg       = src;
                s.ops[3].opBits    = MicroOpBits::B128;
                s.ops[4].microOp   = insertOp();
                s.ops[5].valueU64  = laneIndex;
                return reg;
            }

            MicroReg unpackWithSelf(const MicroReg src, const uint32_t bytes)
            {
                const MicroReg reg = freshFloat();
                Step&          s   = steps.emplace_back();
                s.op               = MicroInstrOpcode::OpBinaryRegRegReg;
                s.numOps           = 5;
                s.ops[0].reg       = reg;
                s.ops[1].reg       = src;
                s.ops[2].reg       = src;
                s.ops[3].opBits    = MicroOpBits::B128;
                s.ops[4].microOp   = unpackOp(bytes);
                return reg;
            }

            MicroReg broadcastDword(const MicroReg src)
            {
                const MicroReg reg = freshFloat();
                Step&          s   = steps.emplace_back();
                s.op               = MicroInstrOpcode::VecShuffleRegRegImm;
                s.numOps           = 4;
                s.ops[0].reg       = reg;
                s.ops[1].reg       = src;
                s.ops[2].opBits    = MicroOpBits::B128;
                s.ops[3].valueU64  = 0;
                return reg;
            }

            // A register whose first `count` lanes are the given ones; the
            // lanes beyond are unspecified, and every later step reads only
            // the lanes this one defines. The initial move copies a qword
            // for a 64-bit lane and a dword for narrower lanes. A zero lane
            // sharing that dword must overwrite its bits from the source.
            MicroReg buildDirect(std::span<const Lane> lanes)
            {
                const uint32_t count      = static_cast<uint32_t>(lanes.size());
                const uint32_t dwordLanes = 4 / laneBytes;

                // An immediate costs its materialization on top of the insert.
                uint32_t viaMove  = lanes[0].isImm ? MicroOptimizationLimits::InstructionCombineBuildVector::K_IMMEDIATE_INSERT_COST : MicroOptimizationLimits::InstructionCombineBuildVector::K_REGISTER_INSERT_COST;
                uint32_t viaClear = MicroOptimizationLimits::InstructionCombineBuildVector::K_VECTOR_CLEAR_COST;
                for (uint32_t i = 0; i < count; ++i)
                {
                    const bool     zero = isZeroLane(lanes[i]);
                    const uint32_t cost = lanes[i].isImm ? MicroOptimizationLimits::InstructionCombineBuildVector::K_IMMEDIATE_INSERT_COST : MicroOptimizationLimits::InstructionCombineBuildVector::K_REGISTER_INSERT_COST;
                    if (i > 0 && (!zero || i < dwordLanes))
                        viaMove += cost;
                    if (!zero)
                        viaClear += cost;
                }

                if (viaClear <= viaMove)
                {
                    MicroReg reg = clear();
                    for (uint32_t i = 0; i < count; ++i)
                    {
                        if (!isZeroLane(lanes[i]))
                            reg = insert(reg, lanes[i], i);
                    }
                    return reg;
                }

                MicroReg reg = moveFirstLane(lanes[0]);
                for (uint32_t i = 1; i < count; ++i)
                {
                    if (!isZeroLane(lanes[i]) || i < dwordLanes)
                        reg = insert(reg, lanes[i], i);
                }
                return reg;
            }

            // A register whose first lanes are the given ones. Lanes equal to
            // their neighbor in pairs come from interleaving the vector of
            // one lane per pair with itself.
            MicroReg build(std::span<const Lane> lanes)
            {
                const uint32_t count = static_cast<uint32_t>(lanes.size());
                if (count >= 2 && count % 2 == 0)
                {
                    bool pairs = true;
                    for (uint32_t i = 0; i < count && pairs; i += 2)
                        pairs = sameLane(lanes[i], lanes[i + 1]);
                    if (pairs)
                    {
                        SmallVector<Lane, 16> half;
                        for (uint32_t i = 0; i < count; i += 2)
                            half.push_back(lanes[i]);
                        const MicroReg reg = build(half.span());
                        return unpackWithSelf(reg, laneBytes);
                    }
                }
                return buildDirect(lanes);
            }

            // The whole vector: the smallest repeating unit built, then
            // broadcast over the sixteen bytes.
            MicroReg buildVector(std::span<const Lane> lanes)
            {
                const uint32_t count = static_cast<uint32_t>(lanes.size());

                bool allZero = true;
                for (const Lane& lane : lanes)
                    allZero = allZero && isZeroLane(lane);
                if (allZero)
                    return clear();

                uint32_t period = count;
                for (uint32_t p = 1; p < count; ++p)
                {
                    if (count % p != 0)
                        continue;
                    bool repeats = true;
                    for (uint32_t i = 0; i + p < count && repeats; ++i)
                        repeats = sameLane(lanes[i], lanes[i + p]);
                    if (repeats)
                    {
                        period = p;
                        break;
                    }
                }

                MicroReg reg       = build(lanes.subspan(0, period));
                uint32_t unitBytes = period * laneBytes;
                while (unitBytes < 4)
                {
                    reg = unpackWithSelf(reg, unitBytes);
                    unitBytes *= 2;
                }
                if (unitBytes == 4)
                    return broadcastDword(reg);
                if (unitBytes == 8)
                    return unpackWithSelf(reg, 8);
                return reg;
            }

            // A vector that is `whole` but for the lanes written after it.
            MicroReg updateVector(const MicroReg whole, std::span<const Lane> lanes)
            {
                MicroReg reg = whole;
                for (uint32_t i = 0; i < lanes.size(); ++i)
                {
                    if (!lanes[i].fromWhole)
                        reg = insert(reg, lanes[i], i);
                }
                return reg;
            }
        };
    }

    // A whole-record load followed only by scalar projections need not pass
    // through the vector file. Read each demanded field at the original load,
    // so stores and address changes before its later users keep their ordering.
    // Narrow field reads also let ordinary forwarding remove a wide reload
    // behind separate field stores without rebuilding an intermediate vector.
    bool tryScalarizeVectorLoad(Context& ctx, const MicroInstrRef loadRef, const MicroInstr& loadInst)
    {
        if (ctx.isClaimed(loadRef) || ctx.isRelocated(loadRef) || !ctx.ssa)
            return false;
        const auto* load = loadInst.ops(*ctx.operands);
        if (!load || load[2].opBits != MicroOpBits::B128 || !load[0].reg.isVirtualFloat() || !load[1].reg.isAnyInt())
            return false;
        uint32_t valueId = MicroSsaState::K_INVALID_VALUE;
        if (!ctx.ssa->defValue(load[0].reg, loadRef, valueId))
            return false;
        const auto* value = ctx.ssa->valueInfo(valueId);
        if (!value)
            return false;

        struct Projection
        {
            MicroInstrRef ref;
            uint32_t      lane;
        };
        SmallVector<Projection>    projections;
        SmallVector<MicroInstrRef> shuffles;
        bool                       needed[2] = {};
        for (const auto& use : value->uses)
        {
            if (use.isPhi())
            {
                const auto* phi = ctx.ssa->phiInfo(use.phiIndex);
                if (!phi || ctx.ssa->transitiveInstructionUseCount(phi->resultValueId, 1))
                    return false;
                continue;
            }
            auto        projectionRef = use.instRef;
            const auto* inst          = ctx.storage->ptr(projectionRef);
            const auto* ops           = inst ? inst->ops(*ctx.operands) : nullptr;
            MicroReg    source        = load[0].reg;
            uint32_t    lane          = 0;
            if (!inst || !ops || ctx.isClaimed(projectionRef) || ctx.isRelocated(projectionRef))
                return false;
            if (inst->op == MicroInstrOpcode::VecShuffleRegRegImm)
            {
                // PSHUFD must keep the two dwords of one qword in order.
                // The other output qword is immaterial to its sole reader.
                const uint64_t low = ops[3].valueU64 & 15;
                if (ops[1].reg != source || !ops[0].reg.isVirtualFloat() || ops[2].opBits != MicroOpBits::B128 ||
                    (low != 4 && low != 14))
                    return false;
                uint32_t shuffledValue = MicroSsaState::K_INVALID_VALUE;
                if (!ctx.ssa->defValue(ops[0].reg, projectionRef, shuffledValue))
                    return false;
                shuffles.push_back(projectionRef);
                source        = ops[0].reg;
                lane          = low == 14 ? 1 : 0;
                projectionRef = singleDirectInstructionUse(*ctx.ssa, shuffledValue);
                if (!projectionRef.isValid() || ctx.isClaimed(projectionRef) || ctx.isRelocated(projectionRef))
                    return false;
                inst = ctx.storage->ptr(projectionRef);
                ops  = inst ? inst->ops(*ctx.operands) : nullptr;
            }
            // The field may land in a physical register directly: an interface's receiver goes
            // straight to its argument register.
            if (!inst || !ops || inst->op != MicroInstrOpcode::LoadRegReg ||
                !ops[0].reg.isAnyInt() || ops[1].reg != source || ops[2].opBits != MicroOpBits::B64)
                return false;
            projections.push_back({projectionRef, lane});
            needed[lane] = true;
        }
        if (projections.empty())
            return false;
        for (uint32_t lane = 0; lane < 2; ++lane)
            if (needed[lane] && !X64Immediate::canEncodeSigned32(load[3].valueU64 + lane * 8))
                return false;

        ctx.ensureVirtualIndices();
        const uint32_t count = static_cast<uint32_t>(needed[0]) + static_cast<uint32_t>(needed[1]);
        if (ctx.nextVirtualIntRegIndex > MicroReg::K_MAX_INDEX - count)
            return false;
        // All references passed the claim checks above, and no mutation has
        // occurred. Own them together before queuing any part of the rewrite.
        ctx.claimed.insert(loadRef.get());
        for (const auto& projection : projections)
            ctx.claimed.insert(projection.ref.get());
        for (const auto ref : shuffles)
            ctx.claimed.insert(ref.get());

        MicroReg fields[2] = {MicroReg::invalid(), MicroReg::invalid()};
        for (uint32_t lane = 0; lane < 2; ++lane)
        {
            if (!needed[lane])
                continue;
            fields[lane]                = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
            MicroInstrOperand scalar[4] = {load[0], load[1], load[2], load[3]};
            scalar[0].reg               = fields[lane];
            scalar[2].opBits            = MicroOpBits::B64;
            scalar[3].valueU64 += lane * 8;
            ctx.emitInsertBefore(loadRef, MicroInstrOpcode::LoadRegMem, scalar);
        }
        for (const auto& projection : projections)
        {
            const auto*       ops     = ctx.storage->ptr(projection.ref)->ops(*ctx.operands);
            MicroInstrOperand copy[3] = {ops[0], ops[1], ops[2]};
            copy[1].reg               = fields[projection.lane];
            ctx.emitRewrite(projection.ref, MicroInstrOpcode::LoadRegReg, copy);
        }
        for (const auto ref : shuffles)
            ctx.emitErase(ref);
        ctx.emitErase(loadRef);
        return true;
    }

    // A computed wide vector sometimes has to spill only to support an indexed
    // scalar load. Keep the memory form when the index or address can leave
    // this frame object, or when another instruction can read the stored bytes.
    bool tryExtractIndexedVectorLane(Context& ctx, const MicroInstrRef loadRef, const MicroInstr& loadInst)
    {
        if (ctx.isClaimed(loadRef) || ctx.isRelocated(loadRef) || !ctx.ssa || !ctx.passContext)
            return false;

        const MicroInstrOperand* loadOps = loadInst.ops(*ctx.operands);
        if (!loadOps || loadOps[3].opBits != MicroOpBits::B32 || loadOps[4].opBits != MicroOpBits::B64 ||
            loadOps[5].valueU64 != 4 || !loadOps[0].reg.isVirtualInt() || !loadOps[2].reg.isVirtualInt())
            return false;

        const MicroReg base = loadOps[1].reg;
        if (!base.isVirtualInt() || base != ctx.passContext->debugStackBaseVirtualReg)
            return false;

        const MicroInstrRef storeRef = ctx.storage->findPreviousInstructionRef(loadRef);
        const MicroInstr*   store    = ctx.storage->ptr(storeRef);
        if (!store || store->op != MicroInstrOpcode::StoreVecMemReg || ctx.isClaimed(storeRef) || ctx.isRelocated(storeRef))
            return false;

        const uint64_t           slotOffset = loadOps[6].valueU64;
        const MicroInstrOperand* storeOps   = store->ops(*ctx.operands);
        if (!storeOps || storeOps[0].reg != base || storeOps[2].opBits != MicroOpBits::B256 ||
            storeOps[3].valueU64 != slotOffset || !storeOps[1].reg.isVirtualFloat())
            return false;

        const uint32_t vectorBytes = getNumBytes(MicroOpBits::B256);
        const uint32_t laneBytes   = getNumBytes(MicroOpBits::B32);
        const MicroReg index       = loadOps[2].reg;
        const uint32_t indexValue  = ctx.ssa->reachingValueId(index, loadRef);
        if (indexValue == MicroSsaState::K_INVALID_VALUE || valueUpperBoundOf(ctx, indexValue) >= vectorBytes / laneBytes)
            return false;

        if (!hasExactFrameObject(*ctx.passContext, slotOffset, vectorBytes))
            return false;

        if (slotHasOtherReaders(ctx, base, slotOffset, vectorBytes, loadRef, {storeRef}))
            return false;

        ctx.ensureVirtualIndices();
        if (ctx.nextVirtualFloatRegIndex > MicroReg::K_MAX_INDEX - 2 || !ctx.claimAll({storeRef, loadRef}))
            return false;

        const MicroReg control  = MicroReg::virtualFloatReg(ctx.nextVirtualFloatRegIndex++);
        const MicroReg shuffled = MicroReg::virtualFloatReg(ctx.nextVirtualFloatRegIndex++);

        MicroInstrOperand indexMove[3];
        indexMove[0].reg    = control;
        indexMove[1].reg    = index;
        indexMove[2].opBits = MicroOpBits::B32;
        ctx.emitInsertBefore(loadRef, MicroInstrOpcode::LoadRegReg, indexMove);

        MicroInstrOperand permute[5];
        permute[0].reg     = shuffled;
        permute[1].reg     = control;
        permute[2].reg     = storeOps[1].reg;
        permute[3].opBits  = MicroOpBits::B256;
        permute[4].microOp = MicroOp::VecPermD32;
        ctx.emitInsertBefore(loadRef, MicroInstrOpcode::OpBinaryRegRegReg, permute);

        MicroInstrOperand laneMove[3];
        laneMove[0].reg    = loadOps[0].reg;
        laneMove[1].reg    = shuffled;
        laneMove[2].opBits = MicroOpBits::B32;
        ctx.emitRewrite(loadRef, MicroInstrOpcode::LoadRegReg, laneMove);
        ctx.emitErase(storeRef);
        return true;
    }

    // A comparison bounds the address only when its successful edge is the
    // only way into a node that dominates the indexed store. The comparison
    // and branch stay in place, including the out-of-bounds path.
    bool laneIndexBoundedByBranch(Context& ctx, const MicroInstrRef updateRef, const uint32_t indexValue, const uint32_t laneCount)
    {
        if (!ctx.builder)
            return false;
        const auto* value = ctx.ssa->valueInfo(indexValue);
        if (!value)
            return false;

        for (const MicroSsaState::UseSite& use : value->uses)
        {
            if (use.isPhi())
                continue;
            const MicroInstr* compare = ctx.instruction(use.instRef);
            if (!compare || compare->op != MicroInstrOpcode::CmpRegImm)
                continue;
            const MicroInstrOperand* cmp = compare->ops(*ctx.operands);
            if (!cmp || cmp[2].hasWideImmediateValue() || cmp[2].valueU64 > laneCount ||
                (cmp[1].opBits != MicroOpBits::B64 && (cmp[1].opBits != MicroOpBits::B32 || !isValueZeroExtended32(ctx, indexValue))))
                continue;

            const MicroInstrRef      branchRef = ctx.nextRef(use.instRef);
            const MicroInstr*        branch    = ctx.instruction(branchRef);
            const MicroInstrOperand* args      = branch ? branch->ops(*ctx.operands) : nullptr;
            uint32_t                 targetId  = 0;
            if (!branch || branch->op != MicroInstrOpcode::JumpCond || !MicroLabelHelpers::tryGetJumpTargetLabelId(targetId, *branch, args))
                continue;

            const MicroControlFlowGraph& cfg         = ctx.builder->controlFlowGraph();
            const uint32_t               branchIndex = cfg.indexOf(branchRef);
            const uint32_t               updateIndex = cfg.indexOf(updateRef);
            if (branchIndex == MicroControlFlowGraph::K_NO_INDEX || updateIndex == MicroControlFlowGraph::K_NO_INDEX || cfg.successors(branchIndex).size() != 2)
                continue;

            const uint32_t target      = cfg.indexOfLabel(targetId);
            const uint32_t fallthrough = branchIndex + 1;
            if (target == MicroControlFlowGraph::K_NO_INDEX || target == fallthrough || fallthrough >= cfg.instructionCount())
                continue;
            MicroCond condition = args[0].cpuCond;
            uint32_t  bounded   = target;
            if (condition == MicroCond::Above || condition == MicroCond::AboveOrEqual)
            {
                bounded = fallthrough;
                if (!MicroPassHelpers::invertCondition(condition, condition))
                    continue;
            }
            if (condition != MicroCond::Below && (condition != MicroCond::BelowOrEqual || cmp[2].valueU64 == laneCount))
                continue;

            const auto& incoming = cfg.predecessors(bounded);
            if (incoming.size() != 1 || incoming.front() != branchIndex)
                continue;
            const auto* dominators = ctx.guardDominators();
            if (dominators && dominators->dominates(bounded, updateIndex))
                return true;
        }
        return false;
    }

    // A masked dword update to a private 256-bit frame temporary can stay in
    // registers. Reloading the whole vector after a narrow store makes the CPU
    // wait for both stores rather than forwarding one complete vector.
    bool tryUpdateIndexedDword(Context& ctx, const MicroInstrRef loadRef, const MicroInstrOperand* load)
    {
        const uint32_t vectorBytes = getNumBytes(MicroOpBits::B256);
        const uint32_t laneBytes   = getNumBytes(MicroOpBits::B32);
        const MicroReg base        = load[1].reg;
        const uint64_t offset      = load[3].valueU64;
        if (!ctx.passContext || !base.isVirtualInt() || !load[0].reg.isVirtualFloat() ||
            base != ctx.passContext->debugStackBaseVirtualReg)
            return false;

        const MicroInstrRef updateRef = ctx.storage->findPreviousInstructionRef(loadRef);
        const MicroInstr*   update    = ctx.storage->ptr(updateRef);
        if (!update || update->op != MicroInstrOpcode::LoadAmcMemReg || ctx.isClaimed(updateRef) || ctx.isRelocated(updateRef))
            return false;
        const MicroInstrOperand* updateOps = update->ops(*ctx.operands);
        if (!updateOps || updateOps[0].reg != base || !updateOps[1].reg.isVirtualInt() || !updateOps[2].reg.isVirtualInt() ||
            updateOps[3].opBits != MicroOpBits::B64 || updateOps[4].opBits != MicroOpBits::B32 ||
            updateOps[5].valueU64 != laneBytes || updateOps[6].valueU64 != offset)
            return false;

        const MicroReg index      = updateOps[1].reg;
        const uint32_t indexValue = ctx.ssa->reachingValueId(index, updateRef);
        if (indexValue == MicroSsaState::K_INVALID_VALUE)
            return false;

        MicroStorage::Iterator it{ctx.storage, updateRef};
        --it;
        for (uint32_t step = 0; it.current.isValid() && step < K_MAX_BUILD_WINDOW; ++step, --it)
        {
            if (it->op == MicroInstrOpcode::StoreVecMemReg)
                break;
            if (it->op != MicroInstrOpcode::OpBinaryRegImm && it->op != MicroInstrOpcode::LoadRegReg)
                return false;
        }
        if (!it.current.isValid() || it->op != MicroInstrOpcode::StoreVecMemReg)
            return false;

        const MicroInstrRef      storeRef = it.current;
        const MicroInstrOperand* store    = it->ops(*ctx.operands);
        if (!store || ctx.isClaimed(storeRef) || ctx.isRelocated(storeRef) || store[0].reg != base ||
            !store[1].reg.isVirtualFloat() || store[2].opBits != MicroOpBits::B256 || store[3].valueU64 != offset ||
            !ctx.ssa->sameValueAt(base, storeRef, loadRef) || !ctx.ssa->sameValueAt(store[1].reg, storeRef, loadRef))
            return false;

        const uint32_t laneCount = vectorBytes / laneBytes;
        if (valueUpperBoundOf(ctx, indexValue) >= laneCount && !laneIndexBoundedByBranch(ctx, updateRef, indexValue, laneCount))
            return false;

        if (!hasExactFrameObject(*ctx.passContext, offset, vectorBytes) ||
            slotHasOtherReaders(ctx, base, offset, vectorBytes, loadRef, {updateRef, storeRef}))
            return false;

        ctx.ensureVirtualIndices();
        if (ctx.nextVirtualIntRegIndex == MicroReg::K_MAX_INDEX || ctx.nextVirtualFloatRegIndex > MicroReg::K_MAX_INDEX - 8 ||
            !ctx.claimAll({storeRef, updateRef, loadRef}))
            return false;

        const auto emitCopy = [&](MicroReg destination, MicroReg source, MicroOpBits bits) {
            MicroInstrOperand operands[3];
            operands[0].reg    = destination;
            operands[1].reg    = source;
            operands[2].opBits = bits;
            ctx.emitInsertBefore(loadRef, MicroInstrOpcode::LoadRegReg, operands);
        };
        const auto emitUnary = [&](MicroReg destination, MicroReg source, MicroOp operation, MicroOpBits bits) {
            MicroInstrOperand operands[4];
            operands[0].reg     = destination;
            operands[1].reg     = source;
            operands[2].opBits  = bits;
            operands[3].microOp = operation;
            ctx.emitInsertBefore(loadRef, MicroInstrOpcode::VecUnaryRegReg, operands);
        };
        const auto newVector = [&] {
            return MicroReg::virtualFloatReg(ctx.nextVirtualFloatRegIndex++);
        };

        const MicroReg countBytes = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
        const MicroReg bytes      = newVector();
        const MicroReg words      = newVector();
        const MicroReg dwords     = newVector();
        const MicroReg scalarLane = newVector();
        const MicroReg allLanes   = newVector();
        const MicroReg mask       = newVector();
        const MicroReg scalarData = newVector();
        const MicroReg data       = newVector();
        const MicroReg result     = load[0].reg;

        MicroInstrOperand immediate[3];
        immediate[0].reg      = countBytes;
        immediate[1].opBits   = MicroOpBits::B64;
        immediate[2].valueU64 = 0x0706050403020100;
        ctx.emitInsertBefore(loadRef, MicroInstrOpcode::LoadRegImm, immediate);
        emitCopy(bytes, countBytes, MicroOpBits::B64);
        emitUnary(words, bytes, MicroOp::VecWidenLoU8, MicroOpBits::B128);
        emitUnary(dwords, words, MicroOp::VecWidenLoU16, MicroOpBits::B256);
        emitCopy(scalarLane, index, MicroOpBits::B32);
        emitUnary(allLanes, scalarLane, MicroOp::VecBroadcast32, MicroOpBits::B256);

        MicroInstrOperand compare[5];
        compare[0].reg     = mask;
        compare[1].reg     = dwords;
        compare[2].reg     = allLanes;
        compare[3].opBits  = MicroOpBits::B256;
        compare[4].microOp = MicroOp::VecCmpEq32;
        ctx.emitInsertBefore(loadRef, MicroInstrOpcode::OpBinaryRegRegReg, compare);

        emitCopy(scalarData, updateOps[2].reg, MicroOpBits::B32);
        emitUnary(data, scalarData, MicroOp::VecBroadcast32, MicroOpBits::B256);
        emitCopy(result, store[1].reg, MicroOpBits::B256);

        MicroInstrOperand blend[5];
        blend[0].reg     = result;
        blend[1].reg     = data;
        blend[2].reg     = mask;
        blend[3].opBits  = MicroOpBits::B256;
        blend[4].microOp = MicroOp::VecBlendVB;
        ctx.emitRewrite(loadRef, MicroInstrOpcode::OpTernaryRegRegReg, blend);
        ctx.emitErase(updateRef);
        ctx.emitErase(storeRef);
        return true;
    }

    bool tryBuildVectorFromStores(Context& ctx, const MicroInstrRef loadRef, const MicroInstr& loadInst)
    {
        if (ctx.isClaimed(loadRef) || ctx.isRelocated(loadRef) || !ctx.ssa)
            return false;

        // ops: [0] dst, [1] base, [2] opBits, [3] offset
        const MicroInstrOperand* loadOps = loadInst.ops(*ctx.operands);
        if (!loadOps)
            return false;
        if (loadInst.op == MicroInstrOpcode::LoadVecRegMem && loadOps[2].opBits == MicroOpBits::B256)
            return tryUpdateIndexedDword(ctx, loadRef, loadOps);
        if (loadOps[2].opBits != MicroOpBits::B128)
            return false;
        const MicroReg dst        = loadOps[0].reg;
        const MicroReg base       = loadOps[1].reg;
        const uint64_t slotOffset = loadOps[3].valueU64;
        if (!dst.isVirtualFloat() || !base.isVirtualInt() || !isFrameDerivedAddress(ctx, base, loadRef))
            return false;

        SmallVector<Lane, 16>          lanes;
        SmallVector<MicroInstrRef, 16> storeRefs;
        uint32_t                       laneBytes = 0;
        MicroReg                       whole     = MicroReg::invalid();
        if (!collectStores(ctx, loadRef, base, slotOffset, lanes, laneBytes, storeRefs, whole))
            return false;
        // Two qword stores can also fill an aggregate field. Restrict a fresh
        // pair to one complete frame object and keep the reader proof below.
        if (laneBytes == 8 && !whole.isValid() &&
            (!ctx.passContext || ctx.passContext->debugStackBaseVirtualReg != base ||
             !hasExactFrameObject(*ctx.passContext, slotOffset, 16)))
            return false;
        for (const MicroInstrRef ref : storeRefs)
        {
            if (ctx.isClaimed(ref) || ctx.isRelocated(ref))
                return false;
        }
        if (slotHasOtherReaders(ctx, base, slotOffset, 16, loadRef, storeRefs))
            return false;

        // The queue has not mutated the IR, so these are the same indices an
        // eager function scan would find. Initialize before saving the counters:
        // a rejected plan rolls back allocations without repeating the scans.
        ctx.ensureVirtualIndices();
        const uint32_t savedFloat = ctx.nextVirtualFloatRegIndex;
        const uint32_t savedInt   = ctx.nextVirtualIntRegIndex;
        Plan           plan{ctx, laneBytes};
        if (whole.isValid())
            plan.updateVector(whole, lanes.span());
        else
            plan.buildVector(lanes.span());
        if (plan.failed || plan.steps.empty() || plan.steps.size() > storeRefs.size() + 1)
        {
            ctx.nextVirtualFloatRegIndex = savedFloat;
            ctx.nextVirtualIntRegIndex   = savedInt;
            return false;
        }

        // These distinct references passed the claim and relocation guards
        // above. Building the plan only changed its steps and register counters.
        ctx.claimed.insert(loadRef.get());
        for (const MicroInstrRef ref : storeRefs)
            ctx.claimed.insert(ref.get());

        // Every step but the last goes before the load; the last becomes the
        // load, writing its register.
        for (size_t i = 0; i + 1 < plan.steps.size(); ++i)
        {
            const Step& step = plan.steps[i];
            ctx.emitInsertBefore(loadRef, step.op, std::span<const MicroInstrOperand>(step.ops, step.numOps));
        }
        Step last       = plan.steps.back();
        last.ops[0].reg = dst;
        ctx.emitRewrite(loadRef, last.op, std::span<const MicroInstrOperand>(last.ops, last.numOps), true);
        for (const MicroInstrRef ref : storeRefs)
            ctx.emitErase(ref);
        return true;
    }

    namespace
    {
        // A part of a scalar slot: the bytes one store wrote, from a register
        // or an immediate.
        struct ScalarPiece
        {
            uint32_t rel   = 0;
            uint32_t bytes = 0;
            bool     isImm = false;
            uint64_t imm   = 0;
            MicroReg reg   = MicroReg::invalid();
        };

        // The stores that together wrote the slot, walked backwards from the
        // load in a straight line, the latest store to a byte winning. A
        // register store must still be whole where the load reads; the bytes
        // of an immediate fill whatever later stores left.
        bool collectScalarStores(const Context& ctx, const MicroInstrRef loadRef, const MicroReg base, const uint64_t slotOffset, const uint32_t slotBytes, SmallVector<ScalarPiece, 8>& outPieces, SmallVector<MicroInstrRef, 16>& outStoreRefs)
        {
            uint32_t       covered = 0;
            const uint32_t full    = (1u << slotBytes) - 1;

            // Once every byte is known, the walk goes on only to pick up the
            // stores the later ones overwrote, and stops quietly where the
            // straight line or the slot's own stores end.
            MicroStorage::Iterator it{ctx.storage, loadRef};
            --it;
            for (uint32_t step = 0; it.current.isValid() && step < K_MAX_BUILD_WINDOW; ++step, --it)
            {
                const MicroInstrRef ref      = it.current;
                const bool          trailing = covered == full;
                const MicroInstr*   inst     = &*it;
                if (isControlOrCall(*inst))
                    return trailing;
                const MicroInstrOperand* ops = inst->ops(*ctx.operands);
                if (!ops)
                    return trailing;

                const MicroInstrUseDef* useDef = ctx.ssa->instrUseDef(ref);
                if (useDef && std::ranges::find(useDef->defs, base) != useDef->defs.end())
                    return trailing;

                const bool storeReg = inst->op == MicroInstrOpcode::LoadMemReg;
                const bool storeImm = inst->op == MicroInstrOpcode::LoadMemImm;
                if (!storeReg && !storeImm)
                {
                    if (writesMemory(*inst))
                        return trailing;
                    continue;
                }

                // LoadMemReg: [0] base, [1] src, [2] opBits, [3] offset
                // LoadMemImm: [0] base, [1] opBits, [2] offset, [3] imm
                const MicroReg    storeBase = ops[0].reg;
                const MicroOpBits bits      = storeReg ? ops[2].opBits : ops[1].opBits;
                uint64_t          offset    = storeReg ? ops[3].valueU64 : ops[2].valueU64;
                const uint32_t    bytes     = getNumBytes(bits);
                uint64_t          aliasAt   = 0;
                if (storeBase != base && resolveBaseAlias(ctx, storeBase, base, ref, loadRef, aliasAt))
                    offset += aliasAt;
                else if (storeBase != base)
                {
                    if (!isFrameDerivedAddress(ctx, storeBase, ref))
                        return trailing;
                    continue;
                }
                if (!rangesOverlap(offset, bytes, slotOffset, slotBytes))
                    continue;
                if (offset < slotOffset || offset + bytes > slotOffset + slotBytes || !bytes || bytes > 8)
                    return trailing;

                const uint32_t rel  = static_cast<uint32_t>(offset - slotOffset);
                const uint32_t mask = ((1u << bytes) - 1) << rel;
                if ((covered & mask) == mask)
                {
                    // Overwritten by later stores before the load, the only
                    // reader: it goes with them.
                    if (!ctx.isClaimed(ref) && !ctx.isRelocated(ref))
                        outStoreRefs.push_back(ref);
                    continue;
                }
                if (storeReg)
                {
                    if (covered & mask)
                        return false;
                    ScalarPiece piece;
                    piece.rel   = rel;
                    piece.bytes = bytes;
                    piece.reg   = ops[1].reg;
                    if (!piece.reg.isVirtualInt())
                        return false;
                    if (!ctx.ssa->sameValueAt(piece.reg, ref, loadRef))
                        return false;
                    outPieces.push_back(piece);
                }
                else
                {
                    const uint64_t value = bytes == 8 ? ops[3].valueU64 : ops[3].valueU64 & ((1ULL << (bytes * 8)) - 1);
                    for (uint32_t b = 0; b < bytes; ++b)
                    {
                        if (covered & (1u << (rel + b)))
                            continue;
                        ScalarPiece piece;
                        piece.rel   = rel + b;
                        piece.bytes = 1;
                        piece.isImm = true;
                        piece.imm   = (value >> (b * 8)) & 0xFF;
                        outPieces.push_back(piece);
                    }
                }
                covered |= mask;
                outStoreRefs.push_back(ref);
            }
            return covered == full;
        }
    }

    // A small aggregate built through the frame and read back whole, as a
    // struct returned or passed in one register is:
    //
    //     LoadMemImm  [fb+o],   0, b64          t0 = x (b32)
    //     LoadMemReg  [fb+o],   x, b32    ->    t1 = y (b32)
    //     LoadMemReg  [fb+o+4], y, b32          t1 <<= 32
    //     LoadRegMem  v, [fb+o], b64            t0 |= t1
    //                                           v = t0
    //
    // LLVM never puts such a value in memory: it is the fields shifted into
    // place, with the bytes no field wrote taken from the immediate that
    // cleared the slot. Nothing else may read the bytes the stores wrote,
    // since the stores go with the load.
    bool tryBuildScalarFromStores(Context& ctx, const MicroInstrRef loadRef, const MicroInstr& loadInst)
    {
        if (ctx.isClaimed(loadRef) || ctx.isRelocated(loadRef) || !ctx.ssa)
            return false;

        const MicroInstrOperand* loadOps = loadInst.ops(*ctx.operands);
        if (!loadOps)
            return false;
        const MicroOpBits loadBits = loadOps[2].opBits;
        if (loadBits != MicroOpBits::B16 && loadBits != MicroOpBits::B32 && loadBits != MicroOpBits::B64)
            return false;
        const MicroReg dst        = loadOps[0].reg;
        const MicroReg base       = loadOps[1].reg;
        const uint64_t slotOffset = loadOps[3].valueU64;
        const uint32_t slotBytes  = getNumBytes(loadBits);
        if (!dst.isVirtualInt() || !base.isVirtualInt() || dst == base || !isFrameDerivedAddress(ctx, base, loadRef))
            return false;

        SmallVector<ScalarPiece, 8>    pieces;
        SmallVector<MicroInstrRef, 16> storeRefs;
        if (!collectScalarStores(ctx, loadRef, base, slotOffset, slotBytes, pieces, storeRefs) || pieces.size() < 2)
            return false;
        for (const MicroInstrRef ref : storeRefs)
        {
            if (ctx.isClaimed(ref) || ctx.isRelocated(ref))
                return false;
        }
        if (slotHasOtherReaders(ctx, base, slotOffset, slotBytes, loadRef, storeRefs))
            return false;
        if (!ctx.areCpuFlagsDeadAfter(loadRef))
            return false;

        uint64_t                    immBits = 0;
        SmallVector<ScalarPiece, 8> regs;
        for (const ScalarPiece& piece : pieces)
        {
            if (piece.isImm)
                immBits |= piece.imm << (piece.rel * 8);
            else
                regs.push_back(piece);
        }

        const MicroOpBits wideBits = slotBytes == 8 ? MicroOpBits::B64 : MicroOpBits::B32;
        ctx.ensureVirtualIndices();
        if (ctx.nextVirtualIntRegIndex + regs.size() + 1 >= MicroReg::K_MAX_INDEX)
            return false;

        ctx.claimed.insert(loadRef.get());
        for (const MicroInstrRef ref : storeRefs)
            ctx.claimed.insert(ref.get());

        MicroReg accumulator = MicroReg::invalid();
        for (const ScalarPiece& piece : regs)
        {
            const MicroReg part = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
            if (piece.bytes == 4 || piece.bytes == 8)
            {
                MicroInstrOperand copy[3];
                copy[0].reg    = part;
                copy[1].reg    = piece.reg;
                copy[2].opBits = piece.bytes == 4 ? MicroOpBits::B32 : MicroOpBits::B64;
                ctx.emitInsertBefore(loadRef, MicroInstrOpcode::LoadRegReg, copy);
            }
            else
            {
                MicroInstrOperand extend[4];
                extend[0].reg    = part;
                extend[1].reg    = piece.reg;
                extend[2].opBits = wideBits;
                extend[3].opBits = piece.bytes == 1 ? MicroOpBits::B8 : MicroOpBits::B16;
                ctx.emitInsertBefore(loadRef, MicroInstrOpcode::LoadZeroExtRegReg, extend);
            }
            if (piece.rel)
            {
                MicroInstrOperand shift[4];
                shift[0].reg      = part;
                shift[1].opBits   = wideBits;
                shift[2].microOp  = MicroOp::ShiftLeft;
                shift[3].valueU64 = piece.rel * 8;
                ctx.emitInsertBefore(loadRef, MicroInstrOpcode::OpBinaryRegImm, shift);
            }
            if (!accumulator.isValid())
            {
                accumulator = part;
                continue;
            }
            MicroInstrOperand merge[4];
            merge[0].reg     = accumulator;
            merge[1].reg     = part;
            merge[2].opBits  = wideBits;
            merge[3].microOp = MicroOp::Or;
            ctx.emitInsertBefore(loadRef, MicroInstrOpcode::OpBinaryRegReg, merge);
        }

        if (!accumulator.isValid())
        {
            MicroInstrOperand load[3];
            load[0].reg      = dst;
            load[1].opBits   = loadBits;
            load[2].valueU64 = immBits;
            ctx.emitRewrite(loadRef, MicroInstrOpcode::LoadRegImm, load, true);
        }
        else
        {
            if (immBits)
            {
                const MicroReg    constant = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
                MicroInstrOperand load[3];
                load[0].reg      = constant;
                load[1].opBits   = wideBits;
                load[2].valueU64 = immBits;
                ctx.emitInsertBefore(loadRef, MicroInstrOpcode::LoadRegImm, load);
                MicroInstrOperand merge[4];
                merge[0].reg     = accumulator;
                merge[1].reg     = constant;
                merge[2].opBits  = wideBits;
                merge[3].microOp = MicroOp::Or;
                ctx.emitInsertBefore(loadRef, MicroInstrOpcode::OpBinaryRegReg, merge);
            }
            MicroInstrOperand result[3];
            result[0].reg    = dst;
            result[1].reg    = accumulator;
            result[2].opBits = loadBits;
            ctx.emitRewrite(loadRef, MicroInstrOpcode::LoadRegReg, result, true);
        }
        for (const MicroInstrRef ref : storeRefs)
            ctx.emitErase(ref);
        return true;
    }

    namespace
    {
        using MicroOptimizationLimits::InstructionCombineBuildVector::K_MAX_LANE_TREE_NODES;

        bool packedFloat64Op(const MicroOp op, MicroOp& outPacked)
        {
            switch (op)
            {
                case MicroOp::FloatAdd: outPacked = MicroOp::VecAddF64; return true;
                case MicroOp::FloatSubtract: outPacked = MicroOp::VecSubF64; return true;
                case MicroOp::FloatMultiply: outPacked = MicroOp::VecMulF64; return true;
                case MicroOp::FloatDivide: outPacked = MicroOp::VecDivF64; return true;
                default: return false;
            }
        }

        // A pair of lanes is either a pair of matching scalar operations, packed into one,
        // or a pair of values read at the interleave and interleaved there.
        struct LaneTreeEntry
        {
            MicroReg      low     = MicroReg::invalid();
            MicroReg      high    = MicroReg::invalid();
            uint32_t      left    = 0;
            uint32_t      right   = 0;
            MicroOp       op      = MicroOp::VecUnpackLo64;
            bool          leaf    = false;
            uint32_t      lowId   = 0;
            uint32_t      highId  = 0;
            MicroInstrRef lowDef  = MicroInstrRef::invalid();
            MicroInstrRef highDef = MicroInstrRef::invalid();
        };

        struct LaneTree
        {
            SmallVector<LaneTreeEntry, 16> entries;
            uint32_t                       nodes  = 0;
            uint32_t                       leaves = 0;
        };

        constexpr uint32_t K_NO_LANE_ENTRY = std::numeric_limits<uint32_t>::max();

        uint32_t collectLaneTree(const Context& ctx, LaneTree& tree, const MicroInstrRef unpackRef, const MicroReg low, const MicroInstrRef lowAt, const MicroReg high, const MicroInstrRef highAt)
        {
            const auto lowDef  = ctx.ssa->reachingDef(low, lowAt);
            const auto highDef = ctx.ssa->reachingDef(high, highAt);
            if (!lowDef.valid() || !highDef.valid() || !low.isAnyFloat() || !high.isAnyFloat())
                return K_NO_LANE_ENTRY;

            const MicroInstrOperand* lowOps   = lowDef.inst && !lowDef.isPhi ? lowDef.inst->ops(*ctx.operands) : nullptr;
            const MicroInstrOperand* highOps  = highDef.inst && !highDef.isPhi ? highDef.inst->ops(*ctx.operands) : nullptr;
            MicroOp                  packedOp = MicroOp::VecUnpackLo64;
            const bool               packable =
                tree.nodes < K_MAX_LANE_TREE_NODES && lowOps && highOps && lowDef.instRef != highDef.instRef &&
                lowDef.inst->op == MicroInstrOpcode::OpBinaryRegRegReg && highDef.inst->op == MicroInstrOpcode::OpBinaryRegRegReg &&
                lowOps[3].opBits == MicroOpBits::B64 && highOps[3].opBits == MicroOpBits::B64 && lowOps[4].microOp == highOps[4].microOp &&
                packedFloat64Op(lowOps[4].microOp, packedOp) && lowOps[0].reg == low && highOps[0].reg == high &&
                ctx.ssa->transitiveInstructionUseCount(lowDef.valueId, 2) == 1 && ctx.ssa->transitiveInstructionUseCount(highDef.valueId, 2) == 1;
            if (packable)
            {
                ++tree.nodes;
                LaneTreeEntry node;
                node.op      = packedOp;
                node.lowDef  = lowDef.instRef;
                node.highDef = highDef.instRef;
                node.left    = collectLaneTree(ctx, tree, unpackRef, lowOps[1].reg, lowDef.instRef, highOps[1].reg, highDef.instRef);
                if (node.left == K_NO_LANE_ENTRY)
                    return K_NO_LANE_ENTRY;
                node.right = collectLaneTree(ctx, tree, unpackRef, lowOps[2].reg, lowDef.instRef, highOps[2].reg, highDef.instRef);
                if (node.right == K_NO_LANE_ENTRY)
                    return K_NO_LANE_ENTRY;
                tree.entries.push_back(node);
                return static_cast<uint32_t>(tree.entries.size() - 1);
            }

            // The interleave reads both values where it stands.
            if (!ctx.ssa->sameValueAt(low, lowAt, unpackRef) || !ctx.ssa->sameValueAt(high, highAt, unpackRef))
                return K_NO_LANE_ENTRY;
            for (uint32_t index = 0; index < tree.entries.size(); ++index)
            {
                const auto& entry = tree.entries[index];
                if (entry.leaf && entry.lowId == lowDef.valueId && entry.highId == highDef.valueId)
                    return index;
            }
            LaneTreeEntry leaf;
            leaf.leaf    = true;
            leaf.low     = low;
            leaf.high    = high;
            leaf.lowId   = lowDef.valueId;
            leaf.highId  = highDef.valueId;
            leaf.lowDef  = lowDef.isPhi ? MicroInstrRef::invalid() : lowDef.instRef;
            leaf.highDef = highDef.isPhi ? MicroInstrRef::invalid() : highDef.instRef;
            ++tree.leaves;
            tree.entries.push_back(leaf);
            return static_cast<uint32_t>(tree.entries.size() - 1);
        }
    }

    // Two matching scalar computations whose results are only interleaved into one
    // vector, as the paired distances of an n-body step feeding one packed square root:
    //
    //     s0 = x0 * x0 + y0 * y0
    //     s1 = x1 * x1 + y1 * y1           X = unpacklo64(x0, x1), Y = unpacklo64(y0, y1)
    //     v  = unpacklo64(s0, s1)    ->    v = X * X + Y * Y
    //
    // Each pair of operations becomes one packed operation, and the interleave moves to
    // the values the two computations read. Every lane runs the same IEEE operation on
    // the same operands, so the result is exact. Interleaving costs one shuffle per pair
    // of inputs, so the rewrite applies when the packed operations save at least as many
    // instructions as the new shuffles cost; a value read twice is interleaved once.
    bool tryPackLaneTrees(Context& ctx, const MicroInstrRef unpackRef, const MicroInstr& unpackInst)
    {
        if (ctx.isClaimed(unpackRef) || !ctx.ssa || !ctx.builder || !ctx.passContext || !ctx.passContext->encoder)
            return false;
        const MicroInstrOperand* ops = unpackInst.ops(*ctx.operands);
        if (!ops || ops[3].opBits != MicroOpBits::B128 || ops[4].microOp != MicroOp::VecUnpackLo64 || !ops[0].reg.isVirtualFloat())
            return false;
        const auto& cfg = ctx.builder->backendBuildCfg();
        if (!cfg.optimizes() || !cfg.vectorize || !ctx.passContext->encoder->supportsNonDestructiveFloatBinary())
            return false;

        LaneTree       tree;
        const uint32_t root = collectLaneTree(ctx, tree, unpackRef, ops[1].reg, unpackRef, ops[2].reg, unpackRef);
        if (root == K_NO_LANE_ENTRY || tree.entries[root].leaf || tree.nodes < tree.leaves)
            return false;

        SmallVector<MicroInstrRef, 32> claims;
        claims.push_back(unpackRef);
        for (const auto& entry : tree.entries)
        {
            for (const MicroInstrRef ref : {entry.lowDef, entry.highDef})
                if (ref.isValid() && std::ranges::find(claims, ref) == claims.end())
                    claims.push_back(ref);
        }
        ctx.ensureVirtualIndices();
        if (ctx.nextVirtualFloatRegIndex + tree.entries.size() >= MicroReg::K_MAX_INDEX || !ctx.claimAll(claims.span()))
            return false;

        // Children precede their parent; the root takes the interleave's place.
        SmallVector<MicroReg, 16> packed;
        for (uint32_t index = 0; index < tree.entries.size(); ++index)
        {
            const auto&       entry = tree.entries[index];
            const MicroReg    dst   = index == root ? ops[0].reg : MicroReg::virtualFloatReg(ctx.nextVirtualFloatRegIndex++);
            MicroInstrOperand binary[5];
            binary[0].reg     = dst;
            binary[1].reg     = entry.leaf ? entry.low : packed[entry.left];
            binary[2].reg     = entry.leaf ? entry.high : packed[entry.right];
            binary[3].opBits  = MicroOpBits::B128;
            binary[4].microOp = entry.leaf ? MicroOp::VecUnpackLo64 : entry.op;
            if (index == root)
                ctx.emitRewrite(unpackRef, MicroInstrOpcode::OpBinaryRegRegReg, binary);
            else
                ctx.emitInsertBefore(unpackRef, MicroInstrOpcode::OpBinaryRegRegReg, binary);
            packed.push_back(dst);
        }
        return true;
    }
}

SWC_END_NAMESPACE();
