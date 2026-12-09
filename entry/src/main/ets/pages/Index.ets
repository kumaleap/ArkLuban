import { common } from '@kit.AbilityKit';
import { systemDateTime } from '@kit.BasicServicesKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { Luban, LubanUtils } from '@ark/luban';
import { DemoCache } from '../utils/DemoCache';
import { PhotoHelper } from '../utils/PhotoHelper';

interface SelectedImage {
  path: string;
  previewUri: string;
  captureDirectory?: string;
}

interface ResultImage {
  uri: string;
  size: number;
  width?: number;
  height?: number;
  mimeType?: string;
}

interface CompressInfo {
  sourceName: string;
  original: ResultImage;
  compressed: ResultImage;
  compressedPath: string;
  compressionRatio: number;
  copyLabel: string;
}

@Component
struct Checkerboard {
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));

  build() {
    Canvas(this.context)
      .width('100%')
      .height('100%')
      .onReady(() => this.paint())
      .onAreaChange(() => this.paint())
  }

  private paint(): void {
    const cell = 10;
    const width = this.context.width;
    const height = this.context.height;
    this.context.fillStyle = '#F8FAFC';
    this.context.fillRect(0, 0, width, height);
    this.context.fillStyle = '#DCE5EF';
    for (let row = 0; row * cell < height; row++) {
      for (let x = (row % 2) * cell; x < width; x += 2 * cell) {
        this.context.fillRect(x, row * cell, cell, cell);
      }
    }
  }
}

@Entry
@Component
struct Index {
  @State selectedImages: SelectedImage[] = [];
  @State cardList: CompressInfo[] = [];
  @State keepAlpha: boolean = false;
  @State busyMessage: string = '';
  @State summaryMessage: string = '';
  @State errorMessage: string = '';
  @State showDetail: boolean = false;
  @State detailImage: ResultImage | undefined = undefined;
  @State detailLabel: string = '';
  @State detailCheckerboard: boolean = false;
  @State detailScale: number = 1;
  private pinchStartScale: number = 1;
  private cache: DemoCache | undefined = undefined;
  private preparedCache: boolean = false;

  aboutToAppear(): void {
    if (!this.preparedCache) {
      this.preparedCache = true;
      this.cleanTempCache(false);
    }
  }

  build() {
    Scroll() {
      Column() {
        // 标题
        Text('Luban 图片压缩测试')
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .margin({ top: 20, bottom: 20 })
          .fontColor('#2c3e50')

        Row({ space: 8 }) {
          Button('相册单选')
            .layoutWeight(1)
            .height(46)
            .enabled(this.busyMessage === '')
            .backgroundColor('#3498db')
            .onClick(() => this.selectAlbum(1))

          Button('相册多选')
            .layoutWeight(1)
            .height(46)
            .enabled(this.busyMessage === '')
            .backgroundColor('#3498db')
            .onClick(() => this.selectAlbum(5))

          Button('拍照')
            .layoutWeight(1)
            .height(46)
            .enabled(this.busyMessage === '')
            .backgroundColor('#3498db')
            .onClick(() => this.capturePhoto())
        }
        .width('100%')
        .margin({ bottom: 12 })

        if (this.selectedImages.length > 0) {
          Column({ space: 10 }) {
            Text(`已选 ${this.selectedImages.length} 张`)
              .fontSize(14)

            if (this.cardList.length === 0) {
              Row({ space: 6 }) {
                ForEach(this.selectedImages, (item: SelectedImage) => {
                  Image(item.previewUri)
                    .layoutWeight(1)
                    .height(62)
                    .autoResize(true)
                    .objectFit(ImageFit.Cover)
                    .borderRadius(6)
                }, (item: SelectedImage): string => item.path)
              }
              .width('100%')
            }

            Row() {
              Text('保留 PNG / WebP 透明通道')
                .fontSize(14)
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.keepAlpha })
                .enabled(this.busyMessage === '')
                .onChange((isOn: boolean) => { this.keepAlpha = isOn; })
            }
            .width('100%')

            Row({ space: 8 }) {
              Button('开始压缩')
                .layoutWeight(2)
                .height(46)
                .backgroundColor('#27ae60')
                .enabled(this.busyMessage === '')
                .onClick(() => this.compressSelected())

              Button('清空选择')
                .layoutWeight(1)
                .height(46)
                .type(ButtonType.Normal)
                .enabled(this.busyMessage === '')
                .onClick(() => this.clearSelection())
            }
            .width('100%')
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .margin({ bottom: 12 })
        }

        if (this.busyMessage !== '') {
          Row() {
            LoadingProgress()
              .width(30)
              .height(30)
              .margin({ right: 10 })
            Text(this.busyMessage)
              .fontSize(16)
              .fontColor('#3498db')
          }
          .margin({ bottom: 20 })
        }

        if (this.summaryMessage !== '') {
          Text(this.summaryMessage)
            .fontSize(14)
            .fontColor('#2c3e50')
            .margin({ bottom: 10 })
        }

        if (this.errorMessage !== '') {
          Text(this.errorMessage)
            .fontSize(14)
            .fontColor('#c0392b')
            .margin({ bottom: 10 })
        }

        ForEach(this.cardList, (item: CompressInfo) => {
          this.buildCompressResultCard(item)
        }, (item: CompressInfo): string => item.compressedPath)

        if (this.busyMessage === '') {
          Button('清理临时缓存')
            .width('100%')
            .height(40)
            .type(ButtonType.Normal)
            .backgroundColor('#95a5a6')
            .onClick(() => this.cleanTempCache())
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 20 })
    }
    .height('100%')
    .width('100%')
    .backgroundColor('#F1F5F9')
    .bindContentCover(this.showDetail, this.detailPreview(), {
      onDisappear: () => {
        this.showDetail = false;
        this.detailImage = undefined;
      }
    })
  }

  @Builder
  buildCompressResultCard(item: CompressInfo) {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        Text(item.sourceName)
          .layoutWeight(1)
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor('#17263A')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Text(item.compressed.size < item.original.size ? `节省 ${item.compressionRatio || '<0.01'}%` : item.copyLabel)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(item.compressed.size < item.original.size ? '#14664D' : '#45566F')
          .backgroundColor(item.compressed.size < item.original.size ? '#E9F6EF' : '#EEF2F7')
          .borderRadius(6)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
      }
      .width('100%')

      Row({ space: 10 }) {
        this.preview('原图', item.original, '#17263A')
        this.preview('压缩后', item.compressed, '#14664D')
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      Divider().color('#E1E8F0')

      Column({ space: 5 }) {
        Row({ space: 8 }) {
          Text('输出路径')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor('#45566F')

          Blank()

          if (item.compressed.size < item.original.size) {
            Text(`减少 ${LubanUtils.formatFileSize(item.original.size - item.compressed.size)}`)
              .fontSize(12)
              .fontColor('#14664D')
          }
        }
        .width('100%')

        Text(item.compressedPath)
          .fontSize(12)
          .fontColor('#45566F')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .copyOption(CopyOptions.LocalDevice)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding(14)
    .backgroundColor('#FFFFFF')
    .border({ width: 1, color: '#DCE5EF' })
    .borderRadius(14)
    .margin({ bottom: 12 })
  }

  @Builder
  preview(label: string, picture: ResultImage, sizeColor: string) {
    Column({ space: 0 }) {
      Stack() {
        if (this.supportsTransparency(picture)) {
          Checkerboard()
        }
        Image(picture.uri)
          .width('100%')
          .height('100%')
          .autoResize(true)
          .objectFit(ImageFit.Contain)
      }
      .width('100%')
      .height(168)
      .backgroundColor('#EBF1F7')
      .accessibilityDescription(`查看${label}大图`)
      .onClick(() => this.openDetail(label, picture))

      Column({ space: 4 }) {
        Text(label)
          .fontSize(12)
          .fontColor('#45566F')

        Text(LubanUtils.formatFileSize(picture.size))
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(sizeColor)

        if (this.imageMetadata(picture) !== '') {
          Text(this.imageMetadata(picture))
            .fontSize(11)
            .fontColor('#45566F')
        }
      }
      .width('100%')
      .padding({ left: 10, right: 10, top: 8, bottom: 10 })
      .alignItems(HorizontalAlign.Start)
    }
    .layoutWeight(1)
    .backgroundColor('#F8FAFC')
    .border({ width: 1, color: '#E1E8F0' })
    .borderRadius(10)
    .clip(true)
  }

  @Builder
  detailPreview() {
    if (this.detailImage !== undefined) {
      Column({ space: 14 }) {
        Row({ space: 12 }) {
          Column({ space: 4 }) {
            Text(this.detailLabel)
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
            Text(this.imageMetadata(this.detailImage))
              .fontSize(13)
              .fontColor('#45566F')
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          Button('关闭').onClick(() => { this.showDetail = false; })
        }
        .width('100%')

        Stack() {
          if (this.detailCheckerboard) {
            Checkerboard()
          }
          Image(this.detailImage.uri)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Contain)
            .autoResize(this.resizeDetail(this.detailImage))
            .scale({ x: this.detailScale, y: this.detailScale })
        }
        .width('100%')
        .layoutWeight(1)
        .backgroundColor('#E6EDF5')
        .clip(true)
        .gesture(GestureGroup(GestureMode.Parallel,
          TapGesture({ count: 2 }).onAction(() => { this.detailScale = this.detailScale > 1 ? 1 : 2; }),
          PinchGesture()
            .onActionStart(() => { this.pinchStartScale = this.detailScale; })
            .onActionUpdate((event: GestureEvent) => {
              this.detailScale = Math.max(1, Math.min(4, this.pinchStartScale * event.scale));
            })
        ))

        Row({ space: 8 }) {
          Text('双指缩放 · 双击切换').fontSize(12).layoutWeight(1)
          if (this.supportsTransparency(this.detailImage)) {
            Text('棋盘格').fontSize(12)
            Toggle({ type: ToggleType.Switch, isOn: this.detailCheckerboard })
              .onChange((enabled: boolean) => { this.detailCheckerboard = enabled; })
          }
        }
        .width('100%')
      }
      .width('100%')
      .height('100%')
      .padding(16)
      .backgroundColor('#F1F5F9')
    }
  }

  private openDetail(label: string, picture: ResultImage): void {
    if (this.busyMessage !== '') {
      return;
    }
    this.detailLabel = label;
    this.detailImage = picture;
    this.detailScale = 1;
    this.detailCheckerboard = this.supportsTransparency(picture);
    this.showDetail = true;
  }

  private supportsTransparency(picture: ResultImage): boolean {
    return picture.mimeType === 'image/png' || picture.mimeType === 'image/webp';
  }

  private imageMetadata(picture: ResultImage): string {
    const extension = LubanUtils.getExtensionByMime(picture.mimeType || '', '');
    const format = extension === 'jpg' ? 'JPEG' : extension.toUpperCase();
    if (!picture.width || !picture.height) {
      return format;
    }
    const dimensions = `${picture.width}×${picture.height}`;
    return format ? `${dimensions} · ${format}` : dimensions;
  }

  private resizeDetail(picture: ResultImage): boolean {
    // Decode at full resolution only for a single bounded preview, never for thumbnails.
    return !picture.width || !picture.height || picture.width * picture.height > 12_000_000;
  }

  private originalCopyLabel(reason?: string): string {
    switch (reason) {
      case 'belowSizeThreshold': return '低于体积阈值';
      case 'belowPixelThreshold': return '低于分辨率阈值';
      case 'encodedNotSmaller': return '编码未缩小';
      default: return '原样输出';
    }
  }

  private async selectAlbum(maxCount: number): Promise<void> {
    await this.selectSources('等待从相册选图', async (): Promise<SelectedImage[]> => {
      const paths = await PhotoHelper.selectMultiple(maxCount, false, false);
      return Array.from(new Set<string>(paths)).map((path: string): SelectedImage => {
        return { path: path, previewUri: this.toPreviewUri(path) };
      });
    });
  }

  private async capturePhoto(): Promise<void> {
    await this.selectSources('等待拍照', async (): Promise<SelectedImage[]> => {
      const photo = await PhotoHelper.takePhoto(this.hostContext(), this.getCache());
      if (photo === null) {
        return [];
      }
      return [{ path: photo.path, previewUri: this.toPreviewUri(photo.path), captureDirectory: photo.directory }];
    });
  }

  private async selectSources(message: string, pick: () => Promise<SelectedImage[]>): Promise<void> {
    if (this.busyMessage !== '') {
      return;
    }
    this.busyMessage = message;
    this.errorMessage = '';
    try {
      const next = await pick();
      if (next.length === 0) {
        return;
      }

      const previous = this.selectedImages;
      const previousCards = this.cardList;
      this.selectedImages = next;
      this.cardList = [];
      this.summaryMessage = '';
      await this.deleteOutputFiles(previousCards);
      await this.releaseUnusedCaptures(previous);
    } catch (error) {
      this.errorMessage = (error as Error).message || '无法获取照片';
    } finally {
      this.busyMessage = '';
    }
  }

  private async compressSelected(): Promise<void> {
    if (this.busyMessage !== '' || this.selectedImages.length === 0) {
      return;
    }
    this.busyMessage = '正在压缩';
    this.errorMessage = '';
    const selections = this.selectedImages;
    const paths = selections.map((item: SelectedImage): string => item.path);
    try {
      const outputDir = this.getCache().directory;
      const start = systemDateTime.getUptime(systemDateTime.TimeType.ACTIVE, true);
      const results = await Luban.with(paths)
        .ignoreBy(50)
        .setFocusAlpha(this.keepAlpha)
        .setTargetDir(outputDir)
        .filter((path: string): boolean => LubanUtils.getFileExtension(path) !== 'gif')
        .getResults();
      const elapsedMs = Math.round((systemDateTime.getUptime(systemDateTime.TimeType.ACTIVE, true) - start) / 1000000);

      const cards: CompressInfo[] = [];
      for (const result of results) {
        const original = selections.find((item: SelectedImage) => item.path === result.sourcePath);
        const compressedPath = result.filePath;
        const originalSize = result.originalSize;
        const compressedSize = result.compressedSize;
        if (!result.success || original === undefined || !compressedPath ||
          originalSize === undefined || compressedSize === undefined) {
          if (this.errorMessage === '') {
            this.errorMessage = result.error?.message || '部分照片无法压缩';
          }
          continue;
        }

        cards.push({
          sourceName: this.resultName(original.path),
          original: {
            uri: original.previewUri,
            size: originalSize,
            width: result.originalWidth,
            height: result.originalHeight,
            mimeType: result.originalMimeType
          },
          compressed: {
            uri: this.toPreviewUri(compressedPath),
            size: compressedSize,
            width: result.outputWidth,
            height: result.outputHeight,
            mimeType: result.outputMimeType
          },
          compressedPath: compressedPath,
          compressionRatio: LubanUtils.calculateCompressionRatio(originalSize, compressedSize),
          copyLabel: this.originalCopyLabel(result.copyReason)
        });
      }
      const previousCards = this.cardList;
      this.cardList = cards;
      const skipped = paths.length - results.length;
      const failed = results.length - cards.length;
      this.summaryMessage = `成功 ${cards.length} 张 · ${elapsedMs} ms`;
      if (failed > 0) {
        this.summaryMessage += ` · 失败 ${failed} 张`;
      }
      if (skipped > 0) {
        this.summaryMessage += ` · 跳过 ${skipped} 张 GIF`;
      }
      await this.deleteOutputFiles(previousCards);
    } catch (error) {
      this.errorMessage = (error as Error).message || '压缩失败';
    } finally {
      this.busyMessage = '';
    }
  }

  private toPreviewUri(path: string): string {
    return LubanUtils.isUri(path) ? path : fileUri.getUriFromPath(path);
  }

  private resultName(path: string): string {
    const pathWithoutQuery = LubanUtils.isUri(path) ? LubanUtils.stripQueryAndFragment(path) : path;
    const name = pathWithoutQuery.substring(pathWithoutQuery.lastIndexOf('/') + 1) || '照片';
    try {
      return decodeURIComponent(name);
    } catch (error) {
      return name;
    }
  }

  private async clearSelection(): Promise<void> {
    if (this.busyMessage !== '') {
      return;
    }
    this.busyMessage = '正在清理';
    try {
      const previous = this.selectedImages;
      const previousCards = this.cardList;
      this.selectedImages = [];
      this.cardList = [];
      this.summaryMessage = '';
      this.errorMessage = '';
      await this.deleteOutputFiles(previousCards);
      await this.releaseUnusedCaptures(previous);
    } finally {
      this.busyMessage = '';
    }
  }

  private async releaseUnusedCaptures(photos: SelectedImage[]): Promise<void> {
    const cache = this.cache;
    if (cache === undefined) {
      return;
    }
    for (const photo of photos) {
      if (photo.captureDirectory === undefined || this.selectedImages.some((item: SelectedImage): boolean =>
        item.path === photo.path)) {
        continue;
      }
      try {
        await cache.removeCapture(photo.captureDirectory);
      } catch (error) {
        console.warn('清理拍照缓存失败', error);
      }
    }
  }

  private async deleteOutputFiles(cards: CompressInfo[]): Promise<void> {
    const cache = this.cache;
    if (cache === undefined) {
      return;
    }
    const prefix = `${cache.directory}/`;
    for (const card of cards) {
      if (!card.compressedPath.startsWith(prefix) || card.compressedPath.substring(prefix.length).includes('/') ||
        this.cardList.some((current: CompressInfo): boolean => current.compressedPath === card.compressedPath)) {
        continue;
      }
      try {
        await fileIo.unlink(card.compressedPath);
      } catch (error) {
        console.warn('删除演示输出失败:', error);
      }
    }
  }

  private hostContext(): common.UIAbilityContext {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (context === undefined) {
      throw new Error('当前页面无法访问 Demo 缓存');
    }
    return context;
  }

  private getCache(): DemoCache {
    if (this.cache === undefined) {
      this.cache = new DemoCache(LubanUtils.getCacheDirPath());
    }
    return this.cache;
  }

  private async cleanTempCache(includeCurrent: boolean = true): Promise<void> {
    if (this.busyMessage !== '') {
      return;
    }
    this.busyMessage = '正在清理缓存';
    this.errorMessage = '';
    try {
      let removed = 0;
      if (includeCurrent) {
        this.selectedImages = [];
        this.cardList = [];
        this.summaryMessage = '';
        this.showDetail = false;
        const cache = this.cache;
        this.cache = undefined;
        if (cache !== undefined && await cache.clear()) {
          removed++;
        }
      }
      removed += await DemoCache.clearInactive(LubanUtils.getCacheDirPath());
      if (includeCurrent) {
        this.summaryMessage = removed > 0 ? `已清理 ${removed} 个 Demo 缓存目录` : '没有需要清理的 Demo 缓存';
      }
    } catch (error) {
      this.errorMessage = (error as Error).message || '清理 Demo 缓存失败';
    } finally {
      this.busyMessage = '';
    }
  }
}
