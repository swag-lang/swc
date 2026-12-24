#global private

// A masked value compared with its single-bit mask is tested against zero instead. Each case
// checks the bit set and clear, as a branch and as a value; a mask of two bits and an ordered
// compare keep their meaning.

#[Swag.NoInline]
func countOdd(values: [..] const u64)->u64
{
    var total = 0_u64
    for v in values
    {
        if (v & 1) == 1
        {
            total += 1
        }
    }

    return total
}

#[Swag.NoInline]
func hasFour(x: u32)->bool => (x & 4) == 4

#[Swag.NoInline]
func lacksHigh(x: u64)->bool => (x & 0x8000000000000000) != 0x8000000000000000

#[Swag.NoInline]
func byteFlag(x: u8)->bool => (x & 0x80) == 0x80

// Two bits: equal to the mask only when both are set.
#[Swag.NoInline]
func bothLow(x: u32)->bool => (x & 3) == 3

// Ordered: not an equality, so the compare stays.
#[Swag.NoInline]
func aboveBit(x: u32)->bool => (x & 8) >= 8

#[Swag.NoInline]
func halveOrTriple(x: u64)->u64 => (x & 1) == 1 ? 3 * x + 1 : x >> 1

#test
{
    let values: [6] u64 = [1, 2, 3, 0xFFFFFFFFFFFFFFFF, 0x100000000, 7]
    Swag.require(countOdd(values) == 4)

    Swag.require(hasFour(4) and hasFour(0xFFFFFFFF) and not hasFour(3) and not hasFour(0))
    Swag.require(lacksHigh(0x7FFFFFFFFFFFFFFF) and
                 not lacksHigh(0x8000000000000000) and
                 not lacksHigh(0xFFFFFFFFFFFFFFFF))
    Swag.require(byteFlag(0x80) and byteFlag(0xFF) and not byteFlag(0x7F))
    Swag.require(bothLow(3) and bothLow(7) and not bothLow(1) and not bothLow(2))
    Swag.require(aboveBit(8) and aboveBit(15) and not aboveBit(7) and not aboveBit(0x10))
    Swag.require(halveOrTriple(7) == 22 and halveOrTriple(10) == 5 and halveOrTriple(1) == 4)
}
