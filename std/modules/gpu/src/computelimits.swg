#global #[Swag.StrictSafety]
#global internal

using Core

// The divisor is a validated workgroup dimension. Quotient and remainder avoid overflowing a rounded extent.
func computeGroups(extent, size: [3] u32)->[3] u32
{
    var groups: [3] u32
    for axis in 3
    {
        groups[axis] = extent[axis] / size[axis] + (extent[axis] % size[axis] ? 1 : 0)
    }

    return groups
}

// Checks the actual workgroup counts, not the logical invocation extent.
func checkDispatchGroupCounts(groups, limits: [3] u32) fail
{
    for group, axis in groups where group > limits[axis]
    {
        fail Errors.BadParameterError{Errors.mkString(Format.toString("Compute workgroup count exceeds the device limit on axis %", axis))}
    }
}

// Checks the storage binding size before any allocation or byte count multiplication.
func computeStorageSize(features: DeviceFeatures, count, stride: u64)->u64 fail
{
    if not features.storageBuffers or not count or not stride or count > features.maxStorageBufferBytes / stride
    {
        fail Errors.BadParameterError{"The compute buffer exceeds the supported storage range"}
    }

    return count * stride
}

// Returns the effective descriptor range, including the zero-size shorthand for remaining bytes.
func storageDescriptorRange(bufferSize, offset, size, limit: u64)->u64 fail
{
    if offset >= bufferSize or size > bufferSize - offset
    {
        fail Errors.BadParameterError{Errors.mkString(Format.toString("a storage descriptor at byte % with size % needs a nonempty range in a buffer of % bytes", offset, size, bufferSize))}
    }

    let range = size ? size : bufferSize - offset
    if range > limit
    {
        fail Errors.BadParameterError{Errors.mkString(Format.toString("the storage descriptor at byte % spans % bytes, exceeding the device limit of % bytes", offset, range, limit))}
    }

    return range
}
