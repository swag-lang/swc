"""Render baked hairstyle clips in Prism and encode them with FFmpeg."""

import argparse
import json
from math import ceil
from pathlib import Path
import struct
import subprocess


CAMERAS = {
    "straight": ((0.022, -0.048, -0.009), 0.66),
    "wavy": ((0.025, -0.056, -0.009), 0.69),
    "curly": ((0.024, -0.012, -0.009), 0.67),
    "coily": ((0.012, -0.011, -0.009), 0.60),
    "braided": ((0.011, -0.073, -0.009), 0.73),
}


def studio(path):
    width, height = 32, 16
    radiance = (0.13, 0.17, 0.23) * (width * height)
    path.write_bytes(f"PF\n{width} {height}\n-1.0\n".encode() + struct.pack(f"<{len(radiance)}f", *radiance))


def capture(args, style, environment):
    source = args.fixtures.resolve() / style
    output = args.output.resolve() / style
    output.mkdir()
    metadata = json.loads((source / "fixture.json").read_text())
    target, distance = CAMERAS[style]
    asset = source / f"{args.clip}.usdc"
    if not asset.is_file():
        asset = source / f"{args.clip}.usda"
    if not asset.is_file():
        raise FileNotFoundError(f"No {args.clip} clip in {source}")
    fps = args.fps or metadata["fps"]
    num_frames = ceil(metadata["frames"] * fps / metadata["fps"])
    cmd = [
        str(args.driver.resolve()),
        str(asset),
        str(output / "shot.png"),
        str(args.width),
        str(args.height),
        "2",
        "-target",
        *map(str, target),
        "-distance",
        str(distance),
        "-radius",
        ".30",
        "-yaw",
        "23",
        "-pitch",
        "5",
        "-fov",
        "38",
        "-environment",
        str(environment),
        "-background-mode",
        "Environment",
        "-environment-intensity",
        ".55",
        "-exposure",
        ".75",
        "-samples",
        str(args.samples),
        "-motion",
        "Clip",
        "-clip",
        "0",
        "-motion-sequence",
        "true",
        "-motion-fps",
        str(fps),
        "-motion-frames",
        str(num_frames),
    ]
    log_file = output / "render.log"
    with log_file.open("w", encoding="utf-8") as log:
        subprocess.run(cmd, check=True, stdout=log, stderr=subprocess.STDOUT)
    expected = [output / f"shot.frame.{i}.png" for i in range(num_frames)]
    if not all(path.is_file() for path in expected):
        raise RuntimeError(f"{style} did not capture all {num_frames} frames. See {log_file}")
    subprocess.run(
        [
            "ffmpeg",
            "-v",
            "error",
            "-y",
            "-framerate",
            str(fps),
            "-i",
            str(output / "shot.frame.%d.png"),
            "-frames:v",
            str(num_frames),
            "-an",
            "-c:v",
            "libx264",
            "-crf",
            "18",
            "-pix_fmt",
            "yuv420p",
            "-movflags",
            "+faststart",
            str(output / f"{style}.mp4"),
        ],
        check=True,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--driver", required=True, type=Path)
    parser.add_argument("--fixtures", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--styles", nargs="+", choices=CAMERAS, default=list(CAMERAS))
    parser.add_argument("--width", type=int, default=512)
    parser.add_argument("--height", type=int, default=512)
    parser.add_argument("--samples", type=int, choices=[1, 4], default=4)
    parser.add_argument("--clip", choices=["wind", "turn"], default="wind", help="USD clip file to capture")
    parser.add_argument("--fps", type=int, help="sample the USD clip at this video rate")
    args = parser.parse_args()
    if args.width < 2 or args.height < 2 or args.width % 2 or args.height % 2:
        parser.error("use positive even image dimensions")
    if args.fps is not None and args.fps < 1:
        parser.error("--fps must be positive")
    args.output.mkdir(parents=True, exist_ok=True)
    environment = args.output.resolve() / "studio.pfm"
    studio(environment)
    for style in args.styles:
        capture(args, style, environment)


if __name__ == "__main__":
    main()
