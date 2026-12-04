#include "pch.h"
#include "Backend/Micro/Passes/Pass.StoreForwardSplit.h"
#include "Backend/Encoder/Encoder.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroSsaState.h"
#include "Backend/Micro/MicroStorage.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint32_t K_INVALID = MicroSsaState::K_INVALID_VALUE;
    // The frame the stack pointer addresses has no SSA value of its own.
    constexpr uint32_t K_STACK_OBJECT = K_INVALID - 1;
    constexpr int64_t  K_WIDE_BYTES   = 16;
    constexpr int64_t  K_HALF_BYTES   = 8;

    // Where an access points: an object named by the value its address starts from,
    // a constant offset into it, and the bytes a loop adds to that address per trip.
    struct Address
    {
        uint32_t object = K_INVALID;
        int64_t  offset = 0;
        int64_t  stride = 0;
    };

    struct Access
    {
        MicroInstrRef ref;
        Address       address;
        int64_t       size     = 0;
        uint32_t      cfgIndex = 0;
        // The frame bytes an indexed store can reach, from the stack pointer: the
        // frame object its base points into. Unbounded elsewhere.
        int64_t reachLo = std::numeric_limits<int64_t>::min();
        int64_t reachHi = std::numeric_limits<int64_t>::max();
    };

    // Frame objects as offsets from the stack pointer.
    using FrameExtents = std::vector<std::pair<int64_t, int64_t>>;

    // Where an indexed store keeps its address parts: `[base + index * scale + disp]`.
    struct IndexedStoreLayout
    {
        uint8_t valueBitsIdx = 4;
        uint8_t addrBitsIdx  = 3;
        uint8_t scaleIdx     = 5;
        uint8_t dispIdx      = 6;
    };

    bool indexedStoreLayout(IndexedStoreLayout& out, MicroInstrOpcode op)
    {
        switch (op)
        {
            case MicroInstrOpcode::LoadAmcMemReg:
            case MicroInstrOpcode::LoadAmcMemImm:
            case MicroInstrOpcode::OpBinaryAmcMemReg:
            case MicroInstrOpcode::OpUnaryAmcMem:
                out = {};
                return true;
            case MicroInstrOpcode::OpBinaryAmcMemImm:
                out = {.valueBitsIdx = 2, .addrBitsIdx = 3, .scaleIdx = 4, .dispIdx = 5};
                return true;
            default:
                return false;
        }
    }

    class AddressResolver
    {
    public:
        AddressResolver(const MicroPassContext& context, const MicroSsaState& ssa) :
            ssa_(&ssa),
            storage_(context.instructions),
            operands_(context.operands),
            stackPointer_(context.encoder->stackPointerReg())
        {
        }

        bool resolve(Address& out, MicroReg reg, MicroInstrRef at) const
        {
            out = {};
            if (reg == stackPointer_)
            {
                out.object = K_STACK_OBJECT;
                return true;
            }
            if (!reg.isVirtualInt())
                return false;

            uint32_t value = ssa_->reachingValueId(reg, at);
            for (uint32_t depth = 0; depth < MicroPassHelpers::K_MAX_ROOT_CHAIN && value != K_INVALID; ++depth)
            {
                const MicroSsaState::ValueInfo* info = ssa_->valueInfo(value);
                if (info->isPhi())
                {
                    int64_t        stride  = 0;
                    const uint32_t initial = out.stride ? K_INVALID : steppedInitialValue(stride, value);
                    if (initial == K_INVALID)
                    {
                        out.object = value;
                        return true;
                    }
                    out.stride = stride;
                    value      = initial;
                    continue;
                }

                const MicroInstr&        inst   = *storage_->ptr(info->instRef);
                const MicroInstrOperand* ops    = inst.ops(*operands_);
                MicroReg                 source = MicroReg::invalid();
                int64_t                  step   = 0;
                if (inst.op == MicroInstrOpcode::LoadAddrRegMem && ops[2].opBits == MicroOpBits::B64)
                {
                    source = ops[1].reg;
                    step   = static_cast<int64_t>(ops[3].valueU64);
                }
                else if (inst.op == MicroInstrOpcode::LoadRegReg && ops[2].opBits == MicroOpBits::B64)
                {
                    source = ops[1].reg;
                }
                else if (!addedImmediate(step, inst, ops))
                {
                    out.object = value;
                    return true;
                }
                else
                {
                    source = ops[0].reg;
                }

                out.offset += step;
                if (source == stackPointer_)
                {
                    out.object = K_STACK_OBJECT;
                    return true;
                }
                if (!source.isVirtualInt())
                {
                    out.object = value;
                    return true;
                }
                value = ssa_->reachingValueId(source, info->instRef);
            }
            return false;
        }

    private:
        static bool addedImmediate(int64_t& outStep, const MicroInstr& inst, const MicroInstrOperand* ops)
        {
            if (inst.op != MicroInstrOpcode::OpBinaryRegImm || ops[1].opBits != MicroOpBits::B64)
                return false;
            if (ops[2].microOp != MicroOp::Add && ops[2].microOp != MicroOp::Subtract)
                return false;
            const auto imm = static_cast<int64_t>(ops[3].valueU64);
            outStep        = ops[2].microOp == MicroOp::Add ? imm : -imm;
            return true;
        }

        // A loop steps a pointer when the phi joining it has two inputs, one of them the
        // phi plus a constant. Returns the other input, the pointer the loop starts from.
        uint32_t steppedInitialValue(int64_t& outStride, uint32_t phiValue) const
        {
            const MicroSsaState::PhiInfo* phi = ssa_->phiInfoForValue(phiValue);
            if (!phi || phi->incomingValueIds.size() != 2)
                return K_INVALID;
            for (uint32_t index = 0; index < 2; ++index)
            {
                const MicroSsaState::ValueInfo* step = ssa_->valueInfo(phi->incomingValueIds[index]);
                if (!step || step->isPhi())
                    continue;
                const MicroInstr&        inst = *storage_->ptr(step->instRef);
                const MicroInstrOperand* ops  = inst.ops(*operands_);
                int64_t                  stride;
                if (!addedImmediate(stride, inst, ops) || !stride || ssa_->reachingValueId(ops[0].reg, step->instRef) != phiValue)
                    continue;
                outStride = stride;
                return phi->incomingValueIds[1 - index];
            }
            return K_INVALID;
        }

        const MicroSsaState*       ssa_;
        const MicroStorage*        storage_;
        const MicroOperandStorage* operands_;
        MicroReg                   stackPointer_;
    };

    // The plain stores: one base register, a constant offset, no index.
    bool isPlainStore(MicroInstrOpcode op)
    {
        switch (op)
        {
            case MicroInstrOpcode::LoadMemReg:
            case MicroInstrOpcode::LoadMemImm:
            case MicroInstrOpcode::StoreVecMemReg:
            case MicroInstrOpcode::OpBinaryMemReg:
            case MicroInstrOpcode::OpBinaryMemImm:
                return true;
            default:
                return false;
        }
    }

    // How a store's bytes sit against a range of the load, for every trip of the loops
    // that step either address: whether some trip makes them meet, and whether every
    // trip that does covers the range whole.
    struct Overlap
    {
        bool meets  = false;
        bool covers = true;
    };

    // `delta` is where the store starts relative to the range, `period` the step both
    // addresses can drift apart by (zero when neither moves). Every start the drift
    // allows is tried, so a store that can land astride the range is seen there.
    Overlap overlapOf(int64_t delta, int64_t storeSize, int64_t rangeSize, int64_t period)
    {
        Overlap    result;
        const auto add = [&](int64_t start) {
            if (start >= rangeSize || start + storeSize <= 0)
                return;
            result.meets = true;
            result.covers &= start <= 0 && start + storeSize >= rangeSize;
        };
        if (!period)
        {
            add(delta);
            return result;
        }
        int64_t start = ((delta % period) + period) % period;
        while (start + storeSize > 0)
            start -= period;
        for (start += period; start < rangeSize; start += period)
            add(start);
        return result;
    }

    struct SplitPlan
    {
        std::vector<Access>                     stores;
        const MicroPassHelpers::NaturalLoopMap* loops = nullptr;

        // A store delays the load when both run on one trip of a loop, or when it
        // precedes a load no loop repeats.
        bool sameTrip(uint32_t loadIndex, uint32_t storeIndex) const
        {
            bool loadInLoop = false;
            if (loops)
            {
                for (const auto& [header, loop] : *loops)
                {
                    if (!loop.inBody[loadIndex])
                        continue;
                    if (loop.inBody[storeIndex])
                        return true;
                    loadInLoop = true;
                }
            }
            return !loadInLoop && storeIndex < loadIndex;
        }

        // Whether the last store of the trip that writes exactly one half of the load
        // writes an integer. A copied half then travels in an integer register too, so
        // a pointer or a constant forwards as such.
        bool halfWrittenAsInteger(const Access& load, int64_t half, const MicroStorage& storage, const MicroOperandStorage& operands) const
        {
            const Access* last = nullptr;
            for (const Access& store : stores)
            {
                if (store.address.object != load.address.object || store.address.stride || load.address.stride || store.size != K_HALF_BYTES ||
                    store.address.offset != load.address.offset + half || store.cfgIndex >= load.cfgIndex || !sameTrip(load.cfgIndex, store.cfgIndex))
                    continue;
                if (!last || store.cfgIndex > last->cfgIndex)
                    last = &store;
            }
            if (!last)
                return false;
            const MicroInstr&        inst = *storage.ptr(last->ref);
            const MicroInstrOperand* ops  = inst.ops(operands);
            if (inst.op == MicroInstrOpcode::LoadMemImm)
                return true;
            return inst.op == MicroInstrOpcode::LoadMemReg && ops[1].reg.isAnyInt();
        }

        bool shouldSplit(const Access& load) const
        {
            bool blocked = false;
            for (const Access& store : stores)
            {
                if (store.address.object != load.address.object)
                    continue;
                if (!load.address.stride && (load.address.offset + K_WIDE_BYTES <= store.reachLo || load.address.offset >= store.reachHi))
                    continue;
                const int64_t period = std::gcd(load.address.stride, store.address.stride);
                const int64_t delta = store.address.offset - load.address.offset;
                const Overlap whole = overlapOf(delta, store.size, K_WIDE_BYTES, period);
                if (!whole.meets || whole.covers || !sameTrip(load.cfgIndex, store.cfgIndex))
                    continue;
                // Each half must be covered by one store, or not touched at all.
                for (int64_t half = 0; half < K_WIDE_BYTES; half += K_HALF_BYTES)
                {
                    const Overlap part = overlapOf(delta - half, store.size, K_HALF_BYTES, period);
                    if (part.meets && !part.covers)
                        return false;
                }
                blocked = true;
            }
            return blocked;
        }
    };

    bool decodeAccess(Access& out, const AddressResolver& resolver, const MicroInstr& inst, const MicroInstrOperand* ops, MicroInstrRef ref)
    {
        const MicroInstrDef& info = MicroInstr::info(inst.op);
        out.ref                   = ref;
        out.size                  = getNumBytes(ops[std::countr_zero(static_cast<uint32_t>(info.opBitsMask))].opBits);
        if (!resolver.resolve(out.address, ops[info.memBaseOperandIndex].reg, ref))
            return false;
        out.address.offset += static_cast<int64_t>(ops[info.memOffsetOperandIndex].valueU64);
        return true;
    }

    // An indexed store, such as the `vx[i] -= ...` of an n-body pair loop, may write
    // any element the scale steps to: its start is known up to that scale.
    bool decodeIndexedStore(Access& out, const AddressResolver& resolver, const FrameExtents& frame, const MicroInstr& inst, const MicroInstrOperand* ops, MicroInstrRef ref)
    {
        IndexedStoreLayout layout;
        if (!indexedStoreLayout(layout, inst.op) || ops[layout.addrBitsIdx].opBits != MicroOpBits::B64)
            return false;
        const int64_t scale = static_cast<int64_t>(ops[layout.scaleIdx].valueU64);
        if (scale <= 0 || scale > K_WIDE_BYTES)
            return false;
        out.ref  = ref;
        out.size = getNumBytes(ops[layout.valueBitsIdx].opBits);
        if (!out.size || !resolver.resolve(out.address, ops[0].reg, ref))
            return false;

        // An address formed from one frame object reaches that object alone: the
        // object its base points into. A split reads the same bytes as the load it
        // replaces, so a base that points elsewhere, one past the end of an array
        // for instance, costs at most a split that was not needed or one missed.
        if (out.address.object == K_STACK_OBJECT && !out.address.stride)
        {
            const int64_t base = out.address.offset;
            for (const auto& [objectLo, objectHi] : frame)
            {
                if (base < objectLo || base >= objectHi)
                    continue;
                out.reachLo = objectLo;
                out.reachHi = objectHi;
                break;
            }
        }

        out.address.offset += static_cast<int64_t>(ops[layout.dispIdx].valueU64);
        out.address.stride = std::gcd(out.address.stride, scale);
        return true;
    }

    // The frame objects the code generator laid out, from the stack pointer. Empty when
    // the frame base or the objects are unknown.
    void collectFrameExtents(FrameExtents& out, MicroPassContext& context)
    {
        out.clear();
        MicroInstrRef  defRef   = MicroInstrRef::invalid();
        uint64_t       spOffset = 0;
        const MicroReg base     = MicroPassHelpers::detectFrameBase(*context.instructions, *context.operands, context.encoder->stackPointerReg(),
                                                                    context.debugStackBaseVirtualReg, defRef, spOffset);
        if (!base.isValid() || defRef.isInvalid() || (context.debugStackBaseVirtualReg.isValid() && context.debugStackBaseVirtualReg != base))
            return;
        thread_local std::vector<std::pair<uint64_t, uint64_t>> extents;
        MicroPassHelpers::collectFrameVariableExtents(extents, context, base);
        for (const auto& [lo, hi] : extents)
            out.emplace_back(static_cast<int64_t>(lo + spOffset), static_cast<int64_t>(hi + spOffset));
    }
}

Result MicroStoreForwardSplitPass::run(MicroPassContext& context)
{
    if (!context.builder || !context.instructions || !context.operands || !context.encoder)
        return Result::Continue;
    if (!context.builder->backendBuildCfg().optimizes())
        return Result::Continue;

    // A frame array is read through the stack pointer itself once its address is folded.
    const MicroReg                stackPointer = context.encoder->stackPointerReg();
    SmallVector<MicroInstrRef, 8> wideLoads;
    for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
    {
        // A 16-byte aggregate copy reads its source with a plain wide load.
        const MicroInstrOperand* ops = it->ops(*context.operands);
        if (it->op != MicroInstrOpcode::LoadVecRegMem &&
            (it->op != MicroInstrOpcode::LoadRegMem || ops[2].opBits != MicroOpBits::B128 || !ops[0].reg.isVirtualFloat()))
            continue;
        const MicroReg base = ops[1].reg;
        if (base.isVirtualInt() || base == stackPointer)
            wideLoads.push_back(it.current);
    }
    if (wideLoads.empty())
        return Result::Continue;

    MicroSsaState        localSsa;
    const MicroSsaState* ssa = MicroSsaState::ensureFor(context, localSsa);
    if (!ssa)
        return Result::Continue;

    const MicroControlFlowGraph&   cfg = context.builder->controlFlowGraph();
    const AddressResolver          resolver(context, *ssa);
    thread_local FrameExtents      frame;
    collectFrameExtents(frame, context);
    SplitPlan                      plan;
    MicroPassHelpers::MicroDomTree dom;
    if (cfg.hasLoop())
    {
        const uint32_t entry = MicroPassHelpers::findSingleCfgEntry(cfg);
        if (entry == MicroPassHelpers::MicroDomTree::K_INVALID_NODE)
            return Result::Continue;
        dom        = MicroPassHelpers::computeInstructionDominators(cfg, entry, ssa);
        plan.loops = &MicroPassHelpers::naturalLoopsFor(context.ssaState, cfg, dom);
    }

    for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
    {
        Access store;
        if (isPlainStore(it->op))
        {
            if (!decodeAccess(store, resolver, *it, it->ops(*context.operands), it.current))
                continue;
        }
        else if (!decodeIndexedStore(store, resolver, frame, *it, it->ops(*context.operands), it.current))
            continue;
        store.cfgIndex = cfg.indexOf(it.current);
        plan.stores.push_back(store);
    }
    if (plan.stores.empty())
        return Result::Continue;

    SmallVector<MicroInstrRef, 8> splits;
    SmallVector<Access, 8>        splitLoads;
    for (const MicroInstrRef ref : wideLoads)
    {
        const MicroInstr& inst = *context.instructions->ptr(ref);
        Access            load;
        if (!decodeAccess(load, resolver, inst, inst.ops(*context.operands), ref) || load.size != K_WIDE_BYTES)
            continue;
        load.cfgIndex = cfg.indexOf(ref);
        if (plan.shouldSplit(load))
        {
            splits.push_back(ref);
            splitLoads.push_back(load);
        }
    }
    if (splits.empty())
        return Result::Continue;

    uint32_t nextIntIndex   = 0;
    uint32_t nextFloatIndex = 0;
    MicroPassHelpers::computeNextVirtualRegIndices(context, nextIntIndex, nextFloatIndex);
    MicroStorage&        storage  = *context.instructions;
    MicroOperandStorage& operands = *context.operands;
    // A wide load whose one reader is the 16-byte store right behind it copies an
    // aggregate. Copying it as two halves leaves no wide access to the bytes, so
    // the halves forward and promote like any scalar.
    SmallVector<MicroInstrRef, 8> copyStores;
    for (const MicroInstrRef ref : splits)
    {
        MicroInstrRef            copyStore = MicroInstrRef::invalid();
        const MicroInstrOperand* loadOps   = storage.ptr(ref)->ops(operands);
        uint32_t                 valueId   = K_INVALID;
        const MicroInstrRef      nextRef   = storage.findNextInstructionRef(ref);
        const MicroInstr*        next      = nextRef.isValid() ? storage.ptr(nextRef) : nullptr;
        if (next && (next->op == MicroInstrOpcode::LoadMemReg || next->op == MicroInstrOpcode::StoreVecMemReg) &&
            ssa->defValue(loadOps[0].reg, ref, valueId))
        {
            const MicroInstrOperand*         storeOps = next->ops(operands);
            const MicroSsaState::ValueInfo*  value    = ssa->valueInfo(valueId);
            if (storeOps[1].reg == loadOps[0].reg && storeOps[0].reg != loadOps[0].reg && storeOps[2].opBits == MicroOpBits::B128 &&
                value && ssa->transitiveInstructionUseCount(valueId, 2) == 1 &&
                std::ranges::any_of(value->uses, [&](const MicroSsaState::UseSite& use) { return !use.isPhi() && use.instRef == nextRef; }))
                copyStore = nextRef;
        }
        copyStores.push_back(copyStore);
    }

    for (uint32_t splitIndex = 0; splitIndex < splits.size(); ++splitIndex)
    {
        const MicroInstrRef      ref       = splits[splitIndex];
        const MicroInstrOperand* loadOps   = storage.ptr(ref)->ops(operands);
        const MicroReg           dst       = loadOps[0].reg;
        const MicroReg           base      = loadOps[1].reg;
        const uint64_t           offset    = loadOps[3].valueU64;
        const MicroInstrRef      copyStore = copyStores[splitIndex];
        MicroReg                 halves[2];
        for (uint32_t half = 0; half < 2; ++half)
        {
            const bool integer = copyStore.isValid() && plan.halfWrittenAsInteger(splitLoads[splitIndex], half * K_HALF_BYTES, storage, operands);
            halves[half]       = integer ? MicroReg::virtualIntReg(nextIntIndex++) : MicroReg::virtualFloatReg(nextFloatIndex++);
        }
        for (uint32_t half = 0; half < 2; ++half)
        {
            std::array<MicroInstrOperand, 4> ops;
            ops[0].reg      = halves[half];
            ops[1].reg      = base;
            ops[2].opBits   = MicroOpBits::B64;
            ops[3].valueU64 = offset + half * K_HALF_BYTES;
            storage.insertDerivedBefore(operands, ref, MicroInstrOpcode::LoadRegMem, ops);
        }
        if (copyStore.isValid())
        {
            const MicroInstrOperand* storeOps    = storage.ptr(copyStore)->ops(operands);
            const MicroReg           storeBase   = storeOps[0].reg;
            const uint64_t           storeOffset = storeOps[3].valueU64;
            for (uint32_t half = 0; half < 2; ++half)
            {
                std::array<MicroInstrOperand, 4> ops;
                ops[0].reg      = storeBase;
                ops[1].reg      = halves[half];
                ops[2].opBits   = MicroOpBits::B64;
                ops[3].valueU64 = storeOffset + half * K_HALF_BYTES;
                storage.insertDerivedBefore(operands, copyStore, MicroInstrOpcode::LoadMemReg, ops);
            }
            storage.erase(copyStore);
            storage.erase(ref);
            continue;
        }
        std::array<MicroInstrOperand, 5> join;
        join[0].reg     = dst;
        join[1].reg     = halves[0];
        join[2].reg     = halves[1];
        join[3].opBits  = MicroOpBits::B128;
        join[4].microOp = MicroOp::VecUnpackLo64;
        storage.insertDerivedBefore(operands, ref, MicroInstrOpcode::OpBinaryRegRegReg, join);
        storage.erase(ref);
    }

    context.passChanged = true;
    context.builder->invalidateControlFlowGraph();
    return Result::Continue;
}

SWC_END_NAMESPACE();
