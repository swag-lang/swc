#global private

#[Swag.DynCast]
struct Cycle { using next: maybe *Cycle }
struct Unrelated { value: s32 }
struct CycleLeaf { value: s32 = 42 }
struct CycleHolder { using cycle: *Cycle; using leaf: CycleLeaf }

func query(target, source: typeinfo)->bool => source is target

#assert(not (Cycle is Unrelated))
#assert(CycleHolder is CycleLeaf)

#test
{
    var first:  Cycle
    var second: Cycle
    first.next  = ref second
    second.next = ref first
    let boxed: any = ref first
    Swag.require(not (boxed is Unrelated))
    Swag.require((catch cast(maybe *Cycle, boxed) orelse null) == ref first)
    Swag.require(not query(Unrelated, Cycle))
}

#test
{
    var node: Cycle
    node.next = ref node
    let boxed: any = ref node
    Swag.require(not (boxed is Unrelated))
}

#test
{
    var node: Cycle
    node.next = ref node
    var holder     = CycleHolder{cycle: ref node}
    let boxed: any = ref holder
    Swag.require((catch cast(maybe *CycleLeaf, boxed) orelse null) == ref holder.leaf)
}
