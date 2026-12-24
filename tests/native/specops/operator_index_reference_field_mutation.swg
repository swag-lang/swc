#global private

struct RefRange
{
    start: u32
    end:   u32
}

struct RefRangeStorage
{
    values: [2] RefRange
    count:  u32
}

impl RefRangeStorage
{
    mtd opIndexPtr(index: u32)->*RefRange
    {
        return ref .values[index]
    }

    mtd add(value: RefRange)
    {
        .values[.count] = value
        .count += 1
    }
}

struct RefRangeModel
{
    selection: RefRangeStorage
}

impl RefRangeModel
{
    mtd split(idx: u32)
    {
        let range: *RefRange = ref .selection[0]
        #assert(#typeof(range) == #type *RefRange)
        let end = range.end

        range.end = idx - 1
        .selection.add(RefRange{idx + 1, end})
    }
}

#test
{
    var model: RefRangeModel
    model.selection.add(RefRange{2, 6})

    model.split(4)

    Swag.require(model.selection.count == 2)
    Swag.require(model.selection.values[0].start == 2)
    Swag.require(model.selection.values[0].end == 3)
    Swag.require(model.selection.values[1].start == 5)
    Swag.require(model.selection.values[1].end == 6)
}
