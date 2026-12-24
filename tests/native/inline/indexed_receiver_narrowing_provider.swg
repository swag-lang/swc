#global namespace InlineIndexedReceiverNarrowing

public struct Item
{
    public
    {
        storage: [1] u8
        buffer:  maybe [*] u8
    }
}

impl Item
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
