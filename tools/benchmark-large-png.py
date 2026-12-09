#!/usr/bin/env python3
"""Run the large-PNG encoding A/B benchmark on a HarmonyOS device."""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import json
import re
import sys

from benchmark_support import (
    BenchmarkError, add_driver_arguments, device_info, install_haps, invoke, number, parse_driver_arguments,
    positive_record_int, single_event, summarize, target_command,
)


TEST_SUITE = "LargePngBenchmark"
MODES = ("buffered", "direct")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    add_driver_arguments(parser)
    return parse_driver_arguments(parser)


def measure(hdc: list[str], mode: str, timeout: int, fixture_count: int) -> dict:
    records = invoke(hdc, mode, timeout, TEST_SUITE)
    batch = single_event(records, "batch")
    items = [record for record in records if record.get("event") == "item"]
    if len(items) != fixture_count or batch.get("fixtureCount") != fixture_count:
        raise BenchmarkError(f"{mode} did not process all {fixture_count} fixtures.")
    if any(record.get("mode") != mode for record in [batch, *items]):
        raise BenchmarkError(f"Unexpected mode in result for {mode}.")
    if batch.get("memoryMethod") not in ("proc-vmhwm", "sampled-rss"):
        raise BenchmarkError(f"{mode} did not supply a supported RSS peak measure.")
    number(batch, "elapsedMs")
    number(batch, "peakRssKiB", minimum=1)
    number(batch, "baselineRssKiB", minimum=1)
    positive_record_int(batch, "pid")
    if batch["memoryMethod"] == "sampled-rss":
        number(batch, "sampleCount", minimum=1)
    names = set()
    for item in items:
        name = item.get("fixture")
        if not isinstance(name, str) or not name or name in names:
            raise BenchmarkError(f"Missing or repeated fixture in {mode}: {item}")
        names.add(name)
        number(item, "elapsedMs")
        for key in ("sourceWidth", "sourceHeight", "outputWidth", "outputHeight", "sourceBytes", "outputBytes"):
            number(item, key, minimum=1)
        for key in ("sourceSha256", "outputSha256"):
            digest = item.get(key)
            if not isinstance(digest, str) or not re.fullmatch("[0-9a-fA-F]{64}", digest):
                raise BenchmarkError(f"Missing or invalid {key} for {name} in {mode}.")
        if not isinstance(item.get("fallback"), bool):
            raise BenchmarkError(f"Missing fallback status for {name} in {mode}.")
    return {"batch": batch, "items": items}


def comparable_fixtures(run: dict) -> list[tuple]:
    fields = ("fixture", "sourceWidth", "sourceHeight", "sourceBytes", "sourceSha256", "outputWidth", "outputHeight",
              "outputBytes", "outputSha256", "fallback")
    return [tuple(item[field] for field in fields) for item in run["items"]]


def run_benchmark(args: argparse.Namespace, hdc: list[str]) -> dict:
    reference = None
    method = None
    previous_pid = None
    pairs = []
    try:
        prepared = single_event(invoke(hdc, "prepare", args.timeout_seconds, TEST_SUITE), "prepared")
        fixture_count = positive_record_int(prepared, "fixtureCount")
        for pair_index in range(args.warmups + args.repetitions):
            warmup = pair_index < args.warmups
            # Alternate which mode goes first to reduce ordering and temperature bias.
            order = MODES if pair_index % 2 == 0 else tuple(reversed(MODES))
            pair = {"order": list(order), "warmup": warmup, "measurements": {}}
            for mode in order:
                round_number = pair_index + 1 if warmup else pair_index - args.warmups + 1
                print(f"{'Warmup' if warmup else 'Measured'} pair {round_number}: {mode}", file=sys.stderr)
                run = measure(hdc, mode, args.timeout_seconds, fixture_count)
                fixtures = comparable_fixtures(run)
                if reference is None:
                    reference = fixtures
                elif fixtures != reference:
                    raise BenchmarkError(f"Fixture or result mismatch in {mode}; sizes, dimensions, SHA-256 hashes "
                                         "and fallback decisions must match for a paired comparison.")
                batch = run["batch"]
                if method is None:
                    method = batch["memoryMethod"]
                elif method != batch["memoryMethod"]:
                    raise BenchmarkError("Memory measurement methods changed between runs. Repeat on the same device.")
                pid = batch["pid"]
                if pid == previous_pid:
                    raise BenchmarkError(f"The previous process (PID {pid}) was reused. Peak RSS is not comparable.")
                previous_pid = pid
                pair["measurements"][mode] = run
            pairs.append(pair)
    finally:
        already_failing = sys.exc_info()[0] is not None
        try:
            single_event(invoke(hdc, "cleanup", min(args.timeout_seconds, 30), TEST_SUITE), "cleaned")
        except BenchmarkError as error:
            if not already_failing:
                raise
            print(f"Benchmark cleanup did not complete: {error}", file=sys.stderr)

    summary = {}
    for mode in MODES:
        runs = [pair["measurements"][mode] for pair in pairs if not pair["warmup"]]
        summary[mode] = {
            "elapsedMs": summarize([run["batch"]["elapsedMs"] for run in runs]),
            "peakRssKiB": summarize([run["batch"]["peakRssKiB"] for run in runs]),
            "fixtures": {item["fixture"]: summarize([run["items"][index]["elapsedMs"] for run in runs])
                         for index, item in enumerate(runs[0]["items"])},
        }
    return {"memoryMethod": method, "fixtureCount": fixture_count, "pairs": pairs, "summary": summary}


def main() -> int:
    args = parse_args()
    try:
        hdc, serial = target_command(args.hdc, args.serial)
        if args.test_hap is not None:
            install_haps(hdc, args.test_hap, args.app_hap)
        device = device_info(hdc, serial)
        report = run_benchmark(args, hdc)
        report.update({"schemaVersion": 1, "createdAt": datetime.now(timezone.utc).isoformat(), "device": device})
        print(f"{report['fixtureCount']} fixtures · {args.repetitions} measured pairs · {report['memoryMethod']}")
        print(f"{'Mode':<12}{'Batch p50 ms':>15}{'Batch p95 ms':>15}{'Peak RSS p50 MiB':>20}{'Max RSS MiB':>15}")
        for mode, summary in report["summary"].items():
            elapsed = summary["elapsedMs"]
            rss = summary["peakRssKiB"]
            print(f"{mode:<12}{elapsed['p50']:>15.1f}{elapsed['p95']:>15.1f}"
                  f"{rss['p50'] / 1024:>20.2f}{rss['max'] / 1024:>15.2f}")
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
