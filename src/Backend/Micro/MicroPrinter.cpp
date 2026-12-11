#include "pch.h"
#include "Backend/Micro/MicroPrinter.h"
#include "Backend/Encoder/Encoder.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Compiler/Lexer/LangSpec.h"
#include "Compiler/Lexer/SourceView.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.h"
#include "Main/Global.h"
#include "Main/TaskContext.h"
#include "Support/Core/Utf8Helper.h"
#include "Support/Report/Assert.h"
#include "Support/Report/Logger.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint32_t K_NATURAL_COLUMN_WIDTH       = 56U;
    constexpr uint32_t K_CONSTANT_PREVIEW_MAX_CHARS = 40U;
    constexpr char     K_NATURAL_TAG_BEGIN          = '\x1E';
    constexpr char     K_NATURAL_TAG_END            = '\x1F';

    enum class NaturalTagKind : char
    {
        Instruction = 'I',
        Compiler    = 'C',
        Function    = 'F',
        Constant    = 'D',
    };

    uint32_t computeMaxOpcodeNameLength()
    {
        uint32_t result = 0;
#define SWC_MICRO_INSTR_DEF(__enum, ...) result = std::max<uint32_t>(result, static_cast<uint32_t>(Utf8Helper::toLowerSnake(#__enum).size()));
#include "Backend/Micro/MicroInstr.Def.inc"

#undef SWC_MICRO_INSTR_DEF
        return result;
    }

    uint32_t opcodeColumnWidth()
    {
        static const uint32_t WIDTH = computeMaxOpcodeNameLength();
        return WIDTH;
    }

    bool tryGetInstructionSourceLine(const TaskContext& ctx, const MicroInstr& instruction, ResolvedDebugSourceInfo& outResolvedLocation)
    {
        outResolvedLocation = {};
        if (!tryResolveDebugSourceInfo(ctx, outResolvedLocation, instruction.debugSourceInfo))
            return false;
        if (!outResolvedLocation.codeRange.line)
            return false;

        return true;
    }

    std::string_view opcodeEnumName(MicroInstrOpcode op)
    {
        switch (op)
        {
#define SWC_MICRO_INSTR_DEF(__enum, ...) \
    case MicroInstrOpcode::__enum: return #__enum;
#include "Backend/Micro/MicroInstr.Def.inc"

#undef SWC_MICRO_INSTR_DEF
            case MicroInstrOpcode::Count:
                break;
        }

        SWC_UNREACHABLE();
    }

    Utf8 opcodeName(MicroInstrOpcode op)
    {
        return Utf8Helper::toLowerSnake(opcodeEnumName(op));
    }

    std::string_view opBitsName(MicroOpBits opBits)
    {
        switch (opBits)
        {
            case MicroOpBits::Zero:
                return "0";
            case MicroOpBits::B8:
                return "8";
            case MicroOpBits::B16:
                return "16";
            case MicroOpBits::B32:
                return "32";
            case MicroOpBits::B64:
                return "64";
            case MicroOpBits::B128:
                return "128";
            case MicroOpBits::B256:
                return "256";
        }

        SWC_UNREACHABLE();
    }

    std::string_view microOpName(MicroOp op)
    {
        switch (op)
        {
            case MicroOp::Add:
                return "add";
            case MicroOp::And:
                return "and";
            case MicroOp::BitScanForward:
                return "bsf";
            case MicroOp::BitScanReverse:
                return "bsr";
            case MicroOp::BitwiseNot:
                return "not";
            case MicroOp::ByteSwap:
                return "bswap";
            case MicroOp::Compare:
                return "cmp";
            case MicroOp::CompareExchange:
                return "cmpxchg";
            case MicroOp::ConvertFloatToFloat:
                return "cvtf2f";
            case MicroOp::ConvertFloatToInt:
                return "cvtf2i";
            case MicroOp::ConvertIntToFloat:
                return "cvti2f";
            case MicroOp::ConvertInt64ToFloat32:
                return "cvti64tof32";
            case MicroOp::ConvertInt32ToFloat64:
                return "cvti32tof64";
            case MicroOp::ConvertUIntToFloat64:
                return "cvtu2f64";
            case MicroOp::DivideSigned:
                return "idiv";
            case MicroOp::DivideUnsigned:
                return "div";
            case MicroOp::Exchange:
                return "xchg";
            case MicroOp::FloatAddProduct:
                return "faddproduct";
            case MicroOp::FloatAdd:
                return "fadd";
            case MicroOp::FloatAnd:
                return "fand";
            case MicroOp::FloatDivide:
                return "fdiv";
            case MicroOp::FloatMax:
                return "fmax";
            case MicroOp::FloatMin:
                return "fmin";
            case MicroOp::FloatMultiply:
                return "fmul";
            case MicroOp::FloatProductAdd:
                return "fproductadd";
            case MicroOp::FloatProductSubtractFrom:
                return "fproductsubfrom";
            case MicroOp::FloatRound:
                return "fround";
            case MicroOp::FloatSqrt:
                return "fsqrt";
            case MicroOp::FloatSubtractProduct:
                return "fsubproduct";
            case MicroOp::FloatSubtract:
                return "fsub";
            case MicroOp::FloatXor:
                return "fxor";
            case MicroOp::LeadingZeroCount:
                return "lzcnt";
            case MicroOp::LoadEffectiveAddress:
                return "lea";
            case MicroOp::ModuloSigned:
                return "imod";
            case MicroOp::ModuloUnsigned:
                return "mod";
            case MicroOp::Move:
                return "mov";
            case MicroOp::MoveSignExtend:
                return "movsx";
            case MicroOp::MultiplyAdd:
                return "madd";
            case MicroOp::MultiplyHighSigned:
                return "imulhi";
            case MicroOp::MultiplyHighUnsigned:
                return "mulhi";
            case MicroOp::MultiplySigned:
                return "imul";
            case MicroOp::MultiplyUnsigned:
                return "mul";
            case MicroOp::MultiplyWideSigned:
                return "imulwide";
            case MicroOp::MultiplyWideUnsigned:
                return "mulwide";
            case MicroOp::Negate:
                return "neg";
            case MicroOp::Or:
                return "or";
            case MicroOp::PopCount:
                return "popcnt";
            case MicroOp::RotateLeft:
                return "rol";
            case MicroOp::RotateRight:
                return "ror";
            case MicroOp::ShiftArithmeticLeft:
                return "sal";
            case MicroOp::ShiftArithmeticRight:
                return "sar";
            case MicroOp::ShiftLeft:
                return "shl";
            case MicroOp::ShiftRight:
                return "shr";
            case MicroOp::Subtract:
                return "sub";
            case MicroOp::Test:
                return "test";
            case MicroOp::TrailingZeroCount:
                return "tzcnt";
            case MicroOp::Xor:
                return "xor";
            case MicroOp::AndNot:
                return "andn";
            case MicroOp::VecAdd32:
                return "vec.add32";
            case MicroOp::VecAnd:
                return "vec.and";
            case MicroOp::VecOr:
                return "vec.or";
            case MicroOp::VecShiftLeft32:
                return "vec.shl32";
            case MicroOp::VecShiftRight32:
                return "vec.shr32";
            case MicroOp::VecRotateRight32:
                return "vec.ror32";
            case MicroOp::VecRotateRight64:
                return "vec.ror64";
            case MicroOp::VecShuffleLow16:
                return "vec.shufflelo16";
            case MicroOp::VecShuffleHigh16:
                return "vec.shufflehi16";
            case MicroOp::VecShuffle32:
                return "vec.shuffle32";
            case MicroOp::VecSub32:
                return "vec.sub32";
            case MicroOp::VecXor:
                return "vec.xor";
            case MicroOp::VecAdd8:
                return "vec.add8";
            case MicroOp::VecAdd16:
                return "vec.add16";
            case MicroOp::VecAdd64:
                return "vec.add64";
            case MicroOp::VecSub8:
                return "vec.sub8";
            case MicroOp::VecSub16:
                return "vec.sub16";
            case MicroOp::VecSub64:
                return "vec.sub64";
            case MicroOp::VecMul16:
                return "vec.mul16";
            case MicroOp::VecMul32:
                return "vec.mul32";
            case MicroOp::VecMulHiS16:
                return "vec.mulhis16";
            case MicroOp::VecMulHiU16:
                return "vec.mulhiu16";
            case MicroOp::VecMulS32Wide:
                return "vec.muls32wide";
            case MicroOp::VecMulU32Wide:
                return "vec.mulwideu32";
            case MicroOp::VecSatAddS8:
                return "vec.satadds8";
            case MicroOp::VecSatAddS16:
                return "vec.satadds16";
            case MicroOp::VecSatAddU8:
                return "vec.sataddu8";
            case MicroOp::VecSatAddU16:
                return "vec.sataddu16";
            case MicroOp::VecSatSubS8:
                return "vec.satsubs8";
            case MicroOp::VecSatSubS16:
                return "vec.satsubs16";
            case MicroOp::VecSatSubU8:
                return "vec.satsubu8";
            case MicroOp::VecSatSubU16:
                return "vec.satsubu16";
            case MicroOp::VecAvgU8:
                return "vec.avgu8";
            case MicroOp::VecAvgU16:
                return "vec.avgu16";
            case MicroOp::VecMulRoundQ15:
                return "vec.mulroundq15";
            case MicroOp::VecMaddS16:
                return "vec.madds16";
            case MicroOp::VecMaddUBS16:
                return "vec.maddubs16";
            case MicroOp::VecSadU8:
                return "vec.sadu8";
            case MicroOp::VecAndNot:
                return "vec.andnot";
            case MicroOp::VecMinS8:
                return "vec.mins8";
            case MicroOp::VecMinS16:
                return "vec.mins16";
            case MicroOp::VecMinS32:
                return "vec.mins32";
            case MicroOp::VecMinU8:
                return "vec.minu8";
            case MicroOp::VecMinU16:
                return "vec.minu16";
            case MicroOp::VecMinU32:
                return "vec.minu32";
            case MicroOp::VecMaxS8:
                return "vec.maxs8";
            case MicroOp::VecMaxS16:
                return "vec.maxs16";
            case MicroOp::VecMaxS32:
                return "vec.maxs32";
            case MicroOp::VecMaxU8:
                return "vec.maxu8";
            case MicroOp::VecMaxU16:
                return "vec.maxu16";
            case MicroOp::VecMaxU32:
                return "vec.maxu32";
            case MicroOp::VecCmpEq8:
                return "vec.cmpeq8";
            case MicroOp::VecCmpEq16:
                return "vec.cmpeq16";
            case MicroOp::VecCmpEq32:
                return "vec.cmpeq32";
            case MicroOp::VecCmpEq64:
                return "vec.cmpeq64";
            case MicroOp::VecCmpGtS8:
                return "vec.cmpgts8";
            case MicroOp::VecCmpGtS16:
                return "vec.cmpgts16";
            case MicroOp::VecCmpGtS32:
                return "vec.cmpgts32";
            case MicroOp::VecCmpGtS64:
                return "vec.cmpgts64";
            case MicroOp::VecPackSS16:
                return "vec.packss16";
            case MicroOp::VecPackSS32:
                return "vec.packss32";
            case MicroOp::VecPackUS16:
                return "vec.packus16";
            case MicroOp::VecPackUS32:
                return "vec.packus32";
            case MicroOp::VecUnpackLo8:
                return "vec.unpacklo8";
            case MicroOp::VecUnpackLo16:
                return "vec.unpacklo16";
            case MicroOp::VecUnpackLo32:
                return "vec.unpacklo32";
            case MicroOp::VecUnpackLo64:
                return "vec.unpacklo64";
            case MicroOp::VecUnpackHi8:
                return "vec.unpackhi8";
            case MicroOp::VecUnpackHi16:
                return "vec.unpackhi16";
            case MicroOp::VecUnpackHi32:
                return "vec.unpackhi32";
            case MicroOp::VecUnpackHi64:
                return "vec.unpackhi64";
            case MicroOp::VecPermB:
                return "vec.permb";
            case MicroOp::VecPermD32:
                return "vec.permd32";
            case MicroOp::VecPermQ64:
                return "vec.permq64";
            case MicroOp::VecPermute128:
                return "vec.permi128";
            case MicroOp::VecBlend32:
                return "vec.blendd32";
            case MicroOp::VecBroadcast32:
                return "vec.broadcast32";
            case MicroOp::VecBroadcast64:
                return "vec.broadcast64";
            case MicroOp::VecBlendVB:
                return "vec.blendvb";
            case MicroOp::VecMultiplyAddF32:
                return "vec.muladdf32";
            case MicroOp::VecMultiplyAddF64:
                return "vec.muladdf64";
            case MicroOp::VecAddProductF32:
                return "vec.addproductf32";
            case MicroOp::VecAddProductF64:
                return "vec.addproductf64";
            case MicroOp::VecSubtractProductF32:
                return "vec.subproductf32";
            case MicroOp::VecSubtractProductF64:
                return "vec.subproductf64";
            case MicroOp::VecProductAddF32:
                return "vec.productaddf32";
            case MicroOp::VecProductAddF64:
                return "vec.productaddf64";
            case MicroOp::VecProductSubtractFromF32:
                return "vec.productsubfromf32";
            case MicroOp::VecProductSubtractFromF64:
                return "vec.productsubfromf64";
            case MicroOp::VecAddF32:
                return "vec.addf32";
            case MicroOp::VecAddF64:
                return "vec.addf64";
            case MicroOp::VecSubF32:
                return "vec.subf32";
            case MicroOp::VecSubF64:
                return "vec.subf64";
            case MicroOp::VecMulF32:
                return "vec.mulf32";
            case MicroOp::VecMulF64:
                return "vec.mulf64";
            case MicroOp::VecDivF32:
                return "vec.divf32";
            case MicroOp::VecDivF64:
                return "vec.divf64";
            case MicroOp::VecMinF32:
                return "vec.minf32";
            case MicroOp::VecMinF64:
                return "vec.minf64";
            case MicroOp::VecMaxF32:
                return "vec.maxf32";
            case MicroOp::VecMaxF64:
                return "vec.maxf64";
            case MicroOp::VecAesEncryptRound:
                return "vec.aesenc";
            case MicroOp::VecAesEncryptLastRound:
                return "vec.aesenclast";
            case MicroOp::VecAesDecryptRound:
                return "vec.aesdec";
            case MicroOp::VecAesDecryptLastRound:
                return "vec.aesdeclast";
            case MicroOp::VecAesInverseMixColumns:
                return "vec.aesimc";
            case MicroOp::VecAbsS8:
                return "vec.abss8";
            case MicroOp::VecAbsS16:
                return "vec.abss16";
            case MicroOp::VecAbsS32:
                return "vec.abss32";
            case MicroOp::VecWidenLoS8:
                return "vec.widenlos8";
            case MicroOp::VecWidenLoS16:
                return "vec.widenlos16";
            case MicroOp::VecWidenLoS32:
                return "vec.widenlos32";
            case MicroOp::VecWidenLoU8:
                return "vec.widenlou8";
            case MicroOp::VecWidenLoU16:
                return "vec.widenlou16";
            case MicroOp::VecWidenLoU32:
                return "vec.widenlou32";
            case MicroOp::VecSqrtF32:
                return "vec.sqrtf32";
            case MicroOp::VecSqrtF64:
                return "vec.sqrtf64";
            case MicroOp::VecTruncF32ToS32:
                return "vec.truncf32tos32";
            case MicroOp::VecMoveMaskB:
                return "vec.movemaskb";
            case MicroOp::VecMoveMaskF32:
                return "vec.movemaskf32";
            case MicroOp::VecMoveMaskF64:
                return "vec.movemaskf64";
            case MicroOp::VecShiftLeft16:
                return "vec.shl16";
            case MicroOp::VecShiftLeft64:
                return "vec.shl64";
            case MicroOp::VecShiftRight16:
                return "vec.shr16";
            case MicroOp::VecShiftRight64:
                return "vec.shr64";
            case MicroOp::VecShiftRightA16:
                return "vec.sar16";
            case MicroOp::VecShiftRightA32:
                return "vec.sar32";
            case MicroOp::VecShiftLeftBytes:
                return "vec.shlbytes";
            case MicroOp::VecShiftRightBytes:
                return "vec.shrbytes";
            case MicroOp::VecRoundF32:
                return "vec.roundf32";
            case MicroOp::VecRoundF64:
                return "vec.roundf64";
            case MicroOp::VecCmpF32:
                return "vec.cmpf32";
            case MicroOp::VecCmpF64:
                return "vec.cmpf64";
            case MicroOp::VecShufF32:
                return "vec.shuff32";
            case MicroOp::VecAlignR:
                return "vec.alignr";
            case MicroOp::VecMultiplyAdd52Low:
                return "vpmadd52luq";
            case MicroOp::VecMultiplyAdd52High:
                return "vpmadd52huq";
            case MicroOp::VecDotAddPairsS16:
                return "vpdpwssd";
            case MicroOp::VecClmul:
                return "vec.clmul";
            case MicroOp::VecSha1NextE:
                return "vec.sha1nexte";
            case MicroOp::VecSha1Schedule1:
                return "vec.sha1schedule1";
            case MicroOp::VecSha1Schedule2:
                return "vec.sha1schedule2";
            case MicroOp::VecSha256Rounds2:
                return "vec.sha256rounds2";
            case MicroOp::VecSha256Schedule1:
                return "vec.sha256schedule1";
            case MicroOp::VecSha256Schedule2:
                return "vec.sha256schedule2";
            case MicroOp::VecSha1Rounds4Phase0:
                return "vec.sha1rounds4phase0";
            case MicroOp::VecSha1Rounds4Phase1:
                return "vec.sha1rounds4phase1";
            case MicroOp::VecSha1Rounds4Phase2:
                return "vec.sha1rounds4phase2";
            case MicroOp::VecSha1Rounds4Phase3:
                return "vec.sha1rounds4phase3";
            case MicroOp::VecShiftLeftV16:
                return "vec.shlv16";
            case MicroOp::VecShiftLeftV32:
                return "vec.shlv32";
            case MicroOp::VecShiftLeftV64:
                return "vec.shlv64";
            case MicroOp::VecShiftRightV16:
                return "vec.shrv16";
            case MicroOp::VecShiftRightV32:
                return "vec.shrv32";
            case MicroOp::VecShiftRightV64:
                return "vec.shrv64";
            case MicroOp::VecShiftRightEach64:
                return "vec.shr_each64";
            case MicroOp::VecShiftRightAV16:
                return "vec.sarv16";
            case MicroOp::VecShiftRightAV32:
                return "vec.sarv32";
            case MicroOp::VecInsert8:
                return "vec.insert8";
            case MicroOp::VecInsert16:
                return "vec.insert16";
            case MicroOp::VecInsert32:
                return "vec.insert32";
            case MicroOp::VecInsert64:
                return "vec.insert64";
        }

        SWC_UNREACHABLE();
    }

    // Add and Subtract on an indexed memory operand are a step of one.
    std::string_view unaryAmcMemOpName(MicroOp op)
    {
        if (op == MicroOp::Add)
            return "inc";
        if (op == MicroOp::Subtract)
            return "dec";
        return microOpName(op);
    }

    std::string_view condName(MicroCond cond)
    {
        switch (cond)
        {
            case MicroCond::Above:
                return "a";
            case MicroCond::AboveOrEqual:
                return "ae";
            case MicroCond::Below:
                return "b";
            case MicroCond::BelowOrEqual:
                return "be";
            case MicroCond::Equal:
                return "e";
            case MicroCond::EvenParity:
                return "pe";
            case MicroCond::Greater:
                return "g";
            case MicroCond::GreaterOrEqual:
                return "ge";
            case MicroCond::Less:
                return "l";
            case MicroCond::LessOrEqual:
                return "le";
            case MicroCond::NotAbove:
                return "na";
            case MicroCond::NotEqual:
                return "ne";
            case MicroCond::NotEvenParity:
                return "po";
            case MicroCond::NotOverflow:
                return "no";
            case MicroCond::NotParity:
                return "np";
            case MicroCond::NotZero:
                return "nz";
            case MicroCond::Overflow:
                return "o";
            case MicroCond::Parity:
                return "p";
            case MicroCond::Sign:
                return "s";
            case MicroCond::NotSign:
                return "ns";
            case MicroCond::Unconditional:
                return "jmp";
            case MicroCond::Zero:
                return "z";
        }

        SWC_UNREACHABLE();
    }

    bool isUnconditionalJump(MicroCond cond)
    {
        return cond == MicroCond::Unconditional;
    }

    std::string_view callConvName(CallConvKind callConv)
    {
        return CallConv::get(callConv).name;
    }

    Utf8 regName(MicroReg reg, MicroRegPrintMode regPrintMode, const Encoder* encoder)
    {
        if (!reg.isValid())
            return "inv";

        if (reg.isInstructionPointer())
            return regPrintMode == MicroRegPrintMode::Virtual ? "ip" : "rip";
        if (reg.isNoBase())
            return "nobase";

        if (regPrintMode == MicroRegPrintMode::Concrete && encoder)
        {
            if (reg.isInt() || reg.isFloat())
                return encoder->formatRegisterName(reg);
        }

        if (reg.isInt())
            return std::format("r{}", reg.index());

        if (reg.isFloat())
            return std::format("f{}", reg.index());

        if (reg.isVirtualInt())
            return std::format("%{}", reg.index());

        if (reg.isVirtualFloat())
            return std::format("%f{}", reg.index());

        return std::format("reg#{}", reg.packed);
    }

    void classifyRegToken(std::unordered_set<Utf8>& concreteRegs, std::unordered_set<Utf8>& virtualRegs, MicroReg reg, MicroRegPrintMode regPrintMode, const Encoder* encoder)
    {
        if (!reg.isValid() || reg.isNoBase())
            return;

        const auto regToken = regName(reg, regPrintMode, encoder);
        if (reg.isVirtual())
            virtualRegs.insert(regToken);
        else
            concreteRegs.insert(regToken);
    }

    bool isJumpLabelToken(const LangSpec& langSpec, std::string_view token)
    {
        if (token.size() < 2 || token[0] != 'L')
            return false;

        size_t end = token.size();
        if (token.back() == ':')
        {
            if (token.size() < 3)
                return false;
            --end;
        }

        for (size_t i = 1; i < end; ++i)
        {
            if (!langSpec.isDigit(static_cast<char8_t>(token[i])))
                return false;
        }

        return true;
    }

    Utf8 tagNaturalToken(NaturalTagKind kind, std::string_view token)
    {
        Utf8 out;
        out += K_NATURAL_TAG_BEGIN;
        out += static_cast<char>(kind);
        out += token;
        out += K_NATURAL_TAG_END;
        return out;
    }

    Utf8 tagInstructionToken(std::string_view token)
    {
        return tagNaturalToken(NaturalTagKind::Instruction, token);
    }

    bool isNaturalLogicToken(std::string_view token)
    {
        return token == "=" ||
               token == "+=" ||
               token == "-=" ||
               token == "*=" ||
               token == "/=" ||
               token == "%=" ||
               token == "&=" ||
               token == "|=" ||
               token == "^=" ||
               token == "<<=" ||
               token == ">>=" ||
               token == "+" ||
               token == "-" ||
               token == "*" ||
               token == "/" ||
               token == "%" ||
               token == "&" ||
               token == "|" ||
               token == "^" ||
               token == "<<" ||
               token == ">>";
    }

    bool isNaturalTypeBitsToken(const LangSpec& langSpec, std::string_view token)
    {
        if (token.size() < 2 || token[0] != 'b')
            return false;

        for (size_t i = 1; i < token.size(); ++i)
        {
            if (!langSpec.isDigit(static_cast<char8_t>(token[i])))
                return false;
        }

        return true;
    }

    bool isNaturalTypeCastArrowToken(std::string_view token)
    {
        return token == "<-";
    }

    bool isRelocationImmediateToken(const LangSpec& langSpec, std::string_view token)
    {
        if (token.size() < 3 || token.front() != '<' || token.back() != '>')
            return false;

        const auto inner = token.substr(1, token.size() - 2);
        if (inner.empty())
            return false;

        if (Utf8Helper::isHexToken(inner))
            return true;

        for (const auto c : inner)
        {
            if (!langSpec.isDigit(static_cast<char8_t>(c)))
                return false;
        }

        return true;
    }

    Utf8 hexU64(uint64_t value)
    {
        return std::format("0x{:X}", value);
    }

    Utf8 memBaseOffsetString(MicroReg baseReg, uint64_t offset, MicroRegPrintMode regPrintMode, const Encoder* encoder)
    {
        Utf8 out = "[";
        out += regName(baseReg, regPrintMode, encoder);
        if (offset != 0)
            out += std::format(" + {}", hexU64(offset));
        out += "]";
        return out;
    }

    Utf8 memAmcString(MicroReg baseReg, MicroReg mulReg, uint64_t mulValue, uint64_t addValue, MicroRegPrintMode regPrintMode, const Encoder* encoder)
    {
        Utf8 out = "[";
        if (!baseReg.isNoBase())
            out += regName(baseReg, regPrintMode, encoder);

        if (!mulReg.isNoBase())
        {
            if (!baseReg.isNoBase())
                out += " + ";
            out += regName(mulReg, regPrintMode, encoder);
            if (mulValue != 1)
                out += std::format(" * {}", hexU64(mulValue));
        }

        if (addValue != 0)
        {
            if (!baseReg.isNoBase() || !mulReg.isNoBase())
                out += " + ";
            out += hexU64(addValue);
        }

        if (baseReg.isNoBase() && mulReg.isNoBase() && addValue == 0)
            out += "0";

        out += "]";
        return out;
    }

    std::string_view binaryAssignOperator(MicroOp op)
    {
        switch (op)
        {
            case MicroOp::Add:
            case MicroOp::FloatAdd:
                return "+=";
            case MicroOp::Subtract:
            case MicroOp::FloatSubtract:
                return "-=";
            case MicroOp::MultiplySigned:
            case MicroOp::MultiplyUnsigned:
            case MicroOp::FloatMultiply:
                return "*=";
            case MicroOp::DivideSigned:
            case MicroOp::DivideUnsigned:
            case MicroOp::FloatDivide:
                return "/=";
            case MicroOp::ModuloSigned:
            case MicroOp::ModuloUnsigned:
                return "%=";
            case MicroOp::And:
            case MicroOp::FloatAnd:
                return "&=";
            case MicroOp::Or:
                return "|=";
            case MicroOp::Xor:
            case MicroOp::FloatXor:
                return "^=";
            case MicroOp::ShiftLeft:
            case MicroOp::ShiftArithmeticLeft:
                return "<<=";
            case MicroOp::ShiftRight:
            case MicroOp::ShiftArithmeticRight:
                return ">>=";
            default:
                return {};
        }
    }

    std::string_view binaryInfixOperator(MicroOp op)
    {
        switch (op)
        {
            case MicroOp::Add:
            case MicroOp::FloatAdd:
                return "+";
            case MicroOp::Subtract:
            case MicroOp::FloatSubtract:
                return "-";
            case MicroOp::MultiplySigned:
            case MicroOp::MultiplyUnsigned:
            case MicroOp::FloatMultiply:
                return "*";
            case MicroOp::DivideSigned:
            case MicroOp::DivideUnsigned:
            case MicroOp::FloatDivide:
                return "/";
            case MicroOp::ModuloSigned:
            case MicroOp::ModuloUnsigned:
                return "%";
            case MicroOp::And:
            case MicroOp::FloatAnd:
                return "&";
            case MicroOp::Or:
                return "|";
            case MicroOp::Xor:
            case MicroOp::FloatXor:
                return "^";
            case MicroOp::ShiftLeft:
            case MicroOp::ShiftArithmeticLeft:
                return "<<";
            case MicroOp::ShiftRight:
            case MicroOp::ShiftArithmeticRight:
                return ">>";
            default:
                return {};
        }
    }

    Utf8 naturalBinaryExpression(std::string_view lhs, MicroOp op, std::string_view rhs)
    {
        const auto assignOp = binaryAssignOperator(op);
        if (!assignOp.empty())
            return std::format("{} {} {}", lhs, assignOp, rhs);

        const Utf8 opName = tagInstructionToken(microOpName(op));
        switch (op)
        {
            case MicroOp::ConvertFloatToFloat:
            case MicroOp::ConvertFloatToInt:
            case MicroOp::ConvertIntToFloat:
            case MicroOp::ConvertInt64ToFloat32:
            case MicroOp::ConvertInt32ToFloat64:
            case MicroOp::ConvertUIntToFloat64:
                return std::format("{} = {}({})", lhs, opName, rhs);
            default:
                break;
        }

        return std::format("{} = {}({}, {})", lhs, opName, lhs, rhs);
    }

    Utf8 naturalExtendInstruction(std::string_view dst, std::string_view src, bool isSigned, MicroOpBits dstBits, MicroOpBits srcBits)
    {
        const Utf8 op = tagInstructionToken(isSigned ? "sign_extend" : "zero_extend");
        return std::format("{} = {}({}, b{} <- b{})", dst, op, src, opBitsName(dstBits), opBitsName(srcBits));
    }

    Utf8 naturalInstruction(const MicroInstr& inst, const MicroInstrOperand* ops, MicroRegPrintMode regPrintMode, const Encoder* encoder, std::string_view relocValue)
    {
        switch (inst.op)
        {
            case MicroInstrOpcode::Label:
                return std::format("L{}:", MicroLabelRef(static_cast<uint32_t>(ops[0].valueU64)).get());
            case MicroInstrOpcode::LoadRegReg:
                return std::format("{} = {}", regName(ops[0].reg, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder));
            case MicroInstrOpcode::LoadRegImm:
            case MicroInstrOpcode::LoadRegPtrImm:
                return std::format("{} = {}", regName(ops[0].reg, regPrintMode, encoder), hexU64(ops[2].valueU64));
            case MicroInstrOpcode::LoadRegPtrReloc:
                return std::format("{} = {}", regName(ops[0].reg, regPrintMode, encoder), relocValue.empty() ? "<reloc>" : tagNaturalToken(NaturalTagKind::Constant, relocValue));
            case MicroInstrOpcode::LoadLabelAddress:
                return std::format("{} = &L{}", regName(ops[0].reg, regPrintMode, encoder), ops[1].valueU64);
            case MicroInstrOpcode::LoadRegTlsSlot:
                return std::format("{} = tls[{}]", regName(ops[0].reg, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder));
            case MicroInstrOpcode::LoadRegThreadMem:
                return std::format("{} = [fs:{}]", regName(ops[0].reg, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder));
            case MicroInstrOpcode::JumpTableData:
                return std::format("{} {} entries", tagInstructionToken("jump_table"), inst.numOperands);
            case MicroInstrOpcode::LoadRegMem:
                return std::format("{} = {}", regName(ops[0].reg, regPrintMode, encoder), memBaseOffsetString(ops[1].reg, ops[3].valueU64, regPrintMode, encoder));
            case MicroInstrOpcode::LoadVolatileRegMem:
                return std::format("{} = {} {}", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken("volatile"), memBaseOffsetString(ops[1].reg, ops[3].valueU64, regPrintMode, encoder));
            case MicroInstrOpcode::CompareExchangeRegMemReg:
                return std::format("{} = {}({}, {}, {})", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken("cmpxchg"), memBaseOffsetString(ops[1].reg, ops[4].valueU64, regPrintMode, encoder), regName(ops[0].reg, regPrintMode, encoder), regName(ops[2].reg, regPrintMode, encoder));
            case MicroInstrOpcode::LoadVecRegMem:
                return std::format("{} = vec128 {}", regName(ops[0].reg, regPrintMode, encoder), memBaseOffsetString(ops[1].reg, ops[3].valueU64, regPrintMode, encoder));
            case MicroInstrOpcode::StoreVecMemReg:
                return std::format("{} = vec128 {}", memBaseOffsetString(ops[0].reg, ops[3].valueU64, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder));
            case MicroInstrOpcode::VecShuffleRegRegImm:
                return std::format("{} = {}({}, {})", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken("vec.shuffle32"), regName(ops[1].reg, regPrintMode, encoder), hexU64(ops[3].valueU64));
            case MicroInstrOpcode::VecGatherS32:
                return std::format("{} = {}({}, {})", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken("vec.gather.s32"), regName(ops[1].reg, regPrintMode, encoder), regName(ops[2].reg, regPrintMode, encoder));
            case MicroInstrOpcode::OpBinaryRegRegImm:
                return std::format("{} = {}({}, {})", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken(microOpName(ops[3].microOp)), regName(ops[1].reg, regPrintMode, encoder), hexU64(ops[4].valueU64));
            case MicroInstrOpcode::VecUnaryRegReg:
                return std::format("{} = {}({})", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken(microOpName(ops[3].microOp)), regName(ops[1].reg, regPrintMode, encoder));
            case MicroInstrOpcode::VecUnaryRegMem:
                return std::format("{} = {}({})", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken(microOpName(ops[4].microOp)), memBaseOffsetString(ops[1].reg, ops[3].valueU64, regPrintMode, encoder));
            case MicroInstrOpcode::VecInsertHigh64Amc:
                return std::format("{} = vec.insert.high64({}, {})", regName(ops[0].reg, regPrintMode, encoder), regName(ops[0].reg, regPrintMode, encoder), memAmcString(ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder));
            case MicroInstrOpcode::VecUnaryAmcRegMem:
                return std::format("{} = {}({})", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken(microOpName(ops[7].microOp)), memAmcString(ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder));
            case MicroInstrOpcode::OpTernaryRegRegRegImm:
                return std::format("{} = {}({}, {}, {})", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken(microOpName(ops[4].microOp)), regName(ops[1].reg, regPrintMode, encoder), regName(ops[2].reg, regPrintMode, encoder), hexU64(ops[5].valueU64));
            case MicroInstrOpcode::LoadSignedExtRegMem:
                return naturalExtendInstruction(regName(ops[0].reg, regPrintMode, encoder), memBaseOffsetString(ops[1].reg, ops[4].valueU64, regPrintMode, encoder), true, ops[2].opBits, ops[3].opBits);
            case MicroInstrOpcode::LoadZeroExtRegMem:
                return naturalExtendInstruction(regName(ops[0].reg, regPrintMode, encoder), memBaseOffsetString(ops[1].reg, ops[4].valueU64, regPrintMode, encoder), false, ops[2].opBits, ops[3].opBits);
            case MicroInstrOpcode::LoadSignedExtAmcRegMem:
            case MicroInstrOpcode::LoadZeroExtAmcRegMem:
                return naturalExtendInstruction(regName(ops[0].reg, regPrintMode, encoder), memAmcString(ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder), inst.op == MicroInstrOpcode::LoadSignedExtAmcRegMem, ops[3].opBits, ops[4].opBits);
            case MicroInstrOpcode::LoadSignedExtRegReg:
                return naturalExtendInstruction(regName(ops[0].reg, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder), true, ops[2].opBits, ops[3].opBits);
            case MicroInstrOpcode::AddCarryRegImm:
                return std::format("{} = {}({}, {})", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken("adc"), regName(ops[0].reg, regPrintMode, encoder), hexU64(ops[2].valueU64));
            case MicroInstrOpcode::SubtractBorrowRegImm:
                return std::format("{} = {}({}, {})", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken("sbb"), regName(ops[0].reg, regPrintMode, encoder), hexU64(ops[2].valueU64));
            case MicroInstrOpcode::SubtractBorrowRegReg:
                return std::format("{} = {}({}, {})", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken("sbb"), regName(ops[0].reg, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder));
            case MicroInstrOpcode::LoadHighByteRegReg:
                return std::format("{} = {}({})", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken("high8"), regName(ops[1].reg, regPrintMode, encoder));
            case MicroInstrOpcode::LoadZeroExtRegReg:
                return naturalExtendInstruction(regName(ops[0].reg, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder), false, ops[2].opBits, ops[3].opBits);
            case MicroInstrOpcode::LoadAddrRegMem:
                return std::format("{} = &{}", regName(ops[0].reg, regPrintMode, encoder), memBaseOffsetString(ops[1].reg, ops[3].valueU64, regPrintMode, encoder));
            case MicroInstrOpcode::StoreZero32MemReg:
                return std::format("zero32 {} via {}", memBaseOffsetString(ops[0].reg, ops[3].valueU64, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder));
            case MicroInstrOpcode::LoadMemReg:
                return std::format("{} = {}", memBaseOffsetString(ops[0].reg, ops[3].valueU64, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder));
            case MicroInstrOpcode::StoreVolatileMemReg:
                return std::format("{} {} = {}", tagInstructionToken("volatile"), memBaseOffsetString(ops[0].reg, ops[3].valueU64, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder));
            case MicroInstrOpcode::LoadMemImm:
                return std::format("{} = {}", memBaseOffsetString(ops[0].reg, ops[2].valueU64, regPrintMode, encoder), hexU64(ops[3].valueU64));
            case MicroInstrOpcode::LoadAmcRegMem:
                return std::format("{} = {}", regName(ops[0].reg, regPrintMode, encoder), memAmcString(ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder));
            case MicroInstrOpcode::LoadAmcMemReg:
                return std::format("{} = {}", memAmcString(ops[0].reg, ops[1].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder), regName(ops[2].reg, regPrintMode, encoder));
            case MicroInstrOpcode::LoadAmcMemImm:
                return std::format("{} = {}", memAmcString(ops[0].reg, ops[1].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder), hexU64(ops[7].valueU64));
            case MicroInstrOpcode::LoadAddrAmcRegMem:
                return std::format("{} = &{}", regName(ops[0].reg, regPrintMode, encoder), memAmcString(ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder));
            case MicroInstrOpcode::ClearReg:
                return std::format("{} = 0", regName(ops[0].reg, regPrintMode, encoder));

            case MicroInstrOpcode::OpUnaryReg:
                return std::format("{} = {} {}", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken(microOpName(ops[2].microOp)), regName(ops[0].reg, regPrintMode, encoder));
            case MicroInstrOpcode::OpUnaryMem:
                return std::format("{} {}", tagInstructionToken(microOpName(ops[2].microOp)), memBaseOffsetString(ops[0].reg, ops[3].valueU64, regPrintMode, encoder));
            case MicroInstrOpcode::OpUnaryAmcMem:
                return std::format("{} {}", tagInstructionToken(unaryAmcMemOpName(ops[7].microOp)), memAmcString(ops[0].reg, ops[1].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder));

            case MicroInstrOpcode::OpBinaryRegImm:
            {
                const auto lhs = regName(ops[0].reg, regPrintMode, encoder);
                const auto rhs = hexU64(ops[3].valueU64);
                return naturalBinaryExpression(lhs, ops[2].microOp, rhs);
            }

            case MicroInstrOpcode::OpBinaryRegReg:
            {
                const auto lhs = regName(ops[0].reg, regPrintMode, encoder);
                const auto rhs = regName(ops[1].reg, regPrintMode, encoder);
                return naturalBinaryExpression(lhs, ops[3].microOp, rhs);
            }

            case MicroInstrOpcode::OpBinaryRegMem:
            {
                const auto lhs = regName(ops[0].reg, regPrintMode, encoder);
                const auto rhs = memBaseOffsetString(ops[1].reg, ops[4].valueU64, regPrintMode, encoder);
                return naturalBinaryExpression(lhs, ops[3].microOp, rhs);
            }

            case MicroInstrOpcode::OpBinaryRegAmcMem:
            {
                const auto lhs = regName(ops[0].reg, regPrintMode, encoder);
                const auto rhs = memAmcString(ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder);
                return naturalBinaryExpression(lhs, ops[7].microOp, rhs);
            }

            case MicroInstrOpcode::OpBinaryAmcMemReg:
            {
                const auto lhs = memAmcString(ops[0].reg, ops[1].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder);
                const auto rhs = regName(ops[2].reg, regPrintMode, encoder);
                return naturalBinaryExpression(lhs, ops[7].microOp, rhs);
            }

            case MicroInstrOpcode::OpBinaryAmcMemImm:
            {
                const auto lhs = memAmcString(ops[0].reg, ops[1].reg, ops[4].valueU64, ops[5].valueU64, regPrintMode, encoder);
                const auto rhs = hexU64(ops[6].valueU64);
                return naturalBinaryExpression(lhs, ops[7].microOp, rhs);
            }

            case MicroInstrOpcode::OpBinaryMemReg:
            {
                const auto lhs = memBaseOffsetString(ops[0].reg, ops[4].valueU64, regPrintMode, encoder);
                const auto rhs = regName(ops[1].reg, regPrintMode, encoder);
                return naturalBinaryExpression(lhs, ops[3].microOp, rhs);
            }

            case MicroInstrOpcode::OpBinaryMemImm:
            {
                const auto lhs = memBaseOffsetString(ops[0].reg, ops[3].valueU64, regPrintMode, encoder);
                const auto rhs = hexU64(ops[4].valueU64);
                return naturalBinaryExpression(lhs, ops[2].microOp, rhs);
            }

            case MicroInstrOpcode::OpBinaryRegRegAmcMem:
            {
                const auto right = memAmcString(ops[2].reg, ops[3].reg, ops[6].valueU64, ops[7].valueU64, regPrintMode, encoder);
                return std::format("{} = {}({}, {})", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken(microOpName(ops[5].microOp)), regName(ops[1].reg, regPrintMode, encoder), right);
            }

            case MicroInstrOpcode::OpBinaryRegRegReg:
            case MicroInstrOpcode::OpBinaryRegRegMem:
            {
                // Three addresses, so the destination is not one of the sources:
                // an infix operator names both of them instead of folding the
                // destination into the left side.
                const auto infixOp = binaryInfixOperator(ops[4].microOp);
                const auto right   = inst.op == MicroInstrOpcode::OpBinaryRegRegMem ? memBaseOffsetString(ops[2].reg, ops[5].valueU64, regPrintMode, encoder) : regName(ops[2].reg, regPrintMode, encoder);
                if (!infixOp.empty())
                    return std::format("{} = {} {} {}", regName(ops[0].reg, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder), infixOp, right);
                return std::format("{} = {}({}, {})", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken(microOpName(ops[4].microOp)), regName(ops[1].reg, regPrintMode, encoder), right);
            }

            case MicroInstrOpcode::OpTernaryRegRegReg:
            case MicroInstrOpcode::OpTernaryRegRegMem:
            {
                if (isFusedFloatMicroOp(ops[4].microOp))
                {
                    const auto scalarOp           = scalarFusedFloatOp(ops[4].microOp);
                    const bool productDestination = scalarOp == MicroOp::FloatProductAdd || scalarOp == MicroOp::FloatProductSubtractFrom;
                    const bool subtract           = scalarOp == MicroOp::FloatSubtractProduct || scalarOp == MicroOp::FloatProductSubtractFrom;
                    const auto third              = inst.op == MicroInstrOpcode::OpTernaryRegRegMem ? memBaseOffsetString(ops[2].reg, ops[5].valueU64, regPrintMode, encoder) : regName(ops[2].reg, regPrintMode, encoder);
                    const auto first              = regName(ops[productDestination ? 0 : 1].reg, regPrintMode, encoder);
                    const auto second             = productDestination ? regName(ops[1].reg, regPrintMode, encoder) : third;
                    const auto addend             = productDestination ? third : regName(ops[0].reg, regPrintMode, encoder);
                    return std::format("{} = {}({}, {}, {})", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken(subtract ? "fnma" : "fma"), first, second, addend);
                }
                const auto infixOp = binaryInfixOperator(ops[4].microOp);
                if (!infixOp.empty())
                    return std::format("{} = {} {} {}", regName(ops[0].reg, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder), infixOp, regName(ops[2].reg, regPrintMode, encoder));
                return std::format("{} = {}({}, {}, {})", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken(microOpName(ops[4].microOp)), regName(ops[1].reg, regPrintMode, encoder), regName(ops[2].reg, regPrintMode, encoder), std::format("b{}", opBitsName(ops[3].opBits)));
            }

            case MicroInstrOpcode::VecTestReg:
                return std::format("{}({})", tagInstructionToken("vec.test"), regName(ops[0].reg, regPrintMode, encoder));
            case MicroInstrOpcode::TestRegReg:
                return std::format("{}({}, {})", tagInstructionToken("test"), regName(ops[0].reg, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder));
            case MicroInstrOpcode::TestRegImm:
                return std::format("{}({}, {})", tagInstructionToken("test"), regName(ops[0].reg, regPrintMode, encoder), hexU64(ops[2].valueU64));
            case MicroInstrOpcode::CmpRegReg:
                return std::format("{}({}, {})", tagInstructionToken("cmp"), regName(ops[0].reg, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder));
            case MicroInstrOpcode::CmpRegImm:
                return std::format("{}({}, {})", tagInstructionToken("cmp"), regName(ops[0].reg, regPrintMode, encoder), hexU64(ops[2].valueU64));
            case MicroInstrOpcode::TestMemReg:
                return std::format("{}({}, {})", tagInstructionToken("test"), memBaseOffsetString(ops[0].reg, ops[3].valueU64, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder));
            case MicroInstrOpcode::TestMemImm:
                return std::format("{}({}, {})", tagInstructionToken("test"), memBaseOffsetString(ops[0].reg, ops[2].valueU64, regPrintMode, encoder), hexU64(ops[3].valueU64));
            case MicroInstrOpcode::CmpMemReg:
                return std::format("{}({}, {})", tagInstructionToken("cmp"), memBaseOffsetString(ops[0].reg, ops[3].valueU64, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder));
            case MicroInstrOpcode::CmpMemImm:
                return std::format("{}({}, {})", tagInstructionToken("cmp"), memBaseOffsetString(ops[0].reg, ops[2].valueU64, regPrintMode, encoder), hexU64(ops[3].valueU64));
            case MicroInstrOpcode::CmpAmcImm:
                return std::format("{}({}, {})", tagInstructionToken("cmp"), memAmcString(ops[0].reg, ops[1].reg, ops[4].valueU64, ops[5].valueU64, regPrintMode, encoder), hexU64(ops[6].valueU64));
            case MicroInstrOpcode::CmpAmcReg:
                return std::format("{}({}, {})", tagInstructionToken("cmp"), memAmcString(ops[0].reg, ops[1].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder), regName(ops[2].reg, regPrintMode, encoder));
            case MicroInstrOpcode::CmpRegAmc:
                return std::format("{}({}, {})", tagInstructionToken("cmp"), regName(ops[0].reg, regPrintMode, encoder), memAmcString(ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder));

            case MicroInstrOpcode::SetCondReg:
                return std::format("{} = {}", regName(ops[0].reg, regPrintMode, encoder), tagInstructionToken(std::format("set{}", condName(ops[1].cpuCond))));
            case MicroInstrOpcode::LoadCondRegReg:
                return std::format("{} = {} {} {}", regName(ops[0].reg, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder), tagInstructionToken("if"), condName(ops[2].cpuCond));

            case MicroInstrOpcode::CallLocal:
            case MicroInstrOpcode::CallExtern:
            case MicroInstrOpcode::TailCall:
                return std::format("{} {}", tagInstructionToken(inst.op == MicroInstrOpcode::TailCall ? "jump" : "call"), relocValue.empty() ? "<reloc>" : tagNaturalToken(NaturalTagKind::Function, relocValue));
            case MicroInstrOpcode::CallAlignedIndirect:
            case MicroInstrOpcode::CallIndirect:
                return std::format("{} {}", tagInstructionToken("call"), regName(ops[0].reg, regPrintMode, encoder));
            case MicroInstrOpcode::TailCallIndirect:
                return std::format("{} {}", tagInstructionToken("jump"), regName(ops[0].reg, regPrintMode, encoder));

            case MicroInstrOpcode::JumpReg:
                return std::format("{} {}", tagInstructionToken("jump"), regName(ops[0].reg, regPrintMode, encoder));
            case MicroInstrOpcode::JumpCond:
                if (isUnconditionalJump(ops[0].cpuCond))
                {
                    return tagInstructionToken("jump");
                }
                return std::format("{} {} {}", tagInstructionToken("if"), condName(ops[0].cpuCond), tagInstructionToken("jump"));
            case MicroInstrOpcode::JumpCondImm:
                if (isUnconditionalJump(ops[0].cpuCond))
                    return std::format("{} {}", tagInstructionToken("jump"), ops[2].valueU64);
                return std::format("{} {} {} {}", tagInstructionToken("if"), condName(ops[0].cpuCond), tagInstructionToken("jump"), ops[2].valueU64);

            case MicroInstrOpcode::Ret:
                return tagInstructionToken("ret");
            case MicroInstrOpcode::Trap:
                return tagInstructionToken("trap");
            case MicroInstrOpcode::Breakpoint:
                return tagInstructionToken("breakpoint");
            case MicroInstrOpcode::CpuId:
                return tagInstructionToken("cpuid");
            case MicroInstrOpcode::XGetBv:
                return tagInstructionToken("xgetbv");
            case MicroInstrOpcode::VecClmulXorPair:
            case MicroInstrOpcode::VecClmulXorQuad:
                return std::format("{} [{}], [{}], [{}], {}, {}",
                                   tagInstructionToken(inst.op == MicroInstrOpcode::VecClmulXorQuad ? "vclmulxor4x128" : "vclmulxor2x128"),
                                   regName(ops[0].reg, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder),
                                   regName(ops[2].reg, regPrintMode, encoder), ops[3].valueU64, ops[4].valueU64);
            case MicroInstrOpcode::VecClmulXorQuadRun:
                return std::format("{} [{}], [{}], {}, {}",
                                   tagInstructionToken("vclmulxor4x128run"),
                                   regName(ops[0].reg, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder),
                                   regName(ops[2].reg, regPrintMode, encoder), ops[3].valueU64);
            case MicroInstrOpcode::VecWeightedByteSums:
                return std::format("{} [{}], [{}], {}",
                                   tagInstructionToken("vweightedbytesums"),
                                   regName(ops[0].reg, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder),
                                   regName(ops[2].reg, regPrintMode, encoder));
            case MicroInstrOpcode::VecCarrylessProductSum16:
                return std::format("{} [{}], [{}], [{}]",
                                   tagInstructionToken("vclmulsum16x128"),
                                   regName(ops[0].reg, regPrintMode, encoder), regName(ops[1].reg, regPrintMode, encoder),
                                   regName(ops[2].reg, regPrintMode, encoder));
            case MicroInstrOpcode::Prefetch:
                return std::format("{} [{}]", tagInstructionToken("prefetch"), regName(ops[0].reg, regPrintMode, encoder));
            case MicroInstrOpcode::Push:
                return std::format("{} {}", tagInstructionToken("push"), regName(ops[0].reg, regPrintMode, encoder));
            case MicroInstrOpcode::Pop:
                return std::format("{} {}", tagInstructionToken("pop"), regName(ops[0].reg, regPrintMode, encoder));
            default:
                return opcodeName(inst.op);
        }
    }

    struct NaturalTokenContext
    {
        const TaskContext*              taskContext          = nullptr;
        const LangSpec*                 langSpec             = nullptr;
        const std::unordered_set<Utf8>* concreteRegs         = nullptr;
        const std::unordered_set<Utf8>* virtualRegs          = nullptr;
        const std::optional<Utf8>*      jumpTargetInstIndex  = nullptr;
        size_t                          jumpTargetIndexStart = std::string_view::npos;
        bool                            expectCallTarget     = false;
    };

    void appendNaturalToken(Utf8& out, NaturalTokenContext& tokenContext, std::string_view token, size_t tokenStart)
    {
        SWC_ASSERT(tokenContext.taskContext);
        SWC_ASSERT(tokenContext.langSpec);
        SWC_ASSERT(tokenContext.concreteRegs);
        SWC_ASSERT(tokenContext.virtualRegs);
        SWC_ASSERT(tokenContext.jumpTargetInstIndex);

        if (tokenStart == tokenContext.jumpTargetIndexStart && tokenContext.jumpTargetInstIndex->has_value() && token == **tokenContext.jumpTargetInstIndex)
        {
            out += token;
            return;
        }

        const Utf8 tokenStr(token);
        if (isRelocationImmediateToken(*tokenContext.langSpec, token))
        {
            out += token;
        }
        else if (tokenContext.expectCallTarget)
        {
            if (tokenContext.virtualRegs->contains(tokenStr))
                out += token;
            else if (tokenContext.concreteRegs->contains(tokenStr))
                out += token;
            else
                out += token;
            tokenContext.expectCallTarget = false;
        }
        else if (tokenContext.virtualRegs->contains(tokenStr))
        {
            out += token;
        }
        else if (tokenContext.concreteRegs->contains(tokenStr))
        {
            out += token;
        }
        else if (Utf8Helper::isHexToken(token))
        {
            out += token;
        }
        else if (isJumpLabelToken(*tokenContext.langSpec, token))
        {
            out += token;
        }
        else if (isNaturalTypeBitsToken(*tokenContext.langSpec, token))
        {
            out += token;
        }
        else if (isNaturalTypeCastArrowToken(token))
        {
            out += token;
        }
        else if (isNaturalLogicToken(token))
        {
            out += token;
        }
        else
        {
            out += token;
        }
    }

    void appendNaturalColumn(Utf8& out, const TaskContext& ctx, Utf8 value, const std::unordered_set<Utf8>& concreteRegs, const std::unordered_set<Utf8>& virtualRegs, const std::optional<Utf8>& jumpTargetInstIndex)
    {
        const auto&         langSpec             = ctx.global().langSpec();
        size_t              jumpTargetIndexStart = std::string_view::npos;
        NaturalTokenContext tokenContext;
        tokenContext.taskContext         = &ctx;
        tokenContext.langSpec            = &langSpec;
        tokenContext.concreteRegs        = &concreteRegs;
        tokenContext.virtualRegs         = &virtualRegs;
        tokenContext.jumpTargetInstIndex = &jumpTargetInstIndex;
        if (jumpTargetInstIndex)
        {
            value += " ";
            jumpTargetIndexStart = value.size();
            value += *jumpTargetInstIndex;
        }
        tokenContext.jumpTargetIndexStart = jumpTargetIndexStart;

        size_t pos = 0;
        while (pos < value.size())
        {
            if (value[pos] == K_NATURAL_TAG_BEGIN && pos + 2 < value.size())
            {
                const char kind = value[pos + 1];
                size_t     end  = pos + 2;
                while (end < value.size() && value[end] != K_NATURAL_TAG_END)
                    ++end;

                if (end < value.size())
                {
                    const std::string_view token = value.subView(pos + 2, end - (pos + 2));
                    switch (static_cast<NaturalTagKind>(kind))
                    {
                        case NaturalTagKind::Instruction:
                            out += token;
                            tokenContext.expectCallTarget = token == "call";
                            break;

                        case NaturalTagKind::Compiler:
                            out += token;
                            tokenContext.expectCallTarget = false;
                            break;

                        case NaturalTagKind::Function:
                            out += token;
                            tokenContext.expectCallTarget = false;
                            break;

                        case NaturalTagKind::Constant:
                            out += token;
                            tokenContext.expectCallTarget = false;
                            break;

                        default:
                            out += token;
                            tokenContext.expectCallTarget = false;
                            break;
                    }

                    pos = end + 1;
                    continue;
                }
            }

            if (std::isspace(static_cast<unsigned char>(value[pos])))
            {
                const size_t start = pos;
                while (pos < value.size() && std::isspace(static_cast<unsigned char>(value[pos])))
                    ++pos;
                out += value.subView(start, pos - start);
                continue;
            }

            if (value[pos] == '<')
            {
                size_t end = pos + 1;
                while (end < value.size() && !std::isspace(static_cast<unsigned char>(value[end])) && value[end] != '>')
                    ++end;
                if (end < value.size() && value[end] == '>')
                {
                    const auto token = value.subView(pos, end - pos + 1);
                    appendNaturalToken(out, tokenContext, token, pos);
                    pos = end + 1;
                    continue;
                }
            }

            const char c = value[pos];
            if (std::ispunct(static_cast<unsigned char>(c)) && c != '_' && c != '%' && c != 'x' && c != ':')
            {
                if (pos + 2 < value.size())
                {
                    const auto three = value.subView(pos, 3);
                    if (three == "<<=" || three == ">>=")
                    {
                        appendNaturalToken(out, tokenContext, three, pos);
                        pos += 3;
                        continue;
                    }
                }

                if (pos + 1 < value.size())
                {
                    const auto two = value.subView(pos, 2);
                    if (two == "+=" || two == "-=" || two == "*=" || two == "/=" || two == "%=" || two == "&=" || two == "|=" || two == "^=" || two == "<<" || two == ">>" || two == "<-")
                    {
                        appendNaturalToken(out, tokenContext, two, pos);
                        pos += 2;
                        continue;
                    }
                }

                appendNaturalToken(out, tokenContext, value.subView(pos, 1), pos);
                ++pos;
                continue;
            }

            const size_t start = pos;
            while (pos < value.size())
            {
                const char cc = value[pos];
                if (std::isspace(static_cast<unsigned char>(cc)))
                    break;
                if (std::ispunct(static_cast<unsigned char>(cc)) && cc != '_' && cc != '%' && cc != 'x' && cc != ':')
                    break;
                ++pos;
            }

            appendNaturalToken(out, tokenContext, value.subView(start, pos - start), start);
        }
    }

    void appendColumnSeparator(Utf8& out)
    {
        out += " | ";
    }

    size_t visibleTextLengthNoAnsi(std::string_view value)
    {
        size_t len = 0;
        for (size_t i = 0; i < value.size();)
        {
            if (value[i] == '\x1B' && i + 1 < value.size() && value[i + 1] == '[')
            {
                i += 2;
                while (i < value.size() && value[i] != 'm')
                    ++i;
                if (i < value.size())
                    ++i;
                continue;
            }

            ++len;
            ++i;
        }

        return len;
    }

    void padLeftColumnToWidth(Utf8& out, size_t lineColumnStart, uint32_t width)
    {
        if (lineColumnStart > out.size())
            return;

        const std::string_view lineColumn = out.view().substr(lineColumnStart);
        const size_t           used       = visibleTextLengthNoAnsi(lineColumn);
        if (used >= width)
            return;

        out.append(width - used, ' ');
    }

    void appendRegister(Utf8& out, MicroReg reg, MicroRegPrintMode regPrintMode, const Encoder* encoder)
    {
        out += regName(reg, regPrintMode, encoder);
    }

    void appendMemBaseOffset(Utf8& out, MicroReg baseReg, uint64_t offset, MicroRegPrintMode regPrintMode, const Encoder* encoder)
    {
        out += "[";
        appendRegister(out, baseReg, regPrintMode, encoder);
        if (offset != 0)
        {
            out += " + ";
            out += hexU64(offset);
        }
        out += "]";
    }

    void appendMemAmc(Utf8& out, MicroReg baseReg, MicroReg mulReg, uint64_t mulValue, uint64_t addValue, MicroRegPrintMode regPrintMode, const Encoder* encoder)
    {
        out += "[";
        if (!baseReg.isNoBase())
            appendRegister(out, baseReg, regPrintMode, encoder);

        if (!mulReg.isNoBase())
        {
            if (!baseReg.isNoBase())
                out += " + ";
            appendRegister(out, mulReg, regPrintMode, encoder);
            if (mulValue != 1)
            {
                out += " * ";
                out += hexU64(mulValue);
            }
        }

        if (addValue != 0)
        {
            if (!baseReg.isNoBase() || !mulReg.isNoBase())
                out += " + ";
            out += hexU64(addValue);
        }

        if (baseReg.isNoBase() && mulReg.isNoBase() && addValue == 0)
            out += "0";

        out += "]";
    }

    void appendSep(Utf8& out)
    {
        out += ", ";
    }

    void appendTypeBits(Utf8& out, MicroOpBits bits)
    {
        out += std::format("b{}", opBitsName(bits));
    }

    void appendTypeBitsCast(Utf8& out, MicroOpBits dstBits, MicroOpBits srcBits)
    {
        out += std::format("b{} <- b{}", opBitsName(dstBits), opBitsName(srcBits));
    }

    void appendImmediate(Utf8& out, std::string_view value, bool hasImmediateRelocation)
    {
        if (hasImmediateRelocation)
            out += std::format("<{}>", value);
        else
            out += value;
    }

    void appendRegRegBits(Utf8& out, const MicroInstrOperand* ops, uint32_t regA, uint32_t regB, uint32_t bits, MicroRegPrintMode regPrintMode, const Encoder* encoder)
    {
        appendRegister(out, ops[regA].reg, regPrintMode, encoder);
        appendSep(out);
        appendRegister(out, ops[regB].reg, regPrintMode, encoder);
        appendSep(out);
        appendTypeBits(out, ops[bits].opBits);
    }

    void appendRegImmBits(Utf8& out, const MicroInstrOperand* ops, uint32_t reg, uint32_t bits, uint32_t imm, MicroRegPrintMode regPrintMode, const Encoder* encoder, bool hasImmediateRelocation = false)
    {
        appendRegister(out, ops[reg].reg, regPrintMode, encoder);
        appendSep(out);
        appendTypeBits(out, ops[bits].opBits);
        appendSep(out);
        appendImmediate(out, hexU64(ops[imm].valueU64), hasImmediateRelocation);
    }

    void appendRegNumberBits(Utf8& out, const MicroInstrOperand* ops, uint32_t reg, uint32_t number, uint32_t bits, MicroRegPrintMode regPrintMode, const Encoder* encoder, bool hasImmediateRelocation = false)
    {
        appendRegister(out, ops[reg].reg, regPrintMode, encoder);
        appendSep(out);
        appendImmediate(out, hexU64(ops[number].valueU64), hasImmediateRelocation);
        appendSep(out);
        appendTypeBits(out, ops[bits].opBits);
    }

    void appendRegMemBits(Utf8& out, const MicroInstrOperand* ops, uint32_t reg, uint32_t baseReg, uint32_t bits, uint32_t offset, MicroRegPrintMode regPrintMode, const Encoder* encoder)
    {
        appendRegister(out, ops[reg].reg, regPrintMode, encoder);
        appendSep(out);
        appendMemBaseOffset(out, ops[baseReg].reg, ops[offset].valueU64, regPrintMode, encoder);
        appendSep(out);
        appendTypeBits(out, ops[bits].opBits);
    }

    void appendMemRegBits(Utf8& out, const MicroInstrOperand* ops, uint32_t baseReg, uint32_t reg, uint32_t bits, uint32_t offset, MicroRegPrintMode regPrintMode, const Encoder* encoder)
    {
        appendMemBaseOffset(out, ops[baseReg].reg, ops[offset].valueU64, regPrintMode, encoder);
        appendSep(out);
        appendRegister(out, ops[reg].reg, regPrintMode, encoder);
        appendSep(out);
        appendTypeBits(out, ops[bits].opBits);
    }

    void appendMemImmBits(Utf8& out, const MicroInstrOperand* ops, uint32_t baseReg, uint32_t bits, uint32_t offset, uint32_t imm, MicroRegPrintMode regPrintMode, const Encoder* encoder, bool hasImmediateRelocation = false)
    {
        appendMemBaseOffset(out, ops[baseReg].reg, ops[offset].valueU64, regPrintMode, encoder);
        appendSep(out);
        appendImmediate(out, hexU64(ops[imm].valueU64), hasImmediateRelocation);
        appendSep(out);
        appendTypeBits(out, ops[bits].opBits);
    }

    void appendRegRegCastBits(Utf8& out, const MicroInstrOperand* ops, uint32_t regA, uint32_t regB, uint32_t dstBits, uint32_t srcBits, MicroRegPrintMode regPrintMode, const Encoder* encoder)
    {
        appendRegister(out, ops[regA].reg, regPrintMode, encoder);
        appendSep(out);
        appendRegister(out, ops[regB].reg, regPrintMode, encoder);
        appendSep(out);
        appendTypeBitsCast(out, ops[dstBits].opBits, ops[srcBits].opBits);
    }

    void appendRegMemCastBits(Utf8& out, const MicroInstrOperand* ops, uint32_t reg, uint32_t baseReg, uint32_t dstBits, uint32_t srcBits, uint32_t offset, MicroRegPrintMode regPrintMode, const Encoder* encoder)
    {
        appendRegister(out, ops[reg].reg, regPrintMode, encoder);
        appendSep(out);
        appendMemBaseOffset(out, ops[baseReg].reg, ops[offset].valueU64, regPrintMode, encoder);
        appendSep(out);
        appendTypeBitsCast(out, ops[dstBits].opBits, ops[srcBits].opBits);
    }

    uint32_t computeInstructionIndexWidth(uint32_t numInstructions)
    {
        uint32_t width = 1;
        while (numInstructions >= 10)
        {
            numInstructions /= 10;
            ++width;
        }

        return std::max<uint32_t>(3, width);
    }

    Utf8 formatInstructionIndex(uint32_t index, uint32_t width)
    {
        return std::format("{:0{}}", index, width);
    }

    Utf8 unknownInstructionIndex(uint32_t width)
    {
        return {width, '?'};
    }

    void trimTrailingSpaces(Utf8& out)
    {
        while (!out.empty() && out.back() == ' ')
            out.pop_back();
    }

    std::string_view relocationKindName(const MicroRelocation& relocation)
    {
        switch (relocation.kind)
        {
            case MicroRelocation::Kind::ForeignFunctionAddress:
                return "foreign";
            case MicroRelocation::Kind::ConstantAddress:
                return "constant";
            case MicroRelocation::Kind::LocalFunctionAddress:
                return "local";
            case MicroRelocation::Kind::CompilerAddress:
                return "compiler";
            case MicroRelocation::Kind::GlobalZeroAddress:
                return "global-zero";
            case MicroRelocation::Kind::GlobalInitAddress:
                return "global-init";
        }

        SWC_UNREACHABLE();
    }

    Utf8 relocationTargetDebugValue(const TaskContext& ctx, const MicroRelocation& relocation)
    {
        if (relocation.constantRef.isValid())
        {
            const ConstantValue& cst = ctx.cstMgr().get(relocation.constantRef);
            if (cst.typeRef().isValid())
            {
                const TypeInfo& typeInfo = ctx.typeMgr().get(cst.typeRef());
                return std::format("{}", typeInfo.toName(ctx));
            }

            return cst.toString(ctx);
        }

        if (relocation.targetSymbol)
            return relocation.targetSymbol->name(ctx);

        if (relocation.kind == MicroRelocation::Kind::CompilerAddress)
            return std::format("compiler+0x{:X}", relocation.targetAddress);
        if (relocation.kind == MicroRelocation::Kind::GlobalZeroAddress)
            return std::format("global_zero+0x{:X}", relocation.targetAddress);
        if (relocation.kind == MicroRelocation::Kind::GlobalInitAddress)
            return std::format("global_init+0x{:X}", relocation.targetAddress);

        if (relocation.targetAddress == MicroRelocation::K_SELF_ADDRESS)
            return "<self>";

        if (relocation.targetAddress)
            return std::format("0x{:X}", relocation.targetAddress);

        return "<unknown>";
    }

    Utf8 clampPreview(const Utf8& value, const uint32_t maxChars = K_CONSTANT_PREVIEW_MAX_CHARS)
    {
        return Utf8Helper::truncate(value, {.maxChars = maxChars});
    }

    Utf8 quotedConstantPreview(Utf8 escaped)
    {
        constexpr uint32_t kQuotedPreviewMaxContentChars = K_CONSTANT_PREVIEW_MAX_CHARS > 5 ? K_CONSTANT_PREVIEW_MAX_CHARS - 5 : 1;
        if (Utf8Helper::countChars(escaped.view()) > kQuotedPreviewMaxContentChars)
            escaped = clampPreview(escaped, kQuotedPreviewMaxContentChars);

        Utf8 preview;
        preview += '"';
        preview += escaped;
        preview += '"';
        return preview;
    }

    Utf8 escapeConstantPreview(std::string_view value)
    {
        Utf8 result;
        result.reserve(value.size());
        for (const char c : value)
        {
            switch (c)
            {
                case '\r':
                    result += "\\r";
                    break;
                case '\n':
                    result += "\\n";
                    break;
                case '\t':
                    result += "\\t";
                    break;
                case '"':
                    result += "\\\"";
                    break;
                default:
                    if (std::iscntrl(static_cast<unsigned char>(c)))
                        result += '?';
                    else
                        result += c;
                    break;
            }
        }

        return result;
    }

    Utf8 constantNaturalPreview(const TaskContext& ctx, const ConstantValue& cst)
    {
        if (cst.typeRef().isValid())
        {
            const TypeInfo& typeInfo = ctx.typeMgr().get(cst.typeRef());
            if (typeInfo.isString() && cst.isStruct(cst.typeRef()))
            {
                const auto* value = cst.getStruct<Runtime::String>(cst.typeRef());
                return quotedConstantPreview(escapeConstantPreview(Utf8{*value}));
            }
        }

        if (cst.isString())
            return quotedConstantPreview(escapeConstantPreview(cst.getString()));

        return clampPreview(escapeConstantPreview(cst.toString(ctx)));
    }

    Utf8 relocationTargetConstantNaturalValue(const TaskContext& ctx, const MicroRelocation& relocation)
    {
        const ConstantValue& cst     = ctx.cstMgr().get(relocation.constantRef);
        Utf8                 preview = constantNaturalPreview(ctx, cst);
        if (!cst.typeRef().isValid())
            return preview;

        const TypeInfo& typeInfo = ctx.typeMgr().get(cst.typeRef());
        if (preview.empty())
            return std::format("{}", typeInfo.toName(ctx));

        return std::format("{} = {}", typeInfo.toName(ctx), preview);
    }

    Utf8 relocationTargetNaturalValue(const TaskContext& ctx, const MicroRelocation& relocation)
    {
        if (relocation.constantRef.isValid())
            return relocationTargetConstantNaturalValue(ctx, relocation);

        if (relocation.targetSymbol)
        {
            if (relocation.targetSymbol->isFunction())
                return relocation.targetSymbol->getFullScopedName(ctx);
            return relocation.targetSymbol->name(ctx);
        }

        if (relocation.kind == MicroRelocation::Kind::CompilerAddress)
            return std::format("compiler+0x{:X}", relocation.targetAddress);
        if (relocation.kind == MicroRelocation::Kind::GlobalZeroAddress)
            return std::format("global_zero+0x{:X}", relocation.targetAddress);
        if (relocation.kind == MicroRelocation::Kind::GlobalInitAddress)
            return std::format("global_init+0x{:X}", relocation.targetAddress);

        if (relocation.targetAddress == MicroRelocation::K_SELF_ADDRESS)
            return "<self>";

        if (relocation.targetAddress)
            return std::format("0x{:X}", relocation.targetAddress);

        return "<unknown>";
    }

    Utf8 relocationTargetCallAddressValue(const MicroRelocation& relocation)
    {
        if (relocation.targetAddress == MicroRelocation::K_SELF_ADDRESS)
            return "<self>";

        if (relocation.targetAddress)
            return hexU64(relocation.targetAddress);

        if (relocation.targetSymbol && relocation.targetSymbol->isFunction())
        {
            const auto& targetFunction = relocation.targetSymbol->cast<SymbolFunction>();
            if (const void* patchAddress = targetFunction.jitPatchAddress())
                return hexU64(reinterpret_cast<uint64_t>(patchAddress));
            if (const void* entryAddress = targetFunction.jitEntryAddress())
                return hexU64(reinterpret_cast<uint64_t>(entryAddress));
        }

        return "0x0";
    }

    void appendInstructionRelocationOrigin(Utf8& out, const TaskContext& ctx, const MicroRelocation* relocation)
    {
        if (!relocation)
            return;

        trimTrailingSpaces(out);
        out += "  ";
        out += std::format("// reloc = {} = {}", relocationKindName(*relocation), relocationTargetDebugValue(ctx, *relocation));
    }

    bool appendInstructionDebugInfo(Utf8& out, const TaskContext& ctx, const MicroInstr& inst, uint32_t instructionIndexWidth, std::unordered_set<uint64_t>& seenDebugLines)
    {
        ResolvedDebugSourceInfo resolvedLocation;
        if (!tryGetInstructionSourceLine(ctx, inst, resolvedLocation))
            return false;

        const uint32_t    sourceLine = resolvedLocation.codeRange.line;
        const SourceView* srcView    = resolvedLocation.codeRange.srcView;
        const uint64_t    fileKey    = resolvedLocation.sourceFile ? resolvedLocation.sourceFile->ref().get() : (srcView ? srcView->ref().get() : 0);
        const uint64_t    debugKey   = (fileKey << 32) | static_cast<uint64_t>(sourceLine);
        if (seenDebugLines.contains(debugKey))
            return false;
        seenDebugLines.insert(debugKey);

        out += std::format("{:0{}}", sourceLine, instructionIndexWidth);
        out += " ";
        SWC_ASSERT(srcView != nullptr);
        Utf8 codeLine = srcView->codeLine(ctx, sourceLine);
        codeLine.trim();
        out += codeLine;
        out += '\n';
        return true;
    }
}

Utf8 MicroPrinter::format(const TaskContext& ctx, const MicroStorage& instructions, const MicroOperandStorage& operands, MicroRegPrintMode regPrintMode, const Encoder* encoder, const MicroBuilder* builder)
{
    Utf8                                                      out;
    const auto&                                               storeOps = operands;
    auto                                                      view     = instructions.view();
    std::unordered_set<uint64_t>                              seenDebugLines;
    std::unordered_map<MicroLabelRef, MicroInstrRef>          labelInstructionIndexByRef;
    std::unordered_map<MicroInstrRef, const MicroRelocation*> relocationByInstructionRef;
    if (builder)
    {
        for (const auto& reloc : builder->codeRelocations())
        {
            if (reloc.instructionRef.isInvalid())
                continue;

            const MicroInstr* inst = instructions.ptr(reloc.instructionRef);
            if (!inst)
                continue;
            relocationByInstructionRef[reloc.instructionRef] = &reloc;
        }
    }

    const uint32_t indexWidth        = computeInstructionIndexWidth(instructions.count());
    const uint32_t printedIndexWidth = computeInstructionIndexWidth(instructions.count());

    for (auto it = view.begin(); it != view.end(); ++it)
    {
        const MicroInstr& inst = *it;
        if (inst.op != MicroInstrOpcode::Label || inst.numOperands < 1)
            continue;

        const MicroInstrOperand* ops = inst.ops(storeOps);
        const MicroLabelRef      labelRef(static_cast<uint32_t>(ops[0].valueU64));
        labelInstructionIndexByRef[labelRef] = it.current;
    }

    for (const auto& it : view)
    {
        if (appendInstructionDebugInfo(out, ctx, it, indexWidth, seenDebugLines))
            break;
    }

    uint32_t printedIndex = 0;
    for (auto it = view.begin(); it != view.end(); ++it)
    {
        ++printedIndex;
        const MicroInstrRef      instRef = it.current;
        const MicroInstr&        inst    = *it;
        const MicroInstrOperand* ops     = inst.numOperands ? inst.ops(storeOps) : nullptr;
        appendInstructionDebugInfo(out, ctx, inst, indexWidth, seenDebugLines);
        const auto             relocIt               = relocationByInstructionRef.find(instRef);
        const MicroRelocation* instructionRelocation = relocIt != relocationByInstructionRef.end() ? relocIt->second : nullptr;

        const bool hasInlineCallRelocation = instructionRelocation &&
                                             (inst.op == MicroInstrOpcode::CallLocal || inst.op == MicroInstrOpcode::CallExtern || inst.op == MicroInstrOpcode::TailCall);
        const bool               hasInlineRelocation     = hasInlineCallRelocation || (instructionRelocation && inst.op == MicroInstrOpcode::LoadRegPtrReloc);
        const Utf8               inlineRelocNaturalValue = hasInlineRelocation ? relocationTargetNaturalValue(ctx, *instructionRelocation) : Utf8{};
        const Utf8               inlineCallRelocValue    = hasInlineCallRelocation ? relocationTargetCallAddressValue(*instructionRelocation) : Utf8{};
        auto                     natural                 = naturalInstruction(inst, ops, regPrintMode, encoder, inlineRelocNaturalValue);
        std::optional<Utf8>      naturalJumpTargetIndex;
        std::unordered_set<Utf8> concreteRegs;
        std::unordered_set<Utf8> virtualRegs;
        if (inst.numOperands)
        {
            const auto useDef = inst.collectUseDef(storeOps, encoder);
            for (const auto reg : useDef.uses)
                classifyRegToken(concreteRegs, virtualRegs, reg, regPrintMode, encoder);
            for (const auto reg : useDef.defs)
                classifyRegToken(concreteRegs, virtualRegs, reg, regPrintMode, encoder);
        }

        if (inst.op == MicroInstrOpcode::JumpCond && inst.numOperands >= 3)
        {
            const MicroLabelRef labelRef(static_cast<uint32_t>(ops[2].valueU64));
            const auto          labelIt = labelInstructionIndexByRef.find(labelRef);
            if (labelIt != labelInstructionIndexByRef.end())
                naturalJumpTargetIndex = formatInstructionIndex(labelIt->second.get(), indexWidth);
            else
                naturalJumpTargetIndex = unknownInstructionIndex(indexWidth);
        }

        const bool isLabelLine = inst.op == MicroInstrOpcode::Label;
        out += formatInstructionIndex(printedIndex, printedIndexWidth);
        out += " ";
        out += formatInstructionIndex(instRef.get(), indexWidth);
        out += "  ";
        const size_t leftColumnStart = out.size();

        if (isLabelLine)
        {
            out += '\n';
            continue;
        }

        out += std::format("{:>{}}", opcodeName(inst.op), opcodeColumnWidth());
        out += " ";

        switch (inst.op)
        {
            case MicroInstrOpcode::End:
            case MicroInstrOpcode::Nop:
            case MicroInstrOpcode::Ret:
            case MicroInstrOpcode::Trap:
            case MicroInstrOpcode::CpuId:
            case MicroInstrOpcode::XGetBv:
            case MicroInstrOpcode::Breakpoint:
                break;

            case MicroInstrOpcode::Push:
            case MicroInstrOpcode::Pop:
            case MicroInstrOpcode::Prefetch:
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                break;

            case MicroInstrOpcode::VecClmulXorPair:
            case MicroInstrOpcode::VecClmulXorQuad:
                for (uint8_t operandIndex = 0; operandIndex < 3; ++operandIndex)
                {
                    appendRegister(out, ops[operandIndex].reg, regPrintMode, encoder);
                    out += ", ";
                }
                out += std::format("{}, {}", ops[3].valueU64, ops[4].valueU64);
                break;

            case MicroInstrOpcode::VecWeightedByteSums:
            case MicroInstrOpcode::VecClmulXorQuadRun:
            case MicroInstrOpcode::VecCarrylessProductSum16:
                for (uint8_t operandIndex = 0; operandIndex < 3; ++operandIndex)
                {
                    if (operandIndex)
                        out += ", ";
                    appendRegister(out, ops[operandIndex].reg, regPrintMode, encoder);
                }
                if (inst.op == MicroInstrOpcode::VecClmulXorQuadRun)
                    out += std::format(", {}", ops[3].valueU64);
                break;

            case MicroInstrOpcode::JumpReg:
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                for (uint8_t operandIndex = 1; operandIndex < inst.numOperands; ++operandIndex)
                {
                    appendSep(out);
                    out += std::format("L{}", ops[operandIndex].valueU64);
                }
                break;

            case MicroInstrOpcode::LoadLabelAddress:
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                out += std::format("L{}", ops[1].valueU64);
                break;

            case MicroInstrOpcode::JumpTableData:
                for (uint8_t operandIndex = 0; operandIndex < inst.numOperands; ++operandIndex)
                {
                    if (operandIndex)
                        appendSep(out);
                    out += std::format("L{}", ops[operandIndex].valueU64);
                }
                break;

            case MicroInstrOpcode::VecTestReg:
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendTypeBits(out, ops[1].opBits);
                break;

            case MicroInstrOpcode::SanityIntDivision:
            case MicroInstrOpcode::SubtractBorrowRegReg:
            case MicroInstrOpcode::LoadHighByteRegReg:
            case MicroInstrOpcode::LoadRegReg:
            case MicroInstrOpcode::TestRegReg:
            case MicroInstrOpcode::CmpRegReg:
                appendRegRegBits(out, ops, 0, 1, 2, regPrintMode, encoder);
                break;

            case MicroInstrOpcode::SanityInvalidate:
            case MicroInstrOpcode::SanityRelease:
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                out += std::format("{}", ops[1].valueU64);
                break;

            case MicroInstrOpcode::CallAlignedIndirect:
            case MicroInstrOpcode::CallIndirect:
            case MicroInstrOpcode::TailCallIndirect:
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                out += callConvName(ops[1].callConv);
                break;

            case MicroInstrOpcode::CallLocal:
            case MicroInstrOpcode::CallExtern:
            case MicroInstrOpcode::TailCall:
                out += callConvName(ops[0].callConv);
                appendSep(out);
                appendImmediate(out, inlineCallRelocValue.empty() ? "reloc" : inlineCallRelocValue, hasInlineRelocation);
                break;

            case MicroInstrOpcode::JumpCond:
                if (!isUnconditionalJump(ops[0].cpuCond))
                {
                    out += condName(ops[0].cpuCond);
                    appendSep(out);
                    appendTypeBits(out, ops[1].opBits);
                }
                else
                {
                    out += "jump";
                }
                if (inst.numOperands >= 3)
                {
                    const MicroLabelRef labelRef(static_cast<uint32_t>(ops[2].valueU64));
                    out += " ";
                    const auto labelIt = labelInstructionIndexByRef.find(labelRef);
                    if (labelIt != labelInstructionIndexByRef.end())
                        out += formatInstructionIndex(labelIt->second.get(), indexWidth);
                    else
                        out += unknownInstructionIndex(indexWidth);
                }
                break;

            case MicroInstrOpcode::JumpCondImm:
                if (!isUnconditionalJump(ops[0].cpuCond))
                {
                    out += condName(ops[0].cpuCond);
                    appendSep(out);
                    appendTypeBits(out, ops[1].opBits);
                    appendSep(out);
                }
                else
                {
                    out += "jump";
                    appendSep(out);
                }
                out += "to=";
                appendImmediate(out, std::format("{}", ops[2].valueU64), false);
                break;

            case MicroInstrOpcode::AddCarryRegImm:
            case MicroInstrOpcode::SubtractBorrowRegImm:
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendTypeBits(out, ops[1].opBits);
                appendSep(out);
                appendImmediate(out, hexU64(ops[2].valueU64), false);
                break;

            case MicroInstrOpcode::VecGatherS32:
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendRegister(out, ops[1].reg, regPrintMode, encoder);
                appendSep(out);
                appendRegister(out, ops[2].reg, regPrintMode, encoder);
                break;

            case MicroInstrOpcode::LoadRegImm:
            case MicroInstrOpcode::LoadRegPtrImm:
                appendRegImmBits(out, ops, 0, 1, 2, regPrintMode, encoder, false);
                break;

            case MicroInstrOpcode::LoadRegPtrReloc:
                appendRegImmBits(out, ops, 0, 1, 2, regPrintMode, encoder, hasInlineRelocation);
                break;

            case MicroInstrOpcode::LoadRegTlsSlot:
            case MicroInstrOpcode::LoadRegThreadMem:
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendRegister(out, ops[1].reg, regPrintMode, encoder);
                break;

            case MicroInstrOpcode::LoadRegMem:
            case MicroInstrOpcode::LoadVolatileRegMem:
            case MicroInstrOpcode::LoadAddrRegMem:
            case MicroInstrOpcode::LoadVecRegMem:
                appendRegMemBits(out, ops, 0, 1, 2, 3, regPrintMode, encoder);
                break;

            case MicroInstrOpcode::CompareExchangeRegMemReg:
                out += "cmpxchg";
                appendSep(out);
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendMemRegBits(out, ops, 1, 2, 3, 4, regPrintMode, encoder);
                break;

            case MicroInstrOpcode::LoadSignedExtRegMem:
            case MicroInstrOpcode::LoadZeroExtRegMem:
                appendRegMemCastBits(out, ops, 0, 1, 2, 3, 4, regPrintMode, encoder);
                break;

            case MicroInstrOpcode::LoadSignedExtAmcRegMem:
            case MicroInstrOpcode::LoadZeroExtAmcRegMem:
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendMemAmc(out, ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder);
                appendSep(out);
                appendTypeBitsCast(out, ops[3].opBits, ops[4].opBits);
                break;

            case MicroInstrOpcode::LoadSignedExtRegReg:
            case MicroInstrOpcode::LoadZeroExtRegReg:
                appendRegRegCastBits(out, ops, 0, 1, 2, 3, regPrintMode, encoder);
                break;

            case MicroInstrOpcode::LoadAmcRegMem:
            case MicroInstrOpcode::LoadAddrAmcRegMem:
            case MicroInstrOpcode::CmpRegAmc:
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendMemAmc(out, ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder);
                appendSep(out);
                appendTypeBits(out, ops[3].opBits);
                break;

            case MicroInstrOpcode::LoadAmcMemReg:
                appendMemAmc(out, ops[0].reg, ops[1].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder);
                appendSep(out);
                appendRegister(out, ops[2].reg, regPrintMode, encoder);
                appendSep(out);
                appendTypeBitsCast(out, ops[3].opBits, ops[4].opBits);
                break;

            case MicroInstrOpcode::LoadAmcMemImm:
                appendMemAmc(out, ops[0].reg, ops[1].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder);
                appendSep(out);
                appendImmediate(out, hexU64(ops[7].valueU64), false);
                appendSep(out);
                appendTypeBitsCast(out, ops[3].opBits, ops[4].opBits);
                break;

            case MicroInstrOpcode::LoadMemReg:
            case MicroInstrOpcode::StoreVolatileMemReg:
            case MicroInstrOpcode::TestMemReg:
            case MicroInstrOpcode::CmpMemReg:
            case MicroInstrOpcode::StoreVecMemReg:
            case MicroInstrOpcode::StoreZero32MemReg:
                appendMemRegBits(out, ops, 0, 1, 2, 3, regPrintMode, encoder);
                break;

            case MicroInstrOpcode::LoadMemImm:
            case MicroInstrOpcode::TestMemImm:
            case MicroInstrOpcode::CmpMemImm:
                appendMemImmBits(out, ops, 0, 1, 2, 3, regPrintMode, encoder, false);
                break;

            case MicroInstrOpcode::TestRegImm:
            case MicroInstrOpcode::CmpRegImm:
                appendRegNumberBits(out, ops, 0, 2, 1, regPrintMode, encoder, false);
                break;

            case MicroInstrOpcode::CmpAmcImm:
                appendMemAmc(out, ops[0].reg, ops[1].reg, ops[4].valueU64, ops[5].valueU64, regPrintMode, encoder);
                appendSep(out);
                appendImmediate(out, hexU64(ops[6].valueU64), false);
                appendSep(out);
                appendTypeBits(out, ops[2].opBits);
                break;

            case MicroInstrOpcode::CmpAmcReg:
                appendMemAmc(out, ops[0].reg, ops[1].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder);
                appendSep(out);
                appendRegister(out, ops[2].reg, regPrintMode, encoder);
                appendSep(out);
                appendTypeBits(out, ops[4].opBits);
                break;

            case MicroInstrOpcode::SetCondReg:
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                out += condName(ops[1].cpuCond);
                break;

            case MicroInstrOpcode::LoadCondRegReg:
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendRegister(out, ops[1].reg, regPrintMode, encoder);
                appendSep(out);
                out += condName(ops[2].cpuCond);
                appendSep(out);
                appendTypeBits(out, ops[3].opBits);
                break;

            case MicroInstrOpcode::ClearReg:
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendTypeBits(out, ops[1].opBits);
                break;

            case MicroInstrOpcode::OpUnaryMem:
                out += microOpName(ops[2].microOp);
                appendSep(out);
                appendMemBaseOffset(out, ops[0].reg, ops[3].valueU64, regPrintMode, encoder);
                appendSep(out);
                appendTypeBits(out, ops[1].opBits);
                break;

            case MicroInstrOpcode::OpUnaryAmcMem:
                out += unaryAmcMemOpName(ops[7].microOp);
                appendSep(out);
                appendMemAmc(out, ops[0].reg, ops[1].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder);
                appendSep(out);
                appendTypeBits(out, ops[4].opBits);
                break;

            case MicroInstrOpcode::OpUnaryReg:
                out += microOpName(ops[2].microOp);
                appendSep(out);
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendTypeBits(out, ops[1].opBits);
                break;

            case MicroInstrOpcode::OpBinaryRegRegImm:
                out += microOpName(ops[3].microOp);
                appendSep(out);
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendRegister(out, ops[1].reg, regPrintMode, encoder);
                appendSep(out);
                appendImmediate(out, hexU64(ops[4].valueU64), false);
                appendSep(out);
                appendTypeBits(out, ops[2].opBits);
                break;

            case MicroInstrOpcode::OpBinaryRegReg:
            case MicroInstrOpcode::VecUnaryRegReg:
                out += microOpName(ops[3].microOp);
                appendSep(out);
                appendRegRegBits(out, ops, 0, 1, 2, regPrintMode, encoder);
                break;

            case MicroInstrOpcode::OpBinaryRegMem:
                out += microOpName(ops[3].microOp);
                appendSep(out);
                appendRegMemBits(out, ops, 0, 1, 2, 4, regPrintMode, encoder);
                break;

            case MicroInstrOpcode::OpBinaryRegAmcMem:
                out += microOpName(ops[7].microOp);
                appendSep(out);
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendMemAmc(out, ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder);
                appendSep(out);
                appendTypeBits(out, ops[3].opBits);
                break;

            case MicroInstrOpcode::OpBinaryAmcMemReg:
                out += microOpName(ops[7].microOp);
                appendSep(out);
                appendMemAmc(out, ops[0].reg, ops[1].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder);
                appendSep(out);
                appendRegister(out, ops[2].reg, regPrintMode, encoder);
                appendSep(out);
                appendTypeBits(out, ops[4].opBits);
                break;

            case MicroInstrOpcode::OpBinaryAmcMemImm:
                out += microOpName(ops[7].microOp);
                appendSep(out);
                appendMemAmc(out, ops[0].reg, ops[1].reg, ops[4].valueU64, ops[5].valueU64, regPrintMode, encoder);
                appendSep(out);
                appendImmediate(out, hexU64(ops[6].valueU64), false);
                appendSep(out);
                appendTypeBits(out, ops[2].opBits);
                break;

            case MicroInstrOpcode::OpBinaryMemReg:
                out += microOpName(ops[3].microOp);
                appendSep(out);
                appendMemRegBits(out, ops, 0, 1, 2, 4, regPrintMode, encoder);
                break;

            case MicroInstrOpcode::OpBinaryRegImm:
                out += microOpName(ops[2].microOp);
                appendSep(out);
                appendRegNumberBits(out, ops, 0, 3, 1, regPrintMode, encoder, false);
                break;

            case MicroInstrOpcode::OpBinaryMemImm:
                out += microOpName(ops[2].microOp);
                appendSep(out);
                appendMemImmBits(out, ops, 0, 1, 3, 4, regPrintMode, encoder, false);
                break;

            case MicroInstrOpcode::OpBinaryRegRegAmcMem:
                out += microOpName(ops[5].microOp);
                appendSep(out);
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendRegister(out, ops[1].reg, regPrintMode, encoder);
                appendSep(out);
                appendMemAmc(out, ops[2].reg, ops[3].reg, ops[6].valueU64, ops[7].valueU64, regPrintMode, encoder);
                appendSep(out);
                appendTypeBits(out, ops[4].opBits);
                break;

            case MicroInstrOpcode::OpBinaryRegRegReg:
            case MicroInstrOpcode::OpBinaryRegRegMem:
                out += microOpName(ops[4].microOp);
                appendSep(out);
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendRegister(out, ops[1].reg, regPrintMode, encoder);
                appendSep(out);
                if (inst.op == MicroInstrOpcode::OpBinaryRegRegMem)
                    appendMemBaseOffset(out, ops[2].reg, ops[5].valueU64, regPrintMode, encoder);
                else
                    appendRegister(out, ops[2].reg, regPrintMode, encoder);
                appendSep(out);
                appendTypeBits(out, ops[3].opBits);
                break;

            case MicroInstrOpcode::OpTernaryRegRegReg:
            case MicroInstrOpcode::OpTernaryRegRegMem:
                out += microOpName(ops[4].microOp);
                appendSep(out);
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendRegister(out, ops[1].reg, regPrintMode, encoder);
                appendSep(out);
                if (inst.op == MicroInstrOpcode::OpTernaryRegRegMem)
                    appendMemBaseOffset(out, ops[2].reg, ops[5].valueU64, regPrintMode, encoder);
                else
                    appendRegister(out, ops[2].reg, regPrintMode, encoder);
                appendSep(out);
                appendTypeBits(out, ops[3].opBits);
                break;

            case MicroInstrOpcode::OpTernaryRegRegRegImm:
                out += microOpName(ops[4].microOp);
                appendSep(out);
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendRegister(out, ops[1].reg, regPrintMode, encoder);
                appendSep(out);
                appendRegister(out, ops[2].reg, regPrintMode, encoder);
                appendSep(out);
                appendImmediate(out, hexU64(ops[5].valueU64), false);
                appendSep(out);
                appendTypeBits(out, ops[3].opBits);
                break;

            case MicroInstrOpcode::VecShuffleRegRegImm:
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendRegister(out, ops[1].reg, regPrintMode, encoder);
                appendSep(out);
                appendImmediate(out, hexU64(ops[3].valueU64), false);
                appendSep(out);
                appendTypeBits(out, ops[2].opBits);
                break;

            case MicroInstrOpcode::VecUnaryRegMem:
                out += microOpName(ops[4].microOp);
                appendSep(out);
                appendRegMemBits(out, ops, 0, 1, 2, 3, regPrintMode, encoder);
                break;

            case MicroInstrOpcode::VecInsertHigh64Amc:
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendMemAmc(out, ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder);
                break;

            case MicroInstrOpcode::VecUnaryAmcRegMem:
                out += microOpName(ops[7].microOp);
                appendSep(out);
                appendRegister(out, ops[0].reg, regPrintMode, encoder);
                appendSep(out);
                appendMemAmc(out, ops[1].reg, ops[2].reg, ops[5].valueU64, ops[6].valueU64, regPrintMode, encoder);
                break;

            default:
                out += std::format("{} operand(s)", inst.numOperands);
                break;
        }

        padLeftColumnToWidth(out, leftColumnStart, K_NATURAL_COLUMN_WIDTH);
        appendColumnSeparator(out);
        appendNaturalColumn(out, ctx, natural, concreteRegs, virtualRegs, naturalJumpTargetIndex);
        if (!hasInlineRelocation)
            appendInstructionRelocationOrigin(out, ctx, instructionRelocation);
        out += '\n';
    }
    return out;
}

void MicroPrinter::print(const TaskContext& ctx, const MicroStorage& instructions, const MicroOperandStorage& operands, MicroRegPrintMode regPrintMode, const Encoder* encoder, const MicroBuilder* builder)
{
    Logger::print(ctx, format(ctx, instructions, operands, regPrintMode, encoder, builder));
}

SWC_END_NAMESPACE();
