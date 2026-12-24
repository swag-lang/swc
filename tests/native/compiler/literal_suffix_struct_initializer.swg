#global private

const DegreesToRadians: f32 = 0.017453292519943295

func approxEqual(left: f32, right: f32)->bool
{
    return left >= right - 0.0001 and left <= right + 0.0001
}

struct LiteralAngle
{
    radians: f32
}

impl LiteralAngle
{
    #[Swag.ConstExpr, Swag.Implicit]
    mtd opSet(valueRadians: f32)
    {
        .radians = valueRadians
    }

    #[Swag.ConstExpr, Swag.Implicit]
    mtd opSetLiteral!{suffix: string}(value: f32)
    {
        #static switch suffix
        {
        case "deg":
            .radians = value * DegreesToRadians

        case "rad":
            .radians = value

        default:
            #error("invalid angle suffix '", suffix, "'")
        }
    }
}

struct RotationCard
{
    angle: LiteralAngle
}

const RotationCards = [
    RotationCard{angle: 10.0_deg},
    RotationCard{angle: -12.0_deg}
    ]

#assert(RotationCards[0].angle.radians == 10.0_f32 * DegreesToRadians)
#assert(RotationCards[1].angle.radians == -12.0_f32 * DegreesToRadians)

#test
{
    let positive = RotationCard{angle: 10.0_deg}
    let negative = RotationCard{angle: -12.0_deg}

    Swag.require(approxEqual(positive.angle.radians, 10.0_f32 * DegreesToRadians))
    Swag.require(approxEqual(negative.angle.radians, -12.0_f32 * DegreesToRadians))
}
