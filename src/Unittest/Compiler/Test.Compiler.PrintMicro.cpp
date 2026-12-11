#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPrinter.h"
#include "Backend/RuntimeName.h"
#include "Support/Os/Os.h"
#include "Unittest/Compiler/CompilerTestFile.h"
#include "Unittest/Unittest.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr std::string_view K_HOST_OS_ARGUMENT = hostTargetOs() == Runtime::TargetOs::Windows ? "windows" : "linux";

    constexpr std::string_view PRINT_MICRO_SOURCE = R"(#global private
func addOne(value: s32)->s32 => value + 1
func subOne(value: s32)->s32 => value - 1
namespace Inner { func addTwo(value: s32)->s32 => value + 2 }

#run
{
    Swag.assert(addOne(1) == 2)
    Swag.assert(subOne(1) == 0)
    Swag.assert(Inner.addTwo(1) == 3)
}
)";

    struct PrintMicroRun
    {
        Os::ProcessRunResult process  = Os::ProcessRunResult::StartFailed;
        uint32_t             exitCode = UINT32_MAX;
        std::string          output;
    };

    Result runPrintMicro(const TaskContext& ctx, PrintMicroRun& run, const fs::path& directory, std::string_view source, std::string_view buildCfg, std::span<const std::string_view> requests)
    {
        const fs::path sourcePath = directory / "print_micro.swg";
        SWC_RESULT(CompilerTestFile::writeText(sourcePath, source));

        std::vector<Utf8> args = {"sema", "--os", K_HOST_OS_ARGUMENT, "--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx)), "-f", Utf8(sourcePath.string())};
        if (!buildCfg.empty())
        {
            args.emplace_back("-bc");
            args.emplace_back(buildCfg);
        }
        for (const std::string_view request : requests)
        {
            args.emplace_back("--print-micro");
            args.emplace_back(request);
        }

        Os::ProcessRunOptions options;
        options.capturedOutput = &run.output;
        options.forwardOutput  = false;
        run.process            = Os::runProcess(run.exitCode, Os::getExeFullName(), args, directory, &options);
        return Result::Continue;
    }

    // Each listing names its function, fully scoped, on a header line of its own.
    size_t countListings(std::string_view output, std::string_view scopedName)
    {
        constexpr std::string_view HEADER = "function : ";
        size_t                     count  = 0;
        for (size_t pos = output.find(HEADER); pos != std::string_view::npos; pos = output.find(HEADER, pos + HEADER.size()))
        {
            const size_t start = pos + HEADER.size();
            const size_t end   = output.find_first_of("\r\n", start);
            if (output.substr(start, end == std::string_view::npos ? std::string_view::npos : end - start) == scopedName)
                count++;
        }

        return count;
    }

    // Where the listing of one function starts. The whole header line must name it: listings
    // come in no fixed order, and a name can be the prefix of another one listed before it.
    size_t findListingHeader(std::string_view output, std::string_view scopedName)
    {
        const std::string headerText = std::format("function : {}", scopedName);
        for (size_t header = output.find(headerText); header != std::string_view::npos; header = output.find(headerText, header + headerText.size()))
        {
            const size_t end = header + headerText.size();
            if (end == output.size() || output[end] == '\r' || output[end] == '\n')
                return header;
        }

        return std::string_view::npos;
    }

    // How many times 'needle' occurs in the listing of one function, or SIZE_MAX when the
    // output lists no such function.
    size_t occurrencesInListing(std::string_view output, std::string_view scopedName, std::string_view needle)
    {
        const size_t header = findListingHeader(output, scopedName);
        if (header == std::string_view::npos)
            return SIZE_MAX;
        const size_t           next    = output.find("[micro]", header);
        const std::string_view listing = output.substr(header, next == std::string_view::npos ? std::string_view::npos : next - header);
        size_t                 count   = 0;
        for (size_t pos = listing.find(needle); pos != std::string_view::npos; pos = listing.find(needle, pos + 1))
            count++;
        return count;
    }

    // One parsed line of a listing: "NNN LLL <mnemonic and operands> | <comment>". A label line
    // has an id and no mnemonic.
    struct ListingLine
    {
        std::string_view id;
        std::string_view body;
    };

    bool isListingNumber(std::string_view text)
    {
        return text.size() == 3 && std::ranges::all_of(text, [](const char c) { return c >= '0' && c <= '9'; });
    }

    std::vector<ListingLine> parseListing(std::string_view listing)
    {
        std::vector<ListingLine> lines;
        for (size_t pos = 0; pos < listing.size();)
        {
            const size_t           end  = listing.find('\n', pos);
            const std::string_view line = listing.substr(pos, end == std::string_view::npos ? std::string_view::npos : end - pos);
            pos                         = end == std::string_view::npos ? listing.size() : end + 1;
            if (line.size() < 7 || line[3] != ' ' || !isListingNumber(line.substr(0, 3)) || !isListingNumber(line.substr(4, 3)))
                continue;

            std::string_view body = line.substr(7);
            if (const size_t comment = body.find('|'); comment != std::string_view::npos)
                body = body.substr(0, comment);
            while (!body.empty() && body.front() == ' ')
                body.remove_prefix(1);
            while (!body.empty() && (body.back() == ' ' || body.back() == '\r'))
                body.remove_suffix(1);
            lines.push_back({line.substr(4, 3), body});
        }

        return lines;
    }

    // The loops of one function's listing: the lines between a label and the conditional jump
    // back to it. Counts reads through a plain base-plus-offset memory operand in each body; an
    // element access uses the indexed addressing form and is not counted.
    struct ListingLoop
    {
        bool   found       = false;
        size_t memoryReads = 0;
    };

    ListingLoop loopOfListing(std::string_view output, std::string_view scopedName)
    {
        ListingLoop  loop;
        const size_t header = findListingHeader(output, scopedName);
        if (header == std::string_view::npos)
            return loop;
        const size_t                   next  = output.find("[micro]", header);
        const std::vector<ListingLine> lines = parseListing(output.substr(header, next == std::string_view::npos ? std::string_view::npos : next - header));

        for (size_t backEdge = 0; backEdge < lines.size(); backEdge++)
        {
            const std::string_view body = lines[backEdge].body;
            if (!body.starts_with("jump_cond"))
                continue;
            const std::string_view target = body.substr(body.rfind(' ') + 1);
            size_t                 head   = 0;
            while (head < backEdge && !(lines[head].body.empty() && lines[head].id == target))
                head++;
            if (head == backEdge)
                continue;

            loop.found = true;
            for (size_t i = head + 1; i < backEdge; i++)
            {
                if (lines[i].body.starts_with("load_reg_mem") || lines[i].body.starts_with("op_binary_reg_mem"))
                    loop.memoryReads++;
            }
        }

        return loop;
    }
}

SWC_TEST_BEGIN(Compiler_PrintMicroShowsIndexedExtensions)
{
    for (const bool isSigned : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadAmcRegMem(MicroReg::virtualIntReg(0), MicroOpBits::B64, MicroReg::virtualIntReg(1), MicroReg::virtualIntReg(2), 4, 32, MicroOpBits::B8);
        auto* inst        = builder.instructions().ptr(builder.instructions().lastInstructionRef());
        inst->op          = isSigned ? MicroInstrOpcode::LoadSignedExtAmcRegMem : MicroInstrOpcode::LoadZeroExtAmcRegMem;
        inst->numOperands = 7;

        const Utf8 listing = MicroPrinter::format(ctx, builder.instructions(), builder.operands());
        if (listing.find("operand(s)") != Utf8::npos || listing.find(isSigned ? "sign_extend" : "zero_extend") == Utf8::npos)
            return Result::Error;
        for (const auto token : {"[", "0x4", "0x20", "b64", "b8"})
        {
            if (listing.find(token) == Utf8::npos)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Compiler_PrintMicroShowsThreeAddressImmediateOperands)
{
    MicroBuilder builder(ctx);
    builder.emitOpBinaryRegRegImm(MicroReg::virtualIntReg(0), MicroReg::virtualIntReg(1), ApInt(0x12345, 64), MicroOp::MultiplySigned, MicroOpBits::B64);
    const Utf8 listing = MicroPrinter::format(ctx, builder.instructions(), builder.operands());
    if (listing.find("operand(s)") != Utf8::npos || listing.find("0x12345") == Utf8::npos || listing.find("b64") == Utf8::npos)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_PrintMicroSelectsFunctionsFromTheCommandLine)
{
    const fs::path  directory = (Os::getTemporaryPath() / "swc_unittest" / "print_micro" / std::format("p{}", Os::currentProcessId())).lexically_normal();
    std::error_code ec;
    fs::remove_all(directory, ec);

    struct Case
    {
        std::vector<std::string_view> requests;
        size_t                        addOneListings = 0;
        size_t                        subOneListings = 0;
        size_t                        addTwoListings = 0;
        std::string_view              stage;
    };

    const Case cases[] = {
        {{"addOne"}, 1, 0, 0, "pre-emit"},
        {{"Inner.addTwo"}, 0, 0, 1, "pre-emit"},
        {{"addTwo"}, 0, 0, 1, "pre-emit"},
        {{"nner.addTwo"}, 0, 0, 0, {}},
        {{"*One"}, 1, 1, 0, "pre-emit"},
        {{"add*"}, 1, 0, 1, "pre-emit"},
        {{"subOne:post-emit"}, 0, 1, 0, "post-emit"},
        {{"addOne", "addOne:post-emit"}, 2, 0, 0, "post-emit"},
        {{"missing"}, 0, 0, 0, {}},
    };

    Result result = Result::Continue;
    for (const Case& test : cases)
    {
        PrintMicroRun run;
        SWC_RESULT(runPrintMicro(ctx, run, directory, PRINT_MICRO_SOURCE, {}, test.requests));
        if (run.process != Os::ProcessRunResult::Ok || run.exitCode != 0 ||
            countListings(run.output, "addOne") != test.addOneListings ||
            countListings(run.output, "subOne") != test.subOneListings ||
            countListings(run.output, "Inner.addTwo") != test.addTwoListings ||
            (!test.stage.empty() && run.output.find(test.stage) == std::string::npos))
        {
            std::println(stderr, "[print micro {}] {}", test.requests.front(), run.output);
            result = Result::Error;
            break;
        }
    }

    for (const std::string_view invalid : {std::string_view{":pre-emit"}, std::string_view{"addOne:emit"}})
    {
        if (result != Result::Continue)
            break;

        PrintMicroRun          run;
        const std::string_view request[] = {invalid};
        SWC_RESULT(runPrintMicro(ctx, run, directory, PRINT_MICRO_SOURCE, {}, request));
        if (run.process != Os::ProcessRunResult::Ok || run.exitCode == 0 ||
            run.output.find("argument '--print-micro' does not accept value") == std::string::npos)
        {
            std::println(stderr, "[print micro {}] {}", invalid, run.output);
            result = Result::Error;
        }
    }

    fs::remove_all(directory, ec);
    if (result != Result::Continue)
        return result;
}
SWC_TEST_END()

// A library lowers only what it exports and reaches, yet a listing asked for by the attribute or
// by the command line names a function the user wants to see, reached or not.
SWC_FILESYSTEM_TEST_BEGIN(Compiler_PrintMicroListsUnreachedLibraryFunctions)
{
    constexpr std::string_view SOURCE = R"(#global internal
#[Swag.PrintMicro]
func listedByAttribute()->u32 => 17
func listedByCommandLine()->u32 => 19
func neverListed()->u32 => 29
public func exported()->u32 => 23
)";

    const fs::path  directory = (Os::getTemporaryPath() / "swc_unittest" / "print_micro_library" / std::format("p{}", Os::currentProcessId())).lexically_normal();
    std::error_code ec;
    fs::remove_all(directory, ec);
    const fs::path source = directory / "print_micro_library.swg";
    SWC_RESULT(CompilerTestFile::writeText(source, SOURCE));

    const std::vector<Utf8> args = {"build", "--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx)), "--artifact-kind", "static-library",
                                    "--out-dir", Utf8((directory / "out").string()), "--work-dir", Utf8((directory / "work").string()),
                                    "-f", Utf8(source.string()), "--print-micro", "listedByCommandLine"};
    PrintMicroRun           run;
    Os::ProcessRunOptions   options;
    options.capturedOutput = &run.output;
    options.forwardOutput  = false;
    run.process            = Os::runProcess(run.exitCode, Os::getExeFullName(), args, directory, &options);

    // A built library scopes its functions under the module name.
    const auto listings = [&](std::string_view name) {
        constexpr std::string_view HEADER = "function : ";
        const std::string_view     output = run.output;
        size_t                     count  = 0;
        for (size_t pos = output.find(HEADER); pos != std::string_view::npos; pos = output.find(HEADER, pos + HEADER.size()))
        {
            const size_t           start   = pos + HEADER.size();
            const size_t           end     = output.find_first_of("\r\n", start);
            const std::string_view listed  = output.substr(start, end == std::string_view::npos ? std::string_view::npos : end - start);
            const size_t           dot     = listed.rfind('.');
            const std::string_view unscope = dot == std::string_view::npos ? listed : listed.substr(dot + 1);
            if (unscope == name)
                count++;
        }

        return count;
    };

    Result result = Result::Continue;
    if (run.process != Os::ProcessRunResult::Ok || run.exitCode != 0 ||
        listings("listedByAttribute") != 1 || listings("listedByCommandLine") != 1 || listings("neverListed") != 0)
    {
        std::println(stderr, "[print micro library] {}", run.output);
        result = Result::Error;
    }

    fs::remove_all(directory, ec);
    if (result != Result::Continue)
        return result;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_PrintMicroElidesProvenArrayLoopBoundChecks)
{
    constexpr std::string_view SOURCE = R"(#global private
#[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
func fillExactly()->u32
{
    var values: [256] u32
    for index in values.count {
        values[index] = 1
    }
    return values[255]
}

#[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
func fillDynamic(count: u64)->u32
{
    var values: [4] u32
    for index in count {
        values[index] = 1
    }
    return values[0]
}

#[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
func fillRangeExactly()->u32
{
    var values: [4] u32
    for index in 0 until 4 {
        values[index] = 1
    }
    return values[3]
}

#[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
func fillRangeInclusive()->u32
{
    var values: [4] u32
    for index in 1 to 3 {
        values[index] = 1
    }
    return values[3]
}

#[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
func fillRangeDynamic(lower: s32)->u32
{
    var values: [4] u32
    for index in lower until 4 {
        values[index] = 1
    }
    return values[3]
}

#[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
func fillRangeUnsigned(lower: u32)->u32
{
    var values: [4] u32
    for index in lower until 4 {
        values[index] = 1
    }
    return values[3]
}

#[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
func fillRangeByteUpper(lower: u8, upper: u8)->u32
{
    var values: [255] u32
    for index in lower until upper {
        values[index] = 1
    }
    return values[254]
}

#[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
func fillRangeByteUpperShort(upper: u8)->u32
{
    var values: [254] u32
    for index in 0_u8 until upper {
        values[index] = 1
    }
    return values[0]
}

#[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
func fillRangeByteUpperInclusive(upper: u8)->u32
{
    var values: [255] u32
    for index in 0_u8 to upper {
        values[index] = 1
    }
    return values[0]
}

#[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
func fillRangeByteUpperInclusiveWide(upper: u8)->u32
{
    var values: [256] u32
    for index in 0_u8 to upper {
        values[index] = 1
    }
    return values[254]
}

#[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
func fillRangeOverlong()->u32
{
    var values: [4] u32
    for index in 0 to 4 {
        values[index] = 1
    }
    return values[0]
}

#[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
func fillRangeNegative()->u32
{
    var values: [4] u32
    for index in -1 until 3 {
        values[index] = 1
    }
    return values[0]
}

#[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
func fillRangeMutable()->u32
{
    var values: [4] u32
    for index in 0 until 4
    {
        index = 4
        values[index] = 1
    }
    return values[0]
}

#run
{
    // Request code for faulting functions without executing their out-of-bounds writes.
    let overlong = ref fillRangeOverlong
    let negative = ref fillRangeNegative
    let mutated = ref fillRangeMutable
    discard overlong, negative, mutated
    Swag.assert(fillExactly() == 1)
    Swag.assert(fillDynamic(0) == 0)
    Swag.assert(fillRangeExactly() == 1)
    Swag.assert(fillRangeInclusive() == 1)
    Swag.assert(fillRangeDynamic(0) == 1)
    Swag.assert(fillRangeUnsigned(0) == 1)
    Swag.assert(fillRangeUnsigned(3) == 1)
    Swag.assert(fillRangeUnsigned(4) == 0)
    Swag.assert(fillRangeByteUpper(0, 0) == 0)
    Swag.assert(fillRangeByteUpper(0, 1) == 0)
    Swag.assert(fillRangeByteUpper(0, 254) == 0)
    Swag.assert(fillRangeByteUpper(0, 255) == 1)
    Swag.assert(fillRangeByteUpperShort(254) == 1)
    Swag.assert(fillRangeByteUpperInclusive(254) == 1)
    Swag.assert(fillRangeByteUpperInclusiveWide(254) == 1)
}
)";

    const fs::path  directory = (Os::getTemporaryPath() / "swc_unittest" / "print_micro_loop_bounds" / std::format("p{}", Os::currentProcessId())).lexically_normal();
    std::error_code ec;
    fs::remove_all(directory, ec);

    PrintMicroRun          run;
    const std::string_view requests[] = {"fillExactly:post-emit", "fillDynamic:post-emit", "fillRangeExactly:post-emit", "fillRangeInclusive:post-emit", "fillRangeDynamic:post-emit", "fillRangeUnsigned:post-emit", "fillRangeByteUpper:post-emit", "fillRangeByteUpperShort:post-emit", "fillRangeByteUpperInclusive:post-emit", "fillRangeByteUpperInclusiveWide:post-emit", "fillRangeOverlong:post-emit", "fillRangeNegative:post-emit", "fillRangeMutable:post-emit"};
    SWC_RESULT(runPrintMicro(ctx, run, directory, SOURCE, "devmode", requests));
    fs::remove_all(directory, ec);

    const size_t exactCalls             = occurrencesInListing(run.output, "fillExactly", "__indexPanic");
    const size_t dynamicCalls           = occurrencesInListing(run.output, "fillDynamic", "__indexPanic");
    const size_t rangeExactCalls        = occurrencesInListing(run.output, "fillRangeExactly", "__indexPanic");
    const size_t rangeInclusiveCalls    = occurrencesInListing(run.output, "fillRangeInclusive", "__indexPanic");
    const size_t rangeDynamicCalls      = occurrencesInListing(run.output, "fillRangeDynamic", "__indexPanic");
    const size_t rangeUnsignedCalls     = occurrencesInListing(run.output, "fillRangeUnsigned", "__indexPanic");
    const size_t rangeByteUpperCalls    = occurrencesInListing(run.output, "fillRangeByteUpper", "__indexPanic");
    const size_t rangeByteShortCalls    = occurrencesInListing(run.output, "fillRangeByteUpperShort", "__indexPanic");
    const size_t rangeByteInclCalls     = occurrencesInListing(run.output, "fillRangeByteUpperInclusive", "__indexPanic");
    const size_t rangeByteInclWideCalls = occurrencesInListing(run.output, "fillRangeByteUpperInclusiveWide", "__indexPanic");
    const size_t rangeOverlongCalls     = occurrencesInListing(run.output, "fillRangeOverlong", "__indexPanic");
    const size_t rangeNegativeCalls     = occurrencesInListing(run.output, "fillRangeNegative", "__indexPanic");
    const size_t rangeMutableCalls      = occurrencesInListing(run.output, "fillRangeMutable", "__indexPanic");
    if (run.process != Os::ProcessRunResult::Ok || run.exitCode != 0 || exactCalls != 0 || dynamicCalls == 0 || dynamicCalls == SIZE_MAX ||
        rangeExactCalls != 0 || rangeInclusiveCalls != 0 || rangeDynamicCalls == 0 || rangeDynamicCalls == SIZE_MAX || rangeUnsignedCalls != 0 ||
        rangeByteUpperCalls != 0 || rangeByteUpperCalls == SIZE_MAX || rangeByteShortCalls == 0 || rangeByteShortCalls == SIZE_MAX || rangeByteInclCalls == 0 || rangeByteInclCalls == SIZE_MAX ||
        rangeByteInclWideCalls != 0 || rangeByteInclWideCalls == SIZE_MAX ||
        rangeOverlongCalls == 0 || rangeOverlongCalls == SIZE_MAX || rangeNegativeCalls == 0 || rangeNegativeCalls == SIZE_MAX ||
        rangeMutableCalls == 0 || rangeMutableCalls == SIZE_MAX)
    {
        std::println(stderr,
                     "[print micro loop bounds] exact {}, dynamic {}, exact range {}, inclusive range {}, dynamic range {}, unsigned dynamic range {}, byte upper {}, short byte upper {}, inclusive byte upper {}, wide inclusive byte upper {}, overlong range {}, negative range {}, mutable range {} calls\n{}",
                     exactCalls,
                     dynamicCalls,
                     rangeExactCalls,
                     rangeInclusiveCalls,
                     rangeDynamicCalls,
                     rangeUnsignedCalls,
                     rangeByteUpperCalls,
                     rangeByteShortCalls,
                     rangeByteInclCalls,
                     rangeByteInclWideCalls,
                     rangeOverlongCalls,
                     rangeNegativeCalls,
                     rangeMutableCalls,
                     run.output);
        return Result::Error;
    }
}
SWC_TEST_END()

// A struct parameter is a value: nothing changes the caller's storage while the call runs, so
// the pointer a field holds is read once, before the loop, although the body stores through
// another pointer that could alias anything. The same loop over a pointer parameter reads the
// field on every trip, because the store may well be writing it.
SWC_FILESYSTEM_TEST_BEGIN(Compiler_PrintMicroShowsValueParameterReadsLeavingTheLoop)
{
    constexpr std::string_view SOURCE = R"(#global private
struct View
{
    data:  [*] const s64
    count: u64
}

#[Swag.NoInline]
func sumValue(dst: [*] s64, view: View)->s64
{
    var total = 0_s64
    for i in view.count
    {
        dst[i] = view.data[i]
        total += dst[i]
    }

    return total
}

#[Swag.NoInline]
func sumPointer(dst: [*] s64, view: *const View)->s64
{
    var total = 0_s64
    for i in view.count
    {
        dst[i] = view.data[i]
        total += dst[i]
    }

    return total
}

#run
{
    let src: [4] s64 = [1, -2, 3, 40]
    var dst: [4] s64
    let view = View{ref src[0], 4}
    Swag.assert(sumValue(ref dst[0], view) == 42)
    Swag.assert(sumPointer(ref dst[0], ref view) == 42)
    Swag.assert(dst[3] == 40)
}
)";

    const fs::path  directory = (Os::getTemporaryPath() / "swc_unittest" / "print_micro_value_parameter" / std::format("p{}", Os::currentProcessId())).lexically_normal();
    std::error_code ec;
    fs::remove_all(directory, ec);

    PrintMicroRun          run;
    const std::string_view requests[] = {"sumValue:pre-emit", "sumPointer:pre-emit"};
    SWC_RESULT(runPrintMicro(ctx, run, directory, SOURCE, "release", requests));
    fs::remove_all(directory, ec);

    const ListingLoop value   = loopOfListing(run.output, "sumValue");
    const ListingLoop pointer = loopOfListing(run.output, "sumPointer");
    if (run.process != Os::ProcessRunResult::Ok || run.exitCode != 0 || !value.found || !pointer.found || value.memoryReads != 0 || pointer.memoryReads == 0)
    {
        std::println(stderr, "[print micro value parameter] value loop reads {} ({}), pointer loop reads {} ({})\n{}", value.memoryReads, value.found, pointer.memoryReads, pointer.found, run.output);
        return Result::Error;
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_PrintMicroElidesImportedReadOnlyArraySnapshot)
{
    const fs::path  workspace = (Os::getTemporaryPath() / "swc_unittest" / "print_micro_imported_array" / std::format("p{}", Os::currentProcessId())).lexically_normal();
    const fs::path  modules   = workspace / "modules";
    std::error_code ec;
    fs::remove_all(workspace, ec);

    SWC_RESULT(CompilerTestFile::writeText(modules / "provider" / "module.swg", R"(#run
{
    let cfg = unwrap Swag.compiler().getBuildCfg()
    cfg.moduleNamespace = "Provider"
    cfg.backendKind     = .SharedLibrary
}
)"));
    SWC_RESULT(CompilerTestFile::writeText(modules / "provider" / "src" / "index.swg", R"(#global public

#[Swag.NoInline]
func readOnlyIndex(index: u64)->u64 => index & 3

#[Swag.NoInline]
func writeIndex(values: *[4] u64, index: u64)->u64
{
    let wrapped = index & 3
    (deref values)[wrapped] = 100
    return wrapped
}
)"));
    SWC_RESULT(CompilerTestFile::writeText(modules / "consumer" / "module.swg", R"(#import("provider")

#run
{
    let cfg = unwrap Swag.compiler().getBuildCfg()
    cfg.moduleNamespace = "Consumer"
    cfg.backendKind     = .Executable
}
)"));
    SWC_RESULT(CompilerTestFile::writeText(modules / "consumer" / "src" / "bindings.swg", R"(#global internal

#[Swag.Inline]
func readAfterCall(values: [4] u64, index: u64)->u64
{
    let wrapped = Provider.readOnlyIndex(index)
    return values[wrapped]
}

#[Swag.Inline]
func readAfterWrite(values: [4] u64, target: *[4] u64, index: u64)->u64
{
    let wrapped = Provider.writeIndex(target, index)
    return values[wrapped]
}
)"));
    SWC_RESULT(CompilerTestFile::writeText(modules / "consumer" / "src" / "main.swg", R"(#global private

#[Swag.NoInline]
func measureImportedReadOnly(values: [4] u64, index: u64)->u64 => readAfterCall(values, index)

#main
{
}

#test
{
    var values: [4] u64 = [11, 12, 13, 14]
    for index in 12_u64
    {
        Swag.require(measureImportedReadOnly(values, index) == values[index & 3])
    }

    let target = ref values
    let beforeAliasWrite = readAfterWrite(values, target, 1)
    Swag.require(beforeAliasWrite == 12)
    Swag.require(values[1] == 100)

    let beforeLaterArgument = readAfterCall(values, Provider.writeIndex(target, 2))
    Swag.require(beforeLaterArgument == 13)
    Swag.require(values[2] == 100)
}
)"));

    PrintMicroRun               run;
    const std::vector<Utf8>     args = {"test", "--workspace", Utf8(workspace), "--workspace-module", "consumer", "--os", K_HOST_OS_ARGUMENT,
                                        "--num-cores", std::to_string(Unittest::compilerWorkerCount(ctx)), "-bc", "release", "--test-jit", "--test-native",
                                        "--print-micro", "measureImportedReadOnly:pre-emit"};
    const Os::ProcessRunOptions options{.capturedOutput = &run.output, .forwardOutput = false};
    run.process = Os::runProcess(run.exitCode, Os::getExeFullName(), args, workspace, &options);
    fs::remove_all(workspace, ec);

    constexpr std::string_view function     = "measureImportedReadOnly";
    const size_t               stores       = occurrencesInListing(run.output, function, "load_mem_reg ");
    const size_t               indexedLoads = occurrencesInListing(run.output, function, "load_amc_reg_mem ");
    const size_t               importedCall = occurrencesInListing(run.output, function, "call_extern ");
    if (run.process != Os::ProcessRunResult::Ok || run.exitCode != 0 || stores != 0 || indexedLoads != 1 || importedCall != 1)
    {
        std::println(stderr, "expected imported indexed load without snapshot stores (stores {}, indexed loads {}, imported calls {})\n{}", stores, indexedLoads, importedCall, run.output);
        return Result::Error;
    }
}
SWC_TEST_END()

// A function's own locals are not storage any value argument can borrow while the function writes
// them, so a guarded build checks only the store that goes through a pointer.
SWC_FILESYSTEM_TEST_BEGIN(Compiler_PrintMicroChecksOnlyBorrowableValueWrites)
{
    constexpr std::string_view SOURCE = R"(#global private
struct Pair { first, second: u64 }

#[Swag.NoInline]
func writeLocals(value: u64)->u64
{
    var scalar = value
    scalar = scalar * 3 + 1
    var pair: Pair
    pair = Pair{scalar, value}
    return pair.first + pair.second
}

#[Swag.NoInline]
func writeThroughPointer(target: *u64, value: u64)
{
    deref target = value
}

#[Swag.NoInline]
func writeBorrowingLocals(value: Pair)->u64
{
    var total = value.first
    for 16 {
        total += value.second
    }
    return total
}

#[Swag.NoInline]
func readSecond(value: Pair)->u64 => value.second

#[Swag.NoInline]
func writeAfterBorrowingCall(value: Pair)->u64
{
    var total = readSecond(value)
    total += value.first
    return total
}

#run
{
    Swag.assert(writeLocals(2) == 9)
    var value: u64
    writeThroughPointer(ref value, 5)
    Swag.assert(value == 5)
    var pair = Pair{2, 3}
    Swag.assert(writeBorrowingLocals(pair) == 50)
    Swag.assert(writeAfterBorrowingCall(pair) == 5)
}
)";

    const fs::path  directory = (Os::getTemporaryPath() / "swc_unittest" / "print_micro_value_borrow_writes" / std::format("p{}", Os::currentProcessId())).lexically_normal();
    std::error_code ec;
    fs::remove_all(directory, ec);

    PrintMicroRun          run;
    const std::string_view requests[] = {"writeLocals", "writeThroughPointer", "writeBorrowingLocals", "writeAfterBorrowingCall"};
    SWC_RESULT(runPrintMicro(ctx, run, directory, SOURCE, "devmode", requests));
    fs::remove_all(directory, ec);

    const size_t locals          = occurrencesInListing(run.output, "writeLocals", "__valueBorrowWrite");
    const size_t pointer         = occurrencesInListing(run.output, "writeThroughPointer", "__valueBorrowWrite");
    const size_t borrowingLocals = occurrencesInListing(run.output, "writeBorrowingLocals", "__valueBorrowWrite");
    const size_t afterCall       = occurrencesInListing(run.output, "writeAfterBorrowingCall", "__valueBorrowWrite");
    if (run.process != Os::ProcessRunResult::Ok || run.exitCode != 0 || locals != 0 || pointer != 1 || borrowingLocals != 0 || afterCall != 0)
    {
        std::println(stderr, "[print micro value borrow writes] locals {}, pointer {}, borrowed parameter {}, after call {}\n{}", locals, pointer, borrowingLocals, afterCall, run.output);
        return Result::Error;
    }
}
SWC_TEST_END()

// A write the backend proves lands in the function's frame loses its check while the function
// has no borrow of its own open, whatever pointer the source wrote through. A borrow the function
// opens itself, here an inline binding, keeps the check of every write made while it is open.
SWC_FILESYSTEM_TEST_BEGIN(Compiler_PrintMicroDropsFrameWriteChecks)
{
    constexpr std::string_view SOURCE = R"(#global private
struct Pair { first, second: u64 }

#[Swag.Inline]
func bump(table: *[4] u32, index: u32)
{
    (deref table)[index] = (deref table)[index] + 7
}

#[Swag.NoInline]
func writeFrameThroughPointer(count: u32)->u32
{
    var table: [4] u32
    for i in count
    {
        bump(ref table, 1)
        bump(ref table, i & 3)
    }
    return table[1] + table[2]
}

#[Swag.Inline]
func readAlongsideWrite(value: Pair, destination: *Pair)->u64
{
    destination.first = 53
    return value.first
}

#[Swag.NoInline]
func writeFrameWhileBorrowed(seed: u64)->u64
{
    var value = Pair{seed, seed + 1}
    var other = Pair{seed + 2, seed + 3}
    return readAlongsideWrite(value, ref other) + other.first
}

#run
{
    Swag.assert(writeFrameThroughPointer(8) == 84)
    Swag.assert(writeFrameWhileBorrowed(5) == 58)
}
)";

    const fs::path  directory = (Os::getTemporaryPath() / "swc_unittest" / "print_micro_frame_write_checks" / std::format("p{}", Os::currentProcessId())).lexically_normal();
    std::error_code ec;
    fs::remove_all(directory, ec);

    PrintMicroRun          run;
    const std::string_view requests[] = {"writeFrameThroughPointer", "writeFrameWhileBorrowed"};
    SWC_RESULT(runPrintMicro(ctx, run, directory, SOURCE, "devmode", requests));
    fs::remove_all(directory, ec);

    const size_t frame    = occurrencesInListing(run.output, "writeFrameThroughPointer", "__valueBorrowWrite");
    const size_t borrowed = occurrencesInListing(run.output, "writeFrameWhileBorrowed", "__valueBorrowWrite");
    if (run.process != Os::ProcessRunResult::Ok || run.exitCode != 0 || frame != 0 || borrowed == 0 || borrowed == SIZE_MAX)
    {
        std::println(stderr, "[print micro frame write checks] frame {}, while borrowed {}\n{}", frame, borrowed, run.output);
        return Result::Error;
    }
}
SWC_TEST_END()

// A function that calls nothing and keeps no write check cannot reach anything that would judge
// the borrows of its value parameters, so it registers none. One that calls a function that writes
// visible memory keeps them: the callee could write the borrowed storage. A call to a function that
// writes nothing visible leaves them unregistered too.
SWC_FILESYSTEM_TEST_BEGIN(Compiler_PrintMicroDropsUnobservedBorrows)
{
    constexpr std::string_view SOURCE = R"(#global private
struct Pair { first, second: u64 }

#[Swag.NoInline]
func readPair(value: Pair)->u64 => value.first + value.second

var g_touched: u64

#[Swag.NoInline]
func touch()->u64
{
    g_touched += 1
    return g_touched
}

#[Swag.NoInline]
func readThroughCall(value: Pair)->u64 => touch() + value.first

#[Swag.NoInline]
func readThroughReader(value: Pair)->u64 => readPair(value) + value.first

#run
{
    let pair = Pair{2, 3}
    Swag.assert(readPair(pair) == 5)
    Swag.assert(readThroughCall(pair) == 3)
    Swag.assert(readThroughReader(pair) == 7)
}
)";

    const fs::path  directory = (Os::getTemporaryPath() / "swc_unittest" / "print_micro_unobserved_borrows" / std::format("p{}", Os::currentProcessId())).lexically_normal();
    std::error_code ec;
    fs::remove_all(directory, ec);

    PrintMicroRun          run;
    const std::string_view requests[] = {"readPair", "readThroughCall", "readThroughReader"};
    SWC_RESULT(runPrintMicro(ctx, run, directory, SOURCE, "devmode", requests));
    fs::remove_all(directory, ec);

    const size_t reader      = occurrencesInListing(run.output, "readPair", "__valueBorrowEnter");
    const size_t caller      = occurrencesInListing(run.output, "readThroughCall", "__valueBorrowEnter");
    const size_t readerCalls = occurrencesInListing(run.output, "readThroughReader", "__valueBorrowEnter");
    if (run.process != Os::ProcessRunResult::Ok || run.exitCode != 0 || reader != 0 || readerCalls != 0 || caller == 0 || caller == SIZE_MAX)
    {
        std::println(stderr, "[print micro unobserved borrows] reader {}, caller {}, reader caller {}\n{}", reader, caller, readerCalls, run.output);
        return Result::Error;
    }
}
SWC_TEST_END()

// A late global stays set once a store or a read guard has run, so the reads after it in the
// same function need no guard of their own: one that starts by storing keeps none, one that
// starts by reading keeps the guard of that first read only.
SWC_FILESYSTEM_TEST_BEGIN(Compiler_PrintMicroDropsSettledLateGlobalGuards)
{
    constexpr std::string_view SOURCE = R"(#global private
struct Item { value: s32 }

var g_storage: Item
late var g_item: *Item

#[Swag.NoInline]
func readAfterStore(count: u32)->s32
{
    g_storage.value = 2
    g_item = ref g_storage
    var total = g_item.value
    for count { total += g_item.value }
    return total
}

#[Swag.NoInline]
func readAfterRead(count: u32)->s32
{
    var total = g_item.value
    for count { total += g_item.value }
    return total + g_item.value
}

#run
{
    Swag.assert(readAfterStore(3) == 8)
    Swag.assert(readAfterRead(2) == 8)
}
)";

    const fs::path  directory = (Os::getTemporaryPath() / "swc_unittest" / "print_micro_late_globals" / std::format("p{}", Os::currentProcessId())).lexically_normal();
    std::error_code ec;
    fs::remove_all(directory, ec);

    PrintMicroRun          run;
    const std::string_view requests[] = {"readAfterStore", "readAfterRead"};
    SWC_RESULT(runPrintMicro(ctx, run, directory, SOURCE, "devmode", requests));
    fs::remove_all(directory, ec);

    const size_t afterStore = occurrencesInListing(run.output, "readAfterStore", "read of a 'late'");
    const size_t afterRead  = occurrencesInListing(run.output, "readAfterRead", "read of a 'late'");
    if (run.process != Os::ProcessRunResult::Ok || run.exitCode != 0 || afterStore != 0 || afterRead != 1)
    {
        std::println(stderr, "[print micro late globals] after store {}, after read {}\n{}", afterStore, afterRead, run.output);
        return Result::Error;
    }
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_PrintMicroHoistsLoadsOutOfLoopsWithAJumpTable)
{
    // Thirty-two dense cases dispatch through a table. The table's label is only read as data, so it
    // must not count as a way into the loop: the reads of the slice's buffer and count stay outside.
    constexpr std::string_view SOURCE = R"(#global private

#[Swag.NoInline]
func interpret(code: [..] const u8)->u64
{
    var x  = 1_u64
    var pc = 0_u64
    while pc < code.count
    {
        switch code[pc]
        {
        case 0:  x = x * 3 + 1
        case 1:  x = x * 3 + 2
        case 2:  x = x * 3 + 3
        case 3:  x = x * 3 + 4
        case 4:  x = x * 3 + 5
        case 5:  x = x * 3 + 6
        case 6:  x = x * 3 + 7
        case 7:  x = x * 3 + 8
        case 8:  x = x * 3 + 9
        case 9:  x = x * 3 + 10
        case 10: x = x * 3 + 11
        case 11: x = x * 3 + 12
        case 12: x = x * 3 + 13
        case 13: x = x * 3 + 14
        case 14: x = x * 3 + 15
        case 15: x = x * 3 + 16
        case 16: x = x * 3 + 17
        case 17: x = x * 3 + 18
        case 18: x = x * 3 + 19
        case 19: x = x * 3 + 20
        case 20: x = x * 3 + 21
        case 21: x = x * 3 + 22
        case 22: x = x * 3 + 23
        case 23: x = x * 3 + 24
        case 24: x = x * 3 + 25
        case 25: x = x * 3 + 26
        case 26: x = x * 3 + 27
        case 27: x = x * 3 + 28
        case 28: x = x * 3 + 29
        case 29: x = x * 3 + 30
        case 30: x = x * 3 + 31
        case 31: x = x * 3 + 32
        default: x += 1
        }

        pc += 1
    }

    return x
}

#run
{
    let code: [6] u8 = [0, 31, 7, 32, 255, 16]
    var expected     = 1_u64
    for i in 6
    {
        let op = code[i]
        if op < 32
        {
            expected = expected * 3 + op + 1
        }
        else
        {
            expected += 1
        }
    }

    Swag.assert(interpret(code[0 until 6]) == expected)
}
)";

    const fs::path  directory = (Os::getTemporaryPath() / "swc_unittest" / "print_micro_jump_table_loop" / std::format("p{}", Os::currentProcessId())).lexically_normal();
    std::error_code ec;
    fs::remove_all(directory, ec);

    PrintMicroRun          run;
    const std::string_view requests[] = {"interpret:post-emit"};
    SWC_RESULT(runPrintMicro(ctx, run, directory, SOURCE, "release", requests));
    fs::remove_all(directory, ec);

    const size_t      tables = occurrencesInListing(run.output, "interpret", "jump_table_data");
    const ListingLoop loop   = loopOfListing(run.output, "interpret");
    if (run.process != Os::ProcessRunResult::Ok || run.exitCode != 0 || tables != 1 || !loop.found || loop.memoryReads != 0)
    {
        std::println(stderr, "[print micro jump table loop] tables {}, loop {}, memory reads {}\n{}", tables, loop.found, loop.memoryReads, run.output);
        return Result::Error;
    }
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
