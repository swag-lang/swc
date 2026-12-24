#global private

// An inner scan whose header test leaves straight to the head of the outer
// loop: the rotated back edge repeats the test and a jump to that head
// follows it. Every exit of the scan, through its header or through its
// body, must land where the unoptimized code lands.

struct Span
{
    what: s64
    num:  s64
}

#[Swag.NoInline]
func compact(spans: [*] Span, count: u64, files: s64)->u64
{
    var toCheck = files
    var last    = count - 1
    var moved   = 0_u64
    while toCheck
    {
        toCheck -= 1
        while last and spans[last].what != toCheck
        {
            last -= 1
        }

        var i = 0_u64
        while i < last and (spans[i].what != -1 or spans[i].num < spans[last].num)
        {
            i += 1
        }

        if i >= last
        {
            continue
        }

        spans[i].what    = spans[last].what
        spans[last].what = -1
        spans[i].num     -= spans[last].num
        moved            += i * 31 + last
    }

    return moved
}

#[Swag.NoInline, Swag.Optimize(false)]
func referenceCompact(spans: [*] Span, count: u64, files: s64)->u64
{
    var toCheck = files
    var last    = count - 1
    var moved   = 0_u64
    while toCheck
    {
        toCheck -= 1
        while last and spans[last].what != toCheck
        {
            last -= 1
        }

        var i = 0_u64
        while i < last and (spans[i].what != -1 or spans[i].num < spans[last].num)
        {
            i += 1
        }

        if i >= last
        {
            continue
        }

        spans[i].what    = spans[last].what
        spans[last].what = -1
        spans[i].num     -= spans[last].num
        moved            += i * 31 + last
    }

    return moved
}

// File spans alternate with free spans of varying sizes.
func fill(spans: [*] Span, count: u64)->s64
{
    var file = 0_s64
    for i in count
    {
        if i & 1
        {
            spans[i].what = -1
            spans[i].num  = cast(s64, (i * 7) % 5)
        }
        else
        {
            spans[i].what = file
            spans[i].num  = cast(s64, (i * 3) % 4 + 1)
            file          += 1
        }
    }

    return file
}

#test
{
    var spans:     [257] Span
    var reference: [257] Span
    for count in [1_u64, 2, 3, 19, 64, 257]
    {
        let files = fill(ref spans[0], count)
        Swag.require(fill(ref reference[0], count) == files)
        Swag.require(compact(ref spans[0], count, files) == referenceCompact(ref reference[0], count, files))
        for i in count
        {
            Swag.require(spans[i].what == reference[i].what and spans[i].num == reference[i].num)
        }
    }
}
