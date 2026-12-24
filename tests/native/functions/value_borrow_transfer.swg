#global private
#global #[Swag.Safety(.ValueBorrow, true)]

// Reduced from the SVG parser: consuming a value needs a move parameter, not a value borrow.
var copies, drops: u32
struct Owner { value, padding1, padding2: u64 }
impl Owner
{
    mtd opPostCopy() { copies += 1 }
    mtd opDrop()
    {
        if .value != 0
        {
            drops += 1
        }
    }
}

func hasPrefix(text, prefix: string)->bool => text.count >= prefix.count and Swag.memcmp(text.buffer, prefix.buffer, prefix.count) == 0

#[Swag.NoInline]
func consume(value: #move Owner)->u64
{
    let owned = #move value
    return owned.value
}

#[Swag.NoInline]
func borrowedForward(value: Owner)->u64 => consume(#move value)

#[Swag.NoInline]
func ownedForward(value: #move Owner)->u64 => consume(#move value)

#[Swag.Inline]
func inlineOwnedForward(value: #move Owner)->u64 => consume(#move value)

#test
{
    var value: Owner = Owner{value: 353}
    let caught       = Swag.catchPanic(func|ref value|() { discard borrowedForward(value) })
    Swag.require(caught.raised)
    Swag.require(hasPrefix(caught.message(), "write of 24 bytes conflicts with the 24 bytes borrowed by parameter 'value' of '"))
    Swag.require(value.value == 353)
}

#test
{
    for inlineCall in [false, true]
    {
        copies, drops = 0
        var value: Owner = Owner{value: 359}
        let result       = inlineCall ? inlineOwnedForward(#move value) : ownedForward(#move value)
        Swag.require(result == 359 and value.value == 0)
        Swag.require(copies == 0 and drops == 1)
    }
}
