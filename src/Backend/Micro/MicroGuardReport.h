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

    // A value-borrow guard can say more than its class: whether it is a write check or the
    // registration of a borrow, and for a registration the kind of value it borrows. These
    // refine class 'value-borrow' in 'MicroInstr::guardClass' and fold back into it in the report.
    enum class BorrowValueKind : uint8_t
    {
        Struct,         // a by-value struct or aggregate
        StringOrSlice,  // a string or slice header
        Descriptor,     // an interface, 'any' or closure descriptor
    };
    // What a write check guards: the storage an assignment reaches (by its root and whether the
    // path goes through a pointer), or the operation that writes.
    enum class BorrowWriteKind : uint8_t
    {
        ParamPointer,  // an assignment through a pointer, reference or slice parameter ('me' included)
        LocalPointer,  // an assignment through a pointer, reference or slice held by a local
        Global,        // an assignment to global storage
        Frame,         // an assignment to a frame variable by value that no proof cleared
        Other,         // an assignment the classifier does not name
        Lifecycle,     // a destructor, copy or move hook
        ReturnStorage, // the hidden return slot
        Intrinsic,     // an atomic, bulk memory or other intrinsic
        DefaultFill,   // a moved-from or default value written over storage
    };
    static constexpr uint8_t K_BORROW_WRITE_CLASS = 16;
    static constexpr uint8_t borrowWriteClass(const BorrowWriteKind kind) { return static_cast<uint8_t>(23 + static_cast<uint8_t>(kind)); }
    static constexpr uint8_t borrowRegistrationClass(const bool atEntry, const BorrowValueKind kind) { return static_cast<uint8_t>(17 + (atEntry ? 3 : 0) + static_cast<uint8_t>(kind)); }

    // Adds the guards still present in a function whose passes have run.
    void collect(const TaskContext& ctx, const MicroBuilder& builder);
    // A module compiler instance reports its own functions; the workspace instance that
    // prints at the end of the command folds them in.
    void merge(const MicroGuardReport& other);
    void print(const TaskContext& ctx, bool withSites) const;

    // Remaining value-borrow sites that carry one refinement, for deterministic tests.
    uint64_t borrowSites(uint8_t refinedClass) const;

    // Remaining sites of one class, for deterministic tests.
    uint64_t sites(Runtime::SafetyWhat what) const;

private:
    mutable std::mutex mutex_;
    // The smallest function name seen for a site, so the report does not depend on which
    // worker lowered an instance first.
    struct SiteInfo
    {
        Utf8    function;
        uint16_t details = 0; // bit i set: the site carries value-borrow refinement 16 + i
    };
    std::map<MicroGuardSite, SiteInfo> sites_;
};

SWC_END_NAMESPACE();
