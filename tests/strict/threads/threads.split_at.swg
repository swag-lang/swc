#global #[Swag.StrictSafety]
#global public
using Core

// The two sides of one 'Swag.splitAt' are apart. When the cut runs again, both have to come from its last run.

func seal(body, tag: [..] u64)
    where lends body
{
    parallel for |body| index in body.count
    {
        body[index] = index
    }

    tag[0] = 1
}

func setFirst(values: [..] u64)
{
    values[0] = 1
}

func sameSide(values: [..] u64)
    where lends values
{
    let cut   = Swag.splitAt(values, 8)
    let parts = Swag.partsOf(cut.before, 2)
    let other = cut.before
    parallel for |other, const parts| index in parts.count()
    {
        let part = parts[index]
        part[0] = other[index]     // swc-expected-error {{strict_err_shared_write}}
    }
}

func whole(values: [..] u64)
    where lends values
{
    let cut   = Swag.splitAt(values, 8)
    let parts = Swag.partsOf(cut.after, 2)
    let other = values
    parallel for |other, const parts| index in parts.count()
    {
        let part = parts[index]
        part[0] = other[index]     // swc-expected-error {{strict_err_shared_write}}
    }
}

func twoCuts(values: [..] u64)
    where lends values
{
    let cut   = Swag.splitAt(values, 8)
    let parts = Swag.partsOf(cut.before, 2)
    let other = Swag.splitAt(values, 4).after
    parallel for |other, const parts| index in parts.count()
    {
        let part = parts[index]
        part[0] = other[index]     // swc-expected-error {{strict_err_shared_write}}
    }
}

func eitherSide(values: [..] u64, isFirst: bool)
    where lends values
{
    let cut   = Swag.splitAt(values, 8)
    let parts = Swag.partsOf(cut.before, 2)
    let other = isFirst ? cut.before : cut.after
    parallel for |other, const parts| index in parts.count()
    {
        let part = parts[index]
        part[0] = other[index]     // swc-expected-error {{strict_err_shared_write}}
    }
}

func changedSide(values: [..] u64)
    where lends values
{
    var cut   = Swag.splitAt(values, 8)
    let parts = Swag.partsOf(cut.before, 2)
    cut.after = values
    let other = cut.after
    parallel for |other, const parts| index in parts.count()
    {
        let part = parts[index]
        part[0] = other[index]     // swc-expected-error {{strict_err_shared_write}}
    }
}

func earlierRun(values: [..] u64)
    where lends values
{
    var other: [..] u64 = []
    for index in 4_u64
    {
        let cut   = Swag.splitAt(values, index * 8)
        let parts = Swag.partsOf(cut.before, 2)
        parallel for |other, const parts| lane in parts.count()
        {
            let part = parts[lane]
            part[0] = other[lane]     // swc-expected-error {{strict_err_shared_write}}
        }

        other = cut.after
    }
}

func sealsOneSide(values: [..] u64)
    where lends values
{
    let cut = Swag.splitAt(values, 8)
    seal(cut.after, cut.after)     // swc-expected-error {{strict_err_shared_argument}}
}

func usesLentSide() fail
{
    var values: [16] u64
    let cut    = Swag.splitAt(values, 8)
    let before = cut.before
    var group:  Swag.TaskGroup
    group.spawn(func|before|() { setFirst(before); })
    before[1] = 2     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func tasksOfEachRun() fail
{
    var values: [16] u64
    var group:  Swag.TaskGroup
    for index in 2_u64
    {
        let cut   = Swag.splitAt(values, index * 8)     // swc-expected-error {{strict_err_lent_storage}}
        let after = cut.after
        group.spawn(func|after|() { setFirst(after); })     // swc-expected-error {{strict_err_shared_write}}
    }

    try group.join()
}

// Right: one side is written, and the other is read.
func twoSides(values: [..] u64)
    where lends values
{
    let cut   = Swag.splitAt(values, 8)
    let parts = Swag.partsOf(cut.after, 2)
    let other = cut.before
    parallel for |other, const parts| index in parts.count()
    {
        let part = parts[index]
        part[0] = other[index]
    }
}

// Right: the part in the middle is written, and both sides of it are read. Each run makes the two cuts again.
func middle(values: [..] u64)
    where lends values
{
    for index in 4_u64
    {
        let first  = Swag.splitAt(values, index * 8)
        let last   = Swag.splitAt(first.after, 8)
        let before = first.before
        let after  = last.after
        let parts  = Swag.partsOf(last.before, 2)
        parallel for |before, after, const parts| lane in parts.count()
        {
            let part = parts[lane]
            part[0] = before[lane] + after[lane]
        }
    }
}

// Right: a range of a side.
func rangeOfSide(values: [..] u64)
    where lends values
{
    for index in 4_u64
    {
        let cut   = Swag.splitAt(values, index * 8)
        let other = cut.before[1 until 4]
        let parts = Swag.partsOf(cut.after[index * 2 until 16], 2)
        parallel for |other, const parts| lane in parts.count()
        {
            let part = parts[lane]
            part[0] = other[lane]
        }
    }
}

// Right: the call leaves one side to a task.
func sealsTwoSides(values: [..] u64)
    where lends values
{
    let cut = Swag.splitAt(values, 8)
    seal(cut.after, cut.before)
}

// Right: each task has a side.
func taskOfEachSide() fail
{
    var values: [16] u64
    let cut    = Swag.splitAt(values, 8)
    let before = cut.before
    let after  = cut.after
    var group:  Swag.TaskGroup
    group.spawn(func|before|() { setFirst(before); })
    after[1] = 2
    group.spawn(func|after|() { setFirst(after); })
    try group.join()
}
