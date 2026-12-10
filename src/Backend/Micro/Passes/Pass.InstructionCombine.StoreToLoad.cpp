#include "pch.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/Passes/Pass.InstructionCombine.Internal.h"

// Store-to-load forwarding: when a plain scalar or vector load reads the
// same slot a recent plain store just wrote, and the store's source is still live/unchanged,
// rewrite the load as a plain LoadRegReg and skip the memory round-trip.
//
// Alias model: two memory accesses are disjoint when their base registers
// are the *same* MicroReg and their byte ranges don't overlap. Different
// bases are treated as possibly-aliasing. `dropEntriesReferencing` already
// evicts cache entries whose base reg was redefined, so "same base" also
// implies "same pointer value at the point of the later access."
// Calls, branches, labels, and unclassified memory writers still flush the
// whole cache.
//
// A load into the very register the cache names is not a copy to make: the
// register already holds those bytes, and the load goes away.
//
// The same alias model removes a dead store: one that a later store to the
// same base overwrites completely, with nothing in between that may read the
// bytes it wrote.

SWC_BEGIN_NAMESPACE();

namespace InstructionCombine
{
    namespace
    {
        struct CacheEntry
        {
            MicroReg base;
            MicroReg src;
            // An indexed slot adds `index * scale`; a plain one has no index.
            MicroReg    index;
            uint64_t    scale = 0;
            MicroOpBits bits  = MicroOpBits::Zero;
            uint64_t    off   = 0;
            // For RIP-relative loads the true address lives in the
            // relocation, not in (base, off): entries carry the relocation's
            // identity instead, and only equal identities match.
            const MicroRelocation* relocation = nullptr;
            // The register was filled by a load of this slot, and so holds
            // exactly what another load of it would produce.
            bool fromLoad = false;
        };

        enum class Forward : uint8_t
        {
            None,
            Copied,
            Erased,
        };

        using Cache = SmallVector<CacheEntry, 8>;

        void dropEntriesReferencing(Cache& cache, MicroReg reg)
        {
            const auto end = std::remove_if(cache.begin(), cache.end(), [reg](const CacheEntry& entry) {
                return entry.base == reg || entry.src == reg || entry.index == reg;
            });
            cache.resize(static_cast<size_t>(end - cache.begin()));
        }

        // Byte-range overlap test. Only meaningful when the two accesses
        // share the same base register — different bases are handled by
        // the caller as "may alias" since we have no pointer-provenance
        // information.
        // A displacement is signed. An access that ends at the base, such as
        // the eight bytes at `[b - 8]`, would wrap its unsigned end to zero and
        // read as disjoint from everything, itself included.
        bool rangesOverlap(uint64_t offA, MicroOpBits bitsA, uint64_t offB, MicroOpBits bitsB)
        {
            const int64_t startA = static_cast<int64_t>(offA);
            const int64_t startB = static_cast<int64_t>(offB);
            const int64_t endA   = startA + static_cast<int64_t>(getNumBytes(bitsA));
            const int64_t endB   = startB + static_cast<int64_t>(getNumBytes(bitsB));
            return !(endA <= startB || endB <= startA);
        }

        // The slot a load or a store names: `[base + off]`, or
        // `[base + index * scale + off]` for an indexed access.
        struct MemoryAccess
        {
            MicroReg    reg;
            MicroReg    base;
            MicroReg    index;
            uint64_t    scale = 0;
            MicroOpBits bits  = MicroOpBits::Zero;
            uint64_t    off   = 0;
        };

        // Indexed forms carry the width of their address arithmetic apart from
        // the width of the value; only 64-bit address arithmetic names one slot
        // for every value of the index.
        bool readAccess(MemoryAccess& out, const MicroInstr& inst, const MicroInstrOperand* ops)
        {
            switch (inst.op)
            {
                case MicroInstrOpcode::LoadRegMem:
                case MicroInstrOpcode::LoadVecRegMem:
                    out = {.reg = ops[0].reg, .base = ops[1].reg, .bits = ops[2].opBits, .off = ops[3].valueU64};
                    return true;
                case MicroInstrOpcode::LoadMemReg:
                case MicroInstrOpcode::StoreVecMemReg:
                    out = {.reg = ops[1].reg, .base = ops[0].reg, .bits = ops[2].opBits, .off = ops[3].valueU64};
                    return true;
                case MicroInstrOpcode::LoadAmcRegMem:
                    if (ops[4].opBits != MicroOpBits::B64)
                        return false;
                    out = {.reg = ops[0].reg, .base = ops[1].reg, .index = ops[2].reg, .scale = ops[5].valueU64, .bits = ops[3].opBits, .off = ops[6].valueU64};
                    return true;
                case MicroInstrOpcode::LoadAmcMemReg:
                    if (ops[3].opBits != MicroOpBits::B64)
                        return false;
                    out = {.reg = ops[2].reg, .base = ops[0].reg, .index = ops[1].reg, .scale = ops[5].valueU64, .bits = ops[4].opBits, .off = ops[6].valueU64};
                    return true;
                default:
                    return false;
            }
        }

        // A newly-emitted store kills cache entries that might refer to the
        // same bytes. The same address shape with non-overlapping ranges is
        // proven disjoint and survives; everything else we can't disprove gets
        // evicted. An indexed slot is comparable only with another one that
        // uses the same base, index and scale.
        void invalidateAliasedEntries(Cache& cache, const MemoryAccess& store)
        {
            const auto end = std::remove_if(cache.begin(), cache.end(), [&store](const CacheEntry& entry) {
                const MicroOpBits bits     = store.bits;
                const uint64_t    off      = store.off;
                const bool        sameBase = entry.base == store.base && entry.index == store.index && entry.scale == store.scale;
                const bool        disjoint = sameBase && !rangesOverlap(entry.off, entry.bits, off, bits);
                return !sameBase || !disjoint;
            });
            cache.resize(static_cast<size_t>(end - cache.begin()));
        }

        // A narrow read of bytes a wider integer store wrote:
        //
        //     LoadMemReg  [b + o], v, B16
        //     LoadRegMem  d, [b + o + 1], B8         reads the high byte of `v`
        //
        // becomes a copy of `v` shifted down to the bytes read. A small struct copied
        // into a local by one wide move, and then read field by field, takes this shape;
        // the reload of a byte that was just stored as part of a word has to wait for the
        // store to retire. A byte or word result leaves its upper bits unspecified, so the
        // copy and the shift run on the whole register. A 32-bit result clears its upper
        // half, which the shift gives only for the upper half of a 64-bit store.
        Forward forwardNarrowLoad(Context& ctx, const Cache& cache, MicroInstrRef loadRef, const MemoryAccess& load, const MicroRelocation* relocation)
        {
            const MicroReg    dst  = load.reg;
            const MicroOpBits bits = load.bits;
            if (relocation || !dst.isVirtualInt() || (bits != MicroOpBits::B8 && bits != MicroOpBits::B16 && bits != MicroOpBits::B32))
                return Forward::None;

            for (const CacheEntry& e : cache)
            {
                if (e.base != load.base || e.index != load.index || e.scale != load.scale || e.relocation || !e.src.isVirtualInt())
                    continue;
                if (e.bits != MicroOpBits::B16 && e.bits != MicroOpBits::B32 && e.bits != MicroOpBits::B64)
                    continue;
                if (getNumBytes(e.bits) <= getNumBytes(bits))
                    continue;
                const int64_t start = static_cast<int64_t>(e.off);
                const int64_t first = static_cast<int64_t>(load.off);
                if (first < start || first + static_cast<int64_t>(getNumBytes(bits)) > start + static_cast<int64_t>(getNumBytes(e.bits)))
                    continue;

                const uint64_t    shift    = static_cast<uint64_t>(first - start) * 8;
                const MicroOpBits copyBits = e.bits == MicroOpBits::B64 ? MicroOpBits::B64 : MicroOpBits::B32;
                if (bits == MicroOpBits::B32 && shift && (e.bits != MicroOpBits::B64 || shift != 32))
                    return Forward::None;
                if (shift && !ctx.areCpuFlagsDeadAfter(loadRef))
                    return Forward::None;
                if (!ctx.claimAll({loadRef}))
                    return Forward::None;

                MicroInstrOperand moveOps[3];
                moveOps[0].reg    = dst;
                moveOps[1].reg    = e.src;
                moveOps[2].opBits = shift ? copyBits : (bits == MicroOpBits::B32 ? MicroOpBits::B32 : copyBits);
                if (!shift)
                {
                    ctx.emitRewrite(loadRef, MicroInstrOpcode::LoadRegReg, moveOps);
                    return Forward::Copied;
                }

                if (dst != e.src)
                    ctx.emitInsertBefore(loadRef, MicroInstrOpcode::LoadRegReg, moveOps);
                MicroInstrOperand shiftOps[4];
                shiftOps[0].reg      = dst;
                shiftOps[1].opBits   = copyBits;
                shiftOps[2].microOp  = MicroOp::ShiftRight;
                shiftOps[3].valueU64 = shift;
                ctx.emitRewrite(loadRef, MicroInstrOpcode::OpBinaryRegImm, shiftOps);
                return Forward::Copied;
            }
            return Forward::None;
        }

        Forward forwardLoad(Context& ctx, const Cache& cache, MicroInstrRef loadRef, const MemoryAccess& load, const MicroRelocation* relocation = nullptr)
        {
            const MicroReg    dst  = load.reg;
            const MicroOpBits bits = load.bits;

            for (const CacheEntry& e : cache)
            {
                if (e.base != load.base || e.index != load.index || e.scale != load.scale || e.off != load.off || e.bits != bits || !e.src.isValid())
                    continue;
                const bool sameTarget = e.relocation && relocation ? e.relocation->hasSameTarget(*relocation) : e.relocation == relocation;
                if (!sameTarget)
                    continue;

                // A 32-bit integer load also clears the upper half of its
                // register. A register the slot was only stored from may
                // carry other bits there, so that reload stays.
                const bool sameRegister = e.src == dst;
                if (sameRegister && !e.fromLoad && dst.isAnyInt() && bits == MicroOpBits::B32)
                    return Forward::None;
                if (!ctx.claimAll({loadRef}, relocation != nullptr))
                    return Forward::None;
                // A forwarded RIP-relative load leaves its relocation
                // behind on what becomes a plain register move; detach it
                // now so the emitter never tries to bind it.
                if (relocation && ctx.builder)
                    ctx.builder->invalidateRelocationForInstruction(loadRef);
                if (sameRegister)
                {
                    ctx.emitErase(loadRef);
                    return Forward::Erased;
                }

                MicroInstrOperand moveOps[3];
                moveOps[0].reg    = dst;
                moveOps[1].reg    = e.src;
                moveOps[2].opBits = bits;
                ctx.emitRewrite(loadRef, MicroInstrOpcode::LoadRegReg, moveOps);
                return Forward::Copied;
            }

            return forwardNarrowLoad(ctx, cache, loadRef, load, relocation);
        }

        // A wide copy of a slot that narrower stores just built:
        //
        //     LoadMemReg  [b + o],     a, B32
        //     LoadMemReg  [b + o + 4], c, B32
        //     LoadRegMem  v, [b + o], B64            the load waits for both stores:
        //     LoadMemReg  [d + p], v, B64            no store forwards half of its bytes
        //
        // becomes one narrow store of each register the slot was built from. A struct
        // of small fields returned or assigned by value is copied this way, and a wide
        // read of narrower stores stalls until all of them retire. The copy reads no
        // memory afterwards, so the load goes dead when nothing else reads it. The
        // slot is read as two 32-bit or 64-bit lanes (64 bits), or as two to four of
        // them (128 bits). Nothing between the load and the store may write memory, so
        // the registers still hold what the slot holds; a base redefined in between
        // would already have dropped the entries.
        bool trySplitWideCopyOfNarrowStores(Context& ctx, const Cache& cache, MicroInstrRef storeRef, const MicroInstr& storeInst)
        {
            if (ctx.isClaimed(storeRef) || ctx.isRelocated(storeRef) || !ctx.ssa)
                return false;
            const MicroInstrOperand* storeOps = storeInst.ops(*ctx.operands);
            if (!storeOps)
                return false;
            const MicroOpBits wideBits = storeOps[2].opBits;
            if (wideBits != MicroOpBits::B64 && wideBits != MicroOpBits::B128)
                return false;
            const MicroReg dstBase = storeOps[0].reg;
            const MicroReg value   = storeOps[1].reg;
            if (!dstBase.isVirtualInt() || !value.isVirtual() || dstBase == value)
                return false;

            const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(value, storeRef);
            if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::LoadRegMem || ctx.isRelocated(def.instRef) || ctx.isClaimed(def.instRef))
                return false;
            const MicroInstrOperand* loadOps = def.inst->ops(*ctx.operands);
            if (!loadOps || loadOps[0].reg != value || loadOps[2].opBits != wideBits || loadOps[1].reg.isInstructionPointer())
                return false;
            if (ctx.ssa->transitiveInstructionUseCount(def.valueId, 2) != 1)
                return false;

            const MicroReg srcBase = loadOps[1].reg;
            const uint64_t srcOff  = loadOps[3].valueU64;

            // The lane width is the one whose stores tile the slot exactly.
            constexpr uint32_t K_MAX_LANES = 4;
            const CacheEntry*  lanes[K_MAX_LANES]{};
            uint32_t           laneCount = 0;
            MicroOpBits        laneBits  = MicroOpBits::Zero;
            for (const MicroOpBits candidate : {MicroOpBits::B32, MicroOpBits::B64})
            {
                const uint32_t bytes = getNumBytes(candidate);
                const uint32_t count = getNumBytes(wideBits) / bytes;
                if (count < 2 || count > K_MAX_LANES)
                    continue;
                const CacheEntry* found[K_MAX_LANES]{};
                bool              complete = true;
                for (uint32_t lane = 0; lane < count && complete; ++lane)
                {
                    for (const CacheEntry& e : cache)
                    {
                        if (e.base != srcBase || e.index.isValid() || e.relocation || e.bits != candidate || !e.src.isValid() || e.src.isInstructionPointer())
                            continue;
                        if (e.off == srcOff + static_cast<uint64_t>(lane) * bytes)
                            found[lane] = &e;
                    }
                    complete = found[lane] != nullptr && found[lane]->src.isAnyFloat() == found[0]->src.isAnyFloat();
                }
                if (!complete)
                    continue;
                laneBits  = candidate;
                laneCount = count;
                for (uint32_t lane = 0; lane < count; ++lane)
                    lanes[lane] = found[lane];
                break;
            }
            if (!laneCount)
                return false;

            using MicroOptimizationLimits::InstructionCombineStoreToLoad::K_MAX_WINDOW;
            MicroStorage::Iterator it{ctx.storage, storeRef};
            --it;
            for (uint32_t step = 0; it.current.isValid() && it.current != def.instRef; ++step, --it)
            {
                if (step >= K_MAX_WINDOW || isControlOrCall(*it) || writesMemory(*it))
                    return false;
            }
            if (it.current != def.instRef)
                return false;

            if (!ctx.claimAll({storeRef}))
                return false;
            const uint64_t dstOff = storeOps[3].valueU64;
            const uint32_t bytes  = getNumBytes(laneBits);
            for (uint32_t lane = laneCount; lane-- > 0;)
            {
                MicroInstrOperand laneOps[4];
                laneOps[0].reg      = dstBase;
                laneOps[1].reg      = lanes[lane]->src;
                laneOps[2].opBits   = laneBits;
                laneOps[3].valueU64 = dstOff + static_cast<uint64_t>(lane) * bytes;
                if (lane)
                    ctx.emitInsertBefore(storeRef, MicroInstrOpcode::LoadMemReg, laneOps);
                else
                    ctx.emitRewrite(storeRef, MicroInstrOpcode::LoadMemReg, laneOps);
            }
            return true;
        }

        // Opcodes that neither read nor write memory, so a pending store
        // stays unread across them. Anything absent from the list ends the
        // search: an indexed or vector read, a read-modify-write, a call.
        bool leavesMemoryAlone(const MicroInstrOpcode op)
        {
            switch (op)
            {
                case MicroInstrOpcode::Nop:
                case MicroInstrOpcode::LoadRegReg:
                case MicroInstrOpcode::LoadRegImm:
                case MicroInstrOpcode::LoadRegPtrImm:
                case MicroInstrOpcode::LoadRegPtrReloc:
                case MicroInstrOpcode::LoadSignedExtRegReg:
                case MicroInstrOpcode::LoadZeroExtRegReg:
                case MicroInstrOpcode::LoadAddrRegMem:
                case MicroInstrOpcode::LoadAddrAmcRegMem:
                case MicroInstrOpcode::TestRegReg:
                case MicroInstrOpcode::TestRegImm:
                case MicroInstrOpcode::CmpRegReg:
                case MicroInstrOpcode::CmpRegImm:
                case MicroInstrOpcode::SetCondReg:
                case MicroInstrOpcode::ClearReg:
                case MicroInstrOpcode::OpUnaryReg:
                case MicroInstrOpcode::LoadCondRegReg:
                case MicroInstrOpcode::OpBinaryRegReg:
                case MicroInstrOpcode::OpBinaryRegRegReg:
                case MicroInstrOpcode::OpBinaryRegImm:
                case MicroInstrOpcode::OpBinaryRegRegImm:
                case MicroInstrOpcode::OpTernaryRegRegReg:
                case MicroInstrOpcode::OpTernaryRegRegRegImm:
                case MicroInstrOpcode::VecShuffleRegRegImm:
                case MicroInstrOpcode::VecUnaryRegReg:
                    return true;
                default:
                    return false;
            }
        }

        bool instructionMayDefineRegister(const MicroInstrDef& info, const Encoder* encoder)
        {
            if (info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                (encoder && info.flags.has(MicroInstrFlagsE::EncoderRegUseDef)) || info.special != MicroInstrRegSpecial::None)
                return true;

            for (const MicroInstrRegMode mode : info.regModes)
            {
                if (mode == MicroInstrRegMode::Def || mode == MicroInstrRegMode::UseDef)
                    return true;
            }
            return false;
        }
    }

    void runStoreToLoadForwarding(Context& ctx)
    {
        if (!ctx.ssa)
            return;

        // Relocation identity per instruction, so RIP-relative loads of the
        // same target can forward to each other: their (base, off) pair is
        // always ([ip], 0) and only the relocation tells two targets apart.
        // One flat table; a later relocation of the same instruction replaces an earlier one.
        RefPointerMap<MicroInstrRef, const MicroRelocation> relocationByRef;
        bool                                                relocationsReady       = false;
        const auto                                          ensureRelocationsReady = [&]() {
            if (relocationsReady)
                return;
            relocationsReady = true;
            if (ctx.builder)
            {
                for (const MicroRelocation& reloc : ctx.builder->codeRelocations())
                {
                    if (reloc.instructionRef.isValid())
                        relocationByRef.set(reloc.instructionRef, &reloc);
                }
            }
        };

        Cache cache;

        const auto view  = ctx.storage->view();
        const auto endIt = view.end();
        for (auto it = view.begin(); it != endIt; ++it)
        {
            const MicroInstr& inst = *it;
            MemoryAccess      access;
            const bool        known   = readAccess(access, inst, inst.ops(*ctx.operands));
            const bool        isLoad  = known && (inst.op == MicroInstrOpcode::LoadRegMem || inst.op == MicroInstrOpcode::LoadVecRegMem || inst.op == MicroInstrOpcode::LoadAmcRegMem);
            const bool        isStore = known && !isLoad;

            if (isLoad)
            {
                // A RIP-relative load participates through its relocation
                // identity; one whose relocation cannot be found stays
                // opaque (never matches, never cached).
                const MicroRelocation* relocation = nullptr;
                if (access.base.isInstructionPointer())
                {
                    // Forwarding only invalidates an existing relocation; the
                    // first RIP access sees the original snapshot.
                    ensureRelocationsReady();
                    const MicroRelocation* reloc = relocationByRef.find(it.current);
                    if (!reloc || reloc->form != MicroRelocation::Form::Relative32)
                    {
                        dropEntriesReferencing(cache, access.reg);
                        continue;
                    }
                    relocation = reloc;
                }

                const bool claimed = ctx.isClaimed(it.current);
                Forward    forward = Forward::None;
                if (!claimed)
                    forward = forwardLoad(ctx, cache, it.current, access, relocation);
                // An erased reload leaves its register, and every entry that
                // names it, exactly as they were.
                if (forward == Forward::Erased)
                    continue;
                const bool forwarded = forward == Forward::Copied;
                // The load redefines its destination register; any cache entry
                // whose `src` refers to it is now stale and must be dropped
                // before a later load could reach for it.
                dropEntriesReferencing(cache, access.reg);

                // Load-to-load forwarding: record this load's result so a later
                // load of the same slot reuses the register instead of re-reading
                // memory. Safe under the same alias model used for stores — entries
                // are evicted on aliasing writes, calls, control flow, and base/dst
                // redefinition. Skip when base and destination are the same register
                // (e.g. `r = [r + off]`), since the base no longer points at the slot.
                // A claimed load will be erased or rewritten by another pattern
                // (e.g. folded into a following ALU op), so its destination may hold
                // no live value; caching it would forward a later load to a dead reg.
                // A failed forward leaves claims untouched; a successful one
                // is excluded here regardless of the claim it just added.
                if (!forwarded && !claimed && access.base.isValid() && access.base != access.reg && access.index != access.reg)
                {
                    CacheEntry& entry = cache.emplace_back();
                    entry.base        = access.base;
                    entry.src         = access.reg;
                    entry.index       = access.index;
                    entry.scale       = access.scale;
                    entry.bits        = access.bits;
                    entry.off         = access.off;
                    entry.relocation  = relocation;
                    entry.fromLoad    = true;
                }
                continue;
            }

            if (isStore)
            {
                const MicroReg    base = access.base;
                const MicroOpBits bits = access.bits;
                const uint64_t    off  = access.off;

                // A RIP-relative store may alias earlier cached locations, so
                // flush them. Its own relocated global target is exact and can
                // answer a following load until another writer or barrier.
                if (base.isInstructionPointer())
                {
                    cache.clear();
                    if (ctx.isClaimed(it.current))
                        continue;
                    ensureRelocationsReady();
                    const MicroRelocation* reloc = relocationByRef.find(it.current);
                    if (!reloc || reloc->form != MicroRelocation::Form::Relative32)
                        continue;
                    const MicroRelocation::Kind kind = reloc->kind;
                    if (kind != MicroRelocation::Kind::GlobalInitAddress && kind != MicroRelocation::Kind::GlobalZeroAddress)
                        continue;
                    cache.push_back({.base = base, .src = access.reg, .bits = bits, .off = off, .relocation = reloc});
                    continue;
                }

                // The registers a narrower pair of stores wrote answer a wide copy
                // of them, which the cache holds only until this store evicts it.
                if (inst.op == MicroInstrOpcode::LoadMemReg && trySplitWideCopyOfNarrowStores(ctx, cache, it.current, inst))
                {
                    invalidateAliasedEntries(cache, access);
                    continue;
                }

                // Only evict entries that could alias this store's byte range.
                invalidateAliasedEntries(cache, access);

                // A claimed store will be erased by another pattern; caching it
                // would let a later load forward to a register with no live def.
                if (ctx.isClaimed(it.current))
                    continue;

                CacheEntry& entry = cache.emplace_back();
                entry.base        = base;
                entry.src         = access.reg;
                entry.index       = access.index;
                entry.scale       = access.scale;
                entry.bits        = bits;
                entry.off         = off;
                continue;
            }

            if (cache.empty())
                continue;

            // A conditional jump changes neither memory nor registers: the path that falls
            // through it still holds everything cached, and a label ends the run where another
            // path can join.
            const bool fallsThrough = MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::ConditionalJump);
            if (!fallsThrough && (isControlOrCall(inst) || writesMemory(inst)))
            {
                cache.clear();
                continue;
            }

            const MicroInstrDef& info    = MicroInstr::info(inst.op);
            const Encoder*       encoder = ctx.passContext ? ctx.passContext->encoder : nullptr;
            if (!instructionMayDefineRegister(info, encoder))
                continue;

            const auto* useDef = ctx.ssa->instrUseDef(it.current);
            if (useDef)
            {
                for (const MicroReg def : useDef->defs)
                    dropEntriesReferencing(cache, def);
            }
        }
    }

    void runDeadStoreElimination(Context& ctx)
    {
        if (!ctx.ssa)
            return;

        // `live` holds one bit per byte of the store that no later store has
        // written again yet. A store is dead once all of its bytes are, by one
        // later store or by several: a wide clear followed by the field stores
        // that fill it loses its clear.
        struct PendingStore
        {
            MicroInstrRef ref;
            MicroReg      base;
            uint64_t      off  = 0;
            MicroOpBits   bits = MicroOpBits::Zero;
            uint64_t      live = 0;
        };
        const auto byteMask = [](const uint64_t count) {
            return count >= 64 ? ~uint64_t{0} : (uint64_t{1} << count) - 1;
        };
        // The bytes of `earlier` that the access `[off, off + bits)` touches.
        const auto touchedBytes = [&](const PendingStore& earlier, const uint64_t off, const MicroOpBits bits) {
            const int64_t earlierStart = static_cast<int64_t>(earlier.off);
            const int64_t earlierEnd   = earlierStart + static_cast<int64_t>(getNumBytes(earlier.bits));
            const int64_t start        = std::max(earlierStart, static_cast<int64_t>(off));
            const int64_t end          = std::min(earlierEnd, static_cast<int64_t>(off) + static_cast<int64_t>(getNumBytes(bits)));
            if (start >= end)
                return uint64_t{0};
            return byteMask(static_cast<uint64_t>(end - start)) << static_cast<uint64_t>(start - earlierStart);
        };
        SmallVector<PendingStore, 8> pending;
        const auto                   dropWhere = [&](const auto& predicate) {
            const auto end = std::remove_if(pending.begin(), pending.end(), predicate);
            pending.resize(static_cast<size_t>(end - pending.begin()));
        };

        const auto view  = ctx.storage->view();
        const auto endIt = view.end();
        for (auto it = view.begin(); it != endIt; ++it)
        {
            const MicroInstr&        inst    = *it;
            const bool               isStore = inst.op == MicroInstrOpcode::LoadMemReg || inst.op == MicroInstrOpcode::LoadMemImm;
            const bool               isLoad  = inst.op == MicroInstrOpcode::LoadRegMem;
            const MicroInstrOperand* ops     = isStore ? inst.ops(*ctx.operands) : nullptr;

            // A register and an immediate store alike: they differ only in
            // where the width and the offset sit.
            if (isStore && ops)
            {
                const bool        fromReg = inst.op == MicroInstrOpcode::LoadMemReg;
                const MicroReg    base    = ops[0].reg;
                const MicroOpBits bits    = ops[fromReg ? 2 : 1].opBits;
                const uint64_t    off     = ops[fromReg ? 3 : 2].valueU64;
                // A store another rule of this sweep has taken may become
                // anything, a read-modify-write included: it proves nothing.
                if (!base.isVirtualInt() || ctx.isClaimed(it.current) || ctx.isRelocated(it.current))
                {
                    pending.clear();
                    continue;
                }

                // Whatever this store and the ones before it cover whole was
                // written for nothing. A store through another base reads no
                // memory, so the stores still pending stay pending behind it.
                for (PendingStore& earlier : pending)
                {
                    if (earlier.base == base)
                        earlier.live &= ~touchedBytes(earlier, off, bits);
                }
                dropWhere([&](const PendingStore& earlier) {
                    if (earlier.live)
                        return false;
                    if (ctx.claimAll({earlier.ref}))
                        ctx.emitErase(earlier.ref);
                    return true;
                });

                pending.push_back({.ref = it.current, .base = base, .off = off, .bits = bits, .live = byteMask(getNumBytes(bits))});
                continue;
            }

            if (pending.empty())
                continue;

            if (isLoad)
            {
                const MicroInstrOperand* ops = inst.ops(*ctx.operands);
                // A read keeps only the stores it provably misses: the same
                // base, and none of their bytes still live: a byte a later
                // store wrote again reads that store's value. It also
                // redefines its destination, which may be the base of a
                // pending store.
                const MicroReg    dst  = ops[0].reg;
                const MicroReg    base = ops[1].reg;
                const MicroOpBits bits = ops[2].opBits;
                const uint64_t    off  = ops[3].valueU64;
                dropWhere([&](const PendingStore& earlier) {
                    return earlier.base == dst || earlier.base != base || (earlier.live & touchedBytes(earlier, off, bits)) != 0;
                });
                continue;
            }

            if (!leavesMemoryAlone(inst.op))
            {
                pending.clear();
                continue;
            }

            // A redefined base no longer names the address the store wrote.
            const MicroInstrDef& info    = MicroInstr::info(inst.op);
            const Encoder*       encoder = ctx.passContext ? ctx.passContext->encoder : nullptr;
            if (!instructionMayDefineRegister(info, encoder))
                continue;

            if (const auto* useDef = ctx.ssa->instrUseDef(it.current))
            {
                for (const MicroReg def : useDef->defs)
                    dropWhere([&](const PendingStore& earlier) { return earlier.base == def; });
            }
        }
    }

    // A store of the value just loaded from the same place, at the same width:
    //
    //     LoadRegMem  v, [b + o], w
    //     ...                           (no memory write, call or control flow)
    //     LoadMemReg  [b + o], v, w  -> erased
    //
    // writes back the bytes memory already holds. The front end emits the pair
    // when a value built in a temporary is copied into the variable sharing its
    // slot; left in place, the whole-width load waits on the narrower stores
    // that built the value. Erasing the store leaves the load to dead-code
    // elimination when nothing else reads it. The base must hold the same value
    // at both ends and nothing between may write memory, so no other store can
    // have changed those bytes in between; a volatile load has its own opcode.
    bool tryEraseStoreOfLoadedValue(Context& ctx, const MicroInstrRef storeRef, const MicroInstr& storeInst)
    {
        if (ctx.isClaimed(storeRef) || ctx.isRelocated(storeRef) || !ctx.ssa)
            return false;
        const MicroInstrOperand* storeOps = storeInst.ops(*ctx.operands);
        if (!storeOps)
            return false;
        const MicroReg base  = storeOps[0].reg;
        const MicroReg value = storeOps[1].reg;
        if (!base.isVirtualInt() || !value.isVirtual() || base == value)
            return false;

        const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(value, storeRef);
        if (!def.valid() || def.isPhi || !def.inst || def.inst->op != MicroInstrOpcode::LoadRegMem || ctx.isRelocated(def.instRef))
            return false;
        const MicroInstrOperand* loadOps = def.inst->ops(*ctx.operands);
        if (!loadOps || loadOps[0].reg != value || loadOps[1].reg != base || loadOps[2].opBits != storeOps[2].opBits ||
            loadOps[3].valueU64 != storeOps[3].valueU64)
            return false;
        if (!ctx.ssa->sameValueAt(base, def.instRef, storeRef))
            return false;

        using MicroOptimizationLimits::InstructionCombineStoreToLoad::K_MAX_WINDOW;
        MicroStorage::Iterator it{ctx.storage, storeRef};
        --it;
        for (uint32_t step = 0; it.current.isValid() && it.current != def.instRef; ++step, --it)
        {
            const MicroInstr* inst = &*it;
            if (step >= K_MAX_WINDOW || isControlOrCall(*inst) || writesMemory(*inst))
                return false;
        }
        if (it.current != def.instRef)
            return false;

        if (!ctx.claimAll({storeRef}))
            return false;
        ctx.emitErase(storeRef);
        return true;
    }

    // A 32-bit float lane read back from a 64-bit reload of the stores that
    // built it, as a two-float struct passed by value is:
    //
    //     LoadMemReg  [b + o],     a, B32
    //     LoadMemReg  [b + o + 4], c, B32
    //     LoadRegMem  v, [b + o], B64
    //     LoadRegReg  x, v, B32                  x = a
    //     LoadRegReg  w, v, B64 ; shr w, 32
    //     LoadRegReg  y, w, B32                  y = c
    //
    // reads the stored register instead. The reload waits for both stores to
    // retire, since no store forwards half of a wider load, and the lanes then
    // cross to the integer side and back. Once each lane is read this way the
    // reload and its shift go dead. Nothing between the store and the reload
    // may write those bytes, and the stored register must still hold the value
    // it stored where the lane is read.
    bool tryForwardStoredFloatLane(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;
        // LoadRegReg: [dst, src, opBits].
        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || ops[2].opBits != MicroOpBits::B32 || !ops[0].reg.isVirtualFloat() || !ops[1].reg.isVirtualInt())
            return false;
        const MicroReg dst = ops[0].reg;

        // The lane: the reload itself, or the reload's copy shifted down 32 bits.
        uint64_t                   lane = 0;
        MicroSsaState::ReachingDef load = ctx.ssa->reachingDef(ops[1].reg, ref);
        if (!load.valid() || load.isPhi || !load.inst)
            return false;
        if (load.inst->op == MicroInstrOpcode::OpBinaryRegImm)
        {
            // OpBinaryRegImm: [dst, opBits, microOp, value].
            const MicroInstrOperand* shiftOps = load.inst->ops(*ctx.operands);
            if (!shiftOps || shiftOps[1].opBits != MicroOpBits::B64 || shiftOps[2].microOp != MicroOp::ShiftRight || shiftOps[3].valueU64 != 32)
                return false;
            const MicroSsaState::ReachingDef copy = ctx.ssa->reachingDef(shiftOps[0].reg, load.instRef);
            if (!copy.valid() || copy.isPhi || !copy.inst || copy.inst->op != MicroInstrOpcode::LoadRegReg)
                return false;
            const MicroInstrOperand* copyOps = copy.inst->ops(*ctx.operands);
            if (!copyOps || copyOps[2].opBits != MicroOpBits::B64 || !copyOps[1].reg.isVirtualInt())
                return false;
            load = ctx.ssa->reachingDef(copyOps[1].reg, copy.instRef);
            if (!load.valid() || load.isPhi || !load.inst)
                return false;
            lane = 1;
        }
        if (load.inst->op != MicroInstrOpcode::LoadRegMem || ctx.isRelocated(load.instRef))
            return false;
        // LoadRegMem: [dst, base, opBits, offset].
        const MicroInstrOperand* loadOps = load.inst->ops(*ctx.operands);
        if (!loadOps || loadOps[2].opBits != MicroOpBits::B64)
            return false;
        const MicroReg base = loadOps[1].reg;
        if (!base.isVirtualInt() || base == loadOps[0].reg)
            return false;
        const uint64_t laneOff = loadOps[3].valueU64 + lane * 4;

        // The nearest store of the lane, above the reload in the same run.
        using MicroOptimizationLimits::InstructionCombineStoreToLoad::K_MAX_WINDOW;
        MicroStorage::Iterator it{ctx.storage, load.instRef};
        --it;
        for (uint32_t step = 0;; ++step, --it)
        {
            if (!it.current.isValid() || step >= K_MAX_WINDOW)
                return false;
            const MicroInstr& scan = *it;
            if (isControlOrCall(scan))
                return false;
            if (!writesMemory(scan))
                continue;
            if (scan.op != MicroInstrOpcode::LoadMemReg)
                return false;
            // LoadMemReg: [base, src, opBits, offset].
            const MicroInstrOperand* storeOps = scan.ops(*ctx.operands);
            if (!storeOps || storeOps[0].reg != base || ctx.isRelocated(it.current))
                return false;
            const uint64_t storeOff  = storeOps[3].valueU64;
            const uint64_t storeSize = getNumBytes(storeOps[2].opBits);
            if (storeOff == laneOff && storeOps[2].opBits == MicroOpBits::B32)
            {
                const MicroReg value = storeOps[1].reg;
                if (!value.isVirtualFloat() || !ctx.ssa->sameValueAt(base, it.current, load.instRef) || !ctx.ssa->sameValueAt(value, it.current, ref))
                    return false;
                if (!ctx.claimAll({ref}))
                    return false;
                MicroInstrOperand copyOps[3];
                copyOps[0].reg    = dst;
                copyOps[1].reg    = value;
                copyOps[2].opBits = MicroOpBits::B32;
                ctx.emitRewrite(ref, MicroInstrOpcode::LoadRegReg, copyOps);
                return true;
            }
            // A store beside the lane leaves it alone; one over it ends the search.
            if (storeOff < laneOff + 4 && laneOff < storeOff + storeSize)
                return false;
        }
    }
}

SWC_END_NAMESPACE();
