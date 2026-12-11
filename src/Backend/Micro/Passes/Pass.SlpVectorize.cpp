#include "pch.h"
#include "Backend/Micro/Passes/Pass.SlpVectorize.h"
#include "Backend/Encoder/Encoder.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroOptimizerStats.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroRelocation.h"
#include "Backend/Micro/MicroSsaState.h"
#include "Backend/Micro/Passes/Pass.SlpVectorize.Internal.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Main/CompilerInstance.h"
#include "Main/OptimizerRemarks.h"
#include "Main/TaskContext.h"
#include "Support/Core/PointerSet.h"
#include "Support/Report/Assert.h"

// Superword-level vectorization of straight-line blocks.
//
// The pass rebuilds each block's scalar dataflow as a value graph whose values
// carry either 32-bit or 64-bit-lane semantics. In the 32-bit mode, register
// copies and 64<-32 zero-extensions are transparent, and wider additions count as
// 32-bit lane additions
// (the low half of a wider add is the modular 32-bit sum), and in-block stores
// forward their value to later loads of the same location. Memory addresses
// are resolved through hoisted address chains down to a stable root register,
// so `%a = &[%root + 16]` followed by `[%a] = v` is understood as a store to
// (root, 16). Indexed accesses additionally retain the stable index and scale;
// a read-modify-write contributes both its input load and its final store.
//
// Seeds are the block's final lane-sized stores: four 32-bit or two 64-bit stores covering one
// contiguous 16-byte chunk of a root become one candidate group. Each group
// grows a tree by walking the lane values in lockstep - isomorphic
// binary operations recurse into their operands, adjacent loads of block
// -entry memory become one packed load, a lane permutation of an already
// -vectorized tuple becomes one shuffle, and equal shift or rotate immediates
// become packed shifts (byte-aligned rotates can use a byte permutation; other
// rotates expand to shift/shift/or).
// Shared subtrees are memoized on the ordered lane tuple, which turns the second half
// of a ChaCha20 double round into shuffles of the first half's vectors
// instead of a recomputation.
//
// Packed stores stay at the group's first original store. Their input snapshots
// precede any clobber, and packed calculations follow their scalar prerequisites.
// Every scalar store to the vectorized locations is erased. The scalar chain that fed them is left in
// place - it has become dead code, and the cleanup sweep that follows the
// pass removes it. Deleting a store is only sound if nothing still reads the
// location afterwards, so any surviving load of a vectorized location that
// sits after the first deleted store must itself be provably dead once the
// stores are gone; that check walks the SSA use lists, refusing phis, side
// effects, and instructions whose CPU flags may be consumed.
//
// Aliasing: all memory operations of a block must resolve against at most two
// roots - the stack pointer and one other - before any group is attempted.
// An incoming pointer predates the frame; another foreign pointer requires
// the shared proof that no frame address escapes on a path reaching the block.
// Two non-frame roots are never assumed disjoint, and any unresolvable memory
// operation in the block disables it entirely.

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint32_t K_INVALID_ID     = std::numeric_limits<uint32_t>::max();
    constexpr uint32_t K_MAX_LANE_COUNT = 4;

    struct LaneShape
    {
        uint32_t bytes = 4;

        uint32_t    count() const { return K_MICRO_128_BIT_BYTES / bytes; }
        MicroOpBits bits() const { return bytes == 4 ? MicroOpBits::B32 : MicroOpBits::B64; }
    };
    using MicroOptimizationLimits::SlpVectorize::K_MAX_PLAN_INSTRS;
    using MicroOptimizationLimits::SlpVectorize::K_MAX_TREE_DEPTH;

    // Lane operations the value graph models. Wider scalar forms map onto
    // these when their low 32 bits behave like the 32-bit operation.
    enum class LaneOp : uint8_t
    {
        Add,
        Sub,
        And,
        Or,
        Xor,
        FloatAdd,
        FloatSub,
        FloatMul,
        FloatDiv,
        FloatMin,
        FloatMax,
        FloatSqrt,
        FloatTruncToS32,
        FloatRound,
        ShiftLeft,
        ShiftRight,
        RotateLeft,
    };

    enum class SlpValueKind : uint8_t
    {
        Opaque,
        Const,
        Load,
        Unary,
        BinaryRegReg,
        BinaryRegImm,
    };

    struct SlpValue
    {
        SlpValueKind kind = SlpValueKind::Opaque;
        LaneOp       op   = LaneOp::Add;
        uint32_t     lhs  = K_INVALID_ID;
        uint32_t     rhs  = K_INVALID_ID;
        uint64_t     imm  = 0;

        uint32_t loadRootKey = K_INVALID_ID;
        uint64_t loadOffset  = 0;
        uint32_t loadEpoch   = 0;
    };

    struct SlpValueTable
    {
        std::vector<SlpValue> values;
        // Values sharing a hash, chained from the most recent one: the head is the id plus one
        // (zero when the hash is new) and each link names the previous id plus one. An interned
        // value is unique, so the order of a chain cannot change which id a lookup returns.
        FlatKeyMap<uint32_t, uint64_t> bucketHeads;
        std::vector<uint32_t>          bucketLinks;

        static uint64_t hashOf(const SlpValue& v)
        {
            uint64_t   h   = 1469598103934665603ull;
            const auto mix = [&h](uint64_t x) {
                h ^= x;
                h *= 1099511628211ull;
            };
            mix(static_cast<uint64_t>(v.kind));
            switch (v.kind)
            {
                case SlpValueKind::Const:
                    mix(v.imm);
                    break;
                case SlpValueKind::Load:
                    mix(v.loadRootKey);
                    mix(v.loadOffset);
                    mix(v.loadEpoch);
                    break;
                case SlpValueKind::Unary:
                    mix(static_cast<uint64_t>(v.op));
                    mix(v.lhs);
                    break;
                case SlpValueKind::BinaryRegReg:
                    mix(static_cast<uint64_t>(v.op));
                    mix(v.lhs);
                    mix(v.rhs);
                    break;
                case SlpValueKind::BinaryRegImm:
                    mix(static_cast<uint64_t>(v.op));
                    mix(v.lhs);
                    mix(v.imm);
                    break;
                case SlpValueKind::Opaque:
                    break;
            }
            return h;
        }

        static bool equal(const SlpValue& a, const SlpValue& b)
        {
            if (a.kind != b.kind)
                return false;
            switch (a.kind)
            {
                case SlpValueKind::Const:
                    return a.imm == b.imm;
                case SlpValueKind::Load:
                    return a.loadRootKey == b.loadRootKey && a.loadOffset == b.loadOffset && a.loadEpoch == b.loadEpoch;
                case SlpValueKind::Unary:
                    return a.op == b.op && a.lhs == b.lhs;
                case SlpValueKind::BinaryRegReg:
                    return a.op == b.op && a.lhs == b.lhs && a.rhs == b.rhs;
                case SlpValueKind::BinaryRegImm:
                    return a.op == b.op && a.lhs == b.lhs && a.imm == b.imm;
                case SlpValueKind::Opaque:
                    return false;
            }
            return false;
        }

        uint32_t makeOpaque()
        {
            values.push_back(SlpValue{});
            return static_cast<uint32_t>(values.size() - 1);
        }

        uint32_t intern(const SlpValue& v)
        {
            // No commutative canonicalization: tuples are matched lane by
            // lane, and swapping operands in one lane but not its siblings
            // would misalign the operand roles across the group. The scan
            // produces consistent shapes for isomorphic code as written.
            const uint64_t h    = hashOf(v);
            uint32_t&      head = bucketHeads.getOrInsert(h);
            for (uint32_t link = head; link; link = bucketLinks[link - 1])
            {
                if (equal(values[link - 1], v))
                    return link - 1;
            }

            values.push_back(v);
            const auto id = static_cast<uint32_t>(values.size() - 1);
            if (bucketLinks.size() < values.size())
                bucketLinks.resize(values.size(), 0);
            bucketLinks[id] = head;
            head            = id + 1;
            return id;
        }

        const SlpValue& get(uint32_t id) const { return values[id]; }
    };

    struct LocationKey
    {
        uint64_t offset  = 0;
        uint32_t rootKey = 0;

        bool operator==(const LocationKey&) const = default;
    };

    struct LocationKeyHash
    {
        size_t operator()(const LocationKey& key) const
        {
            return std::hash<uint64_t>{}(key.offset) ^ (std::hash<uint32_t>{}(key.rootKey) << 1);
        }
    };

    struct MemLocation
    {
        uint32_t      valueId          = K_INVALID_ID;
        uint32_t      epoch            = 0;
        bool          hasNonPlainStore = false;
        bool          lastIsLaneStore  = false;
        bool          vectorized       = false;
        MicroInstrRef lastStoreRef     = MicroInstrRef::invalid();
    };

    struct StoreRecord
    {
        MicroInstrRef instRef   = MicroInstrRef::invalid();
        uint32_t      pos       = 0;
        uint32_t      rootKey   = K_INVALID_ID;
        uint64_t      offset    = 0;
        uint32_t      size      = 0;
        bool          plainLane = false;
    };

    struct LoadRecord
    {
        MicroInstrRef instRef = MicroInstrRef::invalid();
        uint32_t      pos     = 0;
        uint32_t      rootKey = K_INVALID_ID;
        uint64_t      offset  = 0;
        uint32_t      size    = 0;
        MicroReg      dstReg  = MicroReg::invalid();
    };

    // How much is known about where a root register points, which is what
    // decides whether two roots may be assumed disjoint.
    enum class RootKind : uint8_t
    {
        // The stack pointer: everything it addresses is this frame.
        StackPointer,
        // A value the caller computed and passed in, so it was formed before
        // this frame existed and cannot point into it.
        Parameter,
        // Anything else. Never assumed disjoint from another root.
        Unknown,
        IndexedFrame,
    };

    struct RootInfo
    {
        MicroReg reg   = MicroReg::invalid();
        MicroReg index = MicroReg::invalid();
        uint64_t scale = 1;
        RootKind kind  = RootKind::Unknown;
        // Global position of the root register's single definition, or
        // K_INVALID_ID when the root is the stack pointer (always available).
        uint32_t defPos = K_INVALID_ID;
    };

    struct IndexedRootKey
    {
        uint32_t base  = 0;
        uint32_t index = 0;
        uint64_t scale = 1;

        bool operator==(const IndexedRootKey&) const = default;
    };

    struct IndexedRootKeyHash
    {
        size_t operator()(const IndexedRootKey& key) const
        {
            return std::hash<uint64_t>{}((static_cast<uint64_t>(key.base) << 32) | key.index) ^ std::hash<uint64_t>{}(key.scale);
        }
    };

    struct PlanInstr
    {
        enum class Kind : uint8_t
        {
            LoadVec,
            LoadBroadcast,
            StoreVec,
            Copy,
            BinaryRegReg,
            BinaryRegImm,
            LoadSplat,
            Broadcast,
            GatherPair,
            RotateBytes,
            // Non-destructive forms: the destination is a register of its own,
            // so the packed value feeding the operation is not overwritten and
            // needs no copy. Emitted instead of the Copy pairs above wherever
            // the encoder has the VEX encodings.
            BinaryRegRegReg,
            BinaryRegRegImm,
            VecUnary,
            Shuffle,
        };

        Kind          kind              = Kind::Copy;
        uint32_t      dst               = 0;
        uint32_t      src               = 0;
        uint32_t      src2              = 0;
        MicroOp       op                = MicroOp::VecXor;
        uint64_t      imm               = 0;
        uint32_t      rootKey           = K_INVALID_ID;
        uint64_t      baseOffset        = 0;
        MicroReg      scalarReg         = MicroReg::invalid();
        MicroReg      scalarReg2        = MicroReg::invalid();
        MicroInstrRef scalarDefinition  = MicroInstrRef::invalid();
        uint32_t      scalarPosition    = 0;
        MicroInstrRef scalarDefinition2 = MicroInstrRef::invalid();
        uint32_t      scalarPosition2   = 0;
    };

    struct RegDefInfo
    {
        MicroInstrRef defRef   = MicroInstrRef::invalid();
        uint32_t      defPos   = 0;
        uint32_t      defCount = 0;
    };

    // ------------------------------------------------------------------
    // Whole-function context

    struct SlpRemarks
    {
        OptimizerRemarks* report;
        Utf8              function;
        std::string_view  pass;
    };

    struct SlpFunctionContext
    {
        LaneShape            shape;
        MicroPassContext*    context  = nullptr;
        MicroStorage*        storage  = nullptr;
        MicroOperandStorage* operands = nullptr;
        const Encoder*       encoder  = nullptr;
        const SlpRemarks*    remarks  = nullptr;

        // Single-definition map over virtual registers, for address rooting, keyed by the
        // register's packed form. Owned by the function's definition scan.
        const FlatKeyMap<RegDefInfo>* regDefs = nullptr;

        // Root registry: register -> dense key.
        FlatKeyMap<uint32_t>                                             rootKeys;
        std::vector<RootInfo>                                            roots;
        std::unordered_map<IndexedRootKey, uint32_t, IndexedRootKeyHash> indexedRootKeys;

        const MicroSsaState*                          ssa = nullptr;
        std::optional<MicroPassHelpers::FramePrivacy> framePrivacy;

        uint32_t nextVirtualFloatRegIndex = 0;
        uint32_t nextVirtualIntRegIndex   = 0;
        // Position of the function's first call. A register copied out of a
        // physical register before it holds an incoming ABI argument; after
        // it, the same shape is a returned value of unknown provenance.
        uint32_t firstCallPos = K_INVALID_ID;

        uint32_t rootKeyFor(MicroReg reg, RootKind kind, uint32_t defPos)
        {
            if (const uint32_t* known = rootKeys.find(reg.packed))
                return *known;
            const auto key = static_cast<uint32_t>(roots.size());
            rootKeys.emplace(reg.packed, key);
            roots.push_back(RootInfo{.reg = reg, .kind = kind, .defPos = defPos});
            return key;
        }
    };

    // ------------------------------------------------------------------
    // Per-block scan state

    struct BlockInstr
    {
        MicroInstrRef instRef = MicroInstrRef::invalid();
        MicroInstr*   inst    = nullptr;
        uint32_t      pos     = 0;
    };

    struct BlockScan
    {
        LaneShape               shape;
        std::vector<BlockInstr> instrs;

        SlpValueTable values;
        // Current lane value per register (the low shape.bytes bytes), by packed register.
        FlatKeyMap<uint32_t> regValues;
        // Stable value for registers live at block entry, by packed register, and the register
        // of each such value. Every entry value is a fresh opaque one, so a value names at most
        // one register.
        FlatKeyMap<uint32_t> entryValues;
        FlatKeyMap<uint32_t> entryRegByValue;
        struct AvailableScalar
        {
            MicroReg      reg;
            MicroInstrRef definition;
            uint32_t      position;
        };
        FlatKeyMap<AvailableScalar>                availableScalars;
        std::vector<std::pair<MicroReg, uint32_t>> scalarDefinitions;
        std::vector<uint32_t>                      valueUseCounts;
        MicroInstrRef                              currentInstruction;
        uint32_t                                   currentPosition = 0;
        // Memory state per (rootKey, offset), lane-aligned slots.
        std::unordered_map<LocationKey, MemLocation, LocationKeyHash> locations;

        std::vector<StoreRecord> stores;
        std::vector<LoadRecord>  loads;

        bool hasUnresolvedMemRead  = false;
        bool hasUnresolvedMemWrite = false;

        static LocationKey locationKey(uint32_t rootKey, uint64_t offset)
        {
            // Negative displacements use the high offset bits too. Packing a root
            // into those bits aliases locations and corrupts the root on decoding.
            return {.offset = offset, .rootKey = rootKey};
        }
    };

    // ------------------------------------------------------------------

    bool isStackPointer(const SlpFunctionContext& fn, MicroReg reg)
    {
        return fn.encoder && reg == fn.encoder->stackPointerReg();
    }

    // Resolves a memory operand's base register to (rootKey, extra offset) by
    // walking single-definition address chains: `lea` style address loads and
    // 64-bit register copies. A multi-definition root is kept as a snapshot
    // and must be stable across the block's accesses; copies out of such a
    // register remain distinct roots because they can capture older values.
    bool resolveRoot(SlpFunctionContext& fn, MicroReg baseReg, uint64_t& inOutOffset, uint32_t& outRootKey)
    {
        MicroReg reg = baseReg;
        for (uint32_t depth = 0; depth < MicroPassHelpers::K_MAX_ROOT_CHAIN; ++depth)
        {
            if (isStackPointer(fn, reg))
            {
                outRootKey = fn.rootKeyFor(reg, RootKind::StackPointer, K_INVALID_ID);
                return true;
            }

            if (!reg.isVirtual())
                return false;

            const RegDefInfo* defIt = fn.regDefs->find(reg.packed);
            if (!defIt)
                return false;
            if (defIt->defCount != 1)
            {
                // A loop-carried register can be stable over this block's
                // accesses. The block validates its definition positions later.
                outRootKey = fn.rootKeyFor(reg, RootKind::Unknown, K_INVALID_ID);
                return true;
            }

            const MicroInstr* defInst = fn.storage->ptr(defIt->defRef);
            if (!defInst)
                return false;

            const MicroInstrOperand* defOps      = defInst->ops(*fn.operands);
            const bool               addressCopy = (defInst->op == MicroInstrOpcode::LoadAddrRegMem || defInst->op == MicroInstrOpcode::LoadRegReg) && defOps && defOps[2].opBits == MicroOpBits::B64;
            if (addressCopy)
            {
                const MicroReg    source       = defOps[1].reg;
                const RegDefInfo* sourceDef    = fn.regDefs->find(source.packed);
                const bool        stableSource = isStackPointer(fn, source) || (source.isVirtual() && sourceDef && sourceDef->defCount == 1);
                if (stableSource)
                {
                    if (defInst->op == MicroInstrOpcode::LoadAddrRegMem)
                        inOutOffset += defOps[3].valueU64;
                    reg = source;
                    continue;
                }
            }

            // The register itself is the root value. A copy out of a physical
            // register taken before the function's first call is an incoming
            // argument: the caller formed it before this frame existed, which
            // is what makes it provably disjoint from the frame.
            auto kind = RootKind::Unknown;
            if (defInst->op == MicroInstrOpcode::LoadRegReg && defOps && defOps[2].opBits == MicroOpBits::B64 &&
                !defOps[1].reg.isVirtual() && defOps[1].reg.isInt() && defIt->defPos < fn.firstCallPos)
            {
                kind = RootKind::Parameter;
            }

            outRootKey = fn.rootKeyFor(reg, kind, defIt->defPos);
            return true;
        }

        return false;
    }

    // Match one affine address, not just its base. Different indexes remain
    // different, potentially aliasing roots and cannot be packed together.
    bool resolveIndexedRoot(SlpFunctionContext& fn, uint64_t& offset, uint32_t& rootKey, const MicroInstr& inst)
    {
        MicroPassHelpers::AmcLayout layout;
        if (!MicroPassHelpers::amcLayoutFor(layout, inst.op))
            return false;
        const auto*    ops   = inst.ops(*fn.operands);
        const uint64_t scale = ops[layout.mulIdx].valueU64;
        if (scale != 1 && scale != 2 && scale != 4 && scale != 8)
            return false;
        uint32_t baseKey     = K_INVALID_ID;
        uint32_t indexKey    = K_INVALID_ID;
        uint64_t indexOffset = 0;
        if (!resolveRoot(fn, ops[layout.baseIdx].reg, offset, baseKey) ||
            !resolveRoot(fn, ops[layout.indexIdx].reg, indexOffset, indexKey))
            return false;
        offset += indexOffset * scale;
        const IndexedRootKey key{baseKey, indexKey, scale};
        const auto [it, inserted] = fn.indexedRootKeys.try_emplace(key, static_cast<uint32_t>(fn.roots.size()));
        if (inserted)
        {
            const RootInfo base  = fn.roots[baseKey];
            const RootInfo index = fn.roots[indexKey];
            fn.roots.push_back(RootInfo{.reg = base.reg, .index = index.reg, .scale = scale, .kind = base.kind == RootKind::StackPointer ? RootKind::IndexedFrame : base.kind == RootKind::Parameter && index.kind == RootKind::Parameter ? RootKind::Parameter
                                                                                                                                                                                                                                          : RootKind::Unknown});
        }
        rootKey = it->second;
        return true;
    }

    // Give the scanner the ordinary operand layout while preserving the actual
    // instruction and its SSA definition. Address identity is resolved separately.
    MicroInstrOpcode normalizeIndexedAccess(MicroInstrOperand* out, const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadAmcRegMem:
                out[0] = ops[0];
                out[1] = ops[1];
                out[2] = ops[3];
                if (ops[3].opBits == ops[4].opBits)
                {
                    out[3] = ops[6];
                    return MicroInstrOpcode::LoadRegMem;
                }
                out[3] = ops[4];
                out[4] = ops[6];
                return MicroInstrOpcode::LoadZeroExtRegMem;
            case MicroInstrOpcode::LoadZeroExtAmcRegMem:
            case MicroInstrOpcode::LoadSignedExtAmcRegMem:
                out[0] = ops[0];
                out[1] = ops[1];
                out[2] = ops[3];
                out[3] = ops[4];
                out[4] = ops[6];
                return inst.op == MicroInstrOpcode::LoadZeroExtAmcRegMem ? MicroInstrOpcode::LoadZeroExtRegMem : MicroInstrOpcode::LoadSignedExtRegMem;
            case MicroInstrOpcode::LoadAmcMemReg:
                out[0] = ops[0];
                out[1] = ops[2];
                out[2] = ops[4];
                out[3] = ops[6];
                return MicroInstrOpcode::LoadMemReg;
            case MicroInstrOpcode::LoadAmcMemImm:
                out[0] = ops[0];
                out[1] = ops[4];
                out[2] = ops[6];
                out[3] = ops[7];
                return MicroInstrOpcode::LoadMemImm;
            case MicroInstrOpcode::OpBinaryRegAmcMem:
                out[0] = ops[0];
                out[1] = ops[1];
                out[2] = ops[3];
                out[3] = ops[7];
                out[4] = ops[6];
                return MicroInstrOpcode::OpBinaryRegMem;
            case MicroInstrOpcode::OpBinaryAmcMemReg:
                out[0] = ops[0];
                out[1] = ops[2];
                out[2] = ops[4];
                out[3] = ops[7];
                out[4] = ops[6];
                return MicroInstrOpcode::OpBinaryMemReg;
            case MicroInstrOpcode::OpBinaryAmcMemImm:
                out[0] = ops[0];
                out[1] = ops[2];
                out[2] = ops[7];
                out[3] = ops[5];
                out[4] = ops[6];
                return MicroInstrOpcode::OpBinaryMemImm;
            default:
                return inst.op;
        }
    }

    bool hasPrivateFrame(SlpFunctionContext& fn, MicroInstrRef lastRef)
    {
        if (!fn.framePrivacy)
        {
            std::vector<MicroInstrRef>                         refs;
            std::vector<MicroInstrUseDef>                      useDefs;
            FlatKeyMap<MicroPassHelpers::RegDefinitionSummary> definitions;
            refs.reserve(fn.storage->count());
            useDefs.reserve(fn.storage->count());
            for (auto it = fn.storage->view().begin(); it != fn.storage->view().end(); ++it)
            {
                refs.push_back(it.current);
                useDefs.push_back(it->collectUseDef(*fn.operands, fn.encoder));
                for (const MicroReg reg : useDefs.back().defs)
                    ++definitions.getOrInsert(reg.packed).count;
            }
            fn.framePrivacy = MicroPassHelpers::analyzeFramePrivacy(*fn.context, refs, useDefs, definitions, true);
        }
        if (fn.framePrivacy->framePrivate)
            return true;
        if (fn.framePrivacy->escapes.empty())
            return false;

        // A later escape cannot alias an earlier access unless control flow
        // can bring it back here. Include every path, including cycles.
        const auto&    cfg       = fn.context->builder->controlFlowGraph();
        const uint32_t lastIndex = cfg.indexOf(lastRef);
        if (lastIndex == MicroControlFlowGraph::K_NO_INDEX)
            return false;
        return !cfg.reachableFrom(fn.framePrivacy->escapes)[lastIndex];
    }

    uint32_t entryValueFor(BlockScan& scan, MicroReg reg)
    {
        if (const uint32_t* known = scan.entryValues.find(reg.packed))
            return *known;
        const uint32_t valueId = scan.values.makeOpaque();
        scan.entryValues.emplace(reg.packed, valueId);
        scan.entryRegByValue.emplace(valueId, reg.packed);
        return valueId;
    }

    uint32_t currentValue(BlockScan& scan, MicroReg reg)
    {
        if (const uint32_t* known = scan.regValues.find(reg.packed))
            return *known;
        const uint32_t valueId = entryValueFor(scan, reg);
        scan.regValues.emplace(reg.packed, valueId);
        return valueId;
    }

    void setValue(BlockScan& scan, MicroReg reg, uint32_t valueId)
    {
        scan.regValues.getOrInsert(reg.packed) = valueId;
        if (reg.isVirtualFloat())
        {
            scan.scalarDefinitions.emplace_back(reg, scan.currentPosition);
            const auto kind = scan.values.get(valueId).kind;
            if (kind == SlpValueKind::Unary || kind == SlpValueKind::BinaryRegReg)
                scan.availableScalars.emplace(valueId, BlockScan::AvailableScalar{reg, scan.currentInstruction, scan.currentPosition});
        }
    }

    void setOpaque(BlockScan& scan, MicroReg reg)
    {
        setValue(scan, reg, scan.values.makeOpaque());
    }

    // Every register the instruction defines becomes an opaque value.
    void setDefsOpaque(const SlpFunctionContext& fn, BlockScan& scan, const MicroInstr& inst)
    {
        const MicroInstrDef& info = MicroInstr::info(inst.op);
        if (info.flags.has(MicroInstrFlagsE::IsCallInstruction) || info.flags.has(MicroInstrFlagsE::EncoderRegUseDef))
        {
            const MicroInstrUseDef useDef = inst.collectUseDef(*fn.operands, fn.encoder);
            for (const MicroReg reg : useDef.defs)
                setOpaque(scan, reg);
        }
        else if (const MicroInstrOperand* ops = inst.ops(*fn.operands))
        {
            const auto modes = info.resolvedRegModes(ops);
            for (size_t i = 0; i < modes.size(); ++i)
            {
                if ((modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef) &&
                    ops[i].reg.isValid() && !ops[i].reg.isNoBase())
                    setOpaque(scan, ops[i].reg);
            }
        }
    }

    void killLocationRange(BlockScan& scan, uint32_t rootKey, uint64_t offset, uint32_t size, MicroInstrRef storeRef)
    {
        const uint64_t first = offset & ~static_cast<uint64_t>(scan.shape.bytes - 1);
        // Bound the walk by its byte count: incrementing an absolute displacement
        // near -1 can wrap to zero and keep an unsigned end comparison true forever.
        const uint64_t covered = offset - first + size;
        for (uint64_t delta = 0; delta < covered; delta += scan.shape.bytes)
        {
            MemLocation& loc     = scan.locations[BlockScan::locationKey(rootKey, first + delta)];
            loc.valueId          = K_INVALID_ID;
            loc.epoch            = loc.epoch + 1;
            loc.hasNonPlainStore = true;
            loc.lastIsLaneStore  = false;
            loc.lastStoreRef     = storeRef;
        }
    }

    // ------------------------------------------------------------------
    // Scan helpers per instruction shape

    bool isLaneTransparentCopy(const MicroInstr& inst, const MicroInstrOperand* ops, LaneShape shape)
    {
        if (inst.op == MicroInstrOpcode::LoadRegReg)
        {
            // A scalar float copy carries its low lane unchanged. Its
            // upper vector lanes are irrelevant to a graph made exclusively
            // from scalar operations, so it is as transparent as an
            // integer lane copy here.
            if (ops[2].opBits == shape.bits() ||
                (ops[2].opBits == MicroOpBits::B128 && ops[0].reg.isAnyFloat() && ops[1].reg.isAnyFloat()))
                return true;
            return ops[2].opBits == MicroOpBits::B64 && !ops[0].reg.isAnyFloat() && !ops[1].reg.isAnyFloat();
        }
        if (inst.op == MicroInstrOpcode::LoadZeroExtRegReg)
            return shape.bytes == 4 && ops[2].opBits == MicroOpBits::B64 && ops[3].opBits == MicroOpBits::B32;
        return false;
    }

    bool laneOpForBinaryRegReg(MicroOp op, MicroOpBits opBits, LaneOp& outOp, LaneShape shape)
    {
        if (opBits != MicroOpBits::B32 && opBits != MicroOpBits::B64)
            return false;

        // The 64-bit lane mode only models floating arithmetic. Integer
        // truncation and overflow rules belong to the existing 32-bit mode.
        if (shape.bytes == 8 && op != MicroOp::FloatAdd && op != MicroOp::FloatSubtract &&
            op != MicroOp::FloatMultiply && op != MicroOp::FloatDivide && op != MicroOp::FloatMin &&
            op != MicroOp::FloatMax && op != MicroOp::FloatAnd)
            return false;

        switch (op)
        {
            case MicroOp::Add:
                outOp = LaneOp::Add;
                return true;
            case MicroOp::Subtract:
                outOp = LaneOp::Sub;
                return true;
            case MicroOp::And:
                outOp = LaneOp::And;
                return true;
            case MicroOp::Or:
                outOp = LaneOp::Or;
                return true;
            case MicroOp::Xor:
                outOp = LaneOp::Xor;
                return true;
            case MicroOp::FloatAdd:
                if (opBits != shape.bits())
                    return false;
                outOp = LaneOp::FloatAdd;
                return true;
            case MicroOp::FloatSubtract:
                if (opBits != shape.bits())
                    return false;
                outOp = LaneOp::FloatSub;
                return true;
            case MicroOp::FloatMultiply:
                if (opBits != shape.bits())
                    return false;
                outOp = LaneOp::FloatMul;
                return true;
            case MicroOp::FloatDivide:
                if (opBits != shape.bits())
                    return false;
                outOp = LaneOp::FloatDiv;
                return true;
            case MicroOp::FloatMin:
                if (opBits != shape.bits())
                    return false;
                outOp = LaneOp::FloatMin;
                return true;
            case MicroOp::FloatMax:
                if (opBits != shape.bits())
                    return false;
                outOp = LaneOp::FloatMax;
                return true;
            // Scalar FloatAnd is a bitwise operation on the f32 bit pattern.
            // VecAnd applies that same operation independently to every lane.
            case MicroOp::FloatAnd:
                if (opBits != shape.bits())
                    return false;
                outOp = LaneOp::And;
                return true;
            default:
                return false;
        }
    }

    bool laneOpForBinaryRegImm(MicroOp op, MicroOpBits opBits, uint64_t imm, LaneOp& outOp, uint64_t& outImm)
    {
        switch (op)
        {
            case MicroOp::Add:
            case MicroOp::Subtract:
            case MicroOp::And:
            case MicroOp::Or:
            case MicroOp::Xor:
                if (opBits != MicroOpBits::B32 && opBits != MicroOpBits::B64)
                    return false;
                outOp  = op == MicroOp::Add ? LaneOp::Add : op == MicroOp::Subtract ? LaneOp::Sub
                                                        : op == MicroOp::And        ? LaneOp::And
                                                        : op == MicroOp::Or         ? LaneOp::Or
                                                                                    : LaneOp::Xor;
                outImm = imm & 0xFFFFFFFFull;
                return true;

            case MicroOp::ShiftLeft:
                // The low 32 bits of a wider left shift are the 32-bit shift.
                if ((opBits != MicroOpBits::B32 && opBits != MicroOpBits::B64) || imm >= 32)
                    return false;
                outOp  = LaneOp::ShiftLeft;
                outImm = imm;
                return true;

            case MicroOp::ShiftRight:
                // A wider right shift pulls bits above the lane into it, so
                // only the exact 32-bit form is a lane operation.
                if (opBits != MicroOpBits::B32 || imm >= 32)
                    return false;
                outOp  = LaneOp::ShiftRight;
                outImm = imm;
                return true;

            case MicroOp::RotateLeft:
            case MicroOp::RotateRight:
                if (opBits != MicroOpBits::B32 || imm == 0 || imm >= 32)
                    return false;
                outOp  = LaneOp::RotateLeft;
                outImm = op == MicroOp::RotateLeft ? imm : 32 - imm;
                return true;

            case MicroOp::FloatRound:
                if (opBits != MicroOpBits::B32 || imm > 3)
                    return false;
                outOp  = LaneOp::FloatRound;
                outImm = imm;
                return true;

            default:
                return false;
        }
    }

    // ------------------------------------------------------------------
    // Vector plan

    struct TupleKey
    {
        std::array<uint32_t, K_MAX_LANE_COUNT> ids{K_INVALID_ID, K_INVALID_ID, K_INVALID_ID, K_INVALID_ID};

        bool     operator==(const TupleKey& other) const { return ids == other.ids; }
        uint64_t hash() const
        {
            uint64_t h = 1469598103934665603ull;
            for (const uint32_t id : ids)
            {
                h ^= id;
                h *= 1099511628211ull;
            }
            return h;
        }
    };

    template<typename V>
    struct TupleMap
    {
        struct Bucket
        {
            uint64_t hash = 0;
            uint64_t head = 0;
        };

        struct Entry
        {
            TupleKey key;
            V        value{};
            uint64_t previous = 0;
        };

        const V* find(const TupleKey& key) const
        {
            return find(key, key.hash());
        }

        const V* find(const TupleKey& key, const uint64_t hash) const
        {
            const Bucket* bucket = findBucket(hash);
            for (uint64_t link = bucket ? bucket->head : 0; link; link = entries[link - 1].previous)
            {
                const Entry& candidate = entries[link - 1];
                if (candidate.key == key)
                    return &candidate.value;
            }
            return nullptr;
        }

        // Call after a failed find so a new tuple's collision chain is not walked twice.
        void emplaceAbsent(const TupleKey& key, const uint64_t hash, const V& value)
        {
            insert<false>(key, hash, value);
        }

        template<typename... Args>
        void try_emplace(const TupleKey& key, const uint64_t hash, Args&&... args)
        {
            insert<true>(key, hash, V{std::forward<Args>(args)...});
        }

        const V& at(const TupleKey& key) const
        {
            const V* value = find(key);
            SWC_ASSERT(value != nullptr);
            return *value;
        }

        size_t size() const { return entries.size(); }

        void truncate(size_t count)
        {
            SWC_ASSERT(count <= entries.size());
            if (count == entries.size())
                return;

            entries.resize(count);
            std::ranges::fill(buckets, Bucket{});
            bucketCount = 0;
            for (size_t index = 0; index < count; ++index)
            {
                Entry&         entry  = entries[index];
                const uint64_t hash   = entry.key.hash();
                Bucket&        bucket = bucketForInsert(hash);
                entry.previous        = bucket.head;
                if (!bucket.head)
                {
                    bucket.hash = hash;
                    ++bucketCount;
                }
                bucket.head = index + 1;
            }
        }

    private:
        template<bool checkExisting>
        void insert(const TupleKey& key, const uint64_t hash, const V& value)
        {
            if (buckets.empty())
                rehash(K_INITIAL_BUCKETS);
            Bucket* destination = &bucketForInsert(hash);
            if constexpr (checkExisting)
            {
                for (uint64_t link = destination->head; link; link = entries[link - 1].previous)
                {
                    if (entries[link - 1].key == key)
                        return;
                }
            }

            if (!destination->head && (bucketCount + 1) * 4 > buckets.size() * 3)
            {
                rehash(buckets.size() * 2);
                destination = &bucketForInsert(hash);
            }
            entries.push_back(Entry{.key = key, .value = value, .previous = destination->head});
            if (!destination->head)
            {
                destination->hash = hash;
                ++bucketCount;
            }
            destination->head = entries.size();
        }

        static constexpr size_t K_INITIAL_BUCKETS = 8;

        const Bucket* findBucket(const uint64_t hash) const
        {
            if (buckets.empty())
                return nullptr;
            size_t index = static_cast<size_t>(hash) & (buckets.size() - 1);
            while (buckets[index].head)
            {
                if (buckets[index].hash == hash)
                    return &buckets[index];
                index = (index + 1) & (buckets.size() - 1);
            }
            return nullptr;
        }

        Bucket& bucketForInsert(const uint64_t hash)
        {
            size_t index = static_cast<size_t>(hash) & (buckets.size() - 1);
            while (buckets[index].head && buckets[index].hash != hash)
                index = (index + 1) & (buckets.size() - 1);
            return buckets[index];
        }

        void rehash(const size_t capacity)
        {
            std::vector<Bucket> previous = std::move(buckets);
            buckets.assign(capacity, Bucket{});
            for (const Bucket& bucket : previous)
            {
                if (!bucket.head)
                    continue;
                size_t index = static_cast<size_t>(bucket.hash) & (capacity - 1);
                while (buckets[index].head)
                    index = (index + 1) & (capacity - 1);
                buckets[index] = bucket;
            }
        }

        std::vector<Bucket> buckets;
        std::vector<Entry>  entries;
        size_t              bucketCount = 0;
    };

    struct VectorPlan
    {
        std::vector<PlanInstr> loads;
        std::vector<PlanInstr> ops;
        size_t                 storeCount = 0;

        uint32_t nextPlanReg   = 0;
        uint32_t arithmeticOps = 0;

        TupleMap<uint32_t> tupleRegs;
        // Equal sorted IDs make every permutation reusable from the first tuple.
        TupleMap<TupleKey> firstTupleBySortedKey;
        // A scalar immediate has the same four-lane representation in every
        // group, so one materialized splat feeds all of its vector uses.
        FlatKeyMap<uint32_t, uint64_t> splatRegs;

        struct Checkpoint
        {
            size_t   loadCount;
            size_t   opCount;
            size_t   tupleCount;
            size_t   sortedTupleCount;
            uint32_t nextPlanReg;
            uint32_t arithmeticOps;
        };

        size_t totalInstrs() const { return loads.size() + ops.size() + storeCount; }

        Checkpoint checkpoint() const
        {
            return {loads.size(), ops.size(), tupleRegs.size(), firstTupleBySortedKey.size(), nextPlanReg, arithmeticOps};
        }

        void restore(const Checkpoint& saved)
        {
            loads.resize(saved.loadCount);
            if (ops.size() != saved.opCount)
            {
                ops.resize(saved.opCount);
                splatRegs.clear();
                for (const PlanInstr& op : ops)
                    if (op.kind == PlanInstr::Kind::LoadSplat)
                        splatRegs.emplace(op.imm, op.dst);
            }
            tupleRegs.truncate(saved.tupleCount);
            firstTupleBySortedKey.truncate(saved.sortedTupleCount);
            nextPlanReg   = saved.nextPlanReg;
            arithmeticOps = saved.arithmeticOps;
        }
    };

    TupleKey sortedKeyOf(const TupleKey& key)
    {
        TupleKey sorted = key;
        std::ranges::sort(sorted.ids);
        return sorted;
    }

    // pshufd control: destination lane i takes source lane control[2i+1:2i].
    bool shuffleControlFor(const TupleKey& target, const TupleKey& source, uint8_t& outControl, LaneShape shape)
    {
        uint8_t control = 0;
        for (uint32_t lane = 0; lane < shape.count(); ++lane)
        {
            uint32_t sourceLane = K_INVALID_ID;
            for (uint32_t j = 0; j < shape.count(); ++j)
            {
                if (source.ids[j] == target.ids[lane])
                {
                    sourceLane = j;
                    break;
                }
            }
            if (sourceLane == K_INVALID_ID)
                return false;
            for (uint32_t word = 0; word < shape.bytes / 4; ++word)
                control |= static_cast<uint8_t>((sourceLane * (shape.bytes / 4) + word) << (2 * (lane * (shape.bytes / 4) + word)));
        }
        outControl = control;
        return true;
    }

    struct TreeBudgetStop
    {
        std::string_view budget;
        uint64_t         work  = 0;
        uint64_t         limit = 0;
    };

    class TreeBuilder
    {
    public:
        TreeBuilder(BlockScan& scan, VectorPlan& plan, const MicroPassContext& context, bool nonDestructive, bool canLoadMask, TreeBudgetStop* budgetStop) :
            scan_(&scan),
            plan_(&plan),
            nonDestructive_(nonDestructive),
            canLoadMask_(canLoadMask),
            maxTreeDepth_(std::min(MicroOptimizationLimits::configured(context.optimizer().vectorization.maxTreeDepth, K_MAX_TREE_DEPTH), K_MAX_TREE_DEPTH)),
            maxPlanInstructions_(MicroOptimizationLimits::configured(context.optimizer().vectorization.maxPlanInstructions, K_MAX_PLAN_INSTRS)),
            stats_(context.optimizerStats),
            budgetStop_(budgetStop)
        {
        }

        uint32_t buildSeed(const TupleKey& tuple)
        {
            planExhausted_ = false;
            // Every retained seed emits one store after its operands are placed.
            if (!reserveInstruction())
                return K_INVALID_ID;

            const VectorPlan::Checkpoint saved = plan_->checkpoint();
            ++plan_->storeCount;
            const uint32_t reg = build(tuple, 0);
            if (reg == K_INVALID_ID)
            {
                --plan_->storeCount;
                // A budget stop must not occupy the space a later seed could use.
                // Ordinary shape failures can still leave reusable partial trees.
                if (planExhausted_)
                    plan_->restore(saved);
            }
            return reg;
        }

    private:
        // Returns the plan register holding the vector whose lane i is
        // tuple.ids[i], or K_INVALID_ID when the tuple cannot be vectorized.
        uint32_t build(const TupleKey& tuple, uint32_t depth)
        {
            const uint64_t  tupleHash = tuple.hash();
            const uint32_t* memoReg   = plan_->tupleRegs.find(tuple, tupleHash);
            // Reusing the exact tuple needs no recursive work and adds no plan instructions.
            const bool depthStopped = depth > maxTreeDepth_ && !memoReg;
            if (stats_)
            {
                if (stats_->activePass)
                    ++stats_->activePass->treeCalls;
                stats_->observeBudget("slp-tree-depth", depth, maxTreeDepth_, depthStopped);
            }
            if (depthStopped)
            {
                if (budgetStop_)
                    *budgetStop_ = {.budget = "tree depth", .work = depth, .limit = maxTreeDepth_};
                return K_INVALID_ID;
            }
            if (memoReg)
            {
                if (stats_ && stats_->activePass)
                    ++stats_->activePass->treeMemoHits;
                return *memoReg;
            }

            // Shared scalar branches remain necessary outside the packed tree.
            // Reuse their two results instead of duplicating those computations.
            if (depth && scan_->shape.bytes == 8 && tuple.ids[0] != tuple.ids[1] &&
                scan_->valueUseCounts[tuple.ids[0]] > 1 && scan_->valueUseCounts[tuple.ids[1]] > 1)
            {
                const auto* left  = scan_->availableScalars.find(tuple.ids[0]);
                const auto* right = scan_->availableScalars.find(tuple.ids[1]);
                if (left && right)
                {
                    const uint32_t point  = std::max(left->position, right->position) + 1;
                    bool           stable = true;
                    for (const auto& [reg, position] : scan_->scalarDefinitions)
                    {
                        if ((reg == left->reg && position > left->position && position < point) ||
                            (reg == right->reg && position > right->position && position < point))
                            stable = false;
                    }
                    if (stable)
                    {
                        const uint32_t dstReg = allocReg();
                        if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::GatherPair, .dst = dstReg, .scalarReg = left->reg, .scalarReg2 = right->reg, .scalarDefinition = left->definition, .scalarPosition = left->position, .scalarDefinition2 = right->definition, .scalarPosition2 = right->position}))
                            return K_INVALID_ID;
                        const TupleKey sorted = sortedKeyOf(tuple);
                        remember(tuple, tupleHash, sorted, sorted.hash(), dstReg);
                        return dstReg;
                    }
                }
            }

            const auto* available = scan_->availableScalars.find(tuple.ids[0]);
            if (available && std::ranges::all_of(std::span(tuple.ids.data(), scan_->shape.count()), [&](uint32_t id) { return id == tuple.ids[0]; }))
            {
                const uint32_t dstReg = allocReg();
                if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::Broadcast, .dst = dstReg, .scalarReg = available->reg, .scalarDefinition = available->definition, .scalarPosition = available->position}))
                    return K_INVALID_ID;
                const TupleKey sorted = sortedKeyOf(tuple);
                remember(tuple, tupleHash, sorted, sorted.hash(), dstReg);
                return dstReg;
            }

            // A permutation of an already-built tuple is one shuffle.
            const TupleKey sorted     = sortedKeyOf(tuple);
            const uint64_t sortedHash = sorted.hash();
            if (const TupleKey* firstTuple = plan_->firstTupleBySortedKey.find(sorted, sortedHash))
            {
                uint8_t control = 0;
                if (shuffleControlFor(tuple, *firstTuple, control, scan_->shape))
                {
                    const uint32_t srcReg = plan_->tupleRegs.at(*firstTuple);
                    const uint32_t dstReg = allocReg();
                    if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::Shuffle, .dst = dstReg, .src = srcReg, .imm = control}))
                        return K_INVALID_ID;
                    // This sorted class already has its first tuple.
                    plan_->tupleRegs.emplaceAbsent(tuple, tupleHash, dstReg);
                    return dstReg;
                }
            }

            const SlpValue& n0       = scan_->values.get(tuple.ids[0]);
            const auto      allEqual = [&](auto member) {
                for (uint32_t lane = 1; lane < scan_->shape.count(); ++lane)
                    if (scan_->values.get(tuple.ids[lane]).*member != n0.*member)
                        return false;
                return true;
            };
            if (!allEqual(&SlpValue::kind))
                return K_INVALID_ID;

            switch (n0.kind)
            {
                case SlpValueKind::Load:
                    if (n0.loadEpoch == 0 && std::ranges::all_of(std::span(tuple.ids.data(), scan_->shape.count()), [&](uint32_t id) { return id == tuple.ids[0]; }))
                    {
                        const uint32_t dstReg = allocReg();
                        if (!append(plan_->loads, PlanInstr{.kind = PlanInstr::Kind::LoadBroadcast, .dst = dstReg, .rootKey = n0.loadRootKey, .baseOffset = n0.loadOffset}))
                            return K_INVALID_ID;
                        remember(tuple, tupleHash, sorted, sortedHash, dstReg);
                        return dstReg;
                    }
                    return buildLoad(tuple, tupleHash, sorted, sortedHash);

                case SlpValueKind::Unary:
                {
                    if (!allEqual(&SlpValue::op))
                        return K_INVALID_ID;
                    TupleKey input;
                    for (uint32_t lane = 0; lane < scan_->shape.count(); ++lane)
                        input.ids[lane] = scan_->values.get(tuple.ids[lane]).lhs;
                    const uint32_t inputReg = build(input, depth + 1);
                    if (inputReg == K_INVALID_ID)
                        return K_INVALID_ID;

                    MicroOp vecOp = scan_->shape.bytes == 4 ? MicroOp::VecSqrtF32 : MicroOp::VecSqrtF64;
                    switch (n0.op)
                    {
                        case LaneOp::FloatSqrt:
                            break;
                        case LaneOp::FloatTruncToS32:
                            vecOp = MicroOp::VecTruncF32ToS32;
                            break;
                        default:
                            return K_INVALID_ID;
                    }
                    const uint32_t dstReg = allocReg();
                    if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::VecUnary, .dst = dstReg, .src = inputReg, .op = vecOp}))
                        return K_INVALID_ID;
                    plan_->arithmeticOps++;
                    remember(tuple, tupleHash, sorted, sortedHash, dstReg);
                    return dstReg;
                }

                case SlpValueKind::BinaryRegReg:
                {
                    if (!allEqual(&SlpValue::op))
                        return K_INVALID_ID;

                    TupleKey lhs;
                    for (uint32_t lane = 0; lane < scan_->shape.count(); ++lane)
                        lhs.ids[lane] = scan_->values.get(tuple.ids[lane]).lhs;
                    TupleKey rhs;
                    for (uint32_t lane = 0; lane < scan_->shape.count(); ++lane)
                        rhs.ids[lane] = scan_->values.get(tuple.ids[lane]).rhs;

                    const uint32_t lhsReg = build(lhs, depth + 1);
                    if (lhsReg == K_INVALID_ID)
                        return K_INVALID_ID;
                    const uint32_t rhsReg = build(rhs, depth + 1);
                    if (rhsReg == K_INVALID_ID)
                        return K_INVALID_ID;

                    auto vecOp = MicroOp::VecXor;
                    switch (n0.op)
                    {
                        case LaneOp::Add:
                            vecOp = MicroOp::VecAdd32;
                            break;
                        case LaneOp::Sub:
                            vecOp = MicroOp::VecSub32;
                            break;
                        case LaneOp::And:
                            vecOp = MicroOp::VecAnd;
                            break;
                        case LaneOp::Or:
                            vecOp = MicroOp::VecOr;
                            break;
                        case LaneOp::Xor:
                            vecOp = MicroOp::VecXor;
                            break;
                        case LaneOp::FloatAdd:
                            vecOp = scan_->shape.bytes == 4 ? MicroOp::VecAddF32 : MicroOp::VecAddF64;
                            break;
                        case LaneOp::FloatSub:
                            vecOp = scan_->shape.bytes == 4 ? MicroOp::VecSubF32 : MicroOp::VecSubF64;
                            break;
                        case LaneOp::FloatMul:
                            vecOp = scan_->shape.bytes == 4 ? MicroOp::VecMulF32 : MicroOp::VecMulF64;
                            break;
                        case LaneOp::FloatDiv:
                            vecOp = scan_->shape.bytes == 4 ? MicroOp::VecDivF32 : MicroOp::VecDivF64;
                            break;
                        case LaneOp::FloatMin:
                            vecOp = scan_->shape.bytes == 4 ? MicroOp::VecMinF32 : MicroOp::VecMinF64;
                            break;
                        case LaneOp::FloatMax:
                            vecOp = scan_->shape.bytes == 4 ? MicroOp::VecMaxF32 : MicroOp::VecMaxF64;
                            break;
                        default:
                            return K_INVALID_ID;
                    }

                    const uint32_t dstReg = allocReg();
                    if (nonDestructive_)
                    {
                        if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::BinaryRegRegReg, .dst = dstReg, .src = lhsReg, .src2 = rhsReg, .op = vecOp}))
                            return K_INVALID_ID;
                    }
                    else
                    {
                        if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::Copy, .dst = dstReg, .src = lhsReg}))
                            return K_INVALID_ID;
                        if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::BinaryRegReg, .dst = dstReg, .src = rhsReg, .op = vecOp}))
                            return K_INVALID_ID;
                    }
                    plan_->arithmeticOps++;
                    remember(tuple, tupleHash, sorted, sortedHash, dstReg);
                    return dstReg;
                }

                case SlpValueKind::BinaryRegImm:
                {
                    if (!allEqual(&SlpValue::op))
                        return K_INVALID_ID;
                    if (!allEqual(&SlpValue::imm))
                        return K_INVALID_ID;

                    TupleKey lhs;
                    for (uint32_t lane = 0; lane < scan_->shape.count(); ++lane)
                        lhs.ids[lane] = scan_->values.get(tuple.ids[lane]).lhs;
                    const uint32_t lhsReg = build(lhs, depth + 1);
                    if (lhsReg == K_INVALID_ID)
                        return K_INVALID_ID;

                    switch (n0.op)
                    {
                        case LaneOp::Add:
                        case LaneOp::Sub:
                        case LaneOp::And:
                        case LaneOp::Or:
                        case LaneOp::Xor:
                        {
                            MicroOp vecOp = MicroOp::VecXor;
                            switch (n0.op)
                            {
                                case LaneOp::Add: vecOp = MicroOp::VecAdd32; break;
                                case LaneOp::Sub: vecOp = MicroOp::VecSub32; break;
                                case LaneOp::And: vecOp = MicroOp::VecAnd; break;
                                case LaneOp::Or: vecOp = MicroOp::VecOr; break;
                                case LaneOp::Xor: vecOp = MicroOp::VecXor; break;
                                default: return K_INVALID_ID;
                            }

                            const uint64_t  splatValue = n0.imm;
                            const uint32_t* knownSplat = plan_->splatRegs.find(splatValue);
                            uint32_t        splatReg   = K_INVALID_ID;
                            if (knownSplat)
                            {
                                splatReg = *knownSplat;
                            }
                            else
                            {
                                splatReg = allocReg();
                                if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::LoadSplat, .dst = splatReg, .imm = splatValue}))
                                    return K_INVALID_ID;
                                plan_->splatRegs.emplace(splatValue, splatReg);
                            }

                            const uint32_t dstReg = allocReg();
                            if (nonDestructive_)
                            {
                                if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::BinaryRegRegReg, .dst = dstReg, .src = lhsReg, .src2 = splatReg, .op = vecOp}))
                                    return K_INVALID_ID;
                            }
                            else
                            {
                                if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::Copy, .dst = dstReg, .src = lhsReg}))
                                    return K_INVALID_ID;
                                if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::BinaryRegReg, .dst = dstReg, .src = splatReg, .op = vecOp}))
                                    return K_INVALID_ID;
                            }
                            plan_->arithmeticOps++;
                            remember(tuple, tupleHash, sorted, sortedHash, dstReg);
                            return dstReg;
                        }

                        case LaneOp::FloatRound:
                        {
                            const uint32_t dstReg = allocReg();
                            if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::BinaryRegRegImm, .dst = dstReg, .src = lhsReg, .op = MicroOp::VecRoundF32, .imm = n0.imm}))
                                return K_INVALID_ID;
                            plan_->arithmeticOps++;
                            remember(tuple, tupleHash, sorted, sortedHash, dstReg);
                            return dstReg;
                        }

                        case LaneOp::ShiftLeft:
                        case LaneOp::ShiftRight:
                        {
                            const MicroOp  shiftOp = n0.op == LaneOp::ShiftLeft ? MicroOp::VecShiftLeft32 : MicroOp::VecShiftRight32;
                            const uint32_t dstReg  = allocReg();
                            if (!emitShift(dstReg, lhsReg, shiftOp, n0.imm))
                                return K_INVALID_ID;
                            plan_->arithmeticOps++;
                            remember(tuple, tupleHash, sorted, sortedHash, dstReg);
                            return dstReg;
                        }

                        case LaneOp::RotateLeft:
                        {
                            if (canLoadMask_ && n0.imm > 0 && n0.imm < 32 && n0.imm % 8 == 0)
                            {
                                const uint32_t dstReg = allocReg();
                                if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::RotateBytes, .dst = dstReg, .src = lhsReg, .imm = n0.imm}))
                                    return K_INVALID_ID;
                                plan_->arithmeticOps++;
                                remember(tuple, tupleHash, sorted, sortedHash, dstReg);
                                return dstReg;
                            }
                            if (n0.imm == 16)
                            {
                                // Swap the 16-bit halves of each 32-bit lane.
                                // Each shuffle preserves the half it does not touch.
                                const uint32_t lowReg  = allocReg();
                                const uint32_t highReg = allocReg();
                                if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::BinaryRegRegImm, .dst = lowReg, .src = lhsReg, .op = MicroOp::VecShuffleLow16, .imm = 0xB1}))
                                    return K_INVALID_ID;
                                if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::BinaryRegRegImm, .dst = highReg, .src = lowReg, .op = MicroOp::VecShuffleHigh16, .imm = 0xB1}))
                                    return K_INVALID_ID;
                                plan_->arithmeticOps += 2;
                                remember(tuple, tupleHash, sorted, sortedHash, highReg);
                                return highReg;
                            }
                            // rol k == (x << k) | (x >> (32 - k)). Both halves
                            // read the same source, which is exactly the shape
                            // a destructive shift cannot express without a
                            // copy - and the copy the register allocator was
                            // giving a stack home rather than a register.
                            const uint32_t leftReg  = allocReg();
                            const uint32_t rightReg = allocReg();
                            if (!emitShift(leftReg, lhsReg, MicroOp::VecShiftLeft32, n0.imm))
                                return K_INVALID_ID;
                            if (!emitShift(rightReg, lhsReg, MicroOp::VecShiftRight32, 32 - n0.imm))
                                return K_INVALID_ID;
                            if (nonDestructive_)
                            {
                                const uint32_t orReg = allocReg();
                                if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::BinaryRegRegReg, .dst = orReg, .src = leftReg, .src2 = rightReg, .op = MicroOp::VecOr}))
                                    return K_INVALID_ID;
                                plan_->arithmeticOps += 3;
                                remember(tuple, tupleHash, sorted, sortedHash, orReg);
                                return orReg;
                            }
                            if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::BinaryRegReg, .dst = leftReg, .src = rightReg, .op = MicroOp::VecOr}))
                                return K_INVALID_ID;
                            plan_->arithmeticOps += 3;
                            remember(tuple, tupleHash, sorted, sortedHash, leftReg);
                            return leftReg;
                        }

                        default:
                            return K_INVALID_ID;
                    }
                }

                case SlpValueKind::Const:
                {
                    if (!allEqual(&SlpValue::imm))
                        return K_INVALID_ID;

                    const uint64_t  splatValue = n0.imm;
                    const uint32_t* knownSplat = plan_->splatRegs.find(splatValue);
                    uint32_t        splatReg   = K_INVALID_ID;
                    if (knownSplat)
                    {
                        splatReg = *knownSplat;
                    }
                    else
                    {
                        splatReg = allocReg();
                        if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::LoadSplat, .dst = splatReg, .imm = splatValue}))
                            return K_INVALID_ID;
                        plan_->splatRegs.emplace(splatValue, splatReg);
                    }
                    remember(tuple, tupleHash, sorted, sortedHash, splatReg);
                    return splatReg;
                }
                case SlpValueKind::Opaque:
                {
                    if (scan_->shape.bytes == 8 && tuple.ids[0] != tuple.ids[1])
                    {
                        const auto* first  = scan_->entryRegByValue.find(tuple.ids[0]);
                        const auto* second = scan_->entryRegByValue.find(tuple.ids[1]);
                        if (!first || !second)
                            return K_INVALID_ID;
                        MicroReg left;
                        MicroReg right;
                        left.packed  = *first;
                        right.packed = *second;
                        if (!left.isVirtualFloat() || !right.isVirtualFloat())
                            return K_INVALID_ID;
                        const uint32_t dstReg = allocReg();
                        if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::GatherPair, .dst = dstReg, .scalarReg = left, .scalarReg2 = right}))
                            return K_INVALID_ID;
                        remember(tuple, tupleHash, sorted, sortedHash, dstReg);
                        return dstReg;
                    }
                    // A scalar live at block entry can feed every packed lane.
                    // Its register must still hold that value at the insertion
                    // point; vectorizeBlock checks that before applying the plan.
                    for (uint32_t lane = 1; lane < scan_->shape.count(); ++lane)
                        if (tuple.ids[lane] != tuple.ids[0])
                            return K_INVALID_ID;
                    if (const uint32_t* packedReg = scan_->entryRegByValue.find(tuple.ids[0]))
                    {
                        const uint32_t dstReg = allocReg();
                        MicroReg       scalar;
                        scalar.packed = *packedReg;
                        if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::Broadcast, .dst = dstReg, .scalarReg = scalar}))
                            return K_INVALID_ID;
                        remember(tuple, tupleHash, sorted, sortedHash, dstReg);
                        return dstReg;
                    }
                    return K_INVALID_ID;
                }
            }

            return K_INVALID_ID;
        }

        uint32_t allocReg() const { return plan_->nextPlanReg++; }

        bool reserveInstruction()
        {
            const size_t work    = plan_->totalInstrs() + 1;
            const bool   stopped = work > maxPlanInstructions_;
            if (stats_)
                stats_->observeBudget("slp-plan-instructions", work, maxPlanInstructions_, stopped);
            if (stopped)
            {
                planExhausted_ = true;
                if (budgetStop_)
                    *budgetStop_ = {.budget = "plan instructions", .work = work, .limit = maxPlanInstructions_};
            }
            return !stopped;
        }

        bool append(std::vector<PlanInstr>& instructions, const PlanInstr& instruction)
        {
            if (!reserveInstruction())
                return false;
            instructions.push_back(instruction);
            return true;
        }

        // A shift by an immediate, in whichever form the target offers.
        bool emitShift(uint32_t dstReg, uint32_t srcReg, MicroOp shiftOp, uint64_t imm)
        {
            if (nonDestructive_)
                return append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::BinaryRegRegImm, .dst = dstReg, .src = srcReg, .op = shiftOp, .imm = imm});
            return append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::Copy, .dst = dstReg, .src = srcReg}) &&
                   append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::BinaryRegImm, .dst = dstReg, .op = shiftOp, .imm = imm});
        }

        void remember(const TupleKey& tuple, const uint64_t tupleHash, const TupleKey& sorted, const uint64_t sortedHash, uint32_t reg) const
        {
            plan_->tupleRegs.emplaceAbsent(tuple, tupleHash, reg);
            plan_->firstTupleBySortedKey.try_emplace(sorted, sortedHash, tuple);
        }

        uint32_t buildLoad(const TupleKey& tuple, const uint64_t tupleHash, const TupleKey& sortedTuple, const uint64_t sortedTupleHash)
        {
            // Lane loads of block-entry memory covering one contiguous chunk,
            // in any lane order.
            const SlpValue&                        first = scan_->values.get(tuple.ids[0]);
            std::array<uint64_t, K_MAX_LANE_COUNT> offsets{};
            for (uint32_t lane = 0; lane < scan_->shape.count(); ++lane)
            {
                const SlpValue& value = scan_->values.get(tuple.ids[lane]);
                if (value.loadEpoch != 0 || value.loadRootKey != first.loadRootKey)
                    return K_INVALID_ID;
                offsets[lane] = value.loadOffset;
            }
            auto sorted = offsets;
            std::sort(sorted.begin(), sorted.begin() + scan_->shape.count());
            for (uint32_t lane = 1; lane < scan_->shape.count(); ++lane)
            {
                if (sorted[lane] != sorted[0] + static_cast<uint64_t>(lane) * scan_->shape.bytes)
                    return K_INVALID_ID;
            }

            // Build (or reuse) the straight in-memory-order tuple first, so
            // every permutation of the same chunk shares one packed load.
            // The scan already interned these canonical loads. Their distinct
            // contiguous offsets give each existing ID its exact memory lane.
            TupleKey straight;
            for (uint32_t lane = 0; lane < scan_->shape.count(); ++lane)
            {
                const auto memoryLane    = static_cast<uint32_t>((offsets[lane] - sorted[0]) / scan_->shape.bytes);
                straight.ids[memoryLane] = tuple.ids[lane];
            }

            uint32_t       straightReg  = K_INVALID_ID;
            const uint64_t straightHash = straight.hash();
            if (const uint32_t* straightRegFound = plan_->tupleRegs.find(straight, straightHash))
            {
                straightReg = *straightRegFound;
            }
            else
            {
                straightReg = allocReg();
                if (!append(plan_->loads, PlanInstr{.kind = PlanInstr::Kind::LoadVec, .dst = straightReg, .rootKey = first.loadRootKey, .baseOffset = sorted[0]}))
                    return K_INVALID_ID;
                const TupleKey straightSorted = sortedKeyOf(straight);
                remember(straight, straightHash, straightSorted, straightSorted.hash(), straightReg);
            }

            if (straight == tuple)
                return straightReg;

            uint8_t control = 0;
            if (!shuffleControlFor(tuple, straight, control, scan_->shape))
                return K_INVALID_ID;

            const uint32_t dstReg = allocReg();
            if (!append(plan_->ops, PlanInstr{.kind = PlanInstr::Kind::Shuffle, .dst = dstReg, .src = straightReg, .imm = control}))
                return K_INVALID_ID;
            remember(tuple, tupleHash, sortedTuple, sortedTupleHash, dstReg);
            return dstReg;
        }

        BlockScan*                   scan_           = nullptr;
        VectorPlan*                  plan_           = nullptr;
        bool                         nonDestructive_ = false;
        bool                         canLoadMask_    = false;
        uint32_t                     maxTreeDepth_;
        uint32_t                     maxPlanInstructions_;
        MicroOptimizerFunctionStats* stats_;
        TreeBudgetStop*              budgetStop_    = nullptr;
        bool                         planExhausted_ = false;
    };

    // ------------------------------------------------------------------
    // Deletion-safety: is this SSA value dead once the deleted stores are
    // gone? Phis, side effects, surviving stores, and instructions whose CPU
    // flags may be observed all pin the value alive.

    class DeletionOracle
    {
    public:
        DeletionOracle(SlpFunctionContext& fn, const FlatKeySet& deletedStoreRefs, const FlatKeySet& scalarDefinitions) :
            fn_(&fn),
            deletedStoreRefs_(&deletedStoreRefs),
            scalarDefinitions_(&scalarDefinitions)
        {
        }

        bool isValueDead(uint32_t valueId)
        {
            if (const State* known = states_.find(valueId))
                return *known != State::Live;

            // Optimistic for cycles until a use pins the value live. Do not keep
            // a table reference across recursive queries: a flat-table growth can
            // move its entries.
            states_.emplace(valueId, State::InProgress);
            const auto setState = [&](const State state) {
                *states_.find(valueId) = state;
            };

            const MicroSsaState::ValueInfo* info = fn_->ssa->valueInfo(valueId);
            if (!info)
            {
                setState(State::Live);
                return false;
            }

            for (const MicroSsaState::UseSite& use : info->uses)
            {
                if (use.isPhi())
                {
                    // A phi input is only a real use if the phi's result is.
                    // Loop headers carry phis for every re-defined register,
                    // including scratch values nothing reads on the next
                    // iteration; the recursion is optimistic on phi cycles,
                    // which is exact when no external use pins them.
                    const MicroSsaState::PhiInfo* phi = fn_->ssa->phiInfo(use.phiIndex);
                    if (!phi || phi->resultValueId == MicroSsaState::K_INVALID_VALUE || !isValueDead(phi->resultValueId))
                    {
                        setState(State::Live);
                        return false;
                    }
                    continue;
                }

                if (deletedStoreRefs_->contains(use.instRef.get()))
                    continue;

                if (!isInstructionDead(use.instRef))
                {
                    setState(State::Live);
                    return false;
                }
            }

            setState(State::Dead);
            return true;
        }

        bool isInstructionDead(MicroInstrRef instRef)
        {
            if (scalarDefinitions_->contains(instRef.get()))
                return false;
            const MicroInstr* inst = fn_->storage->ptr(instRef);
            if (!inst)
                return false;

            const MicroInstrDef& info = MicroInstr::info(inst->op);
            if (inst->op == MicroInstrOpcode::Label ||
                info.flags.has(MicroInstrFlagsE::WritesMemory) ||
                info.flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                info.flags.has(MicroInstrFlagsE::JumpInstruction) ||
                info.flags.has(MicroInstrFlagsE::IsCallInstruction))
            {
                return false;
            }

            if (info.flags.has(MicroInstrFlagsE::DefinesCpuFlags) &&
                MicroPassHelpers::instructionActuallyDefinesCpuFlags(*inst, inst->ops(*fn_->operands)) &&
                !MicroPassHelpers::areCpuFlagsRedefinedBeforeBoundary(*fn_->storage, *fn_->operands, instRef))
            {
                return false;
            }

            const MicroInstrUseDef useDef = inst->collectUseDef(*fn_->operands, fn_->encoder);
            if (useDef.defs.empty())
                return false;

            for (const MicroReg defReg : useDef.defs)
            {
                uint32_t defValueId = MicroSsaState::K_INVALID_VALUE;
                if (!fn_->ssa->defValue(defReg, instRef, defValueId))
                    return false;
                if (!isValueDead(defValueId))
                    return false;
            }

            return true;
        }

    private:
        enum class State : uint8_t
        {
            InProgress,
            Dead,
            Live,
        };

        SlpFunctionContext* fn_                = nullptr;
        const FlatKeySet*   deletedStoreRefs_  = nullptr;
        const FlatKeySet*   scalarDefinitions_ = nullptr;
        FlatKeyMap<State>   states_;
    };

    // ------------------------------------------------------------------
    // Block scan

    void scanInstruction(SlpFunctionContext& fn, BlockScan& scan, const BlockInstr& blockInstr)
    {
        scan.currentInstruction       = blockInstr.instRef;
        scan.currentPosition          = blockInstr.pos;
        MicroInstr&              inst = *blockInstr.inst;
        const MicroInstrOperand* ops  = inst.ops(*fn.operands);

        MicroInstrOperand      normalized[5];
        const MicroInstrOpcode opcode  = normalizeIndexedAccess(normalized, inst, ops);
        const bool             indexed = opcode != inst.op;
        if (indexed)
            ops = normalized;
        const auto resolveAddress = [&](const MicroReg base, uint64_t& offset, uint32_t& root) {
            return indexed ? resolveIndexedRoot(fn, offset, root, inst) : resolveRoot(fn, base, offset, root);
        };

        switch (opcode)
        {
            case MicroInstrOpcode::Nop:
            case MicroInstrOpcode::Breakpoint:
            case MicroInstrOpcode::Prefetch:
            case MicroInstrOpcode::SanityInvalidate:
            case MicroInstrOpcode::CmpRegReg:
            case MicroInstrOpcode::CmpRegImm:
                return;

            case MicroInstrOpcode::LoadRegReg:
            case MicroInstrOpcode::LoadZeroExtRegReg:
                if (isLaneTransparentCopy(inst, ops, scan.shape))
                {
                    setValue(scan, ops[0].reg, currentValue(scan, ops[1].reg));
                    return;
                }
                setOpaque(scan, ops[0].reg);
                return;

            case MicroInstrOpcode::LoadRegImm:
            {
                // Narrow writes preserve part of the preceding register value.
                // A 32-bit integer write zero-extends on the target, including
                // when its bits subsequently feed a 64-bit floating lane.
                if (ops[1].opBits != MicroOpBits::B32 && ops[1].opBits != MicroOpBits::B64)
                {
                    setOpaque(scan, ops[0].reg);
                    return;
                }
                SlpValue v;
                v.kind = SlpValueKind::Const;
                v.imm  = ops[2].valueU64 & getBitsMask(scan.shape.bits()) & getBitsMask(ops[1].opBits);
                setValue(scan, ops[0].reg, scan.values.intern(v));
                return;
            }

            case MicroInstrOpcode::LoadRegMem:
            case MicroInstrOpcode::LoadZeroExtRegMem:
            case MicroInstrOpcode::LoadSignedExtRegMem:
            case MicroInstrOpcode::LoadVecRegMem:
            {
                const bool        isPlainLoad = opcode == MicroInstrOpcode::LoadRegMem;
                const bool        isZeroExt   = opcode == MicroInstrOpcode::LoadZeroExtRegMem;
                const MicroReg    baseReg     = ops[1].reg;
                const uint64_t    offsetIndex = isPlainLoad || opcode == MicroInstrOpcode::LoadVecRegMem ? 3 : 4;
                const MicroOpBits sizeBits    = isPlainLoad || opcode == MicroInstrOpcode::LoadVecRegMem ? ops[2].opBits : ops[3].opBits;

                if (baseReg.isInstructionPointer())
                {
                    scan.hasUnresolvedMemRead = true;
                    setOpaque(scan, ops[0].reg);
                    return;
                }

                uint64_t offset  = ops[offsetIndex].valueU64;
                uint32_t rootKey = K_INVALID_ID;
                if (!resolveAddress(baseReg, offset, rootKey))
                {
                    scan.hasUnresolvedMemRead = true;
                    setOpaque(scan, ops[0].reg);
                    return;
                }

                const uint32_t size = std::max<uint32_t>(getNumBytes(sizeBits), 1);
                scan.loads.push_back(LoadRecord{.instRef = blockInstr.instRef, .pos = blockInstr.pos, .rootKey = rootKey, .offset = offset, .size = size, .dstReg = ops[0].reg});

                // Only aligned lane-sized reads become lane values. In 32-bit
                // mode, a 64<-32 zero-extending load preserves the lane too.
                const bool laneRead = (isPlainLoad && sizeBits == scan.shape.bits()) ||
                                      (scan.shape.bytes == 4 && isZeroExt && sizeBits == scan.shape.bits() && ops[2].opBits == MicroOpBits::B64);
                if (!laneRead || (offset % scan.shape.bytes) != 0)
                {
                    setOpaque(scan, ops[0].reg);
                    return;
                }

                MemLocation& loc = scan.locations[BlockScan::locationKey(rootKey, offset)];
                if (loc.valueId != K_INVALID_ID)
                {
                    setValue(scan, ops[0].reg, loc.valueId);
                    return;
                }

                SlpValue v;
                v.kind            = SlpValueKind::Load;
                v.loadRootKey     = rootKey;
                v.loadOffset      = offset;
                v.loadEpoch       = loc.epoch;
                const uint32_t id = scan.values.intern(v);
                loc.valueId       = id;
                setValue(scan, ops[0].reg, id);
                return;
            }

            case MicroInstrOpcode::LoadMemReg:
            case MicroInstrOpcode::LoadMemImm:
            case MicroInstrOpcode::StoreVecMemReg:
            {
                const bool        isRegStore  = opcode == MicroInstrOpcode::LoadMemReg || opcode == MicroInstrOpcode::StoreVecMemReg;
                const MicroReg    baseReg     = ops[0].reg;
                const uint64_t    offsetIndex = opcode == MicroInstrOpcode::LoadMemImm ? 2 : 3;
                const MicroOpBits sizeBits    = opcode == MicroInstrOpcode::LoadMemImm ? ops[1].opBits : ops[2].opBits;

                if (baseReg.isInstructionPointer())
                {
                    scan.hasUnresolvedMemWrite = true;
                    return;
                }

                uint64_t offset  = ops[offsetIndex].valueU64;
                uint32_t rootKey = K_INVALID_ID;
                if (!resolveAddress(baseReg, offset, rootKey))
                {
                    scan.hasUnresolvedMemWrite = true;
                    return;
                }

                const uint32_t size      = std::max<uint32_t>(getNumBytes(sizeBits), 1);
                const bool     plainLane = opcode != MicroInstrOpcode::StoreVecMemReg && sizeBits == scan.shape.bits() && (offset % scan.shape.bytes) == 0;
                scan.stores.push_back(StoreRecord{.instRef = blockInstr.instRef, .pos = blockInstr.pos, .rootKey = rootKey, .offset = offset, .size = size, .plainLane = plainLane});

                if (!plainLane)
                {
                    killLocationRange(scan, rootKey, offset, size, blockInstr.instRef);
                    return;
                }

                uint32_t valueId = K_INVALID_ID;
                if (isRegStore)
                {
                    valueId = currentValue(scan, ops[1].reg);
                }
                else
                {
                    SlpValue v;
                    v.kind  = SlpValueKind::Const;
                    v.imm   = ops[3].valueU64 & getBitsMask(scan.shape.bits());
                    valueId = scan.values.intern(v);
                }

                MemLocation& loc    = scan.locations[BlockScan::locationKey(rootKey, offset)];
                loc.valueId         = valueId;
                loc.lastIsLaneStore = true;
                loc.lastStoreRef    = blockInstr.instRef;
                return;
            }

            case MicroInstrOpcode::CmpMemReg:
            case MicroInstrOpcode::CmpMemImm:
            {
                const MicroReg    baseReg  = ops[0].reg;
                const bool        isReg    = opcode == MicroInstrOpcode::CmpMemReg;
                const MicroOpBits sizeBits = isReg ? ops[2].opBits : ops[1].opBits;

                uint64_t offset  = isReg ? ops[3].valueU64 : ops[2].valueU64;
                uint32_t rootKey = K_INVALID_ID;
                if (baseReg.isInstructionPointer() || !resolveAddress(baseReg, offset, rootKey))
                {
                    scan.hasUnresolvedMemRead = true;
                    return;
                }

                const uint32_t size = std::max<uint32_t>(getNumBytes(sizeBits), 1);
                scan.loads.push_back(LoadRecord{.instRef = blockInstr.instRef, .pos = blockInstr.pos, .rootKey = rootKey, .offset = offset, .size = size, .dstReg = MicroReg::invalid()});
                return;
            }

            case MicroInstrOpcode::OpBinaryRegReg:
            {
                if (ops[3].microOp == MicroOp::FloatSqrt && ops[2].opBits == scan.shape.bits())
                {
                    SlpValue v;
                    v.kind = SlpValueKind::Unary;
                    v.op   = LaneOp::FloatSqrt;
                    v.lhs  = currentValue(scan, ops[1].reg);
                    setValue(scan, ops[0].reg, scan.values.intern(v));
                    return;
                }
                if (scan.shape.bytes == 4 && ops[3].microOp == MicroOp::ConvertFloatToInt && ops[2].opBits == MicroOpBits::B32 &&
                    ops[0].reg.isVirtualInt() && ops[1].reg.isVirtualFloat())
                {
                    SlpValue v;
                    v.kind = SlpValueKind::Unary;
                    v.op   = LaneOp::FloatTruncToS32;
                    v.lhs  = currentValue(scan, ops[1].reg);
                    setValue(scan, ops[0].reg, scan.values.intern(v));
                    return;
                }
                LaneOp laneOp{};
                if (laneOpForBinaryRegReg(ops[3].microOp, ops[2].opBits, laneOp, scan.shape))
                {
                    SlpValue v;
                    v.kind = SlpValueKind::BinaryRegReg;
                    v.op   = laneOp;
                    v.lhs  = currentValue(scan, ops[0].reg);
                    v.rhs  = currentValue(scan, ops[1].reg);
                    setValue(scan, ops[0].reg, scan.values.intern(v));
                    return;
                }
                setDefsOpaque(fn, scan, inst);
                return;
            }

            case MicroInstrOpcode::OpBinaryRegRegReg:
            {
                LaneOp laneOp{};
                if (laneOpForBinaryRegReg(ops[4].microOp, ops[3].opBits, laneOp, scan.shape))
                {
                    SlpValue v;
                    v.kind = SlpValueKind::BinaryRegReg;
                    v.op   = laneOp;
                    v.lhs  = currentValue(scan, ops[1].reg);
                    v.rhs  = currentValue(scan, ops[2].reg);
                    setValue(scan, ops[0].reg, scan.values.intern(v));
                    return;
                }
                setDefsOpaque(fn, scan, inst);
                return;
            }

            case MicroInstrOpcode::OpBinaryRegImm:
            {
                LaneOp   laneOp{};
                uint64_t laneImm = 0;
                if (scan.shape.bytes == 4 && laneOpForBinaryRegImm(ops[2].microOp, ops[1].opBits, ops[3].valueU64, laneOp, laneImm))
                {
                    SlpValue v;
                    v.kind = SlpValueKind::BinaryRegImm;
                    v.op   = laneOp;
                    v.lhs  = currentValue(scan, ops[0].reg);
                    v.imm  = laneImm;
                    setValue(scan, ops[0].reg, scan.values.intern(v));
                    return;
                }
                setDefsOpaque(fn, scan, inst);
                return;
            }

            case MicroInstrOpcode::OpBinaryRegMem:
            case MicroInstrOpcode::OpBinaryRegRegMem:
            {
                // Register op= memory: a read that must be tracked like a
                // load, folded into the destination's lane value when the
                // operation and width allow it.
                const bool     explicitLeft = opcode == MicroInstrOpcode::OpBinaryRegRegMem;
                const uint32_t shift        = explicitLeft ? 1 : 0;
                const MicroReg baseReg      = ops[1 + shift].reg;
                uint64_t       offset       = ops[4 + shift].valueU64;
                uint32_t       rootKey      = K_INVALID_ID;
                if (baseReg.isInstructionPointer() || !resolveAddress(baseReg, offset, rootKey))
                {
                    scan.hasUnresolvedMemRead = true;
                    setOpaque(scan, ops[0].reg);
                    return;
                }

                const uint32_t size = std::max<uint32_t>(getNumBytes(ops[2 + shift].opBits), 1);
                scan.loads.push_back(LoadRecord{.instRef = blockInstr.instRef, .pos = blockInstr.pos, .rootKey = rootKey, .offset = offset, .size = size, .dstReg = ops[0].reg});

                LaneOp laneOp{};
                if (!laneOpForBinaryRegReg(ops[3 + shift].microOp, ops[2 + shift].opBits, laneOp, scan.shape) ||
                    ops[2 + shift].opBits != scan.shape.bits() || (offset % scan.shape.bytes) != 0)
                {
                    setOpaque(scan, ops[0].reg);
                    return;
                }

                MemLocation& loc         = scan.locations[BlockScan::locationKey(rootKey, offset)];
                uint32_t     loadedValue = loc.valueId;
                if (loadedValue == K_INVALID_ID)
                {
                    SlpValue v;
                    v.kind        = SlpValueKind::Load;
                    v.loadRootKey = rootKey;
                    v.loadOffset  = offset;
                    v.loadEpoch   = loc.epoch;
                    loadedValue   = scan.values.intern(v);
                    loc.valueId   = loadedValue;
                }

                SlpValue v;
                v.kind = SlpValueKind::BinaryRegReg;
                v.op   = laneOp;
                v.lhs  = currentValue(scan, ops[explicitLeft ? 1 : 0].reg);
                v.rhs  = loadedValue;
                setValue(scan, ops[0].reg, scan.values.intern(v));
                return;
            }

            case MicroInstrOpcode::OpBinaryMemReg:
            case MicroInstrOpcode::OpBinaryMemImm:
            case MicroInstrOpcode::OpUnaryMem:
            {
                // An atomic exchange orders every access around it, and hands the old value to
                // its register: no packed access may move across it.
                if (MicroPassHelpers::isAtomicOrdering(inst, ops))
                {
                    scan.hasUnresolvedMemRead  = true;
                    scan.hasUnresolvedMemWrite = true;
                    setDefsOpaque(fn, scan, inst);
                    return;
                }

                const MicroReg    baseReg  = ops[0].reg;
                uint64_t          offset   = opcode == MicroInstrOpcode::OpBinaryMemReg ? ops[4].valueU64 : ops[3].valueU64;
                const MicroOpBits sizeBits = opcode == MicroInstrOpcode::OpBinaryMemReg ? ops[2].opBits : ops[1].opBits;

                uint32_t rootKey = K_INVALID_ID;
                if (baseReg.isInstructionPointer() || !resolveAddress(baseReg, offset, rootKey))
                {
                    scan.hasUnresolvedMemRead  = true;
                    scan.hasUnresolvedMemWrite = true;
                    return;
                }

                // Keep the read and resulting lane value together. Unsupported
                // widths and operations still invalidate the overlapping window.
                const uint32_t size = std::max<uint32_t>(getNumBytes(sizeBits), 1);
                scan.loads.push_back(LoadRecord{.instRef = blockInstr.instRef, .pos = blockInstr.pos, .rootKey = rootKey, .offset = offset, .size = size, .dstReg = MicroReg::invalid()});
                LaneOp        laneOp{};
                const bool    regSource       = opcode == MicroInstrOpcode::OpBinaryMemReg;
                const bool    immediateSource = opcode == MicroInstrOpcode::OpBinaryMemImm;
                const MicroOp operation       = regSource ? ops[3].microOp : ops[2].microOp;
                const bool    laneStore       = (regSource || immediateSource) && sizeBits == scan.shape.bits() && offset % scan.shape.bytes == 0 && laneOpForBinaryRegReg(operation, sizeBits, laneOp, scan.shape);
                scan.stores.push_back(StoreRecord{.instRef = blockInstr.instRef, .pos = blockInstr.pos, .rootKey = rootKey, .offset = offset, .size = size, .plainLane = laneStore});
                if (!laneStore)
                {
                    killLocationRange(scan, rootKey, offset, size, blockInstr.instRef);
                    return;
                }
                MemLocation& loc         = scan.locations[BlockScan::locationKey(rootKey, offset)];
                uint32_t     loadedValue = loc.valueId;
                if (loadedValue == K_INVALID_ID)
                {
                    SlpValue load;
                    load.kind        = SlpValueKind::Load;
                    load.loadRootKey = rootKey;
                    load.loadOffset  = offset;
                    load.loadEpoch   = loc.epoch;
                    loadedValue      = scan.values.intern(load);
                }
                uint32_t sourceValue;
                if (regSource)
                    sourceValue = currentValue(scan, ops[1].reg);
                else
                {
                    SlpValue constant;
                    constant.kind = SlpValueKind::Const;
                    constant.imm  = ops[4].valueU64 & getBitsMask(sizeBits);
                    sourceValue   = scan.values.intern(constant);
                }
                SlpValue value;
                value.kind          = SlpValueKind::BinaryRegReg;
                value.op            = laneOp;
                value.lhs           = loadedValue;
                value.rhs           = sourceValue;
                loc.valueId         = scan.values.intern(value);
                loc.lastIsLaneStore = true;
                loc.lastStoreRef    = blockInstr.instRef;
                return;
            }

            case MicroInstrOpcode::Push:
            case MicroInstrOpcode::Pop:
            case MicroInstrOpcode::LoadAmcMemReg:
            case MicroInstrOpcode::LoadAmcMemImm:
                scan.hasUnresolvedMemWrite = true;
                setDefsOpaque(fn, scan, inst);
                return;

            case MicroInstrOpcode::OpUnaryAmcMem:
            case MicroInstrOpcode::OpBinaryAmcMemReg:
            case MicroInstrOpcode::OpBinaryAmcMemImm:
                scan.hasUnresolvedMemRead  = true;
                scan.hasUnresolvedMemWrite = true;
                setDefsOpaque(fn, scan, inst);
                return;

            case MicroInstrOpcode::LoadAmcRegMem:
            case MicroInstrOpcode::LoadSignedExtAmcRegMem:
            case MicroInstrOpcode::LoadZeroExtAmcRegMem:
            case MicroInstrOpcode::OpBinaryRegAmcMem:
            case MicroInstrOpcode::LoadVolatileRegMem:
            case MicroInstrOpcode::TestMemReg:
            case MicroInstrOpcode::TestMemImm:
            case MicroInstrOpcode::CmpAmcImm:
            case MicroInstrOpcode::CmpAmcReg:
            case MicroInstrOpcode::VecUnaryRegMem:
            case MicroInstrOpcode::VecUnaryAmcRegMem:
                scan.hasUnresolvedMemRead = true;
                setDefsOpaque(fn, scan, inst);
                return;

            default:
                // Unknown memory writers cannot be moved across a packed store.
                if (MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::WritesMemory))
                    scan.hasUnresolvedMemWrite = true;
                setDefsOpaque(fn, scan, inst);
        }
    }

    // ------------------------------------------------------------------

    struct SeedGroup
    {
        uint32_t      rootKey = K_INVALID_ID;
        uint64_t      offset  = 0;
        TupleKey      tuple;
        uint32_t      planReg       = K_INVALID_ID;
        uint32_t      storePosition = K_INVALID_ID;
        MicroInstrRef storeReference;
    };

    // Reads a read-only sixteen-byte constant into `dst`. The allocation owns
    // all sixteen bytes and is aligned on them, so a packed operation may
    // also take it as its memory operand once the load is folded.
    void emitVectorConstantLoad(const SlpFunctionContext& fn, const MicroInstrRef beforeRef, const MicroReg dst, const std::array<char, K_MICRO_128_BIT_BYTES>& bytes)
    {
        DataSegmentRef         segmentRef;
        const std::string_view stored = fn.context->taskContext->cstMgr().addPayloadBuffer(std::string_view{bytes.data(), bytes.size()}, &segmentRef,
                                                                                           K_MICRO_128_BIT_BYTES);

        std::array<MicroInstrOperand, 4> loadOps;
        loadOps[0].reg              = dst;
        loadOps[1].reg              = MicroReg::instructionPointer();
        loadOps[2].opBits           = MicroOpBits::B128;
        loadOps[3].valueU64         = 0;
        const MicroInstrRef loadRef = fn.storage->insertDerivedBefore(*fn.operands, beforeRef, MicroInstrOpcode::LoadRegMem, loadOps);

        MicroRelocation relocation;
        relocation.kind             = MicroRelocation::Kind::ConstantAddress;
        relocation.form             = MicroRelocation::Form::Relative32;
        relocation.instructionRef   = loadRef;
        relocation.targetAddress    = reinterpret_cast<uint64_t>(stored.data());
        relocation.constantShard    = segmentRef.shardIndex;
        relocation.constantOffset   = segmentRef.offset;
        relocation.constantCopySize = static_cast<uint32_t>(bytes.size());
        fn.context->builder->addRelocation(relocation);
    }

    MicroInstrRef seedSource(const BlockScan& scan, const SeedGroup& group)
    {
        const auto location = scan.locations.find(BlockScan::locationKey(group.rootKey, group.offset));
        SWC_ASSERT(location != scan.locations.end());
        return location->second.lastStoreRef;
    }

    void recordRemark(const SlpFunctionContext& fn, const MicroInstrRef site, const OptimizerRemarks::Kind kind, const std::string_view detail)
    {
        const auto&            remarks = *fn.remarks;
        const DebugSourceInfo& source  = fn.storage->ptr(site)->debugSourceInfo;
        remarks.report->record(*fn.context->taskContext, source.sourceCodeRef, remarks.function, {remarks.pass, kind, detail});
    }

    bool vectorizeBlock(SlpFunctionContext& fn, std::optional<MicroSsaState>& localSsa, std::span<const BlockInstr> blockInstrs)
    {
        if (blockInstrs.size() < fn.shape.count())
            return false;

        BlockScan scan;
        scan.shape = fn.shape;
        for (const BlockInstr& blockInstr : blockInstrs)
            scanInstruction(fn, scan, blockInstr);

        // Finish scanning before rejecting a block: resolving its addresses also
        // registers roots used by later blocks. Each lane needs a store.
        if (scan.stores.size() < fn.shape.count() || scan.hasUnresolvedMemRead || scan.hasUnresolvedMemWrite)
            return false;

        scan.valueUseCounts.resize(scan.values.values.size());
        for (const SlpValue& value : scan.values.values)
        {
            if (value.lhs != K_INVALID_ID)
                ++scan.valueUseCounts[value.lhs];
            if (value.rhs != K_INVALID_ID && value.rhs != value.lhs)
                ++scan.valueUseCounts[value.rhs];
        }

        // Candidate locations: final write is a plain aligned lane-sized store and
        // nothing ever wrote the location any other way.
        struct Candidate
        {
            uint64_t      offset  = 0;
            uint32_t      valueId = K_INVALID_ID;
            MicroInstrRef lastStoreRef;
        };
        std::unordered_map<uint32_t, std::vector<Candidate>> candidatesByRoot;
        for (const auto& [key, loc] : scan.locations)
        {
            if (!loc.lastIsLaneStore || loc.hasNonPlainStore || loc.valueId == K_INVALID_ID)
                continue;
            candidatesByRoot[key.rootKey].push_back(Candidate{.offset = key.offset, .valueId = loc.valueId, .lastStoreRef = loc.lastStoreRef});
        }

        if (candidatesByRoot.empty())
            return false;

        // Aliasing policy. Every memory access in the block must have
        // resolved to a root, and the roots the block touches must be
        // provably disjoint: a single root, or the frame paired with one
        // foreign root. An incoming parameter predates this frame. An unknown
        // pointer is disjoint only while no frame address has escaped along
        // a path reaching the block. Two foreign roots may always alias.
        SmallVector<uint32_t, 2> touchedRoots;
        const auto               touchRoot = [&](uint32_t rootKey) {
            if (std::ranges::find(touchedRoots, rootKey) != touchedRoots.end())
                return true;
            if (touchedRoots.size() == 2)
                return false;
            touchedRoots.push_back(rootKey);
            return true;
        };
        for (const StoreRecord& record : scan.stores)
        {
            if (!touchRoot(record.rootKey))
                return false;
        }
        for (const LoadRecord& record : scan.loads)
        {
            if (!touchRoot(record.rootKey))
                return false;
        }

        if (touchedRoots.size() == 2)
        {
            bool hasStack        = false;
            bool hasParameter    = false;
            bool hasIndexedFrame = false;
            for (const uint32_t rootKey : touchedRoots)
            {
                hasStack |= fn.roots[rootKey].kind == RootKind::StackPointer;
                hasParameter |= fn.roots[rootKey].kind == RootKind::Parameter;
                hasIndexedFrame |= fn.roots[rootKey].kind == RootKind::IndexedFrame;
            }
            if (!hasStack || hasIndexedFrame || (!hasParameter && !hasPrivateFrame(fn, blockInstrs.back().instRef)))
            {
                if (fn.remarks)
                    recordRemark(fn, scan.stores.front().instRef, OptimizerRemarks::Kind::Legality, "memory roots may overlap");
                return false;
            }
        }

        for (const uint32_t rootKey : touchedRoots)
        {
            uint32_t firstAccess = K_INVALID_ID;
            uint32_t lastAccess  = 0;
            for (const auto& load : scan.loads)
                if (load.rootKey == rootKey)
                {
                    firstAccess = std::min(firstAccess, load.pos);
                    lastAccess  = std::max(lastAccess, load.pos);
                }
            for (const auto& store : scan.stores)
                if (store.rootKey == rootKey)
                {
                    firstAccess = std::min(firstAccess, store.pos);
                    lastAccess  = std::max(lastAccess, store.pos);
                }
            const RootInfo& root = fn.roots[rootKey];
            for (const MicroReg reg : {root.reg, root.index})
            {
                if (!reg.isValid())
                    continue;
                const RegDefInfo* def = fn.regDefs->find(reg.packed);
                if (reg.isVirtual() && (!def || def->defCount == 1))
                    continue;
                for (const BlockInstr& blockInstr : blockInstrs)
                {
                    if (blockInstr.pos < firstAccess || blockInstr.pos > lastAccess)
                        continue;
                    const auto useDef = blockInstr.inst->collectUseDef(*fn.operands, fn.encoder);
                    if (std::ranges::find(useDef.defs, reg) != useDef.defs.end())
                        return false;
                }
            }
        }

        // Build the seed groups: complete 16-byte chunks of candidates.
        VectorPlan             plan;
        const bool             canLoadMask = fn.context->builder && fn.context->taskContext && fn.context->taskContext->hasCompiler();
        TreeBudgetStop         budgetStop;
        TreeBuilder            builder(scan, plan, *fn.context, fn.encoder && fn.encoder->supportsNonDestructiveFloatBinary(), canLoadMask, fn.remarks ? &budgetStop : nullptr);
        std::vector<SeedGroup> vectorized;

        for (auto& [rootKey, candidates] : candidatesByRoot)
        {
            std::ranges::sort(candidates, [](const Candidate& a, const Candidate& b) { return a.offset < b.offset; });

            size_t index = 0;
            while (index + fn.shape.count() <= candidates.size())
            {
                bool contiguous = true;
                for (uint32_t lane = 1; lane < fn.shape.count(); ++lane)
                {
                    if (candidates[index + lane].offset != candidates[index].offset + static_cast<uint64_t>(lane) * fn.shape.bytes)
                    {
                        contiguous = false;
                        break;
                    }
                }

                if (!contiguous)
                {
                    index++;
                    continue;
                }

                SeedGroup& group = vectorized.emplace_back();
                group.rootKey    = rootKey;
                group.offset     = candidates[index].offset;
                for (uint32_t lane = 0; lane < fn.shape.count(); ++lane)
                    group.tuple.ids[lane] = candidates[index + lane].valueId;
                index++;
            }
        }

        if (vectorized.empty())
            return false;

        // Grow the trees; a group that fails simply keeps its scalar stores.
        // Groups are emitted by root in increasing offset order, so the final lane start of the
        // last retained group gives the exact overlap boundary without a per-lane set.
        size_t   retainedGroups         = 0;
        uint32_t claimedRootKey         = K_INVALID_ID;
        uint64_t lastClaimedLaneOffset  = 0;
        bool     hasClaimedGroupForRoot = false;
        for (size_t groupIndex = 0; groupIndex < vectorized.size(); ++groupIndex)
        {
            SeedGroup& group = vectorized[groupIndex];
            if (group.rootKey != claimedRootKey)
            {
                claimedRootKey         = group.rootKey;
                hasClaimedGroupForRoot = false;
            }
            if (hasClaimedGroupForRoot && group.offset <= lastClaimedLaneOffset)
                continue;
            if (fn.remarks)
                budgetStop = {};
            group.planReg = builder.buildSeed(group.tuple);
            if (fn.remarks && group.planReg == K_INVALID_ID && !budgetStop.budget.empty())
                recordRemark(fn, seedSource(scan, group), OptimizerRemarks::Kind::Budget, std::format("{} {} exceeds {}", budgetStop.budget, budgetStop.work, budgetStop.limit));
            if (fn.context->optimizerStats && fn.context->optimizerStats->activePass)
            {
                ++fn.context->optimizerStats->activePass->seeds;
                if (group.planReg == K_INVALID_ID)
                    ++fn.context->optimizerStats->activePass->failedSeeds;
            }
            if (group.planReg != K_INVALID_ID)
            {
                lastClaimedLaneOffset  = group.offset + (fn.shape.count() - 1) * fn.shape.bytes;
                hasClaimedGroupForRoot = true;
                if (retainedGroups != groupIndex)
                    vectorized[retainedGroups] = group;
                ++retainedGroups;
            }
        }
        vectorized.resize(retainedGroups);
        if (vectorized.empty())
            return false;

        std::array<uint32_t, 4> rotateUseCounts{};
        std::vector<uint8_t>    livePlanRegs(plan.nextPlanReg);
        for (const SeedGroup& group : vectorized)
            livePlanRegs[group.planReg] = true;
        // Failed trees leave partial plans. They cannot add leaf loads or
        // scalar dependencies to the legality proof for retained stores.
        std::vector<uint8_t> keepOps(plan.ops.size());
        for (auto it = plan.ops.rbegin(); it != plan.ops.rend(); ++it)
        {
            const PlanInstr& planInstr = *it;
            if (!livePlanRegs[planInstr.dst])
                continue;
            keepOps[static_cast<size_t>(std::distance(it, plan.ops.rend()) - 1)] = true;
            if (planInstr.kind == PlanInstr::Kind::RotateBytes)
                rotateUseCounts[planInstr.imm / 8]++;
            livePlanRegs[planInstr.dst] = false;
            switch (planInstr.kind)
            {
                case PlanInstr::Kind::BinaryRegReg:
                    livePlanRegs[planInstr.dst] = true;
                    [[fallthrough]];
                case PlanInstr::Kind::Copy:
                case PlanInstr::Kind::RotateBytes:
                case PlanInstr::Kind::BinaryRegRegImm:
                case PlanInstr::Kind::VecUnary:
                case PlanInstr::Kind::Shuffle:
                    livePlanRegs[planInstr.src] = true;
                    break;
                case PlanInstr::Kind::BinaryRegImm:
                    livePlanRegs[planInstr.dst] = true;
                    break;
                case PlanInstr::Kind::BinaryRegRegReg:
                    livePlanRegs[planInstr.src]  = true;
                    livePlanRegs[planInstr.src2] = true;
                    break;
                case PlanInstr::Kind::LoadVec:
                case PlanInstr::Kind::LoadBroadcast:
                case PlanInstr::Kind::StoreVec:
                case PlanInstr::Kind::LoadSplat:
                case PlanInstr::Kind::Broadcast:
                case PlanInstr::Kind::GatherPair:
                    break;
            }
        }
        std::erase_if(plan.loads, [&](const PlanInstr& load) { return !livePlanRegs[load.dst]; });
        size_t retainedOps = 0;
        for (size_t i = 0; i < plan.ops.size(); ++i)
            if (keepOps[i])
                plan.ops[retainedOps++] = plan.ops[i];
        plan.ops.resize(retainedOps);

        // A zero vector needs one register clear and no constant memory read.
        // Even without arithmetic, packing its stores removes memory operands
        // without increasing the instruction count for one complete chunk.
        if (plan.arithmeticOps == 0)
        {
            const bool onlyZeroStores = plan.loads.empty() && std::ranges::all_of(plan.ops, [](const PlanInstr& operation) {
                                            return operation.kind == PlanInstr::Kind::LoadSplat && operation.imm == 0;
                                        });
            if (!onlyZeroStores)
            {
                if (fn.remarks)
                    recordRemark(fn, seedSource(scan, vectorized.front()), OptimizerRemarks::Kind::Profitability, "packing needs lane arithmetic or stores of zero");
                return false;
            }
        }

        // Mark selected lanes in the location records already built by the scan. This avoids
        // allocating and hashing a second key set for the same locations.
        for (const SeedGroup& group : vectorized)
        {
            for (uint32_t lane = 0; lane < fn.shape.count(); ++lane)
            {
                const auto found = scan.locations.find(BlockScan::locationKey(group.rootKey, group.offset + static_cast<uint64_t>(lane) * fn.shape.bytes));
                SWC_ASSERT(found != scan.locations.end());
                found->second.vectorized = true;
            }
        }

        FlatKeySet                deletedStoreRefs;
        SmallVector<uint32_t, 16> deletedStoreRefsInOrder;
        uint32_t                  firstDeletedPos = K_INVALID_ID;
        MicroInstrRef             firstDeletedRef = MicroInstrRef::invalid();
        for (const StoreRecord& record : scan.stores)
        {
            if (!record.plainLane)
                continue;
            const auto location = scan.locations.find(BlockScan::locationKey(record.rootKey, record.offset));
            if (location == scan.locations.end() || !location->second.vectorized)
                continue;
            const MicroInstr* store = fn.storage->ptr(record.instRef);
            if (MicroPassHelpers::instructionActuallyDefinesCpuFlags(*store, store->ops(*fn.operands)) &&
                !MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*fn.context->builder, record.instRef))
                return false;
            if (deletedStoreRefs.insert(record.instRef.get()))
                deletedStoreRefsInOrder.push_back(record.instRef.get());
            if (record.pos < firstDeletedPos)
            {
                firstDeletedPos = record.pos;
                firstDeletedRef = record.instRef;
            }
        }

        SWC_ASSERT(!deletedStoreRefs.empty() && firstDeletedRef.isValid());
        for (SeedGroup& group : vectorized)
            for (const StoreRecord& store : scan.stores)
                if (store.rootKey == group.rootKey && store.offset - group.offset < K_MICRO_128_BIT_BYTES && store.pos < group.storePosition)
                {
                    group.storePosition  = store.pos;
                    group.storeReference = store.instRef;
                }

        // Keep each input snapshot with its first original read. Hoisting every
        // leaf to one store point unnecessarily extends their packed live ranges.
        uint32_t                   loadInsertionPos = firstDeletedPos;
        MicroInstrRef              loadInsertionRef = firstDeletedRef;
        std::vector<uint32_t>      loadPositions;
        std::vector<MicroInstrRef> loadPoints;
        for (const PlanInstr& load : plan.loads)
        {
            const uint32_t size     = load.kind == PlanInstr::Kind::LoadBroadcast ? fn.shape.bytes : K_MICRO_128_BIT_BYTES;
            uint32_t       position = firstDeletedPos;
            MicroInstrRef  point    = firstDeletedRef;
            for (const LoadRecord& original : scan.loads)
                if (original.pos < position && original.rootKey == load.rootKey &&
                    (original.offset - load.baseOffset < size || load.baseOffset - original.offset < original.size))
                {
                    position = original.pos;
                    point    = original.instRef;
                }
            loadPositions.push_back(position);
            loadPoints.push_back(point);
            if (position < loadInsertionPos)
            {
                loadInsertionPos = position;
                loadInsertionRef = point;
            }
        }

        // Deleting a store is only sound when every later read of the
        // location dies with the scalar chain.
        // Build the shared snapshot only once a block has a viable packed
        // plan, still before any block can mutate the instruction stream.
        if (!fn.ssa)
        {
            // Most scanned blocks have no viable packed plan. Construct the
            // standalone fallback only when SSA is actually requested.
            MicroSsaState& ssaScratch = fn.context->ssaState ? *fn.context->ssaState : localSsa.emplace();
            fn.ssa                    = MicroSsaState::ensureFor(*fn.context, ssaScratch);
            if (!fn.ssa)
                return false;
        }
        FlatKeySet scalarDefinitions;
        for (const PlanInstr& operation : plan.ops)
            for (const MicroInstrRef definition : {operation.scalarDefinition, operation.scalarDefinition2})
                if (definition.isValid())
                    scalarDefinitions.insert(definition.get());
        DeletionOracle oracle(fn, deletedStoreRefs, scalarDefinitions);
        for (const LoadRecord& load : scan.loads)
        {
            bool readsMovedStore = false;
            for (const SeedGroup& group : vectorized)
                if (group.rootKey == load.rootKey && load.pos > group.storePosition &&
                    (load.offset - group.offset < K_MICRO_128_BIT_BYTES || group.offset - load.offset < load.size))
                    readsMovedStore = true;
            if (!readsMovedStore || deletedStoreRefs.contains(load.instRef.get()))
                continue;
            if (!load.dstReg.isValid())
                return false;

            uint32_t valueId = MicroSsaState::K_INVALID_VALUE;
            if (!fn.ssa->defValue(load.dstReg, load.instRef, valueId))
                return false;
            if (!oracle.isValueDead(valueId))
            {
                return false;
            }
        }

        // Root registers referenced by the packed code must be defined before
        // the insertion point. A single-definition register used by this
        // block's memory accesses necessarily dominates the block, so the
        // only unsafe placement is a definition inside this very block at or
        // after the insertion point - checked structurally, by reference,
        // because instruction positions from the whole-function scan drift
        // once an earlier block has been rewritten.
        FlatKeySet               referencedRoots;
        SmallVector<uint32_t, 8> referencedRootOrder;
        const auto               addReferencedRoot = [&](const uint32_t rootKey) {
            if (referencedRoots.insert(rootKey))
                referencedRootOrder.push_back(rootKey);
        };
        for (const PlanInstr& load : plan.loads)
            addReferencedRoot(load.rootKey);
        for (const SeedGroup& group : vectorized)
            addReferencedRoot(group.rootKey);
        for (const uint32_t rootKey : referencedRootOrder)
        {
            const RootInfo& root = fn.roots[rootKey];
            for (const MicroReg reg : {root.reg, root.index})
            {
                if (!reg.isValid())
                    continue;
                const RegDefInfo* defIt = fn.regDefs->find(reg.packed);
                if (!reg.isVirtual() || !defIt || defIt->defCount != 1)
                {
                    uint32_t lastAccess = 0;
                    for (const auto& load : scan.loads)
                        if (load.rootKey == rootKey)
                            lastAccess = std::max(lastAccess, load.pos);
                    for (const auto& store : scan.stores)
                        if (store.rootKey == rootKey)
                            lastAccess = std::max(lastAccess, store.pos);
                    for (const BlockInstr& blockInstr : blockInstrs)
                    {
                        if (blockInstr.pos < loadInsertionPos || blockInstr.pos > lastAccess)
                            continue;
                        const auto useDef = blockInstr.inst->collectUseDef(*fn.operands, fn.encoder);
                        if (std::ranges::find(useDef.defs, reg) != useDef.defs.end())
                            return false;
                    }
                    continue;
                }
                for (const BlockInstr& blockInstr : blockInstrs)
                {
                    if (blockInstr.instRef == defIt->defRef && blockInstr.pos >= loadInsertionPos)
                        return false;
                }
            }
        }

        // Scalar leaves must retain their exact value until the packed computation.
        for (const PlanInstr& operation : plan.ops)
        {
            if (operation.kind != PlanInstr::Kind::Broadcast && operation.kind != PlanInstr::Kind::GatherPair)
                continue;
            if (operation.scalarDefinition.isValid())
                continue;
            for (const BlockInstr& instruction : blockInstrs)
            {
                if (instruction.pos >= firstDeletedPos)
                    break;
                const auto useDef = instruction.inst->collectUseDef(*fn.operands, fn.encoder);
                for (const MicroReg reg : {operation.scalarReg, operation.scalarReg2})
                    if (reg.isValid() && std::ranges::find(useDef.defs, reg) != useDef.defs.end() && instruction.instRef != operation.scalarDefinition)
                        return false;
            }
        }

        // Place each packed operation after its last scalar prerequisite. Capturing a
        // reused scalar immediately after its definition preserves that exact value.
        std::vector<uint32_t> readyPositions(plan.nextPlanReg, loadInsertionPos);
        for (size_t index = 0; index < plan.loads.size(); ++index)
            readyPositions[plan.loads[index].dst] = loadPositions[index];
        std::vector<MicroInstrRef> operationPoints;
        for (const PlanInstr& operation : plan.ops)
        {
            uint32_t ready = loadInsertionPos;
            switch (operation.kind)
            {
                case PlanInstr::Kind::Broadcast:
                case PlanInstr::Kind::GatherPair:
                    if (operation.scalarDefinition.isValid())
                        ready = std::max(operation.scalarPosition, operation.scalarPosition2) + 1;
                    break;
                case PlanInstr::Kind::BinaryRegReg:
                    ready = std::max(ready, readyPositions[operation.dst]);
                    [[fallthrough]];
                case PlanInstr::Kind::Copy:
                case PlanInstr::Kind::RotateBytes:
                case PlanInstr::Kind::BinaryRegRegImm:
                case PlanInstr::Kind::VecUnary:
                case PlanInstr::Kind::Shuffle:
                    ready = std::max(ready, readyPositions[operation.src]);
                    break;
                case PlanInstr::Kind::BinaryRegImm:
                    ready = std::max(ready, readyPositions[operation.dst]);
                    break;
                case PlanInstr::Kind::BinaryRegRegReg:
                    ready = std::max({ready, readyPositions[operation.src], readyPositions[operation.src2]});
                    break;
                default:
                    break;
            }
            readyPositions[operation.dst] = ready;
            const auto point              = std::ranges::lower_bound(blockInstrs, ready, {}, &BlockInstr::pos);
            if (point == blockInstrs.end())
                return false;
            operationPoints.push_back(point->instRef);
        }
        for (const SeedGroup& group : vectorized)
            if (readyPositions[group.planReg] > group.storePosition)
                return false;

        if (fn.remarks)
            for (const SeedGroup& group : vectorized)
                recordRemark(fn, group.storeReference, OptimizerRemarks::Kind::Applied, std::format("packed {} contiguous stores", fn.shape.count()));

        // ----- Materialize.
        if (!fn.nextVirtualFloatRegIndex)
            MicroPassHelpers::computeNextVirtualRegIndices(*fn.context, fn.nextVirtualIntRegIndex, fn.nextVirtualFloatRegIndex);
        std::vector<MicroReg> planRegs(plan.nextPlanReg);
        for (uint32_t planReg = 0; planReg < plan.nextPlanReg; ++planReg)
        {
            SWC_ASSERT(fn.nextVirtualFloatRegIndex < MicroReg::K_MAX_INDEX);
            planRegs[planReg] = MicroReg::virtualFloatReg(fn.nextVirtualFloatRegIndex++);
        }

        std::array<MicroReg, 4> rotateMaskRegs;
        rotateMaskRegs.fill(MicroReg::invalid());

        std::vector<MicroReg> rootRegs(fn.roots.size(), MicroReg::invalid());
        for (const uint32_t rootKey : referencedRootOrder)
        {
            const RootInfo& root = fn.roots[rootKey];
            rootRegs[rootKey]    = root.reg;
            if (!root.index.isValid())
                continue;
            SWC_ASSERT(fn.nextVirtualIntRegIndex < MicroReg::K_MAX_INDEX);
            rootRegs[rootKey]            = MicroReg::virtualIntReg(fn.nextVirtualIntRegIndex++);
            MicroInstrOperand address[8] = {};
            address[0].reg               = rootRegs[rootKey];
            address[1].reg               = root.reg;
            address[2].reg               = root.index;
            address[3].opBits            = MicroOpBits::B64;
            address[4].opBits            = MicroOpBits::B64;
            address[5].valueU64          = root.scale;
            fn.storage->insertDerivedBefore(*fn.operands, loadInsertionRef, MicroInstrOpcode::LoadAddrAmcRegMem, address);
        }

        MicroInstrRef insertionRef  = loadInsertionRef;
        const auto    emitPlanInstr = [&](const PlanInstr& planInstr) {
            switch (planInstr.kind)
            {
                case PlanInstr::Kind::LoadVec:
                case PlanInstr::Kind::LoadBroadcast:
                {
                    const bool                       broadcast = planInstr.kind == PlanInstr::Kind::LoadBroadcast;
                    std::array<MicroInstrOperand, 4> ops;
                    ops[0].reg      = planRegs[planInstr.dst];
                    ops[1].reg      = rootRegs[planInstr.rootKey];
                    ops[2].opBits   = broadcast ? fn.shape.bits() : MicroOpBits::B128;
                    ops[3].valueU64 = planInstr.baseOffset;
                    fn.storage->insertDerivedBefore(*fn.operands, insertionRef, broadcast ? MicroInstrOpcode::LoadRegMem : MicroInstrOpcode::LoadVecRegMem, ops);
                    if (broadcast)
                    {
                        MicroInstrOperand shuffle[4];
                        shuffle[0].reg      = planRegs[planInstr.dst];
                        shuffle[1].reg      = planRegs[planInstr.dst];
                        shuffle[2].opBits   = MicroOpBits::B128;
                        shuffle[3].valueU64 = fn.shape.bytes == 4 ? 0 : 0x44;
                        fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::VecShuffleRegRegImm, shuffle);
                    }
                    break;
                }
                case PlanInstr::Kind::StoreVec:
                {
                    std::array<MicroInstrOperand, 4> ops;
                    ops[0].reg      = rootRegs[planInstr.rootKey];
                    ops[1].reg      = planRegs[planInstr.src];
                    ops[2].opBits   = MicroOpBits::B128;
                    ops[3].valueU64 = planInstr.baseOffset;
                    fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::StoreVecMemReg, ops);
                    break;
                }
                case PlanInstr::Kind::Copy:
                {
                    std::array<MicroInstrOperand, 3> ops;
                    ops[0].reg    = planRegs[planInstr.dst];
                    ops[1].reg    = planRegs[planInstr.src];
                    ops[2].opBits = MicroOpBits::B128;
                    fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::LoadRegReg, ops);
                    break;
                }
                case PlanInstr::Kind::BinaryRegReg:
                {
                    std::array<MicroInstrOperand, 4> ops;
                    ops[0].reg     = planRegs[planInstr.dst];
                    ops[1].reg     = planRegs[planInstr.src];
                    ops[2].opBits  = MicroOpBits::B128;
                    ops[3].microOp = planInstr.op;
                    fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::OpBinaryRegReg, ops);
                    break;
                }
                case PlanInstr::Kind::BinaryRegImm:
                {
                    std::array<MicroInstrOperand, 4> ops;
                    ops[0].reg     = planRegs[planInstr.dst];
                    ops[1].opBits  = MicroOpBits::B128;
                    ops[2].microOp = planInstr.op;
                    ops[3].setImmediateValue(ApInt(planInstr.imm, 64));
                    fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::OpBinaryRegImm, ops);
                    break;
                }
                case PlanInstr::Kind::GatherPair:
                {
                    MicroInstrOperand ops[5];
                    ops[0].reg     = planRegs[planInstr.dst];
                    ops[1].reg     = planInstr.scalarReg;
                    ops[2].reg     = planInstr.scalarReg2;
                    ops[3].opBits  = MicroOpBits::B128;
                    ops[4].microOp = MicroOp::VecUnpackLo64;
                    if (fn.encoder && fn.encoder->supportsNonDestructiveFloatBinary())
                        fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::OpBinaryRegRegReg, ops);
                    else
                    {
                        MicroInstrOperand copy[3];
                        copy[0].reg    = planRegs[planInstr.dst];
                        copy[1].reg    = planInstr.scalarReg;
                        copy[2].opBits = MicroOpBits::B128;
                        fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::LoadRegReg, copy);
                        MicroInstrOperand unpack[4];
                        unpack[0].reg     = planRegs[planInstr.dst];
                        unpack[1].reg     = planInstr.scalarReg2;
                        unpack[2].opBits  = MicroOpBits::B128;
                        unpack[3].microOp = MicroOp::VecUnpackLo64;
                        fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::OpBinaryRegReg, unpack);
                    }
                    break;
                }
                case PlanInstr::Kind::Broadcast:
                {
                    MicroInstrOperand copy[3];
                    copy[0].reg    = planRegs[planInstr.dst];
                    copy[1].reg    = planInstr.scalarReg;
                    copy[2].opBits = fn.shape.bits();
                    fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::LoadRegReg, copy);
                    MicroInstrOperand shuffle[4];
                    shuffle[0].reg      = planRegs[planInstr.dst];
                    shuffle[1].reg      = planRegs[planInstr.dst];
                    shuffle[2].opBits   = MicroOpBits::B128;
                    shuffle[3].valueU64 = fn.shape.bytes == 4 ? 0 : 0x44;
                    fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::VecShuffleRegRegImm, shuffle);
                    break;
                }
                case PlanInstr::Kind::LoadSplat:
                {
                    if (!planInstr.imm)
                    {
                        MicroInstrOperand clear[2];
                        clear[0].reg    = planRegs[planInstr.dst];
                        clear[1].opBits = MicroOpBits::B128;
                        fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::ClearReg, clear);
                        break;
                    }
                    if (canLoadMask)
                    {
                        // One read of the repeated constant instead of an
                        // immediate, a move across register classes and a
                        // shuffle: the four lanes already exist in memory.
                        std::array<char, K_MICRO_128_BIT_BYTES> lanes;
                        const uint64_t                          lane = planInstr.imm;
                        for (uint32_t index = 0; index < fn.shape.count(); ++index)
                            std::memcpy(lanes.data() + index * fn.shape.bytes, &lane, fn.shape.bytes);
                        emitVectorConstantLoad(fn, insertionRef, planRegs[planInstr.dst], lanes);
                        break;
                    }

                    SWC_ASSERT(fn.nextVirtualIntRegIndex < MicroReg::K_MAX_INDEX);
                    const MicroReg scalar = MicroReg::virtualIntReg(fn.nextVirtualIntRegIndex++);
                    {
                        std::array<MicroInstrOperand, 3> ops;
                        ops[0].reg    = scalar;
                        ops[1].opBits = fn.shape.bits();
                        ops[2].setImmediateValue(ApInt(planInstr.imm, getNumBits(fn.shape.bits())));
                        fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::LoadRegImm, ops);
                    }
                    {
                        std::array<MicroInstrOperand, 3> ops;
                        ops[0].reg    = planRegs[planInstr.dst];
                        ops[1].reg    = scalar;
                        ops[2].opBits = fn.shape.bits();
                        fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::LoadRegReg, ops);
                    }
                    {
                        std::array<MicroInstrOperand, 4> ops;
                        ops[0].reg      = planRegs[planInstr.dst];
                        ops[1].reg      = planRegs[planInstr.dst];
                        ops[2].opBits   = MicroOpBits::B128;
                        ops[3].valueU64 = fn.shape.bytes == 4 ? 0 : 0x44;
                        fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::VecShuffleRegRegImm, ops);
                    }
                    break;
                }
                case PlanInstr::Kind::RotateBytes:
                {
                    const uint32_t maskIndex = static_cast<uint32_t>(planInstr.imm / 8);
                    SWC_ASSERT(maskIndex > 0 && maskIndex < rotateUseCounts.size());
                    if (maskIndex == 2 && rotateUseCounts[maskIndex] == 1)
                    {
                        // One 16-bit rotation already costs only two register shuffles.
                        // A permutation would add a constant-memory read without saving an instruction.
                        std::array<MicroInstrOperand, 5> ops;
                        ops[0].reg     = planRegs[planInstr.dst];
                        ops[1].reg     = planRegs[planInstr.src];
                        ops[2].opBits  = MicroOpBits::B128;
                        ops[3].microOp = MicroOp::VecShuffleLow16;
                        ops[4].setImmediateValue(ApInt(0xB1, 64));
                        fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::OpBinaryRegRegImm, ops);
                        ops[1].reg     = planRegs[planInstr.dst];
                        ops[3].microOp = MicroOp::VecShuffleHigh16;
                        fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::OpBinaryRegRegImm, ops);
                        break;
                    }

                    MicroReg& maskReg = rotateMaskRegs[maskIndex];
                    if (!maskReg.isValid())
                    {
                        SWC_ASSERT(fn.nextVirtualFloatRegIndex < MicroReg::K_MAX_INDEX);
                        maskReg = MicroReg::virtualFloatReg(fn.nextVirtualFloatRegIndex++);
                        std::array<char, K_MICRO_128_BIT_BYTES> mask{};
                        // Indices are relative to each word; repeating one four-byte control
                        // would select every output word's bytes from the first input word.
                        for (uint32_t index = 0; index < K_MICRO_128_BIT_BYTES; ++index)
                            mask[index] = static_cast<char>((index & ~3u) | ((index + 4u - maskIndex) & 3u));
                        emitVectorConstantLoad(fn, loadInsertionRef, maskReg, mask);
                    }

                    if (fn.encoder && fn.encoder->supportsNonDestructiveFloatBinary())
                    {
                        std::array<MicroInstrOperand, 5> ops;
                        ops[0].reg     = planRegs[planInstr.dst];
                        ops[1].reg     = planRegs[planInstr.src];
                        ops[2].reg     = maskReg;
                        ops[3].opBits  = MicroOpBits::B128;
                        ops[4].microOp = MicroOp::VecPermB;
                        fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::OpBinaryRegRegReg, ops);
                    }
                    else
                    {
                        std::array<MicroInstrOperand, 3> copyOps;
                        copyOps[0].reg    = planRegs[planInstr.dst];
                        copyOps[1].reg    = planRegs[planInstr.src];
                        copyOps[2].opBits = MicroOpBits::B128;
                        fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::LoadRegReg, copyOps);
                        std::array<MicroInstrOperand, 4> permOps;
                        permOps[0].reg     = planRegs[planInstr.dst];
                        permOps[1].reg     = maskReg;
                        permOps[2].opBits  = MicroOpBits::B128;
                        permOps[3].microOp = MicroOp::VecPermB;
                        fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::OpBinaryRegReg, permOps);
                    }
                    break;
                }
                case PlanInstr::Kind::BinaryRegRegReg:
                {
                    std::array<MicroInstrOperand, 5> ops;
                    ops[0].reg     = planRegs[planInstr.dst];
                    ops[1].reg     = planRegs[planInstr.src];
                    ops[2].reg     = planRegs[planInstr.src2];
                    ops[3].opBits  = MicroOpBits::B128;
                    ops[4].microOp = planInstr.op;
                    fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::OpBinaryRegRegReg, ops);
                    break;
                }
                case PlanInstr::Kind::BinaryRegRegImm:
                {
                    std::array<MicroInstrOperand, 5> ops;
                    ops[0].reg     = planRegs[planInstr.dst];
                    ops[1].reg     = planRegs[planInstr.src];
                    ops[2].opBits  = MicroOpBits::B128;
                    ops[3].microOp = planInstr.op;
                    ops[4].setImmediateValue(ApInt(planInstr.imm, 64));
                    fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::OpBinaryRegRegImm, ops);
                    break;
                }
                case PlanInstr::Kind::VecUnary:
                {
                    std::array<MicroInstrOperand, 4> ops;
                    ops[0].reg     = planRegs[planInstr.dst];
                    ops[1].reg     = planRegs[planInstr.src];
                    ops[2].opBits  = MicroOpBits::B128;
                    ops[3].microOp = planInstr.op;
                    fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::VecUnaryRegReg, ops);
                    break;
                }
                case PlanInstr::Kind::Shuffle:
                {
                    std::array<MicroInstrOperand, 4> ops;
                    ops[0].reg      = planRegs[planInstr.dst];
                    ops[1].reg      = planRegs[planInstr.src];
                    ops[2].opBits   = MicroOpBits::B128;
                    ops[3].valueU64 = planInstr.imm;
                    fn.storage->insertDerivedBefore(*fn.operands, insertionRef, MicroInstrOpcode::VecShuffleRegRegImm, ops);
                    break;
                }
            }
        };

        for (size_t index = 0; index < plan.loads.size(); ++index)
        {
            insertionRef = loadPoints[index];
            emitPlanInstr(plan.loads[index]);
        }
        for (size_t index = 0; index < plan.ops.size(); ++index)
        {
            insertionRef = operationPoints[index];
            emitPlanInstr(plan.ops[index]);
        }
        for (const SeedGroup& group : vectorized)
        {
            insertionRef = group.storeReference;
            PlanInstr store;
            store.kind       = PlanInstr::Kind::StoreVec;
            store.src        = group.planReg;
            store.rootKey    = group.rootKey;
            store.baseOffset = group.offset;
            emitPlanInstr(store);
        }

        for (const uint32_t refValue : deletedStoreRefsInOrder)
            fn.storage->erase(MicroInstrRef(refValue));
        fn.context->builder->invalidateControlFlowGraph();

        return true;
    }
}

namespace
{
    // What one walk of the function learns before any block is scanned: the definitions of each
    // virtual register, the position of the first call, and the number of memory writes. It
    // depends on the instruction stream alone, so every width reads the same one until a width
    // rewrites the stream.
    struct SlpDefinitionScan
    {
        FlatKeyMap<RegDefInfo> regDefs;
        uint32_t               firstCallPos = K_INVALID_ID;
        uint32_t               scalarStores = 0;
        bool                   valid        = false;
    };

    void scanDefinitions(SlpDefinitionScan& out, const MicroStorage& storage, const MicroOperandStorage& operands, const Encoder* encoder)
    {
        out.regDefs.clear();
        out.firstCallPos = K_INVALID_ID;
        out.scalarStores = 0;

        uint32_t position = 0;
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it, ++position)
        {
            if (MicroInstr::info(it->op).flags.has(MicroInstrFlagsE::WritesMemory))
                out.scalarStores++;

            if (out.firstCallPos == K_INVALID_ID && MicroInstr::info(it->op).flags.has(MicroInstrFlagsE::IsCallInstruction))
                out.firstCallPos = position;

            const auto recordDef = [&](const MicroReg reg) {
                if (!reg.isVirtual())
                    return;
                RegDefInfo& info = out.regDefs.getOrInsert(reg.packed);
                info.defCount++;
                info.defRef = it.current;
                info.defPos = position;
            };
            const MicroInstrDef& info = MicroInstr::info(it->op);
            if (info.flags.has(MicroInstrFlagsE::IsCallInstruction) || info.flags.has(MicroInstrFlagsE::EncoderRegUseDef))
            {
                const MicroInstrUseDef useDef = it->collectUseDef(operands, encoder);
                for (const MicroReg reg : useDef.defs)
                    recordDef(reg);
            }
            else if (const MicroInstrOperand* ops = it->ops(operands))
            {
                const auto modes = info.resolvedRegModes(ops);
                for (size_t i = 0; i < modes.size(); ++i)
                {
                    if (modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef)
                        recordDef(ops[i].reg);
                }
            }
        }

        out.valid = true;
    }

    Result runSlp(MicroPassContext& context, LaneShape shape, SlpDefinitionScan& scan, bool& outChanged, const SlpRemarks* remarks)
    {
        outChanged = false;
        if (!context.builder || !context.instructions || !context.operands || !context.encoder)
            return Result::Continue;

        const Runtime::BuildCfgBackend& backendCfg = context.builder->backendBuildCfg();
        if (!backendCfg.optimizes() || !backendCfg.vectorize)
            return Result::Continue;
        if (context.instructions->count() < shape.count())
            return Result::Continue;

        SlpFunctionContext fn;
        fn.shape    = shape;
        fn.context  = &context;
        fn.storage  = context.instructions;
        fn.operands = context.operands;
        fn.encoder  = context.encoder;
        fn.remarks  = remarks;

        // Single-definition map for address rooting, and global positions.
        if (!scan.valid)
            scanDefinitions(scan, *fn.storage, *fn.operands, fn.encoder);
        fn.regDefs      = &scan.regDefs;
        fn.firstCallPos = scan.firstCallPos;

        // Every vectorized group needs one memory write per lane. Count
        // conservatively here; the scan checks widths and supported operations.
        if (scan.scalarStores < shape.count())
            return Result::Continue;

        std::optional<MicroSsaState> localSsa;

        // Walk the straight-line blocks.
        std::vector<BlockInstr> blockInstrs;
        uint32_t                position            = 0;
        bool                    changed             = false;
        uint32_t                scalarStoresInBlock = 0;

        const auto flushBlock = [&]() {
            // All lane writes must occur in the same straight-line block.
            if (scalarStoresInBlock >= shape.count() && vectorizeBlock(fn, localSsa, blockInstrs))
                changed = true;
            blockInstrs.clear();
            scalarStoresInBlock = 0;
        };

        for (auto it = fn.storage->view().begin(), endIt = fn.storage->view().end(); it != endIt; ++it, ++position)
        {
            MicroInstr&          inst = *it;
            const MicroInstrDef& info = MicroInstr::info(inst.op);

            const bool isBoundary = inst.op == MicroInstrOpcode::Label ||
                                    inst.op == MicroInstrOpcode::End ||
                                    info.flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                                    info.flags.has(MicroInstrFlagsE::JumpInstruction) ||
                                    info.flags.has(MicroInstrFlagsE::IsCallInstruction);
            if (isBoundary)
            {
                flushBlock();
                continue;
            }

            if (info.flags.has(MicroInstrFlagsE::WritesMemory))
                ++scalarStoresInBlock;
            blockInstrs.push_back(BlockInstr{.instRef = it.current, .inst = &inst, .pos = position});
        }
        flushBlock();

        if (changed)
            context.passChanged = true;
        outChanged = changed;

        return Result::Continue;
    }

}

Result MicroSlpVectorizePass::run(MicroPassContext& context)
{
    const bool                exposedScalarValues = SlpVectorize::exposeScalarValues(context);
    std::optional<SlpRemarks> remarks;
    if (context.taskContext && context.taskContext->hasCompiler() && context.builder)
    {
        if (auto* report = context.taskContext->compiler().optimizerRemarks())
        {
            Utf8 function = context.builder->printSymbolName();
            if (!function.empty() && report->selects(function, name()))
                remarks.emplace(report, std::move(function), name());
        }
    }

    SlpDefinitionScan scan;
    bool              rewrote = false;
    SWC_RESULT(runSlp(context, {4}, scan, rewrote, remarks ? &*remarks : nullptr));
    // The first width may have changed the instruction stream. Keep its shared
    // scalar snapshot intact and build the second width's analysis locally.
    // The definition scan still describes the stream unless that width rewrote it.
    if (rewrote)
        scan.valid = false;
    MicroPassContext doubleContext = context;
    doubleContext.ssaState         = nullptr;
    doubleContext.passChanged      = false;
    SWC_RESULT(runSlp(doubleContext, {8}, scan, rewrote, remarks ? &*remarks : nullptr));
    SlpVectorize::packRoots(context);
    context.passChanged = exposedScalarValues || context.passChanged || doubleContext.passChanged;
    return Result::Continue;
}

SWC_END_NAMESPACE();
