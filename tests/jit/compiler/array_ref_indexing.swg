#global private

struct RefIndexContainer
{
    values: [2] s32
}

struct GenericRefIndexContainer!{T}
{
    values: [2] T
}

impl RefIndexContainer
{
    mtd const opIndexPtr(index: u64)->*const s32
    {
        return ref .values[index]
    }

    mtd opIndexPtr(index: u64)->*s32
    {
        return ref .values[index]
    }
}

impl GenericRefIndexContainer
{
    mtd const opIndexPtr(index: u64)->*const T
    {
        return ref .values[index]
    }

    mtd opIndexPtr(index: u64)->*T
    {
        return ref .values[index]
    }
}

func arrayRefFirst(op: *RefIndexContainer)->s32
{
    return op[0]
}

func arrayRefDouble(op: *RefIndexContainer)->s32
{
    let value = op[0]
    return value + op[0]
}

func arrayRefWrite(op: *RefIndexContainer)
{
    op[0] = 42
}

struct LoopRefIndexContainer
{
    values: [6] s32
}

impl LoopRefIndexContainer
{
    mtd const opIndexPtr(index: u64)->*const s32
    {
        return ref .values[index]
    }

    mtd opIndexPtr(index: u64)->*s32
    {
        return ref .values[index]
    }

    mtd opIndexSet(index: u64, value: s32)
    {
        .values[index] = value
    }
}

#test
{
    var values = RefIndexContainer{values: [11, 99]}
    Swag.require(arrayRefFirst(ref values) == 11)
}

#test
{
    var values = RefIndexContainer{values: [12, 99]}
    Swag.require(arrayRefDouble(ref values) == 24)
}

#test
{
    var values = RefIndexContainer{values: [1, 2]}
    arrayRefWrite(ref values)
    Swag.require(values[0] == 42)
}

#test
{
    var all = [RefIndexContainer{values: [7, 0]}, RefIndexContainer{values: [13, 0]}]
    Swag.require(arrayRefFirst(ref all[0]) == 7)
    Swag.require(arrayRefFirst(ref all[1]) == 13)
}

#test
{
    func genericFirst(op: *GenericRefIndexContainer!{s32})->s32
    {
        return op[0]
    }

    var values = GenericRefIndexContainer!{s32}{values: [21, 34]}
    Swag.require(genericFirst(ref values) == 21)
}

func refIndexSentinelSum(values: *LoopRefIndexContainer, index: *s32)->s32
{
    var result = 0
    while values[deref index] != 99
    {
        result      += values[deref index + 1]
        deref index += 2
    }

    return result
}

func refIndexAssignAt(values: *LoopRefIndexContainer, index: *s32, value: s32)
{
    values[deref index] = value
}

func refNestedIndexAssign(values: *LoopRefIndexContainer, index: *s32, value: s32)
{
    values[values[deref index + 1]] = value
}

#test
{
    var values = LoopRefIndexContainer{values: [7, 11, 13, 17, 99, 0]}
    var index  = 0
    Swag.require(refIndexSentinelSum(ref values, ref index) == 28)
    Swag.require(index == 4)
}

#test
{
    var values = LoopRefIndexContainer{values: [5, 8, 13, 21, 34, 55]}
    var index  = 1
    refIndexAssignAt(ref values, ref index, 42)
    Swag.require(values[1] == 42)
    Swag.require(index == 1)
}

#test
{
    var values = LoopRefIndexContainer{values: [0, 4, 2, 3, 1, 5]}
    var index  = 0
    refNestedIndexAssign(ref values, ref index, 42)
    Swag.require(values[4] == 42)
    Swag.require(index == 0)
}
