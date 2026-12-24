uniform sampler2D inTexture0;

uniform vec4  boundRect;
uniform float textureW; // texture resolution
uniform float textureH; // texture resolution
uniform vec4  textureRect;
uniform vec4  texturePixelBounds;
uniform float uvMode;
uniform float textureFlipY; // 1 when the texture stores its top row first
uniform float interpolationMode;

uniform float paintType;
uniform float gradientSpread;
uniform vec2  gradientStart;
uniform vec4  radialTransform;
uniform vec3  radialFocus;
uniform vec2  gradientEnd;
uniform vec2  gradientRadius;
uniform vec2  gradientAngles;
uniform int   gradientCount;
uniform float gradientOffsets[8];
uniform vec4  gradientColors[8];
uniform sampler2D gradientTexture;
uniform bool gradientTextureEnabled;
uniform bool  premultiplyBlendSource;
uniform bool  copyMode;

// The clipping region, as coverage per device pixel of the target: 0 leaves the region
// alone, 1 cuts every fragment by it, 2 writes the fragment's own coverage into it.
uniform int       clipMaskMode;
uniform sampler2D clipMask;
uniform vec2      clipMaskSize;

float gradientOffsetAt(int index)
{
    if(gradientTextureEnabled)
        return texelFetch(gradientTexture, ivec2(index, 0), 0).r;
    return gradientOffsets[index];
}

vec4 gradientColorAt(int index)
{
    if(gradientTextureEnabled)
        return texelFetch(gradientTexture, ivec2(index, 1), 0);
    return gradientColors[index];
}

void applyBlendingMode(inout vec4 value)
{
    // Writing a clipping region: the fragment's coverage is what joins the mask.
    if(clipMaskMode == 2)
    {
        value = vec4(value.w);
        return;
    }

    // Painting through one: the region cuts the coverage. A copy has no coverage to cut,
    // so the region decides alone whether the pixel is written.
    if(clipMaskMode == 1)
    {
        float clip = texture(clipMask, gl_FragCoord.xy / clipMaskSize).r;
        if(copyMode)
        {
            if(clip < 0.5)
                discard;
        }
        else
            value.w *= clip;
    }

    if(premultiplyBlendSource)
        value.rgb *= value.a;
}

float applyGradientSpread(float t)
{
    if(gradientSpread < 0.5)
        return clamp(t, 0.0, 1.0);

    if(gradientSpread < 1.5)
        return fract(t);

    float u = fract(t * 0.5) * 2.0;
    return u <= 1.0 ? u : 2.0 - u;
}

vec4 sampleGradientStops(float t)
{
    if(gradientCount <= 0)
        return vec4(1.0);

    t = applyGradientSpread(t);

    if(gradientCount == 2)
    {
        float lo = gradientOffsetAt(0);
        if(t <= lo)
            return gradientColorAt(0);

        float hi = gradientOffsetAt(1);
        if(t >= hi)
            return gradientColorAt(1);

        vec4 color0 = gradientColorAt(0);
        vec4 color1 = gradientColorAt(1);
        float u = hi == lo ? 1.0 : clamp((t - lo) / (hi - lo), 0.0, 1.0);
        return mix(color0, color1, u);
    }

    // Keep multi-stop gradients on one interval walk instead of compiling a branch per count.
    float firstOffset = gradientOffsetAt(0);
    if(t <= firstOffset)
        return gradientColorAt(0);

    for(int i = 1; i < gradientCount; ++i)
    {
        float offset = gradientOffsetAt(i);
        if(t <= offset)
        {
            float lo = gradientOffsetAt(i - 1);
            float hi = offset;
            vec4 color0 = gradientColorAt(i - 1);
            vec4 color1 = gradientColorAt(i);
            float u = hi == lo ? 1.0 : clamp((t - lo) / (hi - lo), 0.0, 1.0);
            return mix(color0, color1, u);
        }
    }

    return gradientColorAt(gradientCount - 1);
}

vec2 subRectPixelMin()
{
    return texturePixelBounds.xy;
}

vec2 subRectPixelMax()
{
    return texturePixelBounds.zw;
}

vec2 subRectUVFromPixel(vec2 p)
{
    float v = 1.0 - (p.y + 0.5) / textureH;
    return vec2((p.x + 0.5) / textureW, textureFlipY > 0.5 ? 1.0 - v : v);
}

vec2 subRectPixelFromPaint(vec2 paintPos)
{
    vec2 minP = subRectPixelMin();
    vec2 maxP = subRectPixelMax();
    vec2 size = max(maxP - minP + 1.0, vec2(1.0));
    vec2 dst  = max(boundRect.zw - boundRect.xy, vec2(0.000001));
    vec2 t    = clamp((paintPos - boundRect.xy) / dst, vec2(0.0), vec2(1.0));
    return minP + t * size - 0.5;
}

vec4 sampleSubRectNearest(vec2 paintPos)
{
    vec2 minP = subRectPixelMin();
    vec2 maxP = subRectPixelMax();
    vec2 p    = subRectPixelFromPaint(paintPos);
    p = clamp(floor(p + 0.5), minP, maxP);
    return texture(inTexture0, subRectUVFromPixel(p));
}

vec4 sampleSubRectLinear(vec2 paintPos)
{
    vec2 minP = subRectPixelMin();
    vec2 maxP = subRectPixelMax();
    vec2 p    = subRectPixelFromPaint(paintPos);
    p = clamp(p, minP, maxP);

    // Linear brushes already bind GL_LINEAR. Clamp to the source texel centers before
    // sampling, so the hardware filters once without bleeding into neighboring atlas cells.
    return texture(inTexture0, subRectUVFromPixel(p));
}

// Sharp bilinear: nearest sampling with exactly one device pixel of smoothing at
// each texel boundary. At a fractional content scale, true bilinear spreads a
// one-texel tile border across several device pixels and washes it out, while pure
// nearest drops or doubles texels; this keeps texel edges crisp at any scale and
// degrades to bilinear where the mapping minifies.
vec4 sampleSubRectSharp(vec2 paintPos)
{
    vec2 minP = subRectPixelMin();
    vec2 maxP = subRectPixelMax();
    vec2 p    = subRectPixelFromPaint(paintPos);
    p = clamp(p, minP, maxP);

    vec2 p0 = clamp(floor(p), minP, maxP);
    vec2 p1 = clamp(p0 + 1.0, minP, maxP);

    vec2 w = clamp(fwidth(p), vec2(0.0001), vec2(1.0));
    vec2 f = clamp((p - p0 - 0.5) / w + 0.5, vec2(0.0), vec2(1.0));

    vec4 c00 = texture(inTexture0, subRectUVFromPixel(p0));
    vec4 c10 = texture(inTexture0, subRectUVFromPixel(vec2(p1.x, p0.y)));
    vec4 c01 = texture(inTexture0, subRectUVFromPixel(vec2(p0.x, p1.y)));
    vec4 c11 = texture(inTexture0, subRectUVFromPixel(p1));

    return mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
}

vec4 sampleTexture(vec2 paintPos, vec2 uv)
{
    if(uvMode > 0.5 && uvMode < 1.5)
    {
        if(interpolationMode < 0.5)
            return sampleSubRectNearest(paintPos);

        if(interpolationMode < 1.5)
            return sampleSubRectLinear(paintPos);

        return sampleSubRectSharp(paintPos);
    }

    return texture(inTexture0, textureFlipY > 0.5 ? vec2(uv.x, 1.0 - uv.y) : uv);
}

float radialFocalPosition(vec2 point)
{
    vec2 ray = point / gradientRadius.y - radialFocus.xy;
    float c  = dot(ray, ray);
    if(c == 0.0)
        return 0.0;

    float a = radialFocus.z;
    float b = dot(ray, radialFocus.xy);
    if(a <= 0.0 && b >= 0.0)
        return -1.0;

    if(a == 0.0)
        return -0.5 * c / b;

    float perpendicular = ray.x * radialFocus.y - ray.y * radialFocus.x;
    float discriminant  = c - perpendicular * perpendicular;
    if(discriminant < 0.0)
        return -1.0;

    float root = sqrt(discriminant);
    if(a < 0.0)
        return (b - root) / a;

    return b < 0.0 ? c / (root - b) : (b + root) / a;
}

// Position of the last circle painted over a point when both circles have a radius.
// Returns false where the cone of circles leaves no coverage.
bool radialConePosition(vec2 point, out float t)
{
    vec2  ray    = point / gradientRadius.y - radialFocus.xy;
    float inner  = gradientRadius.x / gradientRadius.y;
    float growth = 1.0 - inner;
    float a      = dot(radialFocus.xy, radialFocus.xy) - growth * growth;
    float b      = inner * growth - dot(ray, radialFocus.xy);
    float c      = dot(ray, ray) - inner * inner;
    t = 0.0;
    if(abs(a) < 0.000001)
    {
        if(b == 0.0)
            return false;

        t = 0.5 * c / b;
        return inner + t * growth >= 0.0;
    }

    float discriminant = b * b - a * c;
    if(discriminant < 0.0)
        return false;

    float root   = sqrt(discriminant);
    float first  = (b + root) / a;
    float second = (b - root) / a;
    t = max(first, second);
    if(inner + t * growth >= 0.0)
        return true;

    t = min(first, second);
    return inner + t * growth >= 0.0;
}

vec4 samplePaint(vec2 paintPos, vec2 uv)
{
    // A solid brush carries all its color in the vertices; its bound white texture is
    // only compatibility state for custom programs, not a source that needs sampling.
    if(paintType < 0.5)
        return vec4(1.0);

    if(paintType < 2.5)
        return sampleTexture(paintPos, uv);

    // Share the stop lookup across all gradient shapes. Drivers can inline the
    // entire interval search at each call site.
    float t;
    if(paintType < 3.5)
    {
        vec2  axis = gradientEnd - gradientStart;
        float len2 = dot(axis, axis);
        t = len2 <= 0.000001 ? 0.0 : dot(paintPos - gradientStart, axis) / len2;
    }
    else if(paintType < 4.5)
    {
        vec2 delta = paintPos - gradientStart;
        vec2 local = vec2(dot(delta, radialTransform.xy), dot(delta, radialTransform.zw));
        bool offset = any(notEqual(radialFocus.xy, vec2(0.0)));
        if(offset && gradientRadius.x > 0.0)
        {
            if(!radialConePosition(local, t))
                return vec4(0.0);
        }
        else if(offset)
        {
            t = radialFocalPosition(local);
            if(t < 0.0)
                return vec4(0.0);
        }
        else
        {
            float radius = gradientRadius.y - gradientRadius.x;
            if(abs(radius) < 0.000001)
                radius = 0.000001;

            t = (length(local) - gradientRadius.x) / radius;
        }
    }
    else
    {
        float span = gradientAngles.y - gradientAngles.x;
        span = abs(span) <= 0.000001 ? 6.28318530718 : span;
        float angle = atan(paintPos.y - gradientStart.y, paintPos.x - gradientStart.x);
        t = (angle - gradientAngles.x) / span;
    }

    return sampleGradientStops(t);
}
