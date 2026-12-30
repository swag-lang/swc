#global private

struct Record
{
    value: s32
}

func dynamicItem(value, item: s32)->bool => value in (1, item)        // swc-expected-error {{sema_err_membership_item_not_const}}
func dynamicRange(value, end: s32)->bool => value in (1 until end)  // swc-expected-error {{sema_err_membership_item_not_const}}
func reversedRange(value: s32)->bool => value in (3 to 2)            // swc-expected-error {{sema_err_range_invalid_bounds}}
func record(value: Record)->bool => value in ({1})                  // swc-expected-error {{sema_err_membership_subject}}
