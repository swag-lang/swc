#include "pch.h"
#include "Support/Report/Assert.h"

#if SWC_HAS_UNITTEST

#include "Backend/Encoder/Encoder.X64.h"
#include "Backend/Encoder/Unwind.X64.Windows.h"
#include "Backend/JIT/JITMemoryManager.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassManager.h"
#include "Backend/Micro/Passes/Pass.Emit.h"
#include "Backend/Micro/Passes/Pass.Legalize.h"
#include "Backend/Micro/Passes/Pass.PrologEpilogSanitize.h"
#include "Backend/Micro/Passes/Pass.RegisterAllocation.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Main/TaskContext.h"
#include "Support/Core/ByteArray.h"
#include "Support/Report/Logger.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestHelpers.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    using BuilderCaseFn = std::function<void(MicroBuilder&)>;
    using RunCaseFn     = std::function<Result(const char*, const char*, const BuilderCaseFn&)>;

    struct EncoderRunCase
    {
        TaskContext* ctx = nullptr;

        Result operator()(const char* name, const char* expectedHex, const BuilderCaseFn& fn) const
        {
            SWC_ASSERT(ctx != nullptr);
            X64Encoder encoder(*ctx);
            return Backend::Unittest::runEncodeCase(*ctx, encoder, name, expectedHex, fn);
        }
    };

    constexpr MicroReg RAX   = MicroReg::intReg(0);
    constexpr MicroReg RBX   = MicroReg::intReg(1);
    constexpr MicroReg RCX   = MicroReg::intReg(2);
    constexpr MicroReg RDX   = MicroReg::intReg(3);
    constexpr MicroReg RSP   = MicroReg::intReg(4);
    constexpr MicroReg RBP   = MicroReg::intReg(5);
    constexpr MicroReg RSI   = MicroReg::intReg(6);
    constexpr MicroReg RDI   = MicroReg::intReg(7);
    constexpr MicroReg R8    = MicroReg::intReg(8);
    constexpr MicroReg R9    = MicroReg::intReg(9);
    constexpr MicroReg R10   = MicroReg::intReg(10);
    constexpr MicroReg R11   = MicroReg::intReg(11);
    constexpr MicroReg R12   = MicroReg::intReg(12);
    constexpr MicroReg R13   = MicroReg::intReg(13);
    constexpr MicroReg R14   = MicroReg::intReg(14);
    constexpr MicroReg R15   = MicroReg::intReg(15);
    constexpr MicroReg XMM0  = MicroReg::floatReg(0);
    constexpr MicroReg XMM1  = MicroReg::floatReg(1);
    constexpr MicroReg XMM2  = MicroReg::floatReg(2);
    constexpr MicroReg XMM3  = MicroReg::floatReg(3);
    constexpr MicroReg XMM9  = MicroReg::floatReg(9);
    constexpr MicroReg XMM10 = MicroReg::floatReg(10);
    constexpr MicroReg XMM11 = MicroReg::floatReg(11);

    // An instruction-pointer-relative access carries the relocation whose
    // displacement the emitter binds; a case building one by hand registers it
    // the way the address fold does.
    void emitRipConstantRelocation(MicroBuilder& builder)
    {
        MicroRelocation relocation;
        relocation.kind           = MicroRelocation::Kind::ConstantAddress;
        relocation.form           = MicroRelocation::Form::Relative32;
        relocation.constantShard  = 0;
        relocation.constantOffset = 0;
        relocation.instructionRef = builder.instructions().lastInstructionRef();
        builder.addRelocation(relocation);
    }

#define ENCODE_CASE(__name, __hex, ...)                                     \
    do                                                                      \
    {                                                                       \
        SWC_RESULT(runCase(__name, __hex, [&](MicroBuilder& builder) { auto& b = builder; __VA_ARGS__; })); \
    } while (false)

    Result buildFlow(const RunCaseFn& runCase)
    {
        ENCODE_CASE("nop", "90", b.emitNop(););
        ENCODE_CASE("push_rsp", "54", b.emitPush(RSP););
        ENCODE_CASE("push_rbp", "55", b.emitPush(RBP););
        ENCODE_CASE("push_rsi", "56", b.emitPush(RSI););
        ENCODE_CASE("push_rdi", "57", b.emitPush(RDI););
        ENCODE_CASE("push_r8", "41 50", b.emitPush(R8););
        ENCODE_CASE("push_r12", "41 54", b.emitPush(R12););
        ENCODE_CASE("pop_rsp", "5C", b.emitPop(RSP););
        ENCODE_CASE("pop_rbp", "5D", b.emitPop(RBP););
        ENCODE_CASE("pop_rsi", "5E", b.emitPop(RSI););
        ENCODE_CASE("pop_rdi", "5F", b.emitPop(RDI););
        ENCODE_CASE("pop_r15", "41 5F", b.emitPop(R15););
        ENCODE_CASE("pop_r12", "41 5C", b.emitPop(R12););
        ENCODE_CASE("call_local", "B8 00 00 00 00 FF D0",
                    b.emitLoadRegImm(RAX, ApInt(0, 64), MicroOpBits::B64);
                    b.emitCallReg(RAX, CallConvKind::C););
        ENCODE_CASE("call_extern", "B8 00 00 00 00 FF D0",
                    b.emitLoadRegImm(RAX, ApInt(0, 64), MicroOpBits::B64);
                    b.emitCallReg(RAX, CallConvKind::C););
        ENCODE_CASE("call_local_repeat", "B8 00 00 00 00 FF D0",
                    b.emitLoadRegImm(RAX, ApInt(0, 64), MicroOpBits::B64);
                    b.emitCallReg(RAX, CallConvKind::C););
        ENCODE_CASE("call_reg_rax", "FF D0", b.emitCallReg(RAX, CallConvKind::C););
        ENCODE_CASE("call_reg_r9", "41 FF D1", b.emitCallReg(R9, CallConvKind::C););
        ENCODE_CASE("jump_reg_r8", "41 FF E0", b.emitJumpReg(R8););
        ENCODE_CASE("jump_reg_r13", "41 FF E5", b.emitJumpReg(R13););
        ENCODE_CASE("ret", "C3", b.emitRet(););
        ENCODE_CASE("trap", "0F 0B", b.emitTrap(););
        ENCODE_CASE("packed_multiply_add52_low", "62 F2 ED 08 B4 CB", b.emitOpTernaryRegRegReg(MicroReg::floatReg(1), MicroReg::floatReg(2), MicroReg::floatReg(3), MicroOp::VecMultiplyAdd52Low, MicroOpBits::B128););
        ENCODE_CASE("packed_multiply_add52_high_extended", "62 52 AD 08 B5 CB", b.emitOpTernaryRegRegReg(MicroReg::floatReg(9), MicroReg::floatReg(10), MicroReg::floatReg(11), MicroOp::VecMultiplyAdd52High, MicroOpBits::B128););
        ENCODE_CASE("packed_multiply_add52_low_ymm", "62 F2 ED 28 B4 CB", b.emitOpTernaryRegRegReg(MicroReg::floatReg(1), MicroReg::floatReg(2), MicroReg::floatReg(3), MicroOp::VecMultiplyAdd52Low, MicroOpBits::B256););
        ENCODE_CASE("packed_multiply_add52_high_extended_ymm", "62 52 AD 28 B5 CB", b.emitOpTernaryRegRegReg(MicroReg::floatReg(9), MicroReg::floatReg(10), MicroReg::floatReg(11), MicroOp::VecMultiplyAdd52High, MicroOpBits::B256););
        ENCODE_CASE("packed_word_dot_add", "62 F2 6D 08 52 CB", b.emitOpTernaryRegRegReg(MicroReg::floatReg(1), MicroReg::floatReg(2), MicroReg::floatReg(3), MicroOp::VecDotAddPairsS16, MicroOpBits::B128););
        ENCODE_CASE("packed_word_dot_add_extended", "62 52 2D 08 52 CB", b.emitOpTernaryRegRegReg(MicroReg::floatReg(9), MicroReg::floatReg(10), MicroReg::floatReg(11), MicroOp::VecDotAddPairsS16, MicroOpBits::B128););
        ENCODE_CASE("packed_word_dot_add_ymm", "62 F2 6D 28 52 CB", b.emitOpTernaryRegRegReg(MicroReg::floatReg(1), MicroReg::floatReg(2), MicroReg::floatReg(3), MicroOp::VecDotAddPairsS16, MicroOpBits::B256););
        ENCODE_CASE("packed_word_dot_add_extended_ymm", "62 52 2D 28 52 CB", b.emitOpTernaryRegRegReg(MicroReg::floatReg(9), MicroReg::floatReg(10), MicroReg::floatReg(11), MicroOp::VecDotAddPairsS16, MicroOpBits::B256););
        ENCODE_CASE("wide_unsigned_multiply", "48 F7 E1", b.emitOpBinaryRegReg(RAX, RCX, MicroOp::MultiplyWideUnsigned, MicroOpBits::B64););
        ENCODE_CASE("wide_unsigned_multiply_extended", "49 F7 E1", b.emitOpBinaryRegReg(RAX, R9, MicroOp::MultiplyWideUnsigned, MicroOpBits::B64););
        ENCODE_CASE("prefetch_rax", "0F 18 08", b.emitPrefetch(RAX););
        ENCODE_CASE("prefetch_rsp", "0F 18 0C 24", b.emitPrefetch(RSP););
        ENCODE_CASE("prefetch_rbp", "0F 18 4D 00", b.emitPrefetch(RBP););
        ENCODE_CASE("prefetch_r12", "41 0F 18 0C 24", b.emitPrefetch(R12););
        ENCODE_CASE("prefetch_r13", "41 0F 18 4D 00", b.emitPrefetch(R13););
        ENCODE_CASE("prefetch_r9", "41 0F 18 09", b.emitPrefetch(R9););

        ENCODE_CASE("jump_not_zero_b8_patch_here", "75 00",
                    const auto l = b.createLabel();
                    b.emitJumpToLabel(MicroCond::NotZero, MicroOpBits::B8, l);
                    b.placeLabel(l););
        ENCODE_CASE("jump_zero_b8_patch_here", "74 00",
                    const auto l = b.createLabel();
                    b.emitJumpToLabel(MicroCond::Zero, MicroOpBits::B8, l);
                    b.placeLabel(l););
        ENCODE_CASE("jump_not_equal_b8_patch_here", "75 00",
                    const auto l = b.createLabel();
                    b.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B8, l);
                    b.placeLabel(l););
        ENCODE_CASE("jump_above_b32_patch_here", "77 00",
                    const auto l = b.createLabel();
                    b.emitJumpToLabel(MicroCond::Above, MicroOpBits::B32, l);
                    b.placeLabel(l););
        ENCODE_CASE("jump_equal_b32_patch_here", "74 00",
                    const auto l = b.createLabel();
                    b.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, l);
                    b.placeLabel(l););
        ENCODE_CASE("jump_less_b32_patch_here", "7C 00",
                    const auto l = b.createLabel();
                    b.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, l);
                    b.placeLabel(l););
        return Result::Continue;
    }

    Result buildLoad(const RunCaseFn& runCase)
    {
        ENCODE_CASE("load_reg_imm_rax_b8", "B0 12", b.emitLoadRegImm(RAX, ApInt(0x12, 64), MicroOpBits::B8););
        ENCODE_CASE("load_reg_imm_r8_b16", "66 41 B8 34 12", b.emitLoadRegImm(R8, ApInt(0x1234, 64), MicroOpBits::B16););
        ENCODE_CASE("load_reg_imm_r9_b32", "41 B9 78 56 34 12", b.emitLoadRegImm(R9, ApInt(0x12345678, 64), MicroOpBits::B32););
        ENCODE_CASE("load_reg_imm_r10_b64", "49 BA F0 DE BC 9A 78 56 34 12", b.emitLoadRegImm(R10, ApInt(0x123456789ABCDEF0, 64), MicroOpBits::B64););
        ENCODE_CASE("load_reg_imm_compact_rax_b64", "B8 78 56 34 12", b.emitLoadRegImm(RAX, ApInt(0x12345678, 64), MicroOpBits::B64););
        ENCODE_CASE("load_reg_imm_compact_r10_b64", "41 BA 78 56 34 12", b.emitLoadRegImm(R10, ApInt(0x12345678, 64), MicroOpBits::B64););
        ENCODE_CASE("load_reg_imm_compact_r10_negative_b64", "49 C7 C2 80 FF FF FF", b.emitLoadRegImm(R10, ApInt(0xFFFFFFFFFFFFFF80, 64), MicroOpBits::B64););
        ENCODE_CASE("load_reg_imm_compact_r10_wide_b64", "49 BA F0 DE BC 9A 78 56 34 12", b.emitLoadRegImm(R10, ApInt(0x123456789ABCDEF0, 64), MicroOpBits::B64););

        ENCODE_CASE("load_reg_reg_r11_r8_b64", "4D 89 C3", b.emitLoadRegReg(R11, R8, MicroOpBits::B64););
        ENCODE_CASE("load_reg_reg_r9_r10_b8", "45 88 D1", b.emitLoadRegReg(R9, R10, MicroOpBits::B8););
        ENCODE_CASE("load_reg_reg_rdx_rcx_b8", "88 CA", b.emitLoadRegReg(RDX, RCX, MicroOpBits::B8););
        ENCODE_CASE("load_reg_reg_rsp_rbp_b32", "89 EC", b.emitLoadRegReg(RSP, RBP, MicroOpBits::B32););
        ENCODE_CASE("load_reg_reg_rsi_rdi_b16", "66 89 FE", b.emitLoadRegReg(RSI, RDI, MicroOpBits::B16););
        ENCODE_CASE("load_reg_reg_xmm0_xmm1_b32", "C5 FA 10 C1", b.emitLoadRegReg(XMM0, XMM1, MicroOpBits::B32););
        ENCODE_CASE("load_reg_reg_xmm0_xmm1_b128", "C5 F8 10 C1", b.emitLoadRegReg(XMM0, XMM1, MicroOpBits::B128););
        ENCODE_CASE("load_reg_reg_xmm2_r9_b32", "C4 C1 79 6E D1", b.emitLoadRegReg(XMM2, R9, MicroOpBits::B32););
        ENCODE_CASE("load_reg_reg_r10_xmm3_b32", "C4 C1 79 7E DA", b.emitLoadRegReg(R10, XMM3, MicroOpBits::B32););
        // A float register takes no immediate, so legalize turns the constant
        // into a read from the constant segment: one instruction, and no
        // integer register held while it happens. The displacement is left at
        // zero here - a relocation fills it in once the segment has an address.
        ENCODE_CASE("load_reg_imm_xmm0_b32_rip_constant", "C5 FA 10 05 00 00 00 00", b.emitLoadRegImm(XMM0, ApInt(1, 64), MicroOpBits::B32););

        ENCODE_CASE("load_reg_mem_r8_rbp_0_b64", "4C 8B 45 00", b.emitLoadRegMem(R8, RBP, 0, MicroOpBits::B64););
        ENCODE_CASE("load_reg_mem_r8_r13_0_b64", "4D 8B 45 00", b.emitLoadRegMem(R8, R13, 0, MicroOpBits::B64););
        ENCODE_CASE("load_reg_mem_r9_r12_80_b64", "4D 8B 8C 24 80 00 00 00", b.emitLoadRegMem(R9, R12, 0x80, MicroOpBits::B64););
        ENCODE_CASE("load_reg_mem_r8_r12_0_b64", "4D 8B 04 24", b.emitLoadRegMem(R8, R12, 0, MicroOpBits::B64););
        ENCODE_CASE("load_reg_mem_r9_rbp_7f_b32", "44 8B 4D 7F", b.emitLoadRegMem(R9, RBP, 0x7F, MicroOpBits::B32););
        ENCODE_CASE("load_reg_mem_r8_rbp_neg80_b64", "4C 8B 45 80", b.emitLoadRegMem(R8, RBP, 0xFFFFFFFFFFFFFF80, MicroOpBits::B64););
        ENCODE_CASE("load_reg_mem_xmm0_rsp_1234_b64", "C5 FB 10 84 24 34 12 00 00", b.emitLoadRegMem(XMM0, RSP, 0x1234, MicroOpBits::B64););
        ENCODE_CASE("load_reg_mem_xmm3_r8_b128", "C4 C1 78 10 18", b.emitLoadRegMem(XMM3, R8, 0, MicroOpBits::B128););
        // A vector constant read straight from the pool: VMOVUPS with the
        // instruction pointer as the base, whose four displacement bytes the
        // relocation the access carries fills in once the segment has an
        // address.
        ENCODE_CASE("load_reg_mem_xmm1_rip_b128", "C5 F8 10 0D 00 00 00 00",
                    b.emitLoadRegMem(XMM1, MicroReg::instructionPointer(), 0, MicroOpBits::B128);
                    emitRipConstantRelocation(b););
        ENCODE_CASE("load_reg_mem_xmm9_rip_b128", "C5 78 10 0D 00 00 00 00",
                    b.emitLoadRegMem(XMM9, MicroReg::instructionPointer(), 0, MicroOpBits::B128);
                    emitRipConstantRelocation(b););
        ENCODE_CASE("load_reg_mem_r10_r13_40_b16", "66 45 8B 55 40", b.emitLoadRegMem(R10, R13, 0x40, MicroOpBits::B16););

        ENCODE_CASE("load_sext_reg_mem_b8", "4D 0F BE 5C 24 10", b.emitLoadSignedExtendRegMem(R11, R12, 0x10, MicroOpBits::B64, MicroOpBits::B8););
        ENCODE_CASE("load_sext_reg_mem_b16", "4D 0F BF 55 20", b.emitLoadSignedExtendRegMem(R10, R13, 0x20, MicroOpBits::B64, MicroOpBits::B16););
        ENCODE_CASE("load_sext_reg_mem_b32", "4C 63 4C 24 30", b.emitLoadSignedExtendRegMem(R9, RSP, 0x30, MicroOpBits::B64, MicroOpBits::B32););
        ENCODE_CASE("load_sext_reg_reg_b8", "4D 0F BE C3", b.emitLoadSignedExtendRegReg(R8, R11, MicroOpBits::B64, MicroOpBits::B8););
        ENCODE_CASE("load_sext_reg_reg_sil_b8_b32", "40 0F BE C6", b.emitLoadSignedExtendRegReg(RAX, RSI, MicroOpBits::B32, MicroOpBits::B8););
        ENCODE_CASE("load_sext_reg_reg_b16", "4D 0F BF CA", b.emitLoadSignedExtendRegReg(R9, R10, MicroOpBits::B64, MicroOpBits::B16););
        ENCODE_CASE("load_sext_reg_reg_b32", "4D 63 D1", b.emitLoadSignedExtendRegReg(R10, R9, MicroOpBits::B64, MicroOpBits::B32););

        ENCODE_CASE("load_zext_reg_mem_b8", "45 0F B6 5C 24 44", b.emitLoadZeroExtendRegMem(R11, R12, 0x44, MicroOpBits::B64, MicroOpBits::B8););
        ENCODE_CASE("load_zext_reg_mem_b16", "45 0F B7 95 88 00 00 00", b.emitLoadZeroExtendRegMem(R10, R13, 0x88, MicroOpBits::B64, MicroOpBits::B16););
        ENCODE_CASE("load_zext_reg_mem_b32", "44 8B 4C 24 24", b.emitLoadZeroExtendRegMem(R9, RSP, 0x24, MicroOpBits::B64, MicroOpBits::B32););
        ENCODE_CASE("load_zext_reg_reg_b8", "45 0F B6 C3", b.emitLoadZeroExtendRegReg(R8, R11, MicroOpBits::B64, MicroOpBits::B8););
        ENCODE_CASE("load_zext_reg_reg_b8_no_rex_w", "0F B6 C1", b.emitLoadZeroExtendRegReg(RAX, RCX, MicroOpBits::B64, MicroOpBits::B8););
        ENCODE_CASE("load_zext_reg_reg_b16_no_rex_w", "0F B7 C1", b.emitLoadZeroExtendRegReg(RAX, RCX, MicroOpBits::B64, MicroOpBits::B16););
        ENCODE_CASE("load_zext_reg_reg_sil_b8_b32", "40 0F B6 C6", b.emitLoadZeroExtendRegReg(RAX, RSI, MicroOpBits::B32, MicroOpBits::B8););
        ENCODE_CASE("load_zext_reg_reg_b16", "45 0F B7 CA", b.emitLoadZeroExtendRegReg(R9, R10, MicroOpBits::B64, MicroOpBits::B16););
        ENCODE_CASE("load_zext_reg_reg_b32", "45 89 CA", b.emitLoadZeroExtendRegReg(R10, R9, MicroOpBits::B64, MicroOpBits::B32););

        // The thread's own block holds its first thread-local slots at a fixed
        // place, and the index operand carries the slot number plus one, so the
        // displacement is one slot short of the array.
        ENCODE_CASE("load_reg_tls_slot_rax_rcx", "65 48 8B 04 CD 78 14 00 00", b.emitLoadRegTlsSlot(RAX, RCX););
        ENCODE_CASE("load_reg_tls_slot_r8_r9", "65 4E 8B 04 CD 78 14 00 00", b.emitLoadRegTlsSlot(R8, R9););
        ENCODE_CASE("load_reg_thread_mem_rax_rcx", "64 48 8B 04 0D 00 00 00 00", b.emitLoadRegThreadMem(RAX, RCX););
        ENCODE_CASE("load_reg_thread_mem_r8_r13", "64 4E 8B 04 2D 00 00 00 00", b.emitLoadRegThreadMem(R8, R13););

        ENCODE_CASE("lea_reg_mem_rip", "4C 8D 15 00 00 00 00", b.emitLoadAddressRegMem(R10, MicroReg::instructionPointer(), 0, MicroOpBits::B64););
        ENCODE_CASE("lea_reg_mem_r11_r12_0", "4D 89 E3", b.emitLoadAddressRegMem(R11, R12, 0, MicroOpBits::B64););
        ENCODE_CASE("lea_reg_mem_r10_rsp_0_b64", "49 89 E2", b.emitLoadAddressRegMem(R10, RSP, 0, MicroOpBits::B64););
        ENCODE_CASE("lea_reg_mem_rcx_rsp_8_b64", "48 8D 4C 24 08", b.emitLoadAddressRegMem(RCX, RSP, 0x8, MicroOpBits::B64););
        ENCODE_CASE("lea_reg_mem_r8_rbp_0_b64", "49 89 E8", b.emitLoadAddressRegMem(R8, RBP, 0, MicroOpBits::B64););
        ENCODE_CASE("lea_reg_mem_r9_r13_1234", "4D 8D 8D 34 12 00 00", b.emitLoadAddressRegMem(R9, R13, 0x1234, MicroOpBits::B64););

        ENCODE_CASE("load_amc_reg_mem", "4F 8B 54 85 20", b.emitLoadAmcRegMem(R10, MicroOpBits::B64, R13, R8, 4, 0x20, MicroOpBits::B64););
        ENCODE_CASE("load_amc_reg_mem_xmm2", "C4 81 7A 7E 54 4C 7F", b.emitLoadAmcRegMem(XMM2, MicroOpBits::B64, R12, R9, 2, 0x7F, MicroOpBits::B64););
        ENCODE_CASE("vec_widen_mem_xmm2", "C4 C2 79 30 55 7F", b.emitVecUnaryRegMem(XMM2, R13, 0x7F, MicroOp::VecWidenLoU8, MicroOpBits::B128););
        ENCODE_CASE("vec_insert_high64_amc_xmm2", "C4 83 E9 22 54 4C 7F 01", b.emitVecInsertHigh64Amc(XMM2, R12, R9, 2, 0x7F, MicroOpBits::B64););
        ENCODE_CASE("vec_insert_high64_amc_xmm9", "C4 43 B1 22 4C 85 00 01", b.emitVecInsertHigh64Amc(XMM9, R13, RAX, 4, 0, MicroOpBits::B64););
        ENCODE_CASE("vec_widen_amc_xmm2", "C4 82 79 30 54 4C 7F", b.emitVecUnaryAmcRegMem(XMM2, R12, R9, 2, 0x7F, MicroOpBits::B64, MicroOp::VecWidenLoU8, MicroOpBits::B128););
        ENCODE_CASE("vec_widenlou8to32_amc_256", "C4 82 7D 31 54 4C 7F", b.emitVecUnaryAmcRegMem(XMM2, R12, R9, 2, 0x7F, MicroOpBits::B64, MicroOp::VecWidenLoU8To32, MicroOpBits::B256););
        ENCODE_CASE("vec_widenlos8to32_mem_256", "C4 C2 7D 21 55 7F", b.emitVecUnaryRegMem(XMM2, R13, 0x7F, MicroOp::VecWidenLoS8To32, MicroOpBits::B256););
        ENCODE_CASE("vec_widenlou8_mem_256", "C4 C2 7D 30 55 7F", b.emitVecUnaryRegMem(XMM2, R13, 0x7F, MicroOp::VecWidenLoU8, MicroOpBits::B256););
        ENCODE_CASE("vec_widenlos16_amc_256", "C4 82 7D 23 54 4C 7F", b.emitVecUnaryAmcRegMem(XMM2, R12, R9, 2, 0x7F, MicroOpBits::B64, MicroOp::VecWidenLoS16, MicroOpBits::B256););
        ENCODE_CASE("vec_sqrt_mem_xmm2", "C4 C1 78 51 55 7F", b.emitVecUnaryRegMem(XMM2, R13, 0x7F, MicroOp::VecSqrtF32, MicroOpBits::B128););
        ENCODE_CASE("vec_trunc_mem_xmm2", "C4 C1 7A 5B 55 7F", b.emitVecUnaryRegMem(XMM2, R13, 0x7F, MicroOp::VecTruncF32ToS32, MicroOpBits::B128););
        ENCODE_CASE("vec_sqrt_amc_xmm2", "C4 81 78 51 54 4C 7F", b.emitVecUnaryAmcRegMem(XMM2, R12, R9, 2, 0x7F, MicroOpBits::B64, MicroOp::VecSqrtF32, MicroOpBits::B128););
        ENCODE_CASE("vec_trunc_amc_xmm2", "C4 81 7A 5B 54 4C 7F", b.emitVecUnaryAmcRegMem(XMM2, R12, R9, 2, 0x7F, MicroOpBits::B64, MicroOp::VecTruncF32ToS32, MicroOpBits::B128););
        ENCODE_CASE("vec_abss8_mem_xmm2", "C4 C2 79 1C 55 7F", b.emitVecUnaryRegMem(XMM2, R13, 0x7F, MicroOp::VecAbsS8, MicroOpBits::B128););
        ENCODE_CASE("vec_abss16_mem_xmm2", "C4 C2 79 1D 55 7F", b.emitVecUnaryRegMem(XMM2, R13, 0x7F, MicroOp::VecAbsS16, MicroOpBits::B128););
        ENCODE_CASE("vec_abss32_mem_xmm2", "C4 C2 79 1E 55 7F", b.emitVecUnaryRegMem(XMM2, R13, 0x7F, MicroOp::VecAbsS32, MicroOpBits::B128););
        ENCODE_CASE("vec_sqrtf64_mem_xmm2", "C4 C1 79 51 55 7F", b.emitVecUnaryRegMem(XMM2, R13, 0x7F, MicroOp::VecSqrtF64, MicroOpBits::B128););
        ENCODE_CASE("vec_abss32_amc_xmm2", "C4 82 79 1E 54 4C 7F", b.emitVecUnaryAmcRegMem(XMM2, R12, R9, 2, 0x7F, MicroOpBits::B64, MicroOp::VecAbsS32, MicroOpBits::B128););
        ENCODE_CASE("add_rip_imm1_b64", "48 83 05 00 00 00 00 01", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64); emitRipConstantRelocation(b););
        ENCODE_CASE("sub_rip_imm1_b32", "83 2D 00 00 00 00 01", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B32); emitRipConstantRelocation(b););
        ENCODE_CASE("add_rip_imm1_b8", "80 05 00 00 00 00 01", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(1, 64), MicroOp::Add, MicroOpBits::B8); emitRipConstantRelocation(b););
        ENCODE_CASE("sub_rip_imm1_b16", "66 83 2D 00 00 00 00 01", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B16); emitRipConstantRelocation(b););
        ENCODE_CASE("add_rip_imm_a5_b8", "80 05 00 00 00 00 A5", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(0xA5, 64), MicroOp::Add, MicroOpBits::B8); emitRipConstantRelocation(b););
        ENCODE_CASE("sub_rip_imm_1234_b16", "66 81 2D 00 00 00 00 34 12", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(0x1234, 64), MicroOp::Subtract, MicroOpBits::B16); emitRipConstantRelocation(b););
        ENCODE_CASE("add_rip_imm_12345678_b32", "81 05 00 00 00 00 78 56 34 12", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(0x12345678, 64), MicroOp::Add, MicroOpBits::B32); emitRipConstantRelocation(b););
        ENCODE_CASE("sub_rip_imm_12345678_b64", "48 81 2D 00 00 00 00 78 56 34 12", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(0x12345678, 64), MicroOp::Subtract, MicroOpBits::B64); emitRipConstantRelocation(b););
        ENCODE_CASE("add_rip_imm_neg128_b64", "48 83 05 00 00 00 00 80", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(0xFFFFFFFFFFFFFF80, 64), MicroOp::Add, MicroOpBits::B64); emitRipConstantRelocation(b););
        ENCODE_CASE("or_rip_imm_a5_b8", "80 0D 00 00 00 00 A5", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(0xA5, 64), MicroOp::Or, MicroOpBits::B8); emitRipConstantRelocation(b););
        ENCODE_CASE("and_rip_imm_1234_b16", "66 81 25 00 00 00 00 34 12", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(0x1234, 64), MicroOp::And, MicroOpBits::B16); emitRipConstantRelocation(b););
        ENCODE_CASE("xor_rip_imm_12345678_b32", "81 35 00 00 00 00 78 56 34 12", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(0x12345678, 64), MicroOp::Xor, MicroOpBits::B32); emitRipConstantRelocation(b););
        ENCODE_CASE("and_rip_imm_neg128_b64", "48 83 25 00 00 00 00 80", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(0xFFFFFFFFFFFFFF80, 64), MicroOp::And, MicroOpBits::B64); emitRipConstantRelocation(b););
        ENCODE_CASE("shl_rip_imm1_b8", "D0 25 00 00 00 00", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(1, 64), MicroOp::ShiftLeft, MicroOpBits::B8); emitRipConstantRelocation(b););
        ENCODE_CASE("shr_rip_imm3_b16", "66 C1 2D 00 00 00 00 03", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(3, 64), MicroOp::ShiftRight, MicroOpBits::B16); emitRipConstantRelocation(b););
        ENCODE_CASE("sar_rip_imm1_b32", "D1 3D 00 00 00 00", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(1, 64), MicroOp::ShiftArithmeticRight, MicroOpBits::B32); emitRipConstantRelocation(b););
        ENCODE_CASE("rol_rip_imm5_b64", "48 C1 05 00 00 00 00 05", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(5, 64), MicroOp::RotateLeft, MicroOpBits::B64); emitRipConstantRelocation(b););
        ENCODE_CASE("ror_rip_imm1_b64", "48 D1 0D 00 00 00 00", b.emitOpBinaryMemImm(MicroReg::instructionPointer(), 0, ApInt(1, 64), MicroOp::RotateRight, MicroOpBits::B64); emitRipConstantRelocation(b););
        ENCODE_CASE("load_amc_mem_reg_esi", "89 34 81", b.emitLoadAmcMemReg(RCX, RAX, 4, 0, MicroOpBits::B64, RSI, MicroOpBits::B32););
        ENCODE_CASE("load_amc_mem_reg_sil", "40 88 34 01", b.emitLoadAmcMemReg(RCX, RAX, 1, 0, MicroOpBits::B64, RSI, MicroOpBits::B8););
        ENCODE_CASE("load_amc_reg_mem_esi", "8B 34 81", b.emitLoadAmcRegMem(RSI, MicroOpBits::B32, RCX, RAX, 4, 0, MicroOpBits::B64););
        ENCODE_CASE("load_amc_reg_mem_sil", "40 8A 34 01", b.emitLoadAmcRegMem(RSI, MicroOpBits::B8, RCX, RAX, 1, 0, MicroOpBits::B64););
        ENCODE_CASE("load_amc_mem_reg", "47 89 94 C5 00 01 00 00", b.emitLoadAmcMemReg(R13, R8, 8, 0x100, MicroOpBits::B64, R10, MicroOpBits::B32););
        ENCODE_CASE("load_amc_mem_reg_xmm3", "C4 81 79 D6 5C 0C 40", b.emitLoadAmcMemReg(R12, R9, 1, 0x40, MicroOpBits::B64, XMM3, MicroOpBits::B64););
        ENCODE_CASE("load_amc_mem_imm", "43 C7 44 85 24 34 12 00 00", b.emitLoadAmcMemImm(R13, R8, 4, 0x24, MicroOpBits::B64, ApInt(0x1234, 64), MicroOpBits::B32););
        ENCODE_CASE("lea_amc_reg_mem", "4F 8D 5C 4D 40", b.emitLoadAddressAmcRegMem(R11, MicroOpBits::B64, R13, R9, 2, 0x40, MicroOpBits::B64););
        // A scale of 40 is 5 times 8: lea rax, [rdx + rdx*4] then lea rax, [rcx + rax*8 + 0x28].
        ENCODE_CASE("lea_amc_composite_scale", "48 8D 04 92 48 8D 44 C1 28", b.emitLoadAddressAmcRegMem(RAX, MicroOpBits::B64, RCX, RDX, 40, 0x28, MicroOpBits::B64););
        ENCODE_CASE("mulsd_amc_xmm1", "C4 81 73 59 4C 4C 7F", b.emitOpBinaryRegAmcMem(XMM1, R12, R9, 2, 0x7F, MicroOp::FloatMultiply, MicroOpBits::B64););
        ENCODE_CASE("addss_amc_xmm9", "C4 21 32 58 0C 81", b.emitOpBinaryRegAmcMem(XMM9, RCX, R8, 4, 0, MicroOp::FloatAdd, MicroOpBits::B32););

        ENCODE_CASE("load_mem_reg_rbp_0_r8_b64", "4C 89 45 00", b.emitLoadMemReg(RBP, 0, R8, MicroOpBits::B64););
        ENCODE_CASE("load_mem_reg_r13_0_r8_b64", "4D 89 45 00", b.emitLoadMemReg(R13, 0, R8, MicroOpBits::B64););
        ENCODE_CASE("load_mem_reg_r12_r8_b64", "4D 89 04 24", b.emitLoadMemReg(R12, 0, R8, MicroOpBits::B64););
        ENCODE_CASE("load_mem_reg_r13_xmm0_b64", "C4 C1 7B 11 45 7F", b.emitLoadMemReg(R13, 0x7F, XMM0, MicroOpBits::B64););
        ENCODE_CASE("load_mem_reg_rbx_10_xmm3_b128", "C5 F8 11 5B 10", b.emitLoadMemReg(RBX, 0x10, XMM3, MicroOpBits::B128););
        ENCODE_CASE("store_zero32_rsp_xmm0", "C5 FC 11 44 24 08 C5 F8 77", b.emitLoadMemReg(RSP, 8, XMM0, MicroOpBits::B128); b.instructions().ptr(b.instructions().lastInstructionRef())->op = MicroInstrOpcode::StoreZero32MemReg;);
        ENCODE_CASE("store_zero32_r12_xmm9", "C4 41 7C 11 4C 24 20 C5 F8 77", b.emitLoadMemReg(R12, 32, XMM9, MicroOpBits::B128); b.instructions().ptr(b.instructions().lastInstructionRef())->op = MicroInstrOpcode::StoreZero32MemReg;);
        ENCODE_CASE("store_zero32_run_one_upper_cleanup", "C5 FC 11 44 24 08 C5 FC 11 44 24 28 C5 F8 77", b.emitLoadMemReg(RSP, 8, XMM0, MicroOpBits::B128); b.instructions().ptr(b.instructions().lastInstructionRef())->op = MicroInstrOpcode::StoreZero32MemReg; b.emitLoadMemReg(RSP, 40, XMM0, MicroOpBits::B128); b.instructions().ptr(b.instructions().lastInstructionRef())->op = MicroInstrOpcode::StoreZero32MemReg;);
        ENCODE_CASE("store_zero32_label_ends_run", "C5 FC 11 44 24 08 C5 F8 77 C5 FC 11 44 24 28 C5 F8 77", b.emitLoadMemReg(RSP, 8, XMM0, MicroOpBits::B128); b.instructions().ptr(b.instructions().lastInstructionRef())->op = MicroInstrOpcode::StoreZero32MemReg; b.placeLabel(b.createLabel()); b.emitLoadMemReg(RSP, 40, XMM0, MicroOpBits::B128); b.instructions().ptr(b.instructions().lastInstructionRef())->op = MicroInstrOpcode::StoreZero32MemReg;);
        ENCODE_CASE("load_mem_reg_r13_neg80_r8_b64", "4D 89 45 80", b.emitLoadMemReg(R13, 0xFFFFFFFFFFFFFF80, R8, MicroOpBits::B64););
        ENCODE_CASE("load_mem_reg_rsp_70_rcx_b64", "48 89 4C 24 70", b.emitLoadMemReg(RSP, 0x70, RCX, MicroOpBits::B64););
        ENCODE_CASE("load_mem_reg_rsp_b32", "44 89 8C 24 20 01 00 00", b.emitLoadMemReg(RSP, 0x120, R9, MicroOpBits::B32););
        ENCODE_CASE("load_mem_imm_r12_b8", "41 C6 04 24 7F", b.emitLoadMemImm(R12, 0, ApInt(0x7F, 64), MicroOpBits::B8););
        ENCODE_CASE("load_mem_imm_r13_80_b8", "41 C6 85 80 00 00 00 5A", b.emitLoadMemImm(R13, 0x80, ApInt(0x5A, 64), MicroOpBits::B8););
        ENCODE_CASE("load_mem_imm_r13_b16", "66 41 C7 45 7F 34 12", b.emitLoadMemImm(R13, 0x7F, ApInt(0x1234, 64), MicroOpBits::B16););
        ENCODE_CASE("load_mem_imm_rsp_b32", "C7 44 24 40 78 56 34 12", b.emitLoadMemImm(RSP, 0x40, ApInt(0x12345678, 64), MicroOpBits::B32););
        ENCODE_CASE("load_mem_imm_rbp_b64", "48 C7 45 20 80 FF FF FF", b.emitLoadMemImm(RBP, 0x20, ApInt(0xFFFFFFFFFFFFFF80, 64), MicroOpBits::B64););
        ENCODE_CASE("load_mem_imm_rip_b8", "C6 05 00 00 00 00 7F", b.emitLoadMemImm(MicroReg::instructionPointer(), 0, ApInt(0x7F, 64), MicroOpBits::B8); emitRipConstantRelocation(b););
        ENCODE_CASE("load_mem_imm_rip_b16", "66 C7 05 00 00 00 00 34 12", b.emitLoadMemImm(MicroReg::instructionPointer(), 0, ApInt(0x1234, 64), MicroOpBits::B16); emitRipConstantRelocation(b););
        ENCODE_CASE("load_mem_imm_rip_b32", "C7 05 00 00 00 00 78 56 34 12", b.emitLoadMemImm(MicroReg::instructionPointer(), 0, ApInt(0x12345678, 64), MicroOpBits::B32); emitRipConstantRelocation(b););
        ENCODE_CASE("load_mem_imm_rip_b64", "48 C7 05 00 00 00 00 80 FF FF FF", b.emitLoadMemImm(MicroReg::instructionPointer(), 0, ApInt(0xFFFFFFFFFFFFFF80, 64), MicroOpBits::B64); emitRipConstantRelocation(b););
        return Result::Continue;
    }

    Result buildCmpAndCond(const RunCaseFn& runCase)
    {
        ENCODE_CASE("cmp_reg_reg_r8_r9_b64", "4D 39 C8", b.emitCmpRegReg(R8, R9, MicroOpBits::B64););
        ENCODE_CASE("cmp_reg_reg_xmm0_xmm1_b32", "C5 F8 2F C1", b.emitCmpRegReg(XMM0, XMM1, MicroOpBits::B32););
        ENCODE_CASE("cmp_reg_reg_xmm0_xmm1_b64", "C5 F9 2F C1", b.emitCmpRegReg(XMM0, XMM1, MicroOpBits::B64););
        ENCODE_CASE("cmp_reg_imm_r8_7f_b64", "49 83 F8 7F", b.emitCmpRegImm(R8, ApInt(0x7F, 64), MicroOpBits::B64););
        ENCODE_CASE("cmp_reg_imm_r8_80_b64", "49 81 F8 80 00 00 00", b.emitCmpRegImm(R8, ApInt(0x80, 64), MicroOpBits::B64););
        ENCODE_CASE("cmp_reg_imm_r8_neg2147483648_b64", "49 81 F8 00 00 00 80", b.emitCmpRegImm(R8, ApInt(0xFFFFFFFF80000000, 64), MicroOpBits::B64););
        ENCODE_CASE("cmp_reg_imm_r10_b32", "41 81 FA 34 12 00 00", b.emitCmpRegImm(R10, ApInt(0x1234, 64), MicroOpBits::B32););
        ENCODE_CASE("cmp_reg_imm_r10_80000000_b32", "41 81 FA 00 00 00 80", b.emitCmpRegImm(R10, ApInt(0x80000000, 64), MicroOpBits::B32););
        ENCODE_CASE("cmp_reg_imm_r8_zero_b64", "4D 85 C0", b.emitCmpRegImm(R8, ApInt(0, 64), MicroOpBits::B64););
        ENCODE_CASE("cmp_mem_reg_r12_r11_b64", "4D 39 5C 24 40", b.emitCmpMemReg(R12, 0x40, R11, MicroOpBits::B64););
        ENCODE_CASE("cmp_mem_imm_r12_12345678_b8", "41 80 BC 24 78 56 34 12 12", b.emitCmpMemImm(R12, 0x12345678, ApInt(0x12, 64), MicroOpBits::B8););
        ENCODE_CASE("cmp_mem_imm_r13_b8", "41 80 7D 44 55", b.emitCmpMemImm(R13, 0x44, ApInt(0x55, 64), MicroOpBits::B8););
        ENCODE_CASE("set_cond_above_r8", "41 0F 97 C0", b.emitSetCondReg(R8, MicroCond::Above););
        ENCODE_CASE("set_cond_zero_r8", "41 0F 94 C0", b.emitSetCondReg(R8, MicroCond::Zero););
        ENCODE_CASE("set_cond_not_zero_r8", "41 0F 95 C0", b.emitSetCondReg(R8, MicroCond::NotZero););
        ENCODE_CASE("set_cond_not_overflow_r8", "41 0F 91 C0", b.emitSetCondReg(R8, MicroCond::NotOverflow););
        ENCODE_CASE("set_cond_even_parity_r8", "41 0F 9A C0", b.emitSetCondReg(R8, MicroCond::EvenParity););
        ENCODE_CASE("set_cond_not_even_parity_r8", "41 0F 9B C0", b.emitSetCondReg(R8, MicroCond::NotEvenParity););
        ENCODE_CASE("set_cond_above_r8_zext", "41 0F 97 C0 45 0F B6 C0", b.emitSetCondReg(R8, MicroCond::Above); b.emitLoadZeroExtendRegReg(R8, R8, MicroOpBits::B32, MicroOpBits::B8););
        ENCODE_CASE("load_cond_reg_reg_gt", "4D 0F 4F CA", b.emitLoadCondRegReg(R9, R10, MicroCond::Greater, MicroOpBits::B64););
        ENCODE_CASE("load_cond_reg_reg_ae", "4D 0F 43 CA", b.emitLoadCondRegReg(R9, R10, MicroCond::AboveOrEqual, MicroOpBits::B64););
        ENCODE_CASE("load_cond_reg_reg_ae_b8_promotes_b32", "45 0F 43 CA", b.emitLoadCondRegReg(R9, R10, MicroCond::AboveOrEqual, MicroOpBits::B8););
        ENCODE_CASE("load_cond_reg_reg_less", "4D 0F 4C CA", b.emitLoadCondRegReg(R9, R10, MicroCond::Less, MicroOpBits::B64););
        ENCODE_CASE("clear_reg_r9_b32", "45 31 C9", b.emitClearReg(R9, MicroOpBits::B32););
        ENCODE_CASE("clear_reg_r11_b64", "45 31 DB", b.emitClearReg(R11, MicroOpBits::B64););
        ENCODE_CASE("clear_reg_xmm1_b64", "C5 F1 57 C9", b.emitClearReg(XMM1, MicroOpBits::B64););
        ENCODE_CASE("clear_reg_xmm1_b128", "C5 F0 57 C9", b.emitClearReg(XMM1, MicroOpBits::B128););
        return Result::Continue;
    }

    // The builder has no OpUnaryAmcMem emitter: insert one before a NOP.
    void emitUnaryAmcMemBeforeNop(MicroBuilder& b, MicroReg base, MicroReg index, uint64_t mul, uint64_t add, MicroOp op, MicroOpBits opBits)
    {
        b.emitNop();
        std::array<MicroInstrOperand, 8> ops{};
        ops[0].reg      = base;
        ops[1].reg      = index;
        ops[3].opBits   = MicroOpBits::B64;
        ops[4].opBits   = opBits;
        ops[5].valueU64 = mul;
        ops[6].valueU64 = add;
        ops[7].microOp  = op;
        b.instructions().insertDerivedBefore(b.operands(), b.instructions().lastInstructionRef(), MicroInstrOpcode::OpUnaryAmcMem, ops);
    }

    Result buildUnaryOps(const RunCaseFn& runCase)
    {
        ENCODE_CASE("op_unary_reg_not_r8", "49 F7 D0", b.emitOpUnaryReg(R8, MicroOp::BitwiseNot, MicroOpBits::B64););
        ENCODE_CASE("op_unary_reg_neg_r9_b32", "41 F7 D9", b.emitOpUnaryReg(R9, MicroOp::Negate, MicroOpBits::B32););
        ENCODE_CASE("op_unary_reg_bswap_r10_b16", "66 41 C1 C2 08", b.emitOpUnaryReg(R10, MicroOp::ByteSwap, MicroOpBits::B16););
        ENCODE_CASE("op_unary_reg_bswap_r11_b64", "49 0F CB", b.emitOpUnaryReg(R11, MicroOp::ByteSwap, MicroOpBits::B64););
        ENCODE_CASE("movbe_base_b64", "4D 0F 38 F0 53 20", b.emitOpBinaryRegMem(R10, R11, 0x20, MicroOp::ByteSwap, MicroOpBits::B64););
        ENCODE_CASE("movbe_indexed_b32", "47 0F 38 F0 54 8B F8", b.emitOpBinaryRegAmcMem(R10, R11, R9, 4, static_cast<uint64_t>(-8), MicroOp::ByteSwap, MicroOpBits::B32););
        ENCODE_CASE("op_unary_mem_not_r12_b32", "41 F7 54 24 20", b.emitOpUnaryMem(R12, 0x20, MicroOp::BitwiseNot, MicroOpBits::B32););
        ENCODE_CASE("op_unary_mem_neg_r13", "49 F7 5D 40", b.emitOpUnaryMem(R13, 0x40, MicroOp::Negate, MicroOpBits::B64););
        ENCODE_CASE("op_unary_mem_add_r12_b64", "49 83 44 24 20 01", b.emitOpUnaryMem(R12, 0x20, MicroOp::Add, MicroOpBits::B64););
        ENCODE_CASE("op_unary_mem_sub_r13_b8", "41 80 6D 40 01", b.emitOpUnaryMem(R13, 0x40, MicroOp::Subtract, MicroOpBits::B8););
        ENCODE_CASE("op_unary_amc_mem_add_b64", "4B 83 44 C5 20 01 90", emitUnaryAmcMemBeforeNop(b, R13, R8, 8, 0x20, MicroOp::Add, MicroOpBits::B64););
        ENCODE_CASE("op_unary_amc_mem_sub_b8", "80 2C 08 01 90", emitUnaryAmcMemBeforeNop(b, RAX, RCX, 1, 0, MicroOp::Subtract, MicroOpBits::B8););
        return Result::Continue;
    }

    Result buildBinaryRegRegOps(const RunCaseFn& runCase)
    {
        ENCODE_CASE("op_binary_reg_reg_add", "4D 01 C8", b.emitOpBinaryRegReg(R8, R9, MicroOp::Add, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_sub", "4D 29 C8", b.emitOpBinaryRegReg(R8, R9, MicroOp::Subtract, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_and", "4D 21 C8", b.emitOpBinaryRegReg(R8, R9, MicroOp::And, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_or", "4D 09 C8", b.emitOpBinaryRegReg(R8, R9, MicroOp::Or, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_xor", "4D 31 C8", b.emitOpBinaryRegReg(R8, R9, MicroOp::Xor, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_xchg", "4D 87 C8", b.emitOpBinaryRegReg(R8, R9, MicroOp::Exchange, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_bsf", "4D 0F BC C1", b.emitOpBinaryRegReg(R8, R9, MicroOp::BitScanForward, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_bsr", "4D 0F BD C1", b.emitOpBinaryRegReg(R8, R9, MicroOp::BitScanReverse, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_popcnt", "F3 4D 0F B8 C1", b.emitOpBinaryRegReg(R8, R9, MicroOp::PopCount, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_bsf_b8", "66 45 0F B6 C1 66 45 0F BC C0", b.emitOpBinaryRegReg(R8, R9, MicroOp::BitScanForward, MicroOpBits::B8););
        ENCODE_CASE("op_binary_reg_reg_bsr_b8", "66 45 0F B6 C1 66 45 0F BD C0", b.emitOpBinaryRegReg(R8, R9, MicroOp::BitScanReverse, MicroOpBits::B8););
        ENCODE_CASE("op_binary_reg_reg_popcnt_b8", "66 45 0F B6 C1 F3 66 45 0F B8 C0", b.emitOpBinaryRegReg(R8, R9, MicroOp::PopCount, MicroOpBits::B8););
        ENCODE_CASE("op_binary_reg_reg_lzcnt", "F3 4D 0F BD C1", b.emitOpBinaryRegReg(R8, R9, MicroOp::LeadingZeroCount, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_tzcnt", "F3 4D 0F BC C1", b.emitOpBinaryRegReg(R8, R9, MicroOp::TrailingZeroCount, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_lzcnt_b32", "F3 45 0F BD C1", b.emitOpBinaryRegReg(R8, R9, MicroOp::LeadingZeroCount, MicroOpBits::B32););
        ENCODE_CASE("op_binary_reg_reg_tzcnt_b16", "F3 66 45 0F BC C1", b.emitOpBinaryRegReg(R8, R9, MicroOp::TrailingZeroCount, MicroOpBits::B16););
        ENCODE_CASE("op_binary_reg_reg_mul_signed", "4D 0F AF C1", b.emitOpBinaryRegReg(R8, R9, MicroOp::MultiplySigned, MicroOpBits::B64););

        // 128-bit packed integer forms (SSE2).
        ENCODE_CASE("vec_add32_xmm1_xmm2", "C5 F1 FE CA", b.emitOpBinaryRegReg(XMM1, XMM2, MicroOp::VecAdd32, MicroOpBits::B128););
        ENCODE_CASE("vec_sub32_xmm1_xmm2", "C5 F1 FA CA", b.emitOpBinaryRegReg(XMM1, XMM2, MicroOp::VecSub32, MicroOpBits::B128););
        ENCODE_CASE("vec_and_xmm1_xmm2", "C5 F1 DB CA", b.emitOpBinaryRegReg(XMM1, XMM2, MicroOp::VecAnd, MicroOpBits::B128););
        ENCODE_CASE("vec_or_xmm1_xmm2", "C5 F1 EB CA", b.emitOpBinaryRegReg(XMM1, XMM2, MicroOp::VecOr, MicroOpBits::B128););
        ENCODE_CASE("vec_xor_xmm1_xmm2", "C5 F1 EF CA", b.emitOpBinaryRegReg(XMM1, XMM2, MicroOp::VecXor, MicroOpBits::B128););
        ENCODE_CASE("vec_add32_xmm9_xmm2", "C5 31 FE CA", b.emitOpBinaryRegReg(XMM9, XMM2, MicroOp::VecAdd32, MicroOpBits::B128););
        ENCODE_CASE("vec_xor_xmm1_xmm9", "C4 C1 71 EF C9", b.emitOpBinaryRegReg(XMM1, XMM9, MicroOp::VecXor, MicroOpBits::B128););
        ENCODE_CASE("vec_shl32_xmm2_16", "C5 E9 72 F2 10", b.emitOpBinaryRegImm(XMM2, ApInt(16, 8), MicroOp::VecShiftLeft32, MicroOpBits::B128););
        ENCODE_CASE("vec_shr32_xmm2_7", "C5 E9 72 D2 07", b.emitOpBinaryRegImm(XMM2, ApInt(7, 8), MicroOp::VecShiftRight32, MicroOpBits::B128););
        ENCODE_CASE("vec_shl32_xmm9_12", "C4 C1 31 72 F1 0C", b.emitOpBinaryRegImm(XMM9, ApInt(12, 8), MicroOp::VecShiftLeft32, MicroOpBits::B128););
        // Three-operand forms name the destination separately and need no copy.
        ENCODE_CASE("vec_add32_vex_xmm1_xmm2_xmm3", "C5 E9 FE CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecAdd32, MicroOpBits::B128););
        ENCODE_CASE("vec_xor_vex_xmm1_xmm2_xmm3", "C5 E9 EF CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecXor, MicroOpBits::B128););
        ENCODE_CASE("vec_or_vex_xmm9_xmm2_xmm3", "C5 69 EB CB", b.emitOpBinaryRegRegReg(XMM9, XMM2, XMM3, MicroOp::VecOr, MicroOpBits::B128););
        ENCODE_CASE("vec_add32_vex_xmm1_xmm2_xmm9", "C4 C1 69 FE C9", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM9, MicroOp::VecAdd32, MicroOpBits::B128););
        // The shift group carries its opcode in the ModRM.reg field, so the
        // destination travels in vvvv and the source in r/m.
        ENCODE_CASE("vec_shl32_vex_xmm1_xmm2_16", "C5 F1 72 F2 10", b.emitOpBinaryRegRegImm(XMM1, XMM2, ApInt(16, 8), MicroOp::VecShiftLeft32, MicroOpBits::B128););
        ENCODE_CASE("vec_shr32_vex_xmm1_xmm2_16", "C5 F1 72 D2 10", b.emitOpBinaryRegRegImm(XMM1, XMM2, ApInt(16, 8), MicroOp::VecShiftRight32, MicroOpBits::B128););
        ENCODE_CASE("vec_shl32_vex_xmm9_xmm2_12", "C5 B1 72 F2 0C", b.emitOpBinaryRegRegImm(XMM9, XMM2, ApInt(12, 8), MicroOp::VecShiftLeft32, MicroOpBits::B128););
        ENCODE_CASE("vec_shl32_vex_xmm1_xmm9_12", "C4 C1 71 72 F1 0C", b.emitOpBinaryRegRegImm(XMM1, XMM9, ApInt(12, 8), MicroOp::VecShiftLeft32, MicroOpBits::B128););
        ENCODE_CASE("vec_shufflelo16_xmm1_xmm2", "C5 FB 70 CA B1", b.emitOpBinaryRegRegImm(XMM1, XMM2, ApInt(0xB1, 8), MicroOp::VecShuffleLow16, MicroOpBits::B128););
        ENCODE_CASE("vec_shufflehi16_xmm9_xmm2", "C5 7A 70 CA B1", b.emitOpBinaryRegRegImm(XMM9, XMM2, ApInt(0xB1, 8), MicroOp::VecShuffleHigh16, MicroOpBits::B128););
        ENCODE_CASE("vec_shuffle32_xmm1_xmm2", "C5 F9 70 CA 39", b.emitVecShuffleRegRegImm(XMM1, XMM2, 0x39, MicroOpBits::B128););
        ENCODE_CASE("vec_shuffle32_xmm9_xmm1", "C5 79 70 C9 93", b.emitVecShuffleRegRegImm(XMM9, XMM1, 0x93, MicroOpBits::B128););
        ENCODE_CASE("vec_gathers32_xmm1_rax_xmm2", "C4 41 01 76 FF C4 E2 01 90 0C 90", b.emitVecGatherS32(XMM1, RAX, XMM2););
        ENCODE_CASE("vec_gathers32_xmm9_r13_xmm10", "C4 41 01 76 FF C4 02 01 90 4C 95 00", b.emitVecGatherS32(XMM9, R13, XMM10););
        ENCODE_CASE("op_binary_reg_reg_shl_rcx", "49 D3 E2", b.emitOpBinaryRegReg(R10, RCX, MicroOp::ShiftLeft, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_rol", "49 D3 C2", b.emitOpBinaryRegReg(R10, RCX, MicroOp::RotateLeft, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_ror", "49 D3 CA", b.emitOpBinaryRegReg(R10, RCX, MicroOp::RotateRight, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_sar", "49 D3 FA", b.emitOpBinaryRegReg(R10, RCX, MicroOp::ShiftArithmeticRight, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_shr", "49 D3 EA", b.emitOpBinaryRegReg(R10, RCX, MicroOp::ShiftRight, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_rol_non_rcx_conform", "4C 89 C9 49 D3 C2", b.emitOpBinaryRegReg(R10, R9, MicroOp::RotateLeft, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_sal_non_rcx_conform", "4C 89 C9 49 D3 E2", b.emitOpBinaryRegReg(R10, R9, MicroOp::ShiftArithmeticLeft, MicroOpBits::B64););

        ENCODE_CASE("op_binary_reg_reg_mul_unsigned", "49 F7 E1", b.emitOpBinaryRegReg(RAX, R9, MicroOp::MultiplyUnsigned, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_mul_unsigned_non_rax_conform", "4C 89 C0 49 F7 E1 49 89 C0", b.emitOpBinaryRegReg(R8, R9, MicroOp::MultiplyUnsigned, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_div_unsigned", "48 89 C2 4C 09 DA 48 C1 EA 20 75 05 41 F7 F3 EB 05 31 D2 49 F7 F3", b.emitOpBinaryRegReg(RAX, R11, MicroOp::DivideUnsigned, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_div_signed", "48 89 C2 4C 09 C2 48 C1 EA 20 75 05 41 F7 F0 EB 05 48 99 49 F7 F8", b.emitOpBinaryRegReg(RAX, R8, MicroOp::DivideSigned, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_mod_unsigned", "48 89 C2 4C 09 CA 48 C1 EA 20 75 05 41 F7 F1 EB 05 31 D2 49 F7 F1 48 89 D0", b.emitOpBinaryRegReg(RAX, R9, MicroOp::ModuloUnsigned, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_mod_signed", "48 89 C2 4C 09 D2 48 C1 EA 20 75 05 41 F7 F2 EB 05 48 99 49 F7 FA 48 89 D0", b.emitOpBinaryRegReg(RAX, R10, MicroOp::ModuloSigned, MicroOpBits::B64););

        ENCODE_CASE("op_binary_reg_reg_float_and", "C5 F9 54 C1", b.emitOpBinaryRegReg(XMM0, XMM1, MicroOp::FloatAnd, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_float_div", "C5 FB 5E C1", b.emitOpBinaryRegReg(XMM0, XMM1, MicroOp::FloatDivide, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_float_max", "C5 FB 5F C1", b.emitOpBinaryRegReg(XMM0, XMM1, MicroOp::FloatMax, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_float_min", "C5 FB 5D C1", b.emitOpBinaryRegReg(XMM0, XMM1, MicroOp::FloatMin, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_float_min_extended", "C4 41 33 5D CA", b.emitOpBinaryRegReg(XMM9, XMM10, MicroOp::FloatMin, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_float_sqrt", "C5 F3 51 C1", b.emitOpBinaryRegReg(XMM0, XMM1, MicroOp::FloatSqrt, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_float_sqrt_f32", "C5 F2 51 C1", b.emitOpBinaryRegReg(XMM0, XMM1, MicroOp::FloatSqrt, MicroOpBits::B32););
        ENCODE_CASE("op_binary_reg_reg_float_sqrt_extended", "C4 41 2B 51 CA", b.emitOpBinaryRegReg(XMM9, XMM10, MicroOp::FloatSqrt, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_float_sqrt_in_place_f64", "C5 FB 51 C0", b.emitOpBinaryRegReg(XMM0, XMM0, MicroOp::FloatSqrt, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_float_sqrt_in_place_f32", "C5 FA 51 C0", b.emitOpBinaryRegReg(XMM0, XMM0, MicroOp::FloatSqrt, MicroOpBits::B32););
        ENCODE_CASE("op_binary_reg_reg_float_sub", "C5 FB 5C C1", b.emitOpBinaryRegReg(XMM0, XMM1, MicroOp::FloatSubtract, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_float_xor", "C5 F9 57 C1", b.emitOpBinaryRegReg(XMM0, XMM1, MicroOp::FloatXor, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_cvt_float_float", "C5 FB 5A C1", b.emitOpBinaryRegReg(XMM0, XMM1, MicroOp::ConvertFloatToFloat, MicroOpBits::B64););
        return Result::Continue;
    }

    Result buildBinaryRegMemOps(const RunCaseFn& runCase)
    {
        ENCODE_CASE("op_binary_reg_mem_float_sqrt_f64", "C5 F8 57 C0 C5 FB 51 41 08", b.emitOpBinaryRegMem(XMM0, RCX, 8, MicroOp::FloatSqrt, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_mem_float_sqrt_f32", "C4 41 30 57 C9 C4 41 32 51 4D 04", b.emitOpBinaryRegMem(XMM9, R13, 4, MicroOp::FloatSqrt, MicroOpBits::B32););
        ENCODE_CASE("op_binary_reg_mem_sub", "4D 2B 4C 24 24", b.emitOpBinaryRegMem(R9, R12, 0x24, MicroOp::Subtract, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_mem_and", "4D 23 4C 24 24", b.emitOpBinaryRegMem(R9, R12, 0x24, MicroOp::And, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_mem_or", "4D 0B 4C 24 24", b.emitOpBinaryRegMem(R9, R12, 0x24, MicroOp::Or, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_mem_xor", "4D 33 4C 24 24", b.emitOpBinaryRegMem(R9, R12, 0x24, MicroOp::Xor, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_mem_mul_signed", "4D 0F AF 4C 24 24", b.emitOpBinaryRegMem(R9, R12, 0x24, MicroOp::MultiplySigned, MicroOpBits::B64););
        return Result::Continue;
    }

    Result buildBinaryMemRegOps(const RunCaseFn& runCase)
    {
        ENCODE_CASE("op_binary_mem_reg_add_lock", "4D 01 55 20", b.emitOpBinaryMemReg(R13, 0x20, R10, MicroOp::Add, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_reg_sub_b32", "45 29 5C 24 30", b.emitOpBinaryMemReg(R12, 0x30, R11, MicroOp::Subtract, MicroOpBits::B32););
        ENCODE_CASE("op_binary_mem_reg_and_b64", "4C 21 44 24 44", b.emitOpBinaryMemReg(RSP, 0x44, R8, MicroOp::And, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_reg_or_b64", "4C 09 4D 40", b.emitOpBinaryMemReg(RBP, 0x40, R9, MicroOp::Or, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_reg_or_r13_r14_b64", "4D 09 75 40", b.emitOpBinaryMemReg(R13, 0x40, R14, MicroOp::Or, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_reg_xor_b64", "4D 31 54 24 20", b.emitOpBinaryMemReg(R12, 0x20, R10, MicroOp::Xor, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_reg_shl_rcx", "49 D3 65 18", b.emitOpBinaryMemReg(R13, 0x18, RCX, MicroOp::ShiftLeft, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_reg_shr_rcx", "49 D3 6C 24 28", b.emitOpBinaryMemReg(R12, 0x28, RCX, MicroOp::ShiftRight, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_reg_sar_rcx", "48 D3 7C 24 38", b.emitOpBinaryMemReg(RSP, 0x38, RCX, MicroOp::ShiftArithmeticRight, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_reg_rol_non_rcx_conform", "4C 89 C9 49 D3 45 18", b.emitOpBinaryMemReg(R13, 0x18, R9, MicroOp::RotateLeft, MicroOpBits::B64););
        return Result::Continue;
    }

    Result buildBinaryImmOps(const RunCaseFn& runCase)
    {
        ENCODE_CASE("op_binary_reg_imm_add_r8_1_b64", "49 83 C0 01", b.emitOpBinaryRegImm(R8, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_add_r8", "49 83 C0 02", b.emitOpBinaryRegImm(R8, ApInt(2, 64), MicroOp::Add, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_add_r8_7f_b64", "49 83 C0 7F", b.emitOpBinaryRegImm(R8, ApInt(0x7F, 64), MicroOp::Add, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_add_r8_80_b64", "49 81 C0 80 00 00 00", b.emitOpBinaryRegImm(R8, ApInt(0x80, 64), MicroOp::Add, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_add_r8_neg2147483648_b64", "49 81 C0 00 00 00 80", b.emitOpBinaryRegImm(R8, ApInt(0xFFFFFFFF80000000, 64), MicroOp::Add, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_sub_r9_1_b64", "49 83 E9 01", b.emitOpBinaryRegImm(R9, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_sub_r9", "49 83 E9 7F", b.emitOpBinaryRegImm(R9, ApInt(0x7F, 64), MicroOp::Subtract, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_sub_r9_ff_b64", "49 83 E9 FF", b.emitOpBinaryRegImm(R9, ApInt(0xFFFFFFFFFFFFFFFF, 64), MicroOp::Subtract, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_and_r10", "49 83 E2 7F", b.emitOpBinaryRegImm(R10, ApInt(0x7F, 64), MicroOp::And, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_or_r11", "49 83 CB 7F", b.emitOpBinaryRegImm(R11, ApInt(0x7F, 64), MicroOp::Or, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_xor_r12", "49 83 F4 7F", b.emitOpBinaryRegImm(R12, ApInt(0x7F, 64), MicroOp::Xor, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_mul", "4D 6B ED 07", b.emitOpBinaryRegImm(R13, ApInt(7, 64), MicroOp::MultiplySigned, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_mul_imm32_b64", "4D 69 ED 01 01 00 00", b.emitOpBinaryRegImm(R13, ApInt(0x101, 64), MicroOp::MultiplySigned, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_mul_imm32_b32", "45 69 ED 01 01 00 00", b.emitOpBinaryRegImm(R13, ApInt(0x101, 32), MicroOp::MultiplySigned, MicroOpBits::B32););
        // Four immediate bytes force the 32-bit form: kept at 16 the operand-size
        // prefix would have the decoder take only two of them.
        ENCODE_CASE("op_binary_reg_imm_mul_imm32_b16", "45 0F BF ED 45 69 ED 01 01 00 00", b.emitOpBinaryRegImm(R13, ApInt(0x101, 16), MicroOp::MultiplySigned, MicroOpBits::B16););
        // VEX three-operand float arithmetic. The prefix carries the 0F escape,
        // so no 0F byte follows, and vvvv holds the first source complemented.
        ENCODE_CASE("op_binary_reg_reg_mem_fadd_b64", "C5 F3 58 41 08", b.emitOpBinaryRegRegMem(XMM0, XMM1, RCX, 8, MicroOp::FloatAdd, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_mem_fsub_b32_extended", "C4 41 2A 5C 8D 34 12 00 00", b.emitOpBinaryRegRegMem(XMM9, XMM10, R13, 0x1234, MicroOp::FloatSubtract, MicroOpBits::B32););
        ENCODE_CASE("op_binary_reg_reg_mem_fmul_b64_stack", "C5 EB 59 0C 24", b.emitOpBinaryRegRegMem(XMM1, XMM2, RSP, 0, MicroOp::FloatMultiply, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_mem_fdiv_b32_rip", "C5 F2 5E 05 00 00 00 00", b.emitOpBinaryRegRegMem(XMM0, XMM1, MicroReg::instructionPointer(), 0, MicroOp::FloatDivide, MicroOpBits::B32); emitRipConstantRelocation(b););
        ENCODE_CASE("op_binary_reg_reg_mem_vec_add_f32", "C5 F0 58 41 08", b.emitOpBinaryRegRegMem(XMM0, XMM1, RCX, 8, MicroOp::VecAddF32, MicroOpBits::B128););
        ENCODE_CASE("op_binary_reg_reg_mem_vec_mul_f64", "C5 E9 59 0C 24", b.emitOpBinaryRegRegMem(XMM1, XMM2, RSP, 0, MicroOp::VecMulF64, MicroOpBits::B128););
        ENCODE_CASE("op_binary_reg_reg_amc_mem_fadd_b64", "C5 F3 58 04 D1", b.emitOpBinaryRegRegAmcMem(XMM0, XMM1, RCX, RDX, 8, 0, MicroOp::FloatAdd, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_amc_mem_fsub_b32_extended", "C4 01 2A 5C 8C 95 34 12 00 00", b.emitOpBinaryRegRegAmcMem(XMM9, XMM10, R13, R10, 4, 0x1234, MicroOp::FloatSubtract, MicroOpBits::B32););
        ENCODE_CASE("op_binary_reg_reg_amc_mem_fmul_b64_stack", "C4 A1 6B 59 0C 4C", b.emitOpBinaryRegRegAmcMem(XMM1, XMM2, RSP, R9, 2, 0, MicroOp::FloatMultiply, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_amc_mem_fdiv_b32_no_base", "C4 A1 72 5E 04 15 10 00 00 00", b.emitOpBinaryRegRegAmcMem(XMM0, XMM1, MicroReg::noBase(), R10, 1, 16, MicroOp::FloatDivide, MicroOpBits::B32););
        ENCODE_CASE("op_binary_reg_reg_reg_fmul_b64", "C5 EB 59 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::FloatMultiply, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_reg_fadd_b64", "C5 F3 58 C2", b.emitOpBinaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::FloatAdd, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_reg_reg_fsub_b32", "C5 F2 5C C2", b.emitOpBinaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::FloatSubtract, MicroOpBits::B32););
        // An extended second source cannot be named by the two-byte prefix: only
        // the three-byte form has the B field.
        ENCODE_CASE("op_binary_reg_reg_reg_fmul_b64_ext_src", "C4 C1 6B 59 C9", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM9, MicroOp::FloatMultiply, MicroOpBits::B64););
        // Float arithmetic reading its second operand straight from memory.
        ENCODE_CASE("op_binary_reg_mem_fmul_b64", "C5 FB 59 41 08", b.emitOpBinaryRegMem(XMM0, RCX, 8, MicroOp::FloatMultiply, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_fround_b64_floor", "C4 E3 79 0B C0 01", b.emitOpBinaryRegImm(XMM0, ApInt(1, 64), MicroOp::FloatRound, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_fround_b32_trunc", "C4 E3 71 0A C9 03", b.emitOpBinaryRegImm(XMM1, ApInt(3, 64), MicroOp::FloatRound, MicroOpBits::B32););
        ENCODE_CASE("op_binary_reg_imm_shl_0_b64", "49 C1 E0 00", b.emitOpBinaryRegImm(R8, ApInt(0, 64), MicroOp::ShiftLeft, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_shl_1", "49 D1 E0", b.emitOpBinaryRegImm(R8, ApInt(1, 64), MicroOp::ShiftLeft, MicroOpBits::B64););
        // An out-of-range count keeps its low bits, as the count register form does: 0x80 is a
        // shift by 0 at 64 bits, and 0x84 a shift by 4 at 32 bits.
        ENCODE_CASE("op_binary_reg_imm_shl_80_b64_conform", "49 C1 E0 00", b.emitOpBinaryRegImm(R8, ApInt(0x80, 64), MicroOp::ShiftLeft, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_shl_84_b32_conform", "41 C1 E0 04", b.emitOpBinaryRegImm(R8, ApInt(0x84, 64), MicroOp::ShiftLeft, MicroOpBits::B32););
        ENCODE_CASE("op_binary_reg_imm_shr_5", "49 C1 E9 05", b.emitOpBinaryRegImm(R9, ApInt(5, 64), MicroOp::ShiftRight, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_shr_63_b64", "49 C1 E9 3F", b.emitOpBinaryRegImm(R9, ApInt(63, 64), MicroOp::ShiftRight, MicroOpBits::B64););
        ENCODE_CASE("op_binary_reg_imm_sar_9", "49 C1 FA 09", b.emitOpBinaryRegImm(R10, ApInt(9, 64), MicroOp::ShiftArithmeticRight, MicroOpBits::B64););

        ENCODE_CASE("op_binary_mem_imm_add_1", "49 83 44 24 10 01", b.emitOpBinaryMemImm(R12, 0x10, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_imm_add", "49 83 44 24 10 02", b.emitOpBinaryMemImm(R12, 0x10, ApInt(2, 64), MicroOp::Add, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_imm_sub_1", "49 83 6D 20 01", b.emitOpBinaryMemImm(R13, 0x20, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_imm_sub", "49 83 6D 20 7F", b.emitOpBinaryMemImm(R13, 0x20, ApInt(0x7F, 64), MicroOp::Subtract, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_imm_and_80_b64", "49 81 64 24 20 80 00 00 00", b.emitOpBinaryMemImm(R12, 0x20, ApInt(0x80, 64), MicroOp::And, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_imm_and", "48 83 64 24 30 7F", b.emitOpBinaryMemImm(RSP, 0x30, ApInt(0x7F, 64), MicroOp::And, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_imm_or", "48 83 4D 40 7F", b.emitOpBinaryMemImm(RBP, 0x40, ApInt(0x7F, 64), MicroOp::Or, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_imm_or_neg1", "48 83 4D 40 FF", b.emitOpBinaryMemImm(RBP, 0x40, ApInt(0xFFFFFFFFFFFFFFFF, 64), MicroOp::Or, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_imm_xor", "49 83 74 24 50 7F", b.emitOpBinaryMemImm(R12, 0x50, ApInt(0x7F, 64), MicroOp::Xor, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_imm_shl_1", "49 D1 65 60", b.emitOpBinaryMemImm(R13, 0x60, ApInt(1, 64), MicroOp::ShiftLeft, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_imm_shr_80_b64_conform", "48 C1 AD 80 00 00 00 00", b.emitOpBinaryMemImm(RBP, 0x80, ApInt(0x80, 64), MicroOp::ShiftRight, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_imm_shr_4", "48 C1 6C 24 70 04", b.emitOpBinaryMemImm(RSP, 0x70, ApInt(4, 64), MicroOp::ShiftRight, MicroOpBits::B64););
        ENCODE_CASE("op_binary_mem_imm_sar", "48 C1 BD 80 00 00 00 08", b.emitOpBinaryMemImm(RBP, 0x80, ApInt(8, 64), MicroOp::ShiftArithmeticRight, MicroOpBits::B64););
        return Result::Continue;
    }

    Result buildTernaryAndConvert(const RunCaseFn& runCase)
    {
        ENCODE_CASE("op_ternary_vec_addproduct_f32", "C4 E2 71 B8 C2", b.emitOpTernaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::VecAddProductF32, MicroOpBits::B128););
        ENCODE_CASE("op_ternary_vec_addproduct_f64", "C4 E2 F1 B8 C2", b.emitOpTernaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::VecAddProductF64, MicroOpBits::B128););
        ENCODE_CASE("op_ternary_vec_addproduct_f64_256", "C4 E2 F5 B8 C2", b.emitOpTernaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::VecAddProductF64, MicroOpBits::B256););
        ENCODE_CASE("op_ternary_vec_addproduct_f32_256_extended", "C4 42 2D B8 CB", b.emitOpTernaryRegRegReg(XMM9, XMM10, XMM11, MicroOp::VecAddProductF32, MicroOpBits::B256););
        ENCODE_CASE("op_ternary_vec_productadd_f64_256_memory", "C4 E2 F5 A8 41 08", b.emitOpTernaryRegRegMem(XMM0, XMM1, RCX, 8, MicroOp::VecProductAddF64, MicroOpBits::B256););
        ENCODE_CASE("op_ternary_vec_subproduct_f32_extended", "C4 42 29 BC CB", b.emitOpTernaryRegRegReg(XMM9, XMM10, XMM11, MicroOp::VecSubtractProductF32, MicroOpBits::B128););
        ENCODE_CASE("op_ternary_vec_subproduct_f64_extended", "C4 42 A9 BC CB", b.emitOpTernaryRegRegReg(XMM9, XMM10, XMM11, MicroOp::VecSubtractProductF64, MicroOpBits::B128););
        ENCODE_CASE("op_ternary_vec_productadd_f32_memory", "C4 E2 71 A8 41 08", b.emitOpTernaryRegRegMem(XMM0, XMM1, RCX, 8, MicroOp::VecProductAddF32, MicroOpBits::B128););
        ENCODE_CASE("op_ternary_vec_productadd_f64_stack", "C4 E2 E9 A8 0C 24", b.emitOpTernaryRegRegMem(XMM1, XMM2, RSP, 0, MicroOp::VecProductAddF64, MicroOpBits::B128););
        ENCODE_CASE("op_ternary_vec_productsubfrom_f32_rip", "C4 E2 71 AC 05 00 00 00 00", b.emitOpTernaryRegRegMem(XMM0, XMM1, MicroReg::instructionPointer(), 0, MicroOp::VecProductSubtractFromF32, MicroOpBits::B128); emitRipConstantRelocation(b););
        ENCODE_CASE("op_ternary_vec_productsubfrom_f64_extended", "C4 42 A9 AC 8D 34 12 00 00", b.emitOpTernaryRegRegMem(XMM9, XMM10, R13, 0x1234, MicroOp::VecProductSubtractFromF64, MicroOpBits::B128););
        ENCODE_CASE("op_ternary_memory_faddproduct_f64", "C4 E2 F1 B9 41 08", b.emitOpTernaryRegRegMem(XMM0, XMM1, RCX, 8, MicroOp::FloatAddProduct, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_memory_fsubproduct_f32_extended", "C4 42 29 BD 8D 34 12 00 00", b.emitOpTernaryRegRegMem(XMM9, XMM10, R13, 0x1234, MicroOp::FloatSubtractProduct, MicroOpBits::B32););
        ENCODE_CASE("op_ternary_memory_fproductadd_stack", "C4 E2 E9 A9 0C 24", b.emitOpTernaryRegRegMem(XMM1, XMM2, RSP, 0, MicroOp::FloatProductAdd, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_memory_fproductsubfrom_rip", "C4 E2 71 AD 05 00 00 00 00", b.emitOpTernaryRegRegMem(XMM0, XMM1, MicroReg::instructionPointer(), 0, MicroOp::FloatProductSubtractFrom, MicroOpBits::B32); emitRipConstantRelocation(b););
        ENCODE_CASE("op_ternary_madd", "C5 FB 59 C1 C5 FB 58 C2", b.emitOpTernaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::MultiplyAdd, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_faddproduct_f32", "C4 E2 71 B9 C2", b.emitOpTernaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::FloatAddProduct, MicroOpBits::B32););
        ENCODE_CASE("op_ternary_faddproduct_f64", "C4 E2 F1 B9 C2", b.emitOpTernaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::FloatAddProduct, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_faddproduct_f32_extended", "C4 62 29 B9 CB", b.emitOpTernaryRegRegReg(XMM9, XMM10, XMM3, MicroOp::FloatAddProduct, MicroOpBits::B32););
        ENCODE_CASE("op_ternary_faddproduct_f64_extended", "C4 62 A9 B9 CB", b.emitOpTernaryRegRegReg(XMM9, XMM10, XMM3, MicroOp::FloatAddProduct, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_faddproduct_extended_rm", "C4 42 F1 B9 CA", b.emitOpTernaryRegRegReg(XMM9, XMM1, XMM10, MicroOp::FloatAddProduct, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_fsubproduct_f32", "C4 E2 71 BD C2", b.emitOpTernaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::FloatSubtractProduct, MicroOpBits::B32););
        ENCODE_CASE("op_ternary_fsubproduct_f64", "C4 E2 F1 BD C2", b.emitOpTernaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::FloatSubtractProduct, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_fsubproduct_f32_extended", "C4 62 29 BD CB", b.emitOpTernaryRegRegReg(XMM9, XMM10, XMM3, MicroOp::FloatSubtractProduct, MicroOpBits::B32););
        ENCODE_CASE("op_ternary_fsubproduct_f64_extended", "C4 62 A9 BD CB", b.emitOpTernaryRegRegReg(XMM9, XMM10, XMM3, MicroOp::FloatSubtractProduct, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_fsubproduct_extended_rm", "C4 42 F1 BD CA", b.emitOpTernaryRegRegReg(XMM9, XMM1, XMM10, MicroOp::FloatSubtractProduct, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_fproductadd_f32", "C4 E2 71 A9 C2", b.emitOpTernaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::FloatProductAdd, MicroOpBits::B32););
        ENCODE_CASE("op_ternary_fproductadd_f64", "C4 E2 F1 A9 C2", b.emitOpTernaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::FloatProductAdd, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_fproductadd_f32_extended", "C4 62 29 A9 CB", b.emitOpTernaryRegRegReg(XMM9, XMM10, XMM3, MicroOp::FloatProductAdd, MicroOpBits::B32););
        ENCODE_CASE("op_ternary_fproductadd_f64_extended", "C4 62 A9 A9 CB", b.emitOpTernaryRegRegReg(XMM9, XMM10, XMM3, MicroOp::FloatProductAdd, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_fproductadd_extended_rm", "C4 42 F1 A9 CA", b.emitOpTernaryRegRegReg(XMM9, XMM1, XMM10, MicroOp::FloatProductAdd, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_fproductsubfrom_f32", "C4 E2 71 AD C2", b.emitOpTernaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::FloatProductSubtractFrom, MicroOpBits::B32););
        ENCODE_CASE("op_ternary_fproductsubfrom_f64", "C4 E2 F1 AD C2", b.emitOpTernaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::FloatProductSubtractFrom, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_fproductsubfrom_f32_extended", "C4 62 29 AD CB", b.emitOpTernaryRegRegReg(XMM9, XMM10, XMM3, MicroOp::FloatProductSubtractFrom, MicroOpBits::B32););
        ENCODE_CASE("op_ternary_fproductsubfrom_f64_extended", "C4 62 A9 AD CB", b.emitOpTernaryRegRegReg(XMM9, XMM10, XMM3, MicroOp::FloatProductSubtractFrom, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_fproductsubfrom_extended_rm", "C4 42 F1 AD CA", b.emitOpTernaryRegRegReg(XMM9, XMM1, XMM10, MicroOp::FloatProductSubtractFrom, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_cmpxchg_lock", "F0 4D 0F B1 1C 24", b.emitCompareExchangeRegMemReg(RAX, R12, 0, R11, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_cmpxchg_non_rax_conform", "4C 89 C0 F0 4D 0F B1 1C 24 49 89 C0", b.emitCompareExchangeRegMemReg(R8, R12, 0, R11, MicroOpBits::B64););
        // The pointer leaves rax through a scratch the allocator picks (r10 for the existing scan, the
        // first free transient of the interval walk): the shape is checked, the scratch bytes are not.
        ENCODE_CASE("op_ternary_cmpxchg_pointer_rax_conform", "?? 89 ?? F0 ?? 0F B1 ??", b.emitCompareExchangeRegMemReg(RAX, RAX, 0, R11, MicroOpBits::B64););
        ENCODE_CASE("op_ternary_cmpxchg_desired_rax_conform", "?? 89 ?? F0 ?? 0F B1 ?? 24", b.emitCompareExchangeRegMemReg(RAX, R12, 0, RAX, MicroOpBits::B64););
        ENCODE_CASE("convert_i2f_b64", "C4 C1 EB 2A D2", b.emitOpBinaryRegReg(XMM2, R10, MicroOp::ConvertIntToFloat, MicroOpBits::B64););
        ENCODE_CASE("convert_i64_f32", "C4 C1 EA 2A D2", b.emitConvertIntToFloat(XMM2, R10, MicroOpBits::B32, MicroOpBits::B64););
        ENCODE_CASE("convert_i32_f64", "C4 C1 6B 2A D2", b.emitConvertIntToFloat(XMM2, R10, MicroOpBits::B64, MicroOpBits::B32););
        ENCODE_CASE("convert_f2i_b64", "C4 61 FB 2C DB", b.emitOpBinaryRegReg(R11, XMM3, MicroOp::ConvertFloatToInt, MicroOpBits::B64););
        return Result::Continue;
    }

    // One byte-exact case per packed operation, all VEX-encoded with
    // xmm1 = op(xmm2, xmm3) (or xmm1 = op(xmm2) for the unary forms), plus one
    // extended-register case per distinct prefix/map family.
    Result buildVecPackedOps(const RunCaseFn& runCase)
    {
        // The VEX-encoded XMM zero idiom also clears the upper YMM half.
        ENCODE_CASE("vec_clear256_vex", "C4 41 30 57 C9", b.emitClearReg(XMM9, MicroOpBits::B256););
        ENCODE_CASE("vec_load256_vex", "C4 41 7E 6F 4D 20", b.emitLoadVecRegMem(XMM9, R13, 32, MicroOpBits::B256););
        ENCODE_CASE("vec_store256_vex", "C4 41 7E 7F 4D 20", b.emitStoreVecMemReg(R13, 32, XMM9, MicroOpBits::B256););
        ENCODE_CASE("vec_add64_256_vex", "C4 41 2D D4 CB", b.emitOpBinaryRegRegReg(XMM9, XMM10, XMM11, MicroOp::VecAdd64, MicroOpBits::B256););
        ENCODE_CASE("vec_mulwideu32_256_vex", "C4 41 2D F4 CB", b.emitOpBinaryRegRegReg(XMM9, XMM10, XMM11, MicroOp::VecMulU32Wide, MicroOpBits::B256););
        ENCODE_CASE("vec_permd_vex", "C4 42 2D 36 CB", b.emitOpBinaryRegRegReg(XMM9, XMM10, XMM11, MicroOp::VecPermD32, MicroOpBits::B256););
        ENCODE_CASE("vec_permq_vex", "C4 43 FD 00 CA D8", b.emitOpBinaryRegRegImm(XMM9, XMM10, ApInt(0xD8, 8), MicroOp::VecPermQ64, MicroOpBits::B256););
        ENCODE_CASE("vec_perm128_vex", "C4 43 2D 46 CB 31", b.emitOpTernaryRegRegRegImm(XMM9, XMM10, XMM11, 0x31, MicroOp::VecPermute128, MicroOpBits::B256););
        ENCODE_CASE("vec_blend32_vex_128", "C4 43 29 02 CB 0A", b.emitOpTernaryRegRegRegImm(XMM9, XMM10, XMM11, 0x0A, MicroOp::VecBlend32, MicroOpBits::B128););
        ENCODE_CASE("vec_blend32_vex", "C4 43 2D 02 CB A5", b.emitOpTernaryRegRegRegImm(XMM9, XMM10, XMM11, 0xA5, MicroOp::VecBlend32, MicroOpBits::B256););
        ENCODE_CASE("vec_broadcast32_256_vex", "C4 42 7D 58 CA", b.emitVecUnaryRegReg(XMM9, XMM10, MicroOp::VecBroadcast32, MicroOpBits::B256););
        ENCODE_CASE("vec_broadcast64_256_vex", "C4 42 7D 59 CA", b.emitVecUnaryRegReg(XMM9, XMM10, MicroOp::VecBroadcast64, MicroOpBits::B256););
        ENCODE_CASE("vec_shuffle32_256_vex", "C4 41 7D 70 CA 1B", b.emitVecShuffleRegRegImm(XMM9, XMM10, 0x1B, MicroOpBits::B256););

        ENCODE_CASE("vec_ror32_128_evex", "62 D1 35 08 72 C2 07", b.emitOpBinaryRegRegImm(XMM9, XMM10, ApInt(7, 8), MicroOp::VecRotateRight32, MicroOpBits::B128););
        ENCODE_CASE("vec_ror32_256_evex", "62 D1 55 28 72 C4 18", b.emitOpBinaryRegRegImm(MicroReg::floatReg(5), MicroReg::floatReg(12), ApInt(24, 8), MicroOp::VecRotateRight32, MicroOpBits::B256););
        ENCODE_CASE("vec_ror64_128_evex", "62 F1 9D 08 72 C3 3F", b.emitOpBinaryRegRegImm(MicroReg::floatReg(12), XMM3, ApInt(63, 8), MicroOp::VecRotateRight64, MicroOpBits::B128););
        ENCODE_CASE("vec_ror64_256_evex", "62 F1 C5 28 72 C7 FF", b.emitOpBinaryRegRegImm(MicroReg::floatReg(7), MicroReg::floatReg(7), ApInt(255, 8), MicroOp::VecRotateRight64, MicroOpBits::B256););

        // 0F map, 66 prefix, three-operand integer arithmetic.
        ENCODE_CASE("vec_add8_vex", "C5 E9 FC CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecAdd8, MicroOpBits::B128););
        ENCODE_CASE("vec_add16_vex", "C5 E9 FD CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecAdd16, MicroOpBits::B128););
        ENCODE_CASE("vec_add64_vex", "C5 E9 D4 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecAdd64, MicroOpBits::B128););
        ENCODE_CASE("vec_sub8_vex", "C5 E9 F8 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecSub8, MicroOpBits::B128););
        ENCODE_CASE("vec_sub16_vex", "C5 E9 F9 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecSub16, MicroOpBits::B128););
        ENCODE_CASE("vec_sub64_vex", "C5 E9 FB CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecSub64, MicroOpBits::B128););
        ENCODE_CASE("vec_mul16_vex", "C5 E9 D5 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMul16, MicroOpBits::B128););
        ENCODE_CASE("vec_mulwideu32_vex", "C5 E9 F4 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMulU32Wide, MicroOpBits::B128););
        ENCODE_CASE("vec_satadds8_vex", "C5 E9 EC CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecSatAddS8, MicroOpBits::B128););
        ENCODE_CASE("vec_satadds16_vex", "C5 E9 ED CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecSatAddS16, MicroOpBits::B128););
        ENCODE_CASE("vec_sataddu8_vex", "C5 E9 DC CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecSatAddU8, MicroOpBits::B128););
        ENCODE_CASE("vec_sataddu16_vex", "C5 E9 DD CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecSatAddU16, MicroOpBits::B128););
        ENCODE_CASE("vec_satsubs8_vex", "C5 E9 E8 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecSatSubS8, MicroOpBits::B128););
        ENCODE_CASE("vec_satsubs16_vex", "C5 E9 E9 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecSatSubS16, MicroOpBits::B128););
        ENCODE_CASE("vec_satsubu8_vex", "C5 E9 D8 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecSatSubU8, MicroOpBits::B128););
        ENCODE_CASE("vec_satsubu16_vex", "C5 E9 D9 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecSatSubU16, MicroOpBits::B128););
        ENCODE_CASE("vec_avgu8_vex", "C5 E9 E0 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecAvgU8, MicroOpBits::B128););
        ENCODE_CASE("vec_avgu16_vex", "C5 E9 E3 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecAvgU16, MicroOpBits::B128););
        ENCODE_CASE("vec_madds16_vex", "C5 E9 F5 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMaddS16, MicroOpBits::B128););
        ENCODE_CASE("vec_maddubs16_vex", "C4 E2 69 04 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMaddUBS16, MicroOpBits::B128););
        ENCODE_CASE("vec_mulhis16_vex", "C5 E9 E5 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMulHiS16, MicroOpBits::B128););
        ENCODE_CASE("vec_mulhiu16_vex", "C5 E9 E4 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMulHiU16, MicroOpBits::B128););
        ENCODE_CASE("vec_muls32wide_vex", "C4 E2 69 28 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMulS32Wide, MicroOpBits::B128););
        ENCODE_CASE("vec_shuff32_vex", "C5 E8 C6 CB 1B", b.emitOpTernaryRegRegRegImm(XMM1, XMM2, XMM3, 0x1B, MicroOp::VecShufF32, MicroOpBits::B128););
        ENCODE_CASE("vec_alignr_vex", "C4 E3 69 0F CB 04", b.emitOpTernaryRegRegRegImm(XMM1, XMM2, XMM3, 4, MicroOp::VecAlignR, MicroOpBits::B128););
        ENCODE_CASE("cpuid", "0F A2", b.emitCpuId(););
        ENCODE_CASE("sha1nexte", "45 0F 38 C8 CA", b.emitOpBinaryRegReg(XMM9, XMM10, MicroOp::VecSha1NextE, MicroOpBits::B128););
        ENCODE_CASE("sha1schedule1", "45 0F 38 C9 CA", b.emitOpBinaryRegReg(XMM9, XMM10, MicroOp::VecSha1Schedule1, MicroOpBits::B128););
        ENCODE_CASE("sha1schedule2", "45 0F 38 CA CA", b.emitOpBinaryRegReg(XMM9, XMM10, MicroOp::VecSha1Schedule2, MicroOpBits::B128););
        ENCODE_CASE("sha256rounds2", "45 0F 38 CB CA", b.emitOpBinaryRegReg(XMM9, XMM10, MicroOp::VecSha256Rounds2, MicroOpBits::B128););
        ENCODE_CASE("sha256schedule1", "45 0F 38 CC CA", b.emitOpBinaryRegReg(XMM9, XMM10, MicroOp::VecSha256Schedule1, MicroOpBits::B128););
        ENCODE_CASE("sha256schedule2", "45 0F 38 CD CA", b.emitOpBinaryRegReg(XMM9, XMM10, MicroOp::VecSha256Schedule2, MicroOpBits::B128););
        ENCODE_CASE("sha1rounds4phase0", "45 0F 3A CC CA 00", b.emitOpBinaryRegReg(XMM9, XMM10, MicroOp::VecSha1Rounds4Phase0, MicroOpBits::B128););
        ENCODE_CASE("sha1rounds4phase1", "45 0F 3A CC CA 01", b.emitOpBinaryRegReg(XMM9, XMM10, MicroOp::VecSha1Rounds4Phase1, MicroOpBits::B128););
        ENCODE_CASE("sha1rounds4phase2", "45 0F 3A CC CA 02", b.emitOpBinaryRegReg(XMM9, XMM10, MicroOp::VecSha1Rounds4Phase2, MicroOpBits::B128););
        ENCODE_CASE("sha1rounds4phase3", "45 0F 3A CC CA 03", b.emitOpBinaryRegReg(XMM9, XMM10, MicroOp::VecSha1Rounds4Phase3, MicroOpBits::B128););
        ENCODE_CASE("vec_clmul_vex", "C4 E3 69 44 CB 11", b.emitOpTernaryRegRegRegImm(XMM1, XMM2, XMM3, 0x11, MicroOp::VecClmul, MicroOpBits::B128););
        ENCODE_CASE("vec_clmul_vex_256", "C4 43 35 44 D3 10", b.emitOpTernaryRegRegRegImm(XMM10, XMM9, XMM11, 0x10, MicroOp::VecClmul, MicroOpBits::B256););
        ENCODE_CASE("vec_clmul_xor_pair", "C4 C1 7E 6F 02 C4 C1 7E 6F 0C 24 C4 E3 7D 44 D1 11 C4 E3 7D 44 C1 00 C5 FD EF C2 C4 C1 7D EF 01 C4 C1 7E 7F 02 C5 F8 77",
                    b.emitVecClmulXor(R10, R12, R9, 0x00, 0x11, false););
        ENCODE_CASE("vec_clmul_xor_quad", "62 D1 FE 48 6F 02 62 D1 FE 48 6F 0C 24 62 F3 7D 48 44 D1 11 62 F3 7D 48 44 C1 00 62 D3 6D 48 25 01 96 62 D1 FE 48 7F 02 C5 F8 77",
                    b.emitVecClmulXor(R10, R12, R9, 0x00, 0x11, true););
        ENCODE_CASE("vec_clmul_xor_quad_resident",
                    "49 89 D2 4D 89 C3 4D 85 DB 0F 84 DC 00 00 00 62 F1 FE 48 6F 01 62 F1 FE 48 6F 49 01 "
                    "62 F1 FE 48 6F 51 02 62 F1 FE 48 6F 59 03 62 F1 FE 48 6F 61 04 62 E1 FE 48 6F 49 05 "
                    "62 F3 7D 48 44 EC 11 62 F3 7D 48 44 C4 00 62 C1 FE 48 6F 02 62 A2 7D 40 00 C1 62 B3 "
                    "55 48 25 C0 96 62 F3 75 48 44 EC 11 62 F3 75 48 44 CC 00 62 C1 FE 48 6F 42 01 62 A2 "
                    "7D 40 00 C1 62 B3 55 48 25 C8 96 62 F3 6D 48 44 EC 11 62 F3 6D 48 44 D4 00 62 C1 FE "
                    "48 6F 42 02 62 A2 7D 40 00 C1 62 B3 55 48 25 D0 96 62 F3 65 48 44 EC 11 62 F3 65 48 "
                    "44 DC 00 62 C1 FE 48 6F 42 03 62 A2 7D 40 00 C1 62 B3 55 48 25 D8 96 49 81 C2 00 01 "
                    "00 00 49 83 EB 01 0F 85 68 FF FF FF 62 F1 FE 48 7F 01 62 F1 FE 48 7F 49 01 62 F1 FE "
                    "48 7F 51 02 62 F1 FE 48 7F 59 03",
                    b.emitVecClmulXorQuadRun(RCX, RDX, R8, true););
        ENCODE_CASE("vec_clmul_xor_quad_resident_raw",
                    "49 89 D2 4D 89 C3 4D 85 DB 0F 84 A5 00 00 00 62 F1 "
                    "FE 48 6F 01 62 F1 FE 48 6F 49 01 62 F1 FE 48 6F 51 "
                    "02 62 F1 FE 48 6F 59 03 62 F1 FE 48 6F 61 04 62 F3 "
                    "7D 48 44 EC 11 62 F3 7D 48 44 C4 00 62 D3 55 48 25 "
                    "02 96 62 F3 75 48 44 EC 11 62 F3 75 48 44 CC 00 62 "
                    "D3 55 48 25 4A 01 96 62 F3 6D 48 44 EC 11 62 F3 6D "
                    "48 44 D4 00 62 D3 55 48 25 52 02 96 62 F3 65 48 44 "
                    "EC 11 62 F3 65 48 44 DC 00 62 D3 55 48 25 5A 03 96 "
                    "49 81 C2 00 01 00 00 49 83 EB 01 0F 85 98 FF FF FF "
                    "62 F1 FE 48 7F 01 62 F1 FE 48 7F 49 01 62 F1 FE 48 "
                    "7F 51 02 62 F1 FE 48 7F 59 03",
                    b.emitVecClmulXorQuadRun(RCX, RDX, R8, false););
        ENCODE_CASE("vec_weighted_byte_sums",
                    "62 F1 7D 48 EF C0 62 F1 75 48 EF C9 4D 89 CB 4D 85 "
                    "DB 0F 84 D1 00 00 00 41 BA 01 00 00 00 62 C2 7D 48 "
                    "7A C2 62 C1 FE 48 6F 08 49 89 D2 62 F1 6D 48 EF D2 "
                    "62 F1 65 48 EF DB 62 F1 5D 48 EF E4 62 F1 55 48 EF "
                    "ED 49 83 FB 02 0F 82 7B 00 00 00 62 C1 FE 48 6F 12 "
                    "62 C1 FE 48 6F 5A 01 62 F1 5D 48 FE E0 62 F1 55 48 "
                    "FE EA 62 B2 6D 40 50 C0 62 B2 65 40 50 D0 62 B2 6D "
                    "40 50 C9 62 B2 65 40 50 D9 49 81 C2 80 00 00 00 49 "
                    "83 EB 02 49 83 FB 02 0F 83 BA FF FF FF 62 F1 5D 48 "
                    "FE E5 62 F1 5D 48 72 F4 07 62 F1 55 48 72 F0 06 62 "
                    "F1 7D 48 FE C2 62 F1 75 48 FE CB 62 F1 75 48 FE CC "
                    "62 F1 75 48 FE CD 4D 85 DB 0F 84 1F 00 00 00 62 C1 "
                    "FE 48 6F 12 62 F1 5D 48 72 F0 06 62 F1 75 48 FE CC "
                    "62 B2 6D 40 50 C9 62 B2 6D 40 50 C0 62 F1 FE 48 7F "
                    "01 62 F1 FE 48 7F 49 01",
                    b.emitVecWeightedByteSums(RCX, RDX, R8, R9););
        ENCODE_CASE("xgetbv", "0F 01 D0", b.emitXGetBv(););
        ENCODE_CASE("vec_aesenc_vex", "C4 E2 69 DC CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecAesEncryptRound, MicroOpBits::B128););
        ENCODE_CASE("vec_aesenclast_vex", "C4 E2 69 DD CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecAesEncryptLastRound, MicroOpBits::B128););
        ENCODE_CASE("vec_aesdec_vex", "C4 E2 69 DE CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecAesDecryptRound, MicroOpBits::B128););
        ENCODE_CASE("vec_aesdeclast_vex", "C4 E2 69 DF CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecAesDecryptLastRound, MicroOpBits::B128););
        ENCODE_CASE("vec_aesimc_vex", "C4 E2 79 DB CB", b.emitVecUnaryRegReg(XMM1, XMM3, MicroOp::VecAesInverseMixColumns, MicroOpBits::B128););
        ENCODE_CASE("vec_test_vex", "C4 E2 79 17 C9", b.emitVecTestReg(XMM1););
        ENCODE_CASE("vec_insert8_vex", "C4 E3 69 20 C8 05", b.emitOpTernaryRegRegRegImm(XMM1, XMM2, RAX, 5, MicroOp::VecInsert8, MicroOpBits::B128););
        ENCODE_CASE("vec_insert16_vex", "C5 E9 C4 C8 03", b.emitOpTernaryRegRegRegImm(XMM1, XMM2, RAX, 3, MicroOp::VecInsert16, MicroOpBits::B128););
        ENCODE_CASE("vec_insert32_vex", "C4 C3 69 22 C9 01", b.emitOpTernaryRegRegRegImm(XMM1, XMM2, R9, 1, MicroOp::VecInsert32, MicroOpBits::B128););
        ENCODE_CASE("vec_insert64_vex", "C4 C3 E9 22 C9 01", b.emitOpTernaryRegRegRegImm(XMM1, XMM2, R9, 1, MicroOp::VecInsert64, MicroOpBits::B128););
        ENCODE_CASE("vec_sadu8_vex", "C5 E9 F6 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecSadU8, MicroOpBits::B128););
        ENCODE_CASE("vec_andnot_vex", "C5 E9 DF CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecAndNot, MicroOpBits::B128););
        ENCODE_CASE("vec_mins16_vex", "C5 E9 EA CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMinS16, MicroOpBits::B128););
        ENCODE_CASE("vec_minu8_vex", "C5 E9 DA CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMinU8, MicroOpBits::B128););
        ENCODE_CASE("vec_maxs16_vex", "C5 E9 EE CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMaxS16, MicroOpBits::B128););
        ENCODE_CASE("vec_maxu8_vex", "C5 E9 DE CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMaxU8, MicroOpBits::B128););
        ENCODE_CASE("vec_cmpeq8_vex", "C5 E9 74 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecCmpEq8, MicroOpBits::B128););
        ENCODE_CASE("vec_cmpeq16_vex", "C5 E9 75 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecCmpEq16, MicroOpBits::B128););
        ENCODE_CASE("vec_cmpeq32_vex", "C5 E9 76 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecCmpEq32, MicroOpBits::B128););
        ENCODE_CASE("vec_cmpgts8_vex", "C5 E9 64 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecCmpGtS8, MicroOpBits::B128););
        ENCODE_CASE("vec_cmpgts16_vex", "C5 E9 65 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecCmpGtS16, MicroOpBits::B128););
        ENCODE_CASE("vec_cmpgts32_vex", "C5 E9 66 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecCmpGtS32, MicroOpBits::B128););
        ENCODE_CASE("vec_packss16_vex", "C5 E9 63 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecPackSS16, MicroOpBits::B128););
        ENCODE_CASE("vec_packss32_vex", "C5 E9 6B CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecPackSS32, MicroOpBits::B128););
        ENCODE_CASE("vec_packus16_vex", "C5 E9 67 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecPackUS16, MicroOpBits::B128););
        ENCODE_CASE("vec_unpacklo8_vex", "C5 E9 60 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecUnpackLo8, MicroOpBits::B128););
        ENCODE_CASE("vec_unpacklo16_vex", "C5 E9 61 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecUnpackLo16, MicroOpBits::B128););
        ENCODE_CASE("vec_unpacklo32_vex", "C5 E9 62 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecUnpackLo32, MicroOpBits::B128););
        ENCODE_CASE("vec_unpacklo64_vex", "C5 E9 6C CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecUnpackLo64, MicroOpBits::B128););
        ENCODE_CASE("vec_unpackhi8_vex", "C5 E9 68 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecUnpackHi8, MicroOpBits::B128););
        ENCODE_CASE("vec_unpackhi16_vex", "C5 E9 69 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecUnpackHi16, MicroOpBits::B128););
        ENCODE_CASE("vec_unpackhi32_vex", "C5 E9 6A CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecUnpackHi32, MicroOpBits::B128););
        ENCODE_CASE("vec_unpackhi64_vex", "C5 E9 6D CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecUnpackHi64, MicroOpBits::B128););

        // 0F38 map, 66 prefix: always the three-byte VEX form.
        ENCODE_CASE("vec_mul32_vex", "C4 E2 69 40 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMul32, MicroOpBits::B128););
        ENCODE_CASE("vec_mins8_vex", "C4 E2 69 38 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMinS8, MicroOpBits::B128););
        ENCODE_CASE("vec_mins32_vex", "C4 E2 69 39 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMinS32, MicroOpBits::B128););
        ENCODE_CASE("vec_minu16_vex", "C4 E2 69 3A CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMinU16, MicroOpBits::B128););
        ENCODE_CASE("vec_minu32_vex", "C4 E2 69 3B CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMinU32, MicroOpBits::B128););
        ENCODE_CASE("vec_maxs8_vex", "C4 E2 69 3C CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMaxS8, MicroOpBits::B128););
        ENCODE_CASE("vec_maxs32_vex", "C4 E2 69 3D CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMaxS32, MicroOpBits::B128););
        ENCODE_CASE("vec_maxu16_vex", "C4 E2 69 3E CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMaxU16, MicroOpBits::B128););
        ENCODE_CASE("vec_maxu32_vex", "C4 E2 69 3F CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMaxU32, MicroOpBits::B128););
        ENCODE_CASE("vec_cmpeq64_vex", "C4 E2 69 29 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecCmpEq64, MicroOpBits::B128););
        ENCODE_CASE("vec_cmpgts64_vex", "C4 E2 69 37 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecCmpGtS64, MicroOpBits::B128););
        ENCODE_CASE("vec_packus32_vex", "C4 E2 69 2B CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecPackUS32, MicroOpBits::B128););
        ENCODE_CASE("vec_permb_vex", "C4 E2 69 00 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecPermB, MicroOpBits::B128););
        // vpblendvb: the destination repeats in vvvv, the mask rides in the immediate's high nibble.
        ENCODE_CASE("vec_blendvb_vex", "C4 E3 71 4C CA 30", b.emitOpTernaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecBlendVB, MicroOpBits::B128););
        ENCODE_CASE("vec_blendvb_vex_ext", "C4 43 31 4C CA 30", b.emitOpTernaryRegRegReg(XMM9, XMM10, XMM3, MicroOp::VecBlendVB, MicroOpBits::B128););
        // Extended registers across the three positions of the 0F38 shape.
        ENCODE_CASE("vec_mins8_vex_ext_dst", "C4 62 69 38 CB", b.emitOpBinaryRegRegReg(XMM9, XMM2, XMM3, MicroOp::VecMinS8, MicroOpBits::B128););
        ENCODE_CASE("vec_mins8_vex_ext_src1", "C4 E2 31 38 CB", b.emitOpBinaryRegRegReg(XMM1, XMM9, XMM3, MicroOp::VecMinS8, MicroOpBits::B128););
        ENCODE_CASE("vec_mins8_vex_ext_src2", "C4 C2 69 38 C9", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM9, MicroOp::VecMinS8, MicroOpBits::B128););

        // Packed float arithmetic: ps has no mandatory prefix, pd has 66.
        ENCODE_CASE("vec_addf32_vex", "C5 E8 58 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecAddF32, MicroOpBits::B128););
        ENCODE_CASE("vec_subf32_vex", "C5 E8 5C CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecSubF32, MicroOpBits::B128););
        ENCODE_CASE("vec_mulf32_vex", "C5 E8 59 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMulF32, MicroOpBits::B128););
        ENCODE_CASE("vec_divf32_vex", "C5 E8 5E CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecDivF32, MicroOpBits::B128););
        ENCODE_CASE("vec_minf32_vex", "C5 E8 5D CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMinF32, MicroOpBits::B128););
        ENCODE_CASE("vec_maxf32_vex", "C5 E8 5F CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMaxF32, MicroOpBits::B128););
        ENCODE_CASE("vec_addf64_vex", "C5 E9 58 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecAddF64, MicroOpBits::B128););
        ENCODE_CASE("vec_subf64_vex", "C5 E9 5C CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecSubF64, MicroOpBits::B128););
        ENCODE_CASE("vec_mulf64_vex", "C5 E9 59 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMulF64, MicroOpBits::B128););
        ENCODE_CASE("vec_divf64_vex", "C5 E9 5E CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecDivF64, MicroOpBits::B128););
        ENCODE_CASE("vec_minf64_vex", "C5 E9 5D CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMinF64, MicroOpBits::B128););
        ENCODE_CASE("vec_maxf64_vex", "C5 E9 5F CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecMaxF64, MicroOpBits::B128););
        ENCODE_CASE("vec_addf32_vex_ext_src2", "C4 C1 68 58 C9", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM9, MicroOp::VecAddF32, MicroOpBits::B128););

        // Packed unary forms: vvvv is unused, so it reads as 1111.
        ENCODE_CASE("vec_abss8", "C4 E2 79 1C CA", b.emitVecUnaryRegReg(XMM1, XMM2, MicroOp::VecAbsS8, MicroOpBits::B128););
        ENCODE_CASE("vec_abss16", "C4 E2 79 1D CA", b.emitVecUnaryRegReg(XMM1, XMM2, MicroOp::VecAbsS16, MicroOpBits::B128););
        ENCODE_CASE("vec_abss32", "C4 E2 79 1E CA", b.emitVecUnaryRegReg(XMM1, XMM2, MicroOp::VecAbsS32, MicroOpBits::B128););
        ENCODE_CASE("vec_widenlos8", "C4 E2 79 20 CA", b.emitVecUnaryRegReg(XMM1, XMM2, MicroOp::VecWidenLoS8, MicroOpBits::B128););
        ENCODE_CASE("vec_widenlos16", "C4 E2 79 23 CA", b.emitVecUnaryRegReg(XMM1, XMM2, MicroOp::VecWidenLoS16, MicroOpBits::B128););
        ENCODE_CASE("vec_widenlos32", "C4 E2 79 25 CA", b.emitVecUnaryRegReg(XMM1, XMM2, MicroOp::VecWidenLoS32, MicroOpBits::B128););
        ENCODE_CASE("vec_widenlou8", "C4 E2 79 30 CA", b.emitVecUnaryRegReg(XMM1, XMM2, MicroOp::VecWidenLoU8, MicroOpBits::B128););
        ENCODE_CASE("vec_widenlou16", "C4 E2 79 33 CA", b.emitVecUnaryRegReg(XMM1, XMM2, MicroOp::VecWidenLoU16, MicroOpBits::B128););
        ENCODE_CASE("vec_widenlou32", "C4 E2 79 35 CA", b.emitVecUnaryRegReg(XMM1, XMM2, MicroOp::VecWidenLoU32, MicroOpBits::B128););
        ENCODE_CASE("vec_widenlou8to32_256", "C4 E2 7D 31 CA", b.emitVecUnaryRegReg(XMM1, XMM2, MicroOp::VecWidenLoU8To32, MicroOpBits::B256););
        ENCODE_CASE("vec_widenlos8to32", "C4 E2 79 21 CA", b.emitVecUnaryRegReg(XMM1, XMM2, MicroOp::VecWidenLoS8To32, MicroOpBits::B128););
        ENCODE_CASE("vec_widenlou8_ext_dst", "C4 62 79 30 CA", b.emitVecUnaryRegReg(XMM9, XMM2, MicroOp::VecWidenLoU8, MicroOpBits::B128););
        ENCODE_CASE("vec_widenlou8_ext_src", "C4 C2 79 30 C9", b.emitVecUnaryRegReg(XMM1, XMM9, MicroOp::VecWidenLoU8, MicroOpBits::B128););
        ENCODE_CASE("vec_permute32_256", "C4 42 2D 36 CB", b.emitOpBinaryRegRegReg(XMM9, XMM10, XMM11, MicroOp::VecPermute32, MicroOpBits::B256););
        ENCODE_CASE("vec_sqrtf32", "C5 F8 51 CA", b.emitVecUnaryRegReg(XMM1, XMM2, MicroOp::VecSqrtF32, MicroOpBits::B128););
        ENCODE_CASE("vec_sqrtf64", "C5 F9 51 CA", b.emitVecUnaryRegReg(XMM1, XMM2, MicroOp::VecSqrtF64, MicroOpBits::B128););
        ENCODE_CASE("vec_truncf32tos32", "C5 FA 5B CA", b.emitVecUnaryRegReg(XMM1, XMM2, MicroOp::VecTruncF32ToS32, MicroOpBits::B128););
        ENCODE_CASE("vec_converts32tof32", "C5 F8 5B CA", b.emitVecUnaryRegReg(XMM1, XMM2, MicroOp::VecConvertS32ToF32, MicroOpBits::B128););
        ENCODE_CASE("vec_movemaskb", "C5 F9 D7 C2", b.emitVecUnaryRegReg(RAX, XMM2, MicroOp::VecMoveMaskB, MicroOpBits::B128););
        ENCODE_CASE("vec_movemaskb_ext_dst", "C5 79 D7 D2", b.emitVecUnaryRegReg(R10, XMM2, MicroOp::VecMoveMaskB, MicroOpBits::B128););
        ENCODE_CASE("vec_movemaskf32", "C5 F8 50 C2", b.emitVecUnaryRegReg(RAX, XMM2, MicroOp::VecMoveMaskF32, MicroOpBits::B128););
        ENCODE_CASE("vec_movemaskf64", "C5 F9 50 C2", b.emitVecUnaryRegReg(RAX, XMM2, MicroOp::VecMoveMaskF64, MicroOpBits::B128););

        // The shift-by-immediate group: opcode extension in ModRM.reg, so the
        // destination rides in vvvv and the source in r/m.
        ENCODE_CASE("vec_shl16_vex", "C5 F1 71 F2 03", b.emitOpBinaryRegRegImm(XMM1, XMM2, ApInt(3, 8), MicroOp::VecShiftLeft16, MicroOpBits::B128););
        ENCODE_CASE("vec_shr16_vex", "C5 F1 71 D2 03", b.emitOpBinaryRegRegImm(XMM1, XMM2, ApInt(3, 8), MicroOp::VecShiftRight16, MicroOpBits::B128););
        ENCODE_CASE("vec_sar16_vex", "C5 F1 71 E2 03", b.emitOpBinaryRegRegImm(XMM1, XMM2, ApInt(3, 8), MicroOp::VecShiftRightA16, MicroOpBits::B128););
        ENCODE_CASE("vec_sar32_vex", "C5 F1 72 E2 05", b.emitOpBinaryRegRegImm(XMM1, XMM2, ApInt(5, 8), MicroOp::VecShiftRightA32, MicroOpBits::B128););
        ENCODE_CASE("vec_shl64_vex", "C5 F1 73 F2 07", b.emitOpBinaryRegRegImm(XMM1, XMM2, ApInt(7, 8), MicroOp::VecShiftLeft64, MicroOpBits::B128););
        ENCODE_CASE("vec_shr64_vex", "C5 F1 73 D2 07", b.emitOpBinaryRegRegImm(XMM1, XMM2, ApInt(7, 8), MicroOp::VecShiftRight64, MicroOpBits::B128););
        ENCODE_CASE("vec_shlbytes_vex", "C5 F1 73 FA 08", b.emitOpBinaryRegRegImm(XMM1, XMM2, ApInt(8, 8), MicroOp::VecShiftLeftBytes, MicroOpBits::B128););
        ENCODE_CASE("vec_shrbytes_vex", "C5 F1 73 DA 08", b.emitOpBinaryRegRegImm(XMM1, XMM2, ApInt(8, 8), MicroOp::VecShiftRightBytes, MicroOpBits::B128););
        ENCODE_CASE("vec_sar16_vex_ext_dst", "C5 B1 71 E2 03", b.emitOpBinaryRegRegImm(XMM9, XMM2, ApInt(3, 8), MicroOp::VecShiftRightA16, MicroOpBits::B128););

        // Rounds: plain destination-in-reg shape on the 0F3A map.
        ENCODE_CASE("vec_roundf32_floor", "C4 E3 79 08 CA 09", b.emitOpBinaryRegRegImm(XMM1, XMM2, ApInt(9, 8), MicroOp::VecRoundF32, MicroOpBits::B128););
        ENCODE_CASE("vec_roundf64_ceil", "C4 E3 79 09 CA 0A", b.emitOpBinaryRegRegImm(XMM1, XMM2, ApInt(10, 8), MicroOp::VecRoundF64, MicroOpBits::B128););

        // Packed float compares: predicate in the immediate.
        ENCODE_CASE("vec_cmpf32_lt", "C5 E8 C2 CB 01", b.emitOpTernaryRegRegRegImm(XMM1, XMM2, XMM3, 1, MicroOp::VecCmpF32, MicroOpBits::B128););
        ENCODE_CASE("vec_cmpf64_le", "C5 E9 C2 CB 02", b.emitOpTernaryRegRegRegImm(XMM1, XMM2, XMM3, 2, MicroOp::VecCmpF64, MicroOpBits::B128););

        // Variable shifts: every lane shifts by the low 64 bits of src2.
        ENCODE_CASE("vec_shlv16_vex", "C5 E9 F1 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecShiftLeftV16, MicroOpBits::B128););
        ENCODE_CASE("vec_shlv32_vex", "C5 E9 F2 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecShiftLeftV32, MicroOpBits::B128););
        ENCODE_CASE("vec_shlv64_vex", "C5 E9 F3 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecShiftLeftV64, MicroOpBits::B128););
        ENCODE_CASE("vec_shrv16_vex", "C5 E9 D1 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecShiftRightV16, MicroOpBits::B128););
        ENCODE_CASE("vec_shrv32_vex", "C5 E9 D2 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecShiftRightV32, MicroOpBits::B128););
        ENCODE_CASE("vec_shrv64_vex", "C5 E9 D3 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecShiftRightV64, MicroOpBits::B128););
        ENCODE_CASE("vec_shr_each64_vex", "C4 E2 E9 45 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecShiftRightEach64, MicroOpBits::B128););
        ENCODE_CASE("vec_shr_each64_vex_ymm", "C4 E2 ED 45 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecShiftRightEach64, MicroOpBits::B256););
        ENCODE_CASE("vec_sarv16_vex", "C5 E9 E1 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecShiftRightAV16, MicroOpBits::B128););
        ENCODE_CASE("vec_sarv32_vex", "C5 E9 E2 CB", b.emitOpBinaryRegRegReg(XMM1, XMM2, XMM3, MicroOp::VecShiftRightAV32, MicroOpBits::B128););
        return Result::Continue;
    }

    Result runCase(TaskContext& ctx, Result (*buildFn)(const RunCaseFn&))
    {
        // These byte goldens include isolated stack operations and indirect jumps, not
        // complete functions whose control flow can carry Linux unwind information.
        CommandLine command = ctx.cmdLine();
        command.targetOs    = Runtime::TargetOs::Windows;
        CompilerInstance compiler(ctx.global(), command);
        TaskContext      targetContext(compiler);
        SWC_RESULT(compiler.setupSema(targetContext));
        const RunCaseFn runOneCase = EncoderRunCase{.ctx = &targetContext};
        return buildFn(runOneCase);
    }

    Result runUnwindCase(TaskContext& ctx, const BuilderCaseFn& fn, std::span<const uint8_t> expectedUnwindBytes)
    {
        // The expected bytes are Windows UNWIND_INFO, independently of the test host.
        CommandLine command = ctx.cmdLine();
        command.targetOs    = Runtime::TargetOs::Windows;
        CompilerInstance compiler(ctx.global(), command);
        TaskContext      targetContext(compiler);
        SWC_RESULT(compiler.setupSema(targetContext));
        X64Encoder   encoder(targetContext);
        MicroBuilder builder(targetContext);
        fn(builder);

        MicroRegisterAllocationPass   regAllocPass;
        MicroLegalizePass             legalizePass;
        MicroPrologEpilogSanitizePass prologEpilogSanitizePass;
        MicroEmitPass                 encodePass;
        MicroPassManager              passes;
        passes.addStartPass(regAllocPass);
        passes.addStartPass(legalizePass);
        passes.addStartPass(regAllocPass);
        passes.addStartPass(prologEpilogSanitizePass);
        passes.addStartPass(encodePass);

        MicroPassContext passCtx;
        SWC_RESULT(builder.runPasses(passes, &encoder, passCtx));

        ByteArray unwindInfo;
        encoder.buildUnwindInfo(unwindInfo);
        if (unwindInfo.size() != expectedUnwindBytes.size())
            return Result::Error;

        for (size_t i = 0; i < unwindInfo.size(); ++i)
        {
            if (static_cast<uint8_t>(unwindInfo[i]) != expectedUnwindBytes[i])
                return Result::Error;
        }

        return Result::Continue;
    }

    Result buildAvxUpperState(const RunCaseFn& runCase)
    {
        // Every floating path uses VEX, including spilled and indexed operands.
        ENCODE_CASE("scalar_copy_extended", "C4 41 33 10 CA", b.emitLoadRegReg(XMM9, XMM10, MicroOpBits::B64););
        ENCODE_CASE("integer_to_xmm64", "C4 41 F9 6E CA", b.emitLoadRegReg(XMM9, R10, MicroOpBits::B64););
        ENCODE_CASE("xmm_to_integer64", "C4 41 F9 7E CA", b.emitLoadRegReg(R10, XMM9, MicroOpBits::B64););
        ENCODE_CASE("vector_load_extended", "C4 41 7A 6F 4D 10", b.emitLoadVecRegMem(XMM9, R13, 16, MicroOpBits::B128););
        ENCODE_CASE("vector_store_extended", "C4 41 7A 7F 4D 10", b.emitStoreVecMemReg(R13, 16, XMM9, MicroOpBits::B128););
        ENCODE_CASE("indexed_vector_load", "C4 01 7A 6F 4C 95 20", b.emitLoadAmcRegMem(XMM9, MicroOpBits::B128, R13, R10, 4, 32, MicroOpBits::B64););
        ENCODE_CASE("indexed_vector_store", "C4 01 7A 7F 4C 95 20", b.emitLoadAmcMemReg(R13, R10, 4, 32, MicroOpBits::B64, XMM9, MicroOpBits::B128););
        ENCODE_CASE("indexed_float32_load", "C4 21 79 6E 4C 95 00", b.emitLoadAmcRegMem(XMM9, MicroOpBits::B32, RBP, R10, 4, 0, MicroOpBits::B64););
        ENCODE_CASE("indexed_float32_store", "C4 21 79 7E 4C 95 00", b.emitLoadAmcMemReg(RBP, R10, 4, 0, MicroOpBits::B64, XMM9, MicroOpBits::B32););
        ENCODE_CASE("indexed_compare", "C4 01 79 2F 4C D5 F8",
                    b.emitLoadAmcRegMem(XMM9, MicroOpBits::B64, R13, R10, 8, 0xFFFFFFFFFFFFFFF8, MicroOpBits::B64);
                    auto* compare        = b.instructions().ptr(b.instructions().lastInstructionRef());
                    compare->op          = MicroInstrOpcode::CmpRegAmc;
                    compare->numOperands = 7;);
        ENCODE_CASE("indexed_compare_single", "C5 78 2F 0C 91",
                    b.emitLoadAmcRegMem(XMM9, MicroOpBits::B32, RCX, RDX, 4, 0, MicroOpBits::B64);
                    auto* compare        = b.instructions().ptr(b.instructions().lastInstructionRef());
                    compare->op          = MicroInstrOpcode::CmpRegAmc;
                    compare->numOperands = 7;);
        ENCODE_CASE("indexed_float64_load_without_base", "C4 21 7A 7E 0C D5 20 00 00 00", b.emitLoadAmcRegMem(XMM9, MicroOpBits::B64, MicroReg::noBase(), R10, 8, 32, MicroOpBits::B64););
        ENCODE_CASE("rip_float_store", "C5 7B 11 0D 00 00 00 00", b.emitLoadMemReg(MicroReg::instructionPointer(), 0, XMM9, MicroOpBits::B64); emitRipConstantRelocation(b););
        ENCODE_CASE("float_conversion_extended", "C4 41 33 5A CA", b.emitOpBinaryRegReg(XMM9, XMM10, MicroOp::ConvertFloatToFloat, MicroOpBits::B64););

        // A function writing 256 bits clears the upper state before it returns and before any
        // call that may leave Swag code; 128-bit-only code and direct Swag calls stay as they are.
        ENCODE_CASE("wide_cleans_before_ret", "C4 E2 F5 B8 C2 C5 F8 77 C3",
                    b.emitOpTernaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::VecAddProductF64, MicroOpBits::B256);
                    b.emitRet(););
        ENCODE_CASE("wide_cleans_before_indirect_call", "C4 E2 F5 B8 C2 C5 F8 77 FF D0 C5 F8 77 C3",
                    b.emitOpTernaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::VecAddProductF64, MicroOpBits::B256);
                    b.emitCallReg(RAX, CallConvKind::C);
                    b.emitRet(););
        ENCODE_CASE("narrow_keeps_ret", "C4 E2 F1 B8 C2 C3",
                    b.emitOpTernaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::VecAddProductF64, MicroOpBits::B128);
                    b.emitRet(););
        ENCODE_CASE("narrow_keeps_indirect_call", "C4 E2 F1 B8 C2 FF D0 C3",
                    b.emitOpTernaryRegRegReg(XMM0, XMM1, XMM2, MicroOp::VecAddProductF64, MicroOpBits::B128);
                    b.emitCallReg(RAX, CallConvKind::C);
                    b.emitRet(););
        return Result::Continue;
    }

#undef ENCODE_CASE
}

SWC_TEST_BEGIN(EncodeX64_AvxUpperState)
{
    SWC_RESULT(runCase(ctx, buildAvxUpperState));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_Flow)
{
    SWC_RESULT(runCase(ctx, buildFlow));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_Load)
{
    SWC_RESULT(runCase(ctx, buildLoad));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_CmpAndCond)
{
    SWC_RESULT(runCase(ctx, buildCmpAndCond));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_VecPackedOps)
{
    SWC_RESULT(runCase(ctx, buildVecPackedOps));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_LegalizeLargeCmpRegImmPreservesLhs)
{
    X64Encoder   encoder(ctx);
    MicroBuilder builder(ctx);
    builder.emitCmpRegImm(R12, ApInt(0x7FFFFFFFFFFFFFFF, 64), MicroOpBits::B64);
    builder.emitRet();

    SWC_RESULT(Backend::Unittest::runEncodePipeline(builder, encoder));
    SWC_RESULT(Backend::Unittest::assertNoVirtualRegs(builder));

    bool hasLargeImmLoad = false;
    bool hasRewrittenCmp = false;
    for (const MicroInstr& inst : builder.instructions().view())
    {
        const MicroInstrOperand* ops = inst.ops(builder.operands());
        if (inst.op == MicroInstrOpcode::LoadRegImm &&
            ops &&
            ops[1].opBits == MicroOpBits::B64 &&
            ops[2].valueU64 == 0x7FFFFFFFFFFFFFFFull)
        {
            hasLargeImmLoad = true;
        }

        if (inst.op == MicroInstrOpcode::CmpRegReg &&
            ops &&
            ops[0].reg == R12 &&
            ops[2].opBits == MicroOpBits::B64 &&
            ops[1].reg.isInt() &&
            ops[1].reg != R12)
        {
            hasRewrittenCmp = true;
        }

        if (inst.op == MicroInstrOpcode::CmpRegImm &&
            ops &&
            ops[1].opBits == MicroOpBits::B64 &&
            ops[2].valueU64 == 0x7FFFFFFFFFFFFFFFull)
        {
            return Result::Error;
        }
    }

    if (!hasLargeImmLoad || !hasRewrittenCmp)
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_UnaryOps)
{
    SWC_RESULT(runCase(ctx, buildUnaryOps));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_BinaryRegRegOps)
{
    SWC_RESULT(runCase(ctx, buildBinaryRegRegOps));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_BinaryRegMemOps)
{
    SWC_RESULT(runCase(ctx, buildBinaryRegMemOps));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_BinaryMemRegOps)
{
    SWC_RESULT(runCase(ctx, buildBinaryMemRegOps));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_BinaryImmOps)
{
    SWC_RESULT(runCase(ctx, buildBinaryImmOps));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_TernaryAndConvert)
{
    SWC_RESULT(runCase(ctx, buildTernaryAndConvert));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_XGetBvTracksImplicitRegisters)
{
    MicroBuilder builder(ctx);
    builder.emitXGetBv();

    X64Encoder  encoder(ctx);
    const auto* inst   = builder.instructions().ptr(builder.instructions().lastInstructionRef());
    const auto  useDef = inst->collectUseDef(builder.operands(), &encoder);
    if (useDef.uses.size() != 1 || useDef.uses[0] != RCX ||
        useDef.defs.size() != 2 ||
        std::ranges::find(useDef.defs, RAX) == useDef.defs.end() ||
        std::ranges::find(useDef.defs, RDX) == useDef.defs.end())
        return Result::Error;
    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_UnwindFromMicro)
{
    // push rbp; push r12; sub 0x20; then the frame pointer is established as `mov rbp, rsp` after the
    // stack is shaped, so rbp == final stack pointer and a valid UWOP_SET_FPREG with FrameOffset 0 is
    // encoded for any frame size (FrameRegister rbp, offset 0).
    //   ver/flags=01, prologSize=0A, codeCount=04, frameReg=rbp|offset0=0x05
    //   SET_FPREG @0xA, ALLOC_SMALL 0x20 @7, PUSH_NONVOL r12 @3, PUSH_NONVOL rbp @1
    constexpr std::array<uint8_t, 12> expected = {
        0x01,
        0x0A,
        0x04,
        0x05,
        0x0A,
        0x03,
        0x07,
        0x32,
        0x03,
        0xC0,
        0x01,
        0x50,
    };

    SWC_RESULT(runUnwindCase(ctx, [](MicroBuilder& b) {
        b.emitPush(RBP);
        b.emitLoadRegReg(RBP, RSP, MicroOpBits::B64);
        b.emitPush(R12);
        b.emitOpBinaryRegImm(RSP, ApInt(0x20, 64), MicroOp::Subtract, MicroOpBits::B64);
        b.emitNop();
        b.emitRet(); }, expected));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_UnwindFramePointerSetupAfterStackShape)
{
    // push rbp; push r15; sub 0x20; then `mov rbp, rsp` after the stack is shaped, so rbp == final
    // stack pointer and UWOP_SET_FPREG FrameOffset 0 is encoded (valid for any frame size).
    //   ver/flags=01, prologSize=0A, codeCount=04, frameReg=rbp|offset0=0x05
    //   SET_FPREG @0xA, ALLOC_SMALL 0x20 @7, PUSH_NONVOL r15 @3, PUSH_NONVOL rbp @1
    constexpr std::array<uint8_t, 12> expected = {
        0x01,
        0x0A,
        0x04,
        0x05,
        0x0A,
        0x03,
        0x07,
        0x32,
        0x03,
        0xF0,
        0x01,
        0x50,
    };

    SWC_RESULT(runUnwindCase(ctx, [](MicroBuilder& b) {
        b.emitPush(RBP);
        b.emitLoadRegReg(RBP, RSP, MicroOpBits::B64);
        b.emitPush(R15);
        b.emitOpBinaryRegImm(RSP, ApInt(0x20, 64), MicroOp::Subtract, MicroOpBits::B64);
        b.emitRet(); }, expected));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_UnwindStopsBeforeStackStoreBody)
{
    // push rbp; sub 0x20; then the frame pointer is established as `mov rbp, rsp` (rbp == final stack
    // pointer) before the body store, so a valid UWOP_SET_FPREG with FrameOffset 0 is emitted, and the
    // body `mov [rsp+0x40], r12` ends the prologue.
    //   ver/flags=01, prologSize=08, codeCount=03, frameReg=rbp|offset0=0x05
    //   SET_FPREG @8, ALLOC_SMALL 0x20 @5, PUSH_NONVOL rbp @1, padding
    constexpr std::array<uint8_t, 12> expected = {
        0x01,
        0x08,
        0x03,
        0x05,
        0x08,
        0x03,
        0x05,
        0x32,
        0x01,
        0x50,
        0x00,
        0x00,
    };

    SWC_RESULT(runUnwindCase(ctx, [](MicroBuilder& b) {
        b.emitPush(RBP);
        b.emitLoadRegReg(RBP, RSP, MicroOpBits::B64);
        b.emitOpBinaryRegImm(RSP, ApInt(0x20, 64), MicroOp::Subtract, MicroOpBits::B64);
        b.emitLoadMemReg(RSP, 0x40, R12, MicroOpBits::B64);
        b.emitRet(); }, expected));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_UnwindUpdatesFramePointerWhenAssignedTwice)
{
    // Two `mov rbp, rsp` setups collapse into a single canonical `mov rbp, rsp` placed after the
    // `sub 0x20` (rbp == final stack pointer), so a valid UWOP_SET_FPREG with FrameOffset 0 is emitted.
    //   ver/flags=01, prologSize=08, codeCount=03, frameReg=rbp|offset0=0x05
    //   SET_FPREG @8, ALLOC_SMALL 0x20 @5, PUSH_NONVOL rbp @1, padding
    constexpr std::array<uint8_t, 12> expected = {
        0x01,
        0x08,
        0x03,
        0x05,
        0x08,
        0x03,
        0x05,
        0x32,
        0x01,
        0x50,
        0x00,
        0x00,
    };

    SWC_RESULT(runUnwindCase(ctx, [](MicroBuilder& b) {
        b.emitPush(RBP);
        b.emitLoadRegReg(RBP, RSP, MicroOpBits::B64);
        b.emitOpBinaryRegImm(RSP, ApInt(0x20, 64), MicroOp::Subtract, MicroOpBits::B64);
        b.emitLoadRegReg(RBP, RSP, MicroOpBits::B64);
        b.emitRet(); }, expected));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_UnwindLocalStackBaseIsNotAFrameRegister)
{
    // A function without a frame pointer still takes a local stack base into a
    // callee-saved register, and then moves that register where its layout wants
    // it. Recording that copy as the unwind frame register would tell the
    // unwinder to derive the stack pointer from a register the body has since
    // changed. Only the calling convention's frame register may be recorded, so
    // this prologue ends at the allocation and carries no frame register at all.
    //   ver/flags=01, prologSize=05, codeCount=02, frameReg=none=0x00
    //   ALLOC_SMALL 0x20 @5, PUSH_NONVOL rbx @1
    constexpr std::array<uint8_t, 8> expected = {
        0x01,
        0x05,
        0x02,
        0x00,
        0x05,
        0x32,
        0x01,
        0x30,
    };

    SWC_RESULT(runUnwindCase(ctx, [](MicroBuilder& b) {
        b.emitPush(RBX);
        b.emitOpBinaryRegImm(RSP, ApInt(0x20, 64), MicroOp::Subtract, MicroOpBits::B64);
        b.emitLoadRegReg(RBX, RSP, MicroOpBits::B64);
        b.emitOpBinaryRegImm(RBX, ApInt(0x10, 64), MicroOp::Add, MicroOpBits::B64);
        b.emitRet(); }, expected));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_UnwindStopsAfterBodyStart)
{
    constexpr std::array<uint8_t, 0> expected = {};

    SWC_RESULT(runUnwindCase(ctx, [](MicroBuilder& b) {
        b.emitNop();
        b.emitPush(R12);
        b.emitRet(); }, expected));
}
SWC_TEST_END()

SWC_TEST_BEGIN(EncodeX64_UnwindSlotWidthsAndPadding)
{
    struct TestCase
    {
        uint32_t                stackSize;
        std::array<uint8_t, 12> expected;
        uint32_t                byteCount;
    };
    const TestCase cases[] = {
        {8, {1, 7, 1, 0, 7, 0x02, 0, 0}, 8},
        {128, {1, 7, 1, 0, 7, 0xF2, 0, 0}, 8},
        {136, {1, 7, 2, 0, 7, 0x01, 17, 0}, 8},
        {524280, {1, 7, 2, 0, 7, 0x01, 0xFF, 0xFF}, 8},
        {524288, {1, 7, 3, 0, 7, 0x11, 0, 0, 8, 0, 0, 0}, 12},
        {17, {1, 7, 3, 0, 7, 0x11, 17, 0, 0, 0, 0, 0}, 12},
    };

    X64UnwindWindows unwind;
    ByteArray        bytes;
    const auto       matches = [&](std::span<const uint8_t> expected) {
        if (bytes.size() != expected.size())
            return false;
        for (size_t i = 0; i < expected.size(); ++i)
            if (static_cast<uint8_t>(bytes[i]) != expected[i])
                return false;
        return true;
    };

    // The tracker receives explicit encoded offsets here, isolating the
    // unwind record's one-, two- and three-slot forms from instruction layout.
    for (const TestCase& testCase : cases)
    {
        unwind.reset();
        MicroBuilder builder(ctx);
        builder.emitOpBinaryRegImm(RSP, ApInt(testCase.stackSize, 64), MicroOp::Subtract, MicroOpBits::B64);
        const MicroInstr& inst = *builder.instructions().ptr(builder.instructions().lastInstructionRef());
        unwind.onInstructionEncoded(inst, inst.ops(builder.operands()), 0, 7);
        bytes.assign(40, std::byte{0xCC});
        unwind.buildInfo(bytes, 8);
        if (!matches(std::span(testCase.expected).first(testCase.byteCount)))
            return Result::Error;
    }

    unwind.reset();
    MicroBuilder builder(ctx);
    builder.emitOpBinaryRegImm(RSP, ApInt(32, 64), MicroOp::Subtract, MicroOpBits::B64);
    const MicroInstr& allocation = *builder.instructions().ptr(builder.instructions().lastInstructionRef());
    unwind.onInstructionEncoded(allocation, allocation.ops(builder.operands()), 0, 7);
    builder.emitLoadMemReg(RSP, 16, MicroReg::floatReg(6), MicroOpBits::B128);
    const MicroInstr& save = *builder.instructions().ptr(builder.instructions().lastInstructionRef());
    unwind.onInstructionEncoded(save, save.ops(builder.operands()), 7, 12);
    bytes.assign(40, std::byte{0xCC});
    unwind.buildInfo(bytes, 13);
    constexpr std::array<uint8_t, 12> expectedSave = {1, 12, 3, 0, 12, 0x68, 1, 0, 7, 0x32, 0, 0};
    if (!matches(expectedSave))
        return Result::Error;

    // A reused output must also lose the previous record for a leaf function.
    unwind.reset();
    unwind.buildInfo(bytes, 1);
    if (!bytes.empty())
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Encoder_AlignedCallsPreserveStackArgumentsAndRegisters)
{
    const CallConv&    conv     = CallConv::get(CallConvKind::C);
    const MicroReg     data     = conv.intArgRegs[0];
    const MicroReg     integer  = conv.intArgRegs[1];
    constexpr uint64_t K_FIRST  = 0x123456789ABCDEF0;
    constexpr uint64_t K_LAST   = 0xFEDCBA9876543210;
    constexpr uint64_t K_RESULT = 0x43216789;
    const uint32_t     copySize = conv.stackShadowSpace + 40;
    JITMemoryManager   manager;

    for (const uint32_t alignment : {32u, 64u, 128u})
    {
        MicroBuilder callee(ctx);
        callee.emitLoadMemReg(data, 7 * sizeof(uint64_t), RAX, MicroOpBits::B64);
        callee.emitLoadRegReg(RAX, RSP, MicroOpBits::B64);
        callee.emitOpBinaryRegImm(RAX, ApInt(8, 64), MicroOp::Add, MicroOpBits::B64);
        callee.emitOpBinaryRegImm(RAX, ApInt(alignment - 1, 64), MicroOp::And, MicroOpBits::B64);
        callee.emitLoadMemReg(data, 0, RAX, MicroOpBits::B64);
        callee.emitLoadRegMem(RAX, RSP, conv.stackShadowSpace + 8, MicroOpBits::B64);
        callee.emitLoadMemReg(data, 8, RAX, MicroOpBits::B64);
        callee.emitLoadRegMem(RAX, RSP, conv.stackShadowSpace + 40, MicroOpBits::B64);
        callee.emitLoadMemReg(data, 16, RAX, MicroOpBits::B64);
        callee.emitLoadMemReg(data, 5 * sizeof(uint64_t), integer, MicroOpBits::B64);
        callee.emitLoadMemReg(data, 6 * sizeof(uint64_t), XMM0, MicroOpBits::B64);
        callee.emitLoadRegImm(RAX, ApInt(K_RESULT, 64), MicroOpBits::B64);
        callee.emitRet();
        X64Encoder calleeEncoder(ctx);
        SWC_RESULT(Backend::Unittest::runMicroPass<MicroEmitPass>(callee, &calleeEncoder, CallConvKind::C));
        ByteArray calleeBytes;
        calleeBytes.resize(calleeEncoder.size());
        calleeEncoder.copyTo(calleeBytes);
        JITMemory calleeMemory;
        manager.allocateAndCopy(calleeMemory, calleeBytes.span());

        // Every possible incoming eightbyte residue is covered, including overlapping copies
        // and an already aligned stack. Both scratch registers can initially hold the target.
        for (uint32_t padding = 0; padding < alignment; padding += 8)
        {
            for (const MicroReg target : {R10, R11})
            {
                const uint32_t reservation = copySize + AlignedCallStack::K_SAVE_SIZE + padding;
                MicroBuilder   caller(ctx);
                caller.emitPush(RBP);
                caller.emitLoadRegReg(RBP, RSP, MicroOpBits::B64);
                caller.emitOpBinaryRegImm(RSP, ApInt(reservation, 64), MicroOp::Subtract, MicroOpBits::B64);
                caller.emitLoadRegImm(RAX, ApInt(K_FIRST, 64), MicroOpBits::B64);
                caller.emitLoadMemReg(RSP, conv.stackShadowSpace, RAX, MicroOpBits::B64);
                caller.emitLoadRegImm(RAX, ApInt(K_LAST, 64), MicroOpBits::B64);
                caller.emitLoadMemReg(RSP, conv.stackShadowSpace + 32, RAX, MicroOpBits::B64);
                caller.emitLoadRegImm(integer, ApInt(71, 64), MicroOpBits::B64);
                caller.emitLoadRegImm(RAX, ApInt(K_FIRST, 64), MicroOpBits::B64);
                caller.emitLoadRegReg(XMM0, RAX, MicroOpBits::B64);
                caller.emitLoadRegImm(target, ApInt(reinterpret_cast<uint64_t>(calleeMemory.entryPoint()), 64), MicroOpBits::B64);
                caller.emitLoadRegImm(RAX, ApInt(3, 64), MicroOpBits::B64);
                caller.emitAlignedCallReg(target, CallConvKind::C, {copySize, alignment}, 3, 1);
                caller.emitLoadMemReg(data, 3 * sizeof(uint64_t), RAX, MicroOpBits::B64);
                caller.emitLoadRegReg(RAX, RBP, MicroOpBits::B64);
                caller.emitOpBinaryRegReg(RAX, RSP, MicroOp::Subtract, MicroOpBits::B64);
                caller.emitLoadMemReg(data, 4 * sizeof(uint64_t), RAX, MicroOpBits::B64);
                caller.emitOpBinaryRegImm(RSP, ApInt(reservation, 64), MicroOp::Add, MicroOpBits::B64);
                caller.emitPop(RBP);
                caller.emitRet();
                X64Encoder callerEncoder(ctx);
                SWC_RESULT(Backend::Unittest::runMicroPass<MicroEmitPass>(caller, &callerEncoder, CallConvKind::C));
                ByteArray callerBytes;
                callerBytes.resize(callerEncoder.size());
                callerEncoder.copyTo(callerBytes);
                JITMemory callerMemory;
                manager.allocateAndCopy(callerMemory, callerBytes.span());
                uint64_t values[8] = {};
#if defined(__linux__) && defined(__x86_64__)
                if (ctx.cmdLine().targetOs == Runtime::TargetOs::Windows)
                {
                    using WindowsTestFn = void(__attribute__((ms_abi))*)(uint64_t*);
                    reinterpret_cast<WindowsTestFn>(callerMemory.entryPoint())(values);
                }
                else
#endif
                {
                    using TestFn = void (*)(uint64_t*);
                    reinterpret_cast<TestFn>(callerMemory.entryPoint())(values);
                }
                if (values[0] || values[1] != K_FIRST || values[2] != K_LAST || values[3] != K_RESULT ||
                    values[4] != reservation || values[5] != 71 || values[6] != K_FIRST || values[7] != 3)
                    return Result::Error;
            }
        }
    }
}
SWC_TEST_END()

// Every flag condition against every conditional encoding: jcc rel8, jcc rel32, setcc and
// cmovcc. The expected bytes are the x86 condition codes as llvm-mc and GNU as encode them.
// The encoder is driven directly so both jump forms are checked whatever the emit pass's
// branch relaxation would pick.
namespace
{
    class X64ConditionProbe final : public X64Encoder
    {
    public:
        using X64Encoder::encodeJump;
        using X64Encoder::encodeLoadCondRegReg;
        using X64Encoder::encodeSetCondReg;
        using X64Encoder::X64Encoder;
    };

    struct X64ConditionCase
    {
        const char* name;
        MicroCond   cond;
        uint8_t     code;
    };

    constexpr X64ConditionCase K_X64_CONDITION_CASES[] = {
        {"overflow", MicroCond::Overflow, 0x0},
        {"not_overflow", MicroCond::NotOverflow, 0x1},
        {"below", MicroCond::Below, 0x2},
        {"above_or_equal", MicroCond::AboveOrEqual, 0x3},
        {"equal", MicroCond::Equal, 0x4},
        {"zero", MicroCond::Zero, 0x4},
        {"not_equal", MicroCond::NotEqual, 0x5},
        {"not_zero", MicroCond::NotZero, 0x5},
        {"below_or_equal", MicroCond::BelowOrEqual, 0x6},
        {"not_above", MicroCond::NotAbove, 0x6},
        {"above", MicroCond::Above, 0x7},
        {"sign", MicroCond::Sign, 0x8},
        {"not_sign", MicroCond::NotSign, 0x9},
        {"parity", MicroCond::Parity, 0xA},
        {"even_parity", MicroCond::EvenParity, 0xA},
        {"not_parity", MicroCond::NotParity, 0xB},
        {"not_even_parity", MicroCond::NotEvenParity, 0xB},
        {"less", MicroCond::Less, 0xC},
        {"greater_or_equal", MicroCond::GreaterOrEqual, 0xD},
        {"less_or_equal", MicroCond::LessOrEqual, 0xE},
        {"greater", MicroCond::Greater, 0xF},
    };

    // Every condition except the unconditional marker has exactly one case above.
    static_assert(std::size(K_X64_CONDITION_CASES) == static_cast<size_t>(MicroCond::NotSign));

    Result checkConditionBytes(TaskContext& ctx, const X64ConditionProbe& encoder, const char* form, const char* name, std::initializer_list<uint8_t> expected)
    {
        bool same = encoder.size() == expected.size();
        for (uint32_t i = 0; same && i < encoder.size(); ++i)
            same = encoder.byteAt(i) == std::data(expected)[i];
        if (same)
            return Result::Continue;

        std::string produced;
        for (uint32_t i = 0; i < encoder.size(); ++i)
            produced += std::format(" {:02X}", encoder.byteAt(i));
        std::string wanted;
        for (const uint8_t byte : expected)
            wanted += std::format(" {:02X}", byte);
        Logger::print(ctx, std::format("[encode-cond] {} {} produced{}, expected{}\n", form, name, produced, wanted));
        return Result::Error;
    }
}

SWC_TEST_BEGIN(EncodeX64_EveryConditionEveryForm)
{
    for (const auto& test : K_X64_CONDITION_CASES)
    {
        {
            X64ConditionProbe encoder(ctx);
            MicroJump         jump;
            encoder.encodeJump(jump, test.cond, MicroOpBits::B8);
            SWC_RESULT(checkConditionBytes(ctx, encoder, "jcc_rel8", test.name, {static_cast<uint8_t>(0x70 | test.code), 0x00}));
        }
        {
            X64ConditionProbe encoder(ctx);
            MicroJump         jump;
            encoder.encodeJump(jump, test.cond, MicroOpBits::B32);
            SWC_RESULT(checkConditionBytes(ctx, encoder, "jcc_rel32", test.name, {0x0F, static_cast<uint8_t>(0x80 | test.code), 0x00, 0x00, 0x00, 0x00}));
        }
        {
            X64ConditionProbe encoder(ctx);
            encoder.encodeSetCondReg(R8, test.cond);
            SWC_RESULT(checkConditionBytes(ctx, encoder, "setcc_r8", test.name, {0x41, 0x0F, static_cast<uint8_t>(0x90 | test.code), 0xC0}));
        }
        {
            X64ConditionProbe encoder(ctx);
            encoder.encodeLoadCondRegReg(R9, R10, test.cond, MicroOpBits::B64);
            SWC_RESULT(checkConditionBytes(ctx, encoder, "cmovcc_r9_r10_b64", test.name, {0x4D, 0x0F, static_cast<uint8_t>(0x40 | test.code), 0xCA}));
        }
    }

    {
        X64ConditionProbe encoder(ctx);
        MicroJump         jump;
        encoder.encodeJump(jump, MicroCond::Unconditional, MicroOpBits::B8);
        SWC_RESULT(checkConditionBytes(ctx, encoder, "jmp_rel8", "unconditional", {0xEB, 0x00}));
    }
    {
        X64ConditionProbe encoder(ctx);
        MicroJump         jump;
        encoder.encodeJump(jump, MicroCond::Unconditional, MicroOpBits::B32);
        SWC_RESULT(checkConditionBytes(ctx, encoder, "jmp_rel32", "unconditional", {0xE9, 0x00, 0x00, 0x00, 0x00}));
    }

    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
