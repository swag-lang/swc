#global private

// An enum without a member worth zero takes its first member as default value, wherever nothing gives one.

enum Color: u8 { Red = 5, Green }
enum Ratio: f32 { Half = 0.5, Whole = 1.0 }
enum Answer: u8 { No, Yes }

#[Swag.EnumFlags]
enum Marks: u8 { Left, Right }

enum Name: maybe string { Active = "active", Idle = "idle" }
enum Opened: maybe string { Ready = "ready", Absent = null }
enum Pair: [2] s32 { High = [7, 8], Low = [1, 2] }
enum Yes: bool { Sure = true }

struct Named
{
    name:  Name
    names: [3] Name
    pair:  Pair
    yes:   Yes
}

var g_Name:  Name
var g_Named: Named

#test
{
    var name:   Name
    var opened: Opened
    var pair:   Pair
    var named:  Named
    Swag.require(g_Name == .Active and g_Named.name == .Active and g_Named.names[2] == .Active)
    Swag.require(name == .Active and named.names[1] == .Active)
    Swag.require(cast(maybe string, opened) == null)
    Swag.require(cast([2] s32, pair)[0] == 7 and cast([2] s32, g_Named.pair)[1] == 8 and cast([2] s32, named.pair)[1] == 8)
    Swag.require(cast(bool, named.yes) and cast(bool, g_Named.yes))
}

struct Pixel
{
    color:  Color
    colors: [3] Color
    count:  u32
}

struct Image
{
    pixel: Pixel
    more:  [200] Pixel
}

var g_Color:  Color
var g_Pixel:  Pixel
var g_Colors: [4] Color

#test
{
    Swag.require(g_Color == .Red)
    Swag.require(g_Pixel.color == .Red)
    Swag.require(g_Pixel.colors[2] == .Red)
    Swag.require(g_Colors[3] == .Red)
}

#test
{
    var color:  Color
    var pixel:  Pixel
    var colors: [4] Color
    var image:  Image
    var ratio:  Ratio
    Swag.require(color == .Red)
    Swag.require(pixel.colors[1] == .Red)
    Swag.require(colors[2] == .Red)
    Swag.require(image.more[199].color == .Red)
    Swag.require(ratio == .Half)
}

#test
{
    var colors: [2] Color = [.Green, .Green]
    Swag.init(ref colors[0], 2)
    Swag.require(colors[0] == .Red)
    Swag.require(colors[1] == .Red)
}

// Zero is a member of these ones.
#test
{
    var answer: Answer
    var marks:  Marks
    Swag.require(answer == .No)
    Swag.require(cast(u32, marks) == 0)
}
