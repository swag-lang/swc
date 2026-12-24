#global private

struct Box!{T}
{
    value: T
}

struct Buffer!{T, N: s32}
{
    values: [N] T
}

struct WrapperImplicit!{T}
{
    item: Box
}

struct DoubleBufferImplicit!{T, N: s32}
{
    first:  Buffer
    second: Buffer
}

struct RenamedDoubleBufferImplicit!{U, M: s32}
{
    first:  Buffer
    second: Buffer
}

struct ReorderedRenamedDoubleBufferImplicit!{M: s32, U}
{
    first:  Buffer
    second: Buffer
}

struct RenamedWrapperImplicit!{U, M: s32}
{
    item: Box
}

struct PrefixDefaultBuffer!{N: s32 = 2, T}
{
    values: [N] T
}

struct PrefixDefaultHolderImplicit!{U}
{
    item: PrefixDefaultBuffer
}

struct MiddleDefaultBox!{T, U = string, V}
{
    first:  T
    second: U
    third:  V
}

struct MiddleDefaultHolderImplicit!{A, B}
{
    item: MiddleDefaultBox
}

struct NestedMiddleDefaultHolderImplicit!{A, B}
{
    inner: MiddleDefaultHolderImplicit
}

struct TwinImplicitBox!{T, U = T}
{
    first:  T
    second: U
}

struct TwinImplicitHolder!{A}
{
    item: TwinImplicitBox
}

struct TrailingValueDefaultBuffer!{T, N: s32, M: s32 = N}
{
    values: [M] T
}

struct TrailingValueDefaultHolder!{A, B: s32}
{
    item: TrailingValueDefaultBuffer
}

struct SplitValueDefaultBuffer!{N: s32 = 2, T, M: s32 = N}
{
    values: [M] T
}

struct SplitValueDefaultHolder!{A}
{
    item: SplitValueDefaultBuffer
}

struct MethodBufferContext!{U, M: s32} {}

struct PartialMiddleDefaultHolder!{A, B}
{
    item: MiddleDefaultBox!{A}
}

struct PartialTrailingValueDefaultHolder!{A, B: s32}
{
    item: TrailingValueDefaultBuffer!{A}
}

struct PartialBufferHolder!{A, B: s32}
{
    item: Buffer!{A}
}

struct ExplicitPrefixValueHolder!{A}
{
    item: PrefixDefaultBuffer!{3}
}

struct ExplicitSplitValueHolder!{A}
{
    item: SplitValueDefaultBuffer!{3}
}

struct PartialTailOnlyHolder!{A, B}
{
    item: MiddleDefaultBox!{A, f64}
}

struct ComposedTypeDefaultBox!{T, U = Box!{T}}
{
    value: U
}

struct ComposedTypeDefaultHolder!{A}
{
    item: ComposedTypeDefaultBox
}

struct SizeofDefaultBuffer!{T, N: s32 = #sizeof(T)}
{
    values: [N] u8
}

struct SizeofDefaultHolder!{A}
{
    item: SizeofDefaultBuffer
}

struct AnonymousStructFieldHolder!{T}
{
    inner: struct
    {
        item: Box
    }
}

struct AnonymousStructBufferHolder!{T, N: s32}
{
    inner: struct
    {
        item: Buffer
    }
}

struct AnonymousUnionFieldHolder!{T}
{
    inner: union
    {
        item: Box
        alt:  Box
    }
}

impl MethodBufferContext
{
    func makeWithDistinctName!{X}(const me)->Buffer
    {
        var data: Buffer
        return data
    }

    mtd const localStructInferenceWorks()->bool
    {
        struct Local
        {
            item: Buffer
        }

        let data: Local
        return #typeof(data.item.values) == #type [M] U
    }

    mtd const defaultCount(value: s32 = M)->s32      => value
    mtd const defaultTyped(value: U = cast(U, M))->U => value
}

func semaTest001()
{
    var wrapped:                           WrapperImplicit!{u16}
    var doubled:                           DoubleBufferImplicit!{u8, 4}
    var renamed:                           RenamedDoubleBufferImplicit!{u16, 3}
    var reordered:                         ReorderedRenamedDoubleBufferImplicit!{5, u32}
    var renamedWrapper:                    RenamedWrapperImplicit!{bool, 7}
    var prefixDefaultHolder:               PrefixDefaultHolderImplicit!{u8}
    var middleDefaultHolder:               MiddleDefaultHolderImplicit!{u16, f32}
    var nestedMiddleDefaultHolder:         NestedMiddleDefaultHolderImplicit!{u16, f32}
    var twinImplicitHolder:                TwinImplicitHolder!{s64}
    var trailingValueDefaultHolder:        TrailingValueDefaultHolder!{u16, 6}
    var splitValueDefaultHolder:           SplitValueDefaultHolder!{u32}
    let methodBufferContext:               MethodBufferContext!{u16, 9}
    let distinctMethodBuffer = methodBufferContext.makeWithDistinctName!{f32}()
    var partialMiddleDefaultHolder:        PartialMiddleDefaultHolder!{u32, f64}
    var partialTrailingValueDefaultHolder: PartialTrailingValueDefaultHolder!{u16, 8}
    var partialBufferHolder:               PartialBufferHolder!{bool, 5}
    var explicitPrefixValueHolder:         ExplicitPrefixValueHolder!{u8}
    var explicitSplitValueHolder:          ExplicitSplitValueHolder!{u16}
    var partialTailOnlyHolder:             PartialTailOnlyHolder!{bool, f32}
    var composedTypeDefaultHolder:         ComposedTypeDefaultHolder!{s16}
    var sizeofDefaultHolder:               SizeofDefaultHolder!{u64}
    var anonymousStructFieldHolder:        AnonymousStructFieldHolder!{bool}
    var anonymousStructBufferHolder:       AnonymousStructBufferHolder!{u8, 4}
    var anonymousUnionFieldHolder:         AnonymousUnionFieldHolder!{s32}

    #assert(#typeof(wrapped.item.value) == u16)
    #assert(#typeof(doubled.first.values) == #type [4] u8)
    #assert(#typeof(doubled.second.values) == #type [4] u8)
    #assert(#typeof(renamed.first.values) == #type [3] u16)
    #assert(#typeof(renamed.second.values) == #type [3] u16)
    #assert(#typeof(reordered.first.values) == #type [5] u32)
    #assert(#typeof(reordered.second.values) == #type [5] u32)
    #assert(#typeof(renamedWrapper.item.value) == bool)
    #assert(#typeof(prefixDefaultHolder.item.values) == #type [2] u8)
    #assert(#typeof(middleDefaultHolder.item.first) == u16)
    #assert(#typeof(middleDefaultHolder.item.second) == string)
    #assert(#typeof(middleDefaultHolder.item.third) == f32)
    #assert(#typeof(nestedMiddleDefaultHolder.inner.item.first) == u16)
    #assert(#typeof(nestedMiddleDefaultHolder.inner.item.second) == string)
    #assert(#typeof(nestedMiddleDefaultHolder.inner.item.third) == f32)
    #assert(#typeof(twinImplicitHolder.item.first) == s64)
    #assert(#typeof(twinImplicitHolder.item.second) == s64)
    #assert(#typeof(trailingValueDefaultHolder.item.values) == #type [6] u16)
    #assert(#typeof(splitValueDefaultHolder.item.values) == #type [2] u32)
    #assert(#typeof(distinctMethodBuffer.values) == #type [9] u16)
    #assert(#typeof(partialMiddleDefaultHolder.item.first) == u32)
    #assert(#typeof(partialMiddleDefaultHolder.item.second) == string)
    #assert(#typeof(partialMiddleDefaultHolder.item.third) == f64)
    #assert(#typeof(partialTrailingValueDefaultHolder.item.values) == #type [8] u16)
    #assert(#typeof(partialBufferHolder.item.values) == #type [5] bool)
    #assert(#typeof(explicitPrefixValueHolder.item.values) == #type [3] u8)
    #assert(#typeof(explicitSplitValueHolder.item.values) == #type [3] u16)
    #assert(#typeof(partialTailOnlyHolder.item.first) == bool)
    #assert(#typeof(partialTailOnlyHolder.item.second) == f64)
    #assert(#typeof(partialTailOnlyHolder.item.third) == f32)
    #assert(#typeof(composedTypeDefaultHolder.item.value) == Box!{s16})
    #assert(#typeof(composedTypeDefaultHolder.item.value.value) == s16)
    #assert(#typeof(sizeofDefaultHolder.item.values) == #type [8] u8)
    #assert(#typeof(anonymousStructFieldHolder.inner.item.value) == bool)
    #assert(#typeof(anonymousStructBufferHolder.inner.item.values) == #type [4] u8)
    #assert(#typeof(anonymousUnionFieldHolder.inner.item.value) == s32)
    #assert(methodBufferContext.localStructInferenceWorks())
    #assert(methodBufferContext.defaultCount() == 9)
    #assert(#typeof(methodBufferContext.defaultTyped()) == u16)
    #assert(methodBufferContext.defaultTyped() == 9_u16)
}
