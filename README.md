# MultiOut — 菜单栏多设备同播工具

MultiOut 是一款常驻 macOS 菜单栏的音频工具：把系统正在播放的音频**同时**送到多个输出设备——有线耳机、蓝牙耳机、外接音箱可以一起出声，每台设备拥有独立的音量滑块，另有一个按比例联动的总音量。

- 纯 Swift + 系统框架，`swiftc` 命令行编译，不依赖 Xcode 与第三方库
- 菜单栏小面板，不占 Dock，随用随点
- 通用二进制，同时支持 Apple Silicon 与 Intel

## 功能

- **多设备同播**：勾选任意输出设备组合，系统音频实时分发到每台设备
- **独立音量**：每台设备单独调节，互不影响
- **总音量**：按比例缩放所有同播设备，保留彼此的相对音量（拖到 0 再拉回来也不会把比例拉平）
- **选择记忆**：勾选的设备按 UID 记住，蓝牙断连重连、耳机拔插后自动回到同播组合
- **排除虚拟输出**：默认隐藏 Audio Router、腾讯会议、BlackHole 这类虚拟设备，偏好自动记住
- **设备变化自动跟随**：插拔、蓝牙断连重连即时感知，同播组合自动重建
- **默认输出保护**：开启前记住默认输出设备及其音量，关闭时原样恢复；原设备已拔出时自动切换到可用的物理输出，保证关闭后始终有声音；同播期间手动切换系统输出时，MultiOut 会主动退出而不抢回控制权
- **异常兜底**：被 `kill`、注销或终端里 Ctrl-C 时会先把系统输出还回去；即使被强杀，下次启动也会清理遗留的聚合设备并还原到你原来的输出
- **开机自启**：面板里一键开关（`SMAppService`，不需要额外的 LaunchAgent）
- **右键菜单**：不用打开面板也能开关同播

## 下载安装

从 [Releases](../../releases/latest) 下载 `MultiOut.zip`，解压后将 **MultiOut.app** 拖入「应用程序」文件夹，双击打开即可，菜单栏会出现扬声器图标。

> App 为 ad-hoc 签名，若首次打开被 Gatekeeper 拦截，请右键点击图标选择「打开」。每个 Release 都附带 `SHA256SUMS.txt`。

发版说明：

- 推送 `v*` 标签 → Release workflow 自动编译通用二进制、跑自检、打包 `MultiOut-<版本>.zip` + `MultiOut.zip` + `SHA256SUMS.txt` 并发布 Release
- 普通 push / PR → CI workflow 只做编译、自检与产物校验，不上传 Release
- 版本号由标签注入 `CFBundleShortVersionString`，不需要手动改 `Info.plist`

## 从源码构建

```bash
./build.sh                      # 编译出 build/MultiOut.app
open build/MultiOut.app         # 启动，菜单栏出现扬声器图标
```

构建脚本支持环境变量：

- `ARCHES`：目标架构，默认 `arm64`，设为 `arm64 x86_64` 可出通用二进制
- `MACOSX_DEPLOYMENT_TARGET`：最低系统版本，默认 `13.0`
- `VERSION` / `BUILD_NUMBER`：写入 `Info.plist` 的版本号（CI 里由 tag 和 run number 注入）
- `SIGN_IDENTITY`：签名标识，默认 `-`（ad-hoc）

命令行自检（不启动界面，验证 Core Audio 链路）：

```bash
build/MultiOut.app/Contents/MacOS/MultiOut --selftest
```

退出码：`0` 通过，`1` 有检查项失败，`2` 环境没有音频输出设备（跳过，CI 视为通过）。自检会短暂切换系统默认输出并改写一次子设备音量，结束前会全部还原——正在播放音频时请勿运行。

图标由代码生成，改了设计后重新出图：

```bash
./tools/make-icon.sh            # 生成 Resources/AppIcon.icns
```

## 使用方法

1. 点击菜单栏的扬声器图标，面板中列出所有输出设备
2. 勾选要同时出声的设备（勾选会被记住），点击「开启同播」
3. 拖动每台设备右侧的滑块独立调音量，底部「总音量」按比例联动
4. 「关闭同播」恢复原来的默认输出

面板顶边固定在菜单栏图标正下方，不遮挡菜单栏；设备较多时列表内部滚动，不会把底部的按钮挤出屏幕。点击面板外任意位置或按 Esc 关闭。右键菜单栏图标可以直接开关同播。

## 工作原理

开启同播时，MultiOut 通过 `AudioHardwareCreateAggregateDevice` 创建一个 stacked 聚合设备（即「音频 MIDI 设置」中的多输出设备），将勾选的设备作为子设备并开启时钟漂移补偿，再把系统默认输出切换到该设备。此后所有 App 播放的音频由 macOS 核心音频服务（coreaudiod）复制分发到每个子设备，MultiOut 不接触音频数据流，同步由系统处理。

时钟主机优先选择非蓝牙设备，只对**非主机**子设备开启漂移补偿；各设备音量通过 `kAudioDevicePropertyVolumeScalar` 写入，优先通道 0 主音量，否则按设备的实际声道数逐通道写入。

## 故障排查

**开启/关闭时听到「啵」一声或短暂断音**：切换聚合设备会重建系统输出链路，属于正常现象；勾选变化已做防抖，连续勾选多台只会重建一次。

**崩溃或强杀后整机没声音**：系统默认输出还停在一个已销毁的聚合设备上。打开「系统设置 → 声音」，把输出切回你的音箱/耳机即可；重新启动 MultiOut 也会自动修复并还原到崩溃前的输出设备。

**某台设备没有声音、但滑块正常**：检查该设备在「音频 MIDI 设置」里的采样率是否与其他设备冲突（例如 44.1kHz 与 48kHz），把采样率调成一致通常可以解决。

**蓝牙耳机延迟明显**：A2DP 本身有 100–200ms 延迟，属物理限制；把蓝牙耳机设为唯一输出可避免听感上的不同步。

## 说明与限制

- 蓝牙耳机（A2DP）存在约 100–200ms 的固有延迟，与有线设备同播时可能听出轻微不同步；时钟漂移补偿只对齐时钟，无法消除固有延迟
- 系统音量键作用于聚合设备本身，各设备的独立音量请使用面板中的滑块调节
- 极少数设备不提供可写的软件音量，对应设备的滑块会显示「需用设备自身音量键」
- 同播聚合设备可在「音频 MIDI 设置」中看到，名为「MultiOut 同播设备」，关闭同播时自动销毁
- 虚拟设备默认隐藏，需要时可以关掉「排除虚拟输出」
- 界面文案目前只有中文

## 项目结构

```
MultiOut/
├── build.sh                        # swiftc 编译 + 组装 .app + 图标 + 签名
├── Info.plist                      # LSUIElement：菜单栏应用，不占 Dock
├── LICENSE                         # MIT
├── Resources/AppIcon.icns          # 应用图标（由 tools/make-icon.sh 生成）
├── tools/
│   ├── make-icon.swift             # CoreGraphics 画图标，输出 10 个尺寸
│   └── make-icon.sh                # iconset → icns
├── .github/workflows/
│   ├── ci.yml                      # push / PR：编译 + 自检 + 产物校验
│   └── release.yml                 # 打 v* 标签：出通用二进制并发布 Release
└── Sources/
    ├── main.swift                  # 入口（含 --selftest 分支）
    ├── AppDelegate.swift           # NSStatusItem + NSPanel + 右键菜单 + 信号兜底
    ├── PanelModel.swift            # 状态：设备列表、选择记忆、音量比例、防抖重建
    ├── PanelView.swift             # SwiftUI 面板
    ├── Preferences.swift           # 偏好与选择持久化（按设备 UID）
    ├── LaunchAtLogin.swift         # 开机自启（SMAppService）与版本号
    ├── AudioDeviceManager.swift    # 设备枚举 / 默认输出 / 插拔监听 / 残留清理
    ├── AggregateController.swift   # 聚合设备创建/销毁/重建、默认输出切换与恢复
    ├── VolumeController.swift      # 每设备音量读写（主音量或逐通道）
    ├── SelfTest.swift              # 命令行自检（可还原、无残留）
    └── CA.swift                    # Core Audio C API 薄封装
```
