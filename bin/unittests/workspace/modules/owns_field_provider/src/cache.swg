using Core

// A public owner whose lifecycle stays inside the module: the generated API carries the
// marked field and no 'opDrop', so the declaration checks cannot be repeated by an importer.
public struct Cache
{
    #[Swag.Owns]
    slot: maybe *Header
}

impl Cache
{
    mtd opDrop()
    {
        Memory.free(.slot, #sizeof(Header))
        .slot = null
    }

    #[Swag.NoInline]
    public mtd fill(value: s32)
    {
        if not .slot
        {
            .slot = cast(*Header, Memory.alloc(#sizeof(Header)))
        }

        .slot.value = value
    }

    #[Swag.NoInline]
    public mtd const value()->s32
    {
        return .slot ? .slot.value : 0
    }
}
