#global #[Swag.StrictSafety]
#global private
using Core

// A global that changes is atomic, guarded, bound to an executor, or 'tls'.

var g_Count: u32     // swc-expected-error {{strict_err_unguarded_storage}}

var g_Names: Array!{String}     // swc-expected-error {{strict_err_unguarded_storage}}

// Right.
var g_Total: Swag.AtomicValue!{u32}

// Right.
tls var g_Depth: u32

// Right.
const Limit = 4_u32

// Right: only '#init' writes it.
var g_Table: [4] u32

#init
{
    for i in 4
    {
        g_Table[i] = cast(u32, i)
    }
}

func counts()->u32
{
    g_Count += 1
    g_Names.add(String.from("a"))
    g_Total.add(1)
    g_Depth += 1
    return g_Table[0] + Limit
}
