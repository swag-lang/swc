#global private

struct Counter
{
    n: s32
}

impl Counter
{
    mtd count()
    {
        catch step() as err
        .n += 1

        let value = catch stepValue() as err
        .n += value
    }
}
