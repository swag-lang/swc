#global #[Swag.StrictSafety]
#global private

using Core

// The audit names each trusted block and each function that is dangerous to call, and counts the rest.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", """
        #global #[Swag.StrictSafety]
        union Both { count: u64, other: *Node }
        struct Node
        {
            #[Swag.Up] parent: maybe *Node
            #[Swag.View] public { first, second: string }
            next:   maybe *Node
            bytes:  [*] const u8
            name:   string
            pair:   struct { left: *Node, right: u32 }
        }
        impl Swag.IAllocator for Both { }
        impl Node { mtd clear() where ends .next where never allocates { .next = null
            opens()
            .opens()
            one(null) } }

        """)
    work.add("b.swg", """
        #[Swag.Trusted("Nothing else has it")]
        func one(node: *u8) { discard node }
        func two()
        {
            #[Trusted("Short name")] { }
            #[Swag.Safety(.All, false)] { let local: maybe *u8 = null
                discard local }
            opens()
        }
        #[Swag.NeedsTrust("The number is not written"), Swag.Inline] public func opens() {}
        struct Pool { }
        impl Swag.IAllocator for Pool { }
        impl IWriter for Pool { }

        """)
    work.require("audit -f a.swg -f b.swg",
                 """
                     syntax ok: 2 files
                     trusted block: b.swg:1:3: "Nothing else has it"
                     trusted block: b.swg:5:7: "Short name"
                     needs trust: b.swg:10:3: "The number is not written"
                     unchecked allocator: b.swg:12:1: Pool
                     audit ok: 2 files, 1 strict, 2 trusted blocks, 2 clauses, 2 marked fields, 4 unmarked pointer fields, 1 function to call only in trusted code, 2 calls by name in strict sources
                     command ok: audit 2 files
                     exit 0

                     """)
    work.add("c.swg", "func (\n")
    let text = work.run("audit -f c.swg")
    Swag.require(Utf8.contains(cast([..] const u8, text), "\ncommand error: audit c.swg, ") and
                 Utf8.endsWith(cast([..] const u8, text), "\nexit 5\n") and
                 not Utf8.contains(cast([..] const u8, text), "audit ok"),
                 text.toString())
}

// The audit counts only sources that participate on the selected target.
#test
{
    var work: DriverWorkspace
    work.add("linux.swg", "#global if #os == Swag.TargetOs.Linux\nfunc linuxSource() {}\n")
    work.add("windows.swg", """
        #global if #os == Swag.TargetOs.Windows
        #global #[Swag.StrictSafety]
        func windowsSource() {}

        """)
    work.require("audit -f linux.swg -f windows.swg --os linux",
                 """
                     syntax ok: 2 files
                     audit ok: 1 file, 0 strict, 0 trusted blocks, 0 clauses, 0 marked fields, 0 unmarked pointer fields, 0 functions to call only in trusted code, 0 calls by name in strict sources
                     command ok: audit 2 files
                     exit 0

                     """)
    work.require("audit -f linux.swg -f windows.swg --os windows",
                 """
                     syntax ok: 2 files
                     audit ok: 1 file, 1 strict, 0 trusted blocks, 0 clauses, 0 marked fields, 0 unmarked pointer fields, 0 functions to call only in trusted code, 0 calls by name in strict sources
                     command ok: audit 2 files
                     exit 0

                     """)
}

// Only global attributes of the file contribute to its strict status.
#test
{
    var work: DriverWorkspace
    work.add("qualified.swg", "#global #[Swag.NeverLocks, Swag.StrictSafety]\nfunc approved() {}\n")
    work.add("bare.swg", "#global #[StrictSafety]\nfunc approvedBare() {}\n")
    work.add("declaration.swg", "attr StrictSafety()\n#[StrictSafety] func example() {}\n")
    work.add("other.swg", "#global #[Review.StrictSafety]\nnamespace Review { attr StrictSafety() }\n")
    work.require("audit -f qualified.swg -f bare.swg -f declaration.swg -f other.swg",
                 """
                     syntax ok: 4 files
                     audit ok: 4 files, 2 strict, 0 trusted blocks, 0 clauses, 0 marked fields, 0 unmarked pointer fields, 0 functions to call only in trusted code, 0 calls by name in strict sources
                     command ok: audit 4 files
                     exit 0

                     """)
}
