#global #[Swag.StrictSafety]
#global private

/**
# 'using' with Enums and Namespaces
The 'using' statement can bring the scope of a namespace, struct, or enum into
the current context. This removes the need for full qualification when accessing
members. For enums, it simplifies code by avoiding repetitive type prefixes.

## A File at a Time

A 'using' lends its names to the file that writes it, and to no other: each file of a
module says what it uses, even when the files share a namespace. This holds for a
'using' at the top of a file, inside a namespace or a block, and for '#global using',
which covers its own file. A 'using' in 'module.swg' serves 'module.swg' alone, and
there is no form that covers a whole module.

The place of a 'using' is the namespace where it is written. In a file that starts with
'#global namespace Outer.Inner', the names lent are found from 'Outer.Inner', and
declarations of the enclosing namespaces come after them.

A declaration in the same scope and file takes precedence over a name that a `using`
lends there. Functions with the same name still take part in overload resolution together.
*/
#test
{
    enum RGB { R, G, B }
    Swag.require(RGB.R == 0)     // Fully qualified access.

    using RGB     // Import enum members into the current scope.
    Swag.require(G == 1)     // 'G' accessible directly without 'RGB.' prefix.
}

namespace DefaultUnits
{
    alias Distance = u64
}

namespace LocalUnits
{
    using DefaultUnits
    alias Distance = u32

    #test
    {
        Swag.require(Distance == u32)
        Swag.require(DefaultUnits.Distance == u64)
    }
}

/**
# 'using' with Struct Fields
The 'using' statement can be applied to struct fields, exposing the fields of
a nested struct as if they were part of the containing struct. This is useful
for composition-like behavior, improving code readability and reducing nesting.
*/
#test
{
    struct Point2
    {
        x, y: s32
    }

    struct Point3
    {
        using base: Point2     // Bring 'Point2' fields into 'Point3' scope.
        z: s32
    }

    var value: Point3

    // Fields from 'base' are directly accessible.
    value.x = 0
    value.y = 0
    value.z = 0

    Swag.require(ref value.x == ref value.base.x)
    Swag.require(ref value.y == ref value.base.y)

    // Automatic cast: Point3 can be treated as Point2.
    func set1(ptr: *Point2)
    {
        ptr.x, ptr.y = 1
    }

    set1(ref value)

    Swag.require(value.x == 1)
    Swag.require(value.y == 1)
    Swag.require(value.base.x == 1)
    Swag.require(value.base.y == 1)
}
