# qqlive-ts2mp4

把腾讯视频（QQLive）PC 客户端**本地缓存/下载**的 HVN 加密 ts 分片批量解密，并无损重新封装为 MP4。

- 读取 QQLive 的下载索引 `QLDownload.xml`，按条目的季名（`vbarname`）建目录、按标题命名；
- 每个 `.hls` 缓存目录里的 `0.ts,1.ts,…N.ts`（HVN 加密）按序号解密、拼接，再用 ffmpeg 无损封装成单个 MP4；
- 缓存根目录下的加密 `.mp4` 单文件条目同样解密后重新封装；
- 不重新编码（`-c copy`），速度取决于磁盘而不是 CPU；已存在的输出会自动跳过，可断点续跑。

> 原理与逆向过程见 [docs/report.md](docs/report.md)：
> 18 字节 `HVN\0` 文件头（magic + 版本 u16 + 时间戳 T u64 + CRC32 u32）+ 数据体流密码（`tpdlhaven::Chacha20V1`，ChaCha20 的修改版），
> 密钥完全由头部的 `T` 与缓存目录 `.av2` 的 fstat 信息推导，校验和为头部 CRC32。

## 免责声明

- 本项目仅供个人备份、迁移**自己客户端已经下载/缓存**的内容，或学习研究使用。
- 不绕过任何 DRM、付费墙或会员权限；不提供任何视频源、密钥或账号。
- 本项目**不包含**腾讯的 `DownloadProxy.dll` 与 `ffmpeg.exe`（版权与体积原因），两者均由脚本在本机自动定位。

## 环境要求

| 组件 | 说明 |
|---|---|
| Windows 10/11 x64 | 依赖系统自带的 32 位 PowerShell（`%SystemRoot%\SysWOW64\WindowsPowerShell\v1.0\powershell.exe`），无需另装 PowerShell |
| QQLive 客户端（32 位） | 已安装即可，脚本会自动在 `Program Files\Tencent\QQLive\<版本>\` 下找 `DownloadProxy.dll`（`11.196.5391.0` 实测通过） |
| ffmpeg | 需自行准备：把 `ffmpeg.exe` 放到本仓库根目录（或 `tools\` 下），或加入 `PATH`，或运行时用 `-Ffmpeg` 指定 |
| 磁盘空间 | 输出体积约为源缓存的 90%，另需一个视频分片的临时空间；转换过程中放在 `<Root>\_convert_work\`，结束自动删除 |

> 为什么用 32 位 PowerShell：`DownloadProxy.dll` 是 32 位 DLL，64 位进程无法加载。`convert.cmd` 已固定调用 `SysWOW64` 下的 32 位 PowerShell。

## 目录结构

```
qqlive-ts2mp4/
├─ convert.cmd                    入口：双击或命令行调用（调 32 位 PowerShell 跑 convert_hvn.ps1）
├─ convert_hvn.ps1                主转换脚本
├─ TsConv.cs                      解密核心（P/Invoke 调用 DownloadProxy.dll 内的 AngelV2/Chacha20V1）
├─ docs/report.md                 加密算法逆向分析报告
└─ tools/decrypt_sample/          早期单文件样本解密工具（每次只解各目录的 0.ts，用于验证/研究）
   ├─ decrypt.cmd
   ├─ decrypt_ts.ps1
   └─ TsDecryptor.cs
```

运行时可选放置（不入库，已在 `.gitignore`）：

```
qqlive-ts2mp4/
├─ ffmpeg.exe                     不走 PATH 时放这里
└─ DownloadProxy.dll              不装 QQLive 时手动放这里（或 -Dll 指定）
```

## 快速开始

```powershell
# 1) 先预览（不改任何文件）：列出每个条目会生成的 MP4、分片数量、目标路径
.\convert.cmd -Root "C:\c8c242944fb9c6a2ab337cd7ba7136f0" -Dry

# 2) 正式转换（默认 XML 自动定位到 %APPDATA%\Tencent\QQLive\xml\0\QLDownload.xml）
.\convert.cmd -Root "C:\c8c242944fb9c6a2ab337cd7ba7136f0"

# 3) 显式指定各路径（冷门环境用）
.\convert.cmd -Root "D:\qqlive-cache\xxxx" `
              -Xml "C:\Users\me\AppData\Roaming\Tencent\QQLive\xml\0\QLDownload.xml" `
              -Dll "C:\Program Files\Tencent\QQLive\11.196.5391.0\DownloadProxy.dll" `
              -Ffmpeg "D:\tools\ffmpeg.exe"
```

运行后在同目录生成 `convert.log`（UTF-8，追加写入），每完成一条输出一行，例如：

```
2026-12-31 18:51:27 OK   (40/55) hls ts=56 in=25.3MB out=23.1MB 1.3s 彭凯平（一）：发现孩子的天赋，有多重要？.mp4
2026-12-31 18:55:04 DONE ok=153 fail=0 skip=22 elapsed=4.5min
```

### 参数

| 参数 | 默认 | 说明 |
|---|---|---|
| `-Root` | `C:\c8c242944fb9c6a2ab337cd7ba7136f0` | QQLive 缓存根目录（下面有若干 `*.hls` 目录、`*.mp4` 及 `.av2` / `.property` 等）。默认值是 QQLive 常见缓存目录，按实际改 |
| `-Xml` | 自动查找 `%APPDATA%\Tencent\QQLive\xml\0\QLDownload.xml` | 下载索引；找不到才会去用户目录递归搜 |
| `-Dll` | 自动查找 QQLive 安装目录下最新版本的 `DownloadProxy.dll` | 也可放仓库根目录/`tools\` 下 |
| `-Ffmpeg` | 仓库根目录/`tools\ffmpeg.exe` → `PATH` | ffmpeg 可执行文件 |
| `-Log` | 脚本同目录 `convert.log` | 日志文件，追加写入 |
| `-Dry` | 关 | 只打印计划，不写文件 |

### 输出规则

- 输出根目录：`<Root>\<季名>\`，季名取自 XML 的 `vbarname`（如 `生命·成长 第1季` … `第4季`），不存在自动创建。
- 输出文件名：XML 条目的 `fn` 去掉季名前缀和首部空白/`-_:`，非法字符 `<>:"/\|?*` 与控制字符替换为 `_`，去掉末尾的 `.` 和空格，最长 120 字符，扩展名 `.mp4`。
- 已存在且非空的输出文件直接 `SKIP`（重复运行即续跑）。
- 结束时删除 `<Root>\_convert_work\`，并打印 `DONE ok=… fail=… skip=…`。

## 工作原理（简述）

1. 解出 XML 中的 `<l ...>` 条目：`fn`、`vbarname`、`keyid`、`lvid`、`bHls`。
2. `bHls="1"` → 进入 `<Root>\<keyid>.hls\`，递归收集所有 `.ts`（在 `*_0_29`、`*_30_59` 等子目录里），按数字文件名排序。
3. 对每个 `N.ts`：解析 18 字节 HVN 头 → 用头部 `T` 种子生成 salt → 初始化 `AngelV2`（目录参数指向 `.hls` 目录）→ 用 `Chacha20V1` 解密 `"abcaksdfhsadyfigifuhiten1231sdk\0"` 32 字节做 CRC32 与头部校验（校验失败立即报 `crc-mismatch`，不会写出垃圾数据）→ 解密 payload 顺序写入 `<Root>\_convert_work\<keyid>.ts`。
4. `ffmpeg -i 拼接.ts -bsf:a aac_adtstoasc -c copy -movflags +faststart 输出.mp4`；若 `aac_adtstoasc` 不适用则去掉重试。
5. `bHls!="1"` → 找根目录 `<lvid>.*.mp4`：若也是 HVN 头则先解密到临时文件，再 `-c copy` 封装；本就是普通 MP4 则直接重新封装。
6. 逐条 `try/catch`，单条异常只记 `FAIL`，不影响后续条目。

更详细的逆向结论（函数地址、密钥派生、ChaCha20V1 变体与 RFC 8439 的差异、10 个样本的 CRC 与同步统计）见 [docs/report.md](docs/report.md)。

## 实测结果

一台真实客户端缓存（4 季纪录片，175 条 = 172 个 HLS 条目 + 3 个 HVN 加密 mp4，10840 个 ts，约 6.0 GB 源数据）：

- 175/175 全部成功，0 失败，输出约 5.4 GB MP4，耗时约 5 分钟（含中断续跑共 4 轮）；
- 抽查输出均为有效 MP4，视频为 HEVC 或 VVC（vvc1，10bit）、音频 HE-AAC。

## 常见问题

| 现象 | 原因 / 处理 |
|---|---|
| `FAIL decrypt … crc-mismatch` 或 `init-…` | `DownloadProxy.dll` 版本与逆向时（11.196.5391.0）差异过大，或缓存目录下缺少 `.av2`；换回 11.196.5391.0 的 DLL 或更新 `TsConv.cs` 内的偏移 |
| `FAIL ffmpeg …` | 通常先试了带 `aac_adtstoasc` 的命令失败、回退后仍失败；看日志里的 ffmpeg 原始报错。常见是 ffmpeg 版本过旧 |
| `FATAL ffmpeg not found` | 把 `ffmpeg.exe` 放在仓库根目录，或 `-Ffmpeg` 指定完整路径 |
| `FATAL DownloadProxy.dll not found` | 未安装 QQLive，或安装在其他盘；用 `-Dll` 指定 |
| `FATAL QLDownload.xml not found` | 未运行过 QQLive 的下载/离线功能，索引未生成；或用了别的 Windows 用户，用 `-Xml` 指定 |
| 转换中途 PowerShell 进程消失 | 已修复：早期版本解密分配的虚拟内存未释放，32 位进程约十几条后耗尽地址空间。当前版本每条结束即 `VirtualFree` |
| 生成的 MP4 有声音没画面 / 只有声音 | 视频是 VVC/H.266（`vvc1`）或 HEVC，Windows 自带播放器/旧播放器可能缺解码器。用支持 VVC 的播放器（如新版 PotPlayer + 解码包）或安装系统 VVC 扩展。本工具只做无损封装，不转码 |
| 播放器能放但进度条拖不动 | 输出带 `+faststart`（moov 前置），正常不会出现；若用回退命令失败导致 moov 在尾部，可再跑一次让 ffmpeg 重新封装 |

## 致谢 / 许可

- 代码以 MIT 许可发布（见 [LICENSE](LICENSE)）。
- 内存中的算法与地址来自对 `DownloadProxy.dll` 的逆向分析，相关权利归腾讯所有；本项目不分发该 DLL。
- 封装使用 [FFmpeg](https://ffmpeg.org/)（LGPL/GPL，自行获取）。