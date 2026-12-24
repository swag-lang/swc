#global private

func repeatedCallRecursive(values: [*] s32, depth: u32)->s32
{
    if depth == 0
    {
        return 0
    }
    return repeatedCallChecked(values) + repeatedCallRecursive(values, depth - 1)
}

#[Swag.NoInline]
func repeatedCallLoop(values: [*] s32)->s32
{
    var total = 0
    for index in 4
    {
        let selected: maybe [*] s32 = index == 0 ? null : values
        total += repeatedCallGuarded(selected)
    }
    return total
}

#[Swag.NoInline]
func repeatedCallReturnLoop(values: [*] s32)->s32
{
    var total = 0
    for index in 4
    {
        let selected = repeatedCallOptional(values, cast(s32, index))
        if selected
        {
            total += selected[0]
        }
    }
    return total
}

#[Swag.NoInline]
func repeatedCallSetup(values: [*] s32)->s32 => repeatedCallCold(values)

#test
{
    var values = [7_s32, 11]
    Swag.require(repeatedCallRecursive(values.buffer, 4) == 28)
    Swag.require(repeatedCallRecursive(values.buffer, 0) == 0)
    Swag.require(repeatedCallLoop(values.buffer) == 20)
    Swag.require(repeatedCallReturnLoop(values.buffer) == 21)
    Swag.require(repeatedCallSetup(values.buffer) == 7)
}
