#global private

using Core

// The audit names each trusted block, and counts the rest.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", """#global #[Swag.StrictSafety]
                         union Both { count: u64; other: *Node }
                         struct Node
                         {
                             #[Swag.Up] parent: maybe *Node
                             #[Swag.View] public { first, second: string }
                             next:   maybe *Node
                             bytes:  [*] const u8
                             name:   string
                             pair:   struct { left: *Node; right: u32 }
                         }
                         impl Node { mtd clear() where ends .next where never allocates { .next = null } }
                         """)
    work.add("b.swg", """#[Swag.Trusted("Nothing else has it")]
                         func one(node: *u8) { discard node }
                         func two()
                         {
                             #[Trusted("Short name")] { }
                             #[Swag.Safety(.All, false)] { let local: maybe *u8 = null; discard local }
                         }
                         """)
    work.require("audit -f a.swg -f b.swg",
                 """syntax ok: 2 files
                    trusted block: b.swg:1:3: "Nothing else has it"
                    trusted block: b.swg:5:7: "Short name"
                    audit ok: 2 files, 1 strict, 2 trusted blocks, 2 clauses, 2 marked fields, 4 unmarked pointer fields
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
