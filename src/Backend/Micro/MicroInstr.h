#pragma once
#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/EncoderDebugInfo.h"
#include "Backend/Micro/MicroTypes.h"
#include "Support/Core/Flags.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/SmallVector.h"
#include "Support/Math/ApInt.h"

SWC_BEGIN_NAMESPACE();

class Encoder;
class MicroOperandStorage;
struct MicroInstrOperand;

enum class MicroInstrRegMode : uint8_t
{
    None,
    Use,
    Def,
    UseDef,
};

enum class MicroInstrRegSpecial : uint8_t
{
    None,
    OpBinaryRegReg,
    OpBinaryRegMem,
    OpBinaryMemReg,
    OpTernaryRegRegReg,
};

enum class MicroInstrFlagsE : uint16_t
{
    Zero                     = 0,
    TerminatorInstruction    = 1 << 0,
    JumpInstruction          = 1 << 1,
    ConditionalJump          = 1 << 2,
    UsesCpuFlags             = 1 << 3,
    DefinesCpuFlags          = 1 << 4,
    HasMemBaseOffsetOperands = 1 << 5,
    IsCallInstruction        = 1 << 6,
    WritesMemory             = 1 << 7,

    // An encoder may add implicit register uses or definitions for this opcode.
    EncoderRegUseDef    = 1 << 8,
    Fixed128BitOperands = 1 << 9,

    // A definition-only physical register claim can start at the output slot.
    RegisterDefsAtOutput = 1 << 10,

    // A compare or test that defines the flags and nothing else. CmpRegAmc is not marked.
    CompareOrTest = 1 << 11,

    // A memory access that may name a constant or an arena-resident global from the
    // instruction pointer, a relocation supplying the displacement.
    RelocatableMemoryAccess = 1 << 12,
};
using MicroInstrFlags = EnumFlags<MicroInstrFlagsE>;

struct MicroInstrDef
{
    std::array<MicroInstrRegMode, 4> regModes;
    MicroInstrRegSpecial             special = MicroInstrRegSpecial::None;

    uint8_t microOpIndex  = 0;
    uint8_t callConvIndex = 0;

    MicroInstrFlags flags = MicroInstrFlagsE::Zero;

    uint8_t memBaseOperandIndex   = 0;
    uint8_t memOffsetOperandIndex = 0;

    // Only these union operands contain MicroOpBits, never immediates or registers.
    uint8_t opBitsMask = 0;
    // A memory footprint wider than the register operand (late zero-store forms).
    uint8_t fixedMemoryBytes = 0;

    std::array<MicroInstrRegMode, 4> resolvedRegModes(const MicroInstrOperand* ops) const;
};

// Register width contract, inherited from x86-64: an integer instruction with
// a 32-bit operand size writes its whole 64-bit destination and clears the
// upper half, while 8- and 16-bit writes leave the rest of the register as it
// was. Passes may rely on it - a value defined at 32 bits reads as its own
// zero-extension at 64 - and every rewrite that changes an operand size has to
// keep it: widening a 32-bit definition to 64 bits changes what its readers see.
enum class MicroInstrOpcode : uint8_t
{
#define SWC_MICRO_INSTR_DEF(__enum, ...) __enum,
#include "Backend/Micro/MicroInstr.Def.inc"

#undef SWC_MICRO_INSTR_DEF
    Count,
};

inline constexpr std::array MICRO_INSTR_OPCODE_INFOS = {
#define SWC_MICRO_INSTR_DEF(__enum, ...) __VA_ARGS__,
#include "Backend/Micro/MicroInstr.Def.inc"

#undef SWC_MICRO_INSTR_DEF
};

static_assert(MICRO_INSTR_OPCODE_INFOS.size() == static_cast<size_t>(MicroInstrOpcode::Count));

struct MicroInstrOperand
{
    union
    {
        IdentifierRef name;
        CallConvKind  callConv;
        MicroReg      reg;
        MicroOpBits   opBits;
        MicroCond     cpuCond;
        MicroOp       microOp;
        uint32_t      valueU32;
        uint64_t      valueU64;
    };

    ApInt valueInt;

    MicroInstrOperand() :
        valueU64(0),
        valueInt(uint64_t{0}, 64)
    {
    }

    void setImmediateValue(const ApInt& value)
    {
        valueInt = value;
        valueU64 = value.as64();
    }

    bool hasWideImmediateValue() const
    {
        return valueInt.bitWidth() > 64 && valueInt.as64() == valueU64;
    }

    bool isImmediateZero() const
    {
        return valueU64 == 0 && (!hasWideImmediateValue() || valueInt.isZero());
    }

    const ApInt& wideImmediateValue() const
    {
        return valueInt;
    }

    ApInt immediateValue(uint32_t fallbackBitWidth = 64) const
    {
        if (hasWideImmediateValue())
            return valueInt;

        return ApInt(valueU64, fallbackBitWidth);
    }
};

inline std::array<MicroInstrRegMode, 4> MicroInstrDef::resolvedRegModes(const MicroInstrOperand* ops) const
{
    auto modes = regModes;
    if (!ops)
        return modes;

    switch (special)
    {
        case MicroInstrRegSpecial::OpBinaryRegReg:
            if (ops[microOpIndex].microOp == MicroOp::Exchange)
            {
                modes[0] = MicroInstrRegMode::UseDef;
                modes[1] = MicroInstrRegMode::UseDef;
            }
            else if (ops[microOpIndex].microOp == MicroOp::ConvertFloatToInt ||
                     ops[microOpIndex].microOp == MicroOp::FloatSqrt)
            {
                // CVTTSS2SI/CVTTSD2SI replace the integer destination. A
                // square root reads its explicit source; the VEX form for
                // distinct registers defines every destination lane.
                modes[0] = MicroInstrRegMode::Def;
            }
            break;
        case MicroInstrRegSpecial::OpBinaryRegMem:
            if (ops[microOpIndex].microOp == MicroOp::FloatSqrt ||
                ops[microOpIndex].microOp == MicroOp::ByteSwap)
                modes[0] = MicroInstrRegMode::Def;
            break;
        case MicroInstrRegSpecial::OpBinaryMemReg:
            if (ops[microOpIndex].microOp == MicroOp::Exchange)
                modes[1] = MicroInstrRegMode::UseDef;
            break;
        case MicroInstrRegSpecial::None:
        case MicroInstrRegSpecial::OpTernaryRegRegReg:
            break;
    }

    return modes;
}

// One register an instruction names, and what the instruction does with it. 'REG' is const when the
// operand list is.
template<typename REG>
struct MicroRegOperand
{
    REG&              reg;
    MicroInstrRegMode mode;
    uint32_t          index;

    bool reads() const { return mode == MicroInstrRegMode::Use || mode == MicroInstrRegMode::UseDef; }
    bool writes() const { return mode == MicroInstrRegMode::Def || mode == MicroInstrRegMode::UseDef; }
};

// The registers one instruction names, in operand order. The implicit ones are left out: a call and
// the encoder add registers no operand carries. Empty when there is no operand list. The modes are
// resolved once, so a loop may change the registers it visits.
template<typename OPERAND>
class MicroRegOperandRange
{
public:
    using Reg = std::conditional_t<std::is_const_v<OPERAND>, const MicroReg, MicroReg>;

    class Iterator
    {
    public:
        Iterator(const MicroRegOperandRange* range, const uint32_t index) :
            range_(range),
            index_(index)
        {
            skipOthers();
        }

        MicroRegOperand<Reg> operator*() const { return {.reg = range_->ops_[index_].reg, .mode = range_->modes_[index_], .index = index_}; }
        bool                 operator!=(const Iterator& other) const { return index_ != other.index_; }

        Iterator& operator++()
        {
            ++index_;
            skipOthers();
            return *this;
        }

    private:
        void skipOthers()
        {
            while (index_ < range_->modes_.size() && range_->modes_[index_] == MicroInstrRegMode::None)
                ++index_;
        }

        const MicroRegOperandRange* range_;
        uint32_t                    index_;
    };

    MicroRegOperandRange(const MicroInstrDef& info, OPERAND* ops) :
        ops_(ops)
    {
        if (ops)
            modes_ = info.resolvedRegModes(ops);
    }

    Iterator begin() const { return {this, 0}; }
    Iterator end() const { return {this, static_cast<uint32_t>(modes_.size())}; }

private:
    OPERAND*                         ops_;
    std::array<MicroInstrRegMode, 4> modes_ = {};
};

struct MicroInstrUseDef
{
    SmallVector4<MicroReg> uses;
    SmallVector4<MicroReg> defs;

    bool         isCall   = false;
    CallConvKind callConv = CallConvKind::Swag;

    void addUse(MicroReg reg);
    void addDef(MicroReg reg);
    void addUseDef(MicroReg reg);
};

struct MicroInstrRegOperandRef
{
    MicroReg* reg = nullptr;
    bool      use = false;
    bool      def = false;
};

// resolvedRegModes exposes at most four register operands per instruction.
using MicroInstrRegOperandRefs = SmallVector<MicroInstrRegOperandRef, 4>;

struct MicroInstr
{
    // The low 16 bits of the call operand describe vector argument widths.
    // A proved fixed System V prototype does not consume a vector count in AL.
    static constexpr uint32_t K_CALL_FIXED_SYSTEM_V_PROTOTYPE = 1u << 16;
    // The following bits identify foreign integer argument lanes that read only their low dword.
    static constexpr uint32_t K_CALL_SYSTEM_V_NARROW_INT_ARG_SHIFT = 17;

    DebugSourceInfo  debugSourceInfo;
    MicroOperandRef  opsRef      = MicroOperandRef::invalid();
    MicroInstrOpcode op          = MicroInstrOpcode::OpBinaryRegImm;
    uint8_t          numOperands = 0;

    // Generated guards may touch their private records, but preserve source-program memory.
    // The three fields below share one byte so that naming a guard's class costs no storage.
    uint8_t compilerSafetyCall : 1 = false;

    // A value-borrow write guard emitted while the function had no borrow of its own open.
    // A write it proves lands in this frame cannot meet a live borrow, so it needs no check.
    uint8_t frameWriteGuard : 1 = false;

    // The 'Runtime::SafetyWhat' class of the runtime guard this call reports for, as its bit
    // index plus one; zero for every other instruction. A call that still carries it after the
    // passes is a guard no proof removed (see MicroGuardReport).
    uint8_t guardClass : 5 = 0;

    MicroInstrOperand*       ops(MicroOperandStorage& operands) const;
    const MicroInstrOperand* ops(const MicroOperandStorage& operands) const;

    MicroRegOperandRange<MicroInstrOperand>       regOperands(MicroOperandStorage& operands) const { return {info(op), ops(operands)}; }
    MicroRegOperandRange<const MicroInstrOperand> regOperands(const MicroOperandStorage& operands) const { return {info(op), ops(operands)}; }

    template<typename OPERAND>
    static MicroRegOperandRange<OPERAND> regOperands(MicroInstrOpcode op, OPERAND* ops)
    {
        return {info(op), ops};
    }

    MicroInstrUseDef collectUseDef(const MicroOperandStorage& operands, const Encoder* encoder) const;
    CallFloatArgs    callFloatArgs(const MicroOperandStorage& operands) const;
    void             setCallClobbers(MicroOperandStorage& operands, uint64_t clobbers) const;
    MicroOpBits      packedOperandBits(const MicroInstrOperand* operands) const;

    // Conservatively describes all float inputs of a packed instruction.
    MicroOpBits packedFloatInputBits(const MicroInstrOperand* operands) const;

    // Refills a record the caller keeps. A call names every argument and transient register of
    // its convention, which outgrows the inline lists: a record reused across a walk keeps the
    // storage the first call grew instead of allocating it again for each one.
    void collectUseDef(MicroInstrUseDef& outUseDef, const MicroOperandStorage& operands, const Encoder* encoder) const;
    void collectRegOperands(MicroOperandStorage& operands, MicroInstrRegOperandRefs& out, const Encoder* encoder) const;

    static constexpr const MicroInstrDef& info(MicroInstrOpcode op) { return MICRO_INSTR_OPCODE_INFOS[static_cast<size_t>(op)]; }

    static bool isCompareOrTest(MicroInstrOpcode op) { return info(op).flags.has(MicroInstrFlagsE::CompareOrTest); }
    static bool isRelocatableMemoryAccess(MicroInstrOpcode op) { return info(op).flags.has(MicroInstrFlagsE::RelocatableMemoryAccess); }
};

SWC_END_NAMESPACE();
