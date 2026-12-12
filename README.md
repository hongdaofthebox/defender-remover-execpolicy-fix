# Defender Remover — Execution Policy Fix

> 上游项目：[ionuttbara/windows-defender-remover](https://github.com/ionuttbara/windows-defender-remover)
> 本仓库是**启动路径的修复变体**，不包含、也不再分发上游的任何二进制文件。

[![upstream](https://img.shields.io/badge/upstream-v13.x-blue)](https://github.com/ionuttbara/windows-defender-remover)
[![platform](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011-lightgrey)]()
[![license](https://img.shields.io/badge/license-MIT-green)](LICENSE)

---

## 作用 / What it does

**一句话：让 `Defender.Remover.exe` 在执行策略是 `Restricted` 的机器上不再「打开就闪退」，并在包装器彻底坏掉时把已经解压出来的 payload 直接跑起来。**

| 模式 | 作用 |
|---|---|
| `-Mode Auto` | 默认。体检 → 临时放开当前用户脚本执行 → 启动上游工具 → 退出后**自动还原**策略 |
| `-Mode Payload` | 完全跳过上游 exe，用 `-ExecutionPolicy Bypass` 直接运行 `%TEMP%\Script_Run_Payload\Script_Run.ps1` |
| `-Mode Diagnose` | 只读体检：系统版本、执行策略矩阵、Defender 状态、exe 哈希/签名、payload 完整性 |
| `-Mode Detect` | 只复现「闪退」并报告退出码，不做任何修改 |
| `-Mode Restore` | 撤销之前记录的策略改动 |
| 自动降级 | 找不到 exe（例如被 Defender 隔离）但 payload 还在 → 自动走 `Payload` |
| 日志 | 全部输出写入 `%LOCALAPPDATA%\DefenderRemoverFix\logs\run-<时间戳>.log` |
| `-Mode finish` / `verify` | 收尾：清理上游工具「只删了一半」留下的残留（见下一节） |

它**不**修改 Defender 的任何配置，**不**绕过 UAC，**不**联网下载任何东西。真正删 Defender 的仍然是上游工具，本变体只负责把它正确地启动起来。

---

## 为什么需要它 / Root cause

上游 v13.x 的 `.exe` 是一个 .NET 启动器：它在进程内挂载 PowerShell runspace，把内嵌的 Base64 资源解压到 `%TEMP%\Script_Run_Payload\`，最后执行

```powershell
& "$WorkDir\Script_Run.ps1"
```

问题出在最后这行——它是**从磁盘加载 .ps1 文件**。当执行策略解析为 `Restricted`（Windows 客户端默认值，绝大多数机器从未设置过）时，加载会抛：

```
File ...\Script_Run_Payload\Script_Run.ps1 cannot be loaded because
running scripts is disabled on this system.
```

而 `Script_Run.ps1` 第一行是 `$ErrorActionPreference = "Stop"`，异常因此致命，进程当场退出。表现就是**窗口一闪而过**，同时 `%TEMP%\Script_Run_Payload\` 里留下一份完整但没人用的 payload。

值得注意的是：上游源码里的 `script/Script_Run.cmd`（13.1）**已经**带 `-ExecutionPolicy Bypass` 了，所以从源码 zip 或 git 跑是正常的。问题只存在于**打包的 exe**这条路径上。

详细取证见 [docs/root-cause.md](docs/root-cause.md)。

---

## 在 LTSC 上 / On LTSC

不是「LTSC 专属」——根因是执行策略，与版本分支无关。但 LTSC 上有两点实际差别：

1. **stock LTSC 最容易踩这个 bug**：干净镜像从没设置过执行策略，五个作用域全 `Undefined`，生效值就是默认的 `Restricted`；而被 GPO 设成 `RemoteSigned` 的企业机器反而不触发。所以它看起来像「LTSC 特有问题」，其实只是默认策略恰好最严。
2. **LTSC 没有功能更新**：只收安全更新，不会因为升级到 22H2/23H2 而重新部署 Defender 组件，删除结果比消费版更耐用。

但 Defender 的**平台更新**仍会通过 Windows Update 下发，可能重建 `WinDefend` 服务键；另外「LTSC 没商店所以不会被装回」这个流行说法在 IoT LTSC 上**不成立**（本机就装着 Microsoft Store）。实测数据、`DisableAntiSpyware` 的真实行为、以及未验证的环境见 [docs/ltsc.md](docs/ltsc.md)。

---

## 快速开始

1. 下载 [`DefenderRemoverFix.exe`](DefenderRemoverFix.exe)（单个 exe，两个脚本与上游图标都已内嵌，双击出菜单），或自行运行 `build.ps1` 编译。
2. 先体检，确认诊断符合预期：
   ```powershell
   DefenderRemoverFix.exe -Mode Diagnose
   ```
3. 需要时指定上游 exe 的实际位置（默认会自动在 `Downloads` 里找 `Defender.Remover*.exe`）：
   ```powershell
   DefenderRemoverFix.exe -Mode Auto -ExePath "D:\tools\Defender.Remover.13.exe"
   ```
4. 万一 exe 被隔离了，但 payload 还在：
   ```powershell
   DefenderRemoverFix.exe -Mode Payload
   ```

> 想要「以后双击上游 exe 也不闪退」，用 `-KeepPolicy` 跑一次，策略会留在 `Bypass`；不想要了执行 `-Mode Restore`。

---

## 收尾工具 / Finishing a partial removal

上游工具的 `A` 选项（只删杀毒组件）经常**只删掉一半**：同一份 `RemoveServices.reg` 里，`wscsvc`、`Sgrm*`、`MsSec*` 这些键都被删了，唯独 `WinDefend`、`WdFilter`、`WdBoot`、`WdNisSvc`、`WdNisDrv` 留下。

原因不是权限（这些键的 ACL 里 `BUILTIN\Administrators` 是 `FullControl`，没有 Deny），而是**正在加载的 `WdFilter` 驱动在保护自己的键**：`regedit` 的删除请求被内核拒绝，退出码却仍是 0，工具完全不知情。同理，`MsMpEng.exe` 是 PPL 保护进程，管理员既杀不掉也删不掉它的文件。

所以顺序只能是：**先让驱动不加载 → 重启 → 再删**。

同一个 exe 的 `finish` 模式就是这个收尾工具，三个阶段自动切换：

| 阶段 | 触发条件 | 动作 |
|---|---|---|
| Prepare | `WinDefend` 正在运行 | 把 5 个服务设为 `disabled` 并 stop，然后提示重启 |
| Remove | `WinDefend` 未运行 | `sc delete` + `reg delete` 删键、`takeown`+`icacls` 删 4 个目录、重写策略 |
| Verify | 手动 | 只读复核，输出 OK/KO 统计 |

```powershell
DefenderRemoverFix.exe                       # 菜单：诊断 / 修复运行 / 收尾 / 复核
DefenderRemoverFix.exe -Mode finish          # 自动判阶段
DefenderRemoverFix.exe -Mode prepare         # 只禁用服务
DefenderRemoverFix.exe -Mode remove          # 只删除（需管理员）
DefenderRemoverFix.exe -Mode verify          # 只读复核，不需要管理员
```

删键和删目录失败时会自动用 payload 里的 `PowerRun.exe` 以 TrustedInstaller 身份重试。全过程写日志到 `%TEMP%\DefenderRemoval-<时间戳>.log`。

---

## 参数

| 参数 | 说明 |
|---|---|
| `-Mode` | `Auto` / `Payload` / `Diagnose` / `Detect` / `Restore`，默认 `Auto` |
| `-ExePath` | 上游 exe 路径；不存在时自动在 `Downloads` 搜索 `Defender.Remover*.exe` |
| `-KeepPolicy` | 工具退出后不还原执行策略（让上游 exe 以后能直接双击） |
| `-LaunchTimeoutSeconds` | 等待启动器「站稳」的秒数，默认 8 |

---

## 它到底改了什么

只有一处，而且是可逆的、只影响当前用户：

```
HKCU\SOFTWARE\Microsoft\PowerShell\1\ShellIds\Microsoft.PowerShell
    ExecutionPolicy = Bypass
```

`-Mode Auto` 在结束时还原；`-Mode Restore` 手动还原；`-KeepPolicy` 则保留。除此之外不写任何注册表、不动任何服务、不删任何文件。

---

## 构建

只需要 Windows 自带的 .NET Framework C# 编译器，**不需要 SDK、不需要 NuGet**：

```powershell
.\build.ps1
```

产物是**一个** exe：两个 `.ps1` 和上游的 `app_icon.ico` 都作为资源内嵌，运行时按所选模式把对应脚本解压到 `%LOCALAPPDATA%\DefenderRemoverFix\`，再用 `-ExecutionPolicy Bypass` 启动——所以它自己永远不会重蹈覆辙。

当前构建：

| 文件 | 大小 | SHA256 |
|---|---|---|
| `DefenderRemoverFix.exe` | 95,232 B | `4A27458A4AAEF61026AC71F3D388C3A96B68AF24FFE85AD84F2E1EEEFAA83CB5` |

图标取自上游仓库的 `script/app_icon.ico`（16/32/48/256 四档）。上游未声明 license，若你要公开分发，建议先确认图标授权，或替换 `src/app.ico` 后重新跑 `build.ps1`。

---

## 风险提示

- 上游工具的**目的**就是关掉杀毒软件。跑完之后机器**没有实时防护**，这是功能不是 bug，也不是本变体能改变的。
- 上游 exe 与本 exe **都没有数字签名**，SmartScreen 可能提示。请自行核对 SHA256，或直接从源码构建。
- 上游会删除 SmartScreen 相关文件并在 `Y`/`A` 后 **10 秒强制重启**（`shutdown /r /f /t 10`），未保存的工作会丢。
- 强烈建议先建系统还原点。上游 README 自己也这么建议。
- 仅用于**你自己的设备**。请遵守当地法律与软件许可。

---

## English summary

A tiny variant that fixes the packaged `Defender.Remover.exe` silently exiting on machines whose PowerShell execution policy resolves to `Restricted`.

The upstream `.exe` hosts a PowerShell runspace and runs `& "$WorkDir\Script_Run.ps1"`; loading a script **file** under `Restricted` throws, and `$ErrorActionPreference = "Stop"` makes it fatal, so the window flashes and closes. Upstream's own `script/Script_Run.cmd` already passes `-ExecutionPolicy Bypass` — only the packaged wrapper is affected.

This variant launches the tool correctly, or runs the already-extracted payload directly, and restores the policy afterwards. It does not modify Defender itself and redistributes none of upstream's binaries.

```powershell
.\DefenderRemoverFix.exe                    # menu: diagnose / fix / finish / verify
.\DefenderRemoverFix.exe -Mode Diagnose     # read-only: is the policy blocking scripts?
.\DefenderRemoverFix.exe -Mode Auto         # fix the launch path and start the upstream tool
.\DefenderRemoverFix.exe -Mode verify       # read-only: did the removal actually finish?
```

---

## Credits

- 上游工具与全部删除逻辑：[ionuttbara/windows-defender-remover](https://github.com/ionuttbara/windows-defender-remover)（无 license 声明，本仓库未再分发其任何文件）
- 本仓库代码：[MIT](LICENSE)
