#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Every value of a slice is checked, whatever its length, its start and the place of the bad one,
// and nothing around the slice changes.
#test
{
    const Tricky: [?] f32 = [1, -0.0, 1e-45, -1e-40, Swag.F32.Max, -Swag.F32.Max]
    for bad in [0x7F800000_u32, 0xFF800000_u32, 0x7FC00000_u32, 0x7F800001_u32, 0xFFFFFFFF_u32]
    {
        for start in 4_u64
        {
            for count in 0 to 26_u64
            {
                var clean: [32] f32
                for ref value, index in clean
                {
                    deref value = Tricky[index % Tricky.count]
                }

                // Bad values on both sides stay.
                clean[start + count] = cast #bit(f32, bad)
                Swag.require(areFinite(clean[start until start + count]))
                for place in count
                {
                    var values = clean
                    values[start + place] = cast #bit(f32, bad)
                    Swag.require(not areFinite(values[start until start + count]))
                    zeroNotFinite(values[start until start + count])
                    for value, index in values
                    {
                        let expected = index == start + place ? 0_u32 : cast #bit(u32, clean[index])
                        Swag.require(cast #bit(u32, value) == expected)
                    }
                }
            }
        }
    }
}
