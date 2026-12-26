#global public
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag

// Returns whether `flags` contains at least one bit of `value`.
#[Inline]
func has!{T}(flags, value: T)->bool
    where Reflection.isEnum(T)
{
    return flags & value != 0
}

// Returns whether `flags` equals `value` exactly.
#[Inline]
func equals!{T}(flags, value: T)->bool
    where Reflection.isEnum(T)
{
    return flags == value
}

// Adds the bits of `value` to the flag set `flags`.
#[Inline]
func add!{T}(flags: *T, value: T)
    where Reflection.isEnum(T)
{
    deref flags |= value
}

// Removes the bits of `value` from the flag set `flags`.
#[Inline]
func remove!{T}(flags: *T, value: T)
    where Reflection.isEnum(T)
{
    deref flags &= ~value
}

// Replaces the flag set `flags` with `value`.
#[Inline]
func set!{T}(flags: *T, value: T)
    where Reflection.isEnum(T)
{
    deref flags = value
}

// Toggles the bits of `value` in the flag set `flags`.
#[Inline]
func toggle!{T}(flags: *T, value: T)
    where Reflection.isEnum(T)
{
    deref flags ^= value
}
