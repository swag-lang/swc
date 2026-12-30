#global #[Swag.StrictSafety]
#global private

/**
# The 'while' Loop

A `while` loop repeatedly executes a block of code as long as its condition evaluates to `true`.
Once the condition becomes `false`, the loop terminates. Use `for { ... }` to repeat a block unconditionally.
*/
#test
{
    var i = 0
    while i < 10
    {
        i += 1
    }

    Swag.require(i == 10)
}

/**
# Breaking Out of a 'while' Loop

The `break` statement allows an early exit from a `while` loop before the condition becomes `false`.
This is useful when you need to stop the loop based on a specific condition.
*/
#test
{
    var i = 0
    while i < 10
    {
        if i == 5
        {
            break
        }

        i += 1
    }

    Swag.require(i == 5)
}

/**
# Skipping Iterations with 'continue'

The `continue` statement skips the current iteration and jumps to the next one.
It is useful for ignoring specific cases within the loop.
*/
#test
{
    var sum = 0
    var i   = 0

    while i < 10
    {
        i += 1
        if i % 2 == 0
        {
            continue
        }

        sum += i
    }

    Swag.require(sum == 25)
}

/**
# Nested 'while' Loops

A `while` loop can contain another `while` loop.
`break` and `continue` only affect the loop in which they are directly used.
*/
#test
{
    var i     = 0
    var j     = 0
    var count = 0

    while i < 3
    {
        j = 0
        while j < 3
        {
            if j == 2
            {
                break
            }

            count += 1
            j     += 1
        }

        i += 1
    }

    Swag.require(count == 6)
}

/**
# Using 'while' with Complex Conditions

The condition in a `while` loop can include logical operators such as `and` and `or`
for more complex and controlled iteration logic.
*/
#test
{
    var a = 0
    var b = 1
    var iterations = 0

    while a < 100 and b < 200
    {
        a += 10
        b += 20
        iterations += 1
    }

    Swag.require(a == 100)
    Swag.require(b == 201)
    Swag.require(iterations == 10)
}

/**
# Declaring a Value with 'while let'

A `while` can declare a value with `let`, `var`, or `const`, with the rules of
[an `if`](#_005_001_if_swg). The initializer is evaluated before each turn, and the loop ends once its value is null.
This suits a call that gives the next item of something, or nothing when it is over.

The name belongs to one turn: its value ends with the turn, also when `continue` or `break` leaves it.
*/
#test
{
    struct Node
    {
        value: s32
        #[Swag.View]
        next:  maybe *Node
    }

    var last  = Node{3, null}
    var first = Node{4, ref last}

    var at: maybe *Node = ref first
    var sum = 0
    while let node = at
    {
        // Inside the loop, `node` is not null.
        sum += node.value
        at  = node.next
    }

    Swag.require(sum == 7)
}

/**
An optional `where` adds a condition, which ends the loop when it is false.
A declaration whose value cannot be null needs one.
*/
#test
{
    var left  = 5
    var turns = 0
    while let half = left / 2 where half > 0
    {
        left  = half
        turns += 1
    }

    Swag.require(turns == 2)
}

/**
`while value is T as name` goes on as long as a dynamic value holds a `T`, and binds it.
*/
#test
{
    var first  = 10
    var second = 20
    var last   = "end"
    let values: [3] any = [first, second, last]
    var i      = 0
    var sum    = 0
    while values[i] is s32 as number
    {
        sum += deref number
        i   += 1
    }

    Swag.require(sum == 30)
}
