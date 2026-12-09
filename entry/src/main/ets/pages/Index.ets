import { common } from '@kit.AbilityKit';
import { systemDateTime } from '@kit.BasicServicesKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { Luban, LubanUtils } from '@ark/luban';
import { PhotoHelper } from '../utils/PhotoHelper';

interface SelectedImage {
  path: string;
  previewUri: string;
}

interface CompressInfo {
  sourceName: string;
  originalPreview: string;
  compressedPreview: string;
  compressedPath: string;
  originalSize: number;
  compressedSize: number;
  compressionRatio: number;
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

        if (this.cardList.length > 0 && this.busyMessage === '') {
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

        Text(item.compressedSize < item.originalSize ? `节省 ${item.compressionRatio || '<0.01'}%` : '原样输出')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(item.compressedSize < item.originalSize ? '#14664D' : '#45566F')
          .backgroundColor(item.compressedSize < item.originalSize ? '#E9F6EF' : '#EEF2F7')
          .borderRadius(6)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
      }
      .width('100%')

      Row({ space: 10 }) {
        this.preview('原图', item.originalPreview, item.originalSize, '#17263A')
        this.preview('压缩后', item.compressedPreview, item.compressedSize, '#14664D')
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

          if (item.compressedSize < item.originalSize) {
            Text(`减少 ${LubanUtils.formatFileSize(item.originalSize - item.compressedSize)}`)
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
  preview(label: string, uri: string, size: number, sizeColor: string) {
    Column({ space: 0 }) {
      Image(uri)
        .width('100%')
        .height(168)
        .autoResize(true)
        .objectFit(ImageFit.Contain)
        .backgroundColor('#EBF1F7')

      Column({ space: 4 }) {
        Text(label)
          .fontSize(12)
          .fontColor('#45566F')

        Text(LubanUtils.formatFileSize(size))
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(sizeColor)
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

  private async selectAlbum(maxCount: number): Promise<void> {
    await this.selectSources('等待从相册选图', (): Promise<string[]> => PhotoHelper.selectMultiple(maxCount, false, false));
  }

  private async capturePhoto(): Promise<void> {
    await this.selectSources('等待拍照', async (): Promise<string[]> => {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
      if (context === undefined) {
        throw new Error('当前页面无法打开系统相机');
      }
      const path = await PhotoHelper.takePhoto(context);
      return path === null ? [] : [path];
    });
  }

  private async selectSources(message: string, pick: () => Promise<string[]>): Promise<void> {
    if (this.busyMessage !== '') {
      return;
    }
    this.busyMessage = message;
    this.errorMessage = '';
    let paths: string[] = [];
    try {
      paths = await pick();
      if (paths.length === 0) {
        return;
      }

      const next = Array.from(new Set<string>(paths)).map((path: string): SelectedImage => {
        return { path: path, previewUri: this.toPreviewUri(path) };
      });
      const previous = this.selectedImages;
      const previousCards = this.cardList;
      this.selectedImages = next;
      this.cardList = [];
      this.summaryMessage = '';
      await this.deleteOutputFiles(previousCards);
      await this.releaseUnusedCaptures(previous.map((item: SelectedImage): string => item.path));
    } catch (error) {
      this.errorMessage = (error as Error).message || '无法获取照片';
    } finally {
      await this.releaseUnusedCaptures(paths);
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
      const start = systemDateTime.getUptime(systemDateTime.TimeType.ACTIVE, true);
      const results = await Luban.with(paths)
        .ignoreBy(50)
        .setFocusAlpha(this.keepAlpha)
        .setTargetDir(LubanUtils.getCacheDirPath('luban_demo'))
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
          originalPreview: original.previewUri,
          compressedPreview: this.toPreviewUri(compressedPath),
          compressedPath: compressedPath,
          originalSize: originalSize,
          compressedSize: compressedSize,
          compressionRatio: LubanUtils.calculateCompressionRatio(originalSize, compressedSize)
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
      await this.releaseUnusedCaptures(previous.map((item: SelectedImage): string => item.path));
    } finally {
      this.busyMessage = '';
    }
  }

  private async releaseUnusedCaptures(paths: string[]): Promise<void> {
    for (const path of paths) {
      if (!this.selectedImages.some((item: SelectedImage) => item.path === path)) {
        await PhotoHelper.releaseCapture(path);
      }
    }
  }

  private async deleteOutputFiles(cards: CompressInfo[]): Promise<void> {
    for (const card of cards) {
      if (this.cardList.some((current: CompressInfo) => current.compressedPath === card.compressedPath)) {
        continue;
      }
      try {
        await fileIo.unlink(card.compressedPath);
      } catch (error) {
        console.warn('删除演示输出失败:', error);
      }
    }
  }

  /**
   * 清理临时缓存文件
   */
  private cleanTempCache() {
    try {
      console.log('🧹 开始清理临时缓存...');
      const cleanedCount = LubanUtils.cleanTempCache();
      console.log(`✅ 清理完成，删除了 ${cleanedCount} 个临时文件`);

      // 可以在这里显示一个简单的提示（如果需要的话）
      if (cleanedCount > 0) {
        console.log(`🎉 成功清理 ${cleanedCount} 个临时文件`);
      } else {
        console.log('📁 临时缓存目录为空，无需清理');
      }
    } catch (error) {
      console.error('❌ 清理临时缓存失败:', error);
    }
  }
}
