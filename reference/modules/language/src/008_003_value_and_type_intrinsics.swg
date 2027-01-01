#global private
#global #[Swag.StrictSafety]

/**
# Counts and Data Pointers

'.count' returns the logical number of elements in a string, array, slice, enum,
or type that defines 'opCount'. '.buffer' returns the underlying data pointer of
strings, arrays, slices, 'any' values, and interfaces.
*/
#test
{
    var values = [10, 20, 30]

    #assert(values.count == 3)
    Swag.require(values.buffer == ref values[0])
}

/**
# Constructing Non-Owning Views

'Swag.makeSlice(pointer, count)' and 'Swag.makeString(pointer, byteCount)' pair existing
storage with a length. They do not copy or retain that storage, so the result
must not outlive its backing memory.
*/
#test
{
    var bytes = ['S'_u8, 'w'_u8, 'a'_u8, 'g'_u8]

    #[Swag.Trusted("Both views use the four-byte array, which stays alive through their reads")]
    {
        let slice = Swag.makeSlice(ref bytes[0], bytes.count)
        let text  = Swag.makeString(ref bytes[0], bytes.count)

        #assert(#typeof(slice) == #type [..] u8)
        Swag.require(slice.count == 4)
        Swag.require(text == "Swag")
    }
}

/**
# Constructing and Inspecting 'any'

Ordinary assignment makes an 'any' referring to a value. 'Swag.makeAny' is the
lower-level form: it combines an address and a 'typeinfo'. 'Swag.kindOf' recovers the
stored concrete type and '.buffer' recovers its address.

An 'any' is a view, not an owner: it holds the address of the value it refers to,
so like 'Swag.makeSlice' above, it must not outlive the storage it points at.
*/
#test
{
    var value = 42
    #[Swag.Trusted("The any view refers to the live local s32 value")]
    {
        let view = Swag.makeAny(ref value, s32)

        Swag.require(Swag.kindOf(view) == s32)
        Swag.require(view.buffer == ref value)
        Swag.require(assume cast(s32, view) == 42)
    }
}

/**
'Swag.makeInterface' and 'Swag.tableOf' are the corresponding low-level building blocks
for interface values. Normal 'cast(MyInterface, value)' syntax is safer and
clearer; use the intrinsics only when implementing generic runtime machinery.

With a runtime type descriptor, 'Swag.makeInterface' returns a nullable interface:
it is absent when the concrete type does not implement the requested interface.
Presence is determined by the method table. The instance pointer may be null when
the methods only return static metadata and do not access instance storage.
*/
