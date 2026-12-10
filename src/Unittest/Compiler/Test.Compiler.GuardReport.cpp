#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/Micro/MicroGuardReport.h"
#include "Backend/RuntimeName.h"
#include "Support/Os/Os.h"
#include "Unittest/Compiler/CompilerTestFile.h"
#include "Unittest/Unittest.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr std::string_view K_HOST_OS_ARGUMENT = hostTargetOs() == Runtime::TargetOs::Windows ? "windows" : "linux";

    // 'readAt' indexes with a value nothing bounds, so its guard stays. 'sumAll' indexes a fixed
    // array with its own loop counter, which the compiler proves. Each function turns its own
    // guard on, so the outcome does not depend on the build configuration. A struct received by
    // value registers a borrow that only a callee able to write can observe: 'half' is pure, so
    // 'viaPure' registers nothing, while 'bump' writes a global and 'viaWriter' keeps its borrow.
    // At a call, nothing can write a constant, so 'viaConstant' registers no borrow. 'make'
    // returns a local it never exposes, so its result is storage only 'viaResult' names, while
    // 'makePublished' hands the address of its result out and 'viaPublished' keeps the borrow.
    // 'viaLocal' registers none either: its local is named by this function alone; 'viaExposed'
    // hands the address of its local out first.
    // A parameter read before the callee writes anything needs no borrow either, so 'storeGlobal'
    // and 'consume' write first.
    // A callee whose body writes nothing its caller can see has no borrow to violate, whatever
    // it receives: 'sumGlobal' only reads and assigns its own locals, so neither the call that
    // passes it a global nor its own entry registers a borrow, and the same holds through the
    // function 'sumVia' that only calls it. 'storeGlobal' writes a global, so it keeps its entry
    // borrow and the call of 'viaStorer' keeps the call-site borrow; 'sumThroughPointer' writes
    // through a pointer, and 'viaPointerWriter' keeps its borrow.
    constexpr std::string_view GUARD_REPORT_SOURCE = R"(#global private

#[Swag.Safety(.BoundCheck, true)]
func readAt(values: [..] const s32, index: u64)->s32 => values[index]

#[Swag.Safety(.BoundCheck, true)]
func sumAll(values: [4] s32)->s32
{
    var total = 0
    for i in 4
    {
        total += values[i]
    }

    return total
}

#[Swag.Safety(.Overflow, true)]
func addOne(value: s32)->s32 => value + 1

struct Quad
{
    a, b, c, d: s64
}

var counter: s64

#[Swag.NoInline]
func half(value: s64)->s64 => value / 2

#[Swag.NoInline]
func bump()
{
    counter += 1
}

#[Swag.Safety(.ValueBorrow, true)]
func viaPure(quad: Quad)->s64 => half(quad.a) + quad.d

#[Swag.Safety(.ValueBorrow, true)]
func viaWriter(quad: Quad)->s64
{
    bump()
    return quad.a + quad.d
}

#[Swag.NoInline, Swag.Safety(.ValueBorrow, false)]
func consume(quad: Quad)
{
    counter += 1
    counter += quad.a
}

#[Swag.NoInline, Swag.Safety(.ValueBorrow, false)]
func make()->Quad
{
    var result: Quad
    result.a = counter
    return result
}

#[Swag.NoInline, Swag.Safety(.ValueBorrow, false)]
func makePublished()->Quad
{
    var result: Quad
    touch(ref result)
    return result
}

#[Swag.NoInline, Swag.Safety(.ValueBorrow, true)]
func viaConstant()
{
    consume(Quad{1, 2, 3, 4})
}

#[Swag.NoInline, Swag.Safety(.ValueBorrow, true)]
func viaResult()
{
    consume(make())
}

#[Swag.NoInline, Swag.Safety(.ValueBorrow, true)]
func viaPublished()
{
    consume(makePublished())
}

#[Swag.NoInline, Swag.Safety(.ValueBorrow, true)]
func viaLocal()
{
    var quad = Quad{1, 2, 3, 4}
    quad.a = counter
    consume(quad)
}

#[Swag.NoInline, Swag.Safety(.ValueBorrow, false)]
func touch(quad: *Quad)
{
    quad.a += 1
}

#[Swag.NoInline, Swag.Safety(.ValueBorrow, true)]
func viaExposed()
{
    var quad = Quad{1, 2, 3, 4}
    touch(ref quad)
    consume(quad)
}

var globalQuad: Quad = Quad{1, 2, 3, 4}

#[Swag.NoInline, Swag.Safety(.ValueBorrow, true)]
func sumGlobal(quad: Quad)->s64
{
    var total = quad.a
    var parts: [2] s64
    parts[0] = quad.b
    parts[1] = quad.c
    for i in 2
    {
        total += parts[i]
    }

    return total + quad.d
}

#[Swag.NoInline, Swag.Safety(.ValueBorrow, true)]
func sumVia(quad: Quad)->s64 => sumGlobal(quad) + 1

#[Swag.NoInline, Swag.Safety(.ValueBorrow, true)]
func viaReader()->s64 => sumVia(globalQuad)

#[Swag.NoInline, Swag.Safety(.ValueBorrow, true)]
func pickNumber(number: s64)->s64 => number + 1

#[Swag.NoInline, Swag.Safety(.ValueBorrow, true)]
func readBeside(quad: Quad, number: s64)->s64 => quad.a + number

// A later argument that only calls a function writing nothing visible cannot meet the borrow.
#[Swag.NoInline, Swag.Safety(.ValueBorrow, true)]
func viaCallArgument()->s64 => readBeside(globalQuad, pickNumber(2))

#[Swag.NoInline, Swag.Safety(.ValueBorrow, true)]
func storeGlobal(quad: Quad)->s64
{
    counter = 1
    return counter + quad.a
}

#[Swag.NoInline, Swag.Safety(.ValueBorrow, true)]
func sumThroughPointer(quad: Quad, target: *s64)->s64
{
    deref target = quad.a
    return quad.d
}

#[Swag.NoInline, Swag.Safety(.ValueBorrow, true)]
func viaStorer()->s64 => storeGlobal(globalQuad)

#[Swag.NoInline, Swag.Safety(.ValueBorrow, true)]
func viaPointerWriter()->s64 => sumThroughPointer(globalQuad, ref counter)

#run
{
    Swag.assert(viaReader() == 11)
    Swag.assert(viaCallArgument() == 4)
    Swag.assert(viaStorer() == 2)
    Swag.assert(viaPointerWriter() == 4)
    viaConstant()
    viaResult()
    viaPublished()
    viaLocal()
    viaExposed()
    let quad = Quad{8, 2, 3, 4}
    Swag.assert(viaPure(quad) == 8)
    Swag.assert(viaWriter(quad) == 12)
    let values = [1, 2, 3, 4]
    Swag.assert(readAt(values, 2) == 3)
    Swag.assert(sumAll(values) == 10)
    Swag.assert(addOne(1) == 2)
}
)";

    struct GuardReportRun
    {
        Os::ProcessRunResult process  = Os::ProcessRunResult::StartFailed;
        uint32_t             exitCode = UINT32_MAX;
        std::string          output;
    };

    Result runGuardReport(const TaskContext& ctx, GuardReportRun& run, const fs::path& directory, std::string_view option)
    {
        const fs::path sourcePath = directory / "guard_report.swg";
        SWC_RESULT(CompilerTestFile::writeText(sourcePath, GUARD_REPORT_SOURCE));

        const std::vector<Utf8> args = {"sema", "--os", K_HOST_OS_ARGUMENT, "--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx)), "-bc", "release", "-f", Utf8(sourcePath.string()), Utf8(option)};

        Os::ProcessRunOptions options;
        options.capturedOutput = &run.output;
        options.forwardOutput  = false;
        run.process            = Os::runProcess(run.exitCode, Os::getExeFullName(), args, directory, &options);
        return Result::Continue;
    }

    bool listsGuard(std::string_view output, std::string_view guardClass, std::string_view function)
    {
        return output.find(std::format("guard[{}]: function '{}'", guardClass, function)) != std::string_view::npos;
    }
}

SWC_TEST_BEGIN(Compiler_GuardReportNamesEverySafetyClass)
{
    constexpr std::pair<Runtime::SafetyWhat, std::string_view> names[] = {
        {Runtime::SafetyWhat::BoundCheck, "bound-check"},
        {Runtime::SafetyWhat::Overflow, "overflow"},
        {Runtime::SafetyWhat::Math, "math"},
        {Runtime::SafetyWhat::DynCast, "dyn-cast"},
        {Runtime::SafetyWhat::Switch, "switch"},
        {Runtime::SafetyWhat::Bool, "bool"},
        {Runtime::SafetyWhat::NaN, "nan"},
        {Runtime::SafetyWhat::Unreachable, "unreachable"},
        {Runtime::SafetyWhat::Null, "null"},
        {Runtime::SafetyWhat::Memory, "memory"},
        {Runtime::SafetyWhat::Expect, "expect"},
        {Runtime::SafetyWhat::Lifecycle, "lifecycle"},
        {Runtime::SafetyWhat::Assert, "assert"},
        {Runtime::SafetyWhat::Assume, "assume"},
        {Runtime::SafetyWhat::ValueBorrow, "value-borrow"},
    };

    for (const auto& [what, name] : names)
    {
        if (MicroGuardReport::className(MicroGuardReport::guardClass(what)) != name)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_GuardReportListsOnlyUnprovenGuards)
{
    const fs::path  directory = (Os::getTemporaryPath() / "swc_unittest" / "guard_report" / std::format("p{}", Os::currentProcessId())).lexically_normal();
    std::error_code ec;
    fs::remove_all(directory, ec);

    Result         result = Result::Continue;
    GuardReportRun sites;
    SWC_RESULT(runGuardReport(ctx, sites, directory, "--guard-sites"));
    if (sites.process != Os::ProcessRunResult::Ok || sites.exitCode != 0 ||
        !listsGuard(sites.output, "bound-check", "readAt") ||
        !listsGuard(sites.output, "overflow", "addOne") ||
        listsGuard(sites.output, "bound-check", "sumAll") ||
        !listsGuard(sites.output, "value-borrow", "viaWriter") ||
        listsGuard(sites.output, "value-borrow", "viaPure") ||
        !listsGuard(sites.output, "value-borrow", "viaExposed") ||
        !listsGuard(sites.output, "value-borrow", "viaPublished") ||
        listsGuard(sites.output, "value-borrow", "viaResult") ||
        listsGuard(sites.output, "value-borrow", "viaLocal") ||
        listsGuard(sites.output, "value-borrow", "viaConstant") ||
        listsGuard(sites.output, "value-borrow", "sumGlobal") ||
        listsGuard(sites.output, "value-borrow", "sumVia") ||
        listsGuard(sites.output, "value-borrow", "viaReader") ||
        listsGuard(sites.output, "value-borrow", "viaCallArgument") ||
        !listsGuard(sites.output, "value-borrow", "storeGlobal") ||
        !listsGuard(sites.output, "value-borrow", "viaStorer") ||
        !listsGuard(sites.output, "value-borrow", "sumThroughPointer") ||
        !listsGuard(sites.output, "value-borrow", "viaPointerWriter") ||
        sites.output.find("guard_report.swg:4:") == std::string::npos ||
        sites.output.find("Runtime guards:") == std::string::npos)
    {
        std::println(stderr, "[guard sites] {}", sites.output);
        result = Result::Error;
    }

    // The totals alone name no site.
    GuardReportRun totals;
    SWC_RESULT(runGuardReport(ctx, totals, directory, "--guard-report"));
    if (result == Result::Continue &&
        (totals.process != Os::ProcessRunResult::Ok || totals.exitCode != 0 ||
         totals.output.find("guard[") != std::string::npos ||
         totals.output.find("  bound-check: ") == std::string::npos ||
         totals.output.find("  overflow: ") == std::string::npos ||
         totals.output.find("  value-borrow: ") == std::string::npos))
    {
        std::println(stderr, "[guard report] {}", totals.output);
        result = Result::Error;
    }

    fs::remove_all(directory, ec);
    return result;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
