---
name: renderdoc-fork
description: 当用户在 vgamerenderdoc fork（E:\renderdoc）里调试任何与抓帧相关的问题时使用。包括：hook 没命中、抓不到 .rdc、没有 overlay、"Failed to inject"、EAT-walk 绕过、SetThreadContext 注入异常、capture version 不兼容、build 产物时间戳不一致、给 RenderDoc 加新 hook、合并上游代码等。触发关键词：inject、hook、capture、抓帧、overlay、F12、EAT、魔改、vgamerenderdoc、注入失败、抓不到帧。
---

# vgamerenderdoc Fork 项目知识

这是位于 `E:\renderdoc\` 的 RenderDoc fork（vgamerenderdoc）项目级调试知识。
基线是 RenderDoc 1.45（commit `b7a229043`），在此之上做了三处**功能性**改动，
以便对走自研 EAT-walking 桥接层（D3D12Bridge / DXGIBridge）的 UE5 shipping
工程也能成功抓帧。

## 何时启用此 skill

只要用户在本仓库内调试，并涉及以下任何一项：

- 抓帧失败：没 overlay、按 F12 没生成 `.rdc`、UI 显示 "API: None"
- "Failed to inject" / "DLL injection failed" 弹窗
- 编译出 `vgamerenderdoc.dll` 但游戏完全无视它
- `D3D12CreateDevice_hook` / `CreateDXGIFactory2_hook` 没被进入但 hook "已注册"
- 已抓出来的 `.rdc` 在 qvgamerenderdoc 里打不开（"incompatible version"）
- 要加新 hook、调整改名映射、合并上游 RenderDoc

## 跟上游 RenderDoc 1.45 的真实差异

只有三处真正的**功能性**改动（其余全是单纯改名：`renderdoc` → `vgamerenderdoc`、
`RenderDoc` → `VGameRenderDoc`、注册表项 / 窗口类名 / 共享内存名等）。

### 1. EAT（Export Address Table）hook —— `renderdoc/os/win32/win32_hook.cpp`

目标 UE5 工程里有自研桥接层（`D3D12Bridge::FD3D12DefaultFunctions`、
`DXGIBridge::FDXGIDefaultFunctions` 这种），它解析 API 地址的方式是**直接遍历
PE 导出表**——绕过 IAT，也绕过 GetProcAddress。所以官方 RenderDoc 那两条 hook
路径全部失效。

文件顶部（在 `ApplyHook` 之前）新增：

- `s_InstalledEATHooks` —— `std::map<DWORD*, DWORD>` 去重表，slot → 原 RVA
- `AllocNearModule(byte *moduleBase, size_t size)` —— 用 `VirtualQuery` 在
  `[moduleBase, moduleBase + ~4GB)` 区间扫空闲页，再 `VirtualAlloc` 拿一块。
  trampoline **必须**分配在 moduleBase 之上，因为 EAT RVA 是无符号 32 位。
- `ApplyEATHook(FunctionHook&, HMODULE)` —— 找到目标导出名，构造 12 字节
  trampoline（`48 B8 <imm64> FF E0` = `mov rax, hook; jmp rax`），把
  `funcs[ord]` 槽位改成 trampoline 的 RVA。

调用点位于 `CachedHookData::ApplyHooks` 的 per-DLL 匹配块**最顶部**，
**不能只放在 `module==NULL` 这条 first-time 分支里**。因为 `d3d12.dll` /
`dxgi.dll` 在我们 DllMain 跑之前通常**已经加载**，first-time 分支根本不会触发。

调用块内部的**关键顺序**：

```cpp
// (1) 先用真实的 GetProcAddress 把 hook.orig 填上
for(FunctionHook &hook : it->second.FunctionHooks)
  if(hook.orig && *hook.orig == NULL)
    *hook.orig = GetProcAddress(eatModule, hook.function.c_str());
// (2) 再 patch EAT
for(FunctionHook &hook : it->second.FunctionHooks)
  ApplyEATHook(hook, eatModule);
```

如果反过来——先 patch EAT，再调 `GetProcAddress` 取 orig，因为 EAT 已经被改写，
`GetProcAddress` 会返回 trampoline 自身，于是 `hook.orig` 指向 trampoline，
hook 实现里"调真函数"就调到自己 → 无限递归 → 栈溢出崩溃。

### 2. SetThreadContext（线程劫持）DLL 注入 —— `renderdoc/os/win32/win32_process.cpp`

`InjectDLL` 被完全替换。原版 `CreateRemoteThread + LoadLibraryW` 能用，但是：

- 在目标进程内创建一个新线程——容易被反作弊监控
- **更要命的**是：远程线程跑 DllMain 装 hook 的同时，主线程也在被 ResumeThread
  恢复。两者并发，主线程可能抢先解析 d3d12 导入并 cache 函数指针，**赶在我们
  hook 装好之前**

新版 `InjectDLL` 用**主线程劫持**：

1. `FindMainThread(pid)` —— `Thread32Snapshot` 返回的线程按创建时间排序，
   属于目标 PID 的第一个就是主线程。
2. `GetThreadContext` —— 保存原 RIP。
3. `VirtualAllocEx` 在目标里分配 `[dll 路径 wchar 缓冲区][shellcode]`。
4. 构造 x64 shellcode：
   - `pushfq` + `push rax/rcx/rdx/r8/r9/r10/r11`
   - `sub rsp, 0x28`（16 字节对齐 + 32 字节 shadow space —— Win64 ABI 必须）
   - `mov rcx, <远程 dll 路径>`
   - `mov rax, <LoadLibraryW 地址>`
   - `call rax`
   - `add rsp, 0x28`
   - `pop r11/r10/r9/r8/rdx/rcx/rax` + `popfq`
   - `mov rax, <原 RIP>` + `jmp rax`
5. `SetThreadContext` 把主线程 RIP 改到 shellcode 入口。
6. `ResumeThread` —— 主线程跑 shellcode，dll 被加载（DllMain 跑完，hook 装完）
   **早于任何游戏代码执行**。然后跳回原 RIP，CRT init / `main()` 正常进行。
7. 轮询 `FindRemoteDLL` 最多 ~10 秒，确保返回前 dll 真的已经加载到内存——
   后续 `InjectFunctionCall` 调 `INTERNAL_SetCaptureFile` 等需要找到 dll 基址。
8. 远程 shellcode 内存**故意泄露**（很小，立即释放可能跟还在使用它的 loader 竞争）。

**兼容分支 —— 因为原代码只覆盖了 launch（CREATE_SUSPENDED）场景**，attach 到
正在运行的进程会失败：在 `InjectDLL` 头部，`FindMainThread` 之后调 `SuspendThread`
一次，根据返回值判断走哪条路。

- 返回 0 → 主线程**之前在跑**（"Inject into Process" / attach 场景）。劫持运行中的
  线程会破坏栈状态，且 `SetThreadContext` 对未挂起的线程基本无效。立即 `ResumeThread`
  撤销我们加的 suspend，然后走 `InjectDLLViaCreateRemoteThread` 兜底（经典的
  `VirtualAllocEx + CreateRemoteThread + LoadLibraryW` 路径，专为这个场景保留）。
- 返回 >0 → **之前已经挂起**（launch 路径下 CREATE_SUSPENDED 的状态）。
  撤销我们加的那一次 suspend 让计数完全还原，然后走 SetThreadContext 路径。

`InjectDLLViaCreateRemoteThread` 作为兄弟函数放在 `InjectDLL` 上方。

**注意**：attach-injection 即使 dll 装进去了，**抓帧仍然不会工作**——D3D12
device / swapchain 在注入之前就创建了，没办法事后 wrap。这条 fallback 存在
只是为了让"Inject into Process"菜单不再报 "Failed to inject"，并通过 `RDCLOG`
warning 告诉用户抓帧不会工作。

### 3. 进程注入黑名单 —— `renderdoc/os/win32/sys_win32_hooks.cpp`

`ShouldInject` 里跳过对 NV / AMD / Intel 驱动辅助进程的注入（`nvidia-smi.exe`、
`nvngx_update.exe`、`nvcontainer.exe`、telemetry / overlay 助手、`werfault.exe`、
`conhost.exe` 等等）。

为什么需要：开了 `hookIntoChildren` 后，游戏会通过 `CreateProcessW` 拉起一堆这种
helper。如果我们 hook 钻进了某个 helper，**它会抢占下一个空闲的 target-control
端口**（38921+），导致真正的游戏拿不到端口、UI 永远卡在 "Connection Status:
Connecting / API: None"，日志里全是 `WSAECONNREFUSED`。

黑名单在 `IsBlacklistedChild()` 函数。出现新的"莫名其妙的 helper"就往里加。

## 完整抓帧流程（修复后的）

```
1. inject_my_ue.bat → vgamerenderdoccmd.exe capture --wait-for-exit -d <目录> <游戏exe>
2. Process::LaunchAndInjectIntoProcess → RunProcess(CREATE_SUSPENDED)
3. Process::InjectIntoProcess(pid) → InjectDLL(hProcess, "vgamerenderdoc.dll")
4. SetThreadContext 劫持：shellcode 在游戏代码执行之前加载 dll
5. DllMain → LibraryHooks::RegisterHooks → HookAllModules
6. ApplyHooks(d3d12.dll, ...)：先用 GetProcAddress 填 hook.orig，再 ApplyEATHook
7. d3d12.dll 的 EAT slot（D3D12CreateDevice）改写为 trampoline RVA
8. 游戏的 FD3D12DefaultFunctions::CreateDevice EAT-walk 拿到的就是 trampoline 地址
9. 游戏调 CreateDevice → trampoline → D3D12CreateDevice_hook → wrap real device
10. 按 F12 → 写 .rdc 到 %TEMP%\RenderDoc\ → 用 qvgamerenderdoc.exe 打开
```

## 常见故障与快速诊断

### "Failed to inject vgamerenderdoc.dll into process"

- **从 `inject_my_ue.bat`（launch 路径）触发** ：真实注入失败。看
  `%TEMP%\RenderDoc\<pid>.log` 里 `InjectDLL` 打的 `RDCERR`。常见原因：
  `vgamerenderdoccmd.exe` 旁边缺依赖 dll（需要 `vgamerenderdoc.dll`、
  `vgamerenderdocshim64.dll`、`d3dcompiler_47.dll`、`dbghelp.dll`、`symsrv.dll`），
  或者目标以管理员启动而 RDoc 没有。
- **从 `qvgamerenderdoc.exe → File → Inject into Process`（attach 路径）触发** ：
  加上 SuspendThread 检测分支后理论上不再失败（fallback 到 CreateRemoteThread）。
  仍失败就是 fallback 那条路也炸了，看 RDCERR 定位。

### 游戏正常启动，没 overlay，按 F12 不出 `.rdc`

游戏在通过 EAT-walk 解析图形 API，但 EAT hook 没生效。在 `%TEMP%\RenderDoc\<pid>.log`
里搜：

- 应当出现一行：`EAT hooked export 'D3D12CreateDevice' in module ...`
- 应当出现：`New D3D12 device created: ...`（游戏真渲染时）

如果都没有，可能性：
- **Build 产物时间戳错位**：`driver_d3d12.lib` 比依赖它的 dll 还旧。VS 里
  **Rebuild Solution** 强制全编。诊断：对比 `ls -la E:/renderdoc/x64/Release/obj/d3d12/`
  里 `.obj` 的时间戳 跟 `driver_d3d12.lib` 的时间戳。
- **游戏走的是没 EAT-hook 的 API**（Vulkan / D3D11）。用 ProcessExplorer 的
  下半窗 DLL 列表确认游戏到底加载了哪些图形 dll。

### `.rdc` 打不开："incompatible version 32, newest supported is 23"

dll 端跟 qvgamerenderdoc.exe 的 capture format version 不一致。
`renderdoc/driver/d3d12/d3d12_device.h` 里的 `D3D12InitParams::CurrentVersion`
被升级了，但只有部分 .obj 重编。修法：

```
rmdir /s /q E:\renderdoc\x64\Release\obj
```

然后 VS 里 **Rebuild Solution**。重新抓一次帧；修复前抓的旧 `.rdc` 仍然可能不兼容。

### `EAT hook: trampoline RVA out of range`

`AllocNearModule` 在 `[moduleBase, moduleBase + ~4GB)` 范围里没找到空闲页。
极少见，但地址空间高度碎片化的进程会触发。表现：日志里出现这条 RDCERR，对应那个
导出函数没装上 hook，调用方走真函数。修法：放宽搜索窗口，或用 `MEM_TOP_DOWN`
从范围内向下分配。本项目尚未遇到。

### 双击 `.rdc` 报版本错，但 qvgamerenderdoc 直接打开能行

资源管理器双击 `.rdc` 用的是**系统默认关联**的 RenderDoc——通常是用户之前装过的
官方版本，跟我们 fork 的 capture format 不兼容。**永远用 `qvgamerenderdoc.exe`
→ File → Open Capture** 打开，不要双击。

### 游戏跑得起来但表现异常 / 卡顿

可能是 SetThreadContext 的 shellcode 破坏了寄存器状态。当前 shellcode 保存/恢复
rax/rcx/rdx/r8/r9/r10/r11 + flags 是足够的——因为劫持发生在 entry-point 之前，
没有任何活跃状态需要保存。如果将来扩展到劫持 entry-point 之外的线程，要额外保存
xmm0–xmm5（Win64 ABI 里这些是 volatile 浮点寄存器）。当前不需要。

## Build 关键事项

- 解决方案文件：`E:\renderdoc\renderdoc.sln`。用 **VS 2022** 打开（可能要装
  v140 工具集，因为工程文件标的是 VS2015）。
- 配置：**Release / x64**。
- 第一次构建务必 build 整个 solution，让所有 `.lib` 一致。
- 抓帧相关的核心工程：
  - `vgamerenderdoc` → `vgamerenderdoc.dll`（hook dll，最核心）
  - `vgamerenderdoccmd` → `vgamerenderdoccmd.exe`（`.bat` 调用的命令行启动器）
  - `vgamerenderdocshim` → `vgamerenderdocshim64.dll`（global hook 路径用，
    `inject_my_ue.bat` 不直接用，但部署时一起带上）
  - `qvgamerenderdoc` → `qvgamerenderdoc.exe`（replay UI）
- 输出目录：`E:\renderdoc\x64\Release\`。部署集 = dll + cmd + shim + Qt5* dll
  + `d3dcompiler_47.dll` + `dbghelp.dll` + `symsrv.dll`。

如果 solution explorer 里看不到 `vgamerenderdoccmd` 或 `vgamerenderdocshim`，
顶部搜索框搜 `shim` —— 它们可能在 "Utility" 文件夹下被改了名。

## 用户标准抓帧流程

唯一能正常抓帧的入口是 `tools/inject_my_ue.bat`（脚本本身入 git，运行前把
build 产物复制到 `tools/` 同目录，详见 `tools/README.md`）：

```
inject_my_ue.bat
  → 菜单选游戏 .exe（路径会记到同目录 game_path.txt）
  → vgamerenderdoccmd.exe capture --wait-for-exit -d <游戏目录> <游戏exe>
```

游戏运行期间**保持 cmd 窗口不关**——它持有 target-control 的 TCP 连接。
按 F12 抓帧，`.rdc` 落在 `%TEMP%\RenderDoc\`。用 `qvgamerenderdoc.exe` 打开
（**不要**双击 `.rdc`，除非系统里没装其他版本的 RenderDoc）。

`qvgamerenderdoc.exe → File → Launch Application`（Ctrl+N）跟 `.bat` 等价，
也走同一条 `LaunchAndInjectIntoProcess` 路径。

`File → Inject into Process` 现在不会报 "Failed to inject"，但**抓帧本身不会
工作**（D3D12 设备已创建为 unwrapped 版本）。除非专门测试 fallback 路径，
否则在 `Tools → Settings` 里把 `Allow process injection` 关掉，菜单就不会
出现，避免误用。

## 持续迭代约定

遇到新故障模式时，往本文件的 "常见故障与快速诊断" 一节加一段，结构是：

- 准确的错误信息 / 可观察的现象
- 真实根因（**确认之后**再写，不要把猜测当结论）
- 修复方法

合并上游 RenderDoc 时，重点检查 `win32_hook.cpp` 里 `ApplyHooks` 内的 EAT
hook 调用点是否还在正确位置——周边代码最容易漂移。

## 反模式 —— 不要做的事（这次会话踩过的坑）

- **不要在 `Hooked_GetProcAddress` 里加无 filter 的 `RDCLOG`**。GDI32 的
  `D3DKMT*` 系列每秒被 loader 查询上千次，会把日志淹没。要诊断的话至少
  scope 到包含 `d3d12create` / `createdxgifactory` / `vkcreate` 等关键字的
  函数名再打。
- **不要把 hook 安装代码只放在 `module == NULL` first-time 分支里**。
  d3d12.dll 在 DllMain 跑之前几乎总是已加载，first-time 分支根本不会触发。
  hook 安装必须在 per-DLL 匹配块的**最顶部**。
- **不要把 EAT trampoline 分配在 moduleBase 下方**。EAT 表存的是**无符号**
  32-bit RVA，"负"的 delta 会被截断成巨大的正数 → loader / EAT-walker 跳到
  未映射内存 → 崩溃。
- **不要"为了测试"全局关闭 EAT hook**。这个 fork 存在的全部理由就是 EAT hook，
  关掉它整个流程立刻退化到上游 RenderDoc，对目标工程无效。
- **不要看到现象就跳到"反作弊"假设**——目标项目根本没反作弊。这次会话第一次
  诊断时，几小时浪费在反作弊假设上，真实原因是引擎里的自研 EAT-walking 桥接层。
  排查时永远先用 ProcessExplorer 确认 dll 真的注入进去了，再考虑奇异解释。
- **不要把 build 失败"凭感觉"判断为代码不对**。先看 `obj/` 时间戳，多数情况
  是增量编译没完整生效。`Rebuild Solution` 是诊断 build 问题的第一步。

## 文件速查表

| 路径 | 内容 |
|---|---|
| `renderdoc/os/win32/win32_hook.cpp` | EAT hook 全套（s_InstalledEATHooks、AllocNearModule、ApplyEATHook）+ ApplyHooks 里的调用点 |
| `renderdoc/os/win32/win32_process.cpp` | InjectDLLViaCreateRemoteThread（fallback）、FindMainThread、InjectDLL（SetThreadContext + suspend-count 分支） |
| `renderdoc/os/win32/sys_win32_hooks.cpp` | IsBlacklistedChild + ShouldInject 黑名单（NV/AMD/Intel helper） |
| `renderdoc/api/replay/renderdoc_replay.h` | REPLAY_PROGRAM_MARKER 宏（展开为 `vgamerenderdoc__replay__marker`） |
| `renderdoc/renderdoc.vcxproj` | 设了 `RDOC_BASE_NAME=vgamerenderdoc` 预处理器宏 + `<ProjectName>vgamerenderdoc</ProjectName>` |
| `tools/inject_my_ue.bat` | 用户标准抓帧入口——选 exe、调 vgamerenderdoccmd.exe。脚本是源码资产入 git，但运行需要把 build 产物（vgamerenderdoccmd.exe + 几个 dll）复制到 `tools/` 旁边。详见 `tools/README.md`。 |
