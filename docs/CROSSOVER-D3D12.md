# CrossOver D3D12 在 RTX 3070 上的构建与实测

在 M1 Pro 上，CrossOver Steam bottle 中的 x86_64 Steel Nomad 已通过 RTX 3070 eGPU 完成 4K DX12 测试。原版着色器的一轮主界面成绩为 **1990 分，19.90 FPS**。测试关闭 shmirror、逐帧图像导出和 3DMark SystemInfo 扫描。下列构建产物单独放在项目输出目录，运行时配合已经工作的 SiliconWing/NVRM 驱动。

## 从源码构建

在 Apple Silicon Mac 的仓库根目录运行。需要能访问 GitHub、Mesa 和 Meson wrap 指定的依赖站点。为两个构建分别指定新的输出目录。

| 用途 | 工具 |
|---|---|
| macOS x86_64 主机库 | Xcode 与 macOS SDK、Rosetta 2、Git、Meson、Ninja、pkg-config、Python 3 的 Mako 和 PyYAML、glslang、SPIRV-Tools、LLVM、libclc、SPIRV-LLVM-Translator、rustup、bindgen、cbindgen |
| Windows x64 DLL 和探针 | Git、Meson、Ninja、glslang、MinGW-w64 的 x86_64 GCC/G++ 工具链、Wine IDL 编译器（widl） |

本机用 Xcode 27.2、Meson 1.12.1、Ninja 1.13.2、rustc 1.99.1 和 LLVM 23.1.4。Homebrew 的 LLVM、libclc 和 SPIRV-LLVM-Translator 需要匹配主版本。Meson 使用的 Python 必须能导入 `mako` 和 `yaml`。构建脚本从 rustup 选择带 x86_64 标准库的编译器。Homebrew 在 Apple Silicon 上的默认前缀为 `/opt/homebrew`。

```bash
# 已装 Xcode 和 Rosetta 2；Homebrew 工具链示例
brew install meson ninja pkgconf llvm libclc spirv-llvm-translator spirv-tools glslang mingw-w64 rustup
# 给 Mesa 的生成脚本准备 Python 模块，保存在本地构建目录
python3 -m pip install --target "$PWD/out/mesa-python" Mako PyYAML packaging
export PYTHONPATH="$PWD/out/mesa-python${PYTHONPATH:+:$PYTHONPATH}"
export PATH="$(brew --prefix rustup)/bin:$PATH"
rustup toolchain install stable
export RUSTUP_TOOLCHAIN=stable
rustup target add x86_64-apple-darwin
cargo install --locked bindgen-cli --version 0.73.2
cargo install --locked cbindgen --version 0.29.4
bash build/crossover/build-host.sh out/crossover-host
bash build/crossover/build-windows.sh out/crossover-win
```

| 输出 | 用途 |
|---|---|
| `out/crossover-host/lib/libMoltenVK.dylib` | Wine 的 Vulkan 入口，按加载器所在目录找到 NVK |
| `out/crossover-host/lib/libvulkan_nouveau.dylib` | x86_64 NVK，启用 macOS 窗口呈现。脚本检查 ICD 入口和两个 shmirror 导出 |
| `out/crossover-win/bin/` | `dxgi.dll`、`d3d11.dll`、`d3d12.dll`、`d3d12core.dll` 及三个 x64 探针 |

主机脚本下载固定版本的 Mesa（17ca6174）和 NVIDIA open-gpu-kernel-modules（615.78.08），校验归档，在私有源码目录依次应用 macOS、arm64、NVDEC 和 CrossOver 补丁，并从源码编译主机工具 `mesa_clc`、`vtn_bindgen2`。Windows 脚本检出 VKD3D-Proton v2.14.1、DXVK v2.7.1 及对应子模块，核对提交并应用本仓库补丁。两个脚本都可在编译机上运行；使用探针才需要接好 eGPU。

完整原生驱动安装包还有 NVRM、NVAccelArm、双架构 Metal 插件、翻译器和匹配版本的 NVIDIA GSP 固件等前置产物，详见[原生移植记录](ARM64-PORT-NOTES.md)。本页的私有 Wine 加载器和 NVK 应放在同一目录。系统 GPU bundle 中的通用 NVK 由 `build/arm64/package.sh` 合并 arm64 与 x86_64 两个切片。x86_64 的 `nvmtl_nvk_memory_twin` 和 `nvmtl_nvk_cmd_copy_va` 供 Metal 插件选择性启用 shmirror；CrossOver 下列测试全部使用 `NVMTL_SHMIRROR=0`。

## 构建原生驱动安装目录

完成 `build-host.sh` 后，可用同一套固定版本的 Mesa 和 NVIDIA 源码构建原生驱动。运行以下命令会重新生成当前检出的 `out/package-arm64/`。首次验证请使用干净检出。Windows DLL 构建与这一步相互独立。

```bash
bash build/crossover/build-native-package.sh out/crossover-host
```

该入口分别编译原生 arm64 NVK 和 Rosetta x86_64 NVK、RM 静态库、两个 arm64e kext、通用 Metal 插件、两个架构的 Rust 翻译器及启动工具，然后调用打包脚本、执行 ad-hoc 签名并校验 `SHA256SUMS`。运行 CrossOver 时仍用 `out/crossover-host/lib` 中启用窗口呈现的私有 x86_64 NVK。

编译代码可以不提供 GSP 固件。要组装可供 RTX 3070 启动的包，打包前需从匹配的 NVIDIA 615.78.08 驱动取得 `gsp_ga10x.bin`、`ucodes_ga10x.bin` 及原许可证，放在 `out/package-src/Users/Shared/nvfw/nvidia/615.78.08/`；同时支持 Turing 的包还需相应的 tu10x 文件。固件来源与版本校验说明见[移植记录](ARM64-PORT-NOTES.md)。构建脚本不会安装或加载 kext。

## 验证实际设备、内存和呈现

先安装与硬件匹配的 SiliconWing 驱动，确认 NVRM 可以访问 3070，并准备一个可启动的 64 位 CrossOver bottle。实测使用 CrossOver Preview（20260717）和名为 Steam 的 bottle。启动器默认查找 `/Applications/CrossOver.app`；Preview 或自定义安装位置通过 `CROSSOVER_APP` 指定。更换 bottle 可设置 `CX_BOTTLE`。三个探针串行运行，应用程序目录内的 DLL 优先加载。设置 `SILICONWING_TRACE_LOADER=1` 会打印实际提供 ICD 入口的 dylib 路径。

```bash
# 如果使用 Preview，改为本机的实际 .app 路径
export CROSSOVER_APP="/Applications/CrossOver Preview.app"
export CX_BOTTLE=Steam
export SILICONWING_TRACE_LOADER=1
host="$PWD/out/crossover-host/lib"
win="$PWD/out/crossover-win/bin"
build/crossover/run.sh "$host" "$win/memory.exe"
build/crossover/run.sh "$host" "$win/fence.exe"
build/crossover/run.sh "$host" "$win/present.exe"
```

| 检查 | 验收依据 |
|---|---|
| 设备与堆 | memory 探针返回 `UMA=0`、`CacheCoherentUMA=0`，上传、复制至 DEFAULT 并读回 `1234abcd`。在启动前设置 `NVRM_XNU_TRACE=1` 可对照三次分配：DEFAULT 对应 RM 类 `0x0040`（显存），UPLOAD、READBACK 对应 `0x003e`（系统内存）。测试结束后取消该变量 |
| 共享 fence | 子进程打开继承的共享句柄，等待值 6 后信号至 7。父进程先验证等待超时和值仍为 5，再发出 6，看到 7，子进程退出码为 0 |
| 窗口呈现 | present 探针创建 D3D12 队列和 HWND swapchain，交替清屏并 Present。用同一进程的 NVMTL 日志核对 `NVIDIA GeForce RTX 3070` 和 `shmirror: off` |

此路径使用 Wine Vulkan、VKD3D-Proton、NVK 和 NVRM。DXVK 负责 DXGI 和需要 D3D11 的 3DMark 界面。修复涵盖 Metal surface、单适配器跨进程 LUID、离散内存分配与 Wine section 共享 fence。该 fence 的队列信号回退会等 GPU 队列空闲，已验证的范围是上述跨进程信号/等待及 Steel Nomad；其他共享资源及多适配器场景需单独验证。

## 从 3DMark 主界面复测

在 Steam bottle 安装 3DMark Demo 和 Steel Nomad DLC。本次使用的界面目录是 `bin/x64/`，负载目录是 `dlc/steel-nomad-test/windows/bin/x64/`。在界面及其适配器检测程序旁放置本次构建的 DXGI、D3D11、D3D12 和 D3D12Core DLL，在负载目录放置 DXGI、D3D12 和 D3D12Core DLL。保留原文件用于还原，避免更改整个 bottle 的系统 DLL。启动器设置应用局部 DLL 优先、分离显存、共享 fence、NVK 本地命令记录与 Steel Nomad 精确纹理视图。测试时保持其他 GPU 工作负载退出。

```bash
# GAME 是 Steam bottle 内 3DMark Demo 的 macOS 目录
runner="$PWD/build/crossover/run.sh"
host="$PWD/out/crossover-host/lib"
(cd "$GAME" && SteamAppId=231350 SteamGameId=231350 "$runner" "$host" \
  ./bin/x64/3DMark.exe --disable-gpu --disable-gpu-compositing)
```

在界面中关闭 SystemInfo 扫描，选择标准 Steel Nomad（DX12，3840×2160），保持逐帧导出关闭，点击运行。界面启动参数作用于界面合成；实际渲染设备应以工作负载进程日志及结果页核对。成功的结果页显示过 `NVIDIA GeForce RTX 3070 (NVK GA104-A)`。早期版本的 Wine/DXGI 曾显示 Apple M1 Pro 或 GeForce 8800 GTX，单看启动界面的设备名不足以确认渲染路径。

## 性能结果与实验结论

2026-12-10，同一台 M1 Pro 和 RTX 3070。分数与 FPS 取自主界面完整运行。pass 数字来自独立的 GPU 时间戳采样。

| 4K DX12 配置 | 分数 | 平均 FPS |
|---|---:|---:|
| 早期能完成测试的共享 fence 路径 | 150 | 1.50 |
| 修正描述符路径 | 1911 | 19.12 |
| 本地命令记录和精确纹理视图 | 1988 | 19.88 |
| 同配置，后续原版着色器对照 | 1990 | 19.90 |
| 单独优化 GatherFogIntoVolumeTextures | 1982 | 19.82 |
| 单独优化 CalculateFroxelsLightScattering | 1985 | 19.85 |
| 单独重排 DeferredIlluminationPS 读取，两次 | 1990 / 1787 | 19.91 / 17.88 |

窗口呈现路径中，等待完成的中位数由约 658 ms 降至 51 ms，最终显示步骤约 0.89 ms。采样期间共享 fence 的队列空闲回退调用数为零。等待完成的区间包含上游 GPU 工作，不能将这 51 ms 全部记为显示开销。

雾计算中位数从 10.92 降至 10.81 ms。重复执行该 pass 的诊断轮次中，图形引擎忙约 99%，显存控制器忙约 12%，仍不足以细分 ALU 与缓存等待。延迟光照调整读取顺序后从 6.735 降至 6.652 ms；体素光散射从 5.459 降至 5.453 ms。三项着色器实验均保留原采样，未得到可重复的整帧提速。发布构建使用游戏原版着色器。以 19.90 FPS 计，距离 30 FPS 的 33.33 ms 帧预算还差约 16.9 ms。

另一次原生 macOS Metal 版 4K Steel Nomad 的 3070 测量为 14.41 FPS；后端和运行时间均与上述 DX12 对照不同。原生《赛博朋克 2077》在 1280×800、自定义画质、中等纹理、关闭光追和升帧时，最近五次内置 benchmark 为 35.7–36.2 FPS。

## Windows 版《赛博朋克 2077》

2026-12-11，在 Steam bottle 中运行 2.51 版内置基准，分辨率为 1280×800，自定义画质、高纹理，关闭光追、动态分辨率、FSR、帧生成和 shmirror。检查游戏进程加载的私有 NVK，再在相同 ICD 上核对 PCI 设备 `10de:2488`（RTX 3070）。此版本的游戏报告会把显卡名称写成 Apple M1 Pro。

使用原先分开的描述符集时，进入室外后，NVK 描述符池里的采样和存储纹理视图变成了零。CPU 读到的内容和 GPU 着色器读到的一致，送往 Metal 的游戏帧此时已经是黑色。通用 CrossOver 启动器在 GPU 缓存系统内存时自动启用 VKD3D-Proton 的 `mutable_single_set`，让带类型视图和原始缓冲视图共用一个描述符集。此设置适用于通过该入口启动的 D3D12 程序，保留独立显存和系统内存，无需为每个游戏添加规则。

使用单个描述符集后，两次完整基准的室外街景和结尾楼宇都能正确绘制。多个 D3D12 队列在此配置下共享一个 Vulkan 队列，启动器默认使用 `single_queue,no_staggered_submit`，省去 VKD3D 交错提交时插入的 CPU 等待。独立抽帧运行中，开启直接提交后，街道、行人和仰拍楼宇仍正常。下表中超时帧指游戏 `frames.csv` 内超过 33.33 ms 的帧。

| 完整基准 | 平均 FPS | 最低 FPS | 超时帧占比 |
|---|---:|---:|---:|
| 单描述符集，原提交方式，两轮抽帧 | 32.86 / 34.22 | 22.20 / 24.38 | 26.0% / 19.3% |
| 单描述符集，直接提交，抽帧 | 41.21 | 23.85 | 10.1% |
| 最终配置，常规 NVK，两轮关闭抓帧 | 40.79 / 41.77 | 23.48 / 24.15 | 11.0% / 9.4% |

最终默认配置的常规 NVK 复跑中，95% 的帧在 41.42 ms 以内，仍有场景低于 30 FPS。相同构建的 D3D12 探针验证了独立显存分配、上传和读回，以及跨进程 fence 的 5 → 6 → 7 信号顺序。

Steam bottle 已安装本页的 DLL 后，可从仓库根目录复跑。将 `GAME` 指向 Steam 库中的游戏目录。省略 `-benchmark` 即可进入主菜单。

```bash
runner="$PWD/build/crossover/run.sh"
host="$PWD/out/crossover-host/lib"
(cd "$GAME/bin/x64" && SteamAppId=1091500 "$runner" "$host" ./Cyberpunk2077.exe -benchmark)
```

### Steam Play

要让 Steam 库里的「开始」直接使用 3070，只需给运行 Windows 版游戏的 64 位 Steam bottle 配置一次。实测使用 CrossOver Preview 20260717。下面的设置会影响该 bottle 里的其他程序。

1. 完全退出该 bottle 中的 Steam。备份 bottle 的 `cxbottle.conf` 和将要替换的 DLL。在本页的源码构建完成后，把 `out/crossover-win/bin/` 中的 `dxgi.dll`、`d3d11.dll`、`d3d12.dll`、`d3d12core.dll` 放入该 bottle 的 `drive_c/windows/system32/`。实测还在此处使用了 DXVK-NVAPI 提供的 x64 `nvapi64.dll`。若游戏目录已有同名 DLL，核对它们与 bottle 中的版本一致。
2. 编辑 `~/Library/Application Support/CrossOver/Bottles/Steam/cxbottle.conf`，将下列键合并到已有的 `[EnvironmentVariables]` 段，替换同名键并保留其他设置。把示例中的 `/absolute/path/to/repo` 换为自己的仓库绝对路径。Steam 启动时需要能从该目录同时找到 `libMoltenVK.dylib` 和 `libvulkan_nouveau.dylib`。

   ```ini
   [EnvironmentVariables]
   "CX_GRAPHICS_BACKEND" = "wined3d"
   "DYLD_LIBRARY_PATH" = "/absolute/path/to/repo/out/crossover-host/lib"
   "NVMTL_ENABLE" = "1"
   "NVMTL_SHMIRROR" = "0"
   "NVK_CROSSOVER_SPLIT_MEMORY" = "1"
   "NVK_DESC_POOL_BAR" = "0"
   "NVK_SYSMEM_GPU_UNCACHED" = "0"
   "VKD3D_CONFIG" = "single_queue,no_staggered_submit,mutable_single_set"
   "NVK_WINE_SECTION_FENCE" = "1"
   "NVK_CROSSOVER_LOCAL_RECORDS" = "1"
   "MESA_VK_WSI_DEBUG" = "sw"
   "DXVK_CONFIG" = "dxgi.hideNvidiaGpu = False"
   ```

3. 从同一个 bottle 打开 Wine 配置（`winecfg`）。在「应用程序」选择默认设置，在「函数库」分别添加 `dxgi`、`d3d11`、`d3d12`、`d3d12core`、`nvapi64`，将加载顺序设为 `native,builtin`。这会把选择保存到 `HKCU\Software\Wine\DllOverrides`，Steam 重启后也会使用它。
4. 从 CrossOver 重新打开该 bottle 的 Steam，保持游戏的 Steam 启动选项为空，在库里点击《赛博朋克 2077》的「开始」。实测 Steam 通过 REDprelauncher 拉起 `Cyberpunk2077.exe`，游戏进程加载了上述目录中的 NVK，VKD3D 日志确认启用了 `mutable_single_set`。FSR 由游戏内的画质设置控制。

## 本次干净构建验收

2026-12-10 在 Apple Silicon 上将构建所需仓库文件复制到新目录，从固定上游版本下载源码。主机端从零编译 Mesa 的两个生成工具、x86_64 NVK 和 Wine 加载器；Windows 端从零编译四个 PE32+ x64 DLL 及三个探针。运行探针时仅复用本机已安装的内核驱动、Metal 插件和现有 Steam bottle。加载器日志确认三个进程均使用新目录中的 ICD。内存探针读回 `1234abcd`，跨进程 fence 完成 5 → 6 → 7，窗口探针连续六次 Present 成功。上表的 Steel Nomad 分数来自此前的完整主界面测试。

原生安装目录也在独立输出目录中组装过，固件来自单独提供的 615.78.08 文件。两个 arm64e kext 和 Metal bundle 的签名校验通过，安装包的 41 项 SHA-256 全部匹配。Metal 插件、翻译器、NVK 均包含 arm64 与 x86_64；在 NVK 的每个切片中分别用 `nm` 核对了两个 shmirror 符号。本次未安装或重启加载新 kext。

发布此构建入口需同时包含 `build/crossover/`、`nvk/nvk-macos.patch`、`build/arm64/patches/nvk-nvdec.patch` 和本页。其余通用构建依赖（`build_mesa_clc.sh`、`env.sh`、Darwin cross 文件、arm64 和 615 补丁）已在仓库中。上游 Mesa、DXVK、VKD3D-Proton 和 NVIDIA 源码各自保留原项目许可证；构建脚本从对应上游获取源码。

若同时发布本工作树的原生安装包入口，还需带上匹配的 `build/arm64/package.sh`、`build/arm64/build_nvk.sh`、`build/arm64/build_plugin.sh`、`build/arm64/build_nvdec.sh`，以及该版插件引用的 `plugin/video/`、`plugin/NVMTLDevice.m` 和 `plugin/nvmtl_vk.c`。中英文 README 和 CONTRIBUTING 提供文档入口。提交范围只需源码、补丁和文档；`out/`、第三方固件、签名材料和游戏着色器均留在本地。
