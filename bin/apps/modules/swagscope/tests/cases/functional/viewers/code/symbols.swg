#global private

using Core, Gui, Viewers, Viewers.Code

// Writes each symbol on a line, indented under the one that holds it.
func symbolTree(symbols: SourceSymbols)->String
{
    var result: #returntype
    for symbol in symbols.items
    {
        for symbol.level - 1
        {
            result += "  "
        }

        result += symbol.title
        result += "\n"
    }

    return result
}

func requireSymbols(source: string, language: SourceLanguage, expected: string, swag = false)
{
    let symbols = scanSourceSymbols(source, language, swag)
    let tree    = symbolTree(symbols)
    Swag.require(tree == expected, Format.toString("expected:\n%\nfound:\n%", expected, tree))

    // Every range stays inside its parent and starts before its name.
    for symbol, index in symbols.items
    {
        Swag.require(symbol.start <= symbol.offset and
                     symbol.offset + symbol.length <= symbol.end and
                     symbol.end <= source.count)
        Swag.require(not index or symbols.items[index - 1].start <= symbol.start)
        if symbol.parent != Swag.U64.Max
        {
            let parent = symbols.items[symbol.parent]
            Swag.require(symbol.parent < index and symbol.start >= parent.start and symbol.end <= parent.end)
        }
    }
}

// Swag declarations nest by keyword, with or without a body, and ignore function types.
#test
{
    let source = #raw"""
                     #global internal
                     #global namespace Viewers.Code
                     using Core

                     const Limit = 3
                     alias Reader = func||(string)->u64

                     #[Swag.ReflectPublic]
                     public struct Panel
                     {
                         using wnd: Wnd
                         reveal: func||(u64, u64)
                         limits: struct { first: u32, last: u32 }
                     }

                     enum Kind: u8 { Open, Closed }

                     interface IReader
                     {
                         mtd open(name: string)->bool
                         mtd close()
                     }

                     // struct Hidden {}
                     private impl IReader for Panel
                     {
                         mtd impl open(name: string)->bool => name == "{"
                         mtd const size()->{w: f32, h: f32}
                         {
                             let nested = func|name|(value: u64) { discard value }
                             func helper(a: u32)->u32 => a
                             return {1, 2}
                         }
                     }

                     func generic!{T}(value: T)->T
                         where T == s32
                     {
                         /* func hidden() { */
                         return value
                     }

                     #test
                     {
                         generic(1)
                     }
                     """
    let expected = "Reader\nPanel\nKind\nIReader\n  open()\n  close()\nimpl IReader for Panel\n  open()\n  size()\n    helper()\ngeneric()\n#test\n"
    requireSymbols(source, .PlainText, expected, swag: true)
}

// C names a function by its shape. Prototypes give way to their definition, macros and
// initializers declare nothing, and both branches of a conditional are listed.
#test
{
    let source = #raw"""
                     #include <stdio.h>
                     #define LIMIT 10
                     #define max_of(a, b) \
                         ((a) > (b) ? (a) : (b))
                     #define wrap(x) do { \
                         x; \
                     } while (0)

                     MODULE_LICENSE("GPL");
                     static int local(int value);
                     extern const char *shared(void);
                     static int (*handler)(int);
                     static struct option options[] = { { "a", 1 }, { "}", 2 } };

                     typedef unsigned long word_t;
                     typedef int (*callback_t)(int, void *);
                     typedef struct {
                         int x;
                         union { int a; float b; } u;
                     } point_t;

                     struct node { struct node *next; };
                     enum color { RED = '{', GREEN };

                     static struct node *
                     find_node(struct node *first, int (*match)(int))
                     {
                         if (first) { return first; }
                         return NULL;
                     }

                     #ifdef WIDE
                     int measure(long value) {
                     #else
                     int measure(int value) {
                     #endif
                         return local(value);
                     }

                     SEC("probe") int trace(void *context) __acquires(lock)
                     {
                         return 0;
                     }

                     static int local(int value) { return value; }
                     int main() { return 0; }
                     """
    let expected = "max_of()\nwrap()\nshared()\nword_t\ncallback_t\npoint_t\nnode\ncolor\nfind_node()\nmeasure()\nmeasure()\ntrace()\nlocal()\nmain()\n"
    requireSymbols(source, .C, expected)
}

// C++ adds namespaces, members, qualified names, operators, templates and member initializers.
#test
{
    let source = #raw"""
                     #pragma region Shapes
                     namespace geo::shapes {
                     template <typename T, int (*F)(int)>
                     class EXPORT_API Circle final : public Shape<T> {
                     public:
                         explicit Circle(double radius) : radius_{radius}, scale_(1'000) {}
                         ~Circle();
                         Circle(const Circle&) = delete;
                         virtual double area() const = 0;
                         bool operator==(const Circle& other) const { return true; }
                         void operator()(int x) const;
                         std::function<void(int)> notify;
                     private:
                         double radius_{0};
                         struct Cache { int hits; };
                     };
                     enum class Mode : int { Fast, Slow };
                     using Table = std::map<int, int>;
                     }

                     namespace {
                     int counter = compute(3);
                     }

                     extern "C" {
                     int exported(int);
                     }

                     namespace std EXPORT_AS(default)
                     {
                     class ALIGNED_TO(8) vector : public base { int size() const; };
                     }

                     template <> geo::shapes::Circle<int>::~Circle() {}
                     auto Widget::name() const -> std::string { return R"(})"; }
                     TEST(Circle, HasArea) { auto f = [](int x) { return x; }; }
                     """
    let expected = "Shapes\ngeo::shapes\n  Circle\n    Circle()\n    ~Circle()\n    Circle()\n    area()\n    operator==()\n    operator()()\n    Cache\n  Mode\n  Table\nexported()\nstd\n  vector\n    size()\ngeo::shapes::Circle<int>::~Circle()\nWidget::name()\nTEST(Circle, HasArea)\n"
    requireSymbols(source, .Cpp, expected)
}

// A header that holds C++ is read as C, and still lists its classes.
#test
{
    let source = "namespace station {\nclass Probe {\npublic:\n    static const int limit = 1'000;\n    int level() const;\n};\n}\n"
    requireSymbols(source, .C, "station\n  Probe\n    level()\n")
}

// C# lists properties and expression bodies, and a namespace without braces holds the file.
#test
{
    let source = #raw"""
                     using System;
                     namespace Field.Station;

                     [Serializable, Obsolete("{")]
                     public sealed class Probe<T> : Base, IProbe where T : class
                     {
                         #region State
                         private readonly List<int> _values = new() { 1, 2 };
                         public string Name { get; set; } = "x";
                         public int Count => _values.Count;
                         #endregion

                         public Probe(string name) : base(name) { }
                         [Test] public override Task<T> ReadAsync<U>(U key) where U : struct { return null; }
                         public int Twice(int x) => x * 2;
                         public static Probe<T> operator +(Probe<T> a, Probe<T> b) { return a; }
                     }

                     public record Reading(double Level, string Site);
                     public interface IProbe { void Close(); }
                     """
    let expected = "Field.Station\n  Probe\n    State\n    Name\n    Count\n    Probe()\n    ReadAsync()\n    Twice()\n    operator +()\n  Reading\n  IProbe\n    Close()\n"
    requireSymbols(source, .CSharp, expected)
}

#test
{
    let source = #raw"""
                     package field.station;

                     @Generated(value = "class Hidden {")
                     public class Station<T extends Comparable<T>> extends Base implements Closeable {
                         private final Map<String, Integer> levels = new HashMap<>() {{ put("a", 1); }};
                         static { load(); }

                         public Station(int id) { super(id); }

                         @Override
                         @SuppressWarnings({"unchecked"})
                         public <R> List<R> read(Function<T, R> mapper) throws IOException {
                             Runnable task = () -> { run(); };
                             return new ArrayList<>();
                         }

                         abstract int level();

                         enum State { OPEN(1), CLOSED(2) { int id() { return 2; } }; State(int id) {} }
                         @interface Marker { String value() default ""; }
                     }
                     record Reading(double level) {}
                     """
    let expected = "Station\n  Station()\n  read()\n  level()\n  State\n    State()\n  Marker\n    value()\nReading\n"
    requireSymbols(source, .Java, expected)
}

// JavaScript works without semicolons, and quotes or braces in a pattern stay in the pattern.
#test
{
    let source = #raw"""
                     import { read } from "./read"
                     export default class Panel extends View {
                       #count = 0
                       static limit = 3
                       constructor(host) { super(host) }
                       get size() { return this.#count }
                       async *items() { yield 1 }
                       #reset() { this.#count = 0 }
                       onPress = (event) => {
                         if (event) { this.#reset() }
                       }
                     }

                     const quote = /["'{]/g
                     const ratio = total / count
                     export const load = async (name) => {
                       function inner() { return `${name} {` }
                       return inner()
                     }
                     const twice = x => x * 2
                     const values = [1, 2].map(x => { return x })
                     export async function* stream(source) {}
                     describe("panel", () => {
                       function setup() {}
                     })
                     """
    let expected = "Panel\n  constructor()\n  size()\n  items()\n  #reset()\n  onPress()\nload()\n  inner()\ntwice()\nstream()\nsetup()\n"
    requireSymbols(source, .JavaScript, expected)
}

#test
{
    let source = #raw"""
                     export interface Reader<T> {
                       name: string;
                       open(path: string): Promise<T>;
                     }
                     export type Handler = (event: { id: number }) => void;
                     declare module "station" { export function boot(): void; }
                     namespace Tools {
                       export const enum Mode { Fast, Slow }
                     }
                     @Component({ selector: "x" })
                     abstract class Base<T extends { id: string }> implements Reader<T> {
                       private cache: Map<string, T> = new Map();
                       abstract load(): void;
                       parse(text: string): { id: string } | null { return null; }
                     }
                     const render: Handler = (event): void => { };
                     """
    let expected = "Reader\n  open()\nHandler\n\"station\"\n  boot()\nTools\n  Mode\nBase\n  load()\n  parse()\nrender()\n"
    requireSymbols(source, .TypeScript, expected)
}

#test
{
    let source = #raw"""
                     package station

                     type Reader interface {
                     	Read(p []byte) (n int, err error)
                     	io.Closer
                     }

                     type (
                     	Level float64
                     	Probe struct {
                     		mu    sync.Mutex
                     		read  func(int) error
                     	}
                     )

                     func (p *Probe) Read(b []byte) (int, error) {
                     	go func() { p.close() }()
                     	return 0, nil
                     }

                     func (s Stack[T]) Any() interface{} {
                     	return nil
                     }

                     func Map[T any](values []T) []struct{} { return nil }
                     """
    let expected = "Reader\n  Read()\nLevel\nProbe\nProbe.Read()\nStack.Any()\nMap()\n"
    requireSymbols(source, .Go, expected)
}

#test
{
    let source = #raw"""
                     use std::{fmt, io};

                     #[derive(Debug)]
                     pub struct Probe<'a, T> { name: &'a str, value: T }
                     pub(crate) struct Marker;
                     pub enum State { Open { id: u32 }, Closed }

                     impl<'a, T> fmt::Display for Probe<'a, T>
                     where
                         T: fmt::Debug,
                     {
                         fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                             let brace = '{';
                             write!(f, r#"}"{}"#, self.name)
                         }
                     }

                     pub trait Reader { type Item; fn read(&mut self) -> Option<Self::Item>; }
                     macro_rules! probe { ($x:expr) => { $x }; }
                     mod tests { pub const unsafe extern "C" fn check() {} }
                     """
    let expected = "Probe\nMarker\nState\nimpl<'a, T> fmt::Display for Probe<'a, T>\n  fmt()\nReader\n  Item\n  read()\nprobe!\ntests\n  check()\n"
    requireSymbols(source, .Rust, expected)
}

// Python ends a declaration with the first line indented less, outside brackets and strings.
#test
{
    let source = #raw"""
                     import os

                     @decorated(
                         1)
                     class Station(Base):
                         '''
                     def hidden(): pass
                         '''
                         limit = 3

                         async def read(self,
                     other=1):
                             def inner(): return 1
                             return inner()

                         @property
                         def name(self): return "class"

                     def main():
                         total = 1 + \
                     2
                         return total
                     """
    requireSymbols(source, .Python, "Station\n  read()\n    inner()\n  name()\nmain()\n")
}

// A missing or an extra brace costs the damaged declaration its exact end, not its neighbours.
#test
{
    let missing = "int first(void)\n{\n    if (ready) {\n        run();\n}\n\nint second(void)\n{\n    return 1;\n\nint third(void)\n{\n    return 1;\n}\n"
    requireSymbols(missing, .C, "first()\nsecond()\nthird()\n")

    let extra = "struct a { int x; } }\n}\nint after(void) { return 0; }\n"
    requireSymbols(extra, .C, "a\nafter()\n")

    let paren = "func first(\nfunc second()\n{\n}\nstruct Third\n{\n    x: u32\n}\n"
    requireSymbols(paren, .PlainText, "second()\nThird\n", swag: true)

    let python = "def first(a, (b:\n    pass\n\ndef second():\n    pass\n"
    requireSymbols(python, .Python, "first()\nsecond()\n")
    requireSymbols("", .Cpp, "")
    requireSymbols("}}}}((((", .Cpp, "")
}

// Offsets count the bytes of the file, whatever its encoding, its mark and its line endings.
#test
{
    let source = "// é\r\nint first() { return 1; }\r\nint second() { return 2; }\r\n"
    for encoding in [Text.Encoding.Utf8, .Utf16Le, .Windows1252]
    {
        let fileName = Gui.Testing.tempFilePath("scope-symbols-", ".cpp")
        defer discard catch File.delete(fileName)
        let mark = encoding != .Windows1252
        discard expect File.writeAllText(fileName, source, encoding, includeBom: mark)
        let start   = mark ? Text.bomLength(encoding) : 0
        let symbols = expect loadSourceSymbols(fileName, .Cpp, false, encoding, start)
        let decoded = Utf8.indexOf(source, "second")
        Swag.require(symbols.items.count == 2 and not symbols.partial)
        Swag.require(symbols.items[1].offset == start + Viewer.sourceByteCount(source[until decoded], encoding))
        Swag.require(symbols.items[1].length == Viewer.sourceByteCount("second", encoding))
    }
}

// The scan stops at its symbol limit and says so.
#test
{
    var source: String
    for index in SymbolLimit + 10
    {
        source += Format.toString("void f%() {}\n", index)
    }

    let symbols = scanSourceSymbols(source, .C)
    Swag.require(symbols.partial and symbols.items.count == SymbolLimit)
}

// The innermost declaration holds a position, and steps go from one name to the next.
#test
{
    let source  = "struct Outer {\n    void inner() {\n    }\n};\n\nint after;\nvoid last() {}\n"
    let symbols = scanSourceSymbols(source, .Cpp)
    Swag.require(symbols.items.count == 3)
    Swag.require(symbols.path(symbols.enclosing(Utf8.indexOf(source, "inner"))) == "Outer › inner()")
    Swag.require(symbols.enclosing(Utf8.indexOf(source, "};")) == 0)
    Swag.require(symbols.enclosing(Utf8.indexOf(source, "after")) == Swag.U64.Max)
    Swag.require(symbols.path(Swag.U64.Max).isEmpty())

    let inner = symbols.items[1]
    Swag.require(symbols.next(inner.offset) == 2 and symbols.next(symbols.items[2].offset) == Swag.U64.Max)
    Swag.require(symbols.previous(inner.offset + inner.length) == 0 and symbols.previous(0) == Swag.U64.Max)
}

// Lets the outline list the headings its first step left.
func completeOutlineRows(host: *Testing.HeadlessHost, outline: *DocumentOutline)
{
    while outline.rowTimer
    {
        host.fireTimer(outline.rowTimer)
    }
}

func completeSymbols(host: *Testing.HeadlessHost, view: *Code.Panel)
{
    while view.symbolLoad.started
    {
        view.symbolLoad.task.wait()
        host.pump()
    }

    // A long list of symbols reaches the outline in steps.
    if let outline = view.symbolOutline
    {
        while outline.rowTimer
        {
            host.fireTimer(outline.rowTimer)
        }
    }
}

// The outline lists the symbols of the whole file, and choosing one past the resident window
// reads that part, selects its name and marks it.
#test
{
    let fileName = Testing.tempFilePath("scope-symbols-window-", ".cpp")
    defer discard catch File.delete(fileName)
    var source: String = "namespace station {\n"
    for index in 12_000
    {
        source += Format.toString("int probe%(int value)\n{\n    return value + %;\n}\n\n", index, index)
        if index == 4_000
        {
            source += "}\n"
        }
    }

    discard expect File.writeAllText(fileName, source)
    Swag.require(source.count > 2 * Viewer.ResidentWindowSize)

    var host: Testing.HeadlessHost
    host.setup(800, 520)
    var session = openTestViewer(Code.viewerPlugin(), ref host.root, fileName)
    let view    = assume cast(*Code.Panel, session.view)
    let outline = unwrap view.symbolOutline
    completeSymbols(ref host, view)
    Swag.require(outline.rowTimer != null and outline.rows.count < SymbolLimit)
    completeOutlineRows(ref host, outline)
    Swag.require(view.symbols.partial and outline.rows.count == SymbolLimit)
    Swag.require(outline.status.isLocallyVisible() and outline.status.text() == Code.texts().ui_SymbolsPartial)
    Swag.require(outline.rows[0].level == 0 and outline.rows[1].level == 1 and outline.rows[5_000].level == 0)
    discard host.render(view)

    outline.toggle.setChecked(true)
    outline.toggle.sigCheckedChanged.call(outline.toggle)
    outline.list.selectLine(6_000)
    host.pumpPostedEvents()
    let target = view.symbols.items[6_000]
    Swag.require(target.offset > Viewer.ResidentWindowSize and view.residentStart > 0)
    Swag.require(view.editor.selectedText() == "probe5999")
    Swag.require(view.readingSymbol == 6_000 and outline.markedTarget() == target.offset)

    // The filter keeps the hierarchy of what matches, and names stay reachable from it.
    outline.setFilter("probe7999")
    completeOutlineRows(ref host, outline)
    Swag.require(outline.rows.count == 1)
    outline.setFilter("")

    // Scrolling away from the caret follows the top of the view.
    discard view.revealOffset(view.symbols.items[2_000].offset, "")
    discard host.render(view)
    view.editor.setScrollPosition({0, view.editor.scrollPosition().y + 5_000})
    discard host.render(view)
    view.followSymbols()
    Swag.require(view.readingSymbol != 6_000)
}

// The commands step over names, the reading line gives the path, and both follow the language.
#test
{
    let oldPreferences = Code.g_CodeOverrideDirectory
    let preferences    = Testing.tempFilePath("scope-symbols-preferences-", "")
    Code.g_CodeOverrideDirectory = preferences
    defer
    {
        Code.g_CodeOverrideDirectory = oldPreferences
        discard catch Directory.delete(preferences, recurse: true)
    }

    let fileName = Testing.tempFilePath("scope-symbols-commands-", ".cpp")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "// Sample\n\nstruct Outer {\n    void inner() {}\n};\n\nint last() { return 0; }\n")

    var host: Testing.HeadlessHost
    host.setup(800, 520)
    var session = openTestViewer(Code.viewerPlugin(), ref host.root, fileName)
    let view    = assume cast(*Code.Panel, session.view)
    completeSymbols(ref host, view)
    discard host.render(view)
    Swag.require(view.readingDetails() == view.languageDetails())

    for name in ["Outer", "inner", "last"]
    {
        view.sendCommandEvent("scope.code.nextSymbol")
        host.pumpPostedEvents()
        Swag.require(view.editor.selectedText() == name, name)
    }

    Swag.require(Utf8.endsWith(view.readingDetails(), "last()"))
    Swag.require(view.adjacentSymbol(1) == Swag.U64.Max)
    view.editor.setFocus()
    host.keyPress(.PageUp, .Control)
    Swag.require(view.editor.selectedText() == "inner")
    Swag.require(Utf8.endsWith(view.readingDetails(), "Outer › inner()"))

    // Another language reads the file again; one without declarations clears the outline.
    view.highlightAs(.PlainText)
    Swag.require(view.symbols.items.isEmpty() and view.readingDetails() == view.languageDetails())
    view.highlightAs(.C)
    completeSymbols(ref host, view)
    Swag.require(symbolTree(view.symbols) == "Outer\n  inner()\nlast()\n")

    // A file replaced since the scan refuses the jump instead of landing elsewhere.
    discard expect File.writeAllText(fileName, "int replaced_with_a_longer_text;\n")
    view.revealSymbol(view.symbols.items[1].offset)
    let outline = unwrap view.symbolOutline
    Swag.require(outline.failure == Code.texts().ui_SymbolsChanged)
}
