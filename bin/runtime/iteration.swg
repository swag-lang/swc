// Reverse iteration is represented by ordinary borrowed views. The compiler only knows
// `opVisit`; these types keep traversal policy in user-visible, composable values.

#[Swag.Opaque]
struct ReversedCount!{T}
{
    count: T
}

impl ReversedCount
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: T))
        where not ptr
    {
        var item = .count
        for .count
        {
            item -= cast(T, 1)
            #inject(stmt, item = item)
        }
    }
}

// Returns a zero-allocation view that visits the indices of `count` in descending order.
#[Swag.Inline]
func reversed!{T}(count: T)->ReversedCount!{T}
    where
    {
        var rawType: *const Swag.TypeInfo = #typeof(#type T)
        while rawType.kind == .Alias
        {
            rawType = (assume cast(*const Swag.TypeInfoAlias, rawType)).rawType
        }

        if rawType.kind != .Native
        {
            return false
        }

        let native = assume cast(*const Swag.TypeInfoNative, rawType)
        return native.nativeKind >= .S8 and native.nativeKind <= .U64
    }
{
    return {count: count}
}

#[Swag.Opaque]
struct IterationRange!{T}
{
    lower:     T
    upper:     T
    inclusive: bool
}

// Returns a zero-allocation half-open interval `[lower, upper)` with integer bounds.
#[Swag.Inline]
func range!{T}(lower, upper: T)->IterationRange!{T}
    where
    {
        var rawType: *const Swag.TypeInfo = #typeof(#type T)
        while rawType.kind == .Alias
        {
            rawType = (assume cast(*const Swag.TypeInfoAlias, rawType)).rawType
        }

        if rawType.kind != .Native
        {
            return false
        }

        let native = assume cast(*const Swag.TypeInfoNative, rawType)
        return native.nativeKind >= .S8 and native.nativeKind <= .U64
    }
{
    return {lower: lower, upper: upper}
}

// Returns a zero-allocation closed interval `[lower, upper]` with integer bounds.
#[Swag.Inline]
func rangeTo!{T}(lower, upper: T)->IterationRange!{T}
    where
    {
        var rawType: *const Swag.TypeInfo = #typeof(#type T)
        while rawType.kind == .Alias
        {
            rawType = (assume cast(*const Swag.TypeInfoAlias, rawType)).rawType
        }

        if rawType.kind != .Native
        {
            return false
        }

        let native = assume cast(*const Swag.TypeInfoNative, rawType)
        return native.nativeKind >= .S8 and native.nativeKind <= .U64
    }
{
    return {lower: lower, upper: upper, inclusive: true}
}

#[Swag.Opaque]
struct ReversedRange!{T}
{
    lower:     T
    upper:     T
    inclusive: bool
}

impl IterationRange
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: T))
        where not ptr
    {
        if .lower <= .upper
        {
            var item = .lower
            scope(Up)
            while item < .upper or (.inclusive and item == .upper)
            {
                scope(Down)
                #inject(stmt, item = item, break = break to Up, continue = break to Down)
                if item == .upper
                {
                    break
                }

                item += cast(T, 1)
            }
        }
    }
}

// Returns the same integer interval with descending traversal.
#[Swag.Inline]
func reversed!{T}(value: IterationRange!{T})->ReversedRange!{T}
    =>
{lower: value.lower, upper: value.upper, inclusive: value.inclusive}

impl ReversedRange
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: T))
        where not ptr
    {
        if .lower <= .upper and (.inclusive or .upper != .lower)
        {
            var item = .upper
            if not .inclusive
            {
                item -= cast(T, 1)
            }

            scope(Up)
            while true
            {
                scope(Down)
                #inject(stmt, item = item, break = break to Up, continue = break to Down)
                if item == .lower
                {
                    break
                }

                item -= cast(T, 1)
            }
        }
    }
}

#[Swag.Opaque]
struct ReversedSlice!{T}
{
    values: [..] T
}

impl ReversedSlice
{
    #[Swag.Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        var scan = (.values).buffer + (.values).count
        for offset in (.values).count
        {
            scan -= 1
            let index = (.values).count - offset - 1
            #static if ptr
            {
                #inject(stmt, item = cast(*T, scan), index = index)
            }
            else if #typeof(#type T).kind == .Struct
            {
                #inject(stmt, item = cast(*const T, scan), index = index)
            }
            else
            {
                #inject(stmt, item = scan[0], index = index)
            }
        }
    }
}

#[Swag.Opaque]
struct ConstReversedSlice!{T}
{
    values: [..] const T
}

impl ConstReversedSlice
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64))
        where not ptr
    {
        var scan = (.values).buffer + (.values).count
        for offset in (.values).count
        {
            scan -= 1
            let index = (.values).count - offset - 1
            #static if #typeof(#type T).kind == .Struct
            {
                #inject(stmt, item = cast(*const T, scan), index = index)
            }
            else
            {
                #inject(stmt, item = scan[0], index = index)
            }
        }
    }
}

// Returns a mutable zero-allocation view that traverses `values` in reverse order.
#[Swag.Inline]
func reversed!{T}(values: [..] T)->ReversedSlice!{T}
    => reverseSlice(values)

// Returns an immutable zero-allocation view that traverses `values` in reverse order.
#[Swag.Inline]
func reversed!{T}(values: [..] const T)->ConstReversedSlice!{T}
    => reverseSlice(values)

#[Swag.NoDoc, Swag.Inline]
func reverseSlice!{T}(values: [..] T)->ReversedSlice!{T} => {values: values}

#[Swag.NoDoc, Swag.Inline]
func reverseSlice!{T}(values: [..] const T)->ConstReversedSlice!{T} => {values: values}

// Iterates adjacent elements of an immutable slice without allocating pairs.
//
// The third visit value is the position of the left element.
#[Swag.Opaque]
struct Pairs!{T}
{
    values: [..] const T
}

impl Pairs
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(left, right, index: u64))
        where not ptr
    {
        let count = (.values).count
        if count < 2
        {
            return
        }

        let data = (.values).buffer
        for index in count - 1
        {
            #static if #typeof(#type T).kind == .Struct
            {
                #inject(stmt, left = cast(*const T, (data + index)), right = cast(*const T, (data + index + 1)), index = index)
            }
            else
            {
                #inject(stmt, left = data[index], right = data[index + 1], index = index)
            }
        }
    }
}

#[Swag.NoDoc, Swag.Inline]
func pairsView!{T}(values: [..] const T)->Pairs!{T} => {values: values}

// Returns a zero-allocation view over adjacent elements of `values`.
#[Swag.Inline]
func pairs!{T}(values: [..] const T)->Pairs!{T}
    => pairsView(values)

#[Swag.Opaque]
struct ReversedCString
{
    value: const cstring
}

impl ReversedCString
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: u8, index: u64))
        where not ptr
    {
        let count = (.value).count
        for offset in count
        {
            let index = count - offset - 1
            #inject(stmt, item = .value[index], index = index)
        }
    }
}

// Returns an immutable zero-allocation view over a null-terminated byte string.
func reversed(value: const cstring)->ReversedCString
    =>
{value: value}
