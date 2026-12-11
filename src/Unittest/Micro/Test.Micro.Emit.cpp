#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/Encoder/Encoder.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/Passes/Pass.Emit.h"
#include "Backend/Micro/Passes/Pass.Legalize.h"
#include "Backend/Micro/Passes/Pass.RegisterAllocation.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Unittest/Unittest.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr MicroReg RAX = MicroReg::intReg(0);
    constexpr MicroReg RCX = MicroReg::intReg(2);

    constexpr uint8_t K_JB_SHORT = 0x72;
    constexpr uint8_t K_RET      = 0xC3;

    struct EmittedLoop
    {
        uint32_t size            = 0;
        uint32_t codeAlignment   = 0;
        uint32_t groupStart      = 0; // cmp rax, rcx
        uint32_t groupEnd        = 0; // after the short jb
        uint32_t entryGroupStart = 0;
        uint32_t entryGroupEnd   = 0;
        uint32_t nestedStart     = 0;
        uint32_t nestedEnd       = 0;
    };

    enum class EntryBranch : uint8_t
    {
        None,
        Interior,
        WideInterior,
        FlatInterior,
        Exit,
    };

    // `leadNops` nops, then a loop of `bodyNops` nops closed by `cmp rax, rcx; jb header`, then ret.
    // With the header on its 16-byte boundary the closing pair starts at 16 + bodyNops.
    Result emitLoop(TaskContext& ctx, const uint32_t bodyNops, EmittedLoop& out, const EntryBranch entryBranch = EntryBranch::None, const uint32_t leadNops = 1)
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef header = builder.createLabel();
        const MicroLabelRef exit   = builder.createLabel();
        const bool          nested = entryBranch == EntryBranch::Interior || entryBranch == EntryBranch::WideInterior;
        for (uint32_t i = 0; i < (entryBranch == EntryBranch::WideInterior ? 33u : leadNops); ++i)
            builder.emitNop();
        builder.placeLabel(header);
        for (uint32_t i = 0; i < bodyNops; ++i)
            builder.emitNop();
        if (entryBranch != EntryBranch::None)
        {
            builder.emitCmpRegReg(RAX, RCX, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, exit);
            for (uint32_t i = 0; i < 7; ++i)
                builder.emitNop();
        }
        if (nested || entryBranch == EntryBranch::FlatInterior)
            builder.placeLabel(exit);
        if (nested)
        {
            const MicroLabelRef inner = builder.createLabel();
            builder.placeLabel(inner);
            for (uint32_t i = 0; i < (entryBranch == EntryBranch::WideInterior ? 43u : 13u); ++i)
                builder.emitNop();
            builder.emitCmpRegReg(RAX, RCX, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, inner);
        }
        builder.emitCmpRegReg(RAX, RCX, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        if (entryBranch == EntryBranch::Exit)
            builder.placeLabel(exit);
        builder.emitRet();

        MicroRegisterAllocationPass regAllocPass;
        MicroLegalizePass           legalizePass;
        MicroEmitPass               emitPass;
        emitPass.setAlignLoopHeaders(true);
        MicroPassManager passes;
        passes.addStartPass(regAllocPass);
        passes.addStartPass(legalizePass);
        passes.addStartPass(regAllocPass);
        passes.addStartPass(emitPass);

        X64Encoder       encoder(ctx);
        MicroPassContext passContext;
        SWC_RESULT(builder.runPasses(passes, &encoder, passContext));

        out.size          = encoder.size();
        out.codeAlignment = passContext.codeAlignment;
        if (out.size < 6 || encoder.byteAt(out.size - 1) != K_RET || encoder.byteAt(out.size - 3) != K_JB_SHORT)
            return Result::Error;
        if (entryBranch != EntryBranch::None)
        {
            for (uint32_t index = 0; index + 1 < out.size - 3; ++index)
                if (encoder.byteAt(index) == K_JB_SHORT && encoder.byteAt(index + 1) < 128)
                {
                    out.entryGroupStart = index - 3;
                    out.entryGroupEnd   = index + 2;
                    break;
                }
        }
        out.groupEnd   = out.size - 1;
        out.groupStart = out.groupEnd - 2 - 3;
        if (nested)
        {
            out.nestedEnd   = out.groupStart;
            out.nestedStart = out.nestedEnd + static_cast<int8_t>(encoder.byteAt(out.nestedEnd - 1));
        }
        return Result::Continue;
    }

    bool groupClearOfBoundary(const EmittedLoop& loop)
    {
        return loop.groupStart / 32 == (loop.groupEnd - 1) / 32 && loop.groupEnd % 32 != 0;
    }

    struct EmittedNest
    {
        uint32_t codeAlignment = 0;
        uint32_t outerStart    = 0;
        uint32_t innerStart    = 0;
        uint32_t innerEnd      = 0; // after the inner closing jb
    };

    // `leadNops` nops, an outer loop header, `gapNops` nops, then an inner loop of `bodyNops`
    // nops closed by `cmp rax, rcx; jb inner`, then `cmp rax, rcx; jb outer` and ret. Without
    // `nested` the outer loop and its gap are left out.
    Result emitNest(TaskContext& ctx, const uint32_t leadNops, const uint32_t gapNops, const uint32_t bodyNops, const bool nested, EmittedNest& out)
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef outer = builder.createLabel();
        const MicroLabelRef inner = builder.createLabel();
        for (uint32_t i = 0; i < leadNops; ++i)
            builder.emitNop();
        if (nested)
        {
            builder.placeLabel(outer);
            for (uint32_t i = 0; i < gapNops; ++i)
                builder.emitNop();
        }
        builder.placeLabel(inner);
        for (uint32_t i = 0; i < bodyNops; ++i)
            builder.emitNop();
        builder.emitCmpRegReg(RAX, RCX, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, inner);
        if (nested)
        {
            builder.emitCmpRegReg(RAX, RCX, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, outer);
        }
        builder.emitRet();

        MicroRegisterAllocationPass regAllocPass;
        MicroLegalizePass           legalizePass;
        MicroEmitPass               emitPass;
        emitPass.setAlignLoopHeaders(true);
        MicroPassManager passes;
        passes.addStartPass(regAllocPass);
        passes.addStartPass(legalizePass);
        passes.addStartPass(regAllocPass);
        passes.addStartPass(emitPass);

        X64Encoder       encoder(ctx);
        MicroPassContext passContext;
        SWC_RESULT(builder.runPasses(passes, &encoder, passContext));

        // Both closing jumps are short: [cmp(3) jb(2)] [cmp(3) jb(2)] ret.
        const uint32_t size = encoder.size();
        out.codeAlignment   = passContext.codeAlignment;
        out.innerEnd        = nested ? size - 6 : size - 1;
        if (size < 12 || encoder.byteAt(size - 1) != K_RET)
            return Result::Error;
        if (encoder.byteAt(out.innerEnd - 2) != K_JB_SHORT)
            return nested ? Result::Error : Result::Continue; // a long loop: only the alignment is read
        out.innerStart = out.innerEnd + static_cast<int8_t>(encoder.byteAt(out.innerEnd - 1));
        out.outerStart = out.innerStart;
        if (nested)
        {
            if (encoder.byteAt(size - 3) != K_JB_SHORT)
                return Result::Error;
            out.outerStart = size - 1 + static_cast<int8_t>(encoder.byteAt(size - 2));
        }
        return Result::Continue;
    }

    bool insideOneLine(const EmittedNest& loop)
    {
        return loop.innerStart / 64 == (loop.innerEnd - 1) / 64;
    }

    struct EmittedEntry
    {
        std::vector<uint8_t> code;
        uint32_t             header = 0;
    };

    enum class EntryBarrier : uint8_t
    {
        None,
        Return,
        JumpTable,
    };

    // A loop of 5 nops closed by `cmp rax, rcx; jb header`, then ret. A barrier
    // branches to `join`, which compares twice before falling into the header.
    Result emitEntry(TaskContext& ctx, const uint32_t leadNops, const EntryBarrier barrier, EmittedEntry& out)
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef header = builder.createLabel();
        const MicroLabelRef join   = builder.createLabel();
        for (uint32_t i = 0; i < leadNops; ++i)
            builder.emitNop();
        if (barrier == EntryBarrier::Return)
        {
            builder.emitCmpRegReg(RAX, RCX, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, join);
            builder.emitRet();
        }
        else if (barrier == EntryBarrier::JumpTable)
        {
            const MicroLabelRef tableLabel = builder.createLabel();
            const MicroLabelRef targets[]  = {join, join};
            builder.emitLoadLabelAddress(RCX, tableLabel);
            builder.emitLoadSignedExtendRegMem(RAX, RCX, 0, MicroOpBits::B64, MicroOpBits::B32);
            builder.emitOpBinaryRegReg(RAX, RCX, MicroOp::Add, MicroOpBits::B64);
            builder.emitJumpReg(RAX, std::span(targets, 1));
            builder.placeLabel(tableLabel);
            builder.emitJumpTableData(targets);
        }
        if (barrier != EntryBarrier::None)
        {
            builder.placeLabel(join);
            builder.emitCmpRegReg(RAX, RCX, MicroOpBits::B64);
            builder.emitCmpRegReg(RAX, RCX, MicroOpBits::B64);
        }
        builder.placeLabel(header);
        for (uint32_t i = 0; i < 5; ++i)
            builder.emitNop();
        builder.emitCmpRegReg(RAX, RCX, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.emitRet();

        MicroRegisterAllocationPass regAllocPass;
        MicroLegalizePass           legalizePass;
        MicroEmitPass               emitPass;
        emitPass.setAlignLoopHeaders(true);
        MicroPassManager passes;
        passes.addStartPass(regAllocPass);
        passes.addStartPass(legalizePass);
        passes.addStartPass(regAllocPass);
        passes.addStartPass(emitPass);

        X64Encoder       encoder(ctx);
        MicroPassContext passContext;
        SWC_RESULT(builder.runPasses(passes, &encoder, passContext));

        const uint32_t size = encoder.size();
        if (size < 6 || encoder.byteAt(size - 1) != K_RET || encoder.byteAt(size - 3) != K_JB_SHORT)
            return Result::Error;
        for (uint32_t i = 0; i < size; ++i)
            out.code.push_back(encoder.byteAt(i));
        out.header = size - 1 + static_cast<int8_t>(encoder.byteAt(size - 2));
        return Result::Continue;
    }

    bool isNopStart(const uint8_t byte)
    {
        return byte == 0x90 || byte == 0x66 || byte == 0x0F;
    }
}

// The closing cmp/jb would straddle the 32-byte boundary in both loops.
// The shorter body fits in the first window without its header padding.
SWC_TEST_BEGIN(MicroEmit_CompilerSegmentRelocationDropsRuntimeSymbol)
{
    auto*        variable = Symbol::make<SymbolVariable>(ctx, nullptr, TokenRef::invalid(), ctx.idMgr().addIdentifier("compilerGlobal"), SymbolFlagsE::Typed);
    MicroBuilder builder(ctx);
    builder.emitLoadRegDataSegmentReloc(MicroReg::virtualIntReg(0), DataSegmentKind::Compiler, 16, false, variable);

    const auto& relocations = builder.codeRelocations();
    if (relocations.size() != 1 || relocations.front().targetSymbol || relocations.front().targetAddress != 16)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A jump to a bare return becomes the return itself: the optimized emission of
// `cmp ; jb other ; nop ; jmp done ; other: nop ; done: ret` holds two returns and no jump.
SWC_TEST_BEGIN(MicroEmit_JumpToBareReturnReturns)
{
    MicroBuilder             builder(ctx);
    Runtime::BuildCfgBackend backend{};
    backend.optimLevel = Runtime::BuildCfgBackendOptimLevel::O1;
    builder.setBackendBuildCfg(backend);
    const MicroLabelRef other = builder.createLabel();
    const MicroLabelRef done  = builder.createLabel();
    builder.emitCmpRegReg(RAX, RCX, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, other);
    builder.emitNop();
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
    builder.placeLabel(other);
    builder.emitNop();
    builder.placeLabel(done);
    builder.emitRet();

    MicroEmitPass    emitPass;
    MicroPassManager passes;
    passes.addStartPass(emitPass);
    X64Encoder       encoder(ctx);
    MicroPassContext passContext;
    SWC_RESULT(builder.runPasses(passes, &encoder, passContext));

    uint32_t returns = 0;
    for (uint32_t index = 0; index < encoder.size(); ++index)
    {
        const uint8_t byte = encoder.byteAt(index);
        if (byte == 0xEB || byte == 0xE9)
            return Result::Error;
        returns += byte == K_RET;
    }
    if (returns != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroEmit_LoopBranchGroupAvoidsBoundary)
{
    EmittedLoop loop;
    SWC_RESULT(emitLoop(ctx, 13, loop));
    if (!groupClearOfBoundary(loop) || loop.codeAlignment != 64 || loop.groupStart != 1 + 13)
        return Result::Error;
    EmittedLoop longLoop;
    SWC_RESULT(emitLoop(ctx, 45, longLoop));
    if (!groupClearOfBoundary(longLoop) || longLoop.codeAlignment != 64 || longLoop.groupStart != 64 + 45)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A header that needs at most 10 bytes of padding keeps its 16-byte boundary, as gcc's
// `.p2align 4,,10` does, even with its closing pair across the 32-byte boundary: the
// unpadded position measured slower on the bench3 `strcmp` compare loop. With 15 bytes
// of padding the same loop still takes its unpadded position.
SWC_TEST_BEGIN(MicroEmit_LoopHeaderKeepsShortPadding)
{
    EmittedLoop kept;
    SWC_RESULT(emitLoop(ctx, 12, kept, EntryBranch::None, 7));
    if (kept.codeAlignment != 64 || kept.groupStart != 16 + 12 || groupClearOfBoundary(kept))
        return Result::Error;
    EmittedLoop compact;
    SWC_RESULT(emitLoop(ctx, 12, compact));
    if (compact.codeAlignment != 64 || compact.groupStart != 1 + 12 || !groupClearOfBoundary(compact))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A closing pair already inside its window leaves the header on its 16-byte boundary.
SWC_TEST_BEGIN(MicroEmit_LoopBranchGroupInsideWindowStays)
{
    EmittedLoop loop;
    SWC_RESULT(emitLoop(ctx, 5, loop));
    if (!groupClearOfBoundary(loop) || loop.codeAlignment != 64 || loop.groupStart != 16 + 5)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A first forward branch can cross the boundary even when the back edge fits.
// Header padding repairs both groups without putting a nop on either loop path.
SWC_TEST_BEGIN(MicroEmit_LoopEntryBranchGroupAvoidsBoundary)
{
    EmittedLoop loop;
    SWC_RESULT(emitLoop(ctx, 13, loop, EntryBranch::Interior));
    if (!groupClearOfBoundary(loop) || loop.codeAlignment != 64 || !loop.entryGroupEnd ||
        loop.entryGroupStart / 32 != (loop.entryGroupEnd - 1) / 32 || loop.entryGroupEnd % 32 == 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Exit tests and flat loops cannot repay a header shift with nested padding.
SWC_TEST_BEGIN(MicroEmit_LoopEntryBranchNeedsReusablePadding)
{
    EmittedLoop exitLoop;
    SWC_RESULT(emitLoop(ctx, 13, exitLoop, EntryBranch::Exit));
    EmittedLoop conflicting;
    SWC_RESULT(emitLoop(ctx, 15, conflicting, EntryBranch::FlatInterior));
    EmittedLoop flat;
    SWC_RESULT(emitLoop(ctx, 13, flat, EntryBranch::FlatInterior));
    if (exitLoop.codeAlignment != 64 || conflicting.codeAlignment != 64 || flat.codeAlignment != 64 ||
        !groupClearOfBoundary(exitLoop) || !groupClearOfBoundary(conflicting))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The containing header may choose the other half of a 64-byte line. Padding
// stays outside the outer loop, and the nested loop keeps its 32-byte branch phase.
SWC_TEST_BEGIN(MicroEmit_LoopEntryShiftPreservesNestedFetchWindow)
{
    EmittedLoop loop;
    SWC_RESULT(emitLoop(ctx, 13, loop, EntryBranch::WideInterior));
    if (loop.codeAlignment != 64 || loop.nestedStart % 64 || loop.nestedEnd - loop.nestedStart != 48 ||
        !groupClearOfBoundary(loop) || loop.entryGroupStart / 32 != (loop.entryGroupEnd - 1) / 32)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A short loop that would straddle a 64-byte line moves into the next one, and a loop
// longer than half a line starts its line even when it already fits. The function starts
// on a line, so the line seen here is the real one.
SWC_TEST_BEGIN(MicroEmit_ShortLoopFitsOneFetchLine)
{
    EmittedNest fits;
    SWC_RESULT(emitNest(ctx, 1, 0, 20, false, fits));
    if (fits.codeAlignment != 64 || fits.innerStart != 16 || !insideOneLine(fits))
        return Result::Error;
    EmittedNest halfLine;
    SWC_RESULT(emitNest(ctx, 1, 0, 40, false, halfLine));
    if (halfLine.codeAlignment != 64 || halfLine.innerStart != 64 || !insideOneLine(halfLine))
        return Result::Error;
    EmittedNest straddles;
    SWC_RESULT(emitNest(ctx, 1, 0, 52, false, straddles));
    if (straddles.codeAlignment != 64 || straddles.innerStart != 64 || !insideOneLine(straddles))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// LoadAddrAmcRegMem has seven operands; scale legalization only reads slots zero through six.
SWC_TEST_BEGIN(MicroEmit_LegalizesSevenOperandScaledAddress)
{
    MicroBuilder builder(ctx);
    builder.emitLoadAddressAmcRegMem(MicroReg::intReg(0), MicroOpBits::B64, MicroReg::intReg(3), MicroReg::intReg(1), 3, 0, MicroOpBits::B64);
    auto& instruction       = *builder.instructions().ptr(builder.instructions().view().begin().current);
    instruction.numOperands = 7;

    MicroRegisterAllocationPass regAllocPass;
    MicroLegalizePass           legalizePass;
    MicroEmitPass               emitPass;
    MicroPassManager            passes;
    passes.addStartPass(regAllocPass);
    passes.addStartPass(legalizePass);
    passes.addStartPass(regAllocPass);
    passes.addStartPass(emitPass);

    X64Encoder       encoder(ctx);
    MicroPassContext passContext;
    SWC_RESULT(builder.runPasses(passes, &encoder, passContext));
    return encoder.size() ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// The padding that moves a nested loop goes before the outer header, so neither
// loop executes it on a repeated path: the outer body still starts with its own bytes.
SWC_TEST_BEGIN(MicroEmit_ShortLoopShiftPadsOutsideOuterLoop)
{
    EmittedNest loop;
    SWC_RESULT(emitNest(ctx, 1, 16, 40, true, loop));
    if (loop.codeAlignment != 64 || !insideOneLine(loop) || loop.innerStart - loop.outerStart != 16 || loop.outerStart <= 16)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The bench3 `atoi` number loop: a 35-byte inner loop at 16 modulo 64 fits its line, but ran
// 3% slower there than at the line start, and 40% slower at two placements of eight. The outer
// header moves instead, padded outside both loops. The inner header leaves its 32-byte branch
// phase: its closing compare and branch now cross that boundary, within the line.
SWC_TEST_BEGIN(MicroEmit_HalfLineLoopStartsLine)
{
    EmittedNest loop;
    SWC_RESULT(emitNest(ctx, 33, 32, 30, true, loop));
    if (loop.codeAlignment != 64 || loop.innerStart % 64 != 0 || loop.innerStart - loop.outerStart != 32 || !insideOneLine(loop))
        return Result::Error;
    if ((loop.innerEnd - 5) / 32 == (loop.innerEnd - 1) / 32)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A loop already touching the fewest lines its size allows keeps its place, and a
// loop larger than the fitted size leaves the function's alignment alone.
SWC_TEST_BEGIN(MicroEmit_LoopFetchLineFitBounds)
{
    EmittedNest twoLines;
    SWC_RESULT(emitNest(ctx, 1, 0, 100, false, twoLines));
    if (twoLines.codeAlignment != 64 || twoLines.innerStart != 16 || (twoLines.innerEnd - 1) / 64 != 1)
        return Result::Error;
    EmittedNest moved;
    SWC_RESULT(emitNest(ctx, 1, 0, 110, false, moved));
    if (moved.codeAlignment != 64 || moved.innerStart % 64 != 0 || (moved.innerEnd - 1) / 64 - moved.innerStart / 64 != 1)
        return Result::Error;
    EmittedNest large;
    SWC_RESULT(emitNest(ctx, 1, 0, 140, false, large));
    if (large.codeAlignment >= 64)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A loop entered by falling into it runs its header padding once per entry. Behind a return
// the same padding moves the loop and is never run: the join block falls straight into the
// aligned header.
SWC_TEST_BEGIN(MicroEmit_LoopPaddingSitsBehindBarrier)
{
    EmittedEntry entry;
    SWC_RESULT(emitEntry(ctx, 1, EntryBarrier::Return, entry));
    // nop, cmp, jb, ret at 6, then the padding, then the join's two compares right before the header.
    if (entry.header != 16 || entry.code[6] != K_RET || !isNopStart(entry.code[7]))
        return Result::Error;
    for (uint32_t i = 0; i < 3; ++i)
        if (entry.code[entry.header - 6 + i] != entry.code[entry.header - 3 + i] || entry.code[entry.header - 6] != 0x48)
            return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Padding must follow the table's entries, leaving both table-relative targets intact.
SWC_TEST_BEGIN(MicroEmit_LoopPaddingFollowsJumpTable)
{
    EmittedEntry entry;
    SWC_RESULT(emitEntry(ctx, 1, EntryBarrier::JumpTable, entry));
    if (entry.header != 32)
        return Result::Error;

    constexpr uint32_t leaEnd      = 8;
    constexpr uint32_t tableOffset = 16;
    constexpr uint32_t tableEnd    = tableOffset + 2 * sizeof(int32_t);
    const uint32_t     join        = entry.header - 6;
    int32_t            tableDisplacement;
    std::memcpy(&tableDisplacement, entry.code.data() + leaEnd - sizeof(tableDisplacement), sizeof(tableDisplacement));
    if (leaEnd + tableDisplacement != tableOffset || !isNopStart(entry.code[tableEnd]) || entry.code[join] != 0x48)
        return Result::Error;
    for (uint32_t offset = tableOffset; offset < tableEnd; offset += sizeof(int32_t))
    {
        int32_t targetDisplacement;
        std::memcpy(&targetDisplacement, entry.code.data() + offset, sizeof(targetDisplacement));
        if (tableOffset + targetDisplacement != join)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// With no barrier to pad behind, the header keeps its padding in place: jumping over it or
// dropping the alignment both measured slower than running the nops.
SWC_TEST_BEGIN(MicroEmit_LoopPaddingStaysWithoutBarrier)
{
    EmittedEntry entry;
    SWC_RESULT(emitEntry(ctx, 1, EntryBarrier::None, entry));
    for (uint32_t i = 1; i < entry.header; ++i)
        if (entry.code[i] == 0xEB || entry.code[i] == 0xC3)
            return Result::Error;
    if (entry.header != 16 || !isNopStart(entry.code[1]))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
