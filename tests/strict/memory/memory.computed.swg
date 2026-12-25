#global #[Swag.StrictSafety]
#global private
using Core

// The compiler runs the code of a constant, and takes it out of the program: nothing is left to check.

const Squares = #run
{
    var result: [4] u32
    for i in result.count
    {
        result[i] = cast(u32, i * i)
    }

    return result
}

func first()->u32 => Squares[1]

func second(names: *Array!{String})
    where ends names
{
    let name = ref names[0]
    names.clear()
    discard name.length + Squares[2]     // swc-expected-error {{strict_err_ended_view}}
}
