#include "pch.h"
#include "Support/Report/Assert.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/ABICall.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroLivenessMatrix.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/MicroPrinter.h"
#include "Backend/Micro/Passes/Pass.DeadCodeElimination.h"
#include "Backend/Micro/Passes/Pass.PrologEpilog.h"
#include "Backend/Micro/Passes/Pass.RegisterAllocation.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    using BuildCaseFn = std::function<void(MicroBuilder&, CallConvKind)>;

    // A synthetic instruction graph with explicit uses and definitions for liveness solvers.
    struct LivenessGraph
    {
        std::vector<std::vector<uint32_t>> successors;
        std::vector<std::vector<uint32_t>> predecessors;
        std::vector<std::vector<uint32_t>> uses;
        std::vector<std::vector<uint32_t>> defs;

        explicit LivenessGraph(const uint32_t count) :
            successors(count),
            predecessors(count),
            uses(count),
            defs(count)
        {
        }

        void edge(const uint32_t from, const uint32_t to)
        {
            successors[from].push_back(to);
            predecessors[to].push_back(from);
        }

        bool partition(MicroBlockLiveness& solver, const uint32_t maxBlocks)
        {
            packedSuccessors_   = pack(successors);
            packedPredecessors_ = pack(predecessors);
            return solver.partition(packedSuccessors_.lists(), packedPredecessors_.lists(), maxBlocks);
        }

        void transfer(const uint32_t idx, const std::span<uint64_t> row) const
        {
            for (const uint32_t bit : defs[idx])
                DenseBits::clear(row, bit);
            for (const uint32_t bit : uses[idx])
                DenseBits::set(row, bit);
        }

    private:
        struct PackedEdges
        {
            std::vector<uint32_t> offsets;
            std::vector<uint32_t> edges;

            MicroEdgeLists lists() const { return {offsets, edges.data()}; }
        };

        static PackedEdges pack(const std::vector<std::vector<uint32_t>>& lists)
        {
            PackedEdges packed;
            packed.offsets.push_back(0);
            for (const std::vector<uint32_t>& list : lists)
            {
                packed.edges.insert(packed.edges.end(), list.begin(), list.end());
                packed.offsets.push_back(static_cast<uint32_t>(packed.edges.size()));
            }
            return packed;
        }

        // The solver reads the edges it was partitioned with until it publishes.
        PackedEdges packedSuccessors_;
        PackedEdges packedPredecessors_;
    };

    // The instruction worklist the block solver replaces, started from empty rows.
    std::vector<uint64_t> referenceLiveness(const LivenessGraph& graph, const uint32_t words)
    {
        const uint32_t        count = static_cast<uint32_t>(graph.successors.size());
        std::vector<uint64_t> liveIn(static_cast<size_t>(count) * words, 0);
        std::vector<uint64_t> row(words);
        std::vector<uint32_t> worklist(count);
        std::vector<uint8_t>  queued(count, 1);
        for (uint32_t idx = 0; idx < count; ++idx)
            worklist[idx] = idx;
        while (!worklist.empty())
        {
            const uint32_t idx = worklist.back();
            worklist.pop_back();
            queued[idx] = 0;
            std::ranges::fill(row, 0);
            for (const uint32_t succ : graph.successors[idx])
                for (uint32_t word = 0; word < words; ++word)
                    row[word] |= liveIn[static_cast<size_t>(succ) * words + word];
            graph.transfer(idx, row);
            if (!DenseBits::copyIfChanged(DenseBits::row(liveIn, idx, words), row))
                continue;
            for (const uint32_t pred : graph.predecessors[idx])
            {
                if (!queued[pred])
                {
                    queued[pred] = 1;
                    worklist.push_back(pred);
                }
            }
        }
        return liveIn;
    }

    Result verifyBlockLiveness(MicroBlockLiveness& solver, LivenessGraph& graph, const uint32_t words)
    {
        const uint32_t count = static_cast<uint32_t>(graph.successors.size());
        if (!graph.partition(solver, count))
            return Result::Error;

        const auto transfer = [&](const uint32_t idx, const std::span<uint64_t> row) {
            graph.transfer(idx, row);
        };
        solver.solve(words, transfer);

        // Publish through both matrix layouts the allocator reads.
        const std::vector<uint64_t> expected = referenceLiveness(graph, words);
        for (const bool compact : {true, false})
        {
            MicroLivenessMatrix   matrix;
            std::vector<uint32_t> published(count, 0);
            matrix.reset(count, words, compact, true);
            solver.publish(transfer, [&](const uint32_t idx, const std::span<const uint64_t> row) {
                ++published[idx];
                if (compact)
                    matrix.assignRow(idx, 0, row);
                else
                    std::ranges::copy(row, matrix.denseRow(idx).begin());
            });
            matrix.finishRows();
            if (std::ranges::any_of(published, [](const uint32_t times) { return times != 1; }))
                return Result::Error;
            for (uint32_t idx = 0; idx < count; ++idx)
                for (uint32_t word = 0; word < words; ++word)
                    if (matrix.word(idx, word) != expected[static_cast<size_t>(idx) * words + word])
                        return Result::Error;
        }
        return Result::Continue;
    }

    std::span<const CallConvKind> testedCallConvs()
    {
        static constexpr std::array CALL_CONVS = {
            CallConvKind::C,
            CallConvKind::WindowsX64,
            CallConvKind::Swag,
        };
        return CALL_CONVS;
    }

    Result verifyCallConvConformity(MicroBuilder& builder, const CallConv& conv)
    {
        auto& storeOps = builder.operands();

        for (const auto& inst : builder.instructions().view())
        {
            MicroInstrRegOperandRefs refs;
            inst.collectRegOperands(storeOps, refs, nullptr);
            for (const auto& microLabelRef : refs)
            {
                if (!microLabelRef.reg)
                    return Result::Error;
                const auto reg = *microLabelRef.reg;
                if (reg.isVirtual())
                    return Result::Error;

                if (reg.isInt())
                {
                    if (reg == conv.stackPointer || reg == conv.framePointer)
                        continue;
                    if (std::ranges::find(conv.intRegs, reg) == conv.intRegs.end())
                        return Result::Error;
                }
                else if (reg.isFloat())
                {
                    if (std::ranges::find(conv.floatRegs, reg) == conv.floatRegs.end())
                        return Result::Error;
                }
                else
                {
                    return Result::Error;
                }
            }
        }

        return Result::Continue;
    }

    // Both allocators owe the same contract - no virtual register left, and every
    // physical one belonging to the call convention - so every case is run through
    // each of them. The build configuration is what selects one.
    Result runCase(TaskContext& ctx, const BuildCaseFn& buildFn)
    {
        // O0 keeps the scan that assigns one register per value; from O1 the
        // interval walk splits them.
        for (const auto level : {Runtime::BuildCfgBackendOptimLevel::O0, Runtime::BuildCfgBackendOptimLevel::O2})
        {
            for (const auto callConvKind : testedCallConvs())
            {
                MicroBuilder builder(ctx);
                builder.setBackendBuildCfg({.optimLevel = level});
                buildFn(builder, callConvKind);

                MicroRegisterAllocationPass regAllocPass;
                MicroPassManager            passes;
                passes.addStartPass(regAllocPass);

                MicroPassContext passCtx;
                passCtx.callConvKind = callConvKind;
                SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
                SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
                SWC_RESULT(verifyCallConvConformity(builder, CallConv::get(passCtx.callConvKind)));

                // Without this the optimized half of the loop would prove nothing the
                // other half does not: a bail is invisible from the emitted code.
                const bool wantsInterval = level != Runtime::BuildCfgBackendOptimLevel::O0;
                if (passCtx.intervalAllocated != wantsInterval)
                    return Result::Error;
            }
        }

        return Result::Continue;
    }

    void buildPersistentAcross(MicroBuilder& b, CallConvKind callConvKind)
    {
        constexpr MicroReg v0 = MicroReg::virtualIntReg(0);
        constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
        constexpr MicroReg v2 = MicroReg::virtualIntReg(2);

        b.emitLoadRegImm(v0, ApInt(1, 64), MicroOpBits::B64);
        b.emitLoadRegImm(v1, ApInt(2, 64), MicroOpBits::B64);
        b.emitCallReg(MicroReg::intReg(0), callConvKind);
        b.emitOpBinaryRegImm(v0, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        b.emitOpBinaryRegImm(v1, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
        b.emitLoadRegImm(v2, ApInt(4, 64), MicroOpBits::B64);
        b.emitOpBinaryRegImm(v2, ApInt(5, 64), MicroOp::Add, MicroOpBits::B64);
        b.emitCallReg(MicroReg::intReg(0), callConvKind);
        b.emitOpBinaryRegImm(v0, ApInt(7, 64), MicroOp::Add, MicroOpBits::B64);
    }

    void buildNoCalls(MicroBuilder& b, CallConvKind)
    {
        constexpr MicroReg v0 = MicroReg::virtualIntReg(10);
        constexpr MicroReg v1 = MicroReg::virtualIntReg(11);
        constexpr MicroReg v2 = MicroReg::virtualIntReg(12);

        b.emitLoadRegImm(v0, ApInt(1, 64), MicroOpBits::B64);
        b.emitOpBinaryRegImm(v0, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        b.emitLoadRegImm(v1, ApInt(2, 64), MicroOpBits::B64);
        b.emitOpBinaryRegImm(v1, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        b.emitLoadRegImm(v2, ApInt(3, 64), MicroOpBits::B64);
        b.emitOpBinaryRegImm(v2, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    }

    void buildMixedIntFloat(MicroBuilder& b, CallConvKind callConvKind)
    {
        constexpr MicroReg vi  = MicroReg::virtualIntReg(20);
        constexpr MicroReg vf0 = MicroReg::virtualFloatReg(0);
        constexpr MicroReg vf1 = MicroReg::virtualFloatReg(1);
        constexpr MicroReg vf2 = MicroReg::virtualFloatReg(2);
        constexpr MicroReg vf3 = MicroReg::virtualFloatReg(3);

        b.emitLoadRegImm(vi, ApInt(9, 64), MicroOpBits::B64);
        b.emitClearReg(vf0, MicroOpBits::B64);
        b.emitClearReg(vf1, MicroOpBits::B64);
        b.emitOpBinaryRegReg(vf0, vf1, MicroOp::FloatXor, MicroOpBits::B64);
        b.emitCallReg(MicroReg::intReg(0), callConvKind);
        b.emitOpBinaryRegImm(vi, ApInt(2, 64), MicroOp::Add, MicroOpBits::B64);
        b.emitClearReg(vf2, MicroOpBits::B64);
        b.emitClearReg(vf3, MicroOpBits::B64);
        b.emitOpBinaryRegReg(vf2, vf3, MicroOp::FloatXor, MicroOpBits::B64);
    }

    void buildLotsOfVirtualRegs(MicroBuilder& b, CallConvKind callConvKind)
    {
        for (uint32_t i = 0; i < 128; ++i)
        {
            const auto v = MicroReg::virtualIntReg(1000 + i);
            b.emitLoadRegImm(v, ApInt(i + 1, 64), MicroOpBits::B64);
            b.emitOpBinaryRegImm(v, ApInt((i & 7) + 1, 64), MicroOp::Add, MicroOpBits::B64);
            if ((i % 16) == 15)
                b.emitCallReg(MicroReg::intReg(0), callConvKind);
        }

        for (uint32_t i = 0; i < 64; ++i)
        {
            const auto v0 = MicroReg::virtualFloatReg(2000 + i * 2);
            const auto v1 = MicroReg::virtualFloatReg(2000 + i * 2 + 1);
            b.emitClearReg(v0, MicroOpBits::B64);
            b.emitClearReg(v1, MicroOpBits::B64);
            b.emitOpBinaryRegReg(v0, v1, MicroOp::FloatXor, MicroOpBits::B64);
            if ((i % 16) == 15)
                b.emitCallReg(MicroReg::intReg(0), callConvKind);
        }
    }

    void buildPersistentWithReturn(MicroBuilder& b, CallConvKind callConvKind)
    {
        constexpr MicroReg v0 = MicroReg::virtualIntReg(3000);

        b.emitLoadRegImm(v0, ApInt(1, 64), MicroOpBits::B64);
        b.emitCallReg(MicroReg::intReg(0), callConvKind);
        b.emitOpBinaryRegImm(v0, ApInt(2, 64), MicroOp::Add, MicroOpBits::B64);
        b.emitRet();
    }

    void buildNoPersistentWithReturn(MicroBuilder& b, CallConvKind)
    {
        constexpr MicroReg v0 = MicroReg::virtualIntReg(3100);

        b.emitLoadRegImm(v0, ApInt(3, 64), MicroOpBits::B64);
        b.emitRet();
    }

    void buildIntSpillPressureAcrossCall(MicroBuilder& b, CallConvKind callConvKind)
    {
        for (uint32_t i = 0; i < 24; ++i)
        {
            const auto v = MicroReg::virtualIntReg(4000 + i);
            b.emitLoadRegImm(v, ApInt(i + 1, 64), MicroOpBits::B64);
        }

        b.emitCallReg(MicroReg::intReg(0), callConvKind);

        for (uint32_t i = 0; i < 24; ++i)
        {
            const auto v = MicroReg::virtualIntReg(4000 + i);
            b.emitOpBinaryRegImm(v, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
        }

        b.emitRet();
    }

    constexpr uint32_t K_FLOAT_SPILL_VALUE_COUNT = 16;

    void buildFloatSpillAcrossCallNoPersistentRegs(MicroBuilder& b, CallConvKind callConvKind)
    {
        for (uint32_t i = 0; i < K_FLOAT_SPILL_VALUE_COUNT; ++i)
        {
            const auto v = MicroReg::virtualFloatReg(5000 + i);
            b.emitClearReg(v, MicroOpBits::B64);
        }

        b.emitCallReg(MicroReg::intReg(0), callConvKind);

        for (uint32_t i = 0; i < K_FLOAT_SPILL_VALUE_COUNT; ++i)
        {
            const auto v = MicroReg::virtualFloatReg(5000 + i);
            b.emitOpBinaryRegReg(v, v, MicroOp::FloatXor, MicroOpBits::B64);
        }

        b.emitRet();
    }

    void buildForbiddenIntArgRegs(MicroBuilder& b, CallConvKind callConvKind)
    {
        const CallConv& conv = CallConv::get(callConvKind);

        constexpr MicroReg v0 = MicroReg::virtualIntReg(6000);
        constexpr MicroReg v1 = MicroReg::virtualIntReg(6001);
        b.addVirtualRegForbiddenPhysRegs(v0, conv.intArgRegs);
        b.addVirtualRegForbiddenPhysRegs(v1, conv.intArgRegs);

        b.emitLoadRegImm(v0, ApInt(11, 64), MicroOpBits::B64);
        b.emitLoadRegImm(v1, ApInt(7, 64), MicroOpBits::B64);
        b.emitOpBinaryRegReg(v0, v1, MicroOp::Add, MicroOpBits::B64);
        b.emitRet();
    }

    void buildSpillAcrossBalancedControlFlow(MicroBuilder& b, CallConvKind callConvKind)
    {
        const CallConv&     conv      = CallConv::get(callConvKind);
        const MicroLabelRef elseLabel = b.createLabel();
        const MicroLabelRef doneLabel = b.createLabel();

        for (uint32_t i = 0; i < 20; ++i)
        {
            const auto v = MicroReg::virtualIntReg(7000 + i);
            b.emitLoadRegImm(v, ApInt(i + 3, 64), MicroOpBits::B64);
        }

        constexpr MicroReg cmpL = MicroReg::virtualIntReg(7100);
        constexpr MicroReg cmpR = MicroReg::virtualIntReg(7101);
        b.emitLoadRegImm(cmpL, ApInt(1, 64), MicroOpBits::B64);
        b.emitLoadRegImm(cmpR, ApInt(2, 64), MicroOpBits::B64);
        b.emitCmpRegReg(cmpL, cmpR, MicroOpBits::B64);
        b.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, elseLabel);

        b.emitOpBinaryRegImm(conv.stackPointer, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
        b.emitCallReg(MicroReg::intReg(0), callConvKind);
        b.emitOpBinaryRegImm(conv.stackPointer, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
        b.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);

        b.placeLabel(elseLabel);
        b.emitOpBinaryRegImm(conv.stackPointer, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
        b.emitCallReg(MicroReg::intReg(0), callConvKind);
        b.emitOpBinaryRegImm(conv.stackPointer, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);

        b.placeLabel(doneLabel);
        for (uint32_t i = 0; i < 20; ++i)
        {
            const auto v = MicroReg::virtualIntReg(7000 + i);
            b.emitOpBinaryRegImm(v, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        }

        b.emitRet();
    }

    void buildKnownComputedJump(MicroBuilder& b, CallConvKind callConvKind)
    {
        const CallConv&     conv       = CallConv::get(callConvKind);
        constexpr MicroReg  targetReg  = MicroReg::virtualIntReg(7200);
        constexpr MicroReg  liveReg    = MicroReg::virtualIntReg(7201);
        const MicroLabelRef firstLabel = b.createLabel();
        const MicroLabelRef nextLabel  = b.createLabel();
        const MicroLabelRef doneLabel  = b.createLabel();
        const std::array    targets    = {firstLabel, nextLabel};

        b.emitLoadLabelAddress(targetReg, firstLabel);
        b.emitLoadRegImm(liveReg, ApInt(10, 64), MicroOpBits::B64);
        b.emitJumpReg(targetReg, targets);

        b.placeLabel(firstLabel);
        b.emitOpBinaryRegImm(liveReg, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        b.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);

        b.placeLabel(nextLabel);
        b.emitOpBinaryRegImm(liveReg, ApInt(2, 64), MicroOp::Add, MicroOpBits::B64);

        b.placeLabel(doneLabel);
        b.emitLoadRegReg(conv.intReturn, liveReg, MicroOpBits::B64);
        b.emitRet();
    }

    // Keep many words live around a computed dispatch. The arms use different
    // subsets, so a value in a spill home at the jump can want a register at
    // some of its labels and retain the home at others.
    //
    // A nonzero `frameBytes` gives the function a frame, and the third arm returns on the
    // spot, so its frame release precedes the arms listed after it in the code. Those arms
    // are reached only through the jump table and run with the frame still allocated: their
    // spill accesses must land above the frame.
    Result verifyDenseSwitchAllocation(TaskContext& ctx, const CallConvKind kind, const uint32_t wordCount, const uint32_t caseCount, const bool usesIntervals, const uint32_t frameBytes = 0)
    {
        MicroBuilder builder(ctx);
        builder.setBackendBuildCfg({.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2});
        const CallConv& conv      = CallConv::get(kind);
        uint32_t        nextIndex = 1;
        const auto      reg       = [&] {
            return MicroReg::virtualIntReg(nextIndex++);
        };
        constexpr auto word      = MicroOpBits::B64;
        constexpr auto dword     = MicroOpBits::B32;
        const auto     immediate = [](const uint64_t value) {
            return ApInt(value, 64);
        };
        const auto bin = [&](const MicroReg dst, const MicroReg src, const MicroOp op) {
            builder.emitOpBinaryRegReg(dst, src, op, word);
        };
        const auto imm = [&](const MicroReg dst, const uint64_t src, const MicroOp op) {
            builder.emitOpBinaryRegImm(dst, immediate(src), op, word);
        };
        const auto copy = [&](const MicroReg dst, const MicroReg src) {
            builder.emitLoadRegReg(dst, src, word);
        };
        const auto jump = [&](const MicroCond cond, const MicroLabelRef target) {
            builder.emitJumpToLabel(cond, dword, target);
        };
        if (frameBytes)
            builder.emitOpBinaryRegImm(conv.stackPointer, immediate(frameBytes), MicroOp::Subtract, word);
        const auto seed = reg(), code = reg(), scratch = reg(), turns = reg();
        copy(seed, conv.intArgRegs[3]);
        copy(code, conv.intArgRegs[0]);
        copy(scratch, conv.intArgRegs[1]);
        copy(turns, conv.intArgRegs[2]);
        SmallVector<MicroReg, 16> words;
        for (uint32_t i = 0; i < wordCount; ++i)
        {
            const auto tmp = reg();
            copy(tmp, seed);
            imm(tmp, i * 13 + 19, MicroOp::Xor);
            words.push_back(reg());
            copy(words.back(), tmp);
        }
        const auto counter = reg();
        builder.emitLoadRegImm(counter, immediate(0), word);
        const auto                     header = builder.createLabel(), done = builder.createLabel(), latch = builder.createLabel();
        const auto                     otherwise = builder.createLabel(), table = builder.createLabel();
        SmallVector<MicroLabelRef, 64> cases;
        for (uint32_t i = 0; i < caseCount; ++i)
            cases.push_back(builder.createLabel());
        builder.placeLabel(header);
        builder.emitCmpRegReg(counter, turns, word);
        jump(MicroCond::AboveOrEqual, done);
        const auto index = reg(), opcode = reg(), base = reg(), destination = reg();
        copy(index, counter);
        imm(index, 4095, MicroOp::And);
        builder.emitLoadAmcRegMem(opcode, word, code, index, 1, 0, MicroOpBits::B8);
        builder.emitCmpRegImm(opcode, immediate(caseCount - 1), word);
        jump(MicroCond::Above, otherwise);
        builder.emitLoadLabelAddress(base, table);
        builder.emitLoadAmcRegMem(destination, dword, base, opcode, 4, 0, dword);
        builder.emitLoadSignedExtendRegReg(destination, destination, word, dword);
        bin(destination, base, MicroOp::Add);
        builder.emitJumpReg(destination, cases);
        builder.placeLabel(table);
        builder.emitJumpTableData(cases);
        for (uint32_t i = 0; i < caseCount; ++i)
        {
            builder.placeLabel(cases[i]);
            const uint32_t a = i * 3 % wordCount;
            const uint32_t b = (a + 1 + i / wordCount) % wordCount;
            const uint32_t c = (a + 3 + i / wordCount) % wordCount;
            if (frameBytes && i == 2)
            {
                bin(words[a], words[b], MicroOp::Add);
                copy(conv.intReturn, words[a]);
                builder.emitOpBinaryRegImm(conv.stackPointer, immediate(frameBytes), MicroOp::Add, word);
                builder.emitRet();
                continue;
            }
            if (i % 4 == 0)
            {
                const auto tmp = reg();
                copy(tmp, words[b]);
                imm(tmp, i * 7 + 11, MicroOp::Xor);
                bin(words[a], tmp, MicroOp::Add);
            }
            else if (i % 4 == 1)
            {
                const auto tmp = reg();
                copy(tmp, words[b]);
                imm(tmp, i % 13 + 3, MicroOp::ShiftRight);
                bin(tmp, words[c], MicroOp::Add);
                bin(words[a], tmp, MicroOp::Xor);
            }
            else
            {
                const auto offset = reg(), tmp = reg();
                copy(offset, counter);
                bin(offset, words[b], MicroOp::Add);
                imm(offset, 127, MicroOp::And);
                if (i % 4 == 2)
                {
                    builder.emitLoadAmcRegMem(tmp, word, scratch, offset, 8, 0, word);
                    bin(tmp, words[c], MicroOp::Add);
                    bin(words[a], tmp, MicroOp::Xor);
                }
                else
                {
                    copy(tmp, words[a]);
                    bin(tmp, words[c], MicroOp::Xor);
                    builder.emitLoadAmcMemReg(scratch, offset, 8, 0, word, tmp, word);
                    const auto delta = reg();
                    copy(delta, words[c]);
                    imm(delta, i % 11 + 5, MicroOp::ShiftRight);
                    bin(words[a], delta, MicroOp::Add);
                }
            }
            jump(MicroCond::Unconditional, latch);
        }
        builder.placeLabel(otherwise);
        imm(words.front(), 0x9e37, MicroOp::Xor);
        builder.placeLabel(latch);
        imm(counter, 1, MicroOp::Add);
        jump(MicroCond::Unconditional, header);
        builder.placeLabel(done);
        const auto checksum = reg();
        builder.emitLoadRegImm(checksum, immediate(14695981039346656037ull), word);
        const auto prime = reg();
        builder.emitLoadRegImm(prime, immediate(1099511628211ull), word);
        for (const MicroReg value : words)
        {
            bin(checksum, value, MicroOp::Xor);
            bin(checksum, prime, MicroOp::MultiplySigned);
        }
        const auto extra = reg();
        imm(seed, 127, MicroOp::And);
        builder.emitLoadAmcRegMem(extra, word, scratch, seed, 8, 0, word);
        bin(checksum, extra, MicroOp::Xor);
        copy(conv.intReturn, checksum);
        if (frameBytes)
            builder.emitOpBinaryRegImm(conv.stackPointer, immediate(frameBytes), MicroOp::Add, word);
        builder.emitRet();

        MicroRegisterAllocationPass registerAllocation;
        MicroPassManager            passes;
        passes.addStartPass(registerAllocation);
        MicroPassContext pass;
        pass.callConvKind = kind;
        SWC_RESULT(builder.runPasses(passes, nullptr, pass));
        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
        SWC_RESULT(verifyCallConvConformity(builder, conv));
        if (pass.intervalAllocated != usesIntervals || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpReg) != 1)
            return Result::Error;

        // The function owns no local: every stack access is a spill slot, and the spill slots
        // sit above the frame the function allocated itself.
        if (frameBytes)
        {
            const MicroOperandStorage& operands = builder.operands();
            uint32_t                   accesses = 0;
            for (const auto& inst : builder.instructions().view())
            {
                const MicroInstrOperand* ops = inst.ops(operands);
                if (inst.op == MicroInstrOpcode::LoadRegMem && ops[1].reg == conv.stackPointer)
                {
                    ++accesses;
                    if (ops[3].valueU64 < frameBytes)
                        return Result::Error;
                }
                else if (inst.op == MicroInstrOpcode::LoadMemReg && ops[0].reg == conv.stackPointer)
                {
                    ++accesses;
                    if (ops[3].valueU64 < frameBytes)
                        return Result::Error;
                }
            }

            if (!accesses)
                return Result::Error;
        }

        return Result::Continue;
    }

    void buildLoadBaseAddressAcrossCall(MicroBuilder& b, CallConvKind callConvKind)
    {
        const CallConv& conv = CallConv::get(callConvKind);

        constexpr MicroReg basePtr     = MicroReg::virtualIntReg(7200);
        constexpr MicroReg storedValue = MicroReg::virtualIntReg(7201);
        constexpr MicroReg loadedValue = MicroReg::virtualIntReg(7202);
        constexpr MicroReg reloadValue = MicroReg::virtualIntReg(7203);

        b.emitLoadRegReg(basePtr, conv.stackPointer, MicroOpBits::B64);
        b.emitOpBinaryRegImm(basePtr, ApInt(0x40, 64), MicroOp::Add, MicroOpBits::B64);
        b.emitLoadRegImm(storedValue, ApInt(0x11223344, 64), MicroOpBits::B64);
        b.emitLoadMemReg(basePtr, 0, storedValue, MicroOpBits::B32);
        b.emitLoadRegMem(loadedValue, basePtr, 0, MicroOpBits::B64);
        b.emitLoadRegReg(conv.intArgRegs[0], loadedValue, MicroOpBits::B64);
        b.emitCallReg(MicroReg::intReg(0), callConvKind);
        b.emitLoadRegMem(reloadValue, basePtr, 0, MicroOpBits::B32);
        b.emitRet();
    }

    void buildConcreteLoadDestAcrossCall(MicroBuilder& b, CallConvKind callConvKind)
    {
        const CallConv& conv = CallConv::get(callConvKind);

        constexpr MicroReg basePtr     = MicroReg::virtualIntReg(7300);
        constexpr MicroReg storedValue = MicroReg::virtualIntReg(7301);
        constexpr MicroReg reloadValue = MicroReg::virtualIntReg(7302);

        SWC_ASSERT(!conv.intArgRegs.empty());

        b.emitLoadRegReg(basePtr, conv.stackPointer, MicroOpBits::B64);
        b.emitOpBinaryRegImm(basePtr, ApInt(0x48, 64), MicroOp::Add, MicroOpBits::B64);
        b.emitLoadRegImm(storedValue, ApInt(0x55667788, 64), MicroOpBits::B64);
        b.emitLoadMemReg(basePtr, 0, storedValue, MicroOpBits::B32);
        b.emitLoadRegMem(conv.intArgRegs[0], basePtr, 0, MicroOpBits::B64);
        b.emitCallReg(MicroReg::intReg(0), callConvKind);
        b.emitLoadRegMem(reloadValue, basePtr, 0, MicroOpBits::B32);
        b.emitRet();
    }

    void buildVirtualDefAvoidsLiveConcreteReg(MicroBuilder& b, CallConvKind callConvKind)
    {
        const CallConv& conv = CallConv::get(callConvKind);

        constexpr MicroReg liveAddrReg = MicroReg::intReg(11);
        constexpr MicroReg altReg      = MicroReg::intReg(10);
        constexpr MicroReg srcReg      = MicroReg::intReg(8);
        constexpr MicroReg tmpValue    = MicroReg::virtualIntReg(7400);

        SmallVector<MicroReg> forbiddenRegs;
        for (const auto reg : conv.intRegs)
        {
            if (reg == liveAddrReg || reg == altReg)
                continue;

            forbiddenRegs.push_back(reg);
        }

        b.addVirtualRegForbiddenPhysRegs(tmpValue, forbiddenRegs.span());
        b.emitLoadRegReg(liveAddrReg, conv.stackPointer, MicroOpBits::B64);
        b.emitOpBinaryRegImm(liveAddrReg, ApInt(0x40, 64), MicroOp::Add, MicroOpBits::B64);
        b.emitLoadRegImm(srcReg, ApInt(0x11223344, 64), MicroOpBits::B64);
        b.emitLoadRegReg(tmpValue, srcReg, MicroOpBits::B64);
        b.emitLoadMemReg(conv.stackPointer, 0x20, liveAddrReg, MicroOpBits::B64);
        b.emitLoadRegReg(conv.intReturn, tmpValue, MicroOpBits::B64);
        b.emitRet();
    }

    void buildConcreteCopyUsesPersistentFallback(MicroBuilder& b, CallConvKind callConvKind)
    {
        const CallConv& conv = CallConv::get(callConvKind);
        if (conv.intPersistentRegs.empty())
            return;

        const MicroReg     srcReg     = conv.intArgRegs.empty() ? conv.intTransientRegs[0] : conv.intArgRegs[0];
        constexpr MicroReg savedValue = MicroReg::virtualIntReg(7401);

        SmallVector<MicroReg> forbiddenRegs;
        for (const auto reg : conv.intTransientRegs)
        {
            if (reg == srcReg)
                continue;

            forbiddenRegs.push_back(reg);
        }

        b.addVirtualRegForbiddenPhysRegs(savedValue, forbiddenRegs.span());
        b.emitLoadRegImm(srcReg, ApInt(0x11223344, 64), MicroOpBits::B64);
        b.emitLoadRegReg(savedValue, srcReg, MicroOpBits::B64);
        b.emitLoadRegImm(srcReg, ApInt(0x55667788, 64), MicroOpBits::B64);
        b.emitLoadRegReg(conv.intReturn, savedValue, MicroOpBits::B64);
        b.emitRet();
    }

    void buildVirtualCopyCoalescing(MicroBuilder& b, CallConvKind callConvKind)
    {
        const CallConv& conv = CallConv::get(callConvKind);

        constexpr MicroReg srcValue  = MicroReg::virtualIntReg(7500);
        constexpr MicroReg copiedReg = MicroReg::virtualIntReg(7501);

        b.addVirtualRegForbiddenPhysReg(srcValue, conv.intReturn);
        b.emitLoadRegImm(srcValue, ApInt(0x11223344, 64), MicroOpBits::B64);
        b.emitLoadRegReg(copiedReg, srcValue, MicroOpBits::B64);
        b.emitLoadRegReg(conv.intReturn, copiedReg, MicroOpBits::B64);
        b.emitRet();
    }

    void buildBarrieredVirtualCopyTransfer(MicroBuilder& b, CallConvKind callConvKind)
    {
        const CallConv&     conv         = CallConv::get(callConvKind);
        const MicroLabelRef barrierLabel = b.createLabel();

        constexpr MicroReg srcValue  = MicroReg::virtualIntReg(7550);
        constexpr MicroReg copiedReg = MicroReg::virtualIntReg(7551);

        b.emitLoadRegImm(srcValue, ApInt(0x55667788, 64), MicroOpBits::B64);
        b.emitLoadRegReg(copiedReg, srcValue, MicroOpBits::B64);
        b.placeLabel(barrierLabel);
        b.emitLoadRegReg(conv.intReturn, copiedReg, MicroOpBits::B64);
        b.emitRet();
    }

    void buildImmediateRematerialization(MicroBuilder& b, CallConvKind callConvKind)
    {
        const CallConv& conv = CallConv::get(callConvKind);
        SWC_ASSERT(!conv.intTransientRegs.empty());

        const MicroReg        forcedReg  = conv.intTransientRegs.back();
        constexpr MicroReg    rematValue = MicroReg::virtualIntReg(7600);
        SmallVector<MicroReg> forbiddenRegs;
        forbiddenRegs.reserve(conv.intRegs.size());
        for (const MicroReg reg : conv.intRegs)
        {
            if (reg == forcedReg)
                continue;

            forbiddenRegs.push_back(reg);
        }

        b.addVirtualRegForbiddenPhysRegs(rematValue, forbiddenRegs.span());
        b.emitLoadRegImm(rematValue, ApInt(0x12345678, 64), MicroOpBits::B64);
        b.emitLoadRegImm(forcedReg, ApInt(0x55, 64), MicroOpBits::B64);
        b.emitLoadRegReg(conv.intReturn, rematValue, MicroOpBits::B64);
        b.emitRet();
    }

    void buildLocalStackBaseAcrossBoundary(MicroBuilder& b, CallConvKind callConvKind)
    {
        const CallConv&     conv        = CallConv::get(callConvKind);
        const MicroLabelRef resumeLabel = b.createLabel();

        constexpr MicroReg stackBase = MicroReg::virtualIntReg(7700);
        b.emitLoadRegReg(stackBase, conv.stackPointer, MicroOpBits::B64);
        b.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, resumeLabel);
        b.placeLabel(resumeLabel);
        b.emitLoadRegReg(conv.intReturn, stackBase, MicroOpBits::B64);
        b.emitRet();
    }

    bool isStackAdjust(const MicroInstr& inst, MicroOperandStorage& operands, MicroReg stackPtr, MicroOp op)
    {
        if (inst.op != MicroInstrOpcode::OpBinaryRegImm)
            return false;

        const MicroInstrOperand* ops = inst.ops(operands);
        return ops[0].reg == stackPtr && ops[1].opBits == MicroOpBits::B64 && ops[2].microOp == op;
    }

    bool hasPersistentFrameOps(MicroBuilder& builder, const CallConv& conv)
    {
        auto& storeOps = builder.operands();
        bool  hasSub   = false;
        bool  hasAdd   = false;
        bool  hasStore = false;
        bool  hasLoad  = false;
        bool  hasPush  = false;
        bool  hasPop   = false;

        for (const auto& inst : builder.instructions().view())
        {
            if (isStackAdjust(inst, storeOps, conv.stackPointer, MicroOp::Subtract))
                hasSub = true;
            else if (isStackAdjust(inst, storeOps, conv.stackPointer, MicroOp::Add))
                hasAdd = true;
            else if (inst.op == MicroInstrOpcode::Push)
                hasPush = true;
            else if (inst.op == MicroInstrOpcode::Pop)
                hasPop = true;
            else if (inst.op == MicroInstrOpcode::LoadMemReg)
            {
                const MicroInstrOperand* ops = inst.ops(storeOps);
                if (ops[0].reg == conv.stackPointer)
                    hasStore = true;
            }
            else if (inst.op == MicroInstrOpcode::LoadRegMem)
            {
                const MicroInstrOperand* ops = inst.ops(storeOps);
                if (ops[1].reg == conv.stackPointer)
                    hasLoad = true;
            }
        }

        const bool hasPushPopFrame = hasPush && hasPop;
        const bool hasStackFrame   = hasSub && hasAdd && hasStore && hasLoad;
        return hasPushPopFrame || hasStackFrame;
    }

    bool hasSpillFrameOps(MicroBuilder& builder, const CallConv& conv)
    {
        auto& storeOps = builder.operands();
        bool  hasSub   = false;
        bool  hasAdd   = false;
        bool  hasStore = false;
        bool  hasLoad  = false;

        std::unordered_set<MicroReg> spillBaseRegs;
        spillBaseRegs.insert(conv.stackPointer);

        for (const auto& inst : builder.instructions().view())
        {
            if (isStackAdjust(inst, storeOps, conv.stackPointer, MicroOp::Subtract))
            {
                hasSub = true;
                continue;
            }

            if (isStackAdjust(inst, storeOps, conv.stackPointer, MicroOp::Add))
            {
                hasAdd = true;
                continue;
            }

            if (inst.op == MicroInstrOpcode::LoadRegReg)
            {
                const MicroInstrOperand* ops = inst.ops(storeOps);
                if (ops[1].reg == conv.stackPointer && ops[2].opBits == MicroOpBits::B64)
                    spillBaseRegs.insert(ops[0].reg);
                continue;
            }

            if (inst.op != MicroInstrOpcode::LoadMemReg && inst.op != MicroInstrOpcode::LoadRegMem)
                continue;

            const MicroInstrOperand* ops = inst.ops(storeOps);
            if (inst.op == MicroInstrOpcode::LoadMemReg)
            {
                if (spillBaseRegs.contains(ops[0].reg))
                    hasStore = true;
            }
            else if (spillBaseRegs.contains(ops[1].reg))
            {
                hasLoad = true;
            }
        }

        return hasSub && hasAdd && hasStore && hasLoad;
    }

    // Instructions of one opcode that sit past the last call. A value live
    // across a call is re-established there, so this is what tells a real
    // rematerialization apart from the definition the fixture already had.
    uint32_t countOpcodeAfterLastCall(MicroBuilder& builder, MicroInstrOpcode opcode)
    {
        uint32_t result = 0;
        for (const auto& inst : builder.instructions().view())
        {
            if (MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::IsCallInstruction))
                result = 0;
            else if (inst.op == opcode)
                result++;
        }

        return result;
    }

    uint32_t countLoadRegImmValue(MicroBuilder& builder, uint64_t value)
    {
        uint32_t result   = 0;
        auto&    storeOps = builder.operands();
        for (const auto& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadRegImm)
                continue;

            const MicroInstrOperand* ops = inst.ops(storeOps);
            if (ops && ops[2].immediateValue(64).as64() == value)
                result++;
        }

        return result;
    }

    bool containsIntArgRegs(MicroBuilder& builder, const CallConv& conv)
    {
        auto& storeOps = builder.operands();
        for (const auto& inst : builder.instructions().view())
        {
            MicroInstrRegOperandRefs refs;
            inst.collectRegOperands(storeOps, refs, nullptr);
            for (const auto& microLabelRef : refs)
            {
                if (!microLabelRef.reg)
                    continue;

                const MicroReg reg = *microLabelRef.reg;
                if (!reg.isInt())
                    continue;

                if (std::ranges::find(conv.intArgRegs, reg) != conv.intArgRegs.end())
                    return true;
            }
        }

        return false;
    }

    bool hasAliasingLoadBase(MicroBuilder& builder)
    {
        auto& storeOps = builder.operands();
        for (const auto& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadRegMem &&
                inst.op != MicroInstrOpcode::LoadSignedExtRegMem &&
                inst.op != MicroInstrOpcode::LoadZeroExtRegMem)
                continue;

            const MicroInstrOperand* ops = inst.ops(storeOps);
            if (!ops)
                continue;

            if (ops[0].reg == ops[1].reg)
                return true;
        }

        return false;
    }

    bool returnUsesReg(MicroBuilder& builder, MicroReg returnReg, MicroReg reg)
    {
        auto& storeOps = builder.operands();
        for (const auto& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadRegReg)
                continue;

            const MicroInstrOperand* ops = inst.ops(storeOps);
            if (!ops)
                continue;

            if (ops[0].reg == returnReg && ops[1].reg == reg)
                return true;
        }

        return false;
    }

    bool returnUsesPersistentReg(MicroBuilder& builder, MicroReg returnReg, const CallConv& conv)
    {
        auto& storeOps = builder.operands();
        for (const auto& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadRegReg)
                continue;

            const MicroInstrOperand* ops = inst.ops(storeOps);
            if (!ops || ops[0].reg != returnReg)
                continue;

            if (std::ranges::find(conv.intPersistentRegs, ops[1].reg) != conv.intPersistentRegs.end())
                return true;
        }

        return false;
    }

}

SWC_TEST_BEGIN(MicroReg_SameClassMatchesVirtualAndPhysicalRegisters)
{
    if (!MicroReg::virtualIntReg(0).isSameClass(MicroReg::intReg(1)))
        return Result::Error;
    if (!MicroReg::intReg(1).isSameClass(MicroReg::virtualIntReg(0)))
        return Result::Error;
    if (!MicroReg::virtualFloatReg(0).isSameClass(MicroReg::floatReg(1)))
        return Result::Error;
    if (!MicroReg::floatReg(1).isSameClass(MicroReg::virtualFloatReg(0)))
        return Result::Error;

    if (MicroReg::virtualIntReg(0).isSameClass(MicroReg::floatReg(0)))
        return Result::Error;
    if (MicroReg::virtualFloatReg(0).isSameClass(MicroReg::intReg(0)))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_UsesDedicatedLocalStackBaseRegister)
{
    for (const auto callConvKind : testedCallConvs())
    {
        const CallConv& conv                  = CallConv::get(callConvKind);
        const MicroReg  preferredStackBaseReg = conv.preferredLocalStackBaseReg();
        if (!preferredStackBaseReg.isValid())
            continue;

        constexpr MicroReg stackBase = MicroReg::virtualIntReg(7700);
        MicroBuilder       builder(ctx);
        buildLocalStackBaseAcrossBoundary(builder, callConvKind);

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);

        MicroPassContext passCtx;
        passCtx.callConvKind             = callConvKind;
        passCtx.debugStackBaseVirtualReg = stackBase;
        passCtx.keepLocalStackBase       = true;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
        if (passCtx.debugStackBasePhysReg != preferredStackBaseReg)
            return Result::Error;
    }
}
SWC_TEST_END()

// Without debug records, a local-stack base whose stack pointer never moves again is read
// through the stack pointer itself; a base the body outlives a stack adjustment keeps it.
SWC_TEST_BEGIN(RegAlloc_FoldsLocalStackBaseIntoStackPointer)
{
    const CallConv&    conv      = CallConv::get(CallConvKind::Swag);
    constexpr MicroReg stackBase = MicroReg::virtualIntReg(7700);
    for (const bool movesStack : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(0x40, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadRegReg(stackBase, conv.stackPointer, MicroOpBits::B64);
        if (movesStack)
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(0x20, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadRegMem(conv.intReturn, stackBase, 0x18, MicroOpBits::B64);
        if (movesStack)
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(0x20, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(0x40, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);
        MicroPassContext passCtx;
        passCtx.callConvKind             = CallConvKind::Swag;
        passCtx.debugStackBaseVirtualReg = stackBase;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));

        bool readsThroughStack = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            readsThroughStack |= inst.op == MicroInstrOpcode::LoadRegMem && ops && ops[0].reg == conv.intReturn &&
                                 ops[1].reg == conv.stackPointer && ops[3].valueU64 == 0x18;
        }
        if (readsThroughStack == movesStack || passCtx.localStackBaseFolded == movesStack)
            return Result::Error;
    }
}
SWC_TEST_END()

// A function whose locals were all promoted keeps no local-stack base: the register held back
// for it returns to the allocator. Debug records still name it, so a debug build keeps it.
SWC_TEST_BEGIN(RegAlloc_ReleasesUnusedLocalStackBase)
{
    const CallConv&    conv      = CallConv::get(CallConvKind::Swag);
    constexpr MicroReg stackBase = MicroReg::virtualIntReg(7700);
    constexpr MicroReg value     = MicroReg::virtualIntReg(7701);
    for (const bool keepBase : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegImm(value, ApInt(7, 64), MicroOpBits::B64);
        builder.emitLoadRegReg(conv.intReturn, value, MicroOpBits::B64);
        builder.emitRet();

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);
        MicroPassContext passCtx;
        passCtx.callConvKind             = CallConvKind::Swag;
        passCtx.debugStackBaseVirtualReg = stackBase;
        passCtx.keepLocalStackBase       = keepBase;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
        if (passCtx.debugStackBaseVirtualReg.isValid() != keepBase)
            return Result::Error;
    }
}
SWC_TEST_END()

// A float argument copied out of its register keeps that register when the copy is its last use
// there, even across a path that writes the register for an early return: the copies vanish.
SWC_TEST_BEGIN(RegAlloc_FloatArgumentsKeepTheirRegisters)
{
    const CallConv&    conv  = CallConv::get(CallConvKind::Swag);
    constexpr MicroReg x     = MicroReg::virtualFloatReg(7710);
    constexpr MicroReg y     = MicroReg::virtualFloatReg(7711);
    constexpr MicroReg count = MicroReg::virtualIntReg(7712);

    MicroBuilder builder(ctx);
    builder.setBackendBuildCfg({.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2});
    const MicroLabelRef product = builder.createLabel();
    builder.emitLoadRegReg(y, MicroReg::floatReg(1), MicroOpBits::B32);
    builder.emitLoadRegReg(x, MicroReg::floatReg(0), MicroOpBits::B32);
    builder.emitLoadRegReg(count, conv.intArgRegs[0], MicroOpBits::B64);
    builder.emitCmpRegImm(count, ApInt(3, 64), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, product);
    builder.emitLoadRegMem(MicroReg::floatReg(0), conv.stackPointer, 8, MicroOpBits::B32);
    builder.emitRet();
    builder.placeLabel(product);
    builder.emitOpBinaryRegReg(x, y, MicroOp::FloatMultiply, MicroOpBits::B32);
    builder.emitLoadRegReg(MicroReg::floatReg(0), x, MicroOpBits::B32);
    builder.emitRet();

    MicroRegisterAllocationPass regAllocPass;
    MicroPassManager            passes;
    passes.addStartPass(regAllocPass);
    MicroPassContext passCtx;
    passCtx.callConvKind = CallConvKind::Swag;
    SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
    SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));

    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadRegReg && ops && ops[0].reg.isFloat() && ops[0].reg != ops[1].reg)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_FoldedLocalStackBaseKeepsFloatCopies)
{
    // The frame base sits away from the stack pointer and a copy carries it, as a
    // 16-byte slice copied in two halves carries the slice's pointer. An integer copy
    // becomes the address computation; a float register cannot receive one, so the
    // base stays a register for it.
    const CallConv&    conv      = CallConv::get(CallConvKind::Swag);
    constexpr MicroReg stackBase = MicroReg::virtualIntReg(7700);
    constexpr MicroReg copied    = MicroReg::virtualIntReg(7701);
    constexpr MicroReg lane      = MicroReg::virtualFloatReg(7702);
    for (const bool floatCopy : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(0x40, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(stackBase, conv.stackPointer, 0x10, MicroOpBits::B64);
        if (floatCopy)
        {
            builder.emitLoadRegReg(lane, stackBase, MicroOpBits::B64);
            builder.emitLoadMemReg(stackBase, 0x18, lane, MicroOpBits::B64);
        }
        else
        {
            builder.emitLoadRegReg(copied, stackBase, MicroOpBits::B64);
            builder.emitLoadMemReg(stackBase, 0x18, copied, MicroOpBits::B64);
        }
        builder.emitLoadRegMem(conv.intReturn, stackBase, 0x18, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(0x40, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);
        MicroPassContext passCtx;
        passCtx.callConvKind             = CallConvKind::Swag;
        passCtx.debugStackBaseVirtualReg = stackBase;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));

        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadAddrRegMem && ops && ops[0].reg.isFloat())
                return Result::Error;
        }
        if (passCtx.localStackBaseFolded == floatCopy)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_LivenessRowsPreserveGlobalBitsAcrossStorageReuse)
{
    MicroLivenessMatrix                           matrix;
    constexpr uint32_t                            rows  = 9;
    constexpr uint32_t                            words = 132;
    std::array<std::array<uint64_t, words>, rows> expected{};
    for (uint32_t row = 1; row < rows; ++row)
    {
        expected[row][row * 7]         = 1ull << (row * 5);
        expected[row][words - row - 1] = 1ull << (63 - row);
    }
    std::ranges::fill(std::span(expected.back()).subspan(rows - 1), 0x1234ull);

    for (const bool compact : {true, false, true})
    {
        matrix.reset(rows, words, compact, true);
        for (uint32_t row = rows; row-- > 0;)
        {
            if (compact)
                matrix.assignRow(row, row, std::span<const uint64_t>{expected[row]}.subspan(row));
            else
                std::ranges::copy(expected[row], matrix.denseRow(row).begin());
        }
        matrix.finishRows();
        if (compact && (matrix.row(1).sparseWords.size() != 2 || !matrix.row(rows - 1).sparseWords.empty()))
            return Result::Error;

        for (uint32_t row = 0; row < rows; ++row)
        {
            std::array<uint64_t, words> visited{};
            for (const auto [index, bits] : matrix.row(row))
                visited[index] = bits;
            if (visited != expected[row])
                return Result::Error;

            std::array<uint64_t, words> copy;
            copy.fill(~0ull);
            matrix.row(row).copyTo(copy);
            if (copy != expected[row])
                return Result::Error;

            copy.fill(1);
            matrix.row(row).mergeInto(copy);
            for (uint32_t word = 0; word < words; ++word)
            {
                if (matrix.word(row, word) != expected[row][word] || copy[word] != (expected[row][word] | 1))
                    return Result::Error;
                for (uint32_t bit = 0; bit < 64; ++bit)
                    if (matrix.contains(row, word * 64 + bit) != ((expected[row][word] & (1ull << bit)) != 0))
                        return Result::Error;
            }
        }
    }
    matrix.reset(1, words, false, true);
    if (std::ranges::any_of(matrix.row(0).words, [](uint64_t word) { return word != 0; }))
        return Result::Error;
    matrix.reset(1, words, true, false);
    matrix.assignRow(0, words, {});
    matrix.finishRows();
    return matrix.row(0).empty() && !matrix.contains(0, words * 64 - 1) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_LivenessSharesUnchangedChunksAcrossRows)
{
    MicroLivenessMatrix       matrix;
    std::array<uint64_t, 322> first{};
    std::ranges::fill(std::span(first).subspan(7, 57), 3);
    std::ranges::fill(std::span(first).subspan(128), 5);
    auto second = first;
    second[129] = 9;
    matrix.reset(2, static_cast<uint32_t>(first.size()), true, true);
    matrix.assignRow(0, 7, std::span(first).subspan(7));
    matrix.assignRow(1, 7, std::span(second).subspan(7));
    matrix.finishRows();

    const auto firstRow  = matrix.row(0);
    const auto secondRow = matrix.row(1);
    if (firstRow.chunks.size() != 6 || secondRow.chunks.size() != 6 ||
        firstRow.chunks[0] != secondRow.chunks[0] || firstRow.chunks[1] != 0 ||
        firstRow.chunks[2] == secondRow.chunks[2] || firstRow.chunks[5] != secondRow.chunks[5])
        return Result::Error;

    std::array<uint64_t, 322> decoded{};
    firstRow.copyTo(decoded);
    if (decoded != first)
        return Result::Error;
    decoded.fill(0);
    for (const auto [index, bits] : secondRow)
        decoded[index] = bits;
    if (decoded != second || secondRow[6] != 0 || secondRow[65] != 0 || secondRow[129] != 9 || secondRow[322] != 0)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_BlockLivenessMatchesInstructionFixedPoint)
{
    MicroBlockLiveness solver;
    constexpr uint32_t words = 3;

    // Two disconnected loops. The second is unreachable from the entry, holds a self-loop,
    // and reads values before defining them, so they stay live around every back-edge.
    {
        LivenessGraph graph(12);
        for (const uint32_t idx : {0u, 1u, 2u, 3u, 4u})
            graph.edge(idx, idx + 1);
        graph.edge(4, 1);
        graph.edge(6, 7);
        graph.edge(7, 7);
        graph.edge(7, 8);
        graph.edge(8, 9);
        graph.edge(9, 6);
        graph.edge(9, 10);
        graph.edge(10, 11);
        graph.uses[1]  = {3, 130};
        graph.defs[3]  = {3};
        graph.uses[4]  = {70};
        graph.defs[0]  = {70};
        graph.uses[7]  = {65, 191};
        graph.defs[7]  = {65};
        graph.uses[9]  = {2};
        graph.defs[10] = {2, 191};
        graph.uses[11] = {191};
        SWC_RESULT(verifyBlockLiveness(solver, graph, words));

        // Move reads and writes into different chunks, including the final partial chunk.
        constexpr uint32_t wideWords = 257;
        graph.edge(3, 5);
        graph.edge(7, 5);
        graph.uses[1].push_back(4099);
        graph.defs[3].push_back(4099);
        graph.uses[7].push_back(8193);
        graph.defs[9].push_back(8193);
        graph.uses[11].push_back(wideWords * 64 - 1);
        SWC_RESULT(verifyBlockLiveness(solver, graph, wideWords));
    }

    // An isolated self-loop on every instruction, and a lone instruction without edges.
    {
        LivenessGraph graph(4);
        for (uint32_t idx = 0; idx < 3; ++idx)
        {
            graph.edge(idx, idx);
            graph.uses[idx] = {idx * 64 + 5};
            graph.defs[idx] = {idx * 64 + 6};
        }
        graph.uses[3] = {1};
        SWC_RESULT(verifyBlockLiveness(solver, graph, words));
    }

    // Pseudo-random graphs mixing fall-through runs, forward and backward jumps, duplicate
    // edges and unreachable code. The same solver keeps its storage across graphs.
    uint64_t   seed = 0x9E3779B97F4A7C15ull;
    const auto next = [&](const uint32_t bound) {
        seed = seed * 6364136223846793005ull + 1442695040888963407ull;
        return static_cast<uint32_t>((seed >> 33) % bound);
    };
    for (uint32_t round = 0; round < 64; ++round)
    {
        const uint32_t count = 1 + next(160);
        LivenessGraph  graph(count);
        for (uint32_t idx = 0; idx < count; ++idx)
        {
            const uint32_t kind = next(8);
            if (kind != 0 && idx + 1 < count)
                graph.edge(idx, idx + 1);
            if (kind <= 2)
                graph.edge(idx, next(count));
            if (kind == 1)
                graph.edge(idx, next(count));
            for (uint32_t use = next(3); use > 0; --use)
                graph.uses[idx].push_back(next(words * 64));
            for (uint32_t def = next(3); def > 0; --def)
                graph.defs[idx].push_back(next(words * 64));
        }
        SWC_RESULT(verifyBlockLiveness(solver, graph, words));
    }

    // A partition that would exceed its block budget reports failure.
    LivenessGraph branches(8);
    for (uint32_t idx = 0; idx < 7; ++idx)
    {
        branches.edge(idx, idx + 1);
        branches.edge(idx, 0);
    }
    return branches.partition(solver, 7) ? Result::Error : Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_CompactCyclicLivenessAcrossAllocatorsAndPassReuse)
{
    const CallConv& conv = CallConv::get(CallConvKind::C);
    for (const auto level : {Runtime::BuildCfgBackendOptimLevel::O0, Runtime::BuildCfgBackendOptimLevel::O2})
    {
        MicroRegisterAllocationPass allocation;
        // The large loops exceed the compact-storage threshold through long blocks; the
        // small loop in between reuses the same backing through dense rows.
        for (const uint32_t count : {2048u, 3u, 2048u})
        {
            MicroBuilder builder(ctx);
            builder.setBackendBuildCfg({.optimLevel = level});
            const auto pointer = conv.intArgRegs[0];
            const auto counter = MicroReg::virtualIntReg(5000);
            const auto header  = builder.createLabel();
            builder.emitLoadRegImm(counter, ApInt(3, 64), MicroOpBits::B64);
            for (uint32_t index = 0; index < count; index += 2)
                builder.emitLoadRegMem(MicroReg::virtualIntReg(index), pointer, index * sizeof(uint64_t), MicroOpBits::B64);
            builder.placeLabel(header);
            // Even values live across the back-edge; odd values are local to one iteration.
            for (uint32_t index = 0; index < count; ++index)
            {
                const auto value = MicroReg::virtualIntReg(index);
                if (index % 2)
                    builder.emitLoadRegMem(value, pointer, index * sizeof(uint64_t), MicroOpBits::B64);
                builder.emitOpBinaryRegImm(value, ApInt(index % 7 + 1, 64), MicroOp::Add, MicroOpBits::B64);
                if (index % 2)
                    builder.emitLoadMemReg(pointer, index * sizeof(uint64_t), value, MicroOpBits::B64);
            }
            builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitCmpRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, header);
            for (uint32_t index = 0; index < count; index += 2)
                builder.emitLoadMemReg(pointer, index * sizeof(uint64_t), MicroReg::virtualIntReg(index), MicroOpBits::B64);
            builder.emitRet();

            MicroPrologEpilogPass prolog;
            MicroPassManager      passes;
            passes.addStartPass(allocation);
            passes.addStartPass(prolog);
            MicroPassContext passContext;
            passContext.callConvKind           = CallConvKind::C;
            passContext.preservePersistentRegs = true;
            SWC_RESULT(builder.runPasses(passes, nullptr, passContext));
            SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
            if (passContext.intervalAllocated != (level == Runtime::BuildCfgBackendOptimLevel::O2))
                return Result::Error;

            std::vector<uint64_t> values(count);
            for (uint32_t index = 0; index < count; ++index)
                values[index] = index;
            SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values.data()));
            for (uint32_t index = 0; index < count; ++index)
                if (values[index] != index + 3 * (index % 7 + 1))
                    return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_PersistentAcross)
{
    SWC_RESULT(runCase(ctx, buildPersistentAcross));
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_PrefersPersistentOwnerOverFreeRegisterEndingAtCall)
{
    const CallConv&    conv    = CallConv::get(CallConvKind::WindowsX64);
    constexpr MicroReg owner   = MicroReg::virtualIntReg(8000);
    constexpr MicroReg current = MicroReg::virtualIntReg(8001);
    constexpr MicroReg r8      = MicroReg::intReg(8);
    constexpr MicroReg r12     = MicroReg::intReg(12);
    MicroBuilder       builder(ctx);
    builder.setBackendBuildCfg({.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2});
    for (const MicroReg reg : conv.intRegs)
    {
        if (reg != r12)
            builder.addVirtualRegForbiddenPhysReg(owner, reg);
        if (reg != r8 && reg != r12)
            builder.addVirtualRegForbiddenPhysReg(current, reg);
    }
    builder.emitLoadRegImm(owner, ApInt(42, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(current, ApInt(7, 64), MicroOpBits::B64);
    const MicroInstrRef currentDef = builder.instructions().lastInstructionRef();
    builder.emitCallReg(MicroReg::intReg(0), CallConvKind::WindowsX64);
    builder.emitLoadMemReg(conv.stackPointer, 32, current, MicroOpBits::B64);
    builder.emitLoadMemReg(conv.stackPointer, 40, owner, MicroOpBits::B64);
    builder.emitRet();

    MicroRegisterAllocationPass pass;
    MicroPassContext            passCtx;
    passCtx.taskContext  = &ctx;
    passCtx.builder      = &builder;
    passCtx.instructions = &builder.instructions();
    passCtx.operands     = &builder.operands();
    passCtx.callConvKind = CallConvKind::WindowsX64;
    SWC_RESULT(pass.run(passCtx));
    SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
    const MicroInstr* currentInst = builder.instructions().ptr(currentDef);
    if (!passCtx.intervalAllocated || !currentInst || currentInst->op != MicroInstrOpcode::LoadRegImm ||
        currentInst->ops(builder.operands())[0].reg != r12)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// No vector register keeps its upper half across a call. Nine 256-bit values live
// together before a call, more than the caller-saved registers the call's arguments
// leave free, must still reach the callee-saved registers without a spill, and the
// one 256-bit value crossing the call must be reloaded after it rather than left in
// any vector register, even when the call records that it clobbers nothing. Only the
// conventions with callee-saved vector registers have the first question to answer.
SWC_TEST_BEGIN(RegAlloc_WideValuesBeforeCallKeepCalleeSavedRegisters)
{
    constexpr uint32_t K_WIDE_COUNT = 8;
    SymbolFunction     callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    for (const auto& [callConvKind, preciseClobbers] : {std::pair{CallConvKind::WindowsX64, false}, std::pair{CallConvKind::Swag, false}, std::pair{CallConvKind::Swag, true}})
    {
        const CallConv&    conv    = CallConv::get(callConvKind);
        constexpr MicroReg base    = MicroReg::virtualIntReg(9000);
        constexpr MicroReg crossed = MicroReg::virtualFloatReg(9100);
        MicroBuilder       builder(ctx);
        builder.setBackendBuildCfg({.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2});
        builder.emitLoadRegReg(base, conv.intArgRegs[0], MicroOpBits::B64);
        builder.emitLoadVecRegMem(crossed, base, 0x400, MicroOpBits::B256);
        for (uint32_t i = 0; i < K_WIDE_COUNT; ++i)
            builder.emitLoadVecRegMem(MicroReg::virtualFloatReg(9000 + i), base, 32ull * i, MicroOpBits::B256);
        for (uint32_t i = 0; i < K_WIDE_COUNT; ++i)
            builder.emitStoreVecMemReg(base, 32ull * i, MicroReg::virtualFloatReg(9000 + K_WIDE_COUNT - 1 - i), MicroOpBits::B256);
        if (preciseClobbers)
        {
            builder.emitCallLocal(&callee, callConvKind, 0, 0);
            builder.instructions().ptr(builder.instructions().lastInstructionRef())->setCallClobbers(builder.operands(), 0);
        }
        else
        {
            builder.emitCallReg(MicroReg::intReg(0), callConvKind);
        }
        const MicroInstrRef callRef = builder.instructions().lastInstructionRef();
        builder.emitStoreVecMemReg(base, 0x400, crossed, MicroOpBits::B256);
        const MicroInstrRef crossedUse = builder.instructions().lastInstructionRef();
        builder.emitRet();

        MicroRegisterAllocationPass pass;
        MicroPassContext            passCtx;
        passCtx.taskContext  = &ctx;
        passCtx.builder      = &builder;
        passCtx.instructions = &builder.instructions();
        passCtx.operands     = &builder.operands();
        passCtx.callConvKind = callConvKind;
        SWC_RESULT(pass.run(passCtx));
        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
        SWC_RESULT(verifyCallConvConformity(builder, conv));
        if (!passCtx.intervalAllocated)
            return Result::Error;

        // Only the crossing value touches the frame: one store before the call, one load after it.
        const auto& operands    = builder.operands();
        uint32_t    frameAccess = 0;
        bool        afterCall   = false;
        bool        reloaded    = false;
        MicroReg    crossedReg  = MicroReg::invalid();
        if (const MicroInstr* use = builder.instructions().ptr(crossedUse))
            crossedReg = use->ops(operands)[1].reg;
        for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
        {
            const MicroInstr&        inst = *it;
            const MicroInstrOperand* ops  = inst.ops(operands);
            if ((inst.op == MicroInstrOpcode::LoadRegMem && ops[1].reg == conv.stackPointer) ||
                (inst.op == MicroInstrOpcode::LoadMemReg && ops[0].reg == conv.stackPointer))
                ++frameAccess;
            if (it.current == crossedUse)
                break;
            if (afterCall && inst.op == MicroInstrOpcode::LoadRegMem && ops[0].reg == crossedReg && ops[1].reg == conv.stackPointer)
                reloaded = true;
            if (it.current == callRef)
                afterCall = true;
        }

        if (frameAccess != 2 || !reloaded)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_NoCalls)
{
    SWC_RESULT(runCase(ctx, buildNoCalls));
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_IndexedStoresKeepThreeVirtualUsesAndRepeatedOperands)
{
    const CallConv& conv = CallConv::get(CallConvKind::C);
    for (const auto level : {Runtime::BuildCfgBackendOptimLevel::O0, Runtime::BuildCfgBackendOptimLevel::O2})
    {
        MicroBuilder builder(ctx);
        builder.setBackendBuildCfg({.optimLevel = level});
        constexpr auto base  = MicroReg::virtualIntReg(0);
        constexpr auto index = MicroReg::virtualIntReg(1);
        constexpr auto value = MicroReg::virtualIntReg(2);
        builder.emitLoadRegReg(base, conv.intArgRegs[0], MicroOpBits::B64);
        builder.emitLoadRegImm(index, ApInt(1, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(value, ApInt(42, 64), MicroOpBits::B64);
        builder.emitLoadAmcMemReg(base, index, 8, 0, MicroOpBits::B64, value, MicroOpBits::B64);
        builder.emitLoadAmcMemReg(base, index, 8, 8, MicroOpBits::B64, index, MicroOpBits::B64);
        builder.emitRet();

        MicroRegisterAllocationPass allocation;
        MicroPrologEpilogPass       prolog;
        MicroPassManager            passes;
        passes.addStartPass(allocation);
        passes.addStartPass(prolog);
        MicroPassContext passContext;
        passContext.callConvKind           = CallConvKind::C;
        passContext.preservePersistentRegs = true;
        SWC_RESULT(builder.runPasses(passes, nullptr, passContext));
        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
        if (passContext.intervalAllocated != (level == Runtime::BuildCfgBackendOptimLevel::O2))
            return Result::Error;
        std::array<uint64_t, 4> values{};
        SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values.data()));
        if (values != std::array<uint64_t, 4>{0, 42, 1, 0})
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_MixedIntFloat)
{
    SWC_RESULT(runCase(ctx, buildMixedIntFloat));
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_LotsOfVirtualRegs)
{
    SWC_RESULT(runCase(ctx, buildLotsOfVirtualRegs));
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_PreservePersistentRegs_Enabled)
{
    for (const auto callConvKind : testedCallConvs())
    {
        MicroBuilder builder(ctx);
        buildPersistentWithReturn(builder, callConvKind);

        MicroRegisterAllocationPass regAllocPass;
        MicroPrologEpilogPass       persistentRegsPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);
        passes.addStartPass(persistentRegsPass);

        MicroPassContext passCtx;
        passCtx.callConvKind           = callConvKind;
        passCtx.preservePersistentRegs = true;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

        const bool hasFrameOps = hasPersistentFrameOps(builder, CallConv::get(callConvKind));
        if (!hasFrameOps)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_PreservePersistentRegs_Disabled)
{
    for (const auto callConvKind : testedCallConvs())
    {
        MicroBuilder builder(ctx);
        buildPersistentWithReturn(builder, callConvKind);

        MicroRegisterAllocationPass regAllocPass;
        MicroPrologEpilogPass       persistentRegsPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);
        passes.addStartPass(persistentRegsPass);

        MicroPassContext passCtx;
        passCtx.callConvKind           = callConvKind;
        passCtx.preservePersistentRegs = false;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

        const bool hasFrameOps = hasPersistentFrameOps(builder, CallConv::get(callConvKind));
        if (hasFrameOps)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_PreservePersistentRegs_NoNeed)
{
    for (const auto callConvKind : testedCallConvs())
    {
        MicroBuilder builder(ctx);
        buildNoPersistentWithReturn(builder, callConvKind);

        MicroRegisterAllocationPass regAllocPass;
        MicroPrologEpilogPass       persistentRegsPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);
        passes.addStartPass(persistentRegsPass);

        MicroPassContext passCtx;
        passCtx.callConvKind           = callConvKind;
        passCtx.preservePersistentRegs = true;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

        const bool hasFrameOps = hasPersistentFrameOps(builder, CallConv::get(callConvKind));
        if (hasFrameOps)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_LeafRemapPreservesFramePriorityAndDistinctReplacements)
{
    const CallConv& conv = CallConv::get(CallConvKind::WindowsX64);
    constexpr auto  rbx  = MicroReg::intReg(1);
    constexpr auto  rsi  = MicroReg::intReg(6);
    constexpr auto  r10  = MicroReg::intReg(10);
    constexpr auto  r11  = MicroReg::intReg(11);

    for (const bool readFrameBeforeInit : {false, true})
    {
        MicroBuilder builder(ctx);
        if (readFrameBeforeInit)
            builder.emitLoadRegReg(conv.intReturn, conv.framePointer, MicroOpBits::B64);
        builder.emitLoadRegReg(conv.framePointer, conv.stackPointer, MicroOpBits::B64);
        const auto frameInit = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegImm(conv.framePointer, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        const auto frameUse = builder.instructions().lastInstructionRef();
        builder.emitLoadRegImm(rbx, ApInt(7, 64), MicroOpBits::B64);
        const auto firstPersistent = builder.instructions().lastInstructionRef();
        builder.emitLoadRegImm(rsi, ApInt(9, 64), MicroOpBits::B64);
        const auto secondPersistent = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegReg(rbx, rsi, MicroOp::Add, MicroOpBits::B64);
        const auto combine = builder.instructions().lastInstructionRef();
        builder.emitRet();

        MicroPrologEpilogPass pass;
        MicroPassManager      passes;
        passes.addStartPass(pass);
        MicroPassContext passCtx;
        passCtx.callConvKind           = CallConvKind::WindowsX64;
        passCtx.preservePersistentRegs = true;
        passCtx.debugStackBasePhysReg  = conv.framePointer;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

        // The frame candidate has priority only after a valid first definition.
        // Each chosen transient must then remain unavailable to later candidates.
        const auto  expectedFrame  = readFrameBeforeInit ? conv.framePointer : r10;
        const auto  expectedFirst  = readFrameBeforeInit ? r10 : r11;
        const auto  expectedSecond = readFrameBeforeInit ? r11 : rsi;
        const auto& operands       = builder.operands();
        if (builder.instructions().ptr(frameInit)->ops(operands)[0].reg != expectedFrame ||
            builder.instructions().ptr(frameUse)->ops(operands)[0].reg != expectedFrame ||
            passCtx.debugStackBasePhysReg != expectedFrame)
            return Result::Error;
        if (builder.instructions().ptr(firstPersistent)->ops(operands)[0].reg != expectedFirst ||
            builder.instructions().ptr(secondPersistent)->ops(operands)[0].reg != expectedSecond)
            return Result::Error;
        const auto* combineOps = builder.instructions().ptr(combine)->ops(operands);
        if (combineOps[0].reg != expectedFirst || combineOps[1].reg != expectedSecond)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_LeafIncomingStackArgUsesEntryStackPointer)
{
    const CallConv& conv = CallConv::get(CallConvKind::WindowsX64);
    MicroBuilder    builder(ctx);
    const uint64_t  frameOffset = ABICall::incomingArgFrameOffset(conv, conv.numArgRegisterSlots());
    builder.emitLoadRegMem(conv.intReturn, conv.framePointer, frameOffset, MicroOpBits::B64);
    const MicroInstrRef loadRef = builder.instructions().lastInstructionRef();
    builder.emitRet();

    MicroPrologEpilogPass pass;
    MicroPassManager      passes;
    passes.addStartPass(pass);
    MicroPassContext passCtx;
    passCtx.callConvKind           = CallConvKind::WindowsX64;
    passCtx.preservePersistentRegs = true;
    passCtx.forceFramePointer      = true;
    SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

    const MicroInstrOperand* loadOps = builder.instructions().ptr(loadRef)->ops(builder.operands());
    if (loadOps[1].reg != conv.stackPointer || loadOps[3].valueU64 != frameOffset - sizeof(void*) || passCtx.forceFramePointer)
        return Result::Error;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op == MicroInstrOpcode::Push || inst.op == MicroInstrOpcode::Pop)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_StackMotionKeepsIncomingArgFramePointer)
{
    const CallConv& conv = CallConv::get(CallConvKind::WindowsX64);
    MicroBuilder    builder(ctx);
    const uint64_t  frameOffset = ABICall::incomingArgFrameOffset(conv, conv.numArgRegisterSlots());
    builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadRegMem(conv.intReturn, conv.framePointer, frameOffset, MicroOpBits::B64);
    const MicroInstrRef loadRef = builder.instructions().lastInstructionRef();
    builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    MicroPrologEpilogPass pass;
    MicroPassManager      passes;
    passes.addStartPass(pass);
    MicroPassContext passCtx;
    passCtx.callConvKind           = CallConvKind::WindowsX64;
    passCtx.preservePersistentRegs = true;
    passCtx.forceFramePointer      = true;
    SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

    const MicroInstrOperand* loadOps = builder.instructions().ptr(loadRef)->ops(builder.operands());
    if (loadOps[1].reg != conv.framePointer || loadOps[3].valueU64 != frameOffset || !passCtx.forceFramePointer)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_LeafRemapUsesFirstInstructionReadBeforeWrite)
{
    constexpr auto rbx = MicroReg::intReg(1);
    constexpr auto rsi = MicroReg::intReg(6);
    constexpr auto r12 = MicroReg::intReg(12);
    constexpr auto r13 = MicroReg::intReg(13);
    constexpr auto r14 = MicroReg::intReg(14);
    MicroBuilder   builder(ctx);
    builder.emitOpBinaryRegImm(rbx, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    const auto readModifyWrite = builder.instructions().lastInstructionRef();
    // The destination is enumerated before the source in a self-copy.
    builder.emitLoadRegReg(rsi, rsi, MicroOpBits::B64);
    const auto selfCopy = builder.instructions().lastInstructionRef();
    builder.emitLoadRegReg(MicroReg::intReg(0), r13, MicroOpBits::B64);
    builder.emitLoadRegImm(r13, ApInt(5, 64), MicroOpBits::B64);
    const auto lateDefinition = builder.instructions().lastInstructionRef();
    builder.emitLoadRegImm(r12, ApInt(7, 64), MicroOpBits::B64);
    const auto firstCandidate = builder.instructions().lastInstructionRef();
    builder.emitLoadRegImm(r14, ApInt(9, 64), MicroOpBits::B64);
    const auto secondCandidate = builder.instructions().lastInstructionRef();
    builder.emitOpBinaryRegReg(r12, r14, MicroOp::Add, MicroOpBits::B64);
    const auto candidateUses = builder.instructions().lastInstructionRef();
    builder.emitRet();

    MicroPrologEpilogPass pass;
    MicroPassManager      passes;
    passes.addStartPass(pass);
    MicroPassContext passCtx;
    passCtx.callConvKind           = CallConvKind::WindowsX64;
    passCtx.preservePersistentRegs = true;
    SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

    const auto& operands = builder.operands();
    if (builder.instructions().ptr(readModifyWrite)->ops(operands)[0].reg != rbx ||
        builder.instructions().ptr(selfCopy)->ops(operands)[0].reg != rsi ||
        builder.instructions().ptr(selfCopy)->ops(operands)[1].reg != rsi ||
        builder.instructions().ptr(lateDefinition)->ops(operands)[0].reg != r13)
        return Result::Error;
    if (builder.instructions().ptr(firstCandidate)->ops(operands)[0].reg != MicroReg::intReg(10) ||
        builder.instructions().ptr(secondCandidate)->ops(operands)[0].reg != MicroReg::intReg(11))
        return Result::Error;
    const auto* uses = builder.instructions().ptr(candidateUses)->ops(operands);
    if (uses[0].reg != MicroReg::intReg(10) || uses[1].reg != MicroReg::intReg(11))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_PrologRetainsEntryBoundaryAfterLongStackRelease)
{
    const CallConv& conv = CallConv::get(CallConvKind::WindowsX64);
    for (const bool adjustAfterReturn : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(32, 64), MicroOp::Subtract, MicroOpBits::B64);
        for (uint32_t i = 0; i < 32; ++i)
        {
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitNop();
        }
        builder.emitRet();
        if (adjustAfterReturn)
        {
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(conv.stackPointer, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitRet();
        }

        MicroPrologEpilogPass pass;
        MicroPassManager      passes;
        passes.addStartPass(pass);
        MicroPassContext passCtx;
        passCtx.callConvKind           = CallConvKind::WindowsX64;
        passCtx.preservePersistentRegs = true;
        passCtx.forceFramePointer      = true;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
        // The add/Nop suffix is harmless, but its Ret must still close the
        // entry run before any later instruction in storage order is examined.
        if (passCtx.forceFramePointer != adjustAfterReturn)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_BorrowRestoresKeepOrderAfterMiddleRequestExpires)
{
    const CallConv&      conv      = CallConv::get(CallConvKind::WindowsX64);
    constexpr auto       base      = MicroReg::intReg(12);
    constexpr std::array virtuals  = {MicroReg::virtualIntReg(1), MicroReg::virtualIntReg(2), MicroReg::virtualIntReg(3)};
    constexpr std::array physicals = {MicroReg::intReg(8), MicroReg::intReg(9), MicroReg::intReg(10)};
    MicroBuilder         builder(ctx);
    for (uint32_t i = 0; i < virtuals.size(); ++i)
    {
        for (const MicroReg reg : conv.intRegs)
        {
            if (reg != physicals[i])
                builder.addVirtualRegForbiddenPhysReg(virtuals[i], reg);
        }
        builder.emitLoadRegMem(virtuals[i], base, i * 8, MicroOpBits::B64);
    }
    builder.emitOpBinaryMemReg(base, 32, virtuals[1], MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(virtuals[0], virtuals[2], MicroOp::Add, MicroOpBits::B64);
    const auto finalUse = builder.instructions().lastInstructionRef();
    builder.emitRet();

    // A later sweep cannot allocate any reserved register normally. Each
    // constrained value therefore borrows its sole permitted register.
    MicroPassContext passCtx;
    passCtx.taskContext            = &ctx;
    passCtx.builder                = &builder;
    passCtx.instructions           = &builder.instructions();
    passCtx.operands               = &builder.operands();
    passCtx.callConvKind           = CallConvKind::WindowsX64;
    passCtx.globalReservedRegs     = conv.intRegs;
    passCtx.isFirstAllocationSweep = false;
    MicroRegisterAllocationPass pass;
    SWC_RESULT(pass.run(passCtx));
    SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));

    std::array<uint64_t, 3> savedOffsets{};
    uint32_t                saves    = 0;
    uint32_t                restores = 0;
    for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
    {
        const auto* ops = it->ops(builder.operands());
        if (it->op == MicroInstrOpcode::LoadMemReg && ops[0].reg == conv.stackPointer)
        {
            if (saves >= physicals.size() || ops[1].reg != physicals[saves])
                return Result::Error;
            savedOffsets[saves++] = ops[3].valueU64;
        }
        if (it.current == finalUse && restores != 1)
            return Result::Error;
        if (it->op != MicroInstrOpcode::LoadRegMem || ops[1].reg != conv.stackPointer)
            continue;
        // The middle request expires first. Its two surviving neighbors then
        // expire together and must reload in their original r8, r10 order.
        constexpr std::array order = {1u, 0u, 2u};
        if (restores >= order.size() || saves != physicals.size())
            return Result::Error;
        const uint32_t savedIndex = order[restores++];
        if (ops[0].reg != physicals[savedIndex] || ops[3].valueU64 != savedOffsets[savedIndex])
            return Result::Error;
    }
    if (saves != 3 || restores != 3)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_BorrowRangeUsesOriginalInstructionPositions)
{
    const CallConv& conv = CallConv::get(CallConvKind::WindowsX64);
    constexpr auto  base = MicroReg::intReg(12);
    constexpr auto  reg  = MicroReg::intReg(8);
    MicroBuilder    builder(ctx);
    const auto      between = builder.createLabel();
    for (uint32_t index = 0; index < 2; ++index)
    {
        if (index)
            builder.placeLabel(between);
        const MicroReg value = MicroReg::virtualIntReg(index + 1);
        for (const MicroReg physical : conv.intRegs)
        {
            if (physical != reg)
                builder.addVirtualRegForbiddenPhysReg(value, physical);
        }
        builder.emitLoadRegMem(value, base, index * 8, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 32 + index * 8, value, MicroOpBits::B64);
    }
    builder.emitRet();

    // The first borrow inserts its save and restore before the label. The
    // second lifetime starts after that label in the original instruction
    // order, even though its old numeric positions now land before the label.
    MicroPassContext passCtx;
    passCtx.taskContext            = &ctx;
    passCtx.builder                = &builder;
    passCtx.instructions           = &builder.instructions();
    passCtx.operands               = &builder.operands();
    passCtx.callConvKind           = CallConvKind::WindowsX64;
    passCtx.globalReservedRegs     = conv.intRegs;
    passCtx.isFirstAllocationSweep = false;
    MicroRegisterAllocationPass pass;
    SWC_RESULT(pass.run(passCtx));
    SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));

    uint32_t saves    = 0;
    uint32_t restores = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadMemReg && ops[0].reg == conv.stackPointer && ops[1].reg == reg)
            ++saves;
        if (inst.op == MicroInstrOpcode::LoadRegMem && ops[0].reg == reg && ops[1].reg == conv.stackPointer)
            ++restores;
    }
    return saves == 2 && restores == 2 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_ReusedPassRebuildsConcreteClaimsForChangedLiveRanges)
{
    const CallConv&             conv = CallConv::get(CallConvKind::WindowsX64);
    constexpr MicroReg          r8   = MicroReg::intReg(8);
    constexpr MicroReg          r9   = MicroReg::intReg(9);
    constexpr MicroReg          temp = MicroReg::virtualIntReg(1);
    MicroRegisterAllocationPass pass;
    for (const MicroReg liveReg : {r8, r9, r8})
    {
        const MicroReg freeReg = liveReg == r8 ? r9 : r8;
        MicroBuilder   builder(ctx);
        builder.setBackendBuildCfg({.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2});
        for (const MicroReg reg : conv.intRegs)
        {
            if (reg != r8 && reg != r9)
                builder.addVirtualRegForbiddenPhysReg(temp, reg);
        }

        // Keep dense register numbering and instruction counts fixed while
        // exchanging which concrete value lives across the virtual interval.
        builder.emitLoadRegImm(r8, ApInt(8, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(r9, ApInt(9, 64), MicroOpBits::B64);
        builder.emitLoadMemReg(conv.stackPointer, 32, freeReg, MicroOpBits::B64);
        builder.emitLoadRegMem(temp, conv.stackPointer, 40, MicroOpBits::B64);
        builder.emitLoadMemReg(conv.stackPointer, 48, temp, MicroOpBits::B64);
        const auto tempUse = builder.instructions().lastInstructionRef();
        builder.emitLoadMemReg(conv.stackPointer, 56, liveReg, MicroOpBits::B64);
        builder.emitRet();

        MicroPassContext passCtx;
        passCtx.taskContext  = &ctx;
        passCtx.builder      = &builder;
        passCtx.instructions = &builder.instructions();
        passCtx.operands     = &builder.operands();
        passCtx.callConvKind = CallConvKind::WindowsX64;
        SWC_RESULT(pass.run(passCtx));
        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
        const MicroInstr* use = builder.instructions().ptr(tempUse);
        if (!passCtx.intervalAllocated || builder.instructions().count() != 7 ||
            !use || use->op != MicroInstrOpcode::LoadMemReg || use->ops(builder.operands())[1].reg != freeReg)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_ReusedPassBorrowsCurrentCfgAcrossDifferentControlFlow)
{
    const CallConv&    conv    = CallConv::get(CallConvKind::WindowsX64);
    constexpr MicroReg value   = MicroReg::virtualIntReg(1);
    constexpr MicroReg counter = MicroReg::virtualIntReg(2);
    using OptimLevel           = Runtime::BuildCfgBackendOptimLevel;
    // O0 keeps the first-sweep loop-region path in the fallback allocator.
    const std::array modes = {std::pair{false, OptimLevel::O2}, std::pair{true, OptimLevel::O2}, std::pair{true, OptimLevel::O0}};
    for (const auto& [firstSweep, optimLevel] : modes)
    {
        MicroRegisterAllocationPass reusedPass;
        // Every run destroys its builder afterwards. Reuse must replace the
        // borrowed CFG rows and liveness, including when both row count and
        // register word count shrink or grow across cyclic and acyclic listings.
        const std::array cases = {std::pair{0u, 129u}, std::pair{2u, 1u}, std::pair{2u, 70u}, std::pair{3u, 70u}, std::pair{1u, 65u}, std::pair{0u, 2u}};
        for (const auto& [shape, liveCount] : cases)
        {
            std::array<Utf8, 2> listings;
            std::array<bool, 2> intervalAllocated{};
            for (uint32_t run = 0; run < listings.size(); ++run)
            {
                MicroBuilder builder(ctx);
                builder.setBackendBuildCfg({.optimLevel = optimLevel});
                const auto header    = builder.createLabel();
                const auto alternate = builder.createLabel();
                const auto join      = builder.createLabel();
                builder.emitLoadRegImm(value, ApInt(17, 64), MicroOpBits::B64);
                builder.emitLoadRegImm(counter, ApInt(3, 64), MicroOpBits::B64);
                for (uint32_t index = 0; index < liveCount; ++index)
                    builder.emitLoadRegMem(MicroReg::virtualIntReg(10 + index), conv.stackPointer, 64 + index * 8, MicroOpBits::B64);
                if (shape == 1 || shape == 2)
                    builder.placeLabel(header);
                if (shape == 2 || shape == 3)
                {
                    builder.emitCmpRegImm(counter, ApInt(2, 64), MicroOpBits::B64);
                    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, alternate);
                    builder.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
                    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
                    builder.placeLabel(alternate);
                    builder.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
                    builder.placeLabel(join);
                }
                builder.emitOpBinaryRegReg(value, counter, MicroOp::Add, MicroOpBits::B64);
                builder.emitLoadMemReg(conv.stackPointer, 32, value, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
                if (shape == 1 || shape == 2)
                {
                    builder.emitCmpRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
                    builder.emitJumpToLabel(MicroCond::Greater, MicroOpBits::B32, header);
                }
                builder.emitCallReg(MicroReg::intReg(0), CallConvKind::WindowsX64);
                for (uint32_t index = 0; index < liveCount; ++index)
                    builder.emitLoadMemReg(conv.stackPointer, 64 + index * 8, MicroReg::virtualIntReg(10 + index), MicroOpBits::B64);
                builder.emitLoadRegReg(conv.intReturn, value, MicroOpBits::B64);
                builder.emitRet();

                MicroRegisterAllocationPass freshPass;
                MicroPassContext            passContext;
                passContext.taskContext            = &ctx;
                passContext.builder                = &builder;
                passContext.instructions           = &builder.instructions();
                passContext.operands               = &builder.operands();
                passContext.callConvKind           = CallConvKind::WindowsX64;
                passContext.isFirstAllocationSweep = firstSweep;
                SWC_RESULT((run ? freshPass : reusedPass).run(passContext));
                SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
                listings[run]          = MicroPrinter::format(ctx, builder.instructions(), builder.operands());
                intervalAllocated[run] = passContext.intervalAllocated;
            }
            if (listings[0] != listings[1] || intervalAllocated[0] != intervalAllocated[1])
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_CompactLivenessAcrossBranchesAndPassReuse)
{
    const CallConv& conv = CallConv::get(CallConvKind::C);
    for (const auto level : {Runtime::BuildCfgBackendOptimLevel::O0, Runtime::BuildCfgBackendOptimLevel::O2})
    {
        MicroRegisterAllocationPass allocation;
        // The large acyclic listings exceed the compact-storage threshold; the
        // small loop in between overwrites the same backing through dense rows.
        for (const uint32_t count : {1024u, 3u, 1024u})
        {
            const bool   loop = count == 3;
            MicroBuilder builder(ctx);
            builder.setBackendBuildCfg({.optimLevel = level});
            const auto pointer = conv.intArgRegs[0];
            const auto counter = MicroReg::virtualIntReg(2000);
            const auto header  = builder.createLabel();
            if (loop)
            {
                builder.emitLoadRegImm(counter, ApInt(2, 64), MicroOpBits::B64);
                builder.placeLabel(header);
            }
            for (uint32_t index = 0; index < count; ++index)
            {
                const auto value = MicroReg::virtualIntReg(index);
                const auto small = builder.createLabel();
                const auto join  = builder.createLabel();
                builder.emitLoadRegMem(value, pointer, index * sizeof(uint64_t), MicroOpBits::B64);
                builder.emitCmpRegImm(value, ApInt(8, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, small);
                builder.emitOpBinaryRegImm(value, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, join);
                builder.placeLabel(small);
                builder.emitOpBinaryRegImm(value, ApInt(5, 64), MicroOp::Subtract, MicroOpBits::B64);
                builder.placeLabel(join);
                builder.emitLoadMemReg(pointer, index * sizeof(uint64_t), value, MicroOpBits::B64);
            }
            if (loop)
            {
                builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
                builder.emitCmpRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, header);
            }
            builder.emitRet();

            MicroPrologEpilogPass prolog;
            MicroPassManager      passes;
            passes.addStartPass(allocation);
            passes.addStartPass(prolog);
            MicroPassContext passContext;
            passContext.callConvKind           = CallConvKind::C;
            passContext.preservePersistentRegs = true;
            SWC_RESULT(builder.runPasses(passes, nullptr, passContext));
            SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
            if (passContext.intervalAllocated != (level == Runtime::BuildCfgBackendOptimLevel::O2))
                return Result::Error;

            std::vector<uint64_t> values(count);
            for (uint32_t index = 0; index < count; ++index)
                values[index] = index % 17;
            SWC_RESULT(Backend::Unittest::executeMicroCase(ctx, builder, values.data()));
            for (uint32_t index = 0; index < count; ++index)
            {
                uint64_t expected = index % 17;
                for (uint32_t iteration = 0; iteration < (loop ? 2u : 1u); ++iteration)
                    expected = expected < 8 ? expected - 5 : expected + 3;
                if (values[index] != expected)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_Spill_IntPressureAcrossCall)
{
    for (const auto callConvKind : testedCallConvs())
    {
        MicroBuilder builder(ctx);
        buildIntSpillPressureAcrossCall(builder, callConvKind);

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);

        MicroPassContext passCtx;
        passCtx.callConvKind = callConvKind;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));

        // Either spilling kicked in, or every value was rematerialized at its use
        // site (24 fresh loads). Anything below 24 would mean some use lost its value.
        if (!hasSpillFrameOps(builder, CallConv::get(callConvKind)) &&
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegImm) < 24)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_Spill_FloatAcrossCall_NoPersistent)
{
    for (const auto callConvKind : testedCallConvs())
    {
        MicroBuilder builder(ctx);
        buildFloatSpillAcrossCallNoPersistentRegs(builder, callConvKind);

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);

        MicroPassContext passCtx;
        passCtx.callConvKind = callConvKind;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));

        // Every value here is live across the call with nowhere persistent to
        // sit, so each has to be either spilled or remade after it. A float
        // zero is remade by clearing again rather than by loading an immediate
        // - no instruction moves a constant straight into an xmm register - and
        // the remade definition replaces the original one, so what identifies
        // it is its position past the call rather than a count that grew.
        if (!hasSpillFrameOps(builder, CallConv::get(callConvKind)) &&
            countOpcodeAfterLastCall(builder, MicroInstrOpcode::LoadRegImm) == 0 &&
            countOpcodeAfterLastCall(builder, MicroInstrOpcode::ClearReg) == 0)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_VirtualRegForbiddenPhysRegs)
{
    for (const auto callConvKind : testedCallConvs())
    {
        MicroBuilder builder(ctx);
        buildForbiddenIntArgRegs(builder, callConvKind);

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);

        MicroPassContext passCtx;
        passCtx.callConvKind = callConvKind;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
        if (containsIntArgRegs(builder, CallConv::get(callConvKind)))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_Spill_BalancedControlFlow)
{
    for (const auto callConvKind : testedCallConvs())
    {
        MicroBuilder builder(ctx);
        buildSpillAcrossBalancedControlFlow(builder, callConvKind);

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);

        MicroPassContext passCtx;
        passCtx.callConvKind = callConvKind;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));

        if (!hasSpillFrameOps(builder, CallConv::get(callConvKind)))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_KnownComputedJumpKeepsIntervalAllocation)
{
    SWC_RESULT(runCase(ctx, buildKnownComputedJump));
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_DenseSwitchKeepsConflictingValuesInTheirHomes)
{
    constexpr auto systemV = CallConvKind::SystemVAMD64;
    SWC_RESULT(verifyDenseSwitchAllocation(ctx, systemV, 10, 46, true));
    SWC_RESULT(verifyDenseSwitchAllocation(ctx, systemV, 11, 46, false));
    SWC_RESULT(verifyDenseSwitchAllocation(ctx, systemV, 12, 46, true));
    SWC_RESULT(verifyDenseSwitchAllocation(ctx, systemV, 13, 46, false));
    SWC_RESULT(verifyDenseSwitchAllocation(ctx, systemV, 11, 31, false));
    SWC_RESULT(verifyDenseSwitchAllocation(ctx, CallConvKind::WindowsX64, 12, 46, false));
}
SWC_TEST_END()

// An arm that returns releases the frame in the middle of the code. The arms listed after it
// are reached only through the jump table, so the stack depth they run at comes from the paths
// that lead to them, not from the instruction before them. The allocator read it from the
// listing, took the frame for released, and placed their spill accesses at the bottom of the
// frame, over the function's own locals.
SWC_TEST_BEGIN(RegAlloc_DenseSwitchArmAfterReturnSpillsAboveTheFrame)
{
    constexpr auto systemV = CallConvKind::SystemVAMD64;
    SWC_RESULT(verifyDenseSwitchAllocation(ctx, systemV, 10, 46, true, 0x100));
    SWC_RESULT(verifyDenseSwitchAllocation(ctx, systemV, 11, 46, false, 0x100));
    SWC_RESULT(verifyDenseSwitchAllocation(ctx, systemV, 13, 46, false, 0x100));
    SWC_RESULT(verifyDenseSwitchAllocation(ctx, CallConvKind::WindowsX64, 12, 46, false, 0x100));
}
SWC_TEST_END()

// A computed jump whose target dies at the jump must read the register the
// target was computed in. The boundary flush used to drop that register (the
// value is not live out of the jump, so no store was owed) and the jump then
// reloaded a home slot that was never written. Naming every register keeps
// the target out of the whole-range reservation, and the addition keeps it
// from being rematerialized from its label.
SWC_TEST_BEGIN(RegAlloc_ComputedJumpReadsItsTargetRegister)
{
    for (const auto level : {Runtime::BuildCfgBackendOptimLevel::O0, Runtime::BuildCfgBackendOptimLevel::O2})
    {
        for (const auto callConvKind : testedCallConvs())
        {
            MicroBuilder builder(ctx);
            builder.setBackendBuildCfg({.optimLevel = level});

            const CallConv&     conv        = CallConv::get(callConvKind);
            constexpr MicroReg  targetReg   = MicroReg::virtualIntReg(7300);
            const MicroLabelRef firstLabel  = builder.createLabel();
            const MicroLabelRef secondLabel = builder.createLabel();
            const std::array    targets     = {firstLabel, secondLabel};

            for (const MicroReg reg : conv.intRegs)
            {
                if (reg != conv.stackPointer && reg != conv.framePointer)
                    builder.emitLoadRegImm(reg, ApInt(0, 64), MicroOpBits::B64);
            }

            builder.emitLoadLabelAddress(targetReg, secondLabel);
            builder.emitOpBinaryRegImm(targetReg, ApInt(0, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitJumpReg(targetReg, targets);

            builder.placeLabel(firstLabel);
            builder.emitLoadRegImm(conv.intReturn, ApInt(1, 64), MicroOpBits::B64);
            builder.emitRet();
            builder.placeLabel(secondLabel);
            builder.emitLoadRegImm(conv.intReturn, ApInt(2, 64), MicroOpBits::B64);
            builder.emitRet();

            MicroRegisterAllocationPass regAllocPass;
            MicroPassManager            passes;
            passes.addStartPass(regAllocPass);

            MicroPassContext passCtx;
            passCtx.callConvKind = callConvKind;
            SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
            SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));

            // Nothing may reload the jump's register between the addition and the jump.
            auto&    storeOps = builder.operands();
            MicroReg computed = MicroReg::invalid();
            bool     sawJump  = false;
            for (const auto& inst : builder.instructions().view())
            {
                const MicroInstrOperand* ops = inst.ops(storeOps);
                if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[0].reg != conv.stackPointer)
                    computed = ops[0].reg;
                else if (inst.op == MicroInstrOpcode::LoadRegMem && ops[0].reg == computed)
                    computed = MicroReg::invalid();
                else if (inst.op == MicroInstrOpcode::JumpReg)
                {
                    if (!computed.isValid() || ops[0].reg != computed)
                        return Result::Error;
                    sawJump = true;
                }
            }

            if (!sawJump)
                return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_LoadBaseAddressAcrossCall)
{
    for (const auto callConvKind : testedCallConvs())
    {
        MicroBuilder builder(ctx);
        buildLoadBaseAddressAcrossCall(builder, callConvKind);

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);

        MicroPassContext passCtx;
        passCtx.callConvKind = callConvKind;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));

        if (hasAliasingLoadBase(builder))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_ConcreteLoadDestAcrossCall)
{
    for (const auto callConvKind : testedCallConvs())
    {
        MicroBuilder builder(ctx);
        buildConcreteLoadDestAcrossCall(builder, callConvKind);

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);

        MicroPassContext passCtx;
        passCtx.callConvKind = callConvKind;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));

        if (hasAliasingLoadBase(builder))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_VirtualDefAvoidsLiveConcreteReg)
{
    for (const auto callConvKind : testedCallConvs())
    {
        MicroBuilder builder(ctx);
        buildVirtualDefAvoidsLiveConcreteReg(builder, callConvKind);

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);

        MicroPassContext passCtx;
        passCtx.callConvKind = callConvKind;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));

        if (returnUsesReg(builder, CallConv::get(callConvKind).intReturn, MicroReg::intReg(11)))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_UsesPersistentFallbackWhenTransientPoolExhausted)
{
    for (const auto callConvKind : testedCallConvs())
    {
        const CallConv& conv = CallConv::get(callConvKind);
        if (conv.intPersistentRegs.empty())
            continue;

        MicroBuilder builder(ctx);
        buildConcreteCopyUsesPersistentFallback(builder, callConvKind);

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);

        MicroPassContext passCtx;
        passCtx.callConvKind = callConvKind;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));

        if (!returnUsesPersistentReg(builder, conv.intReturn, conv))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_CoalescesLinearVirtualCopies)
{
    for (const auto callConvKind : testedCallConvs())
    {
        MicroBuilder builder(ctx);
        buildVirtualCopyCoalescing(builder, callConvKind);

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);

        MicroPassContext passCtx;
        passCtx.callConvKind = callConvKind;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
        SWC_RESULT(verifyCallConvConformity(builder, CallConv::get(callConvKind)));

        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 1)
            return Result::Error;
    }
}
SWC_TEST_END()

namespace
{
    // `copy = source` with the source still read after a branch, so the two
    // values overlap and the local coalescing, which stops at the branch, keeps
    // the copy. With `redefineSource`, the source changes on one path while the
    // copy is still live: the two hold different contents there.
    struct SameValueCopyCase
    {
        MicroInstrRef sourceStore = MicroInstrRef::invalid();
        MicroInstrRef copyStore   = MicroInstrRef::invalid();
    };

    SameValueCopyCase buildSameValueCopy(MicroBuilder& b, const CallConvKind callConvKind, const bool redefineSource)
    {
        const CallConv&     conv      = CallConv::get(callConvKind);
        constexpr MicroReg  source    = MicroReg::virtualIntReg(9100);
        constexpr MicroReg  copy      = MicroReg::virtualIntReg(9101);
        const MicroLabelRef skipLabel = b.createLabel();

        b.setBackendBuildCfg({.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2});
        b.emitLoadRegMem(source, conv.stackPointer, 8, MicroOpBits::B64);
        b.emitLoadRegReg(copy, source, MicroOpBits::B64);
        b.emitCmpRegImm(source, ApInt(3, 64), MicroOpBits::B64);
        b.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, skipLabel);
        if (redefineSource)
            b.emitOpBinaryRegImm(source, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        else
            b.emitLoadMemReg(conv.stackPointer, 16, copy, MicroOpBits::B64);
        b.placeLabel(skipLabel);

        SameValueCopyCase result;
        b.emitLoadMemReg(conv.stackPointer, 24, source, MicroOpBits::B64);
        result.sourceStore = b.instructions().lastInstructionRef();
        b.emitLoadMemReg(conv.stackPointer, 32, copy, MicroOpBits::B64);
        result.copyStore = b.instructions().lastInstructionRef();
        b.emitRet();
        return result;
    }

    Result runSameValueCopy(TaskContext& ctx, const bool redefineSource)
    {
        for (const auto callConvKind : testedCallConvs())
        {
            MicroBuilder            builder(ctx);
            const SameValueCopyCase built = buildSameValueCopy(builder, callConvKind, redefineSource);

            MicroRegisterAllocationPass regAllocPass;
            MicroPassManager            passes;
            passes.addStartPass(regAllocPass);
            MicroPassContext passCtx;
            passCtx.callConvKind = callConvKind;
            SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
            SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
            SWC_RESULT(verifyCallConvConformity(builder, CallConv::get(callConvKind)));
            if (!passCtx.intervalAllocated)
                return Result::Error;

            const MicroInstr* sourceStore = builder.instructions().ptr(built.sourceStore);
            const MicroInstr* copyStore   = builder.instructions().ptr(built.copyStore);
            if (!sourceStore || !copyStore)
                return Result::Error;
            const MicroReg sourceReg = sourceStore->ops(builder.operands())[1].reg;
            const MicroReg copyReg   = copyStore->ops(builder.operands())[1].reg;

            // Joined, both stores read one register and no move is left; kept
            // apart, the two stores must read two different registers.
            const uint32_t moves = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg);
            if (redefineSource ? sourceReg == copyReg : sourceReg != copyReg || moves != 0)
                return Result::Error;
        }

        return Result::Continue;
    }

    Result runManySameValueCopies(TaskContext& ctx)
    {
        constexpr uint32_t candidateCount = 17;
        for (const auto callConvKind : testedCallConvs())
        {
            const CallConv& conv = CallConv::get(callConvKind);
            MicroBuilder    builder(ctx);
            builder.setBackendBuildCfg({.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2});

            for (uint32_t index = 0; index < candidateCount; ++index)
            {
                const MicroReg      source     = MicroReg::virtualIntReg(9300 + index * 2);
                const MicroReg      copy       = MicroReg::virtualIntReg(9301 + index * 2);
                const MicroLabelRef skipLabel  = builder.createLabel();
                const int64_t       baseOffset = 8 + static_cast<int64_t>(index) * 32;

                builder.emitLoadRegMem(source, conv.stackPointer, baseOffset, MicroOpBits::B64);
                builder.emitLoadRegReg(copy, source, MicroOpBits::B64);
                if (index + 1 == candidateCount)
                {
                    // The seventeenth pair repeats a copy to exercise a table hit.
                    builder.emitLoadRegReg(copy, source, MicroOpBits::B64);
                }
                builder.emitCmpRegImm(source, ApInt(index + 1, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, skipLabel);
                builder.emitLoadMemReg(conv.stackPointer, baseOffset + 8, copy, MicroOpBits::B64);
                builder.placeLabel(skipLabel);
                builder.emitLoadMemReg(conv.stackPointer, baseOffset + 16, source, MicroOpBits::B64);
                builder.emitLoadMemReg(conv.stackPointer, baseOffset + 16, copy, MicroOpBits::B64);
            }
            builder.emitRet();

            MicroRegisterAllocationPass regAllocPass;
            MicroPassManager            passes;
            passes.addStartPass(regAllocPass);
            MicroPassContext passCtx;
            passCtx.callConvKind = callConvKind;
            SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
            SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
            SWC_RESULT(verifyCallConvConformity(builder, conv));
            if (!passCtx.intervalAllocated || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg))
                return Result::Error;
        }

        return Result::Continue;
    }
}

SWC_TEST_BEGIN(RegAlloc_JoinsCopyHoldingTheSourceValue)
{
    SWC_RESULT(runSameValueCopy(ctx, false));
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_KeepsCopyApartFromRedefinedSource)
{
    SWC_RESULT(runSameValueCopy(ctx, true));
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_IndexesManySameValueCopyPairs)
{
    SWC_RESULT(runManySameValueCopies(ctx));
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_JoinsCarriedVectorWithItsLoopExitValue)
{
    constexpr MicroReg carried = MicroReg::virtualFloatReg(9200);
    constexpr MicroReg other   = MicroReg::virtualFloatReg(9201);
    constexpr MicroReg next    = MicroReg::virtualFloatReg(9202);
    constexpr MicroReg count   = MicroReg::virtualIntReg(9200);
    for (const auto callConvKind : testedCallConvs())
    {
        const auto& conv = CallConv::get(callConvKind);
        for (const bool keepOldValue : {false, true})
        {
            MicroBuilder builder(ctx);
            builder.setBackendBuildCfg({.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2});
            builder.emitClearReg(carried, MicroOpBits::B128);
            builder.emitClearReg(other, MicroOpBits::B128);
            builder.emitLoadRegImm(count, ApInt(10, 64), MicroOpBits::B64);
            const MicroLabelRef header = builder.createLabel();
            builder.placeLabel(header);
            builder.emitOpBinaryRegRegReg(next, carried, other, MicroOp::VecAdd32, MicroOpBits::B128);
            const MicroInstrRef producer = builder.instructions().lastInstructionRef();
            if (keepOldValue)
                builder.emitLoadMemReg(conv.stackPointer, 16, carried, MicroOpBits::B128);
            builder.emitLoadRegReg(carried, next, MicroOpBits::B128);
            builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B64, header);
            builder.emitLoadMemReg(conv.stackPointer, 32, next, MicroOpBits::B128);
            builder.emitRet();

            MicroRegisterAllocationPass regAllocPass;
            MicroPassManager            passes;
            passes.addStartPass(regAllocPass);
            MicroPassContext passCtx;
            passCtx.callConvKind = callConvKind;
            SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
            SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
            SWC_RESULT(verifyCallConvConformity(builder, conv));
            if (!passCtx.intervalAllocated)
                return Result::Error;
            const auto* produced = builder.instructions().ptr(producer)->ops(builder.operands());
            if ((produced[0].reg == produced[1].reg) == keepOldValue)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_JoinsCarriedIntegerWithSoleLatchExitValue)
{
    constexpr MicroReg carried = MicroReg::virtualIntReg(9200);
    constexpr MicroReg step    = MicroReg::virtualIntReg(9201);
    constexpr MicroReg next    = MicroReg::virtualIntReg(9202);
    constexpr MicroReg count   = MicroReg::virtualIntReg(9203);
    enum class Scenario
    {
        SingleExit,
        OldValue,
        Call,
        OtherExit,
    };
    for (const CallConvKind kind : testedCallConvs())
    {
        const CallConv& conv = CallConv::get(kind);
        for (const Scenario scenario : {Scenario::SingleExit, Scenario::OldValue, Scenario::Call, Scenario::OtherExit})
        {
            SymbolFunction callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
            MicroBuilder   builder(ctx);
            builder.setBackendBuildCfg({.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2});
            builder.emitLoadRegMem(carried, conv.stackPointer, 8, MicroOpBits::B64);
            builder.emitLoadRegMem(step, conv.stackPointer, 16, MicroOpBits::B64);
            builder.emitLoadRegImm(count, ApInt(10, 64), MicroOpBits::B64);
            const MicroLabelRef header    = builder.createLabel();
            const MicroLabelRef earlyExit = builder.createLabel();
            builder.placeLabel(header);
            builder.emitLoadAddressAmcRegMem(next, MicroOpBits::B64, carried, step, 1, 0, MicroOpBits::B64);
            if (scenario == Scenario::OldValue)
                builder.emitLoadMemReg(conv.stackPointer, 24, carried, MicroOpBits::B64);
            if (scenario == Scenario::Call)
                builder.emitCallLocal(&callee, kind);
            if (scenario == Scenario::OtherExit)
            {
                builder.emitCmpRegImm(count, ApInt(5, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B64, earlyExit);
            }
            builder.emitLoadRegReg(carried, next, MicroOpBits::B64);
            const MicroInstrRef latchCopy = builder.instructions().lastInstructionRef();
            builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitCmpRegImm(count, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B64, header);
            builder.emitLoadMemReg(conv.stackPointer, 32, next, MicroOpBits::B64);
            builder.emitRet();
            if (scenario == Scenario::OtherExit)
            {
                builder.placeLabel(earlyExit);
                builder.emitLoadMemReg(conv.stackPointer, 40, next, MicroOpBits::B64);
                builder.emitRet();
            }

            MicroRegisterAllocationPass regAllocPass;
            MicroPassManager            passes;
            passes.addStartPass(regAllocPass);
            MicroPassContext passCtx;
            passCtx.callConvKind = kind;
            SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
            SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
            SWC_RESULT(verifyCallConvConformity(builder, conv));
            const bool joined = !builder.instructions().ptr(latchCopy);
            if (!passCtx.intervalAllocated || joined != (scenario == Scenario::SingleExit))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_TransfersDeadCopySourcesAcrossBarriers)
{
    for (const auto callConvKind : testedCallConvs())
    {
        MicroBuilder builder(ctx);
        buildBarrieredVirtualCopyTransfer(builder, callConvKind);

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);

        MicroPassContext passCtx;
        passCtx.callConvKind = callConvKind;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
        SWC_RESULT(verifyCallConvConformity(builder, CallConv::get(callConvKind)));

        // The copy across the barrier is transferred, never re-made: one
        // register move at most survives (the return marshalling), and none
        // when the allocator lands the value in the return register itself.
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) > 1)
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_RematerializesImmediateReloads)
{
    for (const auto callConvKind : testedCallConvs())
    {
        MicroBuilder builder(ctx);
        buildImmediateRematerialization(builder, callConvKind);

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);

        MicroPassContext passCtx;
        passCtx.callConvKind = callConvKind;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));

        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
        SWC_RESULT(verifyCallConvConformity(builder, CallConv::get(callConvKind)));

        // The original LoadRegImm is overwritten before its only use, so RA prunes
        // it after rematerializing the constant at the use site. One load remains.
        if (countLoadRegImmValue(builder, 0x12345678) != 1)
            return Result::Error;
        if (hasSpillFrameOps(builder, CallConv::get(callConvKind)))
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroInstr_FloatToIntReplacesItsDestination)
{
    for (const bool physical : {false, true})
    {
        for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
        {
            for (const MicroOp op : {MicroOp::ConvertFloatToInt, MicroOp::ConvertIntToFloat, MicroOp::ConvertFloatToFloat})
            {
                const MicroReg intReg     = physical ? MicroReg::intReg(1) : MicroReg::virtualIntReg(1);
                const MicroReg floatReg   = physical ? MicroReg::floatReg(1) : MicroReg::virtualFloatReg(1);
                const MicroReg otherFloat = physical ? MicroReg::floatReg(2) : MicroReg::virtualFloatReg(2);
                const bool     replaces   = op == MicroOp::ConvertFloatToInt;
                const MicroReg dst        = replaces ? intReg : floatReg;
                const MicroReg src        = op == MicroOp::ConvertIntToFloat ? intReg : otherFloat;
                MicroBuilder   builder(ctx);
                builder.emitOpBinaryRegReg(dst, src, op, bits);
                const MicroInstr&      inst   = *builder.instructions().view().begin();
                const MicroInstrUseDef useDef = inst.collectUseDef(builder.operands(), nullptr);
                if (useDef.defs.size() != 1 || useDef.defs[0] != dst || useDef.uses.size() != (replaces ? 1 : 2))
                    return Result::Error;
                if (std::ranges::find(useDef.uses, src) == useDef.uses.end())
                    return Result::Error;
                if ((std::ranges::find(useDef.uses, dst) != useDef.uses.end()) == replaces)
                    return Result::Error;
                MicroInstrRegOperandRefs refs;
                inst.collectRegOperands(builder.operands(), refs, nullptr);
                if (refs.size() != 2 || *refs[0].reg != dst || !refs[0].def || refs[0].use == replaces ||
                    *refs[1].reg != src || !refs[1].use || refs[1].def)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroInstr_SqrtReplacesItsDestination)
{
    for (const bool physical : {false, true})
    {
        for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
        {
            for (const bool memory : {false, true})
            {
                const MicroReg dst  = physical ? MicroReg::floatReg(1) : MicroReg::virtualFloatReg(1);
                const MicroReg reg  = physical ? MicroReg::floatReg(2) : MicroReg::virtualFloatReg(2);
                const MicroReg base = physical ? MicroReg::intReg(2) : MicroReg::virtualIntReg(2);
                const MicroReg src  = memory ? base : reg;
                MicroBuilder   builder(ctx);
                if (memory)
                    builder.emitOpBinaryRegMem(dst, src, 8, MicroOp::FloatSqrt, bits);
                else
                    builder.emitOpBinaryRegReg(dst, src, MicroOp::FloatSqrt, bits);
                const MicroInstr&      inst   = *builder.instructions().view().begin();
                const MicroInstrUseDef useDef = inst.collectUseDef(builder.operands(), nullptr);
                if (useDef.defs.size() != 1 || useDef.defs[0] != dst || useDef.uses.size() != 1 || useDef.uses[0] != src)
                    return Result::Error;

                MicroInstrRegOperandRefs refs;
                inst.collectRegOperands(builder.operands(), refs, nullptr);
                if (refs.size() != 2 || *refs[0].reg != dst || refs[0].use || !refs[0].def ||
                    *refs[1].reg != src || !refs[1].use || refs[1].def)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroInstr_SqrtDropsOnlyOverwrittenInitialization)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool sameSource : {false, true})
        {
            constexpr MicroReg dst = MicroReg::virtualFloatReg(1);
            const MicroReg     src = sameSource ? dst : MicroReg::floatReg(0);
            MicroBuilder       builder(ctx);
            builder.emitLoadRegReg(dst, MicroReg::floatReg(1), bits);
            builder.emitOpBinaryRegReg(dst, src, MicroOp::FloatSqrt, bits);
            builder.emitLoadMemReg(MicroReg::intReg(2), 0, dst, bits);
            builder.emitRet();

            MicroDeadCodeEliminationPass pass;
            MicroPassManager             passes;
            passes.addStartPass(pass);
            MicroPassContext passContext;
            passContext.callConvKind = CallConvKind::Swag;
            SWC_RESULT(builder.runPasses(passes, nullptr, passContext));
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != (sameSource ? 1 : 0))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroInstr_FloatToIntKeepsOnlyLiveFlagInitialization)
{
    for (const bool liveFlags : {false, true})
    {
        constexpr MicroReg dst  = MicroReg::virtualIntReg(1);
        constexpr MicroReg flag = MicroReg::virtualIntReg(2);
        MicroBuilder       builder(ctx);
        builder.emitClearReg(dst, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(dst, MicroReg::floatReg(0), MicroOp::ConvertFloatToInt, MicroOpBits::B64);
        if (liveFlags)
        {
            builder.emitSetCondReg(flag, MicroCond::Zero);
            builder.emitLoadMemReg(MicroReg::intReg(2), 8, flag, MicroOpBits::B8);
        }
        else
            builder.emitCmpRegImm(dst, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadMemReg(MicroReg::intReg(2), 0, dst, MicroOpBits::B64);
        builder.emitRet();
        MicroDeadCodeEliminationPass pass;
        MicroPassManager             passes;
        passes.addStartPass(pass);
        MicroPassContext passContext;
        passContext.callConvKind = CallConvKind::Swag;
        SWC_RESULT(builder.runPasses(passes, nullptr, passContext));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) != (liveFlags ? 1 : 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_LiveIntervalAccessSearchBoundaries)
{
    constexpr uint32_t                        invalid = std::numeric_limits<uint32_t>::max();
    MicroRegisterAllocationPass::LiveInterval interval;
    interval.usePositions = {2, 8, 32, 48, 64, 96, 128, 256, 512};
    interval.defPositions = {1, 9, 17, 49, 99};
    struct Query
    {
        uint32_t position;
        uint32_t next;
        uint32_t previous;
    };
    const Query queries[] = {
        {0, 1, invalid},
        {1, 1, invalid},
        {2, 2, 1},
        {3, 8, 2},
        {8, 8, 2},
        {9, 9, 8},
        {10, 17, 9},
        {17, 17, 9},
        {18, 32, 17},
        {48, 48, 32},
        {49, 49, 48},
        {50, 64, 49},
        {98, 99, 96},
        {99, 99, 96},
        {100, 128, 99},
        {256, 256, 128},
        {257, 512, 256},
        {512, 512, 256},
        {513, invalid, 512},
        {invalid, invalid, 512},
    };
    for (const Query& query : queries)
    {
        if (interval.firstUseAfter(query.position) != query.next || interval.lastAccessBefore(query.position) != query.previous)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_LiveIntervalEmptyAndSingleAccess)
{
    constexpr uint32_t                        invalid = std::numeric_limits<uint32_t>::max();
    MicroRegisterAllocationPass::LiveInterval interval;
    if (interval.firstUseAfter(0) != invalid || interval.lastAccessBefore(invalid) != invalid || interval.firstRangeStartAfter(0) != invalid)
        return Result::Error;

    interval.usePositions.push_back(0);
    if (interval.firstUseAfter(0) != 0 || interval.firstUseAfter(1) != invalid || interval.lastAccessBefore(0) != invalid || interval.lastAccessBefore(1) != 0)
        return Result::Error;

    interval.usePositions.clear();
    interval.defPositions.push_back(1);
    if (interval.firstUseAfter(0) != 1 || interval.firstUseAfter(1) != 1 || interval.firstUseAfter(2) != invalid || interval.lastAccessBefore(1) != invalid || interval.lastAccessBefore(2) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_LiveIntervalRangeStartSearchBoundaries)
{
    constexpr uint32_t                        invalid = std::numeric_limits<uint32_t>::max();
    MicroRegisterAllocationPass::LiveInterval interval;
    interval.ranges = {{2, 4}, {8, 12}, {20, 21}, {32, 64}, {96, 112}};
    struct Query
    {
        uint32_t position;
        uint32_t next;
    };
    const Query queries[] = {
        {0, 2},
        {2, 2},
        {3, 8},
        {4, 8},
        {8, 8},
        {12, 20},
        {20, 20},
        {21, 32},
        {32, 32},
        {64, 96},
        {96, 96},
        {97, invalid},
        {invalid, invalid},
    };
    for (const Query& query : queries)
    {
        if (interval.firstRangeStartAfter(query.position) != query.next)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_LiveIntervalCoverageBoundaries)
{
    MicroRegisterAllocationPass::LiveInterval interval;
    if (interval.covers(0))
        return Result::Error;

    interval.ranges = {{2, 4}};
    if (!interval.covers(2) || !interval.covers(3) || interval.covers(1) || interval.covers(4))
        return Result::Error;

    interval.ranges = {{2, 4}, {8, 10}};
    if (!interval.covers(2) || !interval.covers(3) || interval.covers(4) || interval.covers(7) || !interval.covers(8) || !interval.covers(9) || interval.covers(10))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_PackedInputsKeepScalarSpillSlots)
{
    struct Case
    {
        MicroInstrOpcode opcode;
        MicroOp          operation;
        uint8_t          shuffle;
        bool             aliasDestination;
        bool             fullWidthReader;
        uint32_t         scalarSpills;
    };
    const Case cases[] = {
        {MicroInstrOpcode::OpBinaryRegRegReg, MicroOp::VecUnpackLo8, 0, false, false, 2},
        {MicroInstrOpcode::OpBinaryRegRegReg, MicroOp::VecUnpackLo16, 0, false, false, 2},
        {MicroInstrOpcode::OpBinaryRegRegReg, MicroOp::VecUnpackLo32, 0, false, false, 2},
        {MicroInstrOpcode::OpBinaryRegRegReg, MicroOp::VecUnpackLo64, 0, false, false, 2},
        {MicroInstrOpcode::OpBinaryRegRegReg, MicroOp::VecUnpackHi64, 0, false, false, 0},
        {MicroInstrOpcode::OpBinaryRegRegReg, MicroOp::VecAdd64, 0, false, false, 0},
        {MicroInstrOpcode::OpBinaryRegRegReg, MicroOp::VecUnpackLo64, 0, true, false, 1},
        {MicroInstrOpcode::OpBinaryRegRegReg, MicroOp::VecUnpackLo64, 0, false, true, 1},
        {MicroInstrOpcode::OpBinaryRegReg, MicroOp::VecUnpackLo64, 0, true, false, 1},
        {MicroInstrOpcode::VecShuffleRegRegImm, MicroOp::Move, 0x44, false, false, 2},
        {MicroInstrOpcode::VecShuffleRegRegImm, MicroOp::Move, 0x55, false, false, 2},
        {MicroInstrOpcode::VecShuffleRegRegImm, MicroOp::Move, 0xEE, false, false, 1},
        {MicroInstrOpcode::VecShuffleRegRegImm, MicroOp::Move, 0xE4, false, false, 1},
        {MicroInstrOpcode::VecShuffleRegRegImm, MicroOp::Move, 0x44, true, false, 1},
    };
    for (const auto level : {Runtime::BuildCfgBackendOptimLevel::O0, Runtime::BuildCfgBackendOptimLevel::O2})
    {
        for (const auto callConvKind : testedCallConvs())
        {
            const auto& conv = CallConv::get(callConvKind);
            for (const auto& testCase : cases)
            {
                MicroBuilder builder(ctx);
                builder.setBackendBuildCfg({.optimLevel = level});
                constexpr MicroReg first  = MicroReg::virtualFloatReg(7000);
                constexpr MicroReg second = MicroReg::virtualFloatReg(7001);
                const MicroReg     result = testCase.aliasDestination ? first : MicroReg::virtualFloatReg(7002);
                builder.addVirtualRegForbiddenPhysRegs(first, conv.floatPersistentRegs.span());
                builder.addVirtualRegForbiddenPhysRegs(second, conv.floatPersistentRegs.span());
                // Loaded inputs cannot be rematerialized, and the call forces both to spill.
                builder.emitLoadRegMem(first, conv.intArgRegs[0], 0, MicroOpBits::B64);
                builder.emitLoadRegMem(second, conv.intArgRegs[0], 8, MicroOpBits::B64);
                builder.emitCallReg(conv.intArgRegs[1], callConvKind, 0, 0);
                if (testCase.opcode == MicroInstrOpcode::VecShuffleRegRegImm)
                    builder.emitVecShuffleRegRegImm(result, first, testCase.shuffle, MicroOpBits::B128);
                else if (testCase.opcode == MicroInstrOpcode::OpBinaryRegReg)
                    builder.emitOpBinaryRegReg(result, second, testCase.operation, MicroOpBits::B128);
                else
                    builder.emitOpBinaryRegRegReg(result, first, second, testCase.operation, MicroOpBits::B128);
                builder.emitLoadMemReg(conv.intArgRegs[0], 0, result, MicroOpBits::B128);
                builder.emitLoadMemReg(conv.intArgRegs[0], 16, second, MicroOpBits::B64);
                if (testCase.fullWidthReader)
                    builder.emitLoadMemReg(conv.intArgRegs[0], 32, first, MicroOpBits::B128);
                builder.emitRet();

                MicroRegisterAllocationPass regAllocPass;
                MicroPassManager            passes;
                passes.addStartPass(regAllocPass);
                MicroPassContext passCtx;
                passCtx.callConvKind = callConvKind;
                SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
                SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
                SWC_RESULT(verifyCallConvConformity(builder, conv));
                if (passCtx.intervalAllocated != (level != Runtime::BuildCfgBackendOptimLevel::O0))
                    return Result::Error;
                uint32_t scalarSpills = 0;
                uint32_t wideSpills   = 0;
                for (const auto& inst : builder.instructions().view())
                {
                    if (MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::IsCallInstruction))
                        break;
                    const auto* ops = inst.ops(builder.operands());
                    if (inst.op != MicroInstrOpcode::LoadMemReg || ops[0].reg != conv.stackPointer || !ops[1].reg.isFloat())
                        continue;
                    scalarSpills += ops[2].opBits == MicroOpBits::B64;
                    wideSpills += ops[2].opBits == MicroOpBits::B128;
                }
                if (scalarSpills != testCase.scalarSpills || wideSpills != 2 - testCase.scalarSpills)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_SixFloatArgsKeepScratchOutsideAbiBank)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);
    if (conv.floatArgRegs.size() != 6 || !conv.floatPersistentRegs.empty())
        return Result::Continue;

    MicroBuilder builder(ctx);
    builder.setBackendBuildCfg({.optimLevel = Runtime::BuildCfgBackendOptimLevel::O0});
    const MicroReg     base      = conv.intPersistentRegs.front();
    constexpr uint32_t liveCount = 12;
    for (uint32_t lane = 0; lane < liveCount; ++lane)
        builder.emitLoadRegMem(MicroReg::virtualFloatReg(lane + 1), base, lane * 8, MicroOpBits::B64);

    // Keep enough values live around the loop and the call to fill the global register pool.
    const auto loop = builder.createLabel();
    builder.placeLabel(loop);
    for (uint32_t lane = 0; lane < liveCount; ++lane)
        builder.emitLoadMemReg(base, 256 + lane * 8, MicroReg::virtualFloatReg(lane + 1), MicroOpBits::B64);
    for (uint32_t lane = 0; lane < conv.floatArgRegs.size(); ++lane)
        builder.emitLoadRegMem(conv.floatArgRegs[lane], base, 128 + lane * 8, MicroOpBits::B64);

    // Stage the third argument while its previous value is live and the other argument lanes are forbidden.
    const MicroReg     thirdArg = conv.floatArgRegs[2];
    constexpr MicroReg scratch  = MicroReg::virtualFloatReg(liveCount + 1);
    for (const MicroReg arg : conv.floatArgRegs)
    {
        if (arg != thirdArg)
            builder.addVirtualRegForbiddenPhysReg(scratch, arg);
    }
    builder.emitLoadRegMem(scratch, base, 200, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 208, thirdArg, MicroOpBits::B64);
    builder.emitLoadRegReg(thirdArg, scratch, MicroOpBits::B64);
    builder.emitCallReg(base, CallConvKind::Swag, 0, 0x3f);

    for (uint32_t lane = 0; lane < liveCount; ++lane)
        builder.emitLoadMemReg(base, 512 + lane * 8, MicroReg::virtualFloatReg(lane + 1), MicroOpBits::B64);
    builder.emitCmpRegImm(base, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, loop);
    builder.emitRet();

    MicroRegisterAllocationPass pass;
    MicroPassManager            passes;
    passes.addStartPass(pass);
    MicroPassContext passCtx;
    passCtx.callConvKind = CallConvKind::Swag;
    SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
    SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
    return verifyCallConvConformity(builder, conv);
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_FreeFallbackKeepsItsCallBoundary)
{
    for (const auto callConvKind : testedCallConvs())
    {
        const auto&  conv = CallConv::get(callConvKind);
        MicroBuilder builder(ctx);
        builder.setBackendBuildCfg({.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2});
        constexpr MicroReg owner   = MicroReg::virtualIntReg(7000);
        constexpr MicroReg current = MicroReg::virtualIntReg(7001);
        // RAX also carries the vector argument count for System V calls. Use a
        // transient carrier that has no implicit input at the call boundary.
        const MicroReg carrier = conv.intTransientRegs.back();
        for (const MicroReg reg : conv.intRegs)
        {
            if (reg != carrier)
            {
                builder.addVirtualRegForbiddenPhysReg(owner, reg);
                builder.addVirtualRegForbiddenPhysReg(current, reg);
            }
        }

        // The owner has a lifetime hole around the call. Its later definition
        // prevents eviction, so current must use the free register only up to
        // the call, then spill until the owner has finished its second range.
        builder.emitLoadRegMem(owner, conv.stackPointer, 0, MicroOpBits::B64);
        builder.emitLoadMemReg(conv.stackPointer, 8, owner, MicroOpBits::B64);
        builder.emitLoadRegMem(current, conv.stackPointer, 16, MicroOpBits::B64);
        builder.emitCallReg(conv.intArgRegs[0], callConvKind, 0, 0);
        builder.emitLoadRegMem(owner, conv.stackPointer, 24, MicroOpBits::B64);
        builder.emitLoadMemReg(conv.stackPointer, 32, owner, MicroOpBits::B64);
        builder.emitLoadMemReg(conv.stackPointer, 40, current, MicroOpBits::B64);
        builder.emitRet();

        MicroRegisterAllocationPass pass;
        MicroPassManager            passes;
        passes.addStartPass(pass);
        MicroPassContext passCtx;
        passCtx.callConvKind = callConvKind;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
        SWC_RESULT(verifyCallConvConformity(builder, conv));
        if (!passCtx.intervalAllocated)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_ScalarSpillIgnoresNonWidthOperands)
{
    struct Case
    {
        uint32_t registerIndex;
        uint64_t memoryOffset;
    };
    const Case cases[] = {{7000, 0}, {7000, 128}, {7000, 384}, {128, 0}, {384, 0}};
    for (const auto level : {Runtime::BuildCfgBackendOptimLevel::O0, Runtime::BuildCfgBackendOptimLevel::O2})
    {
        for (const auto callConvKind : testedCallConvs())
        {
            const auto& conv = CallConv::get(callConvKind);
            for (const auto& testCase : cases)
            {
                MicroBuilder builder(ctx);
                builder.setBackendBuildCfg({.optimLevel = level});
                const MicroReg scalar = MicroReg::virtualFloatReg(testCase.registerIndex);
                builder.addVirtualRegForbiddenPhysRegs(scalar, conv.floatPersistentRegs.span());
                builder.emitLoadRegMem(scalar, conv.intArgRegs[0], testCase.memoryOffset, MicroOpBits::B64);
                builder.emitCallReg(conv.intArgRegs[1], callConvKind, 0, 0);
                builder.emitLoadMemReg(conv.intArgRegs[0], 0, scalar, MicroOpBits::B64);
                builder.emitRet();

                MicroRegisterAllocationPass regAllocPass;
                MicroPassManager            passes;
                passes.addStartPass(regAllocPass);
                MicroPassContext passCtx;
                passCtx.callConvKind = callConvKind;
                SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
                SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
                if (passCtx.intervalAllocated != (level != Runtime::BuildCfgBackendOptimLevel::O0))
                    return Result::Error;
                uint32_t scalarSpills = 0;
                for (const auto& inst : builder.instructions().view())
                {
                    const auto* ops = inst.ops(builder.operands());
                    if (inst.op != MicroInstrOpcode::LoadMemReg || ops[0].reg != conv.stackPointer || !ops[1].reg.isFloat())
                        continue;
                    if (ops[2].opBits != MicroOpBits::B64)
                        return Result::Error;
                    ++scalarSpills;
                }
                if (scalarSpills != 1)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_SharedGuardedResultKeepsTransientCarrier)
{
    for (const auto callConvKind : testedCallConvs())
    {
        for (const bool returnsValue : {false, true})
        {
            for (const bool conditionalEntry : {false, true})
            {
                const CallConv& conv = CallConv::get(callConvKind);
                MicroBuilder    builder(ctx);
                builder.setBackendBuildCfg({.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2});
                const MicroReg      carry = MicroReg::virtualIntReg(0);
                const MicroReg      value = MicroReg::virtualIntReg(1);
                const MicroLabelRef slow  = builder.createLabel();
                const MicroLabelRef join  = builder.createLabel();
                builder.emitLoadRegMem(carry, conv.intArgRegs[0], 0, MicroOpBits::B64);
                const MicroInstrRef carryDef = builder.instructions().lastInstructionRef();
                builder.emitLoadRegReg(value, conv.intArgRegs[1], MicroOpBits::B64);
                builder.emitCmpRegImm(value, ApInt(8, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(conditionalEntry ? MicroCond::AboveOrEqual : MicroCond::Unconditional, MicroOpBits::B32, slow);
                builder.emitCmpRegImm(value, ApInt(0, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, join);
                builder.placeLabel(slow);
                builder.emitCallReg(conv.intReturn, callConvKind, 0, 0);
                if (returnsValue)
                    builder.emitLoadRegReg(value, conv.intReturn, MicroOpBits::B64);
                builder.placeLabel(join);
                builder.emitOpBinaryRegReg(carry, value, MicroOp::Add, MicroOpBits::B64);
                builder.emitLoadRegReg(conv.intReturn, carry, MicroOpBits::B64);
                builder.emitRet();

                MicroRegisterAllocationPass pass;
                MicroPassManager            passes;
                passes.addStartPass(pass);
                MicroPassContext passCtx;
                passCtx.callConvKind = callConvKind;
                SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
                SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
                SWC_RESULT(verifyCallConvConformity(builder, conv));
                const MicroInstr* load = builder.instructions().ptr(carryDef);
                if (!passCtx.intervalAllocated || !load || load->op != MicroInstrOpcode::LoadRegMem)
                    return Result::Error;
                const bool persistent = conv.isIntPersistentReg(load->ops(builder.operands())[0].reg);
                if (persistent == (returnsValue && conditionalEntry))
                    return Result::Error;
            }
        }
    }
}
SWC_TEST_END()

namespace
{
    // `copy = kept; copy op= dying` where `kept` is read again after the
    // operation and `dying` is not. `gap` puts an unrelated load between the
    // copy and the operation.
    struct DyingOperandCase
    {
        MicroInstrRef binary    = MicroInstrRef::invalid();
        MicroInstrRef keptStore = MicroInstrRef::invalid();
    };

    DyingOperandCase buildDyingOperand(MicroBuilder& b, const CallConvKind callConvKind, const MicroOp op, const MicroOpBits opBits, const bool isFloat, const bool gap)
    {
        const CallConv&    conv      = CallConv::get(callConvKind);
        const MicroReg     kept      = isFloat ? MicroReg::virtualFloatReg(9500) : MicroReg::virtualIntReg(9500);
        const MicroReg     dying     = isFloat ? MicroReg::virtualFloatReg(9501) : MicroReg::virtualIntReg(9501);
        const MicroReg     copy      = isFloat ? MicroReg::virtualFloatReg(9502) : MicroReg::virtualIntReg(9502);
        constexpr MicroReg unrelated = MicroReg::virtualIntReg(9503);
        const MicroOpBits  copyBits  = isFloat ? MicroOpBits::B128 : MicroOpBits::B64;

        b.setBackendBuildCfg({.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2});
        b.emitLoadRegMem(kept, conv.stackPointer, 16, copyBits);
        b.emitLoadRegMem(dying, conv.stackPointer, 32, copyBits);
        b.emitLoadRegReg(copy, kept, copyBits);
        if (gap)
            b.emitLoadRegMem(unrelated, conv.stackPointer, 48, MicroOpBits::B64);
        DyingOperandCase result;
        b.emitOpBinaryRegReg(copy, dying, op, opBits);
        result.binary = b.instructions().lastInstructionRef();
        b.emitLoadMemReg(conv.stackPointer, 64, copy, copyBits);
        b.emitLoadMemReg(conv.stackPointer, 80, kept, copyBits);
        result.keptStore = b.instructions().lastInstructionRef();
        if (gap)
            b.emitLoadMemReg(conv.stackPointer, 96, unrelated, MicroOpBits::B64);
        b.emitRet();
        return result;
    }

    // With `commutes`, the operation must read the kept value and leave no
    // copy; without it, the copy of the kept value must stay.
    Result runDyingOperand(TaskContext& ctx, const MicroOp op, const MicroOpBits opBits, const bool isFloat, const bool gap, const bool commutes)
    {
        for (const auto callConvKind : testedCallConvs())
        {
            MicroBuilder           builder(ctx);
            const DyingOperandCase built = buildDyingOperand(builder, callConvKind, op, opBits, isFloat, gap);

            MicroRegisterAllocationPass regAllocPass;
            MicroPassManager            passes;
            passes.addStartPass(regAllocPass);
            MicroPassContext passCtx;
            passCtx.callConvKind = callConvKind;
            SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
            SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
            SWC_RESULT(verifyCallConvConformity(builder, CallConv::get(callConvKind)));
            if (!passCtx.intervalAllocated)
                return Result::Error;

            const MicroInstr* binary    = builder.instructions().ptr(built.binary);
            const MicroInstr* keptStore = builder.instructions().ptr(built.keptStore);
            if (!binary || !keptStore)
                return Result::Error;
            const MicroReg keptReg = keptStore->ops(builder.operands())[1].reg;
            const MicroReg readReg = binary->ops(builder.operands())[1].reg;

            // Commuted, the operation reads the kept value and writes over the
            // register of the dying one, which leaves no copy. Otherwise the
            // copy of the kept value stays.
            const uint32_t moves = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg);
            if (commutes ? readReg != keptReg || moves != 0 : readReg == keptReg || moves != 1)
                return Result::Error;
        }

        return Result::Continue;
    }
}

SWC_TEST_BEGIN(RegAlloc_CommutesCopyTowardDyingOperand)
{
    for (const MicroOp op : {MicroOp::And, MicroOp::Or, MicroOp::Xor, MicroOp::MultiplySigned, MicroOp::MultiplyUnsigned})
    {
        SWC_RESULT(runDyingOperand(ctx, op, MicroOpBits::B32, false, false, true));
        SWC_RESULT(runDyingOperand(ctx, op, MicroOpBits::B64, false, true, true));
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_CommutesPackedCopyTowardDyingOperand)
{
    for (const MicroOp op : {MicroOp::VecAdd32, MicroOp::VecAnd, MicroOp::VecOr, MicroOp::VecXor})
        SWC_RESULT(runDyingOperand(ctx, op, MicroOpBits::B128, true, false, true));
    // The scalar bitwise forms are encoded packed and read every lane.
    SWC_RESULT(runDyingOperand(ctx, MicroOp::FloatAnd, MicroOpBits::B64, true, true, true));
    SWC_RESULT(runDyingOperand(ctx, MicroOp::FloatXor, MicroOpBits::B32, true, false, true));
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_KeepsCopyBeforeOrderedOrNarrowOperation)
{
    // Subtraction depends on the order; an addition is left to become a
    // three-operand `lea`; a 16-bit form keeps the upper bits of its
    // destination, which the copy took from the kept value; a scalar float
    // addition keeps the upper lanes of its destination the same way.
    SWC_RESULT(runDyingOperand(ctx, MicroOp::Subtract, MicroOpBits::B64, false, false, false));
    SWC_RESULT(runDyingOperand(ctx, MicroOp::Add, MicroOpBits::B64, false, false, false));
    SWC_RESULT(runDyingOperand(ctx, MicroOp::Xor, MicroOpBits::B16, false, false, false));
    SWC_RESULT(runDyingOperand(ctx, MicroOp::FloatAdd, MicroOpBits::B64, true, false, false));
}
SWC_TEST_END()

namespace
{
    enum class CarriedCopyKind : uint8_t
    {
        LoadThenCopy,          // t = [c + 8]; c = t
        ChainThenCopy,         // t = [c + 8]; t ^= 1; c = t
        ChainReadsCarried,     // t = [c + 8]; t ^= c; c = t
        PartialResult,         // t = [c + 8] b64; c = t b32
        ReadAfterRoundTrip,    // t = c; t += [sp + 16]; c = t; store t
        ChangedAfterRoundTrip, // t = c; t += [sp + 16]; c = t; t ^= 1; store t
    };

    // One loop carrying a value through a temporary. Returns the copies left
    // once registers are assigned.
    Result countCarriedCopies(uint32_t& outMoves, TaskContext& ctx, const CallConvKind callConvKind, const CarriedCopyKind kind)
    {
        const CallConv&    conv    = CallConv::get(callConvKind);
        constexpr MicroReg carried = MicroReg::virtualIntReg(9600);
        constexpr MicroReg temp    = MicroReg::virtualIntReg(9601);

        MicroBuilder builder(ctx);
        builder.setBackendBuildCfg({.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2});
        const MicroLabelRef header = builder.createLabel();
        builder.emitLoadRegMem(carried, conv.stackPointer, 32, MicroOpBits::B64);
        builder.placeLabel(header);
        if (kind == CarriedCopyKind::ReadAfterRoundTrip || kind == CarriedCopyKind::ChangedAfterRoundTrip)
        {
            builder.emitLoadRegReg(temp, carried, MicroOpBits::B64);
            builder.emitOpBinaryRegMem(temp, conv.stackPointer, 16, MicroOp::Add, MicroOpBits::B64);
        }
        else
        {
            builder.emitLoadRegMem(temp, carried, 8, MicroOpBits::B64);
            if (kind == CarriedCopyKind::ChainThenCopy)
                builder.emitOpBinaryRegImm(temp, ApInt(1, 64), MicroOp::Xor, MicroOpBits::B64);
            if (kind == CarriedCopyKind::ChainReadsCarried)
                builder.emitOpBinaryRegReg(temp, carried, MicroOp::Xor, MicroOpBits::B64);
        }

        builder.emitLoadRegReg(carried, temp, kind == CarriedCopyKind::PartialResult ? MicroOpBits::B32 : MicroOpBits::B64);
        if (kind == CarriedCopyKind::ChangedAfterRoundTrip)
            builder.emitOpBinaryRegImm(temp, ApInt(1, 64), MicroOp::Xor, MicroOpBits::B64);
        if (kind == CarriedCopyKind::ReadAfterRoundTrip || kind == CarriedCopyKind::ChangedAfterRoundTrip)
            builder.emitLoadMemReg(conv.stackPointer, 48, temp, MicroOpBits::B64);
        builder.emitCmpRegImm(carried, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, header);
        builder.emitLoadMemReg(conv.stackPointer, 64, carried, MicroOpBits::B64);
        builder.emitRet();

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);
        MicroPassContext passCtx;
        passCtx.callConvKind = callConvKind;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
        SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));
        SWC_RESULT(verifyCallConvConformity(builder, conv));
        outMoves = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg);
        return Result::Continue;
    }

    Result runCarriedCopy(TaskContext& ctx, const CarriedCopyKind kind, const bool keepsCopy)
    {
        for (const auto callConvKind : testedCallConvs())
        {
            uint32_t moves = 0;
            SWC_RESULT(countCarriedCopies(moves, ctx, callConvKind, kind));
            if (keepsCopy == (moves == 0))
                return Result::Error;
        }

        return Result::Continue;
    }
}

SWC_TEST_BEGIN(RegAlloc_ComputesIntoCarriedValue)
{
    SWC_RESULT(runCarriedCopy(ctx, CarriedCopyKind::LoadThenCopy, false));
    SWC_RESULT(runCarriedCopy(ctx, CarriedCopyKind::ChainThenCopy, false));
    SWC_RESULT(runCarriedCopy(ctx, CarriedCopyKind::ReadAfterRoundTrip, false));
}
SWC_TEST_END()

// A multiply-add writes its first operand before it reads the addend: a value that is both a
// factor and the addend keeps the copy that separates them.
SWC_TEST_BEGIN(RegAlloc_KeepsMultiplyAddDestinationApartFromAddend)
{
    for (const bool packed : {false, true})
    {
        const CallConv&    conv  = CallConv::swag();
        const MicroOpBits  bits  = packed ? MicroOpBits::B128 : MicroOpBits::B64;
        constexpr MicroReg value = MicroReg::virtualFloatReg(9610);
        constexpr MicroReg sum   = MicroReg::virtualFloatReg(9611);

        MicroBuilder builder(ctx);
        builder.setBackendBuildCfg({.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2});
        builder.emitLoadRegMem(value, conv.stackPointer, 32, bits);
        builder.emitLoadRegReg(sum, value, MicroOpBits::B128);
        builder.emitOpTernaryRegRegReg(sum, value, value, packed ? MicroOp::VecMultiplyAddF64 : MicroOp::MultiplyAdd, bits);
        builder.emitLoadMemReg(conv.stackPointer, 64, sum, bits);
        builder.emitRet();

        MicroRegisterAllocationPass regAllocPass;
        MicroPassManager            passes;
        passes.addStartPass(regAllocPass);
        MicroPassContext passCtx;
        passCtx.callConvKind = CallConvKind::Swag;
        SWC_RESULT(builder.runPasses(passes, nullptr, passCtx));
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpTernaryRegRegReg && ops[0].reg == ops[2].reg)
                return Result::Error;
        }
    }

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(RegAlloc_KeepsCarriedCopyOfAnotherValue)
{
    // The old carried value is still an input after the temporary is defined,
    // the copy truncates, or the two values part after the copy.
    SWC_RESULT(runCarriedCopy(ctx, CarriedCopyKind::ChainReadsCarried, true));
    SWC_RESULT(runCarriedCopy(ctx, CarriedCopyKind::PartialResult, true));
    SWC_RESULT(runCarriedCopy(ctx, CarriedCopyKind::ChangedAfterRoundTrip, true));
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
