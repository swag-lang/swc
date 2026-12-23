#include "pch.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroOptimizerStats.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroSsaState.h"
#include "Backend/Micro/MicroVerify.h"
#include "Backend/Micro/Passes/Pass.AccumulateRecursion.h"
#include "Backend/Micro/Passes/Pass.BranchSimplify.h"
#include "Backend/Micro/Passes/Pass.ColdBlockLayout.h"
#include "Backend/Micro/Passes/Pass.ConstantFolding.h"
#include "Backend/Micro/Passes/Pass.CopyElimination.h"
#include "Backend/Micro/Passes/Pass.DeadCodeElimination.h"
#include "Backend/Micro/Passes/Pass.Emit.h"
#include "Backend/Micro/Passes/Pass.FrameCompact.h"
#include "Backend/Micro/Passes/Pass.InductionVariable.h"
#include "Backend/Micro/Passes/Pass.InstructionCombine.h"
#include "Backend/Micro/Passes/Pass.Legalize.h"
#include "Backend/Micro/Passes/Pass.LoopInvariantCodeMotion.h"
#include "Backend/Micro/Passes/Pass.LoopLoadForward.h"
#include "Backend/Micro/Passes/Pass.LoopUnroll.h"
#include "Backend/Micro/Passes/Pass.MemToReg.h"
#include "Backend/Micro/Passes/Pass.PostRADeadCodeElim.h"
#include "Backend/Micro/Passes/Pass.PostRALoopHoist.h"
#include "Backend/Micro/Passes/Pass.PostRALoopRotate.h"
#include "Backend/Micro/Passes/Pass.PostRAPeephole.h"
#include "Backend/Micro/Passes/Pass.PreRAPeephole.h"
#include "Backend/Micro/Passes/Pass.PrologEpilog.h"
#include "Backend/Micro/Passes/Pass.PrologEpilogSanitize.h"
#include "Backend/Micro/Passes/Pass.RegisterAllocation.h"
#include "Backend/Micro/Passes/Pass.Sanity.h"
#include "Backend/Micro/Passes/Pass.SinkToUse.h"
#include "Backend/Micro/Passes/Pass.SlpVectorize.h"
#include "Backend/Micro/Passes/Pass.StackAdjustNormalize.h"
#include "Backend/Micro/Passes/Pass.StoreForwardSplit.h"
#include "Backend/Micro/Passes/Pass.StrengthReduction.h"
#include "Backend/Micro/Passes/Pass.ValueBorrowFastPath.h"
#include "Backend/Micro/Passes/Pass.ValueNumbering.h"
#include "Backend/Micro/Passes/Pass.VecLoopPromote.h"
#include "Backend/Micro/Passes/Pass.WebRename.h"
#include "Backend/RuntimeName.h"
#include "Main/Global.h"
#include "Main/TaskContext.h"
#include "Support/Core/Utf8Helper.h"
#include "Support/Report/Assert.h"
#include "Support/Report/Diagnostic.h"
#include "Support/Report/Logger.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    using MicroOptimizationLimits::Pipeline::K_OPT_ITERATION_OFF;
    // Leave room for interacting rewrites after full unrolling. Constant-address
    // and select-width chains converge within their own passes, rather than
    // consuming one whole sweep per unrolled iteration. --validate-micro catches
    // an oscillating rule by its re-entered state before this budget is exhausted.
    using MicroOptimizationLimits::Pipeline::K_OPT_ITERATION_ON;
    using MicroOptimizationLimits::Pipeline::K_RA_ITERATION_ON;

    std::string passStageName(const MicroPass& pass, bool before)
    {
        return std::format("{}-{}", before ? "pre" : "post", pass.name());
    }

    bool shouldPrintPass(const MicroPassContext& context, const MicroPass& pass, bool before)
    {
        if (context.passPrintOptions.empty())
            return false;

        const std::string stageName = passStageName(pass, before);
        for (const Utf8& options : context.passPrintOptions)
        {
            if (std::string_view{options} == stageName)
                return true;
        }

        return false;
    }

    std::string backendOptimizeWithInstructionStats(const MicroPassContext& context, const MicroBuilder& builder)
    {
        const Runtime::BuildCfgBackend& backendCfg = builder.backendBuildCfg();
        std::string                     optimize   = std::string{optimLevelName(backendCfg.optimLevel)};
        if (!backendCfg.optimizes())
            return optimize;

        const size_t countAfter  = context.instructions->count();
        const size_t countBefore = context.printInstrCountBefore;
        double       gainPercent = 0.0;

        if (countBefore)
        {
            const double delta = static_cast<double>(countBefore) - static_cast<double>(countAfter);
            gainPercent        = (delta * 100.0) / static_cast<double>(countBefore);
        }

        return std::format("{} (instr: {} -> {}, gain: {}%)", optimize, countBefore, countAfter, Utf8Helper::formatFixedDecimal(gainPercent, 2));
    }

    void printPassHeader(const MicroPassContext& context, const TaskContext& ctx, const MicroBuilder& builder, std::string_view stageName)
    {
        const Utf8             symbolStorage = builder.printSymbolName();
        const Utf8             fileStorage   = builder.printFilePath();
        const std::string_view symbolName    = symbolStorage.empty() ? std::string_view{"<unknown-symbol>"} : std::string_view{symbolStorage};
        const std::string_view filePath      = fileStorage.empty() ? std::string_view{"<unknown-file>"} : std::string_view{fileStorage};
        const uint32_t         sourceLine    = builder.printSourceLine();
        const std::string      optimize      = backendOptimizeWithInstructionStats(context, builder);

        Logger::print(ctx, "[micro]");
        Logger::print(ctx, "\n");

        Logger::print(ctx, "  stage");
        Logger::print(ctx, "    : ");
        Logger::print(ctx, stageName);
        Logger::print(ctx, "\n");

        Logger::print(ctx, "  function");
        Logger::print(ctx, " : ");
        Logger::print(ctx, symbolName);
        Logger::print(ctx, "\n");

        Logger::print(ctx, "  location");
        Logger::print(ctx, " : ");
        Logger::print(ctx, std::format("{}:{}", filePath, sourceLine));
        Logger::print(ctx, "\n");

        Logger::print(ctx, "  optimize");
        Logger::print(ctx, " : ");
        Logger::print(ctx, optimize);
        Logger::print(ctx, "\n");
    }

    void printPassInstructions(const MicroPassContext& context, const MicroPass& pass, bool before)
    {
        if (!context.taskContext || !context.builder)
            return;

        const TaskContext&       ctx     = *context.taskContext;
        const MicroBuilder&      builder = *context.builder;
        const Logger::ScopedLock loggerLock(ctx.global().logger());

        const std::string stageName = passStageName(pass, before);

        Logger::print(ctx, "\n");
        printPassHeader(context, ctx, builder, stageName);

        const MicroRegPrintMode printMode = before ? pass.printModeBefore() : pass.printModeAfter();
        const Encoder*          encoder   = printMode == MicroRegPrintMode::Concrete ? context.encoder : nullptr;
        builder.printInstructions(printMode, encoder);
    }

    uint32_t optimizationIterationLimit(const Runtime::BuildCfgBackend& backendCfg)
    {
        if (!backendCfg.optimizes())
            return MicroOptimizationLimits::configured(backendCfg.optimizer.iterations.preRaSweeps, K_OPT_ITERATION_OFF);
        return MicroOptimizationLimits::configured(backendCfg.optimizer.iterations.preRaSweeps, K_OPT_ITERATION_ON);
    }

    uint32_t loopIterationLimit(const MicroPassContext& context, const uint32_t defaultLimit)
    {
        if (context.optimizationIterationLimit)
            return context.optimizationIterationLimit;
        return defaultLimit;
    }

    struct VerifyStateCache
    {
        bool     hasCurrentState = false;
        uint64_t structuralHash  = 0;
    };

    struct LoopPassSettings
    {
        uint32_t         maxIterations     = 0;
        bool             pruneStableSuffix = false;
        std::string_view name;
    };

#if SWC_HAS_VALIDATE_MICRO
    struct LoopPassTraceEntry
    {
        std::string passName;
        uint64_t    structuralHash = 0;
    };
#endif

#if SWC_HAS_VALIDATE_MICRO
    Result verifyCurrentState(const MicroPassContext& context, std::string_view phase, VerifyStateCache& cache)
    {
        if (!MicroVerify::isEnabled(context))
            return Result::Continue;

        // Several consecutive checks can observe the same IR state. Cache the
        // structural hash until a pass actually runs, otherwise validation-heavy
        // builds spend most of their time re-verifying unchanged micro code.
        if (!cache.hasCurrentState)
        {
            SWC_RESULT(MicroVerify::verify(context, phase, &cache.structuralHash));
            cache.hasCurrentState = true;
        }
        return Result::Continue;
    }
#endif

    Result runPass(MicroPassContext& context, MicroPass& pass, [[maybe_unused]] VerifyStateCache& verifyCache)
    {
        uint64_t storageRevisionBefore = 0;
        if (context.instructions)
            storageRevisionBefore = context.instructions->revision();

#if SWC_HAS_VALIDATE_MICRO
        const bool verifyMicro = MicroVerify::isEnabled(context);
#else
        constexpr bool verifyMicro = false;
#endif
#if SWC_HAS_VALIDATE_MICRO
        uint64_t structuralHashBefore = 0;
        if (verifyMicro)
        {
            const std::string stageNameBefore = passStageName(pass, true);
            SWC_RESULT(verifyCurrentState(context, stageNameBefore, verifyCache));
            structuralHashBefore = verifyCache.structuralHash;
        }
#endif

        if (shouldPrintPass(context, pass, true))
            printPassInstructions(context, pass, true);

        context.passChanged                         = false;
        MicroOptimizerPassStats*              stats = nullptr;
        std::chrono::steady_clock::time_point started;
        uint64_t                              cfgBuildId = 0;
        if (context.optimizerStats)
        {
            stats                              = &context.optimizerStats->pass(pass.name());
            context.optimizerStats->activePass = stats;
            ++stats->calls;
            stats->inputInstructions += context.instructions ? context.instructions->count() : 0;
            cfgBuildId = context.builder ? context.builder->controlFlowGraphBuildId() : 0;
            started    = std::chrono::steady_clock::now();
        }
        const Result passResult = pass.run(context);
        if (stats)
        {
            stats->elapsedNs += static_cast<uint64_t>(std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now() - started).count());
            stats->changed += context.passChanged ? 1 : 0;
            stats->errors += passResult == Result::Error ? 1 : 0;
            stats->outputInstructions += context.instructions ? context.instructions->count() : 0;
            stats->cfgBuilds += context.builder ? context.builder->controlFlowGraphBuildId() - cfgBuildId : 0;
            context.optimizerStats->activePass = nullptr;
        }
        SWC_RESULT(passResult);

        uint64_t storageRevisionAfter = storageRevisionBefore;
        if (context.instructions && (context.passChanged || verifyMicro))
            storageRevisionAfter = context.instructions->revision();

        // passChanged is the invalidation contract between transforms and shared
        // analyses. A storage revision change means block layout changed. Passes
        // that rewrite control-flow operands in place invalidate the CFG directly.
        if (context.passChanged && context.builder)
        {
            if (storageRevisionAfter != storageRevisionBefore)
                context.builder->invalidateControlFlowGraph();
        }

        if (context.passChanged && context.builder &&
            (storageRevisionAfter != storageRevisionBefore || context.builder->hasRelocationsToPrune()))
            context.builder->pruneDeadRelocations();

        if (context.passChanged && context.ssaState)
            context.ssaState->invalidate();

#if SWC_HAS_VALIDATE_MICRO
        if (verifyMicro)
        {
            const std::string stageNameAfter = passStageName(pass, false);
            verifyCache.hasCurrentState      = false;
            SWC_RESULT(verifyCurrentState(context, stageNameAfter, verifyCache));
            const uint64_t structuralHashAfter = verifyCache.structuralHash;

            // Keep passChanged honest in both directions: missing it leaves stale
            // analyses alive, setting it gratuitously can mask non-converging loops.
            if (!context.passChanged)
            {
                if (storageRevisionAfter != storageRevisionBefore || structuralHashAfter != structuralHashBefore)
                {
                    return MicroVerify::reportError(context, pass.name(), "pass mutated micro state without setting passChanged");
                }
            }
            else if (storageRevisionAfter == storageRevisionBefore && structuralHashAfter == structuralHashBefore)
            {
                return MicroVerify::reportError(context, pass.name(), "pass set passChanged but produced no observable micro-state change");
            }
        }
#endif

        if (shouldPrintPass(context, pass, false))
            printPassInstructions(context, pass, false);

        return Result::Continue;
    }

    // A loop that stops before its fixed point leaves the function in whatever state its last
    // sweep produced, and everything downstream - the rest of the pipeline, the JIT, the emitted
    // artifact - reads that state as final. It is a compiler defect, so it is reported as one, in
    // every configuration: a build that stops without saying why sends the reader looking for the
    // cause in their own source, where it is not.
    Result reportUnconvergedLoop(const MicroPassContext& context, std::string_view loopName, uint32_t sweeps)
    {
        if (!context.taskContext)
            return Result::Error;

        Utf8 functionName = context.builder ? context.builder->printSymbolName() : Utf8{};
        if (functionName.empty())
            functionName = "<compiler-generated>";

        auto diagnostic = Diagnostic::get(DiagnosticId::misc_err_internal_codegen_failure);
        diagnostic.addArgument(Diagnostic::ARG_WHAT, functionName);
        diagnostic.addArgument(Diagnostic::ARG_BECAUSE, std::format("the {} still rewrites it after {} sweeps", loopName, sweeps));
        diagnostic.report(*context.taskContext);
        return Result::Error;
    }

    Result runLinearPasses(MicroPassContext& context, std::span<MicroPass* const> passes, VerifyStateCache& verifyCache)
    {
        for (MicroPass* pass : passes)
        {
            SWC_ASSERT(pass != nullptr);
            SWC_RESULT(runPass(context, *pass, verifyCache));
        }

        return Result::Continue;
    }

    // Best-effort fixed-point loop. Sweeps the passes until an iteration
    // mutates nothing, or the iteration cap is hit. Unlike runLoopPasses this
    // never fails on non-convergence: it simply stops at the cap and keeps the
    // (always-valid) IR produced by the last sweep. Intended for post-RA
    // cleanup passes that cascade but are not provably convergent.
    Result runBoundedLoopPasses(MicroPassContext& context, std::span<MicroPass* const> passes, const uint32_t maxIterations, VerifyStateCache& verifyCache)
    {
        if (passes.empty())
            return Result::Continue;

        size_t   passesToRun = passes.size();
        uint32_t sweeps      = 0;
        bool     stopped     = false;
        for (uint32_t iteration = 0; iteration < maxIterations; ++iteration)
        {
            ++sweeps;
            // Forwarding that relies on the freshly allocated IR runs only
            // on the first sweep. Later sweeps may still apply local rewrites
            // that reprove liveness on the current instruction stream.
            context.isFirstOptimizationSweep = iteration == 0;

            bool   iterationMutated   = false;
            size_t lastChangedPassEnd = 0;
            for (size_t passIndex = 0; passIndex < passesToRun; ++passIndex)
            {
                SWC_RESULT(runPass(context, *passes[passIndex], verifyCache));
                if (context.passChanged)
                {
                    iterationMutated   = true;
                    lastChangedPassEnd = passIndex + 1;
                    passesToRun        = passes.size();
                }
            }

            stopped = iterationMutated;
            if (!iterationMutated)
                break;

            // The second sweep changes the forwarding policy, so every pass
            // must see it. Later unchanged suffixes already saw this exact IR;
            // recheck them only if a preceding pass mutates it again.
            passesToRun = iteration == 0 ? passes.size() : lastChangedPassEnd;
        }

        context.isFirstOptimizationSweep = true;
        if (context.optimizerStats)
            context.optimizerStats->observeBudget("post-ra-sweeps", sweeps, maxIterations, stopped, stopped && context.builder ? std::string_view{context.builder->printSymbolName()} : std::string_view{});

        return Result::Continue;
    }

    Result runLoopPasses(MicroPassContext& context, std::span<MicroPass* const> passes, const LoopPassSettings& settings, VerifyStateCache& verifyCache)
    {
        if (passes.empty())
            return Result::Continue;

#if SWC_HAS_VALIDATE_MICRO
        FlatKey64Set seenStates;
        if (MicroVerify::isEnabled(context))
        {
            seenStates.reserve(static_cast<size_t>(settings.maxIterations) + 1);
            SWC_RESULT(verifyCurrentState(context, "optimization-loop-start", verifyCache));
            seenStates.insert(verifyCache.structuralHash);
        }
#endif

        bool     reachedFixedPoint = false;
        size_t   passesToRun       = passes.size();
        uint32_t sweeps            = 0;

        // A long chain of tests can fold one link per sweep. A sweep that makes the function smaller
        // than it has ever been is progress, and its size bounds how often that can happen, so the
        // budget only counts the sweeps since the last one.
        uint32_t smallestCount = context.instructions ? context.instructions->count() : 0;
        uint32_t sweepLimit    = settings.maxIterations;
        for (uint32_t iteration = 0; iteration < sweepLimit; ++iteration)
        {
            ++sweeps;
            context.isFirstAllocationSweep = iteration == 0;
            if (iteration == 0)
            {
                context.globalReservedRegs.clear();
                context.intervalAllocated = false;
            }

            bool   iterationMutated   = false;
            size_t lastChangedPassEnd = 0;
#if SWC_HAS_VALIDATE_MICRO
            std::vector<LoopPassTraceEntry> iterationTrace;
            if (MicroVerify::isEnabled(context))
                iterationTrace.reserve(passes.size());
#endif
            for (size_t passIndex = 0; passIndex < passesToRun; ++passIndex)
            {
                MicroPass* pass = passes[passIndex];
                SWC_RESULT(runPass(context, *pass, verifyCache));
                if (context.passChanged)
                {
                    iterationMutated   = true;
                    lastChangedPassEnd = passIndex + 1;

                    // The remaining passes must observe this mutation now. If none
                    // of them changes the IR, they are already at their fixed point
                    // and the next sweep only needs to recheck this prefix.
                    passesToRun = passes.size();
                }
#if SWC_HAS_VALIDATE_MICRO
                if (MicroVerify::isEnabled(context) && context.passChanged)
                {
                    SWC_ASSERT(verifyCache.hasCurrentState);
                    iterationTrace.emplace_back(LoopPassTraceEntry{.passName = std::string{pass->name()}, .structuralHash = verifyCache.structuralHash});
                }
#endif
            }

            if (!iterationMutated)
            {
                reachedFixedPoint = true;
                break;
            }

            if (context.instructions && context.instructions->count() < smallestCount)
            {
                smallestCount = context.instructions->count();
                sweepLimit    = iteration + 1 + settings.maxIterations;
            }

            // RA passes deliberately change behavior after their first sweep, so a
            // no-change result there is not reusable in the next iteration.
            passesToRun = settings.pruneStableSuffix ? lastChangedPassEnd : passes.size();

#if SWC_HAS_VALIDATE_MICRO
            if (MicroVerify::isEnabled(context))
            {
                SWC_ASSERT(verifyCache.hasCurrentState);
                const uint64_t structuralHash = verifyCache.structuralHash;
                if (!seenStates.insert(structuralHash))
                {
                    std::string traceText;
                    if (!iterationTrace.empty())
                    {
                        traceText = " after";
                        for (const auto& traceEntry : iterationTrace)
                            traceText += std::format(" {}(0x{:016X})", traceEntry.passName, traceEntry.structuralHash);
                    }

                    return MicroVerify::reportError(context, "optimization-loop", std::format("re-entered a previous micro state at iteration {}{}", iteration + 1, traceText));
                }
            }
#endif
        }

        if (context.optimizerStats)
            context.optimizerStats->observeBudget(settings.name, sweeps, sweepLimit, !reachedFixedPoint, !reachedFixedPoint && context.builder ? std::string_view{context.builder->printSymbolName()} : std::string_view{});
        if (!reachedFixedPoint)
            return reportUnconvergedLoop(context, settings.name, sweeps);

        context.isFirstAllocationSweep = true;
        return Result::Continue;
    }

    // Publishes one lazily-built SSA state to every pass that works on virtual registers, from
    // the first optimization sweep to the scheduling that opens register allocation. runPass
    // invalidates it as soon as a transform mutates the IR, so consecutive passes that change
    // nothing read the same analysis.
    class SharedSsaScope
    {
    public:
        explicit SharedSsaScope(MicroPassContext& context) :
            context_(&context)
        {
            if (!context.builder || !context.operands)
                return;

            // Reuse analysis buffers across similar functions, but discard an
            // outlier before a much smaller function's optimization starts.
            thread_local MicroSsaState ssaState;
            ssaState.clear(static_cast<uint32_t>(context.instructions->slotCount()));
            context.ssaState = &ssaState;
        }

        ~SharedSsaScope() { context_->ssaState = nullptr; }

        SharedSsaScope(const SharedSsaScope&)            = delete;
        SharedSsaScope& operator=(const SharedSsaScope&) = delete;

    private:
        MicroPassContext* context_;
    };
}

MicroPassManager::MicroPassManager()
{
    // Structural passes
    sanityPass_               = std::make_unique<MicroSanityPass>();
    stackAdjustNormalizePass_ = std::make_unique<MicroStackAdjustNormalizePass>();
    memToRegPass_             = std::make_unique<MicroMemToRegPass>();
    frameCompactPass_         = std::make_unique<MicroFrameCompactPass>();
    valueBorrowFastPathPass_  = std::make_unique<MicroValueBorrowFastPathPass>();
    legalizePass_             = std::make_unique<MicroLegalizePass>();
    regAllocPass_             = std::make_unique<MicroRegisterAllocationPass>();
    prologEpilogPass_         = std::make_unique<MicroPrologEpilogPass>();
    prologEpilogSanitizePass_ = std::make_unique<MicroPrologEpilogSanitizePass>();
    coldBlockLayoutPass_      = std::make_unique<MicroColdBlockLayoutPass>();
    emitPass_                 = std::make_unique<MicroEmitPass>();

    // Pre-RA optimization passes
    preRaPeepholePass_         = std::make_unique<MicroPreRaPeepholePass>();
    constantFoldingPass_       = std::make_unique<MicroConstantFoldingPass>();
    copyEliminationPass_       = std::make_unique<MicroCopyEliminationPass>();
    instructionCombinePass_    = std::make_unique<MicroInstructionCombinePass>();
    strengthReductionPass_     = std::make_unique<MicroStrengthReductionPass>(true);
    lateStrengthReductionPass_ = std::make_unique<MicroStrengthReductionPass>();
    inductionVariablePass_     = std::make_unique<MicroInductionVariablePass>();
    lateInductionVariablePass_ = std::make_unique<MicroInductionVariablePass>(true);
    valueNumberingPass_        = std::make_unique<MicroValueNumberingPass>();
    licmPass_                  = std::make_unique<MicroLoopInvariantCodeMotionPass>();
    sinkToUsePass_             = std::make_unique<MicroSinkToUsePass>();
    loopLoadForwardPass_       = std::make_unique<MicroLoopLoadForwardPass>();
    deadCodeEliminationPass_   = std::make_unique<MicroDeadCodeEliminationPass>();
    branchSimplifyPass_        = std::make_unique<MicroBranchSimplifyPass>();
    lateBranchSimplifyPass_    = std::make_unique<MicroBranchSimplifyPass>(true);
    loopUnrollPass_            = std::make_unique<MicroLoopUnrollPass>();
    loopVectorizePass_         = std::make_unique<MicroLoopUnrollPass>(true);
    slpVectorizePass_          = std::make_unique<MicroSlpVectorizePass>();
    storeForwardSplitPass_     = std::make_unique<MicroStoreForwardSplitPass>();
    accumulateRecursionPass_   = std::make_unique<MicroAccumulateRecursionPass>();
    webRenamePass_             = std::make_unique<MicroWebRenamePass>();
    vecLoopPromotePass_        = std::make_unique<MicroVecLoopPromotePass>();

    // Post-RA optimization passes
    postRaPeepholePass_     = std::make_unique<MicroPostRaPeepholePass>();
    prePrologueDcePass_     = std::make_unique<MicroPostRaDeadCodeElimPass>(true);
    postRaDeadCodeElimPass_ = std::make_unique<MicroPostRaDeadCodeElimPass>();
    postRaLoopRotatePass_   = std::make_unique<MicroPostRaLoopRotatePass>();
    postRaLoopHoistPass_    = std::make_unique<MicroPostRaLoopHoistPass>();
}

MicroPassManager::~MicroPassManager()                                      = default;
MicroPassManager::MicroPassManager(MicroPassManager&&) noexcept            = default;
MicroPassManager& MicroPassManager::operator=(MicroPassManager&&) noexcept = default;

void MicroPassManager::clear()
{
    startPasses_.clear();
    preRaLoopPasses_.clear();
    vectorizePasses_.clear();
    preRaFinalPasses_.clear();
    raLoopPasses_.clear();
    preRaAnalysisPasses_.clear();
    postRaSetupPasses_.clear();
    postRaOptimPasses_.clear();
    finalPasses_.clear();
}

void MicroPassManager::configureDefaultPipeline(const Runtime::BuildCfgBackend& backendCfg)
{
    clear();

    const bool optimize = backendCfg.optimizes();
    const bool costly   = backendCfg.runsCostlyOptimizations();

    // Phase 1 - Initial lowering (runs once).
    // Only stack adjustment normalization. Legalize is deferred to the RA loop:
    // pre-RA optimization passes work on unconstrained virtual-register IR and
    // shouldn't see encoder-specific rewrites.
    addStartPass(*stackAdjustNormalizePass_);

    // The value-borrow extent test goes in front of the write checks the optimization loop kept,
    // first among the passes that run once on the converged pre-RA IR.
    addPreRaFinalPass(*valueBorrowFastPathPass_);
    // Rematerialized fallback arguments leave their old virtual address chains dead.
    // Remove them before allocation, where even a dead definition can force a spill.
    if (optimize)
        addPreRaFinalPass(*deadCodeEliminationPass_);

    // Phase 2 - Pre-RA optimization loop (operates on virtual registers only).
    // Iterates until fixed point before touching register allocation.
    if (optimize)
    {
        addPreRaLoopPass(*preRaPeepholePass_);
        // mem2reg promotes non-escaping, non-loop-carried scalar stack slots to
        // virtual registers. It runs after the peephole so the frame-base
        // computation (`mov reg, sp; add reg, C`) has been folded into a single
        // `lea reg, [sp + C]` it can recognize; the promoted register copies are
        // then cleaned up by copy elimination and the rest of the loop.
        addPreRaLoopPass(*memToRegPass_);
        addPreRaLoopPass(*constantFoldingPass_);
        addPreRaLoopPass(*copyEliminationPass_);
        // Carry the products of a loop counter, and the pointers built from
        // them, instead of recomputing them on every trip. Runs before the
        // instruction combine: a sum of a base and an induction is a pointer
        // to carry, and once the combine has folded it into an address mode
        // there is nothing left to carry, only an index to keep live beside
        // its base. Value numbering later shares the carriers of one stride.
        if (costly)
            addPreRaLoopPass(*inductionVariablePass_);
        addPreRaLoopPass(*instructionCombinePass_);
        if (costly)
            addPreRaLoopPass(*strengthReductionPass_);
        if (costly)
            addPreRaLoopPass(*webRenamePass_);
        // Deduplicate identical dominating computes. Runs after strength
        // reduction so the multiply-high expansions of `u / C` and `u % C`
        // exist to be shared, and before LICM so a loop body slimmed by
        // sharing exposes more hoisting.
        if (costly)
            addPreRaLoopPass(*valueNumberingPass_);
        // Hoist loop-invariant address/load/constant computations into the loop
        // preheader. Runs after instruction-combine so address modes (lea) are
        // already formed, and before DCE so any now-redundant copies are cleaned.
        if (costly)
            addPreRaLoopPass(*licmPass_);
        // Claim loop regions for packed stack chunks: hoist their load to the
        // preheader, sink their store to the exit, keep the value in one
        // loop-carried vector register inside. A no-op until the SLP pass has
        // produced packed accesses, so during the first pre-RA convergence it
        // never fires; in the post-vectorize cleanup loop it runs after DCE
        // has removed the dead scalar chains that would otherwise still read
        // the promoted locations.
        addPreRaLoopPass(*vecLoopPromotePass_);
        addPreRaLoopPass(*deadCodeEliminationPass_);
        addPreRaLoopPass(*branchSimplifyPass_);
        // Full-unrolls small counted loops. Runs last in the sweep so the
        // body it sizes up is already simplified, and the sweep after an
        // unroll folds the per-copy constant counters through extends and
        // address modes.
        if (costly)
            addPreRaLoopPass(*loopUnrollPass_);

        // Once on the converged IR, where a recursive return is down to the
        // call, the operation and the return: the last self-call of
        // `x op self(...)` becomes a loop the vectorizers and the cleanup
        // loop then see like any other.
        if (costly)
            addVectorizePass(*accumulateRecursionPass_);
        // Runs once after the loop above has converged, on the canonical
        // scalar IR. Self-gated on the build configuration's vectorization
        // policy; when it rewrites something, the pre-RA loop runs again to
        // clean up the dead scalar chains.
        if (costly)
            addVectorizePass(*loopVectorizePass_);
        addVectorizePass(*slpVectorizePass_);
        // Last of the passes that create 16-byte loads: one that narrower stores of its
        // loop wrote would wait for them to reach the cache, so it reads two halves.
        addVectorizePass(*storeForwardSplitPass_);
        // Carry adjacent elements only after loop/alias shapes have converged
        // and vectorization has selected its lanes. Analyze each function once;
        // the ordinary cleanup loop folds the new copies.
        if (costly)
            addVectorizePass(*loopLoadForwardPass_);
        // Then carry the addresses whose scale legalization would split into
        // two leas per trip. Before this point the index form is what load
        // forwarding matches adjacent elements with.
        if (costly)
            addVectorizePass(*lateInductionVariablePass_);
        // Also once on the converged IR: a short-circuit exit takes the
        // constant its branch pins only when no fold of the loop wants the
        // chain any more. The cleanup loop then drops the dead setcc.
        addVectorizePass(*lateBranchSimplifyPass_);
        // Also once on the converged IR: the signed divisions by a constant
        // that no test or definition proved non-negative take their
        // sign-corrected expansion here, and the cleanup loop shares and
        // hoists its parts.
        if (costly)
            addVectorizePass(*lateStrengthReductionPass_);

        // Once, on the converged IR: the frame keeps only the objects the body still
        // reaches. Nothing after this point creates a frame access the layout would
        // have to grow for; the allocator adds its spill area beside the frame.
        addPreRaFinalPass(*frameCompactPass_);
    }

    // Static sanity analysis, followed by removal of proof-only markers. Runs once, before the
    // pre-RA optimization loop, on the unoptimized IR (no dead-code elimination or
    // offset folding has hidden a dereference yet). It self-gates on the per-function
    // sanity mask, so it is a no-op where the checks are turned off.
    addPreRaAnalysisPass(*sanityPass_);

    // Phase 3 - Register allocation loop.
    // Legalize can introduce new virtual registers; RegAlloc can introduce spills that
    // need another Legalize pass. They iterate together until stable.
    //
    // Scheduling for register pressure runs once here, on the converged
    // pre-RA IR: a pure single-use definition moves down to its one consumer,
    // so a block emitted as materialize-everything-then-compute stops keeping
    // its whole value set live at once. It reorders without reducing anything
    // the optimization loop's fixed point measures, so it cannot live inside
    // that loop; the pass gates itself to the first allocation sweep.
    if (costly)
        addRaLoopPass(*sinkToUsePass_);
    addRaLoopPass(*legalizePass_);
    addRaLoopPass(*regAllocPass_);

    // Phase 4 - Post-RA finalization (runs once, on physical registers).
    addPostRaSetupPass(*prologEpilogPass_);
    if (optimize)
    {
        addPostRaOptimPass(*postRaPeepholePass_);
        addPostRaOptimPass(*postRaDeadCodeElimPass_);
        // Splits a loop-invariant reload's live range at the loop boundary. Runs
        // after the peephole has folded what it can, so the loads it sees are
        // the ones that survive, and inside the sweep loop so the dead-code pass
        // of the next iteration collects anything it strands.
        addPostRaOptimPass(*postRaLoopHoistPass_);
        // Turns a `while`'s unconditional back edge into the test itself, which
        // is what clang-cl and MSVC emit and one instruction per iteration
        // cheaper. It runs here rather than pre-RA on purpose: the same rewrite
        // before allocation also moves where the loop header sits, and the
        // allocator can spill a loop-carried accumulator when that boundary moves.
        // Rotating the test here keeps the allocator's register assignments.
        addPostRaOptimPass(*postRaLoopRotatePass_);
    }
    addFinalPass(*prologEpilogSanitizePass_);
    // Last, so the prologue and epilogue rewrites above still read a function that ends
    // with its return.
    if (optimize)
        addFinalPass(*coldBlockLayoutPass_);
    emitPass_->setAlignLoopHeaders(optimize);
    addFinalPass(*emitPass_);
}

Result MicroPassManager::run(MicroPassContext& context) const
{
    SWC_ASSERT(context.instructions != nullptr);
    context.vectorizedLoopHeaders.clear();
    VerifyStateCache verifyCache;

    SWC_RESULT(runLinearPasses(context, startPasses_, verifyCache));

    context.printInstrCountBefore = context.instructions->count();

    // Read-only analyses over the unoptimized virtual-register IR (run once, before
    // any optimization). Running before the optimization loop keeps the IR faithful
    // to the source - dead code, address computations and unfolded offsets are all
    // still present - which the null-dereference sanity analysis relies on.
    SWC_RESULT(runLinearPasses(context, preRaAnalysisPasses_, verifyCache));

    // Pre-RA optimization loop - converges on the virtual-register IR.
    SWC_ASSERT(context.builder);
    const uint32_t         preRaMaxIterations = std::max<uint32_t>(loopIterationLimit(context, optimizationIterationLimit(context.builder->backendBuildCfg())), 1);
    const LoopPassSettings preRaSettings{.maxIterations = preRaMaxIterations, .pruneStableSuffix = true, .name = "pre-ra-optimization-loop"};
    std::optional<SharedSsaScope> sharedSsa(std::in_place, context);
    context.deferXorMemoryFoldForSlp = context.builder->backendBuildCfg().vectorize && !vectorizePasses_.empty();
    context.deferredXorMemoryFold    = false;
    SWC_RESULT(runLoopPasses(context, preRaLoopPasses_, preRaSettings, verifyCache));
    context.deferXorMemoryFoldForSlp = false;

    // Auto-vectorization runs once on the converged scalar IR. When it fires,
    // the pre-RA loop runs again: the scalar chains it strands are dead code,
    // and the packed sequence itself benefits from copy elimination.
    if (!vectorizePasses_.empty())
    {
        // runPass resets passChanged before each pass. Keep the result of every
        // vectorization pass here: a following no-op transform must not hide a
        // preceding SLP rewrite and skip the scalar cleanup it requires.
        bool vectorizeChanged = false;
        for (MicroPass* pass : vectorizePasses_)
        {
            SWC_ASSERT(pass != nullptr);
            SWC_RESULT(runPass(context, *pass, verifyCache));
            vectorizeChanged |= context.passChanged;
        }
        if (vectorizeChanged || context.deferredXorMemoryFold)
        {
            const LoopPassSettings cleanupSettings{.maxIterations = preRaMaxIterations, .pruneStableSuffix = true, .name = "post-vectorize-cleanup-loop"};
            SWC_RESULT(runLoopPasses(context, preRaLoopPasses_, cleanupSettings, verifyCache));
        }
    }

    // The IR is now a fixed point of every pass of the loop. A final pass that belongs to the
    // loop too has nothing to find until another final pass rewrites something.
    bool convergedIrChanged = false;
    for (MicroPass* pass : preRaFinalPasses_)
    {
        SWC_ASSERT(pass != nullptr);
        if (!convergedIrChanged && std::ranges::find(preRaLoopPasses_, pass) != preRaLoopPasses_.end())
            continue;
        SWC_RESULT(runPass(context, *pass, verifyCache));
        convergedIrChanged |= context.passChanged;
    }

    // Register allocation loop - legalize + regalloc iterate until stable.
    const uint32_t         raMaxIterations = std::max<uint32_t>(loopIterationLimit(context, MicroOptimizationLimits::configured(context.optimizer().iterations.allocationSweeps, K_RA_ITERATION_ON)), 1);
    const LoopPassSettings raSettings{.maxIterations = raMaxIterations, .name = "ra-legalize-loop"};
    SWC_RESULT(runLoopPasses(context, raLoopPasses_, raSettings, verifyCache));
    sharedSsa.reset();

    if (!postRaOptimPasses_.empty() && !postRaSetupPasses_.empty())
    {
        const auto prePrologueSweeps = MicroOptimizationLimits::configured(context.optimizer().iterations.prePrologueSweeps, MicroOptimizationLimits::Pipeline::K_PRE_PROLOGUE_SWEEPS);
        uint32_t   sweeps            = 0;
        bool       stopped           = false;
        for (uint32_t iteration = 0; iteration < prePrologueSweeps; ++iteration)
        {
            ++sweeps;
            SWC_RESULT(runPass(context, *postRaPeepholePass_, verifyCache));
            bool changed = context.passChanged;
            SWC_RESULT(runPass(context, *prePrologueDcePass_, verifyCache));
            changed |= context.passChanged;
            stopped = changed;

            // Both passes read only the instructions and a context this loop leaves alone: a
            // sweep that changes neither hands the next one the same input, which it would
            // leave unchanged too.
            if (!changed)
                break;
        }
        if (context.optimizerStats)
            context.optimizerStats->observeBudget("pre-prologue-sweeps", sweeps, prePrologueSweeps, stopped);
    }

    SWC_RESULT(runLinearPasses(context, postRaSetupPasses_, verifyCache));

    // Post-RA optimization loop - peephole and dead-code elimination feed each
    // other (a folded copy exposes a dead compare, an erased compare exposes a
    // dead def). Sweeping repeatedly lets those cascades settle instead of
    // stopping after a single pass.
    //
    // Unlike the algebraic pre-RA loop, these physical-register cleanups are
    // not guaranteed to converge on a unique fixed point, so this is a
    // best-effort bounded loop: stop as soon as a sweep changes nothing, and
    // otherwise stop at the iteration cap keeping whatever (always-valid) IR
    // the last sweep produced. No SSA is needed post-RA.
    const uint32_t postRaMaxIterations = std::max<uint32_t>(loopIterationLimit(context, MicroOptimizationLimits::configured(context.optimizer().iterations.postRaSweeps, context.builder->backendBuildCfg().optimizes() ? K_OPT_ITERATION_ON : K_OPT_ITERATION_OFF)), 1);
    SWC_RESULT(runBoundedLoopPasses(context, postRaOptimPasses_, postRaMaxIterations, verifyCache));

    SWC_RESULT(runLinearPasses(context, finalPasses_, verifyCache));

    return Result::Continue;
}

SWC_END_NAMESPACE();
