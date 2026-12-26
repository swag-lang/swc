#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag

// Binds a visited struct through a constant pointer, so that visiting a collection never copies it.
#[Inline]
internal func visitedValue!{T}(element: *const T)->*const T
    where Reflection.isStruct(T)
{
    return element
}

// Binds any other visited value by copy.
#[Inline]
internal func visitedValue!{T}(element: *const T)->T
    where not Reflection.isStruct(T)
{
    return deref element
}
