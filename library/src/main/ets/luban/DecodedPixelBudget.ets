export type ReleaseDecodedPixels = () => void;

interface PendingReservation {
  bytes: number;
  admit: (release: ReleaseDecodedPixels) => void;
}

/** Bounds the estimated size of RGBA surfaces that a batch decodes at the same time. */
export class DecodedPixelBudget {
  private readonly capacityBytes: number;
  private remainingBytes: number;
  private readonly pending: PendingReservation[] = [];

  constructor(capacityBytes: number) {
    this.capacityBytes = capacityBytes;
    this.remainingBytes = capacityBytes;
  }

  reserve(bytes: number): Promise<ReleaseDecodedPixels> {
    return new Promise<ReleaseDecodedPixels>((admit) => {
      // A surface larger than the budget still runs once it can use the batch alone.
      this.pending.push({ bytes: Math.min(bytes, this.capacityBytes), admit: admit });
      this.admitPending();
    });
  }

  private admitPending(): void {
    // Let a smaller decode use spare capacity while an older, heavier request waits.
    for (let index = 0; index < this.pending.length;) {
      const next = this.pending[index];
      if (next.bytes > this.remainingBytes) {
        index++;
        continue;
      }
      this.pending.splice(index, 1);
      this.remainingBytes -= next.bytes;
      let released = false;
      next.admit((): void => {
        if (!released) {
          released = true;
          this.remainingBytes += next.bytes;
          this.admitPending();
        }
      });
    }
  }
}
