#include "pch.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/ABI/ABITypeNormalize.h"
#include "Backend/Micro/MicroGuardReport.h"
#include "Backend/Micro/MicroOptimizerStats.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/MicroPrinter.h"
#include "Backend/Micro/Passes/Pass.SsaValuePropagation.Internal.h"
#include "Compiler/Lexer/SourceView.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantStorageLayout.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Symbol/Symbol.h"
#include "Compiler/SourceFile.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Main/TaskContext.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    uint8_t narrowSystemVIntegerArguments(TaskContext& ctx, const CallConv& conv, const SymbolFunction& function)
    {
        if (!function.returnTypeRef().isValid() || function.isClosure() || function.isFallible())
            return 0;
        if (ABITypeNormalize::normalize(ctx, conv, ctx.typeMgr().get(function.returnTypeRef()), ABITypeNormalize::Usage::Return).isIndirect)
            return 0;

        uint8_t  mask = 0;
        uint32_t lane = 0;
        for (const SymbolVariable* parameter : function.parameters())
        {
            if (lane == conv.intArgRegs.size())
                break;
            const auto type = ABITypeNormalize::normalize(ctx, conv, ctx.typeMgr().get(parameter->typeRef()), ABITypeNormalize::Usage::Argument);
            // A classified aggregate can claim multiple argument lanes. The
            // scalar prefix still has the known register assignments.
            if (type.isSystemVStorage() || type.isVoid)
                break;
            if (type.isFloat)
                continue;
            if (!type.isIndirect && type.numBits <= 32)
                mask |= static_cast<uint8_t>(1u << lane);
            ++lane;
        }
        return mask;
    }

    MicroRelocation::Kind dataSegmentRelocationKind(const DataSegmentKind kind)
    {
        switch (kind)
        {
            case DataSegmentKind::Compiler:
                return MicroRelocation::Kind::CompilerAddress;
            case DataSegmentKind::GlobalZero:
                return MicroRelocation::Kind::GlobalZeroAddress;
            case DataSegmentKind::GlobalInit:
                return MicroRelocation::Kind::GlobalInitAddress;
            case DataSegmentKind::Zero:
                return MicroRelocation::Kind::ConstantAddress;
        }

        SWC_UNREACHABLE();
    }

    void resolveConstantSource(uint32_t& outShardIndex, uint32_t& outOffset, TaskContext* ctx, const ConstantRef constantRef, const uint64_t value)
    {
        outShardIndex = INVALID_REF;
        outOffset     = INVALID_REF;

        if (!constantRef.isValid() || !value || !ctx || !ctx->hasCompiler())
            return;

        DataSegmentRef sourceRef;
        if (!ctx->cstMgr().resolveConstantDataSegmentRef(sourceRef, constantRef, reinterpret_cast<const void*>(value)))
            return;

        outShardIndex = sourceRef.shardIndex;
        outOffset     = sourceRef.offset;
    }
}

std::pair<MicroInstrRef, MicroInstr&> MicroBuilder::addInstructionWithRef(MicroInstrOpcode op, uint8_t numOperands)
{
    auto [instRef, inst] = instructions_.emplaceUninit();
    inst->op             = op;
    inst->numOperands    = numOperands;
    if (numOperands)
    {
        // Resizing the operand vector already default-constructs each operand.
        inst->opsRef = operands_.emplaceUninitArray(numOperands).first;
    }
    else
    {
        inst->opsRef = MicroOperandRef::invalid();
    }

    // Every instruction keeps its source for sanity diagnostics and debug tables.
    inst->debugSourceInfo = currentDebugSourceInfo_;
    if (currentSourceWarningPolicy_)
    {
        if (!sourceWarningPolicies_)
            sourceWarningPolicies_.emplace();
        sourceWarningPolicies_->insert_or_assign(instRef, currentSourceWarningPolicy_);
    }
    return {instRef, *(inst)};
}

MicroInstr& MicroBuilder::addInstruction(MicroInstrOpcode op, uint8_t numOperands)
{
    return addInstructionWithRef(op, numOperands).second;
}

void MicroBuilder::setCurrentSourceWarningPolicy(const WarningPolicy* policy)
{
    currentSourceWarningPolicy_ = policy && !policy->empty() ? policy : nullptr;
}

const WarningPolicy* MicroBuilder::sourceWarningPolicy(const MicroInstrRef instruction) const
{
    if (!sourceWarningPolicies_)
        return nullptr;
    const auto found = sourceWarningPolicies_->find(instruction);
    return found == sourceWarningPolicies_->end() ? nullptr : found->second;
}

void MicroBuilder::inheritSourceWarningPolicy(const MicroInstrRef instruction, const MicroInstrRef source)
{
    if (const WarningPolicy* policy = sourceWarningPolicy(source))
        sourceWarningPolicies_->insert_or_assign(instruction, policy);
}

void MicroBuilder::appendWarningPolicyCacheIdentity(ByteArray& identity) const
{
    ctx().cmdLine().warningPolicy.appendCacheIdentity(identity);
    ctx().compiler().warningPolicy().appendCacheIdentity(identity);
    if (!sourceWarningPolicies_)
    {
        identity.appendLe32(INVALID_REF);
        return;
    }
    const WarningPolicy* previous = nullptr;
    uint32_t             index    = 0;
    for (auto it = instructions_.view().begin(); it != instructions_.view().end(); ++it, ++index)
    {
        const WarningPolicy* policy = sourceWarningPolicy(it.current);
        if (policy == previous)
            continue;
        identity.appendLe32(index);
        if (policy)
            policy->appendCacheIdentity(identity);
        else
            WarningPolicy{}.appendCacheIdentity(identity);
        previous = policy;
    }
    identity.appendLe32(INVALID_REF);
}

void MicroBuilder::setCurrentDebugSourceCodeRef(const SourceCodeRef& sourceCodeRef)
{
    currentDebugSourceInfo_.sourceCodeRef = sourceCodeRef;
}

uint32_t MicroBuilder::addDebugInlineSite(const DebugInlineSite& site)
{
    SWC_ASSERT(site.parent <= debugInlineSites_.size() && debugInlineSites_.size() < UINT32_MAX);
    debugInlineSites_.push_back(site);
    return static_cast<uint32_t>(debugInlineSites_.size());
}

void MicroBuilder::setCurrentDebugNoStep(const bool value)
{
    currentDebugSourceInfo_.debugNoStep = value;
}

void MicroBuilder::setCurrentSanityMaskOverride(const uint16_t mask, const bool enabled)
{
    currentDebugSourceInfo_.sanityMaskOverride    = mask;
    currentDebugSourceInfo_.hasSanityMaskOverride = enabled;
}

void MicroBuilder::addRelocation(const MicroRelocation& relocation)
{
    SWC_ASSERT((relocation.constantShard == INVALID_REF) == (relocation.constantOffset == INVALID_REF));
    if (relocation.requiresConstantCopy())
    {
        SWC_ASSERT(relocation.kind == MicroRelocation::Kind::ConstantAddress);
        SWC_ASSERT(relocation.form == MicroRelocation::Form::Relative32);
        SWC_ASSERT(relocation.hasConstantSource());
    }

    if (relocation.constantRef.isValid())
    {
        SWC_ASSERT(relocation.kind == MicroRelocation::Kind::ConstantAddress);
        SWC_ASSERT(!relocation.hasConstantSource() || relocation.constantShard < ConstantStorageLayout::SHARD_COUNT);
    }
    else if (relocation.hasConstantSource())
    {
        // A payload interned straight into the constant segment. No constant
        // declaration owns it, so there is no ConstantRef to name it by - the
        // data-segment location is the whole identity, and it is what both
        // backends resolve the target from.
        SWC_ASSERT(relocation.kind == MicroRelocation::Kind::ConstantAddress);
        SWC_ASSERT(relocation.constantShard < ConstantStorageLayout::SHARD_COUNT);
    }
    else if (relocation.targetSymbol)
    {
        const bool functionTarget = (relocation.kind == MicroRelocation::Kind::LocalFunctionAddress || relocation.kind == MicroRelocation::Kind::ForeignFunctionAddress) && relocation.targetSymbol->isFunction();
        const bool globalTarget   = (relocation.kind == MicroRelocation::Kind::GlobalZeroAddress || relocation.kind == MicroRelocation::Kind::GlobalInitAddress) && relocation.targetSymbol->isVariable();
        SWC_ASSERT(functionTarget || globalTarget);
    }
    else
    {
        SWC_ASSERT(relocation.kind == MicroRelocation::Kind::CompilerAddress ||
                   relocation.kind == MicroRelocation::Kind::GlobalZeroAddress ||
                   relocation.kind == MicroRelocation::Kind::GlobalInitAddress);
        SWC_ASSERT(relocation.targetAddress <= std::numeric_limits<uint32_t>::max());
    }

    relocations_.push_back(relocation);
}

bool MicroBuilder::invalidateRelocationForInstruction(MicroInstrRef instructionRef)
{
    bool changed = false;
    for (MicroRelocation& reloc : relocations_)
    {
        if (reloc.instructionRef != instructionRef)
            continue;

        reloc.instructionRef   = MicroInstrRef::invalid();
        hasRelocationsToPrune_ = true;
        changed                = true;
    }

    return changed;
}

bool MicroBuilder::pruneDeadRelocations()
{
    const auto removed     = std::erase_if(relocations_, [this](const MicroRelocation& reloc) {
        return !instructions_.ptr(reloc.instructionRef);
    });
    hasRelocationsToPrune_ = false;

    // Nothing is keyed by an erased instruction any more, so its slot can be
    // handed out again. Doing this here and nowhere else is what keeps a
    // recycled reference from carrying a dead relocation onto a new
    // instruction - a wrong patch target, not a crash at the point of reuse.
    instructions_.releaseErasedRefs();

    return removed != 0;
}

namespace
{
    template<typename T>
    const T& tableOrEmpty(const std::optional<T>& table)
    {
        static const T EMPTY;
        return table ? *table : EMPTY;
    }

    template<typename T>
    T& ensureTable(std::optional<T>& table)
    {
        if (!table)
            table.emplace();
        return *table;
    }
}

const std::unordered_map<MicroReg, SmallVector<MicroReg>>& MicroBuilder::virtualRegForbiddenPhysRegs() const
{
    return tableOrEmpty(virtualRegForbiddenPhysRegs_);
}

const std::unordered_set<MicroReg>& MicroBuilder::preservedVirtualCopyRegs() const
{
    return tableOrEmpty(preservedVirtualCopyRegs_);
}

const std::unordered_set<MicroReg>& MicroBuilder::immutableStorageBases() const
{
    return tableOrEmpty(immutableStorageBases_);
}

const std::unordered_set<MicroReg>& MicroBuilder::forwardableStorageBases() const
{
    return tableOrEmpty(forwardableStorageBases_);
}

void MicroBuilder::addVirtualRegForbiddenPhysReg(MicroReg virtualReg, MicroReg forbiddenReg)
{
    SWC_ASSERT(virtualReg.isVirtual());
    SWC_ASSERT(forbiddenReg.isValid());
    SWC_ASSERT(!forbiddenReg.isVirtual());

    auto& forbiddenRegs = ensureTable(virtualRegForbiddenPhysRegs_)[virtualReg];
    for (const auto reg : forbiddenRegs)
    {
        if (reg == forbiddenReg)
            return;
    }

    forbiddenRegs.push_back(forbiddenReg);
}

void MicroBuilder::addVirtualRegForbiddenPhysRegs(MicroReg virtualReg, MicroRegSpan forbiddenRegs)
{
    SWC_ASSERT(virtualReg.isVirtual());
    if (forbiddenRegs.empty())
        return;

    auto& storedRegs = ensureTable(virtualRegForbiddenPhysRegs_)[virtualReg];
    for (const auto forbiddenReg : forbiddenRegs)
    {
        SWC_ASSERT(forbiddenReg.isValid());
        SWC_ASSERT(!forbiddenReg.isVirtual());
        if (std::ranges::find(storedRegs, forbiddenReg) == storedRegs.end())
            storedRegs.push_back(forbiddenReg);
    }
}

void MicroBuilder::mergeVirtualRegForbiddenPhysRegs(MicroReg fromReg, MicroReg toReg)
{
    if (!fromReg.isVirtual() || !toReg.isVirtual() || fromReg == toReg)
        return;

    if (!virtualRegForbiddenPhysRegs_)
        return;
    const auto it = virtualRegForbiddenPhysRegs_->find(fromReg);
    if (it == virtualRegForbiddenPhysRegs_->end())
        return;

    addVirtualRegForbiddenPhysRegs(toReg, it->second.span());
}

bool MicroBuilder::isVirtualRegPhysRegForbidden(MicroReg virtualReg, MicroReg physReg) const
{
    if (!virtualReg.isVirtual())
        return false;

    if (!physReg.isValid() || physReg.isVirtual())
        return false;

    if (!virtualRegForbiddenPhysRegs_)
        return false;
    const auto it = virtualRegForbiddenPhysRegs_->find(virtualReg);
    if (it == virtualRegForbiddenPhysRegs_->end())
        return false;

    for (const auto forbiddenReg : it->second)
    {
        if (forbiddenReg == physReg)
            return true;
    }

    return false;
}

bool MicroBuilder::isVirtualRegPhysRegForbidden(uint32_t virtualRegKey, MicroReg physReg) const
{
    MicroReg virtualReg = MicroReg::invalid();
    virtualReg.packed   = virtualRegKey;
    return isVirtualRegPhysRegForbidden(virtualReg, physReg);
}

void MicroBuilder::preserveVirtualCopy(MicroReg virtualReg)
{
    if (!virtualReg.isVirtual())
        return;

    ensureTable(preservedVirtualCopyRegs_).insert(virtualReg);
}

bool MicroBuilder::shouldPreserveVirtualCopy(MicroReg virtualReg) const
{
    return virtualReg.isVirtual() && preservedVirtualCopyRegs_ && preservedVirtualCopyRegs_->contains(virtualReg);
}

void MicroBuilder::markImmutableStorageBase(MicroReg virtualReg, bool forwardable)
{
    if (!virtualReg.isVirtualInt())
        return;

    ensureTable(immutableStorageBases_).insert(virtualReg);
    if (forwardable)
        ensureTable(forwardableStorageBases_).insert(virtualReg);
}

uint32_t MicroBuilder::nextVirtualIntRegIndexHint() const
{
    uint32_t nextIndex = 1;
    for (const auto key : virtualRegForbiddenPhysRegs() | std::views::keys)
    {
        if (!key.isVirtualInt())
            continue;

        if (key.index() < MicroReg::K_MAX_INDEX)
            nextIndex = std::max(nextIndex, key.index() + 1);
        else
            return MicroReg::K_MAX_INDEX;
    }

    // A pass that mints a register must not reuse the index of a marked
    // base the optimizer has since removed: the mark would follow the index.
    for (const MicroReg key : immutableStorageBases())
    {
        if (key.index() < MicroReg::K_MAX_INDEX)
            nextIndex = std::max(nextIndex, key.index() + 1);
        else
            return MicroReg::K_MAX_INDEX;
    }

    return nextIndex;
}

const MicroControlFlowGraph& MicroBuilder::controlFlowGraph()
{
    const uint64_t storageRevision = instructions_.revision();
    if (hasControlFlowGraph_ && controlFlowGraphStorageRevision_ == storageRevision)
        return controlFlowGraph_;

    controlFlowGraph_.build(instructions_, operands_);
    controlFlowGraphStorageRevision_ = storageRevision;
    hasControlFlowGraph_             = true;
    return controlFlowGraph_;
}

void MicroBuilder::invalidateControlFlowGraph()
{
    hasControlFlowGraph_ = false;
}

// False only when no jump goes backward. The answer comes from the graph an earlier reader built,
// and stays conservative rather than building one.
bool MicroBuilder::mayHaveLoop() const
{
    if (!hasLabelReferences())
        return false;
    if (!hasControlFlowGraph_ || controlFlowGraphStorageRevision_ != instructions_.revision())
        return true;
    return controlFlowGraph_.hasLoop();
}

void MicroBuilder::emitPush(MicroReg reg)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::Push, 1);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
}

void MicroBuilder::emitPop(MicroReg reg)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::Pop, 1);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
}

void MicroBuilder::emitNop()
{
    addInstruction(MicroInstrOpcode::Nop, 0);
}

void MicroBuilder::emitTrap()
{
    addInstruction(MicroInstrOpcode::Trap, 0);
}

void MicroBuilder::emitBreakpoint()
{
    addInstruction(MicroInstrOpcode::Breakpoint, 0);
}

void MicroBuilder::emitCpuId()
{
    addInstruction(MicroInstrOpcode::CpuId, 0);
}

void MicroBuilder::emitXGetBv()
{
    addInstruction(MicroInstrOpcode::XGetBv, 0);
}

void MicroBuilder::emitVecClmulXorQuadRun(MicroReg state, MicroReg input, MicroReg groups, bool shuffle)
{
    const auto& inst = addInstruction(MicroInstrOpcode::VecClmulXorQuadRun, 4);
    auto*       ops  = inst.ops(operands_);
    ops[0].reg       = state;
    ops[1].reg       = input;
    ops[2].reg       = groups;
    ops[3].valueU64  = shuffle ? 1 : 0;
}

void MicroBuilder::emitVecWeightedByteSums(MicroReg result, MicroReg input, MicroReg weights, MicroReg groups)
{
    // R8 carries the coefficients into the encoder's resident loop.
    constexpr MicroReg weightsReg = MicroReg::intReg(8);
    if (weights != weightsReg)
        emitLoadRegReg(weightsReg, weights, MicroOpBits::B64);
    const auto& inst = addInstruction(MicroInstrOpcode::VecWeightedByteSums, 3);
    auto*       ops  = inst.ops(operands_);
    ops[0].reg       = result;
    ops[1].reg       = input;
    ops[2].reg       = groups;
}

void MicroBuilder::emitVecCarrylessProductSum16(MicroReg result, MicroReg input, MicroReg factors, MicroReg shuffle)
{
    // XMM6 carries the shuffle as a fixed input to the encoder operation.
    emitLoadRegReg(MicroReg::floatReg(6), shuffle, MicroOpBits::B128);
    const auto& inst = addInstruction(MicroInstrOpcode::VecCarrylessProductSum16, 3);
    auto*       ops  = inst.ops(operands_);
    ops[0].reg       = result;
    ops[1].reg       = input;
    ops[2].reg       = factors;
}

void MicroBuilder::emitVecClmulXor(MicroReg value, MicroReg factor, MicroReg addend, uint8_t first, uint8_t second, bool quad)
{
    const auto& inst = addInstruction(quad ? MicroInstrOpcode::VecClmulXorQuad : MicroInstrOpcode::VecClmulXorPair, 5);
    auto*       ops  = inst.ops(operands_);
    ops[0].reg       = value;
    ops[1].reg       = factor;
    ops[2].reg       = addend;
    ops[3].valueU64  = first;
    ops[4].valueU64  = second;
}

void MicroBuilder::emitPrefetch(MicroReg addrReg)
{
    const auto& inst           = addInstruction(MicroInstrOpcode::Prefetch, 1);
    inst.ops(operands_)[0].reg = addrReg;
}

void MicroBuilder::emitSanityInvalidate(MicroReg addrReg, uint64_t sizeInBytes)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::SanityInvalidate, 2);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = addrReg;
    ops[1].valueU64         = sizeInBytes;
}

void MicroBuilder::emitSanityRelease(MicroReg addrReg, uint64_t offset)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::SanityRelease, 2);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = addrReg;
    ops[1].valueU64         = offset;
}

void MicroBuilder::emitSanityIntDivision(MicroReg dividend, MicroReg divisor, MicroOpBits bits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::SanityIntDivision, 3);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = dividend;
    ops[1].reg              = divisor;
    ops[2].opBits           = bits;
}

MicroLabelRef MicroBuilder::createLabel()
{
    const MicroLabelRef labelRef(static_cast<uint32_t>(labels_.size()));
    labels_.push_back(MicroInstrRef::invalid());
    return labelRef;
}

void MicroBuilder::placeLabel(MicroLabelRef labelRef)
{
    SWC_ASSERT(labelRef.get() < labels_.size());
    SWC_ASSERT(labels_[labelRef.get()].isInvalid());

    auto [instRef, inst]    = addInstructionWithRef(MicroInstrOpcode::Label, 1);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].valueU64         = labelRef.get();
    labels_[labelRef.get()] = instRef;
}

void MicroBuilder::emitRet()
{
    addInstruction(MicroInstrOpcode::Ret, 0);
}

void MicroBuilder::emitCallLocal(const Symbol* targetSymbol, const CallConvKind callConv, const uint8_t intArgMask, const CallFloatArgs floatArgMask, const bool fixedSystemVPrototype)
{
    SWC_ASSERT(targetSymbol && targetSymbol->isFunction());
    const SymbolFunction& targetFunction = targetSymbol->cast<SymbolFunction>();
    SWC_ASSERT(!targetFunction.isForeign());

    auto [instRef, inst]   = addInstructionWithRef(MicroInstrOpcode::CallLocal, 4);
    MicroInstrOperand* ops = inst.ops(operands_);
    ops[0].callConv        = callConv;
    ops[1].valueU32        = intArgMask;
    ops[2].valueU32        = floatArgMask.widths | (fixedSystemVPrototype ? MicroInstr::K_CALL_FIXED_SYSTEM_V_PROTOTYPE : 0);
    ops[3].valueU64        = K_CALL_CLOBBERS_ALL;

    addRelocation({
        .kind           = MicroRelocation::Kind::LocalFunctionAddress,
        .instructionRef = instRef,
        .targetAddress  = 0,
        .targetSymbol   = const_cast<Symbol*>(targetSymbol),
        .constantRef    = ConstantRef::invalid(),
    });
}

void MicroBuilder::emitCallExtern(const Symbol* targetSymbol, const CallConvKind callConv, const uint8_t intArgMask, const CallFloatArgs floatArgMask, const bool fixedSystemVPrototype)
{
    SWC_ASSERT(targetSymbol && targetSymbol->isFunction());
    const SymbolFunction& targetFunction = targetSymbol->cast<SymbolFunction>();
    SWC_ASSERT(targetFunction.isForeign());

    const CallConv& conv              = CallConv::get(callConv);
    const uint32_t  narrowIntegerArgs = fixedSystemVPrototype && intArgMask && intArgMask != K_CALL_ARG_MASK_ALL && conv.isSystemVAMD64
                                            ? narrowSystemVIntegerArguments(ctx(), conv, targetFunction) & intArgMask
                                            : 0;

    const uint32_t argumentFlags = (fixedSystemVPrototype ? MicroInstr::K_CALL_FIXED_SYSTEM_V_PROTOTYPE : 0) |
                                   (narrowIntegerArgs << MicroInstr::K_CALL_SYSTEM_V_NARROW_INT_ARG_SHIFT);

    auto [instRef, inst]   = addInstructionWithRef(MicroInstrOpcode::CallExtern, 4);
    MicroInstrOperand* ops = inst.ops(operands_);
    ops[0].callConv        = callConv;
    ops[1].valueU32        = intArgMask;
    ops[2].valueU32        = floatArgMask.widths | argumentFlags;
    ops[3].valueU64        = K_CALL_CLOBBERS_ALL;

    addRelocation({
        .kind           = MicroRelocation::Kind::ForeignFunctionAddress,
        .instructionRef = instRef,
        .targetAddress  = 0,
        .targetSymbol   = const_cast<Symbol*>(targetSymbol),
        .constantRef    = ConstantRef::invalid(),
    });
}

void MicroBuilder::emitCallReg(const MicroReg reg, const CallConvKind callConv, const uint8_t intArgMask, const CallFloatArgs floatArgMask)
{
    // Micro IR models calls as indirect calls carrying the selected calling convention.
    const auto&        inst = addInstruction(MicroInstrOpcode::CallIndirect, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].callConv         = callConv;
    ops[2].valueU32         = intArgMask;
    ops[3].valueU32         = floatArgMask.widths;
}

void MicroBuilder::emitAlignedCallReg(const MicroReg reg, const CallConvKind callConv, const AlignedCallStack stack, const uint8_t intArgMask, const CallFloatArgs floatArgMask)
{
    SWC_ASSERT(stack.alignment > CallConv::get(callConv).stackAlignment && std::has_single_bit(stack.alignment));
    SWC_ASSERT(stack.copySize % sizeof(uint64_t) == 0);
    const auto&        inst = addInstruction(MicroInstrOpcode::CallAlignedIndirect, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].callConv         = callConv;
    // Keep the ordinary call masks in the low word for shared liveness queries.
    ops[2].valueU64 = intArgMask | (static_cast<uint64_t>(stack.copySize) << 32);
    ops[3].valueU64 = floatArgMask.widths | (static_cast<uint64_t>(stack.alignment) << 32);
}

void MicroBuilder::emitJumpToLabel(MicroCond cpuCond, MicroOpBits opBits, MicroLabelRef labelRef)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::JumpCond, 3);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].cpuCond          = cpuCond;
    ops[1].opBits           = opBits;
    ops[2].valueU64         = labelRef.get();
}

void MicroBuilder::emitJumpReg(MicroReg reg, std::span<const MicroLabelRef> targetLabels)
{
    SWC_ASSERT(targetLabels.size() < std::numeric_limits<uint8_t>::max());
    const auto&        inst = addInstruction(MicroInstrOpcode::JumpReg, static_cast<uint8_t>(targetLabels.size() + 1));
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    for (size_t index = 0; index < targetLabels.size(); ++index)
        ops[index + 1].valueU64 = targetLabels[index].get();
}

void MicroBuilder::emitLoadLabelAddress(MicroReg reg, MicroLabelRef labelRef)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadLabelAddress, 2);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].valueU64         = labelRef.get();
}

void MicroBuilder::emitJumpTableData(std::span<const MicroLabelRef> targetLabels)
{
    SWC_ASSERT(!targetLabels.empty());
    SWC_ASSERT(targetLabels.size() <= std::numeric_limits<uint8_t>::max());
    const auto&        inst = addInstruction(MicroInstrOpcode::JumpTableData, static_cast<uint8_t>(targetLabels.size()));
    MicroInstrOperand* ops  = inst.ops(operands_);
    for (size_t index = 0; index < targetLabels.size(); ++index)
        ops[index].valueU64 = targetLabels[index].get();
}

void MicroBuilder::emitLoadRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadRegMem, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].reg              = memReg;
    ops[2].opBits           = opBits;
    ops[3].valueU64         = memOffset;
}

void MicroBuilder::emitLoadVolatileRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadVolatileRegMem, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].reg              = memReg;
    ops[2].opBits           = opBits;
    ops[3].valueU64         = memOffset;
}

void MicroBuilder::emitStoreVolatileMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::StoreVolatileMemReg, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = memReg;
    ops[1].reg              = reg;
    ops[2].opBits           = opBits;
    ops[3].valueU64         = memOffset;
}

void MicroBuilder::emitLoadVecRegMem(MicroReg regDst, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadVecRegMem, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = memReg;
    ops[2].opBits           = opBits;
    ops[3].valueU64         = memOffset;
}

void MicroBuilder::emitStoreVecMemReg(MicroReg memReg, uint64_t memOffset, MicroReg regSrc, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::StoreVecMemReg, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = memReg;
    ops[1].reg              = regSrc;
    ops[2].opBits           = opBits;
    ops[3].valueU64         = memOffset;
}

void MicroBuilder::emitVecShuffleRegRegImm(MicroReg regDst, MicroReg regSrc, uint8_t control, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::VecShuffleRegRegImm, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = regSrc;
    ops[2].opBits           = opBits;
    ops[3].valueU64         = control;
}

void MicroBuilder::emitVecGatherS32(MicroReg regDst, MicroReg baseReg, MicroReg indicesReg)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::VecGatherS32, 3);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = baseReg;
    ops[2].reg              = indicesReg;
}

void MicroBuilder::emitVecUnaryRegMem(MicroReg regDst, MicroReg memReg, uint64_t memOffset, MicroOp op, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::VecUnaryRegMem, 5);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = memReg;
    ops[2].opBits           = opBits;
    ops[3].valueU64         = memOffset;
    ops[4].microOp          = op;
}

void MicroBuilder::emitVecInsertHigh64Amc(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::VecInsertHigh64Amc, 7);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = regBase;
    ops[2].reg              = regMul;
    ops[3].opBits           = MicroOpBits::B64;
    ops[4].opBits           = opBitsBaseMul;
    ops[5].valueU64         = mulValue;
    ops[6].valueU64         = addValue;
}

void MicroBuilder::emitVecUnaryAmcRegMem(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, MicroOp op, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::VecUnaryAmcRegMem, 8);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = regBase;
    ops[2].reg              = regMul;
    ops[3].opBits           = opBits;
    ops[4].opBits           = opBitsBaseMul;
    ops[5].valueU64         = mulValue;
    ops[6].valueU64         = addValue;
    ops[7].microOp          = op;
}

void MicroBuilder::emitVecUnaryRegReg(MicroReg regDst, MicroReg regSrc, MicroOp op, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::VecUnaryRegReg, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = regSrc;
    ops[2].opBits           = opBits;
    ops[3].microOp          = op;
}

void MicroBuilder::emitOpTernaryRegRegRegImm(MicroReg regDst, MicroReg regSrc1, MicroReg regSrc2, uint8_t value, MicroOp op, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::OpTernaryRegRegRegImm, 6);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = regSrc1;
    ops[2].reg              = regSrc2;
    ops[3].opBits           = opBits;
    ops[4].microOp          = op;
    ops[5].valueU64         = value;
}

void MicroBuilder::emitLoadRegImm(MicroReg reg, const ApInt& value, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadRegImm, 3);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].opBits           = opBits;
    ops[2].setImmediateValue(value);
}

void MicroBuilder::emitLoadRegPtrImm(MicroReg reg, uint64_t value)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadRegPtrImm, 3);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].opBits           = MicroOpBits::B64;
    ops[2].valueU64         = value;
}

void MicroBuilder::emitLoadRegTlsSlot(MicroReg dstReg, MicroReg indexReg)
{
    auto [instRef, inst]   = addInstructionWithRef(MicroInstrOpcode::LoadRegTlsSlot, 2);
    MicroInstrOperand* ops = inst.ops(operands_);
    ops[0].reg             = dstReg;
    ops[1].reg             = indexReg;
}

void MicroBuilder::emitLoadRegThreadMem(MicroReg dstReg, MicroReg offsetReg)
{
    auto [instRef, inst]   = addInstructionWithRef(MicroInstrOpcode::LoadRegThreadMem, 2);
    MicroInstrOperand* ops = inst.ops(operands_);
    ops[0].reg             = dstReg;
    ops[1].reg             = offsetReg;
}

void MicroBuilder::emitLoadRegPtrReloc(MicroReg reg, uint64_t value, ConstantRef constantRef, const Symbol* targetSymbol)
{
    const bool hasFunctionTarget = targetSymbol && targetSymbol->isFunction();
    const bool hasConstantTarget = constantRef.isValid();
    SWC_ASSERT(!targetSymbol || hasFunctionTarget);
    SWC_ASSERT(hasConstantTarget || hasFunctionTarget);

    // Record relocation metadata so the emitter/JIT can patch the final absolute target.
    auto    relocationKind         = MicroRelocation::Kind::ConstantAddress;
    Symbol* relocationTargetSymbol = nullptr;
    if (hasFunctionTarget)
    {
        const SymbolFunction& targetFunction = targetSymbol->cast<SymbolFunction>();
        relocationKind                       = targetFunction.isForeign() ? MicroRelocation::Kind::ForeignFunctionAddress : MicroRelocation::Kind::LocalFunctionAddress;
        relocationTargetSymbol               = const_cast<Symbol*>(targetSymbol);
    }

    auto [instRef, inst]   = addInstructionWithRef(MicroInstrOpcode::LoadRegPtrReloc, 3);
    MicroInstrOperand* ops = inst.ops(operands_);
    ops[0].reg             = reg;
    ops[1].opBits          = MicroOpBits::B64;
    ops[2].valueU64        = value;

    uint32_t constantShard  = INVALID_REF;
    uint32_t constantOffset = INVALID_REF;
    resolveConstantSource(constantShard, constantOffset, ctx_, hasConstantTarget ? constantRef : ConstantRef::invalid(), value);

    addRelocation({
        .kind           = relocationKind,
        .instructionRef = instRef,
        .targetAddress  = value,
        .targetSymbol   = relocationTargetSymbol,
        .constantRef    = constantRef,
        .constantShard  = constantShard,
        .constantOffset = constantOffset,
    });
}

void MicroBuilder::emitLoadRegDataSegmentReloc(MicroReg reg, const DataSegmentKind kind, const uint32_t offset, const bool privateGlobal, const Symbol* targetSymbol)
{
    SWC_ASSERT(kind == DataSegmentKind::Compiler || kind == DataSegmentKind::GlobalZero || kind == DataSegmentKind::GlobalInit);

    auto [instRef, inst]   = addInstructionWithRef(MicroInstrOpcode::LoadRegPtrReloc, 3);
    MicroInstrOperand* ops = inst.ops(operands_);
    ops[0].reg             = reg;
    ops[1].opBits          = MicroOpBits::B64;
    ops[2].valueU64        = offset;

    // Compiler-segment addresses are resolved from the compiler instance's data segment
    // and offset. A source symbol describes runtime globals/functions only.
    if (kind == DataSegmentKind::Compiler)
        targetSymbol = nullptr;

    addRelocation({
        .kind           = dataSegmentRelocationKind(kind),
        .privateGlobal  = privateGlobal,
        .instructionRef = instRef,
        .targetAddress  = offset,
        .targetSymbol   = const_cast<Symbol*>(targetSymbol),
        .constantRef    = ConstantRef::invalid(),
    });
}

void MicroBuilder::emitLoadRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadRegReg, 3);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = regSrc;
    ops[2].opBits           = opBits;
}

void MicroBuilder::emitLoadSignedExtendRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits numBitsDst, MicroOpBits numBitsSrc)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadSignedExtRegMem, 5);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].reg              = memReg;
    ops[2].opBits           = numBitsDst;
    ops[3].opBits           = numBitsSrc;
    ops[4].valueU64         = memOffset;
}

void MicroBuilder::emitLoadSignedExtendRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits numBitsDst, MicroOpBits numBitsSrc)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadSignedExtRegReg, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = regSrc;
    ops[2].opBits           = numBitsDst;
    ops[3].opBits           = numBitsSrc;
}

void MicroBuilder::emitLoadZeroExtendRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits numBitsDst, MicroOpBits numBitsSrc)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadZeroExtRegMem, 5);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].reg              = memReg;
    ops[2].opBits           = numBitsDst;
    ops[3].opBits           = numBitsSrc;
    ops[4].valueU64         = memOffset;
}

void MicroBuilder::emitLoadZeroExtendRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits numBitsDst, MicroOpBits numBitsSrc)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadZeroExtRegReg, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = regSrc;
    ops[2].opBits           = numBitsDst;
    ops[3].opBits           = numBitsSrc;
}

void MicroBuilder::emitLoadAddressRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadAddrRegMem, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].reg              = memReg;
    ops[2].opBits           = opBits;
    ops[3].valueU64         = memOffset;
}

void MicroBuilder::emitLoadAmcRegMem(MicroReg regDst, MicroOpBits opBitsDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsSrc)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadAmcRegMem, 8);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = regBase;
    ops[2].reg              = regMul;
    ops[3].opBits           = opBitsDst;
    ops[4].opBits           = opBitsSrc;
    ops[5].valueU64         = mulValue;
    ops[6].valueU64         = addValue;
}

void MicroBuilder::emitLoadAmcMemReg(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, MicroReg regSrc, MicroOpBits opBitsSrc)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadAmcMemReg, 8);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regBase;
    ops[1].reg              = regMul;
    ops[2].reg              = regSrc;
    ops[3].opBits           = opBitsBaseMul;
    ops[4].opBits           = opBitsSrc;
    ops[5].valueU64         = mulValue;
    ops[6].valueU64         = addValue;
}

void MicroBuilder::emitLoadAmcMemImm(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, const ApInt& value, MicroOpBits opBitsValue)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadAmcMemImm, 8);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regBase;
    ops[1].reg              = regMul;
    ops[3].opBits           = opBitsBaseMul;
    ops[4].opBits           = opBitsValue;
    ops[5].valueU64         = mulValue;
    ops[6].valueU64         = addValue;
    ops[7].setImmediateValue(value);
}

void MicroBuilder::emitLoadAddressAmcRegMem(MicroReg regDst, MicroOpBits opBitsDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsValue)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadAddrAmcRegMem, 8);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = regBase;
    ops[2].reg              = regMul;
    ops[3].opBits           = opBitsDst;
    ops[4].opBits           = opBitsValue;
    ops[5].valueU64         = mulValue;
    ops[6].valueU64         = addValue;
}

void MicroBuilder::emitLoadMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadMemReg, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = memReg;
    ops[1].reg              = reg;
    ops[2].opBits           = opBits;
    ops[3].valueU64         = memOffset;
}

void MicroBuilder::emitLoadMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& value, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadMemImm, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = memReg;
    ops[1].opBits           = opBits;
    ops[2].valueU64         = memOffset;
    ops[3].setImmediateValue(value);
}

void MicroBuilder::emitVecTestReg(MicroReg reg)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::VecTestReg, 2);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].opBits           = MicroOpBits::B128;
}

void MicroBuilder::emitCmpRegReg(MicroReg reg0, MicroReg reg1, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::CmpRegReg, 3);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg0;
    ops[1].reg              = reg1;
    ops[2].opBits           = opBits;
}

void MicroBuilder::emitCmpMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::CmpMemReg, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = memReg;
    ops[1].reg              = reg;
    ops[2].opBits           = opBits;
    ops[3].valueU64         = memOffset;
}

void MicroBuilder::emitCmpMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& value, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::CmpMemImm, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = memReg;
    ops[1].opBits           = opBits;
    ops[2].valueU64         = memOffset;
    ops[3].setImmediateValue(value);
}

void MicroBuilder::emitCmpRegImm(MicroReg reg, const ApInt& value, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::CmpRegImm, 3);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].opBits           = opBits;
    ops[2].setImmediateValue(value);
}

void MicroBuilder::emitSetCondReg(MicroReg reg, MicroCond cpuCond)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::SetCondReg, 2);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].cpuCond          = cpuCond;
}

void MicroBuilder::emitLoadCondRegReg(MicroReg regDst, MicroReg regSrc, MicroCond setType, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::LoadCondRegReg, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = regSrc;
    ops[2].cpuCond          = setType;
    ops[3].opBits           = opBits;
}

void MicroBuilder::emitClearReg(MicroReg reg, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::ClearReg, 2);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].opBits           = opBits;
}

void MicroBuilder::emitOpUnaryMem(MicroReg memReg, uint64_t memOffset, MicroOp op, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::OpUnaryMem, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = memReg;
    ops[1].opBits           = opBits;
    ops[2].microOp          = op;
    ops[3].valueU64         = memOffset;
}

void MicroBuilder::emitOpUnaryReg(MicroReg reg, MicroOp op, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::OpUnaryReg, 3);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].opBits           = opBits;
    ops[2].microOp          = op;
}

void MicroBuilder::emitConvertIntToFloat(MicroReg regDst, MicroReg regSrc, MicroOpBits dstBits, MicroOpBits srcBits)
{
    SWC_ASSERT(regDst.isAnyFloat() && regSrc.isAnyInt());
    SWC_ASSERT(dstBits == MicroOpBits::B32 || dstBits == MicroOpBits::B64);
    SWC_ASSERT(srcBits == MicroOpBits::B32 || srcBits == MicroOpBits::B64);
    MicroOp op = MicroOp::ConvertIntToFloat;
    if (dstBits == MicroOpBits::B32 && srcBits == MicroOpBits::B64)
        op = MicroOp::ConvertInt64ToFloat32;
    else if (dstBits == MicroOpBits::B64 && srcBits == MicroOpBits::B32)
        op = MicroOp::ConvertInt32ToFloat64;
    emitOpBinaryRegReg(regDst, regSrc, op, dstBits);
}

void MicroBuilder::emitOpBinaryRegReg(MicroReg regDst, MicroReg regSrc, MicroOp op, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::OpBinaryRegReg, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = regSrc;
    ops[2].opBits           = opBits;
    ops[3].microOp          = op;
}

void MicroBuilder::emitOpBinaryRegRegMem(MicroReg regDst, MicroReg regLeft, MicroReg memBase, uint64_t memOffset, MicroOp op, MicroOpBits opBits)
{
    const auto& inst = addInstruction(MicroInstrOpcode::OpBinaryRegRegMem, 6);
    auto*       ops  = inst.ops(operands_);
    ops[0].reg       = regDst;
    ops[1].reg       = regLeft;
    ops[2].reg       = memBase;
    ops[3].opBits    = opBits;
    ops[4].microOp   = op;
    ops[5].valueU64  = memOffset;
}

void MicroBuilder::emitOpBinaryRegRegAmcMem(MicroReg regDst, MicroReg regLeft, MicroReg memBase, MicroReg memIndex, uint64_t scale, uint64_t offset, MicroOp op, MicroOpBits opBits)
{
    const auto& inst = addInstruction(MicroInstrOpcode::OpBinaryRegRegAmcMem, 8);
    auto*       ops  = inst.ops(operands_);
    ops[0].reg       = regDst;
    ops[1].reg       = regLeft;
    ops[2].reg       = memBase;
    ops[3].reg       = memIndex;
    ops[4].opBits    = opBits;
    ops[5].microOp   = op;
    ops[6].valueU64  = scale;
    ops[7].valueU64  = offset;
}

void MicroBuilder::emitOpTernaryRegRegMem(MicroReg regDst, MicroReg regLeft, MicroReg memBase, uint64_t memOffset, MicroOp op, MicroOpBits opBits)
{
    const auto& inst = addInstruction(MicroInstrOpcode::OpTernaryRegRegMem, 6);
    auto*       ops  = inst.ops(operands_);
    ops[0].reg       = regDst;
    ops[1].reg       = regLeft;
    ops[2].reg       = memBase;
    ops[3].opBits    = opBits;
    ops[4].microOp   = op;
    ops[5].valueU64  = memOffset;
}

void MicroBuilder::emitOpBinaryRegMem(MicroReg regDst, MicroReg memReg, uint64_t memOffset, MicroOp op, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::OpBinaryRegMem, 5);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = memReg;
    ops[2].opBits           = opBits;
    ops[3].microOp          = op;
    ops[4].valueU64         = memOffset;
}

void MicroBuilder::emitOpBinaryRegAmcMem(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOp op, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::OpBinaryRegAmcMem, 8);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = regBase;
    ops[2].reg              = regMul;
    ops[3].opBits           = opBits;
    ops[4].opBits           = MicroOpBits::B64;
    ops[5].valueU64         = mulValue;
    ops[6].valueU64         = addValue;
    ops[7].microOp          = op;
}

void MicroBuilder::emitOpBinaryMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOp op, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::OpBinaryMemReg, 5);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = memReg;
    ops[1].reg              = reg;
    ops[2].opBits           = opBits;
    ops[3].microOp          = op;
    ops[4].valueU64         = memOffset;
}

void MicroBuilder::emitAddCarryRegImm(MicroReg reg, uint64_t value, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::AddCarryRegImm, 3);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].opBits           = opBits;
    ops[2].valueU64         = value;
}

void MicroBuilder::emitOpBinaryRegImm(MicroReg reg, const ApInt& value, MicroOp op, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::OpBinaryRegImm, 4);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg;
    ops[1].opBits           = opBits;
    ops[2].microOp          = op;
    ops[3].setImmediateValue(value);
}

void MicroBuilder::emitOpBinaryMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& value, MicroOp op, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::OpBinaryMemImm, 5);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = memReg;
    ops[1].opBits           = opBits;
    ops[2].microOp          = op;
    ops[3].valueU64         = memOffset;
    ops[4].setImmediateValue(value);
}

void MicroBuilder::emitOpTernaryRegRegReg(MicroReg reg0, MicroReg reg1, MicroReg reg2, MicroOp op, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::OpTernaryRegRegReg, 5);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg0;
    ops[1].reg              = reg1;
    ops[2].reg              = reg2;
    ops[3].opBits           = opBits;
    ops[4].microOp          = op;
}

void MicroBuilder::emitCompareExchangeRegMemReg(MicroReg reg0, MicroReg memReg, uint64_t memOffset, MicroReg reg2, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::CompareExchangeRegMemReg, 5);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = reg0;
    ops[1].reg              = memReg;
    ops[2].reg              = reg2;
    ops[3].opBits           = opBits;
    ops[4].valueU64         = memOffset;
}

void MicroBuilder::emitOpBinaryRegRegReg(MicroReg regDst, MicroReg regSrc1, MicroReg regSrc2, MicroOp op, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::OpBinaryRegRegReg, 5);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = regSrc1;
    ops[2].reg              = regSrc2;
    ops[3].opBits           = opBits;
    ops[4].microOp          = op;
}

void MicroBuilder::emitOpBinaryRegRegImm(MicroReg regDst, MicroReg regSrc, const ApInt& value, MicroOp op, MicroOpBits opBits)
{
    const auto&        inst = addInstruction(MicroInstrOpcode::OpBinaryRegRegImm, 5);
    MicroInstrOperand* ops  = inst.ops(operands_);
    ops[0].reg              = regDst;
    ops[1].reg              = regSrc;
    ops[2].opBits           = opBits;
    ops[3].microOp          = op;
    ops[4].setImmediateValue(value);
}

const Runtime::BuildCfgBackendOptimizer& MicroPassContext::optimizer() const
{
    static constexpr Runtime::BuildCfgBackendOptimizer defaults{};
    return builder ? builder->backendBuildCfg().optimizer : defaults;
}

Result MicroBuilder::runPasses(const MicroPassManager& passes, Encoder* encoder, MicroPassContext& context)
{
    thread_local MicroSsaValueScratch tlSsaValueScratch;
    context.ssaValueScratch         = &tlSsaValueScratch;
    context.encoder                 = encoder;
    context.taskContext             = ctx_;
    context.builder                 = this;
    context.instructions            = &instructions_;
    context.operands                = &operands_;
    context.passPrintOptions        = printPassOptions_;
    context.usesIntReturnRegOnRet   = usesIntReturnRegOnRet_;
    context.usesFloatReturnRegOnRet = usesFloatReturnRegOnRet_;
    context.extraReturnRegsOnRet    = extraReturnRegsOnRet_;
    context.floatReturnLaneMask     = floatReturnLaneMask_;
#if SWC_HAS_VALIDATE_MICRO
    if (!context.validateMicro && ctx_)
        context.validateMicro = ctx_->cmdLine().validateMicro;
#endif

    // Allocate profiling records only on request. A caller-supplied profile lets
    // unit tests inspect the exact pass/budget boundary without CLI output.
    std::unique_ptr<MicroOptimizerFunctionStats> profile;
    if (!context.optimizerStats && ctx_ && ctx_->hasCompiler() && ctx_->compiler().optimizerStats())
    {
        profile                = std::make_unique<MicroOptimizerFunctionStats>();
        context.optimizerStats = profile.get();
    }
    const Result result = passes.run(context);
    if (profile)
    {
        ctx_->compiler().optimizerStats()->merge(*profile);
        context.optimizerStats = nullptr;
    }

    // Whatever guard is still here was proven away by nothing: the passes are done.
    if (result == Result::Continue && ctx_ && ctx_->hasCompiler() && ctx_->compiler().guardReport())
        ctx_->compiler().guardReport()->collect(*ctx_, *this);
    return result;
}

Result MicroBuilder::runPasses(Encoder* encoder, MicroPassContext& context)
{
    struct DefaultPipeline
    {
        MicroPassManager passes;
        bool             optimize   = false;
        bool             costly     = false;
        bool             configured = false;
    };

    // The pass objects and their order live on this worker. Only these two
    // backend decisions change which passes configureDefaultPipeline adds.
    thread_local DefaultPipeline pipeline;
    const bool                   optimize = backendBuildCfg_.optimizes();
    const bool                   costly   = backendBuildCfg_.runsCostlyOptimizations();
    if (!pipeline.configured || pipeline.optimize != optimize || pipeline.costly != costly)
    {
        pipeline.passes.configureDefaultPipeline(backendBuildCfg_);
        pipeline.optimize   = optimize;
        pipeline.costly     = costly;
        pipeline.configured = true;
    }
    return runPasses(pipeline.passes, encoder, context);
}

void MicroBuilder::printInstructions(MicroRegPrintMode regPrintMode, const Encoder* encoder) const
{
    MicroPrinter::print(ctx(), instructions_, operands_, regPrintMode, encoder, this);
}

void MicroBuilder::setRetUsesAbiRegs(const bool usesIntReturnReg, const bool usesFloatReturnReg, const uint64_t extraReturnRegs)
{
    usesIntReturnRegOnRet_   = usesIntReturnReg;
    usesFloatReturnRegOnRet_ = usesFloatReturnReg;
    extraReturnRegsOnRet_    = extraReturnRegs;
    floatReturnLaneMask_     = 15;
}

// The function is named only when a listing or a report asks: formatting the scoped name and
// the file of every function lowered is work that no build reads.
Utf8 MicroBuilder::printSymbolName() const
{
    if (!printSymbol_ || !ctx_)
        return {};
    return printSymbol_->getFullScopedName(*ctx_);
}

Utf8 MicroBuilder::printFilePath() const
{
    if (!printSymbol_ || !ctx_ || !ctx_->hasCompiler())
        return {};
    const SourceFile* file = ctx_->compiler().srcView(printSymbol_->srcViewRef()).file();
    return file ? file->formattedFileName() : Utf8{};
}

uint32_t MicroBuilder::printSourceLine() const
{
    if (!printSymbol_ || !ctx_)
        return 0;
    return printSymbol_->codeRange(*ctx_).line;
}

void MicroBuilder::releaseMemory()
{
    // Explicit empty containers release storage; initializer-list assignment retains it.
    instructions_               = {};
    operands_                   = {};
    currentDebugSourceInfo_     = {};
    currentSourceWarningPolicy_ = nullptr;
    sourceWarningPolicies_.reset();
    debugInlineSites_                = std::vector<DebugInlineSite>{};
    printSymbol_                     = nullptr;
    usesIntReturnRegOnRet_           = true;
    usesFloatReturnRegOnRet_         = true;
    extraReturnRegsOnRet_            = 0;
    floatReturnLaneMask_             = 15;
    printPassOptions_                = std::vector<Utf8>{};
    labels_                          = std::vector<MicroInstrRef>{};
    relocations_                     = std::vector<MicroRelocation>{};
    controlFlowGraph_                = {};
    controlFlowGraphStorageRevision_ = 0;
    hasControlFlowGraph_             = false;

    virtualRegForbiddenPhysRegs_.reset();
    preservedVirtualCopyRegs_.reset();
    immutableStorageBases_.reset();
    forwardableStorageBases_.reset();
}

SWC_END_NAMESPACE();
