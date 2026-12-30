#global private

// A struct without an 'opEquals' compares member by member as soon as one member answers
// something other than a byte comparison. Every holder below owns such a member, so the two
// values it compares view equal content over two different buffers: a byte comparison of the
// storage would answer 'false' where the member answers 'true'.

struct StringHolder
{
    text: string
    tag:  s64
}

struct NestedHolder
{
    holder: StringHolder
    extra:  s32
}

struct SliceHolder
{
    data: [..] const u8
    tag:  s64
}

struct AlwaysEqual
{
    value: s32
}

impl AlwaysEqual
{
    mtd const opEquals(_: AlwaysEqual)->bool
    {
        return true
    }
}

struct OverloadHolder
{
    inner: AlwaysEqual
    tag:   s64
}

struct GenericHolder!{T}
{
    value: T
    tag:   s64
}

struct IgnoredStringHolder
{
    #[Swag.OperatorIgnore]
    text: string
    tag:  s64
}

#[Swag.Operators(opEquals)]
struct ExplicitStringHolder
{
    text: string
    tag:  s64
}

struct EmbeddedBase
{
    tag: s32
}

impl EmbeddedBase
{
    mtd const opEquals(_: EmbeddedBase)->bool
    {
        return true
    }
}

struct Embedder
{
    using base: EmbeddedBase
    extra:      s32
}

impl Embedder
{
    mtd const opEquals(other: Embedder)->bool
    {
        return .extra == other.extra
    }
}

struct PlainEmbedder
{
    using base: EmbeddedBase
    extra:      s32
}

struct Counted
{
    length: u64
}

impl Counted
{
    // An 'opEquals' declared against another type adds a comparison beside the built-in one
    // instead of replacing it, so two 'Counted' values still compare as the storage they are.
    mtd const opEquals(other: maybe string)->bool
    {
        return .length == other.count
    }
}

struct CountedHolder
{
    counted: Counted
    text:    string
}

// A union has no member-wise answer to give: its members share one storage.
union OverlappedHolder
{
    text: string
    raw:  [16] u8
}

struct PlainPair
{
    x, y: s32
}

// A layout with a hole in it: 7 bytes of padding between the members, and the same again in
// every element of an array of them.
struct Padded
{
    small: u8
    wide:  u64
}

struct PaddedHolder
{
    first:  Padded
    second: Padded
}

#[Swag.Optimize(false)]
func viewText(buffer: [*] const u8)->string
{
    return cast(string, Swag.makeSlice(buffer, 3_u64))
}

#[Swag.Optimize(false)]
func viewBytes(buffer: [*] const u8)->[..] const u8
{
    return Swag.makeSlice(buffer, 3_u64)
}

#test
{
    var left:  [3] u8 = ['a', 'b', 'c']
    var right: [3] u8 = ['a', 'b', 'c']

    let leftText  = viewText(cast([*] const u8, ref left[0]))
    let rightText = viewText(cast([*] const u8, ref right[0]))
    Swag.require(leftText == rightText)

    let a = StringHolder{text: leftText, tag: 7}
    let b = StringHolder{text: rightText, tag: 7}
    let c = StringHolder{text: rightText, tag: 8}
    Swag.require(a == b)
    Swag.require(not (a != b))
    Swag.require(a != c)
}

#test
{
    var left:  [3] u8 = ['a', 'b', 'c']
    var right: [3] u8 = ['a', 'b', 'c']

    let a = NestedHolder{holder: StringHolder{text: viewText(cast([*] const u8, ref left[0])), tag: 7}, extra: 3}
    let b = NestedHolder{holder: StringHolder{text: viewText(cast([*] const u8, ref right[0])), tag: 7}, extra: 3}
    let c = NestedHolder{holder: StringHolder{text: viewText(cast([*] const u8, ref right[0])), tag: 7}, extra: 4}
    Swag.require(a == b)
    Swag.require(a != c)
}

#test
{
    var left:  [3] u8 = ['a', 'b', 'c']
    var right: [3] u8 = ['a', 'b', 'c']

    let a = SliceHolder{data: viewBytes(cast([*] const u8, ref left[0])), tag: 1}
    let b = SliceHolder{data: viewBytes(cast([*] const u8, ref right[0])), tag: 1}
    let c = SliceHolder{data: viewBytes(cast([*] const u8, ref right[0])), tag: 2}
    Swag.require(a == b)
    Swag.require(a != c)
}

#test
{
    // The member's 'opEquals' decides, so two different values compare equal.
    let a = OverloadHolder{inner: AlwaysEqual{value: 1}, tag: 7}
    let b = OverloadHolder{inner: AlwaysEqual{value: 2}, tag: 7}
    let c = OverloadHolder{inner: AlwaysEqual{value: 2}, tag: 8}
    Swag.require(a == b)
    Swag.require(a != c)
}

#test
{
    var left:  [3] u8 = ['a', 'b', 'c']
    var right: [3] u8 = ['a', 'b', 'c']

    // A struct declared in a function body has no name reachable from where its generic instance
    // is completed, and the generated comparison names its type through the block it lives in.
    struct LocalHolder!{T}
    {
        value: T
        tag:   s64
    }

    let a = LocalHolder!{string}{value: viewText(cast([*] const u8, ref left[0])), tag: 1}
    let b = LocalHolder!{string}{value: viewText(cast([*] const u8, ref right[0])), tag: 1}
    let c = LocalHolder!{string}{value: viewText(cast([*] const u8, ref right[0])), tag: 2}
    Swag.require(a == b)
    Swag.require(a != c)

    struct LocalPlainHolder
    {
        text: string
        tag:  s64
    }

    let d = LocalPlainHolder{text: viewText(cast([*] const u8, ref left[0])), tag: 1}
    let e = LocalPlainHolder{text: viewText(cast([*] const u8, ref right[0])), tag: 1}
    Swag.require(d == e)
}

#test
{
    var left:  [3] u8 = ['a', 'b', 'c']
    var right: [3] u8 = ['a', 'b', 'c']

    // Each generic instance decides on its own members.
    let a = GenericHolder!{string}{value: viewText(cast([*] const u8, ref left[0])), tag: 4}
    let b = GenericHolder!{string}{value: viewText(cast([*] const u8, ref right[0])), tag: 4}
    let c = GenericHolder!{string}{value: viewText(cast([*] const u8, ref right[0])), tag: 5}
    Swag.require(a == b)
    Swag.require(a != c)

    let d = GenericHolder!{s32}{value: 5, tag: 4}
    let e = GenericHolder!{s32}{value: 5, tag: 4}
    let f = GenericHolder!{s32}{value: 6, tag: 4}
    Swag.require(d == e)
    Swag.require(d != f)
}

#test
{
    // An ignored member stays out of the generated comparison.
    let a = IgnoredStringHolder{text: "one", tag: 2}
    let b = IgnoredStringHolder{text: "two", tag: 2}
    let c = IgnoredStringHolder{text: "one", tag: 3}
    Swag.require(a == b)
    Swag.require(a != c)
}

#test
{
    var left:  [3] u8 = ['a', 'b', 'c']
    var right: [3] u8 = ['a', 'b', 'c']

    // An explicit '#[Swag.Operators]' still owns the comparison.
    let a = ExplicitStringHolder{text: viewText(cast([*] const u8, ref left[0])), tag: 9}
    let b = ExplicitStringHolder{text: viewText(cast([*] const u8, ref right[0])), tag: 9}
    Swag.require(a == b)
}

#test
{
    // A comparison declared by the embedder wins over the one its 'using' member promotes,
    // instead of tying with it.
    let a = Embedder{base: EmbeddedBase{tag: 1}, extra: 5}
    let b = Embedder{base: EmbeddedBase{tag: 2}, extra: 5}
    let c = Embedder{base: EmbeddedBase{tag: 1}, extra: 6}
    Swag.require(a == b)
    Swag.require(a != c)
}

#test
{
    // Without one of its own, the embedder gets a member-wise comparison because a member owns
    // an 'opEquals': that member answers for itself, and 'extra' still compares as a number.
    let a = PlainEmbedder{base: EmbeddedBase{tag: 1}, extra: 5}
    let b = PlainEmbedder{base: EmbeddedBase{tag: 2}, extra: 5}
    let c = PlainEmbedder{base: EmbeddedBase{tag: 1}, extra: 6}
    Swag.require(a == b)
    Swag.require(a != c)
}

#test
{
    var left:  [3] u8 = ['a', 'b', 'c']
    var right: [3] u8 = ['a', 'b', 'c']

    // The overload against another type is additive: two 'Counted' values still compare, and
    // the holder still gets its member-wise comparison.
    let a = CountedHolder{counted: Counted{length: 3}, text: viewText(cast([*] const u8, ref left[0]))}
    let b = CountedHolder{counted: Counted{length: 3}, text: viewText(cast([*] const u8, ref right[0]))}
    let c = CountedHolder{counted: Counted{length: 4}, text: viewText(cast([*] const u8, ref right[0]))}
    Swag.require(a == b)
    Swag.require(a != c)

    Swag.require(a.counted == b.counted)
    Swag.require(a.counted != c.counted)

    // The foreign overload keeps answering what it was written for.
    Swag.require(a.counted == "abc")
    Swag.require(a.counted != "ab")
}

#test
{
    // Assigning the widest member leaves no indeterminate byte behind, so the storage comparison
    // a union keeps is well defined.
    var a: OverlappedHolder = {text: "same"}
    var b: OverlappedHolder = {text: "same"}
    Swag.require(a == b)

    b.text = "other"
    Swag.require(a != b)
}

#[Swag.Optimize(false)]
func eqPadded(a, b: Padded)->bool => a == b

#[Swag.Optimize(false)]
func eqPaddedHolder(a, b: PaddedHolder)->bool => a == b

#[Swag.Optimize(false)]
func eqPaddedArray(a, b: [3] Padded)->bool => a == b

#test
{
    // Padding is not a member: two values whose every member is equal compare equal whatever
    // the bytes between them hold. A defaulted value zeroes its storage.
    var a: Padded
    var b: Padded
    Swag.memset(ref a, 0xAA, #sizeof(Padded))
    Swag.memset(ref b, 0x55, #sizeof(Padded))
    a.small = 1
    a.wide  = 2
    b.small = 1
    b.wide  = 2
    Swag.require(eqPadded(a, b))

    b.wide = 3
    Swag.require(not eqPadded(a, b))
}

#test
{
    // The same holds through a nested member and through an array element.
    var a: PaddedHolder
    var b: PaddedHolder
    Swag.memset(ref a, 0xAA, #sizeof(PaddedHolder))
    Swag.memset(ref b, 0x55, #sizeof(PaddedHolder))
    a.first.small  = 1
    a.first.wide   = 2
    a.second.small = 3
    a.second.wide  = 4
    b.first.small  = 1
    b.first.wide   = 2
    b.second.small = 3
    b.second.wide  = 4
    Swag.require(eqPaddedHolder(a, b))

    b.second.wide = 5
    Swag.require(not eqPaddedHolder(a, b))

    var c: [3] Padded
    var d: [3] Padded
    Swag.memset(ref c, 0xAA, #sizeof(#type [3] Padded))
    Swag.memset(ref d, 0x55, #sizeof(#type [3] Padded))
    for i in 3
    {
        c[i].small = 1
        c[i].wide  = 2
        d[i].small = 1
        d[i].wide  = 2
    }

    Swag.require(eqPaddedArray(c, d))

    d[2].wide = 3
    Swag.require(not eqPaddedArray(c, d))
}

#test
{
    // A struct whose members all compare as bytes keeps comparing its storage, and its
    // comparison still folds at compile time.
    const A = PlainPair{x: 1, y: 2}
    const B = PlainPair{x: 1, y: 2}
    #assert(A == B)

    let c = PlainPair{x: 1, y: 3}
    Swag.require(A == B)
    Swag.require(A != c)
}

// Array expressions keep the same element equality as explicitly typed arrays.
#test
{
    let first     = OverloadHolder{inner: AlwaysEqual{1}, tag: 7}
    let equal     = OverloadHolder{inner: AlwaysEqual{2}, tag: 7}
    let different = OverloadHolder{inner: AlwaysEqual{1}, tag: 8}
    Swag.require([first] == [equal])
    Swag.require(not ([first] != [equal]))
    Swag.require([first] != [different])
    Swag.require([[first, first]] == [[equal, equal]])

    let typed: [2] OverloadHolder = [first, first]
    Swag.require(typed == [equal, equal])
    Swag.require([equal, equal] == typed)
}
