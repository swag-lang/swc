#global private

/**
# Closures

Swag supports limited closures, allowing functions to capture variables from
their surrounding scope. Up to 64 bytes can be captured without heap allocation.

A by-value capture is a plain byte copy into the closure: the closure never runs
'opPostCopy' on the way in and never drops the captured value. Only simple types
(without 'opDrop', 'opPostCopy', or 'opPostMove', and not marked '#[Swag.NoCopy]')
can therefore be captured by value; other types are captured by address with 'ref',
or taken with '#move'.

The copy is read-only unless the capture is written 'var', as a whole: its fields, its
elements and what its methods change. What a captured pointer or slice leads to is not
part of the copy, and can be written. Because the copy is storage of the closure's own,
the capture list states its mutability rather than inheriting it from the source
declaration. A null test inside the closure can narrow
a read-only value capture. Mutable and by-address captures do not provide that stable
storage proof.

Inside a macro, capturing a parameter by value captures its bound argument value,
including a constant default when the argument is omitted. Capturing it by address
requires an addressable mutable value; a constant default has no storage to capture.
*/

/**
# Declaring a Closure

A closure is declared like a lambda, with captured variables listed between '|...|'
before the parameter list. The type uses 'func||(...)'.
*/
#test
{
    let a = 125
    let b = 521

    let fct: func||() = func|a, b|()
    {
        Swag.assert(a == 125)
        Swag.assert(b == 521)
    }

    fct()
}

/**
# Init-Capture and Aliases

Use 'name = expr' to capture the value of an expression under a chosen name.
This is useful when capturing a member path, a computed value, or 'me' under a
clear callback-local name. A '|' at the level of the capture list closes it.
Write bitwise OR inside parentheses, as in 'mask = (left | right)'.
*/
#test
{
    struct Box
    {
        value: s32
    }

    let leftBox  = Box{2}
    let rightBox = Box{7}

    let fct: func||()->s32 = func|left = leftBox.value, right = rightBox.value|()->s32 { return left * 10 + right }

    Swag.require(fct() == 27)
}

/**
# Capturing Variables by Address

Use 'ref' to capture the variable's address; otherwise, capture is by value. A
'ref' capture aliases the outer variable: reads and writes in the closure body
reach the original storage.
*/
#test
{
    var a = 125

    let fct: func||() = func|ref a|() { a += 1 }

    fct()
    Swag.require(a == 126)

    fct()
    Swag.require(a == 127)
}

/**
# Capturing Variables for Reading

Use 'const' to capture the variable's address and only read it. Nothing is copied,
so any type is right, and the closure sees what the variable becomes. A strict
source lends the variable this way to several tasks, which can all read it.
*/
#test
{
    var names = [1, 2, 3]

    let first: func||()->s32 = func|const names|()->s32 { return names[0] }

    names[0] = 10
    Swag.require(first() == 10)
}

/**
# Aliased Address Capture

The 'ref' form can also be used with an alias when the captured expression is
addressable.
*/
#test
{
    var a = 125

    let fct: func||()->s32 = func|ref current = a|()->s32
    {
        current += 1
        return current
    }

    Swag.require(fct() == 126)
    Swag.require(a == 126)
}

/**
# Assigning Lambdas to Closure Variables

A closure variable can also hold a regular lambda (no captures).
*/
#test
{
    var fct: maybe func||(s32, s32)->s32

    fct = func(x, y) => x + y
    Swag.require(fct(1, 2) == 3)
}

/**
# Capturing Complex Types

Arrays, structs, and slices can be captured by value if they fit in the capture size
and are plain data (POD).
*/
#test
{
    var x = [1, 2, 3]
    var fct: maybe func||(s32)->s32
    fct = func|x|(toAdd)
    {
        var res = 0
        for v in x
        {
            res += v
        }

        res += toAdd
        return res
    }

    let result = fct(4)
    Swag.require(result == 1 + 2 + 3 + 4)
}

/**
# Modifying Captured Values with 'var'

A 'var' capture is a writable copy owned by the closure. It outlives the variable
it was copied from and keeps its value across calls, which is what makes a stateful
closure. The source is untouched, whether it was declared 'let' or 'var'.
*/
#test
{
    func getInc()->(func||()->s32)
    {
        let x = 10

        return func|var x|()->s32
        {
            x += 1
            return x
        }
    }

    let fct = getInc()

    Swag.require(fct() == 11)
    Swag.require(fct() == 12)
    Swag.require(fct() == 13)
}

/**
Without 'var' the copy is read-only, so a capture that is only read says so, and
a closure that keeps state announces it at the capture list instead of at its
first assignment. Use 'ref' instead of 'var' to write the outer variable itself.
*/
#test
{
    var counter = 0

    let readOnly: func||()->s32 = func|counter|()->s32 { return counter }
    let writable: func||()      = func|ref counter|() { counter += 1 }

    writable()
    Swag.require(counter == 1)
    Swag.require(readOnly() == 0)     // The read-only capture copied the original value
}

/**
Read-only covers every part of the copy: a field, an element, and a method that changes
its receiver all need 'var'. A method that only reads is called as on a 'let'.
*/
#test
{
    struct Tally
    {
        count:  s32
        values: [2] s32
    }

    var tally: Tally

    let next: func||()->s32 = func|var tally|()->s32
    {
        tally.count     += 1
        tally.values[1] += tally.count
        return tally.values[1]
    }

    Swag.require(next() == 1)
    Swag.require(next() == 3)
    Swag.require(tally.count == 0)     // The closure changed its own copy
}

/**
A pointer or a slice that is captured by value is read-only itself, but what it leads to
is not held by the closure.
*/
#test
{
    var values         = [1, 2]
    let view: [..] s32 = values

    let write: func||() = func|view|() { view[0] = 10 }

    write()
    Swag.require(values[0] == 10)
}

/**
# Taking a Value with '#move'

A '#move' capture gives the variable to the closure, whatever its type is. The variable is
then moved, as after any '#move'. The closure can change the value, keeps it from a call to the
next one, and releases it at its own end.

Such a closure is a 'Swag.MovedFunc!{F}', where 'F' is the type that it would have without
'#move'. It is called like any closure and cannot be copied: hand it over with '#move'. A
'parallel for' cannot take a value this way, because several tasks run its body.
*/
struct Owner
{
    count: maybe *s32
    value: s32
}

impl Owner
{
    mtd opDrop()
    {
        if .count
        {
            deref .count += 1
        }
    }
}

#test
{
    var count = 0

    func run(work: #move Swag.MovedFunc!{func||()->s32})->s32 => work() + work()

    var owner = Owner{ref count, 10}
    let sum   = run(func|#move owner|()->s32
        {
            owner.value += 1
            return owner.value
        })

    Swag.require(sum == 11 + 12)
    Swag.require(count == 1)
}

/**
A task owns what its closure took, and releases it once the closure has run.
*/
#test
{
    var values = [1, 2, 3]
    var task: Swag.Task!{s32}
    task.submit(func|#move values|() => values[0] + values[1] + values[2])
    Swag.require(assume task.take() == 6)
}
