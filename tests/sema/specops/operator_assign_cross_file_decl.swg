struct CrossFileAssignBox
{
    value: s32
}

impl CrossFileAssignBox
{
    mtd opAssign!{op: Swag.Operator}(rhs: s32)
        where op == .AddAssign
    {
        .value += rhs
    }
}
