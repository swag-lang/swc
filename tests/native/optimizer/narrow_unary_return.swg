#global private

#[Swag.NoInline]
func rotate(values: [*] const u16, index: u64)->u16 => Swag.rol(values[index], 5)

#[Swag.NoInline]
func byteSwap(values: [*] const u16, index: u64)->u16 => Swag.byteSwap(values[index])

#[Swag.NoInline]
func rotateDirect(value: *u16)->u16 => Swag.ror(deref value, 3)

#test
{
    let values = [0_u16, 1, 0x1234, 0x8001, 0xFFFF]
    for value, index in values
    {
        Swag.require(rotate(ref values[0], index) == Swag.rol(value, 5))
        Swag.require(byteSwap(ref values[0], index) == Swag.byteSwap(value))
        Swag.require(rotateDirect(ref values[index]) == Swag.ror(value, 3))
    }
}
