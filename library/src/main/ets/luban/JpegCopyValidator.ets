enum JpegState {
  MarkerPrefix,
  Marker,
  LengthHigh,
  LengthLow,
  Segment,
  Scan,
  Complete
}

/** 检查 JPEG 主图是否完整结束，忽略 APP 段内容和 EOI 之后的附加数据。 */
export class JpegCopyValidator {
  private state: JpegState = JpegState.MarkerPrefix;
  private started = false;
  private sawScan = false;
  private inScan = false;
  private segmentMarker = 0;
  private remaining = 0;

  consume(bytes: Uint8Array): void {
    let index = 0;
    while (index < bytes.length) {
      switch (this.state) {
        case JpegState.MarkerPrefix:
          if (bytes[index++] !== 0xff) {
            throw new Error('JPEG 标记无效');
          }
          this.state = JpegState.Marker;
          break;
        case JpegState.Marker:
          this.readMarker(bytes[index++]);
          break;
        case JpegState.LengthHigh:
          this.remaining = bytes[index++] << 8;
          this.state = JpegState.LengthLow;
          break;
        case JpegState.LengthLow:
          this.remaining += bytes[index++] - 2;
          if (this.remaining < 0 || (this.segmentMarker === 0xda && this.remaining < 6)) {
            throw new Error('JPEG 段长度无效');
          }
          this.state = JpegState.Segment;
          if (this.remaining === 0) {
            this.finishSegment();
          }
          break;
        case JpegState.Segment: {
          const skipped = Math.min(this.remaining, bytes.length - index);
          index += skipped;
          this.remaining -= skipped;
          if (this.remaining === 0) {
            this.finishSegment();
          }
          break;
        }
        case JpegState.Scan: {
          const markerIndex = bytes.indexOf(0xff, index);
          if (markerIndex === -1) {
            return;
          }
          index = markerIndex + 1;
          this.state = JpegState.Marker;
          break;
        }
        case JpegState.Complete:
          return;
      }
    }
  }

  finish(): void {
    if (this.state !== JpegState.Complete) {
      throw new Error('JPEG 数据不完整，缺少主图结束标记');
    }
  }

  private readMarker(marker: number): void {
    if (marker === 0xff) {
      return;
    }
    if (!this.started) {
      if (marker !== 0xd8) {
        throw new Error('JPEG 缺少起始标记');
      }
      this.started = true;
      this.state = JpegState.MarkerPrefix;
      return;
    }

    // FF00 是转义的扫描数据，RST 和 TEM 是无需长度的扫描内标记。
    if (this.inScan && (marker === 0x00 || marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7))) {
      this.state = JpegState.Scan;
      return;
    }
    this.inScan = false;
    if (marker === 0xd9 && this.sawScan) {
      this.state = JpegState.Complete;
    } else if (marker === 0x01) {
      this.state = JpegState.MarkerPrefix;
    } else if (marker >= 0xc0 && (marker < 0xd0 || marker > 0xd9)) {
      this.segmentMarker = marker;
      this.state = JpegState.LengthHigh;
    } else {
      throw new Error('JPEG 标记顺序无效');
    }
  }

  private finishSegment(): void {
    this.inScan = this.segmentMarker === 0xda;
    this.sawScan = this.sawScan || this.inScan;
    this.state = this.inScan ? JpegState.Scan : JpegState.MarkerPrefix;
  }
}
