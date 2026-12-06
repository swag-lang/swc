#global private

#[Swag.NoInline]
func orLowByte(values: [*] u64, index: u64)
{
    values[index] = values[index] | 0x40
}

#[Swag.NoInline]
func xorLowByte(values: [*] u64, index: u64)
{
    values[index] = values[index] ^ 0x80
}

#[Swag.NoInline]
func orSecondByte(values: [*] u64, index: u64)
{
    values[index] = values[index] | 0x4000
}

#test
{
    var values: [4] u64 = [0, 0xFFFFFFFFFFFFFFFF, 0x123456789ABC1EF0, 0x4000]
    orLowByte(ref values[0], 0)
    xorLowByte(ref values[0], 1)
    orSecondByte(ref values[0], 2)
    orSecondByte(ref values[0], 3)
    Swag.require(values[0] == 0x40)
    Swag.require(values[1] == 0xFFFFFFFFFFFFFF7F)
    Swag.require(values[2] == 0x123456789ABC5EF0)
    Swag.require(values[3] == 0x4000)
}
