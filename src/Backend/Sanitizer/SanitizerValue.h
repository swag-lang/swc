#pragma once

SWC_BEGIN_NAMESPACE();

// Abstract value tracked for a register or a stack slot by the sanitizer.
// `Constant 0` is a provable zero (a null pointer, or a zero divisor). `NonZero`,
// `StackAddr` and `GlobalAddr` are known non-zero. `Unknown` is anything else and is
// never flagged, so a check only ever fires on values it can prove are zero on every
// path — no false positives.
enum class SanitizerValueKind : uint8_t
{
    Unknown,
    Constant,
    NonZero,    // known non-zero, exact value unknown (e.g. narrowed by a guard)
    StackAddr,  // address of a local stack slot (non-zero)
    GlobalAddr, // address of a global / function (non-zero)
};

struct SanitizerValue
{
    static constexpr int64_t K_NO_ORIGIN = INT64_MIN;

    SanitizerValueKind kind = SanitizerValueKind::Unknown;
    // Stack facts remember how many bytes a write or guard established. Zero means
    // the width is unknown; a wide copy must not promote it to eight bytes.
    uint8_t storedBytes = 0;
    // A pointer value that existed when its pointee was moved. Fresh addresses of
    // the same storage can reinitialize it. This flag fits the existing padding.
    bool     movedBorrow = false;
    uint64_t constant    = 0; // Constant
    int64_t  stackOffset = 0; // StackAddr
    // StackAddr only: frame offset the address was FORMED from (the start of the
    // object an indexing/lea derived it from). K_NO_ORIGIN when not tracked (the raw
    // stack base register). Lets the bound check compare a derived access against the
    // extents of the variable it provably indexes.
    int64_t stackOrigin = K_NO_ORIGIN;

    static SanitizerValue makeConstant(uint64_t value) { return {.kind = SanitizerValueKind::Constant, .constant = value}; }
    static SanitizerValue makeNonZero() { return {.kind = SanitizerValueKind::NonZero}; }
    static SanitizerValue makeStackAddr(int64_t offset, int64_t origin = K_NO_ORIGIN, bool movedBorrow = false) { return {.kind = SanitizerValueKind::StackAddr, .movedBorrow = movedBorrow, .stackOffset = offset, .stackOrigin = origin}; }
    static SanitizerValue makeGlobalAddr(uint64_t identity = 0) { return {.kind = SanitizerValueKind::GlobalAddr, .constant = identity}; }

    bool hasStackOrigin() const
    {
        return kind == SanitizerValueKind::StackAddr && stackOrigin != K_NO_ORIGIN;
    }

    bool isConstant() const
    {
        return kind == SanitizerValueKind::Constant;
    }

    bool isZero() const
    {
        return kind == SanitizerValueKind::Constant && constant == 0;
    }

    bool isKnownNonZero() const
    {
        return kind == SanitizerValueKind::NonZero ||
               kind == SanitizerValueKind::StackAddr ||
               kind == SanitizerValueKind::GlobalAddr ||
               (kind == SanitizerValueKind::Constant && constant != 0);
    }

    bool isStackAddr() const
    {
        return kind == SanitizerValueKind::StackAddr;
    }

    // A nonzero pointer can have zero low bytes. Only a full-width comparison
    // consumes a nonzero fact without a concrete value.
    bool tryZeroTest(bool& isZero, uint8_t bits) const
    {
        if (!bits || bits > 64)
            return false;
        if (isConstant())
        {
            const uint64_t mask = bits == 64 ? UINT64_MAX : (1ULL << bits) - 1;
            isZero              = (constant & mask) == 0;
            return true;
        }
        if (bits == 64 && isKnownNonZero())
        {
            isZero = false;
            return true;
        }
        return false;
    }

    bool operator==(const SanitizerValue& o) const
    {
        return kind == o.kind && storedBytes == o.storedBytes && movedBorrow == o.movedBorrow && constant == o.constant && stackOffset == o.stackOffset && stackOrigin == o.stackOrigin;
    }

    // A must-fact about an old borrow can disappear at a join without losing the
    // address itself. Other disagreements still make the whole value unknown.
    bool intersect(const SanitizerValue& from, bool& changed)
    {
        if (*this == from)
            return true;
        if (!isStackAddr() || !from.isStackAddr() || movedBorrow == from.movedBorrow)
            return false;

        const bool previous = movedBorrow;
        movedBorrow         = from.movedBorrow;
        const bool same     = *this == from;
        movedBorrow         = previous && from.movedBorrow;
        changed |= same && previous != movedBorrow;
        return same;
    }
};

static_assert(sizeof(SanitizerValue) == 32);

SWC_END_NAMESPACE();
