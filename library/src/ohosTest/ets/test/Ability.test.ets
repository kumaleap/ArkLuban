import { fileIo, fileUri } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { afterEach, beforeEach, describe, expect, it } from '@ohos/hypium';
import { Luban, LubanUtils } from '../../../../Index';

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

async function createPng(red: number = 255): Promise<ArrayBuffer> {
  const colors = new Uint8Array([red, 0, 0, 255, 0, 0, 0, 0, 0, 255, 0, 255, 0, 0, 255, 255]);
  const pixelMap = await image.createPixelMap(colors.buffer, {
    size: { width: 2, height: 2 },
    srcPixelFormat: image.PixelMapFormat.RGBA_8888,
    pixelFormat: image.PixelMapFormat.RGBA_8888,
    alphaType: image.AlphaType.UNPREMUL
  });
  const packer = image.createImagePacker();
  try {
    return await packer.packing(pixelMap, { format: 'image/png', quality: 95 });
  } finally {
    try {
      await packer.release();
    } finally {
      await pixelMap.release();
    }
  }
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

export default function abilityTest(): void {
  describe('LubanFileBehavior', () => {
    let directory = '';

    beforeEach(async () => {
      const context = abilityDelegatorRegistry.getAbilityDelegator().getAppContext();
      LubanUtils.setContext(context);
      directory = await fileIo.mkdtemp(`${context.tempDir}/luban_test_XXXXXX`);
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

    it('keepsTheActualSuffixAndReplacesTheEntireTarget', 0, async () => {
      const png = await createPng();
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

    it('protectsTheSourceAndRejectsDuplicateBatchOutputs', 0, async () => {
      const png = await createPng();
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
      const firstPng = await createPng();
      const secondPng = await createPng(32);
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
      await writeFixture(source, await createPng());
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
