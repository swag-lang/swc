"""Compare Swag and FFmpeg single-thread decoding of generated 1080p H.264, HEVC, MPEG-2, MPEG-4, VP8 and VP9 streams.

Requires ffmpeg with libx264, libx265 and libvpx on PATH. Streams are generated once into the work
directory, then each decoder runs in alternating rounds so machine drift hits both equally.
The reported figure is the best of the rounds, in milliseconds per picture.
"""

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

SOURCE = 'testsrc2=size=1920x1080:rate=30,noise=alls=8:allf=t'
# Each stream is named by the extension the reader selects its demuxer with.
STREAMS = {
    'h264': ('h264', ['-c:v', 'libx264', '-preset', 'medium', '-crf', '23', '-bf', '2']),
    'h265': ('hevc', ['-c:v', 'libx265', '-preset', 'medium', '-crf', '25', '-x265-params', 'log-level=error']),
    'm2v': ('mpeg2video', ['-c:v', 'mpeg2video', '-q:v', '5', '-bf', '2']),
    'mpeg4.avi': ('avi', ['-c:v', 'mpeg4', '-q:v', '4', '-bf', '2']),
    'vp8.webm': ('webm', ['-c:v', 'libvpx', '-b:v', '6M', '-deadline', 'good', '-cpu-used', '4', '-auto-alt-ref', '0']),
    'vp9.webm': ('webm', ['-c:v', 'libvpx-vp9', '-b:v', '4M', '-deadline', 'good', '-cpu-used', '4', '-row-mt', '1']),
}


def generate(work, name, muxer, codec_args, seconds):
    path = work / f'stream_1080.{name}'
    if not path.exists():
        subprocess.run(['ffmpeg', '-hide_banner', '-loglevel', 'error', '-y', '-f', 'lavfi', '-i', SOURCE,
                        '-t', str(seconds), *codec_args, '-pix_fmt', 'yuv420p', '-f', muxer, str(path)], check=True)
    return path


def swag_ms(exe, stream, rounds, frames):
    # One runtime worker keeps the comparison with single-thread FFmpeg fair.
    env = {**os.environ, 'SWAG_RUNTIME_THREADS': '1'}
    out = subprocess.run([exe, str(stream), str(rounds)], check=True, capture_output=True, text=True, env=env).stdout
    return int(out.split()[-1]) / 1e6 / (rounds * frames)


def ffmpeg_ms(stream, frames):
    out = subprocess.run(['ffmpeg', '-hide_banner', '-benchmark', '-threads', '1', '-i', str(stream), '-f', 'null', '-'],
                         check=True, capture_output=True, text=True).stderr
    match = re.search(r'bench: utime=([\d.]+)s', out)
    return float(match[1]) * 1000 / frames


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--exe', required=True, help='video-benchmark executable built with --build-cfg release')
    parser.add_argument('--work-dir', type=Path, required=True, help='directory outside the checkout for the generated streams')
    parser.add_argument('--seconds', type=int, default=3)
    parser.add_argument('--passes', type=int, default=5, help='alternating Swag/FFmpeg passes')
    parser.add_argument('--stream', action='append', choices=sorted(STREAMS), help='stream to measure; repeat to select several (default: all)')
    args = parser.parse_args()
    args.work_dir.mkdir(parents=True, exist_ok=True)
    frames = args.seconds * 30
    for name in args.stream or STREAMS:
        muxer, codec_args = STREAMS[name]
        stream = generate(args.work_dir, name, muxer, codec_args, args.seconds)
        swag, ffmpeg = [], []
        for _ in range(args.passes):
            swag.append(swag_ms(args.exe, stream, 2, frames))
            ffmpeg.append(ffmpeg_ms(stream, frames))
        print(f'{name}: swag {min(swag):.3f} ms/picture, ffmpeg {min(ffmpeg):.3f} ms/picture, '
              f'ratio {min(swag) / min(ffmpeg):.2f}  (swag {sorted(swag)}, ffmpeg {sorted(ffmpeg)})')


if __name__ == '__main__':
    sys.exit(main())
