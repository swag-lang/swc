#global private
#global #[Swag.Safety(.ValueBorrow, true)]

// Writes near one address can share the answer that the runtime gives for the first one. Each case holds a part of what
// the function writes: the write that reaches it must stop by itself, at its own line, before it changes anything, and the
// ones before it must be done. The calls read what they hold after the writes, or nothing would have to be protected.

struct Item { first, second: u64 }

struct Row
{
    count: u64
    item:  Item
    small: [48] u8
    last:  Item
}

struct Lines
{
    stop: u32     // Line of the write that has to stop
}

#[Swag.NoInline]
func fields(row: *Row, lines: *Lines)
{
    row.count       = 1
    lines.stop      = #curlocation.lineStart + 1
    row.item.first  = 2
    row.item.second = 3
}

#[Swag.NoInline]
func holdItem(value: Item, row: *Row, lines: *Lines)->u64
{
    fields(row, lines)
    return value.first + value.second
}

#test
{
    var row:   Row
    var lines: Lines
    let caught = Swag.catchPanic(func|ref row, ref lines|() { discard holdItem(row.item, ref row, ref lines) })
    Swag.require(caught.raised)
    Swag.require(row.count == 1)
    Swag.require(row.item.first == 0)
    Swag.require(row.item.second == 0)

    // Nothing is held any more.
    fields(ref row, ref lines)
    Swag.require(row.item.first == 2 and row.item.second == 3 and lines.stop == caught.loc.lineStart)
}

// The first write has a free block after it, but not the last one.
#[Swag.NoInline]
func reach(row: *Row)
{
    row.count       = 1
    row.item.first  = 2
    row.item.second = 3
    row.small[40]   = 4
    row.last.first  = 5
}

#[Swag.NoInline]
func holdLast(value: Item, row: *Row)->u64
{
    reach(row)
    return value.first + value.second
}

#test
{
    // Every place of the row in its block of 64 bytes.
    var bytes: [320] u8
    for i in 16
    {
        let row = cast(*Row, ref bytes[i * 8])
        deref row = {}
        let caught = Swag.catchPanic(func|row|() { discard holdLast(row.last, row) })
        Swag.require(caught.raised and row.item.second == 3 and row.small[40] == 4 and row.last.first == 0)
    }
}

// The function that writes holds the value itself between both writes.
#[Swag.Inline]
func fill(row: *Row)->u64
{
    row.item.first = 5
    return 1
}

#[Swag.NoInline]
func add(value: Item, extra: u64)->u64 => value.first + value.second + extra

#[Swag.NoInline]
func between(row: *Row)->u64
{
    row.count = 7
    return add(row.item, fill(row))
}

#test
{
    var row: Row
    let caught = Swag.catchPanic(func|ref row|() { discard between(ref row) })
    Swag.require(caught.raised and row.count == 7 and row.item.first == 0)
}

// The same variable gives the address of another row the second time.
#[Swag.NoInline]
func move(rows: [..] Row, next: u64)
{
    var row = ref rows[0]
    for i in 2_u64
    {
        row.count = i + 1
        if next > i
        {
            row = ref rows[next]
        }

        row.count = 5
    }
}

#[Swag.NoInline]
func holdRow(value: Row, rows: [..] Row, next: u64)->u64
{
    move(rows, next)
    return value.count + value.last.first
}

#test
{
    for next in 1 to 3
    {
        var rows: [4] Row
        let caught = Swag.catchPanic(func|ref rows, next|() { discard holdRow(rows[next], rows, next) })
        Swag.require(caught.raised and rows[0].count == 1 and rows[next].count == 0)
    }

    var rows: [4] Row
    move(rows, 2)
    Swag.require(rows[0].count == 1 and rows[2].count == 5)
}

// Only one of the paths checks the first bytes.
#[Swag.NoInline]
func either(row: *Row, isFirst: bool)
{
    if isFirst
    {
        row.count = 1
    }

    row.item.first = 2
}

#[Swag.NoInline]
func holdEither(value: Item, row: *Row, isFirst: bool)->u64
{
    either(row, isFirst)
    return value.first + value.second
}

#test
{
    for isFirst in [false, true]
    {
        var row: Row
        let caught = Swag.catchPanic(func|ref row, isFirst|() { discard holdEither(row.item, ref row, isFirst) })
        Swag.require(caught.raised and (row.count == 1) == isFirst and row.item.first == 0)
    }
}

struct Meeting
{
    row:     Row
    started: Swag.Semaphore
    held:    Swag.Semaphore
    done:    Swag.Semaphore
}

var g_Meeting: Meeting

#[Swag.NoInline]
func holdMeanwhile(value: Item, meeting: *Meeting)->u64
{
    meeting.held.release()
    meeting.done.acquire()
    return value.first
}

#[Swag.NoInline]
func writeAround(row: *Row, meeting: *Meeting)
{
    row.count = 1
    meeting.started.release()
    meeting.held.acquire()
    row.item.first = 2
}

// Another thread takes the value between both writes.
#test
{
    // The JIT runs tasks inline, so both threads cannot meet.
    if Swag.jit()
    {
        return
    }

    Swag.startWorkers()

    // The first round makes the runtime ready to answer for more than one write.
    for _ in 2
    {
        g_Meeting = {}
        var task: Swag.Task!{u64}
        task.submit(func()->u64
        {
            g_Meeting.started.acquire()
            return holdMeanwhile(g_Meeting.row.item, ref g_Meeting)
        })

        let caught = Swag.catchPanic(func() { writeAround(ref g_Meeting.row, ref g_Meeting) })
        g_Meeting.done.release()
        let result = expect task.take()
        Swag.require(caught.raised and result == 0 and g_Meeting.row.count == 1 and g_Meeting.row.item.first == 0)
    }
}
