// Measures a math function against its exact value and against the C library: the native half of compare-libm.py.
//
// The exact values come from MPFR with 140 bits. An error is given in units of the last place of an f64; a result
// of the wrong kind (NaN, infinity, sign) counts as wrong.
#include <math.h>
#include <mpfr.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <x86intrin.h>

typedef double (*Unary)(double);
typedef double (*Binary)(double, double);
typedef int (*ExactUnary)(mpfr_t, const mpfr_t, mpfr_rnd_t);
typedef int (*ExactBinary)(mpfr_t, const mpfr_t, const mpfr_t, mpfr_rnd_t);

// The order is the one of FUNCTIONS in compare-libm.py.
enum { SIN, COS, TAN, SINH, COSH, TANH, ASIN, ACOS, ATAN, LOG, LOG2, LOG10, EXP, EXP2, ASINH, ACOSH, ATANH, EXPM1, LOG1P, CBRT, POW, ATAN2, HYPOT };

static const char* const names[] = {"sin", "cos", "tan", "sinh", "cosh", "tanh", "asin", "acos", "atan", "log", "log2", "log10", "exp", "exp2", "asinh", "acosh", "atanh", "expm1", "log1p", "cbrt", "pow", "atan2", "hypot"};
static const ExactUnary  exactUnary[]  = {mpfr_sin, mpfr_cos, mpfr_tan, mpfr_sinh, mpfr_cosh, mpfr_tanh, mpfr_asin, mpfr_acos, mpfr_atan, mpfr_log, mpfr_log2, mpfr_log10, mpfr_exp, mpfr_exp2, mpfr_asinh, mpfr_acosh, mpfr_atanh, mpfr_expm1, mpfr_log1p, mpfr_cbrt};
static const ExactBinary exactBinary[] = {mpfr_pow, mpfr_atan2, mpfr_hypot};
static const Unary       libUnary[]    = {sin, cos, tan, sinh, cosh, tanh, asin, acos, atan, log, log2, log10, exp, exp2, asinh, acosh, atanh, expm1, log1p, cbrt};
static const Binary      libBinary[]   = {pow, atan2, hypot};

static const double edges[] = {
    0, 0.0625, 0.125, 0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4, 10, 16, 20, 40, 64, 100, 711,
    1022, 1023, 1024, 1025, 1074, 1074.5, 1075, 1076,
    708.3964185322641, 709.782712893384, 710.4758600739439, 745.1332191019411,
    0x1p-1074, 0x1.1234p-1030, 0x1p-1022, 0x1p-65, 0x1p-54, 0x1p-53, 0x1p-28, 0x1p-27,
    0x1.921fb54442d18p-1, 0x1.921fb54442d18p0, 0x1.921fb54442d18p1, 0x1.6ac5b262ca1ffp849,
    0x1p28, 0x1p52, 0x1p53, 0x1p63, 0x1p64, 0x1p100, 0x1.fffffffffffffp1023, INFINITY, NAN};
enum { EDGES = sizeof(edges) / sizeof(edges[0]) };

static uint64_t state = 0x9E3779B97F4A7C15;

static uint64_t next(void)
{
    state ^= state << 13;
    state ^= state >> 7;
    state ^= state << 17;
    return state * 0x2545F4914F6CDD1D;
}

static double from(uint64_t bits)
{
    double value;
    memcpy(&value, &bits, 8);
    return value;
}

static double step(double value, int count)
{
    uint64_t bits;
    memcpy(&bits, &value, 8);
    return isfinite(value) && (value != 0 || count >= 0) ? from(bits + count) : value;
}

static double between(double low, double high)
{
    return low + (high - low) * (double)(next() >> 11) * 0x1p-53;
}

static mpfr_t first, second, exact, difference;
static double worst, worstLib, worstX, worstY;
static long   total, missed, missedLib, wrong;

// The error of 'got' against 'exact', or -1 for a result of another kind.
static double error(double got)
{
    const double want = mpfr_get_d(exact, MPFR_RNDN);
    if (isnan(want) || isnan(got))
        return isnan(want) && isnan(got) ? 0 : -1;
    if (signbit(want) != signbit(got))
        return -1;
    if (isinf(want) || isinf(got))
        return want == got ? 0 : -1;

    const int exponent = want == 0 || fabs(want) < 0x1p-1022 ? -1022 : ilogb(want);
    mpfr_set_d(difference, got, MPFR_RNDN);
    mpfr_sub(difference, difference, exact, MPFR_RNDN);
    mpfr_mul_2si(difference, difference, 52 - exponent, MPFR_RNDN);
    return fabs(mpfr_get_d(difference, MPFR_RNDN));
}

static void measure(int id, void* function, double x, double y)
{
    double got, lib;
    mpfr_set_d(first, x, MPFR_RNDN);
    if (id < POW)
    {
        exactUnary[id](exact, first, MPFR_RNDN);
        got = ((Unary)function)(x);
        lib = libUnary[id](x);
    }
    else
    {
        mpfr_set_d(second, y, MPFR_RNDN);
        exactBinary[id - POW](exact, first, second, MPFR_RNDN);
        got = ((Binary)function)(x, y);
        lib = libBinary[id - POW](x, y);
    }

    total++;
    const double mine = error(got);
    if (mine < 0)
    {
        if (wrong++ < 8)
            printf("  wrong: %s(%a, %a) = %a instead of %a\n", names[id], x, y, got, mpfr_get_d(exact, MPFR_RNDN));
        return;
    }

    if (mine > worst)
    {
        worst  = mine;
        worstX = x;
        worstY = y;
    }

    const double other = error(lib);
    if (other > worstLib)
        worstLib = other;
    missed += mine > 0.5;
    missedLib += other > 0.5;
}

static void report(int id, const char* range)
{
    printf("%-6s %-10s swag %.4f (%.3f%% misrounded)  libm %.4f (%.3f%%)  worst at %a %a  wrong %ld\n",
           names[id], range, worst, 100.0 * missed / total, worstLib, 100.0 * missedLib / total, worstX, worstY, wrong);
    fflush(stdout);
    worst = worstLib = worstX = worstY = 0;
    total = missed = missedLib = wrong = 0;
}

int compareFunction(void)
{
    return atoi(getenv("COMPARE_FUNCTION"));
}

int comparePart(void)
{
    return atoi(getenv("COMPARE_PART"));
}

double compareTicks(void)
{
    unsigned processor;
    return (double)__rdtscp(&processor);
}

static long begin(void)
{
    mpfr_inits2(140, first, second, exact, difference, (mpfr_ptr)0);
    return atol(getenv("COMPARE_COUNT"));
}

void compareUnary(int id, Unary function)
{
    static const double low[]  = {-10, -10, -10, -20, -20, -20, -1, -1, -20, 0, 0, 0, -700, -1020, -10, 1, -1, -40, -1, -100};
    static const double high[] = {10, 10, 10, 20, 20, 20, 1, 1, 20, 20, 20, 20, 700, 1020, 10, 20, 1, 60, 20, 100};

    const long count = begin();
    for (int i = 0; i < EDGES; i++)
        for (int offset = -40; offset <= 40; offset++)
        {
            measure(id, function, step(edges[i], offset), 0);
            measure(id, function, -step(edges[i], offset), 0);
        }
    report(id, "edges");

    for (long i = 0; i < count; i++)
        measure(id, function, from(next()), 0);
    report(id, "any bits");

    for (long i = 0; i < count; i++)
        measure(id, function, between(low[id], high[id]), 0);
    report(id, "common");

    if (id <= TAN)
    {
        for (long i = 0; i < count; i++)
            measure(id, function, ldexp(between(1, 2), 20 + next() % 1004), 0);
        report(id, "huge");

        for (long i = 0; i < count; i++)
            measure(id, function, step((double)(next() >> (37 + next() % 26)) * M_PI_2, (int)(next() % 3) - 1), 0);
        report(id, "near zero");
    }
    else
    {
        for (long i = 0; i < count; i++)
        {
            const double x = id == ACOSH ? 1 + ldexp(between(1, 2), -(int)(next() % 52) - 1) : id == EXP ? between(-746, -700) : id == EXP2 ? between(-1076, -1015) : id == SINH || id == COSH ? between(700, 711) : id == EXPM1 || id == LOG1P ? between(-0.3, 0.3) : between(0.9, 1.1);
            measure(id, function, x, 0);
        }
        report(id, "limits");
    }
}

void compareBinary(int id, Binary function)
{
    const long count = begin();
    for (int i = 0; i < EDGES; i++)
        for (int j = 0; j < EDGES; j++)
            for (int side = 0; side < 36; side++)
            {
                const double x = step(edges[i], side / 4 % 3 - 1), y = step(edges[j], side / 12 - 1);
                measure(id, function, side & 1 ? -x : x, side & 2 ? -y : y);
            }
    report(id, "edges");

    for (long i = 0; i < count; i++)
        measure(id, function, from(next()), from(next()));
    report(id, "any bits");

    if (id == POW)
    {
        for (long i = 0; i < count; i++)
        {
            const double x = fabs(from(next())), logarithm = log2(x);
            measure(id, function, x, isfinite(logarithm) && logarithm ? between(-1076, 1025) / logarithm : 1);
        }
        report(id, "all powers");

        for (long i = 0; i < count; i++)
        {
            const double x = between(0.95, 1.05);
            measure(id, function, x, between(-1076, 1025) / log2(x));
        }
        report(id, "near one");

        for (long i = 0; i < count; i++)
            measure(id, function, -(double)(next() % 2000), (double)(next() % 200) - 100);
        report(id, "integers");
        return;
    }

    for (long i = 0; i < count; i++)
        measure(id, function, between(-10, 10), between(-10, 10));
    report(id, "common");

    for (long i = 0; i < count; i++)
    {
        const double x = from(next()), y = x * ldexp(between(-2, 2), (int)(next() % 16) - 8);
        measure(id, function, x, y);
    }
    report(id, "close");

    for (long i = 0; i < count; i++)
        measure(id, function, from(next() >> 11), next() & 1 ? from(next() >> 10) : -from(next() >> 10));
    report(id, "subnormal");
}
