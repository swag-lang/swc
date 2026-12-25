#global #[Swag.StrictSafety]
using Core

// The addresses of a value can be too many to tell apart, or one of them have a place that is not known, as the element of an array
// at an index: the value is then one whole for the checker, and the objects that it shows are one, of several types. The type of one of
// them tells nothing of the others, whatever the order in which they come.

struct First
{
    size: u64
}

struct Other
{
    bytes: Array!{u32}
}

struct OtherFirst
{
    #[Swag.View]
    other: *Other
    #[Swag.View]
    a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15, a16, a17, a18, a19, a20, a21, a22, a23, a24,
        a25, a26, a27, a28, a29, a30, a31, a32, a33, a34: *First
    #[Swag.View]
    b0, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15, b16, b17, b18, b19, b20, b21, b22, b23, b24,
        b25, b26, b27, b28, b29, b30, b31, b32, b33, b34: *First
}

struct OtherInside
{
    #[Swag.View]
    a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15, a16, a17, a18, a19, a20, a21, a22, a23, a24,
        a25, a26, a27, a28, a29, a30, a31, a32, a33, a34: *First
    #[Swag.View]
    other: *Other
    #[Swag.View]
    b0, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15, b16, b17, b18, b19, b20, b21, b22, b23, b24,
        b25, b26, b27, b28, b29, b30, b31, b32, b33, b34: *First
}

struct OwnedLast
{
    #[Swag.View]
    a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15, a16, a17, a18, a19, a20, a21, a22, a23, a24,
        a25, a26, a27, a28, a29, a30, a31, a32, a33, a34: *First
    #[Swag.View]
    b0, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15, b16, b17, b18, b19, b20, b21, b22, b23, b24,
        b25, b26, b27, b28, b29, b30, b31, b32, b33, b34: *First
    other: Own!{Other}
}

struct Listed
{
    #[Swag.View]
    first:  *First
    #[Swag.View]
    others: [2] *Other
}

struct OtherLast
{
    #[Swag.View]
    a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15, a16, a17, a18, a19, a20, a21, a22, a23, a24,
        a25, a26, a27, a28, a29, a30, a31, a32, a33, a34: *First
    #[Swag.View]
    b0, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15, b16, b17, b18, b19, b20, b21, b22, b23, b24,
        b25, b26, b27, b28, b29, b30, b31, b32, b33, b34: *First
    #[Swag.View]
    other: *Other
}

func readOtherFirst(wide: *OtherFirst, owner: *Own!{Other})->u64
    where ends owner
{
    let size = wide.a0.size + wide.a1.size + wide.a2.size + wide.a3.size + wide.a4.size + wide.a5.size + wide.a6.size +
               wide.a7.size + wide.a8.size + wide.a9.size + wide.a10.size + wide.a11.size + wide.a12.size +
               wide.a13.size + wide.a14.size + wide.a15.size + wide.a16.size + wide.a17.size + wide.a18.size +
               wide.a19.size + wide.a20.size + wide.a21.size + wide.a22.size + wide.a23.size + wide.a24.size +
               wide.a25.size + wide.a26.size + wide.a27.size + wide.a28.size + wide.a29.size + wide.a30.size +
               wide.a31.size + wide.a32.size + wide.a33.size + wide.a34.size + wide.b0.size + wide.b1.size +
               wide.b2.size + wide.b3.size + wide.b4.size + wide.b5.size + wide.b6.size + wide.b7.size + wide.b8.size +
               wide.b9.size + wide.b10.size + wide.b11.size + wide.b12.size + wide.b13.size + wide.b14.size +
               wide.b15.size + wide.b16.size + wide.b17.size + wide.b18.size + wide.b19.size + wide.b20.size +
               wide.b21.size + wide.b22.size + wide.b23.size + wide.b24.size + wide.b25.size + wide.b26.size +
               wide.b27.size + wide.b28.size + wide.b29.size + wide.b30.size + wide.b31.size + wide.b32.size +
               wide.b33.size + wide.b34.size
    let item = wide.other
    deref owner = {}
    return item.bytes.count + size     // swc-expected-error {{strict_err_ended_view}}
}

func readOtherInside(wide: *OtherInside, owner: *Own!{Other})->u64
    where ends owner
{
    let size = wide.a0.size + wide.a1.size + wide.a2.size + wide.a3.size + wide.a4.size + wide.a5.size + wide.a6.size +
               wide.a7.size + wide.a8.size + wide.a9.size + wide.a10.size + wide.a11.size + wide.a12.size +
               wide.a13.size + wide.a14.size + wide.a15.size + wide.a16.size + wide.a17.size + wide.a18.size +
               wide.a19.size + wide.a20.size + wide.a21.size + wide.a22.size + wide.a23.size + wide.a24.size +
               wide.a25.size + wide.a26.size + wide.a27.size + wide.a28.size + wide.a29.size + wide.a30.size +
               wide.a31.size + wide.a32.size + wide.a33.size + wide.a34.size + wide.b0.size + wide.b1.size +
               wide.b2.size + wide.b3.size + wide.b4.size + wide.b5.size + wide.b6.size + wide.b7.size + wide.b8.size +
               wide.b9.size + wide.b10.size + wide.b11.size + wide.b12.size + wide.b13.size + wide.b14.size +
               wide.b15.size + wide.b16.size + wide.b17.size + wide.b18.size + wide.b19.size + wide.b20.size +
               wide.b21.size + wide.b22.size + wide.b23.size + wide.b24.size + wide.b25.size + wide.b26.size +
               wide.b27.size + wide.b28.size + wide.b29.size + wide.b30.size + wide.b31.size + wide.b32.size +
               wide.b33.size + wide.b34.size
    let item = wide.other
    deref owner = {}
    return item.bytes.count + size     // swc-expected-error {{strict_err_ended_view}}
}

func readOtherLast(wide: *OtherLast, owner: *Own!{Other})->u64
    where ends owner
{
    let size = wide.a0.size + wide.a1.size + wide.a2.size + wide.a3.size + wide.a4.size + wide.a5.size + wide.a6.size +
               wide.a7.size + wide.a8.size + wide.a9.size + wide.a10.size + wide.a11.size + wide.a12.size +
               wide.a13.size + wide.a14.size + wide.a15.size + wide.a16.size + wide.a17.size + wide.a18.size +
               wide.a19.size + wide.a20.size + wide.a21.size + wide.a22.size + wide.a23.size + wide.a24.size +
               wide.a25.size + wide.a26.size + wide.a27.size + wide.a28.size + wide.a29.size + wide.a30.size +
               wide.a31.size + wide.a32.size + wide.a33.size + wide.a34.size + wide.b0.size + wide.b1.size +
               wide.b2.size + wide.b3.size + wide.b4.size + wide.b5.size + wide.b6.size + wide.b7.size + wide.b8.size +
               wide.b9.size + wide.b10.size + wide.b11.size + wide.b12.size + wide.b13.size + wide.b14.size +
               wide.b15.size + wide.b16.size + wide.b17.size + wide.b18.size + wide.b19.size + wide.b20.size +
               wide.b21.size + wide.b22.size + wide.b23.size + wide.b24.size + wide.b25.size + wide.b26.size +
               wide.b27.size + wide.b28.size + wide.b29.size + wide.b30.size + wide.b31.size + wide.b32.size +
               wide.b33.size + wide.b34.size
    let item = wide.other
    deref owner = {}
    return item.bytes.count + size     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the view is read before the end.
func readBefore(wide: *OtherInside, owner: *Own!{Other})->u64
    where ends owner
{
    let size = wide.a0.size + wide.a1.size + wide.a2.size + wide.a3.size + wide.a4.size + wide.a5.size + wide.a6.size +
               wide.a7.size + wide.a8.size + wide.a9.size + wide.a10.size + wide.a11.size + wide.a12.size +
               wide.a13.size + wide.a14.size + wide.a15.size + wide.a16.size + wide.a17.size + wide.a18.size +
               wide.a19.size + wide.a20.size + wide.a21.size + wide.a22.size + wide.a23.size + wide.a24.size +
               wide.a25.size + wide.a26.size + wide.a27.size + wide.a28.size + wide.a29.size + wide.a30.size +
               wide.a31.size + wide.a32.size + wide.a33.size + wide.a34.size + wide.b0.size + wide.b1.size +
               wide.b2.size + wide.b3.size + wide.b4.size + wide.b5.size + wide.b6.size + wide.b7.size + wide.b8.size +
               wide.b9.size + wide.b10.size + wide.b11.size + wide.b12.size + wide.b13.size + wide.b14.size +
               wide.b15.size + wide.b16.size + wide.b17.size + wide.b18.size + wide.b19.size + wide.b20.size +
               wide.b21.size + wide.b22.size + wide.b23.size + wide.b24.size + wide.b25.size + wide.b26.size +
               wide.b27.size + wide.b28.size + wide.b29.size + wide.b30.size + wide.b31.size + wide.b32.size +
               wide.b33.size + wide.b34.size
    let count = wide.other.bytes.count
    deref owner = {}
    return count + size
}

func readOwnedLast(wide: *OwnedLast)->u64
    where ends wide.other
{
    let size = wide.a0.size + wide.a1.size + wide.a2.size + wide.a3.size + wide.a4.size + wide.a5.size + wide.a6.size +
               wide.a7.size + wide.a8.size + wide.a9.size + wide.a10.size + wide.a11.size + wide.a12.size +
               wide.a13.size + wide.a14.size + wide.a15.size + wide.a16.size + wide.a17.size + wide.a18.size +
               wide.a19.size + wide.a20.size + wide.a21.size + wide.a22.size + wide.a23.size + wide.a24.size +
               wide.a25.size + wide.a26.size + wide.a27.size + wide.a28.size + wide.a29.size + wide.a30.size +
               wide.a31.size + wide.a32.size + wide.a33.size + wide.a34.size + wide.b0.size + wide.b1.size +
               wide.b2.size + wide.b3.size + wide.b4.size + wide.b5.size + wide.b6.size + wide.b7.size + wide.b8.size +
               wide.b9.size + wide.b10.size + wide.b11.size + wide.b12.size + wide.b13.size + wide.b14.size +
               wide.b15.size + wide.b16.size + wide.b17.size + wide.b18.size + wide.b19.size + wide.b20.size +
               wide.b21.size + wide.b22.size + wide.b23.size + wide.b24.size + wide.b25.size + wide.b26.size +
               wide.b27.size + wide.b28.size + wide.b29.size + wide.b30.size + wide.b31.size + wide.b32.size +
               wide.b33.size + wide.b34.size
    let item = ref wide.other.get().bytes
    wide.other = {}
    return item.count + size     // swc-expected-error {{strict_err_ended_view}}
}

func readAnElement(listed: *Listed, owner: *Own!{Other}, index: u64)->u64
    where ends owner
{
    let size = listed.first.size
    let item = listed.others[index]
    deref owner = {}
    return item.bytes.count + size     // swc-expected-error {{strict_err_ended_view}}
}

func readAnElementFirst(listed: *Listed, owner: *Own!{Other}, index: u64)->u64
    where ends owner
{
    let item = listed.others[index]
    let size = listed.first.size
    deref owner = {}
    return item.bytes.count + size     // swc-expected-error {{strict_err_ended_view}}
}

struct Row
{
    #[Swag.View]
    a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15, a16, a17, a18, a19: *First
    #[Swag.View]
    b0, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15, b16, b17, b18, b19: *First
}

struct Table
{
    r0, r1, r2, r3, r4, r5, r6, r7, r8, r9, r10, r11, r12, r13, r14: Row
    r15, r16, r17, r18, r19, r20, r21, r22, r23, r24, r25, r26, r27, r28, r29: Row
    #[Swag.View]
    other: *Other
}

func readAfterACopy(table: *Table, owner: *Own!{Other})->u64
    where ends owner
{
    let copy = deref table
    let item = copy.other
    deref owner = {}
    return item.bytes.count     // swc-expected-error {{strict_err_ended_view}}
}
