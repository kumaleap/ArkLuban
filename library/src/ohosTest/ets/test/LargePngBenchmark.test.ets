import { process, util } from '@kit.ArkTS';
import { BusinessError, systemDateTime } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { image } from '@kit.ImageKit';
import { hidebug } from '@kit.PerformanceAnalysisKit';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { describe, it } from '@ohos/hypium';
import { CompressFormat, CompressionCalculator, Compressor, ImageLoader } from '../../../../Index';
import { EncodedOutput, LubanOutput, OutputSource } from '../../../main/ets/luban/LubanOutput';
import { createLargePngFixtures, LargePngFixture, loadLargePngFixtures } from './LargePngFixtures';

const SUITE = 'LargePngBenchmark';
const RESULT_PREFIX = 'ARKLUBAN_PNG_BENCHMARK ';
const MEMORY_SAMPLE_INTERVAL_MS = 50;

type BenchmarkMode = 'buffered' | 'direct';

interface ProcRss {
  currentKiB: number;
  peakKiB: number;
}

interface BatchMeasurement {
  event: string;
  mode: BenchmarkMode;
  fixtureCount: number;
  elapsedMs: number;
  pid: number;
  memoryMethod: string;
  baselineRssKiB: number;
  baselinePeakRssKiB: number;
  peakRssKiB: number;
  sampleCount: number;
}

interface MeasuredFixture {
  fixture: LargePngFixture;
  outputPath: string;
  outputBytes: number;
  elapsedMs: number;
}

interface FixtureMeasurement {
  event: string;
  mode: BenchmarkMode;
  fixture: string;
  sourceWidth: number;
  sourceHeight: number;
  outputWidth: number;
  outputHeight: number;
  sourceBytes: number;
  outputBytes: number;
  sourceSha256: string;
  outputSha256: string;
  elapsedMs: number;
  fallback: boolean;
}

interface PrepareResult {
  event: string;
  fixtureCount: number;
}

interface CleanupResult {
  event: string;
}

function workspace(): string {
  const context = abilityDelegatorRegistry.getAbilityDelegator().getAppContext().getApplicationContext();
  return `${context.filesDir}/arkluban-large-png-benchmark-v1`;
}

function nowMs(): number {
  return systemDateTime.getUptime(systemDateTime.TimeType.ACTIVE, true) / 1000000;
}

async function printResult(json: string): Promise<void> {
  await abilityDelegatorRegistry.getAbilityDelegator().print(`${RESULT_PREFIX}${json}\n`);
}

async function cleanup(path: string): Promise<void> {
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

async function sha256(path: string): Promise<string> {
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

async function pngSize(path: string): Promise<image.Size> {
  const file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
  try {
    const source = image.createImageSource(file.fd);
    try {
      const info = await ImageLoader.getImageInfo(source);
      if (info.mimeType !== CompressFormat.PNG) {
        throw new Error(`Expected PNG output at ${path}`);
      }
      return info.size;
    } finally {
      await source.release();
    }
  } finally {
    await fileIo.close(file);
  }
}

async function compressFixture(fixture: LargePngFixture, outputPath: string, mode: BenchmarkMode): Promise<number> {
  const file = await fileIo.open(fixture.path, fileIo.OpenMode.READ_ONLY);
  let source: image.ImageSource | undefined;
  let pixelMap: image.PixelMap | undefined;

  const releasePixelMap = async (): Promise<void> => {
    if (pixelMap !== undefined) {
      const loaded = pixelMap;
      pixelMap = undefined;
      await loaded.release();
    }
  };

  try {
    const stat = await fileIo.stat(file.fd);
    if (stat.size !== fixture.originalSize) {
      throw new Error(`Fixture size changed: ${fixture.name}`);
    }
    source = image.createImageSource(file.fd);
    const info = await ImageLoader.getImageInfo(source);
    const target = CompressionCalculator.calculateTarget(info.size.width, info.size.height);
    const bitmap = (await ImageLoader.load(source, target, info)).pixelMap;
    pixelMap = bitmap;

    let encoded: EncodedOutput | undefined;
    if (mode === 'direct') {
      if (!Compressor.shouldPackPngToFile(bitmap)) {
        throw new Error(`Fixture is below the large PNG threshold: ${fixture.name}`);
      }
      encoded = async (fd: number): Promise<void> => {
        try {
          await Compressor.packPngToFile(bitmap, fd);
        } finally {
          await releasePixelMap();
        }
      };
    } else {
      try {
        const bytes = await Compressor.compress(bitmap, CompressFormat.PNG, target);
        if (bytes.byteLength === 0) {
          throw new Error('PNG encoder produced no data');
        }
        if (bytes.byteLength < stat.size) {
          encoded = bytes;
        }
      } finally {
        await releasePixelMap();
      }
    }

    const outputSource: OutputSource = {
      fd: file.fd, size: stat.size, inode: stat.ino, isUri: false, isJpeg: false
    };
    return await LubanOutput.save(outputPath, outputSource, encoded);
  } finally {
    try {
      await releasePixelMap();
    } finally {
      try {
        await source?.release();
      } finally {
        await fileIo.close(file);
      }
    }
  }
}

async function measureBatch(
  mode: BenchmarkMode,
  fixtures: LargePngFixture[],
  outputDirectory: string,
  results: MeasuredFixture[]
): Promise<BatchMeasurement> {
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
    for (const fixture of fixtures) {
      const outputPath = `${outputDirectory}/${fixture.name}`;
      const itemStart = nowMs();
      const outputBytes = await compressFixture(fixture, outputPath, mode);
      results.push({ fixture: fixture, outputPath: outputPath, outputBytes: outputBytes, elapsedMs: nowMs() - itemStart });
    }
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
    event: 'batch', mode: mode, fixtureCount: fixtures.length, elapsedMs: elapsed, pid: process.pid,
    memoryMethod: procBefore !== undefined ? 'proc-vmhwm' : 'sampled-rss', baselineRssKiB: baselineKiB,
    baselinePeakRssKiB: procBefore?.peakKiB ?? baselineKiB, peakRssKiB: peakKiB, sampleCount: samples
  };
}

async function runBenchmark(mode: BenchmarkMode): Promise<void> {
  const root = workspace();
  const fixtures = await loadLargePngFixtures(`${root}/inputs`);
  const outputDirectory = await fileIo.mkdtemp(`${root}/outputs-XXXXXX`);
  try {
    const results: MeasuredFixture[] = [];
    const batch = await measureBatch(mode, fixtures, outputDirectory, results);
    // Decode output metadata and verify dataset fingerprints outside both measurement windows.
    for (const result of results) {
      const fixture = result.fixture;
      const size = await pngSize(result.outputPath);
      const fallback = result.outputBytes === fixture.originalSize;
      const item: FixtureMeasurement = {
        event: 'item', mode: mode, fixture: fixture.name,
        sourceWidth: fixture.width, sourceHeight: fixture.height, outputWidth: size.width, outputHeight: size.height,
        sourceBytes: fixture.originalSize, outputBytes: result.outputBytes,
        sourceSha256: await sha256(fixture.path), outputSha256: await sha256(result.outputPath),
        elapsedMs: result.elapsedMs, fallback: fallback
      };
      if (fallback && item.sourceSha256 !== item.outputSha256) {
        throw new Error(`Fallback did not keep original bytes: ${fixture.name}`);
      }
      await printResult(JSON.stringify(item));
    }
    await printResult(JSON.stringify(batch));
  } finally {
    await cleanup(outputDirectory);
  }
}

export default function largePngBenchmark(): void {
  const parameters = abilityDelegatorRegistry.getArguments().parameters;
  const selector = parameters['-s class'] ?? parameters['class'] ?? '';
  if (!selector.split(',').some((value: string) => value.startsWith(`${SUITE}#`))) {
    return;
  }

  describe(SUITE, () => {
    it('prepare', 0, async () => {
      const root = workspace();
      await cleanup(root);
      const inputDirectory = `${root}/inputs`;
      await LubanOutput.ensureDirectory(inputDirectory);
      const fixtures = await createLargePngFixtures(inputDirectory);
      const result: PrepareResult = { event: 'prepared', fixtureCount: fixtures.length };
      await printResult(JSON.stringify(result));
    });

    it('buffered', 0, async () => {
      await runBenchmark('buffered');
    });

    it('direct', 0, async () => {
      await runBenchmark('direct');
    });

    it('cleanup', 0, async () => {
      await cleanup(workspace());
      const result: CleanupResult = { event: 'cleaned' };
      await printResult(JSON.stringify(result));
    });
  });
}
