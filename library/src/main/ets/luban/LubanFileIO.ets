import { fileIo } from '@kit.CoreFileKit';

export async function writeAll(fd: number, buffer: ArrayBuffer, length: number = buffer.byteLength): Promise<void> {
  let offset = 0;
  while (offset < length) {
    const remaining = offset === 0 ? buffer : buffer.slice(offset, length);
    const count = await fileIo.write(fd, remaining, { length: length - offset });
    if (count <= 0 || count > length - offset) {
      throw new Error('文件写入未完成');
    }
    offset += count;
  }
}

export async function copyContents(
  sourceFd: number,
  destinationFd: number,
  inspect?: (bytes: Uint8Array) => void,
  sourceSize: number = 256 * 1024
): Promise<void> {
  // URI 提供方可能返回不可 seek 的描述符，按顺序读取并限制缓冲区大小。
  const buffer = new ArrayBuffer(Math.min(sourceSize, 256 * 1024));
  const bytes = inspect === undefined ? undefined : new Uint8Array(buffer);
  while (true) {
    const count = await fileIo.read(sourceFd, buffer);
    if (count === 0) {
      return;
    }
    if (bytes !== undefined) {
      inspect?.(count === bytes.length ? bytes : bytes.subarray(0, count));
    }
    await writeAll(destinationFd, buffer, count);
  }
}
