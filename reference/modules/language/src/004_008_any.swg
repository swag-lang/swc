#global #[Swag.StrictSafety]
#global private

/**
# The 'any' Type in Swag

'any' is a dynamically typed view that can point to a value of any concrete type.

> WARNING:
> 'any' is **not** a variant. It holds the address of an existing value plus its runtime type
> info. Assigning to an 'any' never copies the value, so an 'any' is a view for the purposes
> of the borrow rules, and must not outlive the storage it refers to. See the 'Borrowing'
> section.
*/

#test
{
    var a: maybe any

    // Store an s32 literal value in the 'any'
    a = 6
    Swag.require(assume cast(s32, a) == 6)

    // Now store a string
    a = "string"
    Swag.require(assume cast (string, unwrap a) == "string")

    // Now store a bool
    a = true
    Swag.require(assume cast (bool, a) == true)
}

/**
# Working with 'any' and Pointers

Pointer casts borrow the stored value. Constant-backed values such as literals can only
be borrowed through a const pointer; a mutable pointer cast fails. Use `*const T` to
read any stored value, and use `*T` only when the 'any' refers to mutable storage.
Use `catch cast(maybe *const T, boxed) orelse null` or `catch cast(maybe *T, boxed) orelse null`
when a failed conversion should produce null.
*/

#test
{
    let a: any = 6
    Swag.require((catch cast(maybe *s32, a) orelse null) == null)
    let ptr = catch cast(maybe *const s32, a) orelse null
    Swag.require(ptr != null)
    Swag.require(deref ptr == 6)
}

#test
{
    var value: s32 = 6
    var a:     any = value
    let ptr        = catch cast(maybe *s32, a) orelse null
    Swag.require(ptr != null)
    deref ptr = 7
    Swag.require(value == 7)
}

/**
# Type Information and 'any'

'#typeof' on an 'any' yields 'any' (the type of the view itself).
Use 'Swag.kindOf' to get the concrete runtime type of the viewed value.
*/

#test
{
    var a: any = "string"
    #assert(#typeof(a) == any)
    Swag.require(Swag.kindOf(a) == string)

    a = true
    Swag.require(Swag.kindOf(a) == bool)
}

/**
# Retrieving Values from 'any'

You can retrieve the stored value directly or through a constant pointer.
*/

#test
{
    let a: any = 42
    #assert(#typeof(a) == any)
    Swag.require(Swag.kindOf(a) == s32)

    let b = assume cast(s32, a)     // Get the value itself
    Swag.require(b == 42)

    let d = assume cast (*const s32, a)     // Get a constant pointer to the value
    Swag.require(deref d == 42)
}

/**
# Arrays of 'any'

You can create heterogeneous arrays where each element holds a different type.
*/

#test
{
    var array: [?] any = [true, 2, 3.0, "4"]

    Swag.require(Swag.kindOf(array[0]) == bool)
    Swag.require(Swag.kindOf(array[1]) == s32)
    Swag.require(Swag.kindOf(array[2]) == f32)
    Swag.require(Swag.kindOf(array[3]) == string)

    Swag.require(assume cast(bool, array[0]) == true)
    Swag.require(assume cast (s32, array[1]) == 2)
    Swag.require(assume cast (f32, array[2]) == 3.0)
    Swag.require(assume cast (string, array[3]) == "4")
}

/**
# Nullability of 'any'

A 'maybe any' value can be null and defaults to that absent state. A bare 'any'
requires a value. Prove presence before inspecting or converting a nullable
value, just as for pointers and other nullable types.
*/

#test
{
    var x: maybe any
    Swag.require(x == null)

    x = 6
    Swag.require(x != null)
    Swag.require(assume cast(s32, x) == 6)

    x = "string"
    Swag.require(x != null)
    Swag.require(assume cast (string, x) == "string")

    x = null
    Swag.require(x == null)
}

/**
# Type Checking with 'any'

Use `value is T` to test whether the stored value can be viewed as `T`.
Use `if value is T as name` when the branch also needs to access the value.
*/

#test
{
    var x: maybe any
    Swag.require(x == null)

    x = 6
    Swag.require(x is s32)
    Swag.require(not (x is bool))

    x = "string"
    Swag.require(not (x is s32))
    Swag.require(x is string)

    struct A {}
    x = A{}
    Swag.require(x is A)
}
