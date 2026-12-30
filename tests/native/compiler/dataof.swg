#global private

struct DataOfSpecBuffer
{
    data: [3] s32
}

impl DataOfSpecBuffer
{
    mtd opData()->[*] s32
    {
        return ref .data[0]
    }
}

struct ConstDataOfSpecBuffer
{
    data: [2] u8
}

#[Swag.Strict]
alias StrictDataOfArray = [3] s32

#[Swag.Strict]
alias StrictDataOfSlice = [..] s32

impl ConstDataOfSpecBuffer
{
    mtd const opData()->[*] const u8
    {
        return ref .data[0]
    }
}

// .buffer returns correct pointer types
#test
{
    var arr0: [3] s32
    var a:    [..] s32 = arr0
    var b = a.buffer
    #assert(#typeof(b) == #type [*] s32)

    var c: string = "x"
    var d         = c.buffer
    #assert(#typeof(d) == #type [*] const u8)

    var ebuf: [2] u8  = ['x'_u8, 0]
    var e:    cstring = cast(cstring, ref ebuf[0])
    var f = e.buffer
    #assert(#typeof(f) == #type [*] const u8)

    var g: [5] s32
    var h = g.buffer
    #assert(#typeof(h) == #type [*] s32)

    var i: any = 0_s32
    var j      = i.buffer
    #assert(#typeof(j) == #type [*] void)
    Swag.require(#typeof(b) == #type [*] s32)
    Swag.require(#typeof(d) == #type [*] const u8)
    Swag.require(#typeof(f) == #type [*] const u8)
    Swag.require(#typeof(h) == #type [*] s32)
    Swag.require(#typeof(j) == #type [*] void)
}

// .buffer on string accesses character bytes
#test
{
    var s: string = "abc"
    var p         = s.buffer
    Swag.require(p[0] == 'a')
    Swag.require(p[1] == 'b')
    Swag.require(p[2] == 'c')
}

// .buffer on fixed array accesses elements
#test
{
    var arr: [3] u8 = [1, 2, 3]
    var p = arr.buffer
    Swag.require(p[0] == 1_u8)
    Swag.require(p[1] == 2_u8)
    Swag.require(p[2] == 3_u8)
}

// .buffer on null string returns null
#test
{
    var s: maybe string = null
    var p = s.buffer
    #assert(#typeof(p) == #type [*] const u8)
    Swag.require(p == null)
}

// .buffer allows mutation of array elements
#test
{
    var arr: [2] s32 = [1, 2]
    var p = arr.buffer
    p[0] = 7
    Swag.require(arr[0] == 7)
}

// .buffer on const string at compile time
#test
{
    const s: string = "abc"
    const p         = s.buffer
    #assert(p != null)
    #assert(deref p == 'a'_u8)
    Swag.require(p != null)
    Swag.require(deref p == 'a'_u8)
}

// .buffer on const slice at compile time
#test
{
    const s: [..] const u8 = cast([..] const u8, "abc")
    const p = s.buffer
    #assert(p != null)
    #assert(deref p == 'a'_u8)
    Swag.require(p != null)
    Swag.require(deref p == 'a'_u8)
}

// .buffer on const fixed array at compile time
#test
{
    const arr: [2] s32 = [7, 9]
    const p = arr.buffer
    #assert(p != null)
    #assert(deref p == 7)
    Swag.require(p != null)
    Swag.require(deref p == 7)
}

#test
{
    var value: DataOfSpecBuffer = DataOfSpecBuffer{data: [4, 5, 6]}
    let p = value.buffer
    #assert(#typeof(p) == #type [*] s32)
    p[1] = 42
    Swag.require(value.data[0] == 4)
    Swag.require(value.data[1] == 42)
    Swag.require(value.data[2] == 6)
}

#test
{
    const value: ConstDataOfSpecBuffer = ConstDataOfSpecBuffer{data: [7_u8, 9_u8]}
    let p = value.buffer
    #assert(#typeof(p) == #type [*] const u8)
    Swag.require(deref p == 7_u8)
    Swag.require(p[1] == 9_u8)
}

#test
{
    var value: StrictDataOfArray = cast(StrictDataOfArray, [10, 20, 30])
    let p = value.buffer
    #assert(#typeof(p) == #type [*] s32)
    p[1] = 44
    Swag.require(value[0] == 10)
    Swag.require(value[1] == 44)
    Swag.require(value[2] == 30)
}

#test
{
    const value: StrictDataOfArray = cast(StrictDataOfArray, [7, 8, 9])
    const p = value.buffer
    #assert(#typeof(p) == #type [*] const s32)
    #assert(deref p == 7)
    Swag.require(p[1] == 8)
}

#test
{
    var storage: [4] s32 = [3, 6, 9, 12]
    var value:   StrictDataOfSlice = cast(StrictDataOfSlice, storage)
    let p = value.buffer
    #assert(#typeof(p) == #type [*] s32)
    p[2] = 55
    Swag.require(storage[0] == 3)
    Swag.require(storage[2] == 55)
    Swag.require(value[3] == 12)
}
