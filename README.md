# Luban 图片压缩库 - 鸿蒙版本

[![License](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)
[![Version](https://img.shields.io/badge/version-1.1.0-green.svg)](library/oh-package.json5)

ArkLuban 是参考 [Luban Android 版本](https://github.com/Curzibn/Luban) 和微信朋友圈压缩策略实现的 HarmonyOS ArkTS 图片压缩库。它提供链式 API、批量并发、URI 预处理、EXIF 方向处理、透明通道保留和可调 JPEG 质量，适合在上传、分享、IM、表单图片等场景中降低图片体积。

<p align="center">
  <img src="Luban.gif" alt="ArkLuban 真机拍照压缩及缩放演示" width="200" style="max-width: 100%;" />
</p>

## 目录

- [特性](#特性)
- [安装](#安装)
- [初始化](#初始化)
- [快速开始](#快速开始)
- [结果语义](#结果语义)
- [详细 API](#详细-api)
- [高级用法](#高级用法)
- [常见问题](#常见问题)
- [更新日志](library/CHANGELOG.md)
- [许可证](#许可证)

## 特性

- 基于 Luban 压缩思路，按图片尺寸和体积计算目标压缩参数
- 支持普通文件路径、`file://`、`content://`、`datashare://` 等 URI 输入
- 支持 EXIF 方向读取、旋转和镜像修正
- 支持批量压缩，并可通过 `setMaxConcurrency()` 控制并发数
- 支持 `setQuality()` / `quality` 调整 JPEG 清晰度和体积
- 支持 PNG / WebP 透明通道保留
- 支持 `.get()`、`.getResults()` 和 `.launch()` 三种使用方式
- 小图或压缩后不更小的图片会复制原图作为成功结果，避免输出文件变大

## 安装

要求 HarmonyOS 5.0.0（API 12）及以上。

从 OHPM 安装已上线的版本。

```bash
ohpm install @ark/luban
```

也可以下载 [GitHub Release 的 HAR](https://github.com/kumaleap/ArkLuban/releases/tag/v1.1.0)，把文件放到应用模块目录后安装。以下示例安装 `1.1.0`。

```bash
ohpm install ./ark-luban-1.1.0.har
```

## 初始化

在应用启动时注入一次 `Context`。如果使用默认输出目录、URI 临时文件预处理或缓存清理能力，必须先调用该方法。

```typescript
import { UIAbility } from '@kit.AbilityKit';
import { LubanUtils } from '@ark/luban';

export default class EntryAbility extends UIAbility {
  onCreate(): void {
    LubanUtils.setContext(this.context);
  }
}
```

## 快速开始

### 获取压缩文件路径

`.get()` 在批次完成后返回文件路径数组。如果有图片失败，Promise 会以按输入顺序遇到的第一个错误拒绝。

```typescript
import { Luban } from '@ark/luban';

async function compressOne() {
  const files = await Luban.with('/path/to/image.jpg')
    .ignoreBy(100)
    .setQuality(82)
    .get();

  console.log('压缩后的文件:', files[0]);
}
```

### 批量压缩并保留失败项

如果需要知道每一张图片的成功或失败状态，使用 `.getResults()`。

```typescript
import { Luban } from '@ark/luban';

async function compressBatch(paths: string[]) {
  const results = await Luban.with(paths)
    .ignoreBy(200)
    .setQuality(82)
    .setMaxConcurrency(3)
    .getResults();

  results.forEach((result) => {
    if (result.success) {
      console.log('压缩成功:', result.sourcePath, '=>', result.filePath);
    } else {
      console.error('压缩失败:', result.sourcePath, result.error?.message);
    }
  });
}
```

### 回调模式

`.launch()` 开始时调用 `onStart`，等待整批处理结束后按输入顺序调用 `onSuccess` 或 `onError`。
若 `onSuccess` 抛出异常，库将异常交给 `onError`，然后继续通知后续结果。

```typescript
import { Luban } from '@ark/luban';

Luban.with(['/path/to/image1.jpg', '/path/to/image2.png'])
  .filter((path) => !path.endsWith('.gif'))
  .ignoreBy(200)
  .setQuality(82)
  .setTargetDir('/custom/output/dir')
  .setMaxConcurrency(3)
  .onStart(() => console.log('开始压缩...'))
  .onSuccess((filePath) => console.log('压缩成功:', filePath))
  .onError((error) => console.error('压缩失败:', error))
  .launch();
```

## 结果语义

| 方法 | 返回值 | 失败行为 | 适用场景 |
| --- | --- | --- | --- |
| `.get()` | `Promise<string[]>` | 批次完成后抛出按输入顺序遇到的第一个错误 | 全部成功才继续后续流程 |
| `.getResults()` | `Promise<CompressResult[]>` | 逐项返回成功或失败，包括目标目录准备失败 | 批量压缩、需要定位失败图片 |
| `.launch()` | `Promise<void>` | 通过 `onSuccess` / `onError` 回调通知 | 回调式业务流程 |
| `Luban.compress()` | `Promise<CompressResult>` | 读取源文件或 URI、解码、准备目录和写入失败均返回失败结果 | 快速压缩单张图片 |

`getResults()` 按输入顺序返回通过过滤的图片。自定义 `filter` 抛出异常时，批次的 Promise 会拒绝。

`CompressResult` 结构如下：

```typescript
type CompressCopyReason = 'belowSizeThreshold' | 'belowPixelThreshold' | 'encodedNotSmaller';

interface CompressResult {
  success: boolean;
  sourcePath?: string;
  filePath?: string;
  error?: Error;
  originalSize?: number;
  compressedSize?: number;
  originalWidth?: number;
  originalHeight?: number;
  outputWidth?: number;
  outputHeight?: number;
  originalMimeType?: string;
  outputMimeType?: string;
  copyReason?: CompressCopyReason;
}
```

说明：

- `sourcePath` 是原始输入路径或 URI，失败时可用于定位该项。
- `filePath` 是成功写入的实际输出路径。库按写入的编码或识别出的原图格式确定后缀。指定 `targetPath` 或 `onRename` 后也应通过返回的路径读取输出。
- 原图体积低于 `ignoreBy` 或计算后的目标像素数低于 32 万时，库读取图片头部的尺寸和格式后直接复制原图。原样复制 JPEG 时，会随复制检查主图结束标记，并保留标记后的附加数据。
- 压缩后如果不比原图更小，也会复制原图作为成功结果。
- 成功结果附带文件的像素尺寸和 MIME 类型。原样复制时，`copyReason` 标明是原图文件低于体积阈值、目标像素低于阈值，还是编码后体积未减少。

## 详细 API

### `Luban.with(paths: string | string[]): LubanBuilder`

创建链式压缩构建器。

```typescript
const single = Luban.with('/path/to/image.jpg');

const batch = Luban.with([
  '/path/to/image1.jpg',
  '/path/to/image2.png'
]);
```

### `Luban.compress(sourcePath: string, targetPath?: string, options?: CompressOptions): Promise<CompressResult>`

快速压缩单张图片。省略 `targetPath` 时输出到当前 HAP 的 `cacheDir/luban`。也可以传入完整文件路径或仅传入文件名。

```typescript
const result = await Luban.compress(
  '/path/to/source.jpg',
  '/path/to/target.jpg',
  {
    ignoreBy: 100,
    focusAlpha: false,
    quality: 82
  }
);

if (result.success) {
  console.log(result.filePath);
} else {
  console.error(result.sourcePath, result.error?.message);
}
```

### `LubanBuilder`

```typescript
Luban.with(paths)
  .filter((path) => path.endsWith('.jpg'))
  .ignoreBy(100)
  .setFocusAlpha(true)
  .setQuality(82)
  .setTargetDir('/output/dir')
  .setMaxConcurrency(3)
  .get();
```

| 方法 | 说明 |
| --- | --- |
| `filter(predicate)` | 自定义过滤条件，返回 `false` 的输入不会进入结果数组 |
| `ignoreBy(sizeInKB)` | 默认 `100` KB。设为 `0` 可关闭体积阈值，仍保留 32 万目标像素的原图复制规则 |
| `setFocusAlpha(focusAlpha)` | 是否保留透明通道，适合 PNG / WebP |
| `setQuality(quality)` | 设置 JPEG 质量，建议 `75-85` 起步 |
| `setTargetDir(targetDir)` | 设置输出目录，默认为应用级 `filesDir/luban` |
| `setMaxConcurrency(count)` | 设置批量压缩并发数，默认 `3` |
| `setDecodeMemoryBudget(mebibytes)` | 可选的单批解码位图预算（MiB），传 `0` 关闭 |
| `onStart(callback)` | 压缩开始回调 |
| `onSuccess(callback)` | 单张图片成功回调 |
| `onError(callback)` | 单张图片或整体流程错误回调 |
| `onRename(callback)` | 返回文件名。目标路径与同批次的其他输出或原图冲突时，该项失败 |

### 过滤器

```typescript
import { LubanUtils } from '@ark/luban';

Luban.with(paths)
  .filter(LubanUtils.FILTERS.DEFAULT(200))
  .get();
```

内置过滤器：

- `LubanUtils.FILTERS.IMAGES_ONLY`：按扩展名筛选支持的图片。无扩展名的 URI 会交给压缩入口验证。
- `LubanUtils.FILTERS.EXCLUDE_GIF`：按扩展名保留支持的图片并排除 GIF。
- `LubanUtils.FILTERS.MIN_SIZE(sizeInKB)`：按原始字节数筛选大于指定体积的普通文件。URI 会通过此同步过滤器。
- `LubanUtils.FILTERS.DEFAULT(sizeInKB = 100)`：组合 `EXCLUDE_GIF` 和 `MIN_SIZE`。

自定义过滤器：

```typescript
Luban.with(paths)
  .filter((path) => {
    const isImage = LubanUtils.isImage(path);
    const isNotGif = !path.toLowerCase().endsWith('.gif');
    const isLarge = LubanUtils.isUri(path) || LubanUtils.getFileSizeInKBSync(path) > 500;
    return isImage && isNotGif && isLarge;
  })
  .getResults();
```

### 实用工具

```typescript
import { LubanUtils } from '@ark/luban';

LubanUtils.setContext(context);
LubanUtils.isImage(path);
LubanUtils.getFileExtension(path);
LubanUtils.getFileSizeInKB(path);
LubanUtils.formatFileSize(bytes);
LubanUtils.calculateCompressionRatio(originalSize, compressedSize);
```

## 高级用法

真机 Demo 支持相册单选、多选（最多 5 张）和系统相机拍照。选好照片后点击「开始压缩」。结果卡片左侧是原图，右侧是压缩后图片，各自显示文件大小、尺寸和格式。卡片顶部显示节省比例或原样输出的原因，点按预览可放大查看，长按底部输出路径可复制。列表上方显示本次压缩耗时。

测试透明 PNG / WebP 时，先开启「保留 PNG / WebP 透明通道」，并借助棋盘格观察透明区域。「清理临时缓存」会清除 Demo 拍照和压缩生成的缓存，并在页面上显示清理结果。应用重启后会清理此前留下的 Demo 缓存。

大 PNG 编码的真机耗时和峰值内存对比可通过 [A/B 测试说明](tools/README.md) 运行。

### 调整清晰度

普通图片的默认 JPEG 质量是 `60`。短边与长边之比不超过 `0.4` 的图片按长图处理，默认根据目标体积搜索 JPEG 质量。使用 `setQuality()` 或 `quality` 可指定固定质量，范围为 `5-95`。

建议：

- 普通照片：`75-82`
- 商品图、证件图、带文字截图：`82-90`
- 更关注体积：不设置或使用 `70-75`

```typescript
await Luban.with(paths)
  .setQuality(82)
  .get();

const result = await Luban.compress('/path/source.jpg', undefined, {
  quality: 82
});
```

### 统计压缩结果

需要统计每张图片的原始大小、输出大小和压缩率时，优先使用 `.getResults()`。

```typescript
import { Luban, LubanUtils } from '@ark/luban';

const results = await Luban.with(paths)
  .setQuality(82)
  .getResults();

for (const result of results) {
  if (!result.success || result.originalSize === undefined || result.compressedSize === undefined) {
    console.error('压缩失败:', result.sourcePath, result.error?.message);
    continue;
  }

  const ratio = LubanUtils.calculateCompressionRatio(result.originalSize, result.compressedSize);
  console.log(`${result.sourcePath} 压缩率: ${ratio}%`);
}
```

### 大批量处理

`setMaxConcurrency()` 设置单个批次的并发上限。内存紧张时可调用 `setDecodeMemoryBudget(48)`，库会按目标像素数估算位图占用，再调度多张大图的解码。预算默认关闭。图片数量很多时，可继续分批处理。

例如，批量压缩透明 PNG 时可保留透明通道，并设置单批解码预算。

```typescript
import { Luban } from '@ark/luban';

const pngPaths = ['/path/to/first.png', '/path/to/second.png'];
const results = await Luban.with(pngPaths)
  .setFocusAlpha(true)
  .setMaxConcurrency(3)
  .setDecodeMemoryBudget(48)
  .getResults();

for (const result of results) {
  if (result.success) {
    console.info(result.filePath, result.outputWidth, result.outputHeight);
    console.info(result.outputMimeType, result.copyReason);
  }
}
```

预算按 MiB 计算，只用于调度同时解码的位图。较低的预算可能延长批次处理时间。传入 `0` 可关闭。

```typescript
import { Luban, LubanUtils, CompressResult } from '@ark/luban';

async function compressInBatches(paths: string[]) {
  const batchSize = 30;
  const allResults: CompressResult[] = [];

  for (let index = 0; index < paths.length; index += batchSize) {
    const batch = paths.slice(index, index + batchSize);
    const results = await Luban.with(batch)
      .filter(LubanUtils.FILTERS.DEFAULT())
      .setMaxConcurrency(3)
      .getResults();

    allResults.push(...results);
  }

  return allResults;
}
```

### 保留透明通道

默认输出偏向 JPEG 体积优势。需要保留 PNG / WebP 的透明通道时，启用 `setFocusAlpha(true)`。

```typescript
await Luban.with('/path/to/transparent.png')
  .setFocusAlpha(true)
  .get();
```

### 自定义输出文件名

重命名回调接收原始路径或 URI，可以只返回主文件名。最终后缀以实际输出为准。

```typescript
const batchTime = Date.now();
let nextImage = 1;
await Luban.with(paths)
  .onRename(() => `compressed_${batchTime}_${nextImage++}`)
  .get();
```

### 清理缓存

对于已授权的 URI，库优先直接通过文件描述符读取图片。遇到直接读取或解码不兼容时会尝试创建临时副本，并在处理结束后清理。

`LubanUtils.cleanTempCache()` 默认清理当前 HAP 下的 `tempDir/luban` 和旧版 `cacheDir/luban_temp`。输出文件由调用方在用完后按返回的 `filePath` 管理。

```typescript
const removedCount = LubanUtils.cleanTempCache();
console.log('清理文件数量:', removedCount);
```

## 常见问题

### Q: 批量压缩 10 张，其中 1 张失败，`.get()` 返回什么？

`.get()` 会在批次完成后抛出错误。使用 `.getResults()` 可以同时获得 9 项成功结果和 1 项失败结果。

### Q: 为什么我测试时一直是成功，拿不到失败项？

体积或目标像素低于阈值时，图片会跳过像素解码并原样复制。编码结果达到或超过原图体积时也会复制原图。两种路径都会在复制 JPEG 时检查主图是否有结束标记，截断的 JPEG 返回失败。

### Q: 压缩后图片发糊怎么办？

提高 JPEG 质量，例如：

```typescript
await Luban.with(paths)
  .setQuality(82)
  .get();
```

带文字、证件、商品细节的图片可以尝试 `85-90`。质量越高，文件越大。

### Q: 如何显示压缩后的本地文件？

压缩成功后会返回普通文件路径。实际展示时可以根据业务需要把文件路径转成可用于 `Image` 组件的数据源。

### Q: 什么时候需要 `LubanUtils.setContext()`？

应用启动时初始化一次可使用默认输出目录、URI 临时副本以及缓存和临时目录工具。

## 许可证

本项目采用 [Apache 2.0](LICENSE) 许可证。
