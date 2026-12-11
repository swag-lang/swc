// Fragment stage of every forward pass: gathers the interpolated surface, then writes coverage
// in the depth prepass, or the shaded radiance in the opaque and transparent passes. Inserted
// after the prelude, the BRDF terms, the image-based lighting chunk and the material functions.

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

layout(location = 0) out vec4 fragment;

#if defined(PASS_OPAQUE)
PRISM_BUFFER(EmissiveRadiance) { vec4 texels[]; } PRISM_BUFFER_INSTANCE(emissiveRadiances);

// Returns the light of the emissive triangles the emissive lighting pass found at this pixel,
// when the surface it traced is the one shaded at `position`: the pass traces pixel centers,
// so a covered sample of an edge pixel may see another surface.
vec3 emissiveLight(vec3 position)
{
    if (emissiveLighting.x == 0u)
        return vec3(0.0);

    uvec2 pixel    = uvec2(gl_FragCoord.xy);
    vec4  texel    = prismBuffer(emissiveRadiances, emissiveLighting.x).texels[pixel.y * emissiveLighting.y + pixel.x];
    float distance = length(position - cameraPosition.xyz);
    return abs(texel.w - distance) <= 0.02 * distance ? texel.rgb : vec3(0.0);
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
    vec3 face = normalize(cross(dFdx(worldPosition), dFdy(worldPosition)));
    if ((dot(face, cameraPosition.xyz - worldPosition) < 0.0) == gl_FrontFacing)
        face = -face;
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
    s.frontFacing = gl_FrontFacing;
    return s;
}

void main()
{
    Surface s = interpolatedSurface();
#if defined(PASS_DEPTH)
    fragment = vec4(0.0);
#ifdef ALPHA_MASK
    float alpha  = evaluateBaseColor(s).a;
    float cutoff = materialAlphaCutoff();
#ifdef ALPHA_TO_COVERAGE
    // Coverage switches at the cutoff over about one pixel, so masked edges are anti-aliased.
    fragment.a = (alpha - cutoff) / max(fwidth(alpha), 1e-4) + 0.5;
#else
    if (alpha < cutoff)
        discard;
#endif
#endif
#else
    vec4 shaded = shadeSurface(s);
#if defined(ALPHA_MASK) && defined(PASS_TRANSPARENT)
    // A masked surface that refracts has no prepass to cut it out.
    if (shaded.a < materialAlphaCutoff())
        discard;
#endif
#ifdef ALPHA_BLEND
    // Premultiplied, so that the scene color keeps coverage in alpha.
    fragment = vec4(shaded.rgb * exposure.x * shaded.a, shaded.a);
#else
#if defined(PASS_OPAQUE)
    shaded.rgb += emissiveLight(s.position);
#endif
    fragment = vec4(shaded.rgb * exposure.x, 1.0);
#endif
#endif
}
