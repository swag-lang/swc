"""Fetch the pinned 3D scene corpus, render it with Prism, and compare with reference images."""

import argparse
import hashlib
import html
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import time
import urllib.parse
import urllib.request


MANIFEST = Path(__file__).with_name("scenes.json")


def load_manifest():
    with MANIFEST.open(encoding="utf-8") as stream:
        return json.load(stream)


def source_url(manifest, relative):
    source = manifest["source"]
    base = source["repository"].replace("https://github.com/", "https://raw.githubusercontent.com/")
    return f"{base}/{source['commit']}/Models/{urllib.parse.quote(relative)}"


def file_sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def selected_scenes(manifest, args):
    scenes = manifest["scenes"]
    if args.tier:
        known = {tier["name"] for tier in manifest["tiers"]}
        unknown = set(args.tier) - known
        if unknown:
            raise ValueError(f"unknown tiers: {', '.join(sorted(unknown))}")
        scenes = [scene for scene in scenes if scene["tier"] in args.tier]
    if args.scene:
        known = {scene["name"] for scene in manifest["scenes"]}
        unknown = set(args.scene) - known
        if unknown:
            raise ValueError(f"unknown scenes: {', '.join(sorted(unknown))}")
        scenes = [scene for scene in scenes if scene["name"] in args.scene]
    return scenes


def scene_key(scene):
    return f"{scene['name']}/{scene['variant']}"


def fetch_checked(manifest, corpus, relative, digest):
    path = corpus / relative
    if path.exists() and file_sha256(path) == digest:
        return path
    path.parent.mkdir(parents=True, exist_ok=True)
    partial = path.with_name(path.name + ".part")
    with urllib.request.urlopen(source_url(manifest, relative), timeout=600) as response, partial.open("wb") as stream:
        while chunk := response.read(1 << 20):
            stream.write(chunk)
    observed = file_sha256(partial)
    if observed != digest:
        partial.unlink()
        raise ValueError(f"{relative}: unexpected SHA-256 {observed}")
    partial.replace(path)
    return path


def prepare(args, manifest):
    scenes = selected_scenes(manifest, args)
    for index, scene in enumerate(scenes, 1):
        for name, digest in scene["files"].items():
            fetch_checked(manifest, args.corpus, f"{scene_key(scene)}/{name}", digest)
        reference = scene.get("reference")
        if reference:
            fetch_checked(manifest, args.corpus, f"{scene['name']}/{reference['file']}", reference["sha256"])
        print(f"[{index}/{len(scenes)}] {scene_key(scene)} ok", flush=True)


def parse_result(line):
    words = line.split()
    if not words:
        return {"status": "error", "stage": "process", "message": "no output"}
    if words[0] == "error":
        return {"status": "error", "stage": words[1] if len(words) > 1 else "", "message": " ".join(words[2:])}
    result = {"status": "ok"}
    for word in words[1:]:
        key, _, value = word.partition("=")
        result[key] = int(value) if value.isdigit() else value
    return result


def run(args, manifest):
    scenes = selected_scenes(manifest, args)
    args.output.mkdir(parents=True, exist_ok=True)
    results = []
    for index, scene in enumerate(scenes, 1):
        entry = args.corpus / scene_key(scene) / scene["entry"]
        image = args.output / f"{scene['name']}.{scene['variant']}.png"
        started = time.monotonic()
        try:
            process = subprocess.run([str(args.driver), str(entry), str(image), str(args.width), str(args.height),
                                      str(args.frames)], capture_output=True, text=True, timeout=args.timeout)
            lines = [line for line in process.stdout.splitlines() if line.startswith(("ok", "error"))]
            result = parse_result(lines[-1] if lines else "")
            if process.returncode != 0 and result["status"] == "ok":
                result = {"status": "error", "stage": "process", "message": f"exit code {process.returncode}"}
            if result["status"] == "error" and not result["message"]:
                result["message"] = (process.stderr.strip().splitlines() or [""])[-1]
        except subprocess.TimeoutExpired:
            result = {"status": "error", "stage": "process", "message": f"timeout after {args.timeout} s"}
        result.update({"scene": scene["name"], "variant": scene["variant"], "tier": scene["tier"],
                       "wall_s": round(time.monotonic() - started, 3)})
        if result["status"] == "ok":
            result["image"] = image.name
        results.append(result)
        status = result["status"] if result["status"] == "ok" else f"error {result['stage']}: {result['message']}"
        print(f"[{index}/{len(scenes)}] {scene_key(scene)} {status}", flush=True)
    report = {"platform": platform.platform(), "width": args.width, "height": args.height, "frames": args.frames,
              "driver": str(args.driver), "results": results}
    with (args.output / "results.json").open("w", encoding="utf-8") as stream:
        json.dump(report, stream, indent=2)
        stream.write("\n")
    write_html(manifest, report, args)


def write_html(manifest, report, args):
    scenes = {scene_key(scene): scene for scene in manifest["scenes"]}
    rows = []
    for tier in manifest["tiers"]:
        tier_results = [r for r in report["results"] if r["tier"] == tier["name"]]
        if not tier_results:
            continue
        rows.append(f"<h2>{html.escape(tier['name'])}</h2><p>{html.escape(tier['description'])}</p>")
        for result in tier_results:
            scene = scenes[f"{result['scene']}/{result['variant']}"]
            reference = scene.get("reference")
            reference_path = args.corpus / scene["name"] / reference["file"] if reference else None
            left = (f"<img src='{html.escape(reference_path.as_uri())}'>" if reference_path and reference_path.exists()
                    else "<div class='none'>no reference</div>")
            if result["status"] == "ok":
                right = f"<img src='{html.escape(result['image'])}'>"
                facts = (f"import {result['import_us'] / 1000:.1f} ms, first frame {result['first_frame_us'] / 1000:.1f} ms, "
                         f"frame {result['frame_median_us'] / 1000:.2f} ms median, {result['triangles']} triangles, "
                         f"{result['materials']} materials, {result['images']} images")
            else:
                right = "<div class='none'>failed</div>"
                facts = f"{html.escape(result['stage'])}: {html.escape(result['message'])}"
            extensions = ", ".join(scene["extensionsUsed"]) or "core only"
            rows.append(f"<div class='scene'><h3>{html.escape(result['scene'])} <small>{html.escape(result['variant'])}"
                        f"</small></h3><p>{facts}<br>Extensions: {html.escape(extensions)}</p>"
                        f"<div class='pair'>{left}{right}</div></div>")
    page = ("<!DOCTYPE html><html><head><meta charset='utf-8'><title>Prism render benchmark</title><style>"
            "body{font-family:sans-serif;background:#16171a;color:#ddd;margin:2em}"
            ".pair{display:grid;grid-template-columns:1fr 1fr;gap:8px}.pair img{width:100%}"
            ".none{border:1px dashed #555;display:flex;align-items:center;justify-content:center;min-height:120px}"
            "small{color:#888}</style></head><body><h1>Prism render benchmark</h1>"
            f"<p>{html.escape(report['platform'])}, {report['width']}x{report['height']}, {report['frames']} frames. "
            "Left: reference image published with the model. Right: Prism.</p>" + "".join(rows) + "</body></html>")
    (args.output / "report.html").write_text(page, encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("prepare", "run"):
        command = commands.add_parser(name)
        command.add_argument("--corpus", type=Path, required=True, help="external directory holding the scenes")
        command.add_argument("--tier", action="append", help="select a tier; repeatable")
        command.add_argument("--scene", action="append", help="select a scene by name; repeatable")
    run_parser = commands.choices["run"]
    run_parser.add_argument("--driver", type=Path, required=True, help="the prismbench executable")
    run_parser.add_argument("--output", type=Path, required=True, help="directory for images and reports")
    run_parser.add_argument("--width", type=int, default=1280)
    run_parser.add_argument("--height", type=int, default=720)
    run_parser.add_argument("--frames", type=int, default=30, help="steady frames measured after the first")
    run_parser.add_argument("--timeout", type=int, default=600, help="seconds allowed per scene")
    args = parser.parse_args()
    manifest = load_manifest()
    if args.command == "prepare":
        prepare(args, manifest)
    else:
        run(args, manifest)


if __name__ == "__main__":
    sys.exit(main())
