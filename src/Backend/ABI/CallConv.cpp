#include "pch.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/RuntimeBase.h"
#include "Backend/RuntimeName.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr size_t K_CALL_CONV_COUNT = static_cast<size_t>(CallConvKind::SystemVAMD64) + 1;
    CallConv         g_CallConvs[K_CALL_CONV_COUNT];

    CallConvKind resolveTargetCallConvKind(const Runtime::TargetOs targetOs)
    {
        switch (targetOs)
        {
            case Runtime::TargetOs::Windows:
                return CallConvKind::WindowsX64;
            case Runtime::TargetOs::Linux:
                return CallConvKind::SystemVAMD64;
            default:
                SWC_FORCE_ASSERT(false && "C calling convention is not implemented for this target OS");
                SWC_UNREACHABLE();
        }
    }

    bool hasStructSizeBit(uint64_t sizeMask, uint32_t sizeInBytes)
    {
        if (!sizeInBytes || sizeInBytes >= 64)
            return false;

        const uint64_t sizeBit = uint64_t{1} << sizeInBytes;
        return (sizeMask & sizeBit) != 0;
    }

    MicroReg pickIntScratchReg(const CallConv& conv, MicroRegSpan regs, MicroRegSpan forbidden, MicroReg avoid)
    {
        for (const auto reg : regs)
        {
            if (reg == avoid)
                continue;
            if (!reg.isValid() || reg == conv.stackPointer || reg == conv.framePointer || reg == conv.intReturn || conv.isIntArgReg(reg))
                continue;
            if (microRegSpanContains(forbidden, reg))
                continue;
            return reg;
        }
        return MicroReg::invalid();
    }

    void setupX64RegisterFile(CallConv& conv)
    {
        conv.stackPointer = MicroReg::intReg(4);
        conv.framePointer = MicroReg::intReg(5);
        conv.intReturn    = MicroReg::intReg(0);
        conv.floatReturn  = MicroReg::floatReg(0);

        conv.intRegs = SmallVector{MicroReg::intReg(0), MicroReg::intReg(1), MicroReg::intReg(2), MicroReg::intReg(3), MicroReg::intReg(5), MicroReg::intReg(6), MicroReg::intReg(7), MicroReg::intReg(8), MicroReg::intReg(9), MicroReg::intReg(10), MicroReg::intReg(11), MicroReg::intReg(12), MicroReg::intReg(13), MicroReg::intReg(14), MicroReg::intReg(15)};

        conv.floatRegs = SmallVector{MicroReg::floatReg(0), MicroReg::floatReg(1), MicroReg::floatReg(2), MicroReg::floatReg(3), MicroReg::floatReg(4), MicroReg::floatReg(5), MicroReg::floatReg(6), MicroReg::floatReg(7), MicroReg::floatReg(8), MicroReg::floatReg(9), MicroReg::floatReg(10), MicroReg::floatReg(11), MicroReg::floatReg(12), MicroReg::floatReg(13), MicroReg::floatReg(14), MicroReg::floatReg(15)};

        conv.intTransientRegs = SmallVector{MicroReg::intReg(0), MicroReg::intReg(2), MicroReg::intReg(3), MicroReg::intReg(8), MicroReg::intReg(9), MicroReg::intReg(10), MicroReg::intReg(11)};

        conv.intPersistentRegs = SmallVector{MicroReg::intReg(1), MicroReg::intReg(5), MicroReg::intReg(6), MicroReg::intReg(7), MicroReg::intReg(12), MicroReg::intReg(13), MicroReg::intReg(14), MicroReg::intReg(15)};

        conv.floatTransientRegs = SmallVector{MicroReg::floatReg(0), MicroReg::floatReg(1), MicroReg::floatReg(2), MicroReg::floatReg(3), MicroReg::floatReg(4), MicroReg::floatReg(5)};

        // Windows conventions keep these nonvolatile so native stack unwinding works; a Linux Swag
        // convention relaxes them in setupCallConvSwag.
        conv.floatPersistentRegs = SmallVector{MicroReg::floatReg(6), MicroReg::floatReg(7), MicroReg::floatReg(8), MicroReg::floatReg(9), MicroReg::floatReg(10), MicroReg::floatReg(11), MicroReg::floatReg(12), MicroReg::floatReg(13), MicroReg::floatReg(14), MicroReg::floatReg(15)};
    }

    void setupCallConvWindowsX64(CallConv& conv)
    {
        setupX64RegisterFile(conv);
        conv.name                                      = "win64";
        conv.displayName                               = "Windows x64";
        conv.intArgRegs                                = SmallVector{MicroReg::intReg(2), MicroReg::intReg(3), MicroReg::intReg(8), MicroReg::intReg(9)};
        conv.floatArgRegs                              = SmallVector{MicroReg::floatReg(0), MicroReg::floatReg(1), MicroReg::floatReg(2), MicroReg::floatReg(3)};
        conv.stackAlignment                            = 16;
        conv.stackParamAlignment                       = 8;
        conv.stackParamSlotSize                        = 8;
        conv.stackShadowSpace                          = 32;
        conv.argRegisterSlotCount                      = 4;
        conv.structArgPassing.passByValueSizeMask      = (uint64_t{1} << 1) | (uint64_t{1} << 2) | (uint64_t{1} << 4) | (uint64_t{1} << 8);
        conv.structArgPassing.passByValueInIntSlots    = true;
        conv.structArgPassing.passByReferenceNeedsCopy = true;
        conv.structReturnPassing.passByValueSizeMask   = (uint64_t{1} << 1) | (uint64_t{1} << 2) | (uint64_t{1} << 4) | (uint64_t{1} << 8);
        conv.stackRedZone                              = false;
    }

    void setupCallConvSystemVAMD64(CallConv& conv)
    {
        setupX64RegisterFile(conv);
        conv.name               = "sysv64";
        conv.displayName        = "System V AMD64";
        conv.intArgRegs         = SmallVector{MicroReg::intReg(7), MicroReg::intReg(6), MicroReg::intReg(3), MicroReg::intReg(2), MicroReg::intReg(8), MicroReg::intReg(9)};
        conv.floatArgRegs       = SmallVector{MicroReg::floatReg(0), MicroReg::floatReg(1), MicroReg::floatReg(2), MicroReg::floatReg(3), MicroReg::floatReg(4), MicroReg::floatReg(5), MicroReg::floatReg(6), MicroReg::floatReg(7)};
        conv.intTransientRegs   = SmallVector{MicroReg::intReg(0), MicroReg::intReg(2), MicroReg::intReg(3), MicroReg::intReg(6), MicroReg::intReg(7), MicroReg::intReg(8), MicroReg::intReg(9), MicroReg::intReg(10), MicroReg::intReg(11)};
        conv.intPersistentRegs  = SmallVector{MicroReg::intReg(1), MicroReg::intReg(5), MicroReg::intReg(12), MicroReg::intReg(13), MicroReg::intReg(14), MicroReg::intReg(15)};
        conv.floatTransientRegs = conv.floatRegs;
        conv.floatPersistentRegs.clear();
        conv.stackAlignment      = 16;
        conv.stackParamAlignment = 8;
        conv.stackParamSlotSize  = 8;
        conv.stackShadowSpace    = 0;
        conv.independentArgBanks = true;
        conv.isSystemVAMD64      = true;
        // Frames use explicit storage even though the ABI permits a 128-byte red zone.
        conv.stackRedZone                            = false;
    }

    void setupCallConvC(CallConv& conv, const CallConv& native)
    {
        conv             = native;
        conv.name        = "c";
        conv.displayName = "C";
    }

    void setupCallConvSwag(CallConv& conv, const Runtime::TargetOs targetOs)
    {
        setupX64RegisterFile(conv);
        // Windows unwinding needs xmm6 to xmm15, rsi and rdi preserved across Swag calls. A Linux
        // target has no such need and treats them as volatile like System V, so a function that
        // calls a C function saves no register it does not use itself.
        if (targetOs == Runtime::TargetOs::Linux)
        {
            conv.floatTransientRegs = conv.floatRegs;
            conv.floatPersistentRegs.clear();
            conv.intTransientRegs.push_back(MicroReg::intReg(6));
            conv.intTransientRegs.push_back(MicroReg::intReg(7));
            conv.intPersistentRegs = SmallVector{MicroReg::intReg(1), MicroReg::intReg(5), MicroReg::intReg(12), MicroReg::intReg(13), MicroReg::intReg(14), MicroReg::intReg(15)};
        }

        conv.name                                    = "swag";
        conv.displayName                             = "Swag";
        conv.intArgRegs                              = SmallVector{MicroReg::intReg(2), MicroReg::intReg(3), MicroReg::intReg(8), MicroReg::intReg(9), MicroReg::intReg(10), MicroReg::intReg(11)};
        conv.floatArgRegs                            = SmallVector{MicroReg::floatReg(0), MicroReg::floatReg(1), MicroReg::floatReg(2), MicroReg::floatReg(3), MicroReg::floatReg(4), MicroReg::floatReg(5)};
        conv.stackAlignment                          = 16;
        conv.stackParamAlignment                     = 8;
        conv.stackParamSlotSize                      = 8;
        conv.stackShadowSpace                        = 0;
        conv.independentArgBanks                     = true;
        conv.structArgPassing.passByValueSizeMask    = (uint64_t{1} << 1) | (uint64_t{1} << 2) | (uint64_t{1} << 4) | (uint64_t{1} << 8);
        conv.structArgPassing.passByValueInIntSlots  = true;
        conv.structReturnPassing.passByValueSizeMask = (uint64_t{1} << 1) | (uint64_t{1} << 2) | (uint64_t{1} << 4) | (uint64_t{1} << 8);
        // A C signature keeps the platform rule, which knows nothing of the hooks.
        conv.structReturnPassing.passLifecycleByReference = true;

        conv.stackRedZone                            = false;
        // Direct Swag calls may borrow a large value-semantic aggregate because the callee cannot
        // mutate the parameter; calls through runtime function values add a defensive copy because
        // their target may instead be native.
        conv.structArgPassing.passByReferenceNeedsCopy = false;
    }
}

uint32_t CallConv::numArgRegisterSlots() const
{
    // A call site can only use argument register slots common to int and float lanes.
    if (argRegisterSlotCount)
        return argRegisterSlotCount;

    const auto numIntArgRegs   = static_cast<uint32_t>(intArgRegs.size());
    const auto numFloatArgRegs = static_cast<uint32_t>(floatArgRegs.size());
    return std::min(numIntArgRegs, numFloatArgRegs);
}

bool CallConv::canPassArgInRegister(uint32_t argIndex, bool isFloat) const
{
    // Positional argument lanes are only meaningful for platform conventions.
    SWC_ASSERT(!independentArgBanks);
    if (argIndex < numArgRegisterSlots())
        return true;

    return isFloat && argIndex < floatArgRegs.size();
}

uint32_t CallConv::stackSlotSize() const
{
    // Slot granularity used for shadow-space and stack-passed arguments.
    if (stackParamSlotSize)
        return stackParamSlotSize;
    if (stackParamAlignment)
        return stackParamAlignment;
    return sizeof(uint64_t);
}

bool CallConv::canPassStructArgByValue(uint32_t sizeInBytes) const
{
    return hasStructSizeBit(structArgPassing.passByValueSizeMask, sizeInBytes);
}

bool CallConv::canPassStructReturnByValue(uint32_t sizeInBytes) const
{
    return hasStructSizeBit(structReturnPassing.passByValueSizeMask, sizeInBytes);
}

StructArgPassingKind CallConv::classifyStructArgPassing(uint32_t sizeInBytes) const
{
    if (canPassStructArgByValue(sizeInBytes))
        return StructArgPassingKind::ByValue;

    return StructArgPassingKind::ByReference;
}

StructArgPassingKind CallConv::classifyStructReturnPassing(uint32_t sizeInBytes) const
{
    if (canPassStructReturnByValue(sizeInBytes))
        return StructArgPassingKind::ByValue;

    return StructArgPassingKind::ByReference;
}

bool CallConv::isIntArgReg(MicroReg reg) const
{
    return microRegSpanContains(intArgRegs, reg);
}

bool CallConv::isIntPersistentReg(MicroReg reg) const
{
    return microRegSpanContains(intPersistentRegs, reg);
}

bool CallConv::isFloatPersistentReg(MicroReg reg) const
{
    return microRegSpanContains(floatPersistentRegs, reg);
}

MicroReg CallConv::preferredLocalStackBaseReg() const
{
    for (const auto reg : intPersistentRegs)
    {
        if (!reg.isValid() || reg == stackPointer || reg == framePointer)
            continue;

        return reg;
    }

    return MicroReg::invalid();
}

bool CallConv::tryPickIntScratchRegs(MicroReg& outReg0, MicroReg& outReg1, MicroRegSpan forbidden) const
{
    // Scratch regs are needed for ABI shuffles; avoid reserved/argument registers first.
    outReg0 = pickIntScratchReg(*this, intTransientRegs, forbidden, MicroReg::invalid());
    if (!outReg0.isValid())
        outReg0 = pickIntScratchReg(*this, intPersistentRegs, forbidden, MicroReg::invalid());
    if (!outReg0.isValid())
        outReg0 = pickIntScratchReg(*this, intRegs, forbidden, MicroReg::invalid());
    if (!outReg0.isValid())
    {
        outReg1 = MicroReg::invalid();
        return false;
    }

    outReg1 = pickIntScratchReg(*this, intTransientRegs, forbidden, outReg0);
    if (!outReg1.isValid())
        outReg1 = pickIntScratchReg(*this, intPersistentRegs, forbidden, outReg0);
    if (!outReg1.isValid())
        outReg1 = pickIntScratchReg(*this, intRegs, forbidden, outReg0);
    if (!outReg1.isValid())
    {
        outReg0 = MicroReg::invalid();
        return false;
    }

    return true;
}

CallConvKind CallConv::hostKind()
{
    return resolveTargetCallConvKind(hostTargetOs());
}

CallConvKind CallConv::resolveKind(const CallConvKind kind, const Runtime::TargetOs targetOs)
{
    return kind == CallConvKind::C ? resolveTargetCallConvKind(targetOs) : kind;
}

void CallConv::setup(const Runtime::TargetOs targetOs)
{
    setupCallConvWindowsX64(g_CallConvs[static_cast<size_t>(CallConvKind::WindowsX64)]);
    setupCallConvSystemVAMD64(g_CallConvs[static_cast<size_t>(CallConvKind::SystemVAMD64)]);

    const auto& native = g_CallConvs[static_cast<size_t>(resolveTargetCallConvKind(targetOs))];
    setupCallConvC(g_CallConvs[static_cast<size_t>(CallConvKind::C)], native);
    setupCallConvSwag(g_CallConvs[static_cast<size_t>(CallConvKind::Swag)], targetOs);
}

const CallConv& CallConv::get(CallConvKind kind)
{
    const auto index = static_cast<size_t>(kind);
    SWC_ASSERT(index < K_CALL_CONV_COUNT);
    return g_CallConvs[index];
}

const CallConv& CallConv::swag()
{
    return get(CallConvKind::Swag);
}

SWC_END_NAMESPACE();
