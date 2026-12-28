#global private

// Each method tests a scalar field through its implicit conversion to 'bool'. Auto-inlining
// qualifies the field under that conversion, so the condition must still read the receiver's
// field, not a same-named field of a 'with' subject in the caller.
struct ConditionCursor
{
    seek:  u64
    flags: u8
    scale: f32
}

struct ConditionOther
{
    seek:  u64
    flags: u8
    scale: f32
}

impl ConditionCursor
{
    mtd const pick()->u64       => .seek ? 10 : 20
    mtd const narrowPick()->u32 => .flags ? 3 : 4
    mtd const floatPick()->u32  => .scale ? 5 : 6

    mtd const branch()->u64
    {
        if .seek
        {
            return .seek + 1
        }
        return 7
    }
}

#[Swag.NoInline]
func conditionSum(cursor: *ConditionCursor)->u64
{
    return cursor.pick() + cursor.narrowPick() + cursor.floatPick() + cursor.branch()
}

#[Swag.NoInline]
func conditionSumUnderWith(cursor: *ConditionCursor, other: *ConditionOther)->u64
{
    with other
    {
        return cursor.pick() + cursor.narrowPick() + cursor.floatPick() + cursor.branch()
    }
}

// Pointer and slice fields are qualified the same way: reads, writes through the field and a
// reassignment of the field must all reach the receiver.
struct ViewCursor
{
    data:  [..] u8
    raw:   [*] u8
    first: *u8
    seek:  u64
}

struct ViewOther
{
    data:  [..] u8
    raw:   [*] u8
    first: *u8
    seek:  u64
}

impl ViewCursor
{
    mtd const at(i: u64)->u8    => .data[i]
    mtd const rawAt(i: u64)->u8 => .raw[i]
    mtd const head()->u8        => deref .first
    mtd const count()->u64      => .data.count
    mtd put(i: u64, value: u8) { .raw[i] = value }
    mtd drop() { .data = .data[1 until .data.count] }
}

#[Swag.NoInline]
func viewSum(cursor: *ViewCursor)->u64
{
    var result = 0_u64
    for i in cursor.count()
    {
        result += cursor.at(i) + cursor.rawAt(i)
    }
    return result + cursor.head()
}

#[Swag.NoInline]
func viewUpdateUnderWith(cursor: *ViewCursor, other: *ViewOther)->u64
{
    with other
    {
        cursor.put(0, 9)
        cursor.drop()
        return cursor.count() + cursor.at(0) + cursor.head()
    }
}

// A nullable field is refined inside the inlined body from the receiver's own field. The
// caller's 'with' subject has a non-null field of the same name, so a test that read it
// instead would take the wrong branch.
struct MaybeCursor
{
    ptr:   maybe *u64
    slice: maybe [..] const u8
}

struct MaybeOther
{
    ptr:   maybe *u64
    slice: maybe [..] const u8
}

impl MaybeCursor
{
    mtd const value()->u64  => .ptr ? deref .ptr : 100
    mtd const length()->u64 => .ptr ? deref .ptr : (.slice).count

    mtd const first()->u8
    {
        if .slice
        {
            return .slice[0]
        }
        return 0
    }
}

#[Swag.NoInline]
func maybeSumUnderWith(cursor: *MaybeCursor, other: *MaybeOther)->u64
{
    with other
    {
        return cursor.value() + cursor.length() + cursor.first()
    }
}

// A struct or array field is qualified when each use projects into it: reads, an indexed
// read and a write through the projection must reach the receiver, not the caller's 'with'
// subject. A method that copies the whole field keeps the call.
struct ProjectPoint
{
    x: s32
    y: s32
}

struct ProjectShape
{
    pos:   ProjectPoint
    cells: [4] u32
}

struct ProjectOther
{
    pos:   ProjectPoint
    cells: [4] u32
}

impl ProjectShape
{
    mtd const left()->s32       => .pos.x
    mtd const cell(i: u64)->u32 => .cells[i]
    mtd setLeft(value: s32) { .pos.x = value }
    mtd const wholeY()->s32 { let point = .pos
        return point.y }
    mtd leftRef()->*s32 => ref .pos.x
    mtd const cellsHead()->[..] const u32 => .cells[0 until 2]
}

#[Swag.NoInline]
func projectUnderWith(shape: *ProjectShape, other: *ProjectOther)->s64
{
    with other
    {
        shape.setLeft(shape.left() + 1)
        return shape.left() + shape.cell(2) + shape.wholeY()
    }
}

#test
{
    var shape = ProjectShape{pos: {3, 4}, cells: [10, 20, 30, 40]}
    var other = ProjectOther{pos: {100, 200}, cells: [1, 2, 3, 4]}
    Swag.require(projectUnderWith(ref shape, ref other) == 4 + 30 + 4)
    Swag.require(shape.pos.x == 4 and other.pos.x == 100)

    deref shape.leftRef() = 7
    Swag.require(shape.left() == 7)
    let head = shape.cellsHead()
    Swag.require(head.count == 2 and head[1] == 20)
}

#test
{
    var stored: u64    = 5
    var bytes:  [3] u8 = [4, 6, 8]
    var cursor: MaybeCursor
    var other          = MaybeOther{ptr: ref stored, slice: bytes[0 until 3]}
    Swag.require(maybeSumUnderWith(ref cursor, ref other) == 100 + 0 + 0)

    cursor.slice = bytes[1 until 3]
    Swag.require(maybeSumUnderWith(ref cursor, ref other) == 100 + 2 + 6)

    var local: u64 = 9
    cursor.ptr = ref local
    Swag.require(maybeSumUnderWith(ref cursor, ref other) == 9 + 9 + 6)
}

#test
{
    var bytes: [4] u8 = [1, 2, 3, 4]
    var view = ViewCursor{data: bytes[0 until 4], raw: cast([*] u8, ref bytes[0]), first: ref bytes[0], seek: 0}
    Swag.require(viewSum(ref view) == 2 * (1 + 2 + 3 + 4) + 1)

    var otherBytes: [2] u8 = [7, 8]
    var otherView = ViewOther{data: otherBytes[0 until 2], raw: cast([*] u8, ref otherBytes[0]), first: ref otherBytes[1], seek: 5}
    Swag.require(viewUpdateUnderWith(ref view, ref otherView) == 3 + 2 + 9)
    Swag.require(bytes[0] == 9 and otherBytes[0] == 7)
    Swag.require(view.data.count == 3 and otherView.data.count == 2)
}

#test
{
    var cursor: ConditionCursor
    Swag.require(conditionSum(ref cursor) == 20 + 4 + 6 + 7)

    cursor.seek  = 0x1_0000_0000
    cursor.flags = 0x80
    cursor.scale = 0.5
    Swag.require(conditionSum(ref cursor) == 10 + 3 + 5 + 0x1_0000_0001)

    var other = ConditionOther{seek: 0, flags: 0, scale: 0}
    Swag.require(conditionSumUnderWith(ref cursor, ref other) == 10 + 3 + 5 + 0x1_0000_0001)

    cursor = ConditionCursor{}
    other  = ConditionOther{seek: 9, flags: 1, scale: 1}
    Swag.require(conditionSumUnderWith(ref cursor, ref other) == 20 + 4 + 6 + 7)
}
