# vgamerenderdoc

基于官方 [RenderDoc](https://github.com/baldurk/renderdoc) **v1.45**
（commit `b7a229043`）的内部 fork，专门为抓取走自研 EAT-walk 桥接层
（`D3D12Bridge::FD3D12DefaultFunctions` / `DXGIBridge::FDXGIDefaultFunctions`
风格）的 UE5 shipping 工程而修改。

> **免责** ：上游 RenderDoc 由 Baldur Karlsson 以 MIT 协议发布，详见
> [LICENSE.md](./LICENSE.md)。本 fork 全部改动同样以 MIT 协议提供，并保留原作
> 者署名。

---

## 跟原版 RenderDoc 1.45 的差异

只有三处**功能性**改动 + 一批**纯改名**。

### 功能性改动（让目标工程能被抓帧）

| # | 改动 | 文件 | 解决的问题 |
|---|---|---|---|
| 1 | 增加 EAT（Export Address Table）hook | `renderdoc/os/win32/win32_hook.cpp` | 目标工程通过手动遍历 PE 导出表来取 D3D12 / DXGI 函数地址，绕过 IAT hook 和 GetProcAddress hook。我们额外改写 `d3d12.dll` / `dxgi.dll` 自身的 EAT 槽位，让它们也指向 hook trampoline。 |
| 2 | 把 `InjectDLL` 从 `CreateRemoteThread + LoadLibraryW` 改为 SetThreadContext 线程劫持 | `renderdoc/os/win32/win32_process.cpp` | 让 dll 加载严格早于游戏 `main()`。同时增加 `SuspendThread` 检测分支，已运行的目标进程自动回退到 CreateRemoteThread 路径（attach 注入场景）。 |
| 3 | 注入黑名单 | `renderdoc/os/win32/sys_win32_hooks.cpp` | 跳过 `nvidia-smi.exe` / `nvngx_update.exe` / `nvcontainer.exe` 等 NV/AMD/Intel 驱动 helper。否则 `hookIntoChildren` 模式下这些 helper 会抢占 target-control 端口（38921+），导致游戏 UI 永远卡在 Connecting。 |

更详细的实现说明、踩坑记录和故障排查，见
[`.claude/skills/renderdoc-fork/SKILL.md`](./.claude/skills/renderdoc-fork/SKILL.md)。

### 改名（不影响功能，纯品牌区分）

| 原版 | 本 fork |
|---|---|
| `renderdoc.dll` / `renderdoccmd.exe` / `renderdocshim64.dll` | `vgamerenderdoc.dll` / `vgamerenderdoccmd.exe` / `vgamerenderdocshim64.dll` |
| `qrenderdoc.exe` | `qvgamerenderdoc.exe` |
| `RDOC_BASE_NAME=renderdoc` | `RDOC_BASE_NAME=vgamerenderdoc` |
| `renderdoc__replay__marker` | `vgamerenderdoc__replay__marker` |
| 注册表项 `RenderDoc.RDCCapture.1` | `VGameRenderDoc.RDCCapture.1` |
| 共享内存 `RenderDocGlobalHookData` | `VGameRenderDocGlobalHookData` |
| Vulkan layer `VK_LAYER_RENDERDOC_Capture` | `VK_LAYER_VGAMERENDERDOC_Capture` |
| 配置目录 `%APPDATA%\renderdoc\` | `%APPDATA%\vgamerenderdoc\` |

改名涉及多个 `.cpp` / `.h` / `.rc` / `.vcxproj` / `.json`，在 git diff 里能看完整列表。

---

## 编译

- **环境** ：Visual Studio 2022（需要 v140 工具集，因为工程文件标注的是 VS2015）
- **打开** ：`renderdoc.sln`
- **配置** ：**Release / x64**
- **构建** ：菜单 `生成 → 重新生成解决方案`（首次必须 Rebuild，否则可能出现
  `driver_d3d12.lib` 时间戳错位导致 capture 版本号不一致）

构建产物默认在 `x64\Release\`：

```
x64\Release\
├── vgamerenderdoc.dll              ← hook dll（核心）
├── vgamerenderdoccmd.exe           ← 命令行启动器
├── vgamerenderdocshim64.dll        ← shim（global hook 路径用）
├── qvgamerenderdoc.exe             ← Qt 替代 UI
├── d3dcompiler_47.dll  dbghelp.dll  symsrv.dll
├── Qt5*.dll  qtplugins\  python36*  _ctypes.pyd
└── ...
```

---

## 抓帧用法

唯一稳定的入口是 [`tools/inject_my_ue.bat`](./tools/inject_my_ue.bat)。脚本本身是
源码资产（入 git），运行时会**自动**寻找 build 产物，不需要手动复制：

```
1. ./tools/inject_my_ue.bat 的搜索顺序（取第一个三件齐全的）：
   ① 脚本同目录（发布包模式）
   ② 环境变量 VGAMERENDERDOC_BIN 指定的目录
   ③ <repo>/x64/Release/         ← 默认 VS Release 输出，开发场景直接生效
   ④ <repo>/x64/Development/     ← 备用 Configuration

2. 第一次双击 .bat：
   - 按 [2] 通过文件对话框选游戏 EXE（路径会记到 tools/game_path.txt）
   - 后续直接回车

3. 等游戏启动，画面左上角应当出现 RenderDoc overlay

4. 按 F12 抓一帧（不要关闭 cmd 窗口！它持有 target-control 连接）

5. .rdc 落在 %TEMP%\RenderDoc\，用 qvgamerenderdoc.exe → File → Open Capture 打开
```

详见 [`tools/README.md`](./tools/README.md)。

### `qvgamerenderdoc.exe → File → Launch Application`（Ctrl+N）

跟 `inject_my_ue.bat` 等价，走同一条 `LaunchAndInjectIntoProcess` 路径。

### `qvgamerenderdoc.exe → File → Inject into Process`

事后注入到运行中的进程。本 fork 修改后**不会再报错**，但**抓帧不会工作**——
D3D12 设备已经创建为非 wrapped 版本，事后注入无法 retrofit-wrap。请走 launch
路径。建议在 `Tools → Settings` 里把 `Allow process injection` 关掉，菜单就不会
显示，避免误用。

---

## 给团队同事打发布包

不需要每个人都 build。生成一个独立分发目录：

```
vgamerenderdoc-build-YYYYMMDD\
├── inject_my_ue.bat              ← 从 tools\ 复制
├── vgamerenderdoccmd.exe         ← 从 x64\Release\ 复制
├── vgamerenderdoc.dll
├── vgamerenderdocshim64.dll
├── d3dcompiler_47.dll  dbghelp.dll  symsrv.dll
├── qvgamerenderdoc.exe           ← 可选，方便直接打开 .rdc
├── Qt5Core.dll  Qt5Gui.dll  Qt5Network.dll  Qt5Svg.dll  Qt5Widgets.dll
├── qtplugins\                    ← 整个目录
└── python36*  _ctypes.pyd
```

打 zip 给同事，他们解压后双击 `inject_my_ue.bat` 就能用——脚本搜索顺序里
"同目录"是第一位，找到产物就直接用。

---

## 故障排查 / 常见问题

完整故障速查表在 [`.claude/skills/renderdoc-fork/SKILL.md`](./.claude/skills/renderdoc-fork/SKILL.md)。
最容易踩的几个：

| 现象 | 直接原因 |
|---|---|
| 双击 `.rdc` 报 "Captured API data was made on a newer incompatible version" | 系统默认关联打开了别的 RenderDoc 版本。**用 `qvgamerenderdoc.exe → File → Open Capture` 打开**，不要双击 |
| 没 overlay，按 F12 没出 `.rdc` | 大概率是 build 产物时间戳错位（增量编译没把所有 .obj 同步）。`rmdir /s /q x64\Release\obj` 然后 Rebuild Solution |
| `Failed to inject vgamerenderdoc.dll` | 检查 dll 旁边是否有 `d3dcompiler_47.dll` / `dbghelp.dll` / `symsrv.dll`；检查目标进程是否以管理员启动而 RDoc 不是 |
| 注入了但游戏的 D3D12 调用没被拦 | 检查日志里有没有 `EAT hooked export 'D3D12CreateDevice' in module ...`。如果没有，说明 `driver_d3d12.lib` 是 stale，Rebuild Solution |

`%TEMP%\RenderDoc\<pid>.log` 是单进程的 RDoc 日志，绝大多数问题第一手证据都在那里。

---

## 仓库结构（重点目录）

```
.
├── .claude/skills/renderdoc-fork/SKILL.md   项目调试知识，跟 git 走，Claude Code 自动加载
├── tools/
│   ├── inject_my_ue.bat                     抓帧入口脚本
│   └── README.md                            tools 目录用法说明
├── renderdoc/                               核心运行库源码
│   ├── os/win32/win32_hook.cpp              ← EAT hook 实现 + ApplyHooks 调用点
│   ├── os/win32/win32_process.cpp           ← SetThreadContext 注入 + CreateRemoteThread fallback
│   └── os/win32/sys_win32_hooks.cpp         ← 注入黑名单
├── renderdoccmd/                            命令行工具源码（vgamerenderdoccmd）
├── renderdocshim/                           注入 shim 源码（vgamerenderdocshim64）
├── qrenderdoc/                              Qt UI 源码（qvgamerenderdoc）
└── x64/Release/                             build 产物，被 .gitignore 屏蔽
```

---

## 协议

MIT，与上游 RenderDoc 一致。详见 [LICENSE.md](./LICENSE.md)。
