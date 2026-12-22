#include "pch.h"

#if SWC_HAS_UNITTEST && defined(__linux__)
#include "Backend/Encoder/Encoder.X64.h"
#include "Backend/JIT/JITMemoryManager.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/Passes/Pass.Emit.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Main/TaskContext.h"
#include "Support/Os/Os.Exception.Linux.h"
#include "Support/Os/Os.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"
#include <signal.h>
#include <ucontext.h>
#include <unwind.h>

SWC_BEGIN_NAMESPACE();

namespace
{
    struct UnwindMarker
    {
    };
    thread_local std::array<uintptr_t, 64> captured{};
    thread_local uint32_t                  capturedCount = 0;

    __attribute__((noinline)) void captureGeneratedStack()
    {
        capturedCount = Os::captureCallStack(captured);
        asm volatile("" ::: "memory");
    }

    __attribute__((noinline)) void throwAcrossGeneratedFrame()
    {
        throw UnwindMarker{};
    }

    struct Invocation
    {
        void* entry;
        void (*callback)();
        uint64_t path;
        uint32_t destroyed = 0;
    };

    __attribute__((noinline)) void invokeWithCleanup(void* argument)
    {
        auto& invocation = *static_cast<Invocation*>(argument);
        struct Cleanup
        {
            uint32_t* destroyed;
            ~Cleanup() { ++*destroyed; }
        } cleanup{&invocation.destroyed};
        using Entry = void (*)(void (*)(), uint64_t, uint64_t);
        reinterpret_cast<Entry>(invocation.entry)(invocation.callback, invocation.path, 16);
        asm volatile("" ::: "memory");
    }

    void emitEpilogue(MicroBuilder& builder)
    {
        builder.emitLoadRegReg(MicroReg::intReg(4), MicroReg::intReg(5), MicroOpBits::B64);
        builder.emitPop(MicroReg::intReg(5));
        builder.emitRet();
    }

    void emitCallback(MicroBuilder& builder, const bool fault)
    {
        // The fixture uses the host's RDI function pointer explicitly. No foreign
        // signature lowering is involved in this instruction/unwind boundary.
        builder.emitCallReg(MicroReg::intReg(7), CallConvKind::C);
        if (fault)
        {
            builder.emitLoadRegImm(MicroReg::intReg(0), ApInt(0, 64), MicroOpBits::B64);
            builder.emitLoadMemImm(MicroReg::intReg(0), 0, ApInt(42, 32), MicroOpBits::B32);
        }
    }

    Result verifyGeneratedUnwind(TaskContext& context, MicroBuilder& builder, const bool fault)
    {
        X64Encoder encoder(context);
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroEmitPass>(builder, &encoder));
        ByteArray code;
        code.resize(encoder.size());
        encoder.copyTo(code);
        ByteArray unwind;
        encoder.buildUnwindInfo(unwind);
        JITMemoryManager manager;
        JITMemory        memory;
        manager.allocateWithCodeSize(memory, static_cast<uint32_t>(code.size() + unwind.size() + 3), static_cast<uint32_t>(code.size()));
        std::memcpy(memory.entryPoint(), code.data(), code.size());
        JITMemoryManager::copyUnwindInfo(memory, unwind.span());
        JITMemoryManager::registerUnwindInfo(memory);
        JITMemoryManager::makeExecutable(memory);
        const auto address = reinterpret_cast<uintptr_t>(memory.entryPoint());
        for (const uint64_t path : {0, 1})
        {
            capturedCount = 0;
            Invocation         invocation{memory.entryPoint(), captureGeneratedStack, path};
            Os::LinuxException exception;
            const bool         completed = Os::executeWithHostFaultHandler(exception, invokeWithCleanup, &invocation);
            if (completed == fault || invocation.destroyed != 1)
                return Result::Error;
            if (fault && (exception.signal != SIGSEGV || exception.instructionAddress < address || exception.instructionAddress >= address + code.size()))
                return Result::Error;
            bool sawGenerated = false;
            for (uint32_t index = 0; index < capturedCount; ++index)
                sawGenerated |= captured[index] >= address && captured[index] < address + code.size();
            if (!sawGenerated || capturedCount < 3)
                return Result::Error;

            invocation.callback  = throwAcrossGeneratedFrame;
            invocation.destroyed = 0;
            bool caught          = false;
            try
            {
                Os::executeWithHostFaultHandler(exception, invokeWithCleanup, &invocation);
            }
            catch (const UnwindMarker&)
            {
                caught = true;
            }
            if (!caught || invocation.destroyed != 1)
                return Result::Error;
        }
        return Result::Continue;
    }

    Result verifyControlFlowUnwind(TaskContext& ctx, const bool sharedEpilogue, const bool fault)
    {
        CommandLine commandLine = ctx.cmdLine();
        commandLine.targetOs    = Runtime::TargetOs::Linux;
        CompilerInstance compiler(ctx.global(), commandLine);
        TaskContext      linuxContext(compiler);
        MicroBuilder     builder(linuxContext);
        const auto       cold = builder.createLabel();
        const auto       done = builder.createLabel();
        const auto       loop = builder.createLabel();
        builder.emitPush(MicroReg::intReg(5));
        builder.emitLoadRegReg(MicroReg::intReg(5), MicroReg::intReg(4), MicroOpBits::B64);
        builder.emitOpBinaryRegImm(MicroReg::intReg(4), ApInt(32, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCmpRegImm(MicroReg::intReg(6), ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, cold);
        emitCallback(builder, fault);
        if (sharedEpilogue)
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
        else
            emitEpilogue(builder);
        builder.placeLabel(cold);
        // RDX is a runtime size: RSP becomes unknown while RBP still names the CFA.
        builder.emitOpBinaryRegReg(MicroReg::intReg(4), MicroReg::intReg(3), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadRegImm(MicroReg::intReg(0), ApInt(3, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        builder.emitOpBinaryRegImm(MicroReg::intReg(0), ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCmpRegImm(MicroReg::intReg(0), ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, loop);
        emitCallback(builder, fault);
        builder.placeLabel(done);
        emitEpilogue(builder);

        return verifyGeneratedUnwind(linuxContext, builder, fault);
    }

    Result verifyFramelessUnwind(TaskContext& ctx, const bool indirectJump, const bool fault)
    {
        CommandLine commandLine = ctx.cmdLine();
        commandLine.targetOs    = Runtime::TargetOs::Linux;
        CompilerInstance   compiler(ctx.global(), commandLine);
        TaskContext        context(compiler);
        MicroBuilder       builder(context);
        constexpr MicroReg sp   = MicroReg::intReg(4);
        constexpr MicroReg rbx  = MicroReg::intReg(1);
        constexpr MicroReg xmm6 = MicroReg::floatReg(6);
        builder.emitPush(rbx);
        builder.emitOpBinaryRegImm(sp, ApInt(512, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadMemReg(sp, 0, xmm6, MicroOpBits::B128);
        builder.emitLoadRegReg(xmm6, MicroReg::floatReg(0), MicroOpBits::B128);
        builder.emitLoadRegImm(rbx, ApInt(0x12345678, 64), MicroOpBits::B64);
        if (indirectJump)
        {
            const auto       destination = builder.createLabel();
            const std::array labels{destination};
            builder.emitLoadLabelAddress(MicroReg::intReg(0), destination);
            builder.emitJumpReg(MicroReg::intReg(0), labels);
            builder.emitJumpTableData(labels);
            builder.placeLabel(destination);
        }
        emitCallback(builder, fault);
        builder.emitLoadRegMem(xmm6, sp, 0, MicroOpBits::B128);
        builder.emitOpBinaryRegImm(sp, ApInt(512, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitPop(rbx);
        builder.emitRet();
        return verifyGeneratedUnwind(context, builder, fault);
    }

    // Unwinds from every instruction of one generated function: the trap flag stops the
    // thread before each of them, and the caller's registers must come back intact.
    struct SingleStep
    {
        static constexpr std::array K_REGISTERS = {std::pair{REG_RBX, 3}, std::pair{REG_RBP, 6}, std::pair{REG_R12, 12}, std::pair{REG_R13, 13}, std::pair{REG_R14, 14}, std::pair{REG_R15, 15}};

        uintptr_t                                begin = 0;
        uintptr_t                                end   = 0;
        std::array<uint64_t, K_REGISTERS.size()> caller{};
        uint64_t                                 returnAddress = 0;
        uint32_t                                 steps         = 0;
        uint32_t                                 failures      = 0;
        bool                                     inGenerated   = false;
        bool                                     checked       = false;
        bool                                     stop          = false;
    };
    thread_local SingleStep* singleStep = nullptr;

    _Unwind_Reason_Code checkCallerFrame(_Unwind_Context* context, void* argument)
    {
        auto&           step = *static_cast<SingleStep*>(argument);
        const uintptr_t ip   = _Unwind_GetIP(context);
        if (!step.inGenerated)
        {
            step.inGenerated = ip >= step.begin && ip < step.end;
            return _URC_NO_REASON;
        }

        step.checked = ip == step.returnAddress;
        for (size_t i = 0; i < step.caller.size(); ++i)
            step.checked &= _Unwind_GetGR(context, SingleStep::K_REGISTERS[i].second) == step.caller[i];
        return _URC_END_OF_STACK;
    }

    void singleStepHandler(int, siginfo_t*, void* signalContext)
    {
        SingleStep& step      = *singleStep;
        auto&       registers = static_cast<ucontext_t*>(signalContext)->uc_mcontext.gregs;
        const auto  ip        = static_cast<uintptr_t>(registers[REG_RIP]);
        if (step.stop)
            registers[REG_EFL] &= ~0x100;
        else
            registers[REG_EFL] |= 0x100;
        if (ip < step.begin || ip >= step.end)
            return;

        if (ip == step.begin)
        {
            for (size_t i = 0; i < step.caller.size(); ++i)
                step.caller[i] = registers[SingleStep::K_REGISTERS[i].first];
            step.returnAddress = *reinterpret_cast<const uint64_t*>(registers[REG_RSP]);
        }
        step.inGenerated = step.checked = false;
        _Unwind_Backtrace(checkCallerFrame, &step);
        ++step.steps;
        step.failures += !step.checked;
    }

    Result verifyEveryInstructionUnwinds(TaskContext& ctx)
    {
        CommandLine commandLine = ctx.cmdLine();
        commandLine.targetOs    = Runtime::TargetOs::Linux;
        CompilerInstance     compiler(ctx.global(), commandLine);
        TaskContext          context(compiler);
        MicroBuilder         builder(context);
        constexpr MicroReg   sp    = MicroReg::intReg(4);
        constexpr std::array saved = {MicroReg::intReg(5), MicroReg::intReg(1), MicroReg::intReg(12)};
        const auto           other = builder.createLabel();
        for (const MicroReg reg : saved)
            builder.emitPush(reg);
        builder.emitOpBinaryRegImm(sp, ApInt(64, 64), MicroOp::Subtract, MicroOpBits::B64);
        for (const MicroReg reg : saved)
            builder.emitLoadRegImm(reg, ApInt(0x12345678, 64), MicroOpBits::B64);
        builder.emitCmpRegImm(MicroReg::intReg(6), ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, other);
        // The second path starts after the first return: its body must see the saves again.
        for (uint32_t path = 0; path < 2; ++path)
        {
            if (path)
                builder.placeLabel(other);
            builder.emitLoadMemReg(sp, 0, saved[path], MicroOpBits::B64);
            builder.emitOpBinaryRegImm(sp, ApInt(64, 64), MicroOp::Add, MicroOpBits::B64);
            for (const MicroReg reg : std::views::reverse(saved))
                builder.emitPop(reg);
            builder.emitRet();
        }

        X64Encoder encoder(context);
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroEmitPass>(builder, &encoder));
        ByteArray code;
        code.resize(encoder.size());
        encoder.copyTo(code);
        ByteArray unwind;
        encoder.buildUnwindInfo(unwind);
        JITMemoryManager manager;
        JITMemory        memory;
        manager.allocateWithCodeSize(memory, static_cast<uint32_t>(code.size() + unwind.size() + 3), static_cast<uint32_t>(code.size()));
        std::memcpy(memory.entryPoint(), code.data(), code.size());
        JITMemoryManager::copyUnwindInfo(memory, unwind.span());
        JITMemoryManager::registerUnwindInfo(memory);
        JITMemoryManager::makeExecutable(memory);

        struct sigaction action   = {};
        struct sigaction previous = {};
        action.sa_sigaction       = singleStepHandler;
        action.sa_flags           = SA_SIGINFO | SA_NODEFER;
        if (sigaction(SIGTRAP, &action, &previous))
            return Result::Error;
        bool valid = true;
        for (const uint64_t path : {0, 1})
        {
            SingleStep step;
            step.begin = reinterpret_cast<uintptr_t>(memory.entryPoint());
            step.end   = step.begin + code.size();
            singleStep = &step;
            Invocation invocation{memory.entryPoint(), nullptr, path};
            raise(SIGTRAP);
            invokeWithCleanup(&invocation);
            step.stop = true;
            raise(SIGTRAP);
            singleStep = nullptr;
            // Three saves, the frame, three loads, the test, the store and the release.
            valid &= step.steps == 15 && !step.failures;
        }
        sigaction(SIGTRAP, &previous, nullptr);
        return valid ? Result::Continue : Result::Error;
    }
}

SWC_TEST_BEGIN(EncodeX64_LinuxUnwindsBothReturnPaths)
{
    SWC_RESULT(verifyControlFlowUnwind(ctx, false, false));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_LinuxUnwindsMergedDynamicStackPaths)
{
    SWC_RESULT(verifyControlFlowUnwind(ctx, true, false));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_LinuxFaultUnwindsColdPathAndNativeCleanup)
{
    SWC_RESULT(verifyControlFlowUnwind(ctx, false, true));
    SWC_RESULT(verifyControlFlowUnwind(ctx, true, true));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_LinuxUnwindsFramelessSavedRegisters)
{
    SWC_RESULT(verifyFramelessUnwind(ctx, false, false));
    SWC_RESULT(verifyFramelessUnwind(ctx, false, true));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_LinuxUnwindsIndirectJumpPastEmbeddedData)
{
    SWC_RESULT(verifyFramelessUnwind(ctx, true, false));
    SWC_RESULT(verifyFramelessUnwind(ctx, true, true));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_LinuxUnwindsFromEveryInstruction)
{
    SWC_RESULT(verifyEveryInstructionUnwinds(ctx));
}
SWC_TEST_END()

SWC_END_NAMESPACE();
#endif
