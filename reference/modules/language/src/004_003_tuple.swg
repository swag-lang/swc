#global #[Swag.StrictSafety]
#global private

/**
# Tuples and Records

A tuple groups values by position. A record groups values by field name. Their construction,
types and destructuring patterns use different delimiters: parentheses for tuples and braces
for records. Neither family implicitly converts to the other.

Braces whose destination is a struct initialize that struct instead, and can then list values
by position: 'let p: Point = {1, 2}'. Without such a destination, braces need field names.
*/
#test
{
    let pair = (10, 20)
    Swag.require(pair.item0 == 10 and pair.item1 == 20)

    let point = {x: 10, y: 20}
    Swag.require(point.x == 10 and point.y == 20)
}

/**
# Positional Tuples

Tuple elements have zero-based 'itemN' accessors. A tuple type lists the element types in
position order. An initializer, argument or return value matches those positions.
*/
#test
{
    func makePair()->(string, s32) => ("name", 42)

    let (name, count) = makePair()
    Swag.require(name == "name" and count == 42)

    var pair: (s32, s32) = (10, 20)
    destructure (pair.item1, pair.item0) = pair
    Swag.require(pair.item0 == 20 and pair.item1 == 10)
}

/**
# One-Element Tuples and Grouping

A comma distinguishes a one-element tuple from a parenthesized expression. Write '(value,)'
and '(T,)' for its value and type, and '(binding,)' for its destructuring pattern. '(value)'
remains ordinary grouping. An empty '()' is not a tuple value.
*/
#test
{
    var single: (s32,) = (42,)
    let (value,)       = single
    Swag.require(value == 42 and (value) == 42)
    single.item0 = 43
    Swag.require(single.item0 == 43)
}

/**
# Named Records

Each record field has a name. A bare identifier abbreviates 'name: name'. When the braces
initialize a struct, an identifier that names none of its fields is a positional value
instead. Write 'struct { ... }' for an anonymous record type and list the fields and their types inside the braces.
*/
#test
{
    let x     = 10
    let y     = 20
    let point = {x, y}
    Swag.require(point.x == 10 and point.y == 20)

    var destination: struct {x: s32, y: s32}
    destination = {y: 40, x: 30}
    Swag.require(destination.x == 30 and destination.y == 40)
}

/**
# Record Compatibility

Record assignment, arguments and returns associate fields by name, even when declaration
orders differ. Anonymous records need exactly the same field names and compatible field types.
A record with 'width' and 'height' does not implicitly become one with 'x' and 'y'. Reconstruct
the destination explicitly when changing names or selecting a smaller record.

Equality compares corresponding fields. Tuples correspond by position; records correspond by
name. Field declaration order remains meaningful for storage and reflection.
*/
#test
{
    let point     = {x: 10, y: 20}
    let reordered = {y: 20, x: 10}
    Swag.require(point == reordered)

    let dimensions = {width: point.x, height: point.y}
    Swag.require(dimensions.width == 10 and dimensions.height == 20)
}

/**
# Tuple Destructuring

A positional pattern has one binding or '_' placeholder for every element. Binding names do
not select elements. Tuple patterns cannot destructure a record or a named struct.
*/
#test
{
    let pair   = (10, 20)
    let (y, x) = pair
    Swag.require(y == 10 and x == 20)

    let (_, second) = pair
    Swag.require(second == 20)
}

/**
# Record and Struct Destructuring

A named pattern selects fields by name. Bare 'field' abbreviates 'field: field'; write
'field: binding' to rename it. Both forms can appear in one pattern. Named patterns can select
a subset in any order. A missing field or a field selected twice is an error.
*/
#test
{
    let point  = {x: 10, y: 20}
    let {y, x} = point
    Swag.require(y == 20 and x == 10)

    let {x: horizontal, z} = {x: 30, z: 40}
    Swag.require(horizontal == 30 and z == 40)

    let {y: vertical} = point
    Swag.require(vertical == 20)
}

#test
{
    struct RGB
    {
        red, green, blue: f32
    }

    let color = RGB{0.5, 0.25, 1.0}
    let {blue: b, red: r} = color
    Swag.require(b == 1.0 and r == 0.5)
}

/**
# Destructuring Assignment

Write 'destructure' before a tuple or record pattern to assign to existing storage.
The source is evaluated once and its values are preserved before the targets are overwritten.
This also permits exchanging fields.
*/
#test
{
    var first, second: s32
    destructure (first, second) = (10, 20)
    Swag.require(first == 10 and second == 20)

    var point = {x: 30, y: 40}
    destructure {y: point.x, x: point.y} = point
    Swag.require(point.x == 40 and point.y == 30)
}

/**
# Ignoring Named Fields

An omitted field is not bound. 'field: _' selects a field without introducing a binding.
Ignoring a value preserves the ordinary ownership and cleanup rules.
*/
#test
{
    let {x: value, y: _} = {x: 10, y: 20}
    Swag.require(value == 10)
}

/**
# Nested Patterns

A selected field can itself contain a tuple or record pattern. Each nested pattern follows
its own delimiter's rules. Patterns have no rest form.
*/
#test
{
    let source = (2, {point: (10, 20), label: "position"})
    let (count, {point: (x, y)}) = source
    Swag.require(count == 2 and x == 10 and y == 20)
}
