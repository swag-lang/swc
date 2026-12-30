#global #[Swag.StrictSafety]
#global private

/**
A struct in Swag can define operator overloads within the 'impl' block. These hooks are
predefined and recognized by the compiler, which lets a struct customize operators and
core interactions.

'opBinary', 'opBinaryRight', 'opUnary', 'opAssign' and 'opIndexAssign' take the operator as
a compile-time 'Swag.Operator' value, so one hook covers a whole family and a misspelled
member is reported instead of being a comparison that silently never matches. Each spelling
has its own member: unary '-' arrives as 'Neg', binary '-' as 'Sub'. 'op.symbol()' returns
the source spelling when generated code or a diagnostic needs it.

Use a 'where' clause on 'op' to state which operators a hook handles. A failing constraint
removes that specialization from overload resolution; a '#error' reached in the body remains
a compile-time error and is reported where it occurs.

A container hands out element addresses with 'opIndexPtr', the place-forming twin of the
value-returning 'opIndex'. The compiler selects 'opIndexPtr' in place contexts — a member
access or method call on 'v[i]', the address 'ref v[i]', a nested index, or an assignment when
no dedicated write operator matches — and 'opIndex' for plain value reads. Declare a 'const'
overload returning '*const T' so read-only receivers get a read-only element address.
'opIndexPtr' is never evaluated at compile time.

A container can declare mutable and 'const' forms of 'opSlice'. Slicing a mutable
receiver prefers the mutable form when both are available. A read-only receiver
selects the 'const' form. Return a read-only slice from that form when it borrows
storage owned by the receiver. The compiler passes an included start and an exclusive
end to 'opSlice'. It passes the 'until' endpoint directly, adds one to an explicit
included 'to' endpoint, and uses 'opCount' when the end is omitted. Equal bounds
select an empty slice.

A literal suffix stays a string ('opSetLiteral'), because the set of suffixes is open-ended
and chosen by the user rather than by the language.

'#[Swag.Operators]' asks the compiler to write 'opEquals' and 'opCompare' from the members,
and '#[Swag.OperatorIgnore]' keeps one member out of them. A struct that asks for neither
still receives a member-wise 'opEquals' when one of its members compares its content rather
than its bytes, so a struct and its members never disagree about equality.

For '==', '!=', '<', '<=', '>', '>=', and '<=>', the compiler first tries the left
operand's operator. If none accepts the right operand, it tries the right operand's
operator with the operands exchanged. An exchanged 'opCompare' reverses its result:
'a < b' asks whether 'b > a', and 'a <=> b' has the opposite sign of 'b <=> a'.
*/

struct Struct
{
    x, y: s32     // Two properties, x and y, of type s32 (signed 32-bit integer)
}

struct ReverseOrderExample
{
    value: s32
}

impl ReverseOrderExample
{
    mtd const opEquals(other: s32)->bool => .value == other

    mtd const opCompare(other: s32)->s32
    {
        if .value < other
        {
            return -1
        }

        if .value > other
        {
            return 1
        }

        return 0
    }
}

#test
{
    let target = ReverseOrderExample{value: 2}
    Swag.require(2 == target)
    Swag.require(1 != target)
    Swag.require(1 < target)
    Swag.require(2 <= target)
    Swag.require(3 > target)
    Swag.require(2 >= target)
    Swag.require((1 <=> target) < 0)
}

// Type aliases used in the examples below
alias OneType      = bool     // Alias for boolean type
alias AnotherType  = s32      // Alias for signed 32-bit integer type
alias WhateverType = bool     // Another alias for boolean type

#[Swag.Operators(opEquals, opCompare)]
struct AutoComparable
{
    x, y: s32
    #[Swag.OperatorIgnore]
    cachedHash: u64
}

#[Swag.Operators(opEquals, opCompare)]
struct AutoComparableBox!{T}
{
    value: T
}

// Implementation: lifecycle, accessors, conversions, comparisons, assignments,
// indexing, binary/unary operators, and iteration hooks
impl Struct
{
    // -------------------------------------------------------------------------
    // Lifecycle hooks
    // -------------------------------------------------------------------------

    // Called whenever a variable of this struct is about to be destroyed (C++ destructor-like)
    mtd opDrop() {}

    // Invoked after a raw copy operation has been performed from one value to another
    mtd opPostCopy() {}

    // Called after a move semantic operation has been executed from one value to another
    mtd opPostMove() {}

    // -------------------------------------------------------------------------
    // Element & slice access
    // -------------------------------------------------------------------------

    // Returns a string or slice for the positions from `first` up to `end`.
    mtd opSlice(first, end: u64)->string
    {
        discard first, end
        return "true"
    }

    // Access a value by one or more indices. All index parameters must have the same type.
    mtd opIndex(index: OneType)->WhateverType
    {
        discard index
        return true
    }

    mtd opIndex(row: OneType, column: OneType)->WhateverType
    {
        discard row, column
        return true
    }

    // Return the address of an element instead of its value. Selected in place contexts:
    // a member access or method call on 'v[i]', the address 'ref v[i]', a nested index, or
    // an assignment when no dedicated write operator matches.
    mtd opIndexPtr(index: OneType)->*AnotherType
    {
        discard index
        return ref me.x
    }

    // The 'const' overload serves read-only receivers with a read-only element address.
    mtd const opIndexPtr(index: OneType)->*const AnotherType
    {
        discard index
        return ref me.x
    }

    // Called when .count is used (typically in a 'for' block) to return the count of elements
    mtd opCount()->u64
    {
        return 0
    }

    // Called when .buffer is used; returns a pointer to the underlying data of type WhateverType
    mtd opData()->maybe *WhateverType
    {
        return null
    }

    // -------------------------------------------------------------------------
    // Conversions (cast)
    // -------------------------------------------------------------------------

    // Custom casting between the struct and another type; can be overloaded with different return types
    // Example: var x = cast(OneType, v)
    mtd opCast()->OneType
    {
        return true
    }

    mtd opCast()->AnotherType
    {
        return 0
    }

    // -------------------------------------------------------------------------
    // Equality & ordering
    // -------------------------------------------------------------------------

    // Compare the struct value with another; used in '==' and '!=' operations
    mtd opEquals(other: OneType)->bool
    {
        discard other
        return false
    }

    mtd opEquals(other: AnotherType)->bool
    {
        discard other
        return false
    }

    // Three-way comparison; returns -1, 0, or 1 (used for '<', '>', '<=', '>=', '<=>')
    mtd opCompare(other: OneType)->s32
    {
        discard other
        return 0
    }

    mtd opCompare(other: AnotherType)->s32
    {
        discard other
        return 0
    }

    // -------------------------------------------------------------------------
    // Assignment
    // -------------------------------------------------------------------------

    // Direct assignment via '='
    mtd opSet(other: OneType) { discard other }
    mtd opSet(other: AnotherType) { discard other }

    // Assign a literal value with a specific suffix to the struct (generic)
    mtd opSetLiteral!{suffix: string}(value: OneType) {}
    mtd opSetLiteral!{suffix: string}(value: AnotherType) {}

    // Assign to an indexed position via '[?] ='. All index parameters must have the same type.
    // 'opIndexSet' keeps priority over writing through the 'opIndexPtr' element address.
    mtd opIndexSet(index: OneType, value: OneType) { discard index, value }
    mtd opIndexSet(row: OneType, column: OneType, value: OneType) { discard row, column, value }
    mtd opIndexSet(index: OneType, value: AnotherType) { discard index, value }

    // -------------------------------------------------------------------------
    // Operators (binary, unary, compound assignment)
    // -------------------------------------------------------------------------

    // Binary operation. 'op' is the 'Swag.Operator' member the compiler asks for:
    // Add, Sub, Mul, Div, Mod, BitOr, BitAnd, BitXor, Shl, Shr
    mtd opBinary!{op: Swag.Operator}(other: OneType)->Struct
        when op == .Add or op == .Sub
    {
        #static switch op
        {
        case .Add: return {1, 2}
        case .Sub: return {2, 1}
        }
    }

    mtd opBinary!{op: Swag.Operator}(other: AnotherType)->Struct
    {
        return {1, 2}
    }

    // Binary operation when this struct is the right operand
    // Examples: OneType + myStruct, AnotherType * myStruct
    mtd opBinaryRight!{op: Swag.Operator}(other: OneType)->Struct
    {
        return {1, 2}
    }

    mtd opBinaryRight!{op: Swag.Operator}(other: AnotherType)->Struct
    {
        return {1, 2}
    }

    // A commutative opBinary can also be used when the struct is the right operand.
    // Restrict the operators when a generic opBinary also handles non-commutative ones.
    #[Swag.Commutative(.Add, .Mul)]
    mtd opBinary!{op: Swag.Operator}(other: u32)->Struct
    {
        return {1, 2}
    }

    // Unary operation. 'op' is one of Not, Pos, Neg, BitNot.
    // Unary '-' arrives as 'Neg', so it never collides with the binary 'Sub'.
    mtd opUnary!{op: Swag.Operator}()->Struct
    {
        return {1, 2}
    }

    // Compound assignment. 'op' is one of AddAssign, SubAssign, MulAssign, DivAssign,
    // ModAssign, BitOrAssign, BitAndAssign, BitXorAssign, ShlAssign, ShrAssign.
    mtd opAssign!{op: Swag.Operator}(other: OneType) {}
    mtd opAssign!{op: Swag.Operator}(other: AnotherType) {}

    // Indexed assignment with operator 'op'. All index parameters must have the same type.
    // 'opIndexAssign' keeps priority over writing through the 'opIndexPtr' element address.
    mtd opIndexAssign!{op: Swag.Operator}(index: OneType, value: OneType) {}
    mtd opIndexAssign!{op: Swag.Operator}(row: OneType, column: OneType, value: OneType) {}
    mtd opIndexAssign!{op: Swag.Operator}(index: OneType, value: AnotherType) {}

    // -------------------------------------------------------------------------
    // Iteration ('for' support)
    // -------------------------------------------------------------------------

    // Called in a 'for' iteration block to iterate over the struct's elements.
    // Alternative traversals are ordinary view types that define their own opVisit.
    #[Swag.Macro]
    {
        mtd opVisit!{ptr: bool}(stmt: #code) {}
    }
}
