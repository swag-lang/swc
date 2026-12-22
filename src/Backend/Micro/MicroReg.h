#pragma once

SWC_BEGIN_NAMESPACE();

enum class MicroRegKind : uint8_t
{
    Invalid,
    Int,
    Float,
    Special,
    VirtualInt,
    VirtualFloat,
};

enum class MicroRegSpecial : uint8_t
{
    InstructionPointer,
    NoBase,
};

struct MicroReg
{
    static constexpr uint32_t K_KIND_SHIFT = 24;
    static constexpr uint32_t K_INDEX_MASK = 0x00FFFFFF;
    static constexpr uint32_t K_MAX_INDEX  = K_INDEX_MASK;

    uint32_t packed = (static_cast<uint32_t>(MicroRegKind::Invalid) << K_KIND_SHIFT);

    constexpr MicroReg() :
        packed((static_cast<uint32_t>(MicroRegKind::Invalid) << K_KIND_SHIFT) | 0)
    {
    }
    constexpr MicroReg(MicroRegKind kind, uint32_t index) :
        packed((static_cast<uint32_t>(kind) << K_KIND_SHIFT) | (index & K_INDEX_MASK))
    {
    }

    constexpr MicroRegKind kind() const { return static_cast<MicroRegKind>((packed >> K_KIND_SHIFT) & 0xFF); }
    constexpr uint32_t     index() const { return packed & K_INDEX_MASK; }

    constexpr bool isValid() const { return kind() != MicroRegKind::Invalid; }
    constexpr bool isInt() const { return kind() == MicroRegKind::Int; }
    constexpr bool isFloat() const { return kind() == MicroRegKind::Float; }
    constexpr bool isVirtualInt() const { return kind() == MicroRegKind::VirtualInt; }
    constexpr bool isVirtualFloat() const { return kind() == MicroRegKind::VirtualFloat; }
    constexpr bool isVirtual() const { return isVirtualInt() || isVirtualFloat(); }
    constexpr bool isAnyInt() const { return isInt() || isVirtualInt(); }
    constexpr bool isAnyFloat() const { return isFloat() || isVirtualFloat(); }

    bool isSameClass(MicroReg other) const;

    constexpr bool isSpecial() const { return kind() == MicroRegKind::Special; }
    constexpr bool isInstructionPointer() const { return isSpecial() && index() == static_cast<uint32_t>(MicroRegSpecial::InstructionPointer); }
    constexpr bool isNoBase() const { return isSpecial() && index() == static_cast<uint32_t>(MicroRegSpecial::NoBase); }

    static constexpr MicroReg fromPacked(uint32_t packed) { return MicroReg(static_cast<MicroRegKind>((packed >> K_KIND_SHIFT) & 0xFF), packed & K_INDEX_MASK); }
    static constexpr MicroReg invalid() { return MicroReg(MicroRegKind::Invalid, 0); }
    static constexpr MicroReg intReg(uint32_t index) { return MicroReg(MicroRegKind::Int, index); }
    static constexpr MicroReg floatReg(uint32_t index) { return MicroReg(MicroRegKind::Float, index); }
    static constexpr MicroReg virtualIntReg(uint32_t index) { return MicroReg(MicroRegKind::VirtualInt, index); }
    static constexpr MicroReg virtualFloatReg(uint32_t index) { return MicroReg(MicroRegKind::VirtualFloat, index); }
    static constexpr MicroReg instructionPointer() { return MicroReg(MicroRegKind::Special, static_cast<uint32_t>(MicroRegSpecial::InstructionPointer)); }
    static constexpr MicroReg noBase() { return MicroReg(MicroRegKind::Special, static_cast<uint32_t>(MicroRegSpecial::NoBase)); }

    constexpr uint32_t hash() const { return packed; }
    constexpr bool     operator==(const MicroReg& other) const { return packed == other.packed; }
    constexpr bool     operator!=(const MicroReg& other) const { return packed != other.packed; }
};

using MicroRegSpan = std::span<const MicroReg>;

constexpr bool microRegSpanContains(const MicroRegSpan regs, const MicroReg reg)
{
    for (const MicroReg value : regs)
    {
        if (value == reg)
            return true;
    }

    return false;
}

// Physical registers a direct call writes, one MicroPassHelpers::MicroPhysLiveness bit each.
// Every bit set stands for the convention's whole transient set, which is what a call writes
// unless its target's final code proved less (see SymbolFunction::resolveCallClobbers).
inline constexpr uint64_t K_CALL_CLOBBERS_ALL = ~0ull;

SWC_END_NAMESPACE();

template<>
struct std::hash<swc::MicroReg>
{
    size_t operator()(const swc::MicroReg& reg) const noexcept
    {
        return std::hash<uint32_t>{}(reg.hash());
    }
};
