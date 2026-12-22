#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/Passes/Pass.MemToReg.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    // `frameBase` is the register the code generator names for its locals, as
    // MachineCode::emit passes it. Without it the pass can only infer the base
    // from the scalar accesses it serves.
    Result runMemToRegPass(MicroBuilder& builder, const SymbolFunction* function = nullptr, MicroReg frameBase = MicroReg::invalid())
    {
        MicroMemToRegPass pass;
        MicroPassManager  passManager;
        passManager.addStartPass(pass);

        MicroPassContext passContext;
        passContext.callConvKind             = CallConvKind::Swag;
        passContext.sanitizerFunction        = function;
        passContext.debugStackBaseVirtualReg = frameBase;
        return builder.runPasses(passManager, nullptr, passContext);
    }

}

SWC_TEST_BEGIN(MemToReg_NoFrameSlotsIsUnchanged)
{
    constexpr MicroReg value = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegImm(value, ApInt(1, 64), MicroOpBits::B64);
    const auto load = builder.instructions().lastInstructionRef();
    builder.emitOpBinaryRegImm(value, ApInt(2, 64), MicroOp::Add, MicroOpBits::B64);
    const auto add = builder.instructions().lastInstructionRef();
    builder.emitRet();
    const auto ret = builder.instructions().lastInstructionRef();

    SWC_RESULT(runMemToRegPass(builder));

    const MicroInstr* loadInst = builder.instructions().ptr(load);
    const MicroInstr* addInst  = builder.instructions().ptr(add);
    const MicroInstr* retInst  = builder.instructions().ptr(ret);
    if (builder.instructions().count() != 3 || !loadInst || loadInst->op != MicroInstrOpcode::LoadRegImm || !addInst ||
        addInst->op != MicroInstrOpcode::OpBinaryRegImm || !retInst || retInst->op != MicroInstrOpcode::Ret)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A frame slot only ever reached as the constant-offset base of scalar
// accesses promotes to a virtual register: the immediate store becomes a
// register immediate, the load becomes a copy.
SWC_TEST_BEGIN(MemToReg_PlainSlot_Promotes)
{
    const MicroReg     sp   = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg vFb  = MicroReg::virtualIntReg(1);
    constexpr MicroReg vVal = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    builder.emitLoadAddressRegMem(vFb, sp, 0, MicroOpBits::B64);
    builder.emitLoadMemImm(vFb, 0x10, ApInt(42, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(vVal, vFb, 0x10, MicroOpBits::B64);
    builder.emitCmpRegImm(vVal, ApInt(0, 64), MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A float local zero-initialized by an immediate store still promotes: the store becomes a
// register load of the same bits, and the float reads become copies.
SWC_TEST_BEGIN(MemToReg_FloatSlotWithImmediateStore_Promotes)
{
    const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg vFb    = MicroReg::virtualIntReg(1);
    constexpr MicroReg vValue = MicroReg::virtualFloatReg(2);
    constexpr MicroReg vSum   = MicroReg::virtualFloatReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadAddressRegMem(vFb, sp, 0, MicroOpBits::B64);
    builder.emitLoadMemImm(vFb, 0x10, ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(vValue, vFb, 0x10, MicroOpBits::B64);
    builder.emitLoadRegReg(vSum, vValue, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(vSum, vValue, MicroOp::FloatAdd, MicroOpBits::B64);
    builder.emitLoadMemReg(vFb, 0x10, vSum, MicroOpBits::B64);
    builder.emitLoadRegMem(vValue, vFb, 0x10, MicroOpBits::B64);
    builder.emitLoadRegReg(MicroReg::virtualFloatReg(4), vValue, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// An immediate compared against a float slot has no float register form, so the slot stays in
// memory.
SWC_TEST_BEGIN(MemToReg_FloatSlotWithImmediateCompare_Kept)
{
    const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg vFb    = MicroReg::virtualIntReg(1);
    constexpr MicroReg vValue = MicroReg::virtualFloatReg(2);
    MicroBuilder       builder(ctx);

    builder.emitLoadAddressRegMem(vFb, sp, 0, MicroOpBits::B64);
    builder.emitLoadMemImm(vFb, 0x10, ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(vValue, vFb, 0x10, MicroOpBits::B64);
    builder.emitLoadRegReg(MicroReg::virtualFloatReg(3), vValue, MicroOpBits::B64);
    builder.emitCmpMemImm(vFb, 0x10, ApInt(0, 64), MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpMemImm) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// Outgoing argument space moves SP around a call, but locals remain at stable
// frame-base offsets. An escaped local stored in that outgoing area poisons
// only its own object; an unrelated local still promotes.
SWC_TEST_BEGIN(MemToReg_MovingStackPointerKeepsFramePromotion)
{
    SymbolFunction function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    SymbolVariable escaped(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    SymbolVariable independent(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    for (SymbolVariable* local : {&escaped, &independent})
    {
        local->setTypeRef(ctx.typeMgr().typeU64());
        local->addExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack);
        local->setCodeGenLocalSize(8);
        function.addLocalVariable(ctx, local);
    }
    escaped.setOffset(0x10);
    independent.setOffset(0x18);

    const MicroReg     sp    = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg frame = MicroReg::virtualIntReg(1);
    constexpr MicroReg addr  = MicroReg::virtualIntReg(2);
    constexpr MicroReg value = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);
    builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
    builder.emitLoadMemImm(frame, 0x10, ApInt(1, 64), MicroOpBits::B64);
    const MicroInstrRef escapedStore = builder.instructions().lastInstructionRef();
    builder.emitLoadAddressRegMem(addr, frame, 0x10, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(sp, ApInt(0x28, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadMemReg(sp, 0x20, addr, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(sp, ApInt(0x28, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadRegMem(value, frame, 0x10, MicroOpBits::B64);
    builder.emitLoadMemImm(frame, 0x18, ApInt(2, 64), MicroOpBits::B64);
    const MicroInstrRef independentStore = builder.instructions().lastInstructionRef();
    builder.emitLoadRegMem(value, frame, 0x18, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder, &function));
    if (builder.instructions().ptr(escapedStore)->op != MicroInstrOpcode::LoadMemImm)
        return Result::Error;
    if (builder.instructions().ptr(independentStore)->op != MicroInstrOpcode::LoadRegImm)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// SP-derived local addresses use the displacement at their definition, even
// after SP is restored. Captured outgoing argument addresses remain memory.
SWC_TEST_BEGIN(MemToReg_CapturedStackAddressRespectsObjectExtent)
{
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        SymbolFunction function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        SymbolVariable local(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        local.setTypeRef(ctx.typeMgr().typeU64());
        local.addExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack);
        local.setCodeGenLocalSize(16);
        // Registration lays the local out; place it afterwards.
        function.addLocalVariable(ctx, &local);
        local.setOffset(0x20);

        const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
        constexpr MicroReg addr   = MicroReg::virtualIntReg(2);
        constexpr MicroReg copy   = MicroReg::virtualIntReg(3);
        constexpr MicroReg packed = MicroReg::virtualFloatReg(1);
        constexpr MicroReg value  = MicroReg::virtualFloatReg(2);
        MicroBuilder       builder(ctx);
        builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
        builder.emitClearReg(packed, MicroOpBits::B128);
        builder.emitOpBinaryRegImm(sp, ApInt(0x40, 64), MicroOp::Subtract, MicroOpBits::B64);
        // Variants 0/1 name the local, 2 names outgoing space, 3 crosses its end.
        const uint64_t displacement = variant == 2 ? 0x20 : variant == 3 ? 0x68
                                                                         : 0x60;
        builder.emitLoadAddressRegMem(addr, sp, displacement, MicroOpBits::B64);
        builder.emitLoadRegReg(copy, addr, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(sp, ApInt(0x40, 64), MicroOp::Add, MicroOpBits::B64);
        const MicroReg base = variant == 0 ? addr : copy;
        builder.emitStoreVecMemReg(base, 0, packed, MicroOpBits::B128);
        const MicroInstrRef store = builder.instructions().lastInstructionRef();
        builder.emitLoadVecRegMem(value, base, 0, MicroOpBits::B128);
        const MicroInstrRef load = builder.instructions().lastInstructionRef();
        builder.emitRet();

        // No scalar access names the frame base here, so it must come from codegen.
        SWC_RESULT(runMemToRegPass(builder, &function, frame));
        const bool promote = variant < 2;
        if (builder.instructions().ptr(store)->op != (promote ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::StoreVecMemReg))
            return Result::Error;
        if (builder.instructions().ptr(load)->op != (promote ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::LoadVecRegMem))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Folded vector reads keep their displacement when they expose a frame object.
// The independent first local must still promote, in both addressing forms.
SWC_TEST_BEGIN(MemToReg_FoldedVectorReadKeepsSourceStores)
{
    for (const bool indexed : {false, true})
    {
        SymbolFunction function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        SymbolVariable independent(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        SymbolVariable packed(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        for (SymbolVariable* local : {&independent, &packed})
        {
            local->setTypeRef(ctx.typeMgr().typeU64());
            local->addExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack);
            local->setCodeGenLocalSize(8);
            function.addLocalVariable(ctx, local);
        }
        independent.setOffset(0);
        packed.setOffset(8);

        const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
        constexpr MicroReg value  = MicroReg::virtualIntReg(2);
        constexpr MicroReg index  = MicroReg::virtualIntReg(3);
        constexpr MicroReg source = MicroReg::virtualIntReg(4);
        constexpr MicroReg wide   = MicroReg::virtualFloatReg(1);
        MicroBuilder       builder(ctx);
        builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
        builder.emitLoadMemImm(frame, 0, ApInt(42, 64), MicroOpBits::B64);
        const MicroInstrRef independentStore = builder.instructions().lastInstructionRef();
        builder.emitLoadMemImm(frame, 8, ApInt(0xFF0503FF, 64), MicroOpBits::B64);
        const MicroInstrRef sourceStore = builder.instructions().lastInstructionRef();
        if (indexed)
        {
            // An indexed read stays inside the object its base points at.
            builder.emitLoadAddressRegMem(source, frame, 8, MicroOpBits::B64);
            builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
            builder.emitVecUnaryAmcRegMem(wide, source, index, 1, 0, MicroOpBits::B64, MicroOp::VecWidenLoU8, MicroOpBits::B128);
        }
        else
            builder.emitVecUnaryRegMem(wide, frame, 8, MicroOp::VecWidenLoU8, MicroOpBits::B128);
        builder.emitLoadRegMem(value, frame, 0, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runMemToRegPass(builder, &function, frame));
        if (builder.instructions().ptr(sourceStore)->op != MicroInstrOpcode::LoadMemImm)
            return Result::Error;
        if (builder.instructions().ptr(independentStore)->op != MicroInstrOpcode::LoadRegImm)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// `flags[i - 1]` folds its constant into the displacement, `[flags + i*8 - 8]`, which
// names the object before `flags`. The read still reaches `flags`, whose store stays.
SWC_TEST_BEGIN(MemToReg_IndexedReadKeepsBaseObjectStores)
{
    SymbolFunction function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    SymbolVariable independent(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    SymbolVariable flags(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    for (SymbolVariable* local : {&independent, &flags})
    {
        local->setTypeRef(ctx.typeMgr().typeU64());
        local->addExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack);
        local->setCodeGenLocalSize(8);
        function.addLocalVariable(ctx, local);
    }
    independent.setOffset(0);
    flags.setOffset(16);

    const MicroReg     sp      = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg frame   = MicroReg::virtualIntReg(1);
    constexpr MicroReg value   = MicroReg::virtualIntReg(2);
    constexpr MicroReg index   = MicroReg::virtualIntReg(3);
    constexpr MicroReg element = MicroReg::virtualIntReg(4);
    constexpr MicroReg array   = MicroReg::virtualIntReg(5);
    constexpr MicroReg first   = MicroReg::virtualIntReg(6);
    MicroBuilder       builder(ctx);
    builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
    builder.emitLoadMemImm(frame, 0, ApInt(42, 64), MicroOpBits::B64);
    const MicroInstrRef independentStore = builder.instructions().lastInstructionRef();
    builder.emitLoadMemImm(frame, 16, ApInt(7, 64), MicroOpBits::B64);
    const MicroInstrRef flagsStore = builder.instructions().lastInstructionRef();
    builder.emitLoadAddressRegMem(array, frame, 16, MicroOpBits::B64);
    builder.emitLoadRegImm(index, ApInt(1, 64), MicroOpBits::B64);
    builder.emitLoadAmcRegMem(element, MicroOpBits::B64, array, index, 8, static_cast<uint64_t>(-8), MicroOpBits::B64);
    builder.emitLoadRegMem(value, frame, 0, MicroOpBits::B64);
    builder.emitLoadRegMem(first, frame, 16, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder, &function, frame));
    if (builder.instructions().ptr(flagsStore)->op != MicroInstrOpcode::LoadMemImm)
        return Result::Error;
    if (builder.instructions().ptr(independentStore)->op != MicroInstrOpcode::LoadRegImm)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MemToReg_MixedSlotsKeepDistinctFreshRegisters)
{
    const MicroReg     sp    = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg frame = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);
    builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
    std::array<MicroInstrRef, 4> stores;
    std::array<MicroInstrRef, 4> loads;
    std::array<MicroReg, 4>      sources;
    for (uint32_t slot = 0; slot < stores.size(); ++slot)
    {
        const bool isFloat = slot % 2 != 0;
        sources[slot]      = isFloat ? MicroReg::virtualFloatReg(slot + 1) : MicroReg::virtualIntReg(slot + 2);
        builder.emitClearReg(sources[slot], MicroOpBits::B64);
        builder.emitLoadMemReg(frame, 0x10 + slot * 16, sources[slot], MicroOpBits::B64);
        stores[slot]   = builder.instructions().lastInstructionRef();
        const auto dst = isFloat ? MicroReg::virtualFloatReg(slot + 10) : MicroReg::virtualIntReg(slot + 10);
        builder.emitLoadRegMem(dst, frame, 0x10 + slot * 16, MicroOpBits::B64);
        loads[slot] = builder.instructions().lastInstructionRef();
    }
    // The register maxima are in the suffix, after all accesses to all slots.
    builder.emitLoadRegReg(MicroReg::virtualIntReg(1000), sources[0], MicroOpBits::B64);
    builder.emitLoadRegReg(MicroReg::virtualFloatReg(2000), sources[1], MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder));
    std::unordered_set<MicroReg> promoted;
    for (uint32_t slot = 0; slot < stores.size(); ++slot)
    {
        const auto* store = builder.instructions().ptr(stores[slot]);
        const auto* load  = builder.instructions().ptr(loads[slot]);
        if (store->op != MicroInstrOpcode::LoadRegReg || load->op != MicroInstrOpcode::LoadRegReg)
            return Result::Error;
        const auto* storeOps = store->ops(builder.operands());
        const auto* loadOps  = load->ops(builder.operands());
        const auto  reg      = storeOps[0].reg;
        if (storeOps[1].reg != sources[slot] || loadOps[1].reg != reg || !promoted.insert(reg).second)
            return Result::Error;
        if (slot % 2 != 0)
        {
            if (!reg.isVirtualFloat() || reg.index() < 2001 || reg.index() > 2002)
                return Result::Error;
        }
        else if (!reg.isVirtualInt() || reg.index() < 1001 || reg.index() > 1002)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// F-028: an address register minted by `lea ar, [fb + off]` and then redefined
// by plain arithmetic no longer points at its recorded offset, so nothing may
// resolve through it. Without local-variable extents (none here) the whole
// function must bail: every access stays a memory access, in particular the
// unrelated slot at fb+0x30 whose promotion would otherwise swallow the store
// that goes through the moved pointer. The pass disqualifies the register in
// its collection pass, upstream of the extent information, so the same holds
// when extents allow per-variable poisoning.
SWC_TEST_BEGIN(MemToReg_RedefinedAddressRegister_BailsFunction)
{
    const MicroReg     sp   = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg vFb  = MicroReg::virtualIntReg(1);
    constexpr MicroReg vAr  = MicroReg::virtualIntReg(2);
    constexpr MicroReg vIdx = MicroReg::virtualIntReg(3);
    constexpr MicroReg vVal = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadAddressRegMem(vFb, sp, 0, MicroOpBits::B64);
    builder.emitLoadAddressRegMem(vAr, vFb, 0x10, MicroOpBits::B64);
    builder.emitLoadMemImm(vAr, 0, ApInt(7, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(vIdx, ApInt(8, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(vAr, vIdx, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemImm(vAr, 0x20, ApInt(9, 64), MicroOpBits::B64);
    builder.emitLoadMemImm(vFb, 0x30, ApInt(1, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(vVal, vFb, 0x30, MicroOpBits::B64);
    builder.emitCmpRegImm(vVal, ApInt(0, 64), MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) != 3)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 1)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// For many slots, promotion overlap checks probe only the bounded range of offsets that can
// overlap. A 32-byte access beginning 31 bytes before the candidate must still block it.
SWC_TEST_BEGIN(MemToReg_BoundedPromotionOverlapProbeFindsWideAccess)
{
    const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
    constexpr MicroReg value  = MicroReg::virtualIntReg(2);
    constexpr MicroReg packed = MicroReg::virtualFloatReg(1);
    constexpr uint64_t start  = 0x100;
    MicroBuilder       builder(ctx);
    builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
    builder.emitLoadVecRegMem(packed, frame, start - 31, MicroOpBits::B256);
    builder.emitLoadRegImm(value, ApInt(42, 64), MicroOpBits::B64);
    builder.emitLoadMemReg(frame, start, value, MicroOpBits::B64);
    const MicroInstrRef candidateStore = builder.instructions().lastInstructionRef();
    builder.emitLoadRegMem(value, frame, start, MicroOpBits::B64);

    for (uint64_t index = 0; index < 64; ++index)
        builder.emitLoadRegMem(value, frame, 0x1000 + index * 64, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder));
    if (builder.instructions().ptr(candidateStore)->op != MicroInstrOpcode::LoadMemReg)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MemToReg_UnwrittenWideAccess_BlocksOverlapButNotAdjacentSlot)
{
    const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
    constexpr MicroReg value  = MicroReg::virtualIntReg(2);
    constexpr MicroReg packed = MicroReg::virtualFloatReg(1);
    MicroBuilder       builder(ctx);
    builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
    builder.emitLoadRegMem(value, frame, 0x20, MicroOpBits::B8);
    builder.emitLoadVecRegMem(packed, frame, 0x20, MicroOpBits::B128);
    builder.emitLoadRegMem(value, frame, 0x20, MicroOpBits::B8);
    builder.emitLoadMemImm(frame, 0x28, ApInt(7, 64), MicroOpBits::B64);
    const MicroInstrRef overlappingStore = builder.instructions().lastInstructionRef();
    builder.emitLoadRegMem(value, frame, 0x28, MicroOpBits::B64);
    builder.emitLoadMemImm(frame, 0x30, ApInt(9, 64), MicroOpBits::B64);
    const MicroInstrRef adjacentStore = builder.instructions().lastInstructionRef();
    builder.emitLoadRegMem(value, frame, 0x30, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder));
    if (builder.instructions().ptr(overlappingStore)->op != MicroInstrOpcode::LoadMemImm)
        return Result::Error;
    if (builder.instructions().ptr(adjacentStore)->op != MicroInstrOpcode::LoadRegImm)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MemToReg_WrappingWideAccess_KeepsNarrowOverlap)
{
    const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
    constexpr MicroReg value  = MicroReg::virtualIntReg(2);
    constexpr MicroReg packed = MicroReg::virtualFloatReg(1);
    constexpr uint64_t start  = std::numeric_limits<uint64_t>::max() - 7;
    MicroBuilder       builder(ctx);
    builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
    builder.emitLoadRegMem(value, frame, start, MicroOpBits::B32);
    builder.emitLoadVecRegMem(packed, frame, start, MicroOpBits::B128);
    builder.emitLoadMemImm(frame, start + 2, ApInt(7, 32), MicroOpBits::B32);
    const MicroInstrRef overlappingStore = builder.instructions().lastInstructionRef();
    builder.emitLoadRegMem(value, frame, start + 2, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder));
    // The widest access wraps its endpoint; the narrower one still overlaps.
    if (builder.instructions().ptr(overlappingStore)->op != MicroInstrOpcode::LoadMemImm)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MemToReg_OutgoingObjectEndingAtFrameBaseStaysInMemory)
{
    SymbolFunction function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    SymbolVariable local(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    local.setTypeRef(ctx.typeMgr().typeU64());
    local.addExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack);
    local.setCodeGenLocalSize(8);
    function.addLocalVariable(ctx, &local);
    local.setOffset(0x40);

    const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
    constexpr MicroReg addr   = MicroReg::virtualIntReg(2);
    constexpr MicroReg copy   = MicroReg::virtualIntReg(3);
    constexpr MicroReg value  = MicroReg::virtualIntReg(4);
    constexpr MicroReg vector = MicroReg::virtualFloatReg(1);
    MicroBuilder       builder(ctx);
    builder.emitLoadAddressRegMem(frame, sp, 0x18, MicroOpBits::B64);
    builder.emitLoadAddressRegMem(addr, sp, 8, MicroOpBits::B64);
    builder.emitLoadRegReg(copy, addr, MicroOpBits::B64);
    builder.emitLoadRegMem(vector, MicroReg::intReg(2), 0, MicroOpBits::B128);
    builder.emitLoadMemReg(copy, 0, vector, MicroOpBits::B128);
    const auto store = builder.instructions().lastInstructionRef();
    builder.emitLoadRegReg(MicroReg::intReg(1), addr, MicroOpBits::B64);
    builder.emitLoadMemImm(frame, 0x40, ApInt(42, 64), MicroOpBits::B64);
    const auto localStore = builder.instructions().lastInstructionRef();
    builder.emitLoadRegMem(value, frame, 0x40, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder, &function));
    if (builder.instructions().ptr(store)->op != MicroInstrOpcode::LoadMemReg ||
        builder.instructions().ptr(localStore)->op != MicroInstrOpcode::LoadRegImm)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MemToReg_WidestAccessRespectsEscapedVariableExtents)
{
    for (const bool unknownEscape : {false, true})
    {
        SymbolFunction function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        SymbolVariable boundary(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        SymbolVariable neighbor(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        boundary.setTypeRef(ctx.typeMgr().typeU64());
        neighbor.setTypeRef(ctx.typeMgr().typeU64());
        function.addLocalVariable(ctx, &boundary);
        function.addLocalVariable(ctx, &neighbor);
        boundary.addExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack);
        neighbor.addExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack);
        boundary.setOffset(unknownEscape ? 0x40 : 0x48);
        boundary.setCodeGenLocalSize(8);
        neighbor.setOffset(0x60);
        neighbor.setCodeGenLocalSize(8);

        const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
        constexpr MicroReg addr   = MicroReg::virtualIntReg(2);
        constexpr MicroReg value  = MicroReg::virtualIntReg(3);
        constexpr MicroReg packed = MicroReg::virtualFloatReg(1);
        MicroBuilder       builder(ctx);
        builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(addr, frame, unknownEscape ? 0x80 : 0x48, MicroOpBits::B64);
        builder.emitLoadRegReg(MicroReg::intReg(2), addr, MicroOpBits::B64);
        // Only the wide access reaches poisoned or unknown bytes. The narrow
        // read comes last, so a cached last endpoint would miss the rejection.
        builder.emitStoreVecMemReg(frame, 0x40, packed, MicroOpBits::B128);
        const MicroInstrRef wideStore = builder.instructions().lastInstructionRef();
        builder.emitLoadRegMem(value, frame, 0x40, MicroOpBits::B64);
        builder.emitLoadMemImm(frame, 0x60, ApInt(7, 64), MicroOpBits::B64);
        const MicroInstrRef neighborStore = builder.instructions().lastInstructionRef();
        builder.emitLoadRegMem(value, frame, 0x60, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runMemToRegPass(builder, &function));
        if (builder.instructions().ptr(wideStore)->op != MicroInstrOpcode::StoreVecMemReg)
            return Result::Error;
        if (builder.instructions().ptr(neighborStore)->op != MicroInstrOpcode::LoadRegImm)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MemToReg_ModifiedFrameAddressCanReachAnotherLocal)
{
    SymbolFunction function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    SymbolVariable first(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    SymbolVariable second(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    for (SymbolVariable* local : {&first, &second})
    {
        local->setTypeRef(ctx.typeMgr().typeU64());
        local->addExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack);
        local->setCodeGenLocalSize(8);
        function.addLocalVariable(ctx, local);
    }
    first.setOffset(0);
    second.setOffset(8);

    const MicroReg     sp    = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg frame = MicroReg::virtualIntReg(1);
    constexpr MicroReg addr  = MicroReg::virtualIntReg(2);
    constexpr MicroReg value = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);
    builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
    builder.emitLoadMemImm(frame, 8, ApInt(0, 64), MicroOpBits::B64);
    builder.emitLoadRegReg(addr, frame, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(addr, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemImm(addr, 0, ApInt(42, 64), MicroOpBits::B64);
    const MicroInstrRef store = builder.instructions().lastInstructionRef();
    builder.emitLoadRegMem(value, frame, 8, MicroOpBits::B64);
    const MicroInstrRef load = builder.instructions().lastInstructionRef();
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder, &function));
    const MicroInstr* stored = builder.instructions().ptr(store);
    const MicroInstr* loaded = builder.instructions().ptr(load);
    if (stored->op != MicroInstrOpcode::LoadRegImm || loaded->op != MicroInstrOpcode::LoadRegReg)
        return Result::Error;
    if (stored->ops(builder.operands())[0].reg != loaded->ops(builder.operands())[1].reg)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MemToReg_AddressCopiesKeepLaneReadsPrivate)
{
    for (uint32_t variant = 0; variant < 8; ++variant)
    {
        const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
        constexpr MicroReg addr   = MicroReg::virtualIntReg(2);
        constexpr MicroReg copy   = MicroReg::virtualIntReg(3);
        constexpr MicroReg second = MicroReg::virtualIntReg(4);
        constexpr MicroReg value  = MicroReg::virtualIntReg(5);
        constexpr MicroReg vector = MicroReg::virtualFloatReg(1);
        MicroBuilder       builder(ctx);
        builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(vector, MicroReg::intReg(2), 0, MicroOpBits::B128);
        builder.emitLoadMemReg(frame, 0x20, vector, MicroOpBits::B128);
        const auto store = builder.instructions().lastInstructionRef();
        builder.emitLoadAddressRegMem(addr, frame, 0x20, MicroOpBits::B64);
        if (variant == 2)
            builder.emitLoadRegImm(addr, ApInt(0, 64), MicroOpBits::B64);
        if (variant == 3)
            builder.placeLabel(builder.createLabel());
        builder.emitLoadRegReg(copy, addr, variant == 4 ? MicroOpBits::B32 : MicroOpBits::B64);
        if (variant == 5)
            builder.emitLoadRegImm(copy, ApInt(0, 64), MicroOpBits::B64);
        if (variant == 6)
            builder.emitLoadMemReg(MicroReg::intReg(7), 0, copy, MicroOpBits::B64);
        if (variant == 7)
            builder.emitLoadRegReg(MicroReg::intReg(1), copy, MicroOpBits::B64);
        if (variant == 1)
            builder.emitLoadRegReg(second, copy, MicroOpBits::B64);
        builder.emitLoadRegMem(value, variant == 1 ? second : copy, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(value, frame, 0x28, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runMemToRegPass(builder));
        // A block boundary between the address and its copy (variant 3) does not hide the
        // address: its one definition holds the same frame address wherever it is read.
        const bool promoted = builder.instructions().ptr(store)->op == MicroInstrOpcode::LoadRegReg;
        if (promoted != (variant < 2 || variant == 3))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MemToReg_SplitZeroFillUsesFrameRelativeOffsets)
{
    const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
    constexpr MicroReg addr   = MicroReg::virtualIntReg(2);
    constexpr MicroReg copy   = MicroReg::virtualIntReg(3);
    constexpr MicroReg value  = MicroReg::virtualIntReg(4);
    constexpr MicroReg vector = MicroReg::virtualFloatReg(1);
    MicroBuilder       builder(ctx);
    builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
    builder.emitLoadAddressRegMem(addr, frame, 0x20, MicroOpBits::B64);
    builder.emitLoadRegReg(copy, addr, MicroOpBits::B64);
    builder.emitClearReg(vector, MicroOpBits::B128);
    builder.emitLoadMemReg(copy, 0, vector, MicroOpBits::B128);
    builder.emitLoadRegMem(value, frame, 0x20, MicroOpBits::B64);
    builder.emitLoadRegMem(value, frame, 0x28, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder));
    uint32_t stores = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::LoadMemImm)
            continue;
        const auto* ops = inst.ops(builder.operands());
        if (ops[0].reg != frame || ops[1].opBits != MicroOpBits::B64 ||
            (ops[2].valueU64 != 0x20 && ops[2].valueU64 != 0x28) || ops[3].valueU64 != 0)
            return Result::Error;
        ++stores;
    }
    return stores == 2 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MemToReg_VectorLaneReadsFollowEveryWrite)
{
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
        constexpr MicroReg value  = MicroReg::virtualIntReg(2);
        constexpr MicroReg vector = MicroReg::virtualFloatReg(1);
        constexpr MicroReg whole  = MicroReg::virtualFloatReg(2);
        MicroBuilder       builder(ctx);
        builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(vector, MicroReg::intReg(2), 0, MicroOpBits::B128);
        std::array<MicroInstrRef, 2> stores;
        std::array<MicroInstrRef, 2> reads;
        for (uint32_t update = 0; update < 2; ++update)
        {
            builder.emitStoreVecMemReg(frame, 0x20, vector, MicroOpBits::B128);
            stores[update] = builder.instructions().lastInstructionRef();
            builder.placeLabel(builder.createLabel());
            if (variant == 2)
                builder.emitLoadMemImm(frame, 0x2C, ApInt(7, 32), MicroOpBits::B32);
            const MicroOpBits bits   = variant == 1 ? MicroOpBits::B64 : MicroOpBits::B32;
            const uint64_t    offset = variant == 1 ? 0x28 : variant == 3 ? 0x2A
                                                                          : 0x2C;
            builder.emitLoadRegMem(value, frame, offset, bits);
            reads[update] = builder.instructions().lastInstructionRef();
            builder.emitLoadVecRegMem(whole, frame, 0x20, MicroOpBits::B128);
        }
        builder.emitRet();
        SWC_RESULT(runMemToRegPass(builder));
        for (uint32_t update = 0; update < 2; ++update)
        {
            const bool promote = variant < 2;
            if (builder.instructions().ptr(stores[update])->op != (promote ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::StoreVecMemReg))
                return Result::Error;
            if (builder.instructions().ptr(reads[update])->op != (promote ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::LoadRegMem))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A vector spilled once and read back lane by lane stays in a register: each lane comes out
// with a shuffle to lane zero and one move, and no frame access remains.
// General promotion also carries the vector across a label.
SWC_TEST_BEGIN(MemToReg_VectorReadByLanesSplits)
{
    for (const bool separated : {false, true})
    {
        const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg vFb    = MicroReg::virtualIntReg(1);
        constexpr MicroReg lane0  = MicroReg::virtualIntReg(2);
        constexpr MicroReg lane1  = MicroReg::virtualIntReg(3);
        constexpr MicroReg lane3  = MicroReg::virtualIntReg(4);
        constexpr MicroReg high   = MicroReg::virtualIntReg(5);
        constexpr MicroReg vector = MicroReg::virtualFloatReg(1);
        MicroBuilder       builder(ctx);
        const auto         label = builder.createLabel();

        builder.emitLoadAddressRegMem(vFb, sp, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(vector, MicroReg::intReg(2), 0, MicroOpBits::B128);
        builder.emitLoadMemReg(vFb, 0x20, vector, MicroOpBits::B128);
        if (separated)
            builder.placeLabel(label);
        builder.emitLoadRegMem(lane0, vFb, 0x20, MicroOpBits::B32);
        builder.emitLoadRegMem(lane1, vFb, 0x24, MicroOpBits::B32);
        builder.emitLoadRegMem(lane3, vFb, 0x2C, MicroOpBits::B32);
        builder.emitLoadRegMem(high, vFb, 0x28, MicroOpBits::B64);
        builder.emitLoadMemReg(MicroReg::intReg(3), 0, lane0, MicroOpBits::B32);
        builder.emitLoadMemReg(MicroReg::intReg(3), 4, lane1, MicroOpBits::B32);
        builder.emitLoadMemReg(MicroReg::intReg(3), 8, lane3, MicroOpBits::B32);
        builder.emitLoadMemReg(MicroReg::intReg(3), 16, high, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runMemToRegPass(builder));

        // The source load stays; the four lane reads through the frame go.
        const uint32_t frameLoads = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) - 1;
        const uint32_t shuffles   = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::VecShuffleRegRegImm);
        if (frameLoads != 0 || shuffles != 3)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// The float fields of a record copied as one vector are read from that vector: a load, an
// arithmetic operand, and a three-operand one. A field another store writes keeps the slot.
SWC_TEST_BEGIN(MemToReg_VectorReadByFloatLanesSplits)
{
    for (uint32_t variant = 0; variant < 3; ++variant)
    {
        const bool         wide   = variant == 1;
        const MicroOpBits  bits   = wide ? MicroOpBits::B64 : MicroOpBits::B32;
        const uint32_t     bytes  = wide ? 8 : 4;
        const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
        constexpr MicroReg vector = MicroReg::virtualFloatReg(1);
        constexpr MicroReg first  = MicroReg::virtualFloatReg(2);
        constexpr MicroReg second = MicroReg::virtualFloatReg(3);
        MicroBuilder       builder(ctx);
        builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(vector, MicroReg::intReg(2), 0, MicroOpBits::B128);
        builder.emitLoadMemReg(frame, 0x20, vector, MicroOpBits::B128);
        if (variant == 2)
            builder.emitLoadMemImm(frame, 0x24, ApInt(7, 32), MicroOpBits::B32);
        builder.emitLoadRegMem(first, frame, 0x20, bits);
        builder.emitOpBinaryRegMem(first, frame, 0x20 + bytes, MicroOp::FloatMultiply, bits);
        builder.emitOpBinaryRegRegMem(second, first, frame, 0x30 - bytes, MicroOp::FloatAdd, bits);
        builder.emitLoadMemReg(MicroReg::intReg(3), 0, second, bits);
        builder.emitRet();

        SWC_RESULT(runMemToRegPass(builder));

        const uint32_t frameReads = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegMem) + Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegRegMem);
        if (frameReads != (variant == 2 ? 2u : 0u))
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MemToReg_WideVectorHalvesUseStoredValue)
{
    enum class SlotCase
    {
        Private,
        PartialWrite,
        Escaped,
    };

    for (const SlotCase slotCase : {SlotCase::Private, SlotCase::PartialWrite, SlotCase::Escaped})
    {
        const MicroReg     sp      = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg frame   = MicroReg::virtualIntReg(1);
        constexpr MicroReg address = MicroReg::virtualIntReg(2);
        constexpr MicroReg source  = MicroReg::virtualFloatReg(1);
        constexpr MicroReg low     = MicroReg::virtualFloatReg(2);
        constexpr MicroReg sum     = MicroReg::virtualFloatReg(3);
        constexpr MicroReg input   = MicroReg::intReg(2);
        constexpr MicroReg output  = MicroReg::intReg(3);
        MicroBuilder       builder(ctx);

        builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
        builder.emitLoadVecRegMem(source, input, 0, MicroOpBits::B256);
        builder.emitStoreVecMemReg(frame, 0x20, source, MicroOpBits::B256);
        const auto storeRef = builder.instructions().lastInstructionRef();
        builder.emitLoadVecRegMem(source, input, 32, MicroOpBits::B256);
        const auto redefineRef = builder.instructions().lastInstructionRef();
        if (slotCase == SlotCase::PartialWrite)
            builder.emitStoreVecMemReg(frame, 0x30, source, MicroOpBits::B128);
        if (slotCase == SlotCase::Escaped)
        {
            builder.emitLoadAddressRegMem(address, frame, 0x20, MicroOpBits::B64);
            builder.emitLoadMemReg(output, 0, address, MicroOpBits::B64);
        }
        builder.emitLoadVecRegMem(low, frame, 0x20, MicroOpBits::B128);
        const auto lowRef = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegRegMem(sum, source, frame, 0x30, MicroOp::VecAdd32, MicroOpBits::B128);
        const auto sumRef = builder.instructions().lastInstructionRef();
        builder.emitStoreVecMemReg(output, 0, low, MicroOpBits::B128);
        builder.emitStoreVecMemReg(output, 16, sum, MicroOpBits::B128);
        builder.emitRet();

        SWC_RESULT(runMemToRegPass(builder, nullptr, frame));
        const auto&       storage = builder.instructions();
        const MicroInstr& store   = *storage.ptr(storeRef);
        const MicroInstr& lowRead = *storage.ptr(lowRef);
        const MicroInstr& sumRead = *storage.ptr(sumRef);
        if (slotCase != SlotCase::Private)
        {
            if (store.op != MicroInstrOpcode::StoreVecMemReg || lowRead.op != MicroInstrOpcode::LoadVecRegMem || sumRead.op != MicroInstrOpcode::OpBinaryRegRegMem)
                return Result::Error;
            continue;
        }

        if (store.op != MicroInstrOpcode::LoadRegReg || lowRead.op != MicroInstrOpcode::OpBinaryRegRegReg || sumRead.op != MicroInstrOpcode::OpBinaryRegRegReg)
            return Result::Error;
        const auto&              operands   = builder.operands();
        const MicroInstrOperand* copyOps    = store.ops(operands);
        const MicroReg           snapshot   = copyOps[0].reg;
        const auto               permuteRef = storage.findNextInstructionRef(storeRef);
        const MicroInstr&        permute    = *storage.ptr(permuteRef);
        const MicroInstrOperand* permuteOps = permute.ops(operands);
        if (snapshot == source || copyOps[1].reg != source || copyOps[2].opBits != MicroOpBits::B256 ||
            permute.op != MicroInstrOpcode::OpTernaryRegRegRegImm || storage.findNextInstructionRef(permuteRef) != redefineRef)
            return Result::Error;
        if (permuteOps[1].reg != snapshot || permuteOps[2].reg != snapshot || permuteOps[3].opBits != MicroOpBits::B256 ||
            permuteOps[4].microOp != MicroOp::VecPermute128 || permuteOps[5].valueU64 != 0x81)
            return Result::Error;
        const MicroInstrOperand* lowOps = lowRead.ops(operands);
        const MicroInstrOperand* sumOps = sumRead.ops(operands);
        if (lowOps[1].reg != snapshot || lowOps[2].reg != snapshot || lowOps[3].opBits != MicroOpBits::B128 || lowOps[4].microOp != MicroOp::VecAnd ||
            sumOps[1].reg != source || sumOps[2].reg != permuteOps[0].reg || sumOps[3].opBits != MicroOpBits::B128)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // One 32-byte local at 0x20, the tile the dead-fill tests clear and overwrite.
    struct TileFunction
    {
        SymbolFunction function{nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero};
        SymbolVariable tile{nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero};

        explicit TileFunction(TaskContext& ctx)
        {
            tile.setTypeRef(ctx.typeMgr().typeU64());
            tile.addExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack);
            tile.setCodeGenLocalSize(32);
            function.addLocalVariable(ctx, &tile);
            tile.setOffset(0x20);
        }
    };

    enum class TileCase : uint8_t
    {
        Overwritten,
        PartialOverwrite,
        ReadBeforeOverwrite,
        EscapeBeforeForeignRead,
        NotOnEntryLine,
        EscapeOnPreviousIteration,
        EscapeOnSeparateBranches,
        GlobalCopyInLoop,
        ConstantCopyInLoop,
        PointerConstantInLoop,
    };

    // Clears the tile with two vector stores, loads a row through a pointer the
    // frame analysis does not track, writes the tile's rows through its
    // address, then hands that address out. Returns the number of fill stores
    // left.
    Result runTileCase(TaskContext& ctx, const TileCase tileCase, uint32_t& outFillStores)
    {
        TileFunction       fn(ctx);
        const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
        constexpr MicroReg rows   = MicroReg::virtualIntReg(2);
        constexpr MicroReg source = MicroReg::virtualIntReg(3);
        constexpr MicroReg peek   = MicroReg::virtualIntReg(4);
        constexpr MicroReg zero   = MicroReg::virtualFloatReg(1);
        constexpr MicroReg row    = MicroReg::virtualFloatReg(2);
        MicroBuilder       builder(ctx);

        builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
        builder.emitLoadRegReg(source, MicroReg::intReg(2), MicroOpBits::B64);
        const bool relocatedRead = tileCase == TileCase::GlobalCopyInLoop ||
                                   tileCase == TileCase::ConstantCopyInLoop ||
                                   tileCase == TileCase::PointerConstantInLoop;
        const MicroLabelRef loop = builder.createLabel();
        if (tileCase == TileCase::EscapeOnSeparateBranches)
        {
            builder.emitCmpRegImm(source, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, loop);
            builder.emitLoadAddressRegMem(rows, frame, 0x20, MicroOpBits::B64);
            builder.emitLoadRegReg(MicroReg::intReg(1), rows, MicroOpBits::B64);
            builder.emitRet();
        }
        if (tileCase == TileCase::NotOnEntryLine || tileCase == TileCase::EscapeOnPreviousIteration ||
            tileCase == TileCase::EscapeOnSeparateBranches || relocatedRead)
            builder.placeLabel(loop);
        builder.emitClearReg(zero, MicroOpBits::B128);
        builder.emitStoreVecMemReg(frame, 0x20, zero, MicroOpBits::B128);
        builder.emitStoreVecMemReg(frame, 0x30, zero, MicroOpBits::B128);
        builder.emitLoadAddressRegMem(rows, frame, 0x20, MicroOpBits::B64);
        if (tileCase == TileCase::ReadBeforeOverwrite)
            builder.emitLoadRegMem(peek, frame, 0x34, MicroOpBits::B32);
        if (tileCase == TileCase::EscapeBeforeForeignRead)
            builder.emitLoadRegReg(MicroReg::intReg(1), rows, MicroOpBits::B64);
        if (relocatedRead)
            builder.emitLoadRegMem(row, MicroReg::instructionPointer(), 0, MicroOpBits::B128);
        else
            builder.emitLoadVecRegMem(row, source, 0, MicroOpBits::B128);
        if (relocatedRead)
        {
            MicroRelocation relocation;
            relocation.kind           = tileCase == TileCase::GlobalCopyInLoop ? MicroRelocation::Kind::GlobalInitAddress : MicroRelocation::Kind::ConstantAddress;
            relocation.form           = MicroRelocation::Form::Relative32;
            relocation.instructionRef = builder.instructions().findPreviousInstructionRef(MicroInstrRef::invalid());
            if (relocation.kind == MicroRelocation::Kind::ConstantAddress)
                relocation.constantRef = ConstantRef(0);
            if (tileCase == TileCase::ConstantCopyInLoop)
            {
                relocation.constantShard  = 0;
                relocation.constantOffset = 0;
            }
            builder.addRelocation(relocation);
        }
        builder.emitStoreVecMemReg(rows, 0, row, MicroOpBits::B128);
        if (tileCase == TileCase::PartialOverwrite)
            builder.emitLoadMemReg(rows, 0x10, source, MicroOpBits::B64);
        else
            builder.emitStoreVecMemReg(rows, 0x10, row, MicroOpBits::B128);
        if (tileCase != TileCase::EscapeBeforeForeignRead)
            builder.emitLoadRegReg(MicroReg::intReg(1), rows, MicroOpBits::B64);
        if (tileCase == TileCase::EscapeOnPreviousIteration || tileCase == TileCase::EscapeOnSeparateBranches || relocatedRead)
        {
            builder.emitCmpRegImm(source, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, loop);
        }
        builder.emitLoadRegMem(peek, frame, 0x38, MicroOpBits::B64);
        builder.emitLoadRegReg(MicroReg::intReg(0), peek, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runMemToRegPass(builder, &fn.function));

        outFillStores = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::StoreVecMemReg && ops && ops[1].reg == zero)
                ++outFillStores;
        }
        return Result::Continue;
    }
}

// A local cleared at its declaration and then overwritten whole, before any
// read, loses its clear - even when its address is handed out afterwards and
// a pointer the analysis cannot follow is read in between.
SWC_TEST_BEGIN(MemToReg_DeadFillIsErased)
{
    uint32_t fillStores = 0;
    SWC_RESULT(runTileCase(ctx, TileCase::Overwritten, fillStores));
    if (fillStores != 0)
        return Result::Error;
    SWC_RESULT(runTileCase(ctx, TileCase::NotOnEntryLine, fillStores));
    if (fillStores != 0)
        return Result::Error;
    SWC_RESULT(runTileCase(ctx, TileCase::GlobalCopyInLoop, fillStores));
    if (fillStores != 0)
        return Result::Error;
    SWC_RESULT(runTileCase(ctx, TileCase::ConstantCopyInLoop, fillStores));
    if (fillStores != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The clear stays wherever it may still be read: the half the second row only
// partly overwrites, a byte read before the rows are written, an address
// handed out before a foreign pointer is read, or a fill reached again after
// an earlier iteration handed out the object's address.
SWC_TEST_BEGIN(MemToReg_LiveFillIsKept)
{
    uint32_t fillStores = 0;
    SWC_RESULT(runTileCase(ctx, TileCase::PartialOverwrite, fillStores));
    if (fillStores != 1)
        return Result::Error;
    SWC_RESULT(runTileCase(ctx, TileCase::ReadBeforeOverwrite, fillStores));
    if (fillStores != 1)
        return Result::Error;
    SWC_RESULT(runTileCase(ctx, TileCase::EscapeBeforeForeignRead, fillStores));
    if (fillStores != 2)
        return Result::Error;
    SWC_RESULT(runTileCase(ctx, TileCase::EscapeOnPreviousIteration, fillStores));
    if (fillStores != 2)
        return Result::Error;
    SWC_RESULT(runTileCase(ctx, TileCase::EscapeOnSeparateBranches, fillStores));
    if (fillStores != 2)
        return Result::Error;
    SWC_RESULT(runTileCase(ctx, TileCase::PointerConstantInLoop, fillStores));
    if (fillStores != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    uint32_t countFrameAccesses(const MicroBuilder& builder, const MicroReg frame)
    {
        uint32_t count = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (!ops)
                continue;
            if ((inst.op == MicroInstrOpcode::LoadMemReg || inst.op == MicroInstrOpcode::LoadMemImm) && ops[0].reg == frame)
                ++count;
            if (inst.op == MicroInstrOpcode::LoadRegMem && ops[1].reg == frame)
                ++count;
        }
        return count;
    }

    uint32_t countBinaryImm(const MicroBuilder& builder, const MicroOp op)
    {
        uint32_t count = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops && ops[2].microOp == op)
                ++count;
        }
        return count;
    }
}

// A record returned in one register, given its zero default and then built
// field by field on two paths that each read it back whole, lives in one
// integer register: no frame access is left, no field needs clearing first
// since every one lands in bytes still zero, and the first field of each path
// is the whole word.
SWC_TEST_BEGIN(MemToReg_RecordBuiltOnEveryPathStaysInRegister)
{
    const MicroReg      sp     = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg  frame  = MicroReg::virtualIntReg(1);
    constexpr MicroReg  cond   = MicroReg::virtualIntReg(2);
    constexpr MicroReg  refIdx = MicroReg::virtualIntReg(3);
    constexpr MicroReg  mvX    = MicroReg::virtualIntReg(4);
    constexpr MicroReg  first  = MicroReg::virtualIntReg(5);
    constexpr MicroReg  second = MicroReg::virtualIntReg(6);
    MicroBuilder        builder(ctx);
    const MicroLabelRef intra = builder.createLabel();

    builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
    builder.emitLoadRegReg(cond, MicroReg::intReg(1), MicroOpBits::B64);
    builder.emitLoadRegReg(refIdx, MicroReg::intReg(2), MicroOpBits::B64);
    builder.emitLoadRegReg(mvX, MicroReg::intReg(8), MicroOpBits::B64);
    builder.emitLoadMemImm(frame, 0, ApInt(0, 64), MicroOpBits::B64);
    builder.emitCmpRegImm(cond, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, intra);
    builder.emitLoadMemImm(frame, 0, ApInt(1, 8), MicroOpBits::B8);
    builder.emitLoadMemReg(frame, 2, refIdx, MicroOpBits::B8);
    builder.emitLoadMemReg(frame, 4, mvX, MicroOpBits::B16);
    builder.emitLoadRegMem(first, frame, 0, MicroOpBits::B64);
    builder.emitLoadRegReg(MicroReg::intReg(0), first, MicroOpBits::B64);
    builder.emitRet();
    builder.placeLabel(intra);
    builder.emitLoadMemImm(frame, 0, ApInt(1, 8), MicroOpBits::B8);
    builder.emitLoadMemImm(frame, 1, ApInt(1, 8), MicroOpBits::B8);
    builder.emitLoadMemImm(frame, 2, ApInt(0xFF, 8), MicroOpBits::B8);
    builder.emitLoadRegMem(second, frame, 0, MicroOpBits::B64);
    builder.emitLoadRegReg(MicroReg::intReg(0), second, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder));

    if (countFrameAccesses(builder, frame) != 0)
        return Result::Error;
    if (countBinaryImm(builder, MicroOp::And) != 0 || countBinaryImm(builder, MicroOp::Or) != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MemToReg_RecordFieldStoreRetainsLoopByteFacts)
{
    const MicroReg     sp    = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg frame = MicroReg::virtualIntReg(1);
    constexpr MicroReg field = MicroReg::virtualIntReg(2);
    constexpr MicroReg whole = MicroReg::virtualIntReg(3);
    for (const bool withLoop : {false, true})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef head = builder.createLabel();
        builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
        builder.emitLoadRegReg(field, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadMemImm(frame, 0, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(head);
        builder.emitLoadMemReg(frame, 1, field, MicroOpBits::B8);
        if (withLoop)
        {
            builder.emitCmpRegImm(field, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, head);
        }
        builder.emitLoadRegMem(whole, frame, 0, MicroOpBits::B64);
        builder.emitLoadRegReg(MicroReg::intReg(0), whole, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runMemToRegPass(builder));

        // The first trip overwrites known-zero bytes. Later trips must clear the previous field.
        if (countFrameAccesses(builder, frame) != 0 || countBinaryImm(builder, MicroOp::And) != (withLoop ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A field stored over a word whose bytes are not known zero clears them
// first; a record whose address escapes, or whose field is stored before the
// word has a value on every path, stays in the frame.
SWC_TEST_BEGIN(MemToReg_RecordFieldStoreClearsUnknownBytes)
{
    const MicroReg     sp    = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg frame = MicroReg::virtualIntReg(1);
    constexpr MicroReg word  = MicroReg::virtualIntReg(2);
    constexpr MicroReg field = MicroReg::virtualIntReg(3);
    constexpr MicroReg whole = MicroReg::virtualIntReg(4);

    enum class Shape : uint8_t
    {
        UnknownBytes,
        Escaped,
        Undefined,
    };
    for (const Shape shape : {Shape::UnknownBytes, Shape::Escaped, Shape::Undefined})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
        builder.emitLoadRegReg(word, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(field, MicroReg::intReg(2), MicroOpBits::B64);
        if (shape != Shape::Undefined)
            builder.emitLoadMemReg(frame, 0x10, word, MicroOpBits::B64);
        if (shape == Shape::Escaped)
            builder.emitLoadRegReg(MicroReg::intReg(1), frame, MicroOpBits::B64);
        builder.emitLoadMemReg(frame, 0x12, field, MicroOpBits::B16);
        builder.emitLoadMemReg(frame, 0x14, field, MicroOpBits::B32);
        builder.emitLoadRegMem(whole, frame, 0x10, MicroOpBits::B64);
        builder.emitLoadRegReg(MicroReg::intReg(0), whole, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runMemToRegPass(builder));

        const uint32_t frameAccesses = countFrameAccesses(builder, frame);
        if (shape == Shape::UnknownBytes && (frameAccesses != 0 || countBinaryImm(builder, MicroOp::And) != 2))
            return Result::Error;
        if (shape != Shape::UnknownBytes && frameAccesses == 0)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A second LEA can move from a tracked frame address into another local.
// Promotion must retain that target's store, while unrelated locals still promote.
SWC_TEST_BEGIN(MemToReg_ChainedAddressExposesDestinationObject)
{
    for (uint32_t variant = 0; variant < 2; ++variant)
    {
        SymbolFunction function(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        SymbolVariable origin(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        SymbolVariable target(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        SymbolVariable independent(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        for (SymbolVariable* local : {&origin, &target, &independent})
        {
            local->setTypeRef(ctx.typeMgr().typeU64());
            local->addExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack);
            local->setCodeGenLocalSize(8);
            function.addLocalVariable(ctx, local);
        }
        origin.setOffset(0);
        origin.setCodeGenLocalSize(0x40);
        target.setOffset(0x40);
        independent.setOffset(0x60);

        const MicroReg     sp      = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg frame   = MicroReg::virtualIntReg(1);
        constexpr MicroReg base    = MicroReg::virtualIntReg(2);
        constexpr MicroReg address = MicroReg::virtualIntReg(3);
        constexpr MicroReg value   = MicroReg::virtualIntReg(4);
        MicroBuilder       builder(ctx);
        builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
        builder.emitLoadMemImm(frame, 0x40, ApInt(42, 64), MicroOpBits::B64);
        const MicroInstrRef targetStore = builder.instructions().lastInstructionRef();
        if (variant == 0)
            builder.emitLoadRegReg(base, frame, MicroOpBits::B64);
        else
            builder.emitLoadAddressRegMem(base, frame, 0x20, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(address, base, variant == 0 ? 0x40 : 0x20, MicroOpBits::B64);
        builder.emitLoadRegMem(value, address, 0, MicroOpBits::B64);
        builder.emitCmpRegImm(value, ApInt(42, 64), MicroOpBits::B64);
        builder.emitLoadRegMem(value, frame, 0x40, MicroOpBits::B64);
        builder.emitCmpRegImm(value, ApInt(42, 64), MicroOpBits::B64);
        builder.emitLoadMemImm(frame, 0x60, ApInt(7, 64), MicroOpBits::B64);
        const MicroInstrRef independentStore = builder.instructions().lastInstructionRef();
        builder.emitLoadRegMem(value, frame, 0x60, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runMemToRegPass(builder, &function, frame));
        if (builder.instructions().ptr(targetStore)->op != MicroInstrOpcode::LoadMemImm)
            return Result::Error;
        if (builder.instructions().ptr(independentStore)->op != MicroInstrOpcode::LoadRegImm)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A `{vector, bool}` record is cleared, given its flag, and copied in 16-byte chunks, and the
// copy is read back one byte at a time. Only the flag byte of the tail chunk is ever read, so
// each tail write narrows to that byte: the clear to a byte immediate, the copy to a byte load
// and store. The tail then promotes, and no 16-byte access to it is left to wait on the byte
// store it overlaps. A second 16-byte read of the copy keeps every byte alive.
SWC_TEST_BEGIN(MemToReg_VectorWriteNarrowsToTheBytesRead)
{
    for (const bool wholeRead : {false, true})
    {
        const MicroReg     sp    = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg frame = MicroReg::virtualIntReg(1);
        constexpr MicroReg flag  = MicroReg::virtualIntReg(2);
        constexpr MicroReg zero  = MicroReg::virtualFloatReg(1);
        constexpr MicroReg chunk = MicroReg::virtualFloatReg(2);
        constexpr MicroReg whole = MicroReg::virtualFloatReg(3);
        MicroBuilder       builder(ctx);
        builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
        builder.emitClearReg(zero, MicroOpBits::B128);
        builder.emitLoadMemReg(frame, 0x30, zero, MicroOpBits::B128);
        builder.emitLoadMemImm(frame, 0x30, ApInt(1, 8), MicroOpBits::B8);
        builder.emitLoadRegMem(chunk, frame, 0x30, MicroOpBits::B128);
        builder.emitLoadMemReg(frame, 0x50, chunk, MicroOpBits::B128);
        builder.emitLoadZeroExtendRegMem(flag, frame, 0x50, MicroOpBits::B32, MicroOpBits::B8);
        builder.emitCmpRegImm(flag, ApInt(0, 32), MicroOpBits::B32);
        if (wholeRead)
            builder.emitLoadVecRegMem(whole, frame, 0x50, MicroOpBits::B128);
        builder.emitRet();

        for (uint32_t sweep = 0; sweep < 4; ++sweep)
            SWC_RESULT(runMemToRegPass(builder));

        uint32_t wideAccesses = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if ((inst.op == MicroInstrOpcode::LoadRegMem || inst.op == MicroInstrOpcode::LoadMemReg || inst.op == MicroInstrOpcode::LoadVecRegMem) &&
                ops[2].opBits == MicroOpBits::B128)
                ++wideAccesses;
        }

        // Read whole, the chunk keeps its width where the copy put it.
        if (wholeRead)
        {
            bool wholeWrite = false;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const auto* ops = inst.ops(builder.operands());
                wholeWrite |= inst.op == MicroInstrOpcode::LoadMemReg && ops[2].opBits == MicroOpBits::B128 && ops[3].valueU64 == 0x50;
            }
            if (!wholeWrite)
                return Result::Error;
            continue;
        }

        if (wideAccesses != 0 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegMem) != 0 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) != 0 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 0)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Different low-lane widths can reuse the same vector on either branch.
SWC_TEST_BEGIN(MemToReg_MixedLowLaneReadsPreserveVectorCarrier)
{
    const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
    constexpr MicroReg flag   = MicroReg::virtualIntReg(2);
    constexpr MicroReg dword  = MicroReg::virtualIntReg(3);
    constexpr MicroReg qword  = MicroReg::virtualIntReg(4);
    constexpr MicroReg output = MicroReg::virtualIntReg(5);
    constexpr MicroReg vector = MicroReg::virtualFloatReg(1);
    MicroBuilder       builder(ctx);
    const auto         narrow = builder.createLabel();
    const auto         done   = builder.createLabel();

    builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
    builder.emitLoadRegMem(vector, output, 0, MicroOpBits::B128);
    builder.emitOpBinaryRegRegReg(vector, vector, vector, MicroOp::VecAdd8, MicroOpBits::B128);
    builder.emitLoadMemReg(frame, 0x20, vector, MicroOpBits::B128);
    const auto write = builder.instructions().lastInstructionRef();
    builder.emitCmpRegImm(flag, ApInt(8, 32), MicroOpBits::B32);
    builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, narrow);
    builder.emitLoadRegMem(qword, frame, 0x20, MicroOpBits::B64);
    const auto readQword = builder.instructions().lastInstructionRef();
    builder.emitLoadMemReg(output, 0, qword, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
    builder.placeLabel(narrow);
    builder.emitLoadRegMem(dword, frame, 0x20, MicroOpBits::B32);
    const auto readDword = builder.instructions().lastInstructionRef();
    builder.emitLoadMemReg(output, 0, dword, MicroOpBits::B32);
    builder.placeLabel(done);
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder, nullptr, frame));

    const MicroInstr* writeInst = builder.instructions().ptr(write);
    if (!writeInst || writeInst->op != MicroInstrOpcode::LoadRegReg)
        return Result::Error;
    const MicroReg carrier = writeInst->ops(builder.operands())[0].reg;
    if (!carrier.isVirtualFloat())
        return Result::Error;

    const MicroInstr* qwordInst = builder.instructions().ptr(readQword);
    const MicroInstr* dwordInst = builder.instructions().ptr(readDword);
    if (!qwordInst || !dwordInst || qwordInst->op != MicroInstrOpcode::LoadRegReg || dwordInst->op != MicroInstrOpcode::LoadRegReg)
        return Result::Error;
    const auto* qwordOps = qwordInst->ops(builder.operands());
    const auto* dwordOps = dwordInst->ops(builder.operands());
    if (qwordOps[1].reg != carrier || dwordOps[1].reg != carrier || qwordOps[2].opBits != MicroOpBits::B64 || dwordOps[2].opBits != MicroOpBits::B32)
        return Result::Error;

    return Result::Continue;
}
SWC_TEST_END()

// A 16-byte store of a computed vector whose slot is read only as a 32-bit word stores the low
// word through an integer register; the vector register stays the one the computation wrote.
SWC_TEST_BEGIN(MemToReg_VectorWriteNarrowsComputedValue)
{
    const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
    constexpr MicroReg value  = MicroReg::virtualIntReg(2);
    constexpr MicroReg vector = MicroReg::virtualFloatReg(1);
    MicroBuilder       builder(ctx);
    builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
    builder.emitLoadRegMem(vector, MicroReg::intReg(2), 0, MicroOpBits::B128);
    builder.emitOpBinaryRegRegReg(vector, vector, vector, MicroOp::VecAdd8, MicroOpBits::B128);
    builder.emitLoadMemReg(frame, 0x20, vector, MicroOpBits::B128);
    const MicroInstrRef store = builder.instructions().lastInstructionRef();
    builder.emitLoadRegMem(value, frame, 0x22, MicroOpBits::B16);
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder));

    const MicroInstr* narrowed = builder.instructions().ptr(store);
    if (!narrowed || narrowed->op != MicroInstrOpcode::LoadMemReg)
        return Result::Error;
    const auto* ops = narrowed->ops(builder.operands());
    if (ops[2].opBits != MicroOpBits::B32 || !ops[1].reg.isVirtualInt())
        return Result::Error;
    const MicroInstr* move = builder.instructions().ptr(builder.instructions().findPreviousInstructionRef(store));
    if (!move || move->op != MicroInstrOpcode::LoadRegReg || move->ops(builder.operands())[1].reg != vector)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A record assembled in the frame - a clear, then its fields - and copied whole to the
// caller's memory is stored there directly: the 16-byte load never waits on the narrow
// stores. Another read of the record keeps the copy.
SWC_TEST_BEGIN(MemToReg_RecordCopyStoresWhereTheCopyGoes)
{
    for (const bool readAgain : {false, true})
    {
        const MicroReg     sp          = CallConv::get(CallConvKind::Swag).stackPointer;
        constexpr MicroReg frame       = MicroReg::virtualIntReg(1);
        constexpr MicroReg destination = MicroReg::virtualIntReg(2);
        constexpr MicroReg field       = MicroReg::virtualIntReg(3);
        constexpr MicroReg flag        = MicroReg::virtualIntReg(4);
        constexpr MicroReg zero        = MicroReg::virtualFloatReg(1);
        constexpr MicroReg chunk       = MicroReg::virtualFloatReg(2);
        MicroBuilder       builder(ctx);
        builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
        builder.emitLoadRegReg(destination, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegMem(field, MicroReg::intReg(2), 0, MicroOpBits::B64);
        builder.emitClearReg(zero, MicroOpBits::B128);
        builder.emitLoadMemReg(frame, 0x40, zero, MicroOpBits::B128);
        builder.emitLoadMemReg(frame, 0x40, field, MicroOpBits::B64);
        builder.emitLoadMemImm(frame, 0x48, ApInt(1, 8), MicroOpBits::B8);
        if (readAgain)
            builder.emitLoadZeroExtendRegMem(flag, frame, 0x48, MicroOpBits::B32, MicroOpBits::B8);
        builder.emitLoadRegMem(chunk, frame, 0x40, MicroOpBits::B128);
        builder.emitLoadMemReg(destination, 0x10, chunk, MicroOpBits::B128);
        if (readAgain)
            builder.emitCmpRegImm(flag, ApInt(0, 32), MicroOpBits::B32);
        builder.emitRet();

        SWC_RESULT(runMemToRegPass(builder));

        uint32_t              frameAccesses = 0;
        uint32_t              wideLoads     = 0;
        SmallVector<uint64_t> destinationOffsets;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadRegMem && ops[2].opBits == MicroOpBits::B128)
                ++wideLoads;
            if ((inst.op == MicroInstrOpcode::LoadMemReg || inst.op == MicroInstrOpcode::LoadMemImm) && ops[0].reg == frame)
                ++frameAccesses;
            if (inst.op == MicroInstrOpcode::LoadMemReg && ops[0].reg == destination)
                destinationOffsets.push_back(ops[3].valueU64);
            if (inst.op == MicroInstrOpcode::LoadMemImm && ops[0].reg == destination)
                destinationOffsets.push_back(ops[2].valueU64);
        }

        if (readAgain)
        {
            if (wideLoads != 1 || destinationOffsets.size() != 1)
                return Result::Error;
            continue;
        }

        // The clear, the field and the flag, in that order, at the copy's offset.
        if (wideLoads != 0 || frameAccesses != 0 || destinationOffsets.size() != 3 || destinationOffsets[0] != 0x10 ||
            destinationOffsets[1] != 0x10 || destinationOffsets[2] != 0x18)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A local struct copied in and out whole while the body reads and writes two of its fields:
// the 16-byte copies split into one scalar copy per piece, the bytes between the fields
// included, and the next run promotes every piece.
SWC_TEST_BEGIN(MemToReg_WholeCopiesSplitIntoFieldPieces)
{
    const MicroReg     sp     = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
    constexpr MicroReg source = MicroReg::virtualIntReg(2);
    constexpr MicroReg target = MicroReg::virtualIntReg(3);
    constexpr MicroReg low    = MicroReg::virtualIntReg(4);
    constexpr MicroReg range  = MicroReg::virtualIntReg(5);
    constexpr MicroReg vecIn  = MicroReg::virtualFloatReg(1);
    constexpr MicroReg vecOut = MicroReg::virtualFloatReg(2);
    MicroBuilder       builder(ctx);
    builder.emitLoadAddressRegMem(frame, sp, 0, MicroOpBits::B64);
    builder.emitLoadRegMem(vecIn, source, 0, MicroOpBits::B128);
    builder.emitLoadMemReg(frame, 0x20, vecIn, MicroOpBits::B128);
    builder.emitLoadRegMem(low, frame, 0x20, MicroOpBits::B64);
    builder.emitLoadRegMem(range, frame, 0x28, MicroOpBits::B32);
    builder.emitOpBinaryRegImm(low, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(range, ApInt(5, 64), MicroOp::Add, MicroOpBits::B32);
    builder.emitLoadMemReg(frame, 0x20, low, MicroOpBits::B64);
    builder.emitLoadMemReg(frame, 0x28, range, MicroOpBits::B32);
    builder.emitLoadRegMem(vecOut, frame, 0x20, MicroOpBits::B128);
    builder.emitLoadMemReg(target, 0, vecOut, MicroOpBits::B128);
    builder.emitRet();

    SWC_RESULT(runMemToRegPass(builder));
    SWC_RESULT(runMemToRegPass(builder));

    uint32_t sourceLoads  = 0;
    uint32_t targetStores = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const auto* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadRegMem)
        {
            if (ops[1].reg == frame || ops[2].opBits == MicroOpBits::B128)
                return Result::Error;
            sourceLoads += ops[1].reg == source;
        }
        else if (inst.op == MicroInstrOpcode::LoadMemReg)
        {
            if (ops[0].reg == frame || ops[2].opBits == MicroOpBits::B128)
                return Result::Error;
            targetStores += ops[0].reg == target;
        }
    }

    // Eight bytes, four bytes and the four bytes of padding after them, each way.
    return sourceLoads == 3 && targetStores == 3 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
