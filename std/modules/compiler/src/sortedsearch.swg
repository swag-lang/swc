#global #[Swag.StrictSafety]
#global internal

// Returns how many elements of `items` the expression `isFirst` holds for, which must be its first ones. The expression
// names an element `it`.
#[Swag.Mixin]
func countFirst!{T}(items: [..] const T, isFirst: #code->bool)->u64
{
    var #uniq0 = 0_u64
    var #uniq1 = items.count
    while #uniq0 < #uniq1
    {
        let #uniq2 = (#uniq0 + #uniq1) / 2
        let it     = ref items[#uniq2]
        if #inject(isFirst)
        {
            #uniq0 = #uniq2 + 1
        }
        else
        {
            #uniq1 = #uniq2
        }
    }

    return #uniq0
}
