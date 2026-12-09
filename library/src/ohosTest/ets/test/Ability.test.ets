import { fileIo, fileUri } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { util } from '@kit.ArkTS';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { afterEach, beforeEach, describe, expect, it } from '@ohos/hypium';
import { Luban, LubanUtils } from '../../../../Index';
import { DecodedPixelBudget, ReleaseDecodedPixels } from '../../../main/ets/luban/DecodedPixelBudget';

async function writeFixture(path: string, bytes: ArrayBuffer): Promise<void> {
  const file = await fileIo.open(path, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
  try {
    if (await fileIo.write(file.fd, bytes) !== bytes.byteLength) {
      throw new Error('测试图片写入不完整');
    }
  } finally {
    await fileIo.close(file);
  }
}

async function createFixture(format: string, red: number = 255): Promise<ArrayBuffer> {
  const pixels = new ArrayBuffer(16);
  new Uint8Array(pixels).set([red, 0, 0, 255, 0, 0, 0, 0, 0, 255, 0, 255, 0, 0, 255, 255]);
  return await packPixels(format, pixels, { width: 2, height: 2 });
}

async function packPixels(format: string, pixels: ArrayBuffer, size: image.Size): Promise<ArrayBuffer> {
  const pixelMap = await image.createPixelMap(pixels, {
    size: size,
    srcPixelFormat: image.PixelMapFormat.RGBA_8888,
    pixelFormat: image.PixelMapFormat.RGBA_8888,
    alphaType: image.AlphaType.UNPREMUL
  });
  try {
    const packer = image.createImagePacker();
    try {
      return await packer.packing(pixelMap, { format: format, quality: 95 });
    } finally {
      await packer.release();
    }
  } finally {
    await pixelMap.release();
  }
}

function truncateJpeg(jpeg: ArrayBuffer): ArrayBuffer {
  const original = new Uint8Array(jpeg);
  if (original[original.length - 2] !== 0xff || original[original.length - 1] !== 0xd9) {
    throw new Error('测试 JPEG 缺少预期的结束标记');
  }

  // APP2 中的 FF D9 不能充当外层 JPEG 的结束标记。
  const appSegment = new Uint8Array([0xff, 0xe2, 0x00, 0x06, 0x00, 0xff, 0xd9, 0x00]);
  const truncated = new ArrayBuffer(original.length + appSegment.length - 4);
  const bytes = new Uint8Array(truncated);
  bytes.set(original.subarray(0, 2));
  bytes.set(appSegment, 2);
  bytes.set(original.subarray(2, original.length - 4), 2 + appSegment.length);
  return truncated;
}

async function matchesFixture(path: string, expected: ArrayBuffer): Promise<boolean> {
  const file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
  try {
    const size = (await fileIo.stat(file.fd)).size;
    if (size !== expected.byteLength) {
      return false;
    }
    const data = new ArrayBuffer(size);
    if (await fileIo.read(file.fd, data) !== size) {
      return false;
    }
    const actual = new Uint8Array(data);
    const fixture = new Uint8Array(expected);
    for (let index = 0; index < size; index++) {
      if (actual[index] !== fixture[index]) {
        return false;
      }
    }
    return true;
  } finally {
    await fileIo.close(file);
  }
}

function largeIndexedPng(): ArrayBuffer {
  // 1440 × 4608 indexed PNG with one black palette entry and tRNS alpha 128.
  // The all-zero scanlines compress to 916 bytes while decoded RGBA exceeds 25 MiB.
  const encoded = 'iVBORw0KGgoAAAANSUhEUgAABaAAABIAAQMAAAApC8UlAAAAA1BMVEUAAACnej3aAAAAAXRSTlOArV5bRgAAA' +
    'z9JREFUeNrtwQENAAAAwqD3T20ON6' +
    'A'.repeat(1078) + 'vg26tAABwU2l/AAAAABJRU5ErkJggg==';
  const decoded = new util.Base64Helper().decodeSync(encoded);
  const fixture = new ArrayBuffer(decoded.length);
  new Uint8Array(fixture).set(decoded);
  return fixture;
}

function padPngWithAncillaryChunk(png: ArrayBuffer): ArrayBuffer {
  const padding = 512 * 1024;
  const iend = png.byteLength - 12;
  const fixture = new ArrayBuffer(png.byteLength + padding + 12);
  const raw = new Uint8Array(png);
  const padded = new Uint8Array(fixture);
  padded.set(raw.subarray(0, iend));
  const view = new DataView(fixture);
  view.setUint32(iend, padding);
  view.setUint32(iend + 4, 0x6c75426e); // Private ancillary chunk luBn.
  view.setUint32(iend + 8 + padding, 0xfc1f216f); // CRC of luBn and 512 KiB of zero bytes.
  padded.set(raw.subarray(iend), iend + padding + 12);
  return fixture;
}

async function assertLargePngAlpha(path: string): Promise<void> {
  const file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
  try {
    const source = image.createImageSource(file.fd);
    try {
      const info = await source.getImageInfo();
      expect(info.mimeType).assertEqual('image/png');
      expect(info.size.width).assertEqual(1440);
      expect(info.size.height).assertEqual(4608);

      const sample = await source.createPixelMap({
        desiredSize: { width: 2, height: 2 },
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888
      });
      try {
        const bytes = new ArrayBuffer(4);
        await sample.readPixels({
          pixels: bytes, offset: 0, stride: 4,
          region: { x: 0, y: 0, size: { width: 1, height: 1 } }
        });
        expect(new Uint8Array(bytes)[3]).assertEqual(128);
      } finally {
        await sample.release();
      }
    } finally {
      await source.release();
    }
  } finally {
    await fileIo.close(file);
  }
}

export default function abilityTest(): void {
  describe('LubanFileBehavior', () => {
    let directory = '';

    beforeEach(async () => {
      const context = abilityDelegatorRegistry.getAbilityDelegator().getAppContext();
      LubanUtils.setContext(context);
      directory = await fileIo.mkdtemp(`${context.tempDir}/luban_test_XXXXXX`);
    });

    it('limitsCombinedDecodedBytesAndLetsSmallerDecodesUseSpareCapacity', 0, async () => {
      const budget = new DecodedPixelBudget(10);
      const releaseLarge = await budget.reserve(8);
      let oversizedStarted = false;
      const oversized = budget.reserve(12).then((release: ReleaseDecodedPixels): ReleaseDecodedPixels => {
        oversizedStarted = true;
        return release;
      });
      const releaseSmall = await budget.reserve(2);
      expect(oversizedStarted).assertFalse();
      releaseSmall();
      await Promise.resolve();
      expect(oversizedStarted).assertFalse();

      releaseLarge();
      const releaseOversized = await oversized;
      let lastStarted = false;
      const last = budget.reserve(4).then((release: ReleaseDecodedPixels): ReleaseDecodedPixels => {
        lastStarted = true;
        return release;
      });
      await Promise.resolve();
      expect(lastStarted).assertFalse();
      releaseOversized();
      const releaseLast = await last;
      releaseLast();
    });

    afterEach(async () => {
      if (directory !== '') {
        await fileIo.rmdir(directory);
        directory = '';
      }
    });

    it('reportsInvalidSmallInputsInBothEntryPoints', 0, async () => {
      const source = `${directory}/invalid.jpg`;
      await writeFixture(source, new ArrayBuffer(3));

      const quick = await Luban.compress(source, `${directory}/out.jpg`);
      const batch = await Luban.with(source).setTargetDir(directory).getResults();

      expect(quick.success).assertFalse();
      expect(batch[0].success).assertFalse();
      expect(batch[0].sourcePath).assertEqual(source);
    });

    it('rejectsTruncatedJpegWithReadableDimensionsInBothEntryPoints', 0, async () => {
      const original = await createFixture('image/jpeg');
      const truncated = truncateJpeg(original);
      const imageSource = image.createImageSource(truncated);
      try {
        const info = await imageSource.getImageInfo();
        expect(info.size.width).assertEqual(2);
        expect(info.size.height).assertEqual(2);
      } finally {
        await imageSource.release();
      }

      const source = `${directory}/truncated.jpg`;
      const existing = `${directory}/existing.jpg`;
      await writeFixture(source, truncated);
      await writeFixture(existing, original);
      const quick = await Luban.compress(source, `${directory}/quick.jpg`);
      const batch = await Luban.with(source).setTargetDir(directory).onRename(() => 'batch.jpg').getResults();
      const overwrite = await Luban.compress(source, existing);

      expect(quick.success).assertFalse();
      expect(batch[0].success).assertFalse();
      expect(batch[0].sourcePath).assertEqual(source);
      expect(LubanUtils.fileExists(`${directory}/quick.jpg`)).assertFalse();
      expect(LubanUtils.fileExists(`${directory}/batch.jpg`)).assertFalse();
      expect(overwrite.success).assertFalse();
      expect(await matchesFixture(existing, original)).assertTrue();
    });

    it('copiesSmallJpegWithTrailingDataByteForByte', 0, async () => {
      const jpeg = await createFixture('image/jpeg');
      const trailer = new Uint8Array([0x00, 0x00, 0x00, 0x0c, 0x66, 0x74, 0x79, 0x70]);
      const withTrailer = new ArrayBuffer(jpeg.byteLength + trailer.byteLength);
      const bytes = new Uint8Array(withTrailer);
      bytes.set(new Uint8Array(jpeg));
      bytes.set(trailer, jpeg.byteLength);

      const source = `${directory}/with-trailer.jpg`;
      const output = `${directory}/copied.jpg`;
      await writeFixture(source, withTrailer);
      const result = await Luban.compress(source, output, { ignoreBy: 0 });

      expect(result.success).assertTrue();
      expect(result.compressedSize).assertEqual(withTrailer.byteLength);
      expect(result.copyReason).assertEqual('belowPixelThreshold');
      expect(result.originalWidth).assertEqual(2);
      expect(result.originalHeight).assertEqual(2);
      expect(result.outputWidth).assertEqual(2);
      expect(result.outputHeight).assertEqual(2);
      expect(result.originalMimeType).assertEqual('image/jpeg');
      expect(result.outputMimeType).assertEqual('image/jpeg');
      expect(await matchesFixture(output, withTrailer)).assertTrue();

      const skipped = await Luban.compress(source, `${directory}/below-size-threshold.jpg`);
      expect(skipped.copyReason).assertEqual('belowSizeThreshold');
    });

    it('reportsActualOutputDimensionsAndMimeForBufferedEncoding', 0, async () => {
      const width = 801;
      const height = 1001;
      const pixels = new ArrayBuffer(width * height * 4);
      new Uint8Array(pixels).fill(255);
      const png = await packPixels('image/png', pixels, { width: width, height: height });
      const sourcePath = `${directory}/odd-size.png`;
      await writeFixture(sourcePath, padPngWithAncillaryChunk(png));
      const result = await Luban.compress(sourcePath, `${directory}/compressed.jpg`, { ignoreBy: 0 });

      expect(result.success).assertTrue();
      expect(result.copyReason === undefined).assertTrue();
      expect(result.originalWidth).assertEqual(801);
      expect(result.originalHeight).assertEqual(1001);
      expect(result.outputWidth).assertEqual(800);
      expect(result.outputHeight).assertEqual(1000);
      expect(result.originalMimeType).assertEqual('image/png');
      expect(result.outputMimeType).assertEqual('image/jpeg');
    });

    it('keepsTheActualSuffixAndReplacesTheEntireTarget', 0, async () => {
      const png = await createFixture('image/png');
      const source = `${directory}/asset`;
      const outputDir = `${directory}/v1.0`;
      await fileIo.mkdir(outputDir);
      await writeFixture(source, png);
      await writeFixture(`${outputDir}/out.png`, new ArrayBuffer(png.byteLength + 128));
      const sourceUri = fileUri.getUriFromPath(source);

      const result = await Luban.compress(sourceUri, `${outputDir}/out`, { focusAlpha: true, ignoreBy: 0 });

      expect(result.success).assertTrue();
      expect(result.sourcePath).assertEqual(sourceUri);
      expect(result.filePath).assertEqual(`${outputDir}/out.png`);
      expect(result.compressedSize).assertEqual(png.byteLength);
      expect((await fileIo.stat(`${outputDir}/out.png`)).size).assertEqual(png.byteLength);
    });

    it('preservesAlphaInLargePngEncodingAndCopiesOriginalIfCandidateGrows', 0, async () => {
      const compact = largeIndexedPng();
      const padded = padPngWithAncillaryChunk(compact);
      const compactPath = `${directory}/compact.png`;
      const paddedPath = `${directory}/padded.png`;
      const encodedPath = `${directory}/encoded.png`;
      const fallbackPath = `${directory}/fallback.png`;
      await writeFixture(compactPath, compact);
      await writeFixture(paddedPath, padded);

      const encoded = await Luban.compress(paddedPath, `${directory}/encoded.jpg`, {
        focusAlpha: true, ignoreBy: 0
      });
      expect(encoded.success).assertTrue();
      expect(encoded.filePath).assertEqual(encodedPath);
      expect(encoded.originalSize).assertEqual(padded.byteLength);
      expect(encoded.outputWidth).assertEqual(1440);
      expect(encoded.outputHeight).assertEqual(4608);
      expect(encoded.outputMimeType).assertEqual('image/png');
      expect(encoded.copyReason === undefined).assertTrue();
      const candidateSize = (await fileIo.stat(encodedPath)).size;
      expect(encoded.compressedSize).assertEqual(candidateSize);
      // Same raster and encoder settings, with an input size above and below the candidate size.
      expect(candidateSize < padded.byteLength && candidateSize > compact.byteLength).assertTrue();
      await assertLargePngAlpha(encodedPath);

      const fallback = await Luban.with(compactPath).setTargetDir(directory).setFocusAlpha(true)
        .ignoreBy(0).onRename(() => 'fallback.jpg').getResults();
      expect(fallback[0].success).assertTrue();
      expect(fallback[0].filePath).assertEqual(fallbackPath);
      expect(fallback[0].originalSize).assertEqual(compact.byteLength);
      expect(fallback[0].compressedSize).assertEqual(compact.byteLength);
      expect(fallback[0].copyReason).assertEqual('encodedNotSmaller');
      expect(fallback[0].outputWidth).assertEqual(1440);
      expect(fallback[0].outputHeight).assertEqual(4608);
      expect(fallback[0].outputMimeType).assertEqual('image/png');
      expect(await matchesFixture(fallbackPath, compact)).assertTrue();
      expect((await fileIo.listFile(directory)).some((name: string) => name.startsWith('.luban-'))).assertFalse();
    });

    it('protectsTheSourceAndRejectsDuplicateBatchOutputs', 0, async () => {
      const png = await createFixture('image/png');
      const first = `${directory}/first.png`;
      const second = `${directory}/second.png`;
      await writeFixture(first, png);
      await writeFixture(second, png);

      const overwriteSource = await Luban.compress(first, `${directory}/./first.png`);
      const results = await Luban.with([first, second]).setTargetDir(directory).setMaxConcurrency(1)
        .onRename(() => 'shared.jpg').getResults();

      expect(overwriteSource.success).assertFalse();
      expect((await fileIo.stat(first)).size).assertEqual(png.byteLength);
      expect(results[0].filePath).assertEqual(`${directory}/shared.png`);
      expect(results[1].success).assertFalse();
      expect(results[1].sourcePath).assertEqual(second);
    });

    it('keepsOtherSourceFilesIntactWhenBatchNamesOverlap', 0, async () => {
      const firstPng = await createFixture('image/png');
      const secondPng = await createFixture('image/png', 32);
      const first = `${directory}/first.png`;
      const second = `${directory}/second.png`;
      const secondUri = fileUri.getUriFromPath(second);
      await writeFixture(first, firstPng);
      await writeFixture(second, secondPng);

      const results = await Luban.with([first, secondUri]).setTargetDir(directory).setMaxConcurrency(1)
        .onRename((source: string) => source === first ? 'second.jpg' : 'first.jpg').getResults();
      const filtered = await Luban.with([first, second]).setTargetDir(directory)
        .filter((source: string) => source === first).onRename(() => 'second.jpg').getResults();

      expect(results[0].success).assertFalse();
      expect(results[1].success).assertFalse();
      expect(filtered[0].success).assertFalse();
      expect(await matchesFixture(first, firstPng)).assertTrue();
      expect(await matchesFixture(second, secondPng)).assertTrue();
    });

    it('reportsSuccessCallbackErrorsAndContinuesNotifying', 0, async () => {
      const source = `${directory}/source.png`;
      await writeFixture(source, await createFixture('image/png'));
      let successes = 0;
      let nextName = 0;
      const failures: string[] = [];

      await Luban.with([source, source]).setTargetDir(directory).setMaxConcurrency(1)
        .onRename(() => `result_${nextName++}`)
        .onSuccess(() => {
          successes++;
          if (successes === 1) {
            throw new Error('after first output');
          }
        })
        .onError((error: Error) => failures.push(error.message))
        .launch();

      expect(successes).assertEqual(2);
      expect(failures.length).assertEqual(1);
      expect(failures[0]).assertEqual('after first output');
    });
  });
}
