import { fileIo } from '@kit.CoreFileKit';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { describe, expect, it } from '@ohos/hypium';
import { DemoCache } from '../../../main/ets/utils/DemoCache';

async function createFile(path: string): Promise<void> {
  const file = await fileIo.open(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
  await fileIo.close(file);
}

export default function abilityTest(): void {
  describe('DemoCache', () => {
    it('cleans only owned and inactive cache directories', 0, async () => {
      const context = abilityDelegatorRegistry.getAbilityDelegator().getAppContext();
      const root = await fileIo.mkdtemp(`${context.tempDir}/demo-cache-test-XXXXXX`);
      const cache = new DemoCache(root);
      try {
        const output = `${cache.directory}/result.jpg`;
        const captureDirectory = await cache.createCaptureDirectory();
        const capture = `${captureDirectory}/capture.jpg`;
        await createFile(output);
        await createFile(capture);

        const stale = [`${root}/luban-demo-Stale1`, `${root}/luban-capture-Old123`, `${root}/luban_demo`];
        for (const directory of stale) {
          await fileIo.mkdir(directory);
          await createFile(`${directory}/fixture.jpg`);
        }
        const unrelated = `${root}/capture-Other1`;
        const original = `${unrelated}/original.jpg`;
        await fileIo.mkdir(unrelated);
        await createFile(original);

        expect(await DemoCache.clearInactive(root)).assertEqual(stale.length);
        for (const directory of stale) {
          expect(await fileIo.access(directory)).assertFalse();
        }
        expect(await fileIo.access(output)).assertTrue();
        expect(await fileIo.access(capture)).assertTrue();

        await cache.removeCapture(unrelated);
        expect(await fileIo.access(original)).assertTrue();
        await cache.removeCapture(captureDirectory);
        expect(await fileIo.access(capture)).assertFalse();
        expect(await fileIo.access(output)).assertTrue();

        expect(await cache.clear()).assertTrue();
        expect(await fileIo.access(output)).assertFalse();
        expect(await fileIo.access(original)).assertTrue();
      } finally {
        await cache.clear();
        await fileIo.rmdir(root);
      }
    });
  });
}
