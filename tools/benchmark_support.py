"""Shared HDC commands and result validation for the on-device benchmarks."""

from __future__ import annotations

import argparse
import json
import math
import os
from pathlib import Path
import re
import shlex
import shutil
import statistics
import subprocess
import tempfile
import zipfile


BUNDLE = "com.kumaleap.luban.demo"
TEST_MODULE = "library_test"
RECORD_PREFIX = "ARKLUBAN_PNG_BENCHMARK "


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


def add_driver_arguments(parser: argparse.ArgumentParser) -> None:
    install = parser.add_mutually_exclusive_group(required=True)
    install.add_argument("--test-hap", type=Path, help="signed debug HAP for library_test")
    install.add_argument("--skip-install", action="store_true", help="use an already installed benchmark build")
    parser.add_argument("--app-hap", type=Path, help="signed debug entry HAP to install with the test HAP")
    parser.add_argument("--hdc", default=os.environ.get("HDC", "hdc"), help="hdc executable (default: $HDC or hdc)")
    parser.add_argument("--serial", help="target from hdc list targets; required when multiple devices are connected")
    parser.add_argument("--repetitions", type=positive_int, default=5, help="measured rounds (default: 5)")
    parser.add_argument("--warmups", type=nonnegative_int, default=1, help="unreported warmup rounds (default: 1)")
    parser.add_argument("--timeout-seconds", type=positive_int, default=180, help="device test timeout (default: 180)")
    parser.add_argument("--output", type=Path, help="save the complete JSON report to this path")


def parse_driver_arguments(parser: argparse.ArgumentParser) -> argparse.Namespace:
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


def invoke(hdc: list[str], case: str, timeout: int, suite: str, test_args: tuple[str, ...] = ()) -> list[dict]:
    stop_app(hdc)
    # Hypium's timeout is in ms. The host enforces the command deadline independently of aa -w units.
    test = (f"aa test -b {BUNDLE} -m {TEST_MODULE} -s unittest OpenHarmonyTestRunner "
            f"-s class {suite}#{case} -s timeout {timeout * 1000}")
    if test_args:
        test += " " + shlex.join(test_args)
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


def summarize(values: list[float]) -> dict:
    ordered = sorted(values)
    return {"p50": statistics.median(ordered), "p95": ordered[math.ceil(0.95 * len(ordered)) - 1],
            "max": ordered[-1]}


def device_property(hdc: list[str], name: str) -> str | None:
    result = run_hdc([*hdc, "shell", f"param get {name}"], 10, check=False)
    value = result.stdout.strip()
    return value if result.returncode == 0 and value and "fail" not in value.lower() else None


def device_info(hdc: list[str], serial: str) -> dict:
    return {
        "serial": serial,
        "model": device_property(hdc, "const.product.model"),
        "softwareVersion": device_property(hdc, "const.product.software.version"),
    }
