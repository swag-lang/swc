#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Encoder.X64.h"
#include "Backend/Encoder/Immediate.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/Passes/Pass.PreRAPeephole.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    Result runPreRaPeepholePass(MicroBuilder& builder, Encoder* encoder = nullptr)
    {
        MicroPreRaPeepholePass pass;
        MicroPassManager       passManager;
        passManager.addStartPass(pass);

        MicroPassContext passContext;
        passContext.callConvKind = CallConvKind::Swag;
        return builder.runPasses(passManager, encoder, passContext);
    }

    const MicroInstr* findNthOpcode(const MicroBuilder& builder, const MicroInstrOpcode opcode, uint32_t nth)
    {
        uint32_t current = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != opcode)
                continue;
            if (current == nth)
                return &inst;
            ++current;
        }

        return nullptr;
    }
}

SWC_TEST_BEGIN(PreRAPeephole_EmptyStreamIsUnchanged)
{
    MicroBuilder builder(ctx);
    SWC_RESULT(runPreRaPeepholePass(builder));
    return builder.instructions().count() == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// One run hands an address to every reader on its straight line, so an
// unrolled loop does not cost the optimization loop a sweep per trip. A reader
// that rewrites the base still takes the address and ends the line.
SWC_TEST_BEGIN(PreRAPeephole_ForwardsAddressToEveryReaderInOneRun)
{
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg index   = MicroReg::virtualIntReg(2);
    constexpr MicroReg address = MicroReg::virtualIntReg(3);
    constexpr uint32_t readers = 6;

    enum class Case
    {
        Offset,
        Indexed,
        ReaderRewritesBase,
    };

    for (const Case testCase : {Case::Offset, Case::Indexed, Case::ReaderRewritesBase})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(index, MicroReg::intReg(3), MicroOpBits::B64);
        if (testCase == Case::Indexed)
            builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, index, 8, 0, MicroOpBits::B64);
        else
            builder.emitLoadAddressRegMem(address, base, 16, MicroOpBits::B64);
        if (testCase == Case::ReaderRewritesBase)
            builder.emitLoadRegMem(base, address, 0, MicroOpBits::B64);
        for (uint32_t i = 0; i < readers; ++i)
            builder.emitLoadMemImm(address, i, ApInt(i + 1, 8), MicroOpBits::B8);
        builder.emitRet();

        SWC_RESULT(runPreRaPeepholePass(builder));

        uint32_t viaAddress = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadMemImm && ops[0].reg == address)
                ++viaAddress;
        }

        switch (testCase)
        {
            case Case::Offset:
                if (viaAddress != 0 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) != readers)
                    return Result::Error;
                break;
            case Case::Indexed:
                if (viaAddress != 0 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcMemImm) != readers)
                    return Result::Error;
                break;
            case Case::ReaderRewritesBase:
            {
                const MicroInstr* load = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::LoadRegMem);
                if (!load || load->ops(builder.operands())[1].reg != base || load->ops(builder.operands())[3].valueU64 != 16 || viaAddress != readers)
                    return Result::Error;
                break;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// `base + 0x7FFFFFF0 + 0x20`: the summed displacement 0x80000010 does not fit
// the signed 32 bits of an address, so the second lea keeps reading the first,
// plain or indexed. A sum that fits is still forwarded.
SWC_TEST_BEGIN(PreRAPeephole_KeepsAddressWhoseSummedDisplacementOverflows)
{
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg index   = MicroReg::virtualIntReg(2);
    constexpr MicroReg address = MicroReg::virtualIntReg(3);
    constexpr MicroReg result  = MicroReg::virtualIntReg(4);
    for (const bool indexed : {false, true})
    {
        for (const uint64_t step : {0x20ull, 0ull - 0x20})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
            builder.emitLoadRegReg(index, MicroReg::intReg(3), MicroOpBits::B64);
            if (indexed)
                builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, index, 8, 0x7FFFFFF0, MicroOpBits::B64);
            else
                builder.emitLoadAddressRegMem(address, base, 0x7FFFFFF0, MicroOpBits::B64);
            builder.emitLoadAddressRegMem(result, address, step, MicroOpBits::B64);
            builder.emitLoadRegReg(MicroReg::intReg(0), result, MicroOpBits::B64);
            builder.emitRet();

            SWC_RESULT(runPreRaPeepholePass(builder));

            bool readsAddress = false;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const MicroInstrOperand* ops = inst.ops(builder.operands());
                if (inst.op == MicroInstrOpcode::LoadAddrRegMem && ops[0].reg == result && ops[1].reg == address)
                    readsAddress = true;
                if ((inst.op == MicroInstrOpcode::LoadAddrRegMem && !X64Immediate::canEncodeSigned32(ops[3].valueU64)) ||
                    (inst.op == MicroInstrOpcode::LoadAddrAmcRegMem && !X64Immediate::canEncodeSigned32(ops[6].valueU64)))
                    return Result::Error;
            }
            if (readsAddress != (step == 0x20))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_FloatBinary_DefinesIndependentResult)
{
    for (const MicroOp operation : {MicroOp::FloatAdd, MicroOp::FloatSubtract, MicroOp::FloatMultiply, MicroOp::FloatDivide})
        for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
        {
            constexpr MicroReg a      = MicroReg::virtualFloatReg(1);
            constexpr MicroReg b      = MicroReg::virtualFloatReg(2);
            constexpr MicroReg result = MicroReg::virtualFloatReg(3);
            MicroBuilder       builder(ctx);
            X64Encoder         encoder(ctx);
            builder.emitLoadRegReg(result, a, bits);
            builder.emitOpBinaryRegReg(result, b, operation, bits);
            builder.emitRet();
            SWC_RESULT(runPreRaPeepholePass(builder, &encoder));
            const MicroInstr* fused = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::OpBinaryRegRegReg);
            if (!fused || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg))
                return Result::Error;
            const MicroInstrOperand* ops = fused->ops(builder.operands());
            if (ops[0].reg != result || ops[1].reg != a || ops[2].reg != b || ops[3].opBits != bits || ops[4].microOp != operation)
                return Result::Error;
        }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_FloatBinary_PreservesCopiedSecondOperand)
{
    for (const bool preserve : {false, true})
    {
        constexpr MicroReg a      = MicroReg::virtualFloatReg(1);
        constexpr MicroReg b      = MicroReg::virtualFloatReg(2);
        constexpr MicroReg result = MicroReg::virtualFloatReg(3);
        MicroBuilder       builder(ctx);
        X64Encoder         encoder(ctx);
        builder.emitLoadRegReg(result, a, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(result, preserve ? b : result, MicroOp::FloatAdd, MicroOpBits::B64);
        if (preserve)
            builder.preserveVirtualCopy(result);
        builder.emitRet();
        SWC_RESULT(runPreRaPeepholePass(builder, &encoder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegReg) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_ForwardsLoadImmIntoStore)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg imm  = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(base, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(imm, ApInt(7, 64), MicroOpBits::B32);
    builder.emitLoadMemReg(base, 8, imm, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegImm) != 2)
        return Result::Error;

    const MicroInstr* storeInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::LoadMemImm);
    if (!storeInst)
        return Result::Error;

    const MicroInstrOperand* ops = storeInst->ops(builder.operands());
    if (!ops || ops[0].reg != base || ops[2].valueU64 != 8 || ops[3].valueU64 != 7)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_ForwardsLoadImmIntoCmpMem)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg imm  = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(base, ApInt(0x2000, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(imm, ApInt(42, 64), MicroOpBits::B64);
    builder.emitCmpMemReg(base, 16, imm, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpMemReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpMemImm) != 1)
        return Result::Error;

    const MicroInstr* cmpInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::CmpMemImm);
    if (!cmpInst)
        return Result::Error;

    const MicroInstrOperand* ops = cmpInst->ops(builder.operands());
    if (!ops || ops[0].reg != base || ops[2].valueU64 != 16 || ops[3].valueU64 != 42)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_ForwardsLoadImmIntoMemBinary)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg imm  = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(base, ApInt(0x3000, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(imm, ApInt(3, 64), MicroOpBits::B64);
    builder.emitOpBinaryMemReg(base, 24, imm, MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemImm) != 1)
        return Result::Error;

    const MicroInstr* memOp = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::OpBinaryMemImm);
    if (!memOp)
        return Result::Error;

    const MicroInstrOperand* ops = memOp->ops(builder.operands());
    if (!ops || ops[0].reg != base || ops[2].microOp != MicroOp::Add || ops[3].valueU64 != 24 || ops[4].valueU64 != 3)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_ForwardsCopyIntoNextUseOnlySlots)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg src  = MicroReg::virtualIntReg(2);
    constexpr MicroReg tmp  = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(base, ApInt(0x4000, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(src, base, 32, MicroOpBits::B64);
    builder.emitLoadRegReg(tmp, src, MicroOpBits::B64);
    builder.emitCmpMemReg(base, 0, tmp, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    const MicroInstr* cmpInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::CmpMemReg);
    if (!cmpInst)
        return Result::Error;

    const MicroInstrOperand* ops = cmpInst->ops(builder.operands());
    if (!ops || ops[1].reg != src)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A dword copy cleared the upper half the qword conversion reading it would see:
// its source cannot replace it there, whatever float width the conversion names.
SWC_TEST_BEGIN(PreRAPeephole_KeepsDwordCopyReadByQwordConversion)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg src  = MicroReg::virtualIntReg(2);
    constexpr MicroReg tmp  = MicroReg::virtualIntReg(3);
    constexpr MicroReg flt  = MicroReg::virtualFloatReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(base, ApInt(0x4000, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(src, base, 32, MicroOpBits::B64);
    builder.emitLoadRegReg(tmp, src, MicroOpBits::B32);
    builder.emitConvertIntToFloat(flt, tmp, MicroOpBits::B32, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 0, flt, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    const MicroInstr* convertInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::OpBinaryRegReg);
    if (!convertInst)
        return Result::Error;

    const MicroInstrOperand* ops = convertInst->ops(builder.operands());
    if (!ops || ops[1].reg == src)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_TransfersForbiddenPhysRegsAcrossCopyForward)
{
    const CallConv&    callConv = CallConv::get(CallConvKind::Swag);
    constexpr MicroReg base     = MicroReg::virtualIntReg(1);
    constexpr MicroReg src      = MicroReg::virtualIntReg(2);
    constexpr MicroReg tmp      = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.addVirtualRegForbiddenPhysReg(tmp, callConv.intReturn);
    builder.emitLoadRegImm(base, ApInt(0x4100, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(src, base, 32, MicroOpBits::B64);
    builder.emitLoadRegReg(tmp, src, MicroOpBits::B64);
    builder.emitCmpMemReg(base, 0, tmp, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (!builder.isVirtualRegPhysRegForbidden(src, callConv.intReturn))
        return Result::Error;

    const MicroInstr* cmpInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::CmpMemReg);
    if (!cmpInst)
        return Result::Error;

    const MicroInstrOperand* ops = cmpInst->ops(builder.operands());
    if (!ops || ops[1].reg != src)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_DoesNotRewriteExchangeUseDefConsumer)
{
    constexpr MicroReg left = MicroReg::virtualIntReg(1);
    constexpr MicroReg src  = MicroReg::virtualIntReg(2);
    constexpr MicroReg tmp  = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(left, ApInt(1, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(src, ApInt(2, 64), MicroOpBits::B64);
    builder.emitLoadRegReg(tmp, src, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(left, tmp, MicroOp::Exchange, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    const MicroInstr* exchangeInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::OpBinaryRegReg);
    if (!exchangeInst)
        return Result::Error;

    const MicroInstrOperand* ops = exchangeInst->ops(builder.operands());
    if (!ops || ops[1].reg != tmp || ops[3].microOp != MicroOp::Exchange)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_ForwardsLoadImmIntoAmcStore)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg idx   = MicroReg::virtualIntReg(2);
    constexpr MicroReg value = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(base, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(idx, ApInt(2, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(value, ApInt(7, 64), MicroOpBits::B32);
    builder.emitLoadAmcMemReg(base, idx, 4, 8, MicroOpBits::B64, value, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcMemReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcMemImm) != 1)
        return Result::Error;

    const MicroInstr* storeInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::LoadAmcMemImm);
    if (!storeInst)
        return Result::Error;

    const MicroInstrOperand* ops = storeInst->ops(builder.operands());
    if (!ops || ops[0].reg != base || ops[1].reg != idx || ops[5].valueU64 != 4 || ops[6].valueU64 != 8 || ops[7].valueU64 != 7)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_ForwardsClearRegIntoImmediateCompare)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg zero = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(base, ApInt(0x1800, 64), MicroOpBits::B64);
    builder.emitClearReg(zero, MicroOpBits::B64);
    builder.emitCmpMemReg(base, 12, zero, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpMemReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpMemImm) != 1)
        return Result::Error;

    const MicroInstr* cmpInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::CmpMemImm);
    if (!cmpInst)
        return Result::Error;

    const MicroInstrOperand* ops = cmpInst->ops(builder.operands());
    if (!ops || ops[0].reg != base || ops[2].valueU64 != 12 || ops[3].valueU64 != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_FoldsExtendOfImmediate)
{
    constexpr MicroReg src = MicroReg::virtualIntReg(1);
    constexpr MicroReg dst = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(src, ApInt(0xFF, 64), MicroOpBits::B8);
    builder.emitLoadSignedExtendRegReg(dst, src, MicroOpBits::B64, MicroOpBits::B8);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadSignedExtRegReg) != 0)
        return Result::Error;

    const MicroInstr* rewritten = findNthOpcode(builder, MicroInstrOpcode::LoadRegImm, 1);
    if (!rewritten)
        return Result::Error;

    const MicroInstrOperand* ops = rewritten->ops(builder.operands());
    if (!ops || ops[0].reg != dst || ops[1].opBits != MicroOpBits::B64 || ops[2].valueU64 != 0xFFFFFFFFFFFFFFFFULL)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_ForwardsConstantAcrossAddressCopy)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg index  = MicroReg::virtualIntReg(2);
    constexpr MicroReg amount = MicroReg::virtualIntReg(3);

    for (const bool pointerConstant : {false, true})
    {
        MicroBuilder builder(ctx);
        if (pointerConstant)
            builder.emitLoadRegPtrImm(amount, 24);
        else
            builder.emitLoadRegImm(amount, ApInt(24, 64), MicroOpBits::B64);
        builder.emitLoadRegReg(index, base, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(index, amount, MicroOp::Add, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runPreRaPeepholePass(builder));
        const MicroInstr* folded = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::OpBinaryRegImm);
        const auto*       ops    = folded ? folded->ops(builder.operands()) : nullptr;
        if (!ops || ops[0].reg != index || ops[2].microOp != MicroOp::Add || ops[3].valueU64 != 24 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 0)
            return Result::Error;
    }

    MicroBuilder overwritten(ctx);
    overwritten.emitLoadRegPtrImm(amount, 24);
    overwritten.emitLoadRegReg(amount, base, MicroOpBits::B64);
    overwritten.emitOpBinaryRegReg(index, amount, MicroOp::Add, MicroOpBits::B64);
    overwritten.emitRet();
    SWC_RESULT(runPreRaPeepholePass(overwritten));
    return Backend::Unittest::countOpcode(overwritten, MicroInstrOpcode::OpBinaryRegReg) == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_FoldsPointerImmediateIntoAddress)
{
    constexpr MicroReg ptr = MicroReg::virtualIntReg(1);
    constexpr MicroReg dst = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegPtrImm(ptr, 0x4000);
    builder.emitLoadAddressRegMem(dst, ptr, 0x28, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != 0)
        return Result::Error;

    const MicroInstr* rewritten = findNthOpcode(builder, MicroInstrOpcode::LoadRegPtrImm, 1);
    if (!rewritten)
        return Result::Error;

    const MicroInstrOperand* ops = rewritten->ops(builder.operands());
    if (!ops || ops[0].reg != dst || ops[2].valueU64 != 0x4028)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// An offset from a plain constant is a plain constant, which constant folding
// and branch simplification carry on; only a pointer immediate stays one.
SWC_TEST_BEGIN(PreRAPeephole_FoldsPlainConstantIntoAddressAsConstant)
{
    constexpr MicroReg zero = MicroReg::virtualIntReg(1);
    constexpr MicroReg dst  = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    builder.emitClearReg(zero, MicroOpBits::B64);
    builder.emitLoadAddressRegMem(dst, zero, 0xD, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegPtrImm) != 0)
        return Result::Error;

    const MicroInstr* rewritten = findNthOpcode(builder, MicroInstrOpcode::LoadRegImm, 0);
    if (!rewritten)
        return Result::Error;

    const MicroInstrOperand* ops = rewritten->ops(builder.operands());
    if (!ops || ops[0].reg != dst || ops[1].opBits != MicroOpBits::B64 || ops[2].valueU64 != 0xD)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_CombinesAdjacentRegImmAdd)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg addr = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(base, ApInt(0x1000, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(addr, ApInt(0, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(addr, ApInt(0x28, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(addr, ApInt(0xF8, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 0, addr, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 1)
        return Result::Error;

    const MicroInstr* addInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::OpBinaryRegImm);
    if (!addInst)
        return Result::Error;

    const MicroInstrOperand* ops = addInst->ops(builder.operands());
    if (!ops || ops[0].reg != addr || ops[1].opBits != MicroOpBits::B64 || ops[2].microOp != MicroOp::Add || ops[3].valueU64 != 0x120)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_KeepsAdjacentRegImmAddWhenFlagsAreLive)
{
    constexpr MicroReg addr = MicroReg::virtualIntReg(1);
    constexpr MicroReg cond = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(addr, ApInt(0, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(addr, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(addr, ApInt(2, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitSetCondReg(cond, MicroCond::NotZero);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 2)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_FoldsCopyAddIntoLoadAddress)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg addr = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegReg(addr, base, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(addr, ApInt(0xD0, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != 1)
        return Result::Error;

    const MicroInstr* addrInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::LoadAddrRegMem);
    if (!addrInst)
        return Result::Error;

    const MicroInstrOperand* ops = addrInst->ops(builder.operands());
    if (!ops || ops[0].reg != addr || ops[1].reg != base || ops[2].opBits != MicroOpBits::B64 || ops[3].valueU64 != 0xD0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_FoldsCopyAddIntoLoadAddressDespiteMismatchedForbiddenRegs)
{
    const CallConv&    callConv = CallConv::get(CallConvKind::Swag);
    constexpr MicroReg base     = MicroReg::virtualIntReg(1);
    constexpr MicroReg addr     = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    builder.addVirtualRegForbiddenPhysReg(addr, callConv.intReturn);
    builder.emitLoadRegReg(addr, base, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(addr, ApInt(0xD0, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != 1)
        return Result::Error;

    const MicroInstr* addrInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::LoadAddrRegMem);
    if (!addrInst)
        return Result::Error;

    const MicroInstrOperand* ops = addrInst->ops(builder.operands());
    if (!ops || ops[0].reg != addr || ops[1].reg != base || ops[2].opBits != MicroOpBits::B64 || ops[3].valueU64 != 0xD0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_KeepsCopyAddWhenFlagsAreLive)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg addr = MicroReg::virtualIntReg(2);
    constexpr MicroReg cond = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegReg(addr, base, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(addr, ApInt(0xD0, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitSetCondReg(cond, MicroCond::NotZero);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_FoldsAmcIndexImmediateIntoSimpleLoad)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg idx  = MicroReg::virtualIntReg(2);
    constexpr MicroReg dst  = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(base, ApInt(0x5000, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(idx, ApInt(3, 64), MicroOpBits::B64);
    builder.emitLoadAmcRegMem(dst, MicroOpBits::B32, base, idx, 8, 4, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 1)
        return Result::Error;

    const MicroInstr* loadInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::LoadRegMem);
    if (!loadInst)
        return Result::Error;

    const MicroInstrOperand* ops = loadInst->ops(builder.operands());
    if (!ops || ops[0].reg != dst || ops[1].reg != base || ops[2].opBits != MicroOpBits::B32 || ops[3].valueU64 != 28)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_FoldsAddressBaseIntoAmcStore)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg idx  = MicroReg::virtualIntReg(2);
    constexpr MicroReg addr = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(base, ApInt(0x6000, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(idx, base, 0, MicroOpBits::B64);
    builder.emitLoadAddressRegMem(addr, base, 16, MicroOpBits::B64);
    builder.emitLoadAmcMemImm(addr, idx, 4, 8, MicroOpBits::B64, ApInt(9, 64), MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    const MicroInstr* storeInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::LoadAmcMemImm);
    if (!storeInst)
        return Result::Error;

    const MicroInstrOperand* ops = storeInst->ops(builder.operands());
    if (!ops || ops[0].reg != base || ops[1].reg != idx || ops[6].valueU64 != 24 || ops[7].valueU64 != 9)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_FoldsAmcAddressIntoStore)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg idx  = MicroReg::virtualIntReg(2);
    constexpr MicroReg src  = MicroReg::virtualIntReg(3);
    constexpr MicroReg addr = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(base, ApInt(0x7000, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(idx, base, 0, MicroOpBits::B64);
    builder.emitLoadRegMem(src, base, 8, MicroOpBits::B64);
    builder.emitLoadAddressAmcRegMem(addr, MicroOpBits::B64, base, idx, 4, 8, MicroOpBits::B64);
    builder.emitLoadMemReg(addr, 16, src, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcMemReg) != 1)
        return Result::Error;

    const MicroInstr* storeInst = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::LoadAmcMemReg);
    if (!storeInst)
        return Result::Error;

    const MicroInstrOperand* ops = storeInst->ops(builder.operands());
    if (!ops || ops[0].reg != base || ops[1].reg != idx || ops[2].reg != src || ops[5].valueU64 != 4 || ops[6].valueU64 != 24)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_FoldsAddressAcrossConversionChain)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg idx  = MicroReg::virtualIntReg(2);
    constexpr MicroReg src  = MicroReg::virtualIntReg(3);
    constexpr MicroReg addr = MicroReg::virtualIntReg(4);
    for (const bool redefineBase : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegImm(base, ApInt(0x7000, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(idx, ApInt(3, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(src, ApInt(5, 64), MicroOpBits::B64);
        builder.emitLoadAddressAmcRegMem(addr, MicroOpBits::B64, base, idx, 8, 0, MicroOpBits::B64);
        for (uint32_t i = 0; i < 9; ++i)
        {
            if (redefineBase && i == 4)
                builder.emitLoadRegImm(base, ApInt(0x8000, 64), MicroOpBits::B64);
            builder.emitOpBinaryRegImm(src, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        }
        builder.emitLoadMemReg(addr, 0, src, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runPreRaPeepholePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcMemReg) != (redefineBase ? 0 : 1) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != (redefineBase ? 1 : 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_FoldsAmcAddressIntoMemoryUpdate)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg idx  = MicroReg::virtualIntReg(2);
    constexpr MicroReg src  = MicroReg::virtualIntReg(3);
    constexpr MicroReg addr = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
    builder.emitLoadRegMem(idx, base, 0, MicroOpBits::B64);
    builder.emitLoadRegMem(src, base, 8, MicroOpBits::B32);
    builder.emitLoadAddressAmcRegMem(addr, MicroOpBits::B64, base, idx, 4, 8, MicroOpBits::B64);
    builder.emitOpBinaryMemReg(addr, 12, src, MicroOp::Xor, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemReg) != 0)
        return Result::Error;
    const MicroInstr* update = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::OpBinaryAmcMemReg);
    if (!update)
        return Result::Error;
    const MicroInstrOperand* ops = update->ops(builder.operands());
    if (!ops || ops[0].reg != base || ops[1].reg != idx || ops[2].reg != src || ops[3].opBits != MicroOpBits::B64 ||
        ops[4].opBits != MicroOpBits::B32 || ops[5].valueU64 != 4 || ops[6].valueU64 != 20 || ops[7].microOp != MicroOp::Xor)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_FoldsAmcAddressIntoImmediateUpdate)
{
    // Only an immediate the indexed update can encode moves into it: a wide
    // mask stays in the plain form, which legalization knows how to split.
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg idx  = MicroReg::virtualIntReg(2);
    constexpr MicroReg addr = MicroReg::virtualIntReg(3);
    struct Case
    {
        uint64_t    value;
        MicroOp     op;
        MicroOpBits bits;
        bool        folds;
    };
    for (const Case& test : {Case{1, MicroOp::Add, MicroOpBits::B64, true},
                             Case{0xFFFFFFFF, MicroOp::And, MicroOpBits::B32, true},
                             Case{0xFFFFFFFF80000000, MicroOp::And, MicroOpBits::B64, true},
                             Case{0xFFFFFFFF00000000, MicroOp::And, MicroOpBits::B64, false},
                             Case{0x80000000, MicroOp::Or, MicroOpBits::B64, false},
                             Case{3, MicroOp::ShiftLeft, MicroOpBits::B64, false}})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegMem(idx, base, 0, MicroOpBits::B64);
        builder.emitLoadAddressAmcRegMem(addr, MicroOpBits::B64, base, idx, 8, 8, MicroOpBits::B64);
        builder.emitOpBinaryMemImm(addr, 16, ApInt(test.value, 64), test.op, test.bits);
        builder.emitRet();

        SWC_RESULT(runPreRaPeepholePass(builder));

        const MicroInstr* update = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::OpBinaryAmcMemImm);
        if ((update != nullptr) != test.folds ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemImm) != (test.folds ? 0u : 1u))
            return Result::Error;
        if (!update)
            continue;
        const MicroInstrOperand* ops = update->ops(builder.operands());
        if (!ops || ops[0].reg != base || ops[1].reg != idx || ops[2].opBits != test.bits || ops[3].opBits != MicroOpBits::B64 ||
            ops[4].valueU64 != 8 || ops[5].valueU64 != 24 || ops[6].valueU64 != test.value || ops[7].microOp != test.op)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_FoldsAmcAddressIntoUnaryUpdate)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg idx  = MicroReg::virtualIntReg(2);
    constexpr MicroReg addr = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
    builder.emitLoadRegMem(idx, base, 0, MicroOpBits::B64);
    builder.emitLoadAddressAmcRegMem(addr, MicroOpBits::B64, base, idx, 4, 8, MicroOpBits::B64);
    builder.emitOpUnaryMem(addr, 4, MicroOp::BitwiseNot, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpUnaryMem) != 0)
        return Result::Error;
    const MicroInstr* update = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::OpUnaryAmcMem);
    if (!update)
        return Result::Error;
    const MicroInstrOperand* ops = update->ops(builder.operands());
    if (!ops || ops[0].reg != base || ops[1].reg != idx || ops[3].opBits != MicroOpBits::B64 || ops[4].opBits != MicroOpBits::B32 ||
        ops[5].valueU64 != 4 || ops[6].valueU64 != 12 || ops[7].microOp != MicroOp::BitwiseNot)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_KeepsTruncatedAmcAddressBeforeMemoryUpdate)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg idx  = MicroReg::virtualIntReg(2);
    constexpr MicroReg src  = MicroReg::virtualIntReg(3);
    constexpr MicroReg addr = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadAddressAmcRegMem(addr, MicroOpBits::B32, base, idx, 4, 8, MicroOpBits::B64);
    builder.emitOpBinaryMemReg(addr, 12, src, MicroOp::Xor, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemReg) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryAmcMemReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(PreRAPeephole_KeepsIndexedExchangeRegisterEffect)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg idx  = MicroReg::virtualIntReg(2);
    constexpr MicroReg src  = MicroReg::virtualIntReg(3);
    constexpr MicroReg addr = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadAddressAmcRegMem(addr, MicroOpBits::B64, base, idx, 4, 8, MicroOpBits::B64);
    builder.emitOpBinaryMemReg(addr, 12, src, MicroOp::Exchange, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runPreRaPeepholePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemReg) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryAmcMemReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
