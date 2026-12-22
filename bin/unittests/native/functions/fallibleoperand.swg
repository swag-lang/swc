#global private

var g_Live: s32     // Owners built and not dropped yet

struct Owner
{
    value: u32
    text:  string
    pad:   [2] u64     // Returned through caller storage
}

impl Owner
{
    mtd opDrop()
    {
        // A second drop of the same owner finds the value cleared
        Swag.require(.value != 0)
        .value = 0
        g_Live -= 1
    }

    mtd opPostCopy()
    {
        g_Live += 1
    }
}

#[Swag.NoInline]
func build(value: u32)->Owner
{
    g_Live += 1
    return {value, text: "owned", pad: [0, 0]}
}

#[Swag.NoInline]
func buildFallible(value: u32, succeed: bool)->Owner fail
{
    if not succeed
    {
        fail 17_s32
    }
    return build(value)
}

#[Swag.NoInline]
func read(owner: Owner)->u32 => owner.value

#[Swag.NoInline]
func readFallible(owner: Owner, succeed: bool)->u32 fail
{
    if not succeed
    {
        fail 19_s32
    }
    return owner.value
}

#[Swag.NoInline]
func add(first: Owner, second: u32)->u32 => first.value + second

#[Swag.NoInline]
func viewFallible(owner: Owner, succeed: bool)->string fail
{
    if not succeed
    {
        fail 23_s32
    }
    return owner.text
}

func check(name: string, value, expected: u32)
{
    Swag.require(value == expected, name)
}

// Temporaries end with the statement that builds them, so this has to be another one
func requireNoOwner()
{
    Swag.require(g_Live == 0)
}

// An operand that crosses 'try' ends with its statement, or with the failure
#[Swag.NoInline]
func propagate(succeed: bool)->u32 fail
{
    let first  = try readFallible(build(3), succeed)
    let second = add(build(4), try readFallible(build(5), succeed))
    requireNoOwner()
    return first + second
}

#test
{
    check("try", expect propagate(true), 12)
    check("try fails", catch propagate(false) orelse 1, 1)
    check("expect", expect readFallible(build(3), true), 3)
    requireNoOwner()
}

// A failure also ends the operands that completed before the call that fails
#[Swag.NoInline]
func failSecondOperand()->u32 fail
{
    return add(build(4), try readFallible(build(5), false))
}

#test
{
    check("completed operand", catch failSecondOperand() orelse 1, 1)
    requireNoOwner()
}

// The operands of 'catch' exist on both paths, its fallback on one only
#test
{
    for succeed in [false, true]
    {
        let expected: u32 = succeed ? 3 : 7
        check("catch", catch readFallible(build(3), succeed) orelse 7, expected)
        check("fallback operand", catch readFallible(build(3), succeed) orelse read(build(7)), expected)
        check("nested", catch readFallible(build(3), succeed) orelse catch readFallible(build(7), true) orelse 0, expected)
        requireNoOwner()

        let count = (catch viewFallible(build(3), succeed) orelse "missing").count
        check("view", cast(u32, count), succeed ? 5 : 7)
        requireNoOwner()
    }
}

// A handled owner belongs to the expression that reads it, whichever path made it
#test
{
    for succeed in [false, true]
    {
        let expected: u32 = succeed ? 3 : 7
        check("read member", (catch buildFallible(3, succeed) orelse build(7)).value, expected)
        check("argument", read(catch buildFallible(3, succeed) orelse build(7)), expected)
        requireNoOwner()

        var value: u32
        scope
        {
            let other = build(7)
            var owner = build(1)
            owner = catch buildFallible(3, succeed) orelse other
            value = owner.value
            Swag.require(other.value == 7)
        }
        check("copied fallback", value, expected)
        requireNoOwner()
    }
}

// A branch that is not taken builds nothing, and drops nothing
#test
{
    for taken in [false, true]
    {
        let expected: u32 = taken ? 3 : 0
        check("conditional", taken ? read(build(3)) : 0, expected)
        check("both branches", taken ? read(build(3)) : read(build(4)), taken ? 3 : 4)
        check("and", taken and read(build(3)) == 3 ? 3 : 0, expected)
        check("or", not taken or read(build(3)) != 3 ? 0 : 3, expected)
        requireNoOwner()
    }
}

// Each iteration starts without the values that the previous one built
#test
{
    var sum: u32
    for i in 4
    {
        sum += i % 2 == 0 ? read(build(3)) : 1
    }
    check("alternating branches", sum, 8)
    requireNoOwner()

    for i in 3
    {
        discard i
        sum += catch readFallible(build(3), false)
        {
            break
        }
    }
    check("break", sum, 8)
    requireNoOwner()

    for i in 3
    {
        discard i
        sum += add(build(1), catch readFallible(build(3), false)
        {
            continue
        })
    }
    check("continue", sum, 8)
    requireNoOwner()
}

// A handler that returns abandons the operands of the whole expression
#[Swag.NoInline]
func leaveExpression(succeed: bool)->u32
{
    return add(build(2), catch readFallible(build(3), succeed)
    {
        return 9
    })
}

#test
{
    check("handler falls through", leaveExpression(true), 5)
    check("handler returns", leaveExpression(false), 9)
    requireNoOwner()
}

struct Holder
{
    count: u64
}

impl Holder
{
    mtd opSet(value: string)
    {
        .count = value.count
    }
}

// An assignment operator reads its value during the call only
#[Swag.NoInline]
func assignView(holder: *Holder, succeed: bool) fail
{
    deref holder = try viewFallible(build(3), succeed)
}

#test
{
    var holder: Holder
    expect assignView(ref holder, true)
    check("assignment operator", cast(u32, holder.count), 5)
    discard catch assignView(ref holder, false)
    check("assignment operator fails", cast(u32, holder.count), 5)
    requireNoOwner()
}

struct Slot
{
    owner: Owner
}

impl Slot
{
    mtd opIndexSet(index: u64, value: Owner)
    {
        discard index
        .owner = value
    }
}

// An index assignment copies the handled owner, which then ends with the statement
#test
{
    for succeed in [false, true]
    {
        var value: u32
        scope
        {
            var slot = Slot{build(1)}
            slot[0] = catch buildFallible(3, succeed) orelse build(7)
            value   = slot.owner.value
            slot[0] = catch buildFallible(4, succeed)
            {
                continue
            }
        }
        check("index assignment", value, 3)
        requireNoOwner()
    }
}
