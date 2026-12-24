#global public

// A table with one value for each value of the enum `Kind`, numbered from zero.
//
// It is an array indexed by a number, because `swc-cpp` refuses an enum of more than 128 `u8` values as
// an array dimension.
internal struct KindTable!{Kind, Value, Count: u64}
{
    values: [Count] Value
}

internal impl KindTable
{
    // Changes the value of `kind`.
    #[Swag.Inline]
    mtd set(kind: Kind, value: Value) { .values[cast(u64, kind)] = value }

    // Returns the value of `kind`.
    #[Swag.Inline]
    mtd const at(kind: Kind)->Value => .values[cast(u64, kind)]
}
