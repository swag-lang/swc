//! Format: DNG operations applied to scene-linear camera RGB after Bayer demosaicing.
//! Role: Parses and applies WarpRectilinear and GainMap in their encoded order.

#global namespace Raw
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

private func dngOpcodeU32(bytes: [..] const u8, offset: u64)->u32 => Tiff.rd32(bytes, offset, false)

private func dngOpcodeF64(bytes: [..] const u8, offset: u64)->f64
{
    let hi = cast(u64, dngOpcodeU32(bytes, offset))
    let lo = dngOpcodeU32(bytes, offset + 4)
    return cast #bit (f64, hi << 32 | lo)
}

private struct DngRectilinear
{
    centerX, centerY: f32
    coefficients:     [3] [6] f32
}

private struct DngGainMap
{
    top, left, bottom, right:     u32
    plane, planes:                u32
    rowPitch, colPitch:           u32
    pointsV, pointsH, mapPlanes:  u32
    stepV, stepH, startV, startH: f32
    gains:                        Array!{f32}
}

internal struct DngStage3Operation
{
    id:   u32
    warp: DngRectilinear
    gain: DngGainMap
}

private func readDngRectilinear(bytes: [..] const u8, warp: *DngRectilinear)->bool fail
{
    if bytes.count < 20
    {
        fail InvalidFormatError{"DNG rectilinear warp parameters are truncated"}
    }

    let planes = dngOpcodeU32(bytes, 0)
    if (planes != 1 and planes != 3) or bytes.count != 20 + 48 * planes
    {
        fail InvalidFormatError{"DNG rectilinear warp needs one or three coefficient sets"}
    }

    let centerX = dngOpcodeF64(bytes, 4 + 48 * planes)
    let centerY = dngOpcodeF64(bytes, 12 + 48 * planes)
    if not Math.isFinite(centerX) or
       not Math.isFinite(centerY) or
       centerX < 0 or
       centerX > 1 or
       centerY < 0 or
       centerY > 1
    {
        fail InvalidFormatError{"DNG rectilinear warp optical center is out of range"}
    }

    warp.centerX = cast(f32, centerX)
    warp.centerY = cast(f32, centerY)
    var identity = true
    for channel in 3_u32
    {
        let source = planes == 1 ? 0_u32 : channel
        for coefficient in 6_u32
        {
            let value = dngOpcodeF64(bytes, 4 + 48 * source + 8 * coefficient)
            if not Math.isFinite(value) or Math.abs(value) > 16 or (coefficient == 0 and value <= 0)
            {
                fail UnsupportedFormatError{"DNG rectilinear warp coefficient is outside the preview range"}
            }

            identity = identity and value == (coefficient == 0 ? 1.0_f64 : 0.0_f64)
            warp.coefficients[channel][coefficient] = cast(f32, value)
        }
    }

    return not identity
}

private func readDngGainMap(bytes: [..] const u8, gain: *DngGainMap)->bool fail
{
    if bytes.count < 76
    {
        fail InvalidFormatError{"DNG gain map parameters are truncated"}
    }

    gain.top       = dngOpcodeU32(bytes, 0)
    gain.left      = dngOpcodeU32(bytes, 4)
    gain.bottom    = dngOpcodeU32(bytes, 8)
    gain.right     = dngOpcodeU32(bytes, 12)
    gain.plane     = dngOpcodeU32(bytes, 16)
    gain.planes    = dngOpcodeU32(bytes, 20)
    gain.rowPitch  = dngOpcodeU32(bytes, 24)
    gain.colPitch  = dngOpcodeU32(bytes, 28)
    gain.pointsV   = dngOpcodeU32(bytes, 32)
    gain.pointsH   = dngOpcodeU32(bytes, 36)
    gain.mapPlanes = dngOpcodeU32(bytes, 72)
    if gain.top > gain.bottom or
       gain.left > gain.right or
       gain.plane >= 3 or
       not gain.planes or
       gain.planes > 3 - gain.plane or
       not gain.rowPitch or
       not gain.colPitch or
       not gain.pointsV or
       not gain.pointsH or
       not gain.mapPlanes
    {
        fail InvalidFormatError{"DNG gain map has invalid image bounds or dimensions"}
    }

    if gain.pointsV > 1024 or gain.pointsH > 1024 or gain.mapPlanes > 3
    {
        fail UnsupportedFormatError{"DNG gain map dimensions exceed the preview limit"}
    }

    let count = cast(u64, gain.pointsV) * gain.pointsH * gain.mapPlanes
    if bytes.count != 76 + 4 * count
    {
        fail InvalidFormatError{"DNG gain map sample count does not match its dimensions"}
    }

    let spacingV = dngOpcodeF64(bytes, 40)
    let spacingH = dngOpcodeF64(bytes, 48)
    let originV  = dngOpcodeF64(bytes, 56)
    let originH  = dngOpcodeF64(bytes, 64)
    if not Math.isFinite(spacingV) or
       not Math.isFinite(spacingH) or
       not Math.isFinite(originV) or
       not Math.isFinite(originH) or
       spacingV < 0.000000001 or
       spacingH < 0.000000001 or
       spacingV > 1024 or
       spacingH > 1024 or
       Math.abs(originV) > 1024 or
       Math.abs(originH) > 1024
    {
        fail UnsupportedFormatError{"DNG gain map geometry is outside the preview range"}
    }

    gain.stepV  = cast(f32, 1.0 / spacingV)
    gain.stepH  = cast(f32, 1.0 / spacingH)
    gain.startV = cast(f32, originV / spacingV)
    gain.startH = cast(f32, originH / spacingH)
    var identity = true
    for index in count
    {
        let value = cast #bit (f32, dngOpcodeU32(bytes, 76 + index * 4))
        if not Math.isFinite(value) or value < 0 or value > 1024
        {
            fail UnsupportedFormatError{"DNG gain map value is outside the preview range"}
        }

        identity = identity and value == 1
    }

    if not identity
    {
        gain.gains.resize(count)
        for index in count
        {
            gain.gains[index] = cast #bit (f32, dngOpcodeU32(bytes, 76 + 4 * index))
        }
    }

    return not identity
}

internal func readDngStage3Operations(field: DngSensorField)->Array!{DngStage3Operation} fail
{
    var result: #returntype
    if not field.kind
    {
        return result
    }

    if field.kind != 7 or field.count < 4
    {
        fail InvalidFormatError{"DNG opcode list needs an encoded operation count"}
    }

    if field.count > 4 * 1024 * 1024
    {
        fail UnsupportedFormatError{"DNG opcode list exceeds the preview limit"}
    }

    let bytes = field.reader.bytes[field.data until field.data + field.count]
    let count = dngOpcodeU32(bytes, 0)
    if count > 64
    {
        fail UnsupportedFormatError{"DNG opcode count exceeds the preview limit"}
    }

    var offset = 4_u64
    for _ in count
    {
        if bytes.count - offset < 16
        {
            fail InvalidFormatError{"DNG opcode header is truncated"}
        }

        let id      = dngOpcodeU32(bytes, offset)
        let version = dngOpcodeU32(bytes, offset + 4)
        let flags   = dngOpcodeU32(bytes, offset + 8)
        let size    = dngOpcodeU32(bytes, offset + 12)
        offset += 16
        if size > bytes.count - offset
        {
            fail InvalidFormatError{"DNG opcode parameters are truncated"}
        }

        let data = bytes[offset until offset + size]
        offset += size
        if flags & 2 or ((flags & 1) and (version > 0x01070000 or (id != 1 and id != 9)))
        {
            continue
        }

        if version > 0x01070000 or (id != 1 and id != 9)
        {
            fail UnsupportedFormatError{"DNG contains a required operation outside the preview reader"}
        }

        var operation = DngStage3Operation{id: id}
        let changes   = id == 1 ? try readDngRectilinear(data, ref operation.warp) : try readDngGainMap(data, ref operation.gain)
        if changes
        {
            result.add(operation)
        }
    }

    if offset != bytes.count
    {
        fail InvalidFormatError{"DNG opcode list has extra data"}
    }

    return result
}

internal struct DngStage3Grid
{
    width, height:    u32
    originX, originY: u32
    activeWidth, activeHeight: u32
    pixels:           Array!{Math.Vector3}
}

private func dngChannel(color: Math.Vector3, plane: u32)->f32
{
    switch plane
    {
    case 0:  return color.x
    case 1:  return color.y
    default: return color.z
    }
}

private func dngSetChannel(color: *Math.Vector3, plane: u32, value: f32)
{
    switch plane
    {
    case 0:  color.x = value
    case 1:  color.y = value
    default: color.z = value
    }
}

private struct DngGainColumn
{
    column, left, right: u32
    fraction: f32
}

private impl DngStage3Grid
{
    mtd applyGain(gain: *const DngGainMap) fail
    {
        let invHeight = 1.0 / cast(f32, .activeHeight)
        let invWidth  = 1.0 / cast(f32, .activeWidth)
        var columns: Array!{DngGainColumn}
        columns.reserve(.width)
        for col in .width
        {
            let x = .originX + 2 * col
            if x < gain.left or x >= gain.right or (x - gain.left) % gain.colPitch
            {
                continue
            }

            let u     = Math.clamp(((cast(f32, x) + 1.0) * invWidth) * gain.stepH - gain.startH, 0.0, cast(f32, gain.pointsH - 1))
            let left  = cast(u32, u)
            let right = Math.min(left + 1, gain.pointsH - 1)
            columns.add({col, left * gain.mapPlanes, right * gain.mapPlanes, u - cast(f32, left)})
        }

        let map   = gain.gains.toSlice()
        let pitch = cast(u64, gain.pointsH) * gain.mapPlanes
        for row in .height
        {
            try Jpg.checkDecodeCancellation()
            let y = .originY + 2 * row
            if y < gain.top or y >= gain.bottom or (y - gain.top) % gain.rowPitch
            {
                continue
            }

            let v      = Math.clamp(((cast(f32, y) + 1.0) * invHeight) * gain.stepV - gain.startV, 0.0, cast(f32, gain.pointsV - 1))
            let top    = cast(u32, v)
            let bottom = Math.min(top + 1, gain.pointsV - 1)
            let fy     = v - cast(f32, top)
            let upper  = map[top * pitch until (top + 1) * pitch]
            let lower  = map[bottom * pitch until (bottom + 1) * pitch]
            let target = .pixels.toSlice()[cast(u64, row) * .width until cast(u64, row + 1) * .width]
            for ref column in columns
            {
                let pixel = ref target[column.column]
                for index in gain.planes
                {
                    let plane   = Math.min(index, gain.mapPlanes - 1)
                    let left    = column.left + plane
                    let right   = column.right + plane
                    let a       = Math.lerp(upper[left], upper[right], column.fraction)
                    let b       = Math.lerp(lower[left], lower[right], column.fraction)
                    let channel = gain.plane + index
                    dngSetChannel(pixel, channel, Math.saturate(dngChannel(deref pixel, channel) * Math.lerp(a, b, fy)))
                }
            }
        }
    }

    // Inverse mapping in active-image coordinates, followed by clamped bilinear interpolation
    // on the already demosaiced preview. The two-pixel Bayer cell is centered on a half pixel.
    mtd const sample(x, y: f32, channel: u32)->f32
    {
        let col    = Math.clamp((x - cast(f32, .originX) - 0.5) * 0.5, 0.0, cast(f32, .width - 1))
        let row    = Math.clamp((y - cast(f32, .originY) - 0.5) * 0.5, 0.0, cast(f32, .height - 1))
        let left   = cast(u32, col)
        let right  = Math.min(left + 1, .width - 1)
        let top    = cast(u32, row)
        let bottom = Math.min(top + 1, .height - 1)
        let a      = cast(u64, top) * .width
        let b      = cast(u64, bottom) * .width
        let fx     = col - cast(f32, left)
        let fy     = row - cast(f32, top)
        let upper  = Math.lerp(dngChannel(.pixels[a + left], channel), dngChannel(.pixels[a + right], channel), fx)
        let lower  = Math.lerp(dngChannel(.pixels[b + left], channel), dngChannel(.pixels[b + right], channel), fx)
        return Math.lerp(upper, lower, fy)
    }

    mtd applyWarp(warp: *const DngRectilinear, next: *Array!{Math.Vector3}) fail
    {
        next.resize(.pixels.count)
        let width     = cast(f32, .activeWidth - 1)
        let height    = cast(f32, .activeHeight - 1)
        let centerX   = warp.centerX * width
        let centerY   = warp.centerY * height
        let farX      = Math.max(centerX, width - centerX)
        let farY      = Math.max(centerY, height - centerY)
        let radius    = Math.sqrt(farX * farX + farY * farY)
        let invRadius = 1.0 / radius
        for row in .height
        {
            try Jpg.checkDecodeCancellation()
            let dy  = (cast(f32, .originY + 2 * row) + 0.5 - centerY) * invRadius
            let dy2 = dy * dy
            for col in .width
            {
                let dx    = (cast(f32, .originX + 2 * col) + 0.5 - centerX) * invRadius
                let dx2   = dx * dx
                let r2    = dx2 + dy2
                let cross = 2.0 * dx * dy
                var value: Math.Vector3
                for channel in 3_u32
                {
                    let k       = warp.coefficients[channel]
                    let radial  = k[0] + r2 * (k[1] + r2 * (k[2] + r2 * k[3]))
                    let tx      = k[4] * cross + k[5] * (r2 + 2.0 * dx2)
                    let ty      = k[5] * cross + k[4] * (r2 + 2.0 * dy2)
                    let sourceX = centerX + radius * (radial * dx + tx)
                    let sourceY = centerY + radius * (radial * dy + ty)
                    dngSetChannel(ref value, channel, .sample(sourceX, sourceY, channel))
                }

                next[cast(u64, row) * .width + col] = value
            }
        }

        swap(ref .pixels, next)
    }
}

internal func applyDngStage3(grid: *DngStage3Grid, operations: [..] const DngStage3Operation, maxDecodedBytes: u64) fail
    where ends grid.pixels
{
    var next: Array!{Math.Vector3}
    for ref operation in operations
    {
        if operation.id == 1
        {
            if maxDecodedBytes and grid.pixels.count > maxDecodedBytes / #sizeof(Math.Vector3) / 2
            {
                fail UnsupportedFormatError{"DNG rectilinear correction exceeds the decoded byte limit"}
            }

            try grid.applyWarp(ref operation.warp, ref next)
        }
        else
        {
            try grid.applyGain(ref operation.gain)
        }
    }
}
