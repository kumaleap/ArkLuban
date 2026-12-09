import { describe, expect, it } from '@ohos/hypium';
import { CompressionCalculator } from '../main/ets/luban/CompressionCalculator';
import { JpegCopyValidator } from '../main/ets/luban/JpegCopyValidator';

export default function localUnitTest(): void {
  describe('CompressionCalculator', () => {
    it('keeps full-screen photos on the standard JPEG path', 0, () => {
      const nineByTwenty = CompressionCalculator.calculateTarget(1080, 2400);
      const eighteenByNine = CompressionCalculator.calculateTarget(1080, 2160);

      expect(nineByTwenty.isLongImage).assertEqual(false);
      expect(nineByTwenty.targetSizeKb === undefined).assertEqual(true);
      expect(eighteenByNine.isLongImage).assertEqual(false);
      expect(eighteenByNine.targetSizeKb === undefined).assertEqual(true);
    });

    it('searches for a target size at and below the long-image boundary', 0, () => {
      const boundary = CompressionCalculator.calculateTarget(1000, 2500);
      const landscape = CompressionCalculator.calculateTarget(2500, 1000);
      const screenshot = CompressionCalculator.calculateTarget(1000, 4000);

      expect(boundary.isLongImage).assertEqual(true);
      expect(boundary.targetSizeKb).assertEqual(275);
      expect(landscape.isLongImage).assertEqual(true);
      expect(landscape.targetSizeKb).assertEqual(275);
      expect(screenshot.isLongImage).assertEqual(true);
      expect(screenshot.targetSizeKb).assertEqual(100);
    });

    it('returns a zero target for invalid image dimensions', 0, () => {
      const zeroWidth = CompressionCalculator.calculateTarget(0, 100);
      const invalidHeight = CompressionCalculator.calculateTarget(100, Number.NaN);
      const infiniteWidth = CompressionCalculator.calculateTarget(Number.POSITIVE_INFINITY, 100);

      expect(zeroWidth.width).assertEqual(0);
      expect(invalidHeight.height).assertEqual(0);
      expect(infiniteWidth.width).assertEqual(0);
    });
  });

  describe('JpegCopyValidator', () => {
    const scans: Uint8Array = new Uint8Array([
      0xff, 0xd8,
      0xff, 0xe2, 0x00, 0x06, 0x00, 0xff, 0xd9, 0x00, // APP2 中嵌入伪结束标记
      0xff, 0xda, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00,
      0x12, 0xff, 0x00, 0xd9, 0xff, 0xd0, 0x34, // 转义字节和重启标记
      0xff, 0xda, 0x00, 0x08, 0x01, 0x01, 0x00, 0x01, 0x3f, 0x00,
      0x56
    ]);

    it('accepts split markers, multiple scans and trailing data', 0, () => {
      const validator = new JpegCopyValidator();
      for (let index = 0; index < scans.length; index++) {
        validator.consume(scans.subarray(index, index + 1));
      }
      validator.consume(new Uint8Array([0xff]));
      validator.consume(new Uint8Array([0xd9, 0x00, 0x10, 0xff]));
      validator.finish();
    });

    it('rejects a scan cut off after a marker prefix', 0, () => {
      const validator = new JpegCopyValidator();
      validator.consume(scans);
      validator.consume(new Uint8Array([0xff]));
      let failed = false;
      try {
        validator.finish();
      } catch (error) {
        failed = true;
      }
      expect(failed).assertTrue();
    });
  });
}
