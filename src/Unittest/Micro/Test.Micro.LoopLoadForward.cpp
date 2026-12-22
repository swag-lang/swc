#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/Encoder/Encoder.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/Passes/Pass.LoopLoadForward.h"
#include "Unittest/Unittest.h"

SWC_BEGIN_NAMESPACE();

SWC_TEST_BEGIN(LoopLoadForward_CarriesTheStoredElementIntoTheNextTrip)
{
    // `v = row[i]; ...; row[i + 1] = v'` in a rotated loop: the load reads
    // what the previous trip stored, so the value is carried in a register
    // and the preheader loads the first element. Variants:
    //   0 - the plain recurrence: forwarded.
    //   1 - another row of the same frame, 0x200 bytes away, is also stored:
    //       provably disjoint, forwarded.
    //   2 - a store through an unrelated pointer: may alias, kept.
    //   3 - a store to the loaded element itself: kept.
    //   4 - the loop is also entered by a jump: no preheader, kept.
    //   5 - the store runs before the load: not the previous trip's value, kept.
    //   6 - two index definitions: no single step, kept.
    //   7 - the only step precedes the accesses: kept.
    //   8 - a table dispatch after the loop names other labels: forwarded.
    //   9 - the table dispatch also names the loop header: entered by a jump, kept.
    //  10 - the load wraps its address to 32 bits: another element, kept.
    // Elements of every width take the same path.
    for (uint32_t round = 0; round < 4 * 11; ++round)
    {
        const uint32_t    variant = round % 11;
        const uint32_t    bytes   = 1u << round / 11;
        const MicroOpBits bits    = microOpBitsFromChunkSize(bytes);
        MicroBuilder      builder(ctx);
        X64Encoder        encoder(ctx);
        const MicroReg    sp     = encoder.stackPointerReg();
        const MicroReg    frame  = MicroReg::virtualIntReg(1);
        const MicroReg    index  = MicroReg::virtualIntReg(2);
        const MicroReg    value  = MicroReg::virtualIntReg(3);
        const MicroReg    other  = MicroReg::virtualIntReg(4);
        const MicroReg    row1   = MicroReg::virtualIntReg(5);
        const auto        header = builder.createLabel();
        builder.emitLoadRegReg(frame, sp, MicroOpBits::B64);
        builder.emitLoadRegReg(other, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadAddressRegMem(row1, frame, 0x200, MicroOpBits::B64);
        builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
        if (variant == 4)
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, header);
        builder.placeLabel(header);
        if (variant == 6 || variant == 7)
            builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        if (variant == 5)
            builder.emitLoadAmcMemReg(frame, index, bytes, bytes, MicroOpBits::B64, value, bits);
        builder.emitLoadAmcRegMem(value, bits, frame, index, bytes, 0, variant == 10 ? MicroOpBits::B32 : MicroOpBits::B64);
        builder.emitOpBinaryRegImm(value, ApInt(3, getNumBits(bits)), MicroOp::Add, bits);
        if (variant != 5)
            builder.emitLoadAmcMemReg(frame, index, bytes, bytes, MicroOpBits::B64, value, bits);
        if (variant == 1)
            builder.emitLoadAmcMemReg(row1, index, bytes, bytes, MicroOpBits::B64, value, bits);
        if (variant == 2)
            builder.emitLoadAmcMemReg(other, index, bytes, 0, MicroOpBits::B64, value, bits);
        if (variant == 3)
            builder.emitLoadAmcMemReg(frame, index, bytes, 0, MicroOpBits::B64, value, bits);
        if (variant != 7)
            builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(index, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        if (variant == 8 || variant == 9)
        {
            const MicroReg      table      = MicroReg::virtualIntReg(6);
            const auto          tableLabel = builder.createLabel();
            const auto          exitLabel  = builder.createLabel();
            const MicroLabelRef targets[]  = {exitLabel, variant == 9 ? header : exitLabel};
            builder.emitLoadLabelAddress(table, tableLabel);
            builder.emitJumpReg(table, targets);
            builder.placeLabel(tableLabel);
            builder.emitJumpTableData(targets);
            builder.placeLabel(exitLabel);
        }
        builder.emitRet();

        MicroPassContext passContext;
        passContext.taskContext  = &ctx;
        passContext.builder      = &builder;
        passContext.instructions = &builder.instructions();
        passContext.operands     = &builder.operands();
        passContext.encoder      = &encoder;
        MicroLoopLoadForwardPass pass;
        SWC_RESULT(pass.run(passContext));

        uint32_t loadsBefore = 0;
        uint32_t loadsAfter  = 0;
        bool     inLoop      = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::Label)
                inLoop = true;
            if (inst.op == MicroInstrOpcode::LoadAmcRegMem)
                (inLoop ? loadsAfter : loadsBefore)++;
        }

        const bool forwarded = variant == 0 || variant == 1 || variant == 8;
        if (forwarded != passContext.passChanged || loadsBefore != (forwarded ? 1u : 0u) || loadsAfter != (forwarded ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    struct LoadCounts
    {
        uint32_t beforeLoop = 0;
        uint32_t inLoop     = 0;
        uint32_t addresses  = 0;
    };

    // Loads before the first label, and from it on; preheader addresses.
    LoadCounts countLoads(MicroBuilder& builder)
    {
        LoadCounts counts;
        bool       inLoop = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::Label)
                inLoop = true;
            if (inst.op == MicroInstrOpcode::LoadAmcRegMem || inst.op == MicroInstrOpcode::LoadRegMem)
                (inLoop ? counts.inLoop : counts.beforeLoop)++;
            if (inst.op == MicroInstrOpcode::LoadAddrAmcRegMem && !inLoop)
                counts.addresses++;
        }
        return counts;
    }

    Result runLoopLoadForward(bool& outChanged, TaskContext& ctx, MicroBuilder& builder, X64Encoder& encoder)
    {
        MicroPassContext passContext;
        passContext.taskContext  = &ctx;
        passContext.builder      = &builder;
        passContext.instructions = &builder.instructions();
        passContext.operands     = &builder.operands();
        passContext.encoder      = &encoder;
        MicroLoopLoadForwardPass pass;
        SWC_RESULT(pass.run(passContext));
        outChanged = passContext.passChanged;
        return Result::Continue;
    }
}

// Compare exact byte ranges relative to one captured SP, including the preceding trip.
SWC_TEST_BEGIN(LoopLoadForward_UsesOneMovingStackSnapshot)
{
    struct Case
    {
        int64_t     storeOffset;
        MicroOpBits storeBits;
        bool        separateCapture;
        bool        forwards;
    };
    // A previous-trip store at +15 reaches the carried word's final byte.
    // In the last case the second SP snapshot is eight bytes lower.
    constexpr Case cases[] = {{16, MicroOpBits::B64, false, true},
                              {15, MicroOpBits::B16, false, false},
                              {-8, MicroOpBits::B64, false, true},
                              {-7, MicroOpBits::B64, false, false},
                              {16, MicroOpBits::B64, true, false}};
    for (const Case& test : cases)
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        const MicroReg stack     = encoder.stackPointerReg();
        const MicroReg frame     = MicroReg::virtualIntReg(1);
        const MicroReg row       = MicroReg::virtualIntReg(2);
        const MicroReg written   = MicroReg::virtualIntReg(3);
        const MicroReg index     = MicroReg::virtualIntReg(4);
        const MicroReg current   = MicroReg::virtualIntReg(5);
        const MicroReg next      = MicroReg::virtualIntReg(6);
        const auto     header    = builder.createLabel();
        uint64_t       frameSize = 0x300;
        builder.emitOpBinaryRegImm(stack, ApInt(frameSize, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(frame, stack, 0x20, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(row, frame, 0x100, MicroOpBits::B64);

        MicroReg writeFrame = frame;
        if (test.separateCapture)
        {
            frameSize += 8;
            writeFrame = MicroReg::virtualIntReg(7);
            builder.emitOpBinaryRegImm(stack, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitLoadAddressRegMem(writeFrame, stack, 0x20, MicroOpBits::B64);
        }
        builder.emitLoadAddressRegMem(written, writeFrame, static_cast<uint64_t>(0x100 + test.storeOffset), MicroOpBits::B64);

        builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadAmcRegMem(current, MicroOpBits::B64, row, index, 8, 0, MicroOpBits::B64);
        builder.emitLoadAmcRegMem(next, MicroOpBits::B64, row, index, 8, 8, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(current, next, MicroOp::Xor, MicroOpBits::B64);
        builder.emitLoadAmcMemReg(written, index, 8, 0, MicroOpBits::B64, current, test.storeBits);
        builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(index, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.emitOpBinaryRegImm(stack, ApInt(frameSize, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        bool changed = false;
        SWC_RESULT(runLoopLoadForward(changed, ctx, builder, encoder));
        const LoadCounts counts = countLoads(builder);
        if (changed != test.forwards || counts.beforeLoop != (test.forwards ? 1u : 0u) || counts.inLoop != (test.forwards ? 1u : 2u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopLoadForward_UsesCarriedLaneDirectlyInAnAdjacentAdd)
{
    for (const bool interveningUse : {false, true})
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        const MicroReg base     = MicroReg::virtualIntReg(1);
        const MicroReg index    = MicroReg::virtualIntReg(2);
        const MicroReg current  = MicroReg::virtualFloatReg(1);
        const MicroReg next     = MicroReg::virtualFloatReg(2);
        const MicroReg observed = MicroReg::virtualFloatReg(3);
        const auto     header   = builder.createLabel();
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(observed, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadAmcRegMem(current, MicroOpBits::B64, base, index, 8, 0, MicroOpBits::B64);
        if (interveningUse)
            builder.emitOpBinaryRegReg(observed, current, MicroOp::FloatAdd, MicroOpBits::B64);
        builder.emitLoadAmcRegMem(next, MicroOpBits::B64, base, index, 8, 8, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(current, next, MicroOp::FloatAdd, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(index, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.emitRet();

        bool changed = false;
        SWC_RESULT(runLoopLoadForward(changed, ctx, builder, encoder));
        const LoadCounts counts = countLoads(builder);
        if (!changed || counts.beforeLoop != 1 || counts.inLoop != 1)
            return Result::Error;

        MicroReg carried;
        bool     fused   = false;
        bool     copied  = false;
        bool     updated = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadAmcRegMem && !carried.isValid())
                carried = ops[0].reg;
            if (inst.op == MicroInstrOpcode::LoadRegReg && ops[1].reg == carried && ops[0].reg == current)
                copied = true;
            if (inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg == carried && ops[1].reg == next)
                updated = true;
            if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg)
            {
                if (updated || ops[0].reg != current || ops[1].reg != carried || ops[2].reg != next ||
                    ops[3].opBits != MicroOpBits::B64 || ops[4].microOp != MicroOp::FloatAdd)
                    return Result::Error;
                fused = true;
            }
        }
        if (!updated || fused == interveningUse || copied != interveningUse)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopLoadForward_CarriesStructLanesOfTheNextElement)
{
    // `s += p[i].x * p[i + 1].x` over 24-byte elements of a pointer that
    // is a parameter: `&[p + i * 0x18 + d]` then a load. The next element's
    // lane becomes the next trip's current lane; the preheader loads the first
    // one through an address, since 0x18 is no memory-operand scale. Variants:
    //   0 - store-free: forwarded.
    //   1 - a store to `p[i].y`, same base and index: disjoint, forwarded.
    //   2 - a store to `p[i + 1].x`, the carried lane: kept.
    //   3 - a store through another pointer: may alias, kept.
    //   4 - `p[i].x` read twice: both reads share one carried register.
    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        const MicroReg base   = MicroReg::virtualIntReg(1);
        const MicroReg index  = MicroReg::virtualIntReg(2);
        const MicroReg other  = MicroReg::virtualIntReg(3);
        const MicroReg addr0  = MicroReg::virtualIntReg(4);
        const MicroReg addr1  = MicroReg::virtualIntReg(5);
        const MicroReg cur    = MicroReg::virtualFloatReg(1);
        const MicroReg next   = MicroReg::virtualFloatReg(2);
        const MicroReg sum    = MicroReg::virtualFloatReg(3);
        const MicroReg again  = MicroReg::virtualFloatReg(4);
        const auto     header = builder.createLabel();
        builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(other, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadAddressAmcRegMem(addr0, MicroOpBits::B64, base, index, 0x18, 0x10, MicroOpBits::B64);
        builder.emitLoadRegMem(cur, addr0, 0, MicroOpBits::B64);
        builder.emitLoadAddressAmcRegMem(addr1, MicroOpBits::B64, base, index, 0x18, 0x28, MicroOpBits::B64);
        builder.emitLoadRegMem(next, addr1, 0, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(cur, next, MicroOp::FloatMultiply, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(sum, cur, MicroOp::FloatAdd, MicroOpBits::B64);
        if (variant == 1)
            builder.emitLoadMemReg(addr0, 0x8, sum, MicroOpBits::B64);
        if (variant == 2)
            builder.emitLoadMemReg(addr1, 0, sum, MicroOpBits::B64);
        if (variant == 3)
            builder.emitLoadMemReg(other, 0, sum, MicroOpBits::B64);
        if (variant == 4)
        {
            builder.emitLoadRegMem(again, addr0, 0, MicroOpBits::B64);
            builder.emitOpBinaryRegReg(sum, again, MicroOp::FloatAdd, MicroOpBits::B64);
        }
        builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(index, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.emitRet();

        bool changed = false;
        SWC_RESULT(runLoopLoadForward(changed, ctx, builder, encoder));
        const LoadCounts counts    = countLoads(builder);
        const bool       forwarded = variant == 0 || variant == 1 || variant == 4;
        if (forwarded != changed)
            return Result::Error;
        if (forwarded && (counts.beforeLoop != 1 || counts.addresses != 1 || counts.inLoop != 1))
            return Result::Error;
        if (!forwarded && (counts.beforeLoop != 0 || counts.inLoop != (variant == 4 ? 3u : 2u)))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopLoadForward_CarriesThroughADoubledIndex)
{
    // A 16-byte element indexes through a doubled index: `t = &[i + i + 2]`
    // for `p[i + 1]`, `&[i + i]` for `p[i]`, each read at scale 8. Both are
    // `p + i * 16`, one element apart. Variants:
    //   0 - the plain pair: forwarded, the preheader address at scale 16.
    //   1 - the doubled index of `p[i + 1]` is computed after the step: it
    //       reads the next trip's index, kept.
    for (uint32_t variant = 0; variant < 2; ++variant)
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        const MicroReg base   = MicroReg::virtualIntReg(1);
        const MicroReg index  = MicroReg::virtualIntReg(2);
        const MicroReg twice0 = MicroReg::virtualIntReg(3);
        const MicroReg twice1 = MicroReg::virtualIntReg(4);
        const MicroReg cur    = MicroReg::virtualIntReg(5);
        const MicroReg next   = MicroReg::virtualIntReg(6);
        const MicroReg sum    = MicroReg::virtualIntReg(7);
        const auto     header = builder.createLabel();
        builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadAddressAmcRegMem(twice0, MicroOpBits::B64, index, index, 1, 0, MicroOpBits::B64);
        builder.emitLoadAmcRegMem(cur, MicroOpBits::B64, base, twice0, 8, 0, MicroOpBits::B64);
        if (variant == 1)
            builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadAddressAmcRegMem(twice1, MicroOpBits::B64, index, index, 1, 2, MicroOpBits::B64);
        builder.emitLoadAmcRegMem(next, MicroOpBits::B64, base, twice1, 8, 0, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(cur, next, MicroOp::Xor, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(sum, cur, MicroOp::Add, MicroOpBits::B64);
        if (variant == 0)
            builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(index, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.emitRet();

        bool changed = false;
        SWC_RESULT(runLoopLoadForward(changed, ctx, builder, encoder));
        const LoadCounts counts    = countLoads(builder);
        const bool       forwarded = variant == 0;
        if (forwarded != changed)
            return Result::Error;
        if (forwarded && (counts.beforeLoop != 1 || counts.addresses != 1 || counts.inLoop != 1))
            return Result::Error;
        if (!forwarded && (counts.beforeLoop != 0 || counts.inLoop != 2))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(LoopLoadForward_CarriesANextElementReadFirst)
{
    // `s += p[i + 1] ^ p[i]`: the producer runs before the consumer, so the
    // consumer's copy moves before the producer's update of the carried
    // register. Variants:
    //   0 - forwarded.
    //   1 - the consumer's register is read between the two loads: its copy
    //       cannot move, kept.
    //   2 - the consumer's register is written between the two loads: kept.
    //   3 - the consumer's register is updated in place after the load, as a
    //       two-address multiply does: forwarded.
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        MicroBuilder   builder(ctx);
        X64Encoder     encoder(ctx);
        const MicroReg base   = MicroReg::virtualIntReg(1);
        const MicroReg index  = MicroReg::virtualIntReg(2);
        const MicroReg cur    = MicroReg::virtualIntReg(3);
        const MicroReg next   = MicroReg::virtualIntReg(4);
        const MicroReg sum    = MicroReg::virtualIntReg(5);
        const auto     header = builder.createLabel();
        builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(cur, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(header);
        builder.emitLoadAmcRegMem(next, MicroOpBits::B64, base, index, 8, 8, MicroOpBits::B64);
        if (variant == 1)
            builder.emitOpBinaryRegReg(sum, cur, MicroOp::Add, MicroOpBits::B64);
        if (variant == 2)
            builder.emitLoadRegImm(cur, ApInt(5, 64), MicroOpBits::B64);
        builder.emitLoadAmcRegMem(cur, MicroOpBits::B64, base, index, 8, 0, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(next, cur, MicroOp::Xor, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(sum, next, MicroOp::Add, MicroOpBits::B64);
        if (variant == 3)
            builder.emitOpBinaryRegImm(cur, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(index, ApInt(10, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, header);
        builder.emitRet();

        bool changed = false;
        SWC_RESULT(runLoopLoadForward(changed, ctx, builder, encoder));
        const LoadCounts counts    = countLoads(builder);
        const bool       forwarded = variant == 0 || variant == 3;
        if (forwarded != changed || counts.beforeLoop != (forwarded ? 1u : 0u) || counts.inLoop != (forwarded ? 1u : 2u))
            return Result::Error;
        if (!forwarded)
            continue;

        // The body reads the carried register into `cur` before the
        // producer's copy overwrites it.
        int32_t consumerCopy = -1;
        int32_t producerCopy = -1;
        int32_t position     = 0;
        bool    inLoop       = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::Label)
                inLoop = true;
            if (inLoop && inst.op == MicroInstrOpcode::LoadRegReg)
            {
                const MicroInstrOperand* ops = inst.ops(builder.operands());
                if (ops[0].reg == cur)
                    consumerCopy = position;
                else if (ops[1].reg == next)
                    producerCopy = position;
            }
            ++position;
        }
        if (consumerCopy < 0 || producerCopy < 0 || consumerCopy > producerCopy)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
