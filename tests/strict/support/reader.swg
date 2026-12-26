#global #[Swag.StrictSafety]
using Core

// The types of `memory.self_view.swg`, which are in another source than the functions that use them.

// Reads bytes from elsewhere, and keeps some of its own. No function of this source gives one of these to 'input'.
struct LentReader
{
    #[Swag.View]
    input: [..] const u8
    #[Swag.View]
    saved: [..] const u8
    bytes: Array!{u8}
}

impl LentReader
{
    mtd open(input: [..] const u8)
        where me keeps input
    {
        .input = input
    }

    // Right: the bytes that end are not the ones that 'input' shows.
    mtd readNext()->u8
        where ends .bytes
    {
        .bytes.add(1)
        return .input[0]
    }

    // Right: 'saved' does not show 'bytes' either.
    mtd goBack()
        where .input keeps .saved
    {
        .input = .saved
    }
}

// Reads its own bytes.
struct OwnReader
{
    #[Swag.View]
    input: [..] const u8
    #[Swag.View]
    saved: [..] const u8
    bytes: Array!{u8}
}

impl OwnReader
{
    mtd open()
    {
        .saved = .bytes.toSlice()
    }

    // 'input' shows what 'saved' does.
    mtd goBack()
        where .input keeps .saved
    {
        .input = .saved
    }

    mtd readNext()->u8
        where ends .bytes
    {
        .bytes.add(1)        // swc-expected-error {{strict_err_ended_view}}
        return .input[0]     // swc-expected-error {{strict_err_ended_view}}
    }

    // Right: the views have another value before the end.
    mtd close()
        where ends .bytes
    {
        .input = []
        .saved = []
        .bytes.clear()
    }
}
