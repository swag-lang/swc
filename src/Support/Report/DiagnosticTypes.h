#pragma once

SWC_BEGIN_NAMESPACE();

enum class DiagnosticSeverity
{
    Zero,
    Error,
    Warning,
    Note,
    Help,
};

enum class DiagnosticId
{
    None = 0,
#define SWC_DIAG_DEF(id) id,
#include "Support/Report/Msg/Errors.inc"

#include "Support/Report/Msg/Notes.inc"

#undef SWC_DIAG_DEF
    Count,
};

SWC_END_NAMESPACE();
