#!/usr/bin/env python3
"""Measure mixed-image batch latency/RSS and long-JPEG stages on a HarmonyOS device."""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
from itertools import permutations
import json
from pathlib import Path
import re
import sys

from benchmark_support import (
    BenchmarkError, add_driver_arguments, device_info, install_haps, invoke, number, parse_driver_arguments,
    positive_int, positive_record_int, single_event, summarize, target_command,
)


TEST_SUITE = "MixedImageBenchmark"
CONCURRENCIES = (1, 2, 3)
ORDERS = tuple(permutations(CONCURRENCIES))
JPEG_METRICS = ("decodeMs", "encodeMs", "encodeAttempts", "publishMs")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    add_driver_arguments(parser)
    parser.add_argument("--baseline", type=Path, help="compare to a prior report from this device and dataset")
    parser.add_argument("--decode-budget-mib", type=positive_int,
                        help="opt in to this decoded-memory budget in mixed batches (MiB)")
    return parse_driver_arguments(parser)


def validate_file(file: object) -> dict:
    if not isinstance(file, dict) or not isinstance(file.get("name"), str) or not file["name"]:
        raise BenchmarkError(f"Missing image fingerprint: {file}")
    for key in ("sourceWidth", "sourceHeight", "sourceBytes", "outputWidth", "outputHeight", "outputBytes"):
        positive_record_int(file, key)
    for key in ("sourceSha256", "outputSha256"):
        digest = file.get(key)
        if not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest):
            raise BenchmarkError(f"Invalid {key} for {file['name']}")
    return file


def measure_mixed(hdc: list[str], concurrency: int, timeout: int, fixture_count: int,
                  decode_budget_mib: int | None) -> dict:
    test_args = () if decode_budget_mib is None else ("-s", "decodeBudgetMiB", str(decode_budget_mib))
    records = invoke(hdc, f"mixed{concurrency}", timeout, TEST_SUITE, test_args)
    result = single_event(records, "mixed")
    if result.get("decodeBudgetMiB") != decode_budget_mib:
        raise BenchmarkError(f"Device did not apply the requested decode budget: {decode_budget_mib} MiB.")
    files = [validate_file(record.get("file")) for record in records if record.get("event") == "mixedFile"]
    if result.get("concurrency") != concurrency or len(files) != fixture_count:
        raise BenchmarkError(f"Invalid mixed-batch report for concurrency {concurrency}.")
    names = [file["name"] for file in files]
    if len(set(names)) != len(names):
        raise BenchmarkError(f"Duplicate fixtures in mixed batch: {names}")
    metrics = result.get("metrics")
    if not isinstance(metrics, dict) or metrics.get("memoryMethod") not in ("proc-vmhwm", "sampled-rss"):
        raise BenchmarkError("Missing mixed-batch RSS metrics.")
    number(metrics, "elapsedMs")
    number(metrics, "peakRssKiB", minimum=1)
    number(metrics, "baselineRssKiB", minimum=1)
    positive_record_int(metrics, "pid")
    if metrics["memoryMethod"] == "sampled-rss":
        positive_record_int(metrics, "sampleCount")
    return {"metrics": metrics, "files": files}


def measure_jpeg(hdc: list[str], timeout: int) -> dict:
    result = single_event(invoke(hdc, "longJpeg", timeout, TEST_SUITE), "longJpeg")
    validate_file(result.get("file"))
    stages = result.get("stages")
    if not isinstance(stages, dict):
        raise BenchmarkError("Missing long JPEG stage timings.")
    for key in ("decodeMs", "encodeMs", "publishMs"):
        number(stages, key)
    if positive_record_int(stages, "encodeAttempts") <= 1:
        raise BenchmarkError("Long JPEG did not exercise quality search.")
    return result


def run_benchmark(args: argparse.Namespace, hdc: list[str]) -> dict:
    files = None
    jpeg_file = None
    memory_method = None
    previous_pid = None
    rounds = []
    try:
        prepared = single_event(invoke(hdc, "prepare", args.timeout_seconds, TEST_SUITE), "prepared")
        fixture_count = positive_record_int(prepared, "fixtureCount")
        single_event(invoke(hdc, "prepareJpegs", args.timeout_seconds, TEST_SUITE), "preparedJpegs")
        single_event(invoke(hdc, "prepareCamera", args.timeout_seconds, TEST_SUITE), "preparedCamera")
        for index in range(args.warmups + args.repetitions):
            warmup = index < args.warmups
            label = "Warmup" if warmup else "Measured"
            round_number = index + 1 if warmup else index - args.warmups + 1
            order = ORDERS[index % len(ORDERS)]
            mixed = {}
            for concurrency in order:
                print(f"{label} round {round_number}: mixed, concurrency {concurrency}", file=sys.stderr)
                result = measure_mixed(hdc, concurrency, args.timeout_seconds, fixture_count, args.decode_budget_mib)
                metrics = result["metrics"]
                if files is None:
                    files = result["files"]
                    memory_method = metrics["memoryMethod"]
                elif files != result["files"] or memory_method != metrics["memoryMethod"]:
                    raise BenchmarkError("Mixed batch fingerprints or RSS methods differed between runs.")
                pid = metrics["pid"]
                if pid == previous_pid:
                    raise BenchmarkError(f"The previous mixed-batch process (PID {pid}) was reused.")
                previous_pid = pid
                mixed[str(concurrency)] = metrics

            print(f"{label} round {round_number}: long JPEG stages", file=sys.stderr)
            jpeg = measure_jpeg(hdc, args.timeout_seconds)
            if jpeg_file is None:
                jpeg_file = jpeg["file"]
            elif jpeg_file != jpeg["file"]:
                raise BenchmarkError("Long JPEG fingerprints differed between runs.")
            rounds.append({"warmup": warmup, "order": list(order), "mixed": mixed, "longJpeg": jpeg["stages"]})
    finally:
        already_failing = sys.exc_info()[0] is not None
        try:
            single_event(invoke(hdc, "cleanup", min(args.timeout_seconds, 30), TEST_SUITE), "cleaned")
        except BenchmarkError as error:
            if not already_failing:
                raise
            print(f"Benchmark cleanup did not complete: {error}", file=sys.stderr)

    measured = [row for row in rounds if not row["warmup"]]
    mixed_summary = {}
    for count in map(str, CONCURRENCIES):
        metrics = [row["mixed"][count] for row in measured]
        mixed_summary[count] = {key: summarize([sample[key] for sample in metrics])
                                for key in ("elapsedMs", "peakRssKiB")}
    jpeg_summary = {key: summarize([row["longJpeg"][key] for row in measured]) for key in JPEG_METRICS}
    return {
        "memoryMethod": memory_method,
        "decodeBudgetMiB": args.decode_budget_mib,
        "settings": {"warmups": args.warmups, "repetitions": args.repetitions},
        "fixtures": {"mixed": files, "longJpeg": jpeg_file},
        "rounds": rounds,
        "summary": {"mixed": mixed_summary, "longJpeg": jpeg_summary},
    }


def compare_baseline(path: Path, report: dict) -> dict:
    try:
        baseline = json.loads(path.expanduser().read_text(encoding="utf-8"))
    except (ValueError, OSError) as error:
        raise BenchmarkError(f"Cannot open baseline report: {path}: {error}") from error
    if not isinstance(baseline, dict) or baseline.get("schemaVersion") != report["schemaVersion"]:
        raise BenchmarkError("Unsupported baseline report.")
    for key in ("device", "memoryMethod", "settings", "fixtures"):
        if baseline.get(key) != report[key]:
            raise BenchmarkError(f"Cannot compare baseline: {key} differs (device, RSS method, settings and both "
                                 "input/output fingerprints must match).")

    try:
        current = report["summary"]
        reference = baseline["summary"]
        mixed = {count: {
            "elapsedP50Ms": values["elapsedMs"]["p50"] - number(reference["mixed"][count]["elapsedMs"], "p50"),
            "peakRssP50KiB": values["peakRssKiB"]["p50"] - number(reference["mixed"][count]["peakRssKiB"], "p50"),
        } for count, values in current["mixed"].items()}
        long_jpeg = {
            key: values["p95"] - number(reference["longJpeg"][key], "p95")
            for key, values in current["longJpeg"].items()
        }
    except (KeyError, AttributeError, TypeError) as error:
        raise BenchmarkError("Incomplete baseline summary.") from error
    return {"path": str(path), "decodeBudgetMiB": baseline.get("decodeBudgetMiB"),
            "mixed": mixed, "longJpegP95": long_jpeg}


def budget_label(mebibytes: int | None) -> str:
    return f"{mebibytes} MiB" if mebibytes is not None else "disabled"


def print_summary(report: dict) -> None:
    print(f"{len(report['fixtures']['mixed'])} mixed inputs · {report['settings']['repetitions']} measured rounds"
          f" · {report['memoryMethod']} · decode budget {budget_label(report['decodeBudgetMiB'])}")
    print(f"{'Concurrency':<12}{'Batch p50 ms':>15}{'Batch p95 ms':>15}{'RSS p50 MiB':>16}{'Max RSS MiB':>15}")
    for count, values in report["summary"]["mixed"].items():
        elapsed = values["elapsedMs"]
        rss = values["peakRssKiB"]
        print(f"{count:<12}{elapsed['p50']:>15.1f}{elapsed['p95']:>15.1f}"
              f"{rss['p50'] / 1024:>16.2f}{rss['max'] / 1024:>15.2f}")

    print(f"\n{'Long JPEG':<19}{'p50':>12}{'p95':>12}")
    stage_labels = ("Decode (ms)", "Encode (ms)", "Encode attempts", "Publish (ms)")
    for key, label in zip(JPEG_METRICS, stage_labels):
        values = report["summary"]["longJpeg"][key]
        print(f"{label:<19}{values['p50']:>12.2f}{values['p95']:>12.2f}")

    baseline = report.get("baselineComparison")
    if baseline is not None:
        print(f"\nCurrent minus baseline (baseline decode budget {budget_label(baseline['decodeBudgetMiB'])})")
        for count, deltas in baseline["mixed"].items():
            print(f"Concurrency {count}: batch p50 {deltas['elapsedP50Ms']:+.1f} ms, "
                  f"peak RSS p50 {deltas['peakRssP50KiB'] / 1024:+.2f} MiB")


def main() -> int:
    args = parse_args()
    try:
        hdc, serial = target_command(args.hdc, args.serial)
        if args.test_hap is not None:
            install_haps(hdc, args.test_hap, args.app_hap)
        device = device_info(hdc, serial)
        report = run_benchmark(args, hdc)
        report.update({"schemaVersion": 1, "createdAt": datetime.now(timezone.utc).isoformat(), "device": device})
        if args.baseline is not None:
            report["baselineComparison"] = compare_baseline(args.baseline, report)
        print_summary(report)
        if args.output is not None:
            with args.output.expanduser().open("w", encoding="utf-8") as handle:
                json.dump(report, handle, ensure_ascii=False, indent=2, allow_nan=False)
                handle.write("\n")
            print(f"JSON report: {args.output}")
        return 0
    except (BenchmarkError, OSError) as error:
        print(f"Benchmark error: {error}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("Benchmark interrupted.", file=sys.stderr)
        return 130


if __name__ == "__main__":
    sys.exit(main())
