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
