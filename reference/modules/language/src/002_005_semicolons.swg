#global #[Swag.StrictSafety]
#global private

/**
# Statements and Lists

Statements naturally end at a line break or at the closing delimiter of their
block.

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

The compiler can also warn at statement indentation. Consider a 'let' named 'part', initialized
with '.make()' and followed on the next line by '.advance()'. It asks for an explicit receiver if 'me'
and 'part' are non-null pointers and each has a single visible, direct 'advance' method that
takes no arguments and whose result may be ignored. The unqualified call still uses 'me'.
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

struct ChainPart { steps: s32 }

impl ChainPart
{
    mtd advance() { .steps += 10 }
}

struct ChainBuilder
{
    part: ChainPart
    steps: s32
}

impl ChainBuilder
{
    mtd make()->*ChainPart => ref .part
    mtd advance() { .steps += 1 }

    mtd advanceBoth()->s32
    {
        let part = .make()
        me.advance()
        part.advance()
        return part.steps
    }
}

#test
{
    var builder: ChainBuilder
    Swag.require(builder.advanceBoth() == 10)
    Swag.require(builder.steps == 1)
}

/**
# Semicolons

Semicolons are reserved for C-style `for` headers. They separate the initializer,
condition, and advance statement. Use an extra semicolon in place of the advance
statement when the body updates the counter itself.
*/

#test
{
    var total = 0
    for var i = 0; i < 4; i += 1
    {
        total += i
    }

    var count = 0
    for var i = 0; i < 4; ;
    {
        count += 1
        i += 1
    }

    Swag.require(total == 6 and count == 4)
}

/**
# Migrating Old Source

Replace statement separators with line breaks. In declaration lists, a comma is also
valid. Remove the trailing terminator from bodyless declarations.

Rebuild exported interfaces with `--export-api-dir` to generate the current syntax.
To update a saved interface or another source in place, run
`swc syntax -f api.swg > edits.txt` and apply the edits with
`swc fix --edits edits.txt`. Review the changes before rebuilding the consumers.
*/
