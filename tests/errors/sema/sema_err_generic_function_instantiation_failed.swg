#global private

enum CompressionLevel: u32
{
    NoCompression
    BestSpeed
}

func minLike!{T}(x, y: T)->T => x
func minLike(x, y: u32)->u32 { discard y
    return x }

#test
{
    minLike(10_u32, CompressionLevel.BestSpeed)     // swc-expected-error {{sema_err_generic_function_instantiation_failed}}
}

func zipLike!{N: s32}(lhs: [N] s32, rhs: [N] s32) {}
func zipLike(lhs, rhs: s32) { discard lhs, rhs }

#test
{
    const lhs: [2] s32 = [1, 2]
    const rhs: [3] s32 = [3, 4, 5]
    zipLike(lhs, rhs)     // swc-expected-error {{sema_err_generic_function_instantiation_failed}}
}

func ping!{T}()->s32       => 1
func ping(value: s32)->s32 => value

#test
{
    ping()     // swc-expected-error {{sema_err_generic_function_instantiation_failed}}
}

func severityLike!{T}(value: T)->u8
    #when T == s32 or T == s64
{
    return 1
}

func severityLike(value: bool)->u8 { discard value
    return 0 }

#test
{
    severityLike("high")     // swc-expected-error {{sema_err_generic_function_instantiation_failed}}
}
