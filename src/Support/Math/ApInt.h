#pragma once
#include "Support/Core/Utf8.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

class ApInt
{
public:
    ApInt();
    explicit ApInt(uint32_t bitWidth);
    // A 64-bit value is the common case (every micro-instruction operand builds one), so its
    // construction stays inline; any other width takes the general path.
    explicit ApInt(uint64_t value, uint32_t bitWidth) :
        words_{value, 0},
        bitWidth_(bitWidth),
        numWords_(1)
    {
        if (bitWidth != WORD_BITS)
            initWidth(value);
    }
    explicit ApInt(const void* data, uint32_t bitWidth);

    template<typename T>
        requires(std::is_integral_v<T> && !std::is_same_v<T, uint64_t>)
    explicit ApInt(T value, uint32_t bitWidth) :
        ApInt(static_cast<uint64_t>(value), bitWidth)
    {
    }

    uint32_t        bitWidth() const { return bitWidth_; }
    static uint32_t maxBitWidth() { return MAX_BITS; }

    bool fit64() const;
    bool fit64Signed() const;
    // Every mutation normalizes the live words to bitWidth_, including widths below 64.
    uint64_t as64() const { return words_[0]; }
    int64_t  as64Signed() const;

    bool     same(const ApInt& other) const;
    int      compare(const ApInt& other) const;
    uint32_t hash() const;

    bool isZero() const;
    void setZero();
    bool testBit(uint64_t bitIndex) const;
    void clearBit(uint64_t bitIndex);
    void setBit(uint64_t bitIndex);
    void setAllBits();
    void invertAllBits();

    bool     isSignBitSet() const;
    bool     isSignBitClear() const;
    bool     isNegative() const;
    bool     isNonNegative() const;
    bool     isStrictlyPositive() const;
    bool     isNonPositive() const;
    uint64_t getSignBit() const;
    void     setSignBit(bool isNegative);

    void bitwiseOr(uint64_t rhs);
    void bitwiseOr(const ApInt& rhs);
    void bitwiseAnd(const ApInt& rhs);
    void bitwiseXor(const ApInt& rhs);

    void logicalShiftLeft(uint64_t amount, bool& overflow);
    void logicalShiftRight(uint64_t amount);
    void arithmeticShiftRight(uint64_t amount);

    void abs(bool& overflow);
    void negate(bool& overflow);

    void     add(uint64_t v, bool& overflow);
    void     mul(uint64_t v, bool& overflow);
    uint64_t div(uint64_t v);

    void  add(const ApInt& rhs, bool& overflow);
    void  sub(const ApInt& rhs, bool& overflow);
    void  mul(const ApInt& rhs, bool& overflow);
    ApInt div(const ApInt& rhs, bool& overflow);
    void  mod(const ApInt& rhs, bool& overflow);
    void  modSigned(const ApInt& rhs, bool& overflow);

    void  addSigned(const ApInt& rhs, bool& overflow);
    void  subSigned(const ApInt& rhs, bool& overflow);
    void  mulSigned(const ApInt& rhs, bool& overflow);
    ApInt divSigned(const ApInt& rhs, bool& overflow);

    static ApInt minValue(uint32_t bitWidth);
    static ApInt minValueSigned(uint32_t bitWidth);
    static ApInt maxValue(uint32_t bitWidth);
    static ApInt maxValueSigned(uint32_t bitWidth);

    bool eq(const ApInt& rhs) const;
    bool ne(const ApInt& rhs) const;

    bool ult(const ApInt& rhs) const;
    bool ule(const ApInt& rhs) const;
    bool ugt(const ApInt& rhs) const;
    bool uge(const ApInt& rhs) const;

    bool slt(const ApInt& rhs) const;
    bool sle(const ApInt& rhs) const;
    bool sgt(const ApInt& rhs) const;
    bool sge(const ApInt& rhs) const;

    void shrink(uint32_t newBitWidth);
    void resize(uint32_t newBitWidth);
    void resizeSigned(uint32_t newBitWidth);

    Utf8     toString() const;
    Utf8     toSignedString() const;
    uint32_t minBits() const;
    uint32_t minBitsSigned() const;
    bool     isPowerOf2() const;

protected:
    static constexpr unsigned MAX_BITS = 128;
    static_assert(MAX_BITS <= 255, "ApInt is only supported up to 255 bits");
    static constexpr uint64_t WORD_BITS = sizeof(uint64_t) * 8;
    static constexpr uint64_t MAX_WORDS = (MAX_BITS + WORD_BITS - 1) / WORD_BITS;
    static constexpr uint64_t ZERO      = 0;
    static constexpr uint64_t ONE       = 1;

    uint64_t words_[MAX_WORDS];
    uint32_t bitWidth_;
    uint32_t numWords_;

    void            clearWords();
    void            initWidth(uint64_t value);
    static uint32_t computeNumWords(uint32_t bitWidth);
    void            normalize();
    bool            hasTopBitsOverflow() const;

private:
    // Builtin bounds have known normalized words and need no runtime initialization.
    consteval ApInt(uint32_t bitWidth, uint64_t lowWord, uint64_t highWord) :
        words_{lowWord, highWord},
        bitWidth_(bitWidth),
        numWords_(static_cast<uint32_t>((bitWidth + WORD_BITS - 1) / WORD_BITS))
    {
        SWC_ASSERT(bitWidth > 0 && bitWidth <= MAX_BITS);
        SWC_ASSERT(numWords_ > 1 || highWord == 0);
        SWC_ASSERT(bitWidth % WORD_BITS == 0 || (words_[numWords_ - 1] >> (bitWidth % WORD_BITS)) == 0);
    }
};

SWC_END_NAMESPACE();
