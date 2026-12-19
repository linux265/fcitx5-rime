# fcitx5 + Rime（雾凇拼音）自动安装配置

本目录提供一个面向 Linux 桌面的 `fcitx5 + fcitx5-rime + 雾凇拼音(rime-ice)` 自动安装/配置脚本，目标是做到：

- 自动识别常见发行版并安装所需软件包
- 安装/更新雾凇拼音（优先使用本地离线包）
- 自动写入推荐的 Rime 与 fcitx5 用户配置
- 配置 X11 / Wayland 输入法环境变量与自启动
- 支持重复执行、备份、卸载与 dry-run 预览

> 适合“装好系统后，一条命令把中文输入法配好”的场景。

## 目录内容

```text
.
├── install.sh                      # 主安装脚本
└── vendor/
    ├── rime-ice-full.tar.gz        # 内置雾凇拼音完整包（离线安装优先使用）
    └── rime-ice-full.tar.gz.sha256 # 离线包 SHA256 校验文件
```

## 功能说明

脚本默认会完成以下工作：

1. **检测系统与包管理器**（支持 apt/dnf/pacman/zypper/apk/xbps）。
2. **安装系统依赖**（可用 `--skip-deps` 跳过）：
   - 必装：`fcitx5`、`fcitx5-rime`
   - 可选：`fcitx5-chinese-addons`、配置工具、GTK/Qt 前端模块、librime 插件、`im-config`、`unzip`、`fontconfig` 等（缺包会自动跳过）
   - 若系统缺少中文字体，会尝试安装 Noto CJK / 文泉驿字体
3. **安装雾凇拼音**到用户目录：`~/.local/share/fcitx5/rime`
   - 来源优先级：`--rime-dir` 指定源 > 内置 `vendor/` 目录/压缩包 > `--rime-url`/内置下载地址
   - 内置压缩包存在时会进行 SHA256 校验
   - 复制时会保留用户数据（如 `*.userdb`、`sync/`、`installation.yaml`、`user.yaml`、已有 `*.custom.yaml` 等）
4. **写入推荐配置**（默认不强行覆盖已有自定义文件，除非 `--force`）：
   - `default.custom.yaml`：仅启用 `rime_ice`（雾凇全拼），候选词 `9` 个
   - `rime_ice.custom.yaml`：默认进入中文状态
5. **配置 fcitx5**：
   - 确保输入法组中包含 `keyboard-us` 与 `rime`
   - 将默认输入法设为 `rime`
   - 若 `rime` 插件被禁用则尝试启用
6. **配置环境变量与自启动**：
   - 写入 `~/.config/environment.d/90-fcitx5.conf`
   - 在 `~/.xprofile` / `~/.profile` 中维护带标记的配置块（可安全卸载）
   - KDE 环境下写入 `~/.config/plasma-workspace/env/fcitx5.sh`
   - 必要时配置 `im-config` 与用户级 autostart
   - 检测并禁用用户级 IBus 自启动冲突（卸载时可恢复）
   - 对 i3/sway/Hyprland/Openbox 给出手动自启动提示
7. **预编译词典/重启 fcitx5**（图形会话下）并输出检查结果。

## 支持的发行版

脚本按包管理器自动适配：

| 发行版/家族 | 包管理器 |
|---|---|
| Debian / Ubuntu / Linux Mint | `apt` |
| Fedora / RHEL / CentOS | `dnf` |
| Arch Linux / Manjaro | `pacman` |
| openSUSE | `zypper` |
| Alpine Linux | `apk` |
| Void Linux | `xbps` |

其他发行版可手动安装 `fcitx5`、`fcitx5-rime` 后，使用 `--skip-deps` 仅执行用户态配置。

## 使用方法

在仓库目录执行：

```bash
# 预览将要执行的动作（不做实际修改）
bash install.sh --dry-run

# 正式安装/更新（可重复执行）
bash install.sh

# 不安装系统包，只配置当前用户（适合已手装依赖/无 sudo/容器）
bash install.sh --skip-deps

# 使用本地雾凇拼音目录或压缩包
bash install.sh --rime-dir ~/Downloads/full.zip

# 从指定 URL 下载雾凇拼音
bash install.sh --rime-url https://example.com/full.zip

# 卸载本脚本写入的用户配置（不卸载系统软件包）
bash install.sh --uninstall
```

### 常用参数

| 参数 | 说明 |
|---|---|
| `-n, --dry-run` | 只预览，不做任何修改 |
| `-y, --yes` | 预留参数（当前脚本无交互提示） |
| `--skip-deps` | 跳过系统软件包安装，只配置用户目录 |
| `--no-font` | 不安装中文字体 |
| `--no-restart` | 安装后不自动重启 fcitx5 |
| `--force` | 覆盖已有 Rime 自定义配置；备份失败时也继续（谨慎） |
| `--rime-dir PATH` | 使用本地 rime-ice 目录或 `full.zip`/`tar.gz` |
| `--rime-url URL` | 从指定地址下载 rime-ice |
| `--uninstall` | 卸载脚本写入的用户配置（含恢复被禁用的 IBus 自启动） |
| `-h, --help` | 查看帮助 |

## 安装后验证

安装完成后建议：

1. **注销并重新登录**（让环境变量对所有程序生效）。
2. 使用快捷键测试：
   - `Ctrl+Space`：启用/关闭输入法
   - `Shift`：中英文切换
   - `F4`：方案/功能开关（简繁、Emoji、全角等）
   - `-` / `=`：候选翻页，`Space` 上屏
3. 在输入框中输入 `wusong`，应能看到候选 `雾凇`。

可选排查命令：

```bash
fcitx5-remote -n      # 查看当前输入法
fcitx5-diagnose       # 查看 fcitx5 诊断信息
```

## 配置与备份位置

- Rime 用户目录：`~/.local/share/fcitx5/rime`
- fcitx5 用户配置：`~/.config/fcitx5/`
- 脚本状态/备份：`~/.config/fcitx5-rime-installer/`
  - 旧 Rime 配置备份：`backups/rime-*.tar.gz`
  - 原始 fcitx5 profile 备份：`profile.orig`（若原本不存在则记录 `.absent` 标记）
  - 原始 `~/.xinputrc` 备份：`xinputrc.orig`（或 `.absent` 标记）

## 卸载说明

```bash
bash install.sh --uninstall
```

卸载行为：

- 仅移除**本脚本写入**的用户配置（带标记文件/配置块）
- 不会自动卸载系统软件包
- 若 `~/.local/share/fcitx5/rime` 不是由本脚本安装（缺少标记文件），会跳过删除以避免误伤
- 会尽量恢复安装前的 `profile` / `~/.xinputrc` 状态

## 注意事项

- 请**不要用 `sudo` 直接运行整个脚本**；脚本会在需要安装系统包时自行调用 `sudo`。
- 系统包安装需要管理员权限；用户配置写入当前用户家目录。
- `--dry-run` 会读取当前系统状态并展示将要执行的动作，但不会修改文件或安装包。
- 在无图形会话/容器环境中，脚本会跳过 fcitx5 实际重启；登录桌面后生效。
- 若自动识别不到包管理器，请手动安装依赖后使用 `--skip-deps`。

## 本次校验记录（2026-12-17）

在当前环境（Linux Mint 22.3 / apt / bash）对本仓库进行了以下校验：

- `bash -n install.sh`：语法检查通过
- `sha256sum -c vendor/rime-ice-full.tar.gz.sha256`（在 `vendor/` 目录）：离线包校验通过
- `tar -tzf vendor/rime-ice-full.tar.gz`：确认包含 `rime_ice.schema.yaml`、`default.yaml`、`cn_dicts/base.dict.yaml`、`lua/`、`opencc/` 等必要内容
- `bash install.sh --dry-run --skip-deps`：脚本可正常识别系统、定位内置离线包、生成配置/部署计划（未做实际修改）

> 说明：本次为静态与 dry-run 校验，未执行真实安装（避免修改当前用户环境）。
