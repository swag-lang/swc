#global #[Swag.StrictSafety]
#global public

using Core, Swag

// Bytes that end with their owner.
struct Owned
{
    private bytes: Array!{u8}
}

impl Owned
{
    mtd add(value: u8)
        where ends .bytes
    {
        .bytes.add(value)
    }
}

// Keeps a view of an input, never of itself, beside bytes that it owns.
struct Holder
{
    #[Swag.View] input: [..] const u8 = []
    owned: Owned
}

impl Holder
{
    mtd set(source: [..] const u8)
        where me keeps source
    {
        .input = source
    }

    mtd const length()->u64 => .input.count
}

// Keeps a view of its own list.
struct Looper
{
    #[Swag.View] input: [..] const u8 = []
    bytes: Array!{u8}
}

impl Looper
{
    mtd loop()
        where me keeps me
    {
        .input = .bytes.toSlice()
    }

    mtd const shown()->[..] const u8
        where result from .input
    {
        return .input
    }

    mtd grow()
        where ends .bytes
    {
        .input = []
        .bytes.add(8)
    }
}
