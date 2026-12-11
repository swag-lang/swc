#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Main/ExitCodes.h"
#include "Support/Os/Os.h"
#include "Unittest/Compiler/CompilerTestFile.h"
#include "Unittest/Unittest.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    class RemarksWorkspace
    {
    public:
        explicit RemarksWorkspace(const std::string_view fixture)
        {
            path = (Os::getTemporaryPath() / "swc_unittest" / "optimizer_remarks" / fixture / std::format("p{}", Os::currentProcessId())).lexically_normal();
            std::error_code ec;
            fs::remove_all(path, ec);
        }

        ~RemarksWorkspace()
        {
            std::error_code ec;
            fs::remove_all(path, ec);
        }

        fs::path path;
    };

    std::vector<std::string> remarkLines(const std::string& output)
    {
        std::istringstream       input(output);
        std::vector<std::string> result;
        for (std::string line; std::getline(input, line);)
        {
            if (line.contains(": note: optimization '"))
                result.push_back(std::move(line));
        }
        return result;
    }

    constexpr std::string_view MODULE = R"SWAG(#run
{
    with let cfg = unwrap Swag.compiler().getBuildCfg()
    {
        .moduleNamespace = "RemarksFixture"

        .backend.optimizer.vectorization.maxTreeDepth = 1
    }
}
)SWAG";
    constexpr std::string_view SOURCE = R"SWAG(#global private

namespace Decisions
{
    #[Swag.NoInline]
    func remarkApplied(values: *[8] u32)
    {
        (deref values)[4] = (deref values)[0] + 1
        (deref values)[5] = (deref values)[1] + 1
        (deref values)[6] = (deref values)[2] + 1
        (deref values)[7] = (deref values)[3] + 1
    }

    #[Swag.NoInline]
    func remarkOverlapping(output: [*] u32, input: [*] u32)
    {
        output[0] = input[0] + 7
        output[1] = input[1] + 7
        output[2] = input[2] + 7
        output[3] = input[3] + 7
    }

    #[Swag.NoInline]
    func remarkLimited(values: *[8] f32)
    {
        (deref values)[4] = Swag.sqrt(Swag.sqrt((deref values)[0]))
        (deref values)[5] = Swag.sqrt(Swag.sqrt((deref values)[1]))
        (deref values)[6] = Swag.sqrt(Swag.sqrt((deref values)[2]))
        (deref values)[7] = Swag.sqrt(Swag.sqrt((deref values)[3]))
    }

    #[Swag.NoInline]
    func remarkCopy(values: *[8] u32)
    {
        (deref values)[4] = (deref values)[0]
        (deref values)[5] = (deref values)[1]
        (deref values)[6] = (deref values)[2]
        (deref values)[7] = (deref values)[3]
    }
}

#main
{
    var packed: [8] u32 = [1, 2, 3, 4, 0, 0, 0, 0]
    Decisions.remarkApplied(ref packed)
    Swag.require(packed == [1, 2, 3, 4, 2, 3, 4, 5])

    var overlapping: [5] u32 = [1, 2, 3, 4, 5]
    Decisions.remarkOverlapping(cast([*] u32, ref overlapping[1]), cast([*] u32, ref overlapping[0]))
    Swag.require(overlapping == [1, 8, 15, 22, 29])

    var limited: [8] f32 = [16, 81, 256, 625, 0, 0, 0, 0]
    Decisions.remarkLimited(ref limited)
    Swag.require(limited == [16, 81, 256, 625, 2, 3, 4, 5])

    var copied: [8] u32 = [1, 2, 3, 4, 0, 0, 0, 0]
    Decisions.remarkCopy(ref copied)
    Swag.require(copied == [1, 2, 3, 4, 1, 2, 3, 4])
}
)SWAG";
    Result                     runRemarkCommand(std::string& output, const fs::path& cwd, std::span<const Utf8> arguments, const ExitCode expectedExit = ExitCode::Success)
    {
        output.clear();
        const Os::ProcessRunOptions options{.capturedOutput = &output, .forwardOutput = false};
        uint32_t                    exitCode = UINT32_MAX;
        if (Os::runProcess(exitCode, Os::getExeFullName(), arguments, cwd, &options) == Os::ProcessRunResult::Ok && exitCode == static_cast<uint32_t>(expectedExit))
        {
            const size_t           lastLineEnd   = output.find_last_not_of("\r\n");
            const size_t           lastLineBreak = output.rfind('\n', lastLineEnd);
            const std::string_view lastLine      = std::string_view(output).substr(lastLineBreak == std::string::npos ? 0 : lastLineBreak + 1);
            if (expectedExit != ExitCode::Success || lastLine.starts_with("command ok: "))
                return Result::Continue;
        }
        std::println(stderr, "optimizer remarks command failed:\n{}", output);
        return Result::Error;
    }

}

SWC_FILESYSTEM_TEST_BEGIN(Compiler_OptimizerRemarksExplainSlpDecisions)
{
    const RemarksWorkspace workspace("slp");
    const fs::path         module = workspace.path / "modules" / "remarks";
    SWC_RESULT(CompilerTestFile::writeText(module / "module.swg", MODULE));
    SWC_RESULT(CompilerTestFile::writeText(module / "src" / "main.swg", SOURCE));

    std::string       output;
    std::vector<Utf8> arguments = {"build", "--workspace", Utf8(workspace.path), "--workspace-module", "remarks", "-bc", "release", "--num-cores", "1"};
    SWC_RESULT(runRemarkCommand(output, workspace.path, arguments));
    if (!remarkLines(output).empty())
        return Result::Error;

    const size_t workerArgument = arguments.size() - 1;
    arguments.emplace_back("--optimizer-remarks");
    arguments.emplace_back("remark*:slp-vectorize");
    SWC_RESULT(runRemarkCommand(output, workspace.path, arguments));
    const auto singleWorker = remarkLines(output);

    arguments[workerArgument] = std::to_string(Unittest::compilerWorkerCount(ctx));
    SWC_RESULT(runRemarkCommand(output, workspace.path, arguments));
    if (singleWorker != remarkLines(output) || output.contains("module up-to-date: remarks"))
    {
        std::println(stderr, "workspace optimization remarks varied with the worker count:\n{}", output);
        return Result::Error;
    }

    constexpr std::string_view expected[] = {
        "optimization 'slp-vectorize' applied in 'Decisions.remarkApplied': packed 4 contiguous stores",
        "optimization 'slp-vectorize' legality in 'Decisions.remarkOverlapping': memory roots may overlap",
        "optimization 'slp-vectorize' budget in 'Decisions.remarkLimited': tree depth 2 exceeds 1",
        "optimization 'slp-vectorize' profitability in 'Decisions.remarkCopy': packing needs lane arithmetic or stores of zero",
    };
    for (const auto text : expected)
    {
        if (std::ranges::none_of(singleWorker, [text](const std::string& line) { return line.contains("main.swg:") && line.contains(text); }))
        {
            std::println(stderr, "workspace optimization remark is missing:\n{}\n{}", text, output);
            return Result::Error;
        }
    }

    arguments.back() = "Decisions.remarkApplied";
    SWC_RESULT(runRemarkCommand(output, workspace.path, arguments));
    const auto applied = remarkLines(output);
    if (applied.empty() || std::ranges::any_of(applied, [](const std::string& line) { return !line.contains("'Decisions.remarkApplied'"); }))
        return Result::Error;

    arguments.back() = ":slp-vectorize";
    SWC_RESULT(runRemarkCommand(output, workspace.path, arguments, ExitCode::ErrorCmdLine));
    if (!output.contains("cmd_err_optimizer_remarks_value"))
        return Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_OptimizerRemarksExplainInliningDecisions)
{
    const RemarksWorkspace workspace("inlining");
    const fs::path         provider = workspace.path / "modules" / "provider";
    const fs::path         consumer = workspace.path / "modules" / "remarks";
    SWC_RESULT(CompilerTestFile::writeText(provider / "module.swg", R"SWAG(#run
{
    with let cfg = unwrap Swag.compiler().getBuildCfg()
    {
        .moduleNamespace = "Provider"
        .backendKind = .StaticLibrary
    }
}
)SWAG"));
    SWC_RESULT(CompilerTestFile::writeText(provider / "src" / "provider.swg", R"SWAG(#[Swag.Inline]
public func addFour(value: s32)->s32 => value + 4
)SWAG"));
    SWC_RESULT(CompilerTestFile::writeText(consumer / "module.swg", R"SWAG(#import("provider")
#run
{
    with let cfg = unwrap Swag.compiler().getBuildCfg()
    {
        .moduleNamespace = "RemarksFixture"
        .backendKind = .Executable
    }
}
)SWAG"));
    SWC_RESULT(CompilerTestFile::writeText(consumer / "src" / "main.swg", R"SWAG(#global private

namespace Decisions
{
    #[Swag.Inline]
    func byMove(value: #move s32)->s32 => value + 1

    #[Swag.NoInline]
    func inlineDecisions(value: s32)->s32
    {
        var source = value
        let extended = Provider.addFour(source)
        let moved = byMove(source)
        return extended + moved
    }
}

#main
{
    let input = cast(s32, Swag.args().count)
    Swag.require(Decisions.inlineDecisions(input) == input * 2 + 5)
}
)SWAG"));

    std::string       output;
    std::vector<Utf8> arguments = {"run", "--workspace", Utf8(workspace.path), "--workspace-module", "remarks", "-bc", "release", "--optimizer-remarks", "inlineDecisions:inlining", "--num-cores", "1"};
    SWC_RESULT(runRemarkCommand(output, workspace.path, arguments));
    const auto remarks = remarkLines(output);
    if (remarks.size() != 2 || !remarks[0].contains("main.swg:12:") ||
        !remarks[0].contains("note: optimization 'inlining' applied in 'Decisions.inlineDecisions': inlined 'Provider.addFour' by explicit request from '") ||
        !remarks[0].contains("provider.swg'") || !remarks[1].contains("main.swg:13:") ||
        !remarks[1].contains("note: optimization 'inlining' legality in 'Decisions.inlineDecisions': call to 'Decisions.byMove' needs a temporary to copy a '#move' argument"))
    {
        std::println(stderr, "workspace inlining remark is missing:\n{}", output);
        return Result::Error;
    }

    arguments.back() = std::to_string(Unittest::compilerWorkerCount(ctx));
    SWC_RESULT(runRemarkCommand(output, workspace.path, arguments));
    if (remarks != remarkLines(output))
    {
        std::println(stderr, "workspace inlining remarks varied with the worker count:\n{}", output);
        return Result::Error;
    }
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
