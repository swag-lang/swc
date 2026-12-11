#pragma once
#include "Backend/Runtime.h"
#include "Compiler/ModuleApi/ModuleApi.Types.h"
#include "Compiler/Sema/Helpers/SemaEscapeTypes.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/SourceFile.h"
#include "Main/CompilerTagRegistry.h"
#include "Main/ExitCodes.h"
#include "Support/Core/DataSegment.h"
#include "Support/Core/LookupTable.Forward.h"
#include "Support/Core/PointerSet.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/Result.h"
#include "Support/Core/Utf8.h"
#include "Support/Memory/Arena.h"
#include "Support/Report/WarningPolicy.h"
#include "Support/Thread/Job.h"
#include "Support/Thread/RaceCondition.h"

SWC_BEGIN_NAMESPACE();

struct AstCompilerFunc;
enum class TokenId : uint16_t;
class Job;
class Diagnostic;
class SourceView;
class Sema;
class TaskContext;
class TypeManager;
class TypeGen;
class ConstantManager;
class IdentifierManager;
struct AttributeList;
class Symbol;
class SymbolModule;
class SymbolNamespace;
class SymbolFunction;
class SymbolVariable;
class JITMemoryManager;
class ExternalModuleManager;
class Global;
class SourceFile;
class JITExecManager;
class CompilerMessageTypeInfoJob;
class NativeBackendBuilder;
class MicroGuardReport;
class MicroOptimizerStats;
class OptimizerRemarks;
struct ModuleSetupInputApplier;
struct CommandLine;
struct WorkspaceModuleLink;
struct DependencyPlanBuilder;

namespace Runtime
{
    struct Context;
}

class CompilerInstance
{
    struct PerThreadData;
    struct alignas(64) OwnedJobStorage;

public:
    // A function whose early-read parameters depend on callees not yet proven when its body
    // completed: 'mask' holds once every callee is proven to write nothing visible.
    struct PendingEarlyReadParams
    {
        SymbolFunction*                    function = nullptr;
        uint64_t                           mask     = 0;
        std::vector<const SymbolFunction*> callees;
    };

    struct ModuleSetupImport
    {
        Utf8                         moduleName;
        Utf8                         location;
        Utf8                         version;
        fs::path                     baseDir;
        Runtime::BuildCfgBackendKind linkBackendKind = Runtime::BuildCfgBackendKind::None;
    };

    struct NativeRuntimeImport
    {
        Utf8              moduleName;
        Utf8              linkModuleName;
        std::vector<Utf8> transitiveImports;
        bool              hasSharedRuntimeHook = false;
    };

    struct CompilerMessageEvent
    {
        Runtime::CompilerMsgKind kind   = Runtime::CompilerMsgKind::PassAfterSemantic;
        Symbol*                  symbol = nullptr;
    };

    struct CompilerMessageListener
    {
        SymbolFunction*                   function        = nullptr;
        AstNodeRef                        nodeRef         = AstNodeRef::invalid();
        uint64_t                          mask            = 0;
        size_t                            nextReplayIndex = 0;
        size_t                            nextEventIndex  = 0;
        std::vector<CompilerMessageEvent> replayEvents;
        std::unordered_set<const Symbol*> replayedSymbols;
    };

    struct GeneratedSourceAppendResult
    {
        fs::path path;
        Utf8     snapshot;
        uint32_t codeStartOffset = 0;
        uint32_t lineOffset      = 0;
    };

    struct ResolvedSourceLocation
    {
        SourceCodeRange   codeRange;
        const SourceFile* sourceFile = nullptr;
    };

    struct WorkspaceBuildLogState
    {
        size_t discoveredModules = 0;
        size_t activeModules     = 0;
        size_t filteredModules   = 0;
        size_t ignoredModules    = 0;
        size_t builtModules      = 0;
        size_t compiledModules   = 0;
    };

    struct WorkspaceModuleLogState
    {
        Utf8     name;
        uint32_t ordinal = 0; // 1-based position in the workspace build order, ready to print
        uint32_t total   = 0;
    };

    CompilerInstance(const Global& global, const CommandLine& cmdLine);
    ~CompilerInstance();

    ExitCode run();

    const Global&      global() const { return *(global_); }
    const CommandLine& cmdLine() const { return *(cmdLine_); }
    JobClientId        jobClientId() const { return jobClientId_; }

    MicroOptimizerStats* optimizerStats() const { return optimizerStats_.get(); }
    OptimizerRemarks*    optimizerRemarks() const { return optimizerRemarks_.get(); }
    MicroGuardReport*    guardReport() const { return guardReport_.get(); }

    template<typename T, typename... ARGS>
    T* makeJob(ARGS&&... args) const
    {
        auto job = std::make_unique<T>(std::forward<ARGS>(args)...);
        T*   ptr = job.get();
        ownJob(std::move(job));
        return ptr;
    }
    TypeManager&             typeMgr() { return *(typeMgr_.get()); }
    const TypeManager&       typeMgr() const { return *(typeMgr_.get()); }
    TypeGen&                 typeGen() { return *(typeGen_.get()); }
    const TypeGen&           typeGen() const { return *(typeGen_.get()); }
    ConstantManager&         cstMgr() { return *(cstMgr_.get()); }
    const ConstantManager&   cstMgr() const { return *(cstMgr_.get()); }
    IdentifierManager&       idMgr() { return *(idMgr_.get()); }
    const IdentifierManager& idMgr() const { return *(idMgr_.get()); }
    DataSegment&             constantSegment() { return constantSegment_; }
    const DataSegment&       constantSegment() const { return constantSegment_; }
    DataSegment&             globalZeroSegment() { return globalZeroSegment_; }
    const DataSegment&       globalZeroSegment() const { return globalZeroSegment_; }
    DataSegment&             globalInitSegment() { return globalInitSegment_; }
    const DataSegment&       globalInitSegment() const { return globalInitSegment_; }
    DataSegment&             compilerSegment() { return compilerSegment_; }
    const DataSegment&       compilerSegment() const { return compilerSegment_; }
    std::byte*               dataSegmentAddress(DataSegmentKind kind, uint32_t offset);
    const std::byte*         dataSegmentAddress(DataSegmentKind kind, uint32_t offset) const;
    Runtime::BuildCfg&       buildCfg() { return buildCfg_; }
    const Runtime::BuildCfg& buildCfg() const { return buildCfg_; }
    static Utf8              buildCfgString(const Runtime::String& value)
    {
        if (!value.ptr || !value.length)
            return {};

        return Utf8{value};
    }
    // The build configuration's names, falling back to what the command line implies.
    Utf8                            artifactName() const;
    Utf8                            moduleNamespaceName() const;
    const WarningPolicy&            warningPolicy() const { return warningPolicy_; }
    const Utf8&                     lastArtifactLabel() const { return lastArtifactLabel_; }
    void                            setLastArtifactLabel(Utf8 label) { lastArtifactLabel_ = std::move(label); }
    void                            clearLastArtifactLabel() { lastArtifactLabel_.clear(); }
    bool                            nativeArtifactBuilt() const { return nativeArtifactBuilt_; }
    void                            setNativeArtifactBuilt(bool value) { nativeArtifactBuilt_ = value; }
    const WorkspaceBuildLogState&   workspaceBuildLogState() const { return workspaceBuildLogState_; }
    const WorkspaceModuleLogState*  workspaceModuleLogState() const { return workspaceModuleLogState_ ? &workspaceModuleLogState_.value() : nullptr; }
    bool                            suppressBuildConfigurationLog() const { return suppressBuildConfigurationLog_; }
    uint64_t                        commandWallTimeNs() const { return commandWallTimeNs_; }
    Runtime::ICompiler&             runtimeCompiler() { return runtimeCompiler_; }
    const Runtime::ICompiler&       runtimeCompiler() const { return runtimeCompiler_; }
    const Runtime::IAllocator&      runtimeAllocator() const { return runtimeAllocator_; }
    bool                            runtimeAllocatorSafety() const { return runtimeAllocatorSafety_; }
    Runtime::CompilerMessage&       runtimeCompilerMessage() { return runtimeCompilerMessage_; }
    const Runtime::CompilerMessage& runtimeCompilerMessage() const { return runtimeCompilerMessage_; }
    JITMemoryManager&               jitMemMgr();
    const JITMemoryManager&         jitMemMgr() const;
    JITExecManager&                 jitExecMgr();
    const JITExecManager&           jitExecMgr() const;
    ExternalModuleManager&          externalModuleMgr() { return *(externalModuleMgr_.get()); }
    const ExternalModuleManager&    externalModuleMgr() const { return *(externalModuleMgr_.get()); }
    void                            initPerThreadRuntimeContextForJit();
    static uint64_t*                runtimeContextTlsIdStorage();
    static Runtime::Context*        runtimeContextFromTls();
    static void                     setRuntimeContextForCurrentThread(Runtime::Context* context);
    uint32_t                        nativeRuntimeContextTlsIdOffset();
    uint32_t                        nativeRuntimeContextThreadOffsetOffset();
    uint32_t                        nativeProcessInfoOffset();
    uint32_t                        valueBorrowExtentCacheOffset();
    void                            ensureProcessInfoRunArgs();
    const Runtime::ProcessInfo&     processInfo();
    void                            markImportedNativeExecution() { importedNativeExecuted_.store(true, std::memory_order_release); }
    // Set when the native backend starts, after the module's semantic analysis: whole-module
    // facts such as a global's address escaping are final from then on.
    void markNativeBackendStarted() { nativeBackendStarted_.store(true, std::memory_order_release); }
    bool nativeBackendStarted() const { return nativeBackendStarted_.load(std::memory_order_acquire); }
    bool importedNativeExecuted() const { return importedNativeExecuted_.load(std::memory_order_acquire); }
    bool hasImportedStaticLinkInputs() const { return !moduleStaticLinkReadTimes_.empty(); }

    SymbolModule*       symModule() { return symModule_; }
    const SymbolModule* symModule() const { return symModule_; }
    void                setSymModule(SymbolModule* symModule) { symModule_ = symModule; }
    SymbolNamespace*    moduleNamespace() { return moduleNamespace_; }
    void                setModuleNamespace(SymbolNamespace* moduleNamespace) { moduleNamespace_ = moduleNamespace; }

    // Root scope hosting symbols imported from other modules. Imported-API files are scoped here
    // (instead of under this module's namespace) so an imported module keeps its own namespace
    // hierarchy (e.g. `Lib.Color`) exactly as if compiled directly, rather than being nested
    // under the importing module (`Importer.Lib.Color`). Empty-named, so it adds no prefix.
    SymbolNamespace*       importRootNamespace() { return importRootNamespace_; }
    const SymbolNamespace* importRootNamespace() const { return importRootNamespace_; }
    void                   setImportRootNamespace(SymbolNamespace* ns) { importRootNamespace_ = ns; }

    // When set, the native backend stops short of running the linker and hands the prepared
    // builder back via the deferred-builder slot, so the workspace pipeline can run the link off the
    // main thread. See runWorkspace.
    void                                  setDeferNativeLink(bool defer) { deferNativeLink_ = defer; }
    bool                                  deferNativeLink() const { return deferNativeLink_; }
    Result                                completeWorkspaceDependency();
    void                                  setDeferredBuilder(std::unique_ptr<NativeBackendBuilder> builder);
    std::unique_ptr<NativeBackendBuilder> takeDeferredBuilder();
    void                                  setActiveNativeBuilder(NativeBackendBuilder* builder) { activeNativeBuilder_ = builder; }
    NativeBackendBuilder*                 activeNativeBuilder() const { return activeNativeBuilder_; }

    // The API pass publishes these private lifecycle methods before native code generation.
    void addExportedSupportingLifecycle(const SymbolFunction& function) { exportedSupportingLifecycle_.insert(&function); }
    bool isExportedSupportingLifecycle(const SymbolFunction& function) const { return exportedSupportingLifecycle_.contains(&function); }

    void registerNativeCodeFunction(SymbolFunction* symbol);
    // Registers a '#test'/'#init'/'#premain'/'#drop'/'#main' body in the native artifact, in the
    // bucket its own token names.
    void                                registerNativeCompilerFunction(TokenId funcTokenId, SymbolFunction* symbol);
    void                                registerNativeGlobalVariable(SymbolVariable* symbol);
    void                                registerNativeGlobalFunctionInitTarget(SymbolFunction* symbol);
    void                                registerPreparedJitFunction(SymbolFunction* symbol);
    void                                registerDeferredJitConstantFunction(SymbolFunction& symbol, DataSegmentRef storage);
    void                                publishJitFunctionEntry(SymbolFunction& symbol, void* address);
    void                                invalidateGlobalFunctionBindings();
    Result                              ensurePatchedGlobalFunctionBindings(TaskContext& ctx);
    void                                resetPreparedJitFunctions();
    // A JIT frame was abandoned: work it started may still run this instance's code and read
    // its storage, and nothing can join it. Keep both alive until the process exits.
    void                                retainJitStateUntilExit() noexcept { retainJitStateUntilExit_ = true; }
    bool                                retainsJitStateUntilExit() const noexcept { return retainJitStateUntilExit_; }
    uint64_t                            nativeGlobalFunctionInitTargetsVersion() const noexcept { return nativeGlobalFunctionInitTargetsVersion_.load(std::memory_order_acquire); }
    std::vector<SymbolFunction*>        nativeGlobalFunctionInitTargetsSnapshot() const;
    std::vector<SymbolVariable*>        nativeGlobalFunctionVariablesSnapshot() const;
    std::vector<SymbolFunction*>        jitPreparedFunctionsSnapshot() const;
    const std::vector<SymbolFunction*>& nativeCodeSegment() const { return nativeCodeSegment_; }
    const std::vector<SymbolFunction*>& nativeTestFunctions() const { return nativeTestFunctions_; }
    const std::vector<SymbolFunction*>& nativeInitFunctions() const { return nativeInitFunctions_; }
    const std::vector<SymbolFunction*>& nativePreMainFunctions() const { return nativePreMainFunctions_; }
    const std::vector<SymbolFunction*>& nativeDropFunctions() const { return nativeDropFunctions_; }
    const std::vector<SymbolFunction*>& nativeMainFunctions() const { return nativeMainFunctions_; }
    const std::vector<SymbolVariable*>& nativeGlobalVariables() const { return nativeGlobalVariables_; }
    std::string_view                    testTag(const SymbolFunction& symbol) const;
    bool                                matchesTestFilter(const SymbolFunction& symbol) const;

    Result setupSema(TaskContext& ctx);
    bool   tryEnqueueCodeGenJob(Sema& sema, SymbolFunction& symbolFunc, AstNodeRef root) const;
    // Every symbol transition calls this from every worker. Storing only on a real transition keeps
    // the line shared between readers instead of bouncing it through each writer's cache.
    void notifyAlive()
    {
        if (!changed_.load(std::memory_order_relaxed))
            changed_.store(true, std::memory_order_release);
    }
    bool changed() const { return changed_.load(std::memory_order_acquire); }
    bool consumeChanged() { return changed_.exchange(false, std::memory_order_acq_rel); }

    uint32_t pendingImplRegistrations(IdentifierRef idRef) const;
    void     incPendingImplRegistrations(IdentifierRef idRef);
    void     decPendingImplRegistrations(IdentifierRef idRef);

    std::atomic<uint32_t>&       atomicId() { return atomicId_; }
    const std::atomic<uint32_t>& atomicId() const { return atomicId_; }
    bool                         setMainFunc(AstCompilerFunc* node);
    AstCompilerFunc*             mainFunc() const { return mainFunc_.load(std::memory_order_acquire); }

    bool                                 registerForeignLib(std::string_view name);
    const std::vector<Utf8>&             foreignLibs() const { return foreignLibs_; }
    const CompilerTag*                   findCompilerTag(std::string_view name) const;
    const std::vector<CompilerTag>&      compilerTags() const { return compilerTags_.all(); }
    void                                 registerRuntimeFunctionSymbol(IdentifierRef idRef, SymbolFunction* symbol);
    SymbolFunction*                      runtimeFunctionSymbol(IdentifierRef idRef) const;
    SymbolFunction*                      runtimeFunctionSymbol(IdentifierManager::RuntimeFunctionKind kind) const;
    bool                                 registerReportedDiagnostic(bool& outExpected, const TaskContext& ctx, const Diagnostic& diagnostic, std::string_view message);
    bool                                 hasErrorDiagnostic() const { return hasErrorDiagnostic_.load(std::memory_order_acquire); }
    void                                 recordErrorDiagnostic() { hasErrorDiagnostic_.store(true, std::memory_order_release); }
    void                                 addPendingWriteSummary(SymbolFunction* function);
    std::vector<SymbolFunction*>         takePendingWriteSummaries();
    void                                 addPendingEarlyReadParams(PendingEarlyReadParams&& pending);
    std::vector<PendingEarlyReadParams>  takePendingEarlyReadParams();
    void                                 addDeferredEscapeCheck(SemaEscapeDeferredCheck&& check);
    std::vector<SemaEscapeDeferredCheck> takeDeferredEscapeChecks();
    // The callees whose final borrow summaries the recorded escape checks and summary edges read.
    void                                           appendEscapeSummaryCallees(std::vector<const SymbolFunction*>& outCallees) const;
    void                                           addEscapeSummaryEdge(const SemaEscapeSummaryEdge& edge);
    std::vector<SemaEscapeSummaryEdge>             copyEscapeSummaryEdges() const;
    void                                           addEscapeFieldSummaryForwarding(const SemaEscapeFieldSummaryForwarding& forwarding);
    std::vector<SemaEscapeFieldSummaryForwarding>  takeEscapeFieldSummaryForwardings();
    void                                           addEscapeGlobalSummaryForwarding(const SemaEscapeGlobalSummaryForwarding& forwarding);
    std::vector<SemaEscapeGlobalSummaryForwarding> takeEscapeGlobalSummaryForwardings();

    // Runs `visit` over the edges the frees propagation reads, in place and under a shared lock:
    // the pass only grows release masks, so it never needs a private copy of a list that a module
    // grows into the tens of thousands.
    template<typename Visit>
    void visitFreesPropagationEdges(bool needsReturnSummaries, Visit&& visit) const
    {
        const std::shared_lock lock(deferredEscapeChecksMutex_);
        for (const uint32_t index : freeForwardingEdgeIndices_)
            visit(escapeSummaryEdges_[index]);
        if (!needsReturnSummaries)
            return;
        for (const uint32_t index : returnEdgeIndices_)
            visit(escapeSummaryEdges_[index]);
    }

    size_t freeForwardingEdgeCount() const;

    // Runs `fn(edgesOf)` under one shared lock, where `edgesOf(caller, visit)` hands `visit` the
    // return edges recorded for that caller. The return fixpoint only judges the functions it was
    // given, and a module records tens of thousands of edges belonging to every other caller.
    template<typename Fn>
    void withReturnEdgesByCaller(Fn&& fn) const
    {
        const std::shared_lock lock(deferredEscapeChecksMutex_);
        fn([this](const SymbolFunction* caller, auto&& visit) {
            const auto found = returnEdgesByCaller_.find(caller);
            if (found == returnEdgesByCaller_.end())
                return;
            for (const uint32_t index : found->second)
                visit(escapeSummaryEdges_[index]);
        });
    }

    // Recorded edges only append until takeEscapeSummaryEdges resets the graph.
    // Preserve only unresolved forwardings when unrelated edges arrive, and copy
    // only newly recorded ones before closing the module-wide fixpoint.
    template<typename Fn>
    void withFreesForwardings(Fn&& fn)
    {
        const std::scoped_lock fixpointLock(freesForwardingsMutex_);
        {
            const std::shared_lock lock(deferredEscapeChecksMutex_);
            SWC_ASSERT(freesForwardingsEdgeCursor_ <= freeForwardingEdgeIndices_.size());
            if (freesForwardings_.empty())
                freesForwardings_.reserve(freeForwardingEdgeIndices_.size());
            for (size_t i = freesForwardingsEdgeCursor_; i < freeForwardingEdgeIndices_.size(); ++i)
            {
                const SemaEscapeSummaryEdge& edge = escapeSummaryEdges_[freeForwardingEdgeIndices_[i]];
                freesForwardings_.push_back({edge.caller, edge.callee, edge.callerParamIndex, edge.calleeParamIndex, edge.callerIndirect, edge.calleeIndirect});
            }
            freesForwardingsEdgeCursor_ = freeForwardingEdgeIndices_.size();
        }

        const size_t pendingCount = fn(std::span{freesForwardings_});
        SWC_ASSERT(pendingCount <= freesForwardings_.size());
        freesForwardings_.resize(pendingCount);
    }
    uint64_t                           escapeSummaryEdgesVersion() const noexcept { return escapeSummaryEdgesVersion_.load(std::memory_order_acquire); }
    bool                               freesPropagationNeedsReturnSummaries() const noexcept { return guardedFreeForwardingEdgeCount_.load(std::memory_order_acquire) != 0; }
    uint64_t                           semaCompletedSymbolCount() const noexcept { return semaCompletedSymbolCount_.load(std::memory_order_acquire); }
    void                               noteSymbolSemaCompleted() noexcept { semaCompletedSymbolCount_.fetch_add(1, std::memory_order_release); }
    bool                               freesPropagationAlreadyDone(uint64_t signature) const;
    void                               noteFreesPropagationDone(uint64_t signature);
    std::vector<SemaEscapeSummaryEdge> takeEscapeSummaryEdges();
    void                               registerCompilerMessageFunction(SymbolFunction* symbol, AstNodeRef nodeRef, uint64_t mask);
    void                               onSymbolSemaCompleted(TaskContext& ctx, Symbol& symbol);
    Result                             ensureCompilerMessagePass(Runtime::CompilerMsgKind kind);
    Result                             executePendingCompilerMessages(TaskContext& ctx);
    bool                               hasCompilerMessageInterest(Runtime::CompilerMsgKind kind) const;
    Result                             appendGeneratedSource(GeneratedSourceAppendResult& outResult, Utf8& outBecause, std::string_view sectionText, uint32_t codeOffsetInSection);
    // Full in-memory content of the per-thread generated-source dump at the given path (the bytes that are
    // flushed to the .gen.<thread>.swgsrc file). Used to checksum generated sources without racing the on-disk flush.
    bool tryGetGeneratedSourceContent(const fs::path& path, std::string_view& outContent) const;

    // SHA-256 of a source file's content for the PDB/CodeView checksum: the bytes Visual Studio re-hashes
    // from disk. For a generated source (CustomSrc) that is the whole per-thread .gen.<thread>.swgsrc dump,
    // taken from memory at link time to avoid racing the on-disk flush, not a single section view. It is
    // computed once per path: an archive writes one object per function, and each names its files.
    std::array<uint8_t, 32> sourceFileChecksum(const SourceFile& file) const;
    void                    registerInMemoryFile(fs::path path, std::string_view content);
    static Sema*            tryGetJobSema(Job* job);
    static const Sema*      tryGetJobSema(const Job* job);

    SourceFile&              addFile(fs::path path, FileFlags flags);
    SourceFile&              addLoadedFile(fs::path path, FileFlags flags, std::string_view content);
    SourceFile&              file(FileRef ref) const;
    std::vector<SourceFile*> filesSnapshot() const;

    SourceView&                             addSourceView();
    SourceView&                             addSourceView(FileRef fileRef);
    SourceView&                             addBufferedSourceView(FileRef fileRef, std::string_view content);
    bool                                    hasSourceView(SourceViewRef ref) const;
    SourceView&                             srcView(SourceViewRef ref);
    const SourceView&                       srcView(SourceViewRef ref) const;
    const SourceFile*                       ownerSourceFile(SourceViewRef ref) const;
    const SourceFile*                       ownerSourceFile(const SourceView& srcView) const;
    const SourceFile*                       sourceViewFile(SourceViewRef ref) const;
    const SourceFile*                       sourceViewFile(const Symbol& symbol) const;
    const SourceFile*                       declaringSourceFile(const Symbol& symbol) const;
    bool                                    isImportedApiSource(const Symbol& symbol) const;
    const SourceFile*                       owningSourceFile(const SourceView& srcView) const;
    const SourceFile*                       owningSourceFile(const SourceView* srcView) const;
    bool                                    tryTokenCodeRange(const TaskContext& ctx, SourceCodeRange& outCodeRange, const SourceCodeRef& codeRef) const;
    bool                                    tryResolveSourceLocation(const TaskContext& ctx, ResolvedSourceLocation& outResolvedLocation, const SourceCodeRef& codeRef) const;
    bool                                    tryResolveSourceLocation(const TaskContext& ctx, ResolvedSourceLocation& outResolvedLocation, const Runtime::SourceCodeLocation& location) const;
    const SourceView*                       findSourceViewByFileName(std::string_view fileName) const;
    size_t                                  numPerThreadData() const noexcept;
    const ModuleApiPerThreadData&           moduleApiPerThreadData(size_t index) const;
    ModuleApiFileEntries&                   prepareModuleApiPublicEntries() { return moduleApiPublicEntries_.emplace(); }
    const ModuleApiFileEntries*             moduleApiPublicEntries() const { return moduleApiPublicEntries_ ? &*moduleApiPublicEntries_ : nullptr; }
    const std::vector<fs::path>&            importedDependencyLinkDirs() const { return importedDependencyLinkDirs_; }
    const std::vector<fs::path>&            importedDependencySharedDirs() const { return importedDependencySharedDirs_; }
    std::vector<ModuleSetupImport>          moduleSetupImports() const;
    std::set<fs::path>                      moduleSetupLoadedFiles() const;
    const std::vector<NativeRuntimeImport>& nativeRuntimeImports() const { return nativeRuntimeImports_; }
    std::string_view                        runtimeImportLinkName(std::string_view moduleName) const;

    // Appends a position text that every build of the same sources spells the same way.
    void appendStableSourceIdentity(Utf8& out, const SourceCodeRef& codeRef) const;

    Result                   collectFiles(TaskContext& ctx);
    Result                   runModuleSetup(TaskContext& ctx);
    Result                   validateAllocatorConfig(TaskContext& ctx) const;
    Result                   prepareModuleBuildConfig(TaskContext& ctx);
    static Result            exportModuleApi(TaskContext& ctx);
    std::vector<SourceFile*> files() const;
    bool                     isModuleSetupMode() const { return moduleSetupMode_; }
    Result                   registerModuleSetupImport(std::string_view moduleName, std::string_view location, std::string_view version, Runtime::BuildCfgBackendKind linkBackendKind = Runtime::BuildCfgBackendKind::None);
    Result                   registerModuleSetupLoad(const fs::path& filePath);
    void                     registerCompilerInputFile(const fs::path& filePath);
    std::set<fs::path>       compilerInputFiles() const;

    template<typename T, typename... ARGS>
    T* allocate(ARGS&&... args)
    {
        return threadArena().make<T>(std::forward<ARGS>(args)...);
    }

    template<typename T>
    T* allocateArray(size_t count)
    {
        return threadArena().makeArray<T>(count);
    }

    // Returns an immutable arena snapshot equal to 'attrs'. Symbols declared under the
    // same scope attributes publish equal lists, so each worker keeps one copy of each.
    const AttributeList* internAttributes(const AttributeList& attrs);

    static bool dbgDevStop;

    // Set when the run was launched with the 'swag.test' run-arg (headless test
    // execution). In that mode a panic must never pop an interactive dialog box,
    // which would stall the automated test flow; it logs and exits instead.
    static bool headlessTestRun;

private:
    Arena&                  threadArena();
    void                    retainJitStateForProcess() noexcept;
    ModuleApiPerThreadData& threadModuleApiData();
    void                    ownJob(std::unique_ptr<Job> job) const;

    friend class CompilerMessageTypeInfoJob;
    friend class TaskContext;
    friend struct DependencyPlanBuilder;
    friend struct ModuleSetupInputApplier;

    struct ModuleSetupSnapshot
    {
        Runtime::BuildCfg                  buildCfg{};
        fs::file_time_type                 inputsReadTime{};
        bool                               cacheable = true;
        std::vector<ModuleSetupImport>     imports;
        std::set<fs::path>                 loadedFiles;
        std::set<fs::path>                 compilerInputFiles;
        std::vector<std::unique_ptr<Utf8>> ownedStrings;

        ModuleSetupSnapshot()                                          = default;
        ModuleSetupSnapshot(const ModuleSetupSnapshot&)                = delete;
        ModuleSetupSnapshot& operator=(const ModuleSetupSnapshot&)     = delete;
        ModuleSetupSnapshot(ModuleSetupSnapshot&&) noexcept            = default;
        ModuleSetupSnapshot& operator=(ModuleSetupSnapshot&&) noexcept = default;
    };

    struct ResolvedDependencyPaths
    {
        fs::path                     apiDir;
        Runtime::BuildCfgBackendKind apiBackendKind = Runtime::BuildCfgBackendKind::None;
        fs::path                     linkDir;
        fs::path                     sharedDir;

        // Where this module publishes the archive of its own code, when it publishes one. The
        // executable-wide choice below is what turns it into linkDir; a module that contributes no
        // code of its own ('export') leaves both empty and takes part in either choice.
        fs::path staticDir;
        fs::path sourceRoot;
    };

    struct ResolvedDependencyNode
    {
        Utf8                                   moduleName;
        Utf8                                   location;
        Utf8                                   version;
        Runtime::BuildCfgBackendKind           linkBackendKind = Runtime::BuildCfgBackendKind::None;
        ResolvedDependencyPaths                paths;
        ResolvedDependencyPaths                sourcePaths;
        fs::file_time_type                     nativeReadTime{};
        fs::file_time_type                     apiReadTime{};
        fs::path                               apiSourceDir;
        std::vector<ModuleApi::SourceSnapshot> apiFiles;
        std::vector<size_t>                    dependencies;
    };

    struct ResolvedDependencyBinding
    {
        ModuleSetupImport   request;
        size_t              nodeIndex = 0;
        std::vector<size_t> closure;
        std::vector<Utf8>   transitiveImports;
    };

    struct DependencyPlan
    {
        std::vector<ResolvedDependencyNode>    nodes;
        std::vector<ResolvedDependencyBinding> bindings;
    };

    struct WorkspaceModuleBuild
    {
        Utf8                name;
        fs::path            moduleDir;
        fs::path            moduleFile;
        fs::path            sourceDir;
        ModuleSetupSnapshot setup;
        std::vector<Utf8>   workspaceDependencies;
        bool                ignoreInWorkspace = false;
        bool                filteredOut       = false;
        bool                commandTarget     = false;

        WorkspaceModuleBuild()                                           = default;
        WorkspaceModuleBuild(const WorkspaceModuleBuild&)                = delete;
        WorkspaceModuleBuild& operator=(const WorkspaceModuleBuild&)     = delete;
        WorkspaceModuleBuild(WorkspaceModuleBuild&&) noexcept            = default;
        WorkspaceModuleBuild& operator=(WorkspaceModuleBuild&&) noexcept = default;
    };

    struct WorkspaceModuleRun
    {
        const WorkspaceModuleBuild*           moduleBuild    = nullptr;
        const DependencyPlan*                 dependencyPlan = nullptr;
        WorkspaceModuleLogState               logState;
        bool                                  writeModuleApi        = false;
        bool                                  buildNativeDependency = false;
        std::unique_ptr<WorkspaceModuleLink>* pendingDependency     = nullptr;
    };

    struct CompilerMessageTypeInfoPrepRequest
    {
        SourceFile* listenerFile = nullptr;
        AstNodeRef  ownerNodeRef = AstNodeRef::invalid();
        TypeRef     typeRef      = TypeRef::invalid();
    };

    SourceFile&       addResolvedFile(fs::path path, FileFlags flags);
    SourceFile&       addResolvedLoadedFile(fs::path path, FileFlags flags, std::string_view content);
    void              appendResolvedFiles(std::vector<fs::path>& paths, FileFlags flags, std::string_view apiModuleName = {});
    void              collectFolderFiles(const fs::path& folder, FileFlags flags, bool canFilter);
    Result            collectImportedApiFolderFiles(TaskContext& ctx, const fs::path& folder, std::string_view moduleName);
    void              appendImportedApiSnapshot(std::span<const ModuleApi::SourceSnapshot> files, std::string_view moduleName, const fs::path& snapshotDir, const fs::path& publishedDir);
    static Utf8       apiModuleNameFromPath(const fs::path& file);
    Result            collectImportedApiFiles(TaskContext& ctx);
    Result            resolveModuleInputPaths(TaskContext& ctx);
    bool              hasResolvedFilePath(const fs::path& path) const;
    void              registerImportedDependencyLinkDir(const fs::path& path);
    void              registerImportedSharedModuleDir(const fs::path& path);
    void              adoptBuildCfg(const Runtime::BuildCfg& buildCfg);
    Result            adoptModuleBuildCfg(TaskContext& ctx, const Runtime::BuildCfg& buildCfg);
    Result            collectModuleSetupLoadedFiles(TaskContext& ctx, const std::set<fs::path>& alreadyRead, std::vector<SourceFile*>& outFiles);
    Result            captureModuleSetupSnapshot(const TaskContext& ctx, const CommandLine& setupCmdLine, ModuleSetupSnapshot& outSnapshot) const;
    Result            resolveModuleSetupSnapshot(const TaskContext& ctx, const CommandLine& setupCmdLine, const Utf8& moduleName, const fs::path& moduleFile, ModuleSetupSnapshot& outSnapshot) const;
    Result            prepareDependencyPlan(TaskContext& ctx, DependencyPlan& outPlan, std::span<const ModuleSetupImport> imports);
    Result            collectWorkspaceModuleDependencyDirs(TaskContext& ctx, std::vector<fs::path>& outDirs, const DependencyPlan& dependencyPlan, std::span<const ModuleSetupImport> imports);
    Result            applyModuleSetupInputs(TaskContext& ctx, const ModuleSetupSnapshot& setupSnapshot);
    static bool       isWorkspaceModuleActive(const WorkspaceModuleBuild& moduleBuild);
    ExitCode          runWorkspace(const DependencyPlan* preparedDependencies = nullptr);
    ExitCode          runWorkspacePublishPass(const DependencyPlan& dependencies) const;
    Result            runWorkspaceModule(const WorkspaceModuleRun& moduleRun, bool& outCompiled, std::unique_ptr<WorkspaceModuleLink>& outPending) const;
    Result            flushGeneratedSourceDumps(TaskContext& ctx);
    const SourceView* findFirstSourceViewByNormalizedPath(const Utf8& normalizedPath) const;
    const SourceView* findSourceViewByNormalizedPathAndRuntimeLine(const Utf8& normalizedPath, uint32_t runtimeLine) const;

    static const Runtime::CompilerMessage* runtimeCompilerGetMessage(const CompilerInstance* owner);
    static Runtime::BuildCfg*              runtimeCompilerGetBuildCfg(CompilerInstance* owner);
    static void                            runtimeCompilerCompileString(const CompilerInstance* owner, Runtime::String str);
    const SourceView*                      findSourceViewByLocation(const Runtime::SourceCodeLocation& location) const;

    const CommandLine*                          cmdLine_ = nullptr;
    const Global*                               global_  = nullptr;
    std::vector<std::unique_ptr<SourceFile>>    files_;
    std::vector<std::unique_ptr<SourceView>>    srcViews_;
    std::vector<std::unique_ptr<SourceContent>> srcViewBuffers_;
    std::unique_ptr<LookupTable<SourceFile>>    fileLookup_;
    std::unique_ptr<LookupTable<SourceView>>    srcViewLookup_;
    std::unique_ptr<TypeManager>                typeMgr_;
    std::unique_ptr<TypeGen>                    typeGen_;
    std::unique_ptr<ConstantManager>            cstMgr_;
    std::unique_ptr<IdentifierManager>          idMgr_;
    mutable std::unique_ptr<JITMemoryManager>   jitMemMgr_;
    mutable std::once_flag                      jitMemMgrOnce_;
    bool                                        retainJitStateUntilExit_ = false;
    std::unique_ptr<ExternalModuleManager>      externalModuleMgr_;
    SymbolModule*                               symModule_           = nullptr;
    SymbolNamespace*                            moduleNamespace_     = nullptr;
    SymbolNamespace*                            importRootNamespace_ = nullptr;
    JobClientId                                 jobClientId_         = 0;
    // Each scheduler thread appends to its own slot. Jobs remain compiler-owned
    // until teardown, after the caller has drained all work for this instance.
    mutable std::vector<OwnedJobStorage>      ownedJobs_;
    mutable std::mutex                        externalJobsMutex_;
    mutable std::vector<std::unique_ptr<Job>> externalJobs_;

    fs::path                               modulePathSrc_;
    fs::path                               modulePathFile_;
    fs::path                               exeFullName_;
    DataSegment                            constantSegment_;
    DataSegment                            globalZeroSegment_;
    DataSegment                            globalInitSegment_;
    DataSegment                            compilerSegment_;
    Runtime::BuildCfg                      buildCfg_{};
    WarningPolicy                          warningPolicy_;
    std::optional<ModuleApiFileEntries>    moduleApiPublicEntries_;
    bool                                   moduleSetupMode_ = false;
    std::vector<ModuleSetupImport>         moduleSetupImports_;
    std::vector<NativeRuntimeImport>       nativeRuntimeImports_;
    std::set<fs::path>                     moduleSetupLoadedFiles_;
    std::map<fs::path, fs::file_time_type> moduleApiReadTimes_;
    std::map<fs::path, fs::file_time_type> moduleNativeReadTimes_;
    std::map<fs::path, fs::file_time_type> moduleStaticLinkReadTimes_;
    std::vector<fs::path>                  moduleApiInputs_;
    mutable std::mutex                     moduleInputsMutex_;
    std::set<fs::path>                     compilerInputFiles_;
    SWC_RACE_CONDITION_INSTANCE(rcCompilerInputFiles_);
#if SWC_DEV_MODE
    bool                                   devArriveIncludeRendezvous();
    std::once_flag                         devIncludeRendezvousOnce_;
    std::unique_ptr<std::latch>            devIncludeRendezvous_;
    uint32_t                               devIncludeRendezvousParties_ = 0;
    std::atomic<uint32_t>                  devIncludeRendezvousArrivals_ = 0;
#endif
    std::vector<fs::path>                  importedDependencyLinkDirs_;
    std::unordered_set<fs::path>           importedDependencyLinkDirSet_;

    // Where each imported module's shared library lives. It is what the compiler loads to run that
    // module at compile time, and it stays known even when the executable links the module's code
    // in instead: publication reads it to take a DLL an earlier build left beside the executable
    // back out.
    std::vector<fs::path>              importedDependencySharedDirs_;
    std::unordered_set<fs::path>       importedDependencySharedDirSet_;
    std::vector<std::unique_ptr<Utf8>> ownedBuildCfgStrings_;
    const ModuleSetupSnapshot*         precomputedModuleSetup_    = nullptr;
    const DependencyPlan*              precomputedDependencyPlan_ = nullptr;
    std::unique_ptr<DependencyPlan>    ownedDependencyPlan_;
    // The coordinator's in-flight slot outlives this module's frontend. Only
    // the driving thread consumes it, after parser workers have drained.
    std::unique_ptr<WorkspaceModuleLink>*                            pendingWorkspaceLink_ = nullptr;
    bool                                                             deferNativeLink_      = false;
    std::unique_ptr<NativeBackendBuilder>                            deferredBuilder_;
    NativeBackendBuilder*                                            activeNativeBuilder_ = nullptr;
    Utf8                                                             lastArtifactLabel_;
    bool                                                             nativeArtifactBuilt_    = false;
    std::atomic_bool                                                 importedNativeExecuted_ = false;
    std::atomic_bool                                                 nativeBackendStarted_   = false;
    WorkspaceBuildLogState                                           workspaceBuildLogState_{};
    std::optional<WorkspaceModuleLogState>                           workspaceModuleLogState_;
    bool                                                             suppressBuildConfigurationLog_ = false;
    bool                                                             runtimeAllocatorSafety_        = false;
    uint64_t                                                         commandWallTimeNs_             = 0;
    std::once_flag                                                   runtimeCompilerOnce_;
    Runtime::ICompiler                                               runtimeCompiler_{};
    Runtime::IAllocator                                              runtimeAllocator_{};
    Runtime::CompilerMessage                                         runtimeCompilerMessage_{};
    mutable std::unique_ptr<JITExecManager>                          jitExecMgr_;
    mutable std::once_flag                                           jitExecMgrOnce_;
    void*                                                            runtimeCompilerITable_[4]{};
    mutable std::shared_mutex                                        sourceStorageMutex_;
    mutable std::shared_mutex                                        sourceChecksumsMutex_;
    mutable std::unordered_map<fs::path, std::array<uint8_t, 32>>    sourceChecksums_;
    mutable std::shared_mutex                                        nativeCodeSegmentMutex_;
    mutable std::shared_mutex                                        nativeSpecialFunctionsMutex_;
    mutable std::shared_mutex                                        nativeGlobalFunctionInitTargetsMutex_;
    mutable std::shared_mutex                                        nativeGlobalVariablesMutex_;
    mutable std::shared_mutex                                        jitPreparedFunctionsMutex_;
    std::mutex                                                       deferredJitConstantFunctionsMutex_;
    std::unordered_map<SymbolFunction*, std::vector<DataSegmentRef>> deferredJitConstantFunctions_;
    mutable std::mutex                                               foreignLibsMutex_;
    alignas(64) std::atomic<bool> changed_{true};
    std::mutex            globalFunctionBindingsMutex_;
    std::atomic<uint64_t> globalFunctionBindingsVersion_{1};
    std::atomic<uint64_t> patchedGlobalFunctionBindingsVersion_{0};
    std::atomic<uint64_t> nativeGlobalFunctionInitTargetsVersion_{1};

    std::vector<PerThreadData>                                                                                   perThreadData_;
    std::unique_ptr<MicroOptimizerStats>                                                                         optimizerStats_;
    std::unique_ptr<MicroGuardReport>                                                                            guardReport_;
    std::unique_ptr<OptimizerRemarks>                                                                            optimizerRemarks_;
    std::atomic<uint32_t>                                                                                        atomicId_ = 0;
    std::atomic<AstCompilerFunc*>                                                                                mainFunc_{nullptr};
    std::vector<Utf8>                                                                                            foreignLibs_;
    std::unordered_set<Utf8>                                                                                     foreignLibSet_;
    CompilerTagRegistry                                                                                          compilerTags_;
    std::array<std::atomic<SymbolFunction*>, static_cast<size_t>(IdentifierManager::RuntimeFunctionKind::Count)> runtimeFunctionSymbols_{};
    std::unordered_map<Utf8, Utf8>                                                                               inMemoryFiles_;
    mutable std::shared_mutex                                                                                    pendingImplRegistrationsMutex_;
    std::unordered_map<IdentifierRef, uint32_t>                                                                  pendingImplRegistrations_;
    // Number of names in 'pendingImplRegistrations_', written inside the same exclusive section,
    // so the usual "nothing pending" answer needs neither the lock nor a lookup.
    std::atomic<uint32_t>                          pendingImplRegistrationNames_{0};
    std::mutex                                     reportedDiagnosticsMutex_;
    std::atomic<bool>                              hasErrorDiagnostic_ = false;
    std::unordered_set<Utf8>                       reportedDiagnostics_;
    std::mutex                                     pendingWriteSummariesMutex_;
    std::vector<SymbolFunction*>                   pendingWriteSummaries_;
    std::vector<PendingEarlyReadParams>            pendingEarlyReadParams_;
    mutable std::shared_mutex                      deferredEscapeChecksMutex_;
    std::vector<SemaEscapeDeferredCheck>           deferredEscapeChecks_;
    std::vector<SemaEscapeSummaryEdge>             escapeSummaryEdges_;
    std::vector<SemaEscapeFieldSummaryForwarding>  fieldSummaryForwardings_;
    std::vector<SemaEscapeGlobalSummaryForwarding> globalSummaryForwardings_;
    // Positions in `escapeSummaryEdges_` of the only two kinds the frees propagation reads, kept
    // as the edges arrive: that pass runs once per compile-time call and must not rescan the
    // module's whole edge list to find the handful it cares about.
    std::vector<uint32_t>                                            freeForwardingEdgeIndices_;
    std::vector<uint32_t>                                            returnEdgeIndices_;
    std::unordered_map<const SymbolFunction*, std::vector<uint32_t>> returnEdgesByCaller_;
    std::atomic<uint32_t>                                            guardedFreeForwardingEdgeCount_{0};
    std::atomic<uint64_t>                                            escapeSummaryEdgesVersion_{0};
    alignas(64) std::atomic<uint64_t> semaCompletedSymbolCount_{0};
    // The last few input signatures the frees propagation was run for. Its result is a function of
    // the edges, the release masks and the call graph it was given, so the same signature twice is
    // the same fixpoint twice.
    std::vector<SemaEscapeFreesForwarding>                freesForwardings_;
    size_t                                                freesForwardingsEdgeCursor_ = 0;
    std::mutex                                            freesForwardingsMutex_;
    mutable std::mutex                                    freesPropagationMutex_;
    std::array<uint64_t, 8>                               freesPropagationSignatures_{};
    uint32_t                                              freesPropagationSignatureCursor_ = 0;
    mutable std::mutex                                    compilerMessageDispatchMutex_;
    std::deque<CompilerMessageListener>                   compilerMessageListeners_;
    std::vector<CompilerMessageEvent>                     compilerMessageLog_;
    mutable std::shared_mutex                             compilerMessageTypeInfoMutex_;
    std::unordered_map<TypeRef, const Runtime::TypeInfo*> compilerMessageTypeInfoCache_;
    std::unordered_set<TypeRef>                           compilerMessageTypeInfoPrepScheduled_;
    std::deque<CompilerMessageTypeInfoPrepRequest>        compilerMessageTypeInfoPrepQueue_;
    std::atomic<uint64_t>                                 compilerMessageActiveMask_         = 0;
    std::atomic<uint64_t>                                 compilerMessageExecutedPassMask_   = 0;
    std::atomic<bool>                                     compilerMessageTypeInfoPrepFailed_ = false;
    std::once_flag                                        nativeRuntimeContextTlsIdOffsetOnce_;
    std::once_flag                                        nativeRuntimeContextThreadOffsetOffsetOnce_;
    std::once_flag                                        nativeProcessInfoOffsetOnce_;
    std::once_flag                                        valueBorrowExtentCacheOffsetOnce_;
    uint32_t                                              nativeRuntimeContextTlsIdOffset_        = UINT32_MAX;
    uint32_t                                              nativeRuntimeContextThreadOffsetOffset_ = UINT32_MAX;
    uint32_t                                              nativeProcessInfoOffset_                = UINT32_MAX;
    uint32_t                                              valueBorrowExtentCacheOffset_           = UINT32_MAX;
    bool                                                  processInfoRunArgsReady_                = false;
    std::vector<SymbolFunction*>                          nativeCodeSegment_;
    PointerSet<SymbolFunction>                            nativeCodeSegmentSet_;
    PointerSet<const SymbolFunction>                      exportedSupportingLifecycle_;
    std::vector<SymbolFunction*>                          nativeTestFunctions_;
    PointerSet<SymbolFunction>                            nativeTestFunctionsSet_;
    std::vector<SymbolFunction*>                          nativeInitFunctions_;
    PointerSet<SymbolFunction>                            nativeInitFunctionsSet_;
    std::vector<SymbolFunction*>                          nativePreMainFunctions_;
    PointerSet<SymbolFunction>                            nativePreMainFunctionsSet_;
    std::vector<SymbolFunction*>                          nativeDropFunctions_;
    PointerSet<SymbolFunction>                            nativeDropFunctionsSet_;
    std::vector<SymbolFunction*>                          nativeMainFunctions_;
    PointerSet<SymbolFunction>                            nativeMainFunctionsSet_;
    std::vector<SymbolFunction*>                          nativeGlobalFunctionInitTargets_;
    PointerSet<SymbolFunction>                            nativeGlobalFunctionInitTargetsSet_;
    std::vector<SymbolVariable*>                          nativeGlobalVariables_;
    PointerSet<SymbolVariable>                            nativeGlobalVariablesSet_;
    std::vector<SymbolVariable*>                          nativeGlobalFunctionVariables_;
    std::vector<SymbolFunction*>                          jitPreparedFunctions_;
    PointerSet<SymbolFunction>                            jitPreparedFunctionsSet_;
    std::unordered_set<Utf8>                              resolvedFilePaths_;

    SWC_RACE_CONDITION_INSTANCE(rcFiles_);

    void   logBefore();
    void   processCommand();
    void   setupRuntimeCompiler();
    bool   tryGetCompilerMessageTypeInfo(TypeRef typeRef, const Runtime::TypeInfo*& outType);
    void   cacheCompilerMessageTypeInfo(TypeRef typeRef, const Runtime::TypeInfo* runtimeTypeInfo);
    bool   tryPopCompilerMessageTypeInfoPreparation(CompilerMessageTypeInfoPrepRequest& outRequest);
    void   markCompilerMessageTypeInfoPreparationFailed();
    void   enqueueCompilerMessageTypeInfoPreparation(TaskContext& ctx, const SymbolFunction* listenerFunction, AstNodeRef ownerNodeRef, const CompilerMessageEvent& event);
    Result ensureCompilerMessageTypeInfoPrepared(TaskContext& ctx, const SymbolFunction* listenerFunction, AstNodeRef ownerNodeRef, const CompilerMessageEvent& event);
    Result prepareCompilerMessageTypeInfo(Sema& sema, TypeRef typeRef, AstNodeRef ownerNodeRef);
    Result fillRuntimeCompilerMessage(Sema& sema, AstNodeRef ownerNodeRef, const CompilerMessageEvent& event);
};

SWC_END_NAMESPACE();
