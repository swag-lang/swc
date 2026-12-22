#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Encoder.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/Passes/Pass.InstructionCombine.Internal.h"
#include "Backend/Micro/Passes/Pass.InstructionCombine.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Support/Core/DataSegment.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    Result runInstCombinePass(MicroBuilder& builder, const bool beforeVectorizer = false)
    {
        MicroInstructionCombinePass pass;
        MicroPassManager            passManager;
        passManager.addStartPass(pass);

        MicroPassContext passContext;
        passContext.callConvKind             = CallConvKind::Swag;
        passContext.deferXorMemoryFoldForSlp = beforeVectorizer;
        return builder.runPasses(passManager, nullptr, passContext);
    }

    bool firstBinaryRegImm(const MicroBuilder& builder, MicroOp& outOp, uint64_t& outImm)
    {
        const MicroOperandStorage& operands = builder.operands();
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::OpBinaryRegImm)
                continue;
            const MicroInstrOperand* ops = inst.ops(operands);
            if (!ops)
                return false;
            outOp  = ops[2].microOp;
            outImm = ops[3].valueU64;
            return true;
        }
        return false;
    }
}

SWC_TEST_BEGIN(InstCombine_EmptyStreamIsUnchanged)
{
    MicroBuilder builder(ctx);
    SWC_RESULT(runInstCombinePass(builder));
    return builder.instructions().count() == 0 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// add v, 0  -> erased when v is dead.
SWC_TEST_BEGIN(InstCombine_Identity_AddZero_Erased)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(7, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(uint64_t{0}, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A byte immediate defines the whole register with undefined upper bits, so
// a 64-bit copy of it, such as a `u8` argument moved into its ABI register,
// becomes the immediate load itself. The destination may be physical.
SWC_TEST_BEGIN(InstCombine_NarrowImmediateCopy_LoadsTheImmediate)
{
    constexpr MicroReg source = MicroReg::virtualIntReg(1);
    constexpr MicroReg base   = MicroReg::intReg(8);
    for (const MicroReg dst : {MicroReg::virtualIntReg(2), MicroReg::intReg(9)})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegImm(source, ApInt(0x2A, 8), MicroOpBits::B8);
        builder.emitLoadRegReg(dst, source, MicroOpBits::B64);
        const MicroInstrRef copyRef = builder.instructions().lastInstructionRef();
        builder.emitLoadMemReg(base, 0, dst, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));

        const MicroInstr* copy = builder.instructions().ptr(copyRef);
        if (!copy || copy->op != MicroInstrOpcode::LoadRegImm)
            return Result::Error;
        const MicroInstrOperand* ops = copy->ops(builder.operands());
        if (ops[0].reg != dst || ops[1].opBits != MicroOpBits::B64 || ops[2].valueU64 != 0x2A)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A constant index remains foldable after a scalar memory operation has
// already absorbed its load/store pair. Dynamic and 32-bit addresses stay
// indexed because their displacement cannot be derived the same way.
SWC_TEST_BEGIN(InstCombine_ConstantIndex_FoldsIndexedMemoryOperations)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg index = MicroReg::virtualIntReg(2);
    constexpr MicroReg value = MicroReg::virtualIntReg(3);
    struct Case
    {
        MicroInstrOpcode indexed;
        MicroInstrOpcode plain;
        uint8_t          operandCount;
        uint8_t          offsetIndex;
    };
    constexpr std::array cases{
        Case{MicroInstrOpcode::CmpAmcReg, MicroInstrOpcode::CmpMemReg, 7, 3},
        Case{MicroInstrOpcode::OpBinaryRegAmcMem, MicroInstrOpcode::OpBinaryRegMem, 8, 4},
        Case{MicroInstrOpcode::OpBinaryAmcMemReg, MicroInstrOpcode::OpBinaryMemReg, 8, 4},
        Case{MicroInstrOpcode::OpBinaryAmcMemImm, MicroInstrOpcode::OpBinaryMemImm, 8, 3},
        Case{MicroInstrOpcode::OpUnaryAmcMem, MicroInstrOpcode::OpUnaryMem, 8, 3},
    };

    for (const Case& test : cases)
    {
        for (const uint32_t variant : {0u, 1u, 2u})
        {
            MicroBuilder builder(ctx);
            if (variant != 1)
                builder.emitLoadRegImm(index, ApInt(3, 64), MicroOpBits::B64);
            MicroInstrOperand ops[8]    = {};
            const bool        regResult = test.indexed == MicroInstrOpcode::OpBinaryRegAmcMem;
            ops[0].reg                  = regResult ? value : base;
            ops[1].reg                  = regResult ? base : index;
            ops[2].reg                  = regResult ? index : value;
            ops[3].opBits               = variant == 2 ? MicroOpBits::B32 : MicroOpBits::B64;
            ops[4].opBits               = MicroOpBits::B32;
            ops[5].valueU64             = 4;
            ops[6].valueU64             = 8;
            if (test.operandCount == 8)
                ops[7].microOp = MicroOp::Xor;
            if (regResult)
            {
                ops[3].opBits = MicroOpBits::B32;
                ops[4].opBits = variant == 2 ? MicroOpBits::B32 : MicroOpBits::B64;
            }
            if (test.indexed == MicroInstrOpcode::OpBinaryAmcMemImm)
            {
                ops[2].opBits   = MicroOpBits::B32;
                ops[4].valueU64 = 4;
                ops[5].valueU64 = 8;
                ops[6].setImmediateValue(ApInt(7, 32));
            }
            if (test.indexed == MicroInstrOpcode::OpUnaryAmcMem)
            {
                ops[2].reg     = MicroReg::invalid();
                ops[7].microOp = MicroOp::Add;
            }
            if (test.indexed == MicroInstrOpcode::CmpAmcReg)
                ops[6].valueU64 = 8;
            builder.emitRet();
            builder.instructions().insertDerivedBefore(builder.operands(), builder.instructions().lastInstructionRef(), test.indexed,
                                                       std::span<const MicroInstrOperand>(ops, test.operandCount));

            SWC_RESULT(runInstCombinePass(builder));
            const bool fold = variant == 0;
            if (Backend::Unittest::countOpcode(builder, test.plain) != (fold ? 1u : 0u) ||
                Backend::Unittest::countOpcode(builder, test.indexed) != (fold ? 0u : 1u))
                return Result::Error;
            if (fold)
            {
                for (const MicroInstr& result : builder.instructions().view())
                {
                    if (result.op == test.plain && result.ops(builder.operands())[test.offsetIndex].valueU64 != 20)
                        return Result::Error;
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A double read into a general register only to be moved into a vector register
// is loaded straight into the vector register: the general register and the
// cross-file move both go, and the load keeps its own instruction.
SWC_TEST_BEGIN(InstCombine_MemoryLoadFeedingFloatMove_LoadsIntoTheVectorRegister)
{
    constexpr MicroReg address = MicroReg::virtualIntReg(1);
    constexpr MicroReg value   = MicroReg::virtualIntReg(2);
    constexpr MicroReg lane    = MicroReg::virtualFloatReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(value, address, 8, MicroOpBits::B64);
    builder.emitLoadRegReg(lane, value, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(lane, lane, MicroOp::FloatAdd, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 1)
        return Result::Error;

    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::LoadRegMem)
            continue;
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (!ops || ops[0].reg != lane || ops[1].reg != address || ops[3].valueU64 != 8)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// A scalar float literal on the left of a commutative operation moves to the
// right, where the constant-pool read can become the operation's own memory
// operand. A non-commutative operation keeps its operand order.
SWC_TEST_BEGIN(InstCombine_FloatLiteralLhs_MovesToTheFoldableSide)
{
    constexpr MicroReg dst     = MicroReg::virtualFloatReg(1);
    constexpr MicroReg literal = MicroReg::virtualFloatReg(2);
    constexpr MicroReg other   = MicroReg::virtualFloatReg(3);

    for (const MicroOp op : {MicroOp::FloatMultiply, MicroOp::FloatSubtract})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegImm(literal, ApInt(0x3FE0000000000000ULL, 64), MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(dst, literal, other, op, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));

        const bool commutative = op == MicroOp::FloatMultiply;
        bool       seen        = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::OpBinaryRegRegReg)
                continue;
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (!ops)
                return Result::Error;
            const MicroReg expectedRight = commutative ? literal : other;
            const MicroReg expectedLeft  = commutative ? other : literal;
            if (ops[1].reg != expectedLeft || ops[2].reg != expectedRight)
                return Result::Error;
            seen = true;
        }
        if (!seen)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// A scalar read from immutable constant storage consumes the address relocation
// directly and advances both the host address and the native segment offset.
SWC_TEST_BEGIN(InstCombine_ConstantAddressLoad_FoldsToRip)
{
    constexpr MicroReg address = MicroReg::virtualIntReg(1);
    constexpr MicroReg value   = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    std::array source{
        std::byte{0x10},
        std::byte{0x20},
        std::byte{0x30},
        std::byte{0x40},
        std::byte{0x50},
        std::byte{0x60},
        std::byte{0x70},
        std::byte{0x80},
    };
    std::array           dims{source.size()};
    const TypeRef        arrayTypeRef = ctx.typeMgr().addType(TypeInfo::makeArray(std::span<uint64_t>{dims}, ctx.typeMgr().typeU8()));
    const ConstantRef    cstRef       = ctx.cstMgr().addConstant(ctx, ConstantValue::makeArrayBorrowed(ctx, arrayTypeRef, std::span{source.data(), source.size()}));
    const ConstantValue& constant     = ctx.cstMgr().get(cstRef);
    const uint64_t       addressValue = reinterpret_cast<uint64_t>(constant.getArray().data());

    DataSegmentRef sourceRef;
    if (!ctx.cstMgr().resolveConstantDataSegmentRef(sourceRef, cstRef, constant.getArray().data()))
        return Result::Error;

    builder.emitLoadRegPtrReloc(address, addressValue, cstRef);
    builder.emitLoadRegMem(value, address, 2, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    bool foundFoldedLoad = false;
    for (const MicroRelocation& relocation : builder.codeRelocations())
    {
        const MicroInstr* inst = builder.instructions().ptr(relocation.instructionRef);
        if (!inst || inst->op != MicroInstrOpcode::LoadRegMem)
            continue;

        const MicroInstrOperand* ops = inst->ops(builder.operands());
        if (!ops || !ops[1].reg.isInstructionPointer() || ops[3].valueU64 != 0)
            return Result::Error;
        if (relocation.kind != MicroRelocation::Kind::ConstantAddress || relocation.form != MicroRelocation::Form::Relative32)
            return Result::Error;
        if (relocation.targetAddress != addressValue + 2 || relocation.constantShard != sourceRef.shardIndex || relocation.constantOffset != sourceRef.offset + 2)
            return Result::Error;
        foundFoldedLoad = true;
    }

    return foundFoldedLoad ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_RelocatedLoad_UsesExactTargetAndLiveMemory)
{
    enum class Case
    {
        Same,
        Kind,
        Address,
        Symbol,
        Constant,
        Shard,
        Offset,
        Width,
        Store,
        Call,
        Overwritten,
        Label,
    };
    SymbolFunction firstSymbol(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    SymbolFunction secondSymbol(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
    for (const Case test : {Case::Same, Case::Kind, Case::Address, Case::Symbol, Case::Constant, Case::Shard, Case::Offset, Case::Width, Case::Store, Case::Call, Case::Overwritten, Case::Label})
        for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
        {
            constexpr MicroReg first  = MicroReg::virtualIntReg(1);
            constexpr MicroReg second = MicroReg::virtualIntReg(2);
            constexpr MicroReg base   = MicroReg::intReg(3);
            MicroBuilder       builder(ctx);
            builder.emitLoadRegMem(first, MicroReg::instructionPointer(), 0, bits);
            MicroRelocation relocation;
            const bool      constantTarget = test == Case::Constant || test == Case::Shard || test == Case::Offset;
            relocation.kind                = constantTarget ? MicroRelocation::Kind::ConstantAddress : MicroRelocation::Kind::GlobalInitAddress;
            if (constantTarget)
            {
                relocation.constantRef    = ConstantRef(0);
                relocation.constantShard  = 0;
                relocation.constantOffset = 8;
            }
            if (test == Case::Symbol)
            {
                relocation.kind         = MicroRelocation::Kind::LocalFunctionAddress;
                relocation.targetSymbol = &firstSymbol;
            }
            relocation.form           = MicroRelocation::Form::Relative32;
            relocation.targetAddress  = 8;
            relocation.instructionRef = builder.instructions().findPreviousInstructionRef(MicroInstrRef::invalid());
            builder.addRelocation(relocation);
            const MicroInstrRef firstRef = relocation.instructionRef;

            if (test == Case::Store)
                builder.emitLoadMemReg(base, 0, first, bits);
            else if (test == Case::Call)
                builder.emitCallReg(MicroReg::intReg(0), CallConvKind::Swag);
            else if (test == Case::Overwritten)
                builder.emitLoadRegImm(first, ApInt(7, 64), bits);
            else if (test == Case::Label)
                builder.placeLabel(builder.createLabel());

            builder.emitLoadRegMem(second, MicroReg::instructionPointer(), 0, test == Case::Width ? (bits == MicroOpBits::B32 ? MicroOpBits::B64 : MicroOpBits::B32) : bits);
            relocation.instructionRef     = builder.instructions().findPreviousInstructionRef(MicroInstrRef::invalid());
            const MicroInstrRef secondRef = relocation.instructionRef;
            switch (test)
            {
                case Case::Kind: relocation.kind = MicroRelocation::Kind::GlobalZeroAddress; break;
                case Case::Address: relocation.targetAddress = 16; break;
                case Case::Symbol: relocation.targetSymbol = &secondSymbol; break;
                case Case::Constant: relocation.constantRef = ConstantRef(1); break;
                case Case::Shard: relocation.constantShard = 1; break;
                case Case::Offset: relocation.constantOffset = 16; break;
                default: break;
            }
            builder.addRelocation(relocation);
            builder.emitLoadMemReg(base, 8, first, bits);
            builder.emitLoadMemReg(base, 16, second, bits);
            builder.emitRet();
            SWC_RESULT(runInstCombinePass(builder));
            const MicroInstr* folded = builder.instructions().ptr(secondRef);
            if (!folded || folded->op != (test == Case::Same ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::LoadRegMem))
                return Result::Error;
            bool firstRelocation  = false;
            bool secondRelocation = false;
            for (const MicroRelocation& current : builder.codeRelocations())
            {
                firstRelocation |= current.instructionRef == firstRef;
                secondRelocation |= current.instructionRef == secondRef;
            }
            if (!firstRelocation || secondRelocation != (test != Case::Same))
                return Result::Error;
        }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_RipGlobalStoreForwardsOnlyLiveMatchingLoad)
{
    enum class Case
    {
        Same,
        ZeroGlobal,
        Address,
        Width,
        AliasingStore,
        SourceRedefined,
        Call,
    };
    constexpr MicroReg source = MicroReg::virtualIntReg(1);
    constexpr MicroReg result = MicroReg::virtualIntReg(2);
    constexpr MicroReg base   = MicroReg::intReg(8);
    for (const Case test : {Case::Same, Case::ZeroGlobal, Case::Address, Case::Width, Case::AliasingStore, Case::SourceRedefined, Case::Call})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegImm(source, ApInt(42, 64), MicroOpBits::B64);
        builder.emitLoadMemReg(MicroReg::instructionPointer(), 0, source, MicroOpBits::B64);
        MicroRelocation storeRelocation;
        storeRelocation.kind           = MicroRelocation::Kind::GlobalInitAddress;
        storeRelocation.form           = MicroRelocation::Form::Relative32;
        storeRelocation.targetAddress  = 8;
        storeRelocation.instructionRef = builder.instructions().lastInstructionRef();
        builder.addRelocation(storeRelocation);
        const MicroInstrRef storeRef = storeRelocation.instructionRef;

        if (test == Case::AliasingStore)
            builder.emitLoadMemReg(base, 0, source, MicroOpBits::B64);
        else if (test == Case::SourceRedefined)
            builder.emitLoadRegImm(source, ApInt(7, 64), MicroOpBits::B64);
        else if (test == Case::Call)
            builder.emitCallReg(MicroReg::intReg(0), CallConvKind::Swag);

        builder.emitLoadRegMem(result, MicroReg::instructionPointer(), 0, test == Case::Width ? MicroOpBits::B32 : MicroOpBits::B64);
        MicroRelocation loadRelocation = storeRelocation;
        loadRelocation.instructionRef  = builder.instructions().lastInstructionRef();
        if (test == Case::ZeroGlobal)
            loadRelocation.kind = MicroRelocation::Kind::GlobalZeroAddress;
        else if (test == Case::Address)
            loadRelocation.targetAddress = 16;
        builder.addRelocation(loadRelocation);
        const MicroInstrRef loadRef = loadRelocation.instructionRef;
        builder.emitLoadMemReg(base, 8, result, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));
        const bool        expectedForward = test == Case::Same;
        const MicroInstr* load            = builder.instructions().ptr(loadRef);
        if (!load || load->op != (expectedForward ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::LoadRegMem))
            return Result::Error;
        if (expectedForward && load->ops(builder.operands())[1].reg != source)
            return Result::Error;
        bool storeRelocationPresent = false;
        bool loadRelocationPresent  = false;
        for (const MicroRelocation& relocation : builder.codeRelocations())
        {
            storeRelocationPresent |= relocation.instructionRef == storeRef;
            loadRelocationPresent |= relocation.instructionRef == loadRef;
        }
        if (!storeRelocationPresent || loadRelocationPresent == expectedForward)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A lane copied to a general register is stored from the vector register it came from, and
// copied back into a vector register from that register too, whenever the vector register still
// holds the value. A redefinition in between, or a copy wider than the store or the copy back,
// keeps the general register. Each case carries one of the two rewrites; the test after this one
// carries several of them at once.
SWC_TEST_BEGIN(InstCombine_LaneRoundTripThroughGeneralRegister_UsesTheVectorRegister)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg gpr  = MicroReg::virtualIntReg(2);
    constexpr MicroReg lane = MicroReg::virtualFloatReg(1);
    constexpr MicroReg back = MicroReg::virtualFloatReg(2);
    constexpr MicroReg term = MicroReg::virtualFloatReg(3);
    for (uint32_t variant = 0; variant < 6; ++variant)
    {
        const bool store      = variant % 2 == 0;
        const bool redefined  = variant == 2 || variant == 3;
        const bool wideCopy   = variant >= 4;
        const bool rewritable = variant < 2;

        MicroBuilder builder(ctx);
        builder.emitLoadRegMem(lane, base, 0, MicroOpBits::B32);
        builder.emitLoadRegReg(gpr, lane, wideCopy ? MicroOpBits::B64 : MicroOpBits::B32);
        if (redefined)
            builder.emitOpBinaryRegReg(lane, term, MicroOp::FloatAdd, MicroOpBits::B32);
        if (store)
            builder.emitLoadMemReg(base, 8, gpr, MicroOpBits::B32);
        else
        {
            builder.emitLoadRegReg(back, gpr, MicroOpBits::B32);
            builder.emitOpBinaryRegReg(back, term, MicroOp::FloatAdd, MicroOpBits::B32);
            builder.emitLoadMemReg(base, 16, back, MicroOpBits::B32);
        }
        builder.emitLoadMemReg(base, 24, lane, MicroOpBits::B32);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));

        bool storesLane = false;
        bool movesBack  = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (!ops)
                continue;
            if (inst.op == MicroInstrOpcode::LoadMemReg && ops[0].reg == base && ops[3].valueU64 == 8)
                storesLane = ops[1].reg == lane;
            if (inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg == back)
                movesBack = ops[1].reg == lane;
        }

        if ((store ? storesLane : movesBack) != rewritable)
            return Result::Error;
        // The copy back keeps its zeroed upper lanes through a clear in front of it.
        if (!store && rewritable && Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Every reader of one general-register copy of a lane takes the lane from the vector register in
// a single sweep. The rewrites share the pin on the vector register's definition, so a copy that
// debug information keeps alive for many readers is not forwarded one reader per sweep, which
// ran the pre-register-allocation loop out of sweeps in the `pixel` module.
SWC_TEST_BEGIN(InstCombine_LaneCopyReadByManyUsers_ForwardsEveryReaderInOneSweep)
{
    constexpr MicroReg base       = MicroReg::virtualIntReg(1);
    constexpr MicroReg gpr        = MicroReg::virtualIntReg(2);
    constexpr MicroReg lane       = MicroReg::virtualFloatReg(1);
    constexpr MicroReg term       = MicroReg::virtualFloatReg(2);
    constexpr uint32_t readers    = 4;
    constexpr uint32_t firstBack  = 3;
    constexpr uint32_t storeStart = 32;

    MicroBuilder builder(ctx);
    builder.emitLoadRegMem(lane, base, 0, MicroOpBits::B32);
    builder.emitLoadRegReg(gpr, lane, MicroOpBits::B32);
    for (uint32_t i = 0; i < readers; ++i)
    {
        const MicroReg back = MicroReg::virtualFloatReg(firstBack + i);
        builder.emitLoadRegReg(back, gpr, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(back, term, MicroOp::FloatAdd, MicroOpBits::B32);
        builder.emitLoadMemReg(base, storeStart + i * 4, back, MicroOpBits::B32);
    }
    for (uint32_t i = 0; i < readers; ++i)
        builder.emitLoadMemReg(base, storeStart + 64 + i * 4, gpr, MicroOpBits::B32);
    builder.emitLoadMemReg(base, 24, lane, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    uint32_t movesBackFromLane = 0;
    uint32_t storesFromLane    = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (!ops)
            continue;
        if (inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg.isVirtualFloat() && ops[0].reg != lane && ops[1].reg == lane)
            ++movesBackFromLane;
        if (inst.op == MicroInstrOpcode::LoadMemReg && ops[0].reg == base && ops[3].valueU64 >= storeStart + 64 && ops[1].reg == lane)
            ++storesFromLane;
    }

    if (movesBackFromLane != readers || storesFromLane != readers)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A 64-bit copy of a slot built by two 32-bit stores becomes two 32-bit stores of the registers
// that built it: no store forwards half of the wide load. A write to the slot between the stores
// and the copy, or a second reader of the loaded value, keeps the copy as it is.
SWC_TEST_BEGIN(InstCombine_SplitsWideCopyOfNarrowStores)
{
    constexpr MicroReg slot  = MicroReg::virtualIntReg(1);
    constexpr MicroReg dst   = MicroReg::virtualIntReg(2);
    constexpr MicroReg value = MicroReg::virtualIntReg(3);
    constexpr MicroReg other = MicroReg::virtualIntReg(4);
    constexpr MicroReg lowF  = MicroReg::virtualFloatReg(1);
    constexpr MicroReg highF = MicroReg::virtualFloatReg(2);
    for (uint32_t variant = 0; variant < 3; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadMemReg(slot, 0, lowF, MicroOpBits::B32);
        builder.emitLoadMemReg(slot, 4, highF, MicroOpBits::B32);
        builder.emitLoadRegMem(value, slot, 0, MicroOpBits::B64);
        if (variant == 1)
            builder.emitLoadMemReg(slot, 4, lowF, MicroOpBits::B32);
        builder.emitLoadMemReg(dst, 8, value, MicroOpBits::B64);
        const MicroInstrRef store = builder.instructions().lastInstructionRef();
        if (variant == 2)
            builder.emitLoadRegReg(other, value, MicroOpBits::B64);
        builder.emitRet();

        MicroSsaState ssa;
        ssa.build(builder, builder.instructions(), builder.operands(), nullptr);
        InstructionCombine::Context context;
        context.builder  = &builder;
        context.storage  = &builder.instructions();
        context.operands = &builder.operands();
        context.ssa      = &ssa;
        InstructionCombine::runStoreToLoadForwarding(context);

        bool inserted  = false;
        bool rewritten = false;
        for (const auto& action : context.actions)
        {
            if (action.ref != store || action.newOp != MicroInstrOpcode::LoadMemReg)
                continue;
            if (action.insert)
                inserted = action.ops[0].reg == dst && action.ops[1].reg == highF && action.ops[2].opBits == MicroOpBits::B32 && action.ops[3].valueU64 == 12;
            else
                rewritten = action.ops[0].reg == dst && action.ops[1].reg == lowF && action.ops[2].opBits == MicroOpBits::B32 && action.ops[3].valueU64 == 8;
        }
        if ((inserted && rewritten) != (variant == 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The same holds for a 128-bit copy of a slot four 32-bit stores built.
SWC_TEST_BEGIN(InstCombine_SplitsVectorCopyOfFourNarrowStores)
{
    constexpr MicroReg slot = MicroReg::virtualIntReg(1);
    constexpr MicroReg dst  = MicroReg::virtualIntReg(2);
    constexpr MicroReg wide = MicroReg::virtualFloatReg(9);
    for (const bool complete : {true, false})
    {
        MicroBuilder builder(ctx);
        for (uint32_t lane = 0; lane < 4; ++lane)
        {
            if (complete || lane != 3)
                builder.emitLoadMemReg(slot, lane * 4, MicroReg::virtualFloatReg(lane + 1), MicroOpBits::B32);
        }
        builder.emitLoadRegMem(wide, slot, 0, MicroOpBits::B128);
        builder.emitLoadMemReg(dst, 16, wide, MicroOpBits::B128);
        const MicroInstrRef store = builder.instructions().lastInstructionRef();
        builder.emitRet();

        MicroSsaState ssa;
        ssa.build(builder, builder.instructions(), builder.operands(), nullptr);
        InstructionCombine::Context context;
        context.builder  = &builder;
        context.storage  = &builder.instructions();
        context.operands = &builder.operands();
        context.ssa      = &ssa;
        InstructionCombine::runStoreToLoadForwarding(context);

        uint32_t laneMask = 0;
        for (const auto& action : context.actions)
        {
            if (action.ref != store || action.newOp != MicroInstrOpcode::LoadMemReg || action.ops[2].opBits != MicroOpBits::B32)
                continue;
            const uint64_t lane = (action.ops[3].valueU64 - 16) / 4;
            if (action.ops[0].reg == dst && lane < 4 && action.ops[1].reg == MicroReg::virtualFloatReg(static_cast<uint32_t>(lane) + 1))
                laneMask |= 1u << lane;
        }
        if (laneMask != (complete ? 0xFu : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_ForwardingCacheKeepsClaimedLoadsOut)
{
    constexpr MicroReg base = MicroReg::intReg(8);
    for (const bool firstClaimed : {false, true})
    {
        MicroBuilder                 builder(ctx);
        std::array<MicroInstrRef, 3> loads;
        for (uint32_t i = 0; i < loads.size(); ++i)
        {
            builder.emitLoadRegMem(MicroReg::virtualIntReg(i + 1), base, 0, MicroOpBits::B64);
            loads[i] = builder.instructions().lastInstructionRef();
        }
        builder.emitRet();

        MicroSsaState ssa;
        ssa.build(builder, builder.instructions(), builder.operands(), nullptr);
        InstructionCombine::Context context;
        context.builder  = &builder;
        context.storage  = &builder.instructions();
        context.operands = &builder.operands();
        context.ssa      = &ssa;
        // A per-instruction pattern may already own the first load when the
        // whole-function forwarding scan begins.
        if (firstClaimed && !context.claimAll({loads[0]}))
            return Result::Error;
        InstructionCombine::runStoreToLoadForwarding(context);

        if (context.actions.size() != (firstClaimed ? 1 : 2))
            return Result::Error;
        for (uint32_t i = 0; i < context.actions.size(); ++i)
        {
            const auto&    action    = context.actions[i];
            const uint32_t loadIndex = i + (firstClaimed ? 2 : 1);
            if (action.ref != loads[loadIndex] || action.newOp != MicroInstrOpcode::LoadRegReg || action.ops[0].reg != MicroReg::virtualIntReg(loadIndex + 1) || action.ops[1].reg != MicroReg::virtualIntReg(firstClaimed ? 2 : 1))
                return Result::Error;
        }
        if (context.isClaimed(loads[0]) != firstClaimed || context.isClaimed(loads[1]) == firstClaimed || !context.isClaimed(loads[2]))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_ForwardsPackedMemoryWithScalarAliasBarriers)
{
    const MicroReg base   = MicroReg::intReg(8);
    const MicroReg other  = MicroReg::intReg(9);
    const MicroReg source = MicroReg::floatReg(0);
    const MicroReg target = MicroReg::virtualFloatReg(1);
    for (uint32_t variant = 0; variant < 10; ++variant)
    {
        MicroBuilder builder(ctx);
        if (variant == 1)
            builder.emitLoadMemReg(base, 0, source, MicroOpBits::B128);
        else if (variant == 9)
            builder.emitLoadVecRegMem(source, base, 0, MicroOpBits::B128);
        else
            builder.emitStoreVecMemReg(base, 0, source, MicroOpBits::B128);
        const MicroInstrRef producer = builder.instructions().lastInstructionRef();
        if (variant == 3 || variant == 4 || variant == 6)
            builder.emitLoadMemReg(variant == 4 ? other : base, variant == 6 ? 16 : 4, MicroReg::intReg(10), MicroOpBits::B32);
        if (variant == 5)
            builder.emitClearReg(source, MicroOpBits::B128);
        if (variant == 2)
            builder.emitLoadRegMem(target, base, 0, MicroOpBits::B128);
        else
            builder.emitLoadVecRegMem(target, base, variant == 7 ? 4 : 0, MicroOpBits::B128);
        const MicroInstrRef load = builder.instructions().lastInstructionRef();
        builder.emitRet();

        MicroSsaState ssa;
        ssa.build(builder, builder.instructions(), builder.operands(), nullptr);
        InstructionCombine::Context context;
        context.builder  = &builder;
        context.storage  = &builder.instructions();
        context.operands = &builder.operands();
        context.ssa      = &ssa;
        if (variant == 8 && !context.claimAll({producer}))
            return Result::Error;
        InstructionCombine::runStoreToLoadForwarding(context);
        const bool forwards = variant <= 2 || variant == 6 || variant == 9;
        if (context.actions.size() != (forwards ? 1 : 0))
            return Result::Error;
        if (forwards && (context.actions[0].ref != load || context.actions[0].newOp != MicroInstrOpcode::LoadRegReg || context.actions[0].ops[1].reg != source))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// An indexed slot answers a later load of the same base, index, scale and
// displacement. A store between them is disjoint only when it shares the
// address shape and its bytes do not overlap; any other writer, a new index
// value, or narrow address arithmetic keeps the reload.
SWC_TEST_BEGIN(InstCombine_ForwardsIndexedSlotsWithSameAddressShape)
{
    constexpr MicroReg base   = MicroReg::intReg(8);
    constexpr MicroReg index  = MicroReg::intReg(9);
    constexpr MicroReg other  = MicroReg::intReg(10);
    constexpr MicroReg source = MicroReg::floatReg(0);
    constexpr MicroReg spare  = MicroReg::floatReg(1);
    constexpr MicroReg target = MicroReg::virtualFloatReg(1);
    for (uint32_t variant = 0; variant < 8; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadAmcMemReg(base, index, 8, 12, variant == 7 ? MicroOpBits::B32 : MicroOpBits::B64, source, MicroOpBits::B32);
        if (variant == 1 || variant == 2)
            builder.emitLoadAmcMemReg(base, index, 8, variant == 1 ? 0 : 8, MicroOpBits::B64, spare, MicroOpBits::B64);
        if (variant == 3)
            builder.emitLoadAmcMemReg(base, other, 8, 0, MicroOpBits::B64, spare, MicroOpBits::B64);
        if (variant == 4)
            builder.emitLoadMemReg(base, 0, spare, MicroOpBits::B64);
        if (variant == 6)
            builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadAmcRegMem(target, MicroOpBits::B32, base, index, variant == 5 ? 4 : 8, 12, MicroOpBits::B64);
        const MicroInstrRef load = builder.instructions().lastInstructionRef();
        builder.emitRet();

        MicroSsaState ssa;
        ssa.build(builder, builder.instructions(), builder.operands(), nullptr);
        InstructionCombine::Context context;
        context.builder  = &builder;
        context.storage  = &builder.instructions();
        context.operands = &builder.operands();
        context.ssa      = &ssa;
        InstructionCombine::runStoreToLoadForwarding(context);
        const bool forwards = variant <= 1;
        if (context.actions.size() != (forwards ? 1 : 0))
            return Result::Error;
        if (forwards && (context.actions[0].ref != load || context.actions[0].newOp != MicroInstrOpcode::LoadRegReg || context.actions[0].ops[1].reg != source ||
                         context.actions[0].ops[2].opBits != MicroOpBits::B32))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_ForwardingCacheKeepsSurvivingProducers)
{
    constexpr MicroReg base   = MicroReg::intReg(8);
    constexpr MicroReg first  = MicroReg::intReg(10);
    constexpr MicroReg second = MicroReg::intReg(11);
    for (const bool overlappingStore : {false, true})
    {
        MicroBuilder builder(ctx);
        for (uint32_t i = 0; i < 12; ++i)
            builder.emitLoadMemReg(base, i, i % 2 == 0 ? first : second, MicroOpBits::B8);
        // Cross the cache's inline capacity, then remove either alternating
        // producers or eight consecutive overlapping byte entries.
        if (overlappingStore)
            builder.emitLoadMemReg(base, 2, MicroReg::intReg(12), MicroOpBits::B64);
        else
            builder.emitClearReg(first, MicroOpBits::B64);
        std::array<MicroInstrRef, 12> loads;
        for (uint32_t i = 0; i < loads.size(); ++i)
        {
            builder.emitLoadRegMem(MicroReg::virtualIntReg(i + 1), base, i, MicroOpBits::B8);
            loads[i] = builder.instructions().lastInstructionRef();
        }
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));
        for (uint32_t i = 0; i < loads.size(); ++i)
        {
            const bool        survives = overlappingStore ? (i < 2 || i >= 10) : i % 2 != 0;
            const MicroInstr* inst     = builder.instructions().ptr(loads[i]);
            if (!inst || inst->op != (survives ? MicroInstrOpcode::LoadRegReg : MicroInstrOpcode::LoadRegMem))
                return Result::Error;
            if (survives && inst->ops(builder.operands())[1].reg != (i % 2 == 0 ? first : second))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A load into the register that already holds the slot goes away. A 32-bit
// integer register the slot was only stored from keeps its reload, which also
// clears the upper half; so does any register across a store that may alias.
SWC_TEST_BEGIN(InstCombine_ReloadIntoSameRegister_IsErased)
{
    for (const uint32_t mode : {0u, 1u, 2u, 3u})
    {
        constexpr MicroReg base    = MicroReg::virtualIntReg(1);
        constexpr MicroReg other   = MicroReg::virtualIntReg(2);
        constexpr MicroReg word    = MicroReg::virtualIntReg(3);
        constexpr MicroReg real    = MicroReg::virtualFloatReg(1);
        const bool         isFloat = mode == 0 || mode == 3;
        const MicroReg     value   = isFloat ? real : word;
        const MicroOpBits  bits    = isFloat ? MicroOpBits::B64 : MicroOpBits::B32;
        MicroBuilder       builder(ctx);
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(other, MicroReg::intReg(3), MicroOpBits::B64);
        if (isFloat)
            builder.emitLoadRegMem(value, other, 32, bits);
        else if (mode == 1)
            builder.emitLoadRegImm(value, ApInt(5, 32), bits);
        if (mode == 2)
            builder.emitLoadRegMem(value, base, 8, bits);
        else
            builder.emitLoadMemReg(base, 8, value, bits);
        builder.emitLoadMemReg(mode == 3 ? other : base, 16, base, MicroOpBits::B64);
        builder.emitLoadRegMem(value, base, 8, bits);
        builder.emitLoadMemReg(other, 0, value, bits);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));

        // Modes 0 and 2 start with one other load of the register; the reload is the second.
        const uint32_t loads = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem);
        if (loads != (mode == 3 ? 2u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Displacements are signed. A store just below the base is overwritten only by a
// store that covers it, and a load of it takes the last value stored there.
SWC_TEST_BEGIN(InstCombine_StoresBelowTheBaseKeepSignedRanges)
{
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg first   = MicroReg::virtualIntReg(2);
    constexpr MicroReg second  = MicroReg::virtualIntReg(3);
    constexpr MicroReg value   = MicroReg::virtualIntReg(4);
    const uint64_t     below8  = static_cast<uint64_t>(-8);
    const uint64_t     below12 = static_cast<uint64_t>(-12);

    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(first, MicroReg::intReg(8), MicroOpBits::B64);
        builder.emitLoadRegReg(second, MicroReg::intReg(9), MicroOpBits::B64);
        builder.emitLoadMemReg(base, below8, first, MicroOpBits::B64);
        builder.emitLoadMemReg(base, below12, second, MicroOpBits::B32);
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 2)
            return Result::Error;
    }

    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(first, MicroReg::intReg(8), MicroOpBits::B64);
        builder.emitLoadRegReg(second, MicroReg::intReg(9), MicroOpBits::B64);
        builder.emitLoadMemReg(base, below8, first, MicroOpBits::B64);
        builder.emitLoadMemReg(base, below8, second, MicroOpBits::B64);
        builder.emitLoadRegMem(value, base, below8, MicroOpBits::B64);
        const MicroInstrRef loadRef = builder.instructions().lastInstructionRef();
        builder.emitLoadMemReg(MicroReg::intReg(3), 0, value, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));
        const MicroInstr* load = builder.instructions().ptr(loadRef);
        if (!load || load->op != MicroInstrOpcode::LoadRegReg || load->ops(builder.operands())[1].reg != second)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// An immediate store is overwritten like any other, and overwrites like any other.
SWC_TEST_BEGIN(InstCombine_OverwrittenImmediateStore_IsErased)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
    builder.emitLoadMemImm(base, 8, ApInt(1, 64), MicroOpBits::B64);
    builder.emitLoadMemReg(base, 16, base, MicroOpBits::B64);
    builder.emitLoadMemImm(base, 8, ApInt(2, 64), MicroOpBits::B64);
    builder.emitLoadMemImm(base, 16, ApInt(3, 64), MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) != 2 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A volatile store is an atomic publication. A later store to the same bytes never makes it dead,
// and a plain store before it stays too, however soon it is overwritten: another thread may read
// it as soon as it sees the publication.
SWC_TEST_BEGIN(InstCombine_VolatileStore_IsNeverDeadNorCrossed)
{
    for (const bool before : {false, true})
    {
        constexpr MicroReg base   = MicroReg::virtualIntReg(1);
        constexpr MicroReg other  = MicroReg::virtualIntReg(2);
        constexpr MicroReg first  = MicroReg::virtualIntReg(3);
        constexpr MicroReg second = MicroReg::virtualIntReg(4);
        MicroBuilder       builder(ctx);
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(other, MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitLoadRegReg(first, MicroReg::intReg(8), MicroOpBits::B64);
        builder.emitLoadRegReg(second, MicroReg::intReg(9), MicroOpBits::B64);
        if (before)
        {
            builder.emitLoadMemReg(base, 8, first, MicroOpBits::B64);
            builder.emitStoreVolatileMemReg(other, 0, second, MicroOpBits::B32);
        }
        else
        {
            builder.emitStoreVolatileMemReg(base, 8, first, MicroOpBits::B64);
        }
        builder.emitLoadMemReg(base, 8, second, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));

        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::StoreVolatileMemReg) != 1 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != (before ? 2u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A store the next store to the same bytes covers whole is dead, unless
// something in between may read what it wrote.
SWC_TEST_BEGIN(InstCombine_OverwrittenStore_IsErased)
{
    for (const uint32_t mode : {0u, 1u, 2u, 3u, 4u, 5u})
    {
        SymbolFunction     callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        constexpr MicroReg base   = MicroReg::virtualIntReg(1);
        constexpr MicroReg other  = MicroReg::virtualIntReg(2);
        constexpr MicroReg first  = MicroReg::virtualIntReg(3);
        constexpr MicroReg second = MicroReg::virtualIntReg(4);
        constexpr MicroReg read   = MicroReg::virtualIntReg(5);
        MicroBuilder       builder(ctx);
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(other, MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitLoadRegReg(first, MicroReg::intReg(8), MicroOpBits::B64);
        builder.emitLoadRegReg(second, MicroReg::intReg(9), MicroOpBits::B64);
        builder.emitLoadMemReg(base, 8, first, mode == 4 ? MicroOpBits::B32 : MicroOpBits::B64);
        builder.emitLoadMemReg(other, 16, first, MicroOpBits::B64);
        if (mode == 1)
            builder.emitLoadRegMem(read, other, 0, MicroOpBits::B64);
        if (mode == 2)
            builder.emitCallLocal(&callee, CallConvKind::Swag);
        if (mode == 5)
            builder.emitLoadAmcRegMem(read, MicroOpBits::B64, other, second, 8, 0, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 8, second, mode == 3 ? MicroOpBits::B32 : MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));
        const bool erased = mode == 0 || mode == 4;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != (erased ? 2u : 3u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A wide clear is dead once later stores have written each of its bytes again, though none
// covers it whole. A byte no later store writes keeps it, and so does a read of a byte still
// holding the clear or a call before the last store. A read of a byte already written again
// sees the later store and keeps nothing.
SWC_TEST_BEGIN(InstCombine_ClearCoveredByFieldStores_IsErased)
{
    for (const uint32_t mode : {0u, 1u, 2u, 3u, 4u, 5u})
    {
        SymbolFunction     callee(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);
        constexpr MicroReg base = MicroReg::virtualIntReg(1);
        constexpr MicroReg low  = MicroReg::virtualIntReg(2);
        constexpr MicroReg high = MicroReg::virtualIntReg(3);
        constexpr MicroReg read = MicroReg::virtualIntReg(4);
        constexpr MicroReg zero = MicroReg::virtualFloatReg(1);
        MicroBuilder       builder(ctx);
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(low, MicroReg::intReg(8), MicroOpBits::B64);
        builder.emitLoadRegReg(high, MicroReg::intReg(9), MicroOpBits::B64);
        builder.emitClearReg(zero, MicroOpBits::B128);
        builder.emitLoadMemReg(base, 0, zero, MicroOpBits::B128);
        builder.emitLoadMemReg(base, 0, low, MicroOpBits::B64);
        if (mode == 2)
            builder.emitLoadRegMem(read, base, 8, MicroOpBits::B32);
        if (mode == 3)
            builder.emitLoadRegMem(read, base, 0, MicroOpBits::B32);
        if (mode == 4)
            builder.emitCallLocal(&callee, CallConvKind::Swag);
        if (mode == 5)
            builder.emitLoadMemReg(base, 8, high, MicroOpBits::B32);
        else if (mode != 1)
            builder.emitLoadMemReg(base, 8, high, MicroOpBits::B64);
        if (mode == 2 || mode == 3)
            builder.emitLoadMemReg(MicroReg::intReg(3), 0, read, MicroOpBits::B32);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));
        const bool     erased = mode == 0 || mode == 3;
        const uint32_t kept   = (mode == 1 ? 1u : 2u) + (mode == 2 || mode == 3 ? 1u : 0u) + (erased ? 0u : 1u);
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != kept)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_RipForwardingInitializesBeforeFirstMatchedRelocation)
{
    MicroBuilder builder(ctx);
    builder.emitLoadRegMem(MicroReg::virtualIntReg(10), MicroReg::intReg(8), 0, MicroOpBits::B64);
    builder.emitLoadRegMem(MicroReg::virtualIntReg(11), MicroReg::intReg(8), 0, MicroOpBits::B64);
    // Ordinary forwarding precedes the first RIP access. That access has no
    // relocation, but the snapshot must still include all later relocations.
    builder.emitLoadRegMem(MicroReg::virtualIntReg(12), MicroReg::instructionPointer(), 0, MicroOpBits::B64);
    std::array<MicroInstrRef, 3> relocated;
    for (uint32_t i = 0; i < relocated.size(); ++i)
    {
        builder.emitLoadRegMem(MicroReg::virtualIntReg(i + 1), MicroReg::instructionPointer(), 0, MicroOpBits::B64);
        relocated[i] = builder.instructions().lastInstructionRef();
        MicroRelocation relocation;
        relocation.kind           = MicroRelocation::Kind::GlobalInitAddress;
        relocation.form           = MicroRelocation::Form::Relative32;
        relocation.targetAddress  = 8;
        relocation.instructionRef = relocated[i];
        builder.addRelocation(relocation);
    }
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 3 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 3)
        return Result::Error;
    for (uint32_t i = 1; i < relocated.size(); ++i)
    {
        const MicroInstr* inst = builder.instructions().ptr(relocated[i]);
        if (!inst || inst->op != MicroInstrOpcode::LoadRegReg || inst->ops(builder.operands())[1].reg != MicroReg::virtualIntReg(1))
            return Result::Error;
    }
    if (builder.codeRelocations().size() != 1 || builder.codeRelocations()[0].instructionRef != relocated[0])
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// and v, 0  -> ClearReg.
SWC_TEST_BEGIN(InstCombine_Absorbing_AndZero_BecomesClear)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(7, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(uint64_t{0}, 64), MicroOp::And, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) == 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// or v, ~0  -> LoadRegImm v, ~0.
SWC_TEST_BEGIN(InstCombine_Absorbing_OrAllOnes_BecomesLoadImm)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(~uint64_t{0}, 64), MicroOp::Or, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The arithmetic value has one reader, but its flags have a separate reader.
SWC_TEST_BEGIN(InstCombine_Reassociate_PreservesIntermediateFlags)
{
    constexpr MicroReg value = MicroReg::virtualIntReg(1);
    constexpr MicroReg flag  = MicroReg::virtualIntReg(2);
    constexpr MicroReg base  = MicroReg::virtualIntReg(3);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegMem(value, base, 0, bits);
        builder.emitOpBinaryRegImm(value, ApInt(3, 64), MicroOp::Add, bits);
        builder.emitSetCondReg(flag, MicroCond::Overflow);
        builder.emitOpBinaryRegImm(value, ApInt(4, 64), MicroOp::Add, bits);
        builder.emitLoadMemReg(base, 8, value, bits);
        builder.emitLoadMemReg(base, 16, flag, MicroOpBits::B8);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));

        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 2)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(MicroPassHelpers_PartialFlagWritersDoNotKillLiveness)
{
    constexpr MicroReg value = MicroReg::virtualIntReg(1);
    constexpr MicroReg flag  = MicroReg::virtualIntReg(2);
    constexpr MicroReg base  = MicroReg::virtualIntReg(3);
    for (const auto bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        const uint64_t countMask = bits == MicroOpBits::B64 ? 63 : 31;
        for (const bool memory : {false, true})
        {
            for (const auto op : {MicroOp::ShiftLeft, MicroOp::ShiftRight, MicroOp::ShiftArithmeticRight, MicroOp::RotateLeft, MicroOp::RotateRight})
            {
                for (const uint64_t count : std::array<uint64_t, 4>{0, 1, countMask + 1, countMask + 2})
                {
                    MicroBuilder builder(ctx);
                    builder.emitCmpRegImm(value, ApInt(0, 64), MicroOpBits::B64);
                    const auto compare = builder.instructions().lastInstructionRef();
                    if (memory)
                        builder.emitOpBinaryMemImm(base, 1, ApInt(count, 64), op, bits);
                    else
                        builder.emitOpBinaryRegImm(value, ApInt(count, 64), op, bits);
                    builder.emitSetCondReg(flag, MicroCond::Equal);
                    builder.emitRet();

                    const bool dead = op != MicroOp::RotateLeft && op != MicroOp::RotateRight && (count & countMask) != 0;
                    if (MicroPassHelpers::areCpuFlagsDeadAfter(builder.instructions(), builder.operands(), compare) != dead ||
                        MicroPassHelpers::areCpuFlagsRedefinedBeforeBoundary(builder.instructions(), builder.operands(), compare) != dead ||
                        MicroPassHelpers::areCpuFlagsDeadAfterInCfg(builder, compare) != dead)
                        return Result::Error;
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_Immediate_PreservesFlagsAcrossJump)
{
    constexpr MicroReg value = MicroReg::virtualIntReg(1);
    constexpr MicroReg flag  = MicroReg::virtualIntReg(2);
    constexpr MicroReg base  = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);
    const auto         target = builder.createLabel();
    builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(value, ApInt(0, 64), MicroOp::Add, MicroOpBits::B64);
    const auto addRef = builder.instructions().lastInstructionRef();
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, target);
    builder.placeLabel(target);
    builder.emitSetCondReg(flag, MicroCond::Equal);
    builder.emitLoadMemReg(base, 8, flag, MicroOpBits::B8);
    builder.emitRet();

    if (MicroPassHelpers::areCpuFlagsDeadAfter(builder.instructions(), builder.operands(), addRef))
        return Result::Error;
    SWC_RESULT(runInstCombinePass(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// add v, c1 ; add v, c2  -> add v, c1+c2.
SWC_TEST_BEGIN(InstCombine_Reassociate_AddAdd)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(4, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 1)
        return Result::Error;
    auto     op  = MicroOp::Add;
    uint64_t imm = 0;
    if (!firstBinaryRegImm(builder, op, imm))
        return Result::Error;
    if (op != MicroOp::Add || imm != 7)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// add v, 5 ; sub v, 3  -> add v, 2.
SWC_TEST_BEGIN(InstCombine_Reassociate_AddSub_PicksAdd)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(5, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(3, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 1)
        return Result::Error;
    auto     op  = MicroOp::Add;
    uint64_t imm = 0;
    if (!firstBinaryRegImm(builder, op, imm))
        return Result::Error;
    if (op != MicroOp::Add || imm != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// shl v, 2 ; shl v, 3  -> shl v, 5.
SWC_TEST_BEGIN(InstCombine_Reassociate_ShiftLeftChain)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(1, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(2, 64), MicroOp::ShiftLeft, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(3, 64), MicroOp::ShiftLeft, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 1)
        return Result::Error;
    auto     op  = MicroOp::Add;
    uint64_t imm = 0;
    if (!firstBinaryRegImm(builder, op, imm))
        return Result::Error;
    if (op != MicroOp::ShiftLeft || imm != 5)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_Reassociate_ShiftCountOverflow_NotFolded)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
        for (const MicroOp shift : {MicroOp::ShiftLeft, MicroOp::ShiftRight, MicroOp::ShiftArithmeticRight})
        {
            MicroOp  combined = MicroOp::Add;
            uint64_t amount   = 0;
            if (InstructionCombine::tryReassociate(shift, UINT64_MAX, shift, 1, bits, combined, amount))
                return Result::Error;
            if (InstructionCombine::tryReassociate(shift, 1, shift, UINT64_MAX, bits, combined, amount))
                return Result::Error;
        }
    return Result::Continue;
}
SWC_TEST_END()

// shl v, 60 ; shl v, 8  -> not folded (sum >= 64 for B64).
SWC_TEST_BEGIN(InstCombine_Reassociate_ShiftOverflow_NotFolded)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(1, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(60, 64), MicroOp::ShiftLeft, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(8, 64), MicroOp::ShiftLeft, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// xor v, v  -> ClearReg.
SWC_TEST_BEGIN(InstCombine_RegReg_XorSelf_BecomesClear)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(7, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v1, v1, MicroOp::Xor, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) == 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// sub v, v  -> ClearReg.
SWC_TEST_BEGIN(InstCombine_RegReg_SubSelf_BecomesClear)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(7, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v1, v1, MicroOp::Subtract, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) == 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// and v, v  -> erased when v is dead.
SWC_TEST_BEGIN(InstCombine_RegReg_AndSelf_DeadErased)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(7, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v1, v1, MicroOp::And, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// mul v, c1 ; mul v, c2  -> mul v, c1*c2 (signed).
SWC_TEST_BEGIN(InstCombine_Reassociate_MulMulSigned)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(2, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(3, 64), MicroOp::MultiplySigned, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(5, 64), MicroOp::MultiplySigned, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 1)
        return Result::Error;
    auto     op  = MicroOp::Add;
    uint64_t imm = 0;
    if (!firstBinaryRegImm(builder, op, imm))
        return Result::Error;
    if (op != MicroOp::MultiplySigned || imm != 15)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// or v, c1 ; or v, c2  -> or v, c1|c2.
SWC_TEST_BEGIN(InstCombine_Reassociate_OrOr)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(0x0F, 64), MicroOp::Or, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(0xF0, 64), MicroOp::Or, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 1)
        return Result::Error;
    auto     op  = MicroOp::Add;
    uint64_t imm = 0;
    if (!firstBinaryRegImm(builder, op, imm))
        return Result::Error;
    if (op != MicroOp::Or || imm != 0xFF)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// LoadRegMem ; OpBinaryRegImm ; LoadMemReg  ->  OpBinaryMemImm
SWC_TEST_BEGIN(InstCombine_MemFold_Imm_Consecutive)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(2);
    constexpr MicroReg vt   = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegPtrImm(base, 0x1000);
    builder.emitLoadRegMem(vt, base, 8, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(vt, ApInt(7, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 8, vt, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemImm) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Folding a unary read/modify/write must retain the unary opcode's four-operand shape.
SWC_TEST_BEGIN(InstCombine_MemFold_Unary_UsesFourOperands)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(2);
    constexpr MicroReg value = MicroReg::virtualIntReg(3);

    for (const MicroOp op : {MicroOp::Negate, MicroOp::BitwiseNot})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegPtrImm(base, 0x1000);
        builder.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
        builder.emitOpUnaryReg(value, op, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 8, value, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 0 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpUnaryMem) != 1)
            return Result::Error;

        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::OpUnaryMem)
                continue;
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (!ops || inst.numOperands != 4 || ops[0].reg != base || ops[1].opBits != MicroOpBits::B64 ||
                ops[2].microOp != op || ops[3].valueU64 != 8)
                return Result::Error;
        }
    }

    return Result::Continue;
}
SWC_TEST_END()

// LoadRegMem ; OpBinaryRegReg ; LoadMemReg  ->  OpBinaryMemReg
SWC_TEST_BEGIN(InstCombine_MemFold_Reg_Consecutive)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(2);
    constexpr MicroReg vt   = MicroReg::virtualIntReg(3);
    constexpr MicroReg rhs  = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegPtrImm(base, 0x1000);
    builder.emitLoadRegImm(rhs, ApInt(5, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(vt, base, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(vt, rhs, MicroOp::Subtract, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 0, vt, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Load ; <unrelated instr> ; Op ; Store  -> still folds (windowed scan).
SWC_TEST_BEGIN(InstCombine_MemFold_NonConsecutive)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(2);
    constexpr MicroReg vt   = MicroReg::virtualIntReg(3);
    constexpr MicroReg rhs  = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegPtrImm(base, 0x1000);
    builder.emitLoadRegMem(vt, base, 0, MicroOpBits::B64);
    // Materialize rhs between the load and the op (mimics the codegen shape).
    builder.emitLoadRegImm(rhs, ApInt(11, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(vt, rhs, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 0, vt, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// vt is read after the store -> must NOT fold.
SWC_TEST_BEGIN(InstCombine_MemFold_VtReadAfterStore_NotFolded)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(2);
    constexpr MicroReg vt   = MicroReg::virtualIntReg(3);
    constexpr MicroReg out  = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegPtrImm(base, 0x1000);
    builder.emitLoadRegMem(vt, base, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(vt, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 0, vt, MicroOpBits::B64);
    builder.emitLoadRegReg(out, vt, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    // The triple cannot be folded because vt's post-op SSA value has 2 uses
    // (the store and the subsequent copy).
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemImm) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    uint32_t countBinaryMicroOp(const MicroBuilder& builder, MicroOp wanted)
    {
        const MicroOperandStorage& operands = builder.operands();
        uint32_t                   count    = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(operands);
            if (!ops)
                continue;
            if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[2].microOp == wanted)
                ++count;
            else if (inst.op == MicroInstrOpcode::OpBinaryRegReg && ops[3].microOp == wanted)
                ++count;
        }
        return count;
    }
}

// (x & C) << s  ->  x << s  when C keeps every bit the shift preserves: the AND
// is dead and removed, the shift stays. Immediate mask, feeding the shift directly.
SWC_TEST_BEGIN(InstCombine_MaskBeforeLeftShift_DroppedDirect)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(uint64_t{0x123456789ABCDEF}, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(uint64_t{0x0007FFFFFFFFFFFF}, 64), MicroOp::And, MicroOpBits::B64); // low 51 bits
    builder.emitOpBinaryRegImm(v1, ApInt(uint64_t{13}, 64), MicroOp::ShiftLeft, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (countBinaryMicroOp(builder, MicroOp::And) != 0)
        return Result::Error;
    if (countBinaryMicroOp(builder, MicroOp::ShiftLeft) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Same fold, but the masked value reaches the shift through value-preserving
// copies with a register-held mask (the shape codegen actually emits).
SWC_TEST_BEGIN(InstCombine_MaskBeforeLeftShift_DroppedThroughCopies)
{
    constexpr MicroReg seed  = MicroReg::virtualIntReg(1);
    constexpr MicroReg vmask = MicroReg::virtualIntReg(2);
    constexpr MicroReg v2    = MicroReg::virtualIntReg(3);
    constexpr MicroReg v3    = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(seed, ApInt(uint64_t{0x123456789ABCDEF}, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(vmask, ApInt(uint64_t{0x00007FFFFFFFFFFF}, 64), MicroOpBits::B64); // low 47 bits
    builder.emitLoadRegReg(v2, seed, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v2, vmask, MicroOp::And, MicroOpBits::B64);
    builder.emitLoadRegReg(v3, v2, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v3, ApInt(uint64_t{17}, 64), MicroOp::ShiftLeft, MicroOpBits::B64); // 64-17 = 47
    builder.emitRet();

    // Two iterations, mirroring the real optimization loop: pass 1 folds the
    // register-held mask into an immediate AND, pass 2 drops the now-redundant AND.
    SWC_RESULT(runInstCombinePass(builder));
    SWC_RESULT(runInstCombinePass(builder));

    if (countBinaryMicroOp(builder, MicroOp::And) != 0)
        return Result::Error;
    if (countBinaryMicroOp(builder, MicroOp::ShiftLeft) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Not folded: the mask clears bits the shift keeps (0xFF vs the low 51 bits a
// shift-by-13 preserves), so the AND is semantically required.
SWC_TEST_BEGIN(InstCombine_MaskBeforeLeftShift_KeptWhenMaskTooNarrow)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(uint64_t{0x123456789ABCDEF}, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(uint64_t{0xFF}, 64), MicroOp::And, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(uint64_t{13}, 64), MicroOp::ShiftLeft, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    // The mask itself must survive; the byte-mask AND canonicalizes into the
    // equivalent zero-extending move, which keeps the masking effect.
    if (countBinaryMicroOp(builder, MicroOp::And) + Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Not folded: a right shift does not discard the masked high bits, so the mask
// is meaningful and must stay.
SWC_TEST_BEGIN(InstCombine_MaskBeforeRightShift_Kept)
{
    constexpr MicroReg v1 = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(v1, ApInt(uint64_t{0x123456789ABCDEF}, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(uint64_t{0x0007FFFFFFFFFFFF}, 64), MicroOp::And, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(v1, ApInt(uint64_t{7}, 64), MicroOp::ShiftRight, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (countBinaryMicroOp(builder, MicroOp::And) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // Width of the first binary operation of this kind, whether its source
    // stayed in a register or was folded into a memory operand.
    bool firstBinaryBits(const MicroBuilder& builder, MicroOp op, MicroOpBits& outBits)
    {
        const MicroOperandStorage& operands = builder.operands();
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::OpBinaryRegReg && inst.op != MicroInstrOpcode::OpBinaryRegMem)
                continue;
            const MicroInstrOperand* ops = inst.ops(operands);
            if (!ops || ops[3].microOp != op)
                continue;
            outBits = ops[2].opBits;
            return true;
        }
        return false;
    }
}

// A 32-bit load already clears the upper half of its register, so widening
// its result to 64 bits is a plain copy.
SWC_TEST_BEGIN(InstCombine_ZeroExtendOfDwordLoad_BecomesCopy)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg v1   = MicroReg::virtualIntReg(2);
    constexpr MicroReg v2   = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(v1, base, 8, MicroOpBits::B32);
    builder.emitLoadZeroExtendRegReg(v2, v1, MicroOpBits::B64, MicroOpBits::B32);
    builder.emitLoadMemReg(base, 16, v2, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A byte or word constant defines only its low bits, even after an earlier
// full-register load. Wider reads must retain the unknown upper bits.
SWC_TEST_BEGIN(InstCombine_PartialConstantWrites_KeepUnknownUpperBits)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg value = MicroReg::virtualIntReg(2);
    constexpr MicroReg wide  = MicroReg::virtualIntReg(3);
    for (const MicroOpBits writeBits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool clear : {false, true})
        {
            for (const bool extend : {false, true})
            {
                MicroBuilder builder(ctx);
                builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
                if (clear)
                    builder.emitClearReg(value, writeBits);
                else
                    builder.emitLoadRegImm(value, ApInt(7, getNumBits(writeBits)), writeBits);
                if (extend)
                    builder.emitLoadZeroExtendRegReg(wide, value, MicroOpBits::B64, MicroOpBits::B32);
                builder.emitLoadMemReg(base, 8, extend ? wide : value, MicroOpBits::B64);
                builder.emitRet();

                SWC_RESULT(runInstCombinePass(builder));
                const bool partial = getNumBits(writeBits) < 32;
                if (extend && Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != (partial ? 1u : 0u))
                    return Result::Error;
                if (!extend && Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) != (partial ? 0u : 1u))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_PartialConstantWrites_FoldOnlyDefinedBits)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg value = MicroReg::virtualIntReg(2);
    for (const MicroOpBits writeBits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const MicroOpBits readBits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
        {
            for (const bool clear : {false, true})
            {
                MicroBuilder builder(ctx);
                builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
                if (clear)
                    builder.emitClearReg(value, writeBits);
                else
                    builder.emitLoadRegImm(value, ApInt(0xAB, getNumBits(writeBits)), writeBits);
                builder.emitLoadMemReg(base, 8, value, readBits);
                builder.emitRet();
                SWC_RESULT(runInstCombinePass(builder));
                const bool known = getNumBits(writeBits) >= 32 || getNumBits(readBits) <= getNumBits(writeBits);
                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) != (known ? 1u : 0u))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// `token >> 4` on a byte that a zero-extending load produced: the register above the byte is
// clear, so the shift runs at 32 bits and the widening is a copy.
SWC_TEST_BEGIN(InstCombine_ByteShiftRightOfZeroExtendedLoad_DropsWidening)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg byte = MicroReg::virtualIntReg(2);
    constexpr MicroReg wide = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadZeroExtendRegMem(byte, base, 8, MicroOpBits::B32, MicroOpBits::B8);
    builder.emitOpBinaryRegImm(byte, ApInt(4, 8), MicroOp::ShiftRight, MicroOpBits::B8);
    builder.emitLoadZeroExtendRegReg(wide, byte, MicroOpBits::B64, MicroOpBits::B8);
    builder.emitLoadMemReg(base, 16, wide, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A byte loaded without extension has unknown bits above it: the shift and the widening stay.
SWC_TEST_BEGIN(InstCombine_ByteShiftRightOfPartialLoad_KeepsWidening)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg byte = MicroReg::virtualIntReg(2);
    constexpr MicroReg wide = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(byte, base, 8, MicroOpBits::B8);
    builder.emitOpBinaryRegImm(byte, ApInt(4, 8), MicroOp::ShiftRight, MicroOpBits::B8);
    builder.emitLoadZeroExtendRegReg(wide, byte, MicroOpBits::B64, MicroOpBits::B8);
    builder.emitLoadMemReg(base, 16, wide, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A 64-bit definition says nothing about its upper half: the extend stays.
SWC_TEST_BEGIN(InstCombine_ZeroExtendOfQwordLoad_Kept)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg v1   = MicroReg::virtualIntReg(2);
    constexpr MicroReg v2   = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(v1, base, 8, MicroOpBits::B64);
    builder.emitLoadZeroExtendRegReg(v2, v1, MicroOpBits::B64, MicroOpBits::B32);
    builder.emitLoadMemReg(base, 16, v2, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// `cvtsi2ss xmm, r64` reads all 64 bits of its integer source although its width
// operand names the 32-bit float it writes. The dword copy that truncates the
// source stays a dword copy: widened, the conversion read the upper half.
SWC_TEST_BEGIN(InstCombine_DwordCopyReadByQwordConversion_Kept)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg v1   = MicroReg::virtualIntReg(2);
    constexpr MicroReg v2   = MicroReg::virtualIntReg(3);
    constexpr MicroReg f1   = MicroReg::virtualFloatReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(v1, base, 8, MicroOpBits::B64);
    builder.emitLoadRegReg(v2, v1, MicroOpBits::B32);
    builder.emitConvertIntToFloat(f1, v2, MicroOpBits::B32, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 16, f1, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    const MicroOperandStorage& operands = builder.operands();
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(operands);
        if (inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg == v2 && ops[2].opBits != MicroOpBits::B32)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A loop need not keep a register live for a mask the next sweep can eliminate.
SWC_TEST_BEGIN(InstCombine_LoopDwordMaskForwardsWithDeadFlags)
{
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg value   = MicroReg::virtualIntReg(2);
    constexpr MicroReg mask    = MicroReg::virtualIntReg(3);
    constexpr MicroReg counter = MicroReg::virtualIntReg(4);
    constexpr MicroReg flag    = MicroReg::virtualIntReg(5);
    for (const bool flagsLive : {false, true})
    {
        MicroBuilder builder(ctx);
        const auto   loop = builder.createLabel();
        builder.emitLoadRegImm(mask, ApInt(uint64_t{UINT32_MAX}, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(counter, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(value, mask, MicroOp::And, MicroOpBits::B64);
        const MicroInstrRef maskRef = builder.instructions().lastInstructionRef();
        if (flagsLive)
        {
            builder.emitSetCondReg(flag, MicroCond::Equal);
            builder.emitLoadMemReg(base, 8, flag, MicroOpBits::B8);
        }
        builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(counter, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(counter, ApInt(uint64_t{4}, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));

        const MicroInstr* result = builder.instructions().ptr(maskRef);
        if (!result)
            return Result::Error;
        if (flagsLive)
        {
            if (result->op != MicroInstrOpcode::OpBinaryRegReg)
                return Result::Error;
            continue;
        }
        if (result->op != MicroInstrOpcode::OpBinaryRegImm)
            return Result::Error;
        X64Encoder            encoder(ctx);
        MicroConformanceIssue issue;
        if (!encoder.queryConformanceIssue(issue, *result, result->ops(builder.operands())) ||
            issue.kind != MicroConformanceIssueKind::RewriteRegImmToRegReg)
            return Result::Error;

        SWC_RESULT(runInstCombinePass(builder));

        result = builder.instructions().ptr(maskRef);
        if (!result || result->op != MicroInstrOpcode::LoadZeroExtRegReg)
            return Result::Error;
        const MicroInstrOperand* ops = result->ops(builder.operands());
        if (!ops || ops[0].reg != value || ops[1].reg != value || ops[2].opBits != MicroOpBits::B64 || ops[3].opBits != MicroOpBits::B32)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The `(u64(a) + u64(b)) & 0xFFFFFFFF` idiom: both widenings become copies and
// the masked 64-bit addition narrows to the 32-bit one it computes.
SWC_TEST_BEGIN(InstCombine_MaskedAddOfZeroExtendedWords_NarrowsToDword)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg v1   = MicroReg::virtualIntReg(2);
    constexpr MicroReg v2   = MicroReg::virtualIntReg(3);
    constexpr MicroReg v3   = MicroReg::virtualIntReg(4);
    constexpr MicroReg v4   = MicroReg::virtualIntReg(5);
    constexpr MicroReg v5   = MicroReg::virtualIntReg(6);
    constexpr MicroReg v6   = MicroReg::virtualIntReg(7);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(v1, base, 0, MicroOpBits::B32);
    builder.emitLoadRegMem(v2, base, 4, MicroOpBits::B32);
    builder.emitLoadZeroExtendRegReg(v3, v1, MicroOpBits::B64, MicroOpBits::B32);
    builder.emitLoadZeroExtendRegReg(v4, v2, MicroOpBits::B64, MicroOpBits::B32);
    builder.emitLoadRegReg(v5, v3, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v5, v4, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadZeroExtendRegReg(v6, v5, MicroOpBits::B64, MicroOpBits::B32);
    builder.emitLoadMemReg(base, 8, v6, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 0)
        return Result::Error;
    MicroOpBits addBits = MicroOpBits::Zero;
    if (!firstBinaryBits(builder, MicroOp::Add, addBits) || addBits != MicroOpBits::B32)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The sum has a second reader that wants all 64 bits: the addition keeps its
// width and the mask its extend.
SWC_TEST_BEGIN(InstCombine_MaskedAddWithQwordReader_Kept)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg v1   = MicroReg::virtualIntReg(2);
    constexpr MicroReg v2   = MicroReg::virtualIntReg(3);
    constexpr MicroReg v3   = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(v1, base, 0, MicroOpBits::B64);
    builder.emitLoadRegMem(v2, base, 8, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v1, v2, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadZeroExtendRegReg(v3, v1, MicroOpBits::B64, MicroOpBits::B32);
    builder.emitLoadMemReg(base, 16, v3, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 24, v1, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 1)
        return Result::Error;
    MicroOpBits addBits = MicroOpBits::Zero;
    if (!firstBinaryBits(builder, MicroOp::Add, addBits) || addBits != MicroOpBits::B64)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A shift count is masked differently at each width, so a masked 64-bit shift
// is not the 32-bit shift.
SWC_TEST_BEGIN(InstCombine_MaskedShift_Kept)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg v1   = MicroReg::virtualIntReg(2);
    constexpr MicroReg v2   = MicroReg::virtualIntReg(3);
    constexpr MicroReg v3   = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(v1, base, 0, MicroOpBits::B64);
    builder.emitLoadRegMem(v2, base, 8, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(v1, v2, MicroOp::ShiftLeft, MicroOpBits::B64);
    builder.emitLoadZeroExtendRegReg(v3, v1, MicroOpBits::B64, MicroOpBits::B32);
    builder.emitLoadMemReg(base, 16, v3, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 1)
        return Result::Error;
    MicroOpBits shiftBits = MicroOpBits::Zero;
    if (!firstBinaryBits(builder, MicroOp::ShiftLeft, shiftBits) || shiftBits != MicroOpBits::B64)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Rotations and arithmetic-left shifts can update any addressed cell directly.
SWC_TEST_BEGIN(InstCombine_MemoryFoldTriple_RotateAndShiftLeft)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg loaded = MicroReg::virtualIntReg(2);
    constexpr MicroReg copied = MicroReg::virtualIntReg(3);
    for (const MicroOp op : {MicroOp::RotateLeft, MicroOp::RotateRight, MicroOp::ShiftArithmeticLeft})
    {
        for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
        {
            for (const uint64_t count : {1ULL, 5ULL})
            {
                for (const bool viaCopy : {false, true})
                {
                    MicroBuilder builder(ctx);
                    builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
                    builder.emitLoadRegMem(loaded, base, 0, bits);
                    const MicroReg value = viaCopy ? copied : loaded;
                    if (viaCopy)
                        builder.emitLoadRegReg(copied, loaded, bits);
                    builder.emitOpBinaryRegImm(value, ApInt(count, 64), op, bits);
                    builder.emitLoadMemReg(base, 0, value, bits);
                    builder.emitRet();

                    SWC_RESULT(runInstCombinePass(builder));
                    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemImm) != 1 ||
                        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0 ||
                        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != 0)
                        return Result::Error;
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A load/modify/store round trip inside a loop body: the temporary flows into
// a phi at the header that nothing reads, which must not count as a second
// consumer.
SWC_TEST_BEGIN(InstCombine_MemoryFoldTriple_InsideLoop)
{
    constexpr MicroReg rcx   = MicroReg::intReg(2);
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg count = MicroReg::virtualIntReg(2);
    constexpr MicroReg key   = MicroReg::virtualIntReg(3);
    constexpr MicroReg word  = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    const MicroLabelRef loopLabel = builder.createLabel();
    builder.emitLoadRegReg(base, rcx, MicroOpBits::B64);
    builder.emitLoadRegImm(count, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(key, ApInt(uint64_t{0x5A}, 64), MicroOpBits::B32);
    builder.placeLabel(loopLabel);
    builder.emitLoadRegMem(word, base, 0, MicroOpBits::B32);
    builder.emitOpBinaryRegReg(word, key, MicroOp::Xor, MicroOpBits::B32);
    builder.emitLoadMemReg(base, 0, word, MicroOpBits::B32);
    builder.emitOpBinaryRegImm(base, ApInt(uint64_t{4}, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(count, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(count, ApInt(uint64_t{16}, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loopLabel);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemReg) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// An indexed load/update/store may carry a width-preserving copy before the
// operation, including a 64-bit copy of a narrower integer load.
SWC_TEST_BEGIN(InstCombine_IndexedRotateWithCopy_UsesMemoryOperand)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg index  = MicroReg::virtualIntReg(2);
    constexpr MicroReg loaded = MicroReg::virtualIntReg(3);
    constexpr MicroReg copied = MicroReg::virtualIntReg(4);
    for (const MicroOp op : {MicroOp::RotateLeft, MicroOp::RotateRight})
    {
        for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
        {
            for (const uint64_t count : {1ULL, 5ULL})
            {
                for (const bool viaCopy : {false, true})
                {
                    MicroBuilder builder(ctx);
                    builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
                    builder.emitLoadRegReg(index, MicroReg::intReg(3), MicroOpBits::B64);
                    builder.emitLoadAmcRegMem(loaded, bits, base, index, 4, 16, MicroOpBits::B64);
                    const MicroReg value = viaCopy ? copied : loaded;
                    if (viaCopy)
                        builder.emitLoadRegReg(copied, loaded, MicroOpBits::B64);
                    builder.emitOpBinaryRegImm(value, ApInt(count, 64), op, bits);
                    builder.emitLoadAmcMemReg(base, index, 4, 16, MicroOpBits::B64, value, bits);
                    builder.emitRet();

                    SWC_RESULT(runInstCombinePass(builder));
                    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryAmcMemImm) != 1 ||
                        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 0 ||
                        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcMemReg) != 0)
                        return Result::Error;
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A byte or word loaded with a zero extension and read only by an op of its own width is
// a memory operand of that op, as a byte sum of neighbours compiles: the widened bits are
// never read. An op wider than the load reads them, so it keeps the extending load.
SWC_TEST_BEGIN(InstCombine_ZeroExtendedLoadFoldsIntoNarrowOp)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg index  = MicroReg::virtualIntReg(2);
    constexpr MicroReg sum    = MicroReg::virtualIntReg(3);
    constexpr MicroReg loaded = MicroReg::virtualIntReg(4);
    constexpr MicroReg wide   = MicroReg::virtualIntReg(5);
    for (const bool indexed : {false, true})
    {
        for (const MicroOpBits srcBits : {MicroOpBits::B8, MicroOpBits::B16})
        {
            for (const bool narrowOp : {true, false})
            {
                MicroBuilder builder(ctx);
                builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
                builder.emitLoadRegReg(index, MicroReg::intReg(3), MicroOpBits::B64);
                builder.emitLoadRegReg(sum, MicroReg::intReg(8), MicroOpBits::B64);
                if (indexed)
                {
                    builder.emitLoadAmcRegMem(loaded, srcBits, base, index, 1, 3, MicroOpBits::B64);
                    builder.emitLoadZeroExtendRegReg(wide, loaded, MicroOpBits::B32, srcBits);
                }
                else
                {
                    builder.emitLoadZeroExtendRegMem(wide, base, 3, MicroOpBits::B32, srcBits);
                }
                builder.emitOpBinaryRegReg(sum, wide, MicroOp::Add, narrowOp ? srcBits : MicroOpBits::B32);
                builder.emitLoadRegReg(MicroReg::intReg(0), sum, MicroOpBits::B64);
                builder.emitRet();

                // An indexed load takes its extension in one sweep and folds in the next.
                for (uint32_t sweep = 0; sweep < 2; ++sweep)
                    SWC_RESULT(runInstCombinePass(builder));
                const MicroInstrOpcode folded = indexed ? MicroInstrOpcode::OpBinaryRegAmcMem : MicroInstrOpcode::OpBinaryRegMem;
                if (Backend::Unittest::countOpcode(builder, folded) != (narrowOp ? 1u : 0u))
                    return Result::Error;
                const MicroInstrOpcode extend = indexed ? MicroInstrOpcode::LoadZeroExtAmcRegMem : MicroInstrOpcode::LoadZeroExtRegMem;
                if (Backend::Unittest::countOpcode(builder, extend) != (narrowOp ? 0u : 1u))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// An indexed element multiplied in place reuses the factor's register as the
// product, which is only free when nothing else reads the factor: the second
// element of an unrolled update multiplies by the same one.
SWC_TEST_BEGIN(InstCombine_IndexedMultiplyKeepsSharedFactor)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg index  = MicroReg::virtualIntReg(2);
    constexpr MicroReg factor = MicroReg::virtualIntReg(3);
    for (const uint32_t elements : {1u, 2u})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(index, MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitLoadRegReg(factor, MicroReg::intReg(8), MicroOpBits::B64);
        for (uint32_t element = 0; element < elements; ++element)
        {
            const MicroReg value = MicroReg::virtualIntReg(4 + element);
            builder.emitLoadAmcRegMem(value, MicroOpBits::B32, base, index, 4, element * 4, MicroOpBits::B64);
            builder.emitOpBinaryRegReg(value, factor, MicroOp::MultiplySigned, MicroOpBits::B32);
            builder.emitLoadAmcMemReg(base, index, 4, element * 4, MicroOpBits::B64, value, MicroOpBits::B32);
        }
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegAmcMem) != (elements == 1 ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_IndexedMemoryFoldInsideLoopKeepsFrameScalar)
{
    const MicroReg     stack = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg index = MicroReg::virtualIntReg(2);
    constexpr MicroReg word  = MicroReg::virtualIntReg(3);
    for (const bool frameBase : {false, true})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef loop = builder.createLabel();
        if (frameBase)
            builder.emitLoadAddressRegMem(base, stack, 16, MicroOpBits::B64);
        else
            builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(index, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
        builder.placeLabel(loop);
        builder.emitLoadAmcRegMem(word, MicroOpBits::B64, base, index, 8, 0, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(word, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadAmcMemReg(base, index, 8, 0, MicroOpBits::B64, word, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(index, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(index, ApInt(uint64_t{4}, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpUnaryAmcMem) != (frameBase ? 0 : 1) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != (frameBase ? 1 : 0) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcMemReg) != (frameBase ? 1 : 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A vector read from the beginning of a slot can observe later scalar stores.
SWC_TEST_BEGIN(InstCombine_BuildScalarPreservesStoresReadByWideVector)
{
    const MicroReg     stack  = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg low    = MicroReg::virtualIntReg(2);
    constexpr MicroReg high   = MicroReg::virtualIntReg(3);
    constexpr MicroReg word   = MicroReg::virtualIntReg(4);
    constexpr MicroReg packed = MicroReg::virtualFloatReg(1);
    for (const MicroOpBits width : {MicroOpBits::B128, MicroOpBits::B256})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadAddressRegMem(base, stack, 0, MicroOpBits::B64);
        builder.emitLoadRegReg(low, MicroReg::intReg(2), MicroOpBits::B32);
        builder.emitLoadRegReg(high, MicroReg::intReg(3), MicroOpBits::B32);
        builder.emitLoadMemReg(base, 16, low, MicroOpBits::B32);
        builder.emitLoadMemReg(base, 20, high, MicroOpBits::B32);
        builder.emitLoadRegMem(word, base, 16, MicroOpBits::B64);
        builder.emitLoadVecRegMem(packed, base, 0, width);
        builder.emitStoreVecMemReg(MicroReg::intReg(8), 0, packed, width);
        builder.emitLoadRegReg(MicroReg::intReg(0), word, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));
        const uint32_t expected = width == MicroOpBits::B256 ? 2 : 0;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != expected)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Displacements are signed: a vector read that starts below the slot observes its stores, and an
// address formed below it can reach them.
SWC_TEST_BEGIN(InstCombine_BuildScalarPreservesStoresReadFromBelowTheBase)
{
    const MicroReg     stack  = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg low    = MicroReg::virtualIntReg(2);
    constexpr MicroReg high   = MicroReg::virtualIntReg(3);
    constexpr MicroReg word   = MicroReg::virtualIntReg(4);
    constexpr MicroReg escape = MicroReg::virtualIntReg(5);
    constexpr MicroReg packed = MicroReg::virtualFloatReg(1);
    const uint64_t     below8 = static_cast<uint64_t>(-8);
    for (const bool escapes : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadAddressRegMem(base, stack, 32, MicroOpBits::B64);
        builder.emitLoadRegReg(low, MicroReg::intReg(2), MicroOpBits::B32);
        builder.emitLoadRegReg(high, MicroReg::intReg(3), MicroOpBits::B32);
        builder.emitLoadMemReg(base, 0, low, MicroOpBits::B32);
        builder.emitLoadMemReg(base, 4, high, MicroOpBits::B32);
        builder.emitLoadRegMem(word, base, 0, MicroOpBits::B64);
        if (escapes)
        {
            builder.emitLoadAddressRegMem(escape, base, below8, MicroOpBits::B64);
            builder.emitLoadMemReg(MicroReg::intReg(8), 0, escape, MicroOpBits::B64);
        }
        else
        {
            builder.emitLoadVecRegMem(packed, base, below8, MicroOpBits::B128);
            builder.emitStoreVecMemReg(MicroReg::intReg(8), 0, packed, MicroOpBits::B128);
        }
        builder.emitLoadRegReg(MicroReg::intReg(0), word, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemReg) != (escapes ? 3 : 2))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The same round trip on a frame slot stays scalar: inside a loop that slot
// is slot promotion's and the vectorizer's to take.
SWC_TEST_BEGIN(InstCombine_MemoryFoldTriple_LeavesLoopFrameSlot)
{
    const MicroReg     stack = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg count = MicroReg::virtualIntReg(2);
    constexpr MicroReg key   = MicroReg::virtualIntReg(3);
    constexpr MicroReg word  = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    const MicroLabelRef loopLabel = builder.createLabel();
    builder.emitLoadAddressRegMem(base, stack, 16, MicroOpBits::B64);
    builder.emitLoadRegImm(count, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
    builder.emitLoadRegImm(key, ApInt(uint64_t{0x5A}, 64), MicroOpBits::B32);
    builder.placeLabel(loopLabel);
    builder.emitLoadRegMem(word, base, 0, MicroOpBits::B32);
    builder.emitOpBinaryRegReg(word, key, MicroOp::Xor, MicroOpBits::B32);
    builder.emitLoadMemReg(base, 0, word, MicroOpBits::B32);
    builder.emitOpBinaryRegImm(count, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(count, ApInt(uint64_t{16}, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loopLabel);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemReg) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A global has no slot promotion to wait for: its update inside a loop is one
// read-modify-write, direct or indexed. Only a 32-bit update beside four word
// stores waits, while the vectorizer has still to look at the block.
SWC_TEST_BEGIN(InstCombine_MemoryFoldTriple_FoldsLoopGlobalUpdate)
{
    constexpr MicroReg address = MicroReg::virtualIntReg(1);
    constexpr MicroReg count   = MicroReg::virtualIntReg(2);
    constexpr MicroReg key     = MicroReg::virtualIntReg(3);
    constexpr MicroReg word    = MicroReg::virtualIntReg(4);
    constexpr MicroReg other   = MicroReg::virtualIntReg(5);

    enum class Case
    {
        Direct,
        Indexed,
        WordGroupBeforeVectorizer,
        WordGroupAfterVectorizer,
    };

    for (const Case testCase : {Case::Direct, Case::Indexed, Case::WordGroupBeforeVectorizer, Case::WordGroupAfterVectorizer})
    {
        const bool        wordGroup = testCase == Case::WordGroupBeforeVectorizer || testCase == Case::WordGroupAfterVectorizer;
        const MicroOpBits bits      = wordGroup ? MicroOpBits::B32 : MicroOpBits::B64;
        MicroBuilder      builder(ctx);

        const MicroLabelRef loopLabel = builder.createLabel();
        builder.emitLoadRegReg(other, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
        builder.emitLoadRegReg(key, MicroReg::intReg(3), MicroOpBits::B64);
        builder.placeLabel(loopLabel);
        builder.emitLoadRegDataSegmentReloc(address, DataSegmentKind::GlobalZero, 8);
        if (testCase == Case::Indexed)
        {
            builder.emitLoadAmcRegMem(word, bits, address, count, 8, 0, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(word, ApInt(uint64_t{1}, 64), MicroOp::Add, bits);
            builder.emitLoadAmcMemReg(address, count, 8, 0, MicroOpBits::B64, word, bits);
        }
        else
        {
            builder.emitLoadRegMem(word, address, 0, bits);
            builder.emitOpBinaryRegReg(word, key, MicroOp::Add, bits);
            builder.emitLoadMemReg(address, 0, word, bits);
        }
        if (wordGroup)
        {
            for (uint32_t lane = 0; lane < 4; ++lane)
                builder.emitLoadMemReg(other, lane * 4, key, MicroOpBits::B32);
        }
        builder.emitOpBinaryRegImm(count, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(uint64_t{16}, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loopLabel);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder, testCase == Case::WordGroupBeforeVectorizer));

        const uint32_t folded = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemReg) +
                                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpUnaryAmcMem) +
                                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryAmcMemImm);
        const uint32_t loads = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) +
                               Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem);
        const bool waits = testCase == Case::WordGroupBeforeVectorizer;
        if (folded != (waits ? 0u : 1u) || loads != (waits ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_MemoryFoldTriple_FrameWithoutBackEdgesKeepsCfgGuards)
{
    enum class Case
    {
        Linear,
        MultipleRoots,
        IndirectExit,
    };
    const MicroReg     stack = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg key   = MicroReg::virtualIntReg(2);
    constexpr MicroReg word  = MicroReg::virtualIntReg(3);
    for (const Case test : {Case::Linear, Case::MultipleRoots, Case::IndirectExit})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadAddressRegMem(base, stack, 16, MicroOpBits::B64);
        builder.emitLoadRegImm(key, ApInt(0x5A, 32), MicroOpBits::B32);
        builder.emitLoadRegMem(word, base, 0, MicroOpBits::B32);
        const auto load = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegReg(word, key, MicroOp::Xor, MicroOpBits::B32);
        builder.emitLoadMemReg(base, 0, word, MicroOpBits::B32);
        const auto store = builder.instructions().lastInstructionRef();
        if (test == Case::IndirectExit)
            builder.emitJumpReg(MicroReg::intReg(0));
        else
        {
            builder.emitRet();
            if (test == Case::MultipleRoots)
                builder.emitRet();
        }

        const auto& cfg = builder.controlFlowGraph();
        if (cfg.hasLoop() || cfg.hasUnsupportedControlFlowForCfgLiveness() != (test == Case::IndirectExit))
            return Result::Error;
        uint32_t roots = 0;
        for (uint32_t i = 0; i < cfg.instructionCount(); ++i)
            roots += cfg.predecessors(i).empty();
        if (roots != (test == Case::MultipleRoots ? 2u : 1u))
            return Result::Error;

        SWC_RESULT(runInstCombinePass(builder));
        const bool folded = test == Case::Linear;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemReg) != (folded ? 1u : 0u))
            return Result::Error;
        if ((builder.instructions().ptr(load) != nullptr) == folded || (builder.instructions().ptr(store) != nullptr) == folded)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A loop-carried 32-bit accumulator: every input of its phi is a 32-bit write,
// so the widening at the top of the body is a copy, and the masked addition
// that feeds the back edge narrows.
SWC_TEST_BEGIN(InstCombine_ZeroExtendOfDwordPhi_BecomesCopy)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg acc   = MicroReg::virtualIntReg(2);
    constexpr MicroReg count = MicroReg::virtualIntReg(3);
    constexpr MicroReg wide  = MicroReg::virtualIntReg(4);
    constexpr MicroReg word  = MicroReg::virtualIntReg(5);
    constexpr MicroReg sum   = MicroReg::virtualIntReg(6);
    constexpr MicroReg next  = MicroReg::virtualIntReg(7);
    MicroBuilder       builder(ctx);

    const MicroLabelRef loopLabel = builder.createLabel();
    builder.emitLoadRegImm(acc, ApInt(uint64_t{0}, 64), MicroOpBits::B32);
    builder.emitLoadRegImm(count, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
    builder.placeLabel(loopLabel);
    builder.emitLoadZeroExtendRegReg(wide, acc, MicroOpBits::B64, MicroOpBits::B32);
    builder.emitLoadRegMem(word, base, 0, MicroOpBits::B32);
    builder.emitLoadRegReg(sum, wide, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(sum, word, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadZeroExtendRegReg(next, sum, MicroOpBits::B64, MicroOpBits::B32);
    builder.emitLoadRegReg(acc, next, MicroOpBits::B32);
    builder.emitOpBinaryRegImm(count, ApInt(uint64_t{1}, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegImm(count, ApInt(uint64_t{4}, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loopLabel);
    builder.emitLoadMemReg(base, 8, acc, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 0)
        return Result::Error;
    MicroOpBits addBits = MicroOpBits::Zero;
    if (!firstBinaryBits(builder, MicroOp::Add, addBits) || addBits != MicroOpBits::B32)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_MultiplyAddress_ImmediateMagnitude)
{
    constexpr MicroReg value = MicroReg::virtualIntReg(1);
    constexpr MicroReg base  = MicroReg::virtualIntReg(2);
    for (const uint64_t multiplier : {2ull, 3ull, 5ull, 9ull, 0x8000000000000000ull, 0x8000000000000001ull})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(value, ApInt(multiplier, 64), MicroOp::MultiplySigned, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 8, value, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));

        const bool address = multiplier <= 9;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrAmcRegMem) != (address ? 1u : 0u))
            return Result::Error;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != (address ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_DoubledIndexAddUsesOneAddressAtEitherWidth)
{
    constexpr MicroReg memory  = MicroReg::virtualIntReg(1);
    constexpr MicroReg index   = MicroReg::virtualIntReg(2);
    constexpr MicroReg addend  = MicroReg::virtualIntReg(3);
    constexpr MicroReg doubled = MicroReg::virtualIntReg(4);
    constexpr MicroReg copied  = MicroReg::virtualIntReg(5);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
        for (const bool reverse : {false, true})
            for (const bool copy : {false, true})
            {
                MicroBuilder builder(ctx);
                builder.emitLoadRegMem(index, memory, 0, bits);
                builder.emitLoadRegMem(addend, memory, 8, bits);
                builder.emitLoadMemReg(memory, 40, addend, bits);
                builder.emitLoadAddressAmcRegMem(doubled, bits, index, index, 1, 0, MicroOpBits::B64);
                if (copy)
                    builder.emitLoadRegReg(copied, doubled, bits);
                const MicroReg scaled = copy ? copied : doubled;
                const MicroReg dst    = reverse ? addend : scaled;
                builder.emitOpBinaryRegReg(dst, reverse ? scaled : addend, MicroOp::Add, bits);
                builder.emitLoadMemReg(memory, 16, dst, bits);
                builder.emitRet();
                SWC_RESULT(runInstCombinePass(builder));
                SWC_RESULT(runInstCombinePass(builder));
                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrAmcRegMem) != 1 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg))
                {
                    std::println(stderr, "[doubled add] width={} reverse={} copy={}", getNumBits(bits), reverse, copy);
                    builder.printInstructions();
                    return Result::Error;
                }
                for (const MicroInstr& inst : builder.instructions().view())
                {
                    if (inst.op != MicroInstrOpcode::LoadAddrAmcRegMem)
                        continue;
                    const auto* address = inst.ops(builder.operands());
                    if (address[1].reg != addend || address[2].reg != index || address[3].opBits != bits || address[5].valueU64 != 2)
                        return Result::Error;
                }
            }
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_DoubledIndexAddPreservesOtherReadersWidthsAndFlags)
{
    constexpr MicroReg memory  = MicroReg::virtualIntReg(1);
    constexpr MicroReg index   = MicroReg::virtualIntReg(2);
    constexpr MicroReg addend  = MicroReg::virtualIntReg(3);
    constexpr MicroReg doubled = MicroReg::virtualIntReg(4);
    for (uint32_t scenario = 0; scenario < 5; ++scenario)
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef exit = builder.createLabel();
        builder.emitLoadRegMem(index, memory, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(addend, memory, 8, MicroOpBits::B64);
        builder.emitLoadMemReg(memory, 40, addend, MicroOpBits::B64);
        builder.emitLoadAddressAmcRegMem(doubled, scenario == 2 ? MicroOpBits::B32 : MicroOpBits::B64, index, index, 1, scenario == 3 ? 1 : 0, MicroOpBits::B64);
        if (scenario == 0)
            builder.emitLoadMemReg(memory, 24, doubled, MicroOpBits::B64);
        if (scenario == 1)
            builder.emitLoadRegMem(index, memory, 32, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(doubled, addend, MicroOp::Add, MicroOpBits::B64);
        if (scenario == 4)
            builder.emitJumpToLabel(MicroCond::Overflow, MicroOpBits::B32, exit);
        builder.emitLoadMemReg(memory, 16, doubled, MicroOpBits::B64);
        builder.placeLabel(exit);
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 1)
        {
            std::println(stderr, "[doubled add] rejected scenario={}", scenario);
            builder.printInstructions();
            return Result::Error;
        }
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_MultiplyAdd_BecomesTwoAddresses)
{
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg product = MicroReg::virtualIntReg(2);
    constexpr MicroReg addend  = MicroReg::virtualIntReg(3);
    constexpr MicroReg copied  = MicroReg::virtualIntReg(4);

    for (const uint64_t multiplier : {6ull, 10ull, 12ull, 18ull, 20ull, 24ull, 36ull, 40ull, 72ull})
    {
        for (const bool reverse : {false, true})
        {
            for (const bool copyProduct : {false, true})
            {
                MicroBuilder builder(ctx);
                builder.emitLoadRegMem(product, base, 0, MicroOpBits::B64);
                builder.emitLoadRegMem(addend, base, 8, MicroOpBits::B64);
                builder.emitLoadMemReg(base, 24, addend, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(product, ApInt(multiplier, 64), MicroOp::MultiplySigned, MicroOpBits::B64);
                if (copyProduct)
                    builder.emitLoadRegReg(copied, product, MicroOpBits::B64);
                const MicroReg scaled = copyProduct ? copied : product;
                const MicroReg dst    = reverse ? addend : scaled;
                builder.emitOpBinaryRegReg(dst, reverse ? scaled : addend, MicroOp::Add, MicroOpBits::B64);
                builder.emitLoadMemReg(base, 16, dst, MicroOpBits::B64);
                builder.emitRet();

                SWC_RESULT(runInstCombinePass(builder));
                SWC_RESULT(runInstCombinePass(builder));

                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrAmcRegMem) != 2)
                    return Result::Error;
                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
                    return Result::Error;
                uint64_t actualMultiplier = 1;
                uint32_t addressCount     = 0;
                for (const MicroInstr& inst : builder.instructions().view())
                {
                    if (inst.op != MicroInstrOpcode::LoadAddrAmcRegMem)
                        continue;
                    const MicroInstrOperand* ops = inst.ops(builder.operands());
                    actualMultiplier *= addressCount++ == 0 ? 1 + ops[5].valueU64 : ops[5].valueU64;
                }
                if (actualMultiplier != multiplier)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_MultiplyAdd_PreservesObservedValuesAndFlags)
{
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg product = MicroReg::virtualIntReg(2);
    constexpr MicroReg addend  = MicroReg::virtualIntReg(3);
    constexpr MicroReg copied  = MicroReg::virtualIntReg(4);

    // A live product, either operation's flags, and a changed source after a
    // copy each prevent changing the intermediate product's meaning.
    for (uint32_t scenario = 0; scenario < 6; ++scenario)
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef exitLabel = builder.createLabel();
        builder.emitLoadRegMem(product, base, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(addend, base, 8, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 24, addend, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(product, ApInt(uint64_t{10}, 64), MicroOp::MultiplySigned, MicroOpBits::B64);
        if (scenario == 0)
            builder.emitLoadMemReg(base, 32, product, MicroOpBits::B64);
        if (scenario == 4)
            builder.emitClearReg(MicroReg::virtualFloatReg(1), MicroOpBits::B64);
        if (scenario == 1 || scenario == 4)
            builder.emitJumpToLabel(MicroCond::Overflow, MicroOpBits::B32, exitLabel);
        if (scenario == 3)
        {
            builder.emitLoadRegReg(copied, product, MicroOpBits::B64);
            builder.emitLoadRegMem(product, base, 40, MicroOpBits::B64);
        }
        const MicroReg scaled = scenario == 3 ? copied : product;
        builder.emitOpBinaryRegReg(addend, scaled, MicroOp::Add, MicroOpBits::B64);
        if (scenario == 5)
            builder.emitClearReg(MicroReg::virtualFloatReg(1), MicroOpBits::B64);
        if (scenario == 2 || scenario == 5)
            builder.emitJumpToLabel(MicroCond::Overflow, MicroOpBits::B32, exitLabel);
        builder.emitLoadMemReg(base, 16, addend, MicroOpBits::B64);
        builder.placeLabel(exitLabel);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));

        MicroOp  op;
        uint64_t immediate = 0;
        if (!firstBinaryRegImm(builder, op, immediate) || op != MicroOp::MultiplySigned || immediate != 10)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_AddressCopy_DefinesAccumulatorDirectly)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg acc  = MicroReg::virtualIntReg(2);
    constexpr MicroReg temp = MicroReg::virtualIntReg(3);
    for (const bool otherReader : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadAddressAmcRegMem(temp, MicroOpBits::B64, base, acc, 2, 0, MicroOpBits::B64);
        builder.emitLoadRegReg(acc, temp, MicroOpBits::B64);
        if (otherReader)
            builder.emitLoadMemReg(base, 0, temp, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 8, acc, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));

        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != (otherReader ? 1 : 0))
            return Result::Error;
        const MicroInstr& first = *builder.instructions().view().begin();
        if (first.ops(builder.operands())[0].reg != (otherReader ? temp : acc))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_FloatResultCopy_DefinesAccumulatorDirectly)
{
    for (const MicroOp op : {MicroOp::FloatMultiply, MicroOp::FloatSqrt})
        for (const bool preserve : {false, true})
            for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
            {
                constexpr MicroReg acc    = MicroReg::virtualFloatReg(1);
                constexpr MicroReg src    = MicroReg::virtualFloatReg(2);
                constexpr MicroReg result = MicroReg::virtualFloatReg(3);
                constexpr MicroReg base   = MicroReg::virtualIntReg(1);
                MicroBuilder       builder(ctx);
                builder.emitLoadRegMem(acc, base, 0, bits);
                builder.emitLoadRegMem(src, base, 8, bits);
                if (op == MicroOp::FloatSqrt)
                    builder.emitOpBinaryRegReg(result, acc, op, bits);
                else
                    builder.emitOpBinaryRegRegReg(result, acc, src, op, bits);
                builder.emitLoadRegReg(acc, result, bits);
                if (preserve)
                    builder.preserveVirtualCopy(acc);
                builder.emitLoadMemReg(base, 16, acc, bits);
                builder.emitRet();
                SWC_RESULT(runInstCombinePass(builder));
                const MicroInstrOpcode opcode = op == MicroOp::FloatSqrt ? MicroInstrOpcode::OpBinaryRegReg : MicroInstrOpcode::OpBinaryRegRegReg;
                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != (preserve ? 1u : 0u) ||
                    Backend::Unittest::countOpcode(builder, opcode) != 1)
                    return Result::Error;
                for (const MicroInstr& inst : builder.instructions().view())
                {
                    if (inst.op != opcode)
                        continue;
                    const MicroInstrOperand* ops = inst.ops(builder.operands());
                    if (ops[0].reg != (preserve ? result : acc) || ops[1].reg != acc ||
                        (op != MicroOp::FloatSqrt && ops[2].reg != src))
                        return Result::Error;
                }
            }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_SqrtResultCopy_PreservesPackedDestination)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        constexpr MicroReg src    = MicroReg::virtualFloatReg(1);
        constexpr MicroReg result = MicroReg::virtualFloatReg(2);
        constexpr MicroReg copied = MicroReg::virtualFloatReg(3);
        constexpr MicroReg base   = MicroReg::virtualIntReg(1);
        MicroBuilder       builder(ctx);
        builder.emitLoadVecRegMem(src, base, 0, MicroOpBits::B128);
        builder.emitLoadVecRegMem(copied, base, 16, MicroOpBits::B128);
        builder.emitOpBinaryRegReg(result, src, MicroOp::FloatSqrt, bits);
        builder.emitLoadRegReg(copied, result, bits);
        builder.emitStoreVecMemReg(base, 32, copied, MicroOpBits::B128);
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_SqrtResultCopy_ReusesGlobalReadCheckByWidth)
{
    for (const bool mixedWidths : {false, true})
    {
        for (uint32_t blockingRead = 0; blockingRead < 3; ++blockingRead)
        {
            constexpr MicroReg           base = MicroReg::intReg(8);
            MicroBuilder                 builder(ctx);
            std::array<MicroInstrRef, 4> roots;
            std::array<MicroInstrRef, 4> copies;
            for (uint32_t i = 0; i < roots.size(); ++i)
            {
                const MicroOpBits bits   = mixedWidths && i % 2 ? MicroOpBits::B64 : MicroOpBits::B32;
                const MicroReg    src    = MicroReg::virtualFloatReg(i * 3 + 1);
                const MicroReg    result = MicroReg::virtualFloatReg(i * 3 + 2);
                const MicroReg    copied = MicroReg::virtualFloatReg(i * 3 + 3);
                if (i == 2)
                    builder.placeLabel(builder.createLabel());
                builder.emitLoadRegMem(src, base, i * 16, bits);
                builder.emitOpBinaryRegReg(result, src, MicroOp::FloatSqrt, bits);
                roots[i] = builder.instructions().lastInstructionRef();
                builder.emitLoadRegReg(copied, result, bits);
                copies[i] = builder.instructions().lastInstructionRef();
                builder.emitLoadMemReg(base, 0x100 + i * 16, copied, bits);
            }
            // A later packed or unclassified read must reject every earlier
            // candidate, even across blocks and after the first cached answer.
            if (blockingRead == 1)
                builder.emitLoadRegReg(MicroReg::virtualFloatReg(21), MicroReg::virtualFloatReg(3), MicroOpBits::B128);
            else if (blockingRead == 2)
                builder.emitStoreVecMemReg(base, 0x200, MicroReg::virtualFloatReg(3), MicroOpBits::B128);
            builder.emitRet();

            SWC_RESULT(runInstCombinePass(builder));
            for (uint32_t i = 0; i < roots.size(); ++i)
            {
                const bool        folded = blockingRead == 0 && (!mixedWidths || i % 2 != 0);
                const MicroInstr* inst   = builder.instructions().ptr(roots[i]);
                if (!inst || inst->ops(builder.operands())[0].reg != MicroReg::virtualFloatReg(i * 3 + (folded ? 3 : 2)))
                    return Result::Error;
                if ((builder.instructions().ptr(copies[i]) == nullptr) != folded)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_SqrtResultCopy_KeepsOtherUses)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        constexpr MicroReg src    = MicroReg::virtualFloatReg(1);
        constexpr MicroReg result = MicroReg::virtualFloatReg(2);
        constexpr MicroReg copied = MicroReg::virtualFloatReg(3);
        constexpr MicroReg base   = MicroReg::virtualIntReg(1);
        MicroBuilder       builder(ctx);
        builder.emitLoadRegMem(src, base, 0, bits);
        builder.emitOpBinaryRegReg(result, src, MicroOp::FloatSqrt, bits);
        builder.emitLoadRegReg(copied, result, bits);
        builder.emitLoadMemReg(base, 8, copied, bits);
        builder.emitLoadMemReg(base, 16, result, bits);
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_SharedAndInputs_PreservesValuesAndFlags)
{
    enum class Case
    {
        Fold,
        SharedResult,
        CommonChanged,
        CommonChangedAfter,
        LiveFirstFlags,
        LiveSecondFlags,
        CopyBeforeSecond,
    };
    for (const Case test : {Case::Fold, Case::SharedResult, Case::CommonChanged, Case::CommonChangedAfter, Case::LiveFirstFlags, Case::LiveSecondFlags, Case::CopyBeforeSecond})
        for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
            for (const bool copy : {false, true})
            {
                if (test == Case::CopyBeforeSecond && !copy)
                    continue;
                constexpr MicroReg common = MicroReg::virtualIntReg(1);
                constexpr MicroReg b      = MicroReg::virtualIntReg(2);
                constexpr MicroReg c      = MicroReg::virtualIntReg(3);
                constexpr MicroReg first  = MicroReg::virtualIntReg(4);
                constexpr MicroReg second = MicroReg::virtualIntReg(5);
                constexpr MicroReg copied = MicroReg::virtualIntReg(6);
                constexpr MicroReg flag   = MicroReg::virtualIntReg(7);
                constexpr MicroReg base   = MicroReg::intReg(3);
                const MicroReg     result = copy ? copied : first;
                MicroBuilder       builder(ctx);
                builder.emitLoadRegReg(common, MicroReg::intReg(0), bits);
                builder.emitLoadRegReg(b, MicroReg::intReg(1), bits);
                builder.emitLoadRegReg(c, MicroReg::intReg(2), bits);
                builder.emitLoadRegReg(first, common, bits);
                builder.emitOpBinaryRegReg(first, b, MicroOp::And, bits);
                if (test == Case::SharedResult)
                    builder.emitLoadMemReg(base, 8, first, bits);
                if (test == Case::LiveFirstFlags)
                    builder.emitSetCondReg(flag, MicroCond::Zero);
                if (test == Case::CommonChanged)
                    builder.emitLoadRegReg(common, MicroReg::intReg(4), bits);
                if (test == Case::CopyBeforeSecond)
                    builder.emitLoadRegReg(copied, first, bits);
                builder.emitLoadRegReg(second, common, bits);
                builder.emitOpBinaryRegReg(second, c, MicroOp::And, bits);
                if (test == Case::LiveSecondFlags)
                    builder.emitSetCondReg(flag, MicroCond::Zero);
                if (test == Case::CommonChangedAfter)
                    builder.emitLoadRegReg(common, MicroReg::intReg(4), bits);
                if (copy && test != Case::CopyBeforeSecond)
                    builder.emitLoadRegReg(copied, first, bits);
                builder.emitOpBinaryRegReg(result, second, MicroOp::Xor, bits);
                builder.emitLoadMemReg(base, 0, result, bits);
                if (test == Case::LiveFirstFlags || test == Case::LiveSecondFlags)
                    builder.emitLoadMemReg(base, 16, flag, MicroOpBits::B8);
                builder.emitRet();
                SWC_RESULT(runInstCombinePass(builder));
                uint32_t andCount = 0;
                for (const MicroInstr& inst : builder.instructions().view())
                    if (inst.op == MicroInstrOpcode::OpBinaryRegReg && inst.ops(builder.operands())[3].microOp == MicroOp::And)
                        ++andCount;
                if (andCount != (test == Case::Fold ? 1u : 2u))
                    return Result::Error;
            }
    return Result::Continue;
}
SWC_TEST_END()

// A late data arm benefits from the independent ANDs. A late mask still
// benefits from computing the XOR of the two arms before applying the mask.
SWC_TEST_BEGIN(InstCombine_BitwiseSelectKeepsLateDataArmParallel)
{
    constexpr MicroReg a       = MicroReg::virtualIntReg(1);
    constexpr MicroReg b       = MicroReg::virtualIntReg(2);
    constexpr MicroReg mask    = MicroReg::virtualIntReg(3);
    constexpr MicroReg late    = MicroReg::virtualIntReg(4);
    constexpr MicroReg inverse = MicroReg::virtualIntReg(5);
    constexpr MicroReg left    = MicroReg::virtualIntReg(6);
    constexpr MicroReg right   = MicroReg::virtualIntReg(7);
    const CallConv&    conv    = CallConv::get(CallConvKind::Swag);
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool lateMask : {false, true})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegReg(a, conv.intArgRegs[0], bits);
            builder.emitLoadRegReg(b, conv.intArgRegs[1], bits);
            builder.emitLoadRegReg(mask, conv.intArgRegs[2], bits);
            builder.emitLoadRegReg(late, lateMask ? a : b, bits);
            builder.emitOpBinaryRegReg(late, lateMask ? b : mask, MicroOp::Add, bits);

            const MicroReg chosenMask = lateMask ? late : mask;
            builder.emitLoadRegReg(left, lateMask ? a : late, bits);
            builder.emitOpBinaryRegReg(left, chosenMask, MicroOp::And, bits);
            builder.emitLoadRegReg(inverse, chosenMask, bits);
            builder.emitOpUnaryReg(inverse, MicroOp::BitwiseNot, bits);
            builder.emitLoadRegReg(right, b, bits);
            builder.emitOpBinaryRegReg(right, inverse, MicroOp::And, bits);
            builder.emitOpBinaryRegReg(left, right, MicroOp::Or, bits);
            const MicroInstrRef select = builder.instructions().lastInstructionRef();
            builder.emitLoadRegReg(conv.intReturn, left, bits);
            builder.emitRet();

            SWC_RESULT(runInstCombinePass(builder));
            const MicroInstr* result = builder.instructions().ptr(select);
            if (!result || result->op != MicroInstrOpcode::OpBinaryRegReg ||
                result->ops(builder.operands())[3].microOp != (lateMask ? MicroOp::Xor : MicroOp::Or))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstructionCombine_FoldsBooleanSelect)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const uint64_t sourceValue : {uint64_t{0}, uint64_t{1}})
        {
            constexpr MicroReg dst = MicroReg::virtualIntReg(1);
            constexpr MicroReg src = MicroReg::virtualIntReg(2);
            MicroBuilder       builder(ctx);
            builder.emitLoadRegImm(dst, ApInt(1 - sourceValue, 64), bits);
            builder.emitCmpRegReg(MicroReg::intReg(2), MicroReg::intReg(3), bits);
            builder.emitLoadRegImm(src, ApInt(sourceValue, 64), bits);
            builder.emitLoadCondRegReg(dst, src, MicroCond::Equal, bits);
            builder.emitLoadMemReg(MicroReg::intReg(2), 0, dst, bits);
            builder.emitRet();
            SWC_RESULT(runInstCombinePass(builder));
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SetCondReg) != 1 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 1)
                return Result::Error;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const MicroInstrOperand* ops = inst.ops(builder.operands());
                if (inst.op == MicroInstrOpcode::SetCondReg &&
                    (ops[0].reg != src || ops[1].cpuCond != (sourceValue ? MicroCond::Equal : MicroCond::NotEqual)))
                    return Result::Error;
                if (inst.op == MicroInstrOpcode::LoadZeroExtRegReg &&
                    (ops[0].reg != dst || ops[1].reg != src || ops[2].opBits != bits || ops[3].opBits != MicroOpBits::B8))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// Two selects on the same flags that pass a value through a register nothing
// else reads become one select of the first source. The register may circle
// nested loops into the first select's unchanged path. A later reader, or another
// condition, keeps both selects.
SWC_TEST_BEGIN(InstructionCombine_ChainedSelectTakesTheFirstSource)
{
    for (uint32_t variant = 0; variant < 4; ++variant)
    {
        constexpr MicroReg  count  = MicroReg::virtualIntReg(1);
        constexpr MicroReg  index  = MicroReg::virtualIntReg(2);
        constexpr MicroReg  next   = MicroReg::virtualIntReg(3);
        constexpr MicroReg  mid    = MicroReg::virtualIntReg(4);
        constexpr MicroReg  rounds = MicroReg::virtualIntReg(5);
        MicroBuilder        builder(ctx);
        const MicroLabelRef header = builder.createLabel();
        const MicroLabelRef outer  = builder.createLabel();
        builder.emitLoadRegReg(rounds, MicroReg::intReg(0), MicroOpBits::B64);
        builder.emitLoadRegReg(count, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegImm(index, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(mid, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(outer);
        builder.placeLabel(header);
        builder.emitCmpRegReg(MicroReg::intReg(2), MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitLoadAddressRegMem(next, index, 1, MicroOpBits::B64);
        builder.emitLoadCondRegReg(mid, next, MicroCond::Equal, MicroOpBits::B64);
        builder.emitLoadCondRegReg(index, mid, variant == 2 ? MicroCond::NotEqual : MicroCond::Equal, MicroOpBits::B64);
        builder.emitLoadMemReg(MicroReg::intReg(2), 0, variant == 1 ? mid : index, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotZero, MicroOpBits::B32, header);
        if (variant == 3)
        {
            builder.emitOpBinaryRegImm(rounds, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::NotZero, MicroOpBits::B32, outer);
        }
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));

        const bool folded = variant == 0 || variant == 3;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != (folded ? 1u : 2u))
            return Result::Error;
        if (!folded)
            continue;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadCondRegReg &&
                (ops[0].reg != index || ops[1].reg != next || ops[2].cpuCond != MicroCond::Equal))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A zero/one select only needs SETcc and zero-extension, which preserve live flags.
SWC_TEST_BEGIN(InstructionCombine_BooleanSelectPreservesLiveFlags)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
        for (const bool sourceNonzero : {false, true})
        {
            constexpr MicroReg dst  = MicroReg::virtualIntReg(1);
            constexpr MicroReg src  = MicroReg::virtualIntReg(2);
            constexpr MicroReg flag = MicroReg::virtualIntReg(3);
            constexpr MicroReg base = MicroReg::intReg(2);
            MicroBuilder       builder(ctx);
            builder.emitLoadRegImm(dst, ApInt(sourceNonzero ? 0 : 1, 64), bits);
            builder.emitCmpRegReg(base, MicroReg::intReg(3), bits);
            builder.emitLoadRegImm(src, ApInt(sourceNonzero ? 1 : 0, 64), bits);
            builder.emitLoadCondRegReg(dst, src, MicroCond::Equal, bits);
            builder.emitSetCondReg(flag, MicroCond::Zero);
            builder.emitLoadMemReg(base, 8, flag, MicroOpBits::B8);
            builder.emitLoadMemReg(base, 0, dst, bits);
            builder.emitRet();
            SWC_RESULT(runInstCombinePass(builder));
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SetCondReg) != 2 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 1 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpUnaryReg) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
                return Result::Error;
            for (const MicroInstr& inst : builder.instructions().view())
            {
                const MicroInstrOperand* ops = inst.ops(builder.operands());
                if (inst.op == MicroInstrOpcode::SetCondReg)
                {
                    if (ops[0].reg == src)
                    {
                        if (ops[1].cpuCond != (sourceNonzero ? MicroCond::Equal : MicroCond::NotEqual))
                            return Result::Error;
                    }
                    else if (ops[0].reg != flag || ops[1].cpuCond != MicroCond::Zero)
                        return Result::Error;
                }
                if (inst.op == MicroInstrOpcode::LoadZeroExtRegReg && (ops[0].reg != dst || ops[1].reg != src || ops[2].opBits != bits || ops[3].opBits != MicroOpBits::B8))
                    return Result::Error;
            }
        }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstructionCombine_KeepsUnsafeBooleanSelect)
{
    enum class Case
    {
        SharedSource,
        InterveningFlags,
        NarrowInitial,
        UnsupportedConstant,
        PartialMask
    };
    for (const Case test : {Case::SharedSource, Case::InterveningFlags, Case::NarrowInitial, Case::UnsupportedConstant, Case::PartialMask})
    {
        constexpr MicroReg dst = MicroReg::virtualIntReg(1);
        constexpr MicroReg src = MicroReg::virtualIntReg(2);
        MicroBuilder       builder(ctx);
        // 129 fits neither a single LEA scale nor a sign-extended byte mask.
        const uint64_t initialValue = test == Case::UnsupportedConstant ? 129 : test == Case::PartialMask ? 0xFFFFFFFF
                                                                                                          : 1;
        builder.emitLoadRegImm(dst, ApInt(initialValue, 64), test == Case::NarrowInitial ? MicroOpBits::B8 : MicroOpBits::B64);
        builder.emitCmpRegReg(MicroReg::intReg(2), MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitLoadRegImm(src, ApInt(0, 64), MicroOpBits::B64);
        if (test == Case::InterveningFlags)
            builder.emitCmpRegReg(MicroReg::intReg(3), MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadCondRegReg(dst, src, MicroCond::Equal, MicroOpBits::B64);
        if (test == Case::SharedSource)
            builder.emitLoadMemReg(MicroReg::intReg(2), 8, src, MicroOpBits::B64);
        builder.emitLoadMemReg(MicroReg::intReg(2), 0, dst, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 1 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SetCondReg) != 0)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Affine selects preserve live flags and both selected values, including signed
// displacement limits and modulo-width wraparound. Rejected cases keep the CMOV.
SWC_TEST_BEGIN(InstructionCombine_AffineSelect_PreservesValuesAndFlags)
{
    struct Case
    {
        uint64_t first;
        uint64_t second;
        bool     folds32;
        bool     folds64;
    };
    constexpr Case cases[] = {
        {3, 4, true, true},
        {3, 5, true, true},
        {0, 3, true, true},
        {3, 7, true, true},
        {7, 12, true, true},
        {1, 9, true, true},
        {7, 16, true, true},
        {0x7FFFFFFF, 0x80000000, true, true},
        {0x80000000, 0x80000001, true, false},
        {0xFFFFFFFF80000000, 0xFFFFFFFF80000003, true, true},
        {0xFFFFFFFF7FFFFFFF, 0xFFFFFFFF80000000, true, false},
        {0xFFFFFFFFFFFFFFFF, 1, true, true},
        {3, 9, false, false},
        {3, 10, false, false},
    };
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
        for (const Case& test : cases)
            for (const bool reversed : {false, true})
            {
                constexpr MicroReg dst          = MicroReg::virtualIntReg(1);
                constexpr MicroReg src          = MicroReg::virtualIntReg(2);
                constexpr MicroReg flag         = MicroReg::virtualIntReg(3);
                constexpr MicroReg base         = MicroReg::intReg(2);
                const uint64_t     initialValue = (reversed ? test.second : test.first) & getBitsMask(bits);
                const uint64_t     sourceValue  = (reversed ? test.first : test.second) & getBitsMask(bits);
                const bool         folds        = bits == MicroOpBits::B32 ? test.folds32 : test.folds64;
                MicroBuilder       builder(ctx);
                builder.emitLoadRegImm(dst, ApInt(initialValue, 64), bits);
                builder.emitCmpRegReg(base, MicroReg::intReg(3), bits);
                builder.emitLoadRegImm(src, ApInt(sourceValue, 64), bits);
                builder.emitLoadCondRegReg(dst, src, MicroCond::Equal, bits);
                builder.emitSetCondReg(flag, MicroCond::Zero);
                builder.emitLoadMemReg(base, 8, flag, MicroOpBits::B8);
                builder.emitLoadMemReg(base, 0, dst, bits);
                builder.emitRet();
                SWC_RESULT(runInstCombinePass(builder));

                const uint32_t addresses = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) + Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrAmcRegMem);
                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != (folds ? 0u : 1u) ||
                    Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SetCondReg) != (folds ? 2u : 1u) ||
                    Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != (folds ? 1u : 0u) ||
                    addresses != (folds ? 1u : 0u) ||
                    Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 1 ||
                    Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpUnaryReg) != 0 ||
                    Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0 ||
                    Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegReg) != 0)
                    return Result::Error;
                if (!folds)
                    continue;

                MicroCond selectedCondition = MicroCond::Unconditional;
                uint64_t  coefficient       = 0;
                uint64_t  offset            = 0;
                for (const MicroInstr& inst : builder.instructions().view())
                {
                    const MicroInstrOperand* ops = inst.ops(builder.operands());
                    if (inst.op == MicroInstrOpcode::SetCondReg)
                    {
                        if (ops[0].reg == src)
                            selectedCondition = ops[1].cpuCond;
                        else if (ops[0].reg != flag || ops[1].cpuCond != MicroCond::Zero)
                            return Result::Error;
                    }
                    if (inst.op == MicroInstrOpcode::LoadZeroExtRegReg &&
                        (ops[0].reg != dst || ops[1].reg != src || ops[2].opBits != bits || ops[3].opBits != MicroOpBits::B8))
                        return Result::Error;
                    if (inst.op == MicroInstrOpcode::LoadAddrRegMem)
                    {
                        if (ops[0].reg != dst || ops[1].reg != dst || ops[2].opBits != bits)
                            return Result::Error;
                        coefficient = 1;
                        offset      = ops[3].valueU64;
                    }
                    if (inst.op == MicroInstrOpcode::LoadAddrAmcRegMem)
                    {
                        if (ops[0].reg != dst || (ops[1].reg != dst && ops[1].reg != MicroReg::noBase()) || ops[2].reg != dst ||
                            ops[3].opBits != bits || ops[4].opBits != MicroOpBits::B64 ||
                            (ops[5].valueU64 != 1 && ops[5].valueU64 != 2 && ops[5].valueU64 != 4 && ops[5].valueU64 != 8))
                            return Result::Error;
                        coefficient = (ops[1].reg == dst ? 1u : 0u) + ops[5].valueU64;
                        offset      = ops[6].valueU64;
                    }
                }
                if (selectedCondition != MicroCond::Equal && selectedCondition != MicroCond::NotEqual)
                    return Result::Error;
                for (const bool equal : {false, true})
                {
                    const uint64_t selected = selectedCondition == MicroCond::Equal ? equal : !equal;
                    const uint64_t result   = (offset + coefficient * selected) & getBitsMask(bits);
                    if (result != (equal ? sourceValue : initialValue))
                        return Result::Error;
                }
            }
    return Result::Continue;
}
SWC_TEST_END()

// Shifts, negation and compact masks preserve the selected values, but their
// arithmetic must not overwrite flags consumed after the select.
SWC_TEST_BEGIN(InstructionCombine_ScaledBooleanSelect_PreservesMasksAndFlags)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
        for (const uint64_t mask : {uint64_t{2}, uint64_t{7}, uint64_t{127}, uint64_t{128}, uint64_t{129}, uint64_t{0x80000000}, uint64_t{0xFFFFFFFF}, uint64_t{0x100000000}, uint64_t{0x8000000000000000}, ~uint64_t{0}})
        {
            if (mask > getBitsMask(bits))
                continue;
            // A 32-bit all-one value is not an all-one mask for a 64-bit select.
            if (bits == MicroOpBits::B64 && mask == 0xFFFFFFFF)
                continue;
            for (const bool sourceNonzero : {false, true})
                for (const bool liveFlags : {false, true})
                {
                    constexpr MicroReg dst  = MicroReg::virtualIntReg(1);
                    constexpr MicroReg src  = MicroReg::virtualIntReg(2);
                    constexpr MicroReg flag = MicroReg::virtualIntReg(3);
                    constexpr MicroReg base = MicroReg::intReg(2);
                    MicroBuilder       builder(ctx);
                    builder.emitLoadRegImm(dst, ApInt(sourceNonzero ? 0 : mask, 64), bits);
                    builder.emitCmpRegReg(base, MicroReg::intReg(3), bits);
                    builder.emitLoadRegImm(src, ApInt(sourceNonzero ? mask : 0, 64), bits);
                    builder.emitLoadCondRegReg(dst, src, MicroCond::Equal, bits);
                    if (liveFlags)
                    {
                        builder.emitSetCondReg(flag, MicroCond::Zero);
                        builder.emitLoadMemReg(base, 8, flag, MicroOpBits::B8);
                    }
                    builder.emitLoadMemReg(base, 0, dst, bits);
                    builder.emitRet();
                    SWC_RESULT(runInstCombinePass(builder));
                    // 127 is the compact-mask boundary; 128 uses a shift and 129 stays a select.
                    const bool folds = !liveFlags && mask != 129;
                    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != (folds ? 0u : 1u) ||
                        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SetCondReg) != (folds || liveFlags ? 1u : 0u) ||
                        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != (folds ? 1u : 0u))
                        return Result::Error;
                    if (!folds)
                    {
                        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpUnaryReg) != 0 ||
                            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
                            return Result::Error;
                        for (const MicroInstr& inst : builder.instructions().view())
                        {
                            const MicroInstrOperand* ops = inst.ops(builder.operands());
                            if (inst.op == MicroInstrOpcode::SetCondReg && (ops[0].reg != flag || ops[1].cpuCond != MicroCond::Zero))
                                return Result::Error;
                        }
                        continue;
                    }

                    const bool              compactMask = mask == 7 || mask == 127;
                    const bool              negate      = mask == getBitsMask(bits);
                    uint32_t                scales      = 0;
                    std::array<uint64_t, 2> values{0, 1};
                    for (const MicroInstr& inst : builder.instructions().view())
                    {
                        const MicroInstrOperand* ops = inst.ops(builder.operands());
                        if (inst.op == MicroInstrOpcode::SetCondReg && (ops[0].reg != src || ops[1].cpuCond != (sourceNonzero ? MicroCond::Equal : MicroCond::NotEqual)))
                            return Result::Error;
                        if (inst.op == MicroInstrOpcode::LoadZeroExtRegReg && (ops[0].reg != dst || ops[1].reg != src || ops[2].opBits != bits || ops[3].opBits != MicroOpBits::B8))
                            return Result::Error;
                        if (inst.op == MicroInstrOpcode::OpUnaryReg)
                        {
                            if ((!negate && !compactMask) || ops[0].reg != dst || ops[1].opBits != bits || ops[2].microOp != MicroOp::Negate)
                                return Result::Error;
                            for (uint64_t& value : values)
                                value = (0ull - value) & getBitsMask(bits);
                            ++scales;
                            continue;
                        }
                        if (inst.op != MicroInstrOpcode::OpBinaryRegImm)
                            continue;
                        ++scales;
                        const MicroOpBits scaleBits = mask > 0xFFFFFFFF ? bits : MicroOpBits::B32;
                        if (negate || ops[0].reg != dst || ops[1].opBits != scaleBits || ops[2].microOp != (compactMask ? MicroOp::And : MicroOp::ShiftLeft) ||
                            ops[3].valueU64 != (compactMask ? mask : std::countr_zero(mask)))
                            return Result::Error;
                        for (uint64_t& value : values)
                            value = (compactMask ? value & ops[3].valueU64 : value << ops[3].valueU64) & getBitsMask(scaleBits);
                    }
                    if (scales != (compactMask ? 2u : 1u) || values[0] != 0 || values[1] != mask)
                        return Result::Error;
                }
        }
    return Result::Continue;
}
SWC_TEST_END()

// The shift-legalization clamp `cmp count, 64; cmov value, 0 if ae` dies when the
// count provably stays below the width: here it reaches the compare through
// `and count, 0x1F` and a zero-extend.
SWC_TEST_BEGIN(InstCombine_RangeProvedCompare_ClampErased)
{
    constexpr MicroReg count   = MicroReg::virtualIntReg(1);
    constexpr MicroReg count64 = MicroReg::virtualIntReg(2);
    constexpr MicroReg value   = MicroReg::virtualIntReg(3);
    constexpr MicroReg zero    = MicroReg::virtualIntReg(4);
    constexpr MicroReg base    = MicroReg::virtualIntReg(5);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(count, base, 0, MicroOpBits::B32);
    builder.emitOpBinaryRegImm(count, ApInt(uint64_t{0x1F}, 64), MicroOp::And, MicroOpBits::B32);
    builder.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(value, count, MicroOp::ShiftRight, MicroOpBits::B64);
    builder.emitClearReg(zero, MicroOpBits::B64);
    builder.emitLoadZeroExtendRegReg(count64, count, MicroOpBits::B64, MicroOpBits::B32);
    builder.emitCmpRegImm(count64, ApInt(uint64_t{64}, 64), MicroOpBits::B64);
    builder.emitLoadCondRegReg(value, zero, MicroCond::AboveOrEqual, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A mask that does not bound the count below the width keeps the clamp.
SWC_TEST_BEGIN(InstCombine_RangeProvedCompare_WideMaskKept)
{
    constexpr MicroReg count   = MicroReg::virtualIntReg(1);
    constexpr MicroReg count64 = MicroReg::virtualIntReg(2);
    constexpr MicroReg value   = MicroReg::virtualIntReg(3);
    constexpr MicroReg zero    = MicroReg::virtualIntReg(4);
    constexpr MicroReg base    = MicroReg::virtualIntReg(5);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(count, base, 0, MicroOpBits::B32);
    builder.emitOpBinaryRegImm(count, ApInt(uint64_t{0x7F}, 64), MicroOp::And, MicroOpBits::B32);
    builder.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(value, count, MicroOp::ShiftRight, MicroOpBits::B64);
    builder.emitClearReg(zero, MicroOpBits::B64);
    builder.emitLoadZeroExtendRegReg(count64, count, MicroOpBits::B64, MicroOpBits::B32);
    builder.emitCmpRegImm(count64, ApInt(uint64_t{64}, 64), MicroOpBits::B64);
    builder.emitLoadCondRegReg(value, zero, MicroCond::AboveOrEqual, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A byte-wide source write merges with stale upper bits and proves nothing.
SWC_TEST_BEGIN(InstCombine_RangeProvedCompare_PartialClearKept)
{
    constexpr MicroReg count = MicroReg::virtualIntReg(1);
    constexpr MicroReg value = MicroReg::virtualIntReg(2);
    constexpr MicroReg zero  = MicroReg::virtualIntReg(3);
    constexpr MicroReg base  = MicroReg::virtualIntReg(4);
    for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegMem(count, base, 0, MicroOpBits::B64);
        builder.emitClearReg(count, bits);
        builder.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
        builder.emitClearReg(zero, MicroOpBits::B64);
        builder.emitCmpRegImm(count, ApInt(64, 64), MicroOpBits::B64);
        builder.emitLoadCondRegReg(value, zero, MicroCond::AboveOrEqual, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));
        const uint32_t remaining = getNumBits(bits) < 32 ? 1 : 0;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != remaining ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != remaining)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_RangeProvedCompare_NarrowWriteKept)
{
    constexpr MicroReg count   = MicroReg::virtualIntReg(1);
    constexpr MicroReg count64 = MicroReg::virtualIntReg(2);
    constexpr MicroReg value   = MicroReg::virtualIntReg(3);
    constexpr MicroReg zero    = MicroReg::virtualIntReg(4);
    constexpr MicroReg base    = MicroReg::virtualIntReg(5);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(count, base, 0, MicroOpBits::B32);
    builder.emitOpBinaryRegImm(count, ApInt(uint64_t{0x1F}, 64), MicroOp::And, MicroOpBits::B8);
    builder.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(value, count, MicroOp::ShiftRight, MicroOpBits::B64);
    builder.emitClearReg(zero, MicroOpBits::B64);
    builder.emitLoadRegReg(count64, count, MicroOpBits::B64);
    builder.emitCmpRegImm(count64, ApInt(uint64_t{64}, 64), MicroOpBits::B64);
    builder.emitLoadCondRegReg(value, zero, MicroCond::AboveOrEqual, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    enum class StrideShape : uint8_t
    {
        Aligned,
        DwordWraps,
        UnalignedStart,
        VariableStep,
        NarrowStep,
        StepBreaksAlignment,
    };

    uint32_t countMasks(const MicroBuilder& builder)
    {
        uint32_t count = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops && ops[2].microOp == MicroOp::And)
                ++count;
        }
        return count;
    }

    // off = start; do { [base] = off & 31; off += step } while (off != [base + 8])
    void emitStrideLoop(MicroBuilder& builder, const StrideShape shape)
    {
        constexpr MicroReg base   = MicroReg::virtualIntReg(1);
        constexpr MicroReg off    = MicroReg::virtualIntReg(2);
        constexpr MicroReg masked = MicroReg::virtualIntReg(3);
        constexpr MicroReg limit  = MicroReg::virtualIntReg(4);
        constexpr MicroReg step   = MicroReg::virtualIntReg(5);

        const MicroOpBits   bits = shape == StrideShape::DwordWraps ? MicroOpBits::B32 : MicroOpBits::B64;
        const MicroLabelRef head = builder.createLabel();
        builder.emitLoadRegMem(limit, base, 8, MicroOpBits::B64);
        builder.emitLoadRegMem(step, base, 16, MicroOpBits::B64);
        builder.emitLoadRegImm(off, ApInt(uint64_t{shape == StrideShape::UnalignedStart ? 8u : 0u}, 64), MicroOpBits::B64);
        builder.placeLabel(head);
        builder.emitLoadRegReg(masked, off, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(masked, ApInt(uint64_t{31}, 64), MicroOp::And, bits);
        builder.emitLoadMemReg(base, 0, masked, MicroOpBits::B64);
        if (shape == StrideShape::VariableStep)
            builder.emitOpBinaryRegReg(off, step, MicroOp::Add, bits);
        else
            builder.emitOpBinaryRegImm(off, ApInt(uint64_t{shape == StrideShape::NarrowStep ? 16u : 64u}, 64), MicroOp::Add, bits);
        if (shape == StrideShape::StepBreaksAlignment)
            builder.emitOpBinaryRegImm(off, ApInt(uint64_t{1}, 64), MicroOp::Or, bits);
        builder.emitCmpRegReg(off, limit, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, head);
        builder.emitRet();
    }
}

// A loop counter starting at 0 and stepping by 64 keeps its five low bits at zero,
// so `off & 31` is zero on every trip; a dword counter that wraps stays a multiple
// of 64 as well. An odd start, a step from memory, a step of 16, or an update that
// sets the low bit after the step proves nothing, and the mask stays.
SWC_TEST_BEGIN(InstCombine_StrideAlignedCounterMaskIsZero)
{
    for (const StrideShape shape : {StrideShape::Aligned, StrideShape::DwordWraps, StrideShape::UnalignedStart, StrideShape::VariableStep, StrideShape::NarrowStep, StrideShape::StepBreaksAlignment})
    {
        MicroBuilder builder(ctx);
        emitStrideLoop(builder, shape);
        SWC_RESULT(runInstCombinePass(builder));

        const bool folds = shape == StrideShape::Aligned || shape == StrideShape::DwordWraps;
        if (countMasks(builder) != (folds ? 0u : 1u))
            return Result::Error;
        if (folds && Backend::Unittest::countOpcode(builder, MicroInstrOpcode::ClearReg) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A byte write leaves the bits above it as they were: clearing the low byte of an
// unknown value zeroes a mask of that byte, but not a mask reaching above it.
SWC_TEST_BEGIN(InstCombine_PartialClearMaskKeepsUpperBits)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg value = MicroReg::virtualIntReg(2);
    for (const uint64_t mask : {uint64_t{0xF0}, uint64_t{0x1F0}})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
        builder.emitClearReg(value, MicroOpBits::B8);
        builder.emitOpBinaryRegImm(value, ApInt(mask, 64), MicroOp::And, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 8, value, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));

        if (countMasks(builder) != (mask == 0xF0 ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_CompareRereadsKeepOriginalAddressValues)
{
    constexpr MicroReg base       = MicroReg::virtualIntReg(1);
    constexpr MicroReg index      = MicroReg::virtualIntReg(2);
    constexpr MicroReg savedBase  = MicroReg::virtualIntReg(4);
    constexpr MicroReg savedIndex = MicroReg::virtualIntReg(6);
    constexpr MicroReg otherBase  = MicroReg::virtualIntReg(7);
    constexpr MicroReg otherIndex = MicroReg::virtualIntReg(8);
    constexpr MicroReg loaded     = MicroReg::virtualIntReg(20);
    for (const bool sameCell : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegImm(base, ApInt(0x1000, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(index, ApInt(3, 64), MicroOpBits::B64);
        builder.emitLoadRegReg(MicroReg::virtualIntReg(3), base, MicroOpBits::B64);
        builder.emitLoadRegReg(savedBase, MicroReg::virtualIntReg(3), MicroOpBits::B64);
        builder.emitLoadRegReg(MicroReg::virtualIntReg(5), index, MicroOpBits::B64);
        builder.emitLoadRegReg(savedIndex, MicroReg::virtualIntReg(5), MicroOpBits::B64);
        builder.emitLoadRegImm(otherBase, ApInt(0x2000, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(otherIndex, ApInt(5, 64), MicroOpBits::B64);
        builder.emitLoadAmcRegMem(loaded, MicroOpBits::B32, savedBase, savedIndex, 4, 0, MicroOpBits::B64);
        const auto loadRef = builder.instructions().lastInstructionRef();
        builder.emitCmpRegImm(loaded, ApInt(7, 32), MicroOpBits::B32);
        const auto compareRef = builder.instructions().lastInstructionRef();
        // A failed base match must not resolve the index at the candidate,
        // and a failed index match must not replace the original base value.
        builder.emitLoadAmcRegMem(MicroReg::virtualIntReg(21), MicroOpBits::B32, otherBase, savedIndex, 4, 0, MicroOpBits::B64);
        builder.emitLoadAmcRegMem(MicroReg::virtualIntReg(22), MicroOpBits::B32, savedBase, otherIndex, 4, 0, MicroOpBits::B64);
        builder.emitLoadRegImm(base, ApInt(0x3000, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(index, ApInt(9, 64), MicroOpBits::B64);
        builder.emitLoadAmcRegMem(MicroReg::virtualIntReg(23), MicroOpBits::B32, base, index, 4, 0, MicroOpBits::B64);
        builder.emitLoadAmcRegMem(MicroReg::virtualIntReg(24), MicroOpBits::B32, savedBase, sameCell ? savedIndex : index, 4, 0, MicroOpBits::B64);
        builder.emitRet();

        MicroSsaState ssa;
        ssa.build(builder, builder.instructions(), builder.operands(), nullptr);
        InstructionCombine::Context context;
        context.builder   = &builder;
        context.storage   = &builder.instructions();
        context.operands  = &builder.operands();
        context.ssa       = &ssa;
        const bool folded = InstructionCombine::tryFoldAmcLoadIntoCompare(context, loadRef, *builder.instructions().ptr(loadRef));
        if (folded == sameCell || context.actions.size() != (sameCell ? 0 : 2))
            return Result::Error;
        if (!sameCell)
        {
            const auto& rewrite = context.actions[0];
            const auto& erase   = context.actions[1];
            if (rewrite.ref != compareRef || rewrite.newOp != MicroInstrOpcode::CmpAmcImm || rewrite.ops[0].reg != savedBase || rewrite.ops[1].reg != savedIndex ||
                rewrite.ops[2].opBits != MicroOpBits::B32 || erase.ref != loadRef || !erase.erase)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_LoadFoldWindowStartsAfterAnchor)
{
    for (const uint32_t gap : {15u, 16u})
    {
        const MicroReg accumulator = MicroReg::virtualIntReg(1);
        const MicroReg loaded      = MicroReg::virtualIntReg(2);
        MicroBuilder   builder(ctx);
        for (uint32_t i = 0; i < 24; ++i)
            builder.emitNop();
        const MicroInstrRef erasedPrefix = builder.instructions().lastInstructionRef();
        builder.emitLoadRegReg(accumulator, MicroReg::intReg(9), MicroOpBits::B64);
        builder.emitLoadRegMem(loaded, MicroReg::intReg(8), 0, MicroOpBits::B64);
        const MicroInstrRef load = builder.instructions().lastInstructionRef();
        for (uint32_t i = 0; i < gap; ++i)
            builder.emitNop();
        builder.emitOpBinaryRegReg(accumulator, loaded, MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(MicroReg::intReg(10), 0, accumulator, MicroOpBits::B64);
        builder.emitRet();
        // Live layout differs from slot order and contains an erased prefix.
        builder.instructions().erase(erasedPrefix);
        builder.instructions().insertSyntheticBefore(builder.operands(), load, MicroInstrOpcode::Nop, {});

        SWC_RESULT(runInstCombinePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegMem) != (gap == 15 ? 1 : 0))
            return Result::Error;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != (gap == 15 ? 0 : 1))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_InPlaceWindowIncludesAnchor)
{
    for (const uint32_t gap : {29u, 30u})
    {
        const MicroReg accumulator = MicroReg::virtualIntReg(1);
        const MicroReg temporary   = MicroReg::virtualIntReg(2);
        MicroBuilder   builder(ctx);
        for (uint32_t i = 0; i < 24; ++i)
            builder.emitNop();
        builder.emitLoadRegReg(accumulator, MicroReg::intReg(9), MicroOpBits::B64);
        builder.emitLoadRegReg(temporary, accumulator, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(temporary, ApInt(3, 64), MicroOp::Add, MicroOpBits::B64);
        for (uint32_t i = 0; i < gap; ++i)
            builder.emitNop();
        builder.emitLoadRegReg(accumulator, temporary, MicroOpBits::B64);
        builder.emitLoadMemReg(MicroReg::intReg(8), 0, accumulator, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != (gap == 29 ? 1 : 3))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_VectorPlans_KeepFreshRegistersAcrossRollback)
{
    for (const bool rejectedPrefix : {false, true})
    {
        constexpr MicroReg base = MicroReg::virtualIntReg(1);
        MicroBuilder       builder(ctx);
        builder.emitLoadRegReg(base, CallConv::get(CallConvKind::Swag).stackPointer, MicroOpBits::B64);
        if (rejectedPrefix)
        {
            // Four different immediates require more instructions than their
            // stores and load. The rejected plan must release its scratch names.
            for (uint32_t lane = 0; lane < 4; ++lane)
                builder.emitLoadMemImm(base, 0x20 + lane * 4, ApInt(lane + 1, 32), MicroOpBits::B32);
            builder.emitLoadVecRegMem(MicroReg::virtualFloatReg(3), base, 0x20, MicroOpBits::B128);
        }
        for (uint32_t group = 0; group < 2; ++group)
        {
            for (uint32_t lane = 0; lane < 4; ++lane)
                builder.emitLoadMemImm(base, 0x40 + group * 0x20 + lane * 4, ApInt(7 + group * 2, 32), MicroOpBits::B32);
            builder.emitLoadVecRegMem(MicroReg::virtualFloatReg(group + 1), base, 0x40 + group * 0x20, MicroOpBits::B128);
        }
        // The first plan must also respect registers occurring later in the IR.
        builder.emitLoadRegImm(MicroReg::virtualIntReg(900), ApInt(1234, 64), MicroOpBits::B64);
        builder.emitClearReg(MicroReg::virtualFloatReg(800), MicroOpBits::B128);
        builder.emitRet();

        std::unordered_set<uint32_t> originalRefs;
        for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
            originalRefs.insert(it.current.get());
        SWC_RESULT(runInstCombinePass(builder));

        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) != (rejectedPrefix ? 4 : 0) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) != (rejectedPrefix ? 1 : 0) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::VecShuffleRegRegImm) != 2)
            return Result::Error;

        std::unordered_set<uint32_t> generatedInts;
        std::unordered_set<uint32_t> generatedFloats;
        for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
        {
            if (originalRefs.contains(it.current.get()))
                continue;
            const auto useDef = it->collectUseDef(builder.operands(), nullptr);
            for (const MicroReg reg : useDef.defs)
            {
                if (reg.isVirtualInt() && (reg.index() <= 900 || !generatedInts.insert(reg.index()).second))
                    return Result::Error;
                if (reg.isVirtualFloat() && (reg.index() <= 800 || !generatedFloats.insert(reg.index()).second))
                    return Result::Error;
            }
        }
        if (generatedInts.size() != 2 || !generatedInts.contains(901) || !generatedInts.contains(902) ||
            generatedFloats.size() != 2 || !generatedFloats.contains(801))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_ComplementaryShiftsToRotate)
{
    for (const MicroOpBits shiftBits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
        for (const bool narrow : {false, true})
            for (const bool leftFirst : {false, true})
                for (const bool resultCopy : {false, true})
                    for (uint32_t test = 0; test < 8; ++test)
                    {
                        if (narrow && shiftBits != MicroOpBits::B64)
                            continue;
                        const MicroOpBits  bits = narrow ? MicroOpBits::B32 : shiftBits;
                        MicroBuilder       builder(ctx);
                        constexpr MicroReg source = MicroReg::virtualIntReg(1);
                        constexpr MicroReg alias  = MicroReg::virtualIntReg(2);
                        constexpr MicroReg lhs    = MicroReg::virtualIntReg(3);
                        constexpr MicroReg rhs    = MicroReg::virtualIntReg(4);
                        constexpr MicroReg output = MicroReg::virtualIntReg(5);
                        const MicroOp      first  = leftFirst ? MicroOp::ShiftLeft : MicroOp::ShiftRight;
                        const MicroOp      second = leftFirst ? MicroOp::ShiftRight : MicroOp::ShiftLeft;
                        builder.emitLoadRegMem(source, MicroReg::intReg(8), 0, narrow && test != 6 ? MicroOpBits::B32 : shiftBits);
                        builder.emitLoadRegReg(alias, source, MicroOpBits::B64);
                        // Test 7 reads the shifted values through qword copies.
                        builder.emitLoadRegReg(lhs, alias, test == 7 ? MicroOpBits::B64 : shiftBits);
                        builder.emitOpBinaryRegImm(lhs, ApInt(6, 64), first, shiftBits);
                        if (test == 1)
                            builder.emitSetCondReg(MicroReg::virtualIntReg(6), MicroCond::Zero);
                        if (test == 3)
                            builder.emitLoadMemReg(MicroReg::intReg(9), 0, lhs, shiftBits);
                        if (test == 4)
                            builder.emitLoadRegMem(alias, MicroReg::intReg(8), 8, shiftBits);
                        builder.emitLoadRegReg(rhs, alias, test == 7 ? MicroOpBits::B64 : shiftBits);
                        builder.emitOpBinaryRegImm(rhs, ApInt(getNumBits(bits) - (test == 5 ? 7 : 6), 64), second, shiftBits);
                        const MicroReg dst = resultCopy ? output : lhs;
                        if (resultCopy)
                            builder.emitLoadRegReg(output, lhs, shiftBits);
                        builder.emitOpBinaryRegReg(dst, rhs, MicroOp::Or, bits);
                        if (test == 2)
                            builder.emitSetCondReg(MicroReg::virtualIntReg(7), MicroCond::Zero);
                        builder.emitLoadMemReg(MicroReg::intReg(9), 8, dst, bits);
                        builder.emitRet();
                        SWC_RESULT(runInstCombinePass(builder));
                        uint32_t rotates = 0;
                        for (const MicroInstr& inst : builder.instructions().view())
                        {
                            const auto* ops = inst.ops(builder.operands());
                            if (inst.op == MicroInstrOpcode::OpBinaryRegImm &&
                                (ops[2].microOp == MicroOp::RotateLeft || ops[2].microOp == MicroOp::RotateRight))
                            {
                                ++rotates;
                                if (ops[1].opBits != bits || ops[3].valueU64 != 6)
                                    return Result::Error;
                            }
                        }
                        const bool expected = test == 0 || test == 7 || (test == 6 && !narrow);
                        if (rotates != (expected ? 1u : 0u))
                            return Result::Error;
                    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    uint32_t countUnaryMicroOp(const MicroBuilder& builder, MicroOp op)
    {
        uint32_t count = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpUnaryReg && ops && ops[2].microOp == op)
                ++count;
        }
        return count;
    }
}

SWC_TEST_BEGIN(InstCombine_SignExtendOfLoad_FoldsIntoLoad)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg v1   = MicroReg::virtualIntReg(2);
    constexpr MicroReg v2   = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(v1, base, 8, MicroOpBits::B32);
    builder.emitLoadSignedExtendRegReg(v2, v1, MicroOpBits::B64, MicroOpBits::B32);
    builder.emitLoadMemReg(base, 16, v2, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadSignedExtRegMem) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_ZeroExtendOfByteLoad_FoldsIntoLoad)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg v1   = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(v1, base, 3, MicroOpBits::B8);
    builder.emitLoadZeroExtendRegReg(v1, v1, MicroOpBits::B32, MicroOpBits::B8);
    builder.emitLoadMemReg(base, 16, v1, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegMem) != 1)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The loaded value has a second reader: the load stays, and the extension is
// not folded into it. Both readers take the word only, so the load itself may
// zero-extend.
SWC_TEST_BEGIN(InstCombine_ExtendOfSharedLoad_Kept)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg v1   = MicroReg::virtualIntReg(2);
    constexpr MicroReg v2   = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(v1, base, 8, MicroOpBits::B16);
    builder.emitLoadSignedExtendRegReg(v2, v1, MicroOpBits::B64, MicroOpBits::B16);
    builder.emitLoadMemReg(base, 16, v2, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 24, v1, MicroOpBits::B16);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    const uint32_t loads = Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) +
                           Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegMem);
    if (loads != 1 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadSignedExtRegMem) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadSignedExtRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A byte load read only as a byte loads with movzx: the narrow load would
// merge into whatever the register held before.
SWC_TEST_BEGIN(InstCombine_ByteLoadReadAsByte_ZeroExtends)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg index = MicroReg::virtualIntReg(2);
    constexpr MicroReg value = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadAmcRegMem(value, MicroOpBits::B8, base, index, 1, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(value, ApInt(0x30, 64), MicroOp::Subtract, MicroOpBits::B8);
    builder.emitLoadMemReg(base, 8, value, MicroOpBits::B8);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtAmcRegMem) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A byte sum lowered one copy and one byte add per term, as `n = a + b + ...`
// over bytes is: the first load is read as a byte only, through the whole chain.
SWC_TEST_BEGIN(InstCombine_ByteLoadThroughByteSumChain_ZeroExtends)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg term = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    MicroReg sum = MicroReg::virtualIntReg(10);
    builder.emitLoadRegMem(sum, base, 0, MicroOpBits::B8);
    for (uint32_t i = 1; i < 8; ++i)
    {
        builder.emitLoadZeroExtendRegMem(term, base, i, MicroOpBits::B32, MicroOpBits::B8);
        builder.emitOpBinaryRegReg(sum, term, MicroOp::Add, MicroOpBits::B8);
        const MicroReg next = MicroReg::virtualIntReg(10 + i);
        builder.emitLoadRegReg(next, sum, i < 5 ? MicroOpBits::B8 : MicroOpBits::B64);
        sum = next;
    }
    builder.emitCmpRegImm(sum, ApInt(3, 64), MicroOpBits::B8);
    builder.emitSetCondReg(MicroReg::virtualIntReg(30), MicroCond::Equal);
    builder.emitLoadMemReg(base, 16, MicroReg::virtualIntReg(30), MicroOpBits::B8);
    builder.emitRet();

    // The byte copies widen first; the load waits for a quiet sweep.
    for (uint32_t sweep = 0; sweep < 3; ++sweep)
        SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A byte copy followed by more byte updates than the demand walk follows,
// then read whole: the bits above the byte are the register's old ones and
// they are read, so the copy keeps its width however long the chain.
SWC_TEST_BEGIN(InstCombine_ByteCopyUnderLongByteChainReadWhole_Kept)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg src   = MicroReg::virtualIntReg(2);
    constexpr MicroReg value = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
    builder.emitLoadRegMem(src, base, 8, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 32, value, MicroOpBits::B64);
    builder.emitLoadRegReg(value, src, MicroOpBits::B8);
    for (uint32_t i = 0; i < 40; ++i)
        builder.emitOpBinaryRegReg(value, src, MicroOp::Add, MicroOpBits::B8);
    builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
    builder.emitRet();

    for (uint32_t sweep = 0; sweep < 3; ++sweep)
        SWC_RESULT(runInstCombinePass(builder));

    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadRegReg && ops && ops[0].reg == value && ops[2].opBits != MicroOpBits::B8)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A byte load whose register is then read whole keeps the narrow load: the
// bits above the byte are the ones the register held, and they are read.
SWC_TEST_BEGIN(InstCombine_ByteLoadReadWhole_Kept)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg value = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
    builder.emitLoadRegMem(value, base, 8, MicroOpBits::B8);
    builder.emitLoadMemReg(base, 24, value, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegMem) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A compare of a constant decides the setcc after it: `b = true` in an arm.
SWC_TEST_BEGIN(InstCombine_KnownCompareSetcc_BecomesByteConstant)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg one  = MicroReg::virtualIntReg(2);
    constexpr MicroReg flag = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegImm(one, ApInt(1, 64), MicroOpBits::B64);
    builder.emitCmpRegImm(one, ApInt(0, 64), MicroOpBits::B8);
    builder.emitSetCondReg(flag, MicroCond::NotEqual);
    builder.emitLoadMemReg(base, 0, flag, MicroOpBits::B8);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::SetCondReg) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// `t = x; t &= 1; cmp t, 0` is a test of the low bit of x: the parity check of a Collatz step.
SWC_TEST_BEGIN(InstCombine_MaskCompareZero_BecomesTest)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg value  = MicroReg::virtualIntReg(2);
    constexpr MicroReg masked = MicroReg::virtualIntReg(3);
    constexpr MicroReg flag   = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
    builder.emitLoadRegReg(masked, value, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(masked, ApInt(1, 64), MicroOp::And, MicroOpBits::B32);
    builder.emitCmpRegImm(masked, ApInt(0, 64), MicroOpBits::B64);
    builder.emitSetCondReg(flag, MicroCond::NotEqual);
    builder.emitLoadMemReg(base, 8, flag, MicroOpBits::B8);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::TestRegImm) != 1)
        return Result::Error;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::TestRegImm)
            continue;
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (ops[0].reg != value || ops[1].opBits != MicroOpBits::B32 || ops[2].valueU64 != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The Collatz step `x = (x & 1) ? 3 * x + 1 : x >> 1` halves a copy of x and tests its low
// bit for the select. The halving moves onto the test and its carry answers it. The halved
// copy read before the test, or a reader that is not a select, keeps the test.
SWC_TEST_BEGIN(InstCombine_LowBitTestReusesShiftCarry)
{
    enum class Case : uint8_t
    {
        SelectEqual,
        SelectNotEqual,
        HalfReadBeforeTest,
        SetccReader,
    };

    for (const Case variant : {Case::SelectEqual, Case::SelectNotEqual, Case::HalfReadBeforeTest, Case::SetccReader})
    {
        constexpr MicroReg base  = MicroReg::virtualIntReg(1);
        constexpr MicroReg value = MicroReg::virtualIntReg(2);
        constexpr MicroReg half  = MicroReg::virtualIntReg(3);
        constexpr MicroReg odd   = MicroReg::virtualIntReg(4);
        constexpr MicroReg flag  = MicroReg::virtualIntReg(5);
        MicroBuilder       builder(ctx);

        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
        builder.emitLoadAddressAmcRegMem(odd, MicroOpBits::B64, value, value, 2, 1, MicroOpBits::B64);
        builder.emitLoadRegReg(half, value, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(half, ApInt(1, 64), MicroOp::ShiftRight, MicroOpBits::B64);
        if (variant == Case::HalfReadBeforeTest)
            builder.emitLoadMemReg(base, 16, half, MicroOpBits::B64);
        const MicroCond selectCond = variant == Case::SelectNotEqual ? MicroCond::NotEqual : MicroCond::Equal;
        if (variant == Case::SetccReader)
            builder.emitSetCondReg(flag, MicroCond::Equal);
        else
            builder.emitLoadCondRegReg(odd, half, selectCond, MicroOpBits::B64);
        const MicroInstrRef readerRef  = builder.instructions().lastInstructionRef();
        MicroInstrOperand   testOps[3] = {};
        testOps[0].reg                 = value;
        testOps[1].opBits              = MicroOpBits::B32;
        testOps[2].setImmediateValue(ApInt(1, 64));
        builder.instructions().insertDerivedBefore(builder.operands(), readerRef, MicroInstrOpcode::TestRegImm, std::span(testOps, 3));
        builder.emitLoadMemReg(base, 8, variant == Case::SetccReader ? flag : odd, variant == Case::SetccReader ? MicroOpBits::B8 : MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));

        const bool folded = variant == Case::SelectEqual || variant == Case::SelectNotEqual;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::TestRegImm) != (folded ? 0u : 1u) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 1)
            return Result::Error;
        if (!folded)
            continue;

        // The shift now sits right before the select, which reads the carry.
        const MicroInstrRef      shiftRef = builder.instructions().findPreviousInstructionRef(readerRef);
        const MicroInstr*        shift    = builder.instructions().ptr(shiftRef);
        const MicroInstrOperand* shiftOps = shift->ops(builder.operands());
        if (shift->op != MicroInstrOpcode::OpBinaryRegImm || shiftOps[0].reg != half || shiftOps[2].microOp != MicroOp::ShiftRight)
            return Result::Error;
        const MicroInstrOperand* selectOps = builder.instructions().ptr(readerRef)->ops(builder.operands());
        if (selectOps[2].cpuCond != (variant == Case::SelectEqual ? MicroCond::AboveOrEqual : MicroCond::Below))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The masked value is also stored, so the and stays and so does its compare.
SWC_TEST_BEGIN(InstCombine_MaskCompareZeroWithReadMask_Kept)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg masked = MicroReg::virtualIntReg(2);
    constexpr MicroReg flag   = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(masked, base, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(masked, ApInt(6, 64), MicroOp::And, MicroOpBits::B32);
    builder.emitLoadMemReg(base, 16, masked, MicroOpBits::B32);
    builder.emitCmpRegImm(masked, ApInt(0, 64), MicroOpBits::B32);
    builder.emitSetCondReg(flag, MicroCond::NotEqual);
    builder.emitLoadMemReg(base, 8, flag, MicroOpBits::B8);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::TestRegImm) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A 32-bit mask of the sign bit compared at 64 bits leaves a clear sign flag, which a 32-bit
// test would set: the compare stays.
SWC_TEST_BEGIN(InstCombine_MaskCompareZeroOfNarrowSignBit_Kept)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg masked = MicroReg::virtualIntReg(2);
    constexpr MicroReg flag   = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(masked, base, 0, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(masked, ApInt(0x80000000, 64), MicroOp::And, MicroOpBits::B32);
    builder.emitCmpRegImm(masked, ApInt(0, 64), MicroOpBits::B64);
    builder.emitSetCondReg(flag, MicroCond::Less);
    builder.emitLoadMemReg(base, 8, flag, MicroOpBits::B8);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::TestRegImm) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The flags of the known compare also reach a branch: the compare stays.
SWC_TEST_BEGIN(InstCombine_KnownCompareSetccWithLiveFlags_Kept)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg one  = MicroReg::virtualIntReg(2);
    constexpr MicroReg flag = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);
    const auto         done = builder.createLabel();

    builder.emitLoadRegImm(one, ApInt(1, 64), MicroOpBits::B64);
    builder.emitCmpRegImm(one, ApInt(0, 64), MicroOpBits::B8);
    builder.emitSetCondReg(flag, MicroCond::NotEqual);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, done);
    builder.emitLoadMemReg(base, 0, flag, MicroOpBits::B8);
    builder.placeLabel(done);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// ~(x - 1) -> -x
SWC_TEST_BEGIN(InstCombine_ComplementOfDecrement_BecomesNegate)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg v1   = MicroReg::virtualIntReg(2);
    constexpr MicroReg v2   = MicroReg::virtualIntReg(3);
    constexpr MicroReg v3   = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(v1, base, 0, MicroOpBits::B64);
    builder.emitLoadAddressRegMem(v2, v1, UINT64_MAX, MicroOpBits::B64);
    builder.emitLoadRegReg(v3, v2, MicroOpBits::B64);
    builder.emitOpUnaryReg(v3, MicroOp::BitwiseNot, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 8, v3, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (countUnaryMicroOp(builder, MicroOp::Negate) != 1 || countUnaryMicroOp(builder, MicroOp::BitwiseNot) != 0)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The decrement is read elsewhere: the complement stays.
SWC_TEST_BEGIN(InstCombine_ComplementOfSharedDecrement_Kept)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg v1   = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(v1, base, 0, MicroOpBits::B32);
    builder.emitOpBinaryRegImm(v1, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B32);
    builder.emitLoadMemReg(base, 4, v1, MicroOpBits::B32);
    builder.emitOpUnaryReg(v1, MicroOp::BitwiseNot, MicroOpBits::B32);
    builder.emitLoadMemReg(base, 8, v1, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (countUnaryMicroOp(builder, MicroOp::BitwiseNot) != 1 || countUnaryMicroOp(builder, MicroOp::Negate) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The widened boolean only reaches a byte copy and a join nothing else reads
// through: its extension is dead.
SWC_TEST_BEGIN(InstCombine_ExtendReadThroughJoinAsByte_Erased)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg value  = MicroReg::virtualIntReg(2);
    constexpr MicroReg first  = MicroReg::virtualIntReg(3);
    constexpr MicroReg merged = MicroReg::virtualIntReg(4);
    constexpr MicroReg second = MicroReg::virtualIntReg(5);
    constexpr MicroReg wide   = MicroReg::virtualIntReg(6);
    MicroBuilder       builder(ctx);
    const auto         label = builder.createLabel();

    builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
    builder.emitCmpRegImm(value, ApInt(0, 64), MicroOpBits::B64);
    builder.emitSetCondReg(first, MicroCond::NotEqual);
    builder.emitLoadRegReg(merged, first, MicroOpBits::B8);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, label);
    builder.emitCmpRegImm(value, ApInt(1, 64), MicroOpBits::B64);
    builder.emitSetCondReg(second, MicroCond::Equal);
    builder.emitLoadZeroExtendRegReg(second, second, MicroOpBits::B32, MicroOpBits::B8);
    builder.emitLoadRegReg(merged, second, MicroOpBits::B8);
    builder.placeLabel(label);
    builder.emitLoadZeroExtendRegReg(wide, merged, MicroOpBits::B64, MicroOpBits::B8);
    builder.emitLoadMemReg(base, 8, wide, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    bool hasLoadRegRegBits(const MicroBuilder& builder, MicroReg dst, MicroOpBits bits)
    {
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadRegReg && ops && ops[0].reg == dst && ops[2].opBits == bits)
                return true;
        }
        return false;
    }
}

// A byte selected on two paths and read back only as a byte is moved whole:
// the copy writes the full register, the constant a dword.
SWC_TEST_BEGIN(InstCombine_ByteSelectReadAsByte_WidensToWholeRegister)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg value  = MicroReg::virtualIntReg(2);
    constexpr MicroReg merged = MicroReg::virtualIntReg(3);
    constexpr MicroReg wide   = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);
    const auto         other = builder.createLabel();
    const auto         done  = builder.createLabel();

    builder.emitLoadRegMem(value, base, 0, MicroOpBits::B8);
    builder.emitCmpRegImm(value, ApInt(3, 64), MicroOpBits::B8);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, other);
    builder.emitLoadRegImm(merged, ApInt(0xFF, 64), MicroOpBits::B8);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
    builder.placeLabel(other);
    builder.emitLoadRegReg(merged, value, MicroOpBits::B8);
    builder.placeLabel(done);
    builder.emitLoadZeroExtendRegReg(wide, merged, MicroOpBits::B64, MicroOpBits::B8);
    builder.emitLoadMemReg(base, 8, wide, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (!hasLoadRegRegBits(builder, merged, MicroOpBits::B64))
        return Result::Error;
    bool wideImmediate = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadRegImm && ops && ops[0].reg == merged)
            wideImmediate = ops[1].opBits == MicroOpBits::B32 && ops[2].valueU64 == 0xFF;
    }
    if (!wideImmediate)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // A byte select inside four nested guarded loops whose only reader is a byte store:
    // the register the select writes is carried around every header, so its
    // demand passes one phi per loop and per join.
    void emitByteSelectInLoopNest(MicroBuilder& builder, MicroReg base, MicroReg merged)
    {
        constexpr MicroReg value    = MicroReg::virtualIntReg(2);
        constexpr uint32_t numLoops = 4;
        constexpr MicroReg limit    = MicroReg::virtualIntReg(9);
        MicroReg           counters[numLoops];
        MicroLabelRef      heads[numLoops];
        MicroLabelRef      skips[numLoops];
        for (uint32_t loop = 0; loop < numLoops; ++loop)
        {
            counters[loop] = MicroReg::virtualIntReg(10 + loop);
            heads[loop]    = builder.createLabel();
            skips[loop]    = builder.createLabel();
        }
        const auto other = builder.createLabel();
        const auto done  = builder.createLabel();

        // Each loop is guarded, as rotated loops are: its exit and its skip
        // merge the carried register once more.
        builder.emitLoadRegMem(limit, base, 16, MicroOpBits::B64);
        for (uint32_t loop = 0; loop < numLoops; ++loop)
        {
            builder.emitLoadRegImm(counters[loop], ApInt(0, 64), MicroOpBits::B64);
            builder.emitCmpRegImm(limit, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, skips[loop]);
            builder.placeLabel(heads[loop]);
        }
        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B8);
        builder.emitCmpRegImm(value, ApInt(3, 64), MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, other);
        builder.emitLoadRegImm(merged, ApInt(1, 64), MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
        builder.placeLabel(other);
        builder.emitLoadRegImm(merged, ApInt(0, 64), MicroOpBits::B8);
        builder.placeLabel(done);
        builder.emitLoadMemReg(base, 8, merged, MicroOpBits::B8);
        for (uint32_t loop = numLoops; loop-- > 0;)
        {
            builder.emitOpBinaryRegImm(counters[loop], ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegReg(counters[loop], limit, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, heads[loop]);
            builder.placeLabel(skips[loop]);
        }
        builder.emitRet();
    }
}

// The phis a loop nest puts on the carried register are no nesting of the
// demand: the byte constants still widen to dwords.
SWC_TEST_BEGIN(InstCombine_ByteSelectInLoopNest_WidensToWholeRegister)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg merged = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);
    emitByteSelectInLoopNest(builder, base, merged);

    SWC_RESULT(runInstCombinePass(builder));

    uint32_t wideConstants = 0;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadRegImm && ops && ops[0].reg == merged)
        {
            if (ops[1].opBits != MicroOpBits::B32)
                return Result::Error;
            ++wideConstants;
        }
    }
    if (wideConstants != 2)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The joined byte is read at 32 bits: the byte writes keep their width.
SWC_TEST_BEGIN(InstCombine_ByteSelectReadWide_Kept)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg value  = MicroReg::virtualIntReg(2);
    constexpr MicroReg merged = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);
    const auto         other = builder.createLabel();
    const auto         done  = builder.createLabel();

    builder.emitLoadRegMem(merged, base, 16, MicroOpBits::B32);
    builder.emitLoadRegMem(value, base, 0, MicroOpBits::B8);
    builder.emitCmpRegImm(value, ApInt(3, 64), MicroOpBits::B8);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, other);
    builder.emitLoadRegImm(merged, ApInt(0x7F, 64), MicroOpBits::B8);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
    builder.placeLabel(other);
    builder.emitLoadRegReg(merged, value, MicroOpBits::B8);
    builder.placeLabel(done);
    builder.emitLoadMemReg(base, 8, merged, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (!hasLoadRegRegBits(builder, merged, MicroOpBits::B8))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // fb = sp; x, y read from the frame; [fb] = 0; [fb] = x; [fb + 4] = y; v = [fb]
    void emitPairThroughFrame(MicroBuilder& builder, bool escape)
    {
        constexpr MicroReg fb    = MicroReg::virtualIntReg(1);
        constexpr MicroReg x     = MicroReg::virtualIntReg(2);
        constexpr MicroReg y     = MicroReg::virtualIntReg(3);
        constexpr MicroReg value = MicroReg::virtualIntReg(4);
        constexpr MicroReg addr  = MicroReg::virtualIntReg(5);

        builder.emitLoadRegReg(fb, CallConv::get(CallConvKind::Swag).stackPointer, MicroOpBits::B64);
        builder.emitLoadRegMem(x, fb, 32, MicroOpBits::B32);
        builder.emitLoadRegMem(y, fb, 36, MicroOpBits::B32);
        builder.emitLoadMemImm(fb, 0, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
        builder.emitLoadMemReg(fb, 0, x, MicroOpBits::B32);
        builder.emitLoadMemReg(fb, 4, y, MicroOpBits::B32);
        if (escape)
        {
            builder.emitLoadAddressRegMem(addr, fb, 0, MicroOpBits::B64);
            builder.emitLoadMemReg(fb, 24, addr, MicroOpBits::B64);
        }
        builder.emitLoadRegMem(value, fb, 0, MicroOpBits::B64);
        builder.emitLoadMemReg(fb, 16, value, MicroOpBits::B64);
        builder.emitRet();
    }
}

SWC_TEST_BEGIN(InstCombine_PairBuiltInFrame_AssembledInRegister)
{
    MicroBuilder builder(ctx);
    emitPairThroughFrame(builder, false);

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 2)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) != 0)
        return Result::Error;
    if (countBinaryMicroOp(builder, MicroOp::Or) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The slot's address escapes: the aggregate stays in memory.
SWC_TEST_BEGIN(InstCombine_PairWithEscapedSlot_Kept)
{
    MicroBuilder builder(ctx);
    emitPairThroughFrame(builder, true);

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 3)
        return Result::Error;
    if (countBinaryMicroOp(builder, MicroOp::Or) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A boolean merged from two setcc results stays a byte: branch
// simplification reads those merges at byte width.
SWC_TEST_BEGIN(InstCombine_BooleanMergeCopy_KeepsByteWidth)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg value  = MicroReg::virtualIntReg(2);
    constexpr MicroReg first  = MicroReg::virtualIntReg(3);
    constexpr MicroReg second = MicroReg::virtualIntReg(4);
    constexpr MicroReg merged = MicroReg::virtualIntReg(5);
    constexpr MicroReg wide   = MicroReg::virtualIntReg(6);
    MicroBuilder       builder(ctx);
    const auto         done = builder.createLabel();

    builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
    builder.emitCmpRegImm(value, ApInt(0, 64), MicroOpBits::B64);
    builder.emitSetCondReg(first, MicroCond::NotEqual);
    builder.emitLoadRegReg(merged, first, MicroOpBits::B8);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, done);
    builder.emitCmpRegImm(value, ApInt(5, 64), MicroOpBits::B64);
    builder.emitSetCondReg(second, MicroCond::Less);
    builder.emitLoadRegReg(merged, second, MicroOpBits::B8);
    builder.placeLabel(done);
    builder.emitLoadZeroExtendRegReg(wide, merged, MicroOpBits::B64, MicroOpBits::B8);
    builder.emitLoadMemReg(base, 8, wide, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (hasLoadRegRegBits(builder, merged, MicroOpBits::B32) || !hasLoadRegRegBits(builder, merged, MicroOpBits::B8))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// cmp's left operand loaded just before it: the compare reads memory.
SWC_TEST_BEGIN(InstCombine_LeftCompareLoad_FoldsIntoMemoryCompare)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg left  = MicroReg::virtualIntReg(2);
    constexpr MicroReg right = MicroReg::virtualIntReg(3);
    constexpr MicroReg flag  = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(right, base, 8, MicroOpBits::B8);
    builder.emitLoadRegMem(left, base, 2, MicroOpBits::B8);
    builder.emitCmpRegReg(left, right, MicroOpBits::B8);
    builder.emitSetCondReg(flag, MicroCond::Less);
    builder.emitLoadMemReg(base, 16, flag, MicroOpBits::B8);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpMemReg) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    void emitNetworkOrderBytes(MicroBuilder& builder, bool interveningStore, bool nonAdjacent)
    {
        constexpr MicroReg base  = MicroReg::virtualIntReg(1);
        constexpr MicroReg index = MicroReg::virtualIntReg(2);
        constexpr MicroReg word  = MicroReg::virtualIntReg(3);
        constexpr MicroReg next  = MicroReg::virtualIntReg(4);

        builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(index, MicroReg::intReg(2), MicroOpBits::B64);
        const auto byteLoad = [&](MicroReg dst, MicroReg atIndex, uint64_t displacement) {
            builder.emitLoadAmcRegMem(dst, MicroOpBits::B64, base, atIndex, 1, displacement, MicroOpBits::B8);
            builder.instructions().ptr(builder.instructions().lastInstructionRef())->op = MicroInstrOpcode::LoadZeroExtAmcRegMem;
        };

        byteLoad(word, index, 0);
        builder.emitOpBinaryRegImm(word, ApInt(24, 64), MicroOp::ShiftLeft, MicroOpBits::B64);
        if (interveningStore)
            builder.emitLoadMemImm(base, 0, ApInt(0x12, 8), MicroOpBits::B8);
        byteLoad(next, index, 1);
        builder.emitOpBinaryRegImm(next, ApInt(16, 64), MicroOp::ShiftLeft, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(word, next, MicroOp::Or, MicroOpBits::B64);
        byteLoad(next, index, nonAdjacent ? 4 : 2);
        builder.emitOpBinaryRegImm(next, ApInt(8, 64), MicroOp::ShiftLeft, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(word, next, MicroOp::Or, MicroOpBits::B64);
        byteLoad(next, index, 3);
        builder.emitOpBinaryRegReg(word, next, MicroOp::Or, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 8, word, MicroOpBits::B64);
        builder.emitRet();
    }
}

SWC_TEST_BEGIN(InstCombine_AdjacentByteLoads_BecomeDwordSwap)
{
    MicroBuilder builder(ctx);
    emitNetworkOrderBytes(builder, false, false);
    SWC_RESULT(runInstCombinePass(builder));
    if (countUnaryMicroOp(builder, MicroOp::ByteSwap) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_ByteLoadsWithInterveningStore_Kept)
{
    MicroBuilder builder(ctx);
    emitNetworkOrderBytes(builder, true, false);
    SWC_RESULT(runInstCombinePass(builder));
    if (countUnaryMicroOp(builder, MicroOp::ByteSwap) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_NonAdjacentByteLoads_Kept)
{
    MicroBuilder builder(ctx);
    emitNetworkOrderBytes(builder, false, true);
    SWC_RESULT(runInstCombinePass(builder));
    if (countUnaryMicroOp(builder, MicroOp::ByteSwap) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    void emitComparedIndexedSelect(MicroBuilder& builder, MicroOpBits bits, bool differentCell)
    {
        constexpr MicroReg base     = MicroReg::virtualIntReg(1);
        constexpr MicroReg index    = MicroReg::virtualIntReg(2);
        constexpr MicroReg fallback = MicroReg::virtualIntReg(3);
        constexpr MicroReg result   = MicroReg::virtualIntReg(4);
        constexpr MicroReg temp     = MicroReg::virtualIntReg(5);
        const auto         done     = builder.createLabel();

        builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(index, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(fallback, MicroReg::intReg(3), bits);
        builder.emitLoadRegReg(result, fallback, bits);
        builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, done);
        const MicroInstrRef jumpRef       = builder.instructions().lastInstructionRef();
        MicroInstrOperand   compareOps[7] = {};
        compareOps[0].reg                 = base;
        compareOps[1].reg                 = index;
        compareOps[2].reg                 = fallback;
        compareOps[3].opBits              = MicroOpBits::B64;
        compareOps[4].opBits              = bits;
        compareOps[5].valueU64            = 8;
        compareOps[6].valueU64            = 0;
        builder.instructions().insertDerivedBefore(builder.operands(), jumpRef, MicroInstrOpcode::CmpAmcReg, compareOps);
        builder.emitLoadAmcRegMem(temp, bits, base, index, 8, differentCell ? 8 : 0, MicroOpBits::B64);
        builder.emitLoadRegReg(result, temp, bits);
        builder.placeLabel(done);
        builder.emitLoadMemReg(base, 16, result, bits);
        builder.emitRet();
    }
}

SWC_TEST_BEGIN(InstCombine_ComparedIndexedSelect_UsesOneLoadAndCmov)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        MicroBuilder builder(ctx);
        emitComparedIndexedSelect(builder, bits, false);
        SWC_RESULT(runInstCombinePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpAmcReg) != 0 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 0 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 1 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_ComparedIndexedSelectDifferentCell_KeepsBranch)
{
    MicroBuilder builder(ctx);
    emitComparedIndexedSelect(builder, MicroOpBits::B64, true);
    SWC_RESULT(runInstCombinePass(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::JumpCond) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    void emitComparedIndexedReload(MicroBuilder& builder, MicroOpBits bits, bool differentCell)
    {
        constexpr MicroReg base  = MicroReg::virtualIntReg(1);
        constexpr MicroReg index = MicroReg::virtualIntReg(2);
        constexpr MicroReg other = MicroReg::virtualIntReg(3);
        constexpr MicroReg value = MicroReg::virtualIntReg(4);
        const auto         done  = builder.createLabel();

        builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(index, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(other, MicroReg::intReg(3), bits);
        builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, done);
        const MicroInstrRef jumpRef       = builder.instructions().lastInstructionRef();
        MicroInstrOperand   compareOps[7] = {};
        compareOps[0].reg                 = base;
        compareOps[1].reg                 = index;
        compareOps[2].reg                 = other;
        compareOps[3].opBits              = MicroOpBits::B64;
        compareOps[4].opBits              = bits;
        compareOps[5].valueU64            = 8;
        compareOps[6].valueU64            = 0;
        builder.instructions().insertDerivedBefore(builder.operands(), jumpRef, MicroInstrOpcode::CmpAmcReg, compareOps);
        builder.emitLoadAmcRegMem(value, bits, base, index, 8, differentCell ? 8 : 0, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 16, value, bits);
        builder.placeLabel(done);
        builder.emitRet();
    }
}

SWC_TEST_BEGIN(InstCombine_ComparedIndexedReload_ReusesMemoryRead)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        MicroBuilder builder(ctx);
        emitComparedIndexedReload(builder, bits, false);
        SWC_RESULT(runInstCombinePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpAmcReg) != 0 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 1 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 1 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 4)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_ComparedIndexedReloadDifferentCell_KeepsCompare)
{
    MicroBuilder builder(ctx);
    emitComparedIndexedReload(builder, MicroOpBits::B64, true);
    SWC_RESULT(runInstCombinePass(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpAmcReg) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A scan's exit retains the last compared cell through a second read-only
// scan. Writes before the comparison are harmless; writes on any intervening
// path, a bypass of the comparison, and changed addresses keep the reload.
SWC_TEST_BEGIN(InstCombine_ComparedIndexedReloadAcrossScans_ProvesEveryPath)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const uint32_t mode : {0u, 1u, 2u, 3u, 4u, 5u, 6u, 7u, 8u, 9u, 10u, 11u, 12u, 13u, 14u, 15u})
        {
            constexpr MicroReg base  = MicroReg::virtualIntReg(1);
            constexpr MicroReg index = MicroReg::virtualIntReg(2);
            constexpr MicroReg other = MicroReg::virtualIntReg(3);
            constexpr MicroReg value = MicroReg::virtualIntReg(4);
            MicroBuilder       builder(ctx);
            const auto         scan   = builder.createLabel();
            const auto         exit   = builder.createLabel();
            const auto         second = builder.createLabel();
            const auto         reload = builder.createLabel();
            builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
            builder.emitLoadRegReg(index, MicroReg::intReg(2), MicroOpBits::B64);
            builder.emitLoadRegReg(other, MicroReg::intReg(3), bits);
            if (mode == 14)
            {
                builder.emitLoadLabelAddress(value, exit);
                builder.emitLoadMemReg(base, 24, value, MicroOpBits::B64);
            }
            if (mode == 4)
            {
                builder.emitCmpRegImm(other, ApInt(0, getNumBits(bits)), bits);
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, exit);
            }
            builder.placeLabel(scan);
            builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, exit);
            MicroInstrOperand compare[7] = {};
            compare[0].reg               = base;
            compare[1].reg               = index;
            compare[2].reg               = other;
            compare[3].opBits            = MicroOpBits::B64;
            compare[4].opBits            = bits;
            compare[5].valueU64          = 8;
            builder.instructions().insertDerivedBefore(builder.operands(), builder.instructions().lastInstructionRef(), MicroInstrOpcode::CmpAmcReg, compare);
            if (mode == 7)
                builder.emitLoadMemReg(base, 0, other, bits);
            builder.emitOpBinaryRegImm(index, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, scan);
            builder.placeLabel(exit);
            if (mode == 1)
                builder.emitLoadMemReg(base, 0, other, bits);
            if (mode == 2)
                builder.emitCallReg(base, CallConvKind::Swag);
            if (mode == 15)
                builder.emitLoadVolatileRegMem(other, base, 0, bits);
            if (mode == 3 || mode == 9)
                builder.emitOpBinaryRegImm(mode == 3 ? index : base, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.placeLabel(second);
            builder.emitCmpRegImm(other, ApInt(0, getNumBits(bits)), bits);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, reload);
            if (mode == 8)
                builder.emitLoadMemReg(base, 0, other, bits);
            builder.emitOpBinaryRegImm(other, ApInt(1, getNumBits(bits)), MicroOp::Subtract, bits);
            builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, second);
            builder.placeLabel(reload);
            MicroReg loadBase = base;
            if (mode >= 10)
            {
                loadBase = MicroReg::virtualIntReg(5);
                builder.emitLoadRegReg(loadBase, mode == 11 ? index : base, mode == 12 ? MicroOpBits::B32 : MicroOpBits::B64);
                if (mode == 13)
                    builder.emitOpBinaryRegImm(loadBase, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
            }
            builder.emitLoadAmcRegMem(value, mode == 6 ? MicroOpBits::B16 : bits, loadBase, index, 8, mode == 5 ? 8 : 0, MicroOpBits::B64);
            builder.emitLoadMemReg(base, 16, value, bits);
            builder.emitRet();

            SWC_RESULT(runInstCombinePass(builder));
            const bool reused = mode == 0 || mode == 7 || mode == 10;
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpAmcReg) != (reused ? 0u : 1u) ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 1)
                return Result::Error;
            const auto* load = Backend::Unittest::findFirstOpcode(builder, MicroInstrOpcode::LoadAmcRegMem);
            if (reused && (!load || load->ops(builder.operands())[1].reg != base))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    void emitDelayedIndexUpdate(MicroBuilder& builder, bool compareOnRight, bool extraTempUse)
    {
        constexpr MicroReg index = MicroReg::virtualIntReg(1);
        constexpr MicroReg limit = MicroReg::virtualIntReg(2);
        constexpr MicroReg next  = MicroReg::virtualIntReg(3);
        const auto         done  = builder.createLabel();

        builder.emitLoadRegReg(index, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(limit, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadAddressRegMem(next, index, 1, MicroOpBits::B64);
        builder.emitLoadMemReg(MicroReg::intReg(3), 0, index, MicroOpBits::B64);
        if (extraTempUse)
            builder.emitLoadMemReg(MicroReg::intReg(3), 8, next, MicroOpBits::B64);
        builder.emitLoadRegReg(index, next, MicroOpBits::B64);
        builder.emitCmpRegReg(compareOnRight ? limit : next, compareOnRight ? next : limit, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, done);
        builder.emitLoadMemReg(MicroReg::intReg(3), 16, index, MicroOpBits::B64);
        builder.placeLabel(done);
        builder.emitRet();
    }
}

SWC_TEST_BEGIN(InstCombine_DelayedIndexUpdate_RemovesEarlyAddress)
{
    for (const bool compareOnRight : {false, true})
    {
        MicroBuilder builder(ctx);
        emitDelayedIndexUpdate(builder, compareOnRight, false);
        SWC_RESULT(runInstCombinePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != 0 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 1 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_DelayedIndexUpdateWithExtraUse_KeepsAddress)
{
    MicroBuilder builder(ctx);
    emitDelayedIndexUpdate(builder, false, true);
    SWC_RESULT(runInstCombinePass(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Folding the right operand would reverse the compare: it stays a register.
SWC_TEST_BEGIN(InstCombine_RightCompareLoad_Kept)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg left  = MicroReg::virtualIntReg(2);
    constexpr MicroReg right = MicroReg::virtualIntReg(3);
    constexpr MicroReg flag  = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegReg(left, base, MicroOpBits::B64);
    builder.emitLoadRegMem(right, base, 8, MicroOpBits::B64);
    builder.emitCmpRegReg(left, right, MicroOpBits::B64);
    builder.emitSetCondReg(flag, MicroCond::Less);
    builder.emitLoadMemReg(base, 16, flag, MicroOpBits::B8);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpMemReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    void emitIndexedRightCompare(MicroBuilder& builder, MicroCond cond, bool interveningStore)
    {
        constexpr MicroReg base   = MicroReg::virtualIntReg(1);
        constexpr MicroReg index  = MicroReg::virtualIntReg(2);
        constexpr MicroReg left   = MicroReg::virtualIntReg(3);
        constexpr MicroReg right  = MicroReg::virtualIntReg(4);
        constexpr MicroReg flag   = MicroReg::virtualIntReg(5);
        constexpr MicroReg source = MicroReg::virtualIntReg(6);

        builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(index, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(source, MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitLoadRegReg(left, source, MicroOpBits::B8);
        builder.emitLoadAmcRegMem(right, MicroOpBits::B8, base, index, 1, 2, MicroOpBits::B64);
        if (interveningStore)
            builder.emitLoadMemImm(base, 2, ApInt(7, 8), MicroOpBits::B8);
        builder.emitCmpRegReg(left, right, MicroOpBits::B8);
        builder.emitSetCondReg(flag, cond);
        builder.emitLoadMemReg(base, 16, flag, MicroOpBits::B8);
        builder.emitRet();
    }
}

SWC_TEST_BEGIN(InstCombine_RightIndexedEqualityLoad_FoldsIntoMemoryCompare)
{
    MicroBuilder builder(ctx);
    emitIndexedRightCompare(builder, MicroCond::Equal, false);
    SWC_RESULT(runInstCombinePass(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpAmcReg) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 0 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 4)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// `left < [m]` is `[m] > left`: the setcc takes the mirrored condition.
SWC_TEST_BEGIN(InstCombine_RightIndexedOrderedLoad_FoldsWithMirroredCondition)
{
    MicroBuilder builder(ctx);
    emitIndexedRightCompare(builder, MicroCond::Less, false);
    SWC_RESULT(runInstCombinePass(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpAmcReg) != 1 ||
        Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAmcRegMem) != 0)
        return Result::Error;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::SetCondReg && ops && ops[1].cpuCond != MicroCond::Greater)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_RightIndexedLoadAcrossStore_Kept)
{
    MicroBuilder builder(ctx);
    emitIndexedRightCompare(builder, MicroCond::Equal, true);
    SWC_RESULT(runInstCombinePass(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpAmcReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    void emitIndexedByteCompareWithCopy(MicroBuilder& builder, bool redefineSource, bool copyIsBase = false)
    {
        constexpr MicroReg base   = MicroReg::virtualIntReg(1);
        constexpr MicroReg index  = MicroReg::virtualIntReg(2);
        constexpr MicroReg source = MicroReg::virtualIntReg(3);
        constexpr MicroReg copied = MicroReg::virtualIntReg(4);
        constexpr MicroReg flag   = MicroReg::virtualIntReg(5);
        builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(index, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(source, MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitLoadRegReg(copied, source, MicroOpBits::B8);
        if (redefineSource)
            builder.emitLoadRegReg(source, MicroReg::intReg(4), MicroOpBits::B64);
        builder.emitSetCondReg(flag, MicroCond::Equal);
        const MicroInstrRef setRef = builder.instructions().lastInstructionRef();
        MicroInstrOperand   ops[7] = {};
        ops[0].reg                 = copyIsBase ? copied : base;
        ops[1].reg                 = index;
        ops[2].reg                 = copied;
        ops[3].opBits              = MicroOpBits::B64;
        ops[4].opBits              = MicroOpBits::B8;
        ops[5].valueU64            = 1;
        ops[6].valueU64            = 0;
        builder.instructions().insertDerivedBefore(builder.operands(), setRef, MicroInstrOpcode::CmpAmcReg, ops);
        builder.emitLoadMemReg(base, 16, flag, MicroOpBits::B8);
        builder.emitRet();
    }
}

SWC_TEST_BEGIN(InstCombine_IndexedByteCompareBypassesLiveCopy)
{
    MicroBuilder builder(ctx);
    emitIndexedByteCompareWithCopy(builder, false);
    SWC_RESULT(runInstCombinePass(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 3)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_IndexedByteCompareKeepsCopyAcrossRedefinition)
{
    MicroBuilder builder(ctx);
    emitIndexedByteCompareWithCopy(builder, true);
    SWC_RESULT(runInstCombinePass(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 5)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_IndexedByteCompareKeepsAddressCopy)
{
    MicroBuilder builder(ctx);
    emitIndexedByteCompareWithCopy(builder, false, true);
    SWC_RESULT(runInstCombinePass(builder));
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegReg) != 4)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // (x >> 24) | ((x >> 8) & 0xFF00) | ((x << 8) & middle) | (x << 24)
    void emitDwordSwap(MicroBuilder& builder, uint64_t middleMask)
    {
        constexpr MicroReg base = MicroReg::virtualIntReg(1);
        constexpr MicroReg x    = MicroReg::virtualIntReg(2);
        constexpr MicroReg a    = MicroReg::virtualIntReg(3);
        constexpr MicroReg b    = MicroReg::virtualIntReg(4);
        constexpr MicroReg c    = MicroReg::virtualIntReg(5);
        constexpr MicroReg d    = MicroReg::virtualIntReg(6);

        builder.emitLoadRegMem(x, base, 0, MicroOpBits::B32);
        builder.emitLoadRegReg(a, x, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(a, ApInt(24, 64), MicroOp::ShiftRight, MicroOpBits::B32);
        builder.emitLoadRegReg(b, x, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(b, ApInt(8, 64), MicroOp::ShiftRight, MicroOpBits::B32);
        builder.emitOpBinaryRegImm(b, ApInt(0xFF00, 64), MicroOp::And, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(a, b, MicroOp::Or, MicroOpBits::B32);
        builder.emitLoadRegReg(c, x, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(c, ApInt(8, 64), MicroOp::ShiftLeft, MicroOpBits::B32);
        builder.emitOpBinaryRegImm(c, ApInt(middleMask, 64), MicroOp::And, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(a, c, MicroOp::Or, MicroOpBits::B32);
        builder.emitLoadRegReg(d, x, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(d, ApInt(24, 64), MicroOp::ShiftLeft, MicroOpBits::B32);
        builder.emitOpBinaryRegReg(a, d, MicroOp::Or, MicroOpBits::B32);
        builder.emitLoadMemReg(base, 8, a, MicroOpBits::B32);
        builder.emitRet();
    }
}

SWC_TEST_BEGIN(InstCombine_ByteSwapIdiom_BecomesByteSwap)
{
    MicroBuilder builder(ctx);
    emitDwordSwap(builder, 0xFF0000);

    SWC_RESULT(runInstCombinePass(builder));

    if (countUnaryMicroOp(builder, MicroOp::ByteSwap) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The third byte is masked off: not a byte swap.
SWC_TEST_BEGIN(InstCombine_ByteSwapWithMissingByte_Kept)
{
    MicroBuilder builder(ctx);
    emitDwordSwap(builder, 0xFF00000);

    SWC_RESULT(runInstCombinePass(builder));

    if (countUnaryMicroOp(builder, MicroOp::ByteSwap) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // cmp a, b ; zext(setg) - zext(setl) at 32 bits, sign-extended to 64 (or
    // copied out as a dword) and stored. `plainRight` replaces the second
    // boolean with a loaded value.
    void emitBooleanDifference(MicroBuilder& builder, bool plainRight, bool copyOut = false)
    {
        constexpr MicroReg base  = MicroReg::virtualIntReg(1);
        constexpr MicroReg left  = MicroReg::virtualIntReg(2);
        constexpr MicroReg right = MicroReg::virtualIntReg(3);
        constexpr MicroReg less  = MicroReg::virtualIntReg(4);
        constexpr MicroReg more  = MicroReg::virtualIntReg(5);
        constexpr MicroReg diff  = MicroReg::virtualIntReg(6);
        constexpr MicroReg out   = MicroReg::virtualIntReg(7);

        builder.emitLoadRegMem(left, base, 0, MicroOpBits::B32);
        builder.emitLoadRegMem(right, base, 4, MicroOpBits::B32);
        builder.emitCmpRegReg(left, right, MicroOpBits::B32);
        builder.emitSetCondReg(less, MicroCond::Less);
        builder.emitLoadZeroExtendRegReg(less, less, MicroOpBits::B32, MicroOpBits::B8);
        if (plainRight)
            builder.emitLoadRegMem(less, base, 12, MicroOpBits::B32);
        builder.emitSetCondReg(more, MicroCond::Greater);
        builder.emitLoadZeroExtendRegReg(more, more, MicroOpBits::B32, MicroOpBits::B8);
        builder.emitLoadRegReg(diff, more, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(diff, less, MicroOp::Subtract, MicroOpBits::B32);
        if (copyOut)
            builder.emitLoadRegReg(out, diff, MicroOpBits::B32);
        else
            builder.emitLoadSignedExtendRegReg(out, diff, MicroOpBits::B64, MicroOpBits::B32);
        builder.emitLoadMemReg(base, 8, out, MicroOpBits::B64);
        builder.emitRet();
    }

    // The width operand of the first instruction with this opcode, or Zero when there is none.
    MicroOpBits firstOpcodeBits(const MicroBuilder& builder, MicroInstrOpcode opcode, uint32_t bitsOperand)
    {
        const MicroInstr* inst = Backend::Unittest::findFirstOpcode(builder, opcode);
        return inst ? inst->ops(builder.operands())[bitsOperand].opBits : MicroOpBits::Zero;
    }
}

// The difference of two booleans fits a byte: `a <=> b` subtracts and
// sign-extends the bytes.
SWC_TEST_BEGIN(InstCombine_BooleanDifference_NarrowsToByte)
{
    MicroBuilder builder(ctx);
    emitBooleanDifference(builder, false);

    SWC_RESULT(runInstCombinePass(builder));

    if (firstOpcodeBits(builder, MicroInstrOpcode::LoadSignedExtRegReg, 3) != MicroOpBits::B8)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A dword copy of the difference becomes the byte's sign extension.
SWC_TEST_BEGIN(InstCombine_BooleanDifferenceCopy_NarrowsToByte)
{
    MicroBuilder builder(ctx);
    emitBooleanDifference(builder, false, true);

    SWC_RESULT(runInstCombinePass(builder));

    if (firstOpcodeBits(builder, MicroInstrOpcode::LoadSignedExtRegReg, 3) != MicroOpBits::B8)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A 32-bit value is not a boolean: its difference keeps the 32-bit extension.
SWC_TEST_BEGIN(InstCombine_DifferenceWithPlainValue_Kept)
{
    MicroBuilder builder(ctx);
    emitBooleanDifference(builder, true);

    SWC_RESULT(runInstCombinePass(builder));

    if (firstOpcodeBits(builder, MicroInstrOpcode::LoadSignedExtRegReg, 3) != MicroOpBits::B32)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// (x >> 3) & 1 at 8 bits, widened to 32: the mask works at 32 bits instead.
SWC_TEST_BEGIN(InstCombine_MaskedByteExtend_WidensMask)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg bit  = MicroReg::virtualIntReg(2);
    constexpr MicroReg sum  = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(bit, base, 0, MicroOpBits::B8);
    builder.emitOpBinaryRegImm(bit, ApInt(3, 64), MicroOp::ShiftRight, MicroOpBits::B8);
    builder.emitOpBinaryRegImm(bit, ApInt(1, 64), MicroOp::And, MicroOpBits::B8);
    builder.emitLoadZeroExtendRegReg(bit, bit, MicroOpBits::B32, MicroOpBits::B8);
    builder.emitLoadRegMem(sum, base, 4, MicroOpBits::B32);
    builder.emitOpBinaryRegReg(sum, bit, MicroOp::Add, MicroOpBits::B32);
    builder.emitLoadMemReg(base, 4, sum, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 0)
        return Result::Error;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[2].microOp == MicroOp::And && ops[1].opBits != MicroOpBits::B32)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A mask wider than the byte would let bits of the byte's register through.
SWC_TEST_BEGIN(InstCombine_WideMaskByteExtend_Kept)
{
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    constexpr MicroReg bit  = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(bit, base, 0, MicroOpBits::B8);
    builder.emitOpBinaryRegImm(bit, ApInt(0x1FF, 64), MicroOp::And, MicroOpBits::B8);
    builder.emitLoadZeroExtendRegReg(bit, bit, MicroOpBits::B32, MicroOpBits::B8);
    builder.emitLoadMemReg(base, 4, bit, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A 16-byte element has no scaled memory operand: its load stays behind the
// address computation instead of folding into the addition.
SWC_TEST_BEGIN(InstCombine_WideScaleIndexedLoad_NotFoldedIntoOp)
{
    constexpr MicroReg frame   = MicroReg::virtualIntReg(1);
    constexpr MicroReg base    = MicroReg::virtualIntReg(2);
    constexpr MicroReg index   = MicroReg::virtualIntReg(3);
    constexpr MicroReg address = MicroReg::virtualIntReg(4);
    constexpr MicroReg value   = MicroReg::virtualIntReg(5);
    constexpr MicroReg sum     = MicroReg::virtualIntReg(6);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(base, frame, 0, MicroOpBits::B64);
    builder.emitLoadRegMem(index, frame, 8, MicroOpBits::B64);
    builder.emitLoadRegMem(sum, frame, 16, MicroOpBits::B32);
    builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, index, 16, 12, MicroOpBits::B64);
    builder.emitLoadRegMem(value, address, 0, MicroOpBits::B32);
    builder.emitOpBinaryRegReg(sum, value, MicroOp::Add, MicroOpBits::B32);
    builder.emitLoadMemReg(frame, 24, sum, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryRegAmcMem && ops[5].valueU64 != 1 && ops[5].valueU64 != 2 && ops[5].valueU64 != 4 && ops[5].valueU64 != 8)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The two LEAs in a vector loop's window check share the frame base and cancel it.
SWC_TEST_BEGIN(InstCombine_SharedBaseAddressDifference)
{
    constexpr MicroReg root   = MicroReg::virtualIntReg(1);
    constexpr MicroReg first  = MicroReg::virtualIntReg(2);
    constexpr MicroReg second = MicroReg::virtualIntReg(3);
    constexpr MicroReg result = MicroReg::virtualIntReg(4);
    constexpr MicroReg flags  = MicroReg::virtualIntReg(5);
    constexpr MicroReg arg0   = MicroReg::intReg(2);
    constexpr MicroReg arg1   = MicroReg::intReg(3);
    enum class Input : uint8_t
    {
        SharedBase,
        RedefinedBase,
        LiveFlags,
        Indexed,
        MixedWidths,
    };
    struct Case
    {
        MicroOpBits bits;
        uint64_t    firstOffset;
        uint64_t    secondOffset;
        Input       input = Input::SharedBase;
    };
    constexpr Case cases[] = {{MicroOpBits::B64, 16, 528},
                              {MicroOpBits::B32, 0ull - 32, 16},
                              {MicroOpBits::B64, 16, 0ull - 32},
                              {MicroOpBits::B64, 16, 528, Input::RedefinedBase},
                              {MicroOpBits::B64, 16, 528, Input::LiveFlags},
                              {MicroOpBits::B64, 16, 528, Input::Indexed},
                              {MicroOpBits::B64, 16, 528, Input::MixedWidths}};
    for (const Case& test : cases)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(root, arg0, MicroOpBits::B64);
        builder.emitLoadAddressRegMem(first, root, test.firstOffset, test.bits);
        if (test.input == Input::RedefinedBase)
            builder.emitLoadRegReg(root, arg1, MicroOpBits::B64);
        if (test.input == Input::Indexed)
            builder.emitLoadAddressAmcRegMem(second, test.bits, root, arg0, 4, test.secondOffset, MicroOpBits::B64);
        else
            builder.emitLoadAddressRegMem(second, root, test.secondOffset, test.input == Input::MixedWidths ? MicroOpBits::B32 : test.bits);
        builder.emitLoadRegReg(result, first, test.bits);
        builder.emitOpBinaryRegReg(result, second, MicroOp::Subtract, test.bits);
        const MicroInstrRef difference = builder.instructions().lastInstructionRef();
        if (test.input == Input::LiveFlags)
        {
            builder.emitSetCondReg(flags, MicroCond::Below);
            builder.emitLoadMemReg(arg1, 0, flags, MicroOpBits::B8);
        }
        builder.emitLoadMemReg(arg1, 8, result, test.bits);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));
        const MicroInstr* inst = builder.instructions().ptr(difference);
        if (!inst)
            return Result::Error;
        if (test.input != Input::SharedBase)
        {
            if (inst->op != MicroInstrOpcode::OpBinaryRegReg)
                return Result::Error;
            continue;
        }
        if (inst->op != MicroInstrOpcode::LoadRegImm)
            return Result::Error;
        const auto*    ops      = inst->ops(builder.operands());
        const uint64_t expected = (test.firstOffset - test.secondOffset) & getBitsMask(test.bits);
        if (ops[0].reg != result || ops[1].opBits != test.bits || ops[2].valueU64 != expected)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A comparison through a single-use indexed address compares the indexed cell,
// as `if flags[i]` over a byte array does. An address another instruction still
// reads keeps its computation, and a compared cell is never addressed with a
// scale a memory operand cannot encode.
SWC_TEST_BEGIN(InstCombine_IndexedAddressFoldsIntoCompare)
{
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg index   = MicroReg::virtualIntReg(2);
    constexpr MicroReg address = MicroReg::virtualIntReg(3);
    constexpr MicroReg rhs     = MicroReg::virtualIntReg(4);
    constexpr MicroReg flag    = MicroReg::virtualIntReg(5);
    for (const bool withReg : {false, true})
    {
        for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B32, MicroOpBits::B64})
        {
            for (const uint32_t scenario : {0u, 1u, 2u})
            {
                const uint64_t scale = scenario == 2 ? 16 : (bits == MicroOpBits::B8 ? 1 : 8);
                MicroBuilder   builder(ctx);
                builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
                builder.emitLoadRegReg(index, MicroReg::intReg(3), MicroOpBits::B64);
                builder.emitLoadRegReg(rhs, MicroReg::intReg(8), MicroOpBits::B64);
                builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, index, scale, 4, MicroOpBits::B64);
                if (withReg)
                    builder.emitCmpMemReg(address, 2, rhs, bits);
                else
                    builder.emitCmpMemImm(address, 2, ApInt(0, getNumBits(bits)), bits);
                builder.emitSetCondReg(flag, MicroCond::Equal);
                builder.emitLoadRegReg(MicroReg::intReg(0), flag, MicroOpBits::B8);
                if (scenario == 1)
                    builder.emitLoadRegReg(MicroReg::intReg(1), address, MicroOpBits::B64);
                builder.emitRet();

                SWC_RESULT(runInstCombinePass(builder));

                const bool             fold    = scenario == 0;
                const MicroInstrOpcode indexed = withReg ? MicroInstrOpcode::CmpAmcReg : MicroInstrOpcode::CmpAmcImm;
                const MicroInstrOpcode plain   = withReg ? MicroInstrOpcode::CmpMemReg : MicroInstrOpcode::CmpMemImm;
                if (scenario == 2)
                {
                    // The wide scale may first split into a shifted index; only an encodable scale folds.
                    for (const MicroInstr& inst : builder.instructions().view())
                    {
                        if (inst.op != indexed)
                            continue;
                        const MicroInstrOperand* ops = inst.ops(builder.operands());
                        const uint64_t           mul = withReg ? ops[5].valueU64 : ops[4].valueU64;
                        if (mul != 1 && mul != 2 && mul != 4 && mul != 8)
                            return Result::Error;
                    }
                    continue;
                }
                if (Backend::Unittest::countOpcode(builder, indexed) != (fold ? 1u : 0u) ||
                    Backend::Unittest::countOpcode(builder, plain) != (fold ? 0u : 1u) ||
                    Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrAmcRegMem) != (fold ? 0u : 1u))
                    return Result::Error;
                for (const MicroInstr& inst : builder.instructions().view())
                {
                    if (inst.op != indexed)
                        continue;
                    const MicroInstrOperand* ops = inst.ops(builder.operands());
                    if (ops[0].reg != base || ops[1].reg != index)
                        return Result::Error;
                    const MicroOpBits cmpBits = withReg ? ops[4].opBits : ops[2].opBits;
                    const uint64_t    mul     = withReg ? ops[5].valueU64 : ops[4].valueU64;
                    const uint64_t    add     = withReg ? ops[6].valueU64 : ops[5].valueU64;
                    if (cmpBits != bits || mul != scale || add != 6 || (withReg && ops[2].reg != rhs))
                        return Result::Error;
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_IndexedCompareKeepsWideImmediateForLegalization)
{
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg index   = MicroReg::virtualIntReg(2);
    constexpr MicroReg address = MicroReg::virtualIntReg(3);
    constexpr MicroReg flag    = MicroReg::virtualIntReg(4);
    struct Case
    {
        uint64_t immediate;
        bool     folds;
    };
    constexpr Case cases[] = {{0x000000007FFFFFFFull, true},
                              {0x0000000080000000ull, false},
                              {0xFFFFFFFF80000000ull, true},
                              {0xFFFFFFFF7FFFFFFFull, false},
                              {0x8000000000000000ull, false},
                              {0x7FFFFFFFFFFFFFFFull, false}};
    for (const Case& test : cases)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(index, MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, index, 8, 0, MicroOpBits::B64);
        builder.emitCmpMemImm(address, 0, ApInt(test.immediate, 64), MicroOpBits::B64);
        builder.emitSetCondReg(flag, MicroCond::Equal);
        builder.emitLoadRegReg(MicroReg::intReg(0), flag, MicroOpBits::B8);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpAmcImm) != (test.folds ? 1u : 0u) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpMemImm) != (test.folds ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // (X - lowA <= 25) | (X - lowB <= 25) on bytes, the shape `or` chains of
    // letter ranges leave.
    void emitRangePair(MicroBuilder& builder, uint64_t lowA, uint64_t lowB)
    {
        constexpr MicroReg base   = MicroReg::virtualIntReg(1);
        constexpr MicroReg value  = MicroReg::virtualIntReg(2);
        constexpr MicroReg first  = MicroReg::virtualIntReg(3);
        constexpr MicroReg second = MicroReg::virtualIntReg(4);
        constexpr MicroReg byteA  = MicroReg::virtualIntReg(5);
        constexpr MicroReg byteB  = MicroReg::virtualIntReg(6);
        constexpr MicroReg result = MicroReg::virtualIntReg(7);
        constexpr MicroReg wide   = MicroReg::virtualIntReg(8);

        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B32);
        builder.emitLoadAddressRegMem(first, value, 0 - lowA, MicroOpBits::B32);
        builder.emitCmpRegImm(first, ApInt(25, 64), MicroOpBits::B32);
        builder.emitSetCondReg(byteA, MicroCond::BelowOrEqual);
        builder.emitLoadRegReg(result, byteA, MicroOpBits::B8);
        builder.emitLoadAddressRegMem(second, value, 0 - lowB, MicroOpBits::B32);
        builder.emitCmpRegImm(second, ApInt(25, 64), MicroOpBits::B32);
        builder.emitSetCondReg(byteB, MicroCond::BelowOrEqual);
        builder.emitOpBinaryRegReg(result, byteB, MicroOp::Or, MicroOpBits::B8);
        builder.emitLoadZeroExtendRegReg(wide, result, MicroOpBits::B32, MicroOpBits::B8);
        builder.emitLoadMemReg(base, 4, wide, MicroOpBits::B32);
        builder.emitRet();
    }

    bool hasByteOr(const MicroBuilder& builder)
    {
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::OpBinaryRegReg && inst.ops(builder.operands())[3].microOp == MicroOp::Or)
                return true;
        }
        return false;
    }
}

// 'a'..'z' or 'A'..'Z' is one range with bit 5 cleared.
SWC_TEST_BEGIN(InstCombine_CaseRangePair_MasksTheBit)
{
    MicroBuilder builder(ctx);
    emitRangePair(builder, 0x61, 0x41);

    SWC_RESULT(runInstCombinePass(builder));

    if (hasByteOr(builder))
        return Result::Error;
    bool masked = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[2].microOp == MicroOp::And && (ops[3].valueU64 & 0xFFFFFFFFu) == 0xFFFFFFDFu)
            masked = true;
    }
    return masked ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// Ranges two bits apart are not one masked range.
SWC_TEST_BEGIN(InstCombine_RangePairTwoBitsApart_Kept)
{
    MicroBuilder builder(ctx);
    emitRangePair(builder, 0x61, 0x01);

    SWC_RESULT(runInstCombinePass(builder));

    if (!hasByteOr(builder))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A byte subtraction carries the upper bits of its register through, but a
// byte extension of its result reads none of them: the zero-extension before
// it is dead.
SWC_TEST_BEGIN(InstCombine_ExtendBeforeByteUpdate_Dropped)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg left  = MicroReg::virtualIntReg(2);
    constexpr MicroReg right = MicroReg::virtualIntReg(3);
    constexpr MicroReg out   = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(left, base, 0, MicroOpBits::B8);
    builder.emitOpBinaryRegImm(left, ApInt(3, 64), MicroOp::Add, MicroOpBits::B8);
    builder.emitLoadRegMem(right, base, 1, MicroOpBits::B8);
    builder.emitLoadZeroExtendRegReg(left, left, MicroOpBits::B32, MicroOpBits::B8);
    builder.emitOpBinaryRegReg(left, right, MicroOp::Subtract, MicroOpBits::B8);
    builder.emitLoadSignedExtendRegReg(out, left, MicroOpBits::B64, MicroOpBits::B8);
    builder.emitLoadMemReg(base, 8, out, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The same update read at 32 bits needs the upper bits the extension cleared.
SWC_TEST_BEGIN(InstCombine_ExtendBeforeByteUpdateReadWide_Kept)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg left  = MicroReg::virtualIntReg(2);
    constexpr MicroReg right = MicroReg::virtualIntReg(3);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(left, base, 0, MicroOpBits::B8);
    builder.emitOpBinaryRegImm(left, ApInt(3, 64), MicroOp::Add, MicroOpBits::B8);
    builder.emitLoadRegMem(right, base, 1, MicroOpBits::B8);
    builder.emitLoadZeroExtendRegReg(left, left, MicroOpBits::B32, MicroOpBits::B8);
    builder.emitOpBinaryRegReg(left, right, MicroOp::Subtract, MicroOpBits::B8);
    builder.emitLoadMemReg(base, 8, left, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A shift reads the low byte of its count: widening the count first is dead.
SWC_TEST_BEGIN(InstCombine_WidenedShiftCount_BecomesCopy)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg count = MicroReg::virtualIntReg(2);
    constexpr MicroReg wide  = MicroReg::virtualIntReg(3);
    constexpr MicroReg value = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(count, base, 0, MicroOpBits::B8);
    builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B8);
    builder.emitLoadZeroExtendRegReg(wide, count, MicroOpBits::B64, MicroOpBits::B8);
    builder.emitLoadRegImm(value, ApInt(1, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(value, wide, MicroOp::ShiftLeft, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 8, value, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The shifted value itself is read at full width.
SWC_TEST_BEGIN(InstCombine_WidenedShiftValue_Kept)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg count = MicroReg::virtualIntReg(2);
    constexpr MicroReg wide  = MicroReg::virtualIntReg(3);
    constexpr MicroReg value = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(value, base, 0, MicroOpBits::B8);
    builder.emitOpBinaryRegImm(value, ApInt(1, 64), MicroOp::Add, MicroOpBits::B8);
    builder.emitLoadZeroExtendRegReg(wide, value, MicroOpBits::B64, MicroOpBits::B8);
    builder.emitLoadRegMem(count, base, 1, MicroOpBits::B8);
    builder.emitOpBinaryRegReg(wide, count, MicroOp::ShiftLeft, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 8, wide, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // A byte, widened, offset by 'A' and compared with 25, the test flag stored.
    void emitByteRange(MicroBuilder& builder, MicroCond cond)
    {
        constexpr MicroReg base   = MicroReg::virtualIntReg(1);
        constexpr MicroReg byte   = MicroReg::virtualIntReg(2);
        constexpr MicroReg wide   = MicroReg::virtualIntReg(3);
        constexpr MicroReg offset = MicroReg::virtualIntReg(4);
        constexpr MicroReg flag   = MicroReg::virtualIntReg(5);

        builder.emitLoadRegMem(byte, base, 0, MicroOpBits::B8);
        builder.emitOpBinaryRegImm(byte, ApInt(1, 64), MicroOp::Xor, MicroOpBits::B8);
        builder.emitLoadZeroExtendRegReg(wide, byte, MicroOpBits::B32, MicroOpBits::B8);
        builder.emitLoadAddressRegMem(offset, wide, 0 - uint64_t{65}, MicroOpBits::B32);
        builder.emitCmpRegImm(offset, ApInt(25, 64), MicroOpBits::B32);
        builder.emitSetCondReg(flag, cond);
        builder.emitLoadMemReg(base, 4, flag, MicroOpBits::B8);
        builder.emitRet();
    }
}

// A range of bytes is tested on the byte itself.
SWC_TEST_BEGIN(InstCombine_WidenedByteRange_ComparesTheByte)
{
    MicroBuilder builder(ctx);
    emitByteRange(builder, MicroCond::BelowOrEqual);

    SWC_RESULT(runInstCombinePass(builder));

    if (firstOpcodeBits(builder, MicroInstrOpcode::CmpRegImm, 1) != MicroOpBits::B8 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A signed test of the wide difference sees a negative value the byte has not.
SWC_TEST_BEGIN(InstCombine_WidenedByteSignedRange_Kept)
{
    MicroBuilder builder(ctx);
    emitByteRange(builder, MicroCond::LessOrEqual);

    SWC_RESULT(runInstCombinePass(builder));

    if (firstOpcodeBits(builder, MicroInstrOpcode::CmpRegImm, 1) != MicroOpBits::B32)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // D = 0; cmov(first) D, firstValue; E = D; cmp; cmov(second) E, secondValue.
    // `otherRight` makes the second compare test another value.
    void emitTwoSelects(MicroBuilder& builder, MicroCond first, uint64_t firstValue, MicroCond second, uint64_t secondValue, bool otherRight)
    {
        constexpr MicroReg base       = MicroReg::virtualIntReg(1);
        constexpr MicroReg left       = MicroReg::virtualIntReg(2);
        constexpr MicroReg right      = MicroReg::virtualIntReg(3);
        constexpr MicroReg other      = MicroReg::virtualIntReg(4);
        constexpr MicroReg inner      = MicroReg::virtualIntReg(5);
        constexpr MicroReg innerValue = MicroReg::virtualIntReg(6);
        constexpr MicroReg outer      = MicroReg::virtualIntReg(7);
        constexpr MicroReg outerValue = MicroReg::virtualIntReg(8);

        builder.emitLoadRegMem(left, base, 0, MicroOpBits::B32);
        builder.emitLoadRegMem(right, base, 4, MicroOpBits::B32);
        builder.emitLoadRegMem(other, base, 8, MicroOpBits::B32);
        builder.emitCmpRegReg(left, right, MicroOpBits::B32);
        builder.emitLoadRegImm(inner, ApInt(uint64_t{0}, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(innerValue, ApInt(firstValue, 64), MicroOpBits::B64);
        builder.emitLoadCondRegReg(inner, innerValue, first, MicroOpBits::B64);
        builder.emitLoadRegReg(outer, inner, MicroOpBits::B64);
        builder.emitCmpRegReg(left, otherRight ? other : right, MicroOpBits::B32);
        builder.emitLoadRegImm(outerValue, ApInt(secondValue, 64), MicroOpBits::B64);
        builder.emitLoadCondRegReg(outer, outerValue, second, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 16, outer, MicroOpBits::B64);
        builder.emitRet();
    }

    uint32_t countByteSignExtends(const MicroBuilder& builder)
    {
        uint32_t count = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::LoadSignedExtRegReg && inst.ops(builder.operands())[3].opBits == MicroOpBits::B8)
                ++count;
        }
        return count;
    }
}

// `if a < b return -1; if a > b return 1; return 0` is the three-way sign.
SWC_TEST_BEGIN(InstCombine_ThreeWaySelects_BecomeByteDifference)
{
    MicroBuilder builder(ctx);
    emitTwoSelects(builder, MicroCond::Greater, 1, MicroCond::Less, 0xFFFFFFFFFFFFFFFF, false);

    SWC_RESULT(runInstCombinePass(builder));

    if (countByteSignExtends(builder) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_QueuedTemporariesStayReserved)
{
    MicroBuilder builder(ctx);
    emitTwoSelects(builder, MicroCond::Greater, 1, MicroCond::Less, 0xFFFFFFFFFFFFFFFF, false);

    MicroPassContext passContext;
    passContext.builder      = &builder;
    passContext.instructions = &builder.instructions();
    passContext.operands     = &builder.operands();
    MicroSsaState ssa;
    ssa.build(builder, builder.instructions(), builder.operands(), nullptr);
    InstructionCombine::Context rewrite;
    rewrite.passContext = &passContext;
    rewrite.builder     = &builder;
    rewrite.storage     = &builder.instructions();
    rewrite.operands    = &builder.operands();
    rewrite.ssa         = &ssa;

    bool folded = false;
    for (auto it = builder.instructions().view().begin(); it != builder.instructions().view().end(); ++it)
    {
        if (it->op == MicroInstrOpcode::LoadCondRegReg)
            folded |= InstructionCombine::tryFoldThreeWaySelects(rewrite, it.current, *it);
    }
    if (!folded)
        return Result::Error;

    const uint32_t nextInt = rewrite.nextVirtualIntRegIndex;
    rewrite.ensureVirtualIndices();
    if (rewrite.nextVirtualIntRegIndex != nextInt)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The other order of the tests, unsigned, is the same sign.
SWC_TEST_BEGIN(InstCombine_UnsignedThreeWaySelectsReversed_BecomeByteDifference)
{
    MicroBuilder builder(ctx);
    emitTwoSelects(builder, MicroCond::Below, 0xFFFFFFFFFFFFFFFF, MicroCond::Above, 1, false);

    SWC_RESULT(runInstCombinePass(builder));

    if (countByteSignExtends(builder) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Selects that read different compares are not one sign.
SWC_TEST_BEGIN(InstCombine_SelectsOfTwoComparesKept)
{
    MicroBuilder builder(ctx);
    emitTwoSelects(builder, MicroCond::Greater, 1, MicroCond::Less, 0xFFFFFFFFFFFFFFFF, true);

    SWC_RESULT(runInstCombinePass(builder));

    if (countByteSignExtends(builder) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Mixed signedness is not a sign either.
SWC_TEST_BEGIN(InstCombine_MixedSignednessSelectsKept)
{
    MicroBuilder builder(ctx);
    emitTwoSelects(builder, MicroCond::Above, 1, MicroCond::Less, 0xFFFFFFFFFFFFFFFF, false);

    SWC_RESULT(runInstCombinePass(builder));

    if (countByteSignExtends(builder) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A compare whose flags the next compare overwrites is dropped.
SWC_TEST_BEGIN(InstCombine_OverwrittenCompare_Dropped)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg left  = MicroReg::virtualIntReg(2);
    constexpr MicroReg right = MicroReg::virtualIntReg(3);
    constexpr MicroReg flag  = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(left, base, 0, MicroOpBits::B32);
    builder.emitLoadRegMem(right, base, 4, MicroOpBits::B32);
    builder.emitCmpRegReg(left, right, MicroOpBits::B32);
    builder.emitCmpRegImm(left, ApInt(7, 64), MicroOpBits::B32);
    builder.emitSetCondReg(flag, MicroCond::Less);
    builder.emitLoadMemReg(base, 8, flag, MicroOpBits::B8);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 0 || Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A byte copy compared against indexed memory at 8 bits becomes a whole
// copy the allocator can merge with its source.
SWC_TEST_BEGIN(InstCombine_ByteCopyReadByIndexedCompare_Widened)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg index = MicroReg::virtualIntReg(2);
    constexpr MicroReg value = MicroReg::virtualIntReg(3);
    constexpr MicroReg copy  = MicroReg::virtualIntReg(4);
    constexpr MicroReg flag  = MicroReg::virtualIntReg(5);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(index, base, 0, MicroOpBits::B64);
    builder.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
    builder.emitLoadRegReg(copy, value, MicroOpBits::B8);
    builder.emitSetCondReg(flag, MicroCond::Equal);
    const MicroInstrRef setRef = builder.instructions().lastInstructionRef();

    // No builder emits the indexed compare: [base, index, value, address bits, value bits, scale, offset].
    MicroInstrOperand compareOps[7];
    compareOps[0].reg      = base;
    compareOps[1].reg      = index;
    compareOps[2].reg      = copy;
    compareOps[3].opBits   = MicroOpBits::B64;
    compareOps[4].opBits   = MicroOpBits::B8;
    compareOps[5].valueU64 = 1;
    compareOps[6].valueU64 = 16;
    builder.instructions().insertDerivedBefore(builder.operands(), setRef, MicroInstrOpcode::CmpAmcReg, compareOps);
    builder.emitLoadMemReg(base, 24, flag, MicroOpBits::B8);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg == copy && ops[2].opBits == MicroOpBits::B8)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // T = a; T -= b; D = T; U = b; U -= a; [extra]; cmp a, b; cmovbe D, U.
    // `readT` reads T again before the compare; `changeLeft` writes a there.
    // The subtractions and the compare run at `bits`.
    void emitAbsoluteDifference(MicroBuilder& builder, bool readT, bool changeLeft, MicroOpBits bits = MicroOpBits::B32)
    {
        constexpr MicroReg base  = MicroReg::virtualIntReg(1);
        constexpr MicroReg left  = MicroReg::virtualIntReg(2);
        constexpr MicroReg right = MicroReg::virtualIntReg(3);
        constexpr MicroReg ahead = MicroReg::virtualIntReg(4);
        constexpr MicroReg copy  = MicroReg::virtualIntReg(5);
        constexpr MicroReg back  = MicroReg::virtualIntReg(6);

        builder.emitLoadRegMem(left, base, 0, MicroOpBits::B32);
        builder.emitLoadRegMem(right, base, 4, MicroOpBits::B32);
        builder.emitLoadRegReg(ahead, left, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(ahead, right, MicroOp::Subtract, bits);
        builder.emitLoadRegReg(copy, ahead, MicroOpBits::B64);
        builder.emitLoadRegReg(back, right, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(back, left, MicroOp::Subtract, bits);
        if (readT)
            builder.emitLoadMemReg(base, 12, ahead, MicroOpBits::B32);
        if (changeLeft)
            builder.emitOpBinaryRegImm(left, ApInt(1, 64), MicroOp::Add, MicroOpBits::B32);
        builder.emitCmpRegReg(left, right, bits);
        builder.emitLoadCondRegReg(copy, back, MicroCond::BelowOrEqual, MicroOpBits::B32);
        builder.emitLoadMemReg(base, 8, copy, MicroOpBits::B32);
        builder.emitRet();
    }
}

// The subtraction a - b gives the flags of cmp a, b: the compare goes.
SWC_TEST_BEGIN(InstCombine_AbsoluteDifference_ReusesSubtractionFlags)
{
    MicroBuilder builder(ctx);
    emitAbsoluteDifference(builder, false, false);

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 0)
        return Result::Error;
    // The last subtraction before the select is the a - b one.
    MicroReg lastSubtracted;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryRegReg && ops[3].microOp == MicroOp::Subtract)
            lastSubtracted = ops[1].reg;
    }
    return lastSubtracted == MicroReg::virtualIntReg(3) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A byte subtraction gives the flags of the byte compare.
SWC_TEST_BEGIN(InstCombine_ByteAbsoluteDifference_ReusesSubtractionFlags)
{
    MicroBuilder builder(ctx);
    emitAbsoluteDifference(builder, false, false, MicroOpBits::B8);

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// T read in between cannot move.
SWC_TEST_BEGIN(InstCombine_SubtractionReadBeforeCompare_Kept)
{
    MicroBuilder builder(ctx);
    emitAbsoluteDifference(builder, true, false);

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A compare of a changed value is not the subtraction's.
SWC_TEST_BEGIN(InstCombine_SubtractionOfStaleValue_Kept)
{
    MicroBuilder builder(ctx);
    emitAbsoluteDifference(builder, false, true);

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // A sum of three widened bytes, or of two dword loads, sign-extended to 64.
    void emitSumSignExtend(MicroBuilder& builder, bool bytes)
    {
        constexpr MicroReg base = MicroReg::virtualIntReg(1);
        constexpr MicroReg a    = MicroReg::virtualIntReg(2);
        constexpr MicroReg b    = MicroReg::virtualIntReg(3);
        constexpr MicroReg c    = MicroReg::virtualIntReg(4);
        constexpr MicroReg wide = MicroReg::virtualIntReg(5);

        if (bytes)
        {
            builder.emitLoadRegMem(a, base, 0, MicroOpBits::B8);
            builder.emitOpBinaryRegImm(a, ApInt(1, 64), MicroOp::Xor, MicroOpBits::B8);
            builder.emitLoadZeroExtendRegReg(a, a, MicroOpBits::B32, MicroOpBits::B8);
            builder.emitLoadRegMem(b, base, 1, MicroOpBits::B8);
            builder.emitOpBinaryRegImm(b, ApInt(1, 64), MicroOp::Xor, MicroOpBits::B8);
            builder.emitLoadZeroExtendRegReg(b, b, MicroOpBits::B32, MicroOpBits::B8);
            builder.emitLoadRegMem(c, base, 2, MicroOpBits::B8);
            builder.emitOpBinaryRegImm(c, ApInt(1, 64), MicroOp::Xor, MicroOpBits::B8);
            builder.emitLoadZeroExtendRegReg(c, c, MicroOpBits::B32, MicroOpBits::B8);
            builder.emitOpBinaryRegReg(a, b, MicroOp::Add, MicroOpBits::B32);
            builder.emitOpBinaryRegReg(a, c, MicroOp::Add, MicroOpBits::B32);
        }
        else
        {
            builder.emitLoadRegMem(a, base, 0, MicroOpBits::B32);
            builder.emitLoadRegMem(b, base, 4, MicroOpBits::B32);
            builder.emitOpBinaryRegReg(a, b, MicroOp::Add, MicroOpBits::B32);
        }
        builder.emitLoadSignedExtendRegReg(wide, a, MicroOpBits::B64, MicroOpBits::B32);
        builder.emitLoadMemReg(base, 8, wide, MicroOpBits::B64);
        builder.emitRet();
    }
}

// A count that cannot reach the sign bit needs no sign extension.
SWC_TEST_BEGIN(InstCombine_SmallSumSignExtend_BecomesCopy)
{
    MicroBuilder builder(ctx);
    emitSumSignExtend(builder, true);

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadSignedExtRegReg) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A sum of dwords may set the sign bit.
SWC_TEST_BEGIN(InstCombine_DwordSumSignExtend_Kept)
{
    MicroBuilder builder(ctx);
    emitSumSignExtend(builder, false);

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadSignedExtRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // cmp; cmov (qword) D, S; then D read at `readBits` and stored.
    void emitWideSelect(MicroBuilder& builder, MicroOpBits readBits)
    {
        constexpr MicroReg base  = MicroReg::virtualIntReg(1);
        constexpr MicroReg left  = MicroReg::virtualIntReg(2);
        constexpr MicroReg right = MicroReg::virtualIntReg(3);
        constexpr MicroReg wide  = MicroReg::virtualIntReg(4);

        builder.emitLoadRegMem(left, base, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(right, base, 8, MicroOpBits::B64);
        builder.emitCmpRegImm(left, ApInt(uint64_t{0}, 64), MicroOpBits::B32);
        builder.emitLoadCondRegReg(left, right, MicroCond::GreaterOrEqual, MicroOpBits::B64);
        if (readBits == MicroOpBits::B32)
            builder.emitLoadSignedExtendRegReg(wide, left, MicroOpBits::B64, MicroOpBits::B32);
        else
            builder.emitLoadRegReg(wide, left, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 16, wide, MicroOpBits::B64);
        builder.emitRet();
    }
}

// A qword select read as a dword selects dwords.
SWC_TEST_BEGIN(InstCombine_SelectReadAsDword_Narrows)
{
    MicroBuilder builder(ctx);
    emitWideSelect(builder, MicroOpBits::B32);

    SWC_RESULT(runInstCombinePass(builder));

    if (firstOpcodeBits(builder, MicroInstrOpcode::LoadCondRegReg, 3) != MicroOpBits::B32)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Read whole, it stays a qword select.
SWC_TEST_BEGIN(InstCombine_SelectReadWhole_Kept)
{
    MicroBuilder builder(ctx);
    emitWideSelect(builder, MicroOpBits::B64);

    SWC_RESULT(runInstCombinePass(builder));

    if (firstOpcodeBits(builder, MicroInstrOpcode::LoadCondRegReg, 3) != MicroOpBits::B64)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    enum class Dividend : uint8_t
    {
        ByteProduct,
        ByteComplement,
        Dword,
    };

    // A dividend of the given shape divided by `divisor`, an immediate or a
    // register holding it.
    void emitBoundedDivide(MicroBuilder& builder, uint64_t divisor, Dividend dividend, bool divisorInRegister)
    {
        constexpr MicroReg base    = MicroReg::virtualIntReg(1);
        constexpr MicroReg left    = MicroReg::virtualIntReg(2);
        constexpr MicroReg right   = MicroReg::virtualIntReg(3);
        constexpr MicroReg divider = MicroReg::virtualIntReg(4);

        switch (dividend)
        {
            case Dividend::ByteProduct:
                builder.emitLoadZeroExtendRegMem(left, base, 0, MicroOpBits::B32, MicroOpBits::B8);
                builder.emitLoadZeroExtendRegMem(right, base, 1, MicroOpBits::B32, MicroOpBits::B8);
                builder.emitOpBinaryRegReg(left, right, MicroOp::MultiplySigned, MicroOpBits::B32);
                break;
            case Dividend::ByteComplement:
                builder.emitLoadZeroExtendRegMem(right, base, 0, MicroOpBits::B32, MicroOpBits::B8);
                builder.emitLoadRegImm(left, ApInt(uint64_t{255}, 64), MicroOpBits::B64);
                builder.emitOpBinaryRegReg(left, right, MicroOp::Subtract, MicroOpBits::B32);
                break;
            case Dividend::Dword:
                builder.emitLoadRegMem(left, base, 0, MicroOpBits::B32);
                break;
        }
        if (divisorInRegister)
        {
            builder.emitLoadRegImm(divider, ApInt(divisor, 64), MicroOpBits::B64);
            builder.emitOpBinaryRegReg(left, divider, MicroOp::DivideUnsigned, MicroOpBits::B32);
        }
        else
        {
            builder.emitOpBinaryRegImm(left, ApInt(divisor, 64), MicroOp::DivideUnsigned, MicroOpBits::B32);
        }
        builder.emitLoadMemReg(base, 8, left, MicroOpBits::B32);
        builder.emitRet();
    }

    bool hasDivide(const MicroBuilder& builder)
    {
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if ((inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[2].microOp == MicroOp::DivideUnsigned) ||
                (inst.op == MicroInstrOpcode::OpBinaryRegReg && ops[3].microOp == MicroOp::DivideUnsigned))
                return true;
        }
        return false;
    }
}

// A product of two bytes divided by 255 multiplies by 2^32 / 255 rounded up.
SWC_TEST_BEGIN(InstCombine_BoundedDivideBy255_UsesSmallMultiplier)
{
    MicroBuilder builder(ctx);
    emitBoundedDivide(builder, 255, Dividend::ByteProduct, false);

    SWC_RESULT(runInstCombinePass(builder));

    if (hasDivide(builder))
        return Result::Error;
    bool multiplier = false;
    bool shift      = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op != MicroInstrOpcode::OpBinaryRegImm)
            continue;
        multiplier |= ops[2].microOp == MicroOp::MultiplySigned && ops[3].valueU64 == 16843010;
        shift |= ops[2].microOp == MicroOp::ShiftRight && ops[3].valueU64 == 32;
    }
    return multiplier && shift ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// `255 - byte` stays a byte: divided by 3 through a register, it multiplies
// by 2^32 / 3 rounded up.
SWC_TEST_BEGIN(InstCombine_BoundedDifferenceDivide_UsesSmallMultiplier)
{
    MicroBuilder builder(ctx);
    emitBoundedDivide(builder, 3, Dividend::ByteComplement, true);

    SWC_RESULT(runInstCombinePass(builder));

    if (hasDivide(builder))
        return Result::Error;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[2].microOp == MicroOp::MultiplySigned && ops[3].valueU64 == 0x55555556)
            return Result::Continue;
    }
    return Result::Error;
}
SWC_TEST_END()

// A whole dword has no small multiplier for 10.
SWC_TEST_BEGIN(InstCombine_UnboundedDivide_Kept)
{
    MicroBuilder builder(ctx);
    emitBoundedDivide(builder, 10, Dividend::Dword, false);

    SWC_RESULT(runInstCombinePass(builder));

    if (!hasDivide(builder))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // (zext(byte) * 31 + zext(byte)) % divisor, all of it at 64 bits.
    void emitBoundedQwordRemainder(MicroBuilder& builder, uint64_t divisor)
    {
        constexpr MicroReg base  = MicroReg::virtualIntReg(1);
        constexpr MicroReg left  = MicroReg::virtualIntReg(2);
        constexpr MicroReg right = MicroReg::virtualIntReg(3);

        builder.emitLoadZeroExtendRegMem(left, base, 0, MicroOpBits::B64, MicroOpBits::B8);
        builder.emitOpBinaryRegImm(left, ApInt(uint64_t{31}, 64), MicroOp::MultiplySigned, MicroOpBits::B64);
        builder.emitLoadZeroExtendRegMem(right, base, 1, MicroOpBits::B64, MicroOpBits::B8);
        builder.emitOpBinaryRegReg(left, right, MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(left, ApInt(divisor, 64), MicroOp::ModuloUnsigned, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 8, left, MicroOpBits::B64);
        builder.emitRet();
    }
}

// A qword below 2^32 needs no zero-extending definition: 31 * 255 + 255 modulo
// a prime multiplies by 2^32 / 1000003 rounded up, shifts, and subtracts the
// quotient multiplied back by the divisor.
SWC_TEST_BEGIN(InstCombine_BoundedQwordRemainder_UsesSmallMultiplier)
{
    MicroBuilder builder(ctx);
    emitBoundedQwordRemainder(builder, 1000003);

    SWC_RESULT(runInstCombinePass(builder));

    bool modulo     = false;
    bool multiplier = false;
    bool shift      = false;
    bool back       = false;
    bool subtract   = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryRegImm)
        {
            modulo |= ops[2].microOp == MicroOp::ModuloUnsigned;
            multiplier |= ops[2].microOp == MicroOp::MultiplySigned && ops[3].valueU64 == 4295;
            shift |= ops[2].microOp == MicroOp::ShiftRight && ops[3].valueU64 == 32;
            back |= ops[2].microOp == MicroOp::MultiplySigned && ops[3].valueU64 == 1000003;
        }
        else if (inst.op == MicroInstrOpcode::OpBinaryRegReg)
        {
            subtract |= ops[3].microOp == MicroOp::Subtract;
        }
    }
    return !modulo && multiplier && shift && back && subtract ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// The quotient is multiplied back as a sign-extended dword immediate, which a
// divisor of 2^31 or more is not.
SWC_TEST_BEGIN(InstCombine_BoundedRemainderByHugeDivisor_Kept)
{
    MicroBuilder builder(ctx);
    emitBoundedQwordRemainder(builder, 0x80000001);

    SWC_RESULT(runInstCombinePass(builder));

    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[2].microOp == MicroOp::ModuloUnsigned)
            return Result::Continue;
    }
    return Result::Error;
}
SWC_TEST_END()

namespace
{
    // r = x % divisor ; q = x / divisor, both copies of one loaded value, then
    // both stored.
    void emitRemainderThenQuotient(MicroBuilder& builder, uint64_t divisor, bool isSigned)
    {
        constexpr MicroReg base      = MicroReg::virtualIntReg(1);
        constexpr MicroReg value     = MicroReg::virtualIntReg(2);
        constexpr MicroReg remainder = MicroReg::virtualIntReg(3);
        constexpr MicroReg quotient  = MicroReg::virtualIntReg(4);

        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
        builder.emitLoadRegReg(remainder, value, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(remainder, ApInt(divisor, 64), isSigned ? MicroOp::ModuloSigned : MicroOp::ModuloUnsigned, MicroOpBits::B64);
        builder.emitLoadRegReg(quotient, value, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(quotient, ApInt(divisor, 64), isSigned ? MicroOp::DivideSigned : MicroOp::DivideUnsigned, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 8, remainder, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 16, quotient, MicroOpBits::B64);
        builder.emitRet();
    }

    struct DivisionCounts
    {
        uint32_t divides    = 0;
        uint32_t remainders = 0;
        uint32_t products   = 0;
    };

    DivisionCounts countDivisions(const MicroBuilder& builder, uint64_t divisor)
    {
        DivisionCounts counts;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op != MicroInstrOpcode::OpBinaryRegImm || ops[3].valueU64 != divisor)
                continue;
            counts.divides += ops[2].microOp == MicroOp::DivideSigned || ops[2].microOp == MicroOp::DivideUnsigned;
            counts.remainders += ops[2].microOp == MicroOp::ModuloSigned || ops[2].microOp == MicroOp::ModuloUnsigned;
            counts.products += ops[2].microOp == MicroOp::MultiplySigned;
        }
        return counts;
    }
}

// A remainder and a quotient by the same constant keep one division: the
// remainder becomes the value less the quotient multiplied back, in both
// signednesses.
SWC_TEST_BEGIN(InstCombine_RemainderAndQuotientByConstant_ShareDivision)
{
    for (const bool isSigned : {false, true})
    {
        MicroBuilder builder(ctx);
        emitRemainderThenQuotient(builder, 1000, isSigned);

        SWC_RESULT(runInstCombinePass(builder));

        const DivisionCounts counts = countDivisions(builder, 1000);
        if (counts.divides != 1 || counts.remainders != 0 || counts.products != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A power of two keeps its remainder, which is a mask, and a divisor of 2^31
// or more has no dword immediate to multiply the quotient back with.
SWC_TEST_BEGIN(InstCombine_RemainderByMaskOrHugeConstant_Kept)
{
    for (const uint64_t divisor : {uint64_t{1024}, uint64_t{0x80000001}})
    {
        MicroBuilder builder(ctx);
        emitRemainderThenQuotient(builder, divisor, false);

        SWC_RESULT(runInstCombinePass(builder));

        if (countDivisions(builder, divisor).products != 0)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // T = x ; T op= x, the copy and the operation at the given widths; x is
    // stored again afterwards when `readAgain`.
    void emitSquare(MicroBuilder& builder, MicroOpBits copyBits, bool readAgain)
    {
        constexpr MicroReg base  = MicroReg::virtualIntReg(1);
        constexpr MicroReg value = MicroReg::virtualIntReg(2);
        constexpr MicroReg temp  = MicroReg::virtualIntReg(3);

        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
        builder.emitLoadRegReg(temp, value, copyBits);
        builder.emitOpBinaryRegReg(temp, value, MicroOp::MultiplySigned, MicroOpBits::B32);
        builder.emitLoadMemReg(base, 8, temp, MicroOpBits::B64);
        if (readAgain)
            builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
        builder.emitRet();
    }

    bool squaresInPlace(const MicroBuilder& builder)
    {
        constexpr MicroReg value = MicroReg::virtualIntReg(2);
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpBinaryRegReg)
                return ops[0].reg == value && ops[1].reg == value;
        }
        return false;
    }
}

// A dword square runs on x once nothing else reads it.
SWC_TEST_BEGIN(InstCombine_Square_RunsInPlace)
{
    MicroBuilder builder(ctx);
    emitSquare(builder, MicroOpBits::B32, false);

    SWC_RESULT(runInstCombinePass(builder));

    return squaresInPlace(builder) ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// x read after the product keeps its value.
SWC_TEST_BEGIN(InstCombine_SquareOfLiveValue_Kept)
{
    MicroBuilder builder(ctx);
    emitSquare(builder, MicroOpBits::B32, true);

    SWC_RESULT(runInstCombinePass(builder));

    return squaresInPlace(builder) ? Result::Error : Result::Continue;
}
SWC_TEST_END()

// A byte copy does not hold the dword the product reads.
SWC_TEST_BEGIN(InstCombine_NarrowCopySquare_Kept)
{
    MicroBuilder builder(ctx);
    emitSquare(builder, MicroOpBits::B8, false);

    SWC_RESULT(runInstCombinePass(builder));

    return squaresInPlace(builder) ? Result::Error : Result::Continue;
}
SWC_TEST_END()

// A min select whose right operand dies selects into that operand, and a copy
// hands the result to its register: the readers keep reading the result.
SWC_TEST_BEGIN(InstCombine_MinSelect_ReusesDeadCompareOperand)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg left   = MicroReg::virtualIntReg(2);
    constexpr MicroReg right  = MicroReg::virtualIntReg(3);
    constexpr MicroReg result = MicroReg::virtualIntReg(4);

    MicroBuilder builder(ctx);
    builder.emitLoadRegMem(left, base, 0, MicroOpBits::B32);
    builder.emitLoadRegMem(right, base, 4, MicroOpBits::B32);
    builder.emitLoadRegReg(result, left, MicroOpBits::B64);
    builder.emitCmpRegReg(left, right, MicroOpBits::B32);
    builder.emitLoadCondRegReg(result, right, MicroCond::Greater, MicroOpBits::B32);
    builder.emitLoadMemReg(base, 8, result, MicroOpBits::B32);
    builder.emitLoadMemReg(base, 12, left, MicroOpBits::B32);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    bool selectSeen = false;
    bool copySeen   = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadCondRegReg)
        {
            if (ops[0].reg != right || ops[1].reg != left || ops[2].cpuCond != MicroCond::LessOrEqual)
                return Result::Error;
            selectSeen = true;
        }
        else if (inst.op == MicroInstrOpcode::LoadRegReg && ops[0].reg == result)
        {
            if (!selectSeen || ops[1].reg != right)
                return Result::Error;
            copySeen = true;
        }
        else if (inst.op == MicroInstrOpcode::LoadMemReg && ops[1].reg == result && !copySeen)
        {
            return Result::Error;
        }
    }
    return selectSeen && copySeen ? Result::Continue : Result::Error;
}
SWC_TEST_END()

namespace
{
    // v = load ; T = v ; T <<= shift ; store T ; store v (v stays live)
    void emitLiveShift(MicroBuilder& builder, uint64_t shift, MicroOpBits bits, bool copied)
    {
        constexpr MicroReg base  = MicroReg::virtualIntReg(1);
        constexpr MicroReg value = MicroReg::virtualIntReg(2);
        constexpr MicroReg temp  = MicroReg::virtualIntReg(3);

        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
        const MicroReg shifted = copied ? temp : value;
        if (copied)
            builder.emitLoadRegReg(temp, value, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(shifted, ApInt(shift, 64), MicroOp::ShiftLeft, bits);
        builder.emitLoadMemReg(base, 8, shifted, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
        builder.emitRet();
    }

    bool hasScaledAddress(const MicroBuilder& builder, uint64_t scale, bool baseIsSource)
    {
        constexpr MicroReg value = MicroReg::virtualIntReg(2);
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::LoadAddrAmcRegMem)
                continue;
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (ops[2].reg == value && ops[5].valueU64 == scale && (baseIsSource ? ops[1].reg == value : ops[1].reg.isNoBase()))
                return true;
        }
        return false;
    }
}

// A doubling that costs a copy becomes an address computation, at both widths.
SWC_TEST_BEGIN(InstCombine_LiveShiftByOne_BecomesAddress)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        MicroBuilder builder(ctx);
        emitLiveShift(builder, 1, bits, true);

        SWC_RESULT(runInstCombinePass(builder));

        if (!hasScaledAddress(builder, 1, true))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Shifts of two and three scale an index with no base.
SWC_TEST_BEGIN(InstCombine_LiveShiftByThree_BecomesScaledAddress)
{
    MicroBuilder builder(ctx);
    emitLiveShift(builder, 3, MicroOpBits::B64, true);

    SWC_RESULT(runInstCombinePass(builder));

    if (!hasScaledAddress(builder, 8, false))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A shift in place is already one instruction, and a shift of four has no
// address form.
SWC_TEST_BEGIN(InstCombine_ShiftsKeptAsShifts)
{
    for (const bool copied : {false, true})
    {
        MicroBuilder builder(ctx);
        emitLiveShift(builder, copied ? 4 : 3, MicroOpBits::B64, copied);

        SWC_RESULT(runInstCombinePass(builder));

        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrAmcRegMem) != 0)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    constexpr MicroReg K_NARROW_BASE   = MicroReg::virtualIntReg(1);
    constexpr MicroReg K_NARROW_BYTE   = MicroReg::virtualIntReg(2);
    constexpr MicroReg K_NARROW_WIDE   = MicroReg::virtualIntReg(3);
    constexpr MicroReg K_NARROW_RESULT = MicroReg::virtualIntReg(4);
    constexpr MicroReg K_NARROW_RANGE  = MicroReg::virtualIntReg(5);

    // %c = byte + 1 ; %x = zext %c. The byte is computed, not loaded: a
    // loaded one folds into its widening first.
    void emitZeroExtendedByte(MicroBuilder& builder)
    {
        builder.emitLoadRegMem(K_NARROW_BYTE, K_NARROW_BASE, 0, MicroOpBits::B8);
        builder.emitOpBinaryRegImm(K_NARROW_BYTE, ApInt(1, 64), MicroOp::Add, MicroOpBits::B8);
        builder.emitLoadZeroExtendRegReg(K_NARROW_WIDE, K_NARROW_BYTE, MicroOpBits::B32, MicroOpBits::B8);
    }

    // The operand and width of the first compare against an immediate.
    bool firstCompareImm(const MicroBuilder& builder, MicroReg& outReg, MicroOpBits& outBits)
    {
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op != MicroInstrOpcode::CmpRegImm)
                continue;
            outReg  = inst.ops(builder.operands())[0].reg;
            outBits = inst.ops(builder.operands())[1].opBits;
            return true;
        }
        return false;
    }
}

// A shift reads six bits of its count: no widening of the byte feeds it.
SWC_TEST_BEGIN(InstCombine_ShiftCountExtension_ReadsSource)
{
    MicroBuilder builder(ctx);
    emitZeroExtendedByte(builder);
    builder.emitLoadRegMem(K_NARROW_RESULT, K_NARROW_BASE, 8, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(K_NARROW_RESULT, K_NARROW_WIDE, MicroOp::ShiftRight, MicroOpBits::B64);
    builder.emitLoadMemReg(K_NARROW_BASE, 16, K_NARROW_RESULT, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));
    MicroReg count = MicroReg::invalid();
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op == MicroInstrOpcode::OpBinaryRegReg)
            count = inst.ops(builder.operands())[1].reg;
    }
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op == MicroInstrOpcode::LoadZeroExtRegReg && inst.ops(builder.operands())[0].reg == count)
            return Result::Error;
    }
    return count.isValid() ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// An unsigned test of the extended byte against a byte constant tests the
// byte; a signed test does not.
SWC_TEST_BEGIN(InstCombine_CompareOfZeroExtension_NarrowsUnsignedOnly)
{
    for (const MicroCond cond : {MicroCond::BelowOrEqual, MicroCond::LessOrEqual})
    {
        MicroBuilder builder(ctx);
        emitZeroExtendedByte(builder);
        builder.emitCmpRegImm(K_NARROW_WIDE, ApInt(32, 64), MicroOpBits::B32);
        builder.emitSetCondReg(K_NARROW_RESULT, cond);
        builder.emitLoadMemReg(K_NARROW_BASE, 16, K_NARROW_RESULT, MicroOpBits::B8);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));
        MicroReg    reg  = MicroReg::invalid();
        MicroOpBits bits = MicroOpBits::Zero;
        if (!firstCompareImm(builder, reg, bits))
            return Result::Error;
        const bool narrowed = reg == K_NARROW_BYTE && bits == MicroOpBits::B8;
        if (narrowed != (cond == MicroCond::BelowOrEqual))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A range that fits the byte is tested on the byte; one that does not is not.
SWC_TEST_BEGIN(InstCombine_RangeOfZeroExtension_NarrowsWhenItFits)
{
    for (const uint64_t width : {9ull, 250ull})
    {
        MicroBuilder builder(ctx);
        emitZeroExtendedByte(builder);
        builder.emitLoadAddressRegMem(K_NARROW_RANGE, K_NARROW_WIDE, static_cast<uint64_t>(-48ll), MicroOpBits::B32);
        builder.emitCmpRegImm(K_NARROW_RANGE, ApInt(width, 64), MicroOpBits::B32);
        builder.emitSetCondReg(K_NARROW_RESULT, MicroCond::BelowOrEqual);
        builder.emitLoadMemReg(K_NARROW_BASE, 16, K_NARROW_RESULT, MicroOpBits::B8);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));
        MicroReg    reg  = MicroReg::invalid();
        MicroOpBits bits = MicroOpBits::Zero;
        if (!firstCompareImm(builder, reg, bits))
            return Result::Error;
        if ((bits == MicroOpBits::B8) != (width == 9))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A byte load folds into its widening in the same sweep that narrows the
// test of that widening: the test must still read a defined register.
SWC_TEST_BEGIN(InstCombine_CompareOfZeroExtendedLoad_ReadsDefinedRegister)
{
    MicroBuilder builder(ctx);
    builder.emitLoadRegMem(K_NARROW_BYTE, K_NARROW_BASE, 0, MicroOpBits::B8);
    builder.emitLoadZeroExtendRegReg(K_NARROW_WIDE, K_NARROW_BYTE, MicroOpBits::B32, MicroOpBits::B8);
    builder.emitCmpRegImm(K_NARROW_WIDE, ApInt(0x23, 64), MicroOpBits::B32);
    builder.emitSetCondReg(K_NARROW_RESULT, MicroCond::NotEqual);
    builder.emitLoadMemReg(K_NARROW_BASE, 16, K_NARROW_RESULT, MicroOpBits::B8);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));
    MicroReg    reg  = MicroReg::invalid();
    MicroOpBits bits = MicroOpBits::Zero;
    if (!firstCompareImm(builder, reg, bits))
        return Result::Continue;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        if (inst.op != MicroInstrOpcode::CmpRegImm && inst.ops(builder.operands())[0].reg == reg)
            return Result::Continue;
    }
    return Result::Error;
}
SWC_TEST_END()

// A unit update of a global cell can carry its relocation on the memory
// operation itself, without materializing the cell's address first.
SWC_TEST_BEGIN(InstCombine_GlobalUnitUpdate_UsesRipMemoryOperand)
{
    constexpr MicroReg address = MicroReg::virtualIntReg(1);
    for (const DataSegmentKind segment : {DataSegmentKind::GlobalZero, DataSegmentKind::GlobalInit})
    {
        for (const MicroOp op : {MicroOp::Add, MicroOp::Subtract})
        {
            for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
            {
                MicroBuilder builder(ctx);
                builder.emitLoadRegDataSegmentReloc(address, segment, 8);
                builder.emitOpBinaryMemImm(address, 0, ApInt(1, 64), op, bits);
                builder.emitRet();

                SWC_RESULT(runInstCombinePass(builder));
                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegPtrReloc) != 0 ||
                    Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryMemImm) != 1 ||
                    builder.codeRelocations().size() != 1)
                    return Result::Error;

                const MicroRelocation& relocation = builder.codeRelocations().front();
                const MicroInstr*      update     = builder.instructions().ptr(relocation.instructionRef);
                if (!update || update->op != MicroInstrOpcode::OpBinaryMemImm ||
                    !update->ops(builder.operands())[0].reg.isInstructionPointer() ||
                    relocation.form != MicroRelocation::Form::Relative32)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// All encodable arithmetic and bitwise immediates can update a global directly.
SWC_TEST_BEGIN(InstCombine_GlobalImmediateUpdate_UsesRipMemoryOperand)
{
    constexpr MicroReg address = MicroReg::virtualIntReg(1);
    for (const DataSegmentKind segment : {DataSegmentKind::GlobalZero, DataSegmentKind::GlobalInit})
    {
        for (const MicroOp op : {MicroOp::Add, MicroOp::Subtract, MicroOp::And, MicroOp::Or, MicroOp::Xor})
        {
            for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
            {
                MicroBuilder builder(ctx);
                builder.emitLoadRegDataSegmentReloc(address, segment, 8);
                builder.emitOpBinaryMemImm(address, 0, ApInt(5, 64), op, bits);
                builder.emitRet();
                SWC_RESULT(runInstCombinePass(builder));
                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegPtrReloc) != 0 ||
                    builder.codeRelocations().size() != 1)
                    return Result::Error;
                const MicroRelocation& relocation = builder.codeRelocations().front();
                const MicroInstr*      update     = builder.instructions().ptr(relocation.instructionRef);
                if (!update || update->op != MicroInstrOpcode::OpBinaryMemImm ||
                    !update->ops(builder.operands())[0].reg.isInstructionPointer() ||
                    relocation.form != MicroRelocation::Form::Relative32)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_GlobalNonUnitUpdate_KeepsUnencodableB64Immediate)
{
    constexpr MicroReg address = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegDataSegmentReloc(address, DataSegmentKind::GlobalZero, 8);
    builder.emitOpBinaryMemImm(address, 0, ApInt(0x00000000FFFFFFFF, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitRet();
    SWC_RESULT(runInstCombinePass(builder));
    return Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegPtrReloc) == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// Fixed-count shifts and rotations have RIP-relative memory forms, including
// the count-one encoding with no immediate byte after its displacement.
SWC_TEST_BEGIN(InstCombine_GlobalShiftRotateUpdate_UsesRipMemoryOperand)
{
    constexpr MicroReg address = MicroReg::virtualIntReg(1);
    for (const DataSegmentKind segment : {DataSegmentKind::GlobalZero, DataSegmentKind::GlobalInit})
    {
        for (const MicroOp op : {MicroOp::ShiftLeft, MicroOp::ShiftRight,
                                 MicroOp::ShiftArithmeticLeft, MicroOp::ShiftArithmeticRight,
                                 MicroOp::RotateLeft, MicroOp::RotateRight})
        {
            for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
            {
                for (const uint64_t count : {1ULL, 3ULL})
                {
                    MicroBuilder builder(ctx);
                    builder.emitLoadRegDataSegmentReloc(address, segment, 8);
                    builder.emitOpBinaryMemImm(address, 0, ApInt(count, 64), op, bits);
                    builder.emitRet();
                    SWC_RESULT(runInstCombinePass(builder));
                    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegPtrReloc) != 0 ||
                        builder.codeRelocations().size() != 1)
                        return Result::Error;
                    const MicroRelocation& relocation = builder.codeRelocations().front();
                    const MicroInstr*      update     = builder.instructions().ptr(relocation.instructionRef);
                    if (!update || update->op != MicroInstrOpcode::OpBinaryMemImm ||
                        !update->ops(builder.operands())[0].reg.isInstructionPointer() ||
                        relocation.form != MicroRelocation::Form::Relative32)
                        return Result::Error;
                }
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// An address still read after the update cannot be removed.
SWC_TEST_BEGIN(InstCombine_GlobalUnitUpdate_KeepsSharedAddress)
{
    constexpr MicroReg address = MicroReg::virtualIntReg(1);
    constexpr MicroReg result  = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegDataSegmentReloc(address, DataSegmentKind::GlobalZero, 8);
    builder.emitOpBinaryMemImm(address, 0, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadRegMem(result, address, 0, MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));
    return Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegPtrReloc) == 1
               ? Result::Continue
               : Result::Error;
}
SWC_TEST_END()

// A single immediate store to a global cell does not need an address register.
SWC_TEST_BEGIN(InstCombine_GlobalImmediateStore_UsesRipMemoryOperand)
{
    constexpr MicroReg address = MicroReg::virtualIntReg(1);
    for (const DataSegmentKind segment : {DataSegmentKind::GlobalZero, DataSegmentKind::GlobalInit})
    {
        for (const MicroOpBits bits : {MicroOpBits::B8, MicroOpBits::B16, MicroOpBits::B32, MicroOpBits::B64})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegDataSegmentReloc(address, segment, 8);
            builder.emitLoadMemImm(address, 0, ApInt(5, 64), bits);
            builder.emitRet();

            SWC_RESULT(runInstCombinePass(builder));
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegPtrReloc) != 0 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadMemImm) != 1 ||
                builder.codeRelocations().size() != 1)
                return Result::Error;

            const MicroRelocation& relocation = builder.codeRelocations().front();
            const MicroInstr*      store      = builder.instructions().ptr(relocation.instructionRef);
            if (!store || store->op != MicroInstrOpcode::LoadMemImm ||
                !store->ops(builder.operands())[0].reg.isInstructionPointer() ||
                relocation.form != MicroRelocation::Form::Relative32)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A wide 64-bit immediate splits into two stores and cannot share one RIP displacement.
SWC_TEST_BEGIN(InstCombine_GlobalImmediateStore_KeepsWideImmediateAddress)
{
    constexpr MicroReg address = MicroReg::virtualIntReg(1);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegDataSegmentReloc(address, DataSegmentKind::GlobalZero, 8);
    builder.emitLoadMemImm(address, 0, ApInt(0x00000000FFFFFFFF, 64), MicroOpBits::B64);
    builder.emitRet();
    SWC_RESULT(runInstCombinePass(builder));
    return Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegPtrReloc) == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_GlobalImmediateStore_KeepsSharedAddress)
{
    constexpr MicroReg address = MicroReg::virtualIntReg(1);
    constexpr MicroReg result  = MicroReg::virtualIntReg(2);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegDataSegmentReloc(address, DataSegmentKind::GlobalZero, 8);
    builder.emitLoadMemImm(address, 0, ApInt(5, 64), MicroOpBits::B64);
    builder.emitLoadRegMem(result, address, 0, MicroOpBits::B64);
    builder.emitRet();
    SWC_RESULT(runInstCombinePass(builder));
    return Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegPtrReloc) == 1 ? Result::Continue : Result::Error;
}
SWC_TEST_END()

// A constant adjustment of an indexed memory update belongs in the memory
// displacement when the original index still has the value the lea read.
SWC_TEST_BEGIN(InstCombine_FoldsLeaOffsetIntoIndexedMemoryUpdate)
{
    constexpr MicroReg base     = MicroReg::virtualIntReg(1);
    constexpr MicroReg index    = MicroReg::virtualIntReg(2);
    constexpr MicroReg adjusted = MicroReg::virtualIntReg(3);
    constexpr MicroReg value    = MicroReg::virtualIntReg(4);
    for (const bool redefineIndex : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(index, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(value, MicroReg::intReg(3), MicroOpBits::B32);
        builder.emitLoadAddressRegMem(adjusted, index, 3, MicroOpBits::B64);
        if (redefineIndex)
            builder.emitLoadRegReg(index, MicroReg::intReg(4), MicroOpBits::B64);
        builder.emitRet();

        MicroInstrOperand updateOps[8] = {};
        updateOps[0].reg               = base;
        updateOps[1].reg               = adjusted;
        updateOps[2].reg               = value;
        updateOps[3].opBits            = MicroOpBits::B64;
        updateOps[4].opBits            = MicroOpBits::B32;
        updateOps[5].valueU64          = 4;
        updateOps[6].valueU64          = 8;
        updateOps[7].microOp           = MicroOp::Xor;
        builder.instructions().insertDerivedBefore(builder.operands(), builder.instructions().lastInstructionRef(), MicroInstrOpcode::OpBinaryAmcMemReg, updateOps);

        SWC_RESULT(runInstCombinePass(builder));

        const MicroInstr* update = nullptr;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            if (inst.op == MicroInstrOpcode::OpBinaryAmcMemReg)
            {
                update = &inst;
                break;
            }
        }
        if (!update)
            return Result::Error;
        const MicroInstrOperand* ops = update->ops(builder.operands());
        if (!ops || ops[0].reg != base || ops[2].reg != value || ops[7].microOp != MicroOp::Xor ||
            ops[1].reg != (redefineIndex ? adjusted : index) || ops[6].valueU64 != (redefineIndex ? 8 : 20))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Reuse a sibling address with the same index expression and a different
// constant offset. A changed source value must prevent that substitution.
SWC_TEST_BEGIN(InstCombine_OffsetRelatedIndexRebasesIndexedLoad)
{
    constexpr MicroReg base      = MicroReg::virtualIntReg(1);
    constexpr MicroReg source    = MicroReg::virtualIntReg(2);
    constexpr MicroReg doubled   = MicroReg::virtualIntReg(3);
    constexpr MicroReg successor = MicroReg::virtualIntReg(4);
    constexpr MicroReg value     = MicroReg::virtualIntReg(5);
    for (const bool changeSource : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(source, MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitLoadAddressAmcRegMem(doubled, MicroOpBits::B64, source, source, 1, 0, MicroOpBits::B64);
        if (changeSource)
            builder.emitOpBinaryRegImm(source, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadAddressAmcRegMem(successor, MicroOpBits::B64, source, source, 1, 1, MicroOpBits::B64);
        builder.emitLoadAmcRegMem(value, MicroOpBits::B64, base, doubled, 8, 8, MicroOpBits::B64);
        builder.emitLoadRegReg(MicroReg::intReg(0), value, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));

        const MicroInstr* load = nullptr;
        for (const MicroInstr& inst : builder.instructions().view())
            if (inst.op == MicroInstrOpcode::LoadAmcRegMem && inst.ops(builder.operands())[0].reg == value)
                load = &inst;
        if (!load)
            return Result::Error;
        const MicroInstrOperand* ops = load->ops(builder.operands());
        if (ops[2].reg != (changeSource ? doubled : successor) || ops[6].valueU64 != (changeSource ? 8 : 0))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A full-width packed unary operation can read its sole source directly from
// memory. Both scalar-address and indexed loads use the same fold.
SWC_TEST_BEGIN(InstCombine_FullWidthVecUnary_FoldsItsLoad)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg index  = MicroReg::virtualIntReg(2);
    constexpr MicroReg loaded = MicroReg::virtualFloatReg(1);
    constexpr MicroReg result = MicroReg::virtualFloatReg(2);

    for (const MicroOp op : {MicroOp::VecAbsS8, MicroOp::VecAbsS16, MicroOp::VecAbsS32,
                             MicroOp::VecSqrtF32, MicroOp::VecSqrtF64, MicroOp::VecTruncF32ToS32})
    {
        for (const bool indexed : {false, true})
        {
            MicroBuilder builder(ctx);
            if (indexed)
                builder.emitLoadAmcRegMem(loaded, MicroOpBits::B128, base, index, 2, 16, MicroOpBits::B64);
            else
                builder.emitLoadVecRegMem(loaded, base, 16, MicroOpBits::B128);
            builder.emitVecUnaryRegReg(result, loaded, op, MicroOpBits::B128);
            builder.emitStoreVecMemReg(base, 64, result, MicroOpBits::B128);
            builder.emitRet();

            SWC_RESULT(runInstCombinePass(builder));
            const MicroInstrOpcode expected = indexed ? MicroInstrOpcode::VecUnaryAmcRegMem : MicroInstrOpcode::VecUnaryRegMem;
            if (Backend::Unittest::countOpcode(builder, expected) != 1 ||
                Backend::Unittest::countOpcode(builder, MicroInstrOpcode::VecUnaryRegReg) != 0 ||
                Backend::Unittest::countOpcode(builder, indexed ? MicroInstrOpcode::LoadAmcRegMem : MicroInstrOpcode::LoadVecRegMem) != 0)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// A second reader needs the loaded value, so the load must remain.
SWC_TEST_BEGIN(InstCombine_FullWidthVecUnary_KeepsSharedLoad)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg loaded = MicroReg::virtualFloatReg(1);
    constexpr MicroReg result = MicroReg::virtualFloatReg(2);
    MicroBuilder       builder(ctx);
    builder.emitLoadVecRegMem(loaded, base, 16, MicroOpBits::B128);
    builder.emitVecUnaryRegReg(result, loaded, MicroOp::VecSqrtF32, MicroOpBits::B128);
    builder.emitStoreVecMemReg(base, 64, loaded, MicroOpBits::B128);
    builder.emitStoreVecMemReg(base, 80, result, MicroOpBits::B128);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));
    return Backend::Unittest::countOpcode(builder, MicroInstrOpcode::VecUnaryRegMem) == 0 &&
                   Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadVecRegMem) == 1
               ? Result::Continue
               : Result::Error;
}
SWC_TEST_END()

// An address scaled by a power of two past eight has no machine form. The index is scaled up to
// the last factor of eight in a register of its own, so the subscripts of one array share it.
SWC_TEST_BEGIN(InstCombine_WideAddressScaleSplitsIntoShiftedIndex)
{
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg index   = MicroReg::virtualIntReg(2);
    constexpr MicroReg address = MicroReg::virtualIntReg(3);

    MicroBuilder builder(ctx);
    builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
    builder.emitLoadRegReg(index, MicroReg::intReg(3), MicroOpBits::B64);
    builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, index, 32, 8, MicroOpBits::B64);
    builder.emitLoadRegReg(MicroReg::intReg(0), address, MicroOpBits::B64);
    builder.emitRet();
    SWC_RESULT(runInstCombinePass(builder));

    bool shifted = false;
    bool scaled  = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[2].microOp == MicroOp::ShiftLeft && ops[3].valueU64 == 2)
            shifted = true;
        if (inst.op == MicroInstrOpcode::LoadAddrAmcRegMem && ops[0].reg == address)
            scaled = ops[1].reg == base && ops[2].reg != index && ops[5].valueU64 == 8 && ops[6].valueU64 == 8;
    }
    if (!shifted || !scaled)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The element of an array of 12-byte structs: the factor of three is one lea of its own, so the
// field addresses of one element, and the same element of other arrays, share the product and
// keep a scale the address mode encodes. Scales that are powers of two stay as they were.
SWC_TEST_BEGIN(InstCombine_OddAddressScaleSplitsIntoSharedProduct)
{
    for (const uint64_t scale : {uint64_t{12}, uint64_t{24}, uint64_t{40}})
    {
        constexpr MicroReg base    = MicroReg::virtualIntReg(1);
        constexpr MicroReg index   = MicroReg::virtualIntReg(2);
        constexpr MicroReg address = MicroReg::virtualIntReg(3);

        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(index, MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, index, scale, 4, MicroOpBits::B64);
        builder.emitLoadRegReg(MicroReg::intReg(0), address, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));

        const uint64_t product = scale == 40 ? 5 : 3;
        bool           built   = false;
        bool           scaled  = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op != MicroInstrOpcode::LoadAddrAmcRegMem)
                continue;
            if (ops[0].reg == address)
                scaled = ops[1].reg == base && ops[2].reg != index && ops[5].valueU64 == scale / product && ops[6].valueU64 == 4;
            else
                built = ops[1].reg == index && ops[2].reg == index && ops[5].valueU64 == product - 1 && ops[6].valueU64 == 0;
        }
        if (!built || !scaled)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// The constant a single-use index adds moves into the displacement of the address that scales
// it, so `row[j + 1]` and `row[j + 2]` compute one index.
SWC_TEST_BEGIN(InstCombine_AddressIndexConstantMovesIntoDisplacement)
{
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg source  = MicroReg::virtualIntReg(2);
    constexpr MicroReg index   = MicroReg::virtualIntReg(3);
    constexpr MicroReg address = MicroReg::virtualIntReg(4);

    MicroBuilder builder(ctx);
    builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
    builder.emitLoadRegReg(source, MicroReg::intReg(3), MicroOpBits::B64);
    builder.emitLoadAddressAmcRegMem(index, MicroOpBits::B64, source, source, 1, 4, MicroOpBits::B64);
    builder.emitLoadAddressAmcRegMem(address, MicroOpBits::B64, base, index, 8, 0x10, MicroOpBits::B64);
    builder.emitLoadRegReg(MicroReg::intReg(0), address, MicroOpBits::B64);
    builder.emitRet();
    SWC_RESULT(runInstCombinePass(builder));

    bool indexPeeled = false;
    bool moved       = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op != MicroInstrOpcode::LoadAddrAmcRegMem)
            continue;
        if (ops[0].reg == index)
            indexPeeled = ops[6].valueU64 == 0;
        if (ops[0].reg == address)
            moved = ops[2].reg == index && ops[6].valueU64 == 0x10 + 4 * 8;
    }
    if (!indexPeeled || !moved)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Two loads through two equal addresses keep them: rebasing one on the other is value
// numbering's merge, and done here both loads traded addresses on every sweep.
SWC_TEST_BEGIN(InstCombine_EqualIndexedAddressesAreNotTraded)
{
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg source = MicroReg::virtualIntReg(2);
    constexpr MicroReg first  = MicroReg::virtualIntReg(3);
    constexpr MicroReg second = MicroReg::virtualIntReg(4);
    constexpr MicroReg low    = MicroReg::virtualIntReg(5);
    constexpr MicroReg high   = MicroReg::virtualIntReg(6);

    MicroBuilder builder(ctx);
    builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
    builder.emitLoadRegReg(source, MicroReg::intReg(3), MicroOpBits::B64);
    builder.emitLoadAddressAmcRegMem(first, MicroOpBits::B64, source, source, 1, 0, MicroOpBits::B64);
    builder.emitLoadAddressAmcRegMem(second, MicroOpBits::B64, source, source, 1, 0, MicroOpBits::B64);
    builder.emitLoadAmcRegMem(low, MicroOpBits::B64, base, first, 8, 0, MicroOpBits::B64);
    builder.emitLoadAmcRegMem(high, MicroOpBits::B64, base, second, 8, 8, MicroOpBits::B64);
    builder.emitOpBinaryRegReg(low, high, MicroOp::Add, MicroOpBits::B64);
    builder.emitLoadRegReg(MicroReg::intReg(0), low, MicroOpBits::B64);
    builder.emitRet();
    SWC_RESULT(runInstCombinePass(builder));

    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op != MicroInstrOpcode::LoadAmcRegMem)
            continue;
        if ((ops[0].reg == low && ops[2].reg != first) || (ops[0].reg == high && ops[2].reg != second))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A vector literal whose local is first cleared through an address formed from its base - the
// way a local gets its default - is built in registers: the clear supplies the lanes no store
// names, and the address, used only by that clear, does not escape. Handing the address out
// keeps the literal in the frame.
SWC_TEST_BEGIN(InstCombine_VectorLiteralClearedThroughAddressBuildsInRegisters)
{
    const MicroReg     stack  = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg base   = MicroReg::virtualIntReg(1);
    constexpr MicroReg local  = MicroReg::virtualIntReg(2);
    constexpr MicroReg first  = MicroReg::virtualIntReg(3);
    constexpr MicroReg second = MicroReg::virtualIntReg(4);
    constexpr MicroReg zero   = MicroReg::virtualFloatReg(1);
    constexpr MicroReg vector = MicroReg::virtualFloatReg(2);

    for (const bool escapes : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadAddressRegMem(base, stack, 0x20, MicroOpBits::B64);
        builder.emitLoadRegReg(first, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(second, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadAddressRegMem(local, base, 0x40, MicroOpBits::B64);
        builder.emitClearReg(zero, MicroOpBits::B128);
        builder.emitStoreVecMemReg(local, 0, zero, MicroOpBits::B128);
        if (escapes)
            builder.emitLoadRegReg(MicroReg::intReg(8), local, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 0x40, first, MicroOpBits::B16);
        builder.emitLoadMemReg(base, 0x42, second, MicroOpBits::B16);
        builder.emitLoadRegMem(vector, base, 0x40, MicroOpBits::B128);
        builder.emitLoadRegReg(MicroReg::floatReg(0), vector, MicroOpBits::B128);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));

        uint32_t wholeLoads = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadRegMem && ops && ops[0].reg == vector)
                ++wholeLoads;
        }
        if (wholeLoads != (escapes ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_ExtractsOnlyPrivateBoundedWideLanes)
{
    const CallConv& conv     = CallConv::get(CallConvKind::Swag);
    const MicroReg  stack    = conv.stackPointer;
    const MicroReg  result   = conv.intReturn;
    const MicroReg  argument = conv.intArgRegs[0];

    constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
    constexpr MicroReg index  = MicroReg::virtualIntReg(2);
    constexpr MicroReg lane   = MicroReg::virtualIntReg(3);
    constexpr MicroReg other  = MicroReg::virtualIntReg(4);
    constexpr MicroReg vector = MicroReg::virtualFloatReg(1);

    enum class Scenario
    {
        Private,
        UnprovenLane,
        PartialObject,
        OverlappingRead,
        EscapingAddress,
    };
    for (const Scenario scenario : {Scenario::Private, Scenario::UnprovenLane, Scenario::PartialObject, Scenario::OverlappingRead, Scenario::EscapingAddress})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(frame, stack, MicroOpBits::B64);
        builder.emitLoadRegReg(index, argument, MicroOpBits::B32);
        const uint32_t mask = scenario == Scenario::UnprovenLane ? 15 : 7;
        builder.emitOpBinaryRegImm(index, ApInt(mask, 32), MicroOp::And, MicroOpBits::B32);
        builder.emitLoadRegReg(vector, conv.floatArgRegs[0], MicroOpBits::B256);
        builder.emitStoreVecMemReg(frame, 0, vector, MicroOpBits::B256);
        builder.emitLoadAmcRegMem(lane, MicroOpBits::B32, frame, index, 4, 0, MicroOpBits::B64);
        builder.emitLoadRegReg(result, lane, MicroOpBits::B32);
        if (scenario == Scenario::OverlappingRead)
        {
            builder.emitLoadRegMem(other, frame, 12, MicroOpBits::B32);
            builder.emitOpBinaryRegReg(result, other, MicroOp::Add, MicroOpBits::B32);
        }
        if (scenario == Scenario::EscapingAddress)
        {
            builder.emitLoadAddressRegMem(other, frame, 8, MicroOpBits::B64);
            builder.emitLoadMemReg(conv.intArgRegs[1], 0, other, MicroOpBits::B64);
        }
        builder.emitRet();

        MicroInstructionCombinePass pass;
        MicroPassManager            passManager;
        passManager.addStartPass(pass);

        MicroPassContext context;
        context.callConvKind             = CallConvKind::Swag;
        context.debugStackBaseVirtualReg = frame;
        context.frameObjectsReady        = true;
        const uint64_t objectBytes       = scenario == Scenario::PartialObject ? 64 : 32;
        context.frameObjects.push_back({.offset = 0, .size = objectBytes});
        SWC_RESULT(builder.runPasses(passManager, nullptr, context));

        bool keepsStore   = false;
        bool keepsLoad    = false;
        bool permutesLane = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            keepsStore |= inst.op == MicroInstrOpcode::StoreVecMemReg;
            keepsLoad |= inst.op == MicroInstrOpcode::LoadAmcRegMem;
            if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg)
                permutesLane |= inst.ops(builder.operands())[4].microOp == MicroOp::VecPermD32;
        }
        const bool optimized = scenario == Scenario::Private;
        if (permutesLane != optimized || keepsStore == optimized || keepsLoad == optimized)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_UpdatesOnlyPrivateBoundedWideLanes)
{
    const CallConv&    conv    = CallConv::get(CallConvKind::Swag);
    constexpr MicroReg frame   = MicroReg::virtualIntReg(1);
    constexpr MicroReg index   = MicroReg::virtualIntReg(2);
    constexpr MicroReg data    = MicroReg::virtualIntReg(3);
    constexpr MicroReg address = MicroReg::virtualIntReg(4);
    constexpr MicroReg vector  = MicroReg::virtualFloatReg(1);
    constexpr MicroReg updated = MicroReg::virtualFloatReg(2);

    enum class Scenario
    {
        Private,
        UnprovenLane,
        PartialObject,
        OverlappingRead,
        EscapingAddress,
        RedefinedVector,
    };
    for (const Scenario scenario : {Scenario::Private, Scenario::UnprovenLane, Scenario::PartialObject, Scenario::OverlappingRead, Scenario::EscapingAddress, Scenario::RedefinedVector})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(frame, conv.stackPointer, MicroOpBits::B64);
        builder.emitLoadRegReg(data, conv.intArgRegs[1], MicroOpBits::B32);
        builder.emitLoadRegReg(vector, conv.floatArgRegs[0], MicroOpBits::B256);
        builder.emitStoreVecMemReg(frame, 0, vector, MicroOpBits::B256);
        builder.emitLoadRegReg(index, conv.intArgRegs[0], MicroOpBits::B32);
        const uint32_t mask = scenario == Scenario::UnprovenLane ? 15 : 7;
        builder.emitOpBinaryRegImm(index, ApInt(mask, 32), MicroOp::And, MicroOpBits::B32);
        if (scenario == Scenario::RedefinedVector)
            builder.emitLoadRegReg(vector, conv.floatArgRegs[1], MicroOpBits::B256);
        builder.emitLoadAmcMemReg(frame, index, 4, 0, MicroOpBits::B64, data, MicroOpBits::B32);
        builder.emitLoadVecRegMem(updated, frame, 0, MicroOpBits::B256);
        builder.emitLoadRegReg(conv.floatReturn, updated, MicroOpBits::B256);
        if (scenario == Scenario::OverlappingRead)
            builder.emitLoadRegMem(conv.intReturn, frame, 12, MicroOpBits::B32);
        if (scenario == Scenario::EscapingAddress)
        {
            builder.emitLoadAddressRegMem(address, frame, 8, MicroOpBits::B64);
            builder.emitLoadMemReg(conv.intArgRegs[2], 0, address, MicroOpBits::B64);
        }
        builder.emitRet();

        MicroInstructionCombinePass pass;
        MicroPassManager            passManager;
        passManager.addStartPass(pass);

        MicroPassContext context;
        context.callConvKind             = CallConvKind::Swag;
        context.debugStackBaseVirtualReg = frame;
        context.frameObjectsReady        = true;
        const uint64_t objectBytes       = scenario == Scenario::PartialObject ? 64 : 32;
        context.frameObjects.push_back({.offset = 0, .size = objectBytes});
        SWC_RESULT(builder.runPasses(passManager, nullptr, context));

        bool keepsStore  = false;
        bool keepsUpdate = false;
        bool keepsLoad   = false;
        bool blendsLane  = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            keepsStore |= inst.op == MicroInstrOpcode::StoreVecMemReg;
            keepsUpdate |= inst.op == MicroInstrOpcode::LoadAmcMemReg;
            keepsLoad |= inst.op == MicroInstrOpcode::LoadVecRegMem;
            if (inst.op == MicroInstrOpcode::OpTernaryRegRegReg)
                blendsLane |= inst.ops(builder.operands())[4].microOp == MicroOp::VecBlendVB;
        }
        const bool optimized = scenario == Scenario::Private;
        if (blendsLane != optimized || keepsStore == optimized || keepsUpdate == optimized || keepsLoad == optimized)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_UpdatesWideLaneOnDominatingBoundedEdge)
{
    const CallConv&    conv    = CallConv::get(CallConvKind::Swag);
    constexpr MicroReg frame   = MicroReg::virtualIntReg(1);
    constexpr MicroReg index   = MicroReg::virtualIntReg(2);
    constexpr MicroReg data    = MicroReg::virtualIntReg(3);
    constexpr MicroReg vector  = MicroReg::virtualFloatReg(1);
    constexpr MicroReg updated = MicroReg::virtualFloatReg(2);

    enum class Scenario
    {
        Taken,
        Fallthrough,
        Bypass,
        InclusiveEight,
        HighIndexBits,
        SignedComparison,
    };
    for (const Scenario scenario : {Scenario::Taken, Scenario::Fallthrough, Scenario::Bypass, Scenario::InclusiveEight, Scenario::HighIndexBits, Scenario::SignedComparison})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(frame, conv.stackPointer, MicroOpBits::B64);
        builder.emitLoadRegReg(data, conv.intArgRegs[1], MicroOpBits::B32);
        const MicroOpBits indexBits = scenario == Scenario::HighIndexBits ? MicroOpBits::B64 : MicroOpBits::B32;
        builder.emitLoadRegReg(index, conv.intArgRegs[0], indexBits);
        builder.emitLoadRegReg(vector, conv.floatArgRegs[0], MicroOpBits::B256);
        const MicroLabelRef updateLabel = builder.createLabel();
        const MicroLabelRef exitLabel   = builder.createLabel();
        if (scenario == Scenario::Bypass)
        {
            builder.emitCmpRegImm(data, ApInt(0, 32), MicroOpBits::B32);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, updateLabel);
        }
        builder.emitCmpRegImm(index, ApInt(8, 32), MicroOpBits::B32);
        MicroCond cond = MicroCond::Below;
        if (scenario == Scenario::InclusiveEight)
            cond = MicroCond::BelowOrEqual;
        if (scenario == Scenario::SignedComparison)
            cond = MicroCond::Less;
        if (scenario == Scenario::Fallthrough)
            builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, exitLabel);
        else
        {
            builder.emitJumpToLabel(cond, MicroOpBits::B32, updateLabel);
            builder.emitRet();
        }
        builder.placeLabel(updateLabel);
        builder.emitStoreVecMemReg(frame, 0, vector, MicroOpBits::B256);
        builder.emitLoadAmcMemReg(frame, index, 4, 0, MicroOpBits::B64, data, MicroOpBits::B32);
        builder.emitLoadVecRegMem(updated, frame, 0, MicroOpBits::B256);
        builder.emitLoadRegReg(conv.floatReturn, updated, MicroOpBits::B256);
        builder.emitRet();
        if (scenario == Scenario::Fallthrough)
        {
            builder.placeLabel(exitLabel);
            builder.emitRet();
        }

        MicroInstructionCombinePass pass;
        MicroPassManager            passManager;
        passManager.addStartPass(pass);

        MicroPassContext context;
        context.callConvKind             = CallConvKind::Swag;
        context.debugStackBaseVirtualReg = frame;
        context.frameObjectsReady        = true;
        context.frameObjects.push_back({.offset = 0, .size = 32});
        SWC_RESULT(builder.runPasses(passManager, nullptr, context));

        bool     keepsUpdate = false;
        uint32_t branches    = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            keepsUpdate |= inst.op == MicroInstrOpcode::LoadAmcMemReg;
            branches += inst.op == MicroInstrOpcode::JumpCond;
        }
        const bool optimized = scenario == Scenario::Taken || scenario == Scenario::Fallthrough;
        if (keepsUpdate == optimized || branches != (scenario == Scenario::Bypass ? 2u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_BuildsFullWidthQwordPairsInPrivateFrameObjects)
{
    const CallConv& conv = CallConv::get(CallConvKind::Swag);

    constexpr MicroReg frame  = MicroReg::virtualIntReg(1);
    constexpr MicroReg first  = MicroReg::virtualIntReg(2);
    constexpr MicroReg second = MicroReg::virtualIntReg(3);
    constexpr MicroReg other  = MicroReg::virtualIntReg(4);
    constexpr MicroReg vector = MicroReg::virtualFloatReg(1);

    enum class Scenario
    {
        Private,
        PartialObject,
        OverlappingRead,
        EscapingAddress,
    };
    for (const Scenario scenario : {Scenario::Private, Scenario::PartialObject, Scenario::OverlappingRead, Scenario::EscapingAddress})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(frame, conv.stackPointer, MicroOpBits::B64);
        builder.emitLoadRegReg(first, conv.intArgRegs[0], MicroOpBits::B64);
        builder.emitLoadRegReg(second, conv.intArgRegs[1], MicroOpBits::B64);
        builder.emitLoadMemReg(frame, 0, first, MicroOpBits::B64);
        builder.emitLoadMemReg(frame, 8, second, MicroOpBits::B64);
        builder.emitLoadRegMem(vector, frame, 0, MicroOpBits::B128);
        builder.emitLoadRegReg(conv.floatReturn, vector, MicroOpBits::B128);
        if (scenario == Scenario::OverlappingRead)
            builder.emitLoadRegMem(conv.intReturn, frame, 8, MicroOpBits::B64);
        if (scenario == Scenario::EscapingAddress)
        {
            builder.emitLoadAddressRegMem(other, frame, 0, MicroOpBits::B64);
            builder.emitLoadMemReg(conv.intArgRegs[2], 0, other, MicroOpBits::B64);
        }
        builder.emitRet();

        MicroInstructionCombinePass pass;
        MicroPassManager            passManager;
        passManager.addStartPass(pass);

        MicroPassContext context;
        context.callConvKind             = CallConvKind::Swag;
        context.debugStackBaseVirtualReg = frame;
        context.frameObjectsReady        = true;
        const uint64_t objectBytes       = scenario == Scenario::PartialObject ? 24 : 16;
        context.frameObjects.push_back({.offset = 0, .size = objectBytes});
        SWC_RESULT(builder.runPasses(passManager, nullptr, context));

        uint32_t stores       = 0;
        bool     movesQword   = false;
        bool     insertsQword = false;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadMemReg && ops[0].reg == frame)
                ++stores;
            if (inst.op == MicroInstrOpcode::LoadRegReg && ops[1].reg == first && ops[0].reg.isVirtualFloat())
                movesQword |= ops[2].opBits == MicroOpBits::B64;
            if (inst.op == MicroInstrOpcode::OpTernaryRegRegRegImm && ops[4].microOp == MicroOp::VecInsert64)
                insertsQword |= ops[2].reg == second && ops[5].valueU64 == 1;
        }
        const bool optimized = scenario == Scenario::Private;
        if (stores != (optimized ? 0u : 2u) || movesQword != optimized || insertsQword != optimized)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A lane written into a vector that was stored whole is an insertion into that vector: no
// narrow store, and no wide load stalled behind it. The vector register has to hold the same
// value where the load stood, including a full-width qword lane.
SWC_TEST_BEGIN(InstCombine_LaneWrittenIntoStoredVectorIsInserted)
{
    const MicroReg     stack   = CallConv::get(CallConvKind::Swag).stackPointer;
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg scalar  = MicroReg::virtualIntReg(2);
    constexpr MicroReg source  = MicroReg::virtualFloatReg(1);
    constexpr MicroReg updated = MicroReg::virtualFloatReg(2);

    enum class Case
    {
        ByteLane,
        TwoWordLanes,
        ImmediateDwordLane,
        SourceRedefined,
        QwordLane,
        ImmediateQwordLane,
        UnalignedQwordLane,
        ScalarRedefined,
    };

    for (const Case testCase : {Case::ByteLane, Case::TwoWordLanes, Case::ImmediateDwordLane, Case::SourceRedefined, Case::QwordLane, Case::ImmediateQwordLane, Case::UnalignedQwordLane, Case::ScalarRedefined})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadAddressRegMem(base, stack, 0x20, MicroOpBits::B64);
        builder.emitLoadRegReg(scalar, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(source, MicroReg::floatReg(0), MicroOpBits::B128);
        builder.emitStoreVecMemReg(base, 0x40, source, MicroOpBits::B128);
        switch (testCase)
        {
            case Case::ByteLane:
            case Case::SourceRedefined:
                builder.emitLoadMemReg(base, 0x45, scalar, MicroOpBits::B8);
                break;
            case Case::TwoWordLanes:
                builder.emitLoadMemReg(base, 0x42, scalar, MicroOpBits::B16);
                builder.emitLoadMemReg(base, 0x4E, scalar, MicroOpBits::B16);
                break;
            case Case::ImmediateDwordLane:
                builder.emitLoadMemImm(base, 0x48, ApInt(0x1234, 32), MicroOpBits::B32);
                break;
            case Case::QwordLane:
            case Case::ScalarRedefined:
                builder.emitLoadMemReg(base, 0x48, scalar, MicroOpBits::B64);
                break;
            case Case::ImmediateQwordLane:
                builder.emitLoadMemImm(base, 0x40, ApInt(0xFEDCBA9876543210ULL, 64), MicroOpBits::B64);
                break;
            case Case::UnalignedQwordLane:
                builder.emitLoadMemReg(base, 0x44, scalar, MicroOpBits::B64);
                break;
        }
        if (testCase == Case::ScalarRedefined)
            builder.emitLoadRegImm(scalar, ApInt(7, 64), MicroOpBits::B64);
        if (testCase == Case::SourceRedefined)
            builder.emitLoadRegReg(source, MicroReg::floatReg(1), MicroOpBits::B128);
        builder.emitLoadRegMem(updated, base, 0x40, MicroOpBits::B128);
        builder.emitLoadRegReg(MicroReg::floatReg(0), updated, MicroOpBits::B128);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));

        uint32_t inserts    = 0;
        uint32_t wholeLoads = 0;
        MicroOp  insertOp   = MicroOp::Add;
        uint64_t lastLane   = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadRegMem && ops && ops[0].reg == updated)
                ++wholeLoads;
            if (inst.op == MicroInstrOpcode::OpTernaryRegRegRegImm)
            {
                ++inserts;
                insertOp = ops[4].microOp;
                lastLane = ops[5].valueU64;
            }
        }

        switch (testCase)
        {
            case Case::ByteLane:
                if (wholeLoads != 0 || inserts != 1 || insertOp != MicroOp::VecInsert8 || lastLane != 5)
                    return Result::Error;
                break;
            case Case::TwoWordLanes:
                if (wholeLoads != 0 || inserts != 2 || insertOp != MicroOp::VecInsert16 || lastLane != 7)
                    return Result::Error;
                break;
            case Case::ImmediateDwordLane:
                if (wholeLoads != 0 || inserts != 1 || insertOp != MicroOp::VecInsert32 || lastLane != 2)
                    return Result::Error;
                break;
            case Case::QwordLane:
                if (wholeLoads != 0 || inserts != 1 || insertOp != MicroOp::VecInsert64 || lastLane != 1)
                    return Result::Error;
                break;
            case Case::ImmediateQwordLane:
                if (wholeLoads != 0 || inserts != 1 || insertOp != MicroOp::VecInsert64 || lastLane != 0)
                    return Result::Error;
                break;
            case Case::SourceRedefined:
            case Case::UnalignedQwordLane:
            case Case::ScalarRedefined:
                if (wholeLoads != 1 || inserts != 0)
                    return Result::Error;
                break;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

// Storing back the value just loaded from the same place, at the same width, writes nothing new:
// the store goes. A write through another pointer in between may have changed those bytes, and a
// different width stores other bytes; both keep the store.
SWC_TEST_BEGIN(InstCombine_StoreOfJustLoadedValueIsErased)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg other = MicroReg::virtualIntReg(2);
    constexpr MicroReg low   = MicroReg::virtualIntReg(3);
    constexpr MicroReg whole = MicroReg::virtualIntReg(4);

    enum class Shape : uint8_t
    {
        Plain,
        ForeignWrite,
        OtherWidth,
    };
    for (const Shape shape : {Shape::Plain, Shape::ForeignWrite, Shape::OtherWidth})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(base, MicroReg::intReg(1), MicroOpBits::B64);
        builder.emitLoadRegReg(other, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(low, MicroReg::intReg(8), MicroOpBits::B64);
        builder.emitLoadMemReg(base, 0x34, low, MicroOpBits::B16);
        builder.emitLoadMemReg(base, 0x36, low, MicroOpBits::B16);
        builder.emitLoadRegMem(whole, base, 0x34, MicroOpBits::B32);
        if (shape == Shape::ForeignWrite)
            builder.emitLoadMemImm(other, 0, ApInt(7, 32), MicroOpBits::B32);
        builder.emitLoadMemReg(base, 0x34, whole, shape == Shape::OtherWidth ? MicroOpBits::B16 : MicroOpBits::B32);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));

        uint32_t storesBack = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::LoadMemReg && ops && ops[1].reg == whole)
                ++storesBack;
        }
        if (storesBack != (shape == Shape::Plain ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A jump on the carry of a sum of two dwords held in qwords is decided: the sum cannot
// carry. A qword operand keeps the carry possible, and the guard with it.
SWC_TEST_BEGIN(InstCombine_RangeProvedBranch_SumOfDwordsNeverCarries)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg left  = MicroReg::virtualIntReg(2);
    constexpr MicroReg right = MicroReg::virtualIntReg(3);
    for (const MicroOpBits rightBits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef passed = builder.createLabel();
        builder.emitLoadRegMem(left, base, 0, MicroOpBits::B32);
        builder.emitLoadRegMem(right, base, 8, rightBits);
        builder.emitOpBinaryRegReg(left, right, MicroOp::Add, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, passed);
        const MicroInstrRef jumpRef = builder.instructions().lastInstructionRef();
        builder.emitLoadMemImm(base, 16, ApInt(1, 32), MicroOpBits::B32);
        builder.placeLabel(passed);
        builder.emitLoadMemReg(base, 24, left, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));

        const MicroInstr* jump = builder.instructions().ptr(jumpRef);
        if (!jump || jump->op != MicroInstrOpcode::JumpCond)
            return Result::Error;
        const MicroCond expected = rightBits == MicroOpBits::B32 ? MicroCond::Unconditional : MicroCond::AboveOrEqual;
        if (jump->ops(builder.operands())[0].cpuCond != expected)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A dword compared against the dword maximum never exceeds it, so the jump to the report
// of a narrowing conversion goes away. A qword can exceed it and keeps the jump.
SWC_TEST_BEGIN(InstCombine_RangeProvedBranch_DwordNeverAboveDwordMaximum)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg value = MicroReg::virtualIntReg(2);
    constexpr MicroReg limit = MicroReg::virtualIntReg(3);
    for (const MicroOpBits valueBits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        MicroBuilder        builder(ctx);
        const MicroLabelRef fail = builder.createLabel();
        const MicroLabelRef done = builder.createLabel();
        builder.emitLoadRegMem(value, base, 0, valueBits);
        builder.emitLoadRegImm(limit, ApInt(uint64_t{0xFFFFFFFF}, 64), MicroOpBits::B64);
        builder.emitCmpRegReg(value, limit, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Above, MicroOpBits::B32, fail);
        const MicroInstrRef jumpRef = builder.instructions().lastInstructionRef();
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, done);
        builder.placeLabel(fail);
        builder.emitLoadMemImm(base, 16, ApInt(1, 32), MicroOpBits::B32);
        builder.placeLabel(done);
        builder.emitLoadMemReg(base, 24, value, MicroOpBits::B32);
        builder.emitRet();

        // The first sweep may fold the constant into the compare; the second decides the jump.
        SWC_RESULT(runInstCombinePass(builder));
        SWC_RESULT(runInstCombinePass(builder));

        if ((builder.instructions().ptr(jumpRef) == nullptr) != (valueBits == MicroOpBits::B32))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A guard repeating the test of an earlier guard on the same value is resolved. It stays
// when the value changed in between, when the earlier test guards no report, or when the
// repeated test is the program's own branch rather than a guard.
SWC_TEST_BEGIN(InstCombine_RepeatedGuard_ResolvedOnlyBehindTheSameGuard)
{
    enum class Shape : uint8_t
    {
        Repeated,
        IndexChanged,
        EarlierIsNoGuard,
        LaterIsNoGuard,
    };

    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg index = MicroReg::virtualIntReg(2);
    constexpr MicroReg value = MicroReg::virtualIntReg(3);
    for (const Shape shape : {Shape::Repeated, Shape::IndexChanged, Shape::EarlierIsNoGuard, Shape::LaterIsNoGuard})
    {
        const IdentifierRef reportId = ctx.idMgr().runtimeFunction(IdentifierManager::RuntimeFunctionKind::SafetyPanic);
        SymbolFunction      report(nullptr, TokenRef::invalid(), reportId, SymbolFlagsE::Zero);
        SymbolFunction      other(nullptr, TokenRef::invalid(), IdentifierRef::invalid(), SymbolFlagsE::Zero);

        MicroBuilder        builder(ctx);
        const MicroLabelRef first  = builder.createLabel();
        const MicroLabelRef second = builder.createLabel();
        builder.emitLoadRegMem(index, base, 0, MicroOpBits::B64);
        builder.emitCmpRegImm(index, ApInt(16, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, first);
        builder.emitCallLocal(shape == Shape::EarlierIsNoGuard ? &other : &report, CallConvKind::Swag);
        builder.placeLabel(first);
        builder.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
        if (shape == Shape::IndexChanged)
            builder.emitLoadRegMem(index, base, 16, MicroOpBits::B64);
        builder.emitCmpRegImm(index, ApInt(16, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, second);
        const MicroInstrRef jumpRef = builder.instructions().lastInstructionRef();
        builder.emitCallLocal(shape == Shape::LaterIsNoGuard ? &other : &report, CallConvKind::Swag);
        builder.placeLabel(second);
        builder.emitLoadMemReg(base, 24, value, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));

        const MicroInstr* jump = builder.instructions().ptr(jumpRef);
        if (!jump || jump->op != MicroInstrOpcode::JumpCond)
            return Result::Error;
        const MicroCond expected = shape == Shape::Repeated ? MicroCond::Unconditional : MicroCond::Below;
        if (jump->ops(builder.operands())[0].cpuCond != expected)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_ScalarVectorProjectionsKeepTheOriginalMemorySnapshot)
{
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg low     = MicroReg::virtualIntReg(2);
    constexpr MicroReg high    = MicroReg::virtualIntReg(3);
    constexpr MicroReg whole   = MicroReg::virtualFloatReg(1);
    constexpr MicroReg shifted = MicroReg::virtualFloatReg(2);
    for (const bool vectorLoad : {false, true})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
        if (vectorLoad)
            builder.emitLoadVecRegMem(whole, base, 16, MicroOpBits::B128);
        else
            builder.emitLoadRegMem(whole, base, 16, MicroOpBits::B128);
        builder.emitLoadMemImm(base, 16, ApInt(99, 64), MicroOpBits::B64);
        const auto overwrite = builder.instructions().lastInstructionRef();
        builder.emitLoadRegReg(base, MicroReg::intReg(3), MicroOpBits::B64);
        builder.emitLoadRegReg(low, whole, MicroOpBits::B64);
        const auto lowCopy = builder.instructions().lastInstructionRef();
        builder.emitVecShuffleRegRegImm(shifted, whole, 0xEE, MicroOpBits::B128);
        builder.emitLoadRegReg(high, shifted, MicroOpBits::B64);
        const auto highCopy = builder.instructions().lastInstructionRef();
        builder.emitLoadMemReg(base, 0, low, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 8, high, MicroOpBits::B64);
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));

        MicroReg fields[2]  = {MicroReg::invalid(), MicroReg::invalid()};
        bool     afterWrite = false;
        uint32_t loads      = 0;
        for (auto it = builder.instructions().view().begin(), end = builder.instructions().view().end(); it != end; ++it)
        {
            afterWrite |= it.current == overwrite;
            if (it->op == MicroInstrOpcode::VecShuffleRegRegImm || it->op == MicroInstrOpcode::LoadVecRegMem)
                return Result::Error;
            if (it->op != MicroInstrOpcode::LoadRegMem)
                continue;
            const auto* ops = it->ops(builder.operands());
            if (afterWrite || ops[2].opBits != MicroOpBits::B64 || ops[1].reg != base ||
                (ops[3].valueU64 != 16 && ops[3].valueU64 != 24))
                return Result::Error;
            fields[(ops[3].valueU64 - 16) / 8] = ops[0].reg;
            ++loads;
        }
        if (loads != 2 || !fields[0].isVirtualInt() || !fields[1].isVirtualInt() || fields[0] == fields[1] ||
            builder.instructions().ptr(lowCopy)->ops(builder.operands())[1].reg != fields[0] ||
            builder.instructions().ptr(highCopy)->ops(builder.operands())[1].reg != fields[1])
            return Result::Error;
    }
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_ScalarVectorProjectionsKeepUnsupportedShapes)
{
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg result  = MicroReg::virtualIntReg(2);
    constexpr MicroReg whole   = MicroReg::virtualFloatReg(1);
    constexpr MicroReg shifted = MicroReg::virtualFloatReg(2);
    for (uint32_t variant = 0; variant < 7; ++variant)
    {
        MicroBuilder builder(ctx);
        if (variant == 3)
            builder.emitLoadVolatileRegMem(whole, base, 0, MicroOpBits::B128);
        else
            builder.emitLoadRegMem(whole, variant == 5 ? MicroReg::instructionPointer() : base, variant == 6 ? 0x7FFFFFFF : 0, MicroOpBits::B128);
        const auto load = builder.instructions().lastInstructionRef();
        builder.emitVecShuffleRegRegImm(shifted, whole, variant == 1 ? 0xB1 : 0xEE, MicroOpBits::B128);
        builder.emitLoadRegReg(result, shifted, variant == 2 ? MicroOpBits::B32 : MicroOpBits::B64);
        builder.emitLoadMemReg(base, 32, result, MicroOpBits::B64);
        if (variant == 0)
            builder.emitStoreVecMemReg(base, 48, whole, MicroOpBits::B128);
        if (variant == 4)
            builder.emitStoreVecMemReg(base, 48, shifted, MicroOpBits::B128);
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));
        const auto* inst = builder.instructions().ptr(load);
        if (!inst || inst->op != (variant == 3 ? MicroInstrOpcode::LoadVolatileRegMem : MicroInstrOpcode::LoadRegMem) ||
            inst->ops(builder.operands())[2].opBits != MicroOpBits::B128)
            return Result::Error;
    }
}
SWC_TEST_END()

// An interface copied through a vector register hands its receiver straight to an
// argument register: that projection is a field read too.
SWC_TEST_BEGIN(InstCombine_ScalarVectorProjectionsFeedPhysicalRegisters)
{
    constexpr MicroReg base    = MicroReg::virtualIntReg(1);
    constexpr MicroReg table   = MicroReg::virtualIntReg(2);
    constexpr MicroReg whole   = MicroReg::virtualFloatReg(1);
    constexpr MicroReg shifted = MicroReg::virtualFloatReg(2);
    MicroBuilder       builder(ctx);
    builder.emitLoadRegReg(base, MicroReg::intReg(2), MicroOpBits::B64);
    builder.emitLoadRegMem(whole, base, 0, MicroOpBits::B128);
    builder.emitVecShuffleRegRegImm(shifted, whole, 0xEE, MicroOpBits::B128);
    builder.emitLoadRegReg(table, shifted, MicroOpBits::B64);
    builder.emitLoadRegReg(MicroReg::intReg(2), whole, MicroOpBits::B64);
    const auto receiver = builder.instructions().lastInstructionRef();
    builder.emitLoadMemReg(base, 32, table, MicroOpBits::B64);
    builder.emitRet();
    SWC_RESULT(runInstCombinePass(builder));

    uint32_t loads = 0;
    for (const auto& inst : builder.instructions().view())
    {
        if (inst.op == MicroInstrOpcode::VecShuffleRegRegImm)
            return Result::Error;
        if (inst.op == MicroInstrOpcode::LoadRegMem)
        {
            const auto* ops = inst.ops(builder.operands());
            if (ops[2].opBits != MicroOpBits::B64 || ops[1].reg != base || (ops[3].valueU64 != 0 && ops[3].valueU64 != 8))
                return Result::Error;
            ++loads;
        }
    }
    const auto* copy = builder.instructions().ptr(receiver);
    if (loads != 2 || !copy || copy->op != MicroInstrOpcode::LoadRegReg || !copy->ops(builder.operands())[1].reg.isVirtualInt())
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_ScalarVectorProjectionsPreserveLiveLoopJoins)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg value = MicroReg::virtualIntReg(2);
    constexpr MicroReg whole = MicroReg::virtualFloatReg(1);
    for (const bool readBeforeLoad : {false, true})
    {
        MicroBuilder builder(ctx);
        const auto   loop = builder.createLabel();
        builder.emitLoadRegReg(whole, MicroReg::floatReg(0), MicroOpBits::B128);
        builder.placeLabel(loop);
        if (readBeforeLoad)
            builder.emitStoreVecMemReg(base, 32, whole, MicroOpBits::B128);
        builder.emitLoadRegMem(whole, base, 0, MicroOpBits::B128);
        builder.emitLoadRegReg(value, whole, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
        builder.emitCmpRegImm(base, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, loop);
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));
        uint32_t wideLoads = 0;
        for (const auto& inst : builder.instructions().view())
            if (inst.op == MicroInstrOpcode::LoadRegMem && inst.ops(builder.operands())[2].opBits == MicroOpBits::B128)
                ++wideLoads;
        if (wideLoads != static_cast<uint32_t>(readBeforeLoad))
            return Result::Error;
    }
}
SWC_TEST_END()

// A value parameter's field read in a loop stays a load, which loop-invariant code
// motion hoists, instead of a memory operand re-read on every trip. Modes:
//   0 - immutable storage, in a loop: kept a load.
//   1 - ordinary pointer, in a loop: folded.
//   2 - immutable storage, no loop: folded.
SWC_TEST_BEGIN(InstCombine_ImmutableParameterReadInLoopStaysALoad)
{
    for (const uint32_t mode : {0u, 1u, 2u})
    {
        constexpr MicroReg parameter = MicroReg::virtualIntReg(1);
        constexpr MicroReg output    = MicroReg::virtualIntReg(2);
        constexpr MicroReg total     = MicroReg::virtualIntReg(3);
        constexpr MicroReg value     = MicroReg::virtualIntReg(4);
        constexpr MicroReg count     = MicroReg::virtualIntReg(5);
        MicroBuilder       builder(ctx);
        const auto         loop = builder.createLabel();
        builder.emitLoadRegReg(parameter, MicroReg::intReg(2), MicroOpBits::B64);
        builder.emitLoadRegReg(output, MicroReg::intReg(3), MicroOpBits::B64);
        if (mode != 1)
            builder.markImmutableStorageBase(parameter);
        builder.emitLoadRegImm(total, ApInt(0, 64), MicroOpBits::B64);
        builder.emitLoadRegImm(count, ApInt(0, 64), MicroOpBits::B64);
        if (mode != 2)
            builder.placeLabel(loop);
        builder.emitLoadRegMem(value, parameter, 8, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(total, value, MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadMemReg(output, 0, total, MicroOpBits::B64);
        if (mode != 2)
        {
            builder.emitOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitCmpRegImm(count, ApInt(10, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
        }
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));

        const bool kept = mode == 0;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadRegMem) != (kept ? 1u : 0u) ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegMem) != (kept ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    void emitScaledAdd(MicroBuilder& builder, MicroOpBits bits, uint64_t coefficient, bool productOnRight, uint32_t mode)
    {
        constexpr MicroReg x       = MicroReg::virtualIntReg(1);
        constexpr MicroReg y       = MicroReg::virtualIntReg(2);
        constexpr MicroReg product = MicroReg::virtualIntReg(3);
        constexpr MicroReg copied  = MicroReg::virtualIntReg(4);
        constexpr MicroReg flags   = MicroReg::virtualIntReg(5);
        builder.emitLoadRegReg(x, MicroReg::intReg(1), bits);
        builder.emitLoadRegReg(y, MicroReg::intReg(2), bits);
        builder.emitLoadRegReg(product, x, bits);
        builder.emitOpBinaryRegImm(product, ApInt(coefficient, getNumBits(bits)), MicroOp::MultiplySigned, bits);
        if (mode == 1)
            builder.emitLoadMemReg(MicroReg::intReg(3), 8, product, bits);
        if (mode == 2)
        {
            builder.emitSetCondReg(flags, MicroCond::Overflow);
            builder.emitLoadMemReg(MicroReg::intReg(3), 16, flags, MicroOpBits::B8);
        }
        builder.emitLoadRegReg(copied, product, mode == 4 ? MicroOpBits::B16 : bits);
        if (mode == 5)
            builder.emitCallReg(MicroReg::intReg(3), CallConvKind::Swag);
        if (mode == 7)
            builder.emitLoadRegImm(product, ApInt(9, getNumBits(bits)), bits);
        const MicroReg result = productOnRight ? y : copied;
        builder.emitOpBinaryRegReg(result, productOnRight ? copied : y, MicroOp::Add, bits);
        if (mode == 3)
        {
            builder.emitSetCondReg(flags, MicroCond::Overflow);
            builder.emitLoadMemReg(MicroReg::intReg(3), 24, flags, MicroOpBits::B8);
        }
        builder.emitLoadMemReg(MicroReg::intReg(3), 0, result, bits);
        if (mode == 6)
            builder.emitLoadMemReg(MicroReg::intReg(3), 32, y, bits);
        builder.emitRet();
    }
}

SWC_TEST_BEGIN(InstCombine_ScaledAdd_ExposesIndependentShiftAndSum)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const uint64_t coefficient : {17ull, 33ull, 257ull, 65537ull})
        {
            for (const bool productOnRight : {false, true})
            {
                MicroBuilder builder(ctx);
                emitScaledAdd(builder, bits, coefficient, productOnRight, 0);
                SWC_RESULT(runInstCombinePass(builder));
                MicroOp  operation = MicroOp::Add;
                uint64_t immediate = 0;
                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 1 ||
                    !firstBinaryRegImm(builder, operation, immediate) || operation != MicroOp::ShiftLeft || immediate != static_cast<uint64_t>(std::countr_zero(coefficient - 1)) ||
                    Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::Add) != 2)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_ScaledAdd_KeepsExtraReadersFlagsAndBoundaries)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const uint32_t mode : {1u, 2u, 3u, 4u, 5u})
        {
            for (const bool productOnRight : {false, true})
            {
                MicroBuilder builder(ctx);
                emitScaledAdd(builder, bits, 33, productOnRight, mode);
                SWC_RESULT(runInstCombinePass(builder));
                MicroOp  operation = MicroOp::Add;
                uint64_t immediate = 0;
                if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 1 ||
                    !firstBinaryRegImm(builder, operation, immediate) || operation != MicroOp::MultiplySigned || immediate != 33)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_ScaledAdd_KeepsLiveAddendAndChangedCopySource)
{
    for (const uint32_t mode : {6u, 7u})
    {
        MicroBuilder builder(ctx);
        emitScaledAdd(builder, MicroOpBits::B64, 33, false, mode);
        SWC_RESULT(runInstCombinePass(builder));
        MicroOp  operation = MicroOp::Add;
        uint64_t immediate = 0;
        if (!firstBinaryRegImm(builder, operation, immediate) || operation != MicroOp::MultiplySigned || immediate != 33)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_ScaledAdd_KeepsOtherCoefficients)
{
    for (const uint64_t coefficient : {9ull, 35ull})
    {
        MicroBuilder builder(ctx);
        emitScaledAdd(builder, MicroOpBits::B64, coefficient, false, 0);
        SWC_RESULT(runInstCombinePass(builder));
        MicroOp  operation = MicroOp::Add;
        uint64_t immediate = 0;
        if ((firstBinaryRegImm(builder, operation, immediate) && operation == MicroOp::ShiftLeft) ||
            Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::Add) != 1)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// Reassociation may shorten the product path, but it adds a second addition
// to the other operand's path. A weighted accumulation must retain one
// accumulator addition, including after a copy or an earlier body update.
SWC_TEST_BEGIN(InstCombine_ScaledAdd_KeepsLoopCarriedAddendChains)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool productOnRight : {false, true})
        {
            for (uint32_t mode = 0; mode < 3; ++mode)
            {
                const MicroReg accumulator = MicroReg::virtualIntReg(1);
                const MicroReg product     = MicroReg::virtualIntReg(2);
                const MicroReg counter     = MicroReg::virtualIntReg(3);
                const MicroReg copy        = MicroReg::virtualIntReg(4);
                MicroBuilder   builder(ctx);
                const auto     loop = builder.createLabel();
                builder.emitLoadRegReg(accumulator, MicroReg::intReg(1), bits);
                builder.emitLoadRegImm(counter, ApInt(0, 64), MicroOpBits::B64);
                builder.placeLabel(loop);
                builder.emitLoadRegMem(product, MicroReg::intReg(2), 0, bits);
                builder.emitOpBinaryRegImm(product, ApInt(33, getNumBits(bits)), MicroOp::MultiplySigned, bits);
                if (mode == 1)
                    builder.emitOpBinaryRegImm(accumulator, ApInt(1, getNumBits(bits)), MicroOp::Add, bits);
                MicroReg addend = accumulator;
                if (mode == 2)
                {
                    builder.emitLoadRegReg(copy, accumulator, bits);
                    addend = copy;
                }
                if (productOnRight)
                {
                    builder.emitOpBinaryRegReg(addend, product, MicroOp::Add, bits);
                    if (addend != accumulator)
                        builder.emitLoadRegReg(accumulator, addend, bits);
                }
                else
                {
                    builder.emitOpBinaryRegReg(product, addend, MicroOp::Add, bits);
                    builder.emitLoadRegReg(accumulator, product, bits);
                }
                builder.emitOpBinaryRegImm(counter, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
                builder.emitCmpRegImm(counter, ApInt(16, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, loop);
                builder.emitLoadMemReg(MicroReg::intReg(3), 0, accumulator, bits);
                builder.emitRet();
                SWC_RESULT(runInstCombinePass(builder));
                bool retainedProduct = false;
                for (const MicroInstr& inst : builder.instructions().view())
                {
                    const auto* ops = inst.ops(builder.operands());
                    if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops &&
                        ops[2].microOp == MicroOp::MultiplySigned && ops[3].valueU64 == 33)
                        retainedProduct = true;
                }
                if (!retainedProduct)
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    void emitAffineChain(MicroBuilder& builder, MicroOpBits bits, uint64_t coefficient, uint32_t stages, bool productOnRight, uint32_t mode)
    {
        const std::array sources{MicroReg::intReg(1), MicroReg::intReg(2), MicroReg::intReg(8), MicroReg::intReg(9), MicroReg::intReg(10)};
        for (uint32_t i = 0; i <= stages; ++i)
            builder.emitLoadRegReg(MicroReg::virtualIntReg(i + 1), sources[i], bits);
        MicroReg accumulator = MicroReg::virtualIntReg(8);
        builder.emitLoadRegReg(accumulator, MicroReg::virtualIntReg(1), bits);
        for (uint32_t stage = 0; stage < stages; ++stage)
        {
            builder.emitOpBinaryRegImm(accumulator, ApInt(coefficient, getNumBits(bits)), MicroOp::MultiplySigned, bits);
            if (mode == 2 && stage == 1)
            {
                builder.emitSetCondReg(MicroReg::virtualIntReg(20), MicroCond::Overflow);
                builder.emitLoadMemReg(MicroReg::intReg(11), 24, MicroReg::virtualIntReg(20), MicroOpBits::B8);
            }
            if (mode == 3 && stage == 1)
            {
                const MicroReg partial = MicroReg::virtualIntReg(21);
                builder.emitLoadRegReg(partial, accumulator, MicroOpBits::B16);
                accumulator = partial;
            }
            const MicroReg addend = MicroReg::virtualIntReg(stage + 2);
            if (mode == 8 && stage == 1)
                builder.emitOpBinaryRegImm(addend, ApInt(1, getNumBits(bits)), MicroOp::Add, bits);
            const MicroReg result = productOnRight ? addend : accumulator;
            builder.emitOpBinaryRegReg(result, productOnRight ? accumulator : addend, MicroOp::Add, bits);
            accumulator = result;
            if (mode == 1 && stage == 0)
                builder.emitLoadMemReg(MicroReg::intReg(11), 8, accumulator, bits);
            if (mode == 4 && stage == 0)
                builder.emitCallReg(MicroReg::intReg(11), CallConvKind::Swag);
            if (mode == 5 && stage == 0)
                builder.placeLabel(builder.createLabel());
            if (mode == 6 && stage == 0 && !productOnRight)
                builder.emitLoadRegImm(addend, ApInt(9, getNumBits(bits)), bits);
        }
        if (mode == 9)
            builder.emitOpBinaryRegReg(accumulator, MicroReg::virtualIntReg(1), MicroOp::MultiplyHighUnsigned, bits);
        if (mode == 10 || mode == 11)
            builder.emitOpBinaryRegImm(accumulator, ApInt(mode == 10 ? 10 : 65536, getNumBits(bits)), mode == 10 ? MicroOp::DivideUnsigned : MicroOp::ModuloUnsigned, bits);
        if (mode == 7)
        {
            builder.emitSetCondReg(MicroReg::virtualIntReg(20), MicroCond::Overflow);
            builder.emitLoadMemReg(MicroReg::intReg(11), 24, MicroReg::virtualIntReg(20), MicroOpBits::B8);
        }
        builder.emitLoadMemReg(MicroReg::intReg(11), 0, accumulator, bits);
        builder.emitRet();
    }
}

SWC_TEST_BEGIN(InstCombine_AffineChain_BalancesWithoutMoreArithmetic)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool productOnRight : {false, true})
        {
            for (const uint32_t stages : {3u, 4u})
            {
                MicroBuilder builder(ctx);
                emitAffineChain(builder, bits, 17, stages, productOnRight, 0);
                SWC_RESULT(runInstCombinePass(builder));
                MicroOp  operation = MicroOp::Add;
                uint64_t immediate = 0;
                if (!firstBinaryRegImm(builder, operation, immediate) ||
                    operation != (stages == 3 ? MicroOp::MultiplySigned : MicroOp::ShiftLeft) ||
                    immediate != (stages == 3 ? 4913u : 4u) ||
                    Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::Add) != (stages == 3 ? stages : stages * 2))
                    return Result::Error;
            }
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_AffineChain_KeepsReadersFlagsAndBoundaries)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (uint32_t mode = 1; mode <= 11; ++mode)
        {
            MicroBuilder builder(ctx);
            emitAffineChain(builder, bits, 33, 3, false, mode);
            SWC_RESULT(runInstCombinePass(builder));
            MicroOp    operation = MicroOp::Add;
            uint64_t   immediate = 0;
            const bool balanced  = firstBinaryRegImm(builder, operation, immediate) && operation == MicroOp::MultiplySigned && immediate == 35937;
            if (balanced != (mode == 6 || mode == 11))
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_AffineChain_KeepsShortAndUnencodableProducts)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const uint64_t coefficient : {33ull, 65537ull})
        {
            const uint32_t stages = coefficient == 33 ? 2u : 3u;
            MicroBuilder   builder(ctx);
            emitAffineChain(builder, bits, coefficient, stages, false, 0);
            SWC_RESULT(runInstCombinePass(builder));
            MicroOp  operation = MicroOp::Add;
            uint64_t immediate = 0;
            if (!firstBinaryRegImm(builder, operation, immediate) || operation != MicroOp::ShiftLeft ||
                immediate != static_cast<uint64_t>(std::countr_zero(coefficient - 1)) ||
                Backend::Unittest::countBinaryRegRegOp(builder, MicroOp::Add) != stages * 2)
                return Result::Error;
        }
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_ZeroVectorEqualityRequiresStableInput)
{
    constexpr MicroReg value  = MicroReg::virtualFloatReg(1);
    constexpr MicroReg zero   = MicroReg::virtualFloatReg(2);
    constexpr MicroReg vector = MicroReg::virtualFloatReg(3);
    constexpr MicroReg mask   = MicroReg::virtualIntReg(1);
    constexpr MicroReg result = MicroReg::virtualIntReg(2);
    for (uint32_t variant = 0; variant < 3; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(value, MicroReg::floatReg(0), MicroOpBits::B128);
        builder.emitClearReg(zero, MicroOpBits::B128);
        builder.emitOpBinaryRegRegReg(vector, variant == 1 ? zero : value, variant == 1 ? value : zero, MicroOp::VecCmpEq16, MicroOpBits::B128);
        if (variant == 2)
            builder.emitClearReg(value, MicroOpBits::B128);
        builder.emitVecUnaryRegReg(mask, vector, MicroOp::VecMoveMaskB, MicroOpBits::B128);
        builder.emitCmpRegImm(mask, ApInt(0xFFFF, 32), MicroOpBits::B32);
        builder.emitSetCondReg(result, MicroCond::NotEqual);
        builder.emitLoadRegReg(MicroReg::intReg(0), result, MicroOpBits::B8);
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));
        uint32_t xorCount = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[4].microOp == MicroOp::VecXor)
                ++xorCount;
        }
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::VecTestReg) != 1 || xorCount != (variant == 2 ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_VectorEqualityMaskRequiresDeadValues)
{
    constexpr MicroReg left   = MicroReg::virtualFloatReg(1);
    constexpr MicroReg right  = MicroReg::virtualFloatReg(2);
    constexpr MicroReg vector = MicroReg::virtualFloatReg(3);
    constexpr MicroReg mask   = MicroReg::virtualIntReg(1);
    constexpr MicroReg result = MicroReg::virtualIntReg(2);
    for (uint32_t variant = 0; variant < 8; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(left, MicroReg::floatReg(0), MicroOpBits::B128);
        builder.emitLoadRegReg(right, MicroReg::floatReg(1), MicroOpBits::B128);
        const MicroOp ops[] = {MicroOp::VecCmpEq8, MicroOp::VecCmpEq16, MicroOp::VecCmpEq32, MicroOp::VecCmpEq64};
        builder.emitOpBinaryRegRegReg(vector, left, right, variant == 7 ? MicroOp::VecCmpGtS16 : ops[variant < 4 ? variant : 1], MicroOpBits::B128);
        builder.emitVecUnaryRegReg(mask, vector, MicroOp::VecMoveMaskB, MicroOpBits::B128);
        builder.emitCmpRegImm(mask, ApInt(0xFFFF, 32), MicroOpBits::B32);
        builder.emitSetCondReg(result, MicroCond::NotEqual);
        if (variant == 4)
            builder.emitLoadMemReg(MicroReg::intReg(2), 0, vector, MicroOpBits::B128);
        if (variant == 5)
            builder.emitLoadRegReg(MicroReg::intReg(3), mask, MicroOpBits::B32);
        if (variant == 6)
            builder.emitSetCondReg(MicroReg::intReg(3), MicroCond::Parity);
        builder.emitLoadRegReg(MicroReg::intReg(0), result, MicroOpBits::B8);
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::VecTestReg) != (variant < 4 ? 1u : 0u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_WordComparisonMaskRequiresCanonicalLanes)
{
    constexpr MicroReg left   = MicroReg::virtualFloatReg(1);
    constexpr MicroReg right  = MicroReg::virtualFloatReg(2);
    constexpr MicroReg vector = MicroReg::virtualFloatReg(3);
    constexpr MicroReg mask   = MicroReg::virtualIntReg(1);
    constexpr MicroReg result = MicroReg::virtualIntReg(2);
    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegReg(left, MicroReg::floatReg(0), MicroOpBits::B128);
        builder.emitLoadRegReg(right, MicroReg::floatReg(1), MicroOpBits::B128);
        builder.emitOpBinaryRegRegReg(vector, left, right, variant == 1 ? MicroOp::VecXor : MicroOp::VecCmpEq16, MicroOpBits::B128);
        builder.emitVecUnaryRegReg(mask, vector, MicroOp::VecMoveMaskB, MicroOpBits::B128);
        builder.emitOpBinaryRegImm(mask, ApInt(0xAAAA, 32), MicroOp::And, MicroOpBits::B32);
        builder.emitCmpRegImm(mask, ApInt(0xAAAA, 32), MicroOpBits::B32);
        builder.emitSetCondReg(result, variant == 2 ? MicroCond::Above : MicroCond::Equal);
        if (variant == 3)
            builder.emitLoadRegReg(MicroReg::intReg(3), mask, MicroOpBits::B32);
        if (variant == 4)
            builder.emitSetCondReg(MicroReg::intReg(3), MicroCond::Above);
        builder.emitLoadRegReg(MicroReg::intReg(0), result, MicroOpBits::B8);
        builder.emitRet();
        SWC_RESULT(runInstCombinePass(builder));
        uint32_t masks = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const auto* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[2].microOp == MicroOp::And)
                ++masks;
        }
        if (masks != (variant == 0 ? 0u : 1u))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // `merged` is the setcc of one of two compares, joined; `cmp merged, 0;
    // set<cond> out` then stores `out`. With `fromLoad`, the second path copies a
    // loaded byte instead of a setcc.
    void emitBooleanByteRetest(MicroBuilder& builder, MicroCond retestCond, bool fromLoad)
    {
        constexpr MicroReg base   = MicroReg::virtualIntReg(1);
        constexpr MicroReg value  = MicroReg::virtualIntReg(2);
        constexpr MicroReg first  = MicroReg::virtualIntReg(3);
        constexpr MicroReg second = MicroReg::virtualIntReg(4);
        constexpr MicroReg merged = MicroReg::virtualIntReg(5);
        constexpr MicroReg out    = MicroReg::virtualIntReg(6);
        const auto         done   = builder.createLabel();

        builder.emitLoadRegMem(value, base, 0, MicroOpBits::B8);
        builder.emitCmpRegImm(value, ApInt(3, 64), MicroOpBits::B8);
        builder.emitSetCondReg(first, MicroCond::Equal);
        builder.emitLoadRegReg(merged, first, MicroOpBits::B8);
        builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, done);
        if (fromLoad)
            builder.emitLoadRegMem(second, base, 1, MicroOpBits::B8);
        else
        {
            builder.emitCmpRegImm(value, ApInt(2, 64), MicroOpBits::B8);
            builder.emitSetCondReg(second, MicroCond::Equal);
            builder.emitLoadZeroExtendRegReg(second, second, MicroOpBits::B32, MicroOpBits::B8);
        }
        builder.emitLoadRegReg(merged, second, MicroOpBits::B8);
        builder.placeLabel(done);
        builder.emitCmpRegImm(merged, ApInt(0, 64), MicroOpBits::B8);
        builder.emitSetCondReg(out, retestCond);
        builder.emitLoadMemReg(base, 8, out, MicroOpBits::B8);
        builder.emitRet();
    }

    uint32_t countSetCond(const MicroBuilder& builder, MicroCond cond)
    {
        uint32_t count = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::SetCondReg && ops && ops[1].cpuCond == cond)
                ++count;
        }
        return count;
    }
}

// A joined boolean byte tested against zero and set again is the byte itself.
SWC_TEST_BEGIN(InstCombine_BooleanByteRetest_BecomesCopy)
{
    MicroBuilder builder(ctx);
    emitBooleanByteRetest(builder, MicroCond::NotEqual, false);

    SWC_RESULT(runInstCombinePass(builder));

    if (countSetCond(builder, MicroCond::NotEqual) != 0)
        return Result::Error;
    if (!hasLoadRegRegBits(builder, MicroReg::virtualIntReg(6), MicroOpBits::B8))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// `sete` of the retest, the flipped byte, stays for the branch fusions.
SWC_TEST_BEGIN(InstCombine_BooleanByteRetestEqual_Kept)
{
    MicroBuilder builder(ctx);
    emitBooleanByteRetest(builder, MicroCond::Equal, false);

    SWC_RESULT(runInstCombinePass(builder));

    if (countSetCond(builder, MicroCond::Equal) != 3)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A loaded byte may hold any value: the retest normalizes it and stays.
SWC_TEST_BEGIN(InstCombine_ByteRetestOfLoadedByte_Kept)
{
    MicroBuilder builder(ctx);
    emitBooleanByteRetest(builder, MicroCond::NotEqual, true);

    SWC_RESULT(runInstCombinePass(builder));

    if (countSetCond(builder, MicroCond::NotEqual) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// A byte one setcc wrote is the branch fusions' to fold onto its flags: the
// retest stays a setcc for them.
SWC_TEST_BEGIN(InstCombine_ByteRetestOfOneSetcc_Kept)
{
    constexpr MicroReg base  = MicroReg::virtualIntReg(1);
    constexpr MicroReg value = MicroReg::virtualIntReg(2);
    constexpr MicroReg flag  = MicroReg::virtualIntReg(3);
    constexpr MicroReg out   = MicroReg::virtualIntReg(4);
    MicroBuilder       builder(ctx);

    builder.emitLoadRegMem(value, base, 0, MicroOpBits::B64);
    builder.emitCmpRegImm(value, ApInt(0, 64), MicroOpBits::B64);
    builder.emitSetCondReg(flag, MicroCond::NotEqual);
    builder.emitCmpRegImm(flag, ApInt(0, 64), MicroOpBits::B8);
    builder.emitSetCondReg(out, MicroCond::Equal);
    builder.emitLoadMemReg(base, 8, out, MicroOpBits::B8);
    builder.emitRet();

    SWC_RESULT(runInstCombinePass(builder));

    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(InstCombine_PacksMatchingLaneTreesUnderAnInterleave)
{
    // t0 = x0 * x0 + y0 * y0 + c and t1 = x1 * x1 + y1 * y1 + c, interleaved into one
    // vector, the paired distances of an n-body step. Variants:
    //   0 - packed: two multiplies and two additions, the interleave moved to x, y and c.
    //   1 - the partial sum s0 is also stored: only the last addition would pack, kept.
    //   2 - lane 1 subtracts its squares: the trees differ, kept.
    //   3 - the build does not vectorize: kept.
    //   4 - x1 is reloaded between its square and the interleave: kept.
    constexpr MicroReg base = MicroReg::virtualIntReg(1);
    for (uint32_t variant = 0; variant < 5; ++variant)
    {
        MicroBuilder             builder(ctx);
        X64Encoder               encoder(ctx);
        Runtime::BuildCfgBackend config{};
        config.optimLevel = Runtime::BuildCfgBackendOptimLevel::O2;
        config.vectorize  = variant != 3;
        builder.setBackendBuildCfg(config);

        const auto reg = [](uint32_t index) {
            return MicroReg::virtualFloatReg(index);
        };
        builder.emitLoadRegMem(reg(1), base, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(reg(2), base, 8, MicroOpBits::B64);
        builder.emitLoadRegMem(reg(3), base, 16, MicroOpBits::B64);
        builder.emitLoadRegMem(reg(4), base, 24, MicroOpBits::B64);
        builder.emitLoadRegMem(reg(5), base, 32, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(reg(10), reg(1), reg(1), MicroOp::FloatMultiply, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(reg(11), reg(2), reg(2), MicroOp::FloatMultiply, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(reg(12), reg(10), reg(11), MicroOp::FloatAdd, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(reg(13), reg(12), reg(5), MicroOp::FloatAdd, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(reg(20), reg(3), reg(3), MicroOp::FloatMultiply, MicroOpBits::B64);
        if (variant == 4)
            builder.emitLoadRegMem(reg(3), base, 40, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(reg(21), reg(4), reg(4), MicroOp::FloatMultiply, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(reg(22), reg(20), reg(21), variant == 2 ? MicroOp::FloatSubtract : MicroOp::FloatAdd, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(reg(23), reg(22), reg(5), MicroOp::FloatAdd, MicroOpBits::B64);
        builder.emitOpBinaryRegRegReg(reg(30), reg(13), reg(23), MicroOp::VecUnpackLo64, MicroOpBits::B128);
        builder.emitLoadMemReg(base, 48, reg(30), MicroOpBits::B128);
        if (variant == 1)
            builder.emitLoadMemReg(base, 64, reg(12), MicroOpBits::B64);
        if (variant == 4)
            builder.emitLoadMemReg(base, 64, reg(3), MicroOpBits::B64);
        builder.emitRet();

        MicroInstructionCombinePass pass;
        MicroPassManager            passManager;
        passManager.addStartPass(pass);
        MicroPassContext passContext;
        passContext.callConvKind = CallConvKind::Swag;
        SWC_RESULT(builder.runPasses(passManager, &encoder, passContext));

        uint32_t packedMultiplies = 0;
        uint32_t packedAdditions  = 0;
        uint32_t interleaves      = 0;
        MicroOp  result           = MicroOp::VecUnpackLo64;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op != MicroInstrOpcode::OpBinaryRegRegReg || ops[3].opBits != MicroOpBits::B128)
                continue;
            packedMultiplies += ops[4].microOp == MicroOp::VecMulF64;
            packedAdditions += ops[4].microOp == MicroOp::VecAddF64;
            interleaves += ops[4].microOp == MicroOp::VecUnpackLo64;
            if (ops[0].reg == reg(30))
                result = ops[4].microOp;
        }
        const bool packed = variant == 0;
        if (packed != (result == MicroOp::VecAddF64))
            return Result::Error;
        if (packed && (packedMultiplies != 2 || packedAdditions != 2 || interleaves != 3))
            return Result::Error;
        if (!packed && (packedMultiplies || packedAdditions || interleaves != 1))
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // `count += 1` selected on `a != 3 || b != 5` over two integer compares:
    //
    //     B = (a != 3) | (b != 5) ; cmp B, 0 ; T = lea [count + step] ; cmov<cond> count, T
    //
    // With `byteOnly`, B is the first setcc alone, still a byte, tested at
    // `testBits`. With `flagsRead`, a second select reads the compare's flags
    // after the first.
    struct SelectedBooleanCase
    {
        MicroCond   selectCond = MicroCond::NotEqual;
        MicroOpBits countBits  = MicroOpBits::B64;
        uint64_t    step       = 1;
        bool        byteOnly   = false;
        bool        flagsRead  = false;
        MicroOpBits testBits   = MicroOpBits::B8;
    };

    void emitSelectedBoolean(MicroBuilder& builder, const SelectedBooleanCase& test)
    {
        constexpr MicroReg base   = MicroReg::virtualIntReg(1);
        constexpr MicroReg left   = MicroReg::virtualIntReg(2);
        constexpr MicroReg right  = MicroReg::virtualIntReg(3);
        constexpr MicroReg first  = MicroReg::virtualIntReg(4);
        constexpr MicroReg second = MicroReg::virtualIntReg(5);
        constexpr MicroReg count  = MicroReg::virtualIntReg(6);
        constexpr MicroReg next   = MicroReg::virtualIntReg(7);
        constexpr MicroReg other  = MicroReg::virtualIntReg(8);

        builder.emitLoadRegMem(left, base, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(right, base, 8, MicroOpBits::B64);
        builder.emitLoadRegMem(count, base, 16, test.countBits);
        builder.emitLoadRegMem(other, base, 24, test.countBits);
        builder.emitCmpRegImm(left, ApInt(3, 64), MicroOpBits::B64);
        builder.emitSetCondReg(first, MicroCond::NotEqual);
        if (!test.byteOnly)
        {
            builder.emitLoadZeroExtendRegReg(first, first, MicroOpBits::B32, MicroOpBits::B8);
            builder.emitCmpRegImm(right, ApInt(5, 64), MicroOpBits::B64);
            builder.emitSetCondReg(second, MicroCond::NotEqual);
            builder.emitLoadZeroExtendRegReg(second, second, MicroOpBits::B32, MicroOpBits::B8);
            builder.emitOpBinaryRegReg(first, second, MicroOp::Or, MicroOpBits::B32);
        }
        builder.emitCmpRegImm(first, ApInt(0, 64), test.testBits);
        builder.emitLoadAddressRegMem(next, count, test.step, test.countBits);
        builder.emitLoadCondRegReg(count, next, test.selectCond, test.countBits);
        if (test.flagsRead)
            builder.emitLoadCondRegReg(other, count, MicroCond::Equal, test.countBits);
        builder.emitLoadMemReg(base, 16, count, test.countBits);
        builder.emitLoadMemReg(base, 24, other, test.countBits);
        builder.emitRet();
    }

    // The operation of the first `OpBinaryRegReg` that writes `dst`, or Compare when none does.
    MicroOp binaryOpOn(const MicroBuilder& builder, MicroReg dst, MicroOpBits& outBits)
    {
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpBinaryRegReg && ops && ops[0].reg == dst)
            {
                outBits = ops[2].opBits;
                return ops[3].microOp;
            }
        }
        return MicroOp::Compare;
    }
}

// A select of `count + 1` on a 0/1 register adds the register.
SWC_TEST_BEGIN(InstCombine_SelectedBooleanCount_AddsBoolean)
{
    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        MicroBuilder builder(ctx);
        emitSelectedBoolean(builder, {.countBits = bits});

        SWC_RESULT(runInstCombinePass(builder));

        MicroOpBits addBits = MicroOpBits::Zero;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 0 ||
            Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != 0)
            return Result::Error;
        if (binaryOpOn(builder, MicroReg::virtualIntReg(6), addBits) != MicroOp::Add || addBits != bits)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// `count - 1` subtracts it; a bare setcc byte is widened first.
SWC_TEST_BEGIN(InstCombine_SelectedBooleanByte_WidenedAndSubtracted)
{
    MicroBuilder builder(ctx);
    emitSelectedBoolean(builder, {.step = ~uint64_t{0}, .byteOnly = true});

    SWC_RESULT(runInstCombinePass(builder));

    MicroOpBits subBits = MicroOpBits::Zero;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != 0)
        return Result::Error;
    if (binaryOpOn(builder, MicroReg::virtualIntReg(6), subBits) != MicroOp::Subtract || subBits != MicroOpBits::B64)
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadZeroExtRegReg) != 1)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The select stays when it moves on a zero boolean, steps by more than one,
// leaves its flags to a later reader the addition would overwrite, or tests
// bits above a setcc byte, which the setcc left unknown.
SWC_TEST_BEGIN(InstCombine_SelectedBoolean_KeptWhenNotACount)
{
    const SelectedBooleanCase cases[] = {
        {.selectCond = MicroCond::Equal},
        {.step = 2},
        {.flagsRead = true},
        {.byteOnly = true, .testBits = MicroOpBits::B32},
    };
    for (const SelectedBooleanCase& test : cases)
    {
        MicroBuilder builder(ctx);
        emitSelectedBoolean(builder, test);

        SWC_RESULT(runInstCombinePass(builder));

        MicroOpBits bits = MicroOpBits::Zero;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadAddrRegMem) != 1 ||
            binaryOpOn(builder, MicroReg::virtualIntReg(6), bits) != MicroOp::Compare)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // `count += (a cond1 b) merge (a cond2 b)` over one float compare.
    struct FloatCountCase
    {
        MicroCond   firstCond  = MicroCond::NotEqual;
        MicroCond   secondCond = MicroCond::Parity;
        MicroOp     merge      = MicroOp::Or;
        MicroOpBits laneBits   = MicroOpBits::B32;
        MicroOpBits countBits  = MicroOpBits::B64;
        MicroOp     accumulate = MicroOp::Add;
        bool        storeFlag  = false;
    };

    void emitFloatCount(MicroBuilder& builder, const FloatCountCase& test)
    {
        constexpr MicroReg base   = MicroReg::virtualIntReg(1);
        constexpr MicroReg first  = MicroReg::virtualIntReg(2);
        constexpr MicroReg second = MicroReg::virtualIntReg(3);
        constexpr MicroReg count  = MicroReg::virtualIntReg(4);
        constexpr MicroReg left   = MicroReg::virtualFloatReg(1);
        constexpr MicroReg right  = MicroReg::virtualFloatReg(2);

        builder.emitLoadRegMem(left, base, 0, test.laneBits);
        builder.emitLoadRegMem(right, base, 8, test.laneBits);
        builder.emitLoadRegMem(count, base, 16, test.countBits);
        builder.emitCmpRegReg(left, right, test.laneBits);
        builder.emitSetCondReg(first, test.firstCond);
        builder.emitLoadZeroExtendRegReg(first, first, MicroOpBits::B32, MicroOpBits::B8);
        builder.emitSetCondReg(second, test.secondCond);
        builder.emitLoadZeroExtendRegReg(second, second, MicroOpBits::B32, MicroOpBits::B8);
        builder.emitOpBinaryRegReg(first, second, test.merge, MicroOpBits::B32);
        if (test.storeFlag)
            builder.emitLoadMemReg(base, 24, first, MicroOpBits::B8);
        builder.emitOpBinaryRegReg(count, first, test.accumulate, test.countBits);
        builder.emitLoadMemReg(base, 32, count, test.countBits);
        builder.emitRet();
    }

    // The predicate of the only packed float compare, or 0xFF when there is not exactly one.
    uint64_t floatComparePredicate(const MicroBuilder& builder)
    {
        uint64_t predicate = 0xFF;
        uint32_t found     = 0;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op == MicroInstrOpcode::OpTernaryRegRegRegImm && ops && (ops[4].microOp == MicroOp::VecCmpF32 || ops[4].microOp == MicroOp::VecCmpF64))
            {
                predicate = ops[5].valueU64;
                ++found;
            }
        }
        return found == 1 ? predicate : 0xFF;
    }
}

// A float compare's boolean added to a count is its mask subtracted: the
// predicate keeps what the flags answered for each outcome, NaN included.
SWC_TEST_BEGIN(InstCombine_FloatCompareBooleanCount_SubtractsMask)
{
    struct Expected
    {
        FloatCountCase test;
        uint64_t       predicate   = 0;
        MicroOp        accumulate  = MicroOp::Subtract;
        uint32_t       signExtends = 0;
    };
    const Expected cases[] = {
        {.test = {}, .predicate = 0x04, .signExtends = 1},
        {.test = {.firstCond = MicroCond::Equal, .secondCond = MicroCond::NotParity, .merge = MicroOp::And, .laneBits = MicroOpBits::B64, .countBits = MicroOpBits::B32}, .predicate = 0x00},
        {.test = {.laneBits = MicroOpBits::B64, .accumulate = MicroOp::Subtract}, .predicate = 0x04, .accumulate = MicroOp::Add},
        {.test = {.firstCond = MicroCond::Equal, .countBits = MicroOpBits::B32}, .predicate = 0x08},
        {.test = {.firstCond = MicroCond::Above, .secondCond = MicroCond::Parity}, .predicate = 0x16, .signExtends = 1},
    };
    for (const Expected& expected : cases)
    {
        MicroBuilder builder(ctx);
        emitFloatCount(builder, expected.test);

        SWC_RESULT(runInstCombinePass(builder));

        MicroOpBits bits = MicroOpBits::Zero;
        if (floatComparePredicate(builder) != expected.predicate)
            return Result::Error;
        if (binaryOpOn(builder, MicroReg::virtualIntReg(4), bits) != expected.accumulate || bits != expected.test.countBits)
            return Result::Error;
        if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadSignedExtRegReg) != expected.signExtends)
            return Result::Error;
    }
    return Result::Continue;
}
SWC_TEST_END()

// A boolean read elsewhere too keeps its setcc chain, and the count keeps it.
SWC_TEST_BEGIN(InstCombine_FloatCompareBooleanReadTwice_Kept)
{
    MicroBuilder builder(ctx);
    emitFloatCount(builder, {.storeFlag = true});

    SWC_RESULT(runInstCombinePass(builder));

    MicroOpBits bits = MicroOpBits::Zero;
    if (floatComparePredicate(builder) != 0xFF || binaryOpOn(builder, MicroReg::virtualIntReg(4), bits) != MicroOp::Add)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

namespace
{
    // `x = (a != b) ? y : x` with the inequality materialized, selected on
    // `cmp B, 0` with `selectCond`.
    void emitFloatInequalitySelect(MicroBuilder& builder, MicroCond selectCond)
    {
        constexpr MicroReg base   = MicroReg::virtualIntReg(1);
        constexpr MicroReg first  = MicroReg::virtualIntReg(2);
        constexpr MicroReg second = MicroReg::virtualIntReg(3);
        constexpr MicroReg kept   = MicroReg::virtualIntReg(4);
        constexpr MicroReg chosen = MicroReg::virtualIntReg(5);
        constexpr MicroReg left   = MicroReg::virtualFloatReg(1);
        constexpr MicroReg right  = MicroReg::virtualFloatReg(2);

        builder.emitLoadRegMem(left, base, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(right, base, 8, MicroOpBits::B64);
        builder.emitLoadRegMem(kept, base, 16, MicroOpBits::B64);
        builder.emitLoadRegMem(chosen, base, 24, MicroOpBits::B64);
        builder.emitCmpRegReg(left, right, MicroOpBits::B64);
        builder.emitSetCondReg(first, MicroCond::NotEqual);
        builder.emitLoadZeroExtendRegReg(first, first, MicroOpBits::B32, MicroOpBits::B8);
        builder.emitSetCondReg(second, MicroCond::Parity);
        builder.emitLoadZeroExtendRegReg(second, second, MicroOpBits::B32, MicroOpBits::B8);
        builder.emitOpBinaryRegReg(first, second, MicroOp::Or, MicroOpBits::B32);
        builder.emitCmpRegImm(first, ApInt(0, 64), MicroOpBits::B8);
        builder.emitLoadCondRegReg(kept, chosen, selectCond, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 16, kept, MicroOpBits::B64);
        builder.emitRet();
    }

    // The conditions of the selects, in order, and whether they write `dst`.
    SmallVector<MicroCond> selectConditions(const MicroBuilder& builder, MicroReg dst, bool& outAllOnDst)
    {
        SmallVector<MicroCond> conds;
        outAllOnDst = true;
        for (const MicroInstr& inst : builder.instructions().view())
        {
            const MicroInstrOperand* ops = inst.ops(builder.operands());
            if (inst.op != MicroInstrOpcode::LoadCondRegReg || !ops)
                continue;
            conds.push_back(ops[2].cpuCond);
            outAllOnDst &= ops[0].reg == dst;
        }
        return conds;
    }
}

// A select on `a != b` moves on each condition the inequality joined, read
// from the float compare itself.
SWC_TEST_BEGIN(InstCombine_SelectOnFloatInequality_ReadsCompareFlags)
{
    MicroBuilder builder(ctx);
    emitFloatInequalitySelect(builder, MicroCond::NotEqual);

    SWC_RESULT(runInstCombinePass(builder));

    bool       onDst = false;
    const auto conds = selectConditions(builder, MicroReg::virtualIntReg(4), onDst);
    if (conds.size() != 2 || !onDst || conds[0] != MicroCond::NotEqual || (conds[1] != MicroCond::Parity && conds[1] != MicroCond::Below))
        return Result::Error;
    if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::CmpRegImm) != 0)
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// Selecting on `a == b` keeps the old value on the two conditions of the
// inequality: the result starts from the chosen value and takes the old one
// back on them.
SWC_TEST_BEGIN(InstCombine_SelectOnFloatEquality_StartsFromChosenValue)
{
    MicroBuilder builder(ctx);
    emitFloatInequalitySelect(builder, MicroCond::Equal);

    SWC_RESULT(runInstCombinePass(builder));

    bool       onDst = true;
    const auto conds = selectConditions(builder, MicroReg::virtualIntReg(4), onDst);
    if (conds.size() != 2 || onDst || conds[0] != MicroCond::NotEqual || (conds[1] != MicroCond::Parity && conds[1] != MicroCond::Below))
        return Result::Error;
    if (!hasLoadRegRegBits(builder, MicroReg::virtualIntReg(4), MicroOpBits::B64))
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

// The absolute value can replace the mask arithmetic only when both of the
// mask's readers belong to the sequence.
SWC_TEST_BEGIN(InstCombine_AbsoluteValueSignMask_KeepsOtherReaders)
{
    constexpr MicroReg base   = MicroReg::intReg(8);
    constexpr MicroReg source = MicroReg::virtualIntReg(1);
    constexpr MicroReg result = MicroReg::virtualIntReg(2);
    constexpr MicroReg mask   = MicroReg::virtualIntReg(3);

    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (const bool keepMask : {false, true})
        {
            MicroBuilder builder(ctx);
            builder.emitLoadRegMem(source, base, 0, bits);
            builder.emitLoadRegReg(result, source, bits);
            builder.emitLoadRegReg(mask, source, bits);
            builder.emitOpBinaryRegImm(mask, ApInt(getNumBits(bits) - 1, 64), MicroOp::ShiftArithmeticRight, bits);
            builder.emitOpBinaryRegReg(result, mask, MicroOp::Xor, bits);
            builder.emitOpBinaryRegReg(result, mask, MicroOp::Subtract, bits);
            builder.emitLoadMemReg(base, 8, result, bits);
            if (keepMask)
                builder.emitLoadMemReg(base, 16, mask, bits);
            builder.emitRet();

            SWC_RESULT(runInstCombinePass(builder));
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::LoadCondRegReg) != (keepMask ? 0u : 1u))
                return Result::Error;
            if (Backend::Unittest::countOpcode(builder, MicroInstrOpcode::OpBinaryRegImm) != (keepMask ? 1u : 0u))
                return Result::Error;
        }
    }

    return Result::Continue;
}
SWC_TEST_END()

// An integer load whose readers all move it into vector registers loads there itself. A reader
// that needs the integer, a move of another width, or a call in between keeps the load.
SWC_TEST_BEGIN(InstCombine_LoadReadOnlyByFloatMovesSkipsGeneralRegister)
{
    constexpr MicroReg base  = MicroReg::intReg(8);
    constexpr MicroReg value = MicroReg::virtualIntReg(1);
    constexpr MicroReg index = MicroReg::virtualIntReg(2);

    for (const MicroOpBits bits : {MicroOpBits::B32, MicroOpBits::B64})
    {
        for (uint32_t variant = 0; variant < 5; ++variant)
        {
            const MicroReg left  = MicroReg::virtualFloatReg(1);
            const MicroReg right = MicroReg::virtualFloatReg(2);
            MicroBuilder   builder(ctx);
            builder.emitLoadRegReg(index, MicroReg::intReg(9), MicroOpBits::B64);
            if (variant == 1)
                builder.emitLoadAmcRegMem(value, bits, base, index, 8, 16, MicroOpBits::B64);
            else
                builder.emitLoadRegMem(value, base, 16, bits);
            const MicroInstrRef loadRef = builder.instructions().lastInstructionRef();
            builder.emitLoadRegMem(left, base, 24, bits);
            if (variant == 4)
                builder.placeLabel(builder.createLabel());
            builder.emitLoadRegReg(right, value, variant == 3 ? MicroOpBits::B128 : bits);
            builder.emitOpBinaryRegReg(right, left, MicroOp::FloatAdd, bits);
            builder.emitLoadRegReg(left, value, bits);
            builder.emitOpBinaryRegReg(left, right, MicroOp::FloatMultiply, bits);
            builder.emitLoadMemReg(base, 32, left, bits);
            if (variant == 2)
                builder.emitLoadMemReg(base, 40, value, bits);
            builder.emitRet();

            SWC_RESULT(runInstCombinePass(builder));
            const MicroInstr* load = builder.instructions().ptr(loadRef);
            if (!load || load->ops(builder.operands())[0].reg.isVirtualFloat() != (variant < 2))
                return Result::Error;
        }
    }

    return Result::Continue;
}
SWC_TEST_END()

// A mask of at most eight bits reads the low byte of its operand alone, so the byte copy in
// front of it moves the whole register. A wider mask, or a byte mask that carries the rest of
// the register to a wide reader, keeps the partial write.
SWC_TEST_BEGIN(InstCombine_MaskBoundsTheBitsItsOperandNeeds)
{
    constexpr MicroReg base   = MicroReg::intReg(8);
    constexpr MicroReg source = MicroReg::virtualIntReg(1);
    constexpr MicroReg value  = MicroReg::virtualIntReg(2);

    struct Case
    {
        MicroOpBits bits;
        uint64_t    mask;
        bool        widens;
    };
    for (const Case& test : {Case{MicroOpBits::B32, 0x7F, true}, Case{MicroOpBits::B32, 0x3F, true}, Case{MicroOpBits::B32, 0x1FF, false}, Case{MicroOpBits::B8, 0x7F, false}})
    {
        MicroBuilder builder(ctx);
        builder.emitLoadRegMem(source, base, 0, MicroOpBits::B64);
        builder.emitLoadRegMem(value, base, 8, MicroOpBits::B64);
        builder.emitLoadRegReg(value, source, MicroOpBits::B8);
        const MicroInstrRef copyRef = builder.instructions().lastInstructionRef();
        builder.emitOpBinaryRegImm(value, ApInt(test.mask, 64), MicroOp::And, test.bits);
        builder.emitLoadMemReg(base, 16, value, MicroOpBits::B64);
        builder.emitLoadMemReg(base, 24, source, MicroOpBits::B64);
        builder.emitRet();

        SWC_RESULT(runInstCombinePass(builder));
        const MicroInstr* copy = builder.instructions().ptr(copyRef);
        if (!copy || (copy->ops(builder.operands())[2].opBits == MicroOpBits::B64) != test.widens)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

// The byte shift of a register that a zero extension cleared runs at 32 bits, and relies on
// that extension: the same sweep does not narrow it to a byte copy, whose upper bits are
// whatever the register held.
SWC_TEST_BEGIN(InstCombine_WidenedByteShiftKeepsTheExtensionItReads)
{
    constexpr MicroReg base     = MicroReg::intReg(8);
    constexpr MicroReg loaded   = MicroReg::virtualIntReg(1);
    constexpr MicroReg byte     = MicroReg::virtualIntReg(2);
    constexpr MicroReg extended = MicroReg::virtualIntReg(3);

    MicroBuilder builder(ctx);
    builder.emitLoadRegMem(loaded, base, 0, MicroOpBits::B64);
    builder.emitLoadZeroExtendRegReg(byte, loaded, MicroOpBits::B32, MicroOpBits::B8);
    const MicroInstrRef zextRef = builder.instructions().lastInstructionRef();
    builder.emitOpBinaryRegImm(byte, ApInt(3, 8), MicroOp::ShiftRight, MicroOpBits::B8);
    const MicroInstrRef shiftRef = builder.instructions().lastInstructionRef();
    builder.emitLoadZeroExtendRegReg(extended, byte, MicroOpBits::B64, MicroOpBits::B8);
    builder.emitLoadMemReg(base, 16, extended, MicroOpBits::B64);
    builder.emitLoadMemReg(base, 24, loaded, MicroOpBits::B64);
    builder.emitRet();

    for (uint32_t sweep = 0; sweep < 3; ++sweep)
    {
        SWC_RESULT(runInstCombinePass(builder));
        const MicroInstr* zext  = builder.instructions().ptr(zextRef);
        const MicroInstr* shift = builder.instructions().ptr(shiftRef);
        if (!zext || !shift)
            return Result::Error;
        const bool wideShift = shift->ops(builder.operands())[1].opBits == MicroOpBits::B32;
        if (wideShift && zext->op != MicroInstrOpcode::LoadZeroExtRegReg)
            return Result::Error;
    }

    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
