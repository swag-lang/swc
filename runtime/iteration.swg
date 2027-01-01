#global #[Swag.StrictSafety, Swag.NeverLocks]

// Reverse iteration is represented by ordinary borrowed views. The compiler only knows
// `opVisit`; these types keep traversal policy in user-visible, composable values.

// Returns whether `type` is a native integer type, or an alias of one.
#[Swag.NoDoc, Swag.ConstExpr]
func __isIntegerType(type: typeinfo)->bool
{
    var rawType: *const Swag.TypeInfo = type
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

// A view that visits the indices below an integer count in descending order.
#[Swag.Opaque]
struct ReversedCount!{T}
{
    count: T
}

impl ReversedCount
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: T))
        when not ptr
    {
        var item = .count
        for _ in .count
        {
            item -= cast(T, 1)
            #inject(stmt, item = item)
        }
    }
}

// Returns a zero-allocation view that visits the indices of `count` in descending order.
#[Swag.Inline]
func reversed!{T}(count: T)->ReversedCount!{T}
    when __isIntegerType(T)
{
    return {count: count}
}

// An integer interval visited in ascending order.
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
    when __isIntegerType(T)
{
    return {lower: lower, upper: upper}
}

// Returns a zero-allocation closed interval `[lower, upper]` with integer bounds.
#[Swag.Inline]
func rangeTo!{T}(lower, upper: T)->IterationRange!{T}
    when __isIntegerType(T)
{
    return {lower: lower, upper: upper, inclusive: true}
}

// An integer interval visited in descending order.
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
        when not ptr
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
{
    return {lower: value.lower, upper: value.upper, inclusive: value.inclusive}
}

impl ReversedRange
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: T))
        when not ptr
    {
        if .lower <= .upper and (.inclusive or .upper != .lower)
        {
            var item = .upper
            if not .inclusive
            {
                item -= cast(T, 1)
            }

            scope(Up)
            for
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

// A mutable slice view that visits elements and their original indices in descending order.
//
// The view borrows the slice's storage, which must outlive the traversal.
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
        for offset in .values.count
        {
            let index = .values.count - offset - 1
            #static if ptr
            {
                #inject(stmt, item = ref .values[index], index = index)
            }
            else if #typeof(#type T).kind == .Struct
            {
                #inject(stmt, item = cast(*const T, ref .values[index]), index = index)
            }
            else
            {
                #inject(stmt, item = .values[index], index = index)
            }
        }
    }
}

// An immutable slice view that visits elements and their original indices in descending order.
//
// The view borrows the slice's storage, which must outlive the traversal.
#[Swag.Opaque]
struct ConstReversedSlice!{T}
{
    values: [..] const T
}

impl ConstReversedSlice
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64))
        when not ptr
    {
        for offset in .values.count
        {
            let index = .values.count - offset - 1
            #static if #typeof(#type T).kind == .Struct
            {
                #inject(stmt, item = cast(*const T, ref .values[index]), index = index)
            }
            else
            {
                #inject(stmt, item = .values[index], index = index)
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
// The view borrows the slice's storage. The third visit value is the position of the left element.
#[Swag.Opaque]
struct Pairs!{T}
{
    values: [..] const T
}

impl Pairs
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(left, right, index: u64))
        when not ptr
    {
        let count = .values.count
        if count < 2
        {
            return
        }

        for index in count - 1
        {
            #static if #typeof(#type T).kind == .Struct
            {
                #inject(stmt,
                        left = ref .values[index],
                        right = ref .values[index + 1],
                        index = index)
            }
            else
            {
                #inject(stmt, left = .values[index], right = .values[index + 1], index = index)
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

// A borrowed view that visits a null-terminated string's bytes and original indices in reverse.
#[Swag.Opaque]
struct ReversedCString
{
    value: const cstring
}

impl ReversedCString
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: u8, index: u64))
        when not ptr
    {
        let count = .value.count
        for offset in count
        {
            let index = count - offset - 1
            #inject(stmt, item = .value[index], index = index)
        }
    }
}

// Returns an immutable zero-allocation view over a null-terminated byte string.
func reversed(value: const cstring)->ReversedCString => {value: value}
