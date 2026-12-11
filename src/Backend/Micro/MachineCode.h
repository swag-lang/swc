#pragma once
#include "Backend/Encoder/EncoderDebugInfo.h"
#include "Backend/Encoder/TlsAccess.X64.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroReg.h"
#include "Backend/Micro/MicroRelocation.h"
#include "Support/Core/ByteArray.h"
#include "Support/Core/Result.h"

SWC_BEGIN_NAMESPACE();

class TaskContext;
class SourceFile;
class SymbolFunction;
class MicroBuilder;

struct MachineCode
{
    using DebugSourceRange = EncoderDebugSourceRange;

    struct ResolvedDebugSourceRange
    {
        const DebugSourceRange* debugRange = nullptr;
        ResolvedDebugSourceInfo source;
    };

    ByteArray bytes;
    ByteArray unwindInfo;
    uint32_t  unwindBeginOffset = 0; // Windows offset from entry to the framed suffix.
    // Present only across host/target OS boundaries; native output keeps unwindInfo.
    ByteArray                     hostUnwindInfo;
    std::vector<X64TlsAccess>     tlsAccesses;
    std::vector<MicroRelocation>  codeRelocations;
    std::vector<DebugSourceRange> debugSourceRanges;
    std::vector<DebugInlineSite>   debugInlineSites;

    // Physical register the debug local-stack base resolved to after register allocation, or
    // invalid when the function has no local stack frame. Locals are addressed against it.
    MicroReg debugStackBasePhysReg = MicroReg::invalid();

    // Alignment the image has to give the first byte of `bytes` (see MicroPassContext::codeAlignment).
    uint32_t codeAlignment = 16;

    // Transient registers the code writes, as a call's clobbers, when no call is left in it;
    // MicroInstr::K_CALL_CLOBBERS_ALL for any other code.
    uint64_t callClobbers = MicroInstr::K_CALL_CLOBBERS_ALL;

    const ByteArray&        jitUnwindInfo(const TaskContext& ctx) const;
    uint32_t                jitUnwindBeginOffset(const TaskContext& ctx) const;
    const DebugSourceRange* findDebugSourceRangeAtOffset(uint32_t codeOffset) const;
    static bool             tryResolveDebugSourceRange(const TaskContext& ctx, ResolvedDebugSourceRange& outResolvedRange, const DebugSourceRange& range);
    bool                    tryResolveDebugSourceRangeAtOffset(const TaskContext& ctx, ResolvedDebugSourceRange& outResolvedRange, uint32_t codeOffset) const;
    Result                  emit(TaskContext& ctx, MicroBuilder& builder, MicroReg debugStackBaseVirtualReg = MicroReg::invalid(), uint16_t sanitizerSafetyMask = 0, const SymbolFunction* function = nullptr);
};

SWC_END_NAMESPACE();
