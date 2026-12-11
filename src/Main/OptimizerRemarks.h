#pragma once
#include "Support/Core/Utf8.h"

SWC_BEGIN_NAMESPACE();

class TaskContext;
struct SourceCodeRef;

class OptimizerRemarks
{
public:
    enum class Kind : uint8_t
    {
        Applied,
        Legality,
        Profitability,
        Budget,
    };

    struct Decision
    {
        std::string_view pass;
        Kind             kind;
        std::string_view detail;
    };

    explicit OptimizerRemarks(std::span<const Utf8> requests) :
        requests_(requests)
    {
    }

    bool selects(std::string_view function, std::string_view pass) const;
    void record(const TaskContext& ctx, const SourceCodeRef& source, std::string_view function, const Decision& decision);
    void merge(const OptimizerRemarks& other);
    void print(const TaskContext& ctx) const;

private:
    struct Remark
    {
        Utf8        path;
        uint32_t    line;
        uint32_t    column;
        uint32_t    columnEnd;
        std::string function;
        std::string pass;
        Kind        kind;
        std::string detail;

        auto operator<=>(const Remark&) const = default;
    };

    std::span<const Utf8> requests_;
    mutable std::mutex    mutex_;
    std::set<Remark>      remarks_;
};

SWC_END_NAMESPACE();
