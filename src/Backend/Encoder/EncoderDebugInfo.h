#pragma once
#include "Compiler/Lexer/SourceCodeRange.h"

SWC_BEGIN_NAMESPACE();

class SourceFile;
class SymbolFunction;
class TaskContext;

// A function owns these entries. Zero in an instruction means physical caller code;
// other indices refer to entries in creation order, starting at one.
struct DebugInlineSite
{
    const SymbolFunction* callee = nullptr;
    SourceCodeRef         callSite;
    uint32_t              parent = 0;
};

struct DebugSourceInfo
{
    SourceCodeRef sourceCodeRef         = SourceCodeRef::invalid();
    uint32_t      inlineSite            = 0;
    uint16_t      sanityMaskOverride    = 0;
    bool          hasSanityMaskOverride = false;
    bool          debugNoStep           = false;

    bool isValid() const { return sourceCodeRef.isValid(); }
    bool isStepVisible() const { return isValid() && !debugNoStep; }

    bool sameAs(const DebugSourceInfo& other) const
    {
        return debugNoStep == other.debugNoStep && inlineSite == other.inlineSite &&
               sourceCodeRef.srcViewRef == other.sourceCodeRef.srcViewRef &&
               sourceCodeRef.tokRef == other.sourceCodeRef.tokRef;
    }
};

static_assert(sizeof(DebugSourceInfo) == sizeof(SourceCodeRef) + 8);

struct EncoderDebugSourceRange
{
    uint32_t        codeStartOffset = 0;
    uint32_t        codeEndOffset   = 0;
    DebugSourceInfo debugSourceInfo;
};

struct ResolvedDebugSourceInfo
{
    SourceCodeRange   codeRange;
    const SourceFile* sourceFile = nullptr;
};

bool tryResolveDebugSourceInfo(const TaskContext& ctx, ResolvedDebugSourceInfo& outResolvedInfo, const DebugSourceInfo& debugSourceInfo);

SWC_END_NAMESPACE();
