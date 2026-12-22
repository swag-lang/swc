#include "pch.h"
#include "Backend/Micro/Passes/Pass.ValueNumbering.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroOperands.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroSsaState.h"
#include "Backend/Micro/MicroStorage.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Support/Core/FlatTable.h"
#include "Support/Core/PointerSet.h"
#include "Support/Core/SmallVector.h"
#include "Support/Report/Assert.h"

// Dominance-scoped value numbering. See the header for the high-level contract.
//
// The pass runs inside the pre-RA fixed-point loop and converges across its
// iterations rather than within one sweep: rewrites are planned against one
// SSA snapshot and applied together, so a duplicated dependency chain loses
// its head on the first sweep, the next instruction on the following one
// (once the head's copy is transparent to the canonicalizer), and so on
// until both chains share every step.
//
// Memory reads are numbered too, on a stricter scope: a load repeats an
// earlier one only when nothing between them could have changed what it
// reads, and that is decided by a memory epoch rather than by dominance — the
// counter advances at every label, store, push/pop and call, so two loads
// share a value only when they sit in the same straight line with no write of
// any kind in between. A label resumes the epoch its predecessors share when
// all of them come earlier and none has written: the arm of
// `a[i] < 0 ? -a[i] : a[i]` that the branch skips to reads the element its
// test already loaded, and so does every later test of
// `(c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z')`. An epoch is entered at
// one point alone, so a load that dominates another of its epoch ran since
// the last write on every path to it. Two loads match on the bytes they read,
// whatever each one does with them: the byte a text scanner compares and then consumes,
// `text[p] != ','` followed by `text[p] - 48`, is read once through a
// zero-extending load and once as a plain byte, and the second becomes a copy
// of the first — or an extension of it, when the extension is on that side.
// A compare against memory reads its cell too: it compares the register an
// earlier load left the bytes in, and the first of two compares of one cell
// loads it for both, so `c >= '0' and c <= '9'` on an element is a range test
// of one register.
// Loads through the frame are left alone: a local's slot belongs to mem2reg,
// and numbering its reloads first only leaves copy chains behind once the
// slot is promoted.
// RIP-relative loads use the relocation target in place of a register base.
// Reads from the constant pool can cross memory epochs because their bytes
// cannot change. Private globals proven unmodified throughout this function
// can cross epochs too; other mutable targets require the same epoch.
// A string, slice, interface or any parameter the ABI passes by reference is
// immutable to the callee too, so a read through its incoming address crosses
// stores and labels. It stops at a call: keeping the value across one costs a saved
// register or a spill, where the reload it would replace is one read.

SWC_BEGIN_NAMESPACE();

namespace
{
    // Registers whose value a key may name. Only plain virtual registers are
    // SSA-tracked; anything else (stack pointer, NoBase, physical registers)
    // makes the instruction opaque to numbering.
    bool isNumberableReg(const MicroReg reg)
    {
        return reg.isVirtual();
    }

    // Values proven equal to an earlier one by a key match that could not be
    // rewritten (the earlier register was already overwritten). Keys of later
    // consumers resolve through this map, so a duplicated two-address chain —
    // whose intermediate results die the instruction after they are made —
    // still matches step by step until its tail, where the surviving result
    // register allows the actual rewrite and DCE unwinds the rest.
    using ValueAliases = FlatKeyMap<uint32_t>;

    uint32_t resolveValueAlias(const ValueAliases& aliases, uint32_t valueId)
    {
        for (uint32_t depth = 0; depth < MicroOptimizationLimits::ValueNumbering::K_MAX_ALIAS_DEPTH; ++depth)
        {
            const uint32_t* alias = aliases.find(valueId);
            if (!alias)
                break;
            valueId = *alias;
        }
        return valueId;
    }

    // Follow plain register copies back to the value they forward, so the
    // interleaved `T = A` copies two-address lowering emits do not make
    // identical computes look different. A copy is transparent only when the
    // consumer reads no more bits than the copy moved: following a narrow
    // copy for a wider consumer would equate values that differ in the bits
    // the copy never wrote.
    uint32_t canonicalUseValue(const MicroSsaState& ssa, const MicroOperandStorage& operands, const ValueAliases& aliases, const MicroReg reg, const MicroInstrRef atRef, const MicroOpBits consumerBits)
    {
        MicroSsaState::ReachingDef reach = ssa.reachingDef(reg, atRef);
        if (!reach.valid())
            return MicroSsaState::K_INVALID_VALUE;

        for (uint32_t depth = 0; depth < MicroOptimizationLimits::ValueNumbering::K_MAX_COPY_DEPTH; ++depth)
        {
            if (reach.isPhi || !reach.inst || reach.inst->op != MicroInstrOpcode::LoadRegReg)
                break;

            const MicroInstrOperand* copyOps = reach.inst->ops(operands);
            if (!copyOps)
                break;
            if (getNumBits(consumerBits) > getNumBits(copyOps[2].opBits))
                break;
            const MicroReg srcReg = copyOps[1].reg;
            if (!isNumberableReg(srcReg))
                break;

            const MicroSsaState::ReachingDef srcReach = ssa.reachingDef(srcReg, reach.instRef);
            if (!srcReach.valid())
                break;
            reach = srcReach;
        }

        return resolveValueAlias(aliases, reach.valueId);
    }

    constexpr uint8_t K_NO_SLOT = 0xFF;

    // How a load widens the bytes it reads into its destination.
    enum class LoadExtension : uint8_t
    {
        None,
        Zero,
        Signed,
    };

    // Operand shape of one CSE-eligible opcode: which slots are value inputs,
    // which raw slots complete the key, and where the result width lives.
    struct NumberingShape
    {
        SmallVector<uint8_t, 2> useSlots;
        SmallVector<uint8_t, 4> rawSlots;
        uint8_t                 movBitsSlot          = 0;
        bool                    dstIsAlsoUse         = false;
        bool                    hasImmediate         = false;
        uint8_t                 immediateSlot        = 0;
        bool                    keyedByRelocationToo = false;

        // A move from an integer register into a vector register, the seed
        // of every broadcast. Numbered but never rewritten: a copy in its
        // place is a copy of a copy, which the peephole forwards straight
        // back into the move it replaced. The broadcasts fed by two seeds of
        // one value match through the alias, and the second seed dies with
        // its broadcast.
        bool crossFileMove = false;

        // A three-operand compute takes part only into a vector register. The
        // scalar forms are the address arithmetic the instruction combine
        // spreads back into every consumer's address mode, and sharing them
        // here would only be undone there.
        bool packedOnly = false;

        // A load. Its inputs are addresses, read at 64 bits whatever the width
        // of the value loaded; its key names the bytes read (the address and
        // their width) and not the opcode, so the plain and the extending loads
        // of one cell share it; and the match is scoped by memory epoch.
        bool          readsMemory  = false;
        uint8_t       memoryFamily = 0;
        uint8_t       srcBitsSlot  = 0;
        uint8_t       addrBitsSlot = K_NO_SLOT;
        LoadExtension extension    = LoadExtension::None;
    };

    // Key words that open a memory key, one per address family, chosen outside
    // the opcode range so a load never collides with a compute.
    constexpr uint64_t K_MEMORY_KEY_BASE      = 0x1000;
    constexpr uint64_t K_RELOCATED_MEMORY_KEY = 0x2000;

    // Stands for an absent address base in a key; SSA value ids are 32 bits, so no value collides.
    constexpr uint64_t K_NO_BASE_KEY = uint64_t{1} << 40;

    bool numberingShapeFor(const MicroInstrOpcode op, NumberingShape& outShape)
    {
        switch (op)
        {
            case MicroInstrOpcode::LoadRegImm:
                // Scalar float literals become constant loads in legalization.
                // Share their exact bits before LICM extends their lifetimes.
                outShape.rawSlots      = {1};
                outShape.movBitsSlot   = 1;
                outShape.hasImmediate  = true;
                outShape.immediateSlot = 2;
                return true;

            case MicroInstrOpcode::OpBinaryRegImm:
                // ops: [0] dst (read-modify-write), [1] opBits, [2] microOp, [3] imm
                outShape.useSlots      = {};
                outShape.rawSlots      = {1, 2};
                outShape.movBitsSlot   = 1;
                outShape.dstIsAlsoUse  = true;
                outShape.hasImmediate  = true;
                outShape.immediateSlot = 3;
                return true;

            case MicroInstrOpcode::OpBinaryRegReg:
                // ops: [0] dst (read-modify-write), [1] src, [2] opBits, [3] microOp
                outShape.useSlots     = {1};
                outShape.rawSlots     = {2, 3};
                outShape.movBitsSlot  = 2;
                outShape.dstIsAlsoUse = true;
                return true;

            case MicroInstrOpcode::OpBinaryRegMem:
                // Number only a bitwise floating operation on immutable RIP
                // data. Its destination and the relocated mask form the value.
                outShape.rawSlots             = {2, 3, 4};
                outShape.movBitsSlot          = 2;
                outShape.dstIsAlsoUse         = true;
                outShape.keyedByRelocationToo = true;
                return true;

            // ops: [0] dst, [1] src, [2] dstBits, [3] srcBits
            // ops: [0] dst, [1] src, [2] opBits, [3] microOp
            // ops: [0] dst, [1] src, [2] opBits, [3] control
            case MicroInstrOpcode::LoadAddrRegMem:
            case MicroInstrOpcode::LoadSignedExtRegReg:
            case MicroInstrOpcode::LoadZeroExtRegReg:
            case MicroInstrOpcode::VecUnaryRegReg:
            case MicroInstrOpcode::VecShuffleRegRegImm:
                // ops: [0] dst, [1] base, [2] opBits, [3] offset
                outShape.useSlots    = {1};
                outShape.rawSlots    = {2, 3};
                outShape.movBitsSlot = 2;
                return true;

            case MicroInstrOpcode::LoadAddrAmcRegMem:
                // ops: [0] dst, [1] base, [2] mul, [3] opBitsDst, [4] opBitsValue, [5] mulValue, [6] addValue
                outShape.useSlots    = {1, 2};
                outShape.rawSlots    = {3, 4, 5, 6};
                outShape.movBitsSlot = 3;
                return true;

            case MicroInstrOpcode::LoadRegPtrReloc:
                // ops: [0] dst, [1] opBits, [2] target. The address of a global,
                // a constant or a function: the same relocation always resolves
                // to the same value, so every re-materialization of one inside a
                // loop is redundant. The target word alone does not identify it —
                // offset 0 exists in every data segment — so the relocation's own
                // identity completes the key.
                outShape.useSlots             = {};
                outShape.rawSlots             = {1, 2};
                outShape.movBitsSlot          = 1;
                outShape.keyedByRelocationToo = true;
                return true;

            case MicroInstrOpcode::LoadRegMem:
                // ops: [0] dst, [1] base, [2] opBits, [3] offset
                outShape.useSlots     = {1};
                outShape.rawSlots     = {3};
                outShape.movBitsSlot  = 2;
                outShape.readsMemory  = true;
                outShape.memoryFamily = 0;
                outShape.srcBitsSlot  = 2;
                return true;

            case MicroInstrOpcode::LoadSignedExtRegMem:
            case MicroInstrOpcode::LoadZeroExtRegMem:
                // ops: [0] dst, [1] base, [2] dstBits, [3] srcBits, [4] offset
                outShape.useSlots     = {1};
                outShape.rawSlots     = {4};
                outShape.movBitsSlot  = 2;
                outShape.readsMemory  = true;
                outShape.memoryFamily = 0;
                outShape.srcBitsSlot  = 3;
                outShape.extension    = op == MicroInstrOpcode::LoadSignedExtRegMem ? LoadExtension::Signed : LoadExtension::Zero;
                return true;

            case MicroInstrOpcode::LoadAmcRegMem:
                // ops: [0] dst, [1] base, [2] index, [3] loadBits, [4] addrBits, [5] mul, [6] add.
                // The extending forms have no addressing-width operand — they
                // are 64-bit by construction — so the key leaves it out and the
                // plain form only takes part when it addresses at 64 bits too.
                outShape.useSlots     = {1, 2};
                outShape.rawSlots     = {5, 6};
                outShape.movBitsSlot  = 3;
                outShape.readsMemory  = true;
                outShape.memoryFamily = 1;
                outShape.srcBitsSlot  = 3;
                outShape.addrBitsSlot = 4;
                return true;

            case MicroInstrOpcode::LoadSignedExtAmcRegMem:
            case MicroInstrOpcode::LoadZeroExtAmcRegMem:
                // ops: [0] dst, [1] base, [2] index, [3] dstBits, [4] srcBits, [5] mul, [6] add
                outShape.useSlots     = {1, 2};
                outShape.rawSlots     = {5, 6};
                outShape.movBitsSlot  = 3;
                outShape.readsMemory  = true;
                outShape.memoryFamily = 1;
                outShape.srcBitsSlot  = 4;
                outShape.extension    = op == MicroInstrOpcode::LoadSignedExtAmcRegMem ? LoadExtension::Signed : LoadExtension::Zero;
                return true;

            // The non-destructive packed computes. None of them reads its
            // destination or touches the flags.
            case MicroInstrOpcode::OpBinaryRegRegReg:
                // ops: [0] dst, [1] src1, [2] src2, [3] opBits, [4] microOp
                outShape.useSlots    = {1, 2};
                outShape.rawSlots    = {3, 4};
                outShape.movBitsSlot = 3;
                outShape.packedOnly  = true;
                return true;

            case MicroInstrOpcode::OpBinaryRegRegImm:
                // ops: [0] dst, [1] src, [2] opBits, [3] microOp, [4] imm
                outShape.useSlots      = {1};
                outShape.rawSlots      = {2, 3};
                outShape.movBitsSlot   = 2;
                outShape.hasImmediate  = true;
                outShape.immediateSlot = 4;
                outShape.packedOnly    = true;
                return true;

            case MicroInstrOpcode::OpTernaryRegRegRegImm:
                // ops: [0] dst, [1] src1, [2] src2, [3] opBits, [4] microOp, [5] imm
                outShape.useSlots    = {1, 2};
                outShape.rawSlots    = {3, 4, 5};
                outShape.movBitsSlot = 3;
                outShape.packedOnly  = true;
                return true;

            case MicroInstrOpcode::LoadVecRegMem:
                // ops: [0] dst, [1] base, [2] opBits, [3] offset. A vector
                // load, in a family of its own: it shares no bytes with a
                // scalar load of the same cell.
                outShape.useSlots     = {1};
                outShape.rawSlots     = {3};
                outShape.movBitsSlot  = 2;
                outShape.readsMemory  = true;
                outShape.memoryFamily = 2;
                outShape.srcBitsSlot  = 2;
                return true;

            case MicroInstrOpcode::VecUnaryRegMem:
                // ops: [0] dst, [1] base, [2] opBits, [3] offset, [4] microOp.
                // A widening read from the vector family's memory; the
                // operation is part of the key.
                outShape.useSlots     = {1};
                outShape.rawSlots     = {3, 4};
                outShape.movBitsSlot  = 2;
                outShape.readsMemory  = true;
                outShape.memoryFamily = 2;
                outShape.srcBitsSlot  = 2;
                return true;

            case MicroInstrOpcode::VecUnaryAmcRegMem:
                // ops: [0] dst, [1] base, [2] index, [3] opBits, [4] addrBits,
                // [5] mul, [6] add, [7] microOp: the indexed widening read.
                outShape.useSlots     = {1, 2};
                outShape.rawSlots     = {5, 6, 7};
                outShape.movBitsSlot  = 3;
                outShape.readsMemory  = true;
                outShape.memoryFamily = 2;
                outShape.srcBitsSlot  = 3;
                outShape.addrBitsSlot = 4;
                return true;

            case MicroInstrOpcode::LoadRegReg:
                // ops: [0] dst, [1] src, [2] opBits. Only the move into a
                // vector register from an integer one takes part; the loop
                // leaves the plain copies to copy elimination.
                outShape.useSlots      = {1};
                outShape.rawSlots      = {2};
                outShape.movBitsSlot   = 2;
                outShape.crossFileMove = true;
                return true;

            default:
                return false;
        }
    }

    const NumberingShape* cachedNumberingShapeFor(const MicroInstrOpcode op)
    {
        struct ShapeTable
        {
            std::array<NumberingShape, MICRO_INSTR_OPCODE_INFOS.size()> shapes;
            std::array<bool, MICRO_INSTR_OPCODE_INFOS.size()>           supported = {};

            ShapeTable()
            {
                for (size_t i = 0; i < shapes.size(); ++i)
                    supported[i] = numberingShapeFor(static_cast<MicroInstrOpcode>(i), shapes[i]);
            }
        };

        static const ShapeTable table;
        const size_t            index = static_cast<size_t>(op);
        return table.supported[index] ? &table.shapes[index] : nullptr;
    }

    // An instruction after which a load may observe different memory: any
    // write, a call, a stack adjustment, and a label, where another path may
    // join the straight line the epoch vouches for. A conditional jump keeps
    // the fall-through path straight and does not advance it; an unconditional
    // one is always followed by a label.
    bool advancesMemoryEpoch(const MicroInstr& inst)
    {
        if (inst.op == MicroInstrOpcode::Label)
            return true;
        const MicroInstrDef& info = MicroInstr::info(inst.op);
        return info.flags.has(MicroInstrFlagsE::WritesMemory) || info.flags.has(MicroInstrFlagsE::IsCallInstruction);
    }

    // A recursive reader cannot change its caller's memory when its complete
    // lowered body has no write and calls only itself. Prove that contract here
    // rather than relying on the frontend's constant-evaluation purity flag.
    bool selfCallsOnlyReadMemory(const MicroPassContext& context)
    {
        if (!context.sanitizerFunction)
            return false;
        std::optional<FlatKeySet> selfCalls;
        for (const auto& relocation : context.builder->codeRelocations())
            if (relocation.kind == MicroRelocation::Kind::LocalFunctionAddress &&
                relocation.targetSymbol == context.sanitizerFunction)
            {
                if (!selfCalls)
                    selfCalls.emplace();
                selfCalls->insert(relocation.instructionRef.get());
            }
        if (!selfCalls)
            return false;
        for (auto it = context.instructions->view().begin(); it != context.instructions->view().end(); ++it)
        {
            const auto flags = MicroInstr::info(it->op).flags;
            if (flags.has(MicroInstrFlagsE::IsCallInstruction))
            {
                if (it->op != MicroInstrOpcode::CallLocal || !selfCalls->contains(it.current.get()))
                    return false;
            }
            else if (flags.has(MicroInstrFlagsE::WritesMemory) || it->op == MicroInstrOpcode::LoadVolatileRegMem ||
                     it->op == MicroInstrOpcode::Breakpoint || it->op == MicroInstrOpcode::SanityInvalidate)
                return false;
        }
        return true;
    }

    struct PrivateGlobalFacts
    {
        struct Write
        {
            MicroRelocation::Kind kind;
            uint64_t              lo;
            uint64_t              hi;
        };
        SmallVector<Write, 8> writes;
        uint32_t              blockedKinds = 0;
        bool                  hasCall      = false;
        bool                  hasAtomic    = false; // Another thread may publish a new value there.

        bool preserves(const MicroRelocation& target, uint64_t offset, uint64_t width) const
        {
            if (hasCall || hasAtomic || !target.privateGlobal ||
                (target.kind != MicroRelocation::Kind::GlobalInitAddress && target.kind != MicroRelocation::Kind::GlobalZeroAddress) ||
                (blockedKinds & (1u << static_cast<uint32_t>(target.kind))))
                return false;
            const uint64_t lo = target.targetAddress + offset;
            const uint64_t hi = lo + width;
            if (lo < target.targetAddress || hi < lo)
                return false;
            return std::ranges::none_of(writes, [&](const Write& write) { return write.kind == target.kind && lo < write.hi && write.lo < hi; });
        }
    };

    // A private global cannot alias an arbitrary pointer store. Direct writes
    // still overlap by byte range, and a materialized global address makes its
    // segment opaque here. Calls are excluded across the entire function, so a
    // back edge cannot bring an unexamined callee mutation to a later load.
    PrivateGlobalFacts collectPrivateGlobalFacts(const MicroPassContext& context, const RefPointerMap<MicroInstrRef, const MicroRelocation>& relocations)
    {
        PrivateGlobalFacts result;
        for (auto it = context.instructions->view().begin(), end = context.instructions->view().end(); it != end; ++it)
        {
            const auto& info = MicroInstr::info(it->op);
            if (info.flags.has(MicroInstrFlagsE::IsCallInstruction))
            {
                result.hasCall = true;
                return result;
            }
            const auto* ops = it->ops(*context.operands);
            if (MicroPassHelpers::isAtomicOrdering(*it, ops))
            {
                result.hasAtomic = true;
                return result;
            }
            if (info.flags.has(MicroInstrFlagsE::WritesMemory) && ops &&
                info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) &&
                ops[info.memBaseOperandIndex].reg.isInstructionPointer() && !relocations.find(it.current))
            {
                // An unbound RIP write blocks both global segments. No later
                // call or relocation can make any target safe to preserve.
                result.blockedKinds = ~0u;
                return result;
            }
        }
        for (const MicroRelocation& relocation : context.builder->codeRelocations())
        {
            if (relocation.kind != MicroRelocation::Kind::GlobalInitAddress && relocation.kind != MicroRelocation::Kind::GlobalZeroAddress)
                continue;
            if (relocation.instructionRef.isInvalid())
                continue;
            const MicroInstr* inst = context.instructions->ptr(relocation.instructionRef);
            if (!inst)
                continue;
            const uint32_t              kind = 1u << static_cast<uint32_t>(relocation.kind);
            const auto&                 info = MicroInstr::info(inst->op);
            const auto*                 ops  = inst->ops(*context.operands);
            MicroPassHelpers::AmcLayout layout;
            if (!ops || relocation.form != MicroRelocation::Form::Relative32 ||
                !info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) || !ops[info.memBaseOperandIndex].reg.isInstructionPointer() ||
                (!MicroPassHelpers::instructionReadsMemory(*inst) && !info.flags.has(MicroInstrFlagsE::WritesMemory)) ||
                MicroPassHelpers::amcLayoutFor(layout, inst->op))
            {
                result.blockedKinds |= kind;
                continue;
            }
            if (!info.flags.has(MicroInstrFlagsE::WritesMemory))
                continue;
            uint64_t width = std::max<uint64_t>(info.fixedMemoryBytes, info.flags.has(MicroInstrFlagsE::Fixed128BitOperands) ? 16 : 0);
            for (uint32_t operand = 0; operand < inst->numOperands; ++operand)
                if (info.opBitsMask & (1u << operand))
                    width = std::max<uint64_t>(width, getNumBytes(ops[operand].opBits));
            const uint64_t lo = relocation.targetAddress + ops[info.memOffsetOperandIndex].valueU64;
            const uint64_t hi = lo + width;
            if (!width || lo < relocation.targetAddress || hi < lo)
                result.blockedKinds |= kind;
            else
                result.writes.push_back({relocation.kind, lo, hi});
        }
        return result;
    }

    constexpr uint32_t K_NO_ENTRY = std::numeric_limits<uint32_t>::max();

    struct NumberingEntry
    {
        uint32_t                 next       = K_NO_ENTRY;
        uint32_t                 index      = 0;
        MicroReg                 defReg     = MicroReg::invalid();
        uint32_t                 defValueId = MicroSsaState::K_INVALID_VALUE;
        uint32_t                 epoch      = 0;
        uint32_t                 callCount  = 0;
        MicroInstrOpcode         op         = MicroInstrOpcode::OpBinaryRegImm;
        MicroOpBits              movBits    = MicroOpBits::B64;
        bool                     isCompare  = false; // Reads the cell without keeping it: no register holds it yet.
        SmallVector<uint64_t, 8> key;
    };

    // A high multiply, the expensive half of a division by a constant: worth a copy that
    // keeps its result when the register holding it is overwritten in place before a
    // repeat, as `n % k` and `n / k` lower to the same `mulhi` and then go separate ways.
    bool isPreservableCompute(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        return inst.op == MicroInstrOpcode::OpBinaryRegReg &&
               (ops[3].microOp == MicroOp::MultiplyHighUnsigned || ops[3].microOp == MicroOp::MultiplyHighSigned);
    }

    // A compare of memory with an immediate or a register, by operand slot.
    struct MemoryCompare
    {
        uint8_t memoryFamily = 0;
        uint8_t bitsSlot     = 0;
        uint8_t valueSlot    = 0; // the immediate or the register
        uint8_t offsetSlot   = 0; // the displacement, or the scale followed by the displacement
        uint8_t addressSlot  = 0; // the width of an indexed address
        bool    indexed      = false;
        bool    immediate    = true;
    };

    bool memoryCompareFor(const MicroInstrOpcode op, MemoryCompare& out)
    {
        switch (op)
        {
            case MicroInstrOpcode::CmpMemImm:
                // ops: [0] base, [1] opBits, [2] offset, [3] imm
                out = {.memoryFamily = 0, .bitsSlot = 1, .valueSlot = 3, .offsetSlot = 2};
                return true;

            case MicroInstrOpcode::CmpMemReg:
                // ops: [0] base, [1] reg, [2] opBits, [3] offset
                out = {.memoryFamily = 0, .bitsSlot = 2, .valueSlot = 1, .offsetSlot = 3, .immediate = false};
                return true;

            case MicroInstrOpcode::CmpAmcImm:
                // ops: [0] base, [1] index, [2] opBits, [3] addrBits, [4] mul, [5] add, [6] imm
                out = {.memoryFamily = 1, .bitsSlot = 2, .valueSlot = 6, .offsetSlot = 4, .addressSlot = 3, .indexed = true};
                return true;

            case MicroInstrOpcode::CmpAmcReg:
                // ops: [0] base, [1] index, [2] reg, [3] addrBits, [4] opBits, [5] mul, [6] add
                out = {.memoryFamily = 1, .bitsSlot = 4, .valueSlot = 2, .offsetSlot = 5, .addressSlot = 3, .indexed = true, .immediate = false};
                return true;

            default:
                return false;
        }
    }

    // A load of the cell a compare reads, placed right before it because a later
    // instruction reads the cell again.
    struct PlannedPreload
    {
        MicroInstrRef compareRef = MicroInstrRef::invalid();
        MicroReg      reg        = MicroReg::invalid();
    };

    struct PlannedPreservation
    {
        MicroInstrRef afterRef = MicroInstrRef::invalid();
        MicroReg      source   = MicroReg::invalid();
        MicroReg      kept     = MicroReg::invalid();
        MicroOpBits   bits     = MicroOpBits::B64;
    };

    struct PlannedRewrite
    {
        MicroInstrRef    instRef = MicroInstrRef::invalid();
        MicroInstrOpcode op      = MicroInstrOpcode::LoadRegReg;
        MicroReg         dstReg  = MicroReg::invalid();
        MicroReg         srcReg  = MicroReg::invalid();
        MicroOpBits      movBits = MicroOpBits::B64;
        MicroOpBits      srcBits = MicroOpBits::B64;
    };

    // The values one run has numbered, chained per key hash in the order they were numbered.
    // Every numberable instruction of every sweep lands here, and a node-based map paid an
    // allocation for each new hash and freed them all again at the next run. This table keeps
    // its arrays on the worker, and clearing it moves a stamp.
    class NumberingTable
    {
    public:
        struct Bucket
        {
            uint64_t hash  = 0;
            uint64_t stamp = 0;
            uint32_t head  = K_NO_ENTRY;
            uint32_t tail  = K_NO_ENTRY;
        };

        std::vector<NumberingEntry> entries;

        void clear()
        {
            ++stamp_;
            used_ = 0;
            entries.clear();
        }

        Bucket& bucket(const uint64_t hash)
        {
            if (buckets_.empty())
                buckets_.resize(INITIAL_CAPACITY);
            else if ((used_ + 1) * 4 > buckets_.size() * 3)
                grow();

            size_t index = slotIndex(hash);
            while (buckets_[index].stamp == stamp_)
            {
                if (buckets_[index].hash == hash)
                    return buckets_[index];
                index = (index + 1) & (buckets_.size() - 1);
            }

            ++used_;
            buckets_[index] = {.hash = hash, .stamp = stamp_};
            return buckets_[index];
        }

        void append(Bucket& bucket, NumberingEntry&& entry)
        {
            const auto entryIndex = static_cast<uint32_t>(entries.size());
            entries.push_back(std::move(entry));
            if (bucket.head == K_NO_ENTRY)
                bucket.head = entryIndex;
            else
                entries[bucket.tail].next = entryIndex;
            bucket.tail = entryIndex;
        }

    private:
        static constexpr size_t INITIAL_CAPACITY = 64;

        size_t slotIndex(const uint64_t hash) const { return FlatTable::slotIndex(hash, buckets_.size() - 1); }

        void grow()
        {
            std::vector<Bucket> previous(buckets_.size() * 2);
            previous.swap(buckets_);
            for (const Bucket& bucket : previous)
            {
                if (bucket.stamp != stamp_)
                    continue;
                size_t index = slotIndex(bucket.hash);
                while (buckets_[index].stamp == stamp_)
                    index = (index + 1) & (buckets_.size() - 1);
                buckets_[index] = bucket;
            }
        }

        std::vector<Bucket> buckets_;
        uint64_t            stamp_ = 1;
        size_t              used_  = 0;
    };

    struct NumberingScratch
    {
        FlatKeySet                  frameDerivedRegs;
        FlatKeySet                  immutableBases;
        NumberingTable              table;
        std::vector<PlannedRewrite> rewrites;
        ValueAliases                valueAliases;
        std::vector<uint32_t>       epochAt;

        void reset(const uint32_t instructionCount)
        {
            // The flat tables start empty rather than clear what the largest function left.
            frameDerivedRegs = {};
            immutableBases   = {};
            table.clear();
            rewrites.clear();
            valueAliases = {};
            // The source-order walk writes each entry before a later label
            // reads that instruction's epoch as its predecessor.
            epochAt.resize(instructionCount);
        }
    };

    // What a relocation points at, as key words. Two relocation-bearing loads
    // are the same value exactly when these agree; anything the emitter uses to
    // resolve the target has to appear here or two different addresses could
    // hash together.
    void appendRelocationIdentity(SmallVector<uint64_t, 8>& key, const MicroRelocation& reloc)
    {
        key.push_back(static_cast<uint64_t>(reloc.kind));
        key.push_back(reloc.targetAddress);
        key.push_back(reinterpret_cast<uint64_t>(reloc.targetSymbol));
        key.push_back(reloc.constantRef.get());
        key.push_back(reloc.constantShard);
        key.push_back(reloc.constantOffset);
        key.push_back(reloc.constantCopySize);
    }

    uint64_t hashKey(const SmallVector<uint64_t, 8>& key)
    {
        uint64_t hash = 1469598103934665603ull;
        for (const uint64_t word : key)
        {
            hash ^= word;
            hash *= 1099511628211ull;
        }
        return hash;
    }
}

Result MicroValueNumberingPass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions != nullptr);
    SWC_ASSERT(context.operands != nullptr);

    MicroStorage&        storage  = *context.instructions;
    MicroOperandStorage& operands = *context.operands;
    if (storage.count() == 0)
        return Result::Continue;

    if (!context.builder)
        return Result::Continue;
    const MicroControlFlowGraph& cfg = context.builder->controlFlowGraph();
    if (cfg.hasUnsupportedControlFlowForCfgLiveness() || !cfg.supportsDeadCodeLiveness())
        return Result::Continue;

    const uint32_t n = cfg.instructionCount();
    if (n == 0)
        return Result::Continue;

    const uint32_t entry = MicroPassHelpers::findSingleCfgEntry(cfg);
    if (entry == MicroPassHelpers::MicroDomTree::K_INVALID_NODE)
        return Result::Continue;

    // These CFG checks can reject a function without constructing its SSA.
    std::optional<MicroSsaState> localSsaState;
    MicroSsaState&               ssaScratch = context.ssaState ? *context.ssaState : localSsaState.emplace();
    const MicroSsaState*         ssaState   = MicroSsaState::ensureFor(context, ssaScratch);
    if (!ssaState || !ssaState->isValid())
        return Result::Continue;
    // Every candidate key and rewrite is rooted in an SSA value for a virtual
    // register. Without values, numbering cannot match or rewrite an instruction.
    if (ssaState->values().empty())
        return Result::Continue;

    MicroPassHelpers::MicroDomTree dom;
    bool                           dominatorsReady = false;

    const auto instrRefs = cfg.instructionRefs();

    // Each compiler worker keeps the bucket and vector capacity between
    // functions. Resetting the contents keeps all keys local to this run.
    thread_local NumberingScratch scratch;
    scratch.reset(n);
    auto& frameDerivedRegs = scratch.frameDerivedRegs;
    auto& immutableBases   = scratch.immutableBases;
    auto& table            = scratch.table;
    auto& rewrites         = scratch.rewrites;
    auto& valueAliases     = scratch.valueAliases;
    auto& epochAt          = scratch.epochAt;
    // Filled on the first load that asks; one flat array instead of a node per relocation.
    RefPointerMap<MicroInstrRef, const MicroRelocation> relocationByInstruction;
    std::optional<PrivateGlobalFacts>                   privateGlobalFacts;
    bool                                                relocationsReady      = false;
    bool                                                frameDerivedRegsReady = false;
    bool                                                immutableBasesReady   = !context.builder || context.builder->immutableStorageBases().empty();
    uint32_t                                            callCount             = 0;
    uint32_t                                            memoryEpoch           = 0;
    uint32_t                                            lastEpoch             = 0;

    std::optional<bool> readOnlySelfCalls;

    // The copies that keep an overwritten result for a repeat, by the index of its
    // numbered instruction, and the next free integer register for them.
    FlatKeyMap<MicroReg>             preservedByIndex;
    std::vector<PlannedPreservation> preservations;
    std::vector<PlannedPreload>      preloads;
    uint32_t                         nextIntIndex   = 0;
    uint32_t                         nextFloatIndex = 0;

    const auto relocationOf = [&](const MicroInstrRef ref) {
        if (!relocationsReady)
        {
            // Relocations remain untouched until the queued rewrites are
            // applied after this scan, so all consumers share this snapshot.
            for (const MicroRelocation& reloc : context.builder->codeRelocations())
            {
                if (reloc.instructionRef.isValid())
                    relocationByInstruction.set(reloc.instructionRef, &reloc);
            }
            relocationsReady = true;
        }

        return relocationByInstruction.find(ref);
    };

    // A load or a compare through the frame is mem2reg's.
    const auto isFrameDerived = [&](const MicroReg reg) {
        if (!frameDerivedRegsReady)
        {
            // Rewrites are queued, so even a late first load sees the same
            // whole-function closure, including definitions after the load.
            MicroPassHelpers::collectFrameDerivedRegs(frameDerivedRegs, storage, operands, CallConv::get(context.callConvKind).stackPointer);
            frameDerivedRegsReady = true;
        }

        return frameDerivedRegs.contains(reg.packed);
    };

    const auto indexDominates = [&](const uint32_t from, const uint32_t to) {
        if (!dominatorsReady)
        {
            dom             = MicroPassHelpers::computeInstructionDominators(cfg, entry);
            dominatorsReady = true;
        }

        return dom.dominates(from, to);
    };

    // The register that holds the cell a numbered compare reads, loaded right before it.
    const auto preloadCompare = [&](NumberingEntry& compare) {
        if (!compare.defReg.isValid())
        {
            if (!nextIntIndex)
                MicroPassHelpers::computeNextVirtualRegIndices(context, nextIntIndex, nextFloatIndex);
            compare.defReg = MicroReg::virtualIntReg(nextIntIndex++);
            preloads.push_back({.compareRef = instrRefs[compare.index], .reg = compare.defReg});
            rewrites.push_back({.instRef = instrRefs[compare.index], .op = MicroInstrOpcode::CmpRegImm, .srcReg = compare.defReg, .srcBits = compare.movBits});
        }

        return compare.defReg;
    };

    // A compare takes its bytes from the register an earlier read of the cell left them in,
    // and is numbered under the key of the plain load otherwise.
    const auto visitMemoryCompare = [&](const uint32_t i, const MicroInstrOpcode op, const MicroInstrOperand* ops, const MemoryCompare& shape) {
        const MicroInstrRef instRef = instrRefs[i];
        if (!ops || (shape.immediate && ops[shape.valueSlot].hasWideImmediateValue()) || !isNumberableReg(ops[0].reg) || relocationOf(instRef) || isFrameDerived(ops[0].reg))
            return;
        if (shape.indexed && (!isNumberableReg(ops[1].reg) || ops[shape.addressSlot].opBits != MicroOpBits::B64 || isFrameDerived(ops[1].reg)))
            return;

        SmallVector<uint64_t, 8> key;
        key.push_back(K_MEMORY_KEY_BASE + shape.memoryFamily);
        key.push_back(0);
        for (uint32_t slot = 0; slot < (shape.indexed ? 2u : 1u); ++slot)
        {
            const uint32_t valueId = canonicalUseValue(*ssaState, operands, valueAliases, ops[slot].reg, instRef, MicroOpBits::B64);
            if (valueId == MicroSsaState::K_INVALID_VALUE)
                return;
            key.push_back(valueId);
        }

        const MicroOpBits bits = ops[shape.bitsSlot].opBits;
        key.push_back(ops[shape.offsetSlot].valueU64);
        if (shape.indexed)
            key.push_back(ops[shape.offsetSlot + 1].valueU64);
        key.push_back(static_cast<uint64_t>(bits));

        NumberingTable::Bucket& bucket = table.bucket(hashKey(key));
        for (uint32_t candIndex = bucket.head; candIndex != K_NO_ENTRY; candIndex = table.entries[candIndex].next)
        {
            NumberingEntry& cand = table.entries[candIndex];
            if (cand.epoch != memoryEpoch || cand.key.size() != key.size() || !std::equal(cand.key.begin(), cand.key.end(), key.begin()) ||
                !indexDominates(cand.index, i))
                continue;

            MicroReg    source      = cand.defReg;
            MicroOpBits compareBits = bits;
            if (cand.isCompare)
                source = preloadCompare(cand);
            else if (ssaState->reachingValueId(cand.defReg, instRef) != cand.defValueId)
                continue;
            else if (shape.immediate && (cand.op == MicroInstrOpcode::LoadZeroExtRegMem || cand.op == MicroInstrOpcode::LoadZeroExtAmcRegMem) &&
                     MicroPassHelpers::areCpuFlagsReadOnlyUnsigned(storage, operands, instRef, context.builder))
            {
                // A zero extension orders like its bytes: at its own width, the compare is one
                // bound of a range with the others of the register.
                compareBits = cand.movBits;
            }
            rewrites.push_back({.instRef = instRef, .op = MicroInstrOpcode::CmpRegImm, .srcReg = source, .srcBits = compareBits});
            return;
        }

        NumberingEntry numbered;
        numbered.index     = i;
        numbered.epoch     = memoryEpoch;
        numbered.callCount = callCount;
        numbered.op        = op;
        numbered.movBits   = bits;
        numbered.isCompare = true;
        numbered.key       = std::move(key);
        table.append(bucket, std::move(numbered));
    };

    // The epoch the label at index `i` resumes: the one all its predecessors end in, when
    // the walk has already met them. A back edge comes from a line not walked yet.
    const auto resumesEpoch = [&](const uint32_t i, uint32_t& outEpoch) {
        const auto& predecessors = cfg.predecessors(i);
        if (predecessors.empty())
            return false;
        for (const uint32_t predecessor : predecessors)
        {
            if (predecessor >= i || epochAt[predecessor] != epochAt[predecessors[0]])
                return false;
        }

        outEpoch = epochAt[predecessors[0]];
        return true;
    };

    // The epoch in force at each instruction. Epochs are never reused: a label
    // that resumes one shares it only with lines reached from where it opened.
    for (uint32_t i = 0; i < n; ++i)
    {
        const MicroInstrRef instRef = instrRefs[i];
        const MicroInstr*   inst    = storage.ptr(instRef);
        if (!inst)
        {
            epochAt[i] = 0;
            continue;
        }

        uint32_t resumed = 0;
        if (inst->op == MicroInstrOpcode::Label && resumesEpoch(i, resumed))
            memoryEpoch = resumed;
        else if (advancesMemoryEpoch(*inst))
        {
            const bool localCall = inst->op == MicroInstrOpcode::CallLocal;
            // The proof scans relocations and the body. Only a local call can
            // consume it, and queued rewrites leave that body unchanged.
            if (localCall && !readOnlySelfCalls)
                readOnlySelfCalls = selfCallsOnlyReadMemory(context);
            if (!localCall || !*readOnlySelfCalls)
                memoryEpoch = ++lastEpoch;
        }
        epochAt[i] = memoryEpoch;
        if (MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::IsCallInstruction))
            ++callCount;

        if (MemoryCompare compare; memoryCompareFor(inst->op, compare))
        {
            visitMemoryCompare(i, inst->op, inst->ops(operands), compare);
            continue;
        }

        const NumberingShape* shapePtr = cachedNumberingShapeFor(inst->op);
        if (!shapePtr)
            continue;
        const NumberingShape& shape = *shapePtr;

        const MicroInstrDef& info = MicroInstr::info(inst->op);
        if (info.flags.has(MicroInstrFlagsE::UsesCpuFlags))
            continue;

        const MicroInstrOperand* ops = inst->ops(operands);
        if (!ops)
            continue;

        // The SHA round reads message words from XMM0, which the explicit
        // operands cannot describe in this value numbering key.
        if (inst->op == MicroInstrOpcode::OpBinaryRegReg && ops[info.microOpIndex].microOp == MicroOp::VecSha256Rounds2)
            continue;

        const MicroReg dstReg = ops[0].reg;
        if (!isNumberableReg(dstReg))
            continue;

        // Integer immediates and positive float zero are cheap to recreate.
        // Sharing them would add live registers without removing a load, so
        // they are numbered but never rewritten, like the broadcast seed: two
        // registers loaded with one immediate are still one value to what
        // consumes them.
        const bool cheapToRecreate = inst->op == MicroInstrOpcode::LoadRegImm &&
                                     (!dstReg.isVirtualFloat() ||
                                      (ops[1].opBits != MicroOpBits::B32 && ops[1].opBits != MicroOpBits::B64) ||
                                      ops[2].isImmediateZero());
        const bool aliasOnly = cheapToRecreate || shape.crossFileMove;

        if (shape.crossFileMove && (!dstReg.isVirtualFloat() || ops[1].reg.isVirtualFloat()))
            continue;
        if (shape.packedOnly && !dstReg.isVirtualFloat())
            continue;

        // A >64-bit immediate would need extra key words; too rare to matter.
        if (shape.hasImmediate && ops[shape.immediateSlot].valueInt.bitWidth() > 64)
            continue;

        if (shape.addrBitsSlot != K_NO_SLOT && ops[shape.addrBitsSlot].opBits != MicroOpBits::B64)
            continue;

        if (inst->op == MicroInstrOpcode::OpBinaryRegMem &&
            (ops[3].microOp != MicroOp::FloatXor ||
             (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64) ||
             !ops[1].reg.isInstructionPointer()))
            continue;

        const MicroRelocation* instReloc = nullptr;
        if (shape.readsMemory || shape.keyedByRelocationToo)
            instReloc = relocationOf(instRef);

        if (inst->op == MicroInstrOpcode::OpBinaryRegMem)
        {
            if (!instReloc || instReloc->kind != MicroRelocation::Kind::ConstantAddress ||
                instReloc->form != MicroRelocation::Form::Relative32)
                continue;
        }

        // A RIP-relative load names its cell through the relocation, rather
        // than through an SSA base. Keep other physical bases opaque.
        const bool ripLoad = instReloc && inst->op == MicroInstrOpcode::LoadRegMem &&
                             ops[1].reg.isInstructionPointer() && instReloc->form == MicroRelocation::Form::Relative32;
        const bool constantPoolLoad = ripLoad && instReloc->kind == MicroRelocation::Kind::ConstantAddress;
        if (shape.readsMemory && instReloc && !ripLoad)
            continue;
        if (shape.readsMemory && !ripLoad && !isNumberableReg(ops[shape.useSlots[0]].reg))
            continue;

        if (shape.readsMemory && !ripLoad && isFrameDerived(ops[shape.useSlots[0]].reg))
            continue;

        const MicroOpBits movBits = ops[shape.movBitsSlot].opBits;
        const MicroOpBits useBits = shape.readsMemory ? MicroOpBits::B64 : movBits;
        const MicroOpBits srcBits = shape.readsMemory ? ops[shape.srcBitsSlot].opBits : movBits;

        // `[r + d]` through `r = &[b + i * s + k]` reads the cell `[b + i * s + k + d]` names:
        // the check loop of `qsort` loads `g_A[i]` once directly and once through the
        // address it kept for the branch behind `i > 0`. Keyed as the indexed load, the
        // second read becomes a copy of the first.
        MicroInstrOpcode  keyOp  = inst->op;
        const MicroInstr* viaLea = nullptr;
        MicroInstrRef     leaRef = MicroInstrRef::invalid();
        if (inst->op == MicroInstrOpcode::LoadRegMem && !ripLoad && !instReloc)
        {
            const MicroSsaState::ReachingDef baseDef = ssaState->reachingDef(ops[1].reg, instRef);
            if (baseDef.isInstruction(MicroInstrOpcode::LoadAddrAmcRegMem) &&
                !relocationByInstruction.find(baseDef.instRef))
            {
                const MicroInstrOperand* leaOps = baseDef.inst->ops(operands);
                if (leaOps && leaOps[0].reg == ops[1].reg && leaOps[3].opBits == MicroOpBits::B64 && leaOps[4].opBits == MicroOpBits::B64 &&
                    isNumberableReg(leaOps[1].reg) && isNumberableReg(leaOps[2].reg) &&
                    !frameDerivedRegs.contains(leaOps[1].reg.packed) && !frameDerivedRegs.contains(leaOps[2].reg.packed))
                {
                    viaLea = baseDef.inst;
                    leaRef = baseDef.instRef;
                    keyOp  = MicroInstrOpcode::LoadAmcRegMem;
                }
            }
        }

        SmallVector<uint64_t, 8> key;
        key.push_back(shape.readsMemory ? K_MEMORY_KEY_BASE + (viaLea ? 1 : shape.memoryFamily) : static_cast<uint64_t>(inst->op));

        // The same bits in an integer register and in a vector register are
        // two values: the move between the files is what the peephole folds
        // an immediate into, and a copy in its place would bring it back.
        key.push_back(dstReg.isVirtualFloat() ? 1 : 0);

        bool usable = true;
        if (viaLea)
        {
            const MicroInstrOperand* leaOps = viaLea->ops(operands);
            for (const uint8_t slot : {static_cast<uint8_t>(1), static_cast<uint8_t>(2)})
            {
                const uint32_t valueId = canonicalUseValue(*ssaState, operands, valueAliases, leaOps[slot].reg, leaRef, MicroOpBits::B64);
                if (valueId == MicroSsaState::K_INVALID_VALUE)
                {
                    usable = false;
                    break;
                }
                key.push_back(valueId);
            }
            if (!usable)
                continue;
            key.push_back(leaOps[5].valueU64);
            key.push_back(leaOps[6].valueU64 + ops[3].valueU64);
            key.push_back(static_cast<uint64_t>(srcBits));
        }
        else if (shape.dstIsAlsoUse)
        {
            const uint32_t valueId = canonicalUseValue(*ssaState, operands, valueAliases, dstReg, instRef, movBits);
            usable                 = valueId != MicroSsaState::K_INVALID_VALUE;
            key.push_back(valueId);
        }
        for (const uint8_t slot : shape.useSlots)
        {
            if (viaLea)
                break;
            if (ripLoad && slot == shape.useSlots[0])
                continue;
            const MicroReg useReg = ops[slot].reg;

            // `&[index*scale + d]`, the address of an element a scale past eight splits into: its
            // missing base is a constant of the key, not an operand to track. The same address
            // built for each field and each array of one element shares one register.
            if (inst->op == MicroInstrOpcode::LoadAddrAmcRegMem && slot == 1 && useReg.isNoBase())
            {
                key.push_back(K_NO_BASE_KEY);
                continue;
            }

            if (!isNumberableReg(useReg))
            {
                usable = false;
                break;
            }
            const uint32_t valueId = canonicalUseValue(*ssaState, operands, valueAliases, useReg, instRef, useBits);
            if (valueId == MicroSsaState::K_INVALID_VALUE)
            {
                usable = false;
                break;
            }
            key.push_back(valueId);
        }
        if (!usable)
            continue;

        if (!viaLea)
        {
            for (const uint8_t slot : shape.rawSlots)
                key.push_back(ops[slot].valueU64);
            if (shape.readsMemory)
                key.push_back(static_cast<uint64_t>(srcBits));
        }
        if (ripLoad)
        {
            key.push_back(K_RELOCATED_MEMORY_KEY);
            appendRelocationIdentity(key, *instReloc);
        }
        if (shape.hasImmediate)
            key.push_back(ops[shape.immediateSlot].valueU64);
        if (shape.keyedByRelocationToo)
        {
            if (!instReloc)
                continue;
            appendRelocationIdentity(key, *instReloc);
        }

        uint32_t myValueId = MicroSsaState::K_INVALID_VALUE;
        if (!ssaState->defValue(dstReg, instRef, myValueId))
            continue;

        NumberingTable::Bucket& bucket = table.bucket(hashKey(key));

        bool replaced           = false;
        bool immutableLoad      = false;
        bool immutableLoadReady = false;
        for (uint32_t candIndex = bucket.head; candIndex != K_NO_ENTRY; candIndex = table.entries[candIndex].next)
        {
            NumberingEntry& cand = table.entries[candIndex];
            if (cand.key.size() != key.size() || !std::equal(cand.key.begin(), cand.key.end(), key.begin()))
                continue;
            if (cand.isCompare)
            {
                // The compare that dominates this load can load the cell for both.
                if (cand.epoch != memoryEpoch || !indexDominates(cand.index, i))
                    continue;

                const MicroReg  source  = preloadCompare(cand);
                const bool      extends = shape.extension != LoadExtension::None;
                PlannedRewrite& rewrite = rewrites.emplace_back();
                rewrite.instRef         = instRef;
                rewrite.op              = !extends                                 ? MicroInstrOpcode::LoadRegReg
                                          : shape.extension == LoadExtension::Zero ? MicroInstrOpcode::LoadZeroExtRegReg
                                                                                   : MicroInstrOpcode::LoadSignedExtRegReg;
                rewrite.dstReg          = dstReg;
                rewrite.srcBits         = srcBits;
                rewrite.movBits         = extends ? movBits : srcBits;
                rewrite.srcReg          = source;
                replaced                = true;
                break;
            }
            // An index product kept across a call needs a saved register or a spill; its
            // address is one lea to rebuild from the index, which is already kept.
            if (inst->op == MicroInstrOpcode::LoadAddrAmcRegMem && ops[1].reg.isNoBase() && cand.callCount != callCount)
                continue;
            if (shape.readsMemory && !constantPoolLoad && cand.epoch != memoryEpoch)
            {
                if (cand.callCount != callCount)
                    continue;
                // Only a matching load across memory epochs needs an
                // immutability proof. Ordinary reads and same-epoch matches
                // never need either whole-function analysis.
                if (!immutableLoadReady)
                {
                    if (ripLoad && instReloc->privateGlobal)
                    {
                        if (!privateGlobalFacts)
                            privateGlobalFacts = collectPrivateGlobalFacts(context, relocationByInstruction);
                        immutableLoad = privateGlobalFacts->preserves(*instReloc, ops[3].valueU64, getNumBytes(ops[2].opBits));
                    }
                    else if (!ripLoad)
                    {
                        if (!immutableBasesReady)
                        {
                            MicroPassHelpers::collectImmutableStorageBases(immutableBases, context);
                            immutableBasesReady = true;
                        }
                        immutableLoad = immutableBases.contains(ops[shape.useSlots[0]].reg.packed);
                    }
                    immutableLoadReady = true;
                }
                if (!immutableLoad)
                    continue;
            }
            // The SSA rename walk already describes the entry's dominator
            // subtrees. Only an unusual nonzero entry needs its own tree.
            if (entry == 0)
            {
                if (!ssaState->definitionDominates(cand.defValueId, instRef))
                    continue;
            }
            else
            {
                if (!indexDominates(cand.index, i))
                    continue;
            }

            // Two loads of one cell are the same value only when they widen it
            // the same way; otherwise the earlier result still holds the bytes
            // in its low bits, and the later load becomes the extension it was.
            const bool sameResult = !shape.readsMemory || (cand.op == keyOp && cand.movBits == movBits);

            // The two results are the same value from here on, whether or not
            // the rewrite below is possible; later keys resolve through this.
            if (sameResult)
                valueAliases.emplace(myValueId, cand.defValueId);
            if (aliasOnly)
                break;

            // The earlier result must still be what its register holds here, or be worth
            // keeping in a register of its own.
            const uint32_t reachingId  = ssaState->reachingValueId(cand.defReg, instRef);
            const bool     overwritten = reachingId == MicroSsaState::K_INVALID_VALUE || reachingId != cand.defValueId;
            if (overwritten && (!sameResult || !isPreservableCompute(*inst, ops) || !cand.defReg.isVirtualInt()))
                continue;

            // Replacing a flag-defining compute with a copy removes its flags
            // definition outright, so no reader may observe them: redefined
            // before any control-flow boundary, or, past one, dead on every
            // path the control flow graph follows. `byte - '0'` tested and then
            // accumulated by a digit loop reaches the back edge before the
            // next compare.
            if (MicroPassHelpers::instructionActuallyDefinesCpuFlags(*inst, ops) &&
                !MicroPassHelpers::areCpuFlagsRedefinedBeforeBoundary(storage, operands, instRef) &&
                !MicroPassHelpers::areCpuFlagsDeadAfter(storage, operands, instRef, context.builder))
                break;

            // Same result: a plain copy of it. A plain load of bytes an earlier
            // load already holds: a copy of just those bytes. An extending
            // load of them: the same extension, applied to the earlier register.
            MicroReg source = cand.defReg;
            if (overwritten)
            {
                MicroReg& kept = preservedByIndex.getOrInsert(cand.index);
                if (!kept.isValid())
                {
                    if (!nextIntIndex)
                        MicroPassHelpers::computeNextVirtualRegIndices(context, nextIntIndex, nextFloatIndex);
                    kept = MicroReg::virtualIntReg(nextIntIndex++);
                    preservations.push_back({.afterRef = instrRefs[cand.index], .source = cand.defReg, .kept = kept, .bits = cand.movBits});
                }
                source = kept;
            }

            PlannedRewrite& rewrite = rewrites.emplace_back();
            rewrite.instRef         = instRef;
            rewrite.dstReg          = dstReg;
            rewrite.srcReg          = source;
            rewrite.srcBits         = srcBits;
            if (sameResult)
            {
                rewrite.op      = MicroInstrOpcode::LoadRegReg;
                rewrite.movBits = cand.movBits;
            }
            else if (shape.extension == LoadExtension::None)
            {
                rewrite.op      = MicroInstrOpcode::LoadRegReg;
                rewrite.movBits = srcBits;
            }
            else
            {
                rewrite.op      = shape.extension == LoadExtension::Zero ? MicroInstrOpcode::LoadZeroExtRegReg : MicroInstrOpcode::LoadSignedExtRegReg;
                rewrite.movBits = movBits;
            }
            replaced = true;
            break;
        }

        if (!replaced)
        {
            NumberingEntry numbered;
            numbered.index      = i;
            numbered.defReg     = dstReg;
            numbered.defValueId = myValueId;
            numbered.epoch      = memoryEpoch;
            numbered.callCount  = callCount;
            numbered.op         = keyOp;
            numbered.movBits    = movBits;
            numbered.key        = std::move(key);
            table.append(bucket, std::move(numbered));
        }
    }

    if (rewrites.empty())
        return Result::Continue;

    // The cells read again go to a register right before the compare that reads them first.
    for (const PlannedPreload& preload : preloads)
    {
        const MicroInstr* compare = storage.ptr(preload.compareRef);
        MemoryCompare     shape;
        const bool        known = memoryCompareFor(compare->op, shape);
        SWC_ASSERT(known);
        const MicroInstrOperand*         ops = compare->ops(operands);
        std::array<MicroInstrOperand, 7> load;
        load[0].reg = preload.reg;
        load[1]     = ops[0];
        if (shape.indexed)
        {
            load[2] = ops[1];
            load[3] = ops[shape.bitsSlot];
            load[4] = ops[shape.addressSlot];
            load[5] = ops[shape.offsetSlot];
            load[6] = ops[shape.offsetSlot + 1];
            storage.insertDerivedBefore(operands, preload.compareRef, MicroInstrOpcode::LoadAmcRegMem, load);
        }
        else
        {
            load[2] = ops[shape.bitsSlot];
            load[3] = ops[shape.offsetSlot];
            storage.insertDerivedBefore(operands, preload.compareRef, MicroInstrOpcode::LoadRegMem, std::span<const MicroInstrOperand>(load.data(), 4));
        }
    }

    for (const PlannedRewrite& rewrite : rewrites)
    {
        MicroInstr* inst = storage.ptr(rewrite.instRef);
        if (!inst)
            continue;
        MicroInstrOperand* ops = inst->ops(operands);
        if (!ops)
            continue;

        // A rewritten instruction no longer carries the address the relocation
        // was going to patch. Leaving the relocation attached would have the
        // emitter bind it to whatever the copy encodes.
        if (relocationByInstruction.find(rewrite.instRef))
            context.builder->invalidateRelocationForInstruction(rewrite.instRef);

        if (rewrite.op == MicroInstrOpcode::CmpRegImm)
        {
            MemoryCompare compare;
            const bool    known = memoryCompareFor(inst->op, compare);
            SWC_ASSERT(known);
            if (!compare.immediate)
            {
                const MicroReg value = ops[compare.valueSlot].reg;
                inst->op             = MicroInstrOpcode::CmpRegReg;
                inst->numOperands    = 3;
                ops[0].reg           = rewrite.srcReg;
                ops[1].reg           = value;
                ops[2].opBits        = rewrite.srcBits;
                continue;
            }

            const uint64_t value = ops[compare.valueSlot].valueU64 & getBitsMask(ops[compare.bitsSlot].opBits);
            inst->op             = MicroInstrOpcode::CmpRegImm;
            inst->numOperands    = 3;
            ops[0].reg           = rewrite.srcReg;
            ops[1].opBits        = rewrite.srcBits;
            ops[2].setImmediateValue(ApInt(value, getNumBits(rewrite.srcBits)));
            continue;
        }

        inst->op      = rewrite.op;
        ops[0].reg    = rewrite.dstReg;
        ops[1].reg    = rewrite.srcReg;
        ops[2].opBits = rewrite.movBits;
        if (rewrite.op == MicroInstrOpcode::LoadRegReg)
        {
            inst->numOperands = 3;
        }
        else
        {
            // LoadZeroExtRegReg / LoadSignedExtRegReg: [dst, src, dstBits, srcBits].
            inst->numOperands = 4;
            ops[3].opBits     = rewrite.srcBits;
        }
    }

    // The kept copies go right after the instruction whose result they keep, before
    // anything overwrites it.
    for (const PlannedPreservation& preservation : preservations)
    {
        auto next = MicroStorage::Iterator{&storage, preservation.afterRef};
        ++next;
        SWC_ASSERT(next.current.isValid());
        const auto copy = MicroOperands::regReg(preservation.kept, preservation.source, preservation.bits);
        storage.insertDerivedBefore(operands, next.current, MicroInstrOpcode::LoadRegReg, copy);
    }
    if (!preservations.empty() || !preloads.empty())
        context.builder->invalidateControlFlowGraph();

    context.passChanged = true;
    return Result::Continue;
}

SWC_END_NAMESPACE();
