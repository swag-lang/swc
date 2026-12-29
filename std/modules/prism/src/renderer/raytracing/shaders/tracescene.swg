#global internal
#global namespace Shading

// The traced scene, as [[Prism.RayScene]] writes its buffers: a hierarchy of boxes for each primitive and one for the
// instances, the vertices, the materials and the lights.

// The tables of the scene, with which the push constants of every traced pass start.
struct TraceScene
{
    geometry: U32x4     // Nodes, vertices, triangles and primitives.
    world:    U32x4     // Nodes of the instances, instances, materials and frame constants.
    lights:   U32x4     // Emissive triangles, their alias table, punctual lights and the shift of a vertex page.
}

// The constants of a frame.
struct TraceFrame
{
    inverseViewProjection:  Columns4x4
    viewProjection:         Columns4x4
    previousViewProjection: Columns4x4
    environmentRotation:    Columns4x4     // Turns world directions into environment directions.
    cameraPosition:         F32x4          // Exposure scale in W.
    environment:            F32x4          // Intensity, then the bits of the cube, sampler and BRDF table descriptors.
    counts:                 U32x4          // Emissive triangles, all punctual lights, directional prefix, then the flags below.
    top:                    u64            // Address of the acceleration structure of the scene, zero for none.
    jitterStep:             F32x2          // Change of the sub-pixel offset of the image since the previous frame, in pixels.
    lens:                   F32x4          // Near plane and depth range of an orthographic view, zero in perspective.
    irradiance:             U32x4          // Irradiance atlas bindings, per-instance indices, local reflection captures and the baked light volume.
    materialTable:          u32            // Raster materials of this frame slot, with the same indices as the traced materials.
    punctualBounds:         u32            // Spatial index of finite-range lights, zero for exhaustive lookup.
}

// Flags of `TraceFrame.counts`.
const FrameEmittersLit    = 2_u32      // The emissive pass lights the surfaces of the image.
const FrameSparseEmitters = 4_u32      // Cosine rays seldom find the emitting surfaces.
const FramePanorama       = 8_u32      // The frame uses an explicit sky panorama.
const FrameMixedEmitters  = 16_u32     // Bright sources share the hemisphere with much dimmer panels.
const FrameUnlitSurfaces  = 32_u32     // A traced surface can return color without any scene light.
const FrameViewTextures   = 64_u32     // The raster material table contains view texture bindings.

// The rows of an affine transform.
struct TraceRows
{
    x, y, z: F32x4
}

impl TraceRows
{
    mtd const point(p: F32x3)->F32x3
    {
        let v: F32x4 = [p.x, p.y, p.z, 1]
        return [Swag.vecDot(.x, v), Swag.vecDot(.y, v), Swag.vecDot(.z, v)]
    }

    mtd const direction(d: F32x3)->F32x3 => [Swag.vecDot(.x.xyz, d), Swag.vecDot(.y.xyz, d), Swag.vecDot(.z.xyz, d)]

    // Moves a normal by the transpose: the rows are those of the inverse of what moves the points.
    mtd const normal(n: F32x3)->F32x3 => normalize(.x.xyz * n.x + .y.xyz * n.y + .z.xyz * n.z)
}

// A node of a hierarchy.
struct TraceNode
{
    low:  F32x4     // Bits of the first child, or of the first element of a leaf, in W.
    high: F32x4     // Bits of the number of elements in W, zero for an inner node.
}

// A primitive. Its words are read together.
struct TracePrimitive
{
    words: U32x4     // Root of its hierarchy, first triangle, material, and how far its optional attributes are.
    rest:  U32x4     // Triangle count and the two words of the proxy publication.
}

struct TraceInstance
{
    toWorld:  TraceRows
    toObject: TraceRows
    info:     U32x4     // Primitive, seed of its coverage, bits of the offset of its surface, then light and pose.
}

const InstanceDeforming = 1_u32     // In the last word: a pose moves its vertices.

impl TraceFrame
{
    // Returns the depth of a point in front of the camera.
    mtd const viewDepth(position: F32x3)->f32
    {
        let clip = transform(.viewProjection, [position.x, position.y, position.z, 1])
        return .lens.y == 0 ? clip.w : .lens.x + (clip.z * 0.5 + 0.5) * .lens.y
    }

    // Returns the unit direction from a point to the camera.
    mtd const towardCamera(position: F32x3)->F32x3
    {
        let m = .viewProjection
        return normalize(.lens.y == 0 ? .cameraPosition.xyz - position : -cast(F32x3, [m[0].z, m[1].z, m[2].z]))
    }

    // Returns the point of the scene at a depth of the image, from -1 to 1, in an image of `size` texels.
    mtd const unproject(pixel, size: F32x2, depth: f32)->F32x3
    {
        let ndc   = pixel / size * 2 - 1
        let point = transform(.inverseViewProjection, [ndc.x, ndc.y, depth, 1])
        return point.xyz / point.w
    }

    // Returns the direction from the near-plane origin, including projections whose far boundary is at infinity.
    mtd const rayDirection(pixel, size: F32x2, origin: F32x3)->F32x3
    {
        let ndc = pixel / size * 2 - 1
        let far = transform(.inverseViewProjection, [ndc.x, ndc.y, 1, 1])
        return normalize(far.xyz - origin * far.w)
    }
}

impl TraceScene
{
    // Returns a number from 1 to 2^24 that names a placement, negative when a pose moves it.
    //
    // The names that give the coverage do not change with the order of the instances. Take the transform too, so that the light of a
    // placement that moves does not last from the motion of the camera alone. Each side of a surface has its own name.
    mtd const placementName(instance: u32, isBack: bool)->f32
    {
        const Factors: U32x4 = [0x9E3779B1, 0x85EBCA77, 0xC2B2AE3D, 0x27D4EB2F]
        let record = .instance(instance)
        let info   = record.info
        let rows   = record.toWorld
        var key    = pcg(info.x ^ pcg(info.y))
        for row in [rows.x, rows.y, rows.z]
        {
            let words = cast #bit (U32x4, row) * Factors
            key = pcg(key ^ pcg(words.x + #wrap words.y + #wrap words.z + #wrap words.w))
        }

        let name = cast(f32, Swag.max(key & 0x7FFFFF, 1) | (isBack ? 0x800000_u32 : 0))
        return (info.w & InstanceDeforming) == 0 ? name : -name
    }
}

struct TraceMaterial
{
    base:              F32x4          // Color and opacity.
    emission:          F32x4          // Emitted radiance, then the bits of the flags.
    surface:           F32x4          // Metallic, roughness, normal scale, specular factor.
    textures:          U32x4          // Base color, metallic and roughness, normal and emission,
    samplers:          U32x4          // then their samplers.
    coverage:          F32x4          // Cutoff, bits of the opacity map and of its sampler, index of refraction.
    transmission:      F32x4          // Diffuse tint and factor, or the color of a shell and its thickness over the distance of the attenuation.
    transmissionMaps:  U32x4          // Factor and its sampler, color and its sampler.
    mappings:          [14] F32x4     // Two rows for each map: transform, then the set of coordinates in the first W.
    absorption:        F32x4
    terrainLayers:     U32x4
    terrainParameters: F32x4
    reflectionU:       F32x4     // First row of the transform, then the texture descriptor bits.
    reflectionV:       F32x4     // Second row, then the sampler descriptor bits.
}

// Maps of a material, in the order of their mappings.
const MapBaseColor         = 0_u32
const MapMetallicRoughness = 1_u32
const MapNormal            = 2_u32
const MapEmissive          = 3_u32
const MapOpacity           = 4_u32
const MapTransmission      = 5_u32
const MapTransmissionColor = 6_u32

// Flags of a material.
const MaterialUnlit                = 1_u32
const MaterialDoubleSided          = 2_u32
const MaterialMasked               = 4_u32
const MaterialDiffuseTransmission  = 8_u32
const MaterialShadowFilter         = 16_u32
const MaterialBlended              = 32_u32
const MaterialSpecularTransmission = 64_u32
const MaterialThinGlass            = 128_u32
const MaterialMapped               = 256_u32     // Of the first map. The next bits are those of the others.
const MaterialClosedGlass          = 32768_u32
const MaterialShell                = 65536_u32
const MaterialVisibleEmission      = 131072_u32
const MaterialShadowless           = 262144_u32
const MaterialFrontShadow          = 524288_u32
const MaterialIgnoresVertexRgb     = 1_u32 << 20
const MaterialIgnoresVertexAlpha   = 1_u32 << 21
const MaterialSpecular             = 1_u32 << 22
const MaterialAlpha                = MaterialMasked | MaterialBlended

// What a ray hits.
struct TraceHit
{
    distance: f32     // Along the ray, or the reach of the ray when it hits nothing.
    instance: u32     // `TraceNone` for nothing.
    triangle: u32
    weights:  F32x2     // Of the second and third vertices.
}

const TraceNone = 0xFFFFFFFF_u32

impl TraceHit
{
    func none(distance: f32)->TraceHit => {distance: distance, instance: TraceNone}

    mtd const isFound()->bool => .instance != TraceNone

    // Tells whether another triangle at the same distance comes first.
    //
    // Ties follow the order of the leaves. The end of a ray without a hit stays outside of it.
    mtd const isAfter(instance, triangle: u32)->bool
    {
        return .instance != TraceNone and (instance < .instance or instance == .instance and triangle < .triangle)
    }
}

// Random numbers: PCG RXS-M-XS, from Jarzynski and Olano, "Hash Functions for GPU Rendering" (2020).
//
// Only the linear state transition feeds the next draw, so consecutive outputs can be permuted independently.
struct TraceRandom
{
    state: u32
}

func pcgStep(state: u32)->u32 => state * #wrap 747796405 + #wrap 2891336453

func pcgOutput(state: u32)->u32
{
    let word = ((state >> ((state >> 28) + 4)) ^ state) * #wrap 277803737
    return (word >> 22) ^ word
}

func pcg(value: u32)->u32 => pcgOutput(pcgStep(value))

impl TraceRandom
{
    func of(pixel: U32x2, frame, stream: u32)->TraceRandom
    {
        return {pcg(pixel.x + #wrap pcg(pixel.y + #wrap pcg(frame + #wrap pcg(stream))))}
    }

    // Returns the next number, from 0 to 1 without it.
    mtd next()->f32
    {
        .state = pcgStep(.state)
        return cast(f32, pcgOutput(.state) >> 8) / 16777216
    }
}

// The attributes of a point of a triangle, to read a map.
struct TraceCoordinates
{
    vertices:  U32x3
    extra:     u32     // How far the optional attributes of the vertices are, zero for none.
    weights:   F32x3
    uv:        F32x2     // First set.
    uvArea:    f32       // Area of the texture under the footprint of the ray, zero for a point.
    footprint: f32       // What turns an area of the coordinates of the triangle into that area.
    uvCovariance: F32x3  // Squared footprint axes and their cross term, in UV0.
    barycentricCovariance: F32x3   // The same footprint in the weights of vertices B and C.
}

// A place in a map.
struct MapPlace
{
    uv:         F32x2
    area:       f32
    covariance: F32x3
}

func edgeArea(a, b: F32x2)->f32 => Swag.abs(a.x * b.y - a.y * b.x)

// Transforms a symmetric 2×2 covariance by the two rows of the coordinate mapping.
func transformFootprint(covariance: F32x3, u, v: F32x2)->F32x3
{
    let c: F32x2 = [Swag.vecDot(covariance.xz, u), Swag.vecDot(covariance.zy, u)]
    let d: F32x2 = [Swag.vecDot(covariance.xz, v), Swag.vecDot(covariance.zy, v)]
    return [Swag.vecDot(u, c), Swag.vecDot(v, d), Swag.vecDot(v, c)]
}

impl MapPlace
{
    // Returns the isotropic mip for the longest axis of the footprint in the bound texture.
    mtd const mip(size: F32x2)->f32
    {
        if .area == 0
        {
            return 0
        }

        if Swag.vecAll(.covariance == 0)
        {
            return 0.5 * Swag.log2(Swag.max(1, .area * size.x * size.y))
        }

        let u     = .covariance.x * size.x * size.x
        let v     = .covariance.y * size.y * size.y
        let cross = .covariance.z * size.x * size.y
        let delta = u - v
        let major = (u + v + Swag.sqrt(delta * delta + 4 * cross * cross)) * 0.5
        return 0.5 * Swag.log2(Swag.max(1, major))
    }
}

impl TraceScene
{
    mtd const frame()->*const TraceFrame                 => ref bufferAt!{TraceFrame}(.world.w)[0]
    mtd const material(index: u32)->*const TraceMaterial => ref bufferAt!{TraceMaterial}(.world.z)[index]
    mtd const instance(index: u32)->*const TraceInstance => ref bufferAt!{TraceInstance}(.world.y)[index]
    mtd const primitive(index: u32)->U32x4               => bufferAt!{TracePrimitive}(.geometry.w)[index].words
    mtd const triangle(index: u32)->U32x4                => bufferAt!{U32x4}(.geometry.z)[index]
    mtd const isDeforming(index: u32)->bool              => (.instance(index).info.w & InstanceDeforming) != 0
    mtd const materialFlags(index: u32)->u32             => cast #bit (u32, .material(index).emission.w)

    mtd const proxyPublication(hit: TraceHit)->U32x2
        => bufferAt!{TracePrimitive}(.geometry.w)[.instance(hit.instance).info.x].rest.yz

    // Returns a row of the vertices: each one has three, its position, normal and tangent, with the first coordinates in the W of
    // the first two.
    mtd const vertexRow(index: u32)->F32x4
    {
        #static if HasVertexPages
        {
            let shift = .lights.w
            if shift != 0
            {
                let page = bufferAt!{U32x4}(.geometry.y)[index >> shift].x
                return bufferAt!{F32x4}(page)[index & ((1_u32 << shift) - 1)]
            }
        }

        return bufferAt!{F32x4}(.geometry.y)[index]
    }

    mtd const position(vertex: u32)->F32x3 => .vertexRow(vertex * 3).xyz
    mtd const firstUv(vertex: u32)->F32x2  => [.vertexRow(vertex * 3).w, .vertexRow(vertex * 3 + 1).w]

    // Returns another set of coordinates of a vertex, from its optional attributes.
    private mtd const extraUv(vertex, set: u32)->F32x2
    {
        let pair = .vertexRow(vertex * 3 + (set == 3 ? 1_u32 : 0_u32))
        return set == 2 ? pair.zw : pair.xy
    }

    mtd const vertexColor(vertices: U32x3, extra: u32, weights: F32x3)->F32x4
    {
        if extra == 0
        {
            return splat4(1)
        }

        let at = (vertices + extra) * 3 + 2
        return .vertexRow(at.x) * weights.x + .vertexRow(at.y) * weights.y + .vertexRow(at.z) * weights.z
    }

    // Returns the coordinates of a point in one of the sets.
    //
    // The first one is in the main vertices. Read another one only when both the primitive and the map have it.
    mtd const setPlace(at: *const TraceCoordinates, set: u32)->MapPlace
    {
        if set == 0 or at.extra == 0
        {
            return {at.uv, at.uvArea, at.uvCovariance}
        }

        let vertices = at.vertices + at.extra
        let a        = .extraUv(vertices.x, set)
        let b        = .extraUv(vertices.y, set)
        let c        = .extraUv(vertices.z, set)
        let ab       = b - a
        let ac       = c - a
        let footprint = transformFootprint(at.barycentricCovariance, [ab.x, ac.x], [ab.y, ac.y])
        return {a * at.weights.x + b * at.weights.y + c * at.weights.z, at.footprint * edgeArea(ab, ac), footprint}
    }

    // Returns where a map of a material is read, through its transform.
    mtd const mapPlace(at: *const TraceCoordinates, material, flags, map: u32)->MapPlace
    {
        if (flags & (MaterialMapped << map)) == 0
        {
            return {at.uv, at.uvArea, at.uvCovariance}
        }

        let record = .material(material)
        return .mappedPlace(at, record.mappings[map * 2], record.mappings[map * 2 + 1].xyz)
    }

    mtd const mappedPlace(at: *const TraceCoordinates, u: F32x4, v: F32x3)->MapPlace
    {
        let place    = .setPlace(at, cast(u32, u.w))
        let p: F32x3 = [place.uv.x, place.uv.y, 1]
        return {[Swag.vecDot(u.xyz, p), Swag.vecDot(v, p)], place.area * Swag.abs(u.x * v.y - u.y * v.x),
                transformFootprint(place.covariance, u.xy, v.xy)}
    }

    // Returns the largest level of a map at a point.
    mtd const sampleMap(texture, sampler: u32, at: *const TraceCoordinates, material, flags, map: u32)->F32x4
    {
        return sampleTexture(texture, sampler, .mapPlace(at, material, flags, map).uv)
    }

    // Returns a map over the patch that a ray sees.
    //
    // Use the transformed footprint and dimensions of the resident map. Points and
    // degenerate coordinates use mip zero, as do visibility tests through [[sampleMap]].
    mtd const sampleHitMap(texture, sampler: u32, at: *const TraceCoordinates, material, flags, map: u32)->F32x4
    {
        return sampleHitPlace(texture, sampler, .mapPlace(at, material, flags, map))
    }

    func sampleHitPlace(texture, sampler: u32, place: MapPlace)->F32x4
    {
        if place.area == 0
        {
            return sampleTexture(texture, sampler, place.uv)
        }

        let size = cast(F32x2, Sampled{texture}.extent())
        return sampleTexture(texture, sampler, place.uv, place.mip(size))
    }

    // Returns the tint and the factor of diffuse transmission over the hit's footprint.
    mtd const diffuseTransmission(material, flags: u32, at: *const TraceCoordinates)->F32x4
    {
        let record = .material(material)
        var value  = record.transmission
        let maps   = record.transmissionMaps
        if maps.x != 0
        {
            value.w *= .sampleHitMap(maps.x, maps.y, at, material, flags, MapTransmission).w
        }

        if maps.z != 0
        {
            let tint = .sampleHitMap(maps.z, maps.w, at, material, flags, MapTransmissionColor)
            value *= cast(F32x4, [tint.x, tint.y, tint.z, 1])
        }

        return clamp(value, splat4(0), splat4(1))
    }

    // Returns the coverage of a material where a ray hits it, then its cutoff.
    mtd const coverage(material, extra, flags: u32, vertices: U32x3, weights: F32x2)->F32x2
    {
        return .coverageWith!{true}(material, extra, flags, vertices, weights)
    }

    mtd const coverageWith!{TextureMaps: bool}(material, extra, flags: u32, vertices: U32x3, weights: F32x2)->F32x2
    {
        let record   = .material(material)
        let w: F32x3 = [1 - weights.x - weights.y, weights.x, weights.y]
        var alpha    = record.base.w
        if (flags & MaterialIgnoresVertexAlpha) == 0
        {
            alpha *= .vertexColor(vertices, extra, w).w
        }

        let opacity = record.coverage
        #static if TextureMaps
        {
            let color = record.textures.x
            let map   = cast #bit (u32, opacity.y)
            if color == 0 and map == 0
            {
                return [alpha, opacity.x]
            }

            let uv = .firstUv(vertices.x) * w.x + .firstUv(vertices.y) * w.y + .firstUv(vertices.z) * w.z
            let at = TraceCoordinates{vertices: vertices, extra: extra, weights: w, uv: uv}
            if color != 0
            {
                alpha *= .sampleMap(color, record.samplers.x, ref at, material, flags, MapBaseColor).w
            }

            if map != 0
            {
                alpha *= .sampleMap(map, cast #bit (u32, opacity.z), ref at, material, flags, MapOpacity).x
            }
        }

        return [alpha, opacity.x]
    }
}

// Moves the start of a ray off its surface.
//
// Allow for rounding along the normal. A large translation parallel to a surface should not push the ray past nearby blockers.
// The caller handles the reconstruction from a depth.
func traceOffset(position, geometric, direction: F32x3)->F32x3
{
    let error = Swag.max(1e-4, Swag.vecDot(Swag.abs(position), Swag.abs(geometric)) * 9.53674316e-7)
    return position + geometric * (Swag.vecDot(geometric, direction) >= 0 ? error : -error)
}

// Returns a direction around a normal, by its cosine: `u` is the square of the radius, and `phi` the angle.
func cosineDirection(normal: F32x3, u, phi: f32)->F32x3
{
    let up: F32x3 = Swag.abs(normal.z) < 0.999 ? cast(F32x3, [0, 0, 1]) : [1, 0, 0]
    let tangent   = normalize(Swag.vecCross(up, normal))
    return (tangent * Swag.cos(phi) + Swag.vecCross(normal, tangent) * Swag.sin(phi)) * Swag.sqrt(u) + normal * Swag.sqrt(1 - u)
}

// Returns the unit vector of two octahedral coordinates from -1 to 1.
func unfoldDirection(p: F32x2)->F32x3
{
    let z = 1 - Swag.abs(p.x) - Swag.abs(p.y)
    let t = Swag.max(-z, 0)
    return normalize([p.x + (p.x >= 0 ? -t : t), p.y + (p.y >= 0 ? -t : t), z])
}

// Returns the octahedral coordinates of a unit vector in one word.
func packDirection(n: F32x3)->u32
{
    var p = n.xy / (Swag.abs(n.x) + Swag.abs(n.y) + Swag.abs(n.z))
    if n.z < 0
    {
        p = (1 - Swag.abs(p.yx)) * cast(F32x2, [p.x >= 0 ? 1.0_f32 : -1.0_f32, p.y >= 0 ? 1.0_f32 : -1.0_f32])
    }

    return Swag.Shader.packSnorm2x16(p)
}

func unpackDirection(packed: u32)->F32x3 => unfoldDirection(Swag.Shader.unpackSnorm2x16(packed))

// Returns a light in one word: three mantissas of nine bits and the exponent that they share. `rounding` is from zero to one.
func packLight(light: F32x3, rounding: f32)->u32
{
    let color    = clamp(light, splat3(0), splat3(65408))
    let peak     = Swag.max(Swag.max(color.x, color.y), Swag.max(color.z, 1e-7))
    var exponent = Swag.max(cast(s32, cast #bit (u32, peak) >> 23), 111) - 111
    var scale    = cast #bit (f32, cast(u32, 151 - exponent) << 23)
    if Swag.floor(peak * scale + rounding) >= 512
    {
        scale    *= 0.5
        exponent += 1
    }

    let mantissa = cast(U32x3, color * scale + rounding)
    return mantissa.x | (mantissa.y << 9) | (mantissa.z << 18) | (cast(u32, exponent) << 27)
}

func unpackLight(packed: u32)->F32x3
{
    let mantissa: U32x3 = [packed & 511, (packed >> 9) & 511, (packed >> 18) & 511]
    return cast(F32x3, mantissa) * cast #bit (f32, ((packed >> 27) + 103) << 23)
}
