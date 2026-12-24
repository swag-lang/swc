#global #[Swag.StrictSafety]
#global private
using Core

// What a value behind an interface never does is what the interface says, for each struct that implements it.

interface IReader
{
    mtd size()->u64 where never writes where never allocates;
    mtd first()->u64 where never panics;
    mtd anything();
}

struct Good
{
    items: [4] u64
    count: u64
}

impl IReader for Good
{
    mtd impl size()->u64 => .count
    mtd impl first()->u64
        where never panics => .items[0]
    mtd impl anything() { .count = 0 }
}

struct Bad
{
    items: [4] u64
    count: u64
}

impl IReader for Bad
{
    mtd impl size()->u64
    {
        .count = 1     // swc-expected-error {{strict_err_effect}}
        return .count
    }

    mtd impl first()->u64 => .items[0]     // swc-expected-error {{strict_err_missing_clause}}
    mtd impl anything() {}
}

struct Worse
{
    items: [4] u64
    count: u64
}

impl IReader for Worse
{
    mtd impl size()->u64 
    {
        discard allocateBytes(8)     // swc-expected-error {{strict_err_effect}}
        return 0
    }

    mtd impl first()->u64
        where never panics
    {
        return .items[.count]     // swc-expected-error {{strict_err_effect}}
    }

    mtd impl anything() {}
}
