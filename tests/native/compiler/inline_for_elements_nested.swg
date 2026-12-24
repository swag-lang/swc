#global private

struct Visits
{
    values: [4] s32 = [10, 20, 30, 40]
}

impl Visits
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: s32))
        where not ptr
    {
        for idx in (.values).count
        {
            #inject(stmt, item = me.values[idx])
        }
    }
}

// Inlining this callee at a call site that already sits INSIDE the caller's own
// `for` (whose body is lowered to a void `opVisit` callback) must keep this
// `return true` routed to the callee's own bool result, not to the caller's
// enclosing void callback.
#[Swag.Inline]
func contains(v: Visits, target: s32)->bool
{
    for value in v
    {
        if value == target
        {
            return true
        }
    }
    return false
}

func countCommon(a: Visits, b: Visits)->s32
{
    var n = 0
    for value in a
    {
        if contains(b, value)
        {
            n += 1
        }
    }
    return n
}

#test
{
    let a = Visits{values: [10, 20, 30, 40]}
    let b = Visits{values: [20, 40, 50, 60]}
    Swag.require(countCommon(a, b) == 2)
    Swag.require(countCommon(a, a) == 4)
}
