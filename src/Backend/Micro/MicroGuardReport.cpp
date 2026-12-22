#include "pch.h"
#include "Backend/Micro/MicroGuardReport.h"
#include "Backend/Encoder/EncoderDebugInfo.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Compiler/Lexer/SourceView.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/SourceFile.h"
#include "Main/CompilerInstance.h"
#include "Main/FileSystem.h"
#include "Main/TaskContext.h"
#include "Support/Report/Diagnostic.h"
#include "Support/Report/Logger.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    // Indexed by the bit position of each 'Runtime::SafetyWhat' member.
    constexpr std::array<std::string_view, 15> K_GUARD_CLASS_NAMES = {
        "bound-check",
        "overflow",
        "math",
        "dyn-cast",
        "switch",
        "bool",
        "nan",
        "unreachable",
        "null",
        "memory",
        "expect",
        "lifecycle",
        "assert",
        "assume",
        "value-borrow",
    };

    // Indexed by refined class minus 'K_BORROW_WRITE_CLASS'.
    constexpr std::array<std::string_view, 16> K_BORROW_DETAIL_NAMES = {
        "value-borrow/write-unclassified",
        "value-borrow/call-struct",
        "value-borrow/call-string-slice",
        "value-borrow/call-descriptor",
        "value-borrow/entry-struct",
        "value-borrow/entry-string-slice",
        "value-borrow/entry-descriptor",
        "value-borrow/write-param-pointer",
        "value-borrow/write-local-pointer",
        "value-borrow/write-global",
        "value-borrow/write-frame",
        "value-borrow/write-other",
        "value-borrow/write-lifecycle",
        "value-borrow/write-return-storage",
        "value-borrow/write-intrinsic",
        "value-borrow/write-default-fill",
    };
}

std::string_view MicroGuardReport::className(const uint8_t guardClass)
{
    SWC_ASSERT(guardClass >= 1 && guardClass <= K_GUARD_CLASS_NAMES.size());
    return K_GUARD_CLASS_NAMES[guardClass - 1];
}

void MicroGuardReport::collect(const TaskContext& ctx, const MicroBuilder& builder)
{
    std::vector<std::pair<MicroGuardSite, uint16_t>> found;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (!inst.guardClass || !inst.debugSourceInfo.isValid())
            continue;

        const SourceCodeRef&  codeRef          = inst.debugSourceInfo.sourceCodeRef;
        const SourceView&     srcView          = ctx.compiler().srcView(codeRef.srcViewRef);
        const SourceFile*     file             = srcView.file();
        const SourceCodeRange range            = srcView.tokenCodeRange(ctx, codeRef.tokRef);
        uint8_t               guardClassOfSite = inst.guardClass;
        uint16_t              details          = 0;
        if (guardClassOfSite >= K_BORROW_WRITE_CLASS)
        {
            details          = static_cast<uint16_t>(1u << (guardClassOfSite - K_BORROW_WRITE_CLASS));
            guardClassOfSite = guardClass(Runtime::SafetyWhat::ValueBorrow);
        }
        found.push_back({{.path = file ? file->formattedFileName() : Utf8{}, .line = range.line, .column = range.column, .columnEnd = range.column + range.len, .guardClass = guardClassOfSite}, details});
    }

    if (found.empty())
        return;

    const Utf8            function = builder.printSymbolName();
    const std::lock_guard lock(mutex_);
    for (auto& [site, details] : found)
    {
        const auto [it, inserted] = sites_.try_emplace(std::move(site), SiteInfo{function, details});
        if (!inserted)
        {
            it->second.details |= details;
            if (function < it->second.function)
                it->second.function = function;
        }
    }
}

void MicroGuardReport::merge(const MicroGuardReport& other)
{
    std::map<MicroGuardSite, SiteInfo> otherSites;
    {
        const std::lock_guard lock(other.mutex_);
        otherSites = other.sites_;
    }

    const std::lock_guard lock(mutex_);
    for (auto& [site, info] : otherSites)
    {
        const auto [it, inserted] = sites_.try_emplace(site, info);
        if (!inserted)
        {
            it->second.details |= info.details;
            if (info.function < it->second.function)
                it->second.function = info.function;
        }
    }
}

uint64_t MicroGuardReport::sites(const Runtime::SafetyWhat what) const
{
    const uint8_t         wanted = guardClass(what);
    const std::lock_guard lock(mutex_);
    return static_cast<uint64_t>(std::ranges::count_if(sites_, [wanted](const auto& entry) { return entry.first.guardClass == wanted; }));
}

uint64_t MicroGuardReport::borrowSites(const uint8_t refinedClass) const
{
    SWC_ASSERT(refinedClass >= K_BORROW_WRITE_CLASS);
    const uint32_t detailIndex = refinedClass - K_BORROW_WRITE_CLASS;
    SWC_ASSERT(detailIndex < K_BORROW_DETAIL_NAMES.size());
    const auto            bit = static_cast<uint16_t>(1u << detailIndex);
    const std::lock_guard lock(mutex_);
    return static_cast<uint64_t>(std::ranges::count_if(sites_, [bit](const auto& entry) { return (entry.second.details & bit) != 0; }));
}

void MicroGuardReport::print(const TaskContext& ctx, const bool withSites) const
{
    std::map<MicroGuardSite, SiteInfo> sites;
    {
        const std::lock_guard lock(mutex_);
        sites = sites_;
    }

    std::array<uint64_t, K_GUARD_CLASS_NAMES.size()>   totals = {};
    std::string                                        text;
    std::array<uint64_t, K_BORROW_DETAIL_NAMES.size()> detailTotals = {};
    for (const auto& [site, info] : sites)
    {
        ++totals[site.guardClass - 1];
        for (size_t i = 0; i < detailTotals.size(); ++i)
            detailTotals[i] += (info.details >> i) & 1u;
        if (withSites)
            text += std::format("{}: guard[{}]: function '{}'\n", FileSystem::formatFileLocation(site.path, site.line, site.column, site.columnEnd), className(site.guardClass), info.function);
    }

    text += "Runtime guards:\n";
    text += std::format("  sites: {}\n", sites.size());
    for (size_t i = 0; i < totals.size(); ++i)
    {
        if (totals[i])
            text += std::format("  {}: {}\n", K_GUARD_CLASS_NAMES[i], totals[i]);
    }
    // A site can carry several refinements (a write check and a registration at one token), so
    // these lines count the sites that involve each one and do not add up to the class total.
    for (size_t i = 0; i < detailTotals.size(); ++i)
    {
        if (detailTotals[i])
            text += std::format("  {}: {}\n", K_BORROW_DETAIL_NAMES[i], detailTotals[i]);
    }
    Logger::print(ctx, text);
}

SWC_END_NAMESPACE();
