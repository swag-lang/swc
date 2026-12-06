#global if #command == Swag.CompilerCommand.Test
#global private

using Core, StaticApi

#[Swag.Sanity(.Lifecycle, true)]
func depUafConsumerNoWriteThenRelease(node: *DepUafNode)
{
    depUafNoWriteCarrier(node)
    depUafInferredReleaseProjected(node)
}

#[Swag.Sanity(.Lifecycle, true)]
func depUafConsumerWriteDataThenReleaseOther(node: *DepUafNode)
{
    depUafWriteDataCarrier(node)
    depUafInferredReleaseOther(node)
}

#[Swag.Sanity(.Lifecycle, true)]
func depUafConsumerWrappedWriteDataThenReleaseOther(node: *DepUafNode)
{
    depUafWriteDataThenReleaseOther(node)
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    node.other   = cast(*s32, Memory.alloc(#sizeof(s32)))
    let oldData  = node.data
    let oldOther = node.other
    depUafConsumerWrappedWriteDataThenReleaseOther(node)
    let dataValue = deref oldData
    discard dataValue
    let otherValue = deref node.other     // swc-expected-error {{sanity_err_use_after_free}}
    discard otherValue
    let oldOtherValue = deref oldOther     // swc-expected-error {{sanity_err_use_after_free}}
    discard oldOtherValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    node.other   = cast(*s32, Memory.alloc(#sizeof(s32)))
    let oldData = node.data
    depUafConsumerNoWriteThenRelease(node)
    let value = deref node.data     // swc-expected-error {{sanity_err_use_after_free}}
    discard value
    let oldValue = deref oldData     // swc-expected-error {{sanity_err_use_after_free}}
    discard oldValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    node.other   = cast(*s32, Memory.alloc(#sizeof(s32)))
    let oldData  = node.data
    let oldOther = node.other
    depUafConsumerWriteDataThenReleaseOther(node)
    let dataValue = deref oldData
    discard dataValue
    let otherValue = deref node.other     // swc-expected-error {{sanity_err_use_after_free}}
    discard otherValue
    let oldOtherValue = deref oldOther     // swc-expected-error {{sanity_err_use_after_free}}
    discard oldOtherValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    depUafReleaseField(node)
    let pointer = node.data
    let value   = deref pointer     // swc-expected-error {{sanity_err_use_after_free}}
    discard value
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    let oldData = node.data
    depUafInferredReleaseProjected(node)
    let value = deref node.data     // swc-expected-error {{sanity_err_use_after_free}}
    discard value
    let oldValue = deref oldData     // swc-expected-error {{sanity_err_use_after_free}}
    discard oldValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let left  = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    let right = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    left.padding  = 0
    right.padding = 0
    left.data     = cast(*s32, Memory.alloc(#sizeof(s32)))
    right.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    depUafInferredReadFirstThenReleaseSecond(left, right)
    let leftValue = deref left.data
    discard leftValue
    let rightValue = deref right.data     // swc-expected-error {{sanity_err_use_after_free}}
    discard rightValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    let oldData = node.data
    depUafInferredReadThenReleaseProjectedWrapper(node)
    let value = deref node.data     // swc-expected-error {{sanity_err_use_after_free}}
    discard value
    let oldValue = deref oldData     // swc-expected-error {{sanity_err_use_after_free}}
    discard oldValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    let oldData = node.data
    depUafInferredReadThenReleaseProjected(node)
    let value = deref node.data     // swc-expected-error {{sanity_err_use_after_free}}
    discard value
    let oldValue = deref oldData     // swc-expected-error {{sanity_err_use_after_free}}
    discard oldValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    let original = node.data
    depUafInferredRefillThenRelease(node)
    let originalValue = deref original
    discard originalValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    let original = node.data
    depUafInferredRefillThenReleaseWrapper(node)
    let originalValue = deref original
    discard originalValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    let oldData = node.data
    depUafInferredReleaseProjectedAliasChain(node)
    let value = deref node.data     // swc-expected-error {{sanity_err_use_after_free}}
    discard value
    let oldValue = deref oldData     // swc-expected-error {{sanity_err_use_after_free}}
    discard oldValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    let oldData = node.data
    depUafInferredReleaseProjectedAlias(node)
    let value = deref node.data     // swc-expected-error {{sanity_err_use_after_free}}
    discard value
    let oldValue = deref oldData     // swc-expected-error {{sanity_err_use_after_free}}
    discard oldValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    let oldData = node.data
    depUafInferredReleaseProjectedWrapper(node)
    let value = deref node.data     // swc-expected-error {{sanity_err_use_after_free}}
    discard value
    let oldValue = deref oldData     // swc-expected-error {{sanity_err_use_after_free}}
    discard oldValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    let oldData = node.data
    depUafInferredReplaceWrapper(node)
    let value = deref node.data
    discard value
    let oldValue = deref oldData     // swc-expected-error {{sanity_err_use_after_free}}
    discard oldValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    let oldData = node.data
    depUafInferredReplaceWrapper2(node)
    let value = deref node.data
    discard value
    let oldValue = deref oldData     // swc-expected-error {{sanity_err_use_after_free}}
    discard oldValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    depUafInferredReleaseWrapper(node)
    let value = deref node.data     // swc-expected-error {{sanity_err_use_after_free}}
    discard value
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let left  = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    let right = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    left.padding  = 0
    left.data     = cast(*s32, Memory.alloc(#sizeof(s32)))
    right.padding = 0
    right.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    depUafInferredReleaseSecond(left, right)
    let leftValue = deref left.data
    discard leftValue
    let rightValue = deref right.data     // swc-expected-error {{sanity_err_use_after_free}}
    discard rightValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    node.other   = cast(*s32, Memory.alloc(#sizeof(s32)))
    let oldOther = node.other
    depUafInferredReleaseOther(node)
    let dataValue = deref node.data
    discard dataValue
    let otherValue = deref node.other     // swc-expected-error {{sanity_err_use_after_free}}
    discard otherValue
    let oldOtherValue = deref oldOther     // swc-expected-error {{sanity_err_use_after_free}}
    discard oldOtherValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let left  = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    let right = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    left.padding  = 0
    left.data     = cast(*s32, Memory.alloc(#sizeof(s32)))
    right.padding = 0
    right.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    depUafInferredReleaseProjectedSecond(left, right)
    let leftValue = deref left.data
    discard leftValue
    let rightValue = deref right.data     // swc-expected-error {{sanity_err_use_after_free}}
    discard rightValue
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    depUafInferredReleaseWrapper2(node)
    let value = deref node.data     // swc-expected-error {{sanity_err_use_after_free}}
    discard value
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    depUafInferredAliasReleaseField(node)
    let value = deref node.data     // swc-expected-error {{sanity_err_use_after_free}}
    discard value
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    depUafInferredReplaceField(node)
    let value = deref node.data
    discard value
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    depUafInferredReleaseThenCallback(node, ref depUafRefillField)
    let value = deref node.data
    discard value
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    depUafInferredReleaseThenRefill(node)
    let value = deref node.data
    discard value
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    depUafInferredReleaseField(node)
    let value = deref node.data     // swc-expected-error {{sanity_err_use_after_free}}
    discard value
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    node.other   = cast(*s32, Memory.alloc(#sizeof(s32)))
    depUafReleaseField(node)
    let value = deref node.other
    discard value
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    var pointer = cast(*s32, Memory.alloc(#sizeof(s32)))
    let copy    = pointer
    depUafReleaseIndirect(ref pointer)
    let value = deref copy     // swc-expected-error {{sanity_err_use_after_free}}
    discard value
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    let pointer = node.data
    depUafReleaseField(node)
    let value = deref pointer     // swc-expected-error {{sanity_err_use_after_free}}
    discard value
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    depUafReplaceField(node)
    let pointer = node.data
    let value   = deref pointer
    discard value
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let node = cast(*DepUafNode, Memory.alloc(#sizeof(DepUafNode)))
    node.padding = 0
    node.data    = cast(*s32, Memory.alloc(#sizeof(s32)))
    let pointer = node.data
    depUafReplaceField(node)
    let value = deref pointer     // swc-expected-error {{sanity_err_use_after_free}}
    discard value
}
