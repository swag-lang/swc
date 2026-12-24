#global private

enum OverA { A, B }
enum OverB { A, B }

#[Swag.Strict]
alias StrictOverB = OverB

func overload(_: s32, _: OverA)->s32 { return 10 }
func overload(_: f32, _: OverB)->f32 { return 20.0 }
func overloadStrictAlias(_: s32, _: OverA)->s32 { return 30 }
func overloadStrictAlias(_: f32, _: StrictOverB)->f32 { return 40.0 }
func strictAliasEnumArg(e: StrictOverB)->s32
{
    if e == cast(StrictOverB, OverB.A)
    {
        return 1
    }
    return 2
}

// Overload resolution via auto-scope enum arg
#test
{
    let r = overload(1.0, .A)
    #assert(#typeof(r) == f32)
    Swag.require(r == 20.0)
}

func fct(_: f32, _: OverB)->f32 { return 20.0 }

struct Vec2
{
    x: f32
    y: f32
}

impl Vec2
{
    func set_axis(axis: OverA, _: f32)
    {
        if axis == .A {}
        else if axis == .B {}
    }

    mtd toto() {}

    func titi()->Vec2
    {
        set_axis(.A, 1.0)
        return {}
    }
}

// Explicit enum qualification in overload call
#test
{
    let r2 = overload(1_s32, OverA.A)
    #assert(#typeof(r2) == s32)
    Swag.require(r2 == 10)
}

// Auto-scope enum in non-overloaded call
#test
{
    let r3 = fct(1.0, .A)
    #assert(#typeof(r3) == f32)
    Swag.require(r3 == 20.0)
}

#test
{
    Swag.require(strictAliasEnumArg(.A) == 1)
    Swag.require(strictAliasEnumArg(.B) == 2)

    let r4 = overloadStrictAlias(1.0, .A)
    #assert(#typeof(r4) == f32)
    Swag.require(r4 == 40.0)
}

#[Swag.EnumFlags]
enum ConflictingFlagName
{
    Name
    Other
}

func has!{T}(flags, value: T)->bool
{
    return flags & value != 0
}

func add!{T}(flags: *T, value: T)
{
    deref flags |= value
}

struct ConflictingFlagOwner {}

impl ConflictingFlagOwner
{
    attr Name(text: string)

    mtd checkFlags()
    {
        var flags = ConflictingFlagName.Name
        flags.add(.Other)
        Swag.assert(flags.has(.Name))
        Swag.assert(flags.has(.Other))
    }
}

#test
{
    var owner: ConflictingFlagOwner
    owner.checkFlags()
}
