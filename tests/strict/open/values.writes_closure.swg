#global #[Swag.StrictSafety]
#global public
using Core

// What a closure captured by reference belongs to the function that called it here.

// Right: the closure writes a variable of this function.
func writesCapturedLocal()->u32
    where never writes
{
    var total = 0_u32
    let add   = func|ref total|() { total = 5; }
    add()
    return total
}
