// An automatically inlined body keeps the names its own namespace gives to types, even when the
// scope that calls it does not see them.
namespace InlineTypeNames
{
    enum Color
    {
        Red
        Green
        Blue
    }

    alias Hue = Color

    struct Sample
    {
        value: u64
    }

    impl Sample
    {
        const Limit = 5_u64
    }

    func isColorIndex(index: u64)->bool => index < Color.count

    func isBlue(index: u64)->bool => index == cast(u64, Hue.Blue)

    func isBelowLimit(index: u64)->bool => index < Sample.Limit

    func colorFromIndex(index: u64)->Color
    {
        for color in Color where cast(u64, color) == index
        {
            return color
        }

        return .Red
    }

    func throughSample(index: u64)->u64
    {
        let sample = Sample{index}
        return sample.value
    }
}

#test
{
    var index = 1_u64
    Swag.assert(InlineTypeNames.isColorIndex(index))
    Swag.assert(InlineTypeNames.isBelowLimit(index))
    Swag.assert(InlineTypeNames.colorFromIndex(index) == .Green)
    Swag.assert(InlineTypeNames.throughSample(index) == 1)

    index = 2
    Swag.assert(InlineTypeNames.isBlue(index))
    index = 3
    Swag.assert(not InlineTypeNames.isColorIndex(index))
}
