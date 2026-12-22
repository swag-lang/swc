#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Debug/DebugInfo.h"
#include "Backend/Encoder/Encoder.X64.h"
#include "Backend/Micro/MachineCode.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/Passes/Pass.ColdBlockLayout.h"
#include "Backend/Micro/Passes/Pass.Emit.h"
#include "Backend/Micro/Passes/Pass.PrologEpilog.h"
#include "Backend/Micro/Passes/Pass.PrologEpilogSanitize.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Main/TaskContext.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

#ifdef _WIN32
#include "Backend/JIT/JIT.h"
#include "Backend/JIT/JITMemory.h"
#include <windows.h>
#endif

SWC_BEGIN_NAMESPACE();

namespace
{
    Result runPrologEpilogSanitizePass(MicroBuilder& builder, const bool forceFramePointer = false, const MicroReg debugStackBasePhysReg = MicroReg::invalid(), const uint64_t spillAreaLo = UINT64_MAX, const uint64_t spillAreaHi = 0, Encoder* encoder = nullptr, CallConvKind callConvKind = CallConvKind::Swag)
    {
        MicroPrologEpilogSanitizePass pass;
        MicroPassManager              passManager;
        passManager.addStartPass(pass);

        MicroPassContext passContext;
        passContext.callConvKind          = callConvKind;
        passContext.forceFramePointer     = forceFramePointer;
        passContext.debugStackBasePhysReg = debugStackBasePhysReg;
        passContext.spillAreaLo           = spillAreaLo;
        passContext.spillAreaHi           = spillAreaHi;
        return builder.runPasses(passManager, encoder, passContext);
    }

    const MicroInstr* instructionAt(const MicroBuilder& builder, uint32_t index)
    {
        uint32_t currentIndex = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (currentIndex == index)
                return &inst;
            ++currentIndex;
        }

        return nullptr;
    }

    bool isFramePointerSetup(const MicroInstr& inst, const MicroInstrOperand* ops, MicroReg framePointer, MicroReg stackPointer)
    {
        if (!ops)
            return false;

        switch (inst.op)
        {
            case MicroInstrOpcode::LoadRegReg:
                if (inst.numOperands < 3)
                    return false;
                return ops[0].reg == framePointer && ops[1].reg == stackPointer && ops[2].opBits == MicroOpBits::B64;

            case MicroInstrOpcode::LoadAddrRegMem:
                if (inst.numOperands < 4)
                    return false;
                return ops[0].reg == framePointer && ops[1].reg == stackPointer && ops[2].opBits == MicroOpBits::B64;

            default:
                return false;
        }
    }

    // The canonical ABI-conformant setup is `mov fp, sp` (so fp == final stack pointer, encodable as
    // UWOP_SET_FPREG FrameOffset 0 for any frame size), emitted after the stack is fully shaped.
    bool isFramePointerMovAfterStackShape(const MicroInstr& inst, const MicroInstrOperand* ops, MicroReg framePointer, MicroReg stackPointer)
    {
        if (!ops || inst.op != MicroInstrOpcode::LoadRegReg || inst.numOperands < 3)
            return false;
        return ops[0].reg == framePointer && ops[1].reg == stackPointer && ops[2].opBits == MicroOpBits::B64;
    }

    bool isStackProbeLoad(const MicroInstr& inst, const MicroInstrOperand* ops, MicroReg probeReg, MicroReg stackPointer, uint64_t expectedOffset)
    {
        if (!ops)
            return false;
        if (inst.op != MicroInstrOpcode::LoadRegMem || inst.numOperands < 4)
            return false;
        if (ops[0].reg != probeReg)
            return false;
        if (ops[1].reg != stackPointer)
            return false;
        if (ops[2].opBits != MicroOpBits::B64)
            return false;
        if (ops[3].valueU64 != expectedOffset)
            return false;
        return true;
    }
}

SWC_TEST_BEGIN(MicroPrologEpilog_FirstDefinitionsPreserveSaveOrderAcrossRegisterClasses)
{
    const CallConv& conv = CallConv::get(CallConvKind::WindowsX64);
    MicroBuilder    builder(ctx);

    // A call keeps the leaf-remapping stage out of this saved-register plan.
    builder.emitCallReg(conv.intReturn, CallConvKind::WindowsX64);
    builder.emitLoadRegReg(conv.intReturn, MicroReg::intReg(7), MicroOpBits::B64);
    builder.emitLoadRegReg(conv.floatReturn, MicroReg::floatReg(7), MicroOpBits::B64);
    builder.emitLoadRegReg(conv.intReturn, MicroReg::intReg(12), MicroOpBits::B64);
    builder.emitLoadRegReg(conv.intReturn, conv.framePointer, MicroOpBits::B64);
    for (uint32_t repetition = 0; repetition < 3; ++repetition)
    {
        for (uint32_t index = 6; index <= 7; ++index)
        {
            builder.emitLoadRegMem(MicroReg::intReg(index), conv.stackPointer, 64, MicroOpBits::B64);
            builder.emitLoadRegMem(MicroReg::floatReg(index), conv.stackPointer, 64, MicroOpBits::B64);
        }
    }
    builder.emitRet();

    MicroPrologEpilogPass pass;
    MicroPassManager      passManager;
    passManager.addStartPass(pass);
    MicroPassContext passContext;
    passContext.callConvKind           = CallConvKind::WindowsX64;
    passContext.preservePersistentRegs = true;
    SWC_RESULT(builder.runPasses(passManager, nullptr, passContext));

    SWC_ASSERT(passContext.savedFloatRegMask == ((1u << 6) | (1u << 7)));
    const std::array expectedPushes = {conv.framePointer, MicroReg::intReg(6), MicroReg::intReg(7)};
    uint32_t         pushes         = 0;
    uint32_t         pops           = 0;
    uint32_t         floatSaves     = 0;
    uint32_t         floatRestores  = 0;
    uint32_t         frameSetups    = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::Push)
        {
            if (pushes >= expectedPushes.size() || ops[0].reg != expectedPushes[pushes++])
                return Result::Error;
        }
        else if (inst.op == MicroInstrOpcode::Pop)
        {
            if (pops >= expectedPushes.size() || ops[0].reg != expectedPushes[expectedPushes.size() - 1 - pops++])
                return Result::Error;
        }
        else if (inst.op == MicroInstrOpcode::LoadMemReg && ops[2].opBits == MicroOpBits::B128)
        {
            if (floatSaves >= 2 || ops[0].reg != conv.stackPointer || ops[1].reg != MicroReg::floatReg(6 + floatSaves) || ops[3].valueU64 != floatSaves * 16)
                return Result::Error;
            ++floatSaves;
        }
        else if (inst.op == MicroInstrOpcode::LoadRegMem && ops[2].opBits == MicroOpBits::B128)
        {
            if (floatRestores >= 2 || ops[0].reg != MicroReg::floatReg(6 + floatRestores) || ops[1].reg != conv.stackPointer || ops[3].valueU64 != floatRestores * 16)
                return Result::Error;
            ++floatRestores;
        }
        else if (isFramePointerSetup(inst, ops, conv.framePointer, conv.stackPointer))
            ++frameSetups;
    }
    if (pushes != 3 || pops != 3 || floatSaves != 2 || floatRestores != 2 || frameSetups != 1)
        return Result::Error;
}
SWC_TEST_END()

// A body whose whole stack shape is one subtract at entry and one add before
// its return takes the callee-saved float area inside that allocation instead
// of a second one, and needs no frame register: the saves then sit after the
// single allocation, where UWOP_SAVE_XMM128 can describe them.
SWC_TEST_BEGIN(MicroPrologEpilog_FoldsFloatSaveAreaIntoTheBodyAllocation)
{
    constexpr uint64_t K_BODY = 0x40;

    const CallConv& conv = CallConv::get(CallConvKind::WindowsX64);
    MicroBuilder    builder(ctx);

    builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(K_BODY, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadRegMem(MicroReg::floatReg(6), conv.stackPointer, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(K_BODY, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    MicroPrologEpilogPass pass;
    MicroPassManager      passManager;
    passManager.addStartPass(pass);
    MicroPassContext passContext;
    passContext.callConvKind           = CallConvKind::WindowsX64;
    passContext.preservePersistentRegs = true;
    SWC_RESULT(builder.runPasses(passManager, nullptr, passContext));

    SWC_ASSERT(passContext.savedFloatRegMask == (1u << 6));
    uint32_t subs       = 0;
    uint32_t adds       = 0;
    uint32_t pushes     = 0;
    uint64_t allocation = 0;
    uint64_t saveOffset = UINT64_MAX;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::Push || inst.op == MicroInstrOpcode::Pop)
            ++pushes;
        else if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[0].reg == conv.stackPointer)
        {
            if (ops[2].microOp == MicroOp::Subtract)
            {
                ++subs;
                allocation = ops[3].valueU64;
            }
            else if (ops[2].microOp == MicroOp::Add)
            {
                ++adds;
            }
        }
        else if (inst.op == MicroInstrOpcode::LoadMemReg && ops[1].reg == MicroReg::floatReg(6) &&
                 ops[2].opBits == MicroOpBits::B128)
        {
            saveOffset = ops[3].valueU64;
        }
    }

    // One allocation, no frame register, and the save inside it above the body.
    if (subs != 1 || adds != 1 || pushes != 0)
        return Result::Error;
    if (allocation != K_BODY + 16 || saveOffset != K_BODY)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    struct SavedFrameShape
    {
        uint32_t subs       = 0;
        uint32_t adds       = 0;
        uint32_t pushes     = 0;
        uint64_t allocation = 0;
        uint64_t release    = 0;
        uint64_t saveOffset = UINT64_MAX;
    };

    // Runs prolog-epilog on a body whose entry allocation no instruction
    // addresses and which defines the callee-saved xmm6.
    Result runDeadFrameUnderVectorSave(TaskContext& ctx, const bool withCall, SavedFrameShape& outShape)
    {
        constexpr uint64_t K_BODY = 0x48;

        const CallConv& conv = CallConv::get(CallConvKind::WindowsX64);
        MicroBuilder    builder(ctx);
        builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(K_BODY, 64), MicroOp::Subtract, MicroOpBits::B64);
        if (withCall)
            builder.emitCallReg(conv.intReturn, CallConvKind::WindowsX64);
        builder.emitLoadRegReg(MicroReg::floatReg(6), conv.floatReturn, MicroOpBits::B64);
        builder.emitLoadRegReg(conv.floatReturn, MicroReg::floatReg(6), MicroOpBits::B64);
        builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(K_BODY, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        MicroPrologEpilogPass pass;
        MicroPassManager      passManager;
        passManager.addStartPass(pass);
        MicroPassContext passContext;
        passContext.callConvKind           = CallConvKind::WindowsX64;
        passContext.preservePersistentRegs = true;
        passContext.forceFramePointer      = true;
        SWC_RESULT(builder.runPasses(passManager, nullptr, passContext));
        if (passContext.forceFramePointer)
            return Result::Error;

        outShape = {};
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::Push || inst.op == MicroInstrOpcode::Pop)
                ++outShape.pushes;
            else if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[0].reg == conv.stackPointer)
            {
                if (ops[2].microOp == MicroOp::Subtract)
                {
                    ++outShape.subs;
                    outShape.allocation = ops[3].valueU64;
                }
                else if (ops[2].microOp == MicroOp::Add)
                {
                    ++outShape.adds;
                    outShape.release = ops[3].valueU64;
                }
            }
            else if (inst.op == MicroInstrOpcode::LoadMemReg && ops[1].reg == MicroReg::floatReg(6) &&
                     ops[2].opBits == MicroOpBits::B128)
            {
                outShape.saveOffset = ops[3].valueU64;
            }
        }

        return Result::Continue;
    }
}

// Mem-to-reg emptied the frame of a leaf: the dead area goes before the
// vector save is placed, which then takes a 16-byte allocation of its own,
// with no frame register since the body never moves the stack pointer.
SWC_TEST_BEGIN(MicroPrologEpilog_DropsDeadLeafFrameUnderVectorSave)
{
    SavedFrameShape shape;
    SWC_RESULT(runDeadFrameUnderVectorSave(ctx, false, shape));
    if (shape.subs != 1 || shape.adds != 1 || shape.pushes != 0)
        return Result::Error;
    if (shape.allocation != 16 || shape.release != 16 || shape.saveOffset != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// With a call left, the frame keeps the callee's 32-byte shadow space and the
// call alignment (0x48 becomes 0x28), and the vector save folds above that.
SWC_TEST_BEGIN(MicroPrologEpilog_KeepsShadowSpaceUnderVectorSaveOfDeadFrame)
{
    SavedFrameShape shape;
    SWC_RESULT(runDeadFrameUnderVectorSave(ctx, true, shape));
    if (shape.subs != 1 || shape.adds != 1 || shape.pushes != 0)
        return Result::Error;
    // A host that publishes Windows unwind data keeps the save 16-aligned
    // above the call-aligned frame, so the area grows by the padding.
    const bool     windowsUnwind = hostTargetOs() == Runtime::TargetOs::Windows;
    const uint64_t saveOffset    = windowsUnwind ? 0x30 : 0x28;
    const uint64_t allocation    = windowsUnwind ? 0x28 + 32 : 0x28 + 16;
    if (shape.allocation != allocation || shape.release != allocation || shape.saveOffset != saveOffset)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // Collects the xmm registers the UNWIND_INFO records with UWOP_SAVE_XMM128
    // or UWOP_SAVE_XMM128_FAR, and fails on a code the walk cannot size.
    bool collectUnwindXmmSaves(const ByteArray& unwind, uint32_t& outXmmMask)
    {
        outXmmMask = 0;
        if (unwind.size() < 4)
            return false;
        const auto*    bytes = reinterpret_cast<const uint8_t*>(unwind.data());
        const uint32_t count = bytes[2];
        if (unwind.size() < 4 + count * 2)
            return false;
        for (uint32_t slot = 0; slot < count;)
        {
            const uint8_t op   = bytes[4 + slot * 2 + 1] & 0x0F;
            const uint8_t info = bytes[4 + slot * 2 + 1] >> 4;
            switch (op)
            {
                case 0: // UWOP_PUSH_NONVOL
                case 2: // UWOP_ALLOC_SMALL
                case 3: // UWOP_SET_FPREG
                    slot += 1;
                    break;
                case 1: // UWOP_ALLOC_LARGE
                    slot += info ? 3 : 2;
                    break;
                case 8: // UWOP_SAVE_XMM128
                    outXmmMask |= 1u << info;
                    slot += 2;
                    break;
                case 9: // UWOP_SAVE_XMM128_FAR
                    outXmmMask |= 1u << info;
                    slot += 3;
                    break;
                default:
                    return false;
            }
        }
        return true;
    }

    // Plans, sanitizes and encodes for a Windows target a body that keeps the
    // call alignment (its entry allocation is 8 mod 16, as the body plans it
    // before any push), calls, and defines xmm6 and xmm7, then checks that each
    // vector save sits 16-aligned from the final stack pointer and that the
    // unwind codes restore every one of them: a save at 8 mod 16 cannot be
    // written as UWOP_SAVE_XMM128, and an exception walking out of the frame
    // would hand its caller clobbered callee-saved registers.
    Result checkWindowsVectorSavesAreUnwindable(TaskContext& ctx, const uint64_t bodyAllocation, const bool pushesInt)
    {
        CommandLine command = ctx.cmdLine();
        command.targetOs    = Runtime::TargetOs::Windows;
        CompilerInstance compiler(ctx.global(), command);
        TaskContext      targetContext(compiler);
        const CallConv&  conv = CallConv::get(CallConvKind::WindowsX64);
        MicroBuilder     builder(targetContext);

        builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(bodyAllocation, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadMemReg(conv.stackPointer, 0x20, conv.intReturn, MicroOpBits::B64);
        builder.emitCallReg(conv.intReturn, CallConvKind::WindowsX64);
        builder.emitLoadRegReg(MicroReg::floatReg(6), conv.floatReturn, MicroOpBits::B64);
        builder.emitLoadRegReg(MicroReg::floatReg(7), conv.floatReturn, MicroOpBits::B64);
        if (pushesInt)
            builder.emitLoadRegReg(MicroReg::intReg(7), conv.intReturn, MicroOpBits::B64);
        builder.emitCallReg(conv.intReturn, CallConvKind::WindowsX64);
        builder.emitLoadRegReg(conv.floatReturn, MicroReg::floatReg(6), MicroOpBits::B64);
        builder.emitLoadRegReg(conv.floatReturn, MicroReg::floatReg(7), MicroOpBits::B64);
        if (pushesInt)
            builder.emitLoadRegReg(conv.intReturn, MicroReg::intReg(7), MicroOpBits::B64);
        builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(bodyAllocation, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        MicroPrologEpilogPass pass;
        MicroPassManager      passManager;
        passManager.addStartPass(pass);
        MicroPassContext passContext;
        passContext.callConvKind           = CallConvKind::WindowsX64;
        passContext.preservePersistentRegs = true;
        SWC_RESULT(builder.runPasses(passManager, nullptr, passContext));
        SWC_RESULT(runPrologEpilogSanitizePass(builder, false, MicroReg::invalid(), UINT64_MAX, 0, nullptr, CallConvKind::WindowsX64));

        uint64_t pushed     = 0;
        uint64_t allocation = 0;
        uint32_t saveMask   = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::Push)
                pushed += 8;
            else if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[0].reg == conv.stackPointer && ops[2].microOp == MicroOp::Subtract)
                allocation += ops[3].valueU64;
            else if (inst.op == MicroInstrOpcode::LoadMemReg && ops[2].opBits == MicroOpBits::B128 && ops[1].reg.isFloat())
            {
                if (ops[0].reg != conv.stackPointer || (ops[3].valueU64 % 16) != 0)
                    return Result::Error;
                saveMask |= 1u << ops[1].reg.index();
            }
        }

        const uint32_t expected = (1u << 6) | (1u << 7);
        if (saveMask != expected || passContext.savedFloatRegMask != expected)
            return Result::Error;
        // The return address, the pushes and the frame keep every call 16-aligned.
        if ((8 + pushed + allocation) % 16 != 0)
            return Result::Error;

        X64Encoder encoder(targetContext);
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroEmitPass>(builder, &encoder, CallConvKind::WindowsX64));
        ByteArray unwind;
        encoder.buildUnwindInfo(unwind);
        uint32_t unwindMask = 0;
        if (!collectUnwindXmmSaves(unwind, unwindMask) || unwindMask != expected)
            return Result::Error;
        return Result::Continue;
    }
}

#ifdef _WIN32
namespace
{
    Result checkWindowsLeafPrefixJit(TaskContext& ctx, const MachineCode& code)
    {
        JITMemory memory;
        SWC_RESULT(JIT::emit(ctx, memory, code.bytes, {}, code.unwindInfo, nullptr, code.unwindBeginOffset));
        const auto address = reinterpret_cast<DWORD64>(memory.entryPoint());
        DWORD64    image   = 0;
        if (RtlLookupFunctionEntry(address, &image, nullptr) || RtlLookupFunctionEntry(address + code.unwindBeginOffset - 1, &image, nullptr))
            return Result::Error;
        const auto entry = RtlLookupFunctionEntry(address + code.unwindBeginOffset, &image, nullptr);
        if (!entry || image != address || entry->BeginAddress != code.unwindBeginOffset || entry->EndAddress != code.bytes.size())
            return Result::Error;

        // The pushed RBX is at [RSP + 64] after the allocation. The leaf
        // prefix has no entry and the partial prologue describes only its push.
        constexpr DWORD64 savedRbx        = 0x1122334455667788;
        constexpr DWORD64 savedXmm        = 0x8877665544332211;
        DWORD64           callerStack[16] = {};
        callerStack[4]                    = savedXmm;
        callerStack[8]                    = savedRbx;
        callerStack[9]                    = address;
        const auto prologSize             = std::to_integer<uint32_t>(code.unwindInfo[1]);
        for (const bool complete : {false, true})
        {
            CONTEXT registers   = {};
            registers.Rip       = address + code.unwindBeginOffset + (complete ? prologSize : 1);
            registers.Rsp       = reinterpret_cast<DWORD64>(complete ? callerStack : callerStack + 8);
            PVOID   handlerData = nullptr;
            DWORD64 establisher = 0;
            RtlVirtualUnwind(UNW_FLAG_NHANDLER, image, registers.Rip, entry, &registers, &handlerData, &establisher, nullptr);
            if (registers.Rip != address || registers.Rsp != reinterpret_cast<DWORD64>(callerStack + 10) ||
                registers.Rbx != savedRbx || registers.Xmm6.Low != (complete ? savedXmm : 0))
                return Result::Error;
        }

        using Nested        = uint64_t (*)();
        using Guard         = uint64_t (*)(uint64_t, Nested);
        const auto run      = reinterpret_cast<Guard>(memory.entryPoint());
        const auto callback = +[]() -> uint64_t {
            return 53;
        };
        return run(0, callback) == 37 && run(1, callback) == 53 ? Result::Continue : Result::Error;
    }
}
#endif

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_WindowsLeafPrefixHasNoFrameOperations)
{
    enum class Shape
    {
        ExitTaken,
        ExitFallthrough,
        MovesArgumentCopies,
        ReadsSavedCopy,
        GuardReadsFrame,
        DifferentXmmRestore,
        InterleavedBody,
    };
    for (const Shape shape : {Shape::ExitTaken, Shape::ExitFallthrough, Shape::MovesArgumentCopies, Shape::ReadsSavedCopy,
                              Shape::GuardReadsFrame, Shape::DifferentXmmRestore, Shape::InterleavedBody})
    {
        CommandLine command = ctx.cmdLine();
        command.targetOs    = Runtime::TargetOs::Windows;
        CompilerInstance compiler(ctx.global(), command);
        TaskContext      targetContext(compiler);
        MicroBuilder     builder(targetContext);
        auto             backend = Runtime::BuildCfgBackend{};
        backend.optimLevel       = Runtime::BuildCfgBackendOptimLevel::O1;
        builder.setBackendBuildCfg(backend);

        const auto&        conv = CallConv::get(CallConvKind::WindowsX64);
        const MicroReg     rsp  = conv.stackPointer;
        constexpr MicroReg rbx  = MicroReg::intReg(1);
        constexpr MicroReg xmm6 = MicroReg::floatReg(6);
        constexpr MicroReg xmm7 = MicroReg::floatReg(7);
        const auto         exit = builder.createLabel();
        const auto         body = builder.createLabel();
        const auto         gap  = builder.createLabel();
        builder.emitPush(rbx);
        const auto pushRef = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegImm(rsp, ApInt(64, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadMemReg(rsp, 32, xmm6, MicroOpBits::B128);
        const bool hasCopies = shape == Shape::MovesArgumentCopies || shape == Shape::ReadsSavedCopy;
        if (hasCopies)
        {
            builder.emitLoadMemReg(rsp, 48, xmm7, MicroOpBits::B128);
            builder.emitLoadRegReg(xmm6, conv.floatArgRegs[0], MicroOpBits::B128);
            builder.emitLoadRegReg(rbx, conv.intArgRegs[1], MicroOpBits::B64);
        }
        auto condition = shape == Shape::ReadsSavedCopy ? rbx : conv.intArgRegs[0];
        if (shape == Shape::GuardReadsFrame)
        {
            condition = conv.intReturn;
            builder.emitLoadRegMem(condition, rsp, 32, MicroOpBits::B64);
        }
        builder.emitCmpRegImm(condition, ApInt(0, 64), MicroOpBits::B64);
        const bool exitIsTaken = shape == Shape::ExitTaken;
        builder.emitJumpToLabel(exitIsTaken ? MicroCond::Equal : MicroCond::NotEqual, MicroOpBits::B32, exitIsTaken ? exit : body);

        const auto emitExit = [&] {
            builder.emitLoadRegImm(conv.intReturn, ApInt(37, 64), MicroOpBits::B64);
            builder.emitLoadRegMem(xmm6, rsp, shape == Shape::DifferentXmmRestore ? 48 : 32, MicroOpBits::B128);
            builder.emitOpBinaryRegImm(rsp, ApInt(64, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitPop(rbx);
            builder.emitRet();
        };
        if (!exitIsTaken)
            emitExit();
        if (shape == Shape::InterleavedBody)
        {
            builder.placeLabel(gap);
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, body);
        }
        if (!exitIsTaken)
            builder.placeLabel(body);
        builder.emitCmpRegImm(conv.intArgRegs[0], ApInt(2, 64), MicroOpBits::B64);
        if (hasCopies)
        {
            builder.emitLoadRegReg(xmm7, xmm6, MicroOpBits::B128);
            builder.emitCallReg(rbx, CallConvKind::WindowsX64);
            builder.emitLoadRegMem(xmm7, rsp, 48, MicroOpBits::B128);
        }
        else
        {
            builder.emitLoadRegReg(rbx, conv.intArgRegs[0], MicroOpBits::B64);
            builder.emitLoadRegReg(xmm6, conv.floatArgRegs[0], MicroOpBits::B128);
            builder.emitCallReg(conv.intArgRegs[1], CallConvKind::WindowsX64);
        }
        builder.emitLoadRegMem(xmm6, rsp, 32, MicroOpBits::B128);
        builder.emitOpBinaryRegImm(rsp, ApInt(64, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitPop(rbx);
        builder.emitRet();
        if (exitIsTaken)
        {
            builder.placeLabel(exit);
            emitExit();
        }

        X64Encoder                    encoder(targetContext);
        MicroPrologEpilogSanitizePass sanitize;
        MicroColdBlockLayoutPass      layout;
        MicroEmitPass                 emit;
        MicroPassManager              manager;
        manager.addStartPass(sanitize);
        manager.addStartPass(layout);
        manager.addStartPass(emit);
        MicroPassContext context;
        context.callConvKind           = CallConvKind::WindowsX64;
        context.preservePersistentRegs = true;
        SWC_RESULT(builder.runPasses(manager, &encoder, context));

        const bool deferred = exitIsTaken || shape == Shape::ExitFallthrough || shape == Shape::MovesArgumentCopies;
        if (context.windowsUnwindBeginRef.isValid() != deferred || (context.windowsUnwindBeginOffset != 0) != deferred)
            return Result::Error;
        if (deferred && context.windowsUnwindBeginRef != pushRef)
            return Result::Error;

        MachineCode code;
        code.unwindBeginOffset = context.windowsUnwindBeginOffset;
        code.bytes.resize(encoder.size());
        encoder.copyTo(code.bytes);
        encoder.buildUnwindInfo(code.unwindInfo);
        if (code.bytes[code.unwindBeginOffset] != std::byte{0x53} || code.unwindInfo.size() != (hasCopies ? 16 : 12) ||
            code.unwindInfo[2] != (hasCopies ? std::byte{6} : std::byte{4}) || code.unwindInfo[4] != code.unwindInfo[1] ||
            code.unwindInfo[code.unwindInfo.size() - 2] != std::byte{1})
            return Result::Error;
        if (code.unwindBeginOffset && code.bytes[code.unwindBeginOffset - 1] != std::byte{0xC3})
            return Result::Error;
        uint32_t       xmmMask     = 0;
        const uint32_t expectedXmm = (1u << xmm6.index()) | (hasCopies ? (1u << xmm7.index()) : 0u);
        if (!collectUnwindXmmSaves(code.unwindInfo, xmmMask) || xmmMask != expectedXmm)
            return Result::Error;

        const DebugInfoFunctionRecord function{.symbolName = "guard", .machineCode = &code};
        const DebugInfoObjectRequest  request{.ctx = &targetContext, .functions = std::span{&function, 1}};
        DebugInfoObjectResult         metadata;
        SWC_RESULT(DebugInfo::buildObject(request, metadata));
        const auto pdata = std::ranges::find(metadata.sections, ".pdata", &NativeSectionData::name);
        if (pdata == metadata.sections.end() || pdata->relocations.size() != 3 || pdata->relocations[0].addend != code.unwindBeginOffset)
            return Result::Error;
#ifdef _WIN32
        if (deferred)
            SWC_RESULT(checkWindowsLeafPrefixJit(targetContext, code));
#endif
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilog_WindowsVectorSavesStayUnwindableUnderCallAlignment)
{
    SWC_RESULT(checkWindowsVectorSavesAreUnwindable(ctx, 0x28, false));
    SWC_RESULT(checkWindowsVectorSavesAreUnwindable(ctx, 0x28, true));
    SWC_RESULT(checkWindowsVectorSavesAreUnwindable(ctx, 0x58, true));
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilog_RestoresEveryReturnFromOriginalAnchors)
{
    const CallConv& conv  = CallConv::get(CallConvKind::WindowsX64);
    constexpr auto  saved = MicroReg::intReg(7);
    MicroBuilder    builder(ctx);
    const auto      alternate = builder.createLabel();
    // A call prevents leaf remapping from removing the persistent register.
    builder.emitCallReg(conv.intReturn, CallConvKind::WindowsX64);
    const auto originalFirst = builder.instructions().lastInstructionRef();
    builder.emitLoadRegImm(saved, ApInt(17, 64), MicroOpBits::B64);
    builder.emitCmpRegImm(conv.intReturn, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, alternate);
    builder.emitRet();
    const auto firstRet = builder.instructions().lastInstructionRef();
    builder.placeLabel(alternate);
    builder.emitRet();
    const auto secondRet = builder.instructions().lastInstructionRef();

    MicroPrologEpilogPass pass;
    MicroPassManager      manager;
    manager.addStartPass(pass);
    MicroPassContext context;
    context.callConvKind           = CallConvKind::WindowsX64;
    context.preservePersistentRegs = true;
    SWC_RESULT(builder.runPasses(manager, nullptr, context));
    if (builder.instructions().count() != 13)
        return Result::Error;

    const auto& operands = builder.operands();
    const auto  first    = builder.instructions().view().begin();
    if (first->op != MicroInstrOpcode::Push || first->ops(operands)[0].reg != saved)
        return Result::Error;
    const auto  subtractRef = builder.instructions().findNextInstructionRef(first.current);
    const auto* subtract    = builder.instructions().ptr(subtractRef);
    if (!subtract || !Backend::Unittest::isStackAdjust(*subtract, subtract->ops(operands), conv.stackPointer, MicroOp::Subtract, 8) ||
        builder.instructions().findNextInstructionRef(subtractRef) != originalFirst)
        return Result::Error;

    uint32_t returns = 0;
    for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
    {
        if (it->op != MicroInstrOpcode::Ret)
            continue;
        if (returns >= 2 || it.current != (returns ? secondRet : firstRet))
            return Result::Error;
        const auto  popRef = builder.instructions().findPreviousInstructionRef(it.current);
        const auto* pop    = builder.instructions().ptr(popRef);
        if (!pop || pop->op != MicroInstrOpcode::Pop || pop->ops(operands)[0].reg != saved)
            return Result::Error;
        const auto* add = builder.instructions().ptr(builder.instructions().findPreviousInstructionRef(popRef));
        if (!add || !Backend::Unittest::isStackAdjust(*add, add->ops(operands), conv.stackPointer, MicroOp::Add, 8))
            return Result::Error;
        ++returns;
    }
    return returns == 2 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_MergesAdjacentStackAdjustments)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rbp = MicroReg::intReg(5);
    MicroBuilder       builder(ctx);

    builder.emitPush(rbp);
    builder.emitLoadRegReg(rbp, rsp, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rsp, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rsp, ApInt(32, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitNop();
    builder.emitOpBinaryRegImm(rsp, ApInt(24, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rsp, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPrologEpilogSanitizePass(builder));

    if (builder.instructions().count() != 6)
        return Result::Error;

    // Prologue is shaped first (`sub sp, 48`), then the frame pointer is established
    // with `mov rbp, rsp` so it equals the final stack pointer (UWOP_SET_FPREG FrameOffset 0).
    const MicroOperandStorage& operands = builder.operands();
    const MicroInstr*          subInst  = instructionAt(builder, 1);
    const MicroInstr*          fpInst   = instructionAt(builder, 2);
    const MicroInstr*          addInst  = instructionAt(builder, 4);
    if (!subInst || !fpInst || !addInst)
        return Result::Error;

    if (!Backend::Unittest::isStackAdjust(*subInst, subInst->ops(operands), rsp, MicroOp::Subtract, 48))
        return Result::Error;
    if (!isFramePointerMovAfterStackShape(*fpInst, fpInst->ops(operands), rbp, rsp))
        return Result::Error;
    if (!Backend::Unittest::isStackAdjust(*addInst, addInst->ops(operands), rsp, MicroOp::Add, 32))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_DoesNotMergeOutsideEntryExitRegions)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rbp = MicroReg::intReg(5);
    MicroBuilder       builder(ctx);

    builder.emitPush(rbp);
    builder.emitLoadRegReg(rbp, rsp, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rsp, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitNop();
    builder.emitOpBinaryRegImm(rsp, ApInt(32, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rsp, ApInt(32, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPrologEpilogSanitizePass(builder));

    if (builder.instructions().count() != 7)
        return Result::Error;

    // Only the entry-region `sub sp, 16` is part of the prologue; the frame pointer is established
    // right after it. The second `sub sp, 32` sits past the body start and is left untouched.
    const MicroOperandStorage& operands       = builder.operands();
    const MicroInstr*          firstSubInst   = instructionAt(builder, 1);
    const MicroInstr*          fpInst         = instructionAt(builder, 2);
    const MicroInstr*          secondSubInst  = instructionAt(builder, 4);
    const MicroInstr*          epilogueAddIns = instructionAt(builder, 5);
    if (!firstSubInst || !fpInst || !secondSubInst || !epilogueAddIns)
        return Result::Error;

    if (!Backend::Unittest::isStackAdjust(*firstSubInst, firstSubInst->ops(operands), rsp, MicroOp::Subtract, 16))
        return Result::Error;
    if (!isFramePointerMovAfterStackShape(*fpInst, fpInst->ops(operands), rbp, rsp))
        return Result::Error;
    if (!Backend::Unittest::isStackAdjust(*secondSubInst, secondSubInst->ops(operands), rsp, MicroOp::Subtract, 32))
        return Result::Error;
    if (!Backend::Unittest::isStackAdjust(*epilogueAddIns, epilogueAddIns->ops(operands), rsp, MicroOp::Add, 32))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_ExpandsLargeStackAdjustIntoPageProbes)
{
    for (const auto targetOs : {Runtime::TargetOs::Windows, Runtime::TargetOs::Linux})
    {
        constexpr MicroReg rsp     = MicroReg::intReg(4);
        constexpr MicroReg rax     = MicroReg::intReg(0);
        CommandLine        command = ctx.cmdLine();
        command.targetOs           = targetOs;
        CompilerInstance compiler(ctx.global(), command);
        TaskContext      targetContext(compiler);
        MicroBuilder     builder(targetContext);

        builder.emitOpBinaryRegImm(rsp, ApInt(12 * 1024, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runPrologEpilogSanitizePass(builder));

        if (builder.instructions().count() != 5)
            return Result::Error;

        const MicroOperandStorage& operands = builder.operands();
        const MicroInstr*          subInst  = instructionAt(builder, 0);
        const MicroInstr*          probe0   = instructionAt(builder, 1);
        const MicroInstr*          probe1   = instructionAt(builder, 2);
        const MicroInstr*          probe2   = instructionAt(builder, 3);
        const MicroInstr*          retInst  = instructionAt(builder, 4);
        if (!subInst || !probe0 || !probe1 || !probe2 || !retInst)
            return Result::Error;

        if (!Backend::Unittest::isStackAdjust(*subInst, subInst->ops(operands), rsp, MicroOp::Subtract, 12 * 1024ull))
            return Result::Error;
        if (!isStackProbeLoad(*probe0, probe0->ops(operands), rax, rsp, 8 * 1024ull))
            return Result::Error;
        if (!isStackProbeLoad(*probe1, probe1->ops(operands), rax, rsp, 4 * 1024ull))
            return Result::Error;
        if (!isStackProbeLoad(*probe2, probe2->ops(operands), rax, rsp, 0))
            return Result::Error;
        if (retInst->op != MicroInstrOpcode::Ret)
            return Result::Error;
    }
}
SWC_TEST_END()

// A guarded expression can end the entry prologue before local arrays allocate their frame.
// Probe below the old stack pointer without overwriting the live return register or the
// flags produced by the allocation itself.
SWC_TEST_BEGIN(MicroPrologEpilogSanitize_ProbesBodyStackGrowthWithoutClobberingRegisters)
{
    for (const auto targetOs : {Runtime::TargetOs::Windows, Runtime::TargetOs::Linux})
    {
        constexpr MicroReg rsp     = MicroReg::intReg(4);
        constexpr MicroReg rax     = MicroReg::intReg(0);
        CommandLine        command = ctx.cmdLine();
        command.targetOs           = targetOs;
        CompilerInstance compiler(ctx.global(), command);
        TaskContext      targetContext(compiler);
        MicroBuilder     builder(targetContext);

        builder.emitLoadRegImm(rax, ApInt(42, 64), MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rsp, ApInt(12 * 1024, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadMemReg(rsp, 0, rax, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rsp, ApInt(12 * 1024, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runPrologEpilogSanitizePass(builder));
        if (builder.instructions().count() != 8)
            return Result::Error;

        const MicroOperandStorage& operands = builder.operands();
        for (uint32_t page = 1; page <= 3; ++page)
        {
            const MicroInstr* probe = instructionAt(builder, page);
            if (!probe || probe->op != MicroInstrOpcode::CmpMemImm)
                return Result::Error;
            const MicroInstrOperand* ops = probe->ops(operands);
            if (ops[0].reg != rsp || ops[1].opBits != MicroOpBits::B8 ||
                ops[2].valueU64 != 0 - page * 4096ull || ops[3].valueU64 != 0)
                return Result::Error;
        }

        const MicroInstr* allocation = instructionAt(builder, 4);
        if (!allocation || !Backend::Unittest::isStackAdjust(*allocation, allocation->ops(operands), rsp, MicroOp::Subtract, 12 * 1024ull))
            return Result::Error;
        const MicroInstr* store = instructionAt(builder, 5);
        if (!store || store->op != MicroInstrOpcode::LoadMemReg || store->ops(operands)[1].reg != rax)
            return Result::Error;

        SWC_RESULT(runPrologEpilogSanitizePass(builder));
        if (builder.instructions().count() != 8)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_KeepsOnlyLastFramePointerSetupInEntryProlog)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rbp = MicroReg::intReg(5);
    MicroBuilder       builder(ctx);

    builder.emitPush(rbp);
    builder.emitLoadRegReg(rbp, rsp, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rsp, ApInt(32, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadRegReg(rbp, rsp, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPrologEpilogSanitizePass(builder));

    if (builder.instructions().count() != 4)
        return Result::Error;

    // Both setups collapse into a single `mov rbp, rsp` placed after the `sub sp, 32`.
    const MicroOperandStorage& operands   = builder.operands();
    const MicroInstr*          firstInst  = instructionAt(builder, 0);
    const MicroInstr*          secondInst = instructionAt(builder, 1);
    const MicroInstr*          thirdInst  = instructionAt(builder, 2);
    const MicroInstr*          fourthInst = instructionAt(builder, 3);
    if (!firstInst || !secondInst || !thirdInst || !fourthInst)
        return Result::Error;

    if (firstInst->op != MicroInstrOpcode::Push)
        return Result::Error;
    if (!Backend::Unittest::isStackAdjust(*secondInst, secondInst->ops(operands), rsp, MicroOp::Subtract, 32))
        return Result::Error;
    if (!isFramePointerMovAfterStackShape(*thirdInst, thirdInst->ops(operands), rbp, rsp))
        return Result::Error;
    if (fourthInst->op != MicroInstrOpcode::Ret)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_ReinsertsForcedFramePointerSetupWhenMissing)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rbp = MicroReg::intReg(5);
    MicroBuilder       builder(ctx);

    builder.emitPush(rbp);
    builder.emitOpBinaryRegImm(rsp, ApInt(32, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPrologEpilogSanitizePass(builder, true));

    if (builder.instructions().count() != 4)
        return Result::Error;

    // A forced frame pointer with no existing setup is synthesized as `mov rbp, rsp`
    // after the `sub sp, 32` (fp == final stack pointer), not as a `mov rbp, rsp` at the top.
    const MicroOperandStorage& operands   = builder.operands();
    const MicroInstr*          firstInst  = instructionAt(builder, 0);
    const MicroInstr*          secondInst = instructionAt(builder, 1);
    const MicroInstr*          thirdInst  = instructionAt(builder, 2);
    const MicroInstr*          fourthInst = instructionAt(builder, 3);
    if (!firstInst || !secondInst || !thirdInst || !fourthInst)
        return Result::Error;

    if (firstInst->op != MicroInstrOpcode::Push)
        return Result::Error;
    if (!Backend::Unittest::isStackAdjust(*secondInst, secondInst->ops(operands), rsp, MicroOp::Subtract, 32))
        return Result::Error;
    if (!isFramePointerMovAfterStackShape(*thirdInst, thirdInst->ops(operands), rbp, rsp))
        return Result::Error;
    if (fourthInst->op != MicroInstrOpcode::Ret)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_DoesNotTouchFramePointerSetupAfterBodyStarts)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rbp = MicroReg::intReg(5);
    MicroBuilder       builder(ctx);

    builder.emitPush(rbp);
    builder.emitLoadRegReg(rbp, rsp, MicroOpBits::B64);
    builder.emitNop();
    builder.emitLoadRegReg(rbp, rsp, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPrologEpilogSanitizePass(builder));

    if (builder.instructions().count() != 5)
        return Result::Error;

    const MicroOperandStorage& operands    = builder.operands();
    const MicroInstr*          firstSetup  = instructionAt(builder, 1);
    const MicroInstr*          secondSetup = instructionAt(builder, 3);
    if (!firstSetup || !secondSetup)
        return Result::Error;

    if (!isFramePointerSetup(*firstSetup, firstSetup->ops(operands), rbp, rsp))
        return Result::Error;
    if (!isFramePointerSetup(*secondSetup, secondSetup->ops(operands), rbp, rsp))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_MergesMultipleReturnSuffixesAfterRejectedPairs)
{
    constexpr auto     rsp = MicroReg::intReg(4);
    constexpr auto     rbx = MicroReg::intReg(3);
    constexpr uint64_t max = (std::numeric_limits<uint64_t>::max)();
    MicroBuilder       builder(ctx);
    builder.emitNop();
    std::array<MicroInstrRef, 5>      firstAdjusts;
    constexpr std::array<uint64_t, 5> firstAmounts = {8, 16, 32, 4, 4};
    for (uint32_t i = 0; i < firstAmounts.size(); ++i)
    {
        if (i == 3)
            builder.emitPop(rbx);
        builder.emitOpBinaryRegImm(rsp, ApInt(firstAmounts[i], 64), MicroOp::Add, MicroOpBits::B64);
        firstAdjusts[i] = builder.instructions().lastInstructionRef();
    }
    builder.emitRet();
    const auto firstRet = builder.instructions().lastInstructionRef();

    // The overflowing first pair is rejected, then the later pair merges.
    // Restarting must preserve that prefix and its original first reference.
    builder.emitNop();
    builder.emitOpBinaryRegImm(rsp, ApInt(max, 64), MicroOp::Add, MicroOpBits::B64);
    const auto overflow = builder.instructions().lastInstructionRef();
    builder.emitOpBinaryRegImm(rsp, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    const auto combined = builder.instructions().lastInstructionRef();
    builder.emitOpBinaryRegImm(rsp, ApInt(2, 64), MicroOp::Add, MicroOpBits::B64);
    const auto erased = builder.instructions().lastInstructionRef();
    builder.emitRet();
    const auto secondRet = builder.instructions().lastInstructionRef();
    builder.emitRet();
    const auto emptyRet = builder.instructions().lastInstructionRef();

    SWC_RESULT(runPrologEpilogSanitizePass(builder));
    if (builder.instructions().count() != 10 || builder.instructions().ptr(firstAdjusts[1]) ||
        builder.instructions().ptr(firstAdjusts[2]) || builder.instructions().ptr(firstAdjusts[4]) || builder.instructions().ptr(erased))
        return Result::Error;

    const std::array<MicroInstrRef, 4> survivors = {firstAdjusts[0], firstAdjusts[3], overflow, combined};
    constexpr std::array<uint64_t, 4>  amounts   = {56, 8, max, 3};
    for (uint32_t i = 0; i < survivors.size(); ++i)
    {
        const auto* inst = builder.instructions().ptr(survivors[i]);
        if (!inst || !Backend::Unittest::isStackAdjust(*inst, inst->ops(builder.operands()), rsp, MicroOp::Add, amounts[i]))
            return Result::Error;
    }
    const std::array<MicroInstrRef, 3> returns     = {firstRet, secondRet, emptyRet};
    uint32_t                           returnIndex = 0;
    for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
    {
        if (it->op != MicroInstrOpcode::Ret)
            continue;
        if (returnIndex >= returns.size() || it.current != returns[returnIndex++])
            return Result::Error;
    }
    return returnIndex == returns.size() ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_ErasesFrameOfLeafThatNoLongerAddressesIt)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(2);
    MicroBuilder       builder(ctx);

    builder.emitOpBinaryRegImm(rsp, ApInt(48, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadRegReg(rax, rcx, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rsp, ApInt(48, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPrologEpilogSanitizePass(builder));

    const MicroInstr* first  = instructionAt(builder, 0);
    const MicroInstr* second = instructionAt(builder, 1);
    if (builder.instructions().count() != 2 || !first || !second)
        return Result::Error;
    if (first->op != MicroInstrOpcode::LoadRegReg || second->op != MicroInstrOpcode::Ret)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_PreservesAddressedFrameAndCallAlignment)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rax = MicroReg::intReg(0);

    // A stack access keeps its frame; a Swag call needs only call alignment.
    for (uint32_t variant = 0; variant < 2; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegImm(rsp, ApInt(56, 64), MicroOp::Subtract, MicroOpBits::B64);
        if (variant == 0)
            builder.emitLoadRegMem(rax, rsp, 8, MicroOpBits::B64);
        else
            builder.emitCallReg(rax, CallConvKind::Swag);
        builder.emitOpBinaryRegImm(rsp, ApInt(56, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runPrologEpilogSanitizePass(builder));

        const MicroInstr* sub = instructionAt(builder, 0);
        const MicroInstr* add = instructionAt(builder, 2);
        if (builder.instructions().count() != 4 || !sub || !add)
            return Result::Error;
        const uint64_t expectedFrame = variant == 0 ? 56 : 8;
        if (!Backend::Unittest::isStackAdjust(*sub, sub->ops(builder.operands()), rsp, MicroOp::Subtract, expectedFrame) ||
            !Backend::Unittest::isStackAdjust(*add, add->ops(builder.operands()), rsp, MicroOp::Add, expectedFrame))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_CompactsUnusedStackPrefix)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(2);

    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegImm(rsp, ApInt(200, 64), MicroOp::Subtract, MicroOpBits::B64);
        if (variant == 1)
            builder.emitLoadRegMem(rax, rsp, 40, MicroOpBits::B64);
        else if (variant == 2)
            builder.emitLoadAddressRegMem(rax, rsp, 168, MicroOpBits::B64);
        else
            builder.emitLoadRegMem(rax, rsp, 168, MicroOpBits::B64);
        builder.emitLoadMemReg(rsp, 176, rax, MicroOpBits::B64);
        builder.emitCallReg(rcx, CallConvKind::Swag);
        builder.emitLoadRegMem(rax, rsp, 184, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rsp, ApInt(200, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runPrologEpilogSanitizePass(builder, false, variant == 3 ? MicroReg::intReg(3) : MicroReg::invalid(), 168, 192));
        const uint64_t expectedFrame  = 200;
        const uint64_t expectedOffset = variant == 1 ? 40 : 168;
        const auto*    sub            = instructionAt(builder, 0);
        const auto*    first          = instructionAt(builder, 1);
        const auto*    store          = instructionAt(builder, 2);
        const auto*    last           = instructionAt(builder, 4);
        const auto*    add            = instructionAt(builder, 5);
        if (builder.instructions().count() != 7 || !sub || !first || !store || !last || !add ||
            !Backend::Unittest::isStackAdjust(*sub, sub->ops(builder.operands()), rsp, MicroOp::Subtract, expectedFrame) ||
            !Backend::Unittest::isStackAdjust(*add, add->ops(builder.operands()), rsp, MicroOp::Add, expectedFrame) ||
            first->ops(builder.operands())[3].valueU64 != expectedOffset ||
            store->ops(builder.operands())[3].valueU64 != 176 ||
            last->ops(builder.operands())[3].valueU64 != 184)
            return Result::Error;
    }

    // A stack argument belongs to the call ABI, even when the other accesses
    // belong to the allocator's spill area.
    MicroBuilder outgoing(ctx);
    outgoing.emitOpBinaryRegImm(rsp, ApInt(200, 64), MicroOp::Subtract, MicroOpBits::B64);
    outgoing.emitLoadMemReg(rsp, 48, rax, MicroOpBits::B64);
    outgoing.emitLoadMemReg(rsp, 168, rcx, MicroOpBits::B64);
    outgoing.emitCallReg(rcx, CallConvKind::Swag);
    outgoing.emitLoadRegMem(rax, rsp, 168, MicroOpBits::B64);
    outgoing.emitOpBinaryRegImm(rsp, ApInt(200, 64), MicroOp::Add, MicroOpBits::B64);
    outgoing.emitRet();
    SWC_RESULT(runPrologEpilogSanitizePass(outgoing, false, MicroReg::invalid(), 168, 176));
    const auto* outgoingSub   = instructionAt(outgoing, 0);
    const auto* outgoingStore = instructionAt(outgoing, 1);
    if (!outgoingSub || !outgoingStore ||
        !Backend::Unittest::isStackAdjust(*outgoingSub, outgoingSub->ops(outgoing.operands()), rsp, MicroOp::Subtract, 200) ||
        outgoingStore->ops(outgoing.operands())[3].valueU64 != 48)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The busiest allocator home moves below the locals, within reach of a one-byte displacement.
// An address that may lie outside the locals keeps the frame as allocated.
SWC_TEST_BEGIN(MicroPrologEpilogSanitize_PlacesUsedHomesBelowLocals)
{
    constexpr MicroReg rsp       = MicroReg::intReg(4);
    constexpr MicroReg rax       = MicroReg::intReg(0);
    constexpr uint64_t frameSize = 0x140;
    constexpr uint64_t locals    = 0x20;
    constexpr uint64_t homes     = 0x120;

    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegImm(rsp, ApInt(frameSize, 64), MicroOp::Subtract, MicroOpBits::B64);
        // An outgoing argument, a local, its address, then the homes and an incoming argument.
        builder.emitLoadMemReg(rsp, 8, rax, MicroOpBits::B64);
        builder.emitLoadMemReg(rsp, locals, rax, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(rax, rsp, variant == 1 ? frameSize + 8 : homes, MicroOpBits::B64);
        builder.emitLoadMemReg(rsp, homes, rax, MicroOpBits::B64);
        for (uint32_t use = 0; use < 3; ++use)
            builder.emitLoadRegMem(rax, rsp, homes + 0x18, MicroOpBits::B64);
        builder.emitLoadRegMem(rax, rsp, frameSize + 8, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rsp, ApInt(frameSize, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        MicroPrologEpilogSanitizePass pass;
        MicroPassManager              passManager;
        passManager.addStartPass(pass);
        MicroPassContext passContext;
        passContext.callConvKind                = CallConvKind::Swag;
        passContext.localStackBaseFolded        = variant != 2;
        passContext.foldedLocalsOffset          = locals;
        passContext.foldedLocalsOwnAllAddresses = variant != 3;
        passContext.spillAreaLo                 = homes;
        passContext.spillAreaHi                 = frameSize;
        passContext.spillFrameEntryLo           = static_cast<int64_t>(homes) - static_cast<int64_t>(frameSize);
        passContext.spillFrameEntryHi           = 0;
        SWC_RESULT(builder.runPasses(passManager, nullptr, passContext));

        // The block of the two used cells sits below the locals, the busiest cell first.
        const bool                    moved    = variant == 0;
        const std::array<uint64_t, 8> expected = moved ? std::array<uint64_t, 8>{8, locals + 16, homes + 16, locals + 8, locals, locals, locals, frameSize + 8}
                                                       : std::array<uint64_t, 8>{8, locals, variant == 1 ? frameSize + 8 : homes, homes, homes + 0x18, homes + 0x18, homes + 0x18, frameSize + 8};
        for (uint32_t index = 0; index < expected.size(); ++index)
        {
            const MicroInstr* inst = instructionAt(builder, index + 1);
            if (!inst || inst->ops(builder.operands())[MicroInstr::info(inst->op).memOffsetOperandIndex].valueU64 != expected[index])
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_TrimsEmptyCallFrameForCalleeConvention)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rbx = MicroReg::intReg(1);
    for (const auto calleeKind : {CallConvKind::Swag, CallConvKind::WindowsX64})
    {
        for (const bool savedRegister : {false, true})
        {
            for (uint32_t variant = 0; variant < 4; ++variant)
            {
                const uint64_t alignmentBytes    = savedRegister ? 0 : 8;
                const uint64_t originalSize      = 128 + alignmentBytes;
                const bool     hasStackAccess    = variant == 2;
                const bool     takesStackAddress = variant == 3;
                const uint64_t retainedSize      = hasStackAccess || takesStackAddress ? originalSize : CallConv::get(calleeKind).stackShadowSpace + alignmentBytes;
                MicroBuilder   builder(ctx);
                if (savedRegister)
                    builder.emitPush(rbx);
                builder.emitOpBinaryRegImm(rsp, ApInt(originalSize, 64), MicroOp::Subtract, MicroOpBits::B64);
                if (savedRegister)
                    builder.emitLoadRegImm(rbx, ApInt(1, 64), MicroOpBits::B64);
                if (hasStackAccess)
                    builder.emitLoadMemReg(rsp, 64, rax, MicroOpBits::B64);
                if (takesStackAddress)
                    builder.emitLoadAddressRegMem(rax, rsp, 64, MicroOpBits::B64);
                // A preceding call with no shadow space must not hide the next one's need.
                builder.emitCallReg(savedRegister ? rbx : rax, CallConvKind::Swag, 0, 0);
                builder.emitCallReg(savedRegister ? rbx : rax, calleeKind, 0, 0);
                builder.emitOpBinaryRegImm(rsp, ApInt(originalSize, 64), MicroOp::Add, MicroOpBits::B64);
                if (savedRegister)
                    builder.emitPop(rbx);
                builder.emitRet();

                MicroPrologEpilogSanitizePass pass;
                MicroPassManager              passes;
                passes.addStartPass(pass);
                MicroPassContext passCtx;
                passCtx.callConvKind         = CallConvKind::Swag;
                passCtx.localStackBaseFolded = variant == 1;
                SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
                uint32_t adjustments = 0;
                for (const auto& inst : builder.instructions().view())
                {
                    const auto* ops = inst.ops(builder.operands());
                    if (inst.op != MicroInstrOpcode::OpBinaryRegImm || ops[0].reg != rsp)
                        continue;
                    if (!retainedSize || ops[3].valueU64 != retainedSize)
                        return Result::Error;
                    ++adjustments;
                }
                if (adjustments != (retainedSize ? 2u : 0u))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_ReservesBodyCallFrame)
{
    constexpr MicroReg rsp  = MicroReg::intReg(4);
    constexpr MicroReg rbp  = MicroReg::intReg(5);
    constexpr MicroReg rbx  = MicroReg::intReg(3);
    constexpr MicroReg rax  = MicroReg::intReg(0);
    constexpr MicroReg rcx  = MicroReg::intReg(2);
    constexpr MicroReg xmm6 = MicroReg::floatReg(6);

    for (uint32_t variant = 0; variant < 6; ++variant)
    {
        const auto     kind    = variant < 3 ? CallConvKind::WindowsX64 : CallConvKind::Swag;
        const auto     mode    = variant % 3;
        const uint64_t reserve = CallConv::get(kind).stackShadowSpace + 8;
        MicroBuilder   builder(ctx);
        builder.emitPush(rbp);
        builder.emitPush(rbx);
        builder.emitOpBinaryRegImm(rsp, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadRegReg(rbp, rsp, MicroOpBits::B64);
        builder.emitLoadMemReg(rsp, 0, xmm6, MicroOpBits::B128);
        builder.emitOpBinaryRegImm(rsp, ApInt(256, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadRegReg(rbx, rsp, MicroOpBits::B64);
        builder.emitLoadMemReg(rsp, 248, rax, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rsp, ApInt(reserve, 64), MicroOp::Subtract, MicroOpBits::B64);
        if (mode == 1)
            builder.emitLoadMemReg(rsp, 48, rax, MicroOpBits::B64);
        if (mode == 2)
            builder.emitLoadRegReg(rcx, rsp, MicroOpBits::B64);
        builder.emitCallReg(rax, kind);
        builder.emitOpBinaryRegImm(rsp, ApInt(reserve, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadRegMem(rcx, rsp, 248, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rsp, ApInt(144, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(rcx, rsp, 16, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rsp, ApInt(reserve, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCallReg(rcx, kind);
        builder.emitOpBinaryRegImm(rsp, ApInt(400 + reserve, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadRegMem(xmm6, rsp, 0, MicroOpBits::B128);
        builder.emitOpBinaryRegImm(rsp, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitPop(rbx);
        builder.emitPop(rbp);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPrologEpilogSanitizePass(builder, false, rbx, UINT64_MAX, 0, &encoder, kind));
        uint32_t callAdds        = 0;
        uint32_t tailSubs        = 0;
        uint32_t rebasedAccesses = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            callAdds += Backend::Unittest::isStackAdjust(inst, ops, rsp, MicroOp::Add, reserve);
            tailSubs += Backend::Unittest::isStackAdjust(inst, ops, rsp, MicroOp::Subtract, mode == 0 ? 144 - reserve : 144);
            if (ops && (inst.op == MicroInstrOpcode::LoadRegMem || inst.op == MicroInstrOpcode::LoadMemReg) &&
                ops[inst.op == MicroInstrOpcode::LoadRegMem ? 1 : 0].reg == rsp &&
                ops[3].valueU64 == (mode == 0 ? 248 + reserve : 248))
                ++rebasedAccesses;
        }
        if (callAdds != (mode == 0 ? 0u : 1u) || tailSubs != 1 || rebasedAccesses != 2)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The first call frame can follow the saved stack base directly. That subtract is
// erased with the other call frames, so the reserve must not be anchored on it.
SWC_TEST_BEGIN(MicroPrologEpilogSanitize_ReservesBodyCallFrameWhenFirstCallFollowsStackBase)
{
    constexpr MicroReg rsp  = MicroReg::intReg(4);
    constexpr MicroReg rbp  = MicroReg::intReg(5);
    constexpr MicroReg rbx  = MicroReg::intReg(3);
    constexpr MicroReg rax  = MicroReg::intReg(0);
    constexpr MicroReg rcx  = MicroReg::intReg(2);
    constexpr MicroReg xmm6 = MicroReg::floatReg(6);

    for (const CallConvKind kind : {CallConvKind::WindowsX64, CallConvKind::Swag})
    {
        const uint64_t reserve = CallConv::get(kind).stackShadowSpace + 8;
        MicroBuilder   builder(ctx);
        builder.emitPush(rbp);
        builder.emitPush(rbx);
        builder.emitOpBinaryRegImm(rsp, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadRegReg(rbp, rsp, MicroOpBits::B64);
        builder.emitLoadMemReg(rsp, 0, xmm6, MicroOpBits::B128);
        builder.emitOpBinaryRegImm(rsp, ApInt(256, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadRegReg(rbx, rsp, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rsp, ApInt(reserve, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCallReg(rax, kind);
        builder.emitOpBinaryRegImm(rsp, ApInt(reserve, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rsp, ApInt(144, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(rcx, rsp, 16, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rsp, ApInt(reserve, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCallReg(rcx, kind);
        builder.emitOpBinaryRegImm(rsp, ApInt(400 + reserve, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadRegMem(xmm6, rsp, 0, MicroOpBits::B128);
        builder.emitOpBinaryRegImm(rsp, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitPop(rbx);
        builder.emitPop(rbp);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPrologEpilogSanitizePass(builder, false, rbx, UINT64_MAX, 0, &encoder, kind));

        // The reserve sits right after the base copy, directly before the first
        // call, and the call frame it replaces is gone.
        const MicroOperandStorage& operands = builder.operands();
        uint32_t                   index    = 0;
        uint32_t                   baseAt   = UINT32_MAX;
        uint32_t                   callAdds = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(operands);
            if (baseAt == UINT32_MAX && inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg == rbx && ops[1].reg == rsp)
                baseAt = index;
            callAdds += Backend::Unittest::isStackAdjust(inst, ops, rsp, MicroOp::Add, reserve);
            ++index;
        }
        if (baseAt == UINT32_MAX || callAdds != 0 || index != builder.instructions().count())
            return Result::Error;

        const MicroInstr* reserved = instructionAt(builder, baseAt + 1);
        const MicroInstr* call     = instructionAt(builder, baseAt + 2);
        if (!reserved || !call ||
            !Backend::Unittest::isStackAdjust(*reserved, reserved->ops(operands), rsp, MicroOp::Subtract, reserve) ||
            !MicroInstr::info(call->op).flags.has(MicroInstrFlagsE::IsCallInstruction))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_HoistsSingleLoopCallFrame)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(2);

    for (uint32_t mode = 0; mode < 3; ++mode)
    {
        MicroBuilder builder(ctx);
        const auto   outer     = builder.createLabel();
        const auto   inner     = builder.createLabel();
        const auto   earlyExit = builder.createLabel();
        builder.emitLoadRegImm(rcx, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(outer);
        const MicroInstrRef outerRef = builder.instructions().lastInstructionRef();
        builder.placeLabel(inner);
        if (mode == 1)
            builder.emitLoadMemReg(rsp, 8, rcx, MicroOpBits::B64);
        if (mode == 2)
        {
            builder.emitCmpRegImm(rcx, ApInt(9, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, earlyExit);
        }
        builder.emitOpBinaryRegImm(rsp, ApInt(56, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadMemReg(rsp, 48, rcx, MicroOpBits::B64);
        builder.emitCallReg(rax, CallConvKind::Swag);
        builder.emitOpBinaryRegImm(rsp, ApInt(56, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rcx, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(rcx, ApInt(2, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, inner);
        builder.emitCmpRegImm(rcx, ApInt(3, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, outer);
        const MicroInstrRef outerJumpRef = builder.instructions().lastInstructionRef();
        builder.placeLabel(earlyExit);
        builder.emitRet();

        X64Encoder encoder(ctx);
        SWC_RESULT(runPrologEpilogSanitizePass(builder, false, MicroReg::invalid(), UINT64_MAX, 0, &encoder));
        uint32_t index      = 0;
        uint32_t outerIndex = UINT32_MAX;
        uint32_t jumpIndex  = UINT32_MAX;
        uint32_t subIndex   = UINT32_MAX;
        uint32_t addIndex   = UINT32_MAX;
        for (auto it = builder.instructions().view().begin(), end = builder.instructions().view().end(); it != end; ++it, ++index)
        {
            if (it.current == outerRef)
                outerIndex = index;
            if (it.current == outerJumpRef)
                jumpIndex = index;
            const auto* ops = it->ops(builder.operands());
            if (Backend::Unittest::isStackAdjust(*it, ops, rsp, MicroOp::Subtract, 56))
                subIndex = index;
            if (Backend::Unittest::isStackAdjust(*it, ops, rsp, MicroOp::Add, 56))
                addIndex = index;
        }
        if (outerIndex == UINT32_MAX || jumpIndex == UINT32_MAX || subIndex == UINT32_MAX || addIndex == UINT32_MAX ||
            (mode != 0 ? (subIndex < outerIndex || addIndex > jumpIndex) : (subIndex >= outerIndex || addIndex <= jumpIndex)))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_DropsSaveOfRegisterTheBodyNoLongerNames)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rbx = MicroReg::intReg(1);
    constexpr MicroReg r12 = MicroReg::intReg(12);
    MicroBuilder       builder(ctx);

    // rbx is used and keeps its save; r12 is not. The stack access keeps the frame,
    // which grows by the freed slot so its address and call alignment stay unchanged.
    builder.emitPush(rbx);
    builder.emitPush(r12);
    builder.emitOpBinaryRegImm(rsp, ApInt(40, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadRegReg(rbx, rax, MicroOpBits::B64);
    builder.emitLoadMemReg(rsp, 8, rax, MicroOpBits::B64);
    builder.emitCallReg(rax, CallConvKind::Swag);
    builder.emitLoadRegReg(rax, rbx, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rsp, ApInt(40, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitPop(r12);
    builder.emitPop(rbx);
    builder.emitRet();

    SWC_RESULT(runPrologEpilogSanitizePass(builder));

    const MicroOperandStorage& operands = builder.operands();
    const MicroInstr*          push     = instructionAt(builder, 0);
    const MicroInstr*          sub      = instructionAt(builder, 1);
    const MicroInstr*          store    = instructionAt(builder, 3);
    const MicroInstr*          add      = instructionAt(builder, 6);
    const MicroInstr*          pop      = instructionAt(builder, 7);
    if (builder.instructions().count() != 9 || !push || !sub || !store || !add || !pop)
        return Result::Error;
    if (store->op != MicroInstrOpcode::LoadMemReg || store->ops(operands)[3].valueU64 != 8)
        return Result::Error;
    if (push->op != MicroInstrOpcode::Push || push->ops(operands)[0].reg != rbx)
        return Result::Error;
    if (pop->op != MicroInstrOpcode::Pop || pop->ops(operands)[0].reg != rbx)
        return Result::Error;
    if (!Backend::Unittest::isStackAdjust(*sub, sub->ops(operands), rsp, MicroOp::Subtract, 48) ||
        !Backend::Unittest::isStackAdjust(*add, add->ops(operands), rsp, MicroOp::Add, 48))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_LeafWithOnlyUnusedSavesKeepsNoPrologue)
{
    constexpr MicroReg rsp = MicroReg::intReg(4);
    constexpr MicroReg rax = MicroReg::intReg(0);
    constexpr MicroReg rcx = MicroReg::intReg(2);
    constexpr MicroReg r12 = MicroReg::intReg(12);
    MicroBuilder       builder(ctx);

    // Two returns, each with its own release.
    builder.emitPush(r12);
    builder.emitOpBinaryRegImm(rsp, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadRegReg(rax, rcx, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rsp, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitPop(r12);
    builder.emitRet();
    builder.emitLoadRegReg(rcx, rax, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rsp, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitPop(r12);
    builder.emitRet();

    SWC_RESULT(runPrologEpilogSanitizePass(builder));

    if (builder.instructions().count() != 4)
        return Result::Error;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::LoadRegReg && inst.op != MicroInstrOpcode::Ret)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_SharesIdenticalFloatRestoreTails)
{
    const MicroReg     rsp  = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg rax  = MicroReg::intReg(0);
    constexpr MicroReg xmm0 = MicroReg::floatReg(0);
    constexpr MicroReg xmm1 = MicroReg::floatReg(1);
    constexpr MicroReg xmm6 = MicroReg::floatReg(6);
    constexpr MicroReg xmm7 = MicroReg::floatReg(7);

    for (uint32_t variant = 0; variant < 2; ++variant)
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef second = builder.createLabel();
        builder.emitOpBinaryRegImm(rsp, ApInt(80, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadMemReg(rsp, 32, xmm6, MicroOpBits::B128);
        builder.emitLoadMemReg(rsp, 48, xmm7, MicroOpBits::B128);
        builder.emitLoadRegReg(xmm0, xmm6, MicroOpBits::B64);
        builder.emitLoadRegReg(xmm1, xmm7, MicroOpBits::B64);
        builder.emitCmpRegImm(rax, ApInt(0, 32), MicroOpBits::B32);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, second);
        builder.emitLoadRegMem(xmm6, rsp, 32, MicroOpBits::B128);
        builder.emitLoadRegMem(xmm7, rsp, 48, MicroOpBits::B128);
        builder.emitOpBinaryRegImm(rsp, ApInt(80, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();
        builder.placeLabel(second);
        builder.emitLoadRegMem(xmm6, rsp, 32, MicroOpBits::B128);
        builder.emitLoadRegMem(xmm7, rsp, variant == 0 ? 48 : 64, MicroOpBits::B128);
        builder.emitOpBinaryRegImm(rsp, ApInt(80, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runPrologEpilogSanitizePass(builder));
        uint32_t returns  = 0;
        uint32_t restores = 0;
        uint32_t jumps    = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            returns += inst.op == MicroInstrOpcode::Ret;
            restores += inst.op == MicroInstrOpcode::LoadRegMem;
            jumps += inst.op == MicroInstrOpcode::JumpCond;
        }
        if (returns != (variant == 0 ? 1u : 2u) || restores != (variant == 0 ? 2u : 4u) ||
            jumps != (variant == 0 ? 2u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPrologEpilogSanitize_TailCallsOnlyDeallocateUnusedAlignmentSlots)
{
    enum class Shape
    {
        Direct,
        StackArgument,
        DifferentAbi,
        UnknownPrototype,
        LiveFlags,
        Debug,
        Windows,
    };

    for (auto shape : {Shape::Direct, Shape::StackArgument, Shape::DifferentAbi, Shape::UnknownPrototype,
                       Shape::LiveFlags, Shape::Debug, Shape::Windows})
    {
        using enum Shape;
        CommandLine command = ctx.cmdLine();
        command.targetOs    = shape == Windows ? Runtime::TargetOs::Windows : Runtime::TargetOs::Linux;
        CompilerInstance         compiler(ctx.global(), command);
        TaskContext              targetContext(compiler);
        MicroBuilder             builder(targetContext);
        Runtime::BuildCfgBackend backend{};
        backend.optimLevel = Runtime::BuildCfgBackendOptimLevel::O1;
        backend.debugInfo  = shape == Debug;
        builder.setBackendBuildCfg(backend);

        constexpr MicroReg rsp = MicroReg::intReg(4);
        constexpr MicroReg rdi = MicroReg::intReg(7);
        SymbolFunction     callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        builder.emitOpBinaryRegImm(rsp, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadRegImm(rdi, ApInt(42, 64), MicroOpBits::B64);
        if (shape == StackArgument)
            builder.emitLoadMemReg(rsp, 0, rdi, MicroOpBits::B64);
        if (shape == LiveFlags)
            builder.emitLoadCondRegReg(rdi, MicroReg::intReg(6), MicroCond::Equal, MicroOpBits::B64);
        builder.emitCallLocal(&callee, shape == DifferentAbi ? CallConvKind::Swag : CallConvKind::SystemVAMD64, 1, 0, shape != UnknownPrototype);
        const auto callRef = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegImm(rsp, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        MicroPrologEpilogSanitizePass pass;
        MicroPassManager              manager;
        manager.addStartPass(pass);
        MicroPassContext context;
        context.callConvKind           = CallConvKind::SystemVAMD64;
        context.preservePersistentRegs = true;
        SWC_RESULT(builder.runPasses(manager, nullptr, context));
        const auto* call     = builder.instructions().ptr(callRef);
        const auto  expected = shape == Direct ? MicroInstrOpcode::TailCall : MicroInstrOpcode::CallLocal;
        if (!call || call->op != expected || builder.codeRelocations().size() != 1 || builder.codeRelocations().front().instructionRef != callRef)
            return Result::Error;
        if (shape == Direct)
        {
            const auto& graph = builder.controlFlowGraph();
            if (builder.instructions().count() != 2 || builder.instructions().lastInstructionRef() != callRef ||
                !graph.supportsDeadCodeLiveness() || !graph.successors(graph.indexOf(callRef)).empty())
                return Result::Error;
        }
    }
}
SWC_TEST_END()

// A closure adapter forwards its arguments and calls the target it loaded into a register. With
// the alignment slot as its whole frame, the call jumps through that register. A target held in
// a register the caller expects back, or a System V call whose prototype is unknown, keeps the
// frame.
SWC_TEST_BEGIN(MicroPrologEpilogSanitize_IndirectTailCallJumpsThroughItsTarget)
{
    enum class Shape
    {
        Volatile,
        Persistent,
        SystemV,
    };

    for (auto shape : {Shape::Volatile, Shape::Persistent, Shape::SystemV})
    {
        using enum Shape;
        CommandLine command = ctx.cmdLine();
        command.targetOs    = Runtime::TargetOs::Linux;
        CompilerInstance         compiler(ctx.global(), command);
        TaskContext              targetContext(compiler);
        MicroBuilder             builder(targetContext);
        Runtime::BuildCfgBackend backend{};
        backend.optimLevel = Runtime::BuildCfgBackendOptimLevel::O1;
        builder.setBackendBuildCfg(backend);

        constexpr MicroReg rsp = MicroReg::intReg(4);
        constexpr MicroReg rcx = MicroReg::intReg(1);
        constexpr MicroReg rdx = MicroReg::intReg(2);
        // The global Swag convention follows the outer test command. Use a target register
        // that is volatile in both Windows and Linux Swag conventions.
        const MicroReg     target = shape == Persistent ? MicroReg::intReg(15) : MicroReg::intReg(11);
        const CallConvKind conv   = shape == SystemV ? CallConvKind::SystemVAMD64 : CallConvKind::Swag;
        builder.emitOpBinaryRegImm(rsp, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadRegMem(target, rcx, 0, MicroOpBits::B64);
        builder.emitLoadRegReg(rcx, rdx, MicroOpBits::B64);
        builder.emitCallReg(target, conv, 1, {});
        const auto callRef = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegImm(rsp, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        MicroPrologEpilogSanitizePass pass;
        MicroPassManager              manager;
        manager.addStartPass(pass);
        MicroPassContext context;
        context.callConvKind           = conv;
        context.preservePersistentRegs = true;
        SWC_RESULT(builder.runPasses(manager, nullptr, context));

        const auto* call     = builder.instructions().ptr(callRef);
        const auto  expected = shape == Volatile ? MicroInstrOpcode::TailCallIndirect : MicroInstrOpcode::CallIndirect;
        if (!call || call->op != expected || call->ops(builder.operands())[0].reg != target)
            return Result::Error;
        if (shape == Volatile)
        {
            const auto& graph = builder.controlFlowGraph();
            if (builder.instructions().count() != 3 || builder.instructions().lastInstructionRef() != callRef ||
                !graph.supportsDeadCodeLiveness() || !graph.successors(graph.indexOf(callRef)).empty())
                return Result::Error;
        }
    }
}
SWC_TEST_END()

// A fast path that returns before the call keeps no frame either: the call that ends the slow
// path jumps, and the other return leaves without a stack adjustment. A second call that is not
// in tail position keeps the frame.
SWC_TEST_BEGIN(MicroPrologEpilogSanitize_TailCallDropsTheFrameOfEarlyReturns)
{
    for (const bool secondCall : {false, true})
    {
        CommandLine command = ctx.cmdLine();
        command.targetOs    = Runtime::TargetOs::Linux;
        CompilerInstance         compiler(ctx.global(), command);
        TaskContext              targetContext(compiler);
        MicroBuilder             builder(targetContext);
        Runtime::BuildCfgBackend backend{};
        backend.optimLevel = Runtime::BuildCfgBackendOptimLevel::O1;
        builder.setBackendBuildCfg(backend);

        constexpr MicroReg  rsp = MicroReg::intReg(4);
        constexpr MicroReg  rax = MicroReg::intReg(0);
        constexpr MicroReg  rdi = MicroReg::intReg(7);
        SymbolFunction      callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        const MicroLabelRef fast = builder.createLabel();
        builder.emitOpBinaryRegImm(rsp, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCmpRegImm(rdi, ApInt(32, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, fast);
        if (secondCall)
            builder.emitCallLocal(&callee, CallConvKind::SystemVAMD64, 1, 0, true);
        builder.emitCallLocal(&callee, CallConvKind::SystemVAMD64, 1, 0, true);
        const auto callRef = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegImm(rsp, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();
        builder.placeLabel(fast);
        builder.emitLoadRegImm(rax, ApInt(1, 64), MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rsp, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        MicroPrologEpilogSanitizePass pass;
        MicroPassManager              manager;
        manager.addStartPass(pass);
        MicroPassContext context;
        context.callConvKind           = CallConvKind::SystemVAMD64;
        context.preservePersistentRegs = true;
        SWC_RESULT(builder.runPasses(manager, nullptr, context));

        const auto* call = builder.instructions().ptr(callRef);
        if (!call || call->op != (secondCall ? MicroInstrOpcode::CallLocal : MicroInstrOpcode::TailCall))
            return Result::Error;
        size_t adjustments = 0;
        size_t returns     = 0;
        for (const auto& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[0].reg == rsp)
                adjustments++;
            if (inst.op == MicroInstrOpcode::Ret)
                returns++;
        }

        if (secondCall ? adjustments == 0 : (adjustments != 0 || returns != 1))
            return Result::Error;
    }
}
SWC_TEST_END()

// An entry test that loads into a saved register before its early return keeps the frame off
// that return: the copy of an argument moves behind the pushes, the load goes to a scratch
// register the function never names, and the saved register gets it back after the pushes.
SWC_TEST_BEGIN(MicroPrologEpilogSanitize_ShrinkWrapRenamesSavedRegistersOfTheEntryTest)
{
    CommandLine command = ctx.cmdLine();
    command.targetOs    = Runtime::TargetOs::Linux;
    CompilerInstance         compiler(ctx.global(), command);
    TaskContext              targetContext(compiler);
    MicroBuilder             builder(targetContext);
    Runtime::BuildCfgBackend backend{};
    backend.optimLevel = Runtime::BuildCfgBackendOptimLevel::O1;
    builder.setBackendBuildCfg(backend);

    constexpr MicroReg  rsp = MicroReg::intReg(4);
    constexpr MicroReg  rax = MicroReg::intReg(0);
    constexpr MicroReg  rbx = MicroReg::intReg(1);
    constexpr MicroReg  rsi = MicroReg::intReg(6);
    constexpr MicroReg  rdi = MicroReg::intReg(7);
    constexpr MicroReg  r12 = MicroReg::intReg(12);
    SymbolFunction      callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    const MicroLabelRef body = builder.createLabel();
    builder.emitPush(rbx);
    builder.emitPush(r12);
    builder.emitOpBinaryRegImm(rsp, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadRegReg(r12, rsi, MicroOpBits::B64);
    builder.emitLoadRegMem(rbx, rdi, 0x20, MicroOpBits::B64);
    builder.emitCmpRegImm(rbx, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, body);
    builder.emitClearReg(rax, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rsp, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitPop(r12);
    builder.emitPop(rbx);
    builder.emitRet();
    builder.placeLabel(body);
    builder.emitCallLocal(&callee, CallConvKind::SystemVAMD64, 0, 0, true);
    builder.emitLoadRegReg(rax, rbx, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(rax, r12, MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(rsp, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitPop(r12);
    builder.emitPop(rbx);
    builder.emitRet();

    MicroPrologEpilogSanitizePass pass;
    MicroPassManager              manager;
    manager.addStartPass(pass);
    MicroPassContext context;
    context.callConvKind           = CallConvKind::SystemVAMD64;
    context.preservePersistentRegs = true;
    SWC_RESULT(builder.runPasses(manager, nullptr, context));

    // Expected: load scratch ; cmp scratch ; jne ; clear rax ; ret ; label ; push rbx ; push r12 ;
    // sub rsp ; rbx = scratch ; r12 = rsi ; call ...
    std::vector<const MicroInstr*> insts;
    for (const auto& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::Label)
            insts.push_back(&inst);
    }
    if (insts.size() < 10)
        return Result::Error;
    const auto& operands = builder.operands();
    const auto* load     = insts[0]->ops(operands);
    if (insts[0]->op != MicroInstrOpcode::LoadRegMem || load[0].reg == rbx || load[0].reg == r12 || !load[0].reg.isInt())
        return Result::Error;
    const MicroReg scratch = load[0].reg;
    if (insts[1]->op != MicroInstrOpcode::CmpRegImm || insts[1]->ops(operands)[0].reg != scratch)
        return Result::Error;
    if (insts[3]->op != MicroInstrOpcode::ClearReg || insts[4]->op != MicroInstrOpcode::Ret)
        return Result::Error;
    if (insts[5]->op != MicroInstrOpcode::Push || insts[6]->op != MicroInstrOpcode::Push || insts[7]->op != MicroInstrOpcode::OpBinaryRegImm)
        return Result::Error;
    const auto* restore = insts[8]->ops(operands);
    const auto* copy    = insts[9]->ops(operands);
    if (insts[8]->op != MicroInstrOpcode::LoadRegReg || restore[0].reg != rbx || restore[1].reg != scratch)
        return Result::Error;
    if (insts[9]->op != MicroInstrOpcode::LoadRegReg || copy[0].reg != r12 || copy[1].reg != rsi)
        return Result::Error;
}
SWC_TEST_END()

// The entry edge returns the input. The loop edge returns its sum with the accumulator.
SWC_TEST_BEGIN(MicroPrologEpilogSanitize_SplitsTheSharedAccumulatorReturn)
{
    enum class Shape
    {
        ZeroAccumulator,
        NonzeroAccumulator,
        MainReadsFlags,
        AdjustedSum,
        TargetedEntryLabel,
    };
    for (const auto shape : {Shape::ZeroAccumulator, Shape::NonzeroAccumulator, Shape::MainReadsFlags, Shape::AdjustedSum, Shape::TargetedEntryLabel})
    {
        CommandLine command = ctx.cmdLine();
        command.targetOs    = Runtime::TargetOs::Linux;
        CompilerInstance         compiler(ctx.global(), command);
        TaskContext              targetContext(compiler);
        MicroBuilder             builder(targetContext);
        Runtime::BuildCfgBackend backend{};
        backend.optimLevel = Runtime::BuildCfgBackendOptimLevel::O1;
        builder.setBackendBuildCfg(backend);

        constexpr MicroReg  rsp   = MicroReg::intReg(4);
        constexpr MicroReg  rax   = MicroReg::intReg(0);
        constexpr MicroReg  rbx   = MicroReg::intReg(3);
        constexpr MicroReg  rdx   = MicroReg::intReg(2);
        constexpr MicroReg  rdi   = MicroReg::intReg(7);
        constexpr MicroReg  r12   = MicroReg::intReg(12);
        const MicroLabelRef entry = builder.createLabel();
        const MicroLabelRef loop  = builder.createLabel();
        const MicroLabelRef exit  = builder.createLabel();
        SymbolFunction      callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);

        builder.emitPush(rbx);
        builder.emitPush(r12);
        builder.emitOpBinaryRegImm(rsp, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
        if (shape == Shape::NonzeroAccumulator)
            builder.emitLoadRegImm(rbx, ApInt(1, 64), MicroOpBits::B64);
        else
            builder.emitClearReg(rbx, MicroOpBits::B32);
        builder.placeLabel(entry);
        builder.emitLoadRegReg(r12, rdi, MicroOpBits::B64);
        builder.emitCmpRegImm(rdi, ApInt(2, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, exit);
        const MicroInstrRef entryBranch = builder.instructions().lastInstructionRef();
        if (shape == Shape::MainReadsFlags)
            builder.emitSetCondReg(rdx, MicroCond::Less);

        builder.placeLabel(loop);
        builder.emitLoadAddressRegMem(rdi, r12, static_cast<uint64_t>(-1), MicroOpBits::B64);
        builder.emitCallLocal(&callee, CallConvKind::SystemVAMD64, 1, 0, true);
        builder.emitOpBinaryRegReg(rbx, rax, MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(r12, r12, static_cast<uint64_t>(-2), MicroOpBits::B64);
        builder.emitCmpRegImm(r12, ApInt(2, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::GreaterOrEqual, MicroOpBits::B32, shape == Shape::TargetedEntryLabel ? entry : loop);

        builder.placeLabel(exit);
        builder.emitLoadAddressAmcRegMem(rax, MicroOpBits::B64, r12, rbx, 1, shape == Shape::AdjustedSum ? 1 : 0, MicroOpBits::B64);
        const MicroInstrRef sharedSum = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegImm(rsp, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitPop(r12);
        builder.emitPop(rbx);
        builder.emitRet();

        MicroPrologEpilogSanitizePass pass;
        MicroPassManager              manager;
        manager.addStartPass(pass);
        MicroPassContext context;
        context.callConvKind           = CallConvKind::SystemVAMD64;
        context.preservePersistentRegs = true;
        SWC_RESULT(builder.runPasses(manager, nullptr, context));

        const auto& storage   = builder.instructions();
        const auto& operands  = builder.operands();
        const auto& graph     = builder.controlFlowGraph();
        const auto  targetId  = storage.ptr(entryBranch)->ops(operands)[2].valueU64;
        const auto  exitIndex = graph.indexOfLabel(exit.get());
        if (exitIndex == MicroControlFlowGraph::K_NO_INDEX || storage.ptr(sharedSum)->op != MicroInstrOpcode::LoadAddrAmcRegMem)
            return Result::Error;
        if (shape != Shape::ZeroAccumulator)
        {
            if (targetId != exit.get() || storage.view().begin()->op != MicroInstrOpcode::Push)
                return Result::Error;
            continue;
        }

        auto first = storage.view().begin();
        if (first->op == MicroInstrOpcode::Label)
            ++first;
        if (targetId == exit.get() || first->op != MicroInstrOpcode::CmpRegImm || graph.predecessors(exitIndex).size() != 1)
            return Result::Error;
        const auto targetIndex = graph.indexOfLabel(targetId);
        if (targetIndex == MicroControlFlowGraph::K_NO_INDEX || graph.predecessors(targetIndex).size() != 1)
            return Result::Error;
        const auto leaf = storage.findNextInstructionRef(graph.instructionRefs()[targetIndex]);
        const auto ret  = storage.findNextInstructionRef(leaf);
        if (!leaf.isValid() || !ret.isValid() || storage.ptr(leaf)->op != MicroInstrOpcode::LoadRegReg || storage.ptr(ret)->op != MicroInstrOpcode::Ret)
            return Result::Error;
        const auto* copy = storage.ptr(leaf)->ops(operands);
        if (copy[0].reg != rax || copy[1].reg != rdi || copy[2].opBits != MicroOpBits::B64)
            return Result::Error;
        if (std::ranges::count_if(storage.view(), [](const MicroInstr& inst) { return inst.op == MicroInstrOpcode::Pop; }) != 2)
            return Result::Error;
    }
}
SWC_TEST_END()

// A loop that copies its running value each time round only for the code after it copies it
// once after its back branch. A copy the loop reads keeps its place.
SWC_TEST_BEGIN(MicroPrologEpilogSanitize_SinksTheLoopExitCopyBelowTheBackBranch)
{
    for (const bool readInLoop : {false, true})
    {
        CommandLine command = ctx.cmdLine();
        command.targetOs    = Runtime::TargetOs::Linux;
        CompilerInstance         compiler(ctx.global(), command);
        TaskContext              targetContext(compiler);
        MicroBuilder             builder(targetContext);
        Runtime::BuildCfgBackend backend{};
        backend.optimLevel = Runtime::BuildCfgBackendOptimLevel::O1;
        builder.setBackendBuildCfg(backend);

        constexpr MicroReg  rax = MicroReg::intReg(0);
        constexpr MicroReg  rdx = MicroReg::intReg(3);
        constexpr MicroReg  rsi = MicroReg::intReg(6);
        constexpr MicroReg  rdi = MicroReg::intReg(7);
        constexpr MicroReg  r10 = MicroReg::intReg(10);
        const MicroLabelRef top = builder.createLabel();
        builder.placeLabel(top);
        builder.emitOpBinaryRegReg(rdx, rsi, MicroOp::Xor, MicroOpBits::B64);
        if (readInLoop)
            builder.emitOpBinaryRegReg(rdx, r10, MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadRegReg(r10, rdx, MicroOpBits::B64);
        const auto copyRef = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegImm(rsi, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegReg(rsi, rdi, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, top);
        const auto branchRef = builder.instructions().lastInstructionRef();
        builder.emitLoadRegReg(rax, r10, MicroOpBits::B64);
        builder.emitRet();

        MicroPrologEpilogSanitizePass pass;
        MicroPassManager              manager;
        manager.addStartPass(pass);
        MicroPassContext context;
        context.callConvKind = CallConvKind::SystemVAMD64;
        SWC_RESULT(builder.runPasses(manager, nullptr, context));

        const bool sunk = builder.instructions().findNextInstructionRef(branchRef) == copyRef;
        if (sunk == readInLoop)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
