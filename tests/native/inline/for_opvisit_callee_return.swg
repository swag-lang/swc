#global private

using Swag

struct InlineBug10VisitBytes
{
    values: [5] u8
    count:  u64
}

impl InlineBug10VisitBytes
{
    mtd const reversed()->ConstReversedSlice!{u8}
    {
        return reverseSlice(Swag.makeSlice(ref me.values[0], me.count))
    }

    #[Macro]
    mtd const visitBytes!{ptr: bool}(stmt: #code(item: u8, index: u64))
        where not ptr
    {
        for ordinal in .count
        {
            let idx = ordinal

            #inject(stmt, item = me.values[idx], index = idx)
        }
    }

    #[Macro, Swag.CalleeReturn]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: u8, index: u64))
    {
        .visitBytes!{ptr}(stmt)
    }
}

#[Swag.Inline]
func inlineBug10ReverseIndexOfVisitAtLeast(values: InlineBug10VisitBytes, minValue: u8)->u64
{
    for value, index in (values).reversed()
    {
        if value < minValue
        {
            continue
        }

        return index
    }

    return Swag.U64.Max
}

func bug10ReverseIndexOfVisitAtLeast(values: InlineBug10VisitBytes, minValue: u8)->u64
{
    for value, index in (values).reversed()
    {
        if value < minValue
        {
            continue
        }

        return index
    }

    return Swag.U64.Max
}

#test
{
    var values      = [1_u8, 4, 2, 9, 3]
    let visitValues = InlineBug10VisitBytes{values, values.count}
    Swag.require(bug10ReverseIndexOfVisitAtLeast(visitValues, 8) == 3)
    Swag.require(inlineBug10ReverseIndexOfVisitAtLeast(visitValues, 8) == 3)
    Swag.require(inlineBug10ReverseIndexOfVisitAtLeast(visitValues, 10) == Swag.U64.Max)
}
