#global private

var table: [256] u8

#[Swag.Inline]
func inlineByteLookup(c: u8)->u8 => table[c]

#test
{
    table[3] = 37

    var x: u8  = 3
    let r: *u8 = ref x

    Swag.require(inlineByteLookup(deref r) == 37)
    Swag.require(inlineByteLookup(cast(u8, deref r)) == 37)
}
