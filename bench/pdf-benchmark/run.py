"""Fetch pinned PDFs and compare Swag's CPU bitmap path with PDFium."""

import argparse
import ctypes
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import random
import resource
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
import urllib.request
import zlib


MANIFEST = Path(__file__).with_name("fixtures.json")
STAGES = ("open", "load", "render")


def check_digest(path, entry):
    with path.open("rb") as stream:
        observed = hashlib.file_digest(stream, "sha256").hexdigest()
    if observed != entry["sha256"]:
        raise ValueError(f"{path}: unexpected SHA-256 {observed}")


def file_sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def selected_fixtures(entries, names):
    if not names:
        return entries
    unknown = set(names) - {entry["file"] for entry in entries}
    if unknown:
        raise ValueError(f"unknown PDF fixtures: {', '.join(sorted(unknown))}")
    return [entry for entry in entries if entry["file"] in names]


def prepare(args, entries):
    args.corpus.mkdir(parents=True, exist_ok=True)
    for entry in selected_fixtures(entries, args.file):
        path = args.corpus / entry["file"]
        if path.exists():
            check_digest(path, entry)
            continue
        url = entry.get("url")
        local = None
        if not url:
            folder = args.filesamples if entry["source"] == "FileSamples" else args.local_fixtures
            if folder is not None:
                local = folder / path.name
            if local is None or not local.is_file():
                continue

        with tempfile.TemporaryDirectory(dir=args.corpus) as temporary:
            staged = Path(temporary) / path.name
            if url:
                with urllib.request.urlopen(url, timeout=60) as response, staged.open("wb") as output:
                    shutil.copyfileobj(response, output)
            else:
                shutil.copyfile(local, staged)
            check_digest(staged, entry)
            staged.replace(path)


def get_swag_samples(executable, path, page_index, side, samples):
    try:
        program = subprocess.run([executable, path, str(page_index), str(side), str(samples)],
                                 capture_output=True, text=True, timeout=180)
    except subprocess.TimeoutExpired:
        return {"error": "Swag worker exceeded 180 s"}
    if program.returncode:
        return {"error": f"Swag exited with {program.returncode}",
                "diagnostic": (program.stderr or program.stdout).strip()}

    output = []
    for line in program.stdout.splitlines():
        fields = line.split()
        if not fields:
            continue
        if fields[0] == "error":
            if output:
                raise RuntimeError(f"{path.name}: Swag failed after producing samples")
            return {"error": line.removeprefix("error ")}
        tag, *numbers = fields
        frequency, opened, loaded, rendered, width, height, crc, ink, text, paths, images = map(int, numbers)
        if tag != "ok" or not frequency or not (0 < width <= side + 1 and 0 < height <= side + 1):
            raise ValueError(f"{path.name}: unexpected Swag measurement {line}")
        times = [tick * 1_000_000_000 // frequency for tick in (opened, loaded, rendered)]
        output.append((times, {"width": width, "height": height, "crc32": crc, "ink_samples": ink,
                               "objects": {"text": text, "path": paths, "image": images}}))
    if len(output) != samples:
        raise ValueError(f"{path.name}: expected {samples} Swag samples, got {len(output)}")
    return validate_samples(output, path, "Swag")


def get_pdfium_samples(pdf, path, page_index, side, samples):
    encoded_path = os.fsencode(path)
    clock = time.process_time_ns
    output = []
    for iteration in range(samples + 1):
        begin = clock()
        document = pdf.FPDF_LoadDocument(encoded_path, None)
        if not document:
            return {"error": f"open PDFium error {pdf.FPDF_GetLastError()}"}
        page = bitmap = None
        try:
            opened = clock()
            page = pdf.FPDF_LoadPage(document, page_index)
            if not page:
                return {"error": f"load PDFium error {pdf.FPDF_GetLastError()}"}
            loaded = clock()

            page_width = pdf.FPDF_GetPageWidthF(page)
            page_height = pdf.FPDF_GetPageHeightF(page)
            if min(page_width, page_height) <= 0 or not all(map(math.isfinite, (page_width, page_height))):
                return {"error": "render invalid page dimensions"}
            scale = ctypes.c_float(side / max(page_width, page_height)).value
            width = max(1, math.ceil(ctypes.c_float(page_width * scale).value))
            height = max(1, math.ceil(ctypes.c_float(page_height * scale).value))
            bitmap = pdf.FPDFBitmap_CreateEx(width, height, pdf.FPDFBitmap_BGRA, None, 0)
            if not bitmap:
                return {"error": "render could not allocate PDFium bitmap"}
            if not pdf.FPDFBitmap_FillRect(bitmap, 0, 0, width, height, 0xffffffff):
                return {"error": "render could not clear PDFium bitmap"}
            pdf.FPDF_RenderPageBitmap(bitmap, page, 0, 0, width, height, 0, 0)
            rendered = clock()

            if iteration:
                if pdf.FPDFBitmap_GetStride(bitmap) != width * 4:
                    raise ValueError(f"{path.name}: unexpected PDFium stride")
                pixels = ctypes.string_at(pdf.FPDFBitmap_GetBuffer(bitmap), width * height * 4)
                ink = 0
                for y in range(32):
                    row = (y * height // 32) * width * 4
                    for x in range(32):
                        pixel = row + (x * width // 32) * 4
                        ink += pixels[pixel:pixel + 3] != b"\xff\xff\xff"

                object_names = {pdf.FPDF_PAGEOBJ_TEXT: "text", pdf.FPDF_PAGEOBJ_PATH: "path",
                                pdf.FPDF_PAGEOBJ_IMAGE: "image", pdf.FPDF_PAGEOBJ_FORM: "form"}
                objects = {}
                for index in range(pdf.FPDFPage_CountObjects(page)):
                    kind = pdf.FPDFPageObj_GetType(pdf.FPDFPage_GetObject(page, index))
                    name = object_names.get(kind, "other")
                    objects[name] = objects.get(name, 0) + 1
                output.append(([opened - begin, loaded - opened, rendered - loaded],
                               {"width": width, "height": height, "crc32": zlib.crc32(pixels),
                                "ink_samples": ink, "objects": objects}))
        finally:
            if bitmap:
                pdf.FPDFBitmap_Destroy(bitmap)
            if page:
                pdf.FPDF_ClosePage(page)
            pdf.FPDF_CloseDocument(document)
    return validate_samples(output, path, "PDFium")


def get_pdfium_isolated(path, page_index, side, samples):
    command = [sys.executable, __file__, "--pdfium-worker", path,
               str(page_index), str(side), str(samples)]
    try:
        result = subprocess.run(command, capture_output=True, text=True, timeout=180)
    except subprocess.TimeoutExpired:
        return {"error": "PDFium worker exceeded 180 s"}
    if result.returncode:
        return {"error": f"PDFium worker exited with {result.returncode}",
                "diagnostic": (result.stderr or result.stdout).strip()}
    return json.loads(result.stdout)


def get_swag_save_samples(executable, path, output_path, samples):
    try:
        program = subprocess.run([executable, path, output_path, str(samples)],
                                 capture_output=True, text=True, timeout=180)
    except subprocess.TimeoutExpired:
        return {"error": "Swag save worker exceeded 180 s"}
    if program.returncode:
        return {"error": f"Swag save worker exited with {program.returncode}"}

    measurements = []
    for line in program.stdout.splitlines():
        fields = line.split()
        if not fields:
            continue
        if fields[0] == "error":
            return {"error": "save worker reported " + " ".join(fields[1:3])}
        if len(fields) != 6 or fields[0] != "ok":
            raise ValueError(f"{path.name}: unexpected Swag save measurement {line}")
        _, frequency, prepared, elapsed, size, pages = fields
        frequency, prepared, elapsed, size, pages = map(int, (frequency, prepared, elapsed, size, pages))
        if not frequency or size <= 0 or pages <= 0:
            raise ValueError(f"{path.name}: invalid Swag save measurement {line}")
        measurements.append((prepared * 1_000_000_000 // frequency,
                             elapsed * 1_000_000_000 // frequency, size, pages))
    if len(measurements) != samples:
        raise ValueError(f"{path.name}: expected {samples} Swag save samples, got {len(measurements)}")
    if any((size, pages) != (measurements[0][2], measurements[0][3])
           for _, _, size, pages in measurements):
        raise ValueError(f"{path.name}: Swag changed output size or page count within a batch")
    if not output_path.is_file() or output_path.stat().st_size != measurements[-1][2]:
        raise ValueError(f"{path.name}: Swag save worker did not write its validated output")
    return {"prepare_ns": [measurements[0][0]],
            "save_ns": [measurement[1] for measurement in measurements],
            "output_bytes": measurements[-1][2], "page_count": measurements[-1][3],
            "output_sha256": file_sha256(output_path)}


def get_pdfium_save_isolated(path, output_path, samples):
    command = [sys.executable, __file__, "--pdfium-save-worker",
               str(path), str(output_path), str(samples)]
    try:
        result = subprocess.run(command, capture_output=True, text=True, timeout=180)
    except subprocess.TimeoutExpired:
        return {"error": "PDFium save worker exceeded 180 s"}
    if result.returncode:
        return {"error": f"PDFium save worker exited with {result.returncode}"}
    measured = json.loads(result.stdout)
    if "error" not in measured:
        if not output_path.is_file() or output_path.stat().st_size != measured["output_bytes"]:
            raise ValueError(f"{path.name}: PDFium save worker did not write its validated output")
        measured["output_sha256"] = file_sha256(output_path)
    return measured


def public_save_fixtures(entries, names):
    fixtures = selected_fixtures(entries, names) if names else entries
    private = [entry["file"] for entry in fixtures if not entry.get("url")]
    if names and private:
        raise ValueError(f"save comparisons accept pinned public fixtures only: {', '.join(private)}")
    return [entry for entry in fixtures if entry.get("url")]


def compare_saves(args, entries):
    import pypdfium2 as pdfium2

    if args.cpu is not None:
        os.sched_setaffinity(0, {args.cpu})
    engines = {"swag": args.candidate.resolve(), "pdfium": None}
    if args.baseline:
        engines["baseline"] = args.baseline.resolve()
    for executable in engines.values():
        if executable is not None and not executable.is_file():
            raise ValueError(f"missing Swag executable: {executable}")

    cases = []
    for entry in public_save_fixtures(entries, args.file):
        path = (args.corpus / entry["file"]).resolve()
        if not path.is_file():
            raise ValueError(f"missing public fixture {path}; run prepare for this file")
        check_digest(path, entry)
        cases.append({"file": entry["file"], "source": entry["source"],
                      "workload": entry["workload"], "sha256": entry["sha256"],
                      "input_bytes": path.stat().st_size, "results": {}})
    if not cases:
        raise ValueError("no pinned public PDF fixtures were selected")

    random_order = random.Random(73)
    for batch in range(args.batches):
        order = list(cases)
        random_order.shuffle(order)
        for case in order:
            path = args.corpus / case["file"]
            engine_order = list(engines)
            random_order.shuffle(engine_order)
            for engine in engine_order:
                if "error" in case["results"].get(engine, {}):
                    continue
                with tempfile.TemporaryDirectory(prefix="swag-pdf-save-") as temporary:
                    output_path = Path(temporary) / "saved.pdf"
                    executable = engines[engine]
                    if executable is None:
                        measured = get_pdfium_save_isolated(path, output_path, args.samples)
                    else:
                        measured = get_swag_save_samples(executable, path, output_path, args.samples)
                previous = case["results"].get(engine)
                if previous is None:
                    if "error" not in measured:
                        measured["outputs"] = [{key: measured[key] for key in
                                                ("output_bytes", "output_sha256", "page_count")}]
                    case["results"][engine] = measured
                elif "error" in measured:
                    raise ValueError(f"{path.name}: {engine} rejected a save after a successful batch")
                else:
                    previous["prepare_ns"].extend(measured["prepare_ns"])
                    previous["save_ns"].extend(measured["save_ns"])
                    previous["outputs"].append({key: measured[key] for key in
                                                 ("output_bytes", "output_sha256", "page_count")})
                    for key in ("output_bytes", "output_sha256", "page_count"):
                        previous[key] = measured[key]

        print(f"Completed save batch {batch + 1}/{args.batches}", file=sys.stderr, flush=True)

    for case in cases:
        for engine, result in case["results"].items():
            if "error" in result:
                continue
            if "outputs" not in result:
                result["outputs"] = [{key: result[key] for key in
                                      ("output_bytes", "output_sha256", "page_count")}]
            result["median_ms"] = {"prepare": statistics.median(result["prepare_ns"]) / 1_000_000,
                                   "save": statistics.median(result["save_ns"]) / 1_000_000}
        page_counts = [result["page_count"] for result in case["results"].values()
                       if "page_count" in result]
        case["same_page_count"] = len(page_counts) == len(engines) and len(set(page_counts)) == 1
        print(case["file"], " / ".join(
            f"{engine} {result['median_ms']['save']:.3f} ms, {result['output_bytes']} bytes"
            if "median_ms" in result else f"{engine} {result['error']}"
            for engine, result in case["results"].items()),
              "" if case["same_page_count"] else "(output page counts differ or save failed)")

    affinity = sorted(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else None
    result = {"operation": "full_save", "platform": platform.platform(), "cpu_affinity": affinity,
              "swag_input_preparation": "File.readAllBytes + Document.decode",
              "pdfium_input_preparation": "FPDF_LoadDocument + FPDF_LoadPage for each page",
              "pdfium_save_sink": "Python FPDF_FILEWRITE callback to bytearray; callback time is included",
              "pdfium": str(pdfium2.PDFIUM_INFO), "pypdfium2": str(pdfium2.PYPDFIUM_INFO),
              "clock": "process", "batches": args.batches,
              "samples_per_batch": args.samples, "cases": cases}
    args.output.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")


def get_pdfium_save_samples(pdf, path, output_path, samples):
    decode_begin = time.process_time_ns()
    document = pdf.FPDF_LoadDocument(os.fsencode(path), None)
    if not document:
        return {"error": f"open PDFium error {pdf.FPDF_GetLastError()}"}

    page_count = pdf.FPDF_GetPageCount(document)
    for index in range(page_count):
        page = pdf.FPDF_LoadPage(document, index)
        if not page:
            pdf.FPDF_CloseDocument(document)
            return {"error": f"decode PDFium page error {pdf.FPDF_GetLastError()}"}
        pdf.FPDF_ClosePage(page)
    decoded = time.process_time_ns() - decode_begin

    callback_type = pdf.FPDF_FILEWRITE._fields_[1][1]
    elapsed_samples = []
    saved = None
    for iteration in range(samples + 1):
        buffer = bytearray()

        def write_block(_, data, size):
            try:
                buffer.extend(ctypes.string_at(data, size))
                return 1
            except Exception:
                return 0

        writer = pdf.FPDF_FILEWRITE()
        writer.version = 1
        writer.WriteBlock = callback_type(write_block)
        started = time.process_time_ns()
        success = pdf.FPDF_SaveAsCopy(document, ctypes.byref(writer), 0)
        elapsed = time.process_time_ns() - started
        if not success:
            pdf.FPDF_CloseDocument(document)
            return {"error": f"save PDFium error {pdf.FPDF_GetLastError()}"}
        if iteration:
            elapsed_samples.append(elapsed)
        saved = buffer

    pdf.FPDF_CloseDocument(document)
    output_path.write_bytes(saved)
    reopened = pdf.FPDF_LoadDocument(os.fsencode(output_path), None)
    if not reopened:
        return {"error": f"reopen PDFium output error {pdf.FPDF_GetLastError()}"}
    output_pages = pdf.FPDF_GetPageCount(reopened)
    pdf.FPDF_CloseDocument(reopened)
    if output_pages != page_count:
        return {"error": "PDFium output changed page count"}

    return {"prepare_ns": [decoded], "save_ns": elapsed_samples,
            "output_bytes": len(saved), "page_count": output_pages}


def validate_samples(samples, path, engine):
    first = samples[0][1]
    if any(image != first for _, image in samples):
        raise ValueError(f"{path.name}: {engine} changed output within a batch")
    return {"image": first, "samples_ns": [value for value, _ in samples]}


def compare(args, entries):
    import pypdfium2 as pdfium2

    if args.cpu is not None:
        os.sched_setaffinity(0, {args.cpu})
    engines = {"swag": args.candidate.resolve(), "pdfium": None}
    if args.baseline:
        engines["baseline"] = args.baseline.resolve()
    for name, program in args.extra:
        if name in engines:
            raise ValueError(f"duplicate engine {name}")
        engines[name] = Path(program).resolve()
    for executable in engines.values():
        if executable is not None and not executable.is_file():
            raise ValueError(f"missing Swag executable: {executable}")

    cases = []
    for entry in selected_fixtures(entries, args.file):
        path = (args.corpus / entry["file"]).resolve()
        if not path.exists() and "url" not in entry:
            continue
        check_digest(path, entry)
        for page in entry["pages"][:1] if args.first_pages else entry["pages"]:
            cases.append({**entry, "page": page, "results": {}})
    if not cases:
        raise ValueError("no PDF fixtures were found")

    random_order = random.Random(73)
    for batch in range(args.batches):
        order = list(cases)
        random_order.shuffle(order)
        for case in order:
            path = (args.corpus / case["file"]).resolve()
            order_engines = list(engines)
            random_order.shuffle(order_engines)
            for engine in order_engines:
                if "error" in case["results"].get(engine, {}):
                    continue
                executable = engines[engine]
                params = (path, case["page"] - 1, args.side, args.samples)
                measured = (get_swag_samples(executable, *params) if executable is not None
                            else get_pdfium_isolated(*params))
                previous = case["results"].get(engine)
                if previous is None:
                    case["results"][engine] = measured
                elif "error" in measured:
                    raise ValueError(f"{path.name}: {engine} rejected a page after successful measurement")
                elif previous["image"] != measured["image"]:
                    raise ValueError(f"{path.name}: {engine} changed output between batches")
                else:
                    previous["samples_ns"].extend(measured["samples_ns"])
        print(f"Completed batch {batch + 1}/{args.batches}", file=sys.stderr, flush=True)

    for case in cases:
        case.pop("pages")
        for result in case["results"].values():
            if "samples_ns" not in result:
                continue
            times = result["samples_ns"]
            result["median_ms"] = {stage: statistics.median(values) / 1_000_000
                                   for stage, values in zip(STAGES, zip(*times))}
            result["median_ms"]["total"] = statistics.median(map(sum, times)) / 1_000_000
        images = [result["image"] for result in case["results"].values() if "image" in result]
        case["same_dimensions"] = len(images) == len(engines) and len({
            (image["width"], image["height"]) for image in images}) == 1
        case["same_sampled_ink_presence"] = len(images) == len(engines) and len({
            bool(image["ink_samples"]) for image in images}) == 1
        suffix = ""
        if not case["same_dimensions"]:
            suffix = "(unmatched dimensions or failed render)"
        elif not case["same_sampled_ink_presence"]:
            suffix = "(sampled ink presence differs)"
        print(case["file"], f"p{case['page']}", " / ".join(
            f"{engine} {result['median_ms']['total']:.3f} ms" if "median_ms" in result
            else f"{engine} {result['error']}" for engine, result in case["results"].items()), suffix)

    affinity = sorted(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else None
    result = {"platform": platform.platform(), "cpu_affinity": affinity, "side": args.side,
              "pdfium": str(pdfium2.PDFIUM_INFO), "pypdfium2": str(pdfium2.PYPDFIUM_INFO),
              "clock": "process",
              "batches": args.batches, "samples_per_batch": args.samples, "cases": cases}
    args.output.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")


def positive_count(value):
    result = int(value)
    if not 1 <= result <= 8191:
        raise argparse.ArgumentTypeError("expected an integer in 1..8191")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(required=True)
    fetch = commands.add_parser("prepare")
    fetch.add_argument("--corpus", type=Path, required=True)
    fetch.add_argument("--filesamples", type=Path, help="directory containing the three FileSamples PDFs")
    fetch.add_argument("--local-fixtures", type=Path, help="directory containing the optional generated controls")
    fetch.add_argument("--file", action="append", help="prepare only this manifest filename")
    fetch.set_defaults(action=prepare)
    run = commands.add_parser("compare")
    for arg in ("corpus", "candidate", "output"):
        run.add_argument(f"--{arg}", type=Path, required=True)
    run.add_argument("--baseline", type=Path)
    run.add_argument("--extra", action="append", nargs=2, default=[], metavar=("NAME", "PROGRAM"))
    run.add_argument("--first-pages", action="store_true", help="compare just the first selected page of each document")
    run.add_argument("--cpu", type=int)
    run.add_argument("--file", action="append", help="compare only this manifest filename")
    run.add_argument("--side", type=positive_count, default=1200)
    run.add_argument("--batches", type=positive_count, default=7)
    run.add_argument("--samples", type=positive_count, default=2)
    run.set_defaults(action=compare)
    save = commands.add_parser("save-compare", help="compare complete PDF serialization times")
    for arg in ("corpus", "candidate", "output"):
        save.add_argument(f"--{arg}", type=Path, required=True)
    save.add_argument("--baseline", type=Path)
    save.add_argument("--cpu", type=int)
    save.add_argument("--file", action="append", help="compare only this pinned public PDF")
    save.add_argument("--batches", type=positive_count, default=3)
    save.add_argument("--samples", type=positive_count, default=2)
    save.set_defaults(action=compare_saves)
    args = parser.parse_args()
    args.action(args, json.loads(MANIFEST.read_text(encoding="utf-8")))


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--pdfium-worker":
        resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
        from pypdfium2 import raw

        path, page, side, samples = sys.argv[2:]
        print(json.dumps(get_pdfium_samples(raw, Path(path), int(page), int(side), int(samples))))
    elif len(sys.argv) > 1 and sys.argv[1] == "--pdfium-save-worker":
        resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
        from pypdfium2 import raw

        path, output, samples = sys.argv[2:]
        print(json.dumps(get_pdfium_save_samples(raw, Path(path), Path(output), int(samples))))
    else:
        main()
