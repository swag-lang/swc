#global private

/**
# Statements and Lists

Statements naturally end at a line break or at the closing delimiter of their
block. A semicolon can separate statements on the same line.

| List | Separator |
| --- | --- |
| File or namespace declarations, struct or union members, interface methods, and enum values | Line break or comma |
| Consecutive variable declarations in a block | Line break or comma |
| Values and types in delimited lists, such as arguments, parameters and indices | Comma, with an optional trailing comma |
| C-style `for` header | Semicolon |

Names in one declaration share its type and initializer. Repeat the keyword
after a comma to declare variables separately, as in `let x = 1, let y = true`.
*/

#test
{
    // Declare two variables, 'x' and 'y', both of type 's32' (signed 32-bit integer),
    // and initialize them with the value '1'.
    var x, y: s32 = 1

    // Increment the value of both 'x' and 'y' by 1.
    x += 1
    y += 1

    // Use the 'Swag.require' intrinsic to verify the correctness of the logic.
    Swag.require(x == 2)     // Confirms that 'x' equals 2. Raises an error if it fails.
    Swag.require(y == x)     // Confirms that 'y' equals 'x', which should also be 2.
}

/**
# Bodyless Declarations

Declarations without a body also terminate at the end of the line. Interface methods
and foreign functions do not need a special terminator.
*/

interface Counter
{
    mtd value()->u64
    mtd reset()
}

/**
# Lines That Continue

An expression goes on over the next line when the line above ends with what needs more, such as
an operator, a comma, an opening delimiter or the '.' of a chain. It also goes on when the next
line starts with a binary operator. That operator takes a blank after it: a line that starts with
'-x', '+x' or '&x' reads as a prefix, and is reported.

A '(' or a '[' that starts a line never continues the line above. Neither does a '.': '.name' there
is a member of the receiver, and starts a statement. Indented under the statement above, it would
read as a chain, so it is reported.
*/

#test
{
    let width = 10
    let total = width
                - 2
    Swag.require(total == 8)

    let sum = width +
              total
    Swag.require(sum == 18)
}

/**
# Semicolons

A trailing semicolon is accepted but redundant. Its useful role is to separate multiple
statements written on the same line. Use that compact form sparingly because it can make
control flow harder to scan.
*/

#test
{
    var x = 0, var y = 0

    x += 1
    y += 1

    // Assert correctness of both variables.
    Swag.require(x == 1)
    Swag.require(y == 1)
}
