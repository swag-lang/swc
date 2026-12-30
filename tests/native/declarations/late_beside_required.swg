#global private
struct Node { value: s32 }
struct Wide { x: s32, late link: *Node, depth: u64 = Swag.U64.Max, last: string }
impl Wide { mtd bind(node: *Node) { .link = node } }
#[Swag.NoInline]
func scribble()->u64
{
    var data: [64] u64
    for i in 64_u32 { data[i] = Swag.U64.Max - i }
    var sum = 0_u64
    for i in 64 { sum ^= data[i] }
    return sum
}
#[Swag.NoInline]
func isSet()->bool
{
    var wide: Wide
    wide.x     = 1
    wide.depth = 2
    wide.last  = "end"
    return wide.link != null
}
#test { discard scribble()
    Swag.require(not isSet()) }
#test
{
    var node = Node{3}
    var wide: Wide
    wide.x     = 1
    wide.depth = 2
    wide.last  = "end"
    wide.bind(ref node)
    Swag.require(wide.link.value == 3 and wide.depth == 2)
}
#test
{
    var node = Node{3}
    var wide: Wide
    wide = {x: 1, last: "end"}
    Swag.require(wide.link == null and wide.depth == Swag.U64.Max)
    wide.link = ref node
    Swag.require(wide.link.value == 3)
}
