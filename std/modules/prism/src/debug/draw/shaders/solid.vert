// Places the faces of a shape, each shaded flat by how much it faces the camera; the shape is the
// instance, its faces three vertices each.
layout(location = 0) flat out vec4 vColor;
layout(location = 1) out vec3 vWorld;
layout(location = 2) flat out float vFade;

// Light of a face seen edge on, and of a face seen straight on.
const float EdgeLight = 0.35;
const float FullLight = 1.0;

void main()
{
    uint vertex         = uint(gl_VertexIndex);
    uint first          = vertex - vertex % 3u;
    uint index          = uint(gl_InstanceIndex);
    ShapeInstance shape = loadShape(index);
    uvec4 style         = BLOCK_STYLE(index / BlockShapes);
    bool screen         = isScreen(style);
    vFade               = uintBitsToFloat(style.x);

    vec3 a = placeRecord(placeShape(shape, uintBitsToFloat(SHAPE_VERTEX(first).xyz)), screen);
    vec3 b = placeRecord(placeShape(shape, uintBitsToFloat(SHAPE_VERTEX(first + 1u).xyz)), screen);
    vec3 c = placeRecord(placeShape(shape, uintBitsToFloat(SHAPE_VERTEX(first + 2u).xyz)), screen);
    vec3 world = vertex == first ? a : (vertex == first + 1u ? b : c);

    // Both sides of a face are lit alike: shapes are not closed once a transform flattens them.
    vec3 normal = cross(b - a, c - a);
    float light = FullLight;
    if (!screen && dot(normal, normal) > 1e-24)
    {
        vec3 toEye = normalize(pc.eye.xyz - (a + b + c) / 3.0);
        light      = mix(EdgeLight, FullLight, abs(dot(normalize(normal), toEye)));
    }

    vColor      = vec4(shape.color.rgb * light, shape.color.a);
    vWorld      = world;
    gl_Position = anchorClip(world, screen);
}
