import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { describe, it } from '@ohos/hypium';
import { CompressFormat, CompressionCalculator, Compressor, ImageLoader } from '../../../../Index';
import { EncodedOutput, LubanOutput, OutputSource } from '../../../main/ets/luban/LubanOutput';
import { createLargePngFixtures, LargePngFixture, loadLargePngFixtures } from './LargePngFixtures';
import { BenchmarkMetrics, benchmarkWorkspace, cleanup, isBenchmarkSelected, measureWithRss, nowMs, printResult,
  sha256 } from './BenchmarkSupport';

const SUITE = 'LargePngBenchmark';
const DIRECTORY = 'arkluban-large-png-benchmark-v1';

type BenchmarkMode = 'buffered' | 'direct';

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

async function runBenchmark(mode: BenchmarkMode): Promise<void> {
  const root = benchmarkWorkspace(DIRECTORY);
  const fixtures = await loadLargePngFixtures(`${root}/inputs`);
  const outputDirectory = await fileIo.mkdtemp(`${root}/outputs-XXXXXX`);
  try {
    const results: MeasuredFixture[] = [];
    const batch: BenchmarkMetrics = await measureWithRss(async (): Promise<void> => {
      for (const fixture of fixtures) {
        const outputPath = `${outputDirectory}/${fixture.name}`;
        const itemStart = nowMs();
        const outputBytes = await compressFixture(fixture, outputPath, mode);
        results.push({ fixture: fixture, outputPath: outputPath, outputBytes: outputBytes, elapsedMs: nowMs() - itemStart });
      }
    });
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
    await printResult(JSON.stringify({ event: 'batch', mode: mode, fixtureCount: fixtures.length,
      elapsedMs: batch.elapsedMs, pid: batch.pid, memoryMethod: batch.memoryMethod, baselineRssKiB: batch.baselineRssKiB,
      baselinePeakRssKiB: batch.baselinePeakRssKiB, peakRssKiB: batch.peakRssKiB, sampleCount: batch.sampleCount }));
  } finally {
    await cleanup(outputDirectory);
  }
}

export default function largePngBenchmark(): void {
  if (!isBenchmarkSelected(SUITE)) {
    return;
  }

  describe(SUITE, () => {
    it('prepare', 0, async () => {
      const root = benchmarkWorkspace(DIRECTORY);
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
      await cleanup(benchmarkWorkspace(DIRECTORY));
      const result: CleanupResult = { event: 'cleaned' };
      await printResult(JSON.stringify(result));
    });
  });
}
