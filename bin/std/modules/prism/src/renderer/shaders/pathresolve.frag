#version 450

// Writes the average of the path traced samples into the scene color, exposed, with the coverage
// of the camera rays in alpha, premultiplied as the raster passes leave it.

PRISM_PUSH_CONSTANTS
{
    uint  accumulation;     // Accumulation buffer entry.
    uint  width;            // Width of the frame, in pixels.
    float exposure;         // Exposure scale.
    uint  unused;
};

PRISM_BUFFER(TraceAccumulation) { vec4 texels[]; } PRISM_BUFFER_INSTANCE(traceAccumulations);

layout(location = 0) out vec4 fragment;

void main()
{
    uvec2 pixel = uvec2(gl_FragCoord.xy);
    vec4 value  = prismBuffer(traceAccumulations, accumulation).texels[pixel.y * width + pixel.x];
    // Keep exposed highlights finite in the RGBA16F scene color.
    fragment = vec4(min(value.rgb * exposure, vec3(65504.0)), value.a);
}
