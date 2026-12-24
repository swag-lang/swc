#global #[Swag.StrictSafety]
#global private
using Core

// What a place comes from is read to its start, however many calls lead to it.

struct Tree
{
    children: Array!{Tree}
    value:    u32
}

impl Tree
{
    mtd const last()->*const Tree
        where result from me => .children.count ? ref .children[.children.count - 1] : me
}

struct Kept
{
    #[Swag.View]
    tree: maybe *const Tree
}

public func keepsDeep(tree: *const Tree, kept: *Kept)
{
    let near   = tree.last()
    let step0  = near.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step1  = step0.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step2  = step1.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step3  = step2.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step4  = step3.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step5  = step4.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step6  = step5.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step7  = step6.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step8  = step7.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step9  = step8.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step10 = step9.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step11 = step10.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step12 = step11.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step13 = step12.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step14 = step13.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step15 = step14.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step16 = step15.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step17 = step16.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step18 = step17.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let step19 = step18.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    let far    = step19.last().last().last().last().last().last().last().last().last().last().last().last().last().last().last()
    kept.tree = far     // swc-expected-error {{strict_err_missing_clause}}
}

public func keepsNear(tree: *const Tree, kept: *Kept)
{
    kept.tree = tree.last()     // swc-expected-error {{strict_err_missing_clause}}
}

public func keepsStated(tree: *const Tree, kept: *Kept)
    where kept keeps tree
{
    kept.tree = tree.last().last()
}
