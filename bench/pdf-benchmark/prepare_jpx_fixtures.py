"""Recreates the public zoo1 PDF fixtures without re-encoding the JP2 stream."""

import argparse
import hashlib
from pathlib import Path
import urllib.request


URL = ('https://raw.githubusercontent.com/uclouvain/openjpeg-data/'
       '39524bd3a601d90ed8e0177559400d23945f96a9/input/conformance/zoo1.jp2')
SHA256 = '42e767e42436649b3ee0dc3589af02501cf4592b81ff7d70201cc10b223bbc00'
WIDTH, HEIGHT = 3906, 2602


def stream(dictionary, payload):
    length = f'/Length {len(payload)}'.encode()
    return b'<< ' + dictionary + b' ' + length + b' >>\nstream\n' + payload + b'\nendstream'


def create_pdf(jp2, content):
    media_box = f'/MediaBox [0 0 {WIDTH} {HEIGHT}]'.encode()
    dimensions = f'/Width {WIDTH} /Height {HEIGHT}'.encode()
    objects = (
        b'<< /Type /Catalog /Pages 2 0 R >>',
        b'<< /Type /Pages /Count 1 /Kids [3 0 R] >>',
        b'<< /Type /Page /Parent 2 0 R ' + media_box
        + b' /Resources << /XObject << /Zoo 4 0 R >> >> /Contents 5 0 R >>',
        stream(b'/Type /XObject /Subtype /Image /Filter /JPXDecode /Interpolate true ' + dimensions, jp2),
        stream(b'', content),
    )
    data = bytearray(b'%PDF-1.7\n%\xeb\xe9\xf6\xef\n')
    addresses = []
    for number, item in enumerate(objects, 1):
        addresses.append(len(data))
        data += f'{number} 0 obj\n'.encode() + item + b'\nendobj\n'
    xref = len(data)
    count = len(objects) + 1
    data += f'xref\n0 {count}\n0000000000 65535 f \n'.encode()
    for address in addresses:
        data += f'{address:010d} 00000 n \n'.encode()
    data += f'trailer\n<< /Size {count} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n'.encode()
    return data


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    parser.add_argument('--jp2', type=Path, help='Use an already downloaded zoo1.jp2.')
    args = parser.parse_args()
    args.directory.mkdir(parents=True, exist_ok=True)
    local = args.directory / 'zoo1.jp2'
    if args.jp2 or local.is_file():
        payload = (args.jp2 or local).read_bytes()
    else:
        with urllib.request.urlopen(URL, timeout=30) as reply:
            payload = reply.read(8 * 1024 * 1024)
    if hashlib.sha256(payload).hexdigest() != SHA256:
        raise ValueError('zoo1.jp2 differs from the pinned input')
    if args.jp2 is None and not local.exists():
        local.write_bytes(payload)

    content = f'q {WIDTH} 0 0 {HEIGHT} 0 0 cm /Zoo Do Q\n'.encode()
    (args.directory / 'zoo1.pdf').write_bytes(create_pdf(payload, content))
    half_width, half_height = WIDTH // 2, HEIGHT // 2
    repeated = ''.join(f'q {half_width} 0 0 {half_height} {x} {y} cm /Zoo Do Q\n'
                       for (x, y) in ((0, 0), (half_width, 0), (0, half_height), (half_width, half_height)))
    (args.directory / 'zoo1-repeat.pdf').write_bytes(create_pdf(payload, repeated.encode()))


if __name__ == '__main__':
    main()
