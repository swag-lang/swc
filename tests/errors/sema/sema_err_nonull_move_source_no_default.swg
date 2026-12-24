#global private

struct NonNullMoveSourceItem
{
    value: s32
}

struct NonNullMoveSourceOwner
{
    required: *NonNullMoveSourceItem
}

impl NonNullMoveSourceOwner
{
    mtd opDrop() {}
}

func consumeNonNullMoveSource(value: NonNullMoveSourceOwner) { discard value }

func forwardNonNullMoveSource(value: #fwd NonNullMoveSourceOwner)
{
    var target = NonNullMoveSourceOwner{required: value.required}
    target = #fwd value     // swc-expected-error {{sema_err_move_source_no_default}}
}

func returnNonNullMoveSource(value: #move NonNullMoveSourceOwner)->NonNullMoveSourceOwner
{
    return #move value     // swc-expected-error {{sema_err_move_source_no_default}}
}

func returnForwardedNonNullMoveSource(value: #fwd NonNullMoveSourceOwner)->NonNullMoveSourceOwner =>
    (#fwd value)     // swc-expected-error {{sema_err_move_source_no_default}}

struct NonNullMoveSourceHolder
{
    item: NonNullMoveSourceOwner
}

impl NonNullMoveSourceHolder
{
    mtd takeItem()->NonNullMoveSourceOwner =>
        #move .item     // swc-expected-error {{sema_err_move_source_no_default}}
}

func returnNonNullMoveSourceField(source: *NonNullMoveSourceHolder)->NonNullMoveSourceOwner
{
    return #move source.item     // swc-expected-error {{sema_err_move_source_no_default}}
}

func returnNonNullMoveSourcePointee(source: *NonNullMoveSourceOwner)->NonNullMoveSourceOwner
{
    return (#move deref source)     // swc-expected-error {{sema_err_move_source_no_default}}
}

func returnNonNullMoveSourceElement(source: [..] NonNullMoveSourceOwner)->NonNullMoveSourceOwner
{
    return #move source[0]     // swc-expected-error {{sema_err_move_source_no_default}}
}

struct NonNullStaticOwner
{
    required: [*] const u8
}

impl NonNullStaticOwner
{
    mtd opDrop() {}
}

var globalOwner = NonNullStaticOwner{required: "owner".buffer}

func returnNonNullMoveSourceGlobal()->NonNullStaticOwner
{
    return #move globalOwner     // swc-expected-error {{sema_err_move_source_no_default}}
}

func returnLocalNonNullMoveSource(required: *NonNullMoveSourceItem)->NonNullMoveSourceOwner
{
    var value = NonNullMoveSourceOwner{required}
    return #move value
}

#test
{
    var item   = NonNullMoveSourceItem{value: 1}
    var source = NonNullMoveSourceOwner{required: ref item}
    var target = NonNullMoveSourceOwner{required: ref item}
    target = #move source     // swc-expected-error {{sema_err_move_source_no_default}}
}

#test
{
    var item   = NonNullMoveSourceItem{value: 1}
    var source = NonNullMoveSourceOwner{required: ref item}
    var target = #move source     // swc-expected-error {{sema_err_move_source_no_default}}
}

#test
{
    var item   = NonNullMoveSourceItem{value: 1}
    var source = NonNullMoveSourceOwner{required: ref item}
    consumeNonNullMoveSource(#move source)     // swc-expected-error {{sema_err_move_source_no_default}}
}
