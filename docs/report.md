# QQLive 本地 ts 缓存加密算法分析报告

分析对象：`E:\Program Files\Tencent\QQLive\11.196.5391.0\DownloadProxy.dll`
（32 位；QQLive.exe 仅为启动壳，无加解密实现。）
方法：idalib-mcp（IDA 反汇编 / Hex-Rays 反编译），所有地址为 DLL 镜像内 VA。

## 1. 结论

本地缓存 ts 文件（tpdlvfs 的 DataFile）采用两层结构：

1. **文件头**：18 字节 `HVN\0` 头（magic 4 + 版本 u16 + 时间戳 u64 + 校验 u32）。
2. **数据体加密**（按版本号）：
   - 版本 0/1：`sub_10334760` —— 自定义 XOR 流变换（256 字节表在 entry+8，公式  
     `buf[i] ^= table[(uint8)(table[(off+1)&0xff] + table[(2*off+1)&0xff])]`），不是标准密码。
   - 版本 >= 2：走 `tpdlhaven::AngelV2`，内层算法由全局类型串决定，实际为
     **`chacha20_v1` → `tpdlhaven::Chacha20V1`**，即 **ChaCha20 类 ARX 流密码的修改变体**。

## 2. 证据链

### 2.1 数据文件写入/读取（tpdlvfs::DataFile）
- `DataFile::Write` = `sub_1032DC30`，磁盘写 `sub_10332290`；`DataFile::Read` = `sub_1032D9F0`，磁盘读 `sub_10331BA0`。
- 写变换 `sub_10331EA0(this, Src, Size, a4, a5)`：
  - `*(WORD*)(this+2684)`（版本字，DataFile+0xA7C）== 0 → `memcpy` 后调 `sub_10334760`（XOR 流）。
  - 版本字非 0 → 调 `(*(vtable+12))(angel, Src, Size, a4, a5, 目标缓冲, &outSize)`，
    其中 angel = `*(this+2700)`（DataFile+0xA8C）。
- 读变换 `sub_10331BA0`：读出后同样按版本走 `sub_10334760` 或 Angel `vtable+8`（转发到同一算法对象）。

### 2.2 18 字节 HavenEntry 头
- `sub_10333EA0`（ReadHead）：读 0x12 字节，校验 `H V N 0`，版本号写入 `*(this+0x96C)`。
- `sub_10333FA0`：校验 `*(this+14) == sub_103345B0()`；失败日志 `"check key fail ts:%llu/[%s] ver:%d alias:%s"`。
- `sub_103345B0`：用 Angel 对象（vtable+12，offset=0）处理 32 字节 `"abcaksdfhsadyfigifuhiten1231sdk"`（31 字符 + 结尾 NUL），再取 4 字节校验和。
  - `sub_1000CCD0(&dword_10640198)` 按全局算法串分支：查表命中走哈希对象，查表失败分支 `operator new(8)` → `*result = &tpdlhaven::Crc32::vftable`。实测样本校验和 = **CRC32（IEEE，zlib 口径）**，对 32 字节密文原样计算得到的小端 u32 与头 `[14..17]` 一致，故走的是 **Crc32** 分支（对象 `vtable+4`=update、`vtable+8`=final 4 字节）。
- 创建（`sub_103331B0`，Angel.Init 包装）：`sub_1001BCC0(n2)` 判定版本 2 时 new AngelV2（vftable `0x1052b214`）；`sub_10014490` 创建 RngPcg64；日志 `"angel create fail"` / `"angel init fail:%d"`。
- `sub_10330040`（handleNewExistingFileEncryption）：读头 → `sub_103331B0(entry, buf, 0)` → 校验和 → 成功且 `*(this+188)` 时数据长度 -= 18。

### 2.3 AngelV2 与内层 cipher 的选择
- AngelV2 vftable `0x1052b214`：`+0 `0x10085810(dtor)`、`+4 `0x10083a30(Init)`、`+8 `0x100856f0`、`+12 `0x10085800`（`+8/+12` 转发 inner vtable `+20/+12`）。
- `AngelV2::Init` = `sub_10083a30(FileName, a3)`：
  - 打开 `FileName + ".av2"`（`sub_1034EE20(path, 0x8102, 0x180)`），fstat mtime 作 RNG 种子；
  - `keygen = sub_1000C7A0(&dword_10645A40)`（`tpdlhaven::KeyGenV0` 单例，vftable `0x10526db4`）；
  - 调 KeyGenV0 vtable+16 = `sub_100685D0`，实参 Buf1 = 全局 std::string `0x10645968`，a3 = salt，a4/a6 = RNG 两次输出，a8 = 输出 vector；
  - 成功后 `sub_1000B2B0(Buf1)` 按类型名创建 cipher 存入 `this[1]`，再调 cipher `vtable+4`（`SetKey`）写入 `&v74`。
- 全局串 `0x10645968` 在静态初始化 `sub_100858E0` 中被写为 **`"chacha20_v1"`**（同函数还写了 `"chacha20_v0/v2..v5"`、`"aes256_cbc"`、`"tea_v1"` 等）。
- `sub_100685D0` 开头把 Buf1 与 `tea_v1`、`chacha20_v1`、`chacha20_v2`、`chacha20_v3` 比较，命中后才创建 cipher。
- 因此 **AngelV2 本地缓存用的 cipher = `tpdlhaven::Chacha20V1`**（构造函数 `sub_100BA8D0`，vftable `0x1052bc24`）。

### 2.4 Chacha20V1 的算法实现
- vftable `0x1052bc24` 槽位：`+0 0x100c0b80(dtor)`、`+4 0x100ba9f0(SetKey)`、`+8 0x1008e380`、
  `+12 0x101c1000`（仅转发 `+20`）、`+16 0x100bb530`、`+20 0x100bb690`、`+24 0x100bb550`、`+28 0x100243c0`、
  `+32 0x100c0990`、`+36 0x100c0a90`、`+40 0x100b2de0`。
- 加密/解密都走 `0x100BB690` → `sub_100BC410`（64 字节块，`n0x40=64`）。`0x100BB690` 的签名/参数布局：
  `(a1=src, n, a3=offset(u64), a4=dst, a5=&outLen)`；按 `offset>>6` 取块号，块内偏移 `offset & 0x3F` 处理首尾非对齐部分，输出通过 `memcpy(dst, keystream+部分偏移, ...)`。
- **`sub_100BC410` 的 quarter-round（OLLVM 平坦化 + MBA 混淆）**：
  - 函数内共 32 条 `rol`：8×`rol 16`、8×`rol 12`、8×`rol 8`、8×`rol 6`。
  - 8 次 quarter-round = 1 次 double-round；即每个 QR 旋转常数为 **(16, 12, 8, 6)**。
    标准 ChaCha20 是 (16, 12, 8, 7)，此处最后一档为 **6**（经字节验证：`C1 C6 06` = `rol esi, 6`）。
  - 对比验证：Chacha20V1/V2/V3/V4/V5 五个版本（`0x100BC410`、`0x100FEFD0`、`0x100C9D60`、`0x100D8CC0`、`0x100E7870`）
    的 rol 统计完全一致：`{16:8, 12:8, 8:8, 6:8}`；Chacha20V0 的 `+20`（`0x100b1f20`）是只返回 0x3E9 的桩。
- **SetKey = `0x100BA9F0`**：分配 64 字节状态 `*(this+28)`，`qmemcpy(buf, "expate k2-by", 12)`。
  - 字符串 "expate k2-by" 的 12 字节即 3 个状态字：`0x61707865`("expa")、`0x6b206574`("te k")、`0x79622d32`("2-by")
    —— 为标准 ChaCha 常量 sigma 的**重排**（标准为 "expa"/"nd 3"/"2-by"/"te k"）。
  - 其余 13 个字（word 3..15）由传入的两个字符串经 MBA 混淆式拼接/异或填充：
    word3..10 来自第一个串 v20（32 字节级材料），word11..15 来自第二个串 v2（含 12 字节长度判断）。
- 块函数状态初始化（`0x100c037c` 起）：从 `[eax+0..0x3C]` 取 16 个 DWORD 作状态，并把 `arg_8`/`arg_C`（块偏移/counter）替换进两个字。

## 3. 尚未完全静态确认的细节
- 平坦化后轮数循环（预计 10 次 double-round = 20 轮）未能在静态代码中直接读到比较常数（循环计数由混淆号机驱动）。
- SetKey 中逐个状态字的 MBA 表达式未逐字还原（仅确认来源与排列：3 个常量字 + 来自 v20 的 8 字 + 来自 v2 的 5 字）。
- KeyGenV0::Generate（`0x100685D0`）与 `0x100664B0`（KeyGenV0 vtable+12）如何从 `.av2` 文件（mtime→RngPcg64）与 salt 派生 32 字节 key / 其余材料，仅确认了调用关系（`sub_1000BCD0(&sha256_v0)`、`sub_100694B0(..., ".av2", ...)`），未逐行核对。
- 已用样本完成端到端解密验证（见第 5 节）；KeyGenV0 内部 MBA 细节仍未逐字还原（用原 DLL 作为 oracle 验证通过，不影响复现）。

## 4. 关键地址速查
| 功能 | 地址 |
|---|---|
| DataFile 写变换（按版本分发） | 0x10331EA0 |
| DataFile 读变换 | 0x10331BA0 |
| 18 字节头读取/校验 | 0x10333EA0 / 0x10333FA0 / 0x103345B0 |
| 版本 0/1 XOR 流变换 | 0x10334760 |
| 新建文件加密初始化 | 0x103331B0 / 0x10330040 |
| AngelV2 Init（选 cipher + SetKey） | 0x10083A30 |
| 全局类型名 "chacha20_v1" | 0x10645968 |
| 类型名静态初始化 | 0x100858E0 |
| Chacha20V1 构造 / vftable | 0x100BA8D0 / 0x1052BC24 |
| Chacha20V1 SetKey | 0x100BA9F0 |
| 转发入口 (+12) | 0x101C1000 |
| 64 字节块入口 (+20) | 0x100BB690 |
| ChaCha-like 轮函数 | 0x100BC410 |
| 校验和对象工厂（Crc32 分支） | 0x1000CCD0 |

## 5. 端到端验证（样本 E:\d86863996167fcb0841548bdd726f27f）

样本目录含 10 个 `.hls` 缓存目录（每个目录下有 `.av2`（0 字节）、`.m3u8`、`.property` 和 `*_0_NN\0.ts`）。
对全部 10 个 `0.ts` 用原 DLL 做端到端解密，全部通过头部 CRC32 校验与结构校验。

### 5.1 文件布局与流偏移
- `0.ts` 文件 = 18 字节 HavenEntry 头（`HVN\0` + ver u16=2 + T u64 + CRC32 u32，小端）+ 密文 payload。
- `DataFile::Write` 先 `lseeki64(fd, ArgList+18)` 再写密文，并向 Angel 传入 **crypto offset = ArgList（=0）**；
  因此 **payload 从文件偏移 18 开始，密钥流从 offset 0 开始**（两者不是同一个数，别把 18 当流偏移）。
- 解密调用：`AngelV2::vt+12`（`0x10085800` → 内层 `0x101C1000` → `0x100BB690`），参数 `(angel, src=payload, n, offLo=0, offHi=0, dst, &n)`。
  `0x100BB690` 的 off 参数是**字节流偏移**（已验证 `ks(off=64) == ks(off=0)[64:]`，任意字节对齐），输入输出等长、XOR 流。

### 5.2 每文件密钥派生（全部可由 T 推出）
1. 读头得 `T = u64@6`（`timeGetTime` 毫秒，即 angel 创建时刻）。
2. `rng = new RngPcg64 (sub_1007A300)`，`seed(T, T)`（vtable+4 `0x1007A3F0`）。
3. 9 次取 `(uint8)(vtable+8(rng,0) & 0xFF) % 0x5E + 33` 得 salt[0..8]，salt[9]=0x00（`sub_103331B0` 同款）。
4. `AngelV2::Init(angel, "<样本>.hls 目录", salt)`（`0x10083A30`）：
   - 追加 `/.av2`，打开并 fstat，`Seed(st_uid, 1000*st_uid)`；样本 `.av2` 的 `st_uid=0` → `Seed(0,0)`；
   - `x1=next32()`=`0xe4c14788`，`x2=next32()`=`0x379c6516`（与具体文件无关）；
   - KeyGenV0 vtable+16（`0x100685D0`）：算法串 `0x10645968`="chacha20_v1"，a3=salt，**a4=x2, a5=0, a6=x1, a7=0**；
   - 产出 vector<string>：32 字节 key + 12 字节 nonce，**nonce = key 的前 12 字节**；
   - `sub_1000B2B0` 按名建 `Chacha20V1` 并 `SetKey`。
5. 示例（`0b53kmab…f323019.hls`，T=26041195）：salt=`79 41 54 5d 21 21 2a 5d 48 00`，
   key=`3815179b75d9c41dc13f1b30057d482dcd161cbb7a9b0ea7b25896c6428a6471`，nonce=`3815179b75d9c41dc13f1b30`。

### 5.3 校验手段
- **头部 CRC32**：`enc = Angel.vt+12(angel, "abcaksdfhsadyfigifuhiten1231sdk\0", 32, 0, 0)`，`CRC32(enc)` 应等于头 `u32@14`。
  10/10 文件的该 CRC32 全部匹配 → 证明 key 推导与 Init 参数完全正确。
- **TS 结构**：密文 payload 解密后按 188 字节包对齐，每包首字节 0x47 计数。
- **MP4 结构**：`0.ts` 不全是 TS，前两个是 MP4 init segment（`ftyp`+`moov`），按 box 解析恰好铺满文件。

### 5.4 结果（10/10）

| `.hls` 目录前缀 | T | payload 字节 | CRC32 | 解密结果 |
|---|---|---|---|---|
| 0b533eareaabi…f304510 | 27881192 | 437852 | match | TS，2329/2329 包同步 |
| 0b5374aieaaa7…f306110 | 28779509 | 2948968 | match | TS，15686/15686 |
| 0b53duaaaaaac…f323002003 | 26007482 | 326556 | match | TS，1737/1737 |
| 0b53kmabyaaan…f323019 | 26041195 | 1763 | match | MP4：ftyp(28)+moov(1735) |
| 0b53qmaaaaaa3…f323019 | 26016289 | 1763 | match | MP4：ftyp(28)+moov(1735) |
| 0b53riayeaabs…f321003 | 29323930 | 2130792 | match | TS，11334/11334 |
| 0b53w4aocaaao…f322063 | 21046093 | 756324 | match | TS，4023/4023 |
| 0bc36yanaaaaj…f224005 | 26051491 | 1809688 | match | TS，9626/9626 |
| 2081685de91a4…f304510 | 27147019 | 707068 | match | TS，3761/3761 |
| 23f7f6c14b074…f306512 | 26056150 | 402696 | match | TS，2142/2142 |

TS 文件 PID 为 0/256/257/4096（`0bc36ya…` 另有 PID 17），PAT/PMT 结构正常；解密后的 TS 内容首 16 字节为 `474000100000b00d0001c100000001f0`。

### 5.5 结论与复现
- **算法 = 18 字节 HVN 头 + Chacha20V1 自定义变体流密码（XOR 流，轮旋转常数 16/12/8/6）；头部 CRC32 校验 key；key 完全由头部 T 与目录 .av2 的 fstat 信息推出。**
- 复现脚本：
  - 单文件样本验证：`tools\decrypt_sample\decrypt.cmd <样本根目录> [Dll路径] [输出目录]`，内部调 32 位 PowerShell 运行 `decrypt_ts.ps1` + `TsDecryptor.cs`；每个目录只解 `0.ts`，输出 `<目录名>_0.ts`（TS）或 `_0.mp4`（MP4 init），并逐行打印 `crc=match` 与同步统计；
  - 批量转换：仓库根目录 `convert.cmd -Root <缓存根目录>`，内部 `convert_hvn.ps1` + `TsConv.cs`，按 `QLDownload.xml` 解密全部 `N.ts` 并封装 MP4（详见 README）。
- 纯 Python 复刻 Chacha20V1 仍不必要：直接加载原 DLL（32 位）作为 oracle 即得到逐字节一致的 keystream。