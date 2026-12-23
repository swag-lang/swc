// Fragment stage of every forward pass: gathers the interpolated surface, then writes coverage
// in the depth prepass, the normal, roughness, motion and reactive mask of the surface in the
// G-buffer pass, or the shaded radiance in the opaque and transparent passes. Inserted after the
// prelude, the BRDF terms, the image-based lighting chunk and the material functions.

#if defined(PASS_OPAQUE) || (defined(PASS_TRANSPARENT) && defined(ALPHA_BLEND))
// Opaque draws already have coverage from the prepass, and blended draws only read depth.
// Reject hidden fragments before running the material, even in shaders that discard.
layout(early_fragment_tests) in;
#endif

// A visibility-buffer resolve rebuilds these values from the triangle of its pixel instead
// (visibility.glsl).
#ifndef PASS_VISIBILITY_RESOLVE
VARYING(0) in vec3 worldPosition;
VARYING(1) in vec3 worldNormal;
VARYING(2) in vec4 worldTangent;
VARYING(3) in vec2 texCoord0;
#if TEXCOORD_SETS > 1
VARYING(4) in vec2 texCoord1;
#endif
#if TEXCOORD_SETS > 2
VARYING(5) in vec2 texCoord2;
#endif
#if TEXCOORD_SETS > 3
VARYING(6) in vec2 texCoord3;
#endif
#ifdef HAS_VERTEX_COLOR
VARYING(7) in vec4 vertexColor;
#endif
#endif

#ifdef PASS_VISIBILITY
// The draw of the fragment, as its position in the pass, and the face seen.
layout(location = 14) flat in uint visibilityDraw;
layout(location = 0) out uvec2 visibility;
#elif !defined(PASS_SHADOW) && !defined(PASS_TRANSMISSION_DEPTH)
layout(location = 0) out vec4 fragment;
#endif
#ifdef PASS_ALPHA_CAPTURE
layout(location = 1) out float alphaOpticalDepth;
#endif
#ifdef PASS_GBUFFER
// Share of the history the temporal resolves drop where a surface shows a view: most of it, so
// that the view's content leaves no trail, but not all, so that the jitter of its edges still
// resolves a little.
const float ViewTextureReactive = 0.9;

VARYING(8) in vec4 currentClip;
VARYING(9) in vec4 previousClip;
layout(location = 1) out vec4 motion;
#ifdef GBUFFER_VISIBILITY
#if defined(CLUSTER_PAGES) && !defined(PRISM_MESH_PUSH)
layout(location = 14) flat in uvec2 visibilityCorner;
#else
layout(location = 14) flat in uint visibilityDraw;
#endif
layout(location = 3) out uvec2 visibility;
#endif
#ifdef GBUFFER_REFLECTANCE
layout(location = 2) out vec4 reflectance;
#endif

// Returns the octahedral coordinates of unit vector `n`, in the range 0 to 1, as the screen-space
// passes decode them (screenspace.glsl).
vec2 encodeOctahedral(vec3 n)
{
    n /= abs(n.x) + abs(n.y) + abs(n.z);
    vec2 folded = n.z >= 0.0 ? n.xy : (1.0 - abs(n.yx)) * vec2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
    return folded * 0.5 + 0.5;
}
#endif

#if defined(PASS_TRANSPARENT) && defined(prismTexture3D) && !(defined(MATERIAL_TRANSMISSION) && !defined(ALPHA_BLEND))
#define FORWARD_FOG
// Returns `color`, the radiance a transparent surface at `position` sends toward the camera, seen
// through the volumetric fog in front of it: dimmed by the medium's transmittance, with the light
// the medium scatters added. The opaque scene behind already holds its own fog. A surface that
// only transmits shows that fogged scene through it, and keeps its color.
vec3 fogSurface(vec3 color, vec3 position)
{
    float near   = fogView.w;
    float far    = uintBitsToFloat(fogVolume.w);
    float slices = float(fogVolume.z);
    float depth  = dot(position - cameraPosition.xyz, fogView.xyz);
    float s      = min(slices * log(max(depth, near) / near) / log(far / near), slices);
    vec2  uv     = gl_FragCoord.xy / viewport.xy;
    vec4  medium = textureLod(prismTexture3D(fogVolume.x, fogVolume.y), vec3(uv, (max(s, 1.0) - 0.5) / slices), 0.0);
    if (s < 1.0)
        medium = mix(vec4(0.0, 0.0, 0.0, 1.0), medium, s);
    medium.rgb *= 256.0;
    if (prismFrame.fogExtra.w > far && depth > far)
    {
        vec3 delta = cameraLens.y == 0.0 ? position - cameraPosition.xyz : fogView.xyz * depth;
        float start = far / depth;
        medium = extendFog(medium, position - delta * (1.0 - start), normalize(delta), length(delta) * (1.0 - start), far,
                           prismFrame.fogProfile, prismFrame.fogExtra, prismFrame.fogRadiance.xyz,
                           prismFrame.fogAmbient, prismFrame.fogLights, fogVolume.y);
    }
    return color * medium.a + medium.rgb;
}
#endif

#if defined(PASS_OPAQUE)
PRISM_BUFFER(EmissiveRadiance) { vec4 texels[]; } PRISM_BUFFER_INSTANCE(emissiveRadiances);

// Returns the light of the emissive triangles the emissive lighting pass found at this pixel,
// when the surface it traced is the one shaded at `position`: the pass traces pixel centers,
// so a covered sample of an edge pixel may see another surface.
vec3 emissiveLight(vec3 position)
{
    if (emissiveLighting.x == 0u)
        return vec3(0.0);

    uvec2 grid = uvec2(emissiveLighting.y & 65535u, emissiveLighting.y >> 16u);
    float distance = length(position - cameraPosition.xyz);
    if (any(notEqual(grid, uvec2(viewport.xy))))
    {
        // Reconstruct from the supported plane without mixing unrelated depths.
        vec2 point = gl_FragCoord.xy * vec2(grid) / viewport.xy - 0.5;
        ivec2 base = ivec2(floor(point));
        vec2 phase = fract(point);
        vec4 sum = vec4(0.0);
        for (int i = 0; i < 4; ++i)
        {
            ivec2 delta = ivec2(i & 1, i >> 1);
            uvec2 tap = uvec2(clamp(base + delta, ivec2(0), ivec2(grid) - 1));
            vec4 value = prismBuffer(emissiveRadiances, emissiveLighting.x).texels[tap.y * grid.x + tap.x];
            vec2 weights = mix(1.0 - phase, phase, vec2(delta));
            if (abs(value.w - distance) <= 0.02 * distance)
                sum += vec4(value.rgb, 1.0) * (weights.x * weights.y);
        }
        return sum.rgb / max(sum.a, 1e-6);
    }
    uvec2 pixel = uvec2(gl_FragCoord.xy);
    vec4 texel = prismBuffer(emissiveRadiances, emissiveLighting.x).texels[pixel.y * grid.x + pixel.x];
    return abs(texel.w - distance) <= 0.02 * distance ? texel.rgb : vec3(0.0);
}
#endif

#ifdef LEVEL_FADE
// Keeps the pixels of this draw's share of a crossfade between two levels of detail
// (std.prism.024): both levels are drawn, and an 8 by 8 ordered dither, fixed on the screen,
// gives each pixel to one of them, the incoming one where its threshold is below the fade.
// Every pass of the camera discards the same pixels, so the prepass depth and the shading agree.
void clipLevelFade()
{
    float fade = prismPush.levelFade;
    if (fade == 0.0)
        return;

    uvec2 p         = uvec2(gl_FragCoord.xy) & 7u;
    uint  xy        = p.x ^ p.y;
    uint  rank      = ((xy & 1u) << 5) | ((p.y & 1u) << 4) | ((xy & 2u) << 2) | ((p.y & 2u) << 1) | ((xy & 4u) >> 1) | ((p.y & 4u) >> 2);
    float threshold = (float(rank) + 0.5) / 64.0;
    if (fade > 0.0 ? threshold >= fade : threshold < -fade)
        demote;
}
#endif

Surface interpolatedSurface()
{
    Surface s;
    s.position     = worldPosition;
    s.normal       = worldNormal;
#ifdef FLAT_NORMALS
    // A primitive without normals is shaded flat, as glTF requires: the normal of the triangle,
    // on the side of its front face, which faces the camera when the front face is seen.
#ifdef PASS_VISIBILITY_RESOLVE
    vec3 face = normalize(resolveFaceNormal);
    if ((dot(face, towardCamera(worldPosition)) < 0.0) == resolveFrontFacing)
        face = -face;
#else
    vec3 face = normalize(cross(dFdx(worldPosition), dFdy(worldPosition)));
    if ((dot(face, towardCamera(worldPosition)) < 0.0) == gl_FrontFacing)
        face = -face;
#endif
    s.normal = face;
#endif
    s.tangent      = worldTangent;
    s.texCoords[0] = texCoord0;
    s.texCoords[1] = texCoord0;
    s.texCoords[2] = texCoord0;
    s.texCoords[3] = texCoord0;
#if TEXCOORD_SETS > 1
    s.texCoords[1] = texCoord1;
#endif
#if TEXCOORD_SETS > 2
    s.texCoords[2] = texCoord2;
#endif
#if TEXCOORD_SETS > 3
    s.texCoords[3] = texCoord3;
#endif
    s.color = vec4(1.0);
#ifdef HAS_VERTEX_COLOR
    s.color = vertexColor;
#endif
#ifdef PASS_VISIBILITY_RESOLVE
    s.frontFacing = resolveFrontFacing;
#else
    s.frontFacing = gl_FrontFacing;
#endif
    return s;
}

float sampledPaneDepth(uint descriptor)
{
    return texelFetch(prismTexture2D(none, descriptor, transmissionDepth.y), ivec2(gl_FragCoord.xy), 0).r;
}

void main()
{
#ifdef PASS_VISIBILITY_RESOLVE
    // SPIR-V 1.6 can demote a discarded fragment to a helper that keeps executing.
    // A rejected pixel has no material record, so leave before indexing its descriptors.
    if (!resolveVisibility())
    {
        discard;
        return;
    }
#endif
    // The fragments rejected before the material demote themselves: the derivatives and the texture
    // levels of their neighbors still need them.
#if defined(LEVEL_FADE) && !defined(PASS_VISIBILITY_RESOLVE)
    clipLevelFade();
#endif
#if defined(PASS_TRANSMISSION_DEPTH)
    if (transmissionDepth.z != 0u && gl_FragCoord.z <= sampledPaneDepth(transmissionDepth.z))
        demote;
#elif defined(PASS_TRANSPARENT) && (defined(ALPHA_BLEND) || defined(MATERIAL_TRANSMISSION))
    if (transmissionDepth.z != 0u)
    {
        float nearest = sampledPaneDepth(transmissionDepth.z);
        uint clip = transmissionDepth.w;
        uint rearDescriptor = transparentLayers.y;
#ifdef ALPHA_BLEND
        bool behindNearest = nearest < 1.0 && gl_FragCoord.z >= nearest;
        if (clip == 0u)
        {
            if (behindNearest)
                demote;
        }
        else
        {
            if (!behindNearest)
                demote;

            float rear = rearDescriptor != 0u ? sampledPaneDepth(rearDescriptor) : 1.0;
            bool between = rear < 1.0 && gl_FragCoord.z < rear;
            if (between != (clip == 4u))
                demote;
        }
#else
        if (clip == 2u)
        {
            if (rearDescriptor != 0u ? gl_FragCoord.z != sampledPaneDepth(rearDescriptor) : gl_FragCoord.z <= nearest)
                demote;
        }
        else if (gl_FragCoord.z != nearest)
            demote;
#endif
    }
#endif
    Surface s = interpolatedSurface();
#if defined(PASS_GBUFFER)
    // The shading normal and perceptual roughness of the surface, and how far it moved on screen
    // since the previous frame, in texture units.
    MaterialInfo m = evaluateMaterial(s);
#ifdef MATERIAL_UNLIT
    m.perceptualRoughness = 1.0;
    m.metallic = 0.0;
#endif
#ifdef GBUFFER_REFLECTANCE
#ifdef MATERIAL_UNLIT
    reflectance = vec4(0.0);
#else
    vec3 albedo = m.baseColor.rgb * (1.0 - m.metallic) * (1.0 - m.f0Dielectric * m.specularWeight);
    albedo *= (1.0 - m.transmissionFactor) * (1.0 - m.diffuseTransmissionFactor);
    // Emissive hits need the previous frame's light, which includes their own emission.
    // Reserve full alpha for the compact ReSTIR dielectric receiver. A
    // different Fresnel term needs the material record, but still accepts probes.
    bool standard = m.specularWeight == 1.0 && all(lessThanEqual(abs(m.f0Dielectric - 0.04), vec3(1e-6)));
    // 255/254 for opaque reflection, 253/252 for a diffuse back lobe.
    float eligible = ((standard ? 255.0 : 254.0) - (m.diffuseTransmissionFactor > 0.0 ? 2.0 : 0.0)) / 255.0;
    reflectance = vec4(albedo, any(greaterThan(m.emissive, vec3(0.0))) ? 0.0 : eligible);
#endif
#endif
#ifdef GBUFFER_VISIBILITY
#if defined(CLUSTER_PAGES) && !defined(PRISM_MESH_PUSH)
    visibility = uvec2(((visibilityCorner.x + 1u) << 1) | (gl_FrontFacing ? 1u : 0u), 0x80000000u | visibilityCorner.y);
#else
    visibility = uvec2(((visibilityDraw + 1u) << 1) | (gl_FrontFacing ? 1u : 0u), uint(gl_PrimitiveID));
#endif
#endif
    fragment = vec4(encodeOctahedral(m.n), m.perceptualRoughness, m.metallic);
    // Clip W is the view depth of the actual previous skinned or morphed point, or clip Z gives
    // it in an orthographic view. Keep it with the motion vector; projecting the current point
    // cannot recover that depth.
    float previousDepth = cameraLens.w == 0.0 ? previousClip.w : cameraLens.z + (previousClip.z * 0.5 + 0.5) * cameraLens.w;
    bool wasVisible = previousDepth > 0.0;
    vec2 velocity = wasVisible ? (currentClip.xy / currentClip.w - previousClip.xy / previousClip.w) * 0.5 : vec2(0.0);
    // The reactive mask of the surface: a material that shows a view changes every frame without
    // moving, and its texels keep little history in the temporal resolves.
    float reactive = uint(matEmissive.w) != 0u ? ViewTextureReactive : 0.0;
    motion = vec4(velocity, wasVisible ? log2(previousDepth) : -65504.0, reactive);
#elif defined(PASS_SHADOW_FILTER)
#ifdef ALPHA_MASK
    if (evaluateBaseColor(s).a < materialAlphaCutoff())
        discard;
#endif
#ifdef ALPHA_BLEND
    // Opacity is the share of the light's footprint covered by the surface. Discard completely
    // clear fragments so that they leave the filter depth free for casters behind them.
    float opacity = clamp(evaluateBaseColor(s).a, 0.0, 1.0);
    if (opacity <= 0.0)
        discard;
    vec3 absorption = vec3(opacity);
#elif defined(MATERIAL_TRANSMISSION)
    // Reconstruct the direction to the light for both a directional map and a perspective map.
    vec4 clip = viewProjection * vec4(s.position, 1.0);
    vec4 nearPoint = inverseViewProjection * vec4(clip.xy / clip.w, -1.0, 1.0);
    vec3 toLight = nearPoint.xyz - s.position * nearPoint.w;
    float lightLength2 = dot(toLight, toLight);
    float cosine = lightLength2 > 0.0 ? clamp(abs(dot(normalize(s.normal), toLight) * inversesqrt(lightLength2)), 0.0, 1.0) : 1.0;
    float ior = max(matDielectric.x, 0.0);
    float f0 = (ior - 1.0) / (ior + 1.0);
    float fresnel = ior != 1.0 ? fresnelSchlick(f0 * f0, 1.0, cosine) * clamp(matDielectric.y, 0.0, 1.0) : 0.0;
    float transmission = 1.0 - fresnel;
    vec3 tint = clamp(evaluateBaseColor(s).rgb, 0.0, 1.0);
    if (matVolume.x > 0.0)
    {
        // The nearest face represents both interfaces of a clear shell, as in probe traces.
        float metallic = matSurface.x;
        if (MATERIAL_RECORD.maps[SlotMetallicRoughness].x != 0u)
            metallic *= materialTexture(metallicRoughnessMap, materialTexCoord(s, SlotMetallicRoughness)).b;
        transmission *= (1.0 - fresnel) * (1.0 - clamp(metallic, 0.0, 1.0));
        if (matVolume.y > 0.0 && lightLength2 > 0.0)
        {
            vec3 light = toLight * inversesqrt(lightLength2);
            vec3 normal = faceforward(normalize(s.normal), -light, s.normal);
            vec3 path = volumeTransmissionRay(normal, light, matVolume.x, max(ior, 1.0));
            tint = applyVolumeAttenuation(tint, length(path), matAttenuationColor.rgb, matVolume.y);
        }
    }
    vec3 absorption = 1.0 - tint * transmission;
    if (all(equal(absorption, vec3(0.0))))
        discard;
#else
    // Also used by the neutral shadow permutation while the material shader cooks.
    vec4 transmission = matDiffuseTransmission;
    float metallic = matSurface.x;
    if (MATERIAL_RECORD.maps[SlotDiffuseTransmission].x != 0u)
        transmission.a *= materialTexture(diffuseTransmissionMap, materialTexCoord(s, SlotDiffuseTransmission)).a;
    if (MATERIAL_RECORD.maps[SlotDiffuseTransmissionColor].x != 0u)
        transmission.rgb *= materialTexture(diffuseTransmissionColorMap, materialTexCoord(s, SlotDiffuseTransmissionColor)).rgb;
    if (MATERIAL_RECORD.maps[SlotMetallicRoughness].x != 0u)
        metallic *= materialTexture(metallicRoughnessMap, materialTexCoord(s, SlotMetallicRoughness)).b;
    vec3 throughput = transmission.rgb * transmission.a * (1.0 - clamp(metallic, 0.0, 1.0));
    vec3 absorption = 1.0 - clamp(throughput, 0.0, 1.0);
#endif
    // Store absorption and its weighted reverse depth. A clear texel contributes zero to
    // both, so bilinear filtering preserves the depth of a sheet at its silhouette.
    float reverseDepth = max(1.0 - gl_FragCoord.z - fwidth(gl_FragCoord.z) - 2e-6, 0.0);
    if (emissiveLighting.z != 0u)
    {
#if defined(MATERIAL_TRANSMISSION) && !defined(ALPHA_BLEND)
        // A shell's front face already includes its exit interface.
        if (matVolume.x > 0.0 && dot(s.normal, toLight) < 0.0)
            discard;
#endif
        // Peel in the same weighted reverse depth as the first pass. The
        // tolerance covers rounding both absorption and depth to half floats.
        vec4 first = texelFetch(prismTexture2D(none, emissiveLighting.z, emissiveLighting.w), ivec2(gl_FragCoord.xy), 0);
        float weight = dot(first.rgb, vec3(1.0 / 3.0));
        if (first.a <= reverseDepth * weight * 1.002)
            discard;
    }
    fragment = vec4(absorption, dot(absorption, vec3(1.0 / 3.0)) * reverseDepth);
#elif defined(PASS_PICKING)
#if defined(ALPHA_MASK)
    if (evaluateBaseColor(s).a < materialAlphaCutoff())
        discard;
#elif defined(ALPHA_BLEND)
    if (evaluateBaseColor(s).a <= 0.0)
        discard;
#endif
    // Two exact 16-bit halves preserve the instance slot through float attachments.
    uint slot = drawInstance();
    fragment = vec4(gl_FragCoord.z, float(slot & 0xFFFFu), float(slot >> 16), 1.0);
#elif defined(PASS_DEPTH)
#if !defined(PASS_SHADOW) && !defined(PASS_TRANSMISSION_DEPTH) && !defined(PASS_VISIBILITY)
    fragment = vec4(0.0);
#endif
#ifdef ALPHA_MASK
    float alpha  = evaluateBaseColor(s).a;
    float cutoff = materialAlphaCutoff();
#if defined(ALPHA_TO_COVERAGE) && !defined(PASS_SHADOW)
    // Coverage switches at the cutoff over about one pixel, so masked edges are anti-aliased.
    fragment.a = (alpha - cutoff) / max(fwidth(alpha), 1e-4) + 0.5;
#else
    if (alpha < cutoff)
        discard;
#endif
#endif
#ifdef PASS_VISIBILITY
    // Zero marks a pixel no draw covers: positions are stored plus one, above the face bit.
    // gl_PrimitiveID counts the triangles of the draw from its first index, for each instance.
    visibility = uvec2(((visibilityDraw + 1u) << 1) | (gl_FrontFacing ? 1u : 0u), uint(gl_PrimitiveID));
#endif
#else
    vec4 shaded;
    if (exposure.y > 0.0)
    {
        shaded = evaluateBaseColor(s);
        // Lift dark materials and keep enough camera-facing shading to read the shape.
        vec3 view = normalize(towardCamera(s.position));
        float facing = abs(dot(normalize(s.normal), view));
        shaded.rgb = mix(shaded.rgb, vec3(1.0), 0.18) * mix(0.72, 1.0, facing);
    }
    else
    {
        shaded = shadeSurface(s);
    }
#if defined(ALPHA_MASK) && defined(PASS_TRANSPARENT)
    // A masked surface that refracts has no prepass to cut it out.
    if (shaded.a < materialAlphaCutoff())
        discard;
#endif
#ifdef FORWARD_FOG
    if (fogView.w > 0.0)
        shaded.rgb = fogSurface(shaded.rgb, s.position);
#endif
#ifdef PASS_ALPHA_CAPTURE
    if (shaded.a <= 0.0)
        discard;

    vec4 color = vec4(shaded.rgb * exposure.x, shaded.a);
    uvec2 pixel = uvec2(gl_FragCoord.xy);
    uint64_t key = captureAlphaLayer(pixel.y * uint(viewport.x) + pixel.x, packAlphaLayer(color));
    if (key == EmptyAlphaLayer)
        discard;

    vec4 tail = unpackAlphaLayer(key);
    float proximity = 1.0 - float(key >> 40ul) / 16777214.0;
    // Leave headroom for 64 full-brightness layers even on FP16 blend targets.
    float weight = clamp(8.0 * proximity * proximity * proximity, 0.05, 8.0) / 1024.0;
    fragment = vec4(tail.rgb, 1.0) * (tail.a * weight);
    alphaOpticalDepth = -log(max(1.0 - tail.a, 1e-6));
#elif defined(ALPHA_BLEND)
    // Premultiplied, so that the scene color keeps coverage in alpha.
    fragment = vec4(shaded.rgb * exposure.x * shaded.a, shaded.a);
#else
#if defined(PASS_OPAQUE)
    if (exposure.y == 0.0)
        shaded.rgb += emissiveLight(s.position);
#endif
    fragment = vec4(shaded.rgb * exposure.x, 1.0);
#endif
    // A subpixel mirror highlight can exceed the finite range of the
    // scene target. Keep infinities out of bloom and temporal history.
    fragment.rgb = min(fragment.rgb, vec3(65504.0));
#endif
}
