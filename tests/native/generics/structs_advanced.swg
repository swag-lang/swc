#global private

// Generic struct with using (embedded field)
struct Base!{T}
{
    value: T
}

struct Extended!{T}
{
    using base: Base!{T}
    extra:      s32
}

// Deep nesting: 3 levels
struct Box!{T}
{
    value: T
}

struct MiddleBox!{T}
{
    inner: Box!{T}
}

struct OuterBox!{T}
{
    middle: MiddleBox!{T}
}

// Generic struct holding two different instantiations
struct HeteroHolder!{A, B}
{
    left:  Box!{A}
    right: Box!{B}
}

// Generic struct with pointer to generic
struct RefBox!{T}
{
    ptr: *Box!{T}
}

// Non-generic struct with multiple generic field instantiations
struct MultiBox
{
    intBox:    Box!{s32}
    floatBox:  Box!{f64}
    boolBox:   Box!{bool}
    stringBox: Box!{string}
}

// Generic struct of generic struct (nested type parameter)
struct BoxOfBox!{T}
{
    inner: Box!{Box!{T}}
}

// Generic struct with array of generic structs
struct BoxList!{T, N: s32}
{
    items: [N] Box!{T}
}

// Generic struct with two const params used in expressions
struct Matrix!{T, Rows: s32, Cols: s32}
{
    data: [Rows * Cols] T
}

impl Matrix
{
    mtd at(row: s32, col: s32)->T => .data[row * Cols + col]
    mtd rows()->s32      => Rows
    mtd cols()->s32      => Cols
    mtd totalSize()->s32 => Rows * Cols
}

// --- Tests ---

// Using/embedded generic field
#test
{
    var ext: Extended!{s32} = {base: {value: 42}, extra: 10}
    Swag.require(ext.value == 42)
    Swag.require(ext.extra == 10)

    var extF: Extended!{f64} = {base: {value: 3.14}, extra: 7}
    Swag.require(extF.value == 3.14)
    Swag.require(extF.extra == 7)
}

// Deep 3-level nesting
#test
{
    let outer: OuterBox!{s32} = {middle: {inner: {value: 99}}}
    Swag.require(outer.middle.inner.value == 99)

    let outerStr: OuterBox!{string} = {middle: {inner: {value: "deep"}}}
    Swag.require(outerStr.middle.inner.value == "deep")

    let outerBool: OuterBox!{bool} = {middle: {inner: {value: true}}}
    Swag.require(outerBool.middle.inner.value == true)
}

// Heterogeneous holder
#test
{
    let h: HeteroHolder!{s32, string} = {left: {value: 42}, right: {value: "hello"}}
    Swag.require(h.left.value == 42)
    Swag.require(h.right.value == "hello")

    let h2: HeteroHolder!{bool, f64} = {left: {value: false}, right: {value: 2.718}}
    Swag.require(h2.left.value == false)
    Swag.require(h2.right.value == 2.718)
}

// Generic pointer to generic struct
#test
{
    var box:  Box!{s32}    = {value: 77}
    let refb: RefBox!{s32} = {ptr: ref box}
    Swag.require(deref refb.ptr == box)
    Swag.require((deref refb.ptr).value == 77)
}

// Non-generic struct with many generic instantiations
#test
{
    let mb: MultiBox = MultiBox{
        intBox: {value: 1},
        floatBox: {value: 2.5},
        boolBox: {value: true},
        stringBox: {value: "multi"}}
    Swag.require(mb.intBox.value == 1)
    Swag.require(mb.floatBox.value == 2.5)
    Swag.require(mb.boolBox.value == true)
    Swag.require(mb.stringBox.value == "multi")
}

// Box of Box (nested generic type parameter)
#test
{
    let bb: BoxOfBox!{s32} = {inner: {value: {value: 123}}}
    Swag.require(bb.inner.value.value == 123)

    let bbs: BoxOfBox!{string} = {inner: {value: {value: "nested"}}}
    Swag.require(bbs.inner.value.value == "nested")
}

// Array of generic structs
#test
{
    let list: BoxList!{s32, 3} = {items: [{value: 10}, {value: 20}, {value: 30}]}
    Swag.require(list.items[0].value == 10)
    Swag.require(list.items[1].value == 20)
    Swag.require(list.items[2].value == 30)

    let blist: BoxList!{bool, 2} = {items: [{value: true}, {value: false}]}
    Swag.require(blist.items[0].value == true)
    Swag.require(blist.items[1].value == false)
}

// Matrix with two const params
#test
{
    var m: Matrix!{s32, 2, 3} = {data: [1, 2, 3, 4, 5, 6]}
    Swag.require(m.rows() == 2)
    Swag.require(m.cols() == 3)
    Swag.require(m.totalSize() == 6)
    Swag.require(m.at(0, 0) == 1)
    Swag.require(m.at(0, 2) == 3)
    Swag.require(m.at(1, 0) == 4)
    Swag.require(m.at(1, 2) == 6)
}

#test
{
    var m: Matrix!{f64, 3, 2} = {data: [1.0, 2.0, 3.0, 4.0, 5.0, 6.0]}
    Swag.require(m.rows() == 3)
    Swag.require(m.cols() == 2)
    Swag.require(m.at(0, 0) == 1.0)
    Swag.require(m.at(2, 1) == 6.0)
}

// Type assertions on nested generics
#test
{
    let outer: OuterBox!{u16}
    #assert(#typeof(outer.middle.inner.value) == u16)

    let h: HeteroHolder!{s32, f64}
    #assert(#typeof(h.left.value) == s32)
    #assert(#typeof(h.right.value) == f64)

    let bb: BoxOfBox!{u8}
    #assert(#typeof(bb.inner.value.value) == u8)
}

struct GenericAnonymousStructHolder!{T}
{
    using data: struct
    {
        value: T
        count: u32
    }
}

struct GenericAnonymousUnionHolder!{T}
{
    using data: union
    {
        value: T
        other: T
    }
}

#test
{
    var st: GenericAnonymousStructHolder!{s32}
    st.value = 42
    st.count = 1
    Swag.require(st.data.value == 42)
    Swag.require(st.count == 1)

    var un: GenericAnonymousUnionHolder!{u32}
    un.value = 42
    Swag.require(un.data.value == 42)
}
