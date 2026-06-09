# tools/

仓库自带的运维 / 调试脚本。这些脚本是源码的一部分，跟随 git 提交，**不是**
build 产物。

## inject_my_ue.bat

`vgamerenderdoc` 的标准抓帧入口脚本。详细的抓帧机制和故障排查请看
`.claude/skills/renderdoc-fork/SKILL.md`。

### 它怎么找 build 产物

脚本启动时按顺序在以下位置寻找 `vgamerenderdoccmd.exe`、`vgamerenderdoc.dll`、
`vgamerenderdocshim64.dll`，第一个三件齐全的就用：

1. **脚本同目录**（`tools\`） —— 发布包模式：把构建产物复制到这里跟脚本一起打包
2. **`%VGAMERENDERDOC_BIN%`** —— 环境变量自定义路径
3. **`<repo>\x64\Release\`** —— VS 默认 Release/x64 输出，**本地开发模式直接生效**
4. **`<repo>\x64\Development\`** —— 备用 Configuration

所以本地开发不用复制任何文件——build 完直接双击 `tools\inject_my_ue.bat`
就能跑（脚本自动从 `..\x64\Release\` 拉产物）。

### 用法

1. VS Build Solution（Release / x64），确保 `x64\Release\` 里有
   `vgamerenderdoccmd.exe`、`vgamerenderdoc.dll`、`vgamerenderdocshim64.dll`
2. 双击 `tools\inject_my_ue.bat`
3. 第一次按 `2` 用文件对话框选游戏 EXE（路径会记到 `tools\game_path.txt`，下次直接回车）
4. 等游戏起来，画面左上角应该有 RenderDoc overlay
5. 按 **F12** 抓一帧
6. **不要关闭 cmd 窗口**——它持有 target-control 连接
7. `.rdc` 落在 `%TEMP%\RenderDoc\`，用 `qvgamerenderdoc.exe → File → Open Capture` 打开

### 给团队同事打发布包

不希望同事自己 build 的话，做个 zip 给他们：

```
vgamerenderdoc-build-YYYYMMDD\
├── inject_my_ue.bat              ← 从 tools\ 复制
├── vgamerenderdoccmd.exe         ← 从 x64\Release\ 复制
├── vgamerenderdoc.dll
├── vgamerenderdocshim64.dll
├── d3dcompiler_47.dll
├── dbghelp.dll
├── symsrv.dll
├── qvgamerenderdoc.exe           ← 可选，方便直接打开 .rdc
├── Qt5Core.dll  Qt5Gui.dll  Qt5Network.dll  Qt5Svg.dll  Qt5Widgets.dll
├── qtplugins\                    ← 整个目录
├── python36.dll  python36.zip  _ctypes.pyd
└── README.txt                    ← 简短的"双击 .bat → 选 EXE → F12"说明
```

打 zip 给同事，他们解压后双击 `inject_my_ue.bat` 就能用——脚本会先看
"同目录"，找到了就直接用，不会去摸不存在的 `x64\Release\`。

### 注意

- `tools\game_path.txt` 是用户私有的状态记录，不要提交（已被 `.gitignore` 屏蔽）
- 不要双击 `.rdc` —— 系统默认关联可能是别的 RenderDoc 版本，会报版本不兼容
- `qvgamerenderdoc.exe → File → Inject into Process`（事后注入）目前不报错但抓不到帧，详见 SKILL.md
- `x64\Release\` 整个目录被 `.gitignore` 屏蔽，**绝对不要**把构建产物 git add 进来
