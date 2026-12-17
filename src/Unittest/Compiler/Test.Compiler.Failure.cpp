#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/Native/NativeBackendBuilder.h"
#include "Backend/RuntimeName.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/SourceFile.h"
#include "Main/Command/CommandLine.h"
#include "Main/Command/CommandLineParser.h"
#include "Main/CompilerInstance.h"
#include "Main/FileSystem.h"
#include "Main/Global.h"
#include "Main/Stats.h"
#include "Support/Os/Os.h"
#include "Support/Thread/JobManager.h"
#include "Unittest/Compiler/CompilerTestFile.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestSource.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    class RecoveryTestDirectory
    {
    public:
        RecoveryTestDirectory()
        {
            path_ = (Os::getTemporaryPath() / "swc_unittest" / "error_recovery" / std::format("p{}", Os::currentProcessId())).lexically_normal();
            std::error_code ec;
            fs::remove_all(path_, ec);
        }

        ~RecoveryTestDirectory()
        {
            std::error_code ec;
            fs::remove_all(path_, ec);
        }

        const fs::path& path() const { return path_; }

    private:
        fs::path path_;
    };

    class RestoreCommandMetrics
    {
    public:
        RestoreCommandMetrics()
        {
            for (size_t index = 0; index < fields_.size(); ++index)
                saved_[index] = (Stats::get().*fields_[index]).load(std::memory_order_relaxed);
        }

        ~RestoreCommandMetrics()
        {
            for (size_t index = 0; index < fields_.size(); ++index)
                (Stats::get().*fields_[index]).store(saved_[index], std::memory_order_relaxed);
        }

    private:
        static constexpr std::array        fields_ = {&Stats::numErrors, &Stats::numWarnings, &Stats::numFiles, &Stats::numTests, &Stats::numTestsFailed, &Stats::numTokens, &Stats::numFormatRewrittenFiles};
        std::array<size_t, fields_.size()> saved_{};
    };

    Result runNativeFailure(const TaskContext& ctx, std::string& output, uint32_t& failedTests, const fs::path& sourcePath, const std::string_view configuration)
    {
        RestoreCommandMetrics restoreMetrics;
        CommandLine           command;
        command.command           = CommandKind::Test;
        command.targetOs          = hostTargetOs();
        command.name              = "compiler_native_failure";
        command.buildCfg          = Utf8(configuration);
        command.buildCfgExplicit  = true;
        command.silent            = true;
        command.testJit           = false;
        command.testNative        = false;
        command.numCores          = 1;
        command.runTimeoutSeconds = 15;
        command.outDir            = sourcePath.parent_path() / "output";
        command.workDir           = sourcePath.parent_path() / "work";
        command.outDirStorage     = Utf8(command.outDir);
        command.workDirStorage    = Utf8(command.workDir);
        command.files.insert(sourcePath);
        CommandLineParser::refreshBuildCfg(command);

        // Compilation and linking are prerequisites, not part of the termination deadline.
        // The normal native runner starts its deadline only when launching the artifact.
        CompilerInstance compiler(ctx.global(), command);
        if (compiler.run() != ExitCode::Success)
            return Result::Error;
        NativeBackendBuilder builder(compiler, false);
        SWC_RESULT(builder.run());
        builder.ctx().setMuteOutput(true);
        NativeBackendBuilder::ArtifactRunReport report;
        const Result                            runResult = builder.runExistingArtifact(&report);
        failedTests                                       = builder.nativeTestsFailed;
        output                                            = std::move(report.output);
        return runResult == Result::Error && report.completed && report.exitCode != 0 ? Result::Continue : Result::Error;
    }

    class DiagnosticFreeFailureJob final : public Job
    {
    public:
        DiagnosticFreeFailureJob(const TaskContext& ctx, const bool waitForDiagnostic) :
            Job(ctx, JobKind::Parser),
            waitForDiagnostic_(waitForDiagnostic)
        {
            this->ctx().setMuteOutput(true);
        }

        JobResult exec() override
        {
            if (cancelled_.load(std::memory_order_acquire))
                return JobResult::Done;

            const bool ready = waitForDiagnostic_ ? ctx().compiler().hasErrorDiagnostic() : ctx().compiler().mainFunc() != nullptr;
            if (!ready)
            {
                // The first run may precede CompilerInstance::run and its metrics reset.
                // Sleep until real sema publication, then let its normal progress wake us.
                // No worker is blocked and the test does not reconfigure the global pool.
                ctx().state().kind = TaskStateKind::SemaWaitIdentifier;
                return JobResult::Sleep;
            }

            ctx().state().setNone();
            failedWithCleanContext_ = !ctx().hasError() && !ctx().silentDiagnostic();
            returnedFailure_        = true;
            return toJobResult(ctx(), Result::Error);
        }

        void cancel() { cancelled_.store(true, std::memory_order_release); }
        bool returnedFailure() const { return returnedFailure_; }
        bool failedWithCleanContext() const { return failedWithCleanContext_; }

    private:
        bool              waitForDiagnostic_      = false;
        bool              returnedFailure_        = false;
        bool              failedWithCleanContext_ = false;
        std::atomic<bool> cancelled_              = false;
    };

    Result runFailureDriverTest(const TaskContext& ctx, const bool expectedDiagnostic)
    {
        RestoreCommandMetrics restoreMetrics;
        const fs::path        sourcePath = Unittest::makeTestSourcePath("Compiler", expectedDiagnostic ? "ExpectedJobFailure" : "SilentJobFailure");

        CommandLine command;
        command.command  = CommandKind::Sema;
        command.name     = expectedDiagnostic ? "compiler_expected_job_failure" : "compiler_silent_job_failure";
        command.silent   = true;
        command.numCores = Unittest::compilerWorkerCount(ctx);
        command.files.insert(sourcePath);
        CommandLineParser::refreshBuildCfg(command);
        // refreshBuildCfg derives this flag from the command kind. This fixture runs the
        // semantic driver while explicitly verifying its source diagnostic expectations.
        command.sourceDrivenTest = expectedDiagnostic;

        CompilerInstance       compiler(ctx.global(), command);
        const std::string_view source = expectedDiagnostic ? "#global private\n#main {}\nfunc rejected()\n{\n    late var value: *s32 // swc-expected-error {{sema_err_late_not_field}}\n}\n" : "#global private\n#main {}\n";
        Unittest::registerTestSource(compiler, sourcePath, source);

        TaskContext              compilerCtx(compiler);
        DiagnosticFreeFailureJob failure(compilerCtx, expectedDiagnostic);
        JobManager&              jobs = ctx.global().jobMgr();
        jobs.enqueue(failure, JobPriority::Normal, compiler.jobClientId());

        const ExitCode exitCode = compiler.run();
        const uint64_t errors   = Stats::getNumErrors();
        // Drain even a failed setup before the stack-owned job or its compiler is destroyed.
        failure.cancel();
        jobs.wakeAll(compiler.jobClientId());
        jobs.waitAll(compiler.jobClientId());

        if (!compiler.mainFunc() || !failure.returnedFailure() || !failure.failedWithCleanContext())
            return Result::Error;
        if (!compiler.hasErrorDiagnostic())
            return Result::Error;
        if (expectedDiagnostic)
            return exitCode == ExitCode::Success && errors == 0 ? Result::Continue : Result::Error;
        return exitCode == ExitCode::CompileError && errors == 1 ? Result::Continue : Result::Error;
    }
}

SWC_TEST_BEGIN(Compiler_SilentJobFailureAfterMainDeclarationFailsTheDriver)
{
    return runFailureDriverTest(ctx, false);
}
SWC_TEST_END()

SWC_TEST_BEGIN(Compiler_DependentFailureWhileSourceDiagnosticIsBeingBuilt)
{
    RestoreCommandMetrics restoreMetrics;
    const fs::path        sourcePath = Unittest::makeTestSourcePath("Compiler", "PendingSourceDiagnostic");
    CommandLine           command;
    command.command  = CommandKind::Sema;
    command.name     = "compiler_pending_source_diagnostic";
    command.silent   = true;
    command.numCores = Unittest::compilerWorkerCount(ctx);
    command.files.insert(sourcePath);
    CommandLineParser::refreshBuildCfg(command);

    CompilerInstance compiler(ctx.global(), command);
    Unittest::registerTestSource(compiler, sourcePath, "#global private\n#main {}\n");
    if (compiler.run() != ExitCode::Success || !compiler.mainFunc())
        return Result::Error;

    SourceFile* sourceFile = nullptr;
    for (SourceFile* file : compiler.files())
    {
        if (file->path() == sourcePath)
            sourceFile = file;
    }
    if (!sourceFile)
        return Result::Error;

    TaskContext compilerCtx(compiler);
    compilerCtx.setMuteOutput(true);
    Sema       sema(compilerCtx, sourceFile->nodePayloadContext(), false);
    const auto functionView = sema.viewStored(compiler.mainFunc()->nodeRef(sourceFile->ast()));
    if (!functionView.hasSymbol())
        return Result::Error;
    auto* function = functionView.sym()->safeCast<SymbolFunction>();
    if (!function)
        return Result::Error;
    sema.frame().setCurrentFunction(function);

    // A speculative failure must neither poison the function nor publish an error.
    compilerCtx.setSilentDiagnostic(true);
    SemaError::report(sema, DiagnosticId::sema_err_late_not_field, function->codeRef());
    if (function->isIgnored() || compiler.hasErrorDiagnostic())
        return Result::Error;
    compilerCtx.setSilentDiagnostic(false);

    const auto diagnostic = SemaError::report(sema, DiagnosticId::sema_err_late_not_field, function->codeRef());
    if (!function->isIgnored())
        return Result::Error;

    // Hold the diagnostic before rendering it while another worker observes the failed
    // function. That dependent error must not invent a second, internal diagnostic.
    TaskContext              dependentCtx(compiler);
    DiagnosticFreeFailureJob failure(dependentCtx, false);
    JobManager&              jobs = ctx.global().jobMgr();
    jobs.enqueue(failure, JobPriority::Normal, compiler.jobClientId());
    jobs.waitAll(compiler.jobClientId());
    if (!failure.returnedFailure() || !failure.failedWithCleanContext() || Stats::getNumErrors() != 0)
        return Result::Error;

    diagnostic.report(compilerCtx);
    return compiler.hasErrorDiagnostic() && Stats::getNumErrors() == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Compiler_WaitOnConditionallyExcludedCandidateResumesLookup)
{
    RestoreCommandMetrics restoreMetrics;
    const fs::path        sourcePath = Unittest::makeTestSourcePath("Compiler", "ExcludedCandidateWait");
    CommandLine           command;
    command.command  = CommandKind::Sema;
    command.name     = "compiler_excluded_candidate_wait";
    command.silent   = true;
    command.numCores = Unittest::compilerWorkerCount(ctx);
    command.files.insert(sourcePath);
    CommandLineParser::refreshBuildCfg(command);

    CompilerInstance compiler(ctx.global(), command);
    Unittest::registerTestSource(compiler, sourcePath, "#global private\n#main {}\n");
    if (compiler.run() != ExitCode::Success || !compiler.mainFunc())
        return Result::Error;

    SourceFile* sourceFile = nullptr;
    for (SourceFile* file : compiler.files())
    {
        if (file->path() == sourcePath)
            sourceFile = file;
    }
    if (!sourceFile)
        return Result::Error;

    TaskContext compilerCtx(compiler);
    compilerCtx.setMuteOutput(true);
    Sema                sema(compilerCtx, sourceFile->nodePayloadContext(), false);
    const SourceCodeRef codeRef = compiler.mainFunc()->codeRef();

    // Another job can exclude a homonym by a compiler condition between this job's lookup
    // and its wait. No diagnostic explains that state, so the wait must not fail: it ends
    // at once and the node resolves its name again without the excluded candidate.
    auto* excluded = Symbol::make<SymbolVariable>(compilerCtx, nullptr, TokenRef::invalid(), compilerCtx.idMgr().addIdentifier("excluded_candidate"), SymbolFlagsE::Zero);
    excluded->setExcludedByCondition(compilerCtx);
    if (sema.waitDeclared(excluded, codeRef) != Result::Pause)
        return Result::Error;
    if (compilerCtx.state().kind != TaskStateKind::SemaWaitSymDeclared || compilerCtx.state().symbol != excluded)
        return Result::Error;
    if (!excluded->isWaitSatisfied(TaskStateKind::SemaWaitSymDeclared))
        return Result::Error;
    compilerCtx.state().setNone();

    // A node that still names the candidate after resolving again holds a stale reference.
    if (sema.waitDeclared(excluded, codeRef) != Result::Error)
        return Result::Error;

    // A declaration that failed its own analysis reported that failure: its waiters stop.
    auto* failed = Symbol::make<SymbolVariable>(compilerCtx, nullptr, TokenRef::invalid(), compilerCtx.idMgr().addIdentifier("failed_candidate"), SymbolFlagsE::Zero);
    failed->setIgnored(compilerCtx);
    if (sema.waitDeclared(failed, codeRef) != Result::Error || failed->isWaitSatisfied(TaskStateKind::SemaWaitSymDeclared))
        return Result::Error;

    compilerCtx.state().setNone();
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Compiler_ExpectedSourceDiagnosticDoesNotBecomeSilentJobFailure)
{
    return runFailureDriverTest(ctx, true);
}
SWC_TEST_END()

#if defined(__linux__) && defined(__x86_64__)
SWC_FILESYSTEM_TEST_BEGIN(Compiler_LinuxAllocatorBorrowGuardUsesSwagAbi)
{
    const RecoveryTestDirectory directory;
    const fs::path              source = FileSystem::compilerResourceRoot(Os::getExeFullName()) / "unittests" / "safety" / "value_borrow_allocator.swg";
    std::string                 sourceText;
    SWC_RESULT(CompilerTestFile::readText(sourceText, source));
    const fs::path sourcePath = directory.path() / "borrow.swg";
    SWC_RESULT(CompilerTestFile::writeText(sourcePath, sourceText));
    const std::vector<Utf8> args     = {"test", "--os", "linux", "--sema-only", "--tag", "Swag.AllocatorSafety", "--num-cores", "3", "--file", Utf8(sourcePath)};
    uint32_t                exitCode = UINT32_MAX;
    std::string             output;
    Os::ProcessRunOptions   options;
    options.capturedOutput = &output;
    options.forwardOutput  = false;
    // The source expects the borrow diagnostic from the host allocator's free callback.
    // A mismatched ABI produced a hardware fault instead and escaped that expectation.
    if (Os::runProcess(exitCode, Os::getExeFullName(), args, directory.path(), &options) != Os::ProcessRunResult::Ok || exitCode)
    {
        std::println(stderr, "[Linux allocator borrow] {}", output);
        return Result::Error;
    }
}
SWC_TEST_END()
#endif

SWC_FILESYSTEM_TEST_BEGIN(Compiler_GlobalIfRetiresInactiveDeclarationsAndImpls)
{
    RecoveryTestDirectory directory;
    std::error_code       error;
    fs::create_directories(directory.path(), error);
    if (error)
        return Result::Error;
    const fs::path          source    = FileSystem::compilerResourceRoot(Os::getExeFullName()) / "unittests" / "jit" / "compiler" / "global_if_platform";
    const Utf8              targetOs  = hostTargetOs() == Runtime::TargetOs::Linux ? "linux" : "windows";
    const std::vector<Utf8> arguments = {
        "test", "--os", targetOs, "--directory", Utf8(source), "--artifact-kind", "executable", "--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx)),
        "--out-dir", Utf8(directory.path() / "output"), "--work-dir", Utf8(directory.path() / "work")};
    std::string                 output;
    uint32_t                    exitCode = 0;
    const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false};
    const auto                  result = Os::runProcess(exitCode, Os::getExeFullName(), arguments, directory.path(), &options);
    if (result != Os::ProcessRunResult::Ok || exitCode != static_cast<uint32_t>(ExitCode::Success))
    {
        std::println(stderr, "[global conditional declarations] result={}, exit={}\n{}", static_cast<uint32_t>(result), exitCode, output);
        return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_NamedTypeWaitsForConditionalHomonyms)
{
    RecoveryTestDirectory directory;
    std::error_code       error;
    fs::create_directories(directory.path(), error);
    if (error)
        return Result::Error;
    const fs::path          source    = FileSystem::compilerResourceRoot(Os::getExeFullName()) / "unittests" / "jit" / "compiler" / "global_if_pending_type";
    const Utf8              targetOs  = hostTargetOs() == Runtime::TargetOs::Linux ? "linux" : "windows";
    const std::vector<Utf8> arguments = {
        "test", "--os", targetOs, "--directory", Utf8(source), "--artifact-kind", "executable", "--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx)),
        "--out-dir", Utf8(directory.path() / "output"), "--work-dir", Utf8(directory.path() / "work")};
    std::string                 output;
    uint32_t                    exitCode = 0;
    const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false};
    const auto                  result = Os::runProcess(exitCode, Os::getExeFullName(), arguments, directory.path(), &options);
    if (result != Os::ProcessRunResult::Ok || exitCode != static_cast<uint32_t>(ExitCode::Success))
    {
        std::println(stderr, "[conditional named type candidates] result={}, exit={}\n{}", static_cast<uint32_t>(result), exitCode, output);
        return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_InactiveNamedTypeReportsSourceError)
{
    RecoveryTestDirectory directory;
    const fs::path        source = directory.path() / "source";
    SWC_RESULT(CompilerTestFile::writeText(source / "a_active.swg", R"(#global namespace Probe
struct Owner { using native: State }
impl Owner { mtd read()->s32 => .native.value }
#test { var owner: Owner; Swag.assert(owner.read() == 0) }
)"));
    SWC_RESULT(CompilerTestFile::writeText(source / "z_disabled.swg", R"(#global if Probe.Disabled
#global namespace Probe
struct State { value: s32 }
)"));
    SWC_RESULT(CompilerTestFile::writeText(source / "condition.swg", "#global namespace Probe\nconst Disabled = #run false\n"));
    const Utf8              targetOs  = hostTargetOs() == Runtime::TargetOs::Linux ? "linux" : "windows";
    const std::vector<Utf8> arguments = {
        "sema", "--os", targetOs, "--directory", Utf8(source), "--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx)),
        "--out-dir", Utf8(directory.path() / "output"), "--work-dir", Utf8(directory.path() / "work")};
    std::string                 output;
    uint32_t                    exitCode = 0;
    const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false};
    const auto                  result = Os::runProcess(exitCode, Os::getExeFullName(), arguments, directory.path(), &options);
    if (result != Os::ProcessRunResult::Ok || exitCode != static_cast<uint32_t>(ExitCode::CompileError) ||
        output.find("unknown name 'State'") == std::string::npos || output.find("internal compiler error") != std::string::npos)
    {
        std::println(stderr, "[inactive named type] result={}, exit={}\n{}", static_cast<uint32_t>(result), exitCode, output);
        return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_JitTestsDropModuleStateBeforeRestoringGlobals)
{
    const RecoveryTestDirectory directory;
    for (uint32_t phase = 0; phase < 4; ++phase)
    {
        const fs::path module = directory.path() / std::format("phase-{}", phase);
        SWC_RESULT(CompilerTestFile::writeText(module / "module.swg", "#import(\"core\", location: \"swag@std\", link: \"shared-library\")\n"));
        const std::string source = std::format("#global private\nconst FailurePhase = {}\n", phase) + R"(using Core
var finished: Swag.AtomicValue!{u32}
var thread: Threading.Thread
var wake: Sync.Event

func worker(current: *const Threading.Thread)
{
    wake.wait()
    finished.store(current.requestEnd.isRaised() ? 1 : 2)
}

#init
{
    wake.init(false)
    expect thread.init(ref worker)
    expect thread.start()
    if FailurePhase == 1 {
        Swag.check(false, "init-original")
    }
}

#test
{
    if FailurePhase == 2 {
        Swag.check(false, "test-original")
    }
    Swag.print("test-called\n")
}

#drop
{
    Swag.print("drop-last\n")
    if FailurePhase == 3 {
        Swag.assert(false, "drop-original")
    }
}

#drop
{
    thread.safeForceEnd()
    wake.signal()
    thread.wait()
    Swag.assert(finished.load() == 1)
    Swag.print("drop-joined\n")
}
)";
        SWC_RESULT(CompilerTestFile::writeText(module / "src" / "lifecycle.swg", source));
        const std::vector<Utf8> arguments = {
            "test", "--module", Utf8(module), "--artifact-kind", "export", "--no-test-native", "--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx))};
        std::string                               output;
        uint32_t                                  exitCode = 0;
        const Os::ProcessRunOptions               options{.capturedOutput = &output, .forwardOutput = false};
        const auto                                result       = Os::runProcess(exitCode, Os::getExeFullName(), arguments, module, &options);
        const uint32_t                            expectedExit = static_cast<uint32_t>(phase ? ExitCode::CompileError : ExitCode::Success);
        constexpr std::array<std::string_view, 4> diagnostics  = {"", "init-original", "test-original", "drop-original"};
        const size_t                              lastDrop     = output.find("drop-last");
        const size_t                              joinedDrop   = output.find("drop-joined");
        if (result != Os::ProcessRunResult::Ok || exitCode != expectedExit ||
            lastDrop == std::string::npos || joinedDrop == std::string::npos || joinedDrop >= lastDrop ||
            (phase && output.find(diagnostics[phase]) == std::string::npos) || output.find("compiler assertion") != std::string::npos)
        {
            std::println(stderr, "[JIT module cleanup phase {}] result={}, exit={}\n{}", phase, static_cast<uint32_t>(result), exitCode, output);
            return Result::Error;
        }
    }
}
SWC_TEST_END()

// A panic abandons the hook's frame, so nothing can join a thread the hook started. That thread
// keeps reading the module's globals and running its JIT code until the process ends: neither
// the test snapshot restore nor compiler teardown may take them away from it.
SWC_FILESYSTEM_TEST_BEGIN(Compiler_AbandonedJitHookKeepsWorkerStateAlive)
{
    const RecoveryTestDirectory directory;
    const fs::path              module = directory.path() / "abandoned";
    SWC_RESULT(CompilerTestFile::writeText(module / "module.swg", "#import(\"core\", location: \"swag@std\", link: \"shared-library\")\n"));
    constexpr std::string_view source = R"(#global private
using Core
const Armed = 0xA5_u32
var armed: Swag.AtomicValue!{u32}
var thread: Threading.Thread
var started: Sync.Event

func worker(_: *const Threading.Thread)
{
    started.signal()
    for 100_000_000
    {
        if armed.load() != Armed
        {
            Swag.print("worker-saw-restored\n")
            return
        }
        Threading.Thread.yield()
    }
}

#init
{
    started.init(false)
    armed.store(Armed)
    expect thread.init(ref worker)
    expect thread.start()
    started.wait()
    Swag.panic("init-abandoned", #curlocation)
}

#test {}
)";
    SWC_RESULT(CompilerTestFile::writeText(module / "src" / "abandoned.swg", source));
    const std::vector<Utf8> arguments = {
        "test", "--module", Utf8(module), "--artifact-kind", "export", "--no-test-native", "--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx))};
    for (uint32_t attempt = 0; attempt < 3; ++attempt)
    {
        std::string                 output;
        uint32_t                    exitCode = UINT32_MAX;
        const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false, .timeoutMs = 60'000};
        const auto                  result = Os::runProcess(exitCode, Os::getExeFullName(), arguments, module, &options);
        if (result != Os::ProcessRunResult::Ok || exitCode != static_cast<uint32_t>(ExitCode::CompileError) ||
            !output.contains("init-abandoned") || output.contains("worker-saw-restored") || output.contains("compiler assertion"))
        {
            std::println(stderr, "[abandoned JIT hook attempt {}] result={}, exit={}\n{}", attempt, static_cast<uint32_t>(result), exitCode, output);
            return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_ScriptPanicStopsLifecycleHooks)
{
    const RecoveryTestDirectory directory;
    for (uint32_t phase = 0; phase < 5; ++phase)
    {
        const fs::path sourcePath = directory.path() / std::format("lifecycle-{}.swgs", phase);
        const auto     source     = std::format("const FailurePhase = {}\n", phase) + R"(
#init
{
    if FailurePhase == 1 {
        Swag.panic("script hook panic", #curlocation)
    }
}

#premain
{
    if FailurePhase == 2 {
        Swag.panic("script hook panic", #curlocation)
    }
}

#main
{
    if FailurePhase == 3 {
        Swag.panic("script hook panic", #curlocation)
    }
    Swag.print("script main completed\n")
}

#drop { Swag.print("script cleanup completed\n") }

#drop
{
    if FailurePhase == 4 {
        Swag.panic("script hook panic", #curlocation)
    }
}
)";
        SWC_RESULT(CompilerTestFile::writeText(sourcePath, source));

        const std::vector<Utf8>     args = {"-bc", "release", "--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx)), Utf8(sourcePath)};
        std::string                 output;
        uint32_t                    exitCode = UINT32_MAX;
        const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false, .timeoutMs = 15'000};
        const auto                  result       = Os::runProcess(exitCode, Os::getExeFullName(), args, directory.path(), &options);
        const auto                  expectedExit = static_cast<uint32_t>(phase ? ExitCode::CompileError : ExitCode::Success);
        if (result != Os::ProcessRunResult::Ok || exitCode != expectedExit ||
            output.contains("script hook panic") != (phase != 0) ||
            output.contains("script main completed") != (phase == 0 || phase == 4) ||
            output.contains("script cleanup completed") != (phase == 0))
        {
            std::println(stderr, "[script lifecycle phase {}] result={}, exit={}\n{}", phase, static_cast<uint32_t>(result), exitCode, output);
            return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_ExpectedJitHookPanicStillAbandonsLifecycle)
{
    const RecoveryTestDirectory directory;
    const fs::path              sourcePath = directory.path() / "expected_hook_panic.swg";
    constexpr std::string_view  source     = R"(#global private
#test { Swag.print("jit test completed\n") }
#drop { Swag.print("jit cleanup completed\n") }
#drop
{
    Swag.panic("jit drop panic", #curlocation)     // swc-expected-error {{sema_err_compiler_panic}}
}
)";
    SWC_RESULT(CompilerTestFile::writeText(sourcePath, source));

    const std::vector<Utf8>     args = {"test", "--file", Utf8(sourcePath), "--no-output", "--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx)), "--out-dir", Utf8(directory.path() / "output"), "--work-dir", Utf8(directory.path() / "work")};
    std::string                 output;
    uint32_t                    exitCode = UINT32_MAX;
    const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false, .timeoutMs = 15'000};
    const auto                  result = Os::runProcess(exitCode, Os::getExeFullName(), args, directory.path(), &options);
    if (result != Os::ProcessRunResult::Ok || exitCode != static_cast<uint32_t>(ExitCode::CompileError) ||
        !output.contains("jit test completed") || output.contains("jit cleanup completed"))
    {
        std::println(stderr, "[JIT hook panic] result={}, exit={}\n{}", static_cast<uint32_t>(result), exitCode, output);
        return Result::Error;
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_ExportModuleJitTestsPrepareRuntime)
{
    RecoveryTestDirectory      directory;
    const fs::path             sourcePath = directory.path() / "export_tests.swg";
    constexpr std::string_view source     = R"(#global private
var initialized: bool
#init { initialized = true }
#test
{
    Swag.assert(initialized)
    Swag.print("export-test-ran\n")
}
)";
    SWC_RESULT(CompilerTestFile::writeText(sourcePath, source));
    const Utf8              targetOs  = hostTargetOs() == Runtime::TargetOs::Linux ? "linux" : "windows";
    const std::vector<Utf8> arguments = {
        "test", "--os", targetOs, "--file", Utf8(sourcePath), "--artifact-kind", "export", "--no-test-native", "--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx)),
        "--out-dir", Utf8(directory.path() / "output"), "--work-dir", Utf8(directory.path() / "work")};
    std::string                 output;
    uint32_t                    exitCode = 0;
    const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false};
    const auto                  result = Os::runProcess(exitCode, Os::getExeFullName(), arguments, directory.path(), &options);
    if (result != Os::ProcessRunResult::Ok || exitCode != static_cast<uint32_t>(ExitCode::Success) || output.find("export-test-ran") == std::string::npos)
    {
        std::println(stderr, "[export module tests] result={}, exit={}\n{}", static_cast<uint32_t>(result), exitCode, output);
        return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

#ifdef __linux__
SWC_FILESYSTEM_TEST_BEGIN(Compiler_LinuxCVariadicCallsUseIndividualArguments)
{
    RecoveryTestDirectory directory;
    std::error_code       error;
    fs::create_directories(directory.path(), error);
    if (error)
        return Result::Error;
    const fs::path          source    = FileSystem::compilerResourceRoot(Os::getExeFullName()) / "unittests" / "jit" / "functions" / "foreign_variadic_linux.swg";
    const std::vector<Utf8> arguments = {
        "test", "--os", "linux", "--file", Utf8(source), "--artifact-kind", "executable", "--num-cores", "3",
        "--out-dir", Utf8(directory.path() / "output"), "--work-dir", Utf8(directory.path() / "work")};
    std::string                 output;
    uint32_t                    exitCode = 0;
    const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false};
    const auto                  result = Os::runProcess(exitCode, Os::getExeFullName(), arguments, directory.path(), &options);
    if (result != Os::ProcessRunResult::Ok || exitCode != static_cast<uint32_t>(ExitCode::Success))
    {
        std::println(stderr, "[C variadic arguments] result={}, exit={}\n{}", static_cast<uint32_t>(result), exitCode, output);
        return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_LinuxThreadLocalGlobalsReleaseBeforeWorkerExit)
{
    RecoveryTestDirectory directory;
    std::error_code       error;
    fs::create_directories(directory.path(), error);
    if (error)
        return Result::Error;
    const fs::path          source    = Os::getExeFullName().parent_path() / "unittests" / "jit" / "runtime" / "linux_thread_storage_lifetime.swg";
    const std::vector<Utf8> arguments = {
        "sema", "--os", "linux", "--file", Utf8(source), "--artifact-kind", "executable", "--num-cores", "3",
        "--out-dir", Utf8(directory.path() / "output"), "--work-dir", Utf8(directory.path() / "work")};
    std::string                 output;
    uint32_t                    exitCode = 0;
    const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false};
    const auto                  result = Os::runProcess(exitCode, Os::getExeFullName(), arguments, directory.path(), &options);
    if (result != Os::ProcessRunResult::Ok || exitCode != static_cast<uint32_t>(ExitCode::Success))
    {
        std::println(stderr, "[thread-storage-test] result={}, exit={}\n{}", static_cast<uint32_t>(result), exitCode, output);
        return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_LinuxJitTerminationReportsWithoutExiting)
{
    RecoveryTestDirectory directory;
    // Isolate every attempt: a regression must fail this test rather than terminate
    // the test runner. Indirect calls also pass through foreign address resolution.
    for (const std::string_view function : {"exit", "_exit", "_Exit", "quick_exit"})
    {
        for (const bool indirect : {false, true})
        {
            const std::string name       = std::format("{}_{}", function, indirect ? "indirect" : "direct");
            const fs::path    sourcePath = directory.path() / (name + ".swg");
            const std::string call       = indirect ? std::format("let stop = ref {}\n    stop(67)", function) : std::format("{}(67)", function);
            const std::string source     = std::format(R"(#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
func {}(status: s32)
#run
{{
    {}
}}
)",
                                                       function, call);
            SWC_RESULT(CompilerTestFile::writeText(sourcePath, source));
            const std::vector<Utf8> arguments = {
                "sema", "--os", "linux", "--file", Utf8(sourcePath), "--num-cores", "3",
                "--out-dir", Utf8(directory.path() / "output" / name), "--work-dir", Utf8(directory.path() / "work" / name)};
            std::string                 output;
            uint32_t                    exitCode = 0;
            const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false};
            const auto                  result   = Os::runProcess(exitCode, Os::getExeFullName(), arguments, directory.path(), &options);
            const std::string           expected = std::format("jit code attempted to terminate the compiler process by calling {}(67)", function);
            if (result != Os::ProcessRunResult::Ok || exitCode != static_cast<uint32_t>(ExitCode::CompileError) || output.find(expected) == std::string::npos)
            {
                std::println(stderr, "[termination-test] {}: result={}, exit={}\n{}", name, static_cast<uint32_t>(result), exitCode, output);
                return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()
#endif

SWC_FILESYSTEM_TEST_BEGIN(Compiler_NativePanicReleasesCapturedErrorsBeforeStop)
{
    const RecoveryTestDirectory directory;
    for (const bool switchContext : {false, true})
    {
        std::string source = "#global private\n";
        source += switchContext ? "const SwitchContext = true\n" : "const SwitchContext = false\n";
        source += R"SWAG(
var recoveryGeneration: u32

struct RecoveryError { generation: u32 }
impl RecoveryError
{
    mtd opPostCopy() { .generation += 1 }
    mtd opDrop()
    {
        if .generation == recoveryGeneration {
            Swag.print("captured error recovery drop\n")
        }
    }
}

func failRecoveryError() fail
{
    fail RecoveryError{}
}

func failRecoveryPanic() fail
{
    fail Swag.BaseError{"intentional first-test panic with a live captured error"}
}

#[Swag.Safety(.All, false)]
#test
{
    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    var local: Swag.Context
    if SwitchContext
    {
        local.allocator = previous.allocator
        local.defaultAllocator = previous.defaultAllocator
        local.runtimeFlags = previous.runtimeFlags
        local.panic = previous.panic
        Swag.setContext(local)
    }
    catch failRecoveryError() as e
    {
        if e is RecoveryError as value {
            recoveryGeneration = value.generation
        }
        expect failRecoveryPanic()
    }
}

)SWAG";
        const fs::path caseDirectory = directory.path() / (switchContext ? "local_context" : "runner_context");
        const fs::path sourcePath    = caseDirectory / "recovery.swg";
        SWC_RESULT(CompilerTestFile::writeText(sourcePath, source));
        // The panic must release captured errors and publish a failed tally before the native
        // process stops. Running another test after an abandoned frame is unsafe.
        std::string output;
        uint32_t    failedTests = 0;
        if (runNativeFailure(ctx, output, failedTests, sourcePath, "devmode") != Result::Continue ||
            output.find("intentional first-test panic with a live captured error") == std::string::npos ||
            output.find("captured error recovery drop") == std::string::npos ||
            output.find("captured error recovery drop", output.find("captured error recovery drop") + 1) != std::string::npos ||
            output.find("[swag.test] executed=1 failed=1") == std::string::npos ||
            failedTests != 1 ||
            output.find("hardware exception") != std::string::npos)
        {
            std::println(stderr, "[native panic recovery, local context={}] {}", switchContext, output);
            return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_ExpectTerminatesWithReturningPanicHook)
{
    const RecoveryTestDirectory directory;
    for (const std::string_view configuration : {"devmode", "release"})
    {
        const fs::path caseDirectory = directory.path() / configuration;
        const fs::path sourcePath    = caseDirectory / "expect.swg";
        SWC_RESULT(CompilerTestFile::writeText(sourcePath, R"SWAG(
#global private

func failValue()->s32 fail { fail Swag.BaseError{"terminal expect"} }
func hook(message: maybe string, location: Swag.SourceCodeLocation)
{
    if message == null or location.lineStart == 0 { return; }
    discard catch failValue() { Swag.print("expect hook observed the error\n") }
}

#[Swag.Safety(.All, false)]
#test
{
    if Swag.jit() { return; }
    Swag.getContext().panic = ref hook
    discard expect failValue()
    Swag.print("expect resumed after failure\n")
}
)SWAG"));
        std::string output;
        uint32_t    failedTests = 0;
        if (runNativeFailure(ctx, output, failedTests, sourcePath, configuration) != Result::Continue ||
            output.find("expect hook observed the error") == std::string::npos ||
            output.find("expect resumed after failure") != std::string::npos ||
            output.find("hardware exception") != std::string::npos)
        {
            std::println(stderr, "[terminal expect, {}] {}", configuration, output);
            return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_ExplicitExpectStopsThroughInlineExpansion)
{
    const RecoveryTestDirectory directory;
    for (const bool injection : {false, true})
    {
        const fs::path caseDirectory = directory.path() / (injection ? "injection" : "argument");
        const fs::path sourcePath    = caseDirectory / "expect_inline.swg";
        std::string    source        = R"SWAG(
#global private
#[Swag.NoInline]
func raiseError()->s32 fail { fail Swag.BaseError{"terminal explicit expect"} }
#[Swag.Inline]
func propagate()->s32 fail => try raiseError()
#[Swag.Inline]
func identity(value: s32)->s32 => value
#[Swag.Macro]
func injectStatement(statement: #code) { #inject(statement) }
#[Swag.Safety(.Expect, false)]
#test
{
)SWAG";
        source += injection ? "    injectStatement(#code { discard expect propagate() })\n" : "    discard identity(expect propagate())\n";
        source += R"SWAG(
    Swag.print("explicit expect resumed\n")
}
)SWAG";
        SWC_RESULT(CompilerTestFile::writeText(sourcePath, source));
        std::string output;
        uint32_t    failedTests = 0;
        if (runNativeFailure(ctx, output, failedTests, sourcePath, "release") != Result::Continue ||
            output.find("terminal explicit expect") == std::string::npos ||
            output.find("explicit expect resumed") != std::string::npos ||
            output.find("[swag.test] executed=1 failed=1") == std::string::npos ||
            failedTests != 1 ||
            output.find("hardware exception") != std::string::npos)
        {
            std::println(stderr, "[terminal explicit expect, injection={}] {}", injection, output);
            return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_BoundsFaultsReportEvaluatedValuesInEveryRunMode)
{
    struct FaultCase
    {
        std::string_view name;
        std::string_view source;
        std::string_view invocation;
        std::string_view message;
        std::string_view location;
    };

    static constexpr FaultCase cases[] = {
        {"index", R"SWAG(#global private

#[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
func read(index: s32)
{
    var values: [3] s32 = [4, 5, 6]
    discard values[index]
}

)SWAG",
         "    read(-7)", "index -7 is outside the collection of length 3", "7:20"},
        {"slice", R"SWAG(#global private

#[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
func read(start, end: u64)
{
    var values: [4] s32 = [4, 5, 6, 7]
    discard values[start to end]
}

)SWAG",
         "    read(2, 8)", "slice 2 to 8 (exclusive end 9) exceeds source length 4", "7:13"},
        {"count", R"SWAG(#global private

#[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
func read(count: s32)
{
    for count {
        Swag.print("ran loop body\n")
    }
}

)SWAG",
         "    read(-3)", "loop count -3 is negative", "6:9"},
    };

    const RecoveryTestDirectory directory;
    for (const FaultCase& fault : cases)
    {
        for (const std::string_view mode : {"script", "jit", "native"})
        {
            const bool     script     = mode == "script";
            const bool     native     = mode == "native";
            const fs::path workingDir = directory.path() / fault.name / mode;
            const fs::path sourcePath = workingDir / (script ? "bounds.swgs" : "bounds.swg");
            std::string    source(fault.source);
            source += script ? "#main\n" : "#test\n";
            source += "{\n";
            if (script)
                source += "    if Swag.jit()\n    {\n        Swag.panic(\"script flags changed\", #curlocation)\n    }\n";
            source += fault.invocation;
            source += R"SWAG(
    Swag.print("resumed after safety fault\n")
}
)SWAG";
            if (script)
                source += R"SWAG(
#drop { Swag.print("ran script drop\n") }
)SWAG";
            SWC_RESULT(CompilerTestFile::writeText(sourcePath, source));

            std::vector<Utf8> args = {"-bc", "release-safe", "--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx))};
            if (script)
            {
                args.emplace_back(sourcePath);
            }
            else
            {
                args.insert(args.begin(), "test");
                args.insert(args.end(), {"--file", Utf8(sourcePath), "--out-dir", Utf8(workingDir / "out"),
                                         "--work-dir", Utf8(workingDir / "work")});
                if (native)
                    args.insert(args.end(), {"--no-test-jit", "--artifact-kind", "executable"});
                else
                    args.insert(args.end(), {"--no-test-native", "--no-output"});
            }

            uint32_t                    exitCode = 0;
            std::string                 output;
            const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false};
            const auto                  result = Os::runProcess(exitCode, Os::getExeFullName(), args, workingDir, &options);
            const auto                  cause  = output.find(fault.message);
            const std::string           span   = std::format("{}:{}", sourcePath.filename().string(), fault.location);
            if (result != Os::ProcessRunResult::Ok || exitCode != static_cast<uint32_t>(ExitCode::CompileError) ||
                cause == std::string::npos || output.find(fault.message, cause + 1) != std::string::npos ||
                !output.contains(span) || output.contains("resumed after safety fault") || output.contains("exit(-666)") ||
                (script && output.contains("ran script drop")) ||
                (native ? !output.contains("executed=1 failed=1") : !output.contains("error[safety_err_runtime]")))
            {
                std::println(stderr, "[{} fault, {}] result={}, exit={}\n{}", fault.name, mode, static_cast<uint32_t>(result), exitCode, output);
                return Result::Error;
            }
        }
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_ScriptPanicIdentifiesTheExecutionPhase)
{
    const RecoveryTestDirectory directory;
    for (const bool compileTime : {false, true})
    {
        const fs::path         sourcePath = directory.path() / "panic.swgs";
        const std::string_view hook       = compileTime ? "#run" : "#main";
        SWC_RESULT(CompilerTestFile::writeText(sourcePath, std::format("{} {{ Swag.panic(\"phase probe\", #curlocation) }}\n", hook)));
        const std::vector<Utf8>     args = {"--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx)), Utf8(sourcePath)};
        std::string                 output;
        uint32_t                    exitCode = 0;
        const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false};
        const auto                  result   = Os::runProcess(exitCode, Os::getExeFullName(), args, directory.path(), &options);
        const std::string_view      expected = compileTime
                                                   ? "error[sema_err_compiler_panic]: compiler panic: phase probe"
                                                   : "error[safety_err_runtime_panic]: runtime panic: phase probe";
        if (result != Os::ProcessRunResult::Ok || exitCode != static_cast<uint32_t>(ExitCode::CompileError) ||
            !output.contains("panic.swgs:1:") || !output.contains(expected) || output.contains("exit(-666)"))
        {
            std::println(stderr, "[{} panic] result={}, exit={}\n{}", hook, static_cast<uint32_t>(result), exitCode, output);
            return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_DiagnosticOffersReplacementOnlyForUniqueOnDiskRepair)
{
    const RecoveryTestDirectory directory;
    struct Case
    {
        std::string_view name;
        std::string_view source;
        bool             offersEdit;
    };

    const Case cases[] = {
        {"unique.swg", "#global private\nfunc counterValue()->s32 => 1\nfunc f()->s32 => counterValu()\n", true},
        {"tie.swg", "#global private\nfunc counterValueA()->s32 => 1\nfunc counterValueB()->s32 => 1\nfunc f()->s32 => counterValueC()\n", false},
        {"generated.swg", "#global private\n#ast \"func counterValue()->s32 => 1\"\n#ast \"func g()->s32 => counterValu()\"\n", false},
    };

    for (const Case& test : cases)
    {
        const fs::path sourcePath = directory.path() / std::string(test.name);
        SWC_RESULT(CompilerTestFile::writeText(sourcePath, std::string(test.source)));
        const std::vector<Utf8>     args = {"sema", "--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx)), "--file", Utf8(sourcePath)};
        std::string                 output;
        uint32_t                    exitCode = 0;
        const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false};
        const auto                  result  = Os::runProcess(exitCode, Os::getExeFullName(), args, directory.path(), &options);
        const bool                  offered = output.contains(": edit: replace bytes ");
        if (result != Os::ProcessRunResult::Ok || offered != test.offersEdit)
        {
            std::println(stderr, "[edit {}] result={}, exit={}\n{}", test.name, static_cast<uint32_t>(result), exitCode, output);
            return Result::Error;
        }

        // The edit replaces exactly the misspelled name, measured on the file it digests.
        if (test.offersEdit)
        {
            const size_t begin    = test.source.find("counterValu()");
            const Utf8   expected = std::format(": edit: replace bytes {}-{} of source ", begin, begin + 11);
            if (!output.contains(expected) || !output.contains("with 'counterValue'"))
            {
                std::println(stderr, "[edit {}] wrong range\n{}", test.name, output);
                return Result::Error;
            }
        }
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_ParserOffersExactTokenReplacements)
{
    const RecoveryTestDirectory directory;
    struct Case
    {
        std::string_view name;
        std::string_view source;
        std::string_view token;
        std::string_view replacement;
    };

    const Case cases[] = {
        {"andand.swg", "#global private\nfunc f(a: bool, b: bool)->bool => a && b\n", "&&", "and"},
        {"oror.swg", "#global private\nfunc f(a: bool, b: bool)->bool => a || b\n", "||", "or"},
        {"mtd.swg", "#global private\ninterface I { func foo(self) }\n", "func", "mtd"},
        {"var.swg", "#global private\nstruct S { var x: s32 }\n", "var ", ""},
        {"dup.swg", "#global private\npublic public func f() {}\n", "public ", ""},
    };

    for (const Case& test : cases)
    {
        const fs::path sourcePath = directory.path() / std::string(test.name);
        SWC_RESULT(CompilerTestFile::writeText(sourcePath, std::string(test.source)));
        const std::vector<Utf8>     args = {"sema", "--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx)), "--file", Utf8(sourcePath)};
        std::string                 output;
        uint32_t                    exitCode = 0;
        const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false};
        const auto                  result   = Os::runProcess(exitCode, Os::getExeFullName(), args, directory.path(), &options);
        const size_t                begin    = test.source.rfind(test.token);
        const Utf8                  expected = std::format(": edit: replace bytes {}-{} of source ", begin, begin + test.token.size());
        if (result != Os::ProcessRunResult::Ok || !output.contains(expected) || !output.contains(std::format("with '{}'", test.replacement)))
        {
            std::println(stderr, "[parser edit {}] result={}, exit={}\n{}", test.name, static_cast<uint32_t>(result), exitCode, output);
            return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_FixAppliesEditRecordsOnlyToTheMeasuredSource)
{
    const RecoveryTestDirectory directory;
    const fs::path              sourcePath = directory.path() / "fix.swg";
    const fs::path              logPath    = directory.path() / "edits.txt";
    SWC_RESULT(CompilerTestFile::writeText(sourcePath, "#global private\nfunc f(a: bool, b: bool)->bool => a || b\n"));

    const auto run = [&](const std::vector<Utf8>& args, std::string& output, uint32_t& exitCode) {
        const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false};
        return Os::runProcess(exitCode, Os::getExeFullName(), args, directory.path(), &options);
    };
    const auto readSource = [&] {
        std::ifstream      in(sourcePath, std::ios::binary);
        std::ostringstream text;
        text << in.rdbuf();
        return text.str();
    };

    std::string output;
    uint32_t    exitCode = 0;
    run({"sema", "--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx)), "--file", Utf8(sourcePath)}, output, exitCode);
    SWC_RESULT(CompilerTestFile::writeText(logPath, output));

    // A preview writes nothing.
    std::string fixOutput;
    run({"fix", "--edits", Utf8(logPath), "--dry-run"}, fixOutput, exitCode);
    if (exitCode != 0 || !readSource().contains("a || b"))
    {
        std::println(stderr, "[fix preview] exit={}\n{}", exitCode, fixOutput);
        return Result::Error;
    }

    run({"fix", "--edits", Utf8(logPath)}, fixOutput, exitCode);
    if (exitCode != 0 || !readSource().contains("a or b"))
    {
        std::println(stderr, "[fix apply] exit={}\n{}", exitCode, fixOutput);
        return Result::Error;
    }

    // The file is no longer the one the records were measured on.
    const std::string applied = readSource();
    run({"fix", "--edits", Utf8(logPath)}, fixOutput, exitCode);
    if (exitCode == 0 || readSource() != applied || !fixOutput.contains("changed since the compiler measured"))
    {
        std::println(stderr, "[fix stale] exit={}\n{}", exitCode, fixOutput);
        return Result::Error;
    }
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
