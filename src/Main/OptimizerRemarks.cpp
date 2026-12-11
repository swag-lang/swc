#include "pch.h"
#include "Main/OptimizerRemarks.h"
#include "Compiler/Lexer/SourceView.h"
#include "Compiler/Sema/Symbol/Symbol.h"
#include "Compiler/SourceFile.h"
#include "Main/CompilerInstance.h"
#include "Main/FileSystem.h"
#include "Main/TaskContext.h"
#include "Support/Report/Logger.h"

SWC_BEGIN_NAMESPACE();

bool OptimizerRemarks::selects(const std::string_view function, const std::string_view pass) const
{
    for (const Utf8& request : requests_)
    {
        const std::string_view value = request.view();
        const size_t           colon = value.find(':');
        if (colon != std::string_view::npos && value.substr(colon + 1) != pass)
            continue;
        if (Symbol::matchesScopedNamePattern(value.substr(0, colon), function))
            return true;
    }
    return false;
}

void OptimizerRemarks::record(const TaskContext& ctx, const SourceCodeRef& source, const std::string_view function, const Decision& decision)
{
    if (!source.isValid())
        return;

    const SourceView& view = ctx.compiler().srcView(source.srcViewRef);
    const SourceFile* file = view.file();
    if (!file)
        return;

    const SourceCodeRange range = view.tokenCodeRange(ctx, source.tokRef);
    const std::lock_guard lock(mutex_);
    remarks_.insert(Remark{file->formattedFileName(), range.line, range.column, range.column + range.len, std::string{function}, std::string{decision.pass}, decision.kind, std::string{decision.detail}});
}

void OptimizerRemarks::merge(const OptimizerRemarks& other)
{
    if (this == &other)
        return;

    const std::scoped_lock lock(mutex_, other.mutex_);
    remarks_.insert(other.remarks_.begin(), other.remarks_.end());
}

void OptimizerRemarks::print(const TaskContext& ctx) const
{
    constexpr std::string_view kinds[] = {"applied", "legality", "profitability", "budget"};
    const std::lock_guard      lock(mutex_);
    for (const auto& remark : remarks_)
        Logger::print(ctx, std::format("{}: note: optimization '{}' {} in '{}': {}\n", FileSystem::formatFileLocation(remark.path, remark.line, remark.column, remark.columnEnd), remark.pass, kinds[static_cast<size_t>(remark.kind)], remark.function, remark.detail));
}

SWC_END_NAMESPACE();
