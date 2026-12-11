#include "pch.h"
#include "Backend/Micro/MicroVerify.h"
#include "Compiler/Sema/Constant/ConstantStorageLayout.h"

#if SWC_HAS_VALIDATE_MICRO

#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroStorage.h"
#include "Compiler/Sema/Symbol/Symbol.h"
#include "Main/Command/CommandLine.h"
#include "Support/Report/Logger.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint64_t K_HASH_OFFSET_BASIS = 1469598103934665603ull;
    constexpr uint64_t K_HASH_PRIME        = 1099511628211ull;
    constexpr uint64_t K_HASH_INVALID      = std::numeric_limits<uint64_t>::max();
    constexpr uint32_t K_ORDINAL_INVALID   = std::numeric_limits<uint32_t>::max();

    void mixHash(uint64_t& inOutHash, uint64_t value)
    {
        inOutHash ^= value;
        inOutHash *= K_HASH_PRIME;
    }

    void mixDebugSourceInfoHash(uint64_t& inOutHash, const DebugSourceInfo& debugSourceInfo)
    {
        mixHash(inOutHash, debugSourceInfo.debugNoStep ? 1 : 0);
        mixHash(inOutHash, debugSourceInfo.sourceCodeRef.srcViewRef.isValid() ? debugSourceInfo.sourceCodeRef.srcViewRef.get() : K_HASH_INVALID);
        mixHash(inOutHash, debugSourceInfo.sourceCodeRef.tokRef.isValid() ? debugSourceInfo.sourceCodeRef.tokRef.get() : K_HASH_INVALID);
    }

    bool shouldLogVerifyError(const MicroPassContext& context)
    {
        if (!context.taskContext)
            return false;

        return context.taskContext->cmdLine().validateMicro;
    }

    Result reportError(const MicroPassContext& context, std::string_view phase, std::string_view message)
    {
        return MicroVerify::reportError(context, phase, message);
    }

    Result verifyVirtualRegisterOperand(const MicroPassContext& context, std::string_view phase, uint32_t instructionIdx, size_t operandIndex, MicroReg reg)
    {
        if (!reg.isValid())
            return Result::Continue;

        if (reg.isVirtual() || reg.isInstructionPointer() || reg.isNoBase())
            return Result::Continue;

        return reportError(context, phase, std::format("instruction #{} uses non-virtual register {} at operand {} before legalize/RA loop", instructionIdx, reg.packed, operandIndex));
    }

    std::string formatVerifyContext(const MicroPassContext& context)
    {
        if (!context.builder)
            return {};

        const Utf8             symbolStorage = context.builder->printSymbolName();
        const Utf8             fileStorage   = context.builder->printFilePath();
        const std::string_view symbolName    = symbolStorage.empty() ? std::string_view{"<unknown-symbol>"} : std::string_view{symbolStorage};
        const std::string_view filePath      = fileStorage.empty() ? std::string_view{"<unknown-file>"} : std::string_view{fileStorage};
        const uint32_t         sourceLine    = context.builder->printSourceLine();
        return std::format(" [{} @ {}:{}]", symbolName, filePath, sourceLine);
    }

    bool isValidOpcode(const MicroInstrOpcode op)
    {
        return static_cast<size_t>(op) < MICRO_INSTR_OPCODE_INFOS.size();
    }

    bool isValidOpBits(const MicroOpBits opBits)
    {
        switch (opBits)
        {
            case MicroOpBits::Zero:
            case MicroOpBits::B8:
            case MicroOpBits::B16:
            case MicroOpBits::B32:
            case MicroOpBits::B64:
            case MicroOpBits::B128:
            case MicroOpBits::B256:
                return true;
        }

        return false;
    }

    bool isValidCondition(const MicroCond cond)
    {
        return static_cast<uint8_t>(cond) <= static_cast<uint8_t>(MicroCond::NotSign);
    }

    bool isValidAnyRegister(const MicroReg reg)
    {
        if (!reg.isValid())
            return false;

        switch (reg.kind())
        {
            case MicroRegKind::Int:
            case MicroRegKind::Float:
            case MicroRegKind::VirtualInt:
            case MicroRegKind::VirtualFloat:
                return true;

            case MicroRegKind::Special:
                return reg.isInstructionPointer() || reg.isNoBase();

            case MicroRegKind::Invalid:
                break;
        }

        return false;
    }

    using ForbiddenRegisterMap   = std::unordered_map<MicroReg, SmallVector<MicroReg>>;
    using ForbiddenRegisterEntry = ForbiddenRegisterMap::value_type;

    SWC_FORCE_INLINE std::vector<const ForbiddenRegisterEntry*> sortedForbiddenRegisterEntries(const ForbiddenRegisterMap& forbiddenRegisters)
    {
        std::vector<const ForbiddenRegisterEntry*> entries;
        entries.reserve(forbiddenRegisters.size());
        for (const auto& entry : forbiddenRegisters)
            entries.push_back(&entry);

        std::ranges::sort(entries, [](const auto* lhs, const auto* rhs) { return lhs->first.packed < rhs->first.packed; });
        return entries;
    }

    SWC_FORCE_INLINE void sortRegisterPacks(std::vector<uint32_t>& packedRegisters)
    {
        std::ranges::sort(packedRegisters);
    }

    template<typename RegisterList>
    SWC_FORCE_INLINE std::vector<uint32_t> sortedRegisterPacks(const RegisterList& registers)
    {
        std::vector<uint32_t> packedRegisters;
        packedRegisters.reserve(registers.size());
        for (const MicroReg reg : registers)
            packedRegisters.push_back(reg.packed);

        sortRegisterPacks(packedRegisters);
        return packedRegisters;
    }

    bool isValidNonMemoryOperandRegister(const MicroReg reg)
    {
        if (!isValidAnyRegister(reg))
            return false;

        if (reg.isInstructionPointer() || reg.isNoBase())
            return false;

        return true;
    }

    bool isValidMemoryBaseRegister(const MicroInstrOpcode op, const MicroReg reg)
    {
        if (!isValidAnyRegister(reg))
            return false;

        if (op == MicroInstrOpcode::LoadAddrRegMem || MicroInstr::isRelocatableMemoryAccess(op))
            return reg.isAnyInt() || reg.isInstructionPointer();

        return reg.isAnyInt();
    }

    bool isValidAmcIndexRegister(const MicroReg reg)
    {
        if (!isValidAnyRegister(reg))
            return false;

        if (reg.isInstructionPointer() || reg.isNoBase())
            return false;

        return reg.isAnyInt();
    }

    bool expectsRelocation(const MicroInstrOpcode op)
    {
        switch (op)
        {
            case MicroInstrOpcode::CallLocal:
            case MicroInstrOpcode::CallExtern:
            case MicroInstrOpcode::TailCall:
            case MicroInstrOpcode::LoadRegPtrReloc:
                return true;

            default:
                return false;
        }
    }

    uint8_t minimumOperandCount(const MicroInstrOpcode op)
    {
        switch (op)
        {
            case MicroInstrOpcode::End:
            case MicroInstrOpcode::Nop:
            case MicroInstrOpcode::Trap:
            case MicroInstrOpcode::Breakpoint:
            case MicroInstrOpcode::CpuId:
            case MicroInstrOpcode::XGetBv:
            case MicroInstrOpcode::Ret:
                return 0;

            case MicroInstrOpcode::Label:
            case MicroInstrOpcode::Push:
            case MicroInstrOpcode::Pop:
            case MicroInstrOpcode::Prefetch:
            case MicroInstrOpcode::CallLocal:
            case MicroInstrOpcode::CallExtern:
            case MicroInstrOpcode::JumpReg:
            case MicroInstrOpcode::JumpTableData:
                return 1;

            case MicroInstrOpcode::CallIndirect:
            case MicroInstrOpcode::TailCallIndirect:
            case MicroInstrOpcode::SetCondReg:
            case MicroInstrOpcode::ClearReg:
            case MicroInstrOpcode::SanityInvalidate:
            case MicroInstrOpcode::SanityRelease:
            case MicroInstrOpcode::LoadLabelAddress:
            case MicroInstrOpcode::LoadRegTlsSlot:
            case MicroInstrOpcode::LoadRegThreadMem:
            case MicroInstrOpcode::VecTestReg:
                return 2;

            case MicroInstrOpcode::JumpCond:
            case MicroInstrOpcode::JumpCondImm:
            case MicroInstrOpcode::AddCarryRegImm:
            case MicroInstrOpcode::SubtractBorrowRegImm:
            case MicroInstrOpcode::SubtractBorrowRegReg:
            case MicroInstrOpcode::LoadHighByteRegReg:
            case MicroInstrOpcode::LoadRegReg:
            case MicroInstrOpcode::LoadRegImm:
            case MicroInstrOpcode::LoadRegPtrImm:
            case MicroInstrOpcode::LoadRegPtrReloc:
            case MicroInstrOpcode::TestRegReg:
            case MicroInstrOpcode::TestRegImm:
            case MicroInstrOpcode::SanityIntDivision:
            case MicroInstrOpcode::CmpRegReg:
            case MicroInstrOpcode::CmpRegImm:
            case MicroInstrOpcode::OpUnaryReg:
            case MicroInstrOpcode::VecGatherS32:
            case MicroInstrOpcode::VecCarrylessProductSum16:
            case MicroInstrOpcode::VecWeightedByteSums:
                return 3;
            case MicroInstrOpcode::VecClmulXorQuadRun:
                return 4;

            case MicroInstrOpcode::CallAlignedIndirect:
            case MicroInstrOpcode::TailCall:
            case MicroInstrOpcode::TestMemReg:
            case MicroInstrOpcode::TestMemImm:
            case MicroInstrOpcode::LoadRegMem:
            case MicroInstrOpcode::LoadVolatileRegMem:
            case MicroInstrOpcode::StoreVolatileMemReg:
            case MicroInstrOpcode::LoadMemReg:
            case MicroInstrOpcode::LoadMemImm:
            case MicroInstrOpcode::LoadSignedExtRegReg:
            case MicroInstrOpcode::LoadZeroExtRegReg:
            case MicroInstrOpcode::LoadAddrRegMem:
            case MicroInstrOpcode::LoadCondRegReg:
            case MicroInstrOpcode::LoadVecRegMem:
            case MicroInstrOpcode::StoreVecMemReg:
            case MicroInstrOpcode::StoreZero32MemReg:
            case MicroInstrOpcode::VecShuffleRegRegImm:
            case MicroInstrOpcode::VecUnaryRegReg:
            case MicroInstrOpcode::OpUnaryMem:
            case MicroInstrOpcode::OpBinaryRegReg:
            case MicroInstrOpcode::OpBinaryRegImm:
                return 4;

            case MicroInstrOpcode::OpBinaryRegRegImm:
            case MicroInstrOpcode::VecUnaryRegMem:
            case MicroInstrOpcode::VecClmulXorPair:
            case MicroInstrOpcode::VecClmulXorQuad:
                return 5;

            case MicroInstrOpcode::LoadSignedExtRegMem:
            case MicroInstrOpcode::LoadZeroExtRegMem:
            case MicroInstrOpcode::OpBinaryRegMem:
            case MicroInstrOpcode::OpBinaryMemReg:
            case MicroInstrOpcode::OpBinaryMemImm:
            case MicroInstrOpcode::OpTernaryRegRegReg:
            case MicroInstrOpcode::CompareExchangeRegMemReg:
            case MicroInstrOpcode::OpBinaryRegRegReg:
                return 5;

            case MicroInstrOpcode::OpTernaryRegRegRegImm:
            case MicroInstrOpcode::OpBinaryRegRegMem:
            case MicroInstrOpcode::OpTernaryRegRegMem:
                return 6;

            case MicroInstrOpcode::LoadAmcRegMem:
            case MicroInstrOpcode::LoadSignedExtAmcRegMem:
            case MicroInstrOpcode::LoadZeroExtAmcRegMem:
            case MicroInstrOpcode::LoadAmcMemReg:
            case MicroInstrOpcode::LoadAddrAmcRegMem:
            case MicroInstrOpcode::CmpAmcImm:
            case MicroInstrOpcode::CmpAmcReg:
            case MicroInstrOpcode::CmpRegAmc:
            case MicroInstrOpcode::VecInsertHigh64Amc:
                return 7;

            case MicroInstrOpcode::LoadAmcMemImm:
            case MicroInstrOpcode::VecUnaryAmcRegMem:
            case MicroInstrOpcode::OpBinaryRegRegAmcMem:
            case MicroInstrOpcode::OpBinaryRegAmcMem:
            case MicroInstrOpcode::OpBinaryAmcMemReg:
            case MicroInstrOpcode::OpUnaryAmcMem:
            case MicroInstrOpcode::OpBinaryAmcMemImm:
                return 8;

            default:
                break;
        }

        return 0;
    }

    Result verifyInstructionShape(const MicroPassContext& context, std::string_view phase, uint32_t instructionIndex, MicroInstrRef instructionRef, const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        if (!isValidOpcode(inst.op))
        {
            return reportError(context, phase, std::format("instruction #{} (ref={}) uses unknown opcode {}", instructionIndex, instructionRef.get(), static_cast<uint32_t>(inst.op)));
        }

        const uint8_t minOperands = minimumOperandCount(inst.op);
        if (inst.numOperands < minOperands)
        {
            return reportError(context, phase, std::format("instruction #{} (ref={}) has {} operands, expected at least {} for opcode {}", instructionIndex, instructionRef.get(), inst.numOperands, minOperands, static_cast<uint32_t>(inst.op)));
        }

        switch (inst.op)
        {
            case MicroInstrOpcode::Label:
                if (ops[0].valueU64 > std::numeric_limits<uint32_t>::max())
                    return reportError(context, phase, std::format("label instruction #{} stores out-of-range label id {}", instructionIndex, ops[0].valueU64));
                break;

            case MicroInstrOpcode::JumpCond:
                if (!isValidCondition(ops[0].cpuCond))
                    return reportError(context, phase, std::format("jump instruction #{} uses unsupported condition {}", instructionIndex, static_cast<uint32_t>(ops[0].cpuCond)));

                if (!isValidOpBits(ops[1].opBits))
                    return reportError(context, phase, std::format("jump instruction #{} uses unsupported op bits {}", instructionIndex, static_cast<uint32_t>(ops[1].opBits)));

                if (ops[2].valueU64 > std::numeric_limits<uint32_t>::max())
                    return reportError(context, phase, std::format("jump instruction #{} targets out-of-range label {}", instructionIndex, ops[2].valueU64));
                break;

            case MicroInstrOpcode::JumpCondImm:
                if (!isValidCondition(ops[0].cpuCond))
                    return reportError(context, phase, std::format("jump-immediate instruction #{} uses unsupported condition {}", instructionIndex, static_cast<uint32_t>(ops[0].cpuCond)));

                if (!isValidOpBits(ops[1].opBits))
                    return reportError(context, phase, std::format("jump-immediate instruction #{} uses unsupported op bits {}", instructionIndex, static_cast<uint32_t>(ops[1].opBits)));
                break;

            case MicroInstrOpcode::JumpReg:
                for (uint8_t operandIndex = 1; operandIndex < inst.numOperands; ++operandIndex)
                {
                    if (ops[operandIndex].valueU64 > std::numeric_limits<uint32_t>::max())
                        return reportError(context, phase, std::format("computed jump instruction #{} targets out-of-range label {}", instructionIndex, ops[operandIndex].valueU64));
                }
                break;

            case MicroInstrOpcode::LoadLabelAddress:
                if (ops[1].valueU64 > std::numeric_limits<uint32_t>::max())
                    return reportError(context, phase, std::format("label-address instruction #{} targets out-of-range label {}", instructionIndex, ops[1].valueU64));
                break;

            case MicroInstrOpcode::JumpTableData:
                for (uint8_t operandIndex = 0; operandIndex < inst.numOperands; ++operandIndex)
                {
                    if (ops[operandIndex].valueU64 > std::numeric_limits<uint32_t>::max())
                        return reportError(context, phase, std::format("jump-table instruction #{} targets out-of-range label {}", instructionIndex, ops[operandIndex].valueU64));
                }
                break;

            case MicroInstrOpcode::CallLocal:
            case MicroInstrOpcode::CallExtern:
            case MicroInstrOpcode::CallIndirect:
            case MicroInstrOpcode::CallAlignedIndirect:
            case MicroInstrOpcode::TailCall:
            case MicroInstrOpcode::TailCallIndirect:
                if (!isValidCallConvKind(ops[MicroInstr::info(inst.op).callConvIndex].callConv))
                    return reportError(context, phase, std::format("call instruction #{} uses unsupported calling convention {}", instructionIndex, static_cast<uint32_t>(ops[MicroInstr::info(inst.op).callConvIndex].callConv)));
                break;

            case MicroInstrOpcode::SetCondReg:
                if (!isValidCondition(ops[1].cpuCond))
                    return reportError(context, phase, std::format("setcc instruction #{} uses unsupported condition {}", instructionIndex, static_cast<uint32_t>(ops[1].cpuCond)));
                break;

            case MicroInstrOpcode::LoadCondRegReg:
                if (!isValidCondition(ops[2].cpuCond))
                    return reportError(context, phase, std::format("conditional move instruction #{} uses unsupported condition {}", instructionIndex, static_cast<uint32_t>(ops[2].cpuCond)));
                break;

            case MicroInstrOpcode::LoadRegPtrImm:
            case MicroInstrOpcode::LoadRegPtrReloc:
                if (ops[1].opBits != MicroOpBits::B64)
                    return reportError(context, phase, std::format("pointer load instruction #{} needs B64 op bits", instructionIndex));
                break;

            default:
                break;
        }

        return Result::Continue;
    }

    Result verifyInstructionRegisters(const MicroPassContext& context, std::string_view phase, uint32_t instructionIndex, const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        const MicroInstrDef& info  = MicroInstr::info(inst.op);
        const auto           modes = info.resolvedRegModes(ops);

        MicroPassHelpers::AmcLayout amcLayout;
        const bool                  hasAmc = MicroPassHelpers::amcLayoutFor(amcLayout, inst.op);

        for (size_t operandIndex = 0; operandIndex < modes.size(); ++operandIndex)
        {
            if (modes[operandIndex] == MicroInstrRegMode::None)
                continue;

            if (info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) && operandIndex == info.memBaseOperandIndex)
                continue;

            if (hasAmc && (operandIndex == amcLayout.baseIdx || operandIndex == amcLayout.indexIdx))
                continue;

            if (!isValidNonMemoryOperandRegister(ops[operandIndex].reg))
            {
                return reportError(context, phase, std::format("instruction #{} references unknown register {} at operand {}", instructionIndex, ops[operandIndex].reg.packed, operandIndex));
            }
        }

        if (hasAmc)
        {
            const MicroReg base         = ops[amcLayout.baseIdx].reg;
            const bool     allowsNoBase = inst.op != MicroInstrOpcode::VecUnaryAmcRegMem && inst.op != MicroInstrOpcode::VecInsertHigh64Amc;
            if (!isValidAnyRegister(base) || !(base.isAnyInt() || (allowsNoBase && base.isNoBase())))
                return reportError(context, phase, std::format("instruction #{} references unknown memory base register {} at operand {}", instructionIndex, base.packed, amcLayout.baseIdx));

            if (!isValidAmcIndexRegister(ops[amcLayout.indexIdx].reg))
                return reportError(context, phase, std::format("instruction #{} references unknown AMC index register {} at operand {}", instructionIndex, ops[amcLayout.indexIdx].reg.packed, amcLayout.indexIdx));

            return Result::Continue;
        }

        if (!info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands))
            return Result::Continue;

        if (info.memBaseOperandIndex >= inst.numOperands || info.memOffsetOperandIndex >= inst.numOperands)
        {
            return reportError(context, phase, std::format("instruction #{} advertises memory operands outside its operand range", instructionIndex));
        }

        if (!isValidMemoryBaseRegister(inst.op, ops[info.memBaseOperandIndex].reg))
        {
            return reportError(context, phase, std::format("instruction #{} (opcode {}) references unknown memory base register {} at operand {}", instructionIndex, static_cast<uint32_t>(inst.op), ops[info.memBaseOperandIndex].reg.packed, info.memBaseOperandIndex));
        }

        return Result::Continue;
    }

    Result verifyRelocation(const MicroPassContext& context, std::string_view phase, uint32_t relocationIndex, const MicroRelocation& relocation, const MicroInstr& inst)
    {
        if ((relocation.constantShard == INVALID_REF) != (relocation.constantOffset == INVALID_REF))
        {
            return reportError(context, phase, std::format("relocation #{} has incomplete constant source metadata", relocationIndex));
        }

        if (relocation.form == MicroRelocation::Form::IndirectRelative32 &&
            (inst.op != MicroInstrOpcode::LoadRegPtrReloc ||
             (relocation.kind != MicroRelocation::Kind::LocalFunctionAddress && relocation.kind != MicroRelocation::Kind::ForeignFunctionAddress)))
            return reportError(context, phase, std::format("relocation #{} needs a function-address load for its pointer slot", relocationIndex));

        if (relocation.requiresConstantCopy() &&
            (relocation.kind != MicroRelocation::Kind::ConstantAddress || relocation.form != MicroRelocation::Form::Relative32 || !relocation.hasConstantSource()))
        {
            return reportError(context, phase, std::format("relocation #{} has an invalid JIT constant-copy request", relocationIndex));
        }

        if (relocation.constantRef.isValid())
        {
            if (relocation.kind != MicroRelocation::Kind::ConstantAddress)
            {
                return reportError(context, phase, std::format("relocation #{} has constant payload but kind {}", relocationIndex, static_cast<uint32_t>(relocation.kind)));
            }

            if (relocation.hasConstantSource() && relocation.constantShard >= ConstantStorageLayout::SHARD_COUNT)
            {
                return reportError(context, phase, std::format("relocation #{} stores out-of-range constant shard {}", relocationIndex, relocation.constantShard));
            }
        }
        else if (relocation.hasConstantSource())
        {
            // A payload interned directly into the constant segment: its
            // data-segment location is its whole identity, with no constant
            // declaration to name it by. Mirrors MicroBuilder::addRelocation.
            if (relocation.kind != MicroRelocation::Kind::ConstantAddress)
            {
                return reportError(context, phase, std::format("relocation #{} names a constant segment location but kind {}", relocationIndex, static_cast<uint32_t>(relocation.kind)));
            }

            if (relocation.constantShard >= ConstantStorageLayout::SHARD_COUNT)
            {
                return reportError(context, phase, std::format("relocation #{} stores out-of-range constant shard {}", relocationIndex, relocation.constantShard));
            }
        }
        else if (relocation.targetSymbol)
        {
            const bool functionTarget = (relocation.kind == MicroRelocation::Kind::LocalFunctionAddress || relocation.kind == MicroRelocation::Kind::ForeignFunctionAddress) && relocation.targetSymbol->isFunction();
            const bool globalTarget   = (relocation.kind == MicroRelocation::Kind::GlobalZeroAddress || relocation.kind == MicroRelocation::Kind::GlobalInitAddress) && relocation.targetSymbol->isVariable();
            if (!functionTarget && !globalTarget)
            {
                return reportError(context, phase, std::format("relocation #{} uses incompatible symbol target", relocationIndex));
            }
        }
        else
        {
            const bool validKind = relocation.kind == MicroRelocation::Kind::CompilerAddress ||
                                   relocation.kind == MicroRelocation::Kind::GlobalZeroAddress ||
                                   relocation.kind == MicroRelocation::Kind::GlobalInitAddress;
            if (!validKind)
            {
                return reportError(context, phase, std::format("relocation #{} is missing its target payload", relocationIndex));
            }

            if (relocation.targetAddress > std::numeric_limits<uint32_t>::max())
            {
                return reportError(context, phase, std::format("relocation #{} stores out-of-range data-segment offset {}", relocationIndex, relocation.targetAddress));
            }
        }

        switch (inst.op)
        {
            case MicroInstrOpcode::CallLocal:
                if (relocation.kind != MicroRelocation::Kind::LocalFunctionAddress)
                    return reportError(context, phase, std::format("call-local instruction uses relocation kind {}", static_cast<uint32_t>(relocation.kind)));
                break;

            case MicroInstrOpcode::CallExtern:
                if (relocation.kind != MicroRelocation::Kind::ForeignFunctionAddress)
                    return reportError(context, phase, std::format("call-extern instruction uses relocation kind {}", static_cast<uint32_t>(relocation.kind)));
                break;

            case MicroInstrOpcode::TailCall:
                if (relocation.kind != MicroRelocation::Kind::LocalFunctionAddress && relocation.kind != MicroRelocation::Kind::ForeignFunctionAddress)
                    return reportError(context, phase, std::format("tail-call relocation #{} needs a function target, found kind {}", relocationIndex, static_cast<uint32_t>(relocation.kind)));
                break;

            case MicroInstrOpcode::LoadRegPtrReloc:
                break;

            default:
            {
                if (!MicroInstr::isRelocatableMemoryAccess(inst.op))
                    return reportError(context, phase, std::format("relocation #{} points to non-relocatable opcode {}", relocationIndex, static_cast<uint32_t>(inst.op)));

                // The relocation supplies the displacement, so it is only legal on the
                // instruction-pointer form.
                if (relocation.form != MicroRelocation::Form::Relative32)
                    return reportError(context, phase, std::format("relocation #{} on a memory access is not instruction-pointer relative", relocationIndex));

                const uint8_t            baseIdx = MicroInstr::info(inst.op).memBaseOperandIndex;
                const MicroInstrOperand* memOps  = context.operands->ptr(inst.opsRef);
                if (!memOps || inst.numOperands < 2 || !memOps[baseIdx].reg.isInstructionPointer())
                    return reportError(context, phase, std::format("relocation #{} names a memory access whose base is not the instruction pointer", relocationIndex));
                break;
            }
        }

        return Result::Continue;
    }

    Result verifyForbiddenRegisterMap(const MicroPassContext& context, std::string_view phase)
    {
        if (!context.builder)
            return Result::Continue;

        const auto entries = sortedForbiddenRegisterEntries(context.builder->virtualRegForbiddenPhysRegs());

        for (const auto* entry : entries)
        {
            const MicroReg virtualReg = entry->first;
            if (!virtualReg.isVirtual())
            {
                return reportError(context, phase, std::format("forbidden-register map uses non-virtual key {}", virtualReg.packed));
            }

            std::vector<uint32_t> regs;
            regs.reserve(entry->second.size());
            for (const MicroReg reg : entry->second)
            {
                if (!isValidAnyRegister(reg) || reg.isVirtual() || reg.isInstructionPointer() || reg.isNoBase())
                {
                    return reportError(context, phase, std::format("forbidden-register map for {} contains unknown concrete register {}", virtualReg.packed, reg.packed));
                }

                regs.push_back(reg.packed);
            }

            sortRegisterPacks(regs);
            if (std::ranges::adjacent_find(regs) != regs.end())
            {
                return reportError(context, phase, std::format("forbidden-register map for {} contains duplicate concrete registers", virtualReg.packed));
            }
        }

        return Result::Continue;
    }
}

bool MicroVerify::isEnabled(const MicroPassContext& context)
{
    return context.validateMicro;
}

Result MicroVerify::reportError(const MicroPassContext& context, std::string_view phase, std::string_view message)
{
    if (shouldLogVerifyError(context))
        Logger::print(*context.taskContext, std::format("[micro-verify] {}{}: {}\n", phase, formatVerifyContext(context), message));

    return Result::Error;
}

Result MicroVerify::verifyAllRegistersVirtual(const MicroPassContext& context, std::string_view phase)
{
    if (!isEnabled(context))
        return Result::Continue;

    if (!context.instructions || !context.operands)
        return Result::Continue;

    uint32_t instructionIdx = 0;
    for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it, ++instructionIdx)
    {
        const MicroInstr& inst = *it;
        if (!inst.numOperands || inst.opsRef.isInvalid())
            continue;

        const MicroInstrOperand* ops = context.operands->ptr(inst.opsRef);
        if (!ops)
            continue;

        const MicroInstrDef& info   = MicroInstr::info(inst.op);
        const auto           modes  = info.resolvedRegModes(ops);
        const bool           hasMem = info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands);

        for (size_t operandIndex = 0; operandIndex < modes.size(); ++operandIndex)
        {
            const bool isMemBase = hasMem && operandIndex == info.memBaseOperandIndex;
            if (modes[operandIndex] == MicroInstrRegMode::None && !isMemBase)
                continue;

            SWC_RESULT(verifyVirtualRegisterOperand(context, phase, instructionIdx, operandIndex, ops[operandIndex].reg));
        }
    }

    return Result::Continue;
}

uint64_t MicroVerify::computeStructuralHash(const MicroPassContext& context)
{
    if (!isEnabled(context))
        return 0;

    if (!context.instructions || !context.operands)
        return 0;

    uint64_t hash = K_HASH_OFFSET_BASIS;

    // Relocation hashes follow instruction order, independent of storage slot assignment.
    std::vector instructionOrdinalByRef(context.instructions->slotCount(), K_ORDINAL_INVALID);

    uint32_t instructionOrdinal = 0;
    for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
    {
        instructionOrdinalByRef[it.current.get()] = instructionOrdinal++;

        const MicroInstr& inst = *it;

        mixHash(hash, static_cast<uint8_t>(inst.op));
        mixHash(hash, inst.numOperands);
        mixDebugSourceInfoHash(hash, inst.debugSourceInfo);

        if (!inst.numOperands)
        {
            mixHash(hash, 0);
            continue;
        }

        const bool hasValidOperandStorage = inst.opsRef.isValid() && inst.opsRef.get() + inst.numOperands <= context.operands->count();
        mixHash(hash, hasValidOperandStorage ? 1 : 0);
        if (!hasValidOperandStorage)
        {
            mixHash(hash, inst.opsRef.isValid() ? inst.opsRef.get() : K_HASH_INVALID);
            continue;
        }

        const MicroInstrOperand* ops = context.operands->ptr(inst.opsRef);
        for (uint32_t operandIndex = 0; operandIndex < inst.numOperands; ++operandIndex)
        {
            mixHash(hash, ops[operandIndex].valueU64);
            mixHash(hash, ops[operandIndex].valueInt.hash());
        }
    }

    if (context.builder)
    {
        const auto& relocations = context.builder->codeRelocations();
        mixHash(hash, relocations.size());

        for (const auto& relocation : relocations)
        {
            mixHash(hash, static_cast<uint8_t>(relocation.kind));
            mixHash(hash, relocation.targetAddress);
            mixHash(hash, relocation.constantRef.isValid() ? relocation.constantRef.get() : K_HASH_INVALID);
            mixHash(hash, relocation.constantShard);
            mixHash(hash, relocation.constantOffset);
            mixHash(hash, relocation.constantCopySize);
            mixHash(hash, relocation.targetSymbol ? reinterpret_cast<uintptr_t>(relocation.targetSymbol) : 0);

            if (relocation.instructionRef.isInvalid())
            {
                mixHash(hash, K_HASH_INVALID);
            }
            else
            {
                const uint32_t refValue = relocation.instructionRef.get();
                const uint32_t ordinal  = refValue < instructionOrdinalByRef.size() ? instructionOrdinalByRef[refValue] : K_ORDINAL_INVALID;
                mixHash(hash, ordinal == K_ORDINAL_INVALID ? K_HASH_INVALID : ordinal);
            }
        }

        const auto entries = sortedForbiddenRegisterEntries(context.builder->virtualRegForbiddenPhysRegs());
        mixHash(hash, entries.size());

        for (const auto* entry : entries)
        {
            mixHash(hash, entry->first.packed);

            const auto regs = sortedRegisterPacks(entry->second);
            mixHash(hash, regs.size());
            for (const uint32_t regPacked : regs)
                mixHash(hash, regPacked);
        }
    }

    return hash;
}

Result MicroVerify::verify(const MicroPassContext& context, std::string_view phase, uint64_t* outStructuralHash)
{
    if (!isEnabled(context))
        return Result::Continue;

    if (!context.instructions)
        return reportError(context, phase, "missing instruction storage");

    if (!context.operands)
        return reportError(context, phase, "missing operand storage");

    if (outStructuralHash)
        *outStructuralHash = K_HASH_OFFSET_BASIS;

    const uint32_t instructionSlotCount     = context.instructions->slotCount();
    uint32_t       iteratedInstructionCount = 0;

    std::vector<uint32_t> instructionOrdinalByRef;
    std::vector<uint8_t>  definedLabels;
    std::vector<uint32_t> jumpTargets;
    std::vector<uint32_t> relocationExpectedRefs;
    std::vector<uint32_t> relocationCountByRef;

    // Relocation hashes use instruction order rather than storage slot assignment.
    if (outStructuralHash)
        instructionOrdinalByRef.assign(instructionSlotCount, K_ORDINAL_INVALID);

    jumpTargets.reserve(context.instructions->count() / 2 + 1);
    if (context.builder)
    {
        relocationExpectedRefs.reserve(context.instructions->count() / 8 + 1);
        relocationCountByRef.resize(instructionSlotCount);
    }

    for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
    {
        const MicroInstrRef instructionRef = it.current;
        const MicroInstr&   inst           = *it;
        const uint32_t      instructionIdx = iteratedInstructionCount++;

        if (outStructuralHash)
            instructionOrdinalByRef[instructionRef.get()] = instructionIdx;

        const MicroInstrOperand* ops = nullptr;
        if (inst.numOperands == 0)
        {
            if (inst.opsRef.isValid())
            {
                return reportError(context, phase, std::format("instruction #{} (ref={}) has zero operands but a valid operand ref {}", instructionIdx, instructionRef.get(), inst.opsRef.get()));
            }
        }
        else
        {
            if (inst.opsRef.isInvalid())
            {
                return reportError(context, phase, std::format("instruction #{} (ref={}) has {} operands but its operand ref does not resolve", instructionIdx, instructionRef.get(), inst.numOperands));
            }

            const uint64_t operandEnd = static_cast<uint64_t>(inst.opsRef.get()) + inst.numOperands;
            if (operandEnd > context.operands->count())
            {
                return reportError(context, phase, std::format("instruction #{} (ref={}) references operands [{}..{}) outside storage size {}", instructionIdx, instructionRef.get(), inst.opsRef.get(), operandEnd, context.operands->count()));
            }

            ops = context.operands->ptr(inst.opsRef);
            if (!ops)
                return reportError(context, phase, std::format("instruction #{} (ref={}) cannot resolve operand storage", instructionIdx, instructionRef.get()));
        }

        SWC_RESULT(verifyInstructionShape(context, phase, instructionIdx, instructionRef, inst, ops));
        if (ops)
            SWC_RESULT(verifyInstructionRegisters(context, phase, instructionIdx, inst, ops));

        if (outStructuralHash)
        {
            mixHash(*outStructuralHash, static_cast<uint8_t>(inst.op));
            mixHash(*outStructuralHash, inst.numOperands);
            mixDebugSourceInfoHash(*outStructuralHash, inst.debugSourceInfo);

            if (!inst.numOperands)
            {
                mixHash(*outStructuralHash, 0);
            }
            else
            {
                mixHash(*outStructuralHash, 1);
                for (uint32_t operandIndex = 0; operandIndex < inst.numOperands; ++operandIndex)
                {
                    mixHash(*outStructuralHash, ops[operandIndex].valueU64);
                    mixHash(*outStructuralHash, ops[operandIndex].valueInt.hash());
                }
            }
        }

        if (inst.op == MicroInstrOpcode::Label)
        {
            const uint32_t label = static_cast<uint32_t>(ops[0].valueU64);
            if (label >= definedLabels.size())
                definedLabels.resize(static_cast<size_t>(label) + 1);

            if (definedLabels[label])
            {
                return reportError(context, phase, std::format("duplicate label definition for id {}", label));
            }

            definedLabels[label] = 1;
        }
        else if (inst.op == MicroInstrOpcode::JumpCond)
        {
            jumpTargets.push_back(static_cast<uint32_t>(ops[2].valueU64));
        }

        if (context.builder && expectsRelocation(inst.op))
            relocationExpectedRefs.push_back(instructionRef.get());
    }

    if (iteratedInstructionCount != context.instructions->count())
    {
        return reportError(context, phase, std::format("instruction iteration visits {} entries, but storage reports {}", iteratedInstructionCount, context.instructions->count()));
    }

    for (const uint32_t label : jumpTargets)
    {
        if (label >= definedLabels.size() || !definedLabels[label])
            return reportError(context, phase, std::format("jump targets undefined label {}", label));
    }

    if (context.builder)
    {
        const auto& relocations = context.builder->codeRelocations();
        if (outStructuralHash)
            mixHash(*outStructuralHash, relocations.size());

        for (size_t relocationIdx = 0; relocationIdx < relocations.size(); ++relocationIdx)
        {
            const MicroRelocation& relocation = relocations[relocationIdx];
            if (relocation.instructionRef.isInvalid())
            {
                return reportError(context, phase, std::format("relocation #{} has an instruction ref that does not resolve", relocationIdx));
            }

            const MicroInstr* inst = context.instructions->ptr(relocation.instructionRef);
            if (!inst)
            {
                return reportError(context, phase, std::format("relocation #{} points to dead or missing instruction ref {}", relocationIdx, relocation.instructionRef.get()));
            }

            SWC_RESULT(verifyRelocation(context, phase, static_cast<uint32_t>(relocationIdx), relocation, *inst));
            relocationCountByRef[relocation.instructionRef.get()]++;

            if (outStructuralHash)
            {
                mixHash(*outStructuralHash, static_cast<uint8_t>(relocation.kind));
                mixHash(*outStructuralHash, relocation.targetAddress);
                mixHash(*outStructuralHash, relocation.constantRef.isValid() ? relocation.constantRef.get() : K_HASH_INVALID);
                mixHash(*outStructuralHash, relocation.constantShard);
                mixHash(*outStructuralHash, relocation.constantOffset);
                mixHash(*outStructuralHash, relocation.constantCopySize);
                mixHash(*outStructuralHash, relocation.targetSymbol ? reinterpret_cast<uintptr_t>(relocation.targetSymbol) : 0);

                const uint32_t refValue = relocation.instructionRef.get();
                const uint32_t ordinal  = refValue < instructionOrdinalByRef.size() ? instructionOrdinalByRef[refValue] : K_ORDINAL_INVALID;
                mixHash(*outStructuralHash, ordinal == K_ORDINAL_INVALID ? K_HASH_INVALID : ordinal);
            }
        }

        for (const uint32_t instructionRefValue : relocationExpectedRefs)
        {
            const auto count = instructionRefValue < relocationCountByRef.size() ? relocationCountByRef[instructionRefValue] : 0u;
            if (count != 1)
            {
                return reportError(context, phase, std::format("instruction ref {} needs exactly one relocation, found {}", instructionRefValue, count));
            }
        }

        SWC_RESULT(verifyForbiddenRegisterMap(context, phase));

        if (outStructuralHash)
        {
            const auto entries = sortedForbiddenRegisterEntries(context.builder->virtualRegForbiddenPhysRegs());
            mixHash(*outStructuralHash, entries.size());
            for (const auto* entry : entries)
            {
                mixHash(*outStructuralHash, entry->first.packed);

                const auto regs = sortedRegisterPacks(entry->second);
                mixHash(*outStructuralHash, regs.size());
                for (const uint32_t regPacked : regs)
                    mixHash(*outStructuralHash, regPacked);
            }
        }
    }

    return Result::Continue;
}

SWC_END_NAMESPACE();

#endif
