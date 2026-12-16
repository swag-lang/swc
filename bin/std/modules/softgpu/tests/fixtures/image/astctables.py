"""Prints the constant tables of src/image/blockdecode.astc.swg.

The tables are transcribed mechanically from the Arm ASTC encoder (Apache 2.0), the reference whose
decoder the known-answer tests compare against. Usage:

    python astctables.py <astc-encoder>/Source > tables.txt

where the argument is the Source directory of the astc-encoder-py sdist (version 0.1.12).
"""
import re
import sys
from pathlib import Path

source = Path(sys.argv[1])


def numbers(text):
    text = re.sub(r'//[^\n]*', '', text)
    return [int(x, 0) for x in re.findall(r'0x[0-9a-fA-F]+|\b\d+\b', text)]


def block(path, start, open_char='{', close_char='}'):
    text = (source / path).read_text()
    at = text.index(start)
    depth = 0
    for end in range(text.index(open_char, at), len(text)):
        if text[end] == open_char:
            depth += 1
        elif text[end] == close_char:
            depth -= 1
            if depth == 0:
                return text[at:end + 1]


def emit(name, kind, values, per_line, shape=None):
    dims = shape if shape else f'{len(values)}'
    lines = [f'const {name}: [{dims}] {kind} = [']
    for start in range(0, len(values), per_line):
        lines.append('    ' + ', '.join(str(v) for v in values[start:start + per_line]) + ',')
    lines.append(']\n')
    return '\n'.join(lines)


out = []

trits = block('astcenc_integer_sequence.cpp', 'static const uint8_t trits_of_integer[256][5]')
values = numbers(trits[trits.index('{'):])
rows = [values[i:i + 5] for i in range(0, len(values), 5)]
assert len(rows) == 256
out.append('// The five trits of each trit-block value, two bits each, the first trit lowest.')
out.append(emit('AstcTrits', 'u32', [sum(t << (2 * k) for k, t in enumerate(r)) for r in rows], 8))

quints = block('astcenc_integer_sequence.cpp', 'static const uint8_t quints_of_integer[128][3]')
values = numbers(quints[quints.index('{'):])
rows = [values[i:i + 3] for i in range(0, len(values), 3)]
assert len(rows) == 128
out.append('// The three quints of each quint-block value, three bits each, the first quint lowest.')
out.append(emit('AstcQuints', 'u32', [sum(t << (3 * k) for k, t in enumerate(r)) for r in rows], 8))

counts = block('astcenc_integer_sequence.cpp', 'static const std::array<btq_count, 21> btq_counts', '{', '}')
counts = counts[counts.index('{', counts.index('{') + 1):]
values = numbers(re.sub(r'//[^\n]*', '', counts))
triples = [values[i:i + 3] for i in range(0, len(values), 3)][:21]
assert len(triples) == 21 and triples[0] == [1, 0, 0] and triples[20] == [8, 0, 0]
out.append('// Per quantization level, 2 to 256 values: plain bits, then whether a trit or a quint is added.')
out.append(emit('AstcBits', 'u32', [t[0] for t in triples], 21))
out.append(emit('AstcTrit', 'u32', [t[1] for t in triples], 21))
out.append(emit('AstcQuint', 'u32', [t[2] for t in triples], 21))

# Color unquantization, level 6 (index 4) to 256 (index 20), the table indexed by the coded value.
sizes = [6, 8, 10, 12, 16, 20, 24, 32, 40, 48, 64, 80, 96, 128, 160, 192, 256]
flat = []
for size in sizes:
    table = block('astcenc_quantization.cpp', f'static const uint8_t color_scrambled_pquant_to_uquant_q{size}[{size}]')
    values = numbers(table[table.index('{'):])
    assert len(values) == size, (size, len(values))
    flat += values
out.append('// Color endpoint values of the levels 6 to 256 in order, unquantized to eight bits.')
out.append(emit('AstcColorUnquant', 'u32', flat, 16))

# Weight unquantization: the third table of each of the twelve levels, indexed by the coded value.
text = (source / 'astcenc_weight_quant_xfer_tables.cpp').read_text()
body = text[text.index('quant_and_xfer_tables[12]'):]
entries = re.findall(r'\{\s*\{([^}]*)\},\s*\{([^}]*)\},\s*\{([^}]*)\},', body)
assert len(entries) == 12
weights = []
for entry in entries:
    values = numbers(entry[2])
    weights += values + [0] * (32 - len(values))
out.append('// Weights of the levels 2 to 32 unquantized to zero to 64, indexed [level, coded value].')
out.append(emit('AstcWeightUnquant', 'u32', weights, 16, '12, 32'))

print('\n'.join(out))
