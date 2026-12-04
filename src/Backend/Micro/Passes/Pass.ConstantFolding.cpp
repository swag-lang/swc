#include "pch.h"
#include "Backend/Micro/Passes/Pass.ConstantFolding.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroSsaState.h"
#include "Backend/Micro/Passes/Pass.SsaValuePropagation.Internal.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Main/TaskContext.h"
#include "Support/Core/PointerSet.h"
#include "Support/Report/Assert.h"

// Pre-RA constant folding driven by SSA reaching definitions.
//
// Computes a per-value "known constant" lattice as a fixed-point over the SSA
// graph, then rewrites instructions whose inputs are known. Phi joins are
// folded only when every incoming value resolves to the same constant.
//
// Patterns folded:
//   LoadRegImm / ClearReg                : seed values.
//   LoadRegReg with known src            : rewritten to LoadRegImm.
//   OpBinaryRegImm with known lhs        : evaluated, rewritten to LoadRegImm.
//   OpBinaryRegReg with known lhs+rhs    : evaluated, rewritten to LoadRegImm.
//   LoadSignedExt/ZeroExtRegReg of const : extended, rewritten to LoadRegImm.
//   cvtf2f of a constant source (reached
//     through a GP->XMM bitcast)         : bit-pattern converted, rewritten
//                                          to LoadRegImm on the float dest
//                                          (Legalize lowers float-imm load).
//   Load from a constant's address       : the bytes exist at compile time;
//                                          rewritten to LoadRegImm (LLVM's
//                                          ConstantFoldLoadFromConstPtr).
//   Float add/sub/mul/div/sqrt of known
//     operands                           : evaluated in IEEE-754 to the
//                                          LoadRegImm the float dest takes.
//   Float identities (x-0, x*1, x*2...)  : the op is erased, or becomes the
//                                          copy or the `x+x` it stands for.
//
// The propagation step never mutates the IR, so the fixed point is stable.
// Rewrite is a single linear pass; the outer pass-manager loop handles
// re-running and re-building SSA after a change.

SWC_BEGIN_NAMESPACE();

namespace
{
    using KnownValue = MicroSsaKnownValue;

    bool isFloatArithmeticOp(const MicroOp op)
    {
        switch (op)
        {
            case MicroOp::FloatAdd:
            case MicroOp::FloatSubtract:
            case MicroOp::FloatMultiply:
            case MicroOp::FloatDivide:
                return true;
            default:
                return false;
        }
    }

    bool isScalarFloatBits(const MicroOpBits opBits)
    {
        return opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64;
    }

    // IEEE-754 bit patterns of the identity constants, per width.
    uint64_t floatBitsOfOne(const MicroOpBits opBits)
    {
        return opBits == MicroOpBits::B64 ? 0x3FF0000000000000ull : 0x3F800000ull;
    }

    uint64_t floatBitsOfTwo(const MicroOpBits opBits)
    {
        return opBits == MicroOpBits::B64 ? 0x4000000000000000ull : 0x40000000ull;
    }

    uint64_t floatBitsOfNegativeZero(const MicroOpBits opBits)
    {
        return opBits == MicroOpBits::B64 ? 0x8000000000000000ull : 0x80000000ull;
    }

    // Both operands and the result are the low `opBits` of the pattern. A single
    // operation evaluated here rounds exactly as the emitted scalar instruction
    // does: one IEEE-754 operation, round to nearest even, no contraction.
    template<typename T>
    bool evaluateFloatArithmetic(T& outResult, const MicroOp op, const T lhs, const T rhs)
    {
        switch (op)
        {
            case MicroOp::FloatAdd:
                outResult = lhs + rhs;
                return true;
            case MicroOp::FloatSubtract:
                outResult = lhs - rhs;
                return true;
            case MicroOp::FloatMultiply:
                outResult = lhs * rhs;
                return true;
            case MicroOp::FloatDivide:
                outResult = lhs / rhs;
                return true;
            case MicroOp::FloatSqrt:
                outResult = std::sqrt(rhs);
                return true;
            default:
                return false;
        }
    }

    bool evaluateFloatBits(uint64_t& outBits, const MicroOp op, const uint64_t lhsBits, const uint64_t rhsBits, const MicroOpBits opBits)
    {
        if (opBits == MicroOpBits::B64)
        {
            double lhs = 0.0;
            double rhs = 0.0;
            std::memcpy(&lhs, &lhsBits, sizeof(lhs));
            std::memcpy(&rhs, &rhsBits, sizeof(rhs));
            double result = 0.0;
            if (!evaluateFloatArithmetic(result, op, lhs, rhs))
                return false;
            std::memcpy(&outBits, &result, sizeof(result));
            return true;
        }

        if (opBits == MicroOpBits::B32)
        {
            const auto lhsLow = static_cast<uint32_t>(lhsBits);
            const auto rhsLow = static_cast<uint32_t>(rhsBits);
            float      lhs    = 0.0f;
            float      rhs    = 0.0f;
            std::memcpy(&lhs, &lhsLow, sizeof(lhs));
            std::memcpy(&rhs, &rhsLow, sizeof(rhs));
            float result = 0.0f;
            if (!evaluateFloatArithmetic(result, op, lhs, rhs))
                return false;
            uint32_t resultBits = 0;
            std::memcpy(&resultBits, &result, sizeof(result));
            outBits = resultBits;
            return true;
        }

        return false;
    }

    // Loads through the address of a constant. The relocation of a
    // LoadRegPtrReloc carries the address the JIT itself patches in, so the
    // bytes behind it are readable now; the read is bounded to the allocation
    // that owns the address and refused where the payload carries relocations
    // (a pointer field's compile-time bytes are not its runtime value). The
    // address flows through the few pure forms the sweep leaves between the
    // materialization and the load: copies, `lea [base + K]`, `add/sub K`.
    struct ConstantMemoryContext
    {
        const MicroSsaState*       ssaState      = nullptr;
        const MicroOperandStorage* operands      = nullptr;
        const TaskContext*         taskContext   = nullptr;
        const MicroBuilder*        addressSource = nullptr;
        FlatKeyMap<uint64_t>       constantAddressByInstruction;
    };

    using MicroOptimizationLimits::ConstantFolding::K_MAX_ADDRESS_CHAIN_DEPTH;

    struct ConstantAddress
    {
        uint64_t address = 0;
        uint64_t origin  = 0;
    };

    bool resolveConstantAddress(ConstantAddress& outAddress, const ConstantMemoryContext& context, const MicroReg reg, const MicroInstrRef atInstRef, const uint32_t depth)
    {
        if (!depth || !reg.isVirtualInt())
            return false;

        const MicroSsaState::ReachingDef def = context.ssaState->reachingDef(reg, atInstRef);
        if (!def.valid() || def.isPhi || !def.instRef.isValid())
            return false;

        const MicroInstr* inst = def.inst;
        if (!inst)
            return false;
        const MicroInstrOperand* ops = inst->ops(*context.operands);
        if (!ops || ops[0].reg != reg)
            return false;

        switch (inst->op)
        {
            case MicroInstrOpcode::LoadRegPtrReloc:
            {
                const uint64_t* found = context.constantAddressByInstruction.find(def.instRef.get());
                if (!found)
                    return false;
                outAddress = {*found, *found};
                return true;
            }

            case MicroInstrOpcode::LoadRegReg:
                if (ops[2].opBits != MicroOpBits::B64)
                    return false;
                return resolveConstantAddress(outAddress, context, ops[1].reg, def.instRef, depth - 1);

            case MicroInstrOpcode::LoadAddrRegMem:
            {
                if (ops[2].opBits != MicroOpBits::B64)
                    return false;
                ConstantAddress base;
                if (!resolveConstantAddress(base, context, ops[1].reg, def.instRef, depth - 1))
                    return false;
                outAddress = {base.address + ops[3].valueU64, base.origin};
                return true;
            }

            case MicroInstrOpcode::OpBinaryRegImm:
            {
                if (ops[1].opBits != MicroOpBits::B64 || (ops[2].microOp != MicroOp::Add && ops[2].microOp != MicroOp::Subtract))
                    return false;
                ConstantAddress base;
                if (!resolveConstantAddress(base, context, reg, def.instRef, depth - 1))
                    return false;
                const uint64_t value = ops[2].microOp == MicroOp::Add ? base.address + ops[3].valueU64 : base.address - ops[3].valueU64;
                outAddress           = {value, base.origin};
                return true;
            }

            default:
                return false;
        }
    }

    bool findConstantAllocation(DataSegmentRef& outSource, DataSegmentAllocation& outAllocation, const TaskContext& ctx, const ConstantAddress& address, uint32_t width)
    {
        if (!ctx.cstMgr().resolveDataSegmentRef(outSource, reinterpret_cast<const void*>(address.origin)))
            return false;

        const DataSegment& segment = ctx.cstMgr().shardDataSegment(outSource.shardIndex);
        if (!segment.findAllocation(outAllocation, outSource.offset))
            return false;

        const uint64_t allocationAddress = address.origin - (outSource.offset - outAllocation.offset);
        if (address.address < allocationAddress)
            return false;
        const uint64_t interior = address.address - allocationAddress;
        if (interior >= outAllocation.size || width > outAllocation.size - interior)
            return false;

        outSource.offset = outAllocation.offset + static_cast<uint32_t>(interior);
        return true;
    }

    bool canReadConstantRange(const TaskContext& ctx, const ConstantAddress& address, uint32_t width)
    {
        DataSegmentRef        source;
        DataSegmentAllocation allocation;
        if (!findConstantAllocation(source, allocation, ctx, address, width))
            return false;

        // The index stores slot starts. Reject a read into the tail of a
        // pointer slot even when its start precedes the requested range.
        const DataSegment& segment    = ctx.cstMgr().shardDataSegment(source.shardIndex);
        const uint32_t     lookBehind = std::min<uint32_t>(sizeof(uint64_t) - 1, source.offset - allocation.offset);
        return !segment.hasRelocations(source.offset - lookBehind, width + lookBehind);
    }

    bool readConstantBytes(uint64_t& outBits, const TaskContext& taskContext, const ConstantAddress& address, const uint32_t byteWidth)
    {
        SWC_ASSERT(byteWidth >= 1 && byteWidth <= sizeof(uint64_t));
        if (!canReadConstantRange(taskContext, address, byteWidth))
            return false;

        uint64_t bits = 0;
        std::memcpy(&bits, reinterpret_cast<const void*>(address.address), byteWidth);
        outBits = bits;
        return true;
    }

    bool isZeroVectorConstant(const TaskContext& taskContext, const ConstantAddress& address)
    {
        if (!canReadConstantRange(taskContext, address, 16))
            return false;
        const auto bytes = std::span(reinterpret_cast<const std::byte*>(address.address), 16);
        return std::ranges::all_of(bytes, [](std::byte byte) { return byte == std::byte{0}; });
    }

    void collectConstantAddresses(ConstantMemoryContext& context, const MicroBuilder& builder)
    {
        for (const MicroRelocation& relocation : builder.codeRelocations())
        {
            if (relocation.kind != MicroRelocation::Kind::ConstantAddress || relocation.form != MicroRelocation::Form::Absolute64)
                continue;
            if (!relocation.instructionRef.isValid() || !relocation.targetAddress)
                continue;
            context.constantAddressByInstruction.getOrInsert(relocation.instructionRef.get()) = relocation.targetAddress;
        }
    }

    struct UniformFloatBranchContext
    {
        ConstantMemoryContext&         memory;
        const MicroSsaState&           ssa;
        const std::vector<KnownValue>& values;
        const std::vector<uint8_t>&    flags;
        MicroStorage&                  storage;
        MicroOperandStorage&           operands;
    };

    double decodeScalarFloatBits(const uint64_t value, const MicroOpBits bits)
    {
        return bits == MicroOpBits::B64 ? std::bit_cast<double>(value) : std::bit_cast<float>(static_cast<uint32_t>(value));
    }

    // Every valid index into an immutable allocation can give the same answer
    // even when the loaded value itself is not constant. Resolve that branch
    // without substituting a value for the load's other users.
    bool tryFoldUniformIndexedFloatBranch(const UniformFloatBranchContext& context, const MicroInstrRef jumpRef, const MicroInstr& jump, bool& branchAlways)
    {
        ConstantMemoryContext& memoryContext = context.memory;
        MicroStorage&          storage       = context.storage;
        MicroOperandStorage&   operands      = context.operands;
        if (!memoryContext.taskContext || jump.op != MicroInstrOpcode::JumpCond)
            return false;
        MicroInstrOperand* jumpOps = jump.ops(operands);
        if (!jumpOps || (jumpOps[0].cpuCond != MicroCond::Above && jumpOps[0].cpuCond != MicroCond::BelowOrEqual))
            return false;

        const MicroInstrRef cmpRef = storage.findPreviousInstructionRef(jumpRef);
        const MicroInstr*   cmp    = storage.ptr(cmpRef);
        if (!cmp || cmp->op != MicroInstrOpcode::CmpRegReg)
            return false;
        const MicroInstrOperand* cmpOps = cmp->ops(operands);
        const MicroOpBits        bits   = cmpOps[2].opBits;
        if (!isScalarFloatBits(bits) || !cmpOps[0].reg.isVirtualFloat() || !cmpOps[1].reg.isVirtualFloat())
            return false;

        KnownValue threshold;
        if (!tryGetKnownReachingValue(threshold, context.ssa, context.values, context.flags, cmpOps[1].reg, cmpRef) || threshold.opBits != bits)
            return false;
        const MicroSsaState::ReachingDef valueDef = context.ssa.reachingDef(cmpOps[0].reg, cmpRef);
        if (!valueDef.valid() || valueDef.isPhi || !valueDef.instRef.isValid())
            return false;
        const MicroInstr* load = valueDef.inst;
        if (!load || load->op != MicroInstrOpcode::LoadAmcRegMem)
            return false;
        const MicroInstrOperand* loadOps = load->ops(operands);
        const uint32_t           width   = getNumBits(bits) / 8;
        if (!loadOps || loadOps[0].reg != cmpOps[0].reg || !loadOps[1].reg.isVirtualInt() || loadOps[3].opBits != bits ||
            loadOps[4].opBits != MicroOpBits::B64 || loadOps[5].valueU64 != width || loadOps[6].valueU64 != 0)
            return false;

        if (memoryContext.addressSource)
        {
            collectConstantAddresses(memoryContext, *memoryContext.addressSource);
            memoryContext.addressSource = nullptr;
        }
        if (memoryContext.constantAddressByInstruction.empty())
            return false;
        ConstantAddress address;
        if (!resolveConstantAddress(address, memoryContext, loadOps[1].reg, valueDef.instRef, K_MAX_ADDRESS_CHAIN_DEPTH))
            return false;
        DataSegmentRef        segmentRef;
        DataSegmentAllocation allocation;
        if (!findConstantAllocation(segmentRef, allocation, *memoryContext.taskContext, address, width) ||
            segmentRef.offset != allocation.offset || allocation.size % width)
            return false;
        const DataSegment& segment = memoryContext.taskContext->cstMgr().shardDataSegment(segmentRef.shardIndex);
        using MicroOptimizationLimits::ConstantFolding::K_MAX_UNIFORM_TABLE_ENTRIES;
        const uint32_t count = allocation.size / width;
        if (count > K_MAX_UNIFORM_TABLE_ENTRIES)
            return false;
        // The table is one complete immutable allocation. Validate its whole byte
        // range once instead of resolving and locking the same segment per element.
        if (segment.hasRelocations(allocation.offset, allocation.size))
            return false;

        const double limit = decodeScalarFloatBits(threshold.value, bits);
        const auto*  data  = reinterpret_cast<const std::byte*>(address.address);

        bool allAbove    = true;
        bool allNotAbove = true;
        for (uint32_t i = 0; i < count; ++i)
        {
            uint64_t elementBits = 0;
            std::memcpy(&elementBits, data + static_cast<size_t>(i) * width, width);
            const double element = decodeScalarFloatBits(elementBits, bits);
            const bool   above   = element > limit;
            allAbove &= above;
            allNotAbove &= !above;
            if (!allAbove && !allNotAbove)
                return false;
        }

        branchAlways = jumpOps[0].cpuCond == MicroCond::Above ? allAbove : allNotAbove;
        return true;
    }

    using KnownValueTraits  = MicroSsaKnownValueTraits;
    using KnownValueContext = MicroSsaKnownValueContext;

    // Convert an IEEE-754 bit pattern between f32/f64. On success fills the
    // destination bit pattern and its width; returns false for unsupported
    // source widths.
    bool convertFloatBitPattern(uint64_t& outBits, MicroOpBits& outDstBits, uint64_t value, MicroOpBits srcBits)
    {
        if (srcBits == MicroOpBits::B64)
        {
            double asDouble = 0.0;
            std::memcpy(&asDouble, &value, sizeof(asDouble));
            const auto asFloat = static_cast<float>(asDouble);
            uint32_t   bits    = 0;
            std::memcpy(&bits, &asFloat, sizeof(bits));
            outBits    = bits;
            outDstBits = MicroOpBits::B32;
            return true;
        }
        if (srcBits == MicroOpBits::B32)
        {
            const auto lo      = static_cast<uint32_t>(value);
            float      asFloat = 0.0f;
            std::memcpy(&asFloat, &lo, sizeof(asFloat));
            const auto asDouble = static_cast<double>(asFloat);
            uint64_t   bits     = 0;
            std::memcpy(&bits, &asDouble, sizeof(bits));
            outBits    = bits;
            outDstBits = MicroOpBits::B64;
            return true;
        }
        return false;
    }

    bool tryInferInstructionConstant(KnownValue& outValue, const KnownValueContext& context, const uint32_t, const MicroSsaState::ValueInfo& valueInfo, const std::vector<KnownValue>& knownValues, const std::vector<uint8_t>& knownFlags)
    {
        if (!valueInfo.instRef.isValid())
            return false;

        SWC_ASSERT(context.storage != nullptr);
        SWC_ASSERT(context.operands != nullptr);

        const MicroInstr* inst = context.storage->ptr(valueInfo.instRef);
        if (!inst)
            return false;
        const MicroInstrOperand* ops = inst->ops(*context.operands);
        if (!ops)
            return false;

        switch (inst->op)
        {
            case MicroInstrOpcode::LoadRegImm:
                // Pre-legalize, LoadRegImm can target a float reg directly;
                // we still track the bit pattern so cvtf2f folding can see it.
                if (ops[0].reg != valueInfo.reg || !valueInfo.reg.isVirtual())
                    return false;
                if (getNumBits(ops[1].opBits) > 64 || ops[2].hasWideImmediateValue())
                    return false;
                outValue.value  = ops[2].valueU64 & getBitsMask(ops[1].opBits);
                outValue.opBits = ops[1].opBits;
                return true;

            case MicroInstrOpcode::ClearReg:
                if (ops[0].reg != valueInfo.reg || !valueInfo.reg.isVirtual())
                    return false;
                outValue.value  = 0;
                outValue.opBits = ops[1].opBits;
                return true;

            case MicroInstrOpcode::LoadRegReg:
            {
                // A reg->reg move (including GP<->XMM) preserves the low
                // `opBits` bits of the source. Narrower moves yield a narrower
                // known value; the lattice records the carried width so later
                // uses (extends, cvtf2f) can reason about it precisely.
                if (ops[0].reg != valueInfo.reg || !valueInfo.reg.isVirtual())
                    return false;

                KnownValue src;
                if (!tryGetKnownReachingValue(src, context, knownValues, knownFlags, ops[1].reg, valueInfo.instRef))
                    return false;

                const MicroOpBits moveBits = ops[2].opBits;
                if (!src.covers(moveBits, ops[1].reg))
                    return false;
                outValue.value  = src.value & getBitsMask(moveBits);
                outValue.opBits = moveBits;
                return true;
            }

            case MicroInstrOpcode::OpBinaryRegImm:
            {
                if (ops[0].reg != valueInfo.reg || !valueInfo.reg.isVirtualInt())
                    return false;

                KnownValue inputValue;
                if (!tryGetKnownReachingValue(inputValue, context, knownValues, knownFlags, ops[0].reg, valueInfo.instRef))
                    return false;

                if (!inputValue.covers(ops[1].opBits, ops[0].reg))
                    return false;
                uint64_t   foldedValue = 0;
                const auto status      = MicroPassHelpers::foldBinaryImmediate(foldedValue, inputValue.value, ops[3].valueU64, ops[2].microOp, ops[1].opBits);
                if (status != Math::FoldStatus::Ok)
                    return false;

                outValue.value  = foldedValue;
                outValue.opBits = ops[1].opBits;
                return true;
            }

            case MicroInstrOpcode::OpBinaryRegReg:
            {
                if (ops[0].reg != valueInfo.reg)
                    return false;

                // cvtf2f: both operands are float virtual regs. If the source's
                // bit pattern is already known, fold the IEEE-754 conversion.
                if (ops[3].microOp == MicroOp::ConvertFloatToFloat && valueInfo.reg.isVirtualFloat())
                {
                    KnownValue srcValue;
                    if (!tryGetKnownReachingValue(srcValue, context, knownValues, knownFlags, ops[1].reg, valueInfo.instRef))
                        return false;

                    const MicroOpBits srcBits = ops[2].opBits;
                    if (srcValue.opBits != srcBits)
                        return false;

                    uint64_t converted = 0;
                    auto     dstBits   = MicroOpBits::Zero;
                    if (!convertFloatBitPattern(converted, dstBits, srcValue.value, srcBits))
                        return false;

                    outValue.value  = converted;
                    outValue.opBits = dstBits;
                    return true;
                }

                // Scalar float arithmetic of known operands. The square root
                // reads its source only; the two-address forms read the
                // destination's reaching value as their left operand.
                if (valueInfo.reg.isVirtualFloat())
                {
                    const MicroOp     op     = ops[3].microOp;
                    const MicroOpBits opBits = ops[2].opBits;
                    if ((!isFloatArithmeticOp(op) && op != MicroOp::FloatSqrt) || !isScalarFloatBits(opBits) || !ops[1].reg.isVirtualFloat())
                        return false;

                    KnownValue rhs;
                    if (!tryGetKnownReachingValue(rhs, context, knownValues, knownFlags, ops[1].reg, valueInfo.instRef) || rhs.opBits != opBits)
                        return false;
                    KnownValue lhs;
                    if (op != MicroOp::FloatSqrt && (!tryGetKnownReachingValue(lhs, context, knownValues, knownFlags, ops[0].reg, valueInfo.instRef) || lhs.opBits != opBits))
                        return false;

                    uint64_t folded = 0;
                    if (!evaluateFloatBits(folded, op, lhs.value, rhs.value, opBits))
                        return false;
                    outValue.value  = folded;
                    outValue.opBits = opBits;
                    return true;
                }

                if (!valueInfo.reg.isVirtualInt())
                    return false;

                KnownValue lhs;
                KnownValue rhs;
                if (!tryGetKnownReachingValue(lhs, context, knownValues, knownFlags, ops[0].reg, valueInfo.instRef))
                    return false;
                if (!tryGetKnownReachingValue(rhs, context, knownValues, knownFlags, ops[1].reg, valueInfo.instRef))
                    return false;

                const MicroOpBits rhsBits = MicroPassHelpers::isVariableScalarShiftOp(ops[3].microOp) ? MicroOpBits::B8 : ops[2].opBits;
                if (!lhs.covers(ops[2].opBits, ops[0].reg) || !rhs.covers(rhsBits, ops[1].reg))
                    return false;
                uint64_t   foldedValue = 0;
                const auto status      = MicroPassHelpers::foldBinaryImmediate(foldedValue, lhs.value, rhs.value, ops[3].microOp, ops[2].opBits);
                if (status != Math::FoldStatus::Ok)
                    return false;

                outValue.value  = foldedValue;
                outValue.opBits = ops[2].opBits;
                return true;
            }

            // An address computed from a known base is a known value: an
            // unrolled loop's counter steps through a chain of them, which one
            // sweep settles instead of one step per sweep.
            case MicroInstrOpcode::LoadAddrRegMem:
            {
                if (ops[0].reg != valueInfo.reg || !valueInfo.reg.isVirtualInt() || !ops[1].reg.isVirtualInt())
                    return false;

                KnownValue base;
                if (!tryGetKnownReachingValue(base, context, knownValues, knownFlags, ops[1].reg, valueInfo.instRef))
                    return false;

                if (!base.covers(ops[2].opBits, ops[1].reg))
                    return false;
                outValue.value  = (base.value + ops[3].valueU64) & getBitsMask(ops[2].opBits);
                outValue.opBits = ops[2].opBits;
                return true;
            }

            case MicroInstrOpcode::LoadAddrAmcRegMem:
            {
                if (ops[0].reg != valueInfo.reg || !valueInfo.reg.isVirtualInt() || !ops[2].reg.isVirtualInt())
                    return false;
                const MicroOpBits resultBits  = ops[3].opBits;
                const MicroOpBits addressBits = ops[4].opBits;
                if ((resultBits != MicroOpBits::B32 && resultBits != MicroOpBits::B64) ||
                    (addressBits != MicroOpBits::B32 && addressBits != MicroOpBits::B64))
                    return false;
                const uint64_t scale = ops[5].valueU64;
                if (scale != 1 && scale != 2 && scale != 4 && scale != 8)
                    return false;

                // Only the low address/result bits survive. In particular, a
                // 32-bit address wraps before being written to a 64-bit result.
                const MicroOpBits readBits = std::min(resultBits, addressBits);
                KnownValue        base;
                KnownValue        index;
                if (!ops[1].reg.isNoBase() &&
                    (!ops[1].reg.isVirtualInt() || !tryGetKnownReachingValue(base, context, knownValues, knownFlags, ops[1].reg, valueInfo.instRef) || !base.covers(readBits, ops[1].reg)))
                    return false;
                if (!tryGetKnownReachingValue(index, context, knownValues, knownFlags, ops[2].reg, valueInfo.instRef) || !index.covers(readBits, ops[2].reg))
                    return false;

                outValue.value  = (base.value + index.value * scale + ops[6].valueU64) & getBitsMask(readBits);
                outValue.opBits = resultBits;
                return true;
            }

            case MicroInstrOpcode::LoadSignedExtRegReg:
            case MicroInstrOpcode::LoadZeroExtRegReg:
            {
                if (ops[0].reg != valueInfo.reg || !valueInfo.reg.isVirtualInt())
                    return false;

                KnownValue src;
                if (!tryGetKnownReachingValue(src, context, knownValues, knownFlags, ops[1].reg, valueInfo.instRef))
                    return false;

                if (!src.covers(ops[3].opBits, ops[1].reg))
                    return false;
                const bool isSigned = inst->op == MicroInstrOpcode::LoadSignedExtRegReg;
                outValue.value      = MicroPassHelpers::extendImmediateBits(src.value, ops[3].opBits, ops[2].opBits, isSigned);
                outValue.opBits     = ops[2].opBits;
                return true;
            }

            default:
                return false;
        }
    }

    bool tryFoldCopyFromKnown(const MicroSsaState& ssaState, const std::vector<KnownValue>& knownValues, const std::vector<uint8_t>& knownFlags, MicroInstrRef instRef, MicroInstr& inst, MicroInstrOperand* ops)
    {
        if (inst.op != MicroInstrOpcode::LoadRegReg)
            return false;
        if (!ops)
            return false;
        if (!ops[0].reg.isVirtualInt() || !ops[1].reg.isVirtualInt())
            return false;
        if (ops[2].opBits != MicroOpBits::B64)
            return false;

        KnownValue sourceValue;
        if (!tryGetKnownReachingValue(sourceValue, ssaState, knownValues, knownFlags, ops[1].reg, instRef) ||
            !sourceValue.covers(ops[2].opBits, ops[1].reg))
            return false;

        inst.op          = MicroInstrOpcode::LoadRegImm;
        ops[1].opBits    = sourceValue.opBits;
        ops[2].valueU64  = sourceValue.value;
        inst.numOperands = 3;
        return true;
    }

    bool tryFoldAddressFromKnown(const MicroSsaState& ssaState, const std::vector<KnownValue>& knownValues, const std::vector<uint8_t>& knownFlags, MicroInstrRef instRef, MicroInstr& inst, MicroInstrOperand* ops)
    {
        if (!ops || !ops[0].reg.isVirtualInt())
            return false;

        uint32_t valueId = MicroSsaState::K_INVALID_VALUE;
        if (!ssaState.defValue(ops[0].reg, instRef, valueId))
            return false;

        KnownValue resultValue;
        if (!tryGetSsaValue<KnownValue, KnownValueTraits>(resultValue, knownValues, knownFlags, valueId))
            return false;

        // An address computation leaves the flags alone, as a load does.
        const MicroOpBits bits = resultValue.opBits;
        inst.op                = MicroInstrOpcode::LoadRegImm;
        ops[1].opBits          = bits;
        ops[2].setImmediateValue(ApInt(resultValue.value, getNumBits(bits)));
        inst.numOperands = 3;
        return true;
    }

    bool tryFoldBinaryRegImm(const MicroSsaState& ssaState, const MicroPassContext& context, const std::vector<KnownValue>& knownValues, const std::vector<uint8_t>& knownFlags, MicroInstrRef instRef, MicroInstr& inst, MicroInstrOperand* ops)
    {
        if (inst.op != MicroInstrOpcode::OpBinaryRegImm)
            return false;
        if (!ops)
            return false;
        if (!ops[0].reg.isVirtualInt())
            return false;

        uint32_t valueId = MicroSsaState::K_INVALID_VALUE;
        if (!ssaState.defValue(ops[0].reg, instRef, valueId))
            return false;

        // Inference already evaluated this definition with the same operands
        // and width. Flags still depend on the current instruction stream.
        KnownValue resultValue;
        if (!tryGetSsaValue<KnownValue, KnownValueTraits>(resultValue, knownValues, knownFlags, valueId))
            return false;

        if (!MicroPassHelpers::areCpuFlagsDeadAfter(*context.instructions, *context.operands, instRef, context.builder))
            return false;

        inst.op          = MicroInstrOpcode::LoadRegImm;
        ops[2].valueU64  = resultValue.value;
        inst.numOperands = 3;
        return true;
    }

    bool tryFoldBinaryRegReg(const MicroSsaState& ssaState, const MicroPassContext& context, const std::vector<KnownValue>& knownValues, const std::vector<uint8_t>& knownFlags, MicroInstrRef instRef, MicroInstr& inst, MicroInstrOperand* ops)
    {
        if (inst.op != MicroInstrOpcode::OpBinaryRegReg)
            return false;
        if (!ops)
            return false;

        // cvtf2f(const) path.
        if (ops[3].microOp == MicroOp::ConvertFloatToFloat && ops[0].reg.isVirtualFloat())
        {
            KnownValue srcValue;
            if (!tryGetKnownReachingValue(srcValue, ssaState, knownValues, knownFlags, ops[1].reg, instRef))
                return false;

            const MicroOpBits srcBits = ops[2].opBits;
            if (srcValue.opBits != srcBits)
                return false;

            if (!MicroPassHelpers::areCpuFlagsDeadAfter(*context.instructions, *context.operands, instRef, context.builder))
                return false;

            uint64_t converted = 0;
            auto     dstBits   = MicroOpBits::Zero;
            if (!convertFloatBitPattern(converted, dstBits, srcValue.value, srcBits))
                return false;

            // Rewrite to LoadRegImm [dst_float, dstBits, converted].
            // Legalize will lower the float-immediate load on targets that
            // can't encode it directly.
            inst.op          = MicroInstrOpcode::LoadRegImm;
            ops[1].opBits    = dstBits;
            ops[2].valueU64  = converted;
            inst.numOperands = 3;
            return true;
        }

        if (!ops[0].reg.isVirtualInt() || !ops[1].reg.isVirtualInt())
            return false;

        uint32_t valueId = MicroSsaState::K_INVALID_VALUE;
        if (!ssaState.defValue(ops[0].reg, instRef, valueId))
            return false;

        KnownValue resultValue;
        if (!tryGetSsaValue<KnownValue, KnownValueTraits>(resultValue, knownValues, knownFlags, valueId))
            return false;

        if (!MicroPassHelpers::areCpuFlagsDeadAfter(*context.instructions, *context.operands, instRef, context.builder))
            return false;

        inst.op          = MicroInstrOpcode::LoadRegImm;
        ops[1].opBits    = ops[2].opBits;
        ops[2].valueU64  = resultValue.value;
        inst.numOperands = 3;
        return true;
    }

    bool tryFoldExtend(const MicroSsaState& ssaState, const std::vector<KnownValue>& knownValues, const std::vector<uint8_t>& knownFlags, MicroInstrRef instRef, MicroInstr& inst, MicroInstrOperand* ops)
    {
        if (inst.op != MicroInstrOpcode::LoadSignedExtRegReg && inst.op != MicroInstrOpcode::LoadZeroExtRegReg)
            return false;
        if (!ops)
            return false;
        if (!ops[0].reg.isVirtualInt() || !ops[1].reg.isVirtualInt())
            return false;

        uint32_t valueId = MicroSsaState::K_INVALID_VALUE;
        if (!ssaState.defValue(ops[0].reg, instRef, valueId))
            return false;

        KnownValue resultValue;
        if (!tryGetSsaValue<KnownValue, KnownValueTraits>(resultValue, knownValues, knownFlags, valueId))
            return false;

        inst.op          = MicroInstrOpcode::LoadRegImm;
        ops[1].opBits    = ops[2].opBits;
        ops[2].valueU64  = resultValue.value;
        inst.numOperands = 3;
        return true;
    }

    // A load whose base register holds the address of a constant, at a
    // displacement the sweep has already made literal, is the constant's own
    // bytes. Plain, sign-extending and zero-extending loads all become the
    // immediate they would have produced. A packed load becomes a clear only
    // when all sixteen bytes of the same immutable allocation are zero.
    bool tryFoldLoadFromConstant(ConstantMemoryContext& context, MicroInstrRef instRef, MicroInstr& inst, MicroInstrOperand* ops)
    {
        if (!ops || !context.taskContext)
            return false;

        MicroOpBits dstBits    = MicroOpBits::Zero;
        MicroOpBits loadBits   = MicroOpBits::Zero;
        uint64_t    offset     = 0;
        bool        signExtend = false;
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadRegMem:
            case MicroInstrOpcode::LoadVecRegMem:
                dstBits  = ops[2].opBits;
                loadBits = dstBits;
                offset   = ops[3].valueU64;
                break;
            case MicroInstrOpcode::LoadSignedExtRegMem:
            case MicroInstrOpcode::LoadZeroExtRegMem:
                dstBits    = ops[2].opBits;
                loadBits   = ops[3].opBits;
                offset     = ops[4].valueU64;
                signExtend = inst.op == MicroInstrOpcode::LoadSignedExtRegMem;
                break;
            default:
                return false;
        }

        // Wide vector constants stay in their native pool load. The scalar folding
        // representation holds at most 64 bits, and the existing clear path is XMM.
        if (loadBits == MicroOpBits::B256 || dstBits == MicroOpBits::B256)
            return false;

        if (!ops[0].reg.isVirtual() || !ops[1].reg.isVirtualInt() || loadBits == MicroOpBits::Zero ||
            (dstBits == MicroOpBits::B128 && loadBits != MicroOpBits::B128) ||
            (inst.op == MicroInstrOpcode::LoadVecRegMem && loadBits != MicroOpBits::B128) ||
            (loadBits == MicroOpBits::B128 && ((inst.op != MicroInstrOpcode::LoadRegMem && inst.op != MicroInstrOpcode::LoadVecRegMem) || !ops[0].reg.isVirtualFloat())))
            return false;

        // Rewrites leave relocations unchanged. Collect their original order
        // once, only when a scalar load can use the address table.
        if (context.addressSource)
        {
            collectConstantAddresses(context, *context.addressSource);
            context.addressSource = nullptr;
            if (context.constantAddressByInstruction.empty())
            {
                context.taskContext = nullptr;
                return false;
            }
        }

        ConstantAddress baseAddress;
        if (!resolveConstantAddress(baseAddress, context, ops[1].reg, instRef, K_MAX_ADDRESS_CHAIN_DEPTH))
            return false;
        baseAddress.address += offset;

        if (loadBits == MicroOpBits::B128)
        {
            if (!isZeroVectorConstant(*context.taskContext, baseAddress))
                return false;
            inst.op          = MicroInstrOpcode::ClearReg;
            ops[1].opBits    = MicroOpBits::B128;
            inst.numOperands = 2;
            return true;
        }

        uint64_t bits = 0;
        if (!readConstantBytes(bits, *context.taskContext, baseAddress, getNumBits(loadBits) / 8))
            return false;

        inst.op          = MicroInstrOpcode::LoadRegImm;
        ops[1].opBits    = dstBits;
        ops[2].valueU64  = MicroPassHelpers::extendImmediateBits(bits, loadBits, dstBits, signExtend);
        inst.numOperands = 3;
        return true;
    }

    struct FloatFoldContext
    {
        const MicroSsaState*           ssaState     = nullptr;
        MicroStorage*                  storage      = nullptr;
        MicroOperandStorage*           operands     = nullptr;
        const std::vector<KnownValue>* knownValues  = nullptr;
        const std::vector<uint8_t>*    knownFlags   = nullptr;
        const MicroPassContext*        passContext  = nullptr;
        bool                           noSignedZero = false;
        bool                           noNaN        = false;

        // The next free virtual float register, computed on first need.
        mutable uint32_t nextFloat = 0;
    };

    // The exact identities: `x - (+0)`, `x + (-0)`, `x * 1`, `x / 1` return x
    // for every x, sign of zero and NaN included. Adding +0 or subtracting -0
    // turns -0 into +0, so those two only hold once the build gives up signed
    // zeros - the same gate LLVM's `nsz` puts on them.
    bool isRightIdentity(const MicroOp op, const uint64_t rhsBits, const MicroOpBits opBits, const bool noSignedZero)
    {
        const uint64_t negativeZero = floatBitsOfNegativeZero(opBits);
        switch (op)
        {
            case MicroOp::FloatAdd:
                return rhsBits == negativeZero || (noSignedZero && rhsBits == 0);
            case MicroOp::FloatSubtract:
                return rhsBits == 0 || (noSignedZero && rhsBits == negativeZero);
            case MicroOp::FloatMultiply:
            case MicroOp::FloatDivide:
                return rhsBits == floatBitsOfOne(opBits);
            default:
                return false;
        }
    }

    bool isLeftIdentity(const MicroOp op, const uint64_t lhsBits, const MicroOpBits opBits, const bool noSignedZero)
    {
        switch (op)
        {
            case MicroOp::FloatAdd:
                return lhsBits == floatBitsOfNegativeZero(opBits) || (noSignedZero && lhsBits == 0);
            case MicroOp::FloatMultiply:
                return lhsBits == floatBitsOfOne(opBits);
            default:
                return false;
        }
    }

    bool isFloatNaNBits(const uint64_t bits, const MicroOpBits opBits)
    {
        if (opBits == MicroOpBits::B64)
            return (bits & 0x7FF0000000000000ull) == 0x7FF0000000000000ull && (bits & 0x000FFFFFFFFFFFFFull) != 0;
        return (bits & 0x7F800000ull) == 0x7F800000ull && (bits & 0x007FFFFFull) != 0;
    }

    // `(-x) * c` is `x * (-c)`, and `(-x) / c` is `x / (-c)`: the sign of a product or a
    // quotient is the xor of its operand signs and rounding to nearest is symmetric, so
    // every x but a NaN gives the same bits. A NaN x keeps its own sign through the folded
    // form where the negation flipped it, so the fold waits for a build without NaNs, and
    // a NaN c stays as written. The negation is the front end's xor with the constant
    // manager's sign mask; it goes when the product is its only reader, and the negated
    // constant takes a register of its own so that other readers of c keep it.
    bool tryFoldNegatedOperand(const FloatFoldContext& context, std::vector<MicroInstrRef>& outErase, MicroInstrRef instRef, MicroReg lhs, MicroReg& rhsSlot, const MicroOp op, const MicroOpBits opBits, const uint64_t rhsBits)
    {
        if (!context.noNaN || !context.passContext || !context.passContext->builder || !context.passContext->taskContext)
            return false;
        if ((op != MicroOp::FloatMultiply && op != MicroOp::FloatDivide) || isFloatNaNBits(rhsBits, opBits))
            return false;

        // The negation may reach the product through one copy that nothing else reads.
        MicroSsaState::ReachingDef def = context.ssaState->reachingDef(lhs, instRef);
        if (!def.valid() || def.isPhi || !def.inst)
            return false;
        if (def.inst->op == MicroInstrOpcode::LoadRegReg)
        {
            const MicroInstrOperand* copyOps = def.inst->ops(*context.operands);
            if (!copyOps || !copyOps[1].reg.isVirtualFloat() || getNumBits(copyOps[2].opBits) < getNumBits(opBits) ||
                context.ssaState->transitiveInstructionUseCount(def.valueId, 2) != 1)
                return false;
            lhs = copyOps[1].reg;
            def = context.ssaState->reachingDef(lhs, def.instRef);
            if (!def.valid() || def.isPhi || !def.inst)
                return false;
        }

        if (def.inst->op != MicroInstrOpcode::OpBinaryRegMem)
            return false;
        const MicroInstrOperand* negOps = def.inst->ops(*context.operands);
        if (!negOps || negOps[0].reg != lhs || !negOps[1].reg.isInstructionPointer() || negOps[2].opBits != opBits ||
            negOps[3].microOp != MicroOp::FloatXor || negOps[4].valueU64 != 0)
            return false;
        if (context.ssaState->transitiveInstructionUseCount(def.valueId, 2) != 1 || std::ranges::find(outErase, def.instRef) != outErase.end())
            return false;

        DataSegmentRef         maskRef;
        const std::byte* const signMask   = context.passContext->taskContext->cstMgr().floatSignMask(opBits == MicroOpBits::B64, maskRef);
        bool                   isNegation = false;
        for (const MicroRelocation& relocation : context.passContext->builder->codeRelocations())
        {
            if (relocation.instructionRef != def.instRef)
                continue;
            isNegation = relocation.kind == MicroRelocation::Kind::ConstantAddress && relocation.targetAddress == reinterpret_cast<uint64_t>(signMask);
            break;
        }
        if (!isNegation)
            return false;

        if (!context.nextFloat)
        {
            uint32_t nextInt = 0;
            MicroPassHelpers::computeNextVirtualRegIndices(*context.passContext, nextInt, context.nextFloat);
        }
        const MicroReg    negated = MicroReg::virtualFloatReg(context.nextFloat++);
        MicroInstrOperand immOps[3];
        immOps[0].reg      = negated;
        immOps[1].opBits   = opBits;
        immOps[2].valueU64 = rhsBits ^ floatBitsOfNegativeZero(opBits);
        context.storage->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::LoadRegImm, immOps);
        rhsSlot = negated;
        outErase.push_back(def.instRef);
        return true;
    }

    // The three-address form of the fold above, `dst = (-x) * c`.
    bool tryFoldFloatBinaryRegRegReg(const FloatFoldContext& context, std::vector<MicroInstrRef>& outErase, MicroInstrRef instRef, MicroInstr& inst, MicroInstrOperand* ops)
    {
        if (inst.op != MicroInstrOpcode::OpBinaryRegRegReg || !ops)
            return false;
        if (!ops[0].reg.isVirtualFloat() || !ops[1].reg.isVirtualFloat() || !ops[2].reg.isVirtualFloat() || !isScalarFloatBits(ops[3].opBits))
            return false;

        KnownValue rhs;
        if (!tryGetKnownReachingValue(rhs, *context.ssaState, *context.knownValues, *context.knownFlags, ops[2].reg, instRef) || rhs.opBits != ops[3].opBits)
            return false;
        return tryFoldNegatedOperand(context, outErase, instRef, ops[1].reg, ops[2].reg, ops[4].microOp, ops[3].opBits, rhs.value);
    }

    // Two-address scalar float arithmetic with a known operand. Both known:
    // evaluated. A known right operand that is the identity: the op goes
    // (queued, since the walk is on). A known left identity: the op is the
    // copy of its right operand. `2 * x` either way is `x + x`, which is exact
    // and needs no constant register - the form clang emits (`addsd x, x`).
    bool tryFoldFloatBinaryRegReg(const FloatFoldContext& context, std::vector<MicroInstrRef>& outErase, MicroInstrRef instRef, MicroInstr& inst, MicroInstrOperand* ops)
    {
        if (inst.op != MicroInstrOpcode::OpBinaryRegReg || !ops)
            return false;
        if (!ops[0].reg.isVirtualFloat() || !ops[1].reg.isVirtualFloat())
            return false;

        const MicroOp     op     = ops[3].microOp;
        const MicroOpBits opBits = ops[2].opBits;
        if (!isFloatArithmeticOp(op) || !isScalarFloatBits(opBits))
            return false;

        KnownValue rhs;
        KnownValue lhs;
        const bool rhsKnown = tryGetKnownReachingValue(rhs, *context.ssaState, *context.knownValues, *context.knownFlags, ops[1].reg, instRef) && rhs.opBits == opBits;
        const bool lhsKnown = tryGetKnownReachingValue(lhs, *context.ssaState, *context.knownValues, *context.knownFlags, ops[0].reg, instRef) && lhs.opBits == opBits;

        if (lhsKnown && rhsKnown)
        {
            uint64_t folded = 0;
            if (!evaluateFloatBits(folded, op, lhs.value, rhs.value, opBits))
                return false;
            inst.op          = MicroInstrOpcode::LoadRegImm;
            ops[1].opBits    = opBits;
            ops[2].valueU64  = folded;
            inst.numOperands = 3;
            return true;
        }

        if (rhsKnown)
        {
            if (isRightIdentity(op, rhs.value, opBits, context.noSignedZero))
            {
                outErase.push_back(instRef);
                return true;
            }
            if (op == MicroOp::FloatMultiply && rhs.value == floatBitsOfTwo(opBits))
            {
                ops[1].reg     = ops[0].reg;
                ops[3].microOp = MicroOp::FloatAdd;
                return true;
            }
            return tryFoldNegatedOperand(context, outErase, instRef, ops[0].reg, ops[1].reg, op, opBits, rhs.value);
        }

        if (lhsKnown)
        {
            if (isLeftIdentity(op, lhs.value, opBits, context.noSignedZero))
            {
                inst.op          = MicroInstrOpcode::LoadRegReg;
                inst.numOperands = 3;
                return true;
            }
            if (op == MicroOp::FloatMultiply && lhs.value == floatBitsOfTwo(opBits))
            {
                MicroInstrOperand copyOps[3];
                copyOps[0].reg    = ops[0].reg;
                copyOps[1].reg    = ops[1].reg;
                copyOps[2].opBits = opBits;
                ops[1].reg        = ops[0].reg;
                ops[3].microOp    = MicroOp::FloatAdd;
                context.storage->insertDerivedBefore(*context.operands, instRef, MicroInstrOpcode::LoadRegReg, copyOps);
                return true;
            }
        }

        return false;
    }
}

Result MicroConstantFoldingPass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions != nullptr);
    SWC_ASSERT(context.operands != nullptr);

    MicroStorage&        storage  = *context.instructions;
    MicroOperandStorage& operands = *context.operands;
    if (storage.count() == 0)
        return Result::Continue;

    std::optional<MicroSsaState> localSsaState;
    MicroSsaState&               ssaScratch = context.ssaState ? *context.ssaState : localSsaState.emplace();
    const MicroSsaState*         ssaState   = MicroSsaState::ensureFor(context, ssaScratch);
    // Every fold below needs a virtual definition and its reaching value; a valid
    // empty SSA value table cannot provide one, so skip propagation and the rewrite scan.
    if (!ssaState || !ssaState->isValid() || ssaState->values().empty())
        return Result::Continue;

    SWC_ASSERT(context.ssaValueScratch != nullptr);
    MicroSsaValueScratch& scratch        = *context.ssaValueScratch;
    auto&                 knownValues    = scratch.knownValues;
    auto&                 knownFlags     = scratch.flags;
    const bool            hasKnownValues = computeSsaKnownValues<tryInferInstructionConstant>(knownValues, knownFlags, *ssaState, storage, operands);

    // The rewrite walk can only fold from known SSA values or constant-address
    // relocations. Avoid scanning every instruction when neither source exists.
    bool hasConstantAddress = false;
    if (!hasKnownValues && context.builder && context.taskContext && context.taskContext->hasCompiler())
    {
        for (const MicroRelocation& relocation : context.builder->codeRelocations())
        {
            if (relocation.kind == MicroRelocation::Kind::ConstantAddress && relocation.form == MicroRelocation::Form::Absolute64 &&
                relocation.instructionRef.isValid() && relocation.targetAddress)
            {
                hasConstantAddress = true;
                break;
            }
        }
    }
    if (!hasKnownValues && !hasConstantAddress)
        return Result::Continue;

    // Publish only this run's addresses and context pointers to the constant-load folds. The
    // address table starts fresh: clearing a kept one would cost its largest size ever, not
    // this run's.
    thread_local ConstantMemoryContext memoryContext;
    memoryContext.ssaState                     = ssaState;
    memoryContext.operands                     = &operands;
    memoryContext.taskContext                  = nullptr;
    memoryContext.addressSource                = nullptr;
    memoryContext.constantAddressByInstruction = {};
    if (context.builder && !context.builder->codeRelocations().empty() && context.taskContext && context.taskContext->hasCompiler())
    {
        memoryContext.taskContext   = context.taskContext;
        memoryContext.addressSource = context.builder;
    }

    UniformFloatBranchContext branchContext{memoryContext, *ssaState, knownValues, knownFlags, storage, operands};

    FloatFoldContext floatContext;
    floatContext.ssaState     = ssaState;
    floatContext.storage      = &storage;
    floatContext.operands     = &operands;
    floatContext.knownValues  = &knownValues;
    floatContext.knownFlags   = &knownFlags;
    floatContext.passContext  = &context;
    floatContext.noSignedZero = context.builder && context.builder->backendBuildCfg().math.noSignedZero;
    floatContext.noNaN        = context.builder && context.builder->backendBuildCfg().math.noNaN;

    auto& toErase = scratch.toErase;
    toErase.clear();
    const auto view  = storage.view();
    const auto endIt = view.end();
    for (auto it = view.begin(); it != endIt; ++it)
    {
        const MicroInstrRef instRef = it.current;
        MicroInstr&         inst    = *it;

        bool changed = false;
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadRegReg:
                changed = tryFoldCopyFromKnown(*ssaState, knownValues, knownFlags, instRef, inst, inst.ops(operands));
                break;
            case MicroInstrOpcode::LoadAddrRegMem:
            case MicroInstrOpcode::LoadAddrAmcRegMem:
                changed = tryFoldAddressFromKnown(*ssaState, knownValues, knownFlags, instRef, inst, inst.ops(operands));
                break;
            case MicroInstrOpcode::OpBinaryRegImm:
                changed = tryFoldBinaryRegImm(*ssaState, context, knownValues, knownFlags, instRef, inst, inst.ops(operands));
                break;
            case MicroInstrOpcode::OpBinaryRegReg:
            {
                MicroInstrOperand* ops = inst.ops(operands);
                changed                = tryFoldBinaryRegReg(*ssaState, context, knownValues, knownFlags, instRef, inst, ops) || tryFoldFloatBinaryRegReg(floatContext, toErase, instRef, inst, ops);
                break;
            }
            case MicroInstrOpcode::OpBinaryRegRegReg:
                changed = tryFoldFloatBinaryRegRegReg(floatContext, toErase, instRef, inst, inst.ops(operands));
                break;
            case MicroInstrOpcode::LoadSignedExtRegReg:
            case MicroInstrOpcode::LoadZeroExtRegReg:
                changed = tryFoldExtend(*ssaState, knownValues, knownFlags, instRef, inst, inst.ops(operands));
                break;
            case MicroInstrOpcode::LoadRegMem:
            case MicroInstrOpcode::LoadVecRegMem:
            case MicroInstrOpcode::LoadSignedExtRegMem:
            case MicroInstrOpcode::LoadZeroExtRegMem:
                changed = tryFoldLoadFromConstant(memoryContext, instRef, inst, inst.ops(operands));
                break;
            case MicroInstrOpcode::JumpCond:
            {
                bool branchAlways = false;
                changed           = tryFoldUniformIndexedFloatBranch(branchContext, instRef, inst, branchAlways);
                if (changed)
                {
                    if (branchAlways)
                        inst.ops(operands)[0].cpuCond = MicroCond::Unconditional;
                    else
                        toErase.push_back(instRef);
                }
                break;
            }
            default:
                break;
        }
        if (changed)
            context.passChanged = true;
    }

    for (const MicroInstrRef instRef : toErase)
        storage.erase(instRef);

    return Result::Continue;
}

SWC_END_NAMESPACE();
