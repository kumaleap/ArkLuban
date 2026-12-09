# 大 PNG 真机 A/B 测试

使用 Python 3.9 或更新版本和 DevEco Studio SDK 自带的 `hdc`。真机需开启调试，系统版本至少为 HarmonyOS 5.0.0（API 12）。

## 构建与签名

在 DevEco Studio 中为 `default` 产品配置真机调试签名，并用同一配置构建 Demo HAP 和 `library` 的设备测试 HAP。已安装这两个模块的设备可以直接使用 `--skip-install`。仓库的默认构建配置会生成未签名的 HAP。

```sh
hvigorw --mode module -p module=entry@default -p product=default \
  -p buildMode=debug assembleHap
hvigorw --mode module -p module=library@ohosTest -p product=default \
  -p buildMode=test -p isOhosTest=true genOnDeviceTestHap
```

产物位于 `entry/build/default/outputs/default/` 和 `library/build/default/outputs/ohosTest/`。使用已签名的 `.hap` 文件。

## 运行

```sh
python3 tools/benchmark-large-png.py \
  --app-hap /path/to/entry-signed.hap \
  --test-hap /path/to/library-ohosTest-signed.hap \
  --output png-benchmark.json
```

```sh
python3 tools/benchmark-large-png.py --skip-install --output png-benchmark.json
```

连接多台设备时，用 `--serial` 指定 `hdc list targets` 中的目标。`hdc` 不在 `PATH` 时，用 `--hdc` 指定可执行文件。脚本会在两种模式之间重启 Demo 进程，并在结束时清理测试输入和输出。请在同一设备上依次运行测试。

默认先跑 1 对预热，再跑 5 对正式测量。设置 `--warmups` 和 `--repetitions` 可调整次数。终端打印批次耗时 p50、p95 和 RSS 峰值，`--output` 可保存含预热、各轮和单图明细的 JSON。

## 对比口径

- `buffered` 复用优化前的编码路径，通过 `packing()` 获得 `ArrayBuffer`，再写入文件。
- `direct` 使用 `packToFile()` 编码到暂存文件，按当前实现校验并发布输出。
- 每次 A/B 都读取同一批提前生成的 PNG，包含低熵透明图、高熵透明图和用于触发原图回退的紧凑索引 PNG。两边共用目标尺寸、质量和输出策略，输入生成与日志输出在计时之外。
- 每轮两种模式在独立进程运行，交替执行顺序。批次耗时包含解码、编码和输出发布。输入与输出的 SHA-256、尺寸和体积在测量结束后检查。
- 内存优先使用 `/proc/self/status` 的 RSS 高水位，包含测试进程的基础开销。JSON 同时记录批次开始时的 RSS 和高水位。如果设备限制读取该文件，就使用标注过的 RSS 采样峰值。采样可能漏掉短时尖峰，比对时使用同一种内存指标。

# 混合批次并发与长 JPEG 耗时测试

沿用上面的两个调试 HAP 构建命令。先安装基准版本并保存 JSON，再安装待测版本并用同一台真机对比。

```sh
python3 tools/benchmark-mixed-images.py \
  --serial YOUR_DEVICE_SERIAL \
  --app-hap /path/to/baseline/entry-default-signed.hap \
  --test-hap /path/to/baseline/library-ohosTest-signed.hap \
  --output mixed-baseline.json

python3 tools/benchmark-mixed-images.py \
  --serial YOUR_DEVICE_SERIAL \
  --app-hap /path/to/current/entry-default-signed.hap \
  --test-hap /path/to/current/library-ohosTest-signed.hap \
  --decode-budget-mib 48 \
  --baseline mixed-baseline.json \
  --output mixed-current.json
```

使用同一套测试场景和工具生成基准报告与待测报告。也可以给同一份 HAP 分别运行两次，第一次省略 `--decode-budget-mib`，第二次传入正整数的 MiB 预算。该参数只影响混合批次，JSON 单独记录预算。两份报告可以使用不同的预算。要比较同一版本的并发 1、2、3，只需运行一次并省略 `--baseline`。

- 混合批次用 `Luban.with(...).getResults()` 实际处理六个文件。两张大透明 PNG、两份 1600 × 1200 普通 JPEG，以及两份 6000 × 4000 合成相机尺寸 JPEG。所有轮次读取相同的文件，关闭字节体积跳过阈值。
- 每轮分别跑并发 1、2、3，每个场景重启进程，并轮换执行顺序。默认预热 1 轮并正式测量 5 轮。报告提供批次耗时 p50、p95 和峰值 RSS。p95 使用最近秩法，默认 5 个样本时为该组最大值。
- 长 JPEG 另用 1440 × 5760 的高熵 JPEG，逐轮记录解码、编码、输出发布三段耗时和编码次数。测试要求实际进入多次质量搜索，并写出更小的 JPEG。结果检查都在各阶段计时结束后进行。
- 输入与输出的 SHA-256、尺寸和字节数须在各轮、各并发设置以及基准报告中一致。真机、系统版本、RSS 口径及预热和正式轮数也须一致。所有测试样本都在手机应用沙箱内预先生成，不读取相册。
