#global private

// Each method tests a scalar field through its implicit conversion to 'bool'. Auto-inlining
// qualifies the field under that conversion, so the condition must still read the receiver's
// field, not a same-named field of a 'with' subject in the caller.
struct ConditionCursor
{
    seek:  u64
    flags: u8
    scale: f32
}

struct ConditionOther
{
    seek:  u64
    flags: u8
    scale: f32
}

impl ConditionCursor
{
    mtd const pick()->u64 => .seek ? 10 : 20
    mtd const narrowPick()->u32 => .flags ? 3 : 4
    mtd const floatPick()->u32 => .scale ? 5 : 6

    mtd const branch()->u64
    {
        if .seek
        {
            return .seek + 1
        }
        return 7
    }
}

#[Swag.NoInline]
func conditionSum(cursor: *ConditionCursor)->u64
{
    return cursor.pick() + cursor.narrowPick() + cursor.floatPick() + cursor.branch()
}

#[Swag.NoInline]
func conditionSumUnderWith(cursor: *ConditionCursor, other: *ConditionOther)->u64
{
    with other
    {
        return cursor.pick() + cursor.narrowPick() + cursor.floatPick() + cursor.branch()
    }
}

#test
{
    var cursor: ConditionCursor
    Swag.require(conditionSum(ref cursor) == 20 + 4 + 6 + 7)

    cursor.seek  = 0x1_0000_0000
    cursor.flags = 0x80
    cursor.scale = 0.5
    Swag.require(conditionSum(ref cursor) == 10 + 3 + 5 + 0x1_0000_0001)

    var other = ConditionOther{seek: 0, flags: 0, scale: 0}
    Swag.require(conditionSumUnderWith(ref cursor, ref other) == 10 + 3 + 5 + 0x1_0000_0001)

    cursor = ConditionCursor{}
    other  = ConditionOther{seek: 9, flags: 1, scale: 1}
    Swag.require(conditionSumUnderWith(ref cursor, ref other) == 20 + 4 + 6 + 7)
}
