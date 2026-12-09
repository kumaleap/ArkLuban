#!/usr/bin/env python3
"""Run the large-PNG encoding A/B benchmark on a HarmonyOS device."""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import json
import math
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import zipfile


BUNDLE = "com.kumaleap.luban.demo"
TEST_MODULE = "library_test"
TEST_SUITE = "LargePngBenchmark"
RECORD_PREFIX = "ARKLUBAN_PNG_BENCHMARK "
MODES = ("buffered", "direct")


class BenchmarkError(Exception):
    pass


def positive_int(value: str) -> int:
    number = int(value)
    if number < 1:
        raise argparse.ArgumentTypeError("expected a positive integer")
    return number


def nonnegative_int(value: str) -> int:
    number = int(value)
    if number < 0:
        raise argparse.ArgumentTypeError("expected a nonnegative integer")
    return number


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    install = parser.add_mutually_exclusive_group(required=True)
    install.add_argument("--test-hap", type=Path, help="signed debug HAP for library_test")
    install.add_argument("--skip-install", action="store_true", help="use an already installed benchmark build")
    parser.add_argument("--app-hap", type=Path, help="signed debug entry HAP to install with the test HAP")
    parser.add_argument("--hdc", default=os.environ.get("HDC", "hdc"), help="hdc executable (default: $HDC or hdc)")
    parser.add_argument("--serial", help="target from hdc list targets; required when multiple devices are connected")
    parser.add_argument("--repetitions", type=positive_int, default=5, help="measured A/B pairs (default: 5)")
    parser.add_argument("--warmups", type=nonnegative_int, default=1, help="unreported warmup pairs (default: 1)")
    parser.add_argument("--timeout-seconds", type=positive_int, default=180, help="device test timeout (default: 180)")
    parser.add_argument("--output", type=Path, help="save the complete JSON report to this path")
    args = parser.parse_args()
    if args.skip_install and args.app_hap is not None:
        parser.error("--app-hap requires --test-hap")
    return args


def run_hdc(command: list[str], timeout: int, *, check: bool = True) -> subprocess.CompletedProcess:
    try:
        result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, encoding="utf-8", errors="replace", timeout=timeout, check=False)
    except FileNotFoundError as error:
        raise BenchmarkError(f"hdc executable not found: {command[0]}. Use --hdc to set the SDK path.") from error
    except subprocess.TimeoutExpired as error:
        output = error.stdout or b""
        if isinstance(output, bytes):
            output = output.decode("utf-8", errors="replace")
        raise BenchmarkError(f"hdc timed out after {timeout}s: {' '.join(command[1:])}\n{output[-2000:]}") from error
    if check and result.returncode:
        raise BenchmarkError(f"hdc failed with exit code {result.returncode}: {' '.join(command[1:])}\n"
                             f"{result.stdout[-4000:].strip()}")
    return result


def target_command(hdc: str, serial: str | None) -> tuple[list[str], str]:
    output = run_hdc([hdc, "list", "targets"], 15).stdout
    targets = [line.strip() for line in output.splitlines() if line.strip()]
    if not targets or targets == ["[Empty]"] or any("Connect server failed" in line for line in targets):
        raise BenchmarkError("No hdc device is available. Connect a HarmonyOS device and enable USB debugging.")
    if serial is None and len(targets) != 1:
        raise BenchmarkError(f"Select a device with --serial (connected targets: {', '.join(targets)}).")
    selected = serial if serial is not None else targets[0]
    if selected not in targets:
        raise BenchmarkError(f"Target {selected} is unavailable (connected targets: {', '.join(targets)}).")
    return [hdc, "-t", selected], selected


def validate_hap(path: Path, module: str) -> Path:
    path = path.expanduser().resolve()
    if not path.is_file() or path.suffix.lower() != ".hap":
        raise BenchmarkError(f"Missing HAP for {module}: {path}")
    if path.stem.lower().endswith("-unsigned"):
        raise BenchmarkError(f"HAP is unsigned: {path}. Build and sign it with a debug profile first.")
    try:
        with zipfile.ZipFile(path) as archive:
            metadata = json.loads(archive.read("module.json"))
        if metadata["app"]["bundleName"] != BUNDLE or metadata["module"]["name"] != module:
            raise BenchmarkError(f"HAP {path} is not {BUNDLE}/{module}.")
        if not metadata["app"].get("debug"):
            raise BenchmarkError(f"HAP {path} was not built in debug mode.")
    except (OSError, zipfile.BadZipFile, KeyError, ValueError, TypeError) as error:
        raise BenchmarkError(f"Cannot read HAP metadata: {path}") from error
    return path


def install_haps(hdc: list[str], test_hap: Path, app_hap: Path | None) -> None:
    test = validate_hap(test_hap, TEST_MODULE)
    if app_hap is None:
        result = run_hdc([*hdc, "install", "-r", str(test)], 240).stdout
    else:
        app = validate_hap(app_hap, "entry")
        with tempfile.TemporaryDirectory(prefix="arkluban-benchmark-haps-") as directory:
            shutil.copyfile(app, Path(directory) / "entry.hap")
            shutil.copyfile(test, Path(directory) / "library-test.hap")
            result = run_hdc([*hdc, "install", "-r", "-p", directory], 240).stdout
    if re.search(r"\b(?:failed|failure)\b|\berror\s*:", result, re.IGNORECASE) or not re.search(
        r"install bundle successfully", result, re.IGNORECASE
    ):
        raise BenchmarkError(f"Could not install the debug HAPs. Use matching signing profiles.\n{result.strip()}")


def stop_app(hdc: list[str]) -> None:
    result = run_hdc([*hdc, "shell", f"aa force-stop {BUNDLE}"], 20, check=False)
    if result.returncode == 0 and "force stop process successfully" in result.stdout.lower():
        return
    # Some targets report an error when the application has already exited.
    running = run_hdc([*hdc, "shell", f"pidof {BUNDLE}"], 10, check=False)
    if running.returncode in (0, 1) and not running.stdout.strip():
        return
    raise BenchmarkError(f"Could not stop the previous benchmark process.\n{result.stdout.strip()}")


def invoke(hdc: list[str], case: str, timeout: int) -> list[dict]:
    stop_app(hdc)
    # Hypium's timeout is in ms. The host enforces the command deadline independently of aa -w units.
    test = (f"aa test -b {BUNDLE} -m {TEST_MODULE} -s unittest OpenHarmonyTestRunner "
            f"-s class {TEST_SUITE}#{case} -s timeout {timeout * 1000}")
    output = run_hdc([*hdc, "shell", test], timeout + 30).stdout
    codes = re.findall(r"OHOS_REPORT_(?:ALL_)?CODE:\s*(-?\d+)", output)
    # Failure and Error can be on the same result line, so check both counters independently.
    summary_lines = [line for line in output.splitlines() if "OHOS_REPORT_RESULT:" in line or
                     "OHOS_REPORT_ALL_RESULT:" in line]
    errors = [int(count) for line in summary_lines for count in re.findall(r"\b(?:Failure|Error):\s*(\d+)", line)]
    status_codes = re.findall(r"OHOS_REPORT_STATUS_CODE:\s*(-?\d+)", output)
    completion_codes = re.findall(r"TestFinished-ResultCode:\s*(-?\d+)", output)
    if (not codes or any(int(code) != 0 for code in [*codes, *completion_codes]) or any(errors) or
            any(int(code) < 0 for code in status_codes)):
        raise BenchmarkError(f"Device test {case} did not complete successfully.\n{output[-4000:].strip()}")

    records = []
    for line in output.splitlines():
        _, prefix, data = line.partition(RECORD_PREFIX)
        if not prefix:
            continue
        try:
            record = json.loads(data)
        except ValueError as error:
            raise BenchmarkError(f"Invalid JSON from {case}: {data}") from error
        if not isinstance(record, dict):
            raise BenchmarkError(f"Invalid benchmark record from {case}: {record}")
        records.append(record)
    if not records:
        raise BenchmarkError(f"Device test {case} emitted no benchmark records.\n{output[-4000:].strip()}")
    return records


def number(record: dict, key: str, *, minimum: int = 0) -> float:
    value = record.get(key)
    if type(value) not in (int, float) or not math.isfinite(value) or value < minimum:
        raise BenchmarkError(f"Missing or invalid {key} in device result: {record}")
    return value


def positive_record_int(record: dict, key: str) -> int:
    value = record.get(key)
    if type(value) is not int or value < 1:
        raise BenchmarkError(f"Missing or invalid {key} in device result: {record}")
    return value


def single_event(records: list[dict], event: str) -> dict:
    matches = [record for record in records if record.get("event") == event]
    if len(matches) != 1:
        raise BenchmarkError(f"Expected one {event} record, received {len(matches)}.")
    return matches[0]


def measure(hdc: list[str], mode: str, timeout: int, fixture_count: int) -> dict:
    records = invoke(hdc, mode, timeout)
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


def summarize(values: list[float]) -> dict:
    ordered = sorted(values)
    return {"p50": statistics.median(ordered), "p95": ordered[math.ceil(0.95 * len(ordered)) - 1],
            "max": ordered[-1]}


def run_benchmark(args: argparse.Namespace, hdc: list[str]) -> dict:
    reference = None
    method = None
    previous_pid = None
    pairs = []
    try:
        prepared = single_event(invoke(hdc, "prepare", args.timeout_seconds), "prepared")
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
            single_event(invoke(hdc, "cleanup", min(args.timeout_seconds, 30)), "cleaned")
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


def device_property(hdc: list[str], name: str) -> str | None:
    result = run_hdc([*hdc, "shell", f"param get {name}"], 10, check=False)
    value = result.stdout.strip()
    return value if result.returncode == 0 and value and "fail" not in value.lower() else None


def main() -> int:
    args = parse_args()
    try:
        hdc, serial = target_command(args.hdc, args.serial)
        if args.test_hap is not None:
            install_haps(hdc, args.test_hap, args.app_hap)
        device = {"serial": serial, "model": device_property(hdc, "const.product.model"),
                  "softwareVersion": device_property(hdc, "const.product.software.version")}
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
