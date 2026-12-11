#include "pch.h"
#include "Backend/ABI/ABICall.SystemV.h"
#include "Backend/ABI/ABICall.h"
#include "Backend/ABI/ABITypeNormalize.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/JIT/JIT.h"
#include "Backend/JIT/JITPatchJob.h"
#include "Backend/Micro/MachineCodeCache.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Native/NativeBackendBuilder.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Symbol/SymbolGenericData.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Main/Global.h"
#include "Main/Stats.h"
#include "Support/Report/Assert.h"
#include "Support/Thread/JobManager.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    struct DepStackEntry
    {
        SymbolFunction* function = nullptr;
        bool            expanded = false;
    };

    // Returns the sum of the call-graph epochs of every function the order holds, each read before
    // anything else about that function is: a function that moves after being read here is caught
    // by its epoch, and one that moved before is walked in its new state.
    uint64_t appendDepOrder(SmallVector<SymbolFunction*>& outJitOrder, SymbolFunction& root)
    {
        // Use iterative DFS to avoid stack growth and order dependencies before callers,
        // as required when patching direct calls.
        PointerSet<SymbolFunction>   seen;
        SmallVector<DepStackEntry>   stack;
        SmallVector<SymbolFunction*> dependencies;
        uint64_t                     epochSum = 0;

        stack.push_back({.function = &root, .expanded = false});

        while (!stack.empty())
        {
            const auto current = stack.back();
            stack.pop_back();

            SymbolFunction* function = current.function;
            if (!function)
                continue;

            // Only the first visit schedules an expanded entry. Both an active ancestor
            // and an already completed dependency have the same answer on later visits.
            if (current.expanded)
            {
                outJitOrder.push_back(function);
                continue;
            }

            if (!seen.insert(function))
                continue;

            epochSum += function->callGraphEpoch();
            if (function->isIgnored())
            {
                outJitOrder.push_back(function);
                continue;
            }

            stack.push_back({.function = function, .expanded = true});

            dependencies.clear();
            function->appendCallDependencies(dependencies);

            for (auto* dependency : std::ranges::reverse_view(dependencies))
            {
                if (!dependency || dependency == function)
                    continue;

                stack.push_back({.function = dependency, .expanded = false});
            }
        }

        return epochSum;
    }

    // Visits every call the body makes directly to another function, with that function.
    template<typename F>
    Result visitDirectCalls(const SymbolFunction& caller, const MicroBuilder& builder, F&& visit)
    {
        for (const MicroRelocation& relocation : builder.codeRelocations())
        {
            if (relocation.kind != MicroRelocation::Kind::LocalFunctionAddress || relocation.targetSymbol == &caller)
                continue;

            const MicroInstr* inst = builder.instructions().ptr(relocation.instructionRef);
            if (inst && inst->op == MicroInstrOpcode::CallLocal)
                SWC_RESULT(visit(*inst, relocation.targetSymbol->cast<SymbolFunction>()));
        }

        return Result::Continue;
    }

    void setWaitJitCompleted(TaskContext& ctx, const SymbolFunction& function, const Symbol* waiterSymbol)
    {
        TaskState& wait = ctx.state();

        wait.kind         = TaskStateKind::SemaWaitSymJitCompleted;
        wait.nodeRef      = ctx.state().nodeRef.isValid() ? ctx.state().nodeRef : function.declNodeRef();
        wait.codeRef      = ctx.state().codeRef.isValid() ? ctx.state().codeRef : function.codeRefIfDeclared();
        wait.symbol       = &function;
        wait.waiterSymbol = waiterSymbol != &function ? waiterSymbol : nullptr;
    }

    void setWaitJitPatched(TaskContext& ctx, const SymbolFunction& waiterFunction, const SymbolFunction& targetFunction)
    {
        TaskState& wait = ctx.state();
        wait.kind       = TaskStateKind::SemaWaitSymJitPatched;
        wait.nodeRef    = ctx.state().nodeRef.isValid() ? ctx.state().nodeRef : waiterFunction.declNodeRef();
        if (wait.nodeRef.isInvalid())
            wait.nodeRef = targetFunction.declNodeRef();

        wait.codeRef = ctx.state().codeRef.isValid() ? ctx.state().codeRef : waiterFunction.codeRefIfDeclared();
        if (!wait.codeRef.isValid())
            wait.codeRef = targetFunction.codeRefIfDeclared();

        wait.symbol       = &targetFunction;
        wait.waiterSymbol = &waiterFunction != &targetFunction ? &waiterFunction : nullptr;
    }

    Result waitLocalCallDependenciesPatched(TaskContext& ctx, const SymbolFunction& function)
    {
        SmallVector<SymbolFunction*> dependencies;
        function.appendCallDependencies(dependencies);

        // Local call targets can be reached through patch stubs before their final
        // JIT entry exists. Schedule the missing patch job and pause on the first
        // unresolved dependency so the scheduler can make it ready.
        for (SymbolFunction* dependency : dependencies)
        {
            if (!dependency || dependency == &function)
                continue;
            if (dependency->isForeignOrEmptyOrAttribute())
                continue;
            if (dependency->hasExtraFlag(SymbolFunctionFlagsE::LazyBodyRunning))
                continue;
            if (dependency->jitPatchAddress() || dependency->jitEntryAddress())
                continue;

            if (dependency->isIgnored())
            {
                ctx.state().jitEmissionError = true;
                return Result::Error;
            }

            JITPatchJob::schedule(ctx, *dependency);
            if (dependency->jitPatchAddress() || dependency->jitEntryAddress())
                continue;

            setWaitJitPatched(ctx, function, *dependency);
            return Result::Pause;
        }

        return Result::Continue;
    }

    MicroOpBits adapterArgBits(const ABICall::ArgLayout& layout)
    {
        if (layout.isFloat)
        {
            const MicroOpBits bits = microOpBitsFromBitWidth(layout.numBits);
            SWC_ASSERT(bits != MicroOpBits::Zero);
            return bits;
        }

        if (layout.numBits == 8 || layout.numBits == 16 || layout.numBits == 32 || layout.numBits == 64)
            return microOpBitsFromBitWidth(layout.numBits);

        return MicroOpBits::B64;
    }

    void emitLoadIncomingArg(MicroBuilder& builder, const CallConv& callConv, std::span<const ABICall::ArgLayout> argLayouts, uint32_t slotIndex, MicroReg dstReg)
    {
        const auto&       layout   = argLayouts[slotIndex];
        const MicroOpBits argBits  = adapterArgBits(layout);
        const uint32_t    regIndex = ABICall::argumentRegisterIndex(callConv, argLayouts, slotIndex);
        if (regIndex != UINT32_MAX)
        {
            if (layout.isFloat)
            {
                SWC_ASSERT(regIndex < callConv.floatArgRegs.size());
                builder.emitLoadRegReg(dstReg, callConv.floatArgRegs[regIndex], argBits);
            }
            else
            {
                SWC_ASSERT(regIndex < callConv.intArgRegs.size());
                builder.emitLoadRegReg(dstReg, callConv.intArgRegs[regIndex], argBits);
            }

            return;
        }

        builder.emitLoadRegMem(dstReg, callConv.framePointer, ABICall::incomingArgFrameOffset(callConv, argLayouts, slotIndex), argBits);
    }

    void addAdapterParameter(TaskContext& ctx, SymbolFunction& adapter, const SymbolVariable& sourceParam)
    {
        auto* param = Symbol::make<SymbolVariable>(ctx, sourceParam.decl(), sourceParam.tokRef(), sourceParam.idRef(), SymbolFlagsE::Zero);
        param->setTypeRef(sourceParam.typeRef());
        param->addExtraFlag(SymbolVariableFlagsE::Parameter);
        param->setDeclared(ctx);
        param->setTyped(ctx);
        param->setSemaCompleted(ctx);

        adapter.addParameter(param);
    }

    Result buildClosureAdapterMicroCode(TaskContext& ctx, SymbolFunction& adapter)
    {
        SWC_ASSERT(adapter.isClosure());

        // Closure adapters receive the closure context as an ABI argument. Slot 0 of
        // that context stores the real target function pointer; remaining user args
        // are forwarded after normal ABI normalization.
        uint32_t regIndex = 1;

        const CallConv& callConv = CallConv::get(adapter.callConvKind());

        const ABITypeNormalize::NormalizedType normalizedRet = ABITypeNormalize::normalize(ctx, callConv, ctx.typeMgr().get(adapter.returnTypeRef()), ABITypeNormalize::Usage::Return);

        const bool hasHiddenRet = normalizedRet.isIndirect;

        MicroBuilder& builder = adapter.microInstrBuilder(ctx);
        builder.setContext(ctx);
        // The adapter is generated rather than lowered from source, so it takes the build's backend
        // configuration directly. An optimized adapter forwards its arguments in place.
        builder.setBackendBuildCfg(ctx.compiler().buildCfg().backend);

        SmallVector<ABICall::PreparedArg> preparedArgs;
        preparedArgs.reserve(adapter.parameters().size());

        SmallVector<ABICall::ArgLayout> incomingArgLayouts;
        incomingArgLayouts.reserve(adapter.parameters().size() + (hasHiddenRet ? 2u : 1u));
        if (hasHiddenRet)
            incomingArgLayouts.push_back({});

        // The closure context follows any hidden return slot.
        incomingArgLayouts.push_back({});

        for (const SymbolVariable* param : adapter.parameters())
        {
            SWC_ASSERT(param != nullptr);
            const ABITypeNormalize::NormalizedType normalizedParam = ABITypeNormalize::normalize(ctx, callConv, ctx.typeMgr().get(param->typeRef()), ABITypeNormalize::Usage::Argument);
            incomingArgLayouts.push_back({.numBits = static_cast<uint8_t>(normalizedParam.numBits ? normalizedParam.numBits : 64), .isFloat = normalizedParam.isFloat});
            preparedArgs.push_back({.isFloat = normalizedParam.isFloat, .isSigned = normalizedParam.isSigned, .numBits = normalizedParam.numBits});
        }

        const uint32_t closureContextSlot = hasHiddenRet ? 1 : 0;

        const MicroReg closureContextReg = MicroReg::virtualIntReg(regIndex++);
        emitLoadIncomingArg(builder, callConv, incomingArgLayouts, closureContextSlot, closureContextReg);

        const MicroReg targetReg = MicroReg::virtualIntReg(regIndex++);
        builder.emitLoadRegMem(targetReg, closureContextReg, 0, MicroOpBits::B64);

        MicroReg hiddenRetStorageReg = MicroReg::invalid();
        if (hasHiddenRet)
        {
            hiddenRetStorageReg = MicroReg::virtualIntReg(regIndex++);
            emitLoadIncomingArg(builder, callConv, incomingArgLayouts, 0, hiddenRetStorageReg);
        }

        for (uint32_t paramIndex = 0; paramIndex < preparedArgs.size(); ++paramIndex)
        {
            ABICall::PreparedArg& preparedArg  = preparedArgs[paramIndex];
            const uint32_t        incomingSlot = paramIndex + (hasHiddenRet ? 1u : 0u) + 1u;

            if (preparedArg.isFloat)
                preparedArg.srcReg = MicroReg::virtualFloatReg(regIndex++);
            else
                preparedArg.srcReg = MicroReg::virtualIntReg(regIndex++);

            emitLoadIncomingArg(builder, callConv, incomingArgLayouts, incomingSlot, preparedArg.srcReg);
        }

        const ABICall::PreparedCall preparedCall = ABICall::prepareArgs(builder, adapter.callConvKind(), preparedArgs, normalizedRet, hiddenRetStorageReg);
        ABICall::callReg(builder, adapter.callConvKind(), targetReg, preparedCall);
        builder.emitRet();

        adapter.setCodeGenPreSolved(ctx);
        SWC_RESULT(adapter.emit(ctx));
        adapter.setCodeGenCompleted(ctx);
        adapter.tryMarkCodeGenJobScheduled();

        return Result::Continue;
    }
}

MicroBuilder& SymbolFunction::microInstrBuilder(TaskContext& ctx)
{
    MicroBuilder* builder = microInstrBuilder_.load(std::memory_order_acquire);
    if (!builder)
    {
        auto* created = new MicroBuilder();
        if (microInstrBuilder_.compare_exchange_strong(builder, created, std::memory_order_acq_rel, std::memory_order_acquire))
            builder = created;
        else
            delete created;
    }

    builder->setContext(ctx);
    return *builder;
}

void SymbolFunction::releaseMicroInstrBuilder() noexcept
{
    delete microInstrBuilder_.exchange(nullptr, std::memory_order_acq_rel);
}

bool SymbolFunction::tryMarkCodeGenJobScheduled() noexcept
{
    return flags_.tryAdd(SymbolFlagsE::CodeGenJobScheduled);
}

bool SymbolFunction::tryMarkJitPatchJobScheduled() noexcept
{
    return jitState_.tryAdd(JitStateE::PatchJobScheduled);
}

SymbolFunction::JitCaches& SymbolFunction::ensureJitCaches() const noexcept
{
    return SymbolGenericData::ensure(jitCaches_);
}

void SymbolFunction::refreshJitOrderCache(JitCaches& caches) const
{
    // Metadata queries, relocation patching, and dependency walks reuse this order.
    // Recompute only when a graph change affects its closure.
    const uint64_t version = callGraphVersion();

    {
        const std::shared_lock lock(caches.orderMutex);
        if (!caches.order.empty())
        {
            if (caches.orderVersion.load(std::memory_order_relaxed) == version)
                return;

            // The graph moved somewhere. The walk reads nothing but the dependency list and the
            // ignored state of the functions it reaches, which are the ones this order holds, so
            // the order stands when none of them moved: one load per function instead of the walk.
            uint64_t epochSum = 0;
            for (const SymbolFunction* function : caches.order)
                epochSum += function->callGraphEpoch();

            if (epochSum == caches.orderEpochSum)
            {
                caches.orderVersion.store(version, std::memory_order_relaxed);
                return;
            }
        }
    }

    SmallVector<SymbolFunction*> order;
    const uint64_t               epochSum = appendDepOrder(order, *const_cast<SymbolFunction*>(this));

    const std::unique_lock lock(caches.orderMutex);
    caches.order.assign(order.begin(), order.end());
    caches.orderVersion.store(version, std::memory_order_relaxed);
    caches.orderEpochSum = epochSum;
}

const std::vector<uint64_t>& SymbolFunction::globalInitRelocationOffsets() const
{
    JitCaches& caches = ensureJitCaches();
    if (caches.globalInitOffsetsComputed.load(std::memory_order_acquire))
        return caches.globalInitOffsets;

    const std::unique_lock lock(caches.globalInitOffsetsMutex);
    if (caches.globalInitOffsetsComputed.load(std::memory_order_relaxed))
        return caches.globalInitOffsets;

    for (const MicroRelocation& relocation : loweredCode().codeRelocations)
    {
        if (relocation.kind == MicroRelocation::Kind::GlobalInitAddress)
            caches.globalInitOffsets.push_back(relocation.targetAddress);
    }

    std::ranges::sort(caches.globalInitOffsets);
    const auto duplicates = std::ranges::unique(caches.globalInitOffsets);
    caches.globalInitOffsets.erase(duplicates.begin(), duplicates.end());

    caches.globalInitOffsetsComputed.store(true, std::memory_order_release);

    return caches.globalInitOffsets;
}

Result SymbolFunction::emit(TaskContext& ctx)
{
    return emitLowered(ctx, nullptr);
}

// Reuses the native artifact's cached object when it still matches, and emits the body otherwise.
Result SymbolFunction::emitOrReuse(TaskContext& ctx)
{
    return emitLowered(ctx, ctx.compiler().activeNativeBuilder());
}

Result SymbolFunction::emitLowered(TaskContext& ctx, NativeBackendBuilder* nativeCache)
{
    if (ctx.state().jitEmissionError)
        return Result::Error;

    if (hasFlag(SymbolFlagsE::MachineCodeEmitted))
        return Result::Continue;

    // Some paths prepopulate machine code without going through this function, so keep the lock
    // as a fallback for code that did not publish the flag.
    {
        const std::shared_lock lock(emitMutex_);
        if (hasLoweredCode())
        {
            addFlag(SymbolFlagsE::MachineCodeEmitted);
            return Result::Continue;
        }
    }

    const std::unique_lock lock(emitMutex_);
    if (hasLoweredCode())
    {
        addFlag(SymbolFlagsE::MachineCodeEmitted);
        return Result::Continue;
    }

    // The cache fingerprints the builder, so it is consulted under the lock that guards it: a
    // caller emitting a leaf on its own behalf can race the leaf's own job.
    if (nativeCache)
    {
        if (!nativeCacheChecked_)
        {
            nativeCacheChecked_ = true;
            nativeCacheHit_     = nativeCache->tryReuseFunction(*this);
        }

        if (nativeCacheHit_)
            return Result::Continue;
    }

    auto& builder = microInstrBuilder(ctx);
    SWC_RESULT(narrowCallClobbers(ctx, builder));

    // Mark which return ABI register bank the function may write. Later backend
    // passes use this to preserve live return registers through epilog generation.
    if (!returnTypeRef().isValid() || returnTypeRef() == ctx.typeMgr().typeVoid())
    {
        builder.setRetUsesAbiRegs(false, false);
    }
    else
    {
        const CallConv& callConv = CallConv::get(callConvKind());

        const ABITypeNormalize::NormalizedType normalizedRet = ABITypeNormalize::normalize(ctx, callConv, ctx.typeMgr().get(returnTypeRef()), ABITypeNormalize::Usage::Return);
        if (normalizedRet.isSystemVStorage())
        {
            builder.setRetUsesAbiRegs(false, false);
            ABICall::retainSystemVReturnRegs(builder, normalizedRet.systemVStorageType());
        }
        else
        {
            builder.setRetUsesAbiRegs(!normalizedRet.isFloat, normalizedRet.isFloat);
            // A scalar float result leaves the upper lanes of its register unspecified.
            if (normalizedRet.isFloat && normalizedRet.numBits == 32)
                builder.setFloatReturnLaneMask(1);
            else if (normalizedRet.isFloat && normalizedRet.numBits == 64)
                builder.setFloatReturnLaneMask(3);
        }
    }

    // The static sanitizer runs the checks whose sanity guard is on for this function:
    // the build-config default combined with any `#[Swag.Sanity(...)]` override on it.
    MachineCodeCache cache(ctx, *this, builder);
    const bool       reused              = cache.read(loweredMicroCode_);
    const uint64_t   warningsBefore      = Stats::get().numWarnings.load(std::memory_order_relaxed);
    const uint16_t   sanitizerSafetyMask = attributes().effectiveSanityMask(ctx.compiler().buildCfg().sanityGuards);
    const Result     emitResult          = reused ? Result::Continue : loweredMicroCode_.emit(ctx, builder, debugStackBaseReg(), sanitizerSafetyMask, this);
    if (emitResult != Result::Continue)
    {
        ctx.state().jitEmissionError = true;
        return emitResult;
    }

    if (reused)
        addFlag(SymbolFlagsE::MachineCodeReused);
    if (!reused && Stats::get().numWarnings.load(std::memory_order_relaxed) == warningsBefore && !Stats::hasError())
        cache.write(loweredMicroCode_);
    setCallClobbers(loweredMicroCode_.callClobbers);

    // CodeView requires a physical frame register. Replace the pre-allocation virtual
    // debug base with its resolved home so local-variable records can be emitted.
    if (loweredMicroCode_.debugStackBasePhysReg.isValid())
        setDebugStackBaseReg(loweredMicroCode_.debugStackBasePhysReg);

    // Lowered machine code keeps the emitted bytes/debug info/relocations.
    // The micro builder itself is transient and otherwise retains per-function IR memory.
    releaseMicroInstrBuilder();

    if (hasLoweredCode())
        addFlag(SymbolFlagsE::MachineCodeEmitted);

    ctx.compiler().notifyAlive();
    return Result::Continue;
}

// Runs while the lowering job still owns the body: once it is published as lowered, a '#run'
// batch may emit it, and release its builder, from another thread.
void SymbolFunction::classifyLoweredBody(SmallVector<SymbolFunction*>& outDirectCallees)
{
    outDirectCallees.clear();
    const MicroBuilder* builder = microInstrBuilder();
    if (!builder)
        return;

    bool hasCall = false;
    for (const MicroInstr& inst : builder->instructions().view())
    {
        if (MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::IsCallInstruction))
        {
            hasCall = true;
            break;
        }
    }

    if (!hasCall)
    {
        addFlag(SymbolFlagsE::LoweredLeaf);
        return;
    }

    visitDirectCalls(*this, *builder, [&](const MicroInstr&, SymbolFunction& callee) {
        outDirectCallees.push_back(&callee);
        return Result::Continue;
    });
}

Result SymbolFunction::resolveCallClobbers(TaskContext& ctx, uint64_t& outClobbers)
{
    // Whether this callee is trusted cannot depend on how far its own job has got: only a
    // candidate its callers waited for is, and only once it was lowered without any call.
    outClobbers = MicroInstr::K_CALL_CLOBBERS_ALL;
    if (!isSemaLeaf() || !isCodeGenPreSolved() || !isLoweredLeaf())
        return Result::Continue;

    outClobbers = callClobbers();
    if (outClobbers != MicroInstr::K_CALL_CLOBBERS_ALL)
        return Result::Continue;

    SWC_RESULT(emitOrReuse(ctx));
    outClobbers = callClobbers();
    return Result::Continue;
}

// An optimized body keeps values across a call in the transient registers its callee leaves
// alone. Which callee qualifies has to be the same whichever thread emits first: the caller's
// job emits only once the leaf candidates it calls are lowered, and a '#run' batch only once
// every function it holds is.
Result SymbolFunction::narrowCallClobbers(TaskContext& ctx, MicroBuilder& builder)
{
    if (!builder.backendBuildCfg().runsCostlyOptimizations())
        return Result::Continue;

    return visitDirectCalls(*this, builder, [&](const MicroInstr& call, SymbolFunction& callee) {
        uint64_t clobbers = MicroInstr::K_CALL_CLOBBERS_ALL;
        SWC_RESULT(callee.resolveCallClobbers(ctx, clobbers));
        call.setCallClobbers(builder.operands(), clobbers);
        return Result::Continue;
    });
}

bool SymbolFunction::hasLoweredCode() const noexcept
{
    return !loweredMicroCode_.bytes.empty();
}

bool SymbolFunction::isJitWaitSatisfied(TaskStateKind kind) const noexcept
{
    // Registration uses the same atomic as publication. A no-op RMW either
    // observes readiness or publishes the scheduler's waiter to a later producer.
    if (kind == TaskStateKind::SemaWaitSymJitPrepared)
        return (jitState_.flags.fetch_or(0, std::memory_order_acq_rel) & static_cast<uint8_t>(JitStateE::Prepared)) != 0;

    if (kind != TaskStateKind::SemaWaitSymJitPatched && kind != TaskStateKind::SemaWaitSymJitCompleted)
        return false;

    auto& address = kind == TaskStateKind::SemaWaitSymJitPatched ? jitPatchedAddress_ : jitEntryAddress_;
    void* pending = nullptr;
    return !address.compare_exchange_strong(pending, nullptr, std::memory_order_acq_rel, std::memory_order_acquire);
}

void SymbolFunction::resetJitState() noexcept
{
    const std::scoped_lock lock(emitMutex_);
    jitExecMemory_.reset();
    jitPatchedAddress_.store(nullptr, std::memory_order_release);
    jitEntryAddress_.store(nullptr, std::memory_order_release);
    jitState_.store(JitStateE::Zero);
    jitReadyVersion_.store(0, std::memory_order_release);
}

void SymbolFunction::retainJitCodeUntilExit() noexcept
{
    const std::scoped_lock lock(emitMutex_);
    jitExecMemory_.retainUntilExit();
}

Result SymbolFunction::ensureClosureAdapter(TaskContext& ctx, SymbolFunction*& outAdapter)
{
    outAdapter = nullptr;
    SWC_ASSERT(isClosure());

    if (SymbolFunction* const publishedAdapter = closureAdapterPublished_.load(std::memory_order_acquire))
    {
        outAdapter = publishedAdapter;
        return Result::Continue;
    }

    const std::scoped_lock lock(closureAdapterMutex_);
    if (SymbolFunction* const publishedAdapter = closureAdapterPublished_.load(std::memory_order_acquire))
    {
        outAdapter = publishedAdapter;
        return Result::Continue;
    }

    // One adapter serves every function cast to this closure type. The symbol that interned the type
    // is whichever got there first, so the adapter is known by its signature, never by that symbol.
    const IdentifierRef adapterId = ctx.idMgr().predefined(IdentifierManager::PredefinedName::ClosureAdapter);
    auto* const         adapter   = make<SymbolFunction>(ctx, decl(), tokRef(), adapterId, SymbolFlagsE::Zero);

    adapter->setOwnerSymMap(ownerSymMap());
    adapter->setReturnTypeRef(returnTypeRef());
    adapter->setCallConvKind(callConvKind());

    if (isClosure())
        adapter->addExtraFlag(SymbolFunctionFlagsE::Closure);
    if (isMethod())
        adapter->addExtraFlag(SymbolFunctionFlagsE::Method);
    if (isFallible())
        adapter->addExtraFlag(SymbolFunctionFlagsE::Fallible);
    if (isConst())
        adapter->addExtraFlag(SymbolFunctionFlagsE::Const);
    if (hasVariadicParam())
        adapter->addExtraFlag(SymbolFunctionFlagsE::Variadic);

    adapter->setAttributes(ctx, attributes());
    adapter->setRtAttributeFlags(rtAttributeFlags());

    for (const SymbolVariable* param : parameters_)
    {
        SWC_ASSERT(param != nullptr);
        addAdapterParameter(ctx, *adapter, *param);
    }

    adapter->setTypeRef(ctx.typeMgr().addType(TypeInfo::makeFunction(adapter, TypeInfoFlagsE::Zero)));
    adapter->setDeclared(ctx);
    adapter->setTyped(ctx);
    adapter->setSemaCompleted(ctx);

    SWC_RESULT(buildClosureAdapterMicroCode(ctx, *adapter));

    closureAdapterPublished_.store(adapter, std::memory_order_release);
    outAdapter = adapter;

    return Result::Continue;
}

Result SymbolFunction::jit(TaskContext& ctx)
{
    if (ctx.state().jitEmissionError)
        return Result::Error;

    if (hasJitEntryAddress())
        return Result::Continue;

    SmallVector<SymbolFunction*> jitOrder;
    appendDepOrder(jitOrder, *this);
    return jitBatch(ctx, jitOrder);
}

Result SymbolFunction::jitBatch(TaskContext& ctx, const std::span<SymbolFunction* const> functions, const Symbol* waiterSymbol)
{
    if (ctx.state().jitEmissionError)
        return Result::Error;

    const SymbolFunction* pendingFunction       = nullptr;
    const auto*           weakRelocationBlocker = waiterSymbol ? waiterSymbol->safeCast<SymbolFunction>() : nullptr;

    for (SymbolFunction* function : functions)
    {
        if (ctx.state().jitEmissionError)
            return Result::Error;
        if (!function)
            continue;

        if (function->isIgnored())
        {
            ctx.state().jitEmissionError = true;
            return Result::Error;
        }

        if (function->hasJitEntryAddress())
            continue;

        JITPatchJob::schedule(ctx, *function, weakRelocationBlocker);
        if (!pendingFunction)
            pendingFunction = function;
    }

    if (pendingFunction)
    {
        setWaitJitCompleted(ctx, *pendingFunction, waiterSymbol);
        return Result::Pause;
    }

    return Result::Continue;
}

Result SymbolFunction::jitMaterialize(TaskContext& ctx)
{
    if (ctx.state().jitEmissionError)
        return Result::Error;

    if (isIgnored())
    {
        ctx.state().jitEmissionError = true;
        return Result::Error;
    }

    if (hasJitEntryAddress())
        return Result::Continue;

    if (!jitPrepare(ctx) && !hasJitPreparedAddress())
        return ctx.state().jitEmissionError ? Result::Error : Result::Continue;

    SWC_RESULT(jitPatch(ctx));
    SWC_RESULT(waitLocalCallDependenciesPatched(ctx, *this));

    jitFinalize(ctx);
    if (hasJitEntryAddress())
        return Result::Continue;

    ctx.state().jitEmissionError = true;
    return Result::Error;
}

void* SymbolFunction::jitForeignTargetGuard(TaskContext& ctx)
{
    SWC_ASSERT(isForeign());
    const std::scoped_lock lock(emitMutex_);
    if (void* entry = jitEntryAddress())
        return entry;

    // Use the symbol's existing JIT ownership so teardown unregisters the guard
    // before its compiler and the source declaration referenced by it disappear.
    if (JIT::emitForeignTargetGuard(ctx, jitExecMemory_, *this) != Result::Continue)
        return nullptr;
    ctx.compiler().registerPreparedJitFunction(this);
    ctx.compiler().publishJitFunctionEntry(*this, jitExecMemory_.entryPoint());
    return jitExecMemory_.entryPoint();
}

bool SymbolFunction::jitPrepare(TaskContext& ctx)
{
    const std::scoped_lock lock(emitMutex_);
    if (ctx.state().jitEmissionError)
        return false;

    if (hasJitEntryAddress())
        return false;
    if (hasJitPreparedAddress())
        return true;

    if (!hasLoweredCode())
    {
        ctx.state().jitEmissionError = true;
        return false;
    }

    if (JIT::prepare(ctx, jitExecMemory_, loweredMicroCode_.bytes, loweredMicroCode_.jitUnwindInfo(ctx), loweredMicroCode_.codeRelocations, loweredMicroCode_.tlsAccesses, loweredMicroCode_.jitUnwindBeginOffset(ctx)) != Result::Continue)
    {
        ctx.state().jitEmissionError = true;
        return false;
    }

    const void* entry = jitExecMemory_.entryPoint();
    if (!entry)
    {
        ctx.state().jitEmissionError = true;
        return false;
    }

    jitState_.add(JitStateE::Prepared, std::memory_order_acq_rel);
    ctx.compiler().registerPreparedJitFunction(this);
    ctx.compiler().notifyAlive();
    ctx.global().jobMgr().wake({this, TaskStateKind::SemaWaitSymJitPrepared});

    return true;
}

Result SymbolFunction::jitPatch(TaskContext& ctx)
{
    const std::scoped_lock lock(emitMutex_);
    if (ctx.state().jitEmissionError)
        return Result::Error;

    if (hasJitEntryAddress())
        return Result::Continue;
    if (!hasJitPreparedAddress())
        return Result::Continue;
    if (hasJitPatchedAddress())
        return Result::Continue;

    // A relocation naming this function resolves to the code being patched; the patcher
    // recognizes the owner, so the list is handed over as lowered.
    const Result patchResult = JIT::patch(ctx, jitExecMemory_, loweredMicroCode_.codeRelocations, this);
    if (patchResult == Result::Continue)
    {
        jitPatchedAddress_.exchange(jitExecMemory_.entryPoint(), std::memory_order_acq_rel);
        ctx.compiler().notifyAlive();
        ctx.global().jobMgr().wake({this, TaskStateKind::SemaWaitSymJitPatched});
    }

    if (patchResult == Result::Error)
        ctx.state().jitEmissionError = true;

    return patchResult;
}

void SymbolFunction::jitFinalize(TaskContext& ctx)
{
    const std::scoped_lock lock(emitMutex_);
    if (ctx.state().jitEmissionError)
        return;

    if (hasJitEntryAddress())
        return;
    if (!hasJitPreparedAddress())
        return;

    JIT::finalize(jitExecMemory_);

    void* entry = jitPatchAddress();
    SWC_ASSERT(entry != nullptr);

    ctx.compiler().publishJitFunctionEntry(*this, entry);
    ctx.compiler().notifyAlive();
}

SWC_END_NAMESPACE();
