"""Compare the GPU time of each Prism pass between its GLSL shaders and its Swag ones.

Runs of the two languages alternate, so that a change of the clock of the GPU touches both. Each figure is the
median over the rounds of the median over the last frames. The spread is that of the GLSL rounds, in percent: a
difference below it proves nothing. A pass whose shaders are still in GLSL alone runs the same code twice, and
shows the noise of the machine.
"""
import argparse
import json
import os
import statistics
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FIXTURES = ROOT / "std/modules/prism/tests/fixtures/glb"
LIGHTING = ("-gi true -screen-space true -anti-aliasing true -samples 1 -traced-reflections true "
            "-traced-shadows true -traced-occlusion true -fog true").split()
# The screen-space occlusion and the shadow maps, which the traced ones replace above.
SCREEN = "-gi true -screen-space true -anti-aliasing true -samples 1".split()
SCENES = {
    "gallery": ("pbr-material-gallery.glb", LIGHTING),
    "gallery-screen": ("pbr-material-gallery.glb", SCREEN),
    "forge-mirror": ("forge-mirror.glb", LIGHTING),
    "arcade-glow": ("arcade-glow.glb", LIGHTING),
    "ultra": ("pbr-material-gallery.glb", ["-quality", "UltraHigh"]),
}


def run(arguments, scene, language, output):
    """Return the profile of one run, or stop with what the driver printed."""
    name, options = SCENES[scene]
    command = [str(arguments.driver), str(FIXTURES / name), str(output), *map(str, arguments.size),
               str(arguments.frames), "-camera-index", "0", *options, "-cache-directory", str(arguments.output / "cache")]
    result = subprocess.run(command, env={**os.environ, "SWAG_PRISM_LANGUAGE": language}, capture_output=True, text=True)
    lines = [line for line in result.stdout.splitlines() if line.startswith("profile ")]
    if result.returncode or not lines:
        sys.exit(f"{scene} in {language} failed:\n{result.stdout[-2000:]}\n{result.stderr[-2000:]}")
    return json.loads(lines[-1][len("profile "):])


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--driver", type=Path, required=True, help="the prismbench executable")
    parser.add_argument("--output", type=Path, required=True, help="directory of the images, the profiles and the report")
    parser.add_argument("--rounds", type=int, default=5, help="pairs of runs for each scene")
    parser.add_argument("--frames", type=int, default=400)
    parser.add_argument("--size", type=int, nargs=2, default=(1920, 1080), metavar=("WIDTH", "HEIGHT"))
    parser.add_argument("--scene", action="append", choices=SCENES, help="only this scene; repeat for several")
    arguments = parser.parse_args()
    arguments.driver = arguments.driver.resolve()
    arguments.output = arguments.output.resolve()
    arguments.output.mkdir(parents=True, exist_ok=True)

    report = []
    for scene in arguments.scene or SCENES:
        # A first run of each compiles the shaders.
        profiles = {"glsl": [], "swag": []}
        for language in profiles:
            run(arguments, scene, language, arguments.output / f"{scene}-{language}.png")
        for index in range(arguments.rounds):
            for language in ("glsl", "swag") if index % 2 == 0 else ("swag", "glsl"):
                profiles[language].append(run(arguments, scene, language, arguments.output / f"{scene}-{language}.png"))
        (arguments.output / f"{scene}.json").write_text(json.dumps(profiles))

        first = profiles["glsl"][0]
        report += [f"## {scene}, {first.get('device', 'unnamed device')}", "",
                   "| pass | GLSL ms | Swag ms | Swag / GLSL | spread |", "|---|---:|---:|---:|---:|"]
        rows = []
        for name in ["whole frame", *first["passes"]]:
            times = {}
            for language, runs in profiles.items():
                found = [p["gpu"] if name == "whole frame" else p["passes"].get(name) for p in runs]
                times[language] = [timing["median"] for timing in found if timing]
            if not times["glsl"] or not times["swag"]:
                continue
            glsl, swag = (statistics.median(times[language]) for language in ("glsl", "swag"))
            spread = (max(times["glsl"]) - min(times["glsl"])) / glsl * 100 if glsl else 0
            rows.append((glsl, f"| {name} | {glsl:.4f} | {swag:.4f} | {swag / glsl if glsl else 1:.3f} | {spread:.0f} % |"))
        report += [row for _, row in sorted(rows, reverse=True)] + [""]
        (arguments.output / "report.md").write_text("\n".join(report))
        print("\n".join(report[-len(rows) - 5:]), flush=True)


if __name__ == "__main__":
    main()
