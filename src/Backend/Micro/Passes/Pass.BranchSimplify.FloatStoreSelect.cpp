#include "pch.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroLabelHelpers.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroRelocation.h"
#include "Backend/Micro/MicroStorage.h"
#include "Backend/Micro/Passes/Pass.BranchSimplify.Internal.h"

// If-conversion of a float triangle that rewrites memory its block has just written:
//
//     [X] = h                          [X] = h               ; erased
//     ...                              ...
//     cmp   a, b                       cmp   a, b
//     jcc   .Ljoin                     m = cmpps(!cc)(a, b)
//     t = [X]                          t = h
//     t = f(t)                         t = f(t)
//     [X] = t                    ->    s = h
//   .Ljoin:                            s = blend(s, t, m)
//                                      [X] = s
//                                    .Ljoin:
//
// `if p.y < 0 { p.y = -p.y; p.vy = -p.vy * 0.9 }` after `p.y += p.vy * 0.1` lowers to
// this shape. The branch depends on data and mispredicts at its rate of taking, while the
// arm is a handful of float operations; LLVM and GCC keep the branch because neither may
// store to a location on a path that did not store to it. Here the block itself wrote
// every location the arm writes, so storing on both paths invents no write: the path that
// skipped the arm stores the value it had already stored.
//
// The arm reads its locations from the values the block stored, the stores the arm makes
// become one select between both values each, and the block's own store of a location the
// arm writes goes away. The select keeps the exact bits of the chosen value: no rounding
// changes, -0.0 stays -0.0, and a NaN payload passes unchanged. The mask predicate is the
// exact complement of the jump's condition on the flags of an unordered compare, so an
// unordered operand takes the path the branch took.
//
// Memory proof, block-local: an address is a base and an index register at the versions
// that reach the access, a scale and a displacement, seen through address computations of
// the block. A tracked store stays usable only when nothing after it in the block may touch
// its bytes - an access through a different base, or of unknown shape, counts as touching
// every tracked location - and its value register is not redefined. The arm may read and
// write only such locations, may read constants from the read-only pool, and computes with
// a short list of float operations on registers no one reads after the join.
//
// A condition that does not change inside the innermost loop holding the compare predicts
// perfectly, and the select then only adds its compare, copy and blend to every iteration.
// That triangle sinks the block's store into the path that skips the arm instead, under the
// same proof: the arm reads the block's stored values from their registers and stores once,
// the other path stores the block's value once, and the branch stays.
//
//     [X] = h                          ...                ; [X] = h moves down
//     ...                              cmp   a, b
//     cmp   a, b                       jcc   .Lskip
//     jcc   .Ljoin                     t = h
//     t = [X]                    ->    t = f(t)
//     t = f(t)                         [X] = t
//     [X] = t                          jmp   .Ljoin
//   .Ljoin:                          .Lskip:
//                                      [X] = h
//                                    .Ljoin:

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint32_t K_MAX_ARM_INSTRUCTIONS = 16;
    constexpr uint32_t K_MAX_ARM_OPERATIONS   = 6;
    constexpr uint32_t K_MAX_BLOCK_SCAN       = 256;

    struct Address
    {
        MicroReg base;
        MicroReg index;
        uint32_t baseVersion  = 0;
        uint32_t indexVersion = 0;
        uint64_t scale        = 0;
        uint64_t disp         = 0;

        bool sameRoot(const Address& other) const
        {
            return base == other.base && baseVersion == other.baseVersion && index == other.index && indexVersion == other.indexVersion && scale == other.scale;
        }
    };

    enum class AccessKind : uint8_t
    {
        None,
        Read,
        Write,
    };

    struct Access
    {
        AccessKind  kind = AccessKind::None;
        MicroReg    base;
        MicroReg    index;
        uint64_t    scale = 0;
        uint64_t    disp  = 0;
        MicroOpBits bits  = MicroOpBits::Zero;
        MicroReg    value; // the register loaded or stored, when the access moves a whole register
        bool        plainMove = false;
    };

    struct TrackedStore
    {
        Address       address;
        uint32_t      size     = 0;
        MicroInstrRef storeRef = MicroInstrRef::invalid();
        MicroReg      value;
        MicroOpBits   bits   = MicroOpBits::Zero;
        bool          usable = true;

        // The registers the store itself names, at the versions it read them.
        MicroReg rawBase;
        MicroReg rawIndex;
        uint32_t rawBaseVersion  = 0;
        uint32_t rawIndexVersion = 0;
    };

    struct ScanState
    {
        std::unordered_map<uint32_t, uint32_t>                     versions;
        std::unordered_map<uint32_t, std::pair<uint32_t, Address>> addressDefs;
        std::vector<TrackedStore>                                  stores;

        uint32_t versionOf(MicroReg reg) const
        {
            const auto it = versions.find(reg.packed);
            return it == versions.end() ? 0 : it->second;
        }
    };

    uint32_t byteSize(MicroOpBits bits)
    {
        return getNumBits(bits) / 8;
    }

    // The memory access of the instruction shapes the scan reasons about. Anything else that
    // may touch memory answers false through `outKnown`, and the caller treats it as
    // touching everything.
    bool describeAccess(Access& out, const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        out = {};
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadRegMem:
                out = {.kind = AccessKind::Read, .base = ops[1].reg, .disp = ops[3].valueU64, .bits = ops[2].opBits, .value = ops[0].reg, .plainMove = true};
                return true;
            case MicroInstrOpcode::LoadMemReg:
                out = {.kind = AccessKind::Write, .base = ops[0].reg, .disp = ops[3].valueU64, .bits = ops[2].opBits, .value = ops[1].reg, .plainMove = true};
                return true;
            case MicroInstrOpcode::LoadAmcRegMem:
                out = {.kind = AccessKind::Read, .base = ops[1].reg, .index = ops[2].reg, .scale = ops[5].valueU64, .disp = ops[6].valueU64, .bits = ops[3].opBits, .value = ops[0].reg, .plainMove = true};
                return true;
            case MicroInstrOpcode::LoadAmcMemReg:
                out = {.kind = AccessKind::Write, .base = ops[0].reg, .index = ops[1].reg, .scale = ops[5].valueU64, .disp = ops[6].valueU64, .bits = ops[4].opBits, .value = ops[2].reg, .plainMove = true};
                return true;
            case MicroInstrOpcode::LoadMemImm:
                out = {.kind = AccessKind::Write, .base = ops[0].reg, .disp = ops[2].valueU64, .bits = ops[1].opBits};
                return true;
            case MicroInstrOpcode::LoadAmcMemImm:
                out = {.kind = AccessKind::Write, .base = ops[0].reg, .index = ops[1].reg, .scale = ops[5].valueU64, .disp = ops[6].valueU64, .bits = ops[4].opBits};
                return true;
            case MicroInstrOpcode::LoadSignedExtRegMem:
            case MicroInstrOpcode::LoadZeroExtRegMem:
                out = {.kind = AccessKind::Read, .base = ops[1].reg, .disp = ops[4].valueU64, .bits = ops[3].opBits};
                return true;
            case MicroInstrOpcode::OpBinaryRegMem:
                out = {.kind = AccessKind::Read, .base = ops[1].reg, .disp = ops[4].valueU64, .bits = ops[2].opBits};
                return true;
            case MicroInstrOpcode::OpBinaryRegAmcMem:
                out = {.kind = AccessKind::Read, .base = ops[1].reg, .index = ops[2].reg, .scale = ops[5].valueU64, .disp = ops[6].valueU64, .bits = ops[3].opBits};
                return true;
            default:
                return false;
        }
    }

    // Instructions that neither read nor write memory nor transfer control.
    bool isMemoryFree(const MicroInstr& inst)
    {
        switch (inst.op)
        {
            case MicroInstrOpcode::Nop:
            case MicroInstrOpcode::LoadRegReg:
            case MicroInstrOpcode::LoadRegImm:
            case MicroInstrOpcode::LoadAddrRegMem:
            case MicroInstrOpcode::LoadAddrAmcRegMem:
            case MicroInstrOpcode::LoadSignedExtRegReg:
            case MicroInstrOpcode::LoadZeroExtRegReg:
            case MicroInstrOpcode::LoadCondRegReg:
            case MicroInstrOpcode::SetCondReg:
            case MicroInstrOpcode::ClearReg:
            case MicroInstrOpcode::CmpRegReg:
            case MicroInstrOpcode::CmpRegImm:
            case MicroInstrOpcode::TestRegReg:
            case MicroInstrOpcode::TestRegImm:
            case MicroInstrOpcode::OpUnaryReg:
            case MicroInstrOpcode::OpBinaryRegReg:
            case MicroInstrOpcode::OpBinaryRegImm:
            case MicroInstrOpcode::OpBinaryRegRegReg:
            case MicroInstrOpcode::OpBinaryRegRegImm:
            case MicroInstrOpcode::OpTernaryRegRegReg:
            case MicroInstrOpcode::OpTernaryRegRegRegImm:
            case MicroInstrOpcode::VecUnaryRegReg:
            case MicroInstrOpcode::VecShuffleRegRegImm:
                return true;
            default:
                return false;
        }
    }

    bool isReadOnlyConstant(const MicroBuilder& builder, MicroInstrRef ref)
    {
        for (const MicroRelocation& relocation : builder.codeRelocations())
        {
            if (relocation.instructionRef == ref)
                return relocation.kind == MicroRelocation::Kind::ConstantAddress;
        }
        return false;
    }

    // Resolve an access to its root registers at the versions reaching it, looking through
    // one address computation of the block.
    bool resolveAddress(Address& out, const ScanState& state, MicroReg base, MicroReg index, uint64_t scale, uint64_t disp)
    {
        if (!base.isValid() || base.isInstructionPointer() || base.isNoBase() || base.isAnyFloat())
            return false;
        const bool hasIndex = index.isValid() && !index.isNoBase();
        if (hasIndex && !index.isAnyInt())
            return false;

        const auto it = state.addressDefs.find(base.packed);
        if (it != state.addressDefs.end() && it->second.first == state.versionOf(base))
        {
            const Address& root = it->second.second;
            if (hasIndex && root.index.isValid())
                return false;
            out      = root;
            out.disp = root.disp + disp;
            if (hasIndex)
            {
                out.index        = index;
                out.indexVersion = state.versionOf(index);
                out.scale        = scale;
            }
            return true;
        }

        out.base        = base;
        out.baseVersion = state.versionOf(base);
        if (hasIndex)
        {
            out.index        = index;
            out.indexVersion = state.versionOf(index);
            out.scale        = scale;
        }
        else
        {
            out.index = MicroReg::invalid();
            out.scale = 0;
        }
        out.disp = disp;
        return true;
    }

    bool mayOverlap(const Address& a, uint32_t aSize, const Address& b, uint32_t bSize)
    {
        if (!a.sameRoot(b))
            return true;
        const int64_t delta = static_cast<int64_t>(b.disp - a.disp);
        if (delta >= 0)
            return delta < static_cast<int64_t>(aSize);
        return -delta < static_cast<int64_t>(bSize);
    }

    bool isFloatScalarBits(MicroOpBits bits)
    {
        return bits == MicroOpBits::B32 || bits == MicroOpBits::B64;
    }

    bool isArmFloatOp(MicroOp op)
    {
        switch (op)
        {
            case MicroOp::FloatAdd:
            case MicroOp::FloatSubtract:
            case MicroOp::FloatMultiply:
            case MicroOp::FloatXor:
            case MicroOp::FloatAnd:
            case MicroOp::FloatMin:
            case MicroOp::FloatMax:
                return true;
            default:
                return false;
        }
    }

    // The packed compare predicate that holds exactly when the flags of `cmp a, b` (an
    // unordered float compare: ZF,PF,CF = 111 unordered, 000 greater, 001 less, 100 equal)
    // do not satisfy `jumpCond`. The ordered/unordered quiet forms keep NaN on the path
    // the branch sent it to.
    bool fallthroughPredicate(uint8_t& out, MicroCond jumpCond)
    {
        switch (jumpCond)
        {
            case MicroCond::BelowOrEqual:
            case MicroCond::NotAbove:
                out = 0x1E; // GT_OQ
                return true;
            case MicroCond::Below:
                out = 0x1D; // GE_OQ
                return true;
            case MicroCond::Above:
                out = 0x1A; // NGT_UQ
                return true;
            case MicroCond::AboveOrEqual:
                out = 0x19; // NGE_UQ
                return true;
            case MicroCond::Equal:
            case MicroCond::Zero:
                out = 0x0C; // NEQ_OQ
                return true;
            case MicroCond::NotEqual:
            case MicroCond::NotZero:
                out = 0x08; // EQ_UQ
                return true;
            default:
                return false;
        }
    }

    void bumpDefinitions(ScanState& state, const MicroInstrUseDef& useDef)
    {
        for (const MicroReg def : useDef.defs)
        {
            ++state.versions[def.packed];
            for (TrackedStore& store : state.stores)
            {
                if (store.value == def)
                    store.usable = false;
            }
        }
    }

    // Walk the block from its first instruction to the compare, tracking the float stores
    // the arm may reuse.
    bool scanBlock(ScanState& state, const MicroPassContext& context, MicroInstrRef firstRef, MicroInstrRef compareRef)
    {
        const MicroStorage&        storage  = *context.instructions;
        const MicroOperandStorage& operands = *context.operands;
        uint32_t                   count    = 0;
        for (MicroInstrRef ref = firstRef; ref.isValid(); ref = storage.findNextInstructionRef(ref))
        {
            if (++count > K_MAX_BLOCK_SCAN)
                return false;
            const MicroInstr*        inst = storage.ptr(ref);
            const MicroInstrOperand* ops  = inst ? inst->ops(operands) : nullptr;
            if (!inst || (!ops && inst->numOperands))
                return false;

            Access access;
            if (describeAccess(access, *inst, ops))
            {
                const bool constantRead = access.kind == AccessKind::Read && access.base.isInstructionPointer() && isReadOnlyConstant(*context.builder, ref);
                Address    address;
                if (constantRead)
                {
                    // The read-only pool cannot hold a location the block writes.
                }
                else if (!resolveAddress(address, state, access.base, access.index, access.scale, access.disp))
                {
                    for (TrackedStore& store : state.stores)
                        store.usable = false;
                }
                else
                {
                    const uint32_t size    = byteSize(access.bits);
                    const bool     tracked = access.kind == AccessKind::Write && access.plainMove && access.value.isVirtualFloat() && isFloatScalarBits(access.bits);
                    // A store to exactly a tracked location replaces it.
                    if (tracked)
                        std::erase_if(state.stores, [&](const TrackedStore& store) { return store.size == size && store.address.sameRoot(address) && store.address.disp == address.disp; });
                    for (TrackedStore& store : state.stores)
                    {
                        if (store.usable && mayOverlap(store.address, store.size, address, size))
                            store.usable = false;
                    }
                    if (tracked)
                        state.stores.push_back({.address         = address,
                                                .size            = size,
                                                .storeRef        = ref,
                                                .value           = access.value,
                                                .bits            = access.bits,
                                                .rawBase         = access.base,
                                                .rawIndex        = access.index,
                                                .rawBaseVersion  = state.versionOf(access.base),
                                                .rawIndexVersion = state.versionOf(access.index)});
                }
            }
            else if (!isMemoryFree(*inst))
            {
                for (TrackedStore& store : state.stores)
                    store.usable = false;
            }

            const MicroInstrUseDef useDef = inst->collectUseDef(operands, context.encoder);
            bumpDefinitions(state, useDef);

            if (inst->op == MicroInstrOpcode::LoadAddrAmcRegMem || inst->op == MicroInstrOpcode::LoadAddrRegMem)
            {
                const bool amc = inst->op == MicroInstrOpcode::LoadAddrAmcRegMem;
                const auto dst = ops[0].reg;
                Address    address;
                const bool resolved = amc ? (ops[3].opBits == MicroOpBits::B64 && resolveAddress(address, state, ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64))
                                          : (ops[2].opBits == MicroOpBits::B64 && resolveAddress(address, state, ops[1].reg, MicroReg::invalid(), 0, ops[3].valueU64));
                // An address that reads its own destination names the previous version.
                if (resolved && address.base != dst && address.index != dst)
                    state.addressDefs[dst.packed] = {state.versionOf(dst), address};
                else
                    state.addressDefs.erase(dst.packed);
            }

            if (ref == compareRef)
                return true;
        }

        return false;
    }

    struct ArmLoad
    {
        MicroInstrRef ref;
        MicroReg      dst;
        MicroReg      source;
        bool          fromMask = false; // the load starts a sign-flip select, see qualifyArm
    };

    struct ArmStore
    {
        MicroInstrRef ref;
        uint32_t      tracked = 0;
        MicroReg      value;
        MicroInstrRef xorRef         = MicroInstrRef::invalid();
        bool          last           = false;
        bool          moveBlockStore = false;
    };

    struct Candidate
    {
        MicroInstrRef             jumpRef;
        MicroInstrRef             compareRef;
        MicroInstrRef             armFirstRef;
        MicroReg                  lhs;
        MicroReg                  rhs;
        MicroOpBits               compareBits = MicroOpBits::Zero;
        uint8_t                   predicate   = 0;
        std::vector<ArmLoad>      loads;
        std::vector<ArmStore>     stores;
        std::vector<TrackedStore> tracked;
    };

    MicroInstrRef findBlockStart(const MicroStorage& storage, MicroInstrRef compareRef)
    {
        MicroInstrRef first = compareRef;
        for (MicroInstrRef ref = storage.findPreviousInstructionRef(compareRef); ref.isValid(); ref = storage.findPreviousInstructionRef(ref))
        {
            const MicroInstr* inst = storage.ptr(ref);
            if (!inst || inst->op == MicroInstrOpcode::Label)
                break;
            const MicroInstrDef& info = MicroInstr::info(inst->op);
            if (info.flags.has(MicroInstrFlagsE::JumpInstruction) || info.flags.has(MicroInstrFlagsE::TerminatorInstruction))
                break;
            first = ref;
        }
        return first;
    }

    bool matchCandidate(Candidate& out, const MicroPassContext& context, MicroInstrRef jumpRef)
    {
        const MicroStorage&        storage  = *context.instructions;
        const MicroOperandStorage& operands = *context.operands;
        const MicroInstr*          jump     = storage.ptr(jumpRef);
        const MicroInstrOperand*   jumpOps  = jump ? jump->ops(operands) : nullptr;
        uint32_t                   joinId   = 0;
        if (!jumpOps || !MicroLabelHelpers::tryGetJumpTargetLabelId(joinId, *jump, jumpOps))
            return false;
        if (!fallthroughPredicate(out.predicate, jumpOps[0].cpuCond))
            return false;

        out.jumpRef               = jumpRef;
        out.compareRef            = storage.findPreviousInstructionRef(jumpRef);
        const MicroInstr* compare = out.compareRef.isValid() ? storage.ptr(out.compareRef) : nullptr;
        if (!compare || compare->op != MicroInstrOpcode::CmpRegReg)
            return false;
        const MicroInstrOperand* compareOps = compare->ops(operands);
        if (!compareOps || !compareOps[0].reg.isVirtualFloat() || !compareOps[1].reg.isVirtualFloat() || !isFloatScalarBits(compareOps[2].opBits))
            return false;
        out.lhs         = compareOps[0].reg;
        out.rhs         = compareOps[1].reg;
        out.compareBits = compareOps[2].opBits;

        // The arm: straight-line instructions from the jump to its join label, with one store
        // at least, before any block analysis.
        out.armFirstRef   = storage.findNextInstructionRef(jumpRef);
        uint32_t armCount = 0;
        bool     anyStore = false;
        for (MicroInstrRef ref = out.armFirstRef;; ref = storage.findNextInstructionRef(ref))
        {
            if (!ref.isValid())
                return false;
            const MicroInstr* inst = storage.ptr(ref);
            if (!inst)
                return false;
            if (inst->op == MicroInstrOpcode::Label)
            {
                uint32_t labelId = 0;
                return MicroLabelHelpers::tryGetLabelId(labelId, *inst, inst->ops(operands)) && labelId == joinId && armCount && anyStore;
            }
            if (++armCount > K_MAX_ARM_INSTRUCTIONS)
                return false;
            anyStore |= inst->op == MicroInstrOpcode::LoadMemReg || inst->op == MicroInstrOpcode::LoadAmcMemReg;
        }
    }

    bool qualifyArm(Candidate& candidate, MicroPassContext& context, ScanState& state)
    {
        const MicroStorage&        storage    = *context.instructions;
        const MicroOperandStorage& operands   = *context.operands;
        uint32_t                   operations = 0;

        // The value each tracked location holds at this point of the arm, and the
        // definition version of that register when it took the value.
        struct Current
        {
            MicroReg reg;
            uint32_t version = 0;
            bool     fromArm = false;
        };
        std::vector<Current> current(state.stores.size());
        for (size_t i = 0; i < state.stores.size(); ++i)
            current[i] = {state.stores[i].value, state.versionOf(state.stores[i].value), false};

        // An arm value `t = h ^ k`, h the block's stored value of the location t goes back to:
        // the select between t and h is then `h ^ (k & mask)`, which needs neither a copy of h
        // nor a blend. Stage 1 after `t = [X]`, stage 2 after `t ^= k`, stage 3 once stored to X;
        // any other read or write of t drops it.
        struct XorForm
        {
            uint32_t      tracked = 0;
            uint32_t      load    = 0;
            MicroInstrRef xorRef  = MicroInstrRef::invalid();
            uint8_t       stage   = 0;
        };
        std::unordered_map<uint32_t, XorForm> forms;

        SmallVector<MicroReg, 16> armDefs;
        MicroInstrRef             lastRef = MicroInstrRef::invalid();
        for (MicroInstrRef ref = candidate.armFirstRef;; ref = storage.findNextInstructionRef(ref))
        {
            const MicroInstr*        inst = storage.ptr(ref);
            const MicroInstrOperand* ops  = inst->ops(operands);
            if (inst->op == MicroInstrOpcode::Label)
                break;
            lastRef = ref;

            const MicroInstrUseDef useDef = inst->collectUseDef(operands, context.encoder);
            MicroReg               keptForm;
            bool                   allowed = false;
            Access                 access;
            if (describeAccess(access, *inst, ops))
            {
                if (access.kind == AccessKind::Read && access.base.isInstructionPointer())
                {
                    allowed = inst->op == MicroInstrOpcode::OpBinaryRegMem && ops[0].reg.isVirtualFloat() && isFloatScalarBits(ops[2].opBits) &&
                              isArmFloatOp(ops[3].microOp) && isReadOnlyConstant(*context.builder, ref);
                    if (allowed)
                        ++operations;
                    if (allowed && ops[3].microOp == MicroOp::FloatXor)
                    {
                        const auto form = forms.find(ops[0].reg.packed);
                        if (form != forms.end() && form->second.stage == 1)
                        {
                            form->second.stage  = 2;
                            form->second.xorRef = ref;
                            keptForm            = ops[0].reg;
                        }
                    }
                }
                else if (access.plainMove && access.value.isVirtualFloat() && isFloatScalarBits(access.bits))
                {
                    Address address;
                    if (!resolveAddress(address, state, access.base, access.index, access.scale, access.disp))
                        return false;
                    const uint32_t size  = byteSize(access.bits);
                    uint32_t       found = UINT32_MAX;
                    for (uint32_t i = 0; i < state.stores.size(); ++i)
                    {
                        const TrackedStore& store = state.stores[i];
                        if (store.usable && store.size == size && store.bits == access.bits && store.address.sameRoot(address) && store.address.disp == address.disp)
                            found = i;
                    }
                    if (found == UINT32_MAX)
                        return false;

                    if (access.kind == AccessKind::Read)
                    {
                        const Current& value = current[found];
                        if (state.versionOf(value.reg) != value.version)
                            return false;
                        if (!value.fromArm)
                        {
                            forms[access.value.packed] = {.tracked = found, .load = static_cast<uint32_t>(candidate.loads.size()), .stage = 1};
                            keptForm                   = access.value;
                        }
                        candidate.loads.push_back({ref, access.value, value.reg});
                    }
                    else
                    {
                        for (ArmStore& store : candidate.stores)
                        {
                            if (store.tracked == found)
                                store.last = false;
                        }
                        MicroInstrRef xorRef = MicroInstrRef::invalid();
                        const auto    form   = forms.find(access.value.packed);
                        if (form != forms.end() && form->second.stage == 2 && form->second.tracked == found)
                        {
                            form->second.stage = 3;
                            xorRef             = form->second.xorRef;
                            keptForm           = access.value;
                        }
                        candidate.stores.push_back({.ref = ref, .tracked = found, .value = access.value, .xorRef = xorRef, .last = true});
                        current[found] = {access.value, state.versionOf(access.value), true};
                    }
                    allowed = true;
                }
            }
            else
            {
                switch (inst->op)
                {
                    case MicroInstrOpcode::OpBinaryRegReg:
                    {
                        allowed = ops[0].reg.isVirtualFloat() && ops[1].reg.isVirtualFloat() && isFloatScalarBits(ops[2].opBits) && isArmFloatOp(ops[3].microOp);
                        operations += allowed;
                        const auto form = forms.find(ops[0].reg.packed);
                        if (allowed && ops[3].microOp == MicroOp::FloatXor && ops[1].reg != ops[0].reg && form != forms.end() && form->second.stage == 1)
                        {
                            form->second.stage  = 2;
                            form->second.xorRef = ref;
                            keptForm            = ops[0].reg;
                        }
                        break;
                    }
                    case MicroInstrOpcode::OpBinaryRegRegReg:
                        allowed = ops[0].reg.isVirtualFloat() && ops[1].reg.isVirtualFloat() && ops[2].reg.isVirtualFloat() && isFloatScalarBits(ops[3].opBits) && isArmFloatOp(ops[4].microOp);
                        operations += allowed;
                        break;
                    case MicroInstrOpcode::LoadRegReg:
                        allowed = ops[0].reg.isVirtualFloat() && ops[1].reg.isVirtualFloat();
                        break;
                    case MicroInstrOpcode::LoadRegImm:
                    case MicroInstrOpcode::ClearReg:
                        allowed = ops[0].reg.isVirtualFloat();
                        break;
                    default:
                        break;
                }
            }
            if (!allowed || operations > K_MAX_ARM_OPERATIONS)
                return false;

            // Any other touch of a register drops the form it carries.
            for (const MicroReg reg : useDef.uses)
            {
                if (reg != keptForm)
                    forms.erase(reg.packed);
            }
            for (const MicroReg def : useDef.defs)
            {
                if (def != keptForm)
                    forms.erase(def.packed);
            }

            for (const MicroReg def : useDef.defs)
            {
                if (!def.isVirtualFloat())
                    return false;
                // The block's stored values feed the selects after the arm: the arm must not
                // overwrite one.
                for (const TrackedStore& store : state.stores)
                {
                    if (store.value == def)
                        return false;
                }
                if (std::ranges::find(armDefs, def) == armDefs.end())
                    armDefs.push_back(def);
                ++state.versions[def.packed];
            }
        }

        if (candidate.stores.empty())
            return false;

        // The arm stores what it computed at its last store of each location; that register
        // must still hold the value it stored there. A single-precision mask covers only the
        // low four bytes of a lane, which a double select would read past.
        for (ArmStore& store : candidate.stores)
        {
            if (store.last && current[store.tracked].version != state.versionOf(store.value))
                return false;
            if (getNumBits(state.stores[store.tracked].bits) > getNumBits(candidate.compareBits))
                return false;

            // A form read or rewritten after its store no longer stands for the stored value.
            const auto form = forms.find(store.value.packed);
            if (store.xorRef.isValid() && (!store.last || form == forms.end() || form->second.stage != 3 || form->second.xorRef != store.xorRef))
                store.xorRef = MicroInstrRef::invalid();
            if (store.xorRef.isValid())
                candidate.loads[form->second.load].fromMask = true;

            // The block's own store still names its location here when its registers kept
            // their versions: it moves to the end instead of the arm's store, which may go
            // through an address the block no longer needs.
            const TrackedStore& tracked = state.stores[store.tracked];
            store.moveBlockStore        = store.last && state.versionOf(tracked.rawBase) == tracked.rawBaseVersion &&
                                   (!tracked.rawIndex.isValid() || state.versionOf(tracked.rawIndex) == tracked.rawIndexVersion);
        }

        // The arm now runs on both paths: nothing it defines may be read after the join.
        for (const MicroReg def : armDefs)
        {
            if (def == candidate.lhs || def == candidate.rhs)
                return false;
            if (MicroPassHelpers::isRegisterLiveAfterInstruction(context, lastRef, def))
                return false;
        }

        candidate.tracked = state.stores;
        return true;
    }

    void rewrite(const Candidate& candidate, MicroPassContext& context, uint32_t& nextFloatIndex)
    {
        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;

        const MicroReg mask = MicroReg::virtualFloatReg(nextFloatIndex++);
        {
            MicroInstrOperand ops[6];
            ops[0].reg      = mask;
            ops[1].reg      = candidate.lhs;
            ops[2].reg      = candidate.rhs;
            ops[3].opBits   = MicroOpBits::B128;
            ops[4].microOp  = candidate.compareBits == MicroOpBits::B32 ? MicroOp::VecCmpF32 : MicroOp::VecCmpF64;
            ops[5].valueU64 = candidate.predicate;
            storage.insertDerivedBefore(operands, candidate.armFirstRef, MicroInstrOpcode::OpTernaryRegRegRegImm, ops);
        }

        for (const ArmLoad& load : candidate.loads)
        {
            MicroInstrOperand ops[3];
            ops[0].reg = load.dst;
            ops[1].reg = load.fromMask ? mask : load.source;
            // A whole-register move: a scalar one merges into the destination's other lanes
            // and would chain each iteration to the register's previous value.
            ops[2].opBits = MicroOpBits::B128;
            storage.insertDerivedBefore(operands, load.ref, MicroInstrOpcode::LoadRegReg, ops);
            storage.erase(load.ref);
        }

        for (const ArmStore& store : candidate.stores)
        {
            if (!store.last)
            {
                storage.erase(store.ref);
                continue;
            }

            const TrackedStore& tracked = candidate.tracked[store.tracked];
            MicroReg            select  = store.value;
            if (store.xorRef.isValid())
            {
                // t = mask; t &= k; t ^= h
                MicroInstr*        xorInst = storage.ptr(store.xorRef);
                MicroInstrOperand* xorOps  = xorInst->ops(operands);
                xorOps[3].microOp          = MicroOp::FloatAnd;

                MicroInstrOperand ops[4];
                ops[0].reg     = store.value;
                ops[1].reg     = tracked.value;
                ops[2].opBits  = tracked.bits;
                ops[3].microOp = MicroOp::FloatXor;
                storage.insertDerivedBefore(operands, store.ref, MicroInstrOpcode::OpBinaryRegReg, ops);
            }
            else
            {
                select = MicroReg::virtualFloatReg(nextFloatIndex++);
                MicroInstrOperand copyOps[3];
                copyOps[0].reg    = select;
                copyOps[1].reg    = tracked.value;
                copyOps[2].opBits = MicroOpBits::B128;
                storage.insertDerivedBefore(operands, store.ref, MicroInstrOpcode::LoadRegReg, copyOps);

                MicroInstrOperand blendOps[5];
                blendOps[0].reg     = select;
                blendOps[1].reg     = store.value;
                blendOps[2].reg     = mask;
                blendOps[3].opBits  = MicroOpBits::B128;
                blendOps[4].microOp = MicroOp::VecBlendVB;
                storage.insertDerivedBefore(operands, store.ref, MicroInstrOpcode::OpTernaryRegRegReg, blendOps);
            }

            const MicroInstrRef storeRef = store.moveBlockStore ? tracked.storeRef : store.ref;
            if (store.moveBlockStore)
            {
                storage.moveBefore(tracked.storeRef, store.ref);
                storage.erase(store.ref);
            }
            else
                storage.erase(tracked.storeRef);

            MicroInstr*        inst = storage.ptr(storeRef);
            MicroInstrOperand* ops  = inst->ops(operands);
            if (inst->op == MicroInstrOpcode::LoadMemReg)
                ops[1].reg = select;
            else
                ops[2].reg = select;
        }

        storage.erase(candidate.jumpRef);
    }

    bool isConstantDefinition(const MicroBuilder& builder, const MicroInstr& inst, const MicroInstrOperand* ops, MicroInstrRef ref)
    {
        switch (inst.op)
        {
            case MicroInstrOpcode::ClearReg:
            case MicroInstrOpcode::LoadRegImm:
                return true;
            case MicroInstrOpcode::LoadRegMem:
                return ops[1].reg.isInstructionPointer() && isReadOnlyConstant(builder, ref);
            default:
                return false;
        }
    }

    // True when the compare sits in a loop and neither operand changes inside the innermost
    // one: the loop body never defines it, or defines it once from a constant, so the branch
    // takes the same way on every iteration of one entry into the loop.
    bool isLoopInvariantCondition(const MicroPassContext& context, const Candidate& candidate)
    {
        const MicroControlFlowGraph& cfg = context.builder->controlFlowGraph();
        if (!cfg.hasLoop() || cfg.hasUnsupportedControlFlowForCfgLiveness())
            return false;
        const uint32_t entry = MicroPassHelpers::findSingleCfgEntry(cfg);
        if (entry == MicroPassHelpers::MicroDomTree::K_INVALID_NODE)
            return false;
        const uint32_t compareIndex = cfg.indexOf(candidate.compareRef);
        if (compareIndex == MicroControlFlowGraph::K_NO_INDEX)
            return false;

        const MicroPassHelpers::MicroDomTree    dom   = MicroPassHelpers::computeInstructionDominators(cfg, entry, context.ssaState);
        const MicroPassHelpers::NaturalLoopMap& loops = MicroPassHelpers::naturalLoopsFor(context.ssaState, cfg, dom);
        const MicroPassHelpers::NaturalLoop*    inner = nullptr;
        for (const MicroPassHelpers::NaturalLoop& loop : loops | std::views::values)
        {
            if (compareIndex < loop.inBody.size() && loop.inBody[compareIndex] && (!inner || loop.bodySize < inner->bodySize))
                inner = &loop;
        }
        if (!inner)
            return false;

        const MicroStorage&        storage  = *context.instructions;
        const MicroOperandStorage& operands = *context.operands;
        const auto                 refs     = cfg.instructionRefs();
        uint32_t                   lhsDefs  = 0;
        uint32_t                   rhsDefs  = 0;
        for (uint32_t i = inner->bodyBegin; i < inner->bodyEnd; ++i)
        {
            if (!inner->inBody[i])
                continue;
            const MicroInstr* inst = storage.ptr(refs[i]);
            if (!inst)
                return false;
            const MicroInstrOperand* ops    = inst->ops(operands);
            const MicroInstrUseDef   useDef = inst->collectUseDef(operands, context.encoder);
            if (useDef.isCall)
                return false;
            for (const MicroReg def : useDef.defs)
            {
                if (def != candidate.lhs && def != candidate.rhs)
                    continue;
                if (!isConstantDefinition(*context.builder, *inst, ops, refs[i]))
                    return false;
                if ((def == candidate.lhs && ++lhsDefs > 1) || (def == candidate.rhs && ++rhsDefs > 1))
                    return false;
            }
        }
        return true;
    }

    // The branched form for a predictable condition: the arm reads the block's stored values
    // from their registers and keeps its last store of each location, and the block's store
    // of each location the arm writes moves to a new path that skips the arm.
    void sinkStoresIntoPaths(const Candidate& candidate, MicroPassContext& context)
    {
        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;

        MicroInstrRef joinRef = candidate.armFirstRef;
        while (storage.ptr(joinRef)->op != MicroInstrOpcode::Label)
            joinRef = storage.findNextInstructionRef(joinRef);

        const MicroInstrOperand* jumpOps  = storage.ptr(candidate.jumpRef)->ops(operands);
        const uint64_t           joinId   = jumpOps[2].valueU64;
        const MicroOpBits        jumpBits = jumpOps[1].opBits;
        const uint64_t           skipId   = context.builder->createLabel().get();

        for (const ArmLoad& load : candidate.loads)
        {
            MicroInstrOperand ops[3];
            ops[0].reg    = load.dst;
            ops[1].reg    = load.source;
            ops[2].opBits = MicroOpBits::B128;
            storage.insertDerivedBefore(operands, load.ref, MicroInstrOpcode::LoadRegReg, ops);
            storage.erase(load.ref);
        }

        {
            MicroInstrOperand ops[3];
            ops[0].cpuCond  = MicroCond::Unconditional;
            ops[1].opBits   = jumpBits;
            ops[2].valueU64 = joinId;
            storage.insertDerivedBefore(operands, joinRef, MicroInstrOpcode::JumpCond, ops);
            MicroInstrOperand labelOps[1];
            labelOps[0].valueU64 = skipId;
            storage.insertDerivedBefore(operands, joinRef, MicroInstrOpcode::Label, labelOps);
        }

        for (const ArmStore& store : candidate.stores)
        {
            if (!store.last)
            {
                storage.erase(store.ref);
                continue;
            }

            const TrackedStore& tracked = candidate.tracked[store.tracked];
            if (store.moveBlockStore)
            {
                storage.moveBefore(tracked.storeRef, joinRef);
                continue;
            }

            // The arm's address names the location on both paths: the arm defines only floats.
            const MicroInstr* armStore = storage.ptr(store.ref);
            const uint8_t     numOps   = armStore->numOperands;
            MicroInstrOperand ops[8];
            SWC_ASSERT(numOps <= std::size(ops));
            std::copy_n(armStore->ops(operands), numOps, ops);
            if (armStore->op == MicroInstrOpcode::LoadMemReg)
                ops[1].reg = tracked.value;
            else
                ops[2].reg = tracked.value;
            storage.insertDerivedBefore(operands, joinRef, armStore->op, std::span<const MicroInstrOperand>(ops, numOps));
            storage.erase(tracked.storeRef);
        }

        storage.ptr(candidate.jumpRef)->ops(operands)[2].valueU64 = skipId;
    }
}

bool BranchSimplify::convertFloatStoreTriangles(MicroPassContext& context)
{
    if (!context.builder || !context.instructions || !context.operands)
        return false;

    MicroStorage&              storage  = *context.instructions;
    const MicroOperandStorage& operands = *context.operands;

    std::vector<MicroInstrRef> jumps;
    for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
    {
        const MicroInstr& inst = *it;
        if (inst.op != MicroInstrOpcode::JumpCond)
            continue;
        const MicroInstrOperand* ops = inst.ops(operands);
        if (!ops || ops[0].cpuCond == MicroCond::Unconditional)
            continue;
        const MicroInstrRef next     = storage.findNextInstructionRef(it.current);
        const MicroInstr*   nextInst = next.isValid() ? storage.ptr(next) : nullptr;
        if (!nextInst || nextInst->op == MicroInstrOpcode::Label)
            continue;
        jumps.push_back(it.current);
    }

    bool     changed         = false;
    uint32_t nextFloatIndex  = 0;
    bool     floatIndexKnown = false;
    for (const MicroInstrRef jumpRef : jumps)
    {
        Candidate candidate;
        if (!matchCandidate(candidate, context, jumpRef))
            continue;

        ScanState state;
        if (!scanBlock(state, context, findBlockStart(storage, candidate.compareRef), candidate.compareRef))
            continue;
        if (!qualifyArm(candidate, context, state))
            continue;

        if (isLoopInvariantCondition(context, candidate))
            sinkStoresIntoPaths(candidate, context);
        else
        {
            if (!floatIndexKnown)
                nextFloatIndex = MicroPassHelpers::computeNextVirtualFloatRegIndex(context);
            floatIndexKnown = true;
            rewrite(candidate, context, nextFloatIndex);
        }
        context.builder->invalidateControlFlowGraph();
        changed = true;
    }

    return changed;
}

SWC_END_NAMESPACE();
