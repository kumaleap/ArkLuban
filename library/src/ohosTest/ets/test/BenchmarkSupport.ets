import { process, util } from '@kit.ArkTS';
import { BusinessError, systemDateTime } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { hidebug } from '@kit.PerformanceAnalysisKit';
import { abilityDelegatorRegistry } from '@kit.TestKit';

const RESULT_PREFIX = 'ARKLUBAN_PNG_BENCHMARK ';
const MEMORY_SAMPLE_INTERVAL_MS = 50;

interface ProcRss {
  currentKiB: number;
  peakKiB: number;
}

export interface BenchmarkMetrics {
  elapsedMs: number;
  pid: number;
  memoryMethod: string;
  baselineRssKiB: number;
  baselinePeakRssKiB: number;
  peakRssKiB: number;
  sampleCount: number;
}

export function benchmarkWorkspace(name: string): string {
  const context = abilityDelegatorRegistry.getAbilityDelegator().getAppContext().getApplicationContext();
  return `${context.filesDir}/${name}`;
}

export function nowMs(): number {
  return systemDateTime.getUptime(systemDateTime.TimeType.ACTIVE, true) / 1000000;
}

export async function printResult(json: string): Promise<void> {
  await abilityDelegatorRegistry.getAbilityDelegator().print(`${RESULT_PREFIX}${json}\n`);
}

export async function cleanup(path: string): Promise<void> {
  try {
    await fileIo.rmdir(path);
  } catch (error) {
    if ((error as BusinessError).code !== 13900002) {
      throw error as Error;
    }
  }
}

function readProcRss(): ProcRss | undefined {
  try {
    const file = fileIo.openSync('/proc/self/status', fileIo.OpenMode.READ_ONLY);
    try {
      const buffer = new ArrayBuffer(4096);
      const count = fileIo.readSync(file.fd, buffer);
      const bytes = new Uint8Array(buffer).subarray(0, count);
      const text = util.TextDecoder.create('utf-8').decodeToString(bytes);
      const current = text.match(/^VmRSS:\s+(\d+)\s+kB/m);
      const peak = text.match(/^VmHWM:\s+(\d+)\s+kB/m);
      if (current !== null && peak !== null) {
        const currentKiB = Number(current[1]);
        const peakKiB = Number(peak[1]);
        if (currentKiB > 0 && peakKiB >= currentKiB) {
          return { currentKiB: currentKiB, peakKiB: peakKiB };
        }
      }
    } finally {
      fileIo.closeSync(file);
    }
  } catch (error) {
    // Some system builds disallow reading process status from the app sandbox.
  }
  return undefined;
}

function sampledRssKiB(): number {
  const rss = Number(hidebug.getAppNativeMemInfo().rss);
  if (!Number.isFinite(rss) || rss <= 0) {
    throw new Error('Unable to sample process RSS');
  }
  return rss;
}

export async function sha256(path: string): Promise<string> {
  const digest = cryptoFramework.createMd('SHA256');
  const file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
  try {
    const buffer = new ArrayBuffer(256 * 1024);
    const bytes = new Uint8Array(buffer);
    let count = await fileIo.read(file.fd, buffer);
    while (count > 0) {
      await digest.update({ data: bytes.subarray(0, count) });
      count = await fileIo.read(file.fd, buffer);
    }
    const result = await digest.digest();
    let hex = '';
    for (const byte of result.data) {
      hex += byte.toString(16).padStart(2, '0');
    }
    return hex;
  } finally {
    await fileIo.close(file);
  }
}

export function isBenchmarkSelected(suite: string): boolean {
  const parameters = abilityDelegatorRegistry.getArguments().parameters;
  const selector = parameters['-s class'] ?? parameters['class'] ?? '';
  return selector.split(',').some((value: string) => value.startsWith(`${suite}#`));
}

export async function measureWithRss(operation: () => Promise<void>): Promise<BenchmarkMetrics> {
  const procBefore = readProcRss();
  const baselineKiB = procBefore?.currentKiB ?? sampledRssKiB();
  let peakKiB = procBefore?.peakKiB ?? baselineKiB;
  let samples = procBefore === undefined ? 1 : 0;
  let timer: number | undefined;
  if (procBefore === undefined) {
    timer = setInterval(() => {
      try {
        peakKiB = Math.max(peakKiB, sampledRssKiB());
        samples++;
      } catch (error) {
        // Ignore individual missing samples, but propagate a missing final reading.
      }
    }, MEMORY_SAMPLE_INTERVAL_MS);
  }

  const start = nowMs();
  let elapsed = 0;
  try {
    await operation();
    elapsed = nowMs() - start;
  } finally {
    if (timer !== undefined) {
      clearInterval(timer);
    }
  }

  if (procBefore !== undefined) {
    const procAfter = readProcRss();
    if (procAfter === undefined || procAfter.peakKiB < procBefore.peakKiB) {
      throw new Error('Unable to read the final process RSS high-water mark');
    }
    peakKiB = procAfter.peakKiB;
  } else {
    peakKiB = Math.max(peakKiB, sampledRssKiB());
    samples++;
  }

  return {
    elapsedMs: elapsed, pid: process.pid,
    memoryMethod: procBefore !== undefined ? 'proc-vmhwm' : 'sampled-rss', baselineRssKiB: baselineKiB,
    baselinePeakRssKiB: procBefore?.peakKiB ?? baselineKiB, peakRssKiB: peakKiB, sampleCount: samples
  };
}
