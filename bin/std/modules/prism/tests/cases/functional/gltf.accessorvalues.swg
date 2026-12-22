#global private

using Core, Core.Math
using Gltf

// Bytes that hold every sign and extreme value of the integer types, at unrelated places.
func patternByte(index: u64)->u8
{
    let word = ((index + 1) * 0x9E3779B1) % 1000003
    return word % 8 == 0 ? 0x80_u8 : word % 8 == 1 ? 0xFF_u8 : cast(u8, (word / 8) & 0xFF)
}

// Runs `body` on accessors of each count up to 20, over views that end with their last element.
func forEachAccessor(componentType, components: u32, body: func||(AccessorData))
{
    let size = components * componentSize(componentType)
    for normalized in [false, true]
    {
        for padding in [0_u64, 1, 4, 13]
        {
            for start in 3_u64
            {
                for count in 0 to 20_u64
                {
                    let stride = size + padding
                    let length = count ? (count - 1) * stride + size : 0

                    // The allocation ends with the view, so that a read past it is found.
                    var storage: Array!{u8}
                    storage.reserve(start + length)
                    for index in start + length
                    {
                        storage.add(patternByte(index))
                    }

                    body({storage.toSlice()[start until], stride, count, components, componentType, normalized})
                }
            }
        }
    }
}

// Every count, stride and start gives the floats that `float` reads one at a time.
#test
{
    func check!{T}(components: u32)
    {
        for componentType in [ComponentByte, ComponentUnsignedByte, ComponentShort, ComponentUnsignedShort, ComponentUnsignedInt, ComponentFloat]
        {
            forEachAccessor(componentType, components, func|components|(data)
            {
                var values: Array!{T}
                values.add({})
                data.appendVectors(ref values)
                Swag.require(values.count == data.count + 1)
                let floats = cast([*] const f32, values.storage() + 1)
                for element in data.count
                {
                    for component in components
                    {
                        let value = floats[element * components + component]
                        Swag.require(cast #bit(u32, value) == cast #bit(u32, data.float(element, component)))
                    }
                }
            })
        }
    }

    check!{Vector2}(2)
    check!{Vector3}(3)
    check!{Vector4}(4)
}

// Scalars and matrices, which animations read, go through the same conversion.
#test
{
    for components in [1_u32, 9, 16]
    {
        for componentType in [ComponentByte, ComponentUnsignedByte, ComponentShort, ComponentUnsignedShort, ComponentFloat]
        {
            forEachAccessor(componentType, components, func||(data)
            {
                // One value more than the output shows a write past its end.
                let total = data.count * data.components
                var values: Array!{f32}
                values.resize(total + 1)
                values[total] = 7
                data.readFloats(values.storage())
                Swag.require(values[total] == 7)
                for index in total
                {
                    let expected = data.float(index / data.components, cast(u32, index % data.components))
                    Swag.require(cast #bit(u32, values[index]) == cast #bit(u32, expected))
                }
            })
        }
    }
}

// Every integer of 8 and 16 bits converts to the same bits as one at a time.
#test
{
    var bytes: Array!{u8}
    for value in 65536_u32
    {
        bytes.add(Math.byteAt(value, 0))
        bytes.add(Math.byteAt(value, 1))
    }

    for componentType in [ComponentByte, ComponentUnsignedByte, ComponentShort, ComponentUnsignedShort]
    {
        for normalized in [false, true]
        {
            let size = componentSize(componentType)
            let data = AccessorData{bytes.toSlice(), size, bytes.count / size, 1, componentType, normalized}
            var values: Array!{f32}
            values.resize(data.count)
            data.readFloats(values.storage())
            for value, index in values
            {
                Swag.require(cast #bit(u32, value) == cast #bit(u32, data.float(index, 0)))
            }
        }
    }
}

// Indices are appended with their largest one, wherever it is.
#test
{
    for componentType in [ComponentUnsignedByte, ComponentUnsignedShort, ComponentUnsignedInt]
    {
        forEachAccessor(componentType, 1, func||(data)
        {
            var indices: Array!{u32}
            indices.add(9)
            let largest  = data.appendIndices(ref indices)
            var expected = 0_u32
            Swag.require(indices.count == data.count + 1)
            for element in data.count
            {
                Swag.require(indices[element + 1] == data.index(element))
                expected = Math.max(expected, data.index(element))
            }

            Swag.require(largest == expected)
        })
    }
}

// Joints keep their integers.
#test
{
    for componentType in [ComponentUnsignedByte, ComponentUnsignedShort]
    {
        forEachAccessor(componentType, 4, func||(data)
        {
            var joints: Array!{u16}
            joints.add(9)
            data.appendJoints(ref joints)
            Swag.require(joints.count == data.count * 4 + 1)
            for joint, index in joints where index
            {
                let place = index - 1
                Swag.require(cast(f32, joint) == AccessorData{data.bytes, data.stride, data.count, 4, data.componentType, false}.float(place / 4, cast(u32, place % 4)))
            }
        })
    }
}
