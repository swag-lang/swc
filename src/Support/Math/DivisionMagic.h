#pragma once
#include "Support/Math/Helpers.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace Math
{
    struct SignedDivisionMagic
    {
        uint64_t multiplier = 0; // N-bit two's-complement pattern
        uint32_t shift      = 0;
    };

    // Hacker's Delight figure 10-4, generalized to the operand width. Requires a
    // positive non-power-of-two divisor.
    inline SignedDivisionMagic computeSignedDivisionMagic(uint64_t divisor, uint32_t bits)
    {
        SWC_ASSERT(divisor >= 2 && !Math::isPowerOfTwo(divisor));
        SWC_ASSERT(bits == 16 || bits == 32 || bits == 64);

        const uint64_t twoNm1 = 1ull << (bits - 1);
        const uint64_t maxU   = (bits == 64) ? ~0ull : (1ull << bits) - 1;

        SWC_ASSERT(divisor < twoNm1);
        const uint64_t anc = twoNm1 - 1 - (twoNm1 % divisor);
        uint32_t       p   = bits - 1;
        uint64_t       q1  = twoNm1 / anc;
        uint64_t       r1  = twoNm1 - q1 * anc;
        uint64_t       q2  = twoNm1 / divisor;
        uint64_t       r2  = twoNm1 - q2 * divisor;
        uint64_t       delta;

        do
        {
            ++p;
            q1 = 2 * q1;
            r1 = 2 * r1;
            if (r1 >= anc)
            {
                q1 += 1;
                r1 -= anc;
            }

            q2 = 2 * q2;
            r2 = 2 * r2;
            if (r2 >= divisor)
            {
                q2 += 1;
                r2 -= divisor;
            }

            delta = divisor - r2;
        } while (q1 < delta || (q1 == delta && r1 == 0));

        SignedDivisionMagic magic;
        magic.multiplier = (q2 + 1) & maxU;
        magic.shift      = p - bits;
        return magic;
    }

    struct UnsignedDivisionMagic
    {
        uint64_t multiplier = 0;
        uint32_t shift      = 0;
        uint8_t  preShift   = 0;
        bool     addFixup   = false; // multiplier does not fit N bits: use the add/shr fixup sequence
    };

    // Hacker's Delight figure 10-9, generalized to the operand width. Requires a
    // non-power-of-two divisor >= 3. All arithmetic stays within N bits.
    inline UnsignedDivisionMagic computeUnsignedDivisionMagic(uint64_t divisor, uint32_t bits, uint32_t leadingZeros = 0)
    {
        SWC_ASSERT(divisor >= 3 && !Math::isPowerOfTwo(divisor));
        SWC_ASSERT(bits == 16 || bits == 32 || bits == 64);

        const uint64_t twoNm1 = 1ull << (bits - 1);
        const uint64_t maxU   = (bits == 64) ? ~0ull : (1ull << bits) - 1;

        UnsignedDivisionMagic magic;
        SWC_ASSERT(leadingZeros < bits);
        const uint64_t maxDividend = maxU >> leadingZeros;
        SWC_ASSERT(divisor <= maxDividend);
        const uint64_t nc = maxDividend - (maxDividend - divisor + 1) % divisor;
        uint32_t       p  = bits - 1;
        uint64_t       q1 = twoNm1 / nc;
        uint64_t       r1 = twoNm1 - q1 * nc;
        uint64_t       q2 = (twoNm1 - 1) / divisor;
        uint64_t       r2 = (twoNm1 - 1) - q2 * divisor;
        uint64_t       delta;

        do
        {
            ++p;
            if (r1 >= nc - r1)
            {
                q1 = 2 * q1 + 1;
                r1 = 2 * r1 - nc;
            }
            else
            {
                q1 = 2 * q1;
                r1 = 2 * r1;
            }

            if (r2 + 1 >= divisor - r2)
            {
                if (q2 >= twoNm1 - 1)
                    magic.addFixup = true;
                q2 = 2 * q2 + 1;
                r2 = 2 * r2 + 1 - divisor;
            }
            else
            {
                if (q2 >= twoNm1)
                    magic.addFixup = true;
                q2 = 2 * q2;
                r2 = 2 * r2 + 1;
            }

            delta = divisor - 1 - r2;
        } while (p < bits * 2 && (q1 < delta || (q1 == delta && r1 == 0)));

        // An even divisor that needs the correction is cheaper after its
        // power-of-two factor is removed. The shift also proves those high
        // dividend bits zero when computing the odd divisor's multiplier.
        if (magic.addFixup && !(divisor & 1))
        {
            const uint32_t preShift = std::countr_zero(divisor);
            magic                   = computeUnsignedDivisionMagic(divisor >> preShift, bits, leadingZeros + preShift);
            SWC_ASSERT(!magic.addFixup && magic.preShift == 0);
            magic.preShift = static_cast<uint8_t>(preShift);
            return magic;
        }
        magic.multiplier = (q2 + 1) & maxU;
        magic.shift      = p - bits;
        return magic;
    }
}

SWC_END_NAMESPACE();
