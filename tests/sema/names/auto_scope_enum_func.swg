#global private

enum OverA { A, B }
enum OverB { A, B }

#[Swag.EnumFlags]
enum OverFlags: u8
{
    A
    B
}

func overload(_: s32, _: OverA)->s32 { return 10 }
func overload(_: f32, _: OverB)->f32 { return 20.0 }
func withFlags(e: OverFlags)->OverFlags { return e }
func addFlagsByUfcs!{T}(flags: *T, value: T) { deref flags |= value }

func semaTest001()
{
    let r = overload(1.0, .A)
    #assert(#typeof(r) == f32)
}

func fct(_: f32, _: OverB)->f32 { return 20.0 }

struct Vec2
{
    x: f32
    y: f32
}

func semaTest002()
{
    let r2 = overload(1_s32, OverA.A)
    #assert(#typeof(r2) == s32)
}

func semaTest003()
{
    let r3 = fct(1.0, .A)
    #assert(#typeof(r3) == f32)
}

func semaTest004()
{
    let flags = withFlags(.A | .B)
    Swag.assert(flags == OverFlags.A | OverFlags.B)
}

func semaTest005()
{
    var flags = OverFlags.A
    flags.addFlagsByUfcs(.B)
    Swag.assert(flags == OverFlags.A | OverFlags.B)
}
