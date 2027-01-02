#global private
#global #[Swag.StrictSafety]

const A: s32  = 1
const B: bool = cast(bool, A)
#assert(B == true)

func takesS32(value: s32)->s32 { return value }
func takesU64(value: u64)->u64 { return value }
func takesF64(value: f64)->f64 { return value }

#[Swag.Inline]
func retU64Short()->u64 => cast(u64, 42)

#test
{
    var value: f32 = 12.75
    Swag.require(takesS32(cast(s32, value)) == 12)
}

#test
{
    const value:  bool = true
    const result: s32  = cast(s32, value)
    #assert(result == 1)
    Swag.require(result == 1)
}

#test
{
    func retU64()->u64 { return 42 }
    Swag.require(cast(s32, retU64()) == 42)
}

#test
{
    #[Swag.Inline]
    func retU64()->u64 { return 42 }
    Swag.require(cast(s32, retU64()) == 42)
}

#test
{
    var value: u16 = 7
    Swag.require(takesU64(cast(u64, value)) == 7)
    Swag.require(takesF64(cast(f64, value)) == 7.0)
}

#test
{
    Swag.require(cast(s32, retU64Short()) == 42)
    Swag.require(takesS32(cast(s32, retU64Short())) == 42)
}
