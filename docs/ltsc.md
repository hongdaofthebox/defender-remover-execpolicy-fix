# Windows LTSC 说明

## 结论先说

本变体**不是「LTSC 专属」**。闪退的根因是 PowerShell 执行策略，与 Windows 版本分支无关。

但在 LTSC 上确实有两点实际差别，值得单独写清楚。下面把「实测过的」和「推理出来的」分开标注。

---

## 实测环境

| 项 | 值 |
|---|---|
| OS | Windows 10 IoT Enterprise LTSC 2021 |
| 版本 | 21H2，build 19044.7943 |
| EditionID | `IoTEnterpriseS` |
| 初始执行策略 | 五个作用域全部 `Undefined` → 生效 `Restricted` |
| Defender 平台 | 4.18.26100.4（`AMRunningMode=Normal`） |
| Tamper Protection | 关闭（`IsTamperProtected=False`） |
| Microsoft Store | **存在**（`Microsoft.WindowsStore 22607.1401.5.0`） |
| 结果 | 闪退复现 → 修复启动 → 部分删除 → 收尾 → 12 项检查全部 `OK`、`KO=0` |

---

## 1. stock LTSC 是最容易 100% 复现闪退的环境

LTSC 通常是「干净镜像」：装机后从未有人设置过 PowerShell 执行策略，五个作用域都是 `Undefined`，生效值就是客户端默认的 `Restricted`。

反过来，企业环境里常见的是 GPO 把策略设成 `RemoteSigned`——那种机器**不会**踩这个 bug（本地未签名脚本可以运行）。`AllSigned` 一样会挡，也会闪退。

所以这条 bug 的命中率大致是：**全新 LTSC 镜像 ≈ 必现**，被 GPO 管过的机器 ≈ 不出现。这也是为什么它看起来像「LTSC 特有问题」，其实只是「默认策略恰好是 Restricted」。

验证方式（不需要真的跑工具）：

```powershell
Get-ExecutionPolicy -List
```

五个作用域全 `Undefined` 就是高危配置。

---

## 2. LTSC 没有功能更新，所以删除结果更耐用

这是相对消费版**最实际**的差别：

- LTSC 2021 只接收安全更新，不会升级到 22H2 / 23H2 / 24H2。
- 消费版 Windows 10/11 的**功能升级**会重新部署系统组件，包括 Defender，等于把你删掉的东西装回来。
- 所以在 LTSC 上做同样的操作，结果不会被下一次功能升级抹掉。

---

## 但有两条路径仍会让它复活

### Defender 平台更新

Windows Update 里的 Defender 平台/定义更新（KB2267602 一类）仍会下发。新平台可能重建 `WinDefend` 服务键和 `ProgramData\Microsoft\Windows Defender` 目录。

**应对**：定期跑一次

```powershell
DefenderRemoverFix.exe -Mode verify
```

出现 `KO > 0` 就跑 `-Mode finish`。

### Microsoft Store（这条要纠正一个流行说法）

常见说法是「LTSC 没有 Microsoft Store，所以 Windows Security App 不会被装回来」。

**在本机不成立**：IoT LTSC 2021 允许后装 Store，这台机器上就装着 `Microsoft.WindowsStore 22607.1401.5.0`，并且带了 `Microsoft.DesktopAppInstaller` / `winget`。也就是说商店这条重装路径是存在的。

不建议把「无商店」当成 LTSC 的卖点写进任何宣传。

---

## 关于 `DisableAntiSpyware`

本机实测过一个容易误判的现象：

1. 工具把 `DisableAntiSpyware=1` 写进 `HKLM\SOFTWARE\Policies\Microsoft\Windows Defender`。
2. 第一次复核时它**不见了**（verify 报 `WARN`）——因为 Defender 服务还在运行，启动时把这个值清掉了。
3. 服务键删除、驱动不再加载之后，同样的值就留住了（第二次 verify 变成 `OK`）。

结论：**让 Defender 停下来的不是这个策略值，而是「服务键删除 + 驱动不加载」**。别把策略当主力手段，它只在服务已经不存在时才有意义。

---

## 未验证的环境

| 环境 | 状态 | 说明 |
|---|---|---|
| Windows 10 Enterprise LTSC 2019 (1809) | 未实测 | 服务名与键名一致，理论上适用 |
| Windows 11 IoT Enterprise LTSC 2024 | 未实测 | Win11 22H2+ 的 Tamper Protection 默认强制开启且会自我恢复，`DisableAntiSpyware` 会被重置；`finish` 的「禁用→重启→删除」思路仍然成立，但没有实际验证 |
| 消费版 Windows 11 24H2+ | 未实测 | 同上，Tamper Protection 是主要障碍 |

在这些环境上请先跑 `-Mode diagnose`，把输出保留下来再动手。
