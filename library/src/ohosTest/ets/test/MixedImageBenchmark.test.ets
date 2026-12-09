import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { describe, it } from '@ohos/hypium';
import { CompressFormat, CompressResult, CompressionCalculator, Compressor, ImageLoader, Luban } from '../../../../Index';
import { EncodedOutput, LubanOutput, OutputSource } from '../../../main/ets/luban/LubanOutput';
import { benchmarkWorkspace, cleanup, isBenchmarkSelected, measureWithRss, nowMs, printResult,
  sha256 } from './BenchmarkSupport';
import { createLargePngFixtures } from './LargePngFixtures';
import { createCameraFixtures, createJpegFixtures, LONG_JPEG, MIXED_FILES } from './MixedImageFixtures';

const SUITE = 'MixedImageBenchmark';
const DIRECTORY = 'arkluban-mixed-image-benchmark-v1';

interface Fingerprint {
  name: string;
  sourceWidth: number;
  sourceHeight: number;
  sourceBytes: number;
  sourceSha256: string;
  outputWidth: number;
  outputHeight: number;
  outputBytes: number;
  outputSha256: string;
}

interface JpegStages {
  decodeMs: number;
  encodeMs: number;
  encodeAttempts: number;
  publishMs: number;
}

async function imageInfo(path: string): Promise<image.ImageInfo> {
  const file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
  try {
    const source = image.createImageSource(file.fd);
    try {
      return await ImageLoader.getImageInfo(source);
    } finally {
      await source.release();
    }
  } finally {
    await fileIo.close(file);
  }
}

async function fingerprint(name: string, source: string, output: string): Promise<Fingerprint> {
  const inputInfo = await imageInfo(source);
  const outputInfo = await imageInfo(output);
  if (outputInfo.mimeType !== inputInfo.mimeType) {
    throw new Error(`Image format changed: ${name}`);
  }
  const sourceBytes = (await fileIo.stat(source)).size;
  const outputBytes = (await fileIo.stat(output)).size;
  const sourceHash = await sha256(source);
  const outputHash = await sha256(output);
  if (outputBytes > sourceBytes || (outputBytes === sourceBytes && outputHash !== sourceHash)) {
    throw new Error(`Invalid output size or copy: ${name}`);
  }
  return {
    name: name,
    sourceWidth: inputInfo.size.width, sourceHeight: inputInfo.size.height, sourceBytes: sourceBytes,
    sourceSha256: sourceHash,
    outputWidth: outputInfo.size.width, outputHeight: outputInfo.size.height, outputBytes: outputBytes,
    outputSha256: outputHash
  };
}

function decodeBudgetMiB(): number | undefined {
  const parameters = abilityDelegatorRegistry.getArguments().parameters;
  const raw = parameters['-s decodeBudgetMiB'] ?? parameters['decodeBudgetMiB'];
  if (raw === undefined) {
    return undefined;
  }
  const budget = Number(raw);
  if (!Number.isSafeInteger(budget) || budget <= 0) {
    throw new Error(`Invalid decode budget in MiB: ${raw}`);
  }
  return budget;
}

async function runMixedBatch(concurrency: number): Promise<void> {
  const root = benchmarkWorkspace(DIRECTORY);
  const input = MIXED_FILES.map((name: string): string => `${root}/inputs/${name}`);
  const output = await fileIo.mkdtemp(`${root}/outputs-XXXXXX`);
  try {
    const budget = decodeBudgetMiB();
    let results: CompressResult[] = [];
    const metrics = await measureWithRss(async (): Promise<void> => {
      const builder = Luban.with(input)
        .ignoreBy(0)
        .setFocusAlpha(true)
        .setMaxConcurrency(concurrency)
        .setTargetDir(output);
      if (budget !== undefined) {
        builder.setDecodeMemoryBudget(budget);
      }
      results = await builder.getResults();
    });
    if (results.length !== input.length) {
      throw new Error(`Expected ${input.length} mixed results, got ${results.length}`);
    }

    for (let index = 0; index < results.length; index++) {
      const result = results[index];
      if (!result.success || result.filePath === undefined || result.sourcePath !== input[index]) {
        throw new Error(`Mixed batch failed for ${MIXED_FILES[index]}: ${result.error?.message ?? 'invalid result'}`);
      }
      // The test console accepts at most 1,000 characters per print call.
      const file = await fingerprint(MIXED_FILES[index], input[index], result.filePath);
      await printResult(JSON.stringify({ event: 'mixedFile', file: file }));
    }
    await printResult(JSON.stringify({ event: 'mixed', concurrency: concurrency, decodeBudgetMiB: budget,
      metrics: metrics }));
  } finally {
    await cleanup(output);
  }
}

async function measureLongJpeg(input: string, output: string): Promise<JpegStages> {
  const file = await fileIo.open(input, fileIo.OpenMode.READ_ONLY);
  try {
    const stat = await fileIo.stat(file.fd);
    const source = image.createImageSource(file.fd);
    try {
      const info = await ImageLoader.getImageInfo(source);
      const target = CompressionCalculator.calculateTarget(info.size.width, info.size.height);
      if (info.mimeType !== CompressFormat.JPEG || !target.isLongImage) {
        throw new Error('The phase scenario must use a long JPEG');
      }

      const decodeStart = nowMs();
      const loaded = await ImageLoader.load(source, target, info);
      const decodeMs = nowMs() - decodeStart;
      let encoded: EncodedOutput | undefined;
      let encodeAttempts = 0;
      const encodeStart = nowMs();
      let encodeMs = 0;
      try {
        const data = await Compressor.compress(loaded.pixelMap, CompressFormat.JPEG, target, undefined, (): void => {
          encodeAttempts++;
        });
        encodeMs = nowMs() - encodeStart;
        if (encodeAttempts <= 1 || data.byteLength === 0 || data.byteLength >= stat.size) {
          throw new Error('The long JPEG scenario must exercise quality search and produce a smaller output');
        }
        encoded = data;
      } finally {
        await loaded.pixelMap.release();
      }

      const outputSource: OutputSource = { fd: file.fd, size: stat.size, inode: stat.ino, isUri: false, isJpeg: true };
      const publishStart = nowMs();
      await LubanOutput.save(output, outputSource, encoded);
      return { decodeMs: decodeMs, encodeMs: encodeMs, encodeAttempts: encodeAttempts, publishMs: nowMs() - publishStart };
    } finally {
      await source.release();
    }
  } finally {
    await fileIo.close(file);
  }
}

async function runLongJpeg(): Promise<void> {
  const root = benchmarkWorkspace(DIRECTORY);
  const input = `${root}/inputs/${LONG_JPEG}`;
  const outputDirectory = await fileIo.mkdtemp(`${root}/outputs-XXXXXX`);
  const output = `${outputDirectory}/compressed.jpg`;
  try {
    const stages = await measureLongJpeg(input, output);
    const file = await fingerprint(LONG_JPEG, input, output);
    await printResult(JSON.stringify({ event: 'longJpeg', stages: stages, file: file }));
  } finally {
    await cleanup(outputDirectory);
  }
}

export default function mixedImageBenchmark(): void {
  if (!isBenchmarkSelected(SUITE)) {
    return;
  }
  describe(SUITE, () => {
    it('prepare', 0, async () => {
      const root = benchmarkWorkspace(DIRECTORY);
      await cleanup(root);
      const input = `${root}/inputs`;
      await LubanOutput.ensureDirectory(input);
      await createLargePngFixtures(input);
      await printResult(JSON.stringify({ event: 'prepared', fixtureCount: MIXED_FILES.length }));
    });

    it('prepareJpegs', 0, async () => {
      await createJpegFixtures(`${benchmarkWorkspace(DIRECTORY)}/inputs`);
      await printResult(JSON.stringify({ event: 'preparedJpegs' }));
    });

    it('prepareCamera', 0, async () => {
      await createCameraFixtures(`${benchmarkWorkspace(DIRECTORY)}/inputs`);
      await printResult(JSON.stringify({ event: 'preparedCamera' }));
    });

    it('mixed1', 0, async () => {
      await runMixedBatch(1);
    });

    it('mixed2', 0, async () => {
      await runMixedBatch(2);
    });

    it('mixed3', 0, async () => {
      await runMixedBatch(3);
    });

    it('longJpeg', 0, async () => {
      await runLongJpeg();
    });

    it('cleanup', 0, async () => {
      await cleanup(benchmarkWorkspace(DIRECTORY));
      await printResult(JSON.stringify({ event: 'cleaned' }));
    });
  });
}
