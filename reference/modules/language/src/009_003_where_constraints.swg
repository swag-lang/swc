#global private

/**
# Generic 'where' Constraints
The `where` clause constrains generic functions and generic structs. It is
evaluated at compile time from generic parameters and other constant data.

For functions, a failing `where` removes that specialization from overload
resolution. For generic structs, a failing `where` prevents the instantiation
entirely because structs do not participate in overload selection.

A condition that uses the arguments of a function chooses nothing: each call tests it.

After `where`, a function can also have a signature clause, which says what a call does and chooses
nothing: see the chapter about functions.
*/

/**
# Function Specialization
Different overloads can share the same generic signature and still be selected
by different `where` clauses.
*/

#test
{
    func classify!{T}(value: T)->u8
        where T == s32 or T == s64
    {
        return 1
    }

    func classify!{T}(value: T)->u8
        where T == f32 or T == f64
    {
        return 2
    }

    Swag.require(classify(1_s32) == 1)
    Swag.require(classify(1.5_f32) == 2)
}

/**
# Interface Requirements
An interface requirement uses the same compatibility test as a value:
`where T is IValue`. When the operand denotes a type, the
compiler checks whether that type can be viewed through the requested contract.
The result is a compile-time boolean. This does not construct an object or
perform a runtime check.

A struct satisfies the interface contract when it implements that interface,
directly or through a `using` field. An interface satisfies its own contract.

The bound participates in overload selection just like other `where` clauses.
Combine requirements with `and`, or write one `where` per interface.

Borrow the concrete argument through the required interface to call its
operations. The body is checked for each concrete specialization; the
bound does not make the generic parameter an interface type or check
the body independently of instantiation.

A type that does not implement `IValue` is rejected at the call. The
diagnostic names the function, its generic arguments, and the failed
`where T is IValue` declaration.
For exact type equality, use `T == U`.
*/

interface IValue
{
    mtd value()->s32
}

struct ConstantValue {}

impl IValue for ConstantValue
{
    mtd value()->s32 => 42
}

func readValue!{T}(value: *T)->s32
    where T is IValue
{
    let view = cast(IValue, value)
    return view.value()
}

#test
{
    var value: ConstantValue
    Swag.require(readValue(ref value) == 42)
    Swag.require(readValue!{ConstantValue}(ref value) == 42)
}

/**
# Block-based Constraints
`where` can also be a block returning a compile-time `bool`. This is useful
when the constraint is clearer as ordinary control flow.
*/

#test
{
    func sameTypePair!{T, U = T}(left: T, right: U)->U
        where
        {
            if T == U
            {
                return true
            }

            return false
        }
    {
        return right
    }

    Swag.require(sameTypePair(10_s32, 20_s32) == 20)
    Swag.require(sameTypePair!{f64}(1.0_f64, 2.0_f64) == 2.0_f64)
}

/**
# Generic Struct Constraints
Generic structs can also be constrained. The condition is checked as soon as
the compiler tries to instantiate the type.
*/

#test
{
    struct FloatPoint!{T = f64}
        where T == f32 or T == f64
    {
        x, y: T
    }

    struct SquareMatrix!{T, Rows: s32, Cols: s32 = Rows}
        where Rows > 0
        where Cols > 0
        where Rows == Cols
        where T == f32 or T == f64
    {
        data: [Rows * Cols] T
    }

    let point:  FloatPoint!{f64}      = {x: 1.5, y: 2.5}
    let matrix: SquareMatrix!{f32, 2} = {data: [1.0_f32, 2.0, 3.0, 4.0]}

    #assert(#typeof(point.x) == f64)
    #assert(#typeof(matrix.data) == #type [4] f32)
}

/**
# Generic Methods with Inherited Arguments
Method constraints can use a method's own generic parameters together with the
generic arguments inherited from the surrounding generic struct instance.
*/

struct RefWindow!{T, Count: s32}
{
    values: [Count] T
}

impl RefWindow
{
    func at!{Index: s32}(const me)->T
        where Index >= 0
        where Index < Count
    {
        return me.values[Index]
    }

    func sameSample!{U = T}(const me, other: U)->U
        where Count > 0
        where T == U
    {
        return other
    }
}

#test
{
    let floatWindow: RefWindow!{f32, 3} = {values: [10.0_f32, 20.0, 30.0]}

    Swag.require(floatWindow.at!{1}() == 20.0_f32)
    Swag.require(floatWindow.sameSample(99.0_f32) == 99.0_f32)
    #assert(#typeof(floatWindow.sameSample(1.5_f32)) == f32)
}
