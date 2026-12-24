#global private

// Inlining a callee whose body contains a `for` must keep an early `return` inside
// the loop routed to the inlined callee's result. A custom `opVisit` lowers the loop body
// into a void `#code` callback, so the materialized return must not bind to that void
// callback. Marked `#[Swag.Inline]` callees exercise this deterministically (inlined under
// MarkedOnly and Auto); the unmarked twins exercise the Auto size/shape heuristic, which
// both configurations run.

struct ReturnVisits
{
    values: [3] s32 = [4, 5, 6]
}

impl ReturnVisits
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: s32, index: u64))
        where not ptr
    {
        if not (.values).count
        {
            return
        }

        var remain = (.values).count
        scope(Up)
        for idx in (.values).count
        {
            scope(Down)
            {
                #inject(stmt, item = me.values[idx], index = idx, break = break to Up, continue = break to Down)
            }

            remain -= 1
            if not remain
            {
                break
            }
        }
    }
}

// ---- `for` over a slice (builtin iteration) ----

#[Swag.Inline]
func findFirstEven(values: [..] const s32)->s32
{
    for v in values
    {
        if (v & 1) == 0
        {
            return v
        }
    }
    return -1
}

#[Swag.Inline]
func sumAll(values: [..] const s32)->s32
{
    var total = 0
    for v in values
    {
        total += v
    }
    return total
}

// ---- `for` over a custom `opVisit` (loop body lowered to a void callback) ----

#[Swag.Inline]
func findValue(target: s32)->bool
{
    var values = ReturnVisits{}
    for value in values
    {
        if value == target
        {
            return true
        }
    }
    return false
}

#[Swag.Inline]
func indexOfValue(target: s32)->s32
{
    var values = ReturnVisits{}
    for value, index in values
    {
        if value == target
        {
            return cast(s32, index)
        }
    }
    return -1
}

// ---- Unmarked twins: auto-inline candidates under `-bc release` (Auto mode) ----

func findFirstEvenAuto(values: [..] const s32)->s32
{
    for v in values
    {
        if (v & 1) == 0
        {
            return v
        }
    }
    return -1
}

func findValueAuto(target: s32)->bool
{
    var values = ReturnVisits{}
    for value in values
    {
        if value == target
        {
            return true
        }
    }
    return false
}

#test
{
    let data = [2, 3, 4, 5, 6]

    Swag.require(findFirstEven(data) == 2)
    Swag.require(findFirstEven([1, 3, 5]) == -1)
    Swag.require(sumAll(data) == 20)

    Swag.require(findValue(6))
    Swag.require(findValue(4))
    Swag.require(not findValue(99))
    Swag.require(indexOfValue(5) == 1)
    Swag.require(indexOfValue(99) == -1)

    Swag.require(findFirstEvenAuto(data) == 2)
    Swag.require(findValueAuto(6))
    Swag.require(not findValueAuto(99))
}
