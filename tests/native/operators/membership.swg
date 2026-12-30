#global private

var reads = 0

#[Swag.NoInline]
func read(value: s32)->s32
{
    reads += 1
    return value
}

enum Tone: u8 { Warm, Cold, Neutral }

union Sample(Tone)
{
    case .Warm:    warm: s32
    case .Cold:    cold: s32
    case .Neutral: neutral: s32
}

func isColor(tone: Tone)->bool => tone in (.Warm, .Cold)
func isNeutral(sample: Sample)->bool => sample in (.Neutral)
func isCommand(text: string)->bool => text in ("add", "remove")

#test
{
    reads = 0
    Swag.require(read(4) in (0, 2 to 4, 8 until 10))
    Swag.require(reads == 1)
    Swag.require(read(10) not in (0, 2 to 4, 8 until 10))
    Swag.require(reads == 2)

    let outside = read(-1) in (until 0, 5 to 9)
    Swag.require(outside and reads == 3)
    Swag.require(not (false and read(6) in (6)))
    Swag.require(reads == 3)
}

#test
{
    Swag.require(isColor(.Warm) and not isColor(.Neutral))
    Swag.require(isNeutral(.Neutral{7}) and not isNeutral(.Cold{2}))
    Swag.require(isCommand("remove") and not isCommand("set"))

    var total = 0
    for value in [1, 2, 4, 5] where value in (1, 4 to 5)
    {
        total += value
    }
    Swag.require(total == 10)
}

#assert(3 + 2 in (2, 5, 6) and 7 not in (5, 6))
#assert((3 in (3,)) == true)
