#pragma once
#include "Backend/RuntimeSafety.h"
#include "Support/Core/Result.h"
#include "Support/Core/Utf8.h"

SWC_BEGIN_NAMESPACE();

class MicroBuilder;
class SymbolFunction;
class TaskContext;

// One runtime guard that reached generated code: a check no proof removed, stated in source
// terms. The same source check lowered twice (a generic instance, a compile-time and a native
// pipeline) is one site.
struct MicroGuardSite
{
    Utf8     path;
    uint32_t line       = 0;
    uint32_t column     = 0;
    uint32_t columnEnd  = 0;
    uint8_t  guardClass = 0;

    auto operator<=>(const MicroGuardSite&) const = default;
};

// Collected on request only. Workers gather the guards of one function locally; the
// compiler-owned report keeps each source site once.
class MicroGuardReport
{
public:
    // 'MicroInstr::guardClass' of a safety class: its bit index plus one.
    static constexpr uint8_t guardClass(const Runtime::SafetyWhat what) { return static_cast<uint8_t>(std::countr_zero(static_cast<uint16_t>(what)) + 1); }
    static std::string_view  className(uint8_t guardClass);

    // Adds the guards still present in a function whose passes have run.
    void collect(const TaskContext& ctx, const MicroBuilder& builder);
    // A module compiler instance reports its own functions; the workspace instance that
    // prints at the end of the command folds them in.
    void merge(const MicroGuardReport& other);
    void print(const TaskContext& ctx, bool withSites) const;

    // Reports every guard that is still in a function whose 'Swag.Proven' names its class.
    static Result rejectUnprovenGuards(TaskContext& ctx, const MicroBuilder& builder, const SymbolFunction& function);

    // Remaining sites of one class, for deterministic tests.
    uint64_t sites(Runtime::SafetyWhat what) const;

private:
    mutable std::mutex mutex_;
    // The smallest function name seen for a site, so the report does not depend on which
    // worker lowered an instance first.
    std::map<MicroGuardSite, Utf8> sites_;
};

SWC_END_NAMESPACE();
