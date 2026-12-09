import { describe, expect, it } from '@ohos/hypium';
import { CompressionCalculator } from '../main/ets/luban/CompressionCalculator';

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
}
