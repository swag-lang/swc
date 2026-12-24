#global private

struct PointerReceiverNarrowing
{
    buffer: maybe [*] u8
}

impl PointerReceiverNarrowing
{
    #[Swag.Inline]
    mtd clearFirst()
    {
        if .buffer
        {
            .buffer[0] = 0
        }
    }
}

#test
{
    var storage = [7_u8]
    var value: PointerReceiverNarrowing
    value.buffer = ref storage[0]
    value.clearFirst()
    Swag.require(storage[0] == 0)

}
