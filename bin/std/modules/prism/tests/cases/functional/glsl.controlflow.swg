#global private

using Core

// Loops of every form, with `break` and `continue` at each depth.
#test
{
    requireGlsl("""
                void main()
                {
                    uint sum = 0u;
                    for (uint a = 0u; a < i[0]; a++)
                    {
                        if (a == 3u) continue;
                        if (a > 7u) break;
                        for (uint b = 0u; ; ++b)
                        {
                            if (b == 2u) break;
                            sum += a;
                        }
                    }
                    o[0] = sum;

                    uint count = 0u;
                    while (count * count < i[1]) count++;
                    o[1] = count;

                    uint once = 0u;
                    do { once++; if (once == 5u) continue; } while (once < i[2]);
                    o[2] = once;

                    int down = 0;
                    for (int c = 4; c >= 0; c -= 2, down++) ;
                    o[3] = uint(down);
                }
                """,
                [100, 50, 0],
                [50, 8, 1, 3])
}

// A case falls through to the next one until it breaks, and `default` may stand anywhere.
#test
{
    const Program = """
                    uint pick(uint value)
                    {
                        uint result = 0u;
                        switch (value)
                        {
                        case 1u: result += 1u;
                        case 2u: result += 10u; break;
                        default: result += 100u;
                        case 3u: { result += 1000u; break; }
                        case 4u: return 7u;
                        case 5u:
                        case 6u:
                            for (int k = 0; k < 3; k++) { if (k == 1) break; result += 5u; }
                            result += 1u;
                            break;
                        }
                        return result;
                    }
                    void main() { for (uint k = 0u; k < 8u; k++) o[k] = pick(i[k]); }
                    """
    requireGlsl(Program, [1, 2, 3, 4, 5, 6, 9, 0], [11, 10, 1000, 7, 6, 6, 1100, 1100])
}

// `&&`, `||` and `?:` evaluate only the operands they need; `^^` and the comma evaluate both.
#test
{
    requireGlsl("""
                uint calls = 0u;
                bool touch(bool value) { calls++; return value; }
                uint take(uint value) { calls += 10u; return value; }
                void main()
                {
                    bool a = i[0] == 1u;
                    bool r = a && touch(true);
                    o[0] = calls; r = a || touch(true);
                    o[1] = calls; r = !a && touch(true);
                    o[2] = calls; r = touch(a) ^^ touch(a);
                    o[3] = calls + (r ? 100u : 0u);
                    uint v = a ? take(3u) : take(take(4u));
                    o[4] = calls + v;
                    uint w = (calls = 0u, take(6u));
                    o[5] = calls + w;
                }
                """,
                [1],
                [1, 1, 1, 3, 16, 16])
}

// Parameters copy in, copy out or both, and an argument may be a component, an element or a
// member. A function may return early from a loop.
#test
{
    requireGlsl("""
                struct Pair { uint first; uvec3 rest; };
                void change(in uint a, out uint b, inout uint c) { a += 1u; b = a; c += a; }
                uint find(uint needle)
                {
                    for (uint k = 0u; k < 4u; k++) { while (true) { if (i[k] == needle) return k; break; } }
                    return 99u;
                }
                Pair swap(Pair p) { Pair result; result.first = p.rest.z; result.rest = p.rest.zyx * p.first; return result; }
                void main()
                {
                    uvec4 v = uvec4(1u, 2u, 3u, 4u);
                    uint list[3] = uint[](5u, 6u, 7u);
                    Pair pair = Pair(8u, uvec3(9u));
                    change(v.x, list[1], pair.rest.y);
                    o[0] = v.x; o[1] = list[1]; o[2] = pair.rest.y;
                    change(list[1], v.w, v.y);
                    o[3] = v.w; o[4] = v.y;
                    o[5] = find(i[2]); o[6] = find(1234u);
                    Pair other = swap(Pair(2u, uvec3(3u, 4u, 5u)));
                    o[7] = other.first; o[8] = other.rest.x; o[9] = other.rest.z;
                }
                """,
                [11, 22, 33, 44],
                [1, 2, 11, 3, 5, 2, 99, 5, 10, 6])
}

// An assignment writes the components its swizzle names, an element at a dynamic index, and a
// column of a matrix; arrays and structures copy by value.
#test
{
    requireGlsl("""
                struct Inner { uint a[2]; };
                struct Outer { Inner inner[2]; uint tail; };
                void main()
                {
                    uvec4 v = uvec4(0u);
                    v.zx = uvec2(3u, 1u);
                    v[i[0]] += 8u;
                    v.wy = v.xz;
                    for (int k = 0; k < 4; k++) o[k] = v[k];

                    Outer a = Outer(Inner[2](Inner(uint[2](1u, 2u)), Inner(uint[2](3u, 4u))), 5u);
                    Outer b = a;
                    b.inner[i[0]].a[i[0]] = 40u;
                    o[4] = a.inner[1].a[1]; o[5] = b.inner[1].a[1];
                    o[6] = uint(a == b); o[7] = uint(a.inner[0] == b.inner[0]);
                    o[8] = uint(b.inner.length() + b.inner[0].a.length());

                    mat3 m = mat3(1.0);
                    m[1] = vec3(4.0, 5.0, 6.0);
                    m[i[0] + 1u][0] = 9.0;
                    vec3 p = m * vec3(1.0, 2.0, 3.0);
                    o[9] = uint(p.x); o[10] = uint(p.y); o[11] = uint(p.z);
                }
                """,
                [1],
                [1, 3, 3, 1, 4, 40, 0, 1, 4, 36, 10, 15])
}
