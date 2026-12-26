#global #[Swag.StrictSafety]
#global private

// A function that writes its result somewhere cannot say 'never writes', and its signature lets it write behind its 'const' parameters.
// The body of a private function that says nothing tells what it does.

struct Source
{
    #[Swag.View]
    values: [..] u32
    #[Swag.View]
    other: *Counter
    size:  u64
}

struct Counter
{
    count: u32
}

struct Sink
{
    #[Swag.View]
    values: [..] u32
}

struct Notes
{
    #[Swag.View]
    notes: *Counter
}

impl Source
{
    // Writes its output alone.
    mtd const copyRow(output: [..] u32)
    {
        for ref item, i in output
        {
            deref item = .values[i % .values.count] + .other.count
        }
    }

    mtd const countRow(output: [..] u32)
    {
        output[0]    = 1
        .other.count += 1
    }

    mtd const countDeeper(output: [..] u32)
    {
        output[0] = 1
        add(.other)
    }

    mtd const countThroughCopy(output: [..] u32)
    {
        output[0] = 1
        let copy = deref me
        copy.other.count += 1
    }

    mtd const countThroughSink(output: [..] u32, notes: *Notes)
    {
        output[0]         = 1
        notes.notes       = .other
        notes.notes.count += 1
    }

    mtd const countByClosure(output: [..] u32)
    {
        output[0] = 1
        let target = .other
        let action = func|target|() { target.count += 1; }
        action()
    }

    mtd const copyThroughCall(output: [..] u32) => .copyRow(output)

    // They call each other.
    mtd const copyHalf(output: [..] u32)
    {
        output[0] = .other.count
        if output.count > 1
        {
            .copyOther(output[until output.count / 2])
        }
    }

    mtd const copyOther(output: [..] u32) => .copyHalf(output)

    mtd const countThroughCalls(output: [..] u32) => .countLater(output)

    mtd const countLater(output: [..] u32)
    {
        .copyRow(output)
        .countRow(output)
    }

    mtd const copyThroughPublic(output: [..] u32) => .copyForAll(output)

    mtd const reads()->u32 => .other.count
}

public impl Source
{
    // The bodies of the others are not read.
    mtd const copyForAll(output: [..] u32)
    {
        output[0] = .size > 4 ? 1 : 0
    }
}

func add(counter: *Counter) { counter.count += 1; }

func writesTheSharedCounter(source: *const Source, pixels: [..] u32)
{
    let parts = Swag.partsOf(pixels, 8)
    parallel for |source, parts| i in parts.count()
    {
        source.countRow(parts[i])     // swc-expected-error {{strict_err_shared_write}}
    }
}

func writesItByACall(source: *const Source, pixels: [..] u32)
{
    let parts = Swag.partsOf(pixels, 8)
    parallel for |source, parts| i in parts.count()
    {
        source.countDeeper(parts[i])     // swc-expected-error {{strict_err_shared_write}}
    }
}

func writesItThroughACopy(source: *const Source, pixels: [..] u32)
{
    let parts = Swag.partsOf(pixels, 8)
    parallel for |source, parts| i in parts.count()
    {
        source.countThroughCopy(parts[i])     // swc-expected-error {{strict_err_shared_write}}
    }
}

func writesItThroughAnother(source: *const Source, pixels: [..] u32, first: *Counter)
{
    let parts = Swag.partsOf(pixels, 8)
    parallel for |source, parts, first| i in parts.count()
    {
        var notes = Notes{first}
        source.countThroughSink(parts[i], ref notes)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func writesItByAClosure(source: *const Source, pixels: [..] u32)
{
    let parts = Swag.partsOf(pixels, 8)
    parallel for |source, parts| i in parts.count()
    {
        source.countByClosure(parts[i])     // swc-expected-error {{strict_err_shared_write}}
    }
}

func callsAPublicOne(source: *const Source, pixels: [..] u32)
{
    let parts = Swag.partsOf(pixels, 8)
    parallel for |source, parts| i in parts.count()
    {
        source.copyForAll(parts[i])     // swc-expected-error {{strict_err_shared_write}}
    }
}

func writesTheSourceMeanwhile(source: *const Source, pixels: [..] u32)
{
    var group: Swag.TaskGroup
    group.spawn(func|source|() { source.other.count += 1; })
    source.copyRow(pixels)     // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
}

func writesItAfterTwoCalls(source: *const Source, pixels: [..] u32)
{
    let parts = Swag.partsOf(pixels, 8)
    parallel for |source, parts| i in parts.count()
    {
        source.countThroughCalls(parts[i])     // swc-expected-error {{strict_err_shared_write}}
    }
}

func callsAPublicOneInTurn(source: *const Source, pixels: [..] u32)
{
    let parts = Swag.partsOf(pixels, 8)
    parallel for |source, parts| i in parts.count()
    {
        source.copyThroughPublic(parts[i])     // swc-expected-error {{strict_err_shared_write}}
    }
}

// Right. The body of 'copyRow' only reads what is behind the source.
func readsTheSharedSource(source: *const Source, pixels: [..] u32)
{
    let parts = Swag.partsOf(pixels, 8)
    parallel for |source, parts| i in parts.count()
    {
        source.copyRow(parts[i])
    }
}

// Right. What it calls only reads too.
func readsItByCalls(source: *const Source, pixels: [..] u32)
{
    let parts = Swag.partsOf(pixels, 8)
    parallel for |source, parts| i in parts.count()
    {
        source.copyThroughCall(parts[i])
        source.copyHalf(parts[i])
    }
}
