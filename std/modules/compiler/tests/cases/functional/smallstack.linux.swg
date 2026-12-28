#global if #os == Swag.TargetOs.Linux
#global private

using Core

struct ThreadAttributes { opaque: [7] u64 }

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
{
    func pthread_getattr_default_np(attributes: *ThreadAttributes)->s32
    func pthread_setattr_default_np(attributes: *const ThreadAttributes)->s32
    func pthread_attr_setstacksize(attributes: *ThreadAttributes, size: u64)->s32
    func pthread_attr_destroy(attributes: *ThreadAttributes)->s32
}

// Runs `work` on a thread with this much stack.
func runWithStack(size: u64, work: func||(*const Threading.Thread))
{
    var before, small: ThreadAttributes
    Swag.require(pthread_getattr_default_np(ref before) == 0 and pthread_getattr_default_np(ref small) == 0)
    Swag.require(pthread_attr_setstacksize(ref small, size) == 0 and pthread_setattr_default_np(ref small) == 0)
    var thread: Threading.Thread
    expect thread.init(work)
    Swag.require(pthread_setattr_default_np(ref before) == 0)
    discard pthread_attr_destroy(ref small)
    discard pthread_attr_destroy(ref before)
    expect thread.start()
    thread.wait()
}

func repeated(unit: string, count: u64)->String
{
    var result: String
    for _ in count
    {
        result += unit
    }

    return result
}

// Writes `count` times `open`, then `middle`, then as many times `close`.
struct Shape { open, middle, close: string }

func textOf(shape: Shape, count: u64)->String => String.join(repeated(shape.open, count).toString(), shape.middle, repeated(shape.close, count).toString())

// What nests, and what makes a chain. The last count is above every limit, and the others just under some of them.
const Counts = [150_u64, 1000, 1700, 10_000]

// Any source ends with a tree or a message on the thread that the parser and the formatter promise to fit in, 512 KiB.
#test
{
    const Nested: [?] const Shape = [
        {"(", "1", ")"}, {"f(", "1", ")"}, {"[", "1", "]"}, {"not (", "a", ")"}, {"cast(s32, ", "a", ")"},
        {"{a: ", "1", "}"}, {"a ? 1 : ", "2", ""}, {"a orelse ", "b", ""}, {"func() { let y = ", "a", " }"},
        {"a + ", "a", ""}, {"a and ", "a", ""}, {"a.", "a", ""}, {"a().", "a", ""}, {"a is s32 and ", "a", ""}]
    const Blocks: [?] const Shape = [
        {"struct A { ", "a: s32", " }"}, {"namespace A { ", "", " }"}, {"namespace A.", "A { }\n", ""},
        {"func f() { ", "", " }"}, {"func f(x: #fwd V) { ", "", " }"}, {"#static if A { ", "", " }"}]
    const Statements: [?] const Shape = [
        {"scope { ", "", " }"}, {"if a { ", "", " }"}, {"for _ in 1 { ", "", " }"}, {"while a { ", "", " }"},
        {"switch a { case 1: ", "", " }"}, {"catch { ", "", " }"}, {"defer { ", "", " }"}, {"if a { } else ", "{ }", ""}]
    runWithStack(512 * 1024, func(thread)
    {
        discard thread

        func check(text: string)
        {
            let source = SourceFile.fromText("test.swg", text)
            var unit: SyntaxUnit
            unit.parse(ref source)
            Swag.require(unit.diagnostics.errorCount <= 1, text[0 until Math.min(text.count, 60)])
            let options = Formatting.Options{}
            var formatter: Formatting.Formatter
            discard formatter.format(ref source, ref options)
        }

        for count in Counts
        {
            for shape in Nested
            {
                check(String.join("func f() { let x = ", textOf(shape, count).toString(), " }"))
            }

            for shape in Blocks
            {
                check(textOf(shape, count))
            }

            for shape in Statements
            {
                check(String.join("func f() { ", textOf(shape, count).toString(), " }"))
            }
        }
    })
}

// The semantic pass promises the same with 8 MiB. What the parser accepts and the limits of the pass refuse is in these.
#test
{
    const Bodies: [?] const Shape = [
        {"a + ", "a", ""}, {"g(", "a", ")"}, {"cast(s32, ", "a", ")"}, {"(a + ", "a", ")"}, {"a == 1 ? 1 : ", "2", ""},
        {"s.", "v", ""}, {"s.f().", "v", ""}, {"s.f()", ".v", ".f()"}, {"a", "", "[0]"}, {"g", "", "()"}, {"cast(s32, a == 1 and ", "true", ")"}]
    runWithStack(8 * 1024 * 1024, func(thread)
    {
        discard thread

        func check(text: string)
        {
            let file = SourceFile.fromText("test.swg", text)
            var unit: SyntaxUnit
            unit.parse(ref file)
            if not unit.diagnostics.hasErrors()
            {
                discard lowerSources([LoweringSource{ref file, ref unit}])
            }
        }

        const Declared = "struct S { v: s32 }\nimpl S { mtd const f()->S => {.v} }\nfunc g(a: s32)->s32 => a\nfunc h(s: S, a: s32)->s32 => "
        for count in Counts
        {
            for shape in Bodies
            {
                check(String.join(Declared, textOf(shape, count).toString()))
            }

            check(String.join(Declared, "s", repeated(".f()", count).toString(), ".v"))
            check(String.join("func h(a: bool)->bool => ", repeated("a and ", count).toString(), "a"))
            check(String.join("func h(a: bool)->bool => ", repeated("a or ", count).toString(), "a"))
            var chain: String
            for i in count
            {
                chain.appendFormat("func fn%_() => fn%_()\n", i, i + 1)
            }

            chain.appendFormat("func fn%_() => 1\n", count)
            check(chain)
        }
    })
}
