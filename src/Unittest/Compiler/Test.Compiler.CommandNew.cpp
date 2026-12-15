#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/RuntimeName.h"
#include "Compiler/SourceFile.h"
#include "Compiler/Verify.h"
#include "Main/Command/Command.h"
#include "Main/Command/CommandLine.h"
#include "Main/Command/CommandLineParser.h"
#include "Main/CompilerInstance.h"
#include "Main/FileSystem.h"
#include "Main/Global.h"
#include "Main/Stats.h"
#include "Main/WorkspaceLayout.h"
#include "Support/Os/Os.h"
#include "Unittest/Compiler/CompilerTestFile.h"
#include "Unittest/Unittest.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    class NewCommandTestDirectory
    {
    public:
        explicit NewCommandTestDirectory(const std::string_view testName)
        {
            path_ = (Os::getTemporaryPath() / "swc_unittest" / "new" / std::format("{}_p{}", testName, Os::currentProcessId())).lexically_normal();
            std::error_code ec;
            fs::remove_all(path_, ec);
        }

        ~NewCommandTestDirectory()
        {
            std::error_code ec;
            fs::remove_all(path_, ec);
        }

        const fs::path& path() const { return path_; }

    private:
        fs::path path_;
    };

}

SWC_TEST_BEGIN(Compiler_NewScriptCommandParsesDefaultPath)
{
    CommandLine parserCmdLine;
    char        arg0[] = "swc.dm";
    char        arg1[] = "new";
    char        arg2[] = "script";
    char*       argv[] = {arg0, arg1, arg2};

    CommandLineParser parser(const_cast<Global&>(ctx.global()), parserCmdLine);
    if (parser.parse(std::size(argv), argv) != Result::Continue)
        return Result::Error;
    if (parserCmdLine.command != CommandKind::New)
        return Result::Error;
    if (parserCmdLine.newProjectKind != NewProjectKind::Script)
        return Result::Error;
    if (!parserCmdLine.newScriptPath.empty())
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Compiler_InfoReportsPathsWithoutCompilation)
{
    std::string           output;
    Os::ProcessRunOptions options;
    options.capturedOutput = &output;
    options.forwardOutput  = false;

    uint32_t                exitCode = UINT32_MAX;
    const std::vector<Utf8> args     = {"info", "--num-cores", "1"};
    if (Os::runProcess(exitCode, Os::getExeFullName(), args, Os::getTemporaryPath(), &options) != Os::ProcessRunResult::Ok || exitCode != 0)
        return Result::Error;
    const auto lines = Utf8Helper::splitLines(output);
    if (output.find('\x1b') != std::string::npos || std::ranges::find(lines, "Caches:") == lines.end() || std::ranges::find(lines, "Native toolchain:") == lines.end())
        return Result::Error;

    for (const fs::path& path : {WorkspaceLayout::dependencyCacheRoot(), WorkspaceLayout::machineCacheRoot()})
    {
        if (output.find(path.string()) == std::string::npos)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(Compiler_CommandLineHelpStopsBeforeCompilation)
{
    CommandLine parserCmdLine;
    parserCmdLine.silent = true;
    char  arg0[]         = "swc.dm";
    char* argv[]         = {arg0};

    CommandLineParser parser(const_cast<Global&>(ctx.global()), parserCmdLine);
    if (parser.parse(std::size(argv), argv) != Result::Continue)
        return Result::Error;
    if (!parserCmdLine.helpPrinted)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Compiler_NewModuleCommandParsesWorkspace)
{
    CommandLine parserCmdLine;
    char        arg0[] = "swc.dm";
    char        arg1[] = "new";
    char        arg2[] = "module";
    char        arg3[] = "hello";
    char        arg4[] = "--workspace";
    char        arg5[] = "future-workspace";
    char*       argv[] = {arg0, arg1, arg2, arg3, arg4, arg5};

    CommandLineParser parser(const_cast<Global&>(ctx.global()), parserCmdLine);
    if (parser.parse(std::size(argv), argv) != Result::Continue)
        return Result::Error;
    if (parserCmdLine.command != CommandKind::New)
        return Result::Error;
    if (parserCmdLine.newProjectKind != NewProjectKind::Module)
        return Result::Error;
    if (parserCmdLine.newProjectName != "hello")
        return Result::Error;
    if (parserCmdLine.workspacePath != fs::path("future-workspace"))
        return Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_NewCommandCreatesRunnableScript)
{
    static constexpr std::string_view EXPECTED = "#main\n{\n    Swag.print(\"Hello, world!\\n\")\n}\n";

    NewCommandTestDirectory testDir("CreatesRunnableScript");
    CommandLine             cmdLine;
    cmdLine.command        = CommandKind::New;
    cmdLine.newProjectKind = NewProjectKind::Script;
    cmdLine.newScriptPath  = testDir.path() / "hello";

    TaskContext commandCtx(ctx.global(), cmdLine);
    commandCtx.setMuteOutput(true);
    if (Command::createProject(commandCtx) != Result::Continue)
        return Result::Error;

    std::string source;
    if (CompilerTestFile::readText(source, testDir.path() / "hello.swgs") != Result::Continue)
        return Result::Error;
    if (source != EXPECTED)
        return Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_SmokeScriptRunsNativeWithModuleSetup)
{
    static constexpr std::string_view SOURCE = R"(#import("smoke_support", location: ".")

#main
{
    for argument in SmokeSupport.arguments()
    {
        Swag.print(argument, "\n")
    }
}
)";
    NewCommandTestDirectory           directory("SmokeScriptModuleSetup");
    const fs::path                    source    = directory.path() / "smoke_script.swgs";
    const fs::path                    outputDir = directory.path() / "output";
    SWC_RESULT(CompilerTestFile::writeText(source, SOURCE));
    const fs::path supportApi = directory.path() / "smoke_support" / "export" / "devmode" / "x86_64" / "support.swg";
    SWC_RESULT(CompilerTestFile::writeText(supportApi, "#global public\nnamespace SmokeSupport { func arguments()->[..] const string => Swag.args() }\n"));

    std::string           output;
    Os::ProcessRunOptions options;
    options.capturedOutput           = &output;
    options.forwardOutput            = false;
    uint32_t                exitCode = UINT32_MAX;
    const std::vector<Utf8> args     = {
        "smoke",
        "--file",
        Utf8(source),
        "--out-dir",
        Utf8(outputDir),
        "--work-dir",
        Utf8(directory.path() / "work"),
        "--num-cores",
        Utf8(std::to_string(Unittest::compilerWorkerCount(ctx))),
        "--frames",
        "2",
        "--run-timeout",
        "5",
        "--run-arg=smoke-script-ran",
    };
    if (Os::runProcess(exitCode, Os::getExeFullName(), args, directory.path(), &options) != Os::ProcessRunResult::Ok || exitCode != 0)
    {
        std::println(stderr, "[smoke script] exit={}\n{}", exitCode, output);
        return Result::Error;
    }
    if (output.find("smoke-script-ran") == std::string::npos || output.find("swag.smoke=2") == std::string::npos || output.find("swag.sandbox") == std::string::npos)
        return Result::Error;

    // A successful JIT run would print the same arguments, but would bypass the native timeout.
    std::error_code ec;
    if (!fs::exists(outputDir / (hostTargetOs() == Runtime::TargetOs::Linux ? "smoke_script" : "smoke_script.exe"), ec) || ec)
        return Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_ScriptSetupUnknownNameExplainsScope)
{
    NewCommandTestDirectory directory("ScriptSetupUnknownName");
    const fs::path          script = directory.path() / "script.swgs";

    static constexpr std::string_view SETUP_RUN = "#run { later() }\nfunc later() {}\n";
    const fs::path                    loaded    = directory.path() / "loaded.swg";
    SWC_RESULT(CompilerTestFile::writeText(loaded, SETUP_RUN));

    const std::array sources = {SETUP_RUN, std::string_view{"#load(\"loaded.swg\")\n"}, std::string_view{"#main { later() }\n"}};
    for (size_t i = 0; i < sources.size(); ++i)
    {
        SWC_RESULT(CompilerTestFile::writeText(script, sources[i]));

        std::string           output;
        Os::ProcessRunOptions options;
        options.capturedOutput           = &output;
        options.forwardOutput            = false;
        uint32_t                exitCode = 0;
        const std::vector<Utf8> args     = {"--num-cores", "1", Utf8(script)};
        if (Os::runProcess(exitCode, Os::getExeFullName(), args, directory.path(), &options) != Os::ProcessRunResult::Ok || exitCode == 0)
            return Result::Error;

        const bool setupRun = i < 2;
        if (!output.contains("error[sema_err_unknown_symbol]: unknown name 'later'") ||
            output.contains("a top-level '#run' runs during setup") != setupRun ||
            output.contains("move the reference to '#main' or a '#run' expression") != setupRun)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_ScriptJitUsesMachineCodeAfterNativeSmoke)
{
    // A large, relocation-free arithmetic body exercises native object reuse.
    static constexpr std::string_view SOURCE = R"(#[Swag.NoInline]
func mix(seed: u64)->u64
{
    var value = seed
    value ^= value << 13
    value ^= value >> 7
    value ^= value << 17
    value ^= value << 19
    value ^= value >> 9
    value ^= value << 7
    value ^= value << 11
    value ^= value >> 17
    value ^= value << 23
    value ^= value << 5
    value ^= value >> 13
    value ^= value << 9
    value ^= value << 13
    value ^= value >> 7
    value ^= value << 17
    value ^= value << 19
    value ^= value >> 9
    value ^= value << 7
    value ^= value << 11
    value ^= value >> 17
    value ^= value << 23
    value ^= value << 5
    value ^= value >> 13
    value ^= value << 9
    return value
}

var Callback: func(u64)->u64 = ref mix
var Phase: s32

#init
{
    Phase = 1
}

#premain
{
    Phase = 2 * Phase
}

#main
{
    Swag.print("separation ", Phase, " ", Callback(42), "\n")
    Phase = 3 * Phase
}

#drop
{
    Swag.print("separation drop ", Phase, "\n")
}
)";
    NewCommandTestDirectory           directory("ScriptJitAfterNativeSmoke");
    const fs::path                    source = directory.path() / "separation.swgs";
    SWC_RESULT(CompilerTestFile::writeText(source, SOURCE));

    const std::vector<Utf8> commonArgs{
        "-bc",
        "release",
        "--num-cores",
        Utf8(std::to_string(Unittest::compilerWorkerCount(ctx))),
        "--work-dir",
        Utf8(directory.path() / "work"),
        "--out-dir",
        Utf8(directory.path() / "output"),
    };
    std::vector<Utf8> smokeArgs{"smoke", "--file", Utf8(source), "--run-timeout", "5"};
    smokeArgs.insert(smokeArgs.end(), commonArgs.begin(), commonArgs.end());
    auto scriptArgs = commonArgs;
    scriptArgs.emplace_back(source);

    std::string           output;
    Os::ProcessRunOptions options;
    options.capturedOutput = &output;
    options.forwardOutput  = false;
    const auto run         = [&](const std::vector<Utf8>& args) {
        output.clear();
        uint32_t exitCode = UINT32_MAX;
        if (Os::runProcess(exitCode, Os::getExeFullName(), args, directory.path(), &options) != Os::ProcessRunResult::Ok ||
            exitCode != 0 ||
            !output.contains("separation 2 15226019399384522140") ||
            !output.contains("separation drop 6"))
        {
            std::println(stderr, "[script after native smoke] exit={}\n{}", exitCode, output);
            return Result::Error;
        }
        return Result::Continue;
    };

    SWC_RESULT(run(smokeArgs));
    SWC_RESULT(run(smokeArgs));
    if (!output.contains(" unchanged function"))
    {
        std::println(stderr, "[script after native smoke] expected a native function cache hit\n{}", output);
        return Result::Error;
    }
    SWC_RESULT(run(scriptArgs));
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_NewCommandCreatesAndExtendsWorkspace)
{
    static constexpr std::string_view EXPECTED_MAIN   = "#main\n{\n    Swag.print(\"Hello, world!\\n\")\n}\n";
    static constexpr std::string_view EXPECTED_MODULE = "#run\n{\n    let itf = Swag.compiler()\n    let cfg = unwrap itf.getBuildCfg()\n    cfg.backendKind = .Executable\n}\n";

    NewCommandTestDirectory testDir("CreatesAndExtendsWorkspace");
    const fs::path          workspacePath = testDir.path() / "workspace";

    for (const char* moduleName : {"app", "tools"})
    {
        CommandLine cmdLine;
        cmdLine.command        = CommandKind::New;
        cmdLine.newProjectKind = NewProjectKind::Module;
        cmdLine.newProjectName = moduleName;
        cmdLine.workspacePath  = workspacePath;

        TaskContext commandCtx(ctx.global(), cmdLine);
        commandCtx.setMuteOutput(true);
        if (Command::createProject(commandCtx) != Result::Continue)
            return Result::Error;

        const fs::path modulePath = workspacePath / "modules" / moduleName;
        std::string    moduleSource;
        std::string    mainSource;
        if (CompilerTestFile::readText(moduleSource, modulePath / "module.swg") != Result::Continue)
            return Result::Error;
        if (CompilerTestFile::readText(mainSource, modulePath / "src" / "main.swg") != Result::Continue)
            return Result::Error;
        if (moduleSource != EXPECTED_MODULE || mainSource != EXPECTED_MAIN)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_ModuleDirectoryRunsSetupAndDefaultSources)
{
    NewCommandTestDirectory directory("ModuleDirectorySetup");
    SWC_RESULT(CompilerTestFile::writeText(directory.path() / "module.swg", "#load(\"setup/loaded.swg\")\n"));
    SWC_RESULT(CompilerTestFile::writeText(directory.path() / "setup" / "loaded.swg", "const LoadedSetupValue = 37\n"));
    const fs::path sourcePath = directory.path() / "src" / "probe.swg";
    for (const bool rejected : {false, true})
    {
        const std::string_view source = rejected ? "#assert(LoadedSetupValue == 38) // swc-expected-error {{sema_err_compiler_assert}}\n" : "#assert(LoadedSetupValue == 37)\n";
        SWC_RESULT(CompilerTestFile::writeText(sourcePath, source));

        CommandLine command;
        command.silent               = true;
        command.devStopDiagnostics   = false;
        char              arg0[]     = "swc.dm";
        char              arg1[]     = "sema";
        char              arg2[]     = "--module";
        std::string       modulePath = directory.path().string();
        char              arg4[]     = "--num-cores";
        char              arg5[]     = "1";
        char*             argv[]     = {arg0, arg1, arg2, modulePath.data(), arg4, arg5};
        CommandLineParser parser(const_cast<Global&>(ctx.global()), command);
        SWC_RESULT(parser.parse(std::size(argv), argv));
        command.sourceDrivenTest = true;

        // Module selection and setup do not depend on process-launch timing. Exercise the same
        // driver directly; the rejected source must produce its exact expected diagnostic.
        const uint64_t   errorsBefore = Stats::getNumErrors();
        CompilerInstance compiler(ctx.global(), command);
        const ExitCode   exitCode = compiler.run();
        const uint64_t   errors   = Stats::getNumErrors();
        Stats::get().numErrors.store(errorsBefore, std::memory_order_relaxed);
        if (exitCode != ExitCode::Success || errors || compiler.hasErrorDiagnostic() != rejected)
            return Result::Error;

        SourceFile* probe = nullptr;
        for (SourceFile* file : compiler.files())
        {
            if (FileSystem::pathEquals(file->path(), sourcePath))
                probe = file;
        }
        if (!probe || probe->hasError() != rejected)
            return Result::Error;
        if (rejected && probe->unitTest().hasUntouchedErrorDirectiveInLineRange(1, 1, "sema_err_compiler_assert"))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_ModuleFilePreservesExplicitInputs)
{
    NewCommandTestDirectory directory("ModuleFileExplicitInputs");
    SWC_RESULT(CompilerTestFile::writeText(directory.path() / "custom.swg", ""));
    SWC_RESULT(CompilerTestFile::writeText(directory.path() / "selected.swg", "const Selected = 1\n"));
    SWC_RESULT(CompilerTestFile::writeText(directory.path() / "src" / "excluded.swg", "#assert(false)\n"));

    CommandLine parserCmdLine;
    parserCmdLine.silent   = true;
    char        arg0[]     = "swc.dm";
    char        arg1[]     = "sema";
    char        arg2[]     = "--module-file";
    std::string moduleFile = (directory.path() / "custom.swg").string();
    char        arg4[]     = "--file";
    char        arg5[]     = "selected.swg";
    char*       argv[]     = {arg0, arg1, arg2, moduleFile.data(), arg4, arg5};

    CommandLineParser parser(const_cast<Global&>(ctx.global()), parserCmdLine);
    SWC_RESULT(parser.parse(std::size(argv), argv));
    if (!FileSystem::pathEquals(parserCmdLine.moduleFilePath, directory.path() / "custom.swg"))
        return Result::Error;
    if (!parserCmdLine.directories.empty() || parserCmdLine.files.size() != 1)
        return Result::Error;
    if (!FileSystem::pathEquals(*parserCmdLine.files.begin(), directory.path() / "selected.swg"))
        return Result::Error;
}
SWC_TEST_END()

// A module's 'tests' folder joins its sources only for the commands that read tests, and the
// data folders inside it are never sources.
SWC_FILESYSTEM_TEST_BEGIN(Compiler_ModuleDirectoryReadsTestsOnlyForTestCommands)
{
    NewCommandTestDirectory directory("ModuleDirectoryTests");
    SWC_RESULT(CompilerTestFile::writeText(directory.path() / "module.swg", ""));
    SWC_RESULT(CompilerTestFile::writeText(directory.path() / "src" / "main.swg", "const Shipped = 1\n"));
    SWC_RESULT(CompilerTestFile::writeText(directory.path() / "tests" / "cases" / "case.swg", "#assert(Shipped == 1)\n"));
    SWC_RESULT(CompilerTestFile::writeText(directory.path() / "tests" / "fixtures" / "swg" / "input.swg", "#assert(false)\n"));
    SWC_RESULT(CompilerTestFile::writeText(directory.path() / "tests" / "goldens" / "probe.swg", "#assert(false)\n"));

    const fs::path sourceDir = directory.path() / "src";
    const fs::path testDir   = directory.path() / "tests";
    for (const std::string_view commandName : {"sema", "build", "doc", "test", "format", "syntax"})
    {
        CommandLine command;
        command.silent             = true;
        command.devStopDiagnostics = false;
        char              arg0[]   = "swc.dm";
        std::string       arg1(commandName);
        char              arg2[]     = "--module";
        std::string       modulePath = directory.path().string();
        char              arg4[]     = "--num-cores";
        char              arg5[]     = "1";
        char*             argv[]     = {arg0, arg1.data(), arg2, modulePath.data(), arg4, arg5};
        CommandLineParser parser(const_cast<Global&>(ctx.global()), command);
        SWC_RESULT(parser.parse(std::size(argv), argv));

        const bool readsTests = commandName == "test" || commandName == "format" || commandName == "syntax";
        bool       hasSources = false;
        bool       hasTests   = false;
        for (const fs::path& folder : command.directories)
        {
            hasSources |= FileSystem::pathEquals(folder, sourceDir);
            hasTests |= FileSystem::pathEquals(folder, testDir);
        }
        if (!hasSources || hasTests != readsTests || command.directories.size() != (readsTests ? 2u : 1u))
            return Result::Error;
        if (commandName != "syntax")
            continue;

        // Parsing reads the whole module, which shows what the test folder contributes.
        CompilerInstance compiler(ctx.global(), command);
        if (compiler.run() != ExitCode::Success)
            return Result::Error;
        bool hasCase = false;
        for (const SourceFile* file : compiler.files())
        {
            const fs::path relative = file->path().lexically_relative(testDir);
            if (relative.empty() || *relative.begin() == "..")
                continue;
            if (FileSystem::pathEquals(file->path(), testDir / "cases" / "case.swg"))
                hasCase = true;
            else
                return Result::Error;
        }
        if (!hasCase)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_CleanModuleDoesNotRequireSetupFile)
{
    NewCommandTestDirectory directory("CleanModuleWithoutSetup");
    std::error_code         ec;
    fs::create_directories(directory.path(), ec);
    if (ec)
        return Result::Error;

    CommandLine parserCmdLine;
    parserCmdLine.silent = true;
    char        arg0[]   = "swc.dm";
    char        arg1[]   = "clean";
    char        arg2[]   = "--module";
    std::string module   = directory.path().string();
    char*       argv[]   = {arg0, arg1, arg2, module.data()};

    CommandLineParser parser(const_cast<Global&>(ctx.global()), parserCmdLine);
    SWC_RESULT(parser.parse(std::size(argv), argv));
    if (!FileSystem::pathEquals(parserCmdLine.modulePath, directory.path()))
        return Result::Error;
    if (!parserCmdLine.moduleFilePath.empty() || !parserCmdLine.directories.empty())
        return Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_CleanRejectsWorkspaceModulePaths)
{
    NewCommandTestDirectory directory("CleanRejectsWorkspaceModulePaths");
    std::error_code         ec;
    fs::create_directories(directory.path(), ec);
    if (ec)
        return Result::Error;

    for (const std::string_view moduleName : {"/tmp", "../tmp"})
    {
        CommandLine parserCmdLine;
        parserCmdLine.silent  = true;
        char        arg0[]    = "swc.dm";
        char        arg1[]    = "clean";
        char        arg2[]    = "--workspace";
        std::string workspace = directory.path().string();
        char        arg4[]    = "--workspace-module";
        std::string module(moduleName);
        char*       argv[] = {arg0, arg1, arg2, workspace.data(), arg4, module.data()};

        const uint64_t    errorsBefore = Stats::getNumErrors();
        CommandLineParser parser(const_cast<Global&>(ctx.global()), parserCmdLine);
        const Result      result = parser.parse(std::size(argv), argv);
        Stats::get().numErrors.store(errorsBefore, std::memory_order_relaxed);
        if (result != Result::Error)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
