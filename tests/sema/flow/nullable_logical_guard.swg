#global private

struct NullableLogicalGuardItem
{
    value: s32
}

func nullableLogicalGuardOrFallthrough(item: maybe *NullableLogicalGuardItem)->s32
{
    if not item or item.value == 0
    {
        return 0
    }

    return item.value
}

func nullableLogicalGuardOrElse(item: maybe *NullableLogicalGuardItem)->s32
{
    if not item or item.value == 0
    {
        return 0
    }
    else
    {
        return item.value
    }
}

func nullableLogicalGuardAndThen(item: maybe *NullableLogicalGuardItem)->s32
{
    if item and item.value != 0
    {
        return item.value
    }

    return 0
}

func nullableLogicalGuardKeepsVarStorageNullable(item: maybe *NullableLogicalGuardItem)->maybe *NullableLogicalGuardItem
{
    if not item
    {
        return null
    }

    var scan = item
    scan = null
    return scan
}
