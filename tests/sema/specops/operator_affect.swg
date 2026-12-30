#global private

struct SetSource
{
    value: s32
}

struct SetTarget
{
    value:    s32
    tag:      s32
    sentinel: s32 = 1234
}

impl SetTarget
{
    mtd opSet(value: s32)
    {
        .value = value
        .tag   = 10
    }

    mtd opSet(value: f32)
    {
        .value = cast(s32, value)
        .tag   = 20
    }

    mtd opSet(other: SetSource)
    {
        .value = other.value + 1
        .tag   = 30
    }
}

struct SetHolder
{
    target: SetTarget
}

struct ParamSetTarget
{
    value:    s32
    tag:      s32
    sentinel: s32 = 777
}

impl ParamSetTarget
{
    mtd opSet(value: s32)
    {
        .value = value
        .tag   = 10
    }

    #[Swag.Implicit]
    mtd opSet(value: u16)
    {
        .value = cast(s32, value)
        .tag   = 20
    }

    mtd opSet(value: u64)
    {
        .value    = cast(s32, value)
        .tag      = 30
        .sentinel = cast(s32, value)
    }
}

struct ConstSetVector2
{
    x, y: f32
}

enum ConstPaletteSource: u32
{
    Gray = 0xFF808080
    Blue = 0xFF3366CC
}

struct ConstPaletteColor
{
    raw: u32
}

impl ConstPaletteColor
{
    #[Swag.ConstExpr, Swag.Implicit]
    mtd opSet(value: ConstPaletteSource)
    {
        .raw = cast(u32, value)
    }
}

struct ConstPaletteCard
{
    label: string
    color: ConstPaletteColor
}

impl ConstSetVector2
{
    #[Swag.ConstExpr]
    mtd opSet(one: f32)
    {
        .x, .y = one
    }
}

struct LiteralSetTarget
{
    timeInSeconds: f32
}

impl LiteralSetTarget
{
    #[Swag.Implicit]
    mtd opSetLiteral!{suffix: string}(value: s32)
    {
        #static switch suffix
        {
        case "s":
            .timeInSeconds = value

        case "ms":
            .timeInSeconds = value / 1000.0

        case "min":
            .timeInSeconds = value * 60.0

        case "h":
            .timeInSeconds = value * 3600.0

        default:
            #error("invalid duration literal suffix '", suffix, "'")
        }
    }
}

struct LiteralOverloadTarget
{
    timeInSeconds: f32
    tag: s32
}

impl LiteralOverloadTarget
{
    #[Swag.Implicit]
    mtd opSetLiteral!{suffix: string}(value: s32)
    {
        .tag = 10

        #static switch suffix
        {
        case "s":
            .timeInSeconds = value

        case "ms":
            .timeInSeconds = value / 1000.0

        case "min":
            .timeInSeconds = value * 60.0

        case "h":
            .timeInSeconds = value * 3600.0

        default:
            #error("invalid duration literal suffix '", suffix, "'")
        }
    }

    #[Swag.Implicit]
    mtd opSetLiteral!{suffix: string}(value: f32)
    {
        .tag = 20

        #static switch suffix
        {
        case "s":
            .timeInSeconds = value

        case "ms":
            .timeInSeconds = value / 1000.0

        case "min":
            .timeInSeconds = value * 60.0

        case "h":
            .timeInSeconds = value * 3600.0

        default:
            #error("invalid duration literal suffix '", suffix, "'")
        }
    }
}

const ConstSetOne: ConstSetVector2 = 1.0
const ConstPaletteCardOne = ConstPaletteCard{"gray", ConstPaletteSource.Gray}
const ConstPaletteCards   = [
    ConstPaletteCard{"gray", ConstPaletteSource.Gray},
    ConstPaletteCard{"blue", ConstPaletteSource.Blue}
    ]
const ConstPaletteColors: [2] ConstPaletteColor = [ConstPaletteSource.Gray, ConstPaletteSource.Blue]
#assert(ConstSetOne.x == 1.0)
#assert(ConstSetOne.y == 1.0)
#assert(ConstPaletteCardOne.color.raw == 0xFF808080_u32)
#assert(ConstPaletteCards[1].color.raw == 0xFF3366CC_u32)
#assert(ConstPaletteColors[0].raw == 0xFF808080_u32)

func semaTest001()
{
    var target = SetTarget{}
    target = 42_s32
    target = 3.5_f32
    let source = SetSource{value: 8}
    target = source

    #assert(#typeof(target) == SetTarget)
}

func semaTest002()
{
    let fromInt:   SetTarget = 42_s32
    var fromFloat: SetTarget = 3.5_f32

    #assert(#typeof(fromInt) == SetTarget)
    #assert(#typeof(fromFloat) == SetTarget)
}

func semaTest003()
{
    var lhs = SetTarget{value: 1, tag: 2}
    var rhs = SetTarget{value: 9, tag: 11}
    lhs = rhs

    #assert(#typeof(lhs) == SetTarget)
}

func semaTest004()
{
    var holder = SetHolder{}
    holder.target = 77_s32
}

func semaTest005()
{
    var target = SetTarget{}
    let ptr    = ref target
    deref ptr = 99_s32
}

func semaTest006()
{
    func takesExplicit(_: ParamSetTarget) {}
    func takesImplicit(_: ParamSetTarget) {}

    takesExplicit(cast(ParamSetTarget, 5_s32))
    takesImplicit(7_u16)

    let complete: ParamSetTarget = 2_u64
    #assert(#typeof(complete) == ParamSetTarget)
}

func semaTest007()
{
    let delay1: LiteralSetTarget = 5_s
    let delay2: LiteralSetTarget = 500_ms
    let delay3                   = cast(LiteralSetTarget, 2_min)
    var delay4                   = LiteralSetTarget{}
    delay4 = 1_h

    func takesImplicit(_: LiteralSetTarget) {}
    takesImplicit(5_ms)

    #assert(#typeof(delay1) == LiteralSetTarget)
    #assert(#typeof(delay2) == LiteralSetTarget)
    #assert(#typeof(delay3) == LiteralSetTarget)
    #assert(#typeof(delay4) == LiteralSetTarget)
}

func semaTest008()
{
    let fromInt:   LiteralOverloadTarget = 5_s
    let fromFloat: LiteralOverloadTarget = 1.5_s

    let castInt   = cast(LiteralOverloadTarget, 250_ms)
    let castFloat = cast(LiteralOverloadTarget, 0.5_h)

    func takesImplicit(_: LiteralOverloadTarget) {}
    takesImplicit(2_min)
    takesImplicit(250.0_ms)

    #assert(#typeof(fromInt) == LiteralOverloadTarget)
    #assert(#typeof(fromFloat) == LiteralOverloadTarget)
    #assert(#typeof(castInt) == LiteralOverloadTarget)
    #assert(#typeof(castFloat) == LiteralOverloadTarget)
}

func semaTest009()
{
    #assert(#typeof(ConstPaletteCardOne) == ConstPaletteCard)
    #assert(#typeof(ConstPaletteCards) == #type [2] ConstPaletteCard)
    #assert(#typeof(ConstPaletteColors) == #type [2] ConstPaletteColor)
    #assert(ConstPaletteCardOne.color.raw == 0xFF808080_u32)
    #assert(ConstPaletteCards[1].color.raw == 0xFF3366CC_u32)
    #assert(ConstPaletteColors[0].raw == 0xFF808080_u32)
}
