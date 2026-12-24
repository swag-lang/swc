#global private

namespace Qualified
{
    struct Box!{T}
    {
        value: T
    }

    struct Buffer!{T, N: u32}
    {
        values: [N] T
    }
}

namespace OtherQualified
{
    struct Box!{T}
    {
        value: T
    }
}

struct Holder!{T, N: u32}
{
    box:    Qualified.Box!{T}
    buffer: Qualified.Buffer!{T, N}
}

func read!{T}(box: *const Qualified.Box!{T})->T => box.value
func make!{T}(value: T)->Qualified.Box!{T} => {value}
func makeShadowed!{Box}(value: Box)->Qualified.Box!{Box} => {value}
func choose!{T}(box: *const Qualified.Box!{T})->u32      => 1
func choose!{T}(box: *const OtherQualified.Box!{T})->u32 => 2

#test
{
    var holder: Holder!{u32, 3}
    holder.box = make!{u32}(42)
    holder.buffer.values = [1, 2, 3]
    Swag.require(read!{u32}(ref holder.box) == 42)
    Swag.require(read(ref holder.box) == 42)
    Swag.require(make(17_u32).value == 17)
    Swag.require(makeShadowed(19_u32).value == 19)
    Swag.require(holder.buffer.values[2] == 3)
    Swag.require(choose(ref holder.box) == 1)
    var other: OtherQualified.Box!{u32} = OtherQualified.Box!{u32}{12}
    Swag.require(choose(ref other) == 2)
}
