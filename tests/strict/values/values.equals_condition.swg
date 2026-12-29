#global #[Swag.StrictSafety]
#global private
using Core

// `==` on a value that holds a type with `opEquals` is written by the compiler, which proves no condition of that method.

struct Wrong
{
    value: u64
}

impl Wrong
{
    mtd opEquals(other: Wrong)->bool when other.value < 4 => true     // swc-expected-error {{strict_err_equals_condition}}
}

struct Right
{
    value: u64
}

impl Right
{
    mtd opEquals(other: Right)->bool => .value == other.value

    mtd opEquals(limit: u32)->bool when limit < 4 => .value == limit
}
