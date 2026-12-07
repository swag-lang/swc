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
}

std::string_view MicroGuardReport::className(const uint8_t guardClass)
{
    SWC_ASSERT(guardClass >= 1 && guardClass <= K_GUARD_CLASS_NAMES.size());
    return K_GUARD_CLASS_NAMES[guardClass - 1];
}

void MicroGuardReport::collect(const TaskContext& ctx, const MicroBuilder& builder)
{
    std::vector<MicroGuardSite> found;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (!inst.guardClass || !inst.debugSourceInfo.isValid())
            continue;

        const SourceCodeRef&  codeRef = inst.debugSourceInfo.sourceCodeRef;
        const SourceView&     srcView = ctx.compiler().srcView(codeRef.srcViewRef);
        const SourceFile*     file    = srcView.file();
        const SourceCodeRange range   = srcView.tokenCodeRange(ctx, codeRef.tokRef);
        found.push_back({.path = file ? file->formattedFileName() : Utf8{}, .line = range.line, .column = range.column, .columnEnd = range.column + range.len, .guardClass = inst.guardClass});
    }

    if (found.empty())
        return;

    const Utf8            function = builder.printSymbolName();
    const std::lock_guard lock(mutex_);
    for (auto& site : found)
    {
        const auto [it, inserted] = sites_.try_emplace(std::move(site), function);
        if (!inserted && function < it->second)
            it->second = function;
    }
}

Result MicroGuardReport::rejectUnprovenGuards(TaskContext& ctx, const MicroBuilder& builder, const SymbolFunction& function)
{
    const uint16_t provenMask = function.attributes().provenMask();
    SWC_ASSERT(provenMask != 0);

    // One source check can lower to several instructions; it is reported once.
    SmallVector<std::pair<SourceCodeRef, uint8_t>> reported;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (!inst.guardClass || !(provenMask & (1u << (inst.guardClass - 1))))
            continue;

        // A guard the lowering could not locate still belongs to the function that declared it.
        DebugSourceInfo sourceInfo = inst.debugSourceInfo;
        if (!sourceInfo.isValid())
            sourceInfo.sourceCodeRef = function.codeRef();

        const std::pair site{sourceInfo.sourceCodeRef, inst.guardClass};
        if (std::ranges::find(reported, site) != reported.end())
            continue;
        reported.push_back(site);

        ResolvedDebugSourceInfo resolved;
        if (!tryResolveDebugSourceInfo(ctx, resolved, sourceInfo))
            continue;

        Diagnostic diag = Diagnostic::get(DiagnosticId::sanity_err_unproven_guard, resolved.sourceFile ? resolved.sourceFile->ref() : FileRef::invalid());
        diag.last().addArgument(Diagnostic::ARG_WHAT, className(inst.guardClass));
        diag.last().addArgument(Diagnostic::ARG_SYM, function.name(ctx));
        diag.last().addSpan(resolved.codeRange, "", DiagnosticSeverity::Error);
        diag.report(ctx);
    }

    return reported.empty() ? Result::Continue : Result::Error;
}

void MicroGuardReport::merge(const MicroGuardReport& other)
{
    std::map<MicroGuardSite, Utf8> otherSites;
    {
        const std::lock_guard lock(other.mutex_);
        otherSites = other.sites_;
    }

    const std::lock_guard lock(mutex_);
    for (auto& [site, function] : otherSites)
    {
        const auto [it, inserted] = sites_.try_emplace(site, function);
        if (!inserted && function < it->second)
            it->second = function;
    }
}

uint64_t MicroGuardReport::sites(const Runtime::SafetyWhat what) const
{
    const uint8_t         wanted = guardClass(what);
    const std::lock_guard lock(mutex_);
    return static_cast<uint64_t>(std::ranges::count_if(sites_, [wanted](const auto& entry) { return entry.first.guardClass == wanted; }));
}

void MicroGuardReport::print(const TaskContext& ctx, const bool withSites) const
{
    std::map<MicroGuardSite, Utf8> sites;
    {
        const std::lock_guard lock(mutex_);
        sites = sites_;
    }

    std::array<uint64_t, K_GUARD_CLASS_NAMES.size()> totals = {};
    std::string                                      text;
    for (const auto& [site, function] : sites)
    {
        ++totals[site.guardClass - 1];
        if (withSites)
            text += std::format("{}: guard[{}]: function '{}'\n", FileSystem::formatFileLocation(site.path, site.line, site.column, site.columnEnd), className(site.guardClass), function);
    }

    text += "Runtime guards:\n";
    text += std::format("  sites: {}\n", sites.size());
    for (size_t i = 0; i < totals.size(); ++i)
    {
        if (totals[i])
            text += std::format("  {}: {}\n", K_GUARD_CLASS_NAMES[i], totals[i]);
    }
    Logger::print(ctx, text);
}

SWC_END_NAMESPACE();
