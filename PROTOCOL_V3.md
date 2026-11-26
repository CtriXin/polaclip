# PolaClip Sync Protocol v3（草案 · 待审批）

- 状态：**DRAFT v3.0-rc3**（实现就绪稿），已并入 Falbe rc2 复核 N1–N3 与用户锁定的公共 / 私有 relay 档位（D8 / N4）；按 §15 顺序进入实现。
- 日期：2026-11-25
- 依据：`polaclip-audit.md` B 组（L1 传输加密 / L2 kick 不是撤销 / L3 PIN 配对 / L4 链接静默生效 / L5 定向不私密 / L12 hub 细节）；Falbe 对 rc1 的评审（`protocol-v3-review.md`：D1–D7 拍板、S1–S4 必改、S5–S11 建议）与对 rc2 的复核（同文件 §9：N1 必改、N2/N3 建议、N4 待用户决定 → 已由用户锁定为 D8）；当前代码 `relay/cmd/polaclip-relay/main.go`（protocol `v2.1`）与 `Sources/PolaClip/LocalSyncHub.swift`（health 自报 `protocol:3`，实为 v2 线格式）。
- 规范用语：**MUST / MUST NOT / SHOULD / MAY** 按 RFC 2119。
- 范围：macOS、Windows（C# 5 / .NET Framework 4.8）、Android（API 26+）、iOS（17+）、`polaclip-relay`（Go 1.22，零第三方依赖）。
- 参考实现：§14 全部向量由 `relay/cmd/v3vec/main.go`（Go stdlib）按本文生成并自检，`go run ./cmd/v3vec -check ../PROTOCOL_V3.md` 逐项比对本文。
- 增补（2026-11-26）：**PinSync v2**（§18，常驻条目 / Pinboard 同步）。纯加密内层扩展：外层仍为 `v:3`，不改外层信封、AAD 与任何 relay / hub 行为；规范向量 `spec/pin-sync-vectors.json`，Go 参考实现 `relay/internal/pinsync`。

> 一句话：**v3 = 每个组一个 32 字节 `group_secret`（按 epoch 轮换）+ HKDF 派生全部密钥；所有 clip 一律 `e2ee` 信封（AES-256-GCM + 绑定路由元数据的 AAD，内层二进制分帧）；每台设备独立、可撤销的 `device_secret`，请求用 HMAC 签名头鉴权；**每组恰好一个 owner（v3.0 单 owner）**；kick = 撤销凭据 + 强制 epoch 轮换，接收端只认当前 epoch；名册只经 owner 的每设备加密邮箱下发；配对 = 用户开窗 2 分钟、P-256 ECDH + commit/reveal（`lan` / `invite` 两种模式各自每窗口 ≤ 3 次 commit，`invite` 在 relay 与 LAN hub 上都要求 slot token）+ 主机端输入新设备上显示的 6 位 SAS（无 PIN，最多 3 次输入）；relay 分 `private`（默认）/ `public` 两档配额。明文 v1/v2 在公开发布前一次性下线。**

### rc2 → rc3 变更摘要

| 评审项 | 结论 | 落点 |
|---|---|---|
| N1（必改） | **v3.0 只支持单 owner**。对称密钥体系下 owner 持有全部成员的 `device_secret`，被降级 / 移除的第二个 owner 仍可派生任一成员的 `relay_auth_key` 与 `wrap_key`，冒充该成员向诚实 relay 取邮箱并解开 rekey，因此"移除 owner"在密码学上无效。删除 promote / demote、`POST /api/devices/role`、`POST /api/owner/rotate`、`GET`/`PUT /api/registry`、`registry_key`（§14 K7 作废、编号不复用）、grant 与邮箱中的 `owner_secret` / `registry`、「以管理员身份加入」。owner 设备丢失按 R5 新建组。多 owner 连同每设备 P-256 身份密钥对推迟到 v3.1 | §3.1–§3.3、§5.2、§6.1–§6.6、§7.4、§10.1–§10.3、§10.5.3、§11、§12、§14.2、§14.5、§17.1 R5、§17.3 |
| N2（建议，采纳） | `invite` 模式在 **LAN hub 上也要求 `X-Pola-Slot-Token`**（与 relay 一致）；`lan` 与 `invite` 的 commit 配额**分开计数**，各自每 120 s 窗口 ≤ 3。同网攻击者耗尽 `lan` 配额后，扫码配对仍可用 | §5、§7.1–§7.3、§8.1、§10.1、§10.3 |
| N3（建议，采纳） | 主机端 SAS 允许**最多 3 次**不匹配输入后才关窗；SAS 只与单一模式的候选集比对（有已验证的 `invite` 会话时只比对 `invite`，否则只比对 `lan`），因此每窗口 MITM 成功率 **≤ 3 次 commit × 3 次输入 / 10⁶ = 9 × 10⁻⁶** | §1.1 A2、§1.2 G6、§7.1、§7.3、§14.7 |
| N4 → D8（用户锁定） | relay `--profile public\|private`，**默认 `private`（`-rooms` 默认仍为 `token`，不被削弱）**；只有显式 `--profile public` 才开放建房（每 IP ≤ 5 个/小时，从未有第二台设备入组的房间 24 h 回收）并启用公共限额（256 KiB 文本 / 5 MiB 图片 / 6 台设备 / 60 条每分钟 / 200 MiB 每天 / history 10 分钟）；`/api/health` 公布 `profile` + `limits`；超限 `429 {"error":"quota","limit":…}`，客户端预检、可操作提示、不自动重试；loopback + admin 签名的关房端点；客户端默认 relay 单一常量（现为 `""`）、LAN 降级；README 公共 relay 章节要求 | §4.7、§9.1、§10.1、§10.2、§10.4、§10.5、§11、§14.3 L3–L7、§16.1–§16.2、§17.1 R9、§17.2 D8 |
| 向量 | §14 由 `v3vec` 重算：K7 作废；X4–X6 改为单 owner 名册变更（第三台设备入组）；新增 L3–L7（最坏密文长度、`ENVELOPE_OVERHEAD`、公共档位大小判定、`429` body）；自检新增单 owner kick/rekey、slot token 与分模式配额、3 次 SAS 匹配器 | §14 |

### rc1 → rc2 变更摘要

| 评审项 | 结论 | 落点 |
|---|---|---|
| D1 | 主机端只输入一个 6 位 SAS，PIN 整体删除 | §7.1–§7.5、§8、§17.2 |
| D2 | relay 持久化注册表 + 撤销列表（`0600`），clip 只在内存 | §10.2、§17.2 |
| D3 | HMAC-SHA256 设备签名 | §5、§17.2 |
| D4 | kick 强制 `key_epoch` 轮换 | §6.4、§17.2 |
| D5 | 外层明文 `meta_kind ∈ {text, image}`；OTP = `ephemeral:true` + 内层 `kind:"otp"` | §4.1、§4.3、§4.5、§17.2 |
| D6 | 加密 `lan_hint` | §9.2、§17.2 |
| D7 | 删除 hub 内嵌网页 | §5.4、§10.3、§17.2 |
| S1 | 每 120 s 窗口 `commit` 总数 ≤ 3（放弃/未 reveal 也计入）；SAS 6 位 | §7.1、§7.3 |
| S2 | 删除 PIN；LAN 模式 `S = ""`，扫码/链接模式 `S = invite_token`；主机把输入的 SAS 与全部进行中会话比对；删除 R1 | §7.2–§7.5、§8、§17.1 |
| S3 | 接收端只接受当前 `key_epoch`；离线设备先取邮箱再读 clip；旧 epoch 条目丢弃 | §3.3、§4.6、§6.5、§10.4 |
| S4 | 名册/角色变更只经 `wrap_key_d` 加密邮箱下发；删除 `meta_kind:"roster"` | §4.1、§6.1、§6.3、§6.5 |
| S5 | 内层 `u32be(len(header)) ‖ header_json ‖ raw_bytes`；原始内容上限 12,574,720 字节 + 发送前预检 UX | §4.3、§4.7 |
| S6 | 签名路径 = 相对 relay base URL 的路径（房间端点恒以 `/r/` 开头） | §5.1、§10.1 |
| S7 | 从未有第二台设备入组的房间 24 h 回收；`-rooms=open\|token` 启动参数 | §10.1、§10.2 |
| S8 | 删除外层 `dedup_tag`（也不进 AAD）；内容 hash 进加密内层，接收端去重 | §4.1、§4.2、§4.4 |
| S9 | `ts` 用服务器校正时钟；新鲜度失败给用户可见提示 | §5.3、§4.6、§11 |
| S10 | 非目标补两条：epoch 内无前向保密；纯 LAN 组依赖 owner hub、手机无 inbox | §1.3 |
| S11 | 服务端拒绝未知顶层字段（400）；接收端忽略 AAD 外的未知字段、只信任 AAD 绑定字段；扩展放内层 | §2、§4.5、§4.6 |
| 域名中立 | 规范与客户端不内置生产 relay；示例统一 `https://relay.example.com`，默认空 | §1.1、§7.4、§9.1、§16 |
| 公共 relay（D8，LOCKED） | relay `-profile=public\|private` + 逐项配额；`/api/health` 公布 `profile` 与 `limits`；统一 `429 {"error":"quota","limit":…}`；建房限速、空房 24 h 回收、仅 loopback 的 admin 关房；客户端发送前预检、LAN 降级、默认 relay 单一常量（现为空）；README 公共 relay 章节 | §4.7、§6.3、§9.1、§10.1、§10.2、§10.4、§10.5、§11、§14.7、§15、§16.1–16.2、§17.1 R9、§17.2 D8 |

---

## 0. 目录

1. 威胁模型与目标
2. 编码约定
3. 密钥层级（B1）
4. E2EE 信封（B1）
5. 请求鉴权：HMAC 签名头（B1）
6. 设备凭据、单 owner、名册与撤销（B2）
7. 配对协议：窗口制 + 6 位 SAS（B3）
8. 配对 URI 与确认要求（L4）
9. LAN 快速通道与智能路由
10. HTTP API 总表（relay / LAN hub / 直连 inbox）
11. 错误码与客户端行为
12. 本地存储要求
13. 跨平台原语可用性（实现约束）
14. 测试向量
15. 迁移与上线（clean slate）
16. 与当前代码的落点对照
17. 已知残余风险与已拍板的决策
18. PinSync v2：常驻条目（Pinboard）同步

---

## 1. 威胁模型与目标

### 1.1 攻击者

| # | 攻击者 | 能力 | v3 承诺 |
|---|---|---|---|
| A1 | **不可信盲中继**（任何 relay，含自建或第三方，示例 `https://relay.example.com`；含其运营者、日志、内存转储、被入侵） | 看到全部 HTTP 元数据与密文；可丢弃、延迟、重放、重排、篡改、伪造响应；可与被踢设备串通 | 看不到任何 clip 明文、设备名、`lan_url`、内容 hash，也无法判断两条内容是否相同；篡改/重放/跨房间/跨设备搬运一律被接收端拒绝；kick 后的机密性**与完整性**都不依赖 relay 是否守规矩（对已收到 rekey 的设备，§17 R7） |
| A2 | **敌意局域网邻居**（同一 Wi-Fi / 酒店 / 公司网） | 嗅探、ARP/mDNS 仿冒、主动 MITM、对 hub 端口无限请求、浏览器 DNS rebinding | 嗅探只得密文；没有可重用凭据在线上裸传；配对端点默认关闭；MITM 配对需骗过用户在主机上手输的 6 位 SAS，每次开窗成功率 ≤ 9×10⁻⁶（§7.1） |
| A3 | **丢失 / 被盗 / 被踢的已配对设备** | 持有该设备当时的全部密钥 | owner 一键 kick：其凭据在 relay 与 hub 永久失效，`group_secret` 轮换到新 epoch；之后的内容它无法解密，它用旧 epoch 密钥伪造的信封也被所有已轮换成员丢弃 |
| A4 | **屏幕共享 / 偷看者** | 看到屏幕上的二维码、配对链接、SAS | 二维码/链接只在用户主动开窗的 2 分钟内存在、一次性，不含长期密钥；偷看到 SAS 无用（SAS 由会话密钥决定，不是可重放秘密）；最终入组需要主机端人工输入 |
| A5 | **开源审计者** | 读全部源码 | 所有安全性只依赖密钥，不依赖实现保密；本文 + §14 向量足以独立复现 |

### 1.2 安全目标

- **G1 机密性**：clip 内容、设备名、LAN 地址、内容 hash 只有当前 epoch 的组成员能读。
- **G2 完整性与绑定**：密文与 `room_id / key_epoch / sender_device_id / instance_id / seq / ts / meta_kind / ephemeral / ttl_seconds / target_device_id` 绑定；任一字段被改即解密失败。接收端只信任 AAD 绑定的字段（§2 S11）。
- **G3 抗重放**：同一信封在任何路径（relay、LAN、history catch-up）第二次出现即被忽略；旧 epoch 信封一律丢弃。
- **G4 无可重用静态凭据**：线上（URL、header、日志）不出现 bearer token；每个请求的签名只能用一次、±60 s 内有效。
- **G5 可撤销**：kick 对凭据立即生效（服务端），对内容通过 epoch 轮换生效（密码学，机密性 + 完整性）。
- **G6 配对**：默认无攻击面；每次开窗主动 MITM 成功率 ≤ 9×10⁻⁶（3 次 commit × 3 次 SAS 输入 / 10⁶，§7.1）；入组必须主机端输入 6 位 SAS。

### 1.3 非目标（明确不承诺）

- 不防**当前**组成员之间伪造 `sender_device_id`（组内信任；见 §17 R3）。
- 不隐藏流量模式：relay 能看到谁在线、何时发、密文大小区间、`meta_kind`（`text`/`image`）、`ephemeral`。
- **PinSync（§18）的控制流量同样暴露上述元数据**：它以 `meta_kind:"text"` + `ephemeral:true` 的普通信封传输，relay 能观察到它的**时间**（上线后的 digest、周期性 digest、编辑后的 delta）、**是否定向及定向给谁**、以及按桶（256 B … 256 KiB）取整后的**大小**，并可据这些模式推断"这是常驻条目同步而非用户复制的内容"以及变更的大致频率与体量。relay 看到的仍是**零明文**：条目正文、标题、分组名、条目数量、digest 值、哪些条目是机密、设备是否启用 scope `k`，全部在密文内。
- 不防已入组设备在被踢前已经看到/保存的内容。
- 不防本机被完全控制（键盘记录、同用户进程读内存）。
- **没有前向保密**：在某个 epoch 内、kick/rekey 之前已被录下的密文，如果日后该 epoch 的 `group_secret` 泄露（例如某台设备被攻破），可以被解密。epoch 轮换只保护轮换**之后**的内容。（S10-a）
- **纯局域网组依赖 owner hub 在线**：没有 relay 的组以 owner 设备上的 LAN hub 为唯一的 history、邮箱、名册与配对端点；owner hub 离线时成员之间只剩直连 inbox。**手机（Android / iOS）不提供 inbox**，因此 owner hub 离线时手机收不到任何内容。（S10-b）

---

## 2. 编码约定

| 项 | 规则 |
|---|---|
| 二进制字段 | **base64url，无 `=` padding**（下称 `b64u`）。v3 不再使用标准 base64。解码端 MUST 拒绝含 `=`、`+`、`/`、空白的输入，并校验解码后长度。 |
| `room_id` | 16 字节 CSPRNG → **32 位小写 hex**。不透明、不从任何密钥派生，跨 epoch 稳定。正则 `^[0-9a-f]{32}$`。 |
| `device_id` | 16 字节 CSPRNG → 32 位小写 hex，**由主机在入组时分配**，设备不得自选。 |
| `instance_id` | 8 字节 CSPRNG → b64u（11 字符），每次 App 进程启动重新生成。 |
| 整数 | JSON number；签名/AAD 规范串中用十进制 ASCII、无前导零、无正号。`ts` 为 Unix 秒。 |
| `u64be(x)` / `u32be(x)` / `u16be(x)` | 大端无符号整数。 |
| `LP(x)` | `u16be(len(x)) ‖ x`（长度前缀拼接，用于配对 transcript）。 |
| 字符串 | UTF-8。HKDF `info`、签名与 AAD 的标签全是 ASCII。 |
| HKDF | RFC 5869，Hash = SHA-256。`Extract(salt, IKM) = HMAC(salt, IKM)`；`Expand(PRK, info, L)`。 |
| HMAC | HMAC-SHA256，输出 32 字节；比较 MUST 常量时间。 |
| AEAD | AES-256-GCM（RFC 5116），nonce 12 字节随机，tag 16 字节；`ciphertext = C ‖ tag`。 |
| JSON（S11） | **服务端**（relay、LAN hub、直连 inbox）MUST 拒绝请求 body 中的未知顶层字段，返回 **400** `{"error":"unknown_field"}`。**接收端**（四端解析 relay/hub 下发的信封与事件）MUST 忽略未知字段，且 MUST 只信任被 AAD 绑定或在密文内层中的字段（relay 附加的 `id`、`created_at` 只用于排序/拉取，不作为安全判断依据）。**今后的协议扩展一律放进加密内层**（内层 header JSON 或邮箱明文），外层与 AAD 只在升 `v` 时变更。 |

---

## 3. 密钥层级（B1）

### 3.1 三个根秘密

| 根 | 长度 | 谁持有 | 生成 | 是否上网 |
|---|---|---|---|---|
| `group_secret_e` | 32 B | 当前 epoch `e` 的全部成员 | 组创建时 / 每次轮换由 owner 用 CSPRNG 生成 | **永不明文上网**；只在配对 grant 与 rekey 邮箱中以 AEAD 密文形式传给具体设备 |
| `owner_secret` | 32 B | **仅唯一的 owner 设备** | 组创建时 CSPRNG；**独立于** `group_secret`（成员无法从组密钥推出） | **永不离开 owner 设备**（不在 grant、邮箱或任何请求中出现；relay / hub 只存其派生验证器） |
| `device_secret_d` | 32 B | 设备 `d` 本身 + owner | owner 在批准入组时 CSPRNG 生成 | 永不明文上网；只在 grant 中加密传递 |

### 3.2 派生（normative）

```
room   = hex_decode(room_id)                 // 16 B
devid  = hex_decode(device_id)               // 16 B

// —— 组密钥（每个 epoch 一套）——
PRK_g            = HKDF-Extract(salt = room, IKM = group_secret_e)
content_key_e    = HKDF-Expand(PRK_g, "polaclip/v3/content"   ‖ u32be(e), 32)  // AES-256-GCM 内容加密、lan_hint
group_mac_key_e  = HKDF-Expand(PRK_g, "polaclip/v3/group-mac" ‖ u32be(e), 32)  // 组级 HMAC：LAN 直连鉴权、LAN hello、mDNS 标签

// —— owner 密钥（仅 owner）——
PRK_o            = HKDF-Extract(salt = room, IKM = owner_secret)
owner_auth_relay = HKDF-Expand(PRK_o, "polaclip/v3/owner-auth/relay", 32)  // relay 侧 owner 操作验证器
owner_auth_lan   = HKDF-Expand(PRK_o, "polaclip/v3/owner-auth/lan",   32)  // LAN hub 侧 owner 操作验证器
// rc2 的 registry_key（owner 间同步完整名册）随单 owner（N1）删除

// —— 每设备密钥 ——
PRK_d            = HKDF-Extract(salt = room ‖ devid, IKM = device_secret_d)
relay_auth_key_d = HKDF-Expand(PRK_d, "polaclip/v3/device/relay-auth", 32) // relay 请求签名
lan_auth_key_d   = HKDF-Expand(PRK_d, "polaclip/v3/device/lan-auth",   32) // owner LAN hub 请求签名
wrap_key_d       = HKDF-Expand(PRK_d, "polaclip/v3/device/wrap",       32) // 邮箱：rekey / roster 下发
```

设计说明：

- **为什么 `room_id` 不从 `group_secret` 派生**：epoch 轮换时房间地址要保持稳定；且被踢设备本来就知道旧 `room_id`，派生不带来保密收益。relay 的访问控制靠每设备凭据，不靠 `room_id` 保密。
- **为什么 relay 和 LAN hub 用不同的派生验证器**：relay 存的是 `relay_auth_key_d` / `owner_auth_relay`。relay 的注册表泄露只能让攻击者冒充设备**访问该 relay**（看到的仍是密文），不能访问 LAN hub、不能解密任何内容。HMAC 验证器必然是对称密钥，这是已拍板的取舍（D3，§17 R2）。
- **`device_secret_hash`**：HMAC 无法用 hash 验证，因此服务端保存的是"一次性单向派生的、作用域受限的 key"（`relay_auth_key_d` / `lan_auth_key_d`），它们在功能上就是 `device_secret` 的不可逆 hash。owner 本地名册中另存 `device_secret_hash = b64u(SHA-256(device_secret))`，仅用于审计显示。
- **请求鉴权**用每设备密钥，不用组级密钥——组级密钥被踢设备也有，不能用来做可撤销鉴权。`group_mac_key_e` 只用于 LAN 直连 inbox（§9），它在 kick 后通过轮换失效。
- **`wrap_key_d` 只有设备 `d` 与 owner 知道**，因此邮箱消息对其他成员而言是 owner 认证的（S4）；设备 `d` 自己能伪造发给自己的邮箱消息，这没有攻击价值。
- **为什么 v3.0 只能有一个 owner（N1）**：owner 为了下发 grant 与 rekey，必须持有每个成员的 `device_secret`，从而能派生任一成员的 `relay_auth_key` 与 `wrap_key`。若允许第二个 owner，降级 / 移除它时即使轮换 `owner_secret` 与 `group_secret`，它仍能以任一成员身份向**诚实的** relay 取邮箱、用该成员的 `wrap_key` 解开新 rekey；而新的 `device_secret` 又只能经旧 `wrap_key` 下发，同样被它解开。对称密钥体系下无法补救，因此 v3.0 每组**恰好一个** owner，终身不变（§6.2）；多 owner 需要每设备非对称身份密钥，推迟到 v3.1（§17.3）。

### 3.3 epoch

- `key_epoch` 为 `u32`，组创建时 = 1，每次轮换 +1，MUST 严格单调。
- **只认当前 epoch（S3）**：设备在应用新 epoch 后 MUST 立即删除旧 epoch 的 `content_key` / `group_mac_key`，**不保留任何旧 epoch 用于解密**；发送与接收都只用当前 epoch。用旧 epoch 加密的 history 条目被丢弃（最多损失 relay 上 24 条 / 10 分钟的补发）。
- 触发轮换（MUST）：kick、经 §6.6 认证的成员退出。MAY：owner 手动"重置组密钥"。（v3.0 没有 owner 降级 / 移除，N1。）
- 单 epoch 内消息数 MUST < 2³⁰（随机 96-bit nonce 安全界，实际不可能触达；实现计数并在越界前强制轮换）。

---

## 4. E2EE 信封（B1）

### 4.1 外层（relay / hub 能看到的全部）

```json
{
  "v": 3,
  "kind": "e2ee",
  "alg": "A256GCM",
  "room_id": "00112233445566778899aabbccddeeff",
  "key_epoch": 1,
  "sender_device_id": "a0a1a2a3a4a5a6a7a8a9aaabacadaeaf",
  "instance_id": "sLGys7S1trc",
  "seq": 42,
  "ts": 1764057600,
  "meta_kind": "text",
  "ephemeral": false,
  "ttl_seconds": 0,
  "target_device_id": "",
  "nonce": "AAECAwQFBgcICQoL",
  "ciphertext": "hgVHAOiOYxIA1NgotGB3tfybKzZT-qUgr_yG734uzvXkG_u8HD0o1ygEG8g9AWGBkj9msPpVeOp56AGJH-AqSf9mL3OeUnX0ftMp6aKAysPnpg7dAn9hblvzpeZJgdi1XKN_U_FQ_ymRm9MwWkFpgWnul6eFUis"
}
```

| 字段 | 类型 / 约束 | 说明 |
|---|---|---|
| `v` | `3` | |
| `kind` | `"e2ee"` | 唯一允许的 clip kind |
| `alg` | `"A256GCM"` | 唯一取值 |
| `room_id` | 32 hex | 必须等于路径中的 room（relay）/ hub 自身组 |
| `key_epoch` | u32 ≥ 1 | 必须等于房间当前 epoch |
| `sender_device_id` | 32 hex | relay/hub MUST 校验 = 请求签名中的 `X-Pola-Device`，否则 403 |
| `instance_id` | b64u 8 B | |
| `seq` | 1 … 2⁵³−1 | 同一 `(sender_device_id, instance_id)` 严格递增 |
| `ts` | Unix 秒 | 发送端**校正后**时钟（§5.3） |
| `meta_kind` | `"text"` \| `"image"`（D5，**仅此两值**） | 明文路由与大小提示；**被 AAD 绑定**。OTP 不单独暴露：OTP 发为 `meta_kind:"text"` + `ephemeral:true`，内层 `kind:"otp"` |
| `ephemeral` | bool | `true` = 只实时转发、不落 history（OTP、"敏感文本"、`leave` §6.6、PinSync §18） |
| `ttl_seconds` | 整数 0…3600 | `ephemeral=false` 时 MUST 为 0；`ephemeral=true` 时 1…3600，默认 60；接收端用它决定剪贴板自动清除时间 |
| `target_device_id` | `""` 或 32 hex | 定向发送 |
| `nonce` | b64u 12 B | CSPRNG，每条新生成 |
| `ciphertext` | b64u | `AES-256-GCM(content_key_e, nonce, inner, AAD) = C ‖ tag16`，`inner` 见 §4.3 |

**取消的 v2 / rc1 字段**：`hash`（明文 SHA-256 对短内容可直接反查）、`dedup_tag`（rc1；带密钥标签仍让 relay 看出两条内容相同，S8）、`size_bytes`、`device`（设备名）、`platform`、`mime`、`text`、`data_base64`。relay 生成的 `id`、`created_at` 只出现在 relay→客户端方向（§10.4），不参与 AAD。`meta_kind` 的 `otp`、`roster` 取值（rc1）删除。

### 4.2 AAD（normative）

AAD 是以下 **11 行**用 `\n`（0x0A）连接的 UTF-8 字节串，**末尾无换行**：

```
POLA3-AAD
<room_id>
<key_epoch>
<sender_device_id>
<instance_id>
<seq>
<ts>
<meta_kind>
<ephemeral: "1" | "0">
<ttl_seconds>
<target_device_id 或空串>
```

各字段字符集均受限（hex / 十进制 / b64u / 固定枚举），因此逐行拼接无歧义；接收端 MUST 先做字符集与范围校验再构造 AAD。恶意 relay 无法把定向消息改成广播、把 ephemeral 改成可存储、把 `image` 改成 `text`、或把 A 房间的密文塞进 B 房间（§14 T1–T8）。

### 4.3 内层明文：二进制分帧（S5）

```
inner = u32be(len(header_json)) ‖ header_json ‖ raw_bytes ‖ pad
```

- `header_json`：UTF-8 JSON 对象，长度 2 … **4096** 字节。
- `raw_bytes`：内容原始字节，长度 = `header.len`。**不再有内层 base64**（rc1 的 `data_base64` 删除），图片只承受外层一次 b64u 的 4/3 膨胀。
- `pad`：可选的 `0x00` 字节，长度 = `len(inner) − 4 − len(header_json) − header.len`。接收端 MUST 拒绝非零填充字节。`text` / `otp` 发送端 SHOULD 把 `inner` 填充到 256 / 1 KiB / 4 KiB / 16 KiB / 64 KiB … 的下一个桶以降低长度泄露；`pin` 的填充是 MUST（桶表见 §18.2）；`image` 不填充。

header 字段：

| 字段 | 必须 | 说明 |
|---|---|---|
| `v` | ✓ | `3` |
| `kind` | ✓ | `"text"` \| `"otp"` \| `"image"` \| `"pin"`（PinSync，§18） \| `"leave"`（成员退出，§6.6） |
| `mime` | `image` 必需 | `image/png` \| `image/jpeg` \| `image/gif` \| `image/webp` \| `image/heic` \| `image/tiff`；`text`/`otp`/`pin`/`leave` MUST 省略（`text`/`otp` 隐含 `text/plain; charset=utf-8`，`pin`/`leave` 为 UTF-8 JSON） |
| `len` | ✓ | `raw_bytes` 长度，0 … `MAX_RAW_BYTES` |
| `sha256` | ✓ | `b64u(SHA-256(raw_bytes))`：接收端完整性复核。适用时也用作剪贴板内容去重键（§4.4） |
| 其他 | — | 扩展点（S11）：接收端忽略未知字段 |

示例（精确字节见 §14 E4 / E10 / E14）：

```
text : u32be(85)  ‖ {"v":3,"kind":"text","len":14,"sha256":"…"} ‖ "hello polaclip"
otp  : u32be(…)   ‖ {"v":3,"kind":"otp","len":6,"sha256":"…"}   ‖ "482916"
image: u32be(105) ‖ {"v":3,"kind":"image","mime":"image/png","len":16,"sha256":"…"} ‖ <PNG bytes>
```

内外一致性（接收端 MUST，否则丢弃）：

| 内层 `kind` | 外层要求 |
|---|---|
| `text` | `meta_kind = "text"`（`ephemeral` 任意） |
| `otp` | `meta_kind = "text"` **且** `ephemeral = true` |
| `image` | `meta_kind = "image"` 且 header 有合法 `mime` |
| `pin` | `meta_kind = "text"` **且** `ephemeral = true`（§18.2；发送端固定 `ttl_seconds = 60`） |
| `leave` | `meta_kind = "text"`、`ephemeral = true`、`ttl_seconds = 60`、`target_device_id = owner_device_id`，且 header 省略 `mime` |
| 其他任何值 | 丢弃（未实现 PinSync 的客户端对 `pin` 亦同） |

**`leave` 的内层格式**

```text
header_json = {"v":3,"kind":"leave","len":<len(raw_bytes)>,"sha256":"<b64u(SHA-256(raw_bytes))>"}
raw_bytes   = {"v":3,"device_id":"<self_device_id>","epoch":<current_epoch>,"proof":"<LeaveProof>"}
LeaveProof  = b64u(HMAC-SHA256(wrap_key_d, "POLA3-LEAVE\n" + room_id + "\n" + device_id + "\n" + epoch))
```

`raw_bytes` 为 UTF-8 JSON。`wrap_key_d` 是发送成员的独有密钥，`device_id` 是发送成员的 ID，`epoch` 使用无前导零的十进制 ASCII，最后一行无换行。

设备名、平台不在 clip 中出现，只在邮箱下发的名册里（§6.5）。

### 4.4 去重（S8：接收端完成）

- 外层与 AAD 中**没有**任何内容派生字段；relay/hub 不做内容去重，`POST /api/clip` 响应不再有 `duplicate`。
- 接收端在解密后以 `(kind, header.sha256)` 为键：与本机剪贴板当前内容或最近一条入库条目相同 → 不重复入库、不重复写剪贴板（仍更新"最近来自"显示）。键保存在本机内存，最多 64 条 / 10 分钟。
- 发送端 SHOULD 在内容与自己上次发出的 `sha256` 相同时不再发送。
- 同一信封双路到达的去重由 §4.6-4 的 `(sender, instance, seq)` 完成，与内容去重无关。

### 4.5 服务端硬性规则（relay、LAN hub、直连 inbox 都 MUST）

1. `POST /api/clip` 的 `Content-Type` MUST 是 `application/json`，否则 **415**。
2. body 不是合法 JSON 对象、缺字段、字段类型/字符集/范围错 → **400** `bad_request`；出现 §4.1 以外的顶层字段（包括 rc1 的 `dedup_tag`）→ **400** `unknown_field`（S11）。
3. `kind ≠ "e2ee"`（包括 v2 的 `text` / `image` / `otp`、裸 `text/plain` / `image/*` body）→ **422** `{"error":"e2ee_required"}`。**没有任何明文降级路径。**
4. `meta_kind ∉ {"text","image"}`（包括 rc1 的 `otp`、`roster`）→ **400** `bad_request`。
5. `room_id ≠` 本房间 → 400；`sender_device_id ≠ X-Pola-Device` → 403；`key_epoch ≠` 房间当前 epoch → **409** `{"error":"stale_epoch","epoch":N}`。
6. `ephemeral=true`：只实时转发，MUST NOT 进入 history / `GET /clip` / catch-up。服务端不知道也不需要知道它是不是 OTP。
7. `target_device_id ≠ ""`：只投递给该设备；MUST NOT 进入共享 history 与 `GET /clip`；可为该目标保留 ≤ 10 分钟的 catch-up 副本（只对该设备可见；`ephemeral=true` 时也不保留）。
8. 服务端 MUST NOT 解密、记录日志或落盘 `ciphertext`。
9. body 总长 ≤ 16 MiB（16,777,216 字节），超限 **413**。

### 4.6 接收端规则（四端 MUST）

1. 校验外层 schema 与字符集（忽略未知字段，S11）→ 构造 AAD → 用 `content_key_{key_epoch}` 解密；失败静默丢弃（计数，不提示用户）。
2. **epoch（S3）**：`key_epoch < 当前` → 丢弃（计数；旧 epoch 内容永不接受，包括 history）。`key_epoch > 当前` → 暂停处理，先 `GET /api/mailbox`（§6.5）；应用后仍不相等 → 丢弃。设备上线 / 重连时，MUST 先比较 `ready.epoch`（§10.4）与本地 epoch，若 relay 更新则**先取邮箱、后处理任何 `clip` / history**。
3. `sender_device_id` 不在当前名册（roster）中 → 丢弃。
4. **抗重放**：对每个 `(sender_device_id, instance_id)` 维护最高 `seq` 与 64 位滑动窗口位图；`seq` 已见或低于窗口 → 丢弃（同一信封经 LAN 与 relay 双路到达时，第二份在此被静默去重）。每设备保留最近 8 个 `instance_id`（LRU）。epoch 切换不清空该状态。
5. **新鲜度（S9）**：以校正后时钟 `now_corr`（§5.3）判断。实时推送（SSE `clip`、LAN 直连）要求 `|ts − now_corr| ≤ 300 s`；history / catch-up 条目可显示在抽屉，但 `now_corr − ts > 600 s` 的条目 MUST NOT 自动写入系统剪贴板。新鲜度失败 MUST NOT 只静默计数：同一发送设备 10 分钟内 ≥ 2 次失败时，MUST 显示非阻塞提示「“{发送设备名}”的时间与本机相差约 N 分钟，部分内容未同步；请开启两台设备的自动对时」，并在设置页诊断区显示最近的偏差值。
6. 自己发出的（`sender_device_id == self`）忽略。
7. 解析内层（§4.3）：长度、`sha256`、填充、内外一致性任一不符 → 丢弃。
8. `otp` 与 `ephemeral=true` 的 `text`：按外层 `ttl_seconds` 清除剪贴板，写剪贴板带平台隐私标记（审计 L7）。
9. `pin`：MUST NOT 写入剪贴板、历史或抽屉，不参与 §4.4 去重与第 8 条的定时清除；通过第 1–7 条后交给 §18 处理。未实现或已关闭 PinSync 的客户端静默丢弃（只计数）。
10. `leave`：MUST NOT 写入剪贴板、历史或抽屉，不参与 §4.4 内容去重或第 8 条的定时清除。非 owner 静默丢弃。owner MUST 先通过第 1–7 条，再验证 `target_device_id == owner_device_id`、`sender_device_id` 是本地当前名册中有效的非 owner 成员、`raw.v == 3`、`raw.device_id == sender_device_id`、`raw.epoch == envelope.key_epoch`，随后用常量时间比较验证 `raw.proof == LeaveProof(wrap_key_sender, room_id, sender_device_id, key_epoch)`。任何检查失败则静默丢弃，全部通过后 MUST 移除成员并轮换 epoch（§6.6）。

### 4.7 内容大小上限与发送前预检（S5）

| 常量 | 值 | 推导 |
|---|---|---|
| `MAX_BODY` | 16,777,216（16 MiB） | relay / hub body 上限（不变） |
| `MAX_HEADER` | 4,096 | §4.3 |
| `MAX_RAW_BYTES` | **12,574,720**（12 MiB − 8 KiB） | 最坏情况（`key_epoch=2³²−1`、`seq=2⁵³−1`、`ttl=3600`、定向、header 4096 B）下信封 = §14 L2 字节 ≤ `MAX_BODY` |

- 适用于 `text`、`otp`、`image` 的 `raw_bytes`。四端 MUST 使用同一常量，不自行放宽。
- **发送前预检（MUST）**：在加密前比较原始字节长度。超限时 MUST NOT 发送、MUST NOT 截断、MUST NOT 静默丢弃，而是给出非阻塞提示：「图片 18.4 MB，超过同步上限 12 MB，未发送到其他设备」，提供［压缩后发送］与［忽略］两个按钮。［压缩后发送］只在用户点击后执行（缩放 / 重编码为 JPEG，直到 ≤ 上限），压缩后作为新的 clip 发送。自动同步路径（监听系统剪贴板）同样给出该提示，不弹模态框。
- 接收端对超过 `MAX_RAW_BYTES` 的 `header.len` MUST 丢弃。

**经 relay 发送的档位上限与预检（D8）**：

- relay 在 `GET /api/health` 公布 `limits`（§10.5）。经 relay 发送时的有效上限为 `effective_max(kind) = min(MAX_RAW_BYTES, limits.max_text_bytes | limits.max_image_bytes)`（`text` 与 `otp` 取 `max_text_bytes`，`image` 取 `max_image_bytes`）。LAN 直连 / owner LAN hub 路径**不受** `limits` 约束，只受 `MAX_RAW_BYTES` 约束。
- 客户端 MUST 在连接 relay 时（以及每次 SSE 重连、收到 `429 quota` 之后）读取并缓存 `/api/health` 的 `profile` / `limits`；缓存最长 1 小时。尚无缓存（relay 不可达）时不阻塞发送，依赖 relay 的 `429`（§11）兜底。
- **发送前预检（MUST，先于加密与网络请求）**：`raw_bytes` 长度超过 `effective_max(kind)` 时，MUST NOT 加密、MUST NOT 请求 relay、MUST NOT 截断或静默丢弃，立即给出非阻塞、可操作的提示（文案见 §11.1），且 MUST 不因此重试。`limits` 里 `0` 表示该项不限制（§10.5）。
- 若存在可达的 LAN 对端（最近一次 LAN 探测成功，§9.3），提示 MUST 额外提供［仅发送给同一 Wi-Fi 的设备］：只经 LAN 直连 / owner hub 发送（仍受 `MAX_RAW_BYTES`），不经 relay；并说明「同一 Wi-Fi 下可发送更大的图片」。
- relay 侧强制（§10.5）：对 `ciphertext` 做 b64u 解码，要求 `len ≤ max_{meta_kind}_bytes + ENVELOPE_OVERHEAD`，其中 `ENVELOPE_OVERHEAD = 4 + 4096 + 16 = 4116`（长度前缀 + `MAX_HEADER` + GCM tag）。因此发送端经 relay 发送 `text` / `otp` 时 MUST 把 §4.3 的桶填充**封顶**到 `len(inner) + 16 ≤ max_text_bytes + 4116`，不得为凑桶而超限。

---

## 5. 请求鉴权：HMAC 签名头（B1，D3）

v3 **删除** `Authorization: Bearer`、`X-Token`、`?token=` 三种静态 token 传法。每个受保护请求携带：

| Header | 值 |
|---|---|
| `X-Pola-Ver` | `3` |
| `X-Pola-Device` | 调用者 `device_id` |
| `X-Pola-Ts` | Unix 秒（校正后时钟，§5.3） |
| `X-Pola-Nonce` | b64u(16 B CSPRNG)，每请求新生成 |
| `X-Pola-Sig` | `b64u(HMAC(K_dev, canonical_req))` |
| `X-Pola-Owner-Sig` | 仅 owner 操作：`b64u(HMAC(K_owner, canonical_owner))` |
| `X-Pola-Admin-Sig` | 仅 `-rooms=token` 模式的建房与 §10.5.3 admin 关房：`b64u(HMAC(admin_token, canonical_admin))`（§10.1） |
| `X-Pola-Slot-Token` | 仅 `invite` 模式的配对请求（relay **与 LAN hub**，N2）：`b64u(slot_token)`，`slot_token = HMAC(invite_token, "POLA3-SLOT-TOKEN")`（§7.1、§8.1）。配对请求不带设备签名头 |

### 5.1 规范串

```
canonical_req = join("\n", [
  "POLA3-REQ",
  METHOD,                 // 大写，如 POST
  path,                   // 相对服务基址的路径，见下
  raw_query,              // 请求行中 '?' 之后的原始字节，无则空串；签名方与验证方都用"线上原样"
  device_id,
  ts,
  nonce,
  hex(SHA-256(body))      // 空 body 为 e3b0c442…b855
])
canonical_owner = 同上，但第一行为 "POLA3-OWNER"
canonical_admin = 同上，但第一行为 "POLA3-ADMIN"
```

**`path` 的定义（S6）**：

- 客户端配置的是**服务基址** `base`（relay 例：`https://relay.example.com` 或挂在反向代理前缀后的 `https://relay.example.com/polaclip`；LAN hub 例：`http://192.168.1.20:8765`）。`base` MUST NOT 含 query / fragment / userinfo，末尾 `/` 去掉。
- 请求 URL = `base` ‖ `path`；签名用的 `path` 是**去掉 `base` 路径前缀后**的部分，即百分号编码后的线上形式，以 `/` 开头。relay 的房间端点恒为 `/r/{room_id}/api/…`，LAN hub / 直连 inbox 恒为 `/api/…`。
- relay 以 `-base-path /polaclip` 启动参数（默认空）声明自己的前缀：收到请求后先确认路径以该前缀开头并剥去，再路由与验签；或者由反向代理剥去前缀后转发（此时 `-base-path` 留空）。两种部署下签名完全一致（§14 R8–R9）。
- 签名方 MUST NOT 把 `base` 的路径前缀签进去；验证方 MUST NOT 用未剥前缀的原始路径验签。

| 场景 | `K_dev` | `K_owner` |
|---|---|---|
| relay | `relay_auth_key_d` | `owner_auth_relay` |
| owner 的 LAN hub | `lan_auth_key_d` | `owner_auth_lan` |
| 成员的 LAN 直连 inbox（§9） | `group_mac_key_e`（并加 header `X-Pola-Auth: grp`） | 不适用 |

### 5.2 验证（服务端 MUST，顺序固定）

1. 头齐全、格式合法；`X-Pola-Ver == 3`。
2. `|ts − server_now| ≤ 60 s`，否则 401 `{"error":"stale_ts"}` 并回 `X-Pola-Server-Ts: <server_now>`。
3. `(device_id, nonce)` 不在 nonce cache（保留 120 s，每设备上限 4096 条，满则拒绝）。
4. `device_id` 在注册表中且未撤销；已撤销 → **403** `{"error":"revoked"}`；不存在 → 401（与签名错不可区分）。
5. 按 `Content-Length` 读 body（上限 16 MiB，负数/非法 400，超限 413），计算 hash，常量时间比较 `X-Pola-Sig`。失败 401。
6. owner 操作额外验证 `X-Pola-Owner-Sig`，且 `X-Pola-Device` 等于房间的唯一 owner（`room/init` 时登记，终身不变，§6.2）；否则 403 `{"error":"owner_required"}`。
7. 通过后才把 nonce 写入 cache。

> 步骤 1–4 MUST 在读 body 前完成：未知设备 / 已撤销 / 过期时间戳的请求不读 body，保持 v2.1 "body 前先拒绝" 的抗资源消耗性质。

### 5.3 时间同步（S9）

- 客户端维护 `offset`（秒），`now_corr = local_now + offset`，**所有** `ts`（信封、签名头）与新鲜度判断都用 `now_corr`。
- `offset` 来源，按优先级：
  1. SSE `ready.server_ts`（§10.4）；
  2. 任意 401 `stale_ts` 响应的 `X-Pola-Server-Ts`；
  3. 任意 relay / hub 响应的 HTTP `Date` 头（relay 与 hub MUST 发送 `Date`，Go `net/http` 默认发送）；
  4. `GET /api/health` 的 `ts`。
  取值时用请求往返中点估算：`offset = server_ts − (t_send + t_recv)/2`。
- 纯 LAN 组以 owner hub 为时间基准；直连 inbox 之间不另做校时。
- 401 `stale_ts`：校正 `offset` 后**只重试一次**；仍失败 → 按 401 `auth` 退避（§11），并显示「本机时间与同步服务器相差约 N 分钟，同步已暂停；请开启自动对时」。
- `|offset| > 300 s` 时即使请求成功，也 SHOULD 在设置页诊断区持续显示偏差值。

### 5.4 SSE

`GET /api/events` 与其他请求一样用签名头（四端原生 HTTP 栈都能设 header）。服务端只在建立连接时鉴权；撤销时主动发 `revoked` 并关流（§6.4）。浏览器 `EventSource` 无法设 header，因此 **v3.0 删除 hub 内嵌网页（`GET /` 的 mini web，D7）**；如需 Web 端，后续以 `fetch` 流 + WebCrypto 另立规范。

---

## 6. 设备凭据、单 owner、名册与撤销（B2）

### 6.1 名册记录

owner 本地保存完整记录（**只在 owner 设备的安全存储中，从不上传**，§12）：

```json
{
  "device_id": "a0a1a2a3a4a5a6a7a8a9aaabacadaeaf",
  "role": "member",
  "name": "Test Pixel",
  "platform": "android",
  "created_at": "2026-11-25T08:00:00Z",
  "revoked_at": null,
  "device_secret": "<b64u 32 B，仅 owner 名册>",
  "device_secret_hash": "yipP5yf6rs8W7NEwqG4IhcVUDAU3U0BEUHHAZXVV_UI"
}
```

（示例即 §14 的成员设备，`device_secret_hash` = K12。）

relay 注册表只存最小集合（不含名称、平台、`device_secret`）：

```json
{ "device_id": "…", "role": "owner|member", "relay_auth_key": "<b64u>", "created_at": "…", "revoked_at": null }
```

其中 `role:"owner"` 恰好一条，即 `room/init` 时登记的设备；enroll 只能新增 `member`（§6.3）。

成员设备只持有自己的 `device_secret`、grant 中的 `owner_device_id`（终身不变），与 owner 经邮箱下发的**成员名册** `roster`：`[{device_id, name, platform, role}]`（无任何秘密；`role` 恰好一条为 `owner` 且等于 `owner_device_id`，其余为 `member`），以及当前 `roster_rev`（u64，owner 每次变更名册 +1，严格单调）。**成员名册只能经 §6.5 的邮箱获得，或在配对 grant 中获得；任何 clip 信封都不携带名册（S4）。**

### 6.2 单 owner（N1）

- **v3.0 每组恰好一个 owner，终身不变。** 创建组的设备即 owner：生成 `room_id`、`group_secret_1`、`owner_secret`、自己的 `device_id` + `device_secret`；`roster_rev = 1`；relay 组以 `room/init`（§10.1）登记 `owner_auth_relay` 与自己的 `device_id`，LAN hub 在本机登记 `owner_auth_lan`。
- 只有 owner 能：开配对窗口、入组批准（enroll）、kick、轮换 epoch、发布名册。
- owner 身份**只由密码学决定**：持有 `owner_secret`（验证 `X-Pola-Owner-Sig`）**且** `X-Pola-Device` 等于登记的 owner `device_id`。服务端 MUST NOT 依据自报 `device_id`、设备名、连接顺序判断 owner（修复审计 L2）。
- **不存在**角色变更：v3.0 没有 promote / demote、没有「以管理员身份加入」，也没有 `POST /api/devices/role`、`POST /api/owner/rotate`、`GET`/`PUT /api/registry`（rc2 的这些接口与 `registry_key` 全部删除）。服务端收到这些路由 MUST 返回 404；enroll body 不含 `role`，新设备恒为 `member`。理由见 §3.2「为什么 v3.0 只能有一个 owner」。
- owner MUST NOT 被 kick（409 `{"error":"owner_cannot_be_kicked"}`），MUST NOT `leave`（409 `{"error":"owner_cannot_leave"}`）。owner 想停用该组时在本机「解散此组」：删除本地全部组数据（§12）；若组使用 relay，SHOULD 先对每个成员执行 kick 或请求 relay 运营者关房（§10.5.3）。
- **owner 设备丢失 / 损坏 / 被重置**：组不可再管理（不能再入组、kick、轮换），按 **R5** 处理——成员在本机「离开并新建组」，由新设备作为新组的 owner 重新配对。规范不提供任何恢复后门（无托管密钥、无助记词、无第二 owner）。
- 多 owner（一个组多台可管理设备）需要每设备非对称 P-256 身份密钥对，推迟到 v3.1（§17.3）。

### 6.3 入组（enroll）

主机在用户输入匹配的 SAS（§7.3）之后、发出 grant 之前：

1. 生成 `device_id`、`device_secret`，写入本地完整名册；`roster_rev += 1`。
2. 若组使用 relay：`POST /r/{room}/api/devices/enroll`（owner 签名）`{"device_id","relay_auth_key","created_at"}` → 201（新设备恒为 `member`；body 出现 `role` → 400 `unknown_field`）。房间内未撤销设备数已达 `limits.max_devices_per_room`（§10.5）时返回 **429** `{"error":"quota","limit":"max_devices_per_room"}`。主机 MUST 在**开窗之前**用本地名册人数与缓存的 `limits`（§4.7）预检，已满则不开窗并提示「该中继每个组最多 N 台设备，无法再添加」；enroll 时才收到 429 则放弃本次配对（不发 grant）并给出同样提示。
3. 若主机本身是 LAN hub：在注册表中加入 `lan_auth_key`。
4. 向**其余**每台未撤销设备经邮箱下发 `kind:"roster"` 消息（§6.5，`wrap_key_d` 加密，`POST /api/mailbox`）。新设备的名册在 grant 中给出。
   rc1 的 `meta_kind:"roster"` 组密钥信封**删除**：组密钥任何成员都有，用它承载名册等于让任何成员能伪造名册（S4）。

### 6.4 kick（撤销，D4）

`POST /api/devices/kick`（relay 为 `/r/{room}/api/devices/kick`），**owner 签名必需**。body：

```json
{
  "device_id": "<被踢设备>",
  "next_epoch": 2,
  "mailbox": [ { …§6.5 kind:"rekey" 邮箱信封，接收方 = 剩余设备 1… }, … ]
}
```

服务端 MUST 原子地：

1. 校验 owner 双签名；`device_id` 存在、未撤销、不是 owner（否则 409 `owner_cannot_be_kicked`，§6.2）；
2. 校验 `next_epoch == current_epoch + 1`，`mailbox` 中每条 `kind == "rekey"`、`key_epoch == next_epoch`、`roster_rev` 全部相同且大于房间当前 `roster_rev`，且接收方恰好覆盖**全部剩余未撤销设备**（发起 owner 自己可省略），否则 409；**不带 rekey 的 kick 一律拒绝**；
3. 写 `revoked_at`，把该 `device_id` 加入**永久撤销列表**，删除其 `relay_auth_key` / `lan_auth_key`（之后该 `device_id` 永远 403，同一 `device_id` 不可再 enroll）；
4. 将房间 `current_epoch` 设为 `next_epoch`、`roster_rev` 设为新值；从此拒绝旧 epoch 的 clip（409）；
5. 把每条信封存进对应设备的邮箱，并对在线设备推 `event: mailbox`；
6. 对被踢设备所有 SSE 连接发 `event: revoked` `{"reason":"kicked","device_id":"…"}` 并关流；
7. 广播 `event: devices`；返回 `{"kicked":1,"epoch":2}`。
8. 以上状态变更 MUST 先持久化（§10.2）再响应。

不再支持按设备**名称**匹配 kick（v2.1 `kick(rm, id, name)` 的 name 分支删除）。

**被踢设备客户端**收到 `revoked` 或任何请求返回 403 `revoked`：MUST 删除本地 `group_secret*`、`device_secret`、名册、`owner_device_id` 与 hub/relay 配置（不是仅关开关，修复审计 L2），提示"已被移出该组，需要重新配对"。

**安全论证（S3）**：

- **机密性**：kick 之后所有内容用 `content_key_{e+1}`，LAN 直连鉴权用 `group_mac_key_{e+1}`；`group_secret_{e+1}` 只经剩余设备各自的 `wrap_key_d` 下发，被踢设备拿不到。即使 relay 恶意地继续为它服务、或它继续嗅探 LAN，也无法解密。
- **完整性**：被踢设备持有 `content_key_e`，可以伪造任意在册 `sender_device_id` 的 epoch-`e` 信封（R3），并由恶意 relay 作为实时 `clip` 或 history 推送。由于接收端**只接受当前 epoch**（§3.3、§4.6-2），所有已应用 rekey 的成员会直接丢弃这些信封；rc1 的"保留 2 个旧 epoch"窗口不再存在。尚未取到 rekey 的离线设备见 §17 R7。

### 6.5 邮箱（rekey / roster，owner 认证通道）

邮箱是 owner 向**单个设备**下发控制消息的唯一通道（S3、S4）。每条消息用接收方的 `wrap_key_d` 加密：

```json
{
  "v": 3,
  "kind": "rekey",
  "room_id": "00112233445566778899aabbccddeeff",
  "device_id": "<接收方>",
  "key_epoch": 2,
  "roster_rev": 2,
  "nonce": "<b64u 12 B>",
  "ciphertext": "<b64u>"
}
```

- `kind ∈ {"rekey", "roster"}`。单条 mailbox 消息的 `ciphertext` 解码后为 16–16,384 字节（包含 GCM tag）。`/api/mailbox`、`/api/devices/kick` 和 `/api/epoch` 的 POST body 上限为 `4 KiB + max(1, max_devices_per_room) × 24 KiB`，再以已配置的正数全局 body 上限封顶。
- 密钥 `wrap_key_{接收方}`；AAD（6 行，`\n` 连接，末尾无换行）：

  ```
  POLA3-MBOX
  <kind>
  <room_id>
  <device_id>        // 接收方
  <key_epoch>
  <roster_rev>
  ```

- 明文（UTF-8 JSON，字段 MUST 与外层一致）：
  - `rekey`：`{"v":3,"kind":"rekey","key_epoch":E,"roster_rev":R,"group_secret":"<b64u>","roster":[…],"issued_by":"<owner device_id>","ts":…}`。
  - `roster`：`{"v":3,"kind":"roster","key_epoch":E,"roster_rev":R,"roster":[…],"issued_by":"<owner device_id>","ts":…}`。
  - 两者都 MUST NOT 含 `owner_secret`、`registry` 或任何其他秘密字段（N1；rc2 的这两个字段删除）。
- 接收端 MUST：
  - 解密成功；明文 `kind / key_epoch / roster_rev` 与外层一致；`issued_by == owner_device_id`（grant 中给出，终身不变）；新名册中 `role:"owner"` 恰好一条且等于 `owner_device_id`、其余均为 `member`，且包含接收方自己。任一不符 → 丢弃。
  - `rekey`：`key_epoch > 本地 epoch` 才应用；应用后切换到新 epoch、删除旧 epoch 密钥、采用其中的名册与 `roster_rev`。
  - `roster`：`key_epoch == 本地 epoch` 且 `roster_rev > 本地 roster_rev` 才应用；否则丢弃。
- v3.0 没有角色变更（N1）。名册只以邮箱消息或 grant 更新；接收端 MUST NOT 从任何其他来源（clip、`devices` 事件的 `role` 字段、relay 响应）改变自己展示的名册或 owner。relay `devices` 事件中的 `role` 只用于界面"在线"标记，不可信。
- **离线设备**：上线后 MUST 先 `GET /api/mailbox`，按以下顺序应用：所有 `rekey` 中 `key_epoch` 最大的一条（它已含该 epoch 的完整名册，中间 epoch 无需逐个应用），再应用 `key_epoch` 等于新本地 epoch 且 `roster_rev` 更大的 `roster`。然后才处理 SSE / history（§4.6-2）。
- relay 为每设备保留：最新的一条 `rekey` + 当前 epoch 下最新的一条 `roster`，保留 30 天。若设备 `key_epoch` 落后于房间而邮箱中没有可用 rekey（过期），`GET /api/mailbox` 返回 410 `{"error":"mailbox_expired"}`，客户端提示"离线过久，需要重新配对"。
- 发布名册：`POST /api/mailbox`（owner 签名）`{"messages":[…]}`，只接受 `kind:"roster"`，`key_epoch == current`，`roster_rev` 全部相同且 `>` 房间当前值，覆盖全部未撤销设备（发起 owner 可省略）；否则 409。

### 6.6 leave

成员 MUST 先向 owner 发送 §4.3 的 E2EE `leave` 控制信封，再调用 `POST /api/devices/leave` 并删除本地密钥。owner 调用该端点返回 409 `owner_cannot_leave`（§6.2）。

- **LAN hub**：经 `lan_auth_key` 认证的 `POST /api/devices/leave` 移除成员并轮换 epoch。
- **relay**：经设备签名认证的 `POST /api/devices/leave` 吊销成员的 relay 凭据、加入永久撤销列表，并广播带 `left` 的 SSE `event: devices`。该端点本身不轮换 epoch。
- **owner**：通过 §4.6 验证 E2EE `leave` 后 MUST 移除成员并轮换 epoch。经 relay 执行时，成员仍在 relay 注册表中则执行 §6.4 kick + rekey。relay 已完成自撤销时，使用 owner 签名的 `POST /api/epoch`，提交 `next_epoch` 及剩余成员的 `mailbox`。同一次退出只需完成一次轮换。
- **未认证的退出提示**：relay 可以自行构造 `devices.left`，该事件不提供认证成员退出所需的证明。owner 若只收到该提示，MUST NOT 自动移除成员或轮换 epoch。owner MUST 在 UI 标记该成员为「中继报告已退出」，并提供一键移除操作（kick + rekey，若 relay 已撤销则按上一条完成轮换）。控制信封只实时投递，owner 离线时可能收不到。

---

## 7. 配对协议：窗口制 + 6 位 SAS（B3，D1）


实现要求：成员在本机发起的 leave ALWAYS 成功。通知 owner 仅 best-effort 并有 timeout；失败时提示「未能通知 owner，请在 owner 设备上移除本设备」，随后擦除本机组密钥。owner 在收到 `ready` 或 `devices` 列表时，若本地名册中的 active member 不在 relay device list，必须标记为「中继报告已退出」。
### 7.1 窗口

| 规则 | 值 |
|---|---|
| 默认状态 | **关闭**。`/api/pair/*` 返回 **404**（与不存在的路由不可区分）；Bonjour TXT 不带 `pair=1` |
| 开窗 | 仅当 owner 设备上的用户点击「添加设备」 |
| 时长 | **120 s**，到期自动关闭；UI 显示倒计时与 SAS 输入框 |
| 秘密 | **无 PIN**（S2）。LAN 模式没有任何需要显示或输入的预共享秘密；扫码/链接模式的 `invite_token` 只在二维码/链接里（§8） |
| 端点 | `lan`：`POST /api/pair/commit`、`/api/pair/reveal`、`GET /api/pair/wait`（仅 LAN hub）。`invite`：`POST /api/pair/{sid}/commit`、`/api/pair/{sid}/reveal`、`GET /api/pair/{sid}/wait`——LAN hub 上无前缀，relay 上为 `/r/{room}/api/pair/{sid}/…`（§10.1） |
| **slot token（N2）** | `invite` 模式的每个配对请求，无论经 relay 还是 **LAN hub**，MUST 带 `X-Pola-Slot-Token: b64u(slot_token)`，`slot_token = HMAC(invite_token, "POLA3-SLOT-TOKEN")`（§14 P26）。服务端常量时间比较（relay 比较 `SHA-256(slot_token)` 与 owner 登记的 `slot_token_hash`；LAN hub 即 H 本机，直接比较）。缺失 / 不符 / `sid` 未知 → **404**（与窗口关闭不可区分），**不消耗配额**。`lan` 模式请求带该头 → 400 |
| **commit 配额（S1、N2）** | 每个窗口内 **`lan` 模式 commit ≤ 3、`invite` 模式 commit ≤ 3，两者分开计数**。被接受的 commit 即消耗本模式配额，无论之后被放弃、30 s 未 reveal、reveal 不匹配、proof 失败或被拒绝。本模式第 4 个 commit → **429** `{"error":"pair_quota"}`；另一模式与已在进行中的会话不受影响。同网攻击者耗尽 `lan` 配额时，扫码（`invite`）仍可用。`lan` 配额用尽时 UI 显示「局域网配对尝试次数已用完，请改用扫码，或重新打开添加窗口」 |
| 仅扫码（MAY） | 主机 MAY 提供「仅扫码添加」开关：窗口内不广播 mDNS `pair=1`，`lan` 端点保持 404 |
| 会话过期 | `commit` 后 30 s 未 `reveal` 的会话作废（**仍计入配额**） |
| 失败处理（N3） | 任一会话 `reveal` 与 `commit` 不匹配或 `proof_J` 校验失败 → 该会话作废（已计入配额）。**SAS 输入**：与候选集（§7.3）无匹配 → 计 1 次失败，清空输入框并提示「校验码不一致，还可再试 N 次」，窗口与会话保持；**累计第 3 次失败 → 关窗**，全部进行中会话收到 403 `denied`，UI 提示「校验码连续 3 次不一致，已关闭配对；如非本人操作请检查网络」。匹配 ≥ 2 个会话 → 立即关窗（只可能是攻击）。失败次数按窗口计，不按会话计，重新开窗才重置 |
| 单次性 | 1 次成功入组后立即关窗；继续添加需点「再添加一台」，重新开窗（配额重置） |
| 限速 | 每源 IP `commit` ≤ 10 次/分钟（仅防刷；安全依据是上面的配额） |
| 防 DNS rebinding | hub MUST 拒绝 `Host` 不是 IP 字面量 / `localhost` / 自身 `.local` 名的请求（421）；拒绝带 `Origin` 头的请求（403）；POST 要求 `Content-Type: application/json`（415） |

**安全界（S1、N2、N3）**：commit 先行使每个会话的 SAS 对攻击者是不可预测、不可挑选的均匀 6 位数；攻击者能做的只是用 commit 采样 SAS，希望其中之一等于用户从真实新设备上抄来的码。每次 SAS 输入只与**单一模式**的候选集比对（§7.3），每个模式的候选会话 ≤ 3（配额），每窗口 SAS 输入 ≤ 3 次，因此对任何攻击者（包括同时偷看到二维码并处于网络中间位置的攻击者），每次开窗 MITM 成功率

> **≤ 3 次 commit × 3 次 SAS 输入 / 10⁶ = 9 × 10⁻⁶**（< 10⁻⁵）

rc1 的"放弃不计失败"研磨（约 8–10 次/窗口、4 位 SAS ≈ 10⁻³）不再成立。分开的 `lan` / `invite` 配额（N2）不会放大该界：两模式的会话从不进入同一候选集。

### 7.2 角色、模式与原语

- J = 新设备（joiner），H = 开窗的 owner 主机。
- **模式 `mode` 与秘密 `S`（S2）**：

  | `mode` | 何时使用 | `S` | 作用 |
  |---|---|---|---|
  | `"lan"` | J 经 mDNS `pair=1` 发现 H，或用户手输 H 的局域网地址 | `""`（空串，0 字节） | 无预共享秘密；安全完全来自 commit/reveal + 主机端 SAS |
  | `"invite"` | 扫描 H 屏幕上的二维码，或打开 H 复制的链接（§8）；经 relay 的配对**只能**用此模式；LAN hub 上同样可用（`via=lan`） | `invite_token`（32 B） | 额外保证：不知道 `invite_token` 的一方（含 relay、截获不到二维码的同网攻击者）连 commit 都过不了 slot token 检查（N2），即使拿到线上可见的 `slot_token`，`proof_J` 也必然失败，走不到 SAS |

  两种模式**以完全相同的步骤结束**：新设备显示 6 位 SAS，用户在主机上输入。
- ECDH：**NIST P-256**，公钥线格式 = SEC1 **未压缩** 65 字节（`0x04 ‖ X32 ‖ Y32`），b64u 编码。
- `Z` = ECDH 共享点的 X 坐标（32 字节大端）；**`dh = SHA-256(Z)`**。用 `SHA-256(Z)` 而非 `Z` 是为了 .NET Framework 4.8：`ECDiffieHellmanCng.DeriveKeyMaterial` 无法导出原始 `Z`，但在 `KeyDerivationFunction=Hash, HashAlgorithm=SHA256, 无 prepend/append` 下输出恰为 `SHA-256(Z)`（§13，向量 P6 验证）。
- 所有收到的公钥 MUST 校验在曲线上（CryptoKit / CNG / Go 导入时自动校验；Android 需手动，§13）。

### 7.3 消息流

```
J                                                    H (窗口已开；屏幕显示倒计时 + 6 位 SAS 输入框 [+ 二维码])
│ 生成 eJ/EJ, nJ(16B)
│ commit = SHA256("POLA3-COMMIT" ‖ LP(EJ) ‖ LP(nJ))
│── POST …/commit {v,commit,name,platform,mode} ─────────▶ （invite：先验 X-Pola-Slot-Token，否则 404）
│                                                           本模式配额 −1（≤3，否则 429）；
│                                                           生成 session_id(16B), eH/EH, nH(16B)
│◀────────────── 200 {session_id, EH, nH, expires_in:30} ──│
│ Z = ECDH(eJ,EH); dh = SHA256(Z)
│ TH = SHA256("POLA3-PAIR" ‖ LP(session_id) ‖ LP(EH) ‖ LP(nH)
│               ‖ LP(EJ) ‖ LP(nJ) ‖ LP(name) ‖ LP(platform) ‖ LP(mode))
│ k_seal ‖ k_confirm = HKDF(salt=TH, IKM = dh ‖ S, info="polaclip/v3/pair/keys", L=64)
│ proof_J = HMAC(k_confirm, "POLA3-J" ‖ TH)
│── POST /api/pair/reveal {session_id, EJ, nJ, proof_J} ──▶ 校验 commit；算出同样的 TH/dh/k_*；
│                                                           常量时间校验 proof_J（失败 → 会话作废，401）
│◀──────────── 202 {status:"awaiting_confirmation", proof_H} │ proof_H = HMAC(k_confirm,"POLA3-H" ‖ TH)
│ 校验 proof_H（失败即中止）                                 会话进入"待确认"列表：
│ SAS = u64be(HKDF(salt=TH, IKM=dh,                          「Test Pixel (android) 请求加入」
│        info="polaclip/v3/pair/sas6", L=8)) mod 10⁶,
│        6 位补零
│ J 屏幕显示：「请在电脑上输入校验码 806 394」
│── GET …/wait?session_id=… (长轮询 ≤120 s) ────────────▶ 用户在 H 上输入 6 位码 → H 与**候选集**中"待确认"会话的
│                                                           SAS 逐一常量时间比较（候选集见下）：
│                                                             恰好 1 个匹配 → 显示「允许 Test Pixel (android) 加入？」
│                                                                             ［允许］［拒绝］
│                                                             0 个匹配 → 失败 +1，第 3 次失败关窗（§7.1）
│                                                             ≥2 个匹配 → 立即关窗
│                                                           §6.3 enroll；构造 grant
│◀── 200 {nonce, sealed = AES-GCM(k_seal, nonce, grant, AAD="POLA3-GRANT" ‖ TH)} ──│ 关窗，其余会话 403 denied
│ 解密 grant → 写入安全存储 → 连接 relay/hub
```

- 主机端**不**把 SAS 输入绑定到某个弹窗：输入框只有一个，H 用输入值在候选集中寻找匹配（S2）。这样同网攻击者抢先发起的会话无法"占住"弹窗，用户也无需分辨哪个弹窗是自己的设备。
- **候选集（N3，normative）**：只包含已 reveal 且 `proof_J` 通过、未过期的会话。若其中存在任一 `invite` 会话，候选集 = 全部这类 `invite` 会话；否则候选集 = 全部这类 `lan` 会话。两模式的会话 MUST NOT 同时进入候选集。由于真实扫码设备的会话在其屏幕出现 SAS 之前就已通过 `proof_J`，扫码用户输入时候选集必然是 `invite` 集合，同网攻击者的 `lan` 会话不参与比对；只用 `lan` 模式的用户若遇到持有 `invite_token` 的攻击者，最坏结果是输入失败并关窗（可用性而非机密性损失）。
- SAS 显示为 `ddd ddd`（中间空格仅为可读性），输入时忽略空格。
- `mode` 进入 transcript，防止模式降级（§14 P11 ≠ P19）。
- `name` ≤ 64 字节、`platform ∈ {macos, windows, android, ios}`，进入 transcript，因此 H 显示的名字与 J 实际发送的一致。
- 拒绝 → `wait` 返回 403 `{"error":"denied"}`；超时 → 410。SAS 失败但窗口未关时 `wait` 继续挂起（J 无需重来）。
- **commit 先行**：J 在看到 `EH` 之前已承诺 `EJ`，H 在看到 `EJ` 之前已发出 `EH`；中间人无法"挑选"密钥使两条会话的 SAS 相同，只能重新 commit 采样，而采样次数受 §7.1 配额限制。
- SAS 只依赖 `TH` 与 `dh`，不依赖 `S`（§14 P24 与 P25 用不同 token 得到相同 SAS 但 `proof_J` 不同）；`S` 的作用是在 invite 模式下提前挡住不知道 token 的一方。
- `u64 mod 10⁶` 的取模偏差 < 10⁻¹³，可忽略。

### 7.4 grant（`sealed` 的明文）

```json
{
  "v": 3,
  "room_id": "00112233445566778899aabbccddeeff",
  "relay": "https://relay.example.com",
  "hub": "http://192.168.1.20:8765",
  "device_id": "a0a1a2a3a4a5a6a7a8a9aaabacadaeaf",
  "device_secret": "<b64u 32 B>",
  "key_epoch": 1,
  "roster_rev": 2,
  "group_secret": "<b64u 32 B>",
  "roster": [ { "device_id": "…", "name": "…", "platform": "macos", "role": "owner" } ],
  "owner_device_id": "…",
  "issued_at": 1764057600
}
```

`relay` / `hub` 可为空串（纯 LAN 组 / 纯 relay 组）；`relay` 是 owner 配置的 relay 基址（§5.1），恒优先于新设备本地的默认 relay（§11.1）。新设备恒为 `member`；`owner_device_id` 是本组唯一 owner（= H），终身不变，接收端据此校验邮箱 `issued_by`（§6.5）。grant MUST NOT 含 `owner_secret`、`registry`、`role` 字段（rc2 的「以管理员身份加入」删除，N1）；接收端遇到这些字段 MUST 拒绝该 grant。

### 7.5 为什么不是 SPAKE2 / CPace，也不再要 PIN（实现约束）

真正的 PAKE 需要任意点加法 / hash-to-curve。Apple CryptoKit、.NET Framework 4.8 CNG、Android JCA 都**不暴露** EC 点运算，只能自写大数椭圆曲线——这违反"零依赖、可审计"。因此 v3 选择：**ECDH + commit/reveal + 主机端手输 6 位 SAS**（invite 模式额外把 `invite_token` 绑进确认密钥）。

rc1 的 PIN 被删除（S2）：PIN 没有 PAKE 性质，主动 MITM 拿到 `proof_J` 后可离线穷举（rc1 R1），因此对 MITM 毫无防护，真正起作用的一直是主机端手输的 SAS；它唯一的作用是拦住同网设备在 2 分钟窗口内触发请求，而这已由"用户主动开窗 + 每模式每窗口 3 次 commit 配额 + slot token + 统一 SAS 输入框"覆盖。去掉 PIN 后用户只做一步，rc1 的残余风险 R1 整条消失。

---

## 8. 配对 URI 与确认要求（L4）

### 8.1 格式（仅 `mode="invite"`）

```
polaclip://v3/pair?via=lan&hub=<pct>&sid=<b64u16>&it=<b64u32>&exp=<unix>&n=<pct>
polaclip://v3/pair?via=relay&relay=<pct>&room=<32hex>&sid=<b64u16>&it=<b64u32>&exp=<unix>&n=<pct>
```

| 参数 | 说明 |
|---|---|
| scheme / host / path | 固定 `polaclip` / `v3` / `/pair`，大小写敏感比较（scheme 不区分） |
| `via` | 传输：`lan`（直连 H 的 LAN hub / 临时配对监听，端点 `{hub}/api/pair/{sid}/…`）\| `relay`（经 relay slot，端点 `{relay}/r/{room}/api/pair/{sid}/…`）；两者都带 `X-Pola-Slot-Token`（§7.1，N2） |
| `hub` | `via=lan`：`http://<私网 IP 或 .local>:<port>`，RFC 3986 百分号编码 |
| `relay`, `room` | `via=relay`：relay 基址（MUST `https`，可含路径前缀，§5.1）与 `room_id` |
| `sid` | 配对 slot id（b64u 16 B） |
| `it` | `invite_token`（b64u 32 B），即 §7 的 `S`，`mode="invite"` |
| `exp` | 过期 Unix 秒（≤ 开窗 + 120 s） |
| `n` | 主机显示名（仅展示，不可信） |

- 参数 MUST 恰好是上表集合，重复/未知参数 → 拒绝；总长 ≤ 512。
- URI **不含任何长期秘密**（无 `group_secret`、无 token、无 key）。v2.1 的 `polaclip://e2ee?relay=…&room=…&auth=…&key=…`、v2 的 `polaclip://pair?hub=…&token=…`、base64-JSON 形式以及 rc1 的 `m=` 参数形式全部**作废**，四端 MUST 拒绝并提示"该配对码来自旧版本"。
- `mode="lan"` 没有 URI：J 从 mDNS 列表选择或手输地址后直接 `commit`。
- relay（以及 LAN 上的嗅探者）只能看到 `slot_token = HMAC(invite_token, "POLA3-SLOT-TOKEN")`（relay 只存其 hash），永远看不到 `invite_token` 本身，因此不能完成配对或做 MITM（§10.1）。截获 `slot_token` 最多消耗剩余的 `invite` 配额（可用性），`proof_J` 仍需 `invite_token`。
- 扫码/链接同样以主机端输入 6 位 SAS 结束：屏幕共享时二维码被他人扫走，对方的会话也会出现在 H 的待确认列表里，但用户输入的是自己设备上显示的码，匹配不到对方。

### 8.2 打开 URI / 扫码时的强制确认（四端 MUST）

1. **任何来源**（点击链接、系统 `onOpenURL` / `application(_:open:)`、扫码、粘贴）都 MUST 先弹确认，**不得静默改配对**（修复 macOS `AppDelegate` 与 iOS `onOpenURL` 的静默 `importPairing`）。
2. 弹窗显示：`via`、`n`（标注"由链接提供，未验证"）、完整 hub/relay 地址、`http` 明文警告（LAN 内容仍是 E2EE，但提示用户确认在自己的网络）、剩余有效时间，若已有配对则显示"将替换当前配对（原组的密钥会被删除）"。
3. 扫码在拿到**第一个合法** URI 后 MUST 立即停止相机并只触发一次（修复审计 B6）。
4. `polaclip://open` 等其它外部 deep link MUST NOT 触发 UI 展开或任何同步动作。

### 8.3 复制配对链接

- 写剪贴板时 MUST 标记为机密/临时（macOS `org.nspasteboard.ConcealedType` + `TransientType` 且设置 `ownChangeCount`；Windows 三个排除格式；Android `IS_SENSITIVE`；iOS `localOnly` + `expirationDate`），MUST NOT 进入本机历史或同步。
- **60 s 自毁**：若剪贴板内容仍是该链接，60 s 后清空。
- SAS 不提供"复制"按钮（它必须由人从新设备抄到主机上）。

---

## 9. LAN 快速通道与智能路由（CrossDesk 式）

### 9.1 角色

| 组件 | 谁运行 | 鉴权 | 作用 |
|---|---|---|---|
| **relay** | 用户自建或自选的 `polaclip-relay` | 每设备 `relay_auth_key` | SSE、history、邮箱、配对 slot |
| **owner LAN hub** | 纯 LAN 组时的 owner 设备（macOS / Windows host 模式） | 每设备 `lan_auth_key` | 与 relay 同语义，路径无 `/r/{room}` 前缀；另有 `/api/pair/*` |
| **直连 inbox** | 可接受入站连接的桌面设备（macOS / Windows）；**手机不提供**（§1.3） | `group_mac_key_e`（`X-Pola-Auth: grp`）+ 名册检查 | 只收 `POST /api/clip`，不存储、不广播（即当前未提交的 `directClipHandler`） |

- **relay 默认空**：四端与规范 MUST NOT 内置任何生产 relay 域名。首次启动时 relay 为空，组以纯 LAN 模式工作；用户在设置页填写自建 relay 或从发行方文档中自行选择一个后才启用。界面与文档示例统一使用 `https://relay.example.com`。
- **公共 relay 的接入方式（D8）**：默认 relay 地址只允许出现在**每个平台恰好一个常量**中（§16.1），可在设置页修改；配对 QR / grant 中携带的 `relay` 恒优先于该默认值。在用户提供最终生产公共域名之前该常量保持 `""`，入口 UI 显示「需要填写中继地址」。relay 不可达时客户端自动只走 LAN 直连并显示「跨网络暂不可用」（§11.1）。

### 9.2 `lan_hint`（加密的 LAN 地址，D6）

v2.1 的 `lan_url` 明文经 relay 广播，relay 因此知道每台设备的内网 IP。v3 改为：

```
lan_hint = b64u(nonce12) "." b64u(AES-GCM(content_key_e, nonce12, lan_url_utf8,
                                   AAD = "POLA3-LANHINT\n" ‖ room_id ‖ "\n" ‖ key_epoch ‖ "\n" ‖ device_id))
```

- 设备打开 SSE 时用 header `X-Pola-Lan-Hint` 上报；relay 只做长度检查（≤ 256）并原样放进 `devices` / `ready`。epoch 轮换后设备 MUST 用新 epoch 重新上报（重连 SSE）。
- **地址校验从 relay 移到客户端**：解密后 MUST 通过与现 `sanitizeLanURL` / `lanHostOK` 相同的规则——`http(s)`、无 userinfo / path / query、host 为 RFC 1918、`100.64.0.0/10`（CGNAT/Tailscale）、`169.254/16`、`fe80::/10`、`fc00::/7`、`*.local`、`*.ts.net`；其余丢弃。发送端也 MUST 只上报这些地址。

### 9.3 探测

1. 对每个在线 peer 解出 `lan_url`，`GET {lan_url}/api/lan/hello?n=<b64u16>`，**超时 250 ms**。
2. peer 返回 `{"proof": b64u(HMAC(group_mac_key_e, "POLA3-LAN-HELLO\n" ‖ room_id ‖ "\n" ‖ device_id ‖ "\n" ‖ n_b64u))}`，`device_id` 为 peer 自己的 id，`n_b64u` 是 query 中 `n` 的 **b64u ASCII 原文**（22 字符，不是解码后的字节）；验证失败视为"该 IP 上不是我们的设备"（修复审计 L1：手机换网后向陌生私网 IP 发凭据）。
3. 结果缓存 30 s；失败标记 60 s 不可用；网络变化（`NWPathMonitor` / `NetworkChange` / `ConnectivityManager`）时清缓存重探。
4. 探测请求本身不携带任何可重用凭据；`hello` 不需要签名头。

### 9.4 发送

- 发送端构造**一份**信封（§4），字节完全相同地：
  - 并行 `POST {lan_url}/api/clip` 给所有探测通过的 peer（签名头用 `group_mac_key_e`，`X-Pola-Auth: grp`），以及
  - `POST` 到 relay（或 owner LAN hub）。
- 定向消息：目标 peer LAN 直连成功（200）即完成，不再走 relay；失败则回落 relay。
- 广播消息：始终也发 relay（保证不在同一 LAN 的设备与 history），接收端按 §4.6-4 用 `(sender, instance, seq)` 去重，因此双路到达无副作用。
- relay 不可达时只走 LAN；relay 恢复后**不补发**过期内容（避免审计 B15 的"几小时前内容覆盖"）。

### 9.5 直连 inbox 接收规则

`POST /api/clip`：验证 `grp` 签名（同 §5.2，nonce cache 共用）→ `X-Pola-Device` 在当前名册 → 信封 `sender_device_id == X-Pola-Device` → §4.5（含未知字段 400 的 schema 检查）→ §4.6 全部规则。成功 200 `{"ok":true}`；任何失败统一 400 `{"error":"rejected"}`（不泄露原因）。其余路由只开放 `/api/health` 与 `/api/lan/hello`，其他 404。

### 9.6 mDNS（Bonjour）

TXT 记录：`v=3`、`rt=b64u(HMAC(group_mac_key_e, "POLA3-MDNS\n" ‖ room_id ‖ "\n" ‖ floor(unix/86400))[0:8])`（成员据此识别本组，外人无法关联，且每天变化防跨网络追踪）；配对窗口打开期间额外 `pair=1` 与 `n=<主机名>`。**TXT 中的名字只作展示，安全性完全来自 §7 的 SAS。**

---

## 10. HTTP API 总表

通用响应头沿用 relay：`Cache-Control: no-store`、`X-Content-Type-Options: nosniff`、`Referrer-Policy: no-referrer`，以及 `Date`（§5.3）。下表"鉴权"列：`—` 无；`dev` 设备签名；`owner` 设备签名 + owner 签名；`slot` 配对 slot token；`admin` 管理签名。全部 JSON 请求 body 适用 S11 严格 schema（未知顶层字段 → 400）。

### 10.1 relay

所有路径相对 relay 基址（§5.1）。除 `GET /api/health` 外，房间端点恒为 `/r/{room}/api/…`：

| 方法 路由 | 鉴权 | 说明 |
|---|---|---|
| `GET /api/health` | — | `{"ok":true,"service":"polaclip-relay","protocol":3,"ts":…,"rooms":"open"\|"token","profile":"public"\|"private","limits":{"max_text_bytes":…,"max_image_bytes":…,"max_devices_per_room":…,"max_clips_per_min":…,"max_bytes_per_day":…,"history_ttl_seconds":…},"features":["rooms","e2ee_only","hmac_auth","device_registry","key_epoch","mailbox","pair_slot","lan_hint","target_device_id","ephemeral","quota"]}`。`profile` / `limits` 语义与默认值见 §10.5；客户端发送前据此预检（§4.7） |
| `POST /r/{room}/api/room/init` | dev（+ `admin`） | 创建房间。body `{"owner_auth":"<b64u owner_auth_relay>","device":{"device_id","relay_auth_key"},"epoch":1}`；请求用 body 中的 `relay_auth_key` 签名（证明持有）。该设备登记为房间**唯一 owner**（§6.2），之后不可更改。`-rooms=token` 模式下还 MUST 带 `X-Pola-Admin-Sig`（`canonical_admin`，密钥 = 管理 token 的 32 字节），缺失/错误 → 403 `{"error":"admin_required"}`。房间已存在 → 409。建房受每 IP 限速约束（默认 ≤ 5 个/小时，§10.5），超限 → **429** `{"error":"quota","limit":"rooms_per_ip_hour"}`。取代 v2.1 "第一个 ≥16 字符 token 自动建房" |
| `GET /r/{room}/api/devices` | dev | `[{"device_id","role","online","connected_at","lan_hint"}]`，无名称/平台；`role` 不可信（§6.5） |
| `POST /r/{room}/api/devices/enroll` | owner | §6.3 |
| `POST /r/{room}/api/devices/kick` | owner | §6.4（原子 revoke + epoch + rekey 邮箱）；目标为 owner → 409 `owner_cannot_be_kicked` |
| `POST /r/{room}/api/devices/leave` | dev | §6.6；owner 调用 → 409 `owner_cannot_leave` |
| `POST /r/{room}/api/epoch` | owner | `{"next_epoch","mailbox":[…rekey…]}`，用于 §6.6 的退出轮换或 owner 手动轮换 |
| `GET /r/{room}/api/mailbox` | dev | 本设备邮箱 `{"messages":[…]}`；过期 410 `mailbox_expired` |
| `POST /r/{room}/api/mailbox` | owner | 发布名册（§6.5，仅 `kind:"roster"`） |
| `POST /r/{room}/api/clip` | dev | §4.5；返回 `{"id":"<boot>:<n>","delivered":k}`（无 `duplicate`，S8）。超出档位配额 → **429** `{"error":"quota","limit":"<field>"}`（§10.5） |
| `GET /r/{room}/api/clip` | dev | 最新共享信封（204 无） |
| `GET /r/{room}/api/history` | dev | 共享信封列表（新→旧），省略 `ciphertext` |
| `GET /r/{room}/api/history/{id}/raw` | dev | 完整信封（`application/json`）。定向 / ephemeral 条目不存在于此 |
| `GET /r/{room}/api/events` | dev | SSE，§10.4 |
| `POST /r/{room}/api/pair/slots` | owner | `{"sid","slot_token_hash":"b64u(SHA256(slot_token))","expires_in":≤120}` |
| `DELETE /r/{room}/api/pair/slots/{sid}` | owner | 关窗 |
| `DELETE /admin/rooms/{room_id}`（等价别名 `POST /admin/rooms/{room_id}/close`） | admin + loopback | 立即关闭并清除指定房间（§10.5.3）。**不在** `/r/` 下；仅接受来自 loopback 的连接 |
| `POST /r/{room}/api/pair/{sid}/commit`、`/reveal`；`GET …/wait` | slot（`X-Pola-Slot-Token`） | 与 §7 同 body（`mode` MUST 为 `"invite"`）；slot token 缺失 / 不符 → 404，不计配额（§7.1）。relay 通过 SSE `event: pair` 转给 owner，owner 以 `POST /r/{room}/api/pair/{sid}/respond`（owner）回复，relay 把回复作为该 HTTP 响应返回（≤ 25 s，否则 504）。relay 也执行 §7.1 配额：每 slot `commit` ≤ 3（即 `invite` 配额）、请求总数 ≤ 12，过期即删 |

> rc2 的 `POST /r/{room}/api/devices/role`、`POST /r/{room}/api/owner/rotate`、`GET`/`PUT /r/{room}/api/registry` 在 rc3 删除（N1）；relay MUST 对它们返回 404。

**建房模式启动参数（S7）**：

| 参数 | 默认 | 说明 |
|---|---|---|
| `-profile=public\|private`（`--profile` 等价） | `private` | 运行档位：决定下列配额的默认值与 `-rooms` 的默认值（§10.5）。`public` 必须显式指定；**不带参数启动的 relay 是 `private` + `-rooms=token`，与 rc2 默认相同，不被削弱** |
| `-rooms=token\|open` | 随档位：`private`→`token`，`public`→`open` | `token`：建房必须带 `X-Pola-Admin-Sig`；`open`：任何人可建房（受每 IP ≤ 5 个/小时与 24 h 未配对回收约束）。显式指定覆盖档位默认 |
| `-trusted-proxy=<CIDR>` | 无 | §10.5.2：仅对来自该网段的连接采信 `X-Forwarded-For` |
| `-max-text-bytes` / `-max-image-bytes` / `-max-devices-per-room` / `-max-clips-per-min` / `-max-bytes-per-day` / `-history-ttl-seconds` / `-rooms-per-ip-hour` | 随档位 | 逐项覆盖 §10.5 的限额；优先级：显式参数 > 档位默认 |
| `-admin-token-file=<path>` | 无 | `token` 模式**以及启用 §10.5.3 admin 关房**时必需；文件为 b64u 32 字节、权限 MUST 为 `0600`（否则拒绝启动）。owner 设备在"新建组"时由用户输入该管理口令，只用于签名、不随请求发送。`open` 模式未提供该文件时 admin 路由整体不挂载 |
| `-state-file=<path>` | `./polaclip-relay-state.json` | §10.2 持久化文件 |
| `-base-path=<prefix>` | 空 | §5.1 路径前缀 |

### 10.2 relay 状态与持久化（D2）

- **内容只在内存**：clip、history、ciphertext、ephemeral / 定向副本永不落盘、不进日志。
- **注册表持久化**：`room_id → {owner_device_id, owner_auth, current_epoch, roster_rev, devices[], revoked[], mailbox, created_at, last_active, ever_enrolled_second}`（rc2 的 `registry_blob` 删除，N1） 写入 **`0600`** JSON（写临时文件 + `fsync` + 原子 rename）。`revoked[]` 是永久撤销列表（`device_id` + `revoked_at`），即使设备记录被删除也保留，防止同一 `device_id` 再次 enroll。理由：不持久化时 relay 一重启全部设备 401，撤销记录同时丢失；注册表中没有任何可解密内容的密钥。
- **房间回收（S7）**：
  - 从创建起**从未有第二台设备 enroll**（`ever_enrolled_second = false`）的房间，创建 24 h 后回收（`public` / `private` 两档均 MUST，不可配置关闭）；
  - 其余房间 90 天无活动回收；
  - 回收即删除注册表条目与内存状态。
- 其余 v2.1 护栏（2000 房间、24 订阅/房间、16 MiB body、24 条 history、16 MiB/房间、512 MiB 总量、64 MiB in-flight、SSE 背压队列）保持。一条接近 `MAX_RAW_BYTES` 的图片会占满单房间 history 字节预算，relay 按 FIFO 淘汰更旧条目。`history_ttl_seconds` 与各配额计数器见 §10.5（计数器只在内存，重启清零，不落盘）。
- history id 为 `"<boot_id>:<n>"`，`boot_id` 为进程启动时随机 6 字节 b64u（8 字符）；`since=<boot_id>:<n>` 中 boot 不匹配时按 10 分钟窗口全量 catch-up（修复审计 B3）。

### 10.3 owner LAN hub（无 `/r/{room}` 前缀）

§10.1 的 LAN hub 路由子集（`leave` 的 epoch 行为见 §6.6）：`/api/health`、`/api/devices`、`/api/devices/kick`、`/api/devices/leave`、`/api/epoch`、`/api/mailbox`、`/api/clip`、`/api/history`、`/api/history/{id}/raw`、`/api/events`、`/api/lan/hello`，以及配对：`lan` 模式 `/api/pair/commit`、`/api/pair/reveal`、`/api/pair/wait`；`invite` 模式（`via=lan`）`/api/pair/{sid}/commit`、`/api/pair/{sid}/reveal`、`/api/pair/{sid}/wait`，MUST 带 `X-Pola-Slot-Token`（N2，§7.1）；两组配额分开计数；窗口关闭时全部 404。hub 不提供 `/api/devices/role`（N1）。LAN hub 不实现 §10.5 档位配额（只受 `MAX_RAW_BYTES` 与本节护栏约束）。签名用 `lan_auth_key` / `owner_auth_lan`。hub 的注册表与撤销列表同样持久化（平台安全存储或 `0600` 文件），内容只在内存。另外 MUST：

- **删除 `GET /`（内嵌网页，D7）** 与 `?token=`；
- 响应 `Content-Type` 只由服务端决定（`/raw` 永远 `application/json`），修复审计 L12 的 `mime` 头注入；
- 连接上限（≤ 64，kick/断开时计数正确回收）、未鉴权连接 10 s 读超时、body 读取总时限、SSE 每订阅队列上限（与 relay 相同），慢客户端断开；
- `Host` / `Origin` / `Content-Type` 检查同 §7.1。

### 10.4 SSE 事件

| event | data |
|---|---|
| `ready` | `{"devices":[…],"latest_id":"<boot>:<n>","epoch":N,"roster_rev":R,"server_ts":…,"instance_id":"<relay 进程实例>"}`。客户端 MUST 先用 `server_ts` 校时（§5.3），再比较 `epoch` / `roster_rev`，落后则先取邮箱（§4.6-2） |
| `clip` | 信封（`meta=1` 时省略 `ciphertext`，按 id 拉 `/raw`）+ relay 附加 `id`、`created_at` |
| `devices` | 设备列表（同 `/devices`），可带未认证的退出提示 `{"left":"<device_id>"}`（§6.6） |
| `mailbox` | `{"key_epoch":N,"roster_rev":R}`（提示拉取 `/mailbox`；事件中不放密文） |
| `revoked` | `{"reason":"kicked"|"left","device_id":"…"}`，随后关流。管理员关房（§10.5.3）时为 `{"reason":"closed"}`（无 `device_id`），对该房间全部订阅者发送后关流 |
| `pair` | 仅 owner：`{"sid","step","body"}` |
| `: ping` | 每 20 s |

### 10.5 relay 运行档位（profile）与配额（D8，LOCKED）

relay 以 `-profile=public|private` 启动（默认 `private`）。`public` 面向"任何人都能使用的公共实例"，把滥用面压到最小；`private` 面向自建 / 个人实例，保留 v2.1 起的宽松上限。**档位只改变配额与 `-rooms` 的默认值，不改变任何密码学、鉴权或信封规则**（公共 relay 与自建 relay 对 clip 同样只见密文）。

#### 10.5.1 限额与默认值

| 字段 | 含义 | `public` 默认 | `private` 默认 | 覆盖参数 |
|---|---|---|---|---|
| `max_text_bytes` | 单条 `text` / `otp` 的 `raw_bytes` 上限 | `262144`（256 KiB） | `12574720`（= `MAX_RAW_BYTES`） | `-max-text-bytes` |
| `max_image_bytes` | 单条 `image` 的 `raw_bytes` 上限 | `5242880`（5 MiB） | `12574720`（= `MAX_RAW_BYTES`） | `-max-image-bytes` |
| `max_devices_per_room` | 每房间未撤销设备数 | `6` | `24`（= v2.1 每房间订阅护栏） | `-max-devices-per-room` |
| `max_clips_per_min` | 每房间每分钟接受的 `POST /clip` 条数 | `60` | `0`（不限制） | `-max-clips-per-min` |
| `max_bytes_per_day` | 每房间每日接受的密文字节总量 | `209715200`（200 MiB） | `0`（不限制） | `-max-bytes-per-day` |
| `history_ttl_seconds` | history / catch-up 条目保留时间 | `600`（10 分钟） | `0`（不按时间过期，仅受 §10.2 护栏） | `-history-ttl-seconds` |
| `rooms_per_ip_hour` | 每 IP 每小时建房数（**不在** `limits` 中公布） | `5` | `5` | `-rooms-per-ip-hour` |

- `-rooms` 默认：`public` → `open`，`private` → `token`；显式参数优先。
- **优先级**：显式 CLI 参数 > 档位默认。`max_text_bytes` / `max_image_bytes` 配置为 `0` 或大于 `MAX_RAW_BYTES` → relay 拒绝启动。`max_clips_per_min`、`max_bytes_per_day`、`history_ttl_seconds`、`rooms_per_ip_hour` 取 `0` 表示不限制。
- `GET /api/health` 的 `profile` 为生效档位，`limits` 恒为**生效值**（档位默认已被 CLI 覆盖后的结果），六个字段齐全；`0` 即不限制，客户端 MUST 按"不限制"处理（§4.7）。`rooms_per_ip_hour` 不公布（避免给攻击者调参依据），客户端只靠 `429` 感知。

#### 10.5.2 计量与统一 `429`

| `limit` | 计量与判定 |
|---|---|
| `max_text_bytes` / `max_image_bytes` | 按 `meta_kind` 取 `ciphertext` 的 b64u 解码长度，`> max_{meta_kind}_bytes + ENVELOPE_OVERHEAD(4116)`（§4.7）即超限。relay MAY 在读 body 之前先按 `Content-Length` 拒绝（超限请求不得被完整读入内存） |
| `max_devices_per_room` | enroll（§6.3）时房间内未撤销设备数已 ≥ 上限。已撤销设备不占名额 |
| `max_clips_per_min` | 每房间滚动 60 s 窗口内被**接受**的 `POST /clip`（含定向、`ephemeral`）条数 |
| `max_bytes_per_day` | 每房间滚动 24 h 窗口内被接受的 `POST /clip` 解码后密文字节总和（含定向、`ephemeral`） |
| `rooms_per_ip_hour` | 每个来源 IP（IPv6 按 /64）滚动 1 h 内通过签名校验的 `room/init` 次数（含 409）。来源 IP 取 TCP 对端；仅当显式配置了受信反向代理（`-trusted-proxy=<CIDR>`）时才采信其 `X-Forwarded-For` 最右侧非受信地址 |

- 判定顺序（`POST /clip`）：§4.5 的 400 / 403 / 409 / 422 校验 → 大小 → `max_clips_per_min` → `max_bytes_per_day`。**被拒绝的请求不计入任何计数器**。`413` 仍只用于 body > `MAX_BODY`（16 MiB）。
- 超限响应一律为 **HTTP `429 Too Many Requests`**，`Content-Type: application/json`，body 恰为：

  ```json
  {"error":"quota","limit":"max_image_bytes"}
  ```

  `limit` ∈ `{max_text_bytes, max_image_bytes, max_devices_per_room, max_clips_per_min, max_bytes_per_day, rooms_per_ip_hour}`，不含其他字段（没有当前用量，不泄露他人使用情况）。基于时间窗口的三项（`max_clips_per_min`、`max_bytes_per_day`、`rooms_per_ip_hour`）MUST 附 `Retry-After`（秒）；大小与设备数两项没有 `Retry-After`。
- `429 {"error":"quota",…}` 与配对的 `429 {"error":"pair_quota"}`（§7.1）是不同的错误，客户端按 `error` 字段区分。
- `history_ttl_seconds`：history、`GET /clip`、catch-up 与定向副本都不得返回早于 TTL 的条目（定向副本的保留期取 `min(600, history_ttl_seconds)`，TTL 为 `0` 时取 600）；过期条目 MUST 从内存中清除（不是仅隐藏）。TTL 到期不触发 `429`。
- 所有计数器**只在内存**（§10.2），重启清零；它们是防滥用的尽力限制，不是安全边界（R9）。

#### 10.5.3 房间回收与 admin 关房

- **未配对房间回收**：从未有第二台设备入组的房间 24 h 后回收（§10.2）；两档均强制。
- **admin 关房**：`DELETE /admin/rooms/{room_id}`（别名 `POST /admin/rooms/{room_id}/close`，语义完全相同）。
  - **只接受来自 loopback 的连接**：以 TCP 对端地址判断，必须是 `127.0.0.1` 或 `::1`；与 `Host`、`X-Forwarded-For` 无关。请求带有 `Forwarded` / `X-Forwarded-*` / `X-Real-IP` 任一头 → 视为经反向代理转入，一律拒绝（反向代理即使位于同机也会呈现为 loopback，MUST NOT 把 `/admin/` 转发出去）。非 loopback 来源 → **404**（不暴露路由存在）。
  - **admin 鉴权**：`X-Pola-Ver: 3`、`X-Pola-Ts`、`X-Pola-Nonce`、`X-Pola-Admin-Sig = b64u(HMAC(admin_token, canonical_admin))`（§5.1；无设备身份，故省略 `X-Pola-Device`，`canonical_admin` 的 `device_id` 行为空串）。时间窗、nonce 去重沿用 §5.2。缺失 / 错误 → **403** `{"error":"admin_required"}`。未配置 `-admin-token-file` 时该路由不挂载（404）。
  - **效果（立即、不可逆）**：先向该房间全部 SSE 订阅者发送 `revoked` `{"reason":"closed"}` 并断流；然后删除房间的注册表条目、撤销列表、邮箱、history 与全部内存状态，并原子写入状态文件（§10.2）。成功 → **200** `{"closed":true,"room_id":"…"}`；房间不存在 → **404** `{"error":"no_room"}`。此后对该房间的请求与未知房间一致。
  - relay 只在日志中记录 `room_id` 前 8 个字符与时间，不记录内容。admin 关房**不**进入配额计数。

---

## 11. 错误码与客户端行为

| 码 | `error` | 客户端 MUST |
|---|---|---|
| 400 | `bad_request` / `unknown_field` | 记录并丢弃该请求，不重试（`unknown_field` 是实现错误，上报诊断） |
| 401 | `auth` | 不立即重试；指数退避（≥ 30 s 起，上限 30 min）；连续 5 次后停止并提示"凭据无效"（修复 B5 的 4 秒死循环） |
| 401 | `stale_ts` | 用 `X-Pola-Server-Ts` 校正时钟偏移后**重试一次**；仍失败按 `auth` 处理并显示时间偏差提示（§5.3） |
| 403 | `revoked` | §6.4 清除本地组数据，停止一切同步 |
| 403 | `owner_required` / `admin_required` | UI 提示无权限 / 需要 relay 管理口令 |
| 403 | `denied` | 配对被拒绝，或窗口因 SAS 连续 3 次不符关闭 |
| 404 | — | 配对窗口未开 / 路由不存在 |
| 409 | `stale_epoch` | 取 `/mailbox`，应用后用新 epoch 重新加密重发一次 |
| 409 | `exists` / `conflict` | room/init 冲突、kick/epoch/mailbox 覆盖不全 |
| 409 | `owner_cannot_be_kicked` / `owner_cannot_leave` | 实现错误（UI 不应提供该操作）；owner 停用组走「解散此组」（§6.2） |
| 410 | `mailbox_expired` | 提示"离线过久，需要重新配对" |
| 413 | — | 不重试；客户端本应在 §4.7 预检拦截 |
| 415 / 421 | — | 不重试 |
| 422 | `e2ee_required` | 实现错误；上报诊断（不含内容） |
| 429 | `pair_quota` | 配对 UI 提示"尝试次数已用完，请在电脑上重新打开添加窗口"（`lan` 模式额外提示可改用扫码，§7.1） |
| 429 | `quota` | 按 `limit` 映射用户文案（§11.1），**MUST NOT 自动重试**（含排队重发、退避重发），该 clip 视为未发送，是否重发由用户手动决定；随后刷新 `/api/health` 的 `limits` 缓存（§4.7）。`Retry-After` 只用于文案中的"稍后"，不触发自动重发 |
| 429 / 503 | — | 遵守 `Retry-After`（`error ≠ quota` 的其他 429 / 503 适用） |
| — | 网络不可达 / DNS / TCP / TLS 失败 / 5xx（relay） | 进入 LAN 降级（§11.1），后台以指数退避（5 s 起，上限 5 min）探测 `/api/health`，恢复后自动回到 relay |

### 11.1 客户端 UX：配额提示、relay 配置与 LAN 降级（D8）

**提示规范**：所有提示非阻塞（不弹模态框，自动同步路径尤其如此）；同一 `limit` 的提示 60 s 内最多出现一次；任何提示都不得包含 clip 内容。

| 触发 | 用户文案（MUST，四端一致；`N` 为实际数值） | 备注 |
|---|---|---|
| 发送前预检：图片 > `effective_max(image)`（§4.7） | 「图片 {size}，超过中继上限 {limit}，未发送到其他设备」+ 「请在同一 Wi-Fi 下发送或自建中继」；按钮［压缩后发送］［仅发送给同一 Wi-Fi 的设备］（仅 LAN 对端可达时出现）［忽略］ | 压缩后若仍超限则再次提示，不循环压缩；LAN 路径可发送至 `MAX_RAW_BYTES` |
| 发送前预检：文本 > `effective_max(text)` | 「文本 {size}，超过中继上限 {limit}，未发送到其他设备」+ 「请在同一 Wi-Fi 下发送或自建中继」；按钮［仅发送给同一 Wi-Fi 的设备］（仅 LAN 对端可达时）［忽略］ | 不提供"压缩"，不截断 |
| `429 quota` `max_image_bytes` | 「请在同一 Wi-Fi 下发送或自建中继」 | 标题可补「图片超过中继大小上限」；预检本应已拦截（`limits` 缓存过期时才会走到此处） |
| `429 quota` `max_text_bytes` | 「文本超过中继大小上限，请在同一 Wi-Fi 下发送或自建中继」 | 同上 |
| `429 quota` `max_devices_per_room` | 「该中继每个组最多 {N} 台设备，无法再添加」 | 配对 UI（主机端）；N 取自缓存 `limits` |
| `429 quota` `max_clips_per_min` | 「发送过于频繁，已暂停同步，请稍后再试」 | 未发送的 clip 不排队；可显示 `Retry-After` 秒数 |
| `429 quota` `max_bytes_per_day` | 「今天的中继流量已用完，请在同一 Wi-Fi 下发送或自建中继；明天自动恢复」 | 同一 Wi-Fi 的 LAN 直连不受影响 |
| `429 quota` `rooms_per_ip_hour` | 「此网络创建组过于频繁，请稍后再试」 | 建组 UI；可显示 `Retry-After` |
| `429 quota` 且 `limit` 为未知值 | 「中继拒绝了本次发送（超出使用限制）」 | 前向兼容，不重试 |

**relay 地址与 LAN 降级**：

- **优先级**：配对 QR / invite URI / grant 中携带的 `relay`（§7.4、§8.1）> 用户在设置页保存的值 > 平台默认常量（§16.1）。组已建立后，该组的 relay 以 grant 为准；设置页改默认值不改写已有组的 relay。
- **默认空**：生效 relay 为空（默认常量 `""` 且无 grant、无用户设置）时，需要 relay 的入口（"跨网络同步"、"创建 relay 组"、扫码远程配对）MUST 显示「需要填写中继地址」并引导到设置页；纯 LAN 功能不受影响。
- **relay 不可达**（含首次连接失败、SSE 断开后重连失败、`/api/health` 超时）：客户端 MUST 自动继续只通过 LAN 直连 / owner hub 同步，并在状态栏 / 设置页显示「跨网络暂不可用」；MUST NOT 因此弹模态框或清除凭据。LAN 对端不可用时（如手机，§1.3）同步暂停，状态仍显示「跨网络暂不可用」。relay 恢复后（`/api/health` 成功 → 先应用邮箱 / epoch，§4.6-2）自动恢复，不需要用户操作。
- 区分：`401 auth` 显示「凭据无效」（§11 表），`429 quota` 显示上表文案，二者都**不是**"跨网络暂不可用"。
- 收到 SSE `revoked` `{"reason":"closed"}`（§10.5.3）：停止该组的 relay 同步，显示「中继已关闭此组，跨网络同步不可用」，保留本地组数据与 LAN 同步；用户可在设置页重新建房（`room/init`）。与 `kicked` / `left` 不同，不清除本地密钥（§6.4）。

---

## 12. 本地存储要求

- `group_secret`（仅当前 epoch）、`device_secret`、`owner_device_id`、名册与 `roster_rev`；owner 设备另存 `owner_secret` 与含全部成员 `device_secret` 的完整名册（§6.1，永不上传、不同步、不备份）：macOS/iOS **Keychain**（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`，不同步 iCloud，不进备份）；Windows **DPAPI CurrentUser**；Android **AndroidKeyStore** 中的 AES 包装密钥加密后存私有文件，并在 `dataExtractionRules` / `fullBackupContent` 中排除。若某端因签名/权限限制暂用 0600 文件，README MUST 如实写明。
- 旧 epoch 的组密钥在应用 rekey 后 MUST 立即删除（§3.3）。
- 时钟 `offset`、重放窗口、去重键不是秘密，可存普通偏好 / 内存。
- PinSync（§18）的记录（含墓碑、`rev` / `by`、隔离区）与常驻条目本体存放在同一处，保护级别 MUST 不低于各端现有的 Pinboard 加密库；`secret:true` 的记录 MUST NOT 进入明文偏好、日志、系统备份或搜索索引的明文部分。`peer_k`、digest 缓存、发送预算只在内存。`.pcvault` 的口令永不落盘（§18.13）。
- iOS App Group / 键盘扩展 MUST NOT 获得任何密钥。
- 退出组 / 被踢：上述条目全部删除。

---

## 13. 跨平台原语可用性（实现约束，已对照仓库目标版本）

| 原语 | Swift（macOS 14 / iOS 17，CryptoKit） | C# 5 / .NET Framework 4.8 | Android API 26（JCA） | Go 1.22 stdlib（relay） |
|---|---|---|---|---|
| CSPRNG | `SecRandomCopyBytes` | `RNGCryptoServiceProvider` | `SecureRandom` | `crypto/rand` |
| SHA-256 / HMAC | `SHA256` / `HMAC<SHA256>` | `SHA256Cng` / `HMACSHA256` | `MessageDigest` / `Mac("HmacSHA256")` | `crypto/sha256` / `crypto/hmac` |
| 常量时间比较 | 手写 XOR 累加 | 手写（4.8 无 `CryptographicOperations`） | `MessageDigest.isEqual` | `hmac.Equal` |
| HKDF-SHA256 | `HKDF<SHA256>` 或手写 | **手写**（~20 行，基于 `HMACSHA256`） | **手写** | **手写**（`crypto/hkdf` 需 Go 1.24；relay `go.mod` 为 1.22。`cmd/v3vec` 手写并用 RFC 5869 A.1 自检） |
| AES-256-GCM + AAD | `AES.GCM.seal(_:using:nonce:authenticating:)` | **bcrypt.dll P/Invoke**：沿用 `windows/src/RelayCrypto.cs` 已有的 `BCRYPT_CHAIN_MODE_GCM` + `BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO`，新增填充 `pbAuthData/cbAuthData`（4.8 无 `AesGcm` 类） | `Cipher("AES/GCM/NoPadding")` + `GCMParameterSpec(128, nonce)` + `updateAAD()` | `crypto/cipher.NewGCM`（relay 不需要） |
| 大端整数 / 二进制分帧 | `withUnsafeBytes` / `Data` 拼接 | `BitConverter` + 手动字节序翻转（`IsLittleEndian`） | `ByteBuffer`（默认大端） | `encoding/binary.BigEndian` |
| P-256 ECDH | `P256.KeyAgreement`；公钥 `x963Representation`（65 B）；`sharedSecretFromKeyAgreement` 后 `withUnsafeBytes` 取 32 B `Z`，再 `SHA256` | `ECDiffieHellmanCng(256)`；`KeyDerivationFunction = Hash`，`HashAlgorithm = CngAlgorithm.Sha256`，`SecretPrepend/Append = null` → `DeriveKeyMaterial()` 直接得到 `dh = SHA-256(Z)`。公钥导入：`ECDiffieHellmanCngPublicKey.FromByteArray(blob, CngKeyBlobFormat.EccPublicBlob)`，`blob = "ECK1"`（magic `0x314B4345` LE）‖ `cbKey=32`（u32 LE）‖ X ‖ Y；导出时 `PublicKey.ToByteArray()` 去掉 8 字节头并前置 `0x04` | `KeyPairGenerator("EC")` + `ECGenParameterSpec("secp256r1")`；`KeyAgreement("ECDH").generateSecret()` = 32 B `Z`，再 SHA-256。公钥：`ECPublicKey.getW()` 的 X/Y `BigInteger` 去符号字节并左补零到 32 B；导入用 `ECPublicKeySpec(new ECPoint(x,y), params)`，**导入前手动校验点在曲线上**（`y² ≡ x³ − 3x + b (mod p)`，且 x,y < p） | `crypto/ecdh.P256()`（relay 不需要，仅向量生成器） |
| u64 SAS | `UInt64(bigEndian:)` | 手动字节序 + `ulong % 1000000` | `ByteBuffer.getLong()` 后 `Long.remainderUnsigned(v, 1000000)`（**有符号 long，必须用无符号取模**） | `binary.BigEndian.Uint64` |

C# 5 约束：不用 `$""`、`?.`、`nameof`、expression-bodied members；全部 P/Invoke 结构体显式 `StructLayout`。

---

## 14. 测试向量

所有值由 `relay/cmd/v3vec/main.go`（Go stdlib，HKDF 手写并通过 RFC 5869 A.1 自检）按本文正文生成；`go run ./cmd/v3vec -check ../PROTOCOL_V3.md` 重算并逐项比对本节每一行。四端与 relay MUST 在单元测试中逐项比对（建议落为 `spec/v3/vectors.json`，四端测试共同读取）。下表中以 `"…"` 包围的值是 JSON 字符串转义表示（`\n` = 0x0A），其余为精确字节/文本。

### 14.1 输入

| 名称 | 值 |
|---|---|
| `room_id` | `00112233445566778899aabbccddeeff` |
| `device_id`（成员，joiner） | `a0a1a2a3a4a5a6a7a8a9aaabacadaeaf` |
| owner `device_id` | `c0c1c2c3c4c5c6c7c8c9cacbcccdcecf` |
| `group_secret_1` | 字节 `00 01 02 … 1f` |
| `owner_secret` | 字节 `20 21 … 3f` |
| `device_secret` | 字节 `40 41 … 5f` |
| `group_secret_2` | 字节 `60 61 … 7f` |
| 第三台设备 `device_id`（X5 名册；N1 kick 自检中作为被踢设备，其 `device_secret` = 字节 `d0 … ef`） | `d0d1d2d3d4d5d6d7d8d9dadbdcdddedf` |
| `ts` | `1764057600` |

### 14.2 K：密钥派生（hex；HKDF 标签与 rc1 相同，值不变；K7 在 rc3 作废）

| # | 输出 | 值 |
|---|---|---|
| K1 | `PRK_g` | `cc37ab72b2ba5af2d3a971ef4ec17da33f14bfe2bc8cb6f53aa78ff3f9e1d400` |
| K2 | `content_key_1` | `d7205a81b1990043b51e7e26cdf20d41a5f1469c5628675a77e0c7b433e47e67` |
| K3 | `group_mac_key_1` | `7ea1be97f27708429f9b22629957db91901063c6607703cde65f47af7895e57a` |
| K4 | `PRK_o` | `f6865a4c5224e8897dac8c4feb0a01ffd21804dd2156b2c4ac568570b39a1e4b` |
| K5 | `owner_auth_relay` | `5f54a86b039c612c6ae6439c9cf1fd27cfbdff39524eeec460dd9e7cecdbdf72` |
| K6 | `owner_auth_lan` | `bde6069830e88709ec8fb30fe2efd8a9a85da12a2eec0dadd28f7accafce77e1` |
| K7 | ~~`registry_key`~~ | rc3 作废（N1，单 owner 不再有 owner 间名册同步）；编号不复用，实现 MUST NOT 派生该标签 |
| K8 | `PRK_d` | `3c7e1631f30c04649682872a6ec9f410ea51f3681af36d6df2c35f3dcf1516b3` |
| K9 | `relay_auth_key` | `f55bd25d71f85151a29802b66c8e891307e20b031927ee471ce3991135ecc899` |
| K10 | `lan_auth_key` | `f59aa1c95d1bda3409dc1c74bc76b4f0434b77e39068c87dbbec56d4b38500fa` |
| K11 | `wrap_key` | `ddc3a29c52b8495042216aa36e74e0a23aeb46c5fbdb5ecb7d53ed0f9e421f3f` |
| K12 | `device_secret_hash`（b64u） | `yipP5yf6rs8W7NEwqG4IhcVUDAU3U0BEUHHAZXVV_UI` |
| K13 | `content_key_2`（用 `group_secret_2`，epoch 2） | `c757d81b86a84764a03300f021cef07a83e2752d8f6e640f22b5954ccac70de0` |

### 14.3 E：信封（11 行 AAD、无 `dedup_tag`、内层二进制分帧）

text（`seq=42`，广播，非 ephemeral）：

| # | 项 | 值 |
|---|---|---|
| E1 | `instance_id`（字节 `b0…b7`） | `sLGys7S1trc` |
| E2 | AAD | `"POLA3-AAD\n00112233445566778899aabbccddeeff\n1\na0a1a2a3a4a5a6a7a8a9aaabacadaeaf\nsLGys7S1trc\n42\n1764057600\ntext\n0\n0\n"` |
| E3 | `SHA-256(AAD)` | `2550e8cbf1a855e6860f1adec343938b8c22c0417ce9ce182fa33edba6facb6f` |
| E4 | 内层 `header_json`（精确字节；`raw_bytes` = `hello polaclip`） | `{"v":3,"kind":"text","len":14,"sha256":"STwnmx15lT4hweFiNAsbIgcQpIB5N0cAHAMH57n50Cw"}` |
| E5 | 完整 `inner` = `u32be(85) ‖ header ‖ raw`（hex，无填充） | `000000557b2276223a332c226b696e64223a2274657874222c226c656e223a31342c22736861323536223a225354776e6d7831356c543468776546694e41736249676351704942354e30634148414d4835376e35304377227d68656c6c6f20706f6c61636c6970` |
| E6 | `nonce`（字节 `00…0b`） | `AAECAwQFBgcICQoL` |
| E7 | `ciphertext` | `hgVHAOiOYxIA1NgotGB3tfybKzZT-qUgr_yG734uzvXkG_u8HD0o1ygEG8g9AWGBkj9msPpVeOp56AGJH-AqSf9mL3OeUnX0ftMp6aKAysPnpg7dAn9hblvzpeZJgdi1XKN_U_FQ_ymRm9MwWkFpgWnul6eFUis` |
| E8 | 完整信封 JSON（精确字节，用于 R1 的 body hash） | `{"v":3,"kind":"e2ee","alg":"A256GCM","room_id":"00112233445566778899aabbccddeeff","key_epoch":1,"sender_device_id":"a0a1a2a3a4a5a6a7a8a9aaabacadaeaf","instance_id":"sLGys7S1trc","seq":42,"ts":1764057600,"meta_kind":"text","ephemeral":false,"ttl_seconds":0,"target_device_id":"","nonce":"AAECAwQFBgcICQoL","ciphertext":"hgVHAOiOYxIA1NgotGB3tfybKzZT-qUgr_yG734uzvXkG_u8HD0o1ygEG8g9AWGBkj9msPpVeOp56AGJH-AqSf9mL3OeUnX0ftMp6aKAysPnpg7dAn9hblvzpeZJgdi1XKN_U_FQ_ymRm9MwWkFpgWnul6eFUis"}` |

OTP（`seq=43`，外层 `meta_kind:"text"` + `ephemeral:true` + `ttl_seconds:60`，内层 `kind:"otp"`，`raw_bytes` = `482916`）：

| # | 项 | 值 |
|---|---|---|
| E9 | AAD | `"POLA3-AAD\n00112233445566778899aabbccddeeff\n1\na0a1a2a3a4a5a6a7a8a9aaabacadaeaf\nsLGys7S1trc\n43\n1764057600\ntext\n1\n60\n"` |
| E10 | 内层 `header_json` | `{"v":3,"kind":"otp","len":6,"sha256":"Ggd0s26iiF-Q5BbI5TvkC_1zG7IRGMC0Pegp4mejyrs"}` |
| E11 | `nonce`（字节 `40…4b`） | `QEFCQ0RFRkdISUpL` |
| E12 | `ciphertext` | `QPb9nZbWpI1gh4-OT9l1bSGeOkjgAoj9VBUjWc2keuC0-ZkGTV_lbI-YohxUErhZ3Uchxx6ON2bS5FSeskGDWbD0mU95p_PyFhutXrqFfM4I0CJBD5mcWGQZVz0LNvxCHWE2M0dfkwJXkZx2Rg` |

image（`seq=44`，`meta_kind:"image"`，定向到 owner `c0…cf`，`raw_bytes` = hex `89504e470d0a1a0a0000000d49484452`，16 字节）：

| # | 项 | 值 |
|---|---|---|
| E13 | AAD | `"POLA3-AAD\n00112233445566778899aabbccddeeff\n1\na0a1a2a3a4a5a6a7a8a9aaabacadaeaf\nsLGys7S1trc\n44\n1764057600\nimage\n0\n0\nc0c1c2c3c4c5c6c7c8c9cacbcccdcecf"` |
| E14 | 内层 `header_json` | `{"v":3,"kind":"image","mime":"image/png","len":16,"sha256":"AqPimPFTP2JVjFjkxw7cq5r1pQ1i2SX9U5CUICD7D7g"}` |
| E15 | 完整 `inner`（hex；`len(ciphertext) = len(inner) + 16`，无内层 base64） | `000000697b2276223a332c226b696e64223a22696d616765222c226d696d65223a22696d6167652f706e67222c226c656e223a31362c22736861323536223a22417150696d50465450324a566a466a6b787737637135723170513169325358395535435549434437443767227d89504e470d0a1a0a0000000d49484452` |
| E16 | `nonce`（字节 `50…5b`） | `UFFSU1RVVldYWVpb` |
| E17 | `ciphertext` | `WKnzDUtF9ZfhqTZ0JC0-2G1zkfELVjp_lJBSzyXho9JEW2PDjcQBGvf2GNGX9RV2HtT50KGiPAYVflVWpcq2iqQZELzUrMqSi5EV8o3a4nZOD1e-sbIqxNucgbe2tW4f30AJRhhkDhu3W4_dhPspYZRogfchSM1HhvXM8tttZMK9qytzqQDK7Vx1rPUF` |

篡改与负向（对 E7，均 MUST 认证失败 / 被丢弃；`v3vec` 逐项自检）：

| # | 改动 | 期望 |
|---|---|---|
| T1 | AAD 中 `ephemeral` 改为 `1` | GCM 认证失败 |
| T2 | AAD 中 `room_id` 改为 `ffeeddccbbaa99887766554433221100` | GCM 认证失败 |
| T3 | AAD 中 `meta_kind` 改为 `image` | GCM 认证失败 |
| T4 | AAD 中 `target_device_id` 改为 `c0c1…cf`（广播 → 定向） | GCM 认证失败 |
| T5 | AAD 中 `seq` 改为 `43` | GCM 认证失败 |
| T6 | AAD 中 `key_epoch` 改为 `2`（密钥仍为 K2） | GCM 认证失败 |
| T7 | `ciphertext` 首字节翻转 1 bit | GCM 认证失败 |
| T8 | 用 `content_key_2`（K13）解密 epoch-1 密文 | GCM 认证失败 |
| T9 | E5 后追加 0x00 填充至 256 字节 | 接收端 MUST 接受，`raw_bytes` 不变 |
| T10 | T9 的最后一个填充字节改为 0x01 | 接收端 MUST 丢弃 |
| T11 | E10 内层（`otp`）配外层 `ephemeral=false` | 接收端 MUST 丢弃（§4.3 内外一致性） |

大小上限（§4.7）：

| # | 项 | 值 |
|---|---|---|
| L1 | `MAX_RAW_BYTES` | `12574720` |
| L2 | 最坏情况信封 body 字节数（`raw=L1`、header 4096 B、`key_epoch=4294967295`、`seq=9007199254740991`、`ts=9999999999`、`ttl=3600`、定向；≤ 16,777,216） | `16772162` |
| L3 | L2 中 `ciphertext` 的 b64u 字符数（`b64u_len(4 + 4096 + L1 + 16)`；余量 = 16,777,216 − L2 = 5,054 字节） | `16771782` |
| L4 | `ENVELOPE_OVERHEAD`（§4.7：长度前缀 4 + `MAX_HEADER` + GCM tag 16） | `4116` |
| L5 | `public` 档位 relay 侧 `image` 密文上限（b64u 解码后字节，`max_image_bytes` + L4） | `5246996` |
| L6 | `public` 档位 relay 侧 `text` / `otp` 密文上限（`max_text_bytes` + L4） | `266260` |
| L7 | 超限响应 body（HTTP 429，精确字节，§10.5.2） | `{"error":"quota","limit":"max_image_bytes"}` |

档位自检（`v3vec`）：`private` 档位 `max_text_bytes` = `max_image_bytes` = L1、`-rooms` 默认 `token`；`public` 档位六项默认值与 §10.5.1 一致、`-rooms` 默认 `open`；header 4096 B 时 `raw = max_image_bytes` 恰好通过 L5、`raw = max_image_bytes + 1` 被拒。

### 14.4 R：请求签名（`ts=1764057600`，`nonce` = 字节 `00…0f` = `AAECAwQFBgcICQoLDA0ODw`）

| # | 项 | 值 |
|---|---|---|
| R1 | `SHA-256(E8)` | `46bd7992816e9b02b5ba9652c47132680124c17ef7d7eee04362529fa0d9d946` |
| R2 | `canonical_req`（POST relay clip） | `"POLA3-REQ\nPOST\n/r/00112233445566778899aabbccddeeff/api/clip\n\na0a1a2a3a4a5a6a7a8a9aaabacadaeaf\n1764057600\nAAECAwQFBgcICQoLDA0ODw\n46bd7992816e9b02b5ba9652c47132680124c17ef7d7eee04362529fa0d9d946"` |
| R3 | `X-Pola-Sig`（K9） | `oilAQS6gmEya-j4GVtSVaXzYv3_FHd43iL-HlLLpOGI` |
| R4 | `X-Pola-Owner-Sig`（K5，第一行 `POLA3-OWNER`） | `2vFz_-sxuwOdE0sktZRx2js-NwWBlmeCulN6IZ9xhGk` |
| R5 | `canonical_req`（GET events，`raw_query=meta=1&since=AAECAwQF:7`，空 body） | `"POLA3-REQ\nGET\n/r/00112233445566778899aabbccddeeff/api/events\nmeta=1&since=AAECAwQF:7\na0a1a2a3a4a5a6a7a8a9aaabacadaeaf\n1764057600\nAAECAwQFBgcICQoLDA0ODw\ne3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"` |
| R6 | R5 的 `X-Pola-Sig`（K9） | `snXEnxT3_y2dSRbDqaQTUcDKR9mZ5aDvLVhpfCs3p_Q` |
| R7 | LAN 直连 `grp` 签名：path `/api/clip`，body E8，key K3 | `-YspHdB-Lv_oknLNM0dK1QBVW3nrzz1fWShquB3gkIg` |
| R8 | 反向代理前缀部署时的完整请求 URL（base = `https://relay.example.com/polaclip`） | `https://relay.example.com/polaclip/r/00112233445566778899aabbccddeeff/api/clip` |
| R9 | R8 的签名 `path`（剥去 base 前缀；签名 = R3 不变） | `/r/00112233445566778899aabbccddeeff/api/clip` |
| R10 | `room/init` body（精确字节；`owner_auth` = b64u(K5)，`relay_auth_key` = b64u(K9)） | `{"owner_auth":"X1SoawOcYSxq5kOcnPH9J8-9_zlSTu7EYN2efOzb33I","device":{"device_id":"a0a1a2a3a4a5a6a7a8a9aaabacadaeaf","relay_auth_key":"9VvSXXH4UVGimAK2bI6JEwfiCwMZJ-5HHOOZETXsyJk"},"epoch":1}` |
| R11 | R10 的 `X-Pola-Sig`（K9，path `/r/00112233445566778899aabbccddeeff/api/room/init`） | `83DP071kDF3KE3oKwd2IeDx-VyJ0ZSWVRemLkveiOR8` |
| R12 | 管理 token（字节 `e0…ff`，b64u，即 `-admin-token-file` 内容） | `4OHi4-Tl5ufo6err7O3u7_Dx8vP09fb3-Pn6-_z9_v8` |
| R13 | R10 的 `X-Pola-Admin-Sig`（key = R12 的 32 字节，第一行 `POLA3-ADMIN`） | `iAnv5ykuul-9ZyspPTy3URkMoVhc1OdRxNqevFhzPAc` |

### 14.5 X：邮箱与 LAN

| # | 项 | 值 |
|---|---|---|
| X1 | rekey 邮箱 AAD（接收方 = 成员，`key_epoch=2`，`roster_rev=2`） | `"POLA3-MBOX\nrekey\n00112233445566778899aabbccddeeff\na0a1a2a3a4a5a6a7a8a9aaabacadaeaf\n2\n2"` |
| X2 | rekey 明文（精确字节） | `{"v":3,"kind":"rekey","key_epoch":2,"roster_rev":2,"group_secret":"YGFiY2RlZmdoaWprbG1ub3BxcnN0dXZ3eHl6e3x9fn8","roster":[{"device_id":"c0c1c2c3c4c5c6c7c8c9cacbcccdcecf","name":"Owner Mac","platform":"macos","role":"owner"},{"device_id":"a0a1a2a3a4a5a6a7a8a9aaabacadaeaf","name":"Test Pixel","platform":"android","role":"member"}],"issued_by":"c0c1c2c3c4c5c6c7c8c9cacbcccdcecf","ts":1764057600}` |
| X3 | rekey `ciphertext`（K11，nonce 字节 `10…1b`） | `AJc2onaLg81HEv7QK9xIdd5UO-TRj67AM6RHPobMhsNCwpOnA9sWVyV6b2YNCUgeZfgdSoGbB8bRvpIsD2jZ-9DP3RJz2EaMZ26ShNz0BiFMuSH80QhG9nvf3tyt58KYFVSFopAqSvVaiPe75LQL446USvH0vZKaoA9dCGRJhquXS_WSHRm-uF1ROyxa8kUp3fV2LDY2holEgsY7N8cDMTbzijqr9z5mnGTlJtDOsOaFqzu-niUTxUOgMRqgpTUrflMiuE0u3EfC8lXIN7-hQ1wWG7t8tLAjGwlKkYutIXLFZyT7gx9rjClF8Ro3HLT7fhmeMduZbnrMmPZuH7opac1UfRx2iZEZfC1KnI5QUiw3UfXZWS281rW4pS8-5H-Hi0WUWnw_14CCF-4sDUzm-s-UaXknawHCaSRGwdvWZtxfjazsN7vpOu4GWt9zOIryUiTShBS8pDzUu7-1C64UOZUEL3TfkpMZeUiOpmW2HR6Y-pjmpi_6uiVF-iEzckmYypNY4Nl0MWH9R24cMhi8DVA_Enm9Ng6HB98` |
| X4 | roster 邮箱 AAD（`key_epoch=1`，`roster_rev=3`，第三台设备 `d0…df` 入组后发给成员 `a0…af` 的名册变更，§6.3-4；单 owner，无角色变更） | `"POLA3-MBOX\nroster\n00112233445566778899aabbccddeeff\na0a1a2a3a4a5a6a7a8a9aaabacadaeaf\n1\n3"` |
| X5 | roster 明文（精确字节） | `{"v":3,"kind":"roster","key_epoch":1,"roster_rev":3,"roster":[{"device_id":"c0c1c2c3c4c5c6c7c8c9cacbcccdcecf","name":"Owner Mac","platform":"macos","role":"owner"},{"device_id":"a0a1a2a3a4a5a6a7a8a9aaabacadaeaf","name":"Test Pixel","platform":"android","role":"member"},{"device_id":"d0d1d2d3d4d5d6d7d8d9dadbdcdddedf","name":"Office PC","platform":"windows","role":"member"}],"issued_by":"c0c1c2c3c4c5c6c7c8c9cacbcccdcecf","ts":1764057600}` |
| X6 | roster `ciphertext`（K11，nonce 字节 `18…23`） | `bgiX0JGmiOgU7RrgmDC_Vr6Rf8fQ9k4kuDCIxtmPUy9roH6APK73dtGCVdLBbtvNb7zCYFLLnwS0iDYdc7bJ9BBS5KGp08KoWEtjwNavYggRcXl60112uwnTRaYaw2MUkFuXGmmP2YRVls6qF44YKHsFYG081AgD657bC9IXYGOm_payKQnyGEWjN_jnrgiPw4HbKRKCYA-RusfSEiaqKDeFg5DlH7j4BnZF28cPSfA2lzOyY47i0Mb-QJmr9Pu2A8RfqnD8L_lxg-JyV2kTpCiZHWLujC-uzcDanCI1yJsjBiKD_esjJj2c-wyHPJDn7e_aWSK-QcUr2vK6yZyWqHvlge6HVY6wlYILyQ2nDGfHB_846d6KrDJnhlHexwWplrJSmzRYw0pMuK1Kch04D6Mp1UL1YBQ0qtt3aJMO_cLH_fj4fezLiTHP9I47dHfYpJU4fDLpuU-oLBhzMCPW0KVidHoCKqqdEziIL89-y9dcQAAMysDbaPlAUOdIMeCH1kQvw934oRiLBi-LOVERhhp7_eJJ0L5JQVTfxZ1zXbf0NZ-_EHTVPeO3mOXz8fzcKLS6XYRFWIlWcPhVxllLH2HsABQj5EM` |
| X7 | mDNS `rt` 的 day = `floor(1764057600/86400)` | `20417` |
| X8 | mDNS `rt` | `IpZ2Uvy8E0k` |
| X9 | LAN hello `n`（字节 `30…3f`，b64u；proof 中使用此 ASCII 串） | `MDEyMzQ1Njc4OTo7PD0-Pw` |
| X10 | LAN hello `proof`（K3） | `LM1c6_D8dg_11gGEEXlHw7bGD9bLiedQ1jbAswi5iyo` |
| X11 | `lan_hint`（`http://192.168.1.20:8766`，nonce 字节 `20…2b`，epoch 1） | `ICEiIyQlJicoKSor.wH2gFHAaBabkj8hcWJNF9oJakbLR22KgZbzMIAUfqc0D7uN9MxNvmA` |

邮箱负向（`v3vec` 自检）：X3 用 AAD `kind=roster` 或 `roster_rev=1` 解密 MUST 失败；用 K3 解密 MUST 失败。`lan_hint` 用 owner `device_id` 构造 AAD 解密 MUST 失败。

单 owner 自检（N1，`v3vec`）：X2 / X5 明文不含 `owner_secret` / `registry`；名册中 `role:"owner"` 恰好一条且等于 `issued_by`，其余为 `member`。kick 场景：被踢设备（`d0…df`，`device_secret` 字节 `d0…ef`）的 `wrap_key` 无论配哪种 AAD 都解不开发给剩余成员的 X3；剩余成员解出的 `group_secret_2` 派生结果恰为 K13，且 ≠ K2。

### 14.6 P：配对（`name="Test Pixel"`，`platform="android"`）

公共部分：

| # | 项 | 值 |
|---|---|---|
| P1 | `eJ` 私钥标量 = `SHA-256("polaclip-v3-test-eJ")` | `872451517e1fbca270bf46fb5d538b68426923dccc49d4ac8229985e8b9f4686` |
| P2 | `eH` 私钥标量 = `SHA-256("polaclip-v3-test-eH")` | `f926f60dacf4ef22139fed3a4a16fda87d6e333c8d0c70b5aaa0ec451c92a68d` |
| P3 | `EJ`（65 B 未压缩，b64u） | `BDfkteKwhyycCj0svLd_2X6oiY-U78HN-lQVCLHqQH2sBQe347tIHWStWB_UhvNyHse8ufyLA9CXfg0x9RqrIjU` |
| P4 | `EH` | `BFhpCmhhPxeHF3JIACksvj2toPFi8wPRAeoD6fbkbRbbQ7iFuQBwaCX3LdTRnGwPFJ9kxLjr1zfmvJnyWdPrDC8` |
| P5 | `Z`（hex） | `779837c145aa30c77ec3c2be112d09ced18c2cca6d8ee615b06a10c2975a917b` |
| P6 | `dh = SHA-256(Z)`（**.NET `DeriveKeyMaterial` 必须直接得到此值**） | `a40251e79f3153e3e4ce24cb091a07c062d990ba1514c0054d5e51b35d306557` |
| P7 | `nJ`（字节 `70…7f`） | `cHFyc3R1dnd4eXp7fH1-fw` |
| P8 | `nH`（字节 `80…8f`） | `gIGCg4SFhoeIiYqLjI2Ojw` |
| P9 | `session_id`（字节 `90…9f`） | `kJGSk5SVlpeYmZqbnJ2enw` |
| P10 | `commit` | `mwfJMUMc07QEMXlx_Ch_120BdzXZ9k5ZeTVwqhM-vyg` |

LAN 模式（`mode="lan"`，`S = ""`）：

| # | 项 | 值 |
|---|---|---|
| P11 | `TH`（hex） | `909fe53c369d5338816edd47c657a78daab9902126f3b054f4d7cc73b9cef9e1` |
| P12 | `k_seal` | `c9823ce3ea530b80d8b219bbb8762ccfc67a3c518b78b8f921ef6935d6bb5578` |
| P13 | `k_confirm` | `c4d0c56c602342bc4043a054f36f1298653fe975f3202109aaf4bf939c58f436` |
| P14 | `proof_J` | `0kXsV6z8pBvlAfzfSjWmgHnedwwr0jJgu35xhhZRkxI` |
| P15 | `proof_H` | `SrrTUIMXhNXB2sNTqzglsc6kv45V5z8WmsO8F5Nt3fw` |
| P16 | SAS（6 位） | `806394` |
| P17 | grant：明文 `{"v":3,"room_id":"00112233445566778899aabbccddeeff"}`，key P12，nonce 字节 `a0…ab`，AAD = `"POLA3-GRANT" ‖ TH(raw 32 B)` | `PaKL062BzSscjfPiBHG-hGVxi3wt1YTsuYpzSmPG3bqQGovzdl3HcZ1M1rzyAlg1wt0qYf7Rb_hN-VTn-xnGjvSZJ8Q` |

扫码/链接模式（`mode="invite"`，`S = invite_token`）：

| # | 项 | 值 |
|---|---|---|
| P18 | `invite_token`（字节 `c0…df`，b64u） | `wMHCw8TFxsfIycrLzM3Oz9DR0tPU1dbX2Nna29zd3t8` |
| P19 | `TH`（hex） | `09f3fe492a2700dc414b75d8933d855e39fef48eb414bcd3fc2b2ba4342ea141` |
| P20 | `k_seal` | `33d57ff0ea220aeb37c636e1c97111291769ff56c519a0538fa4fec755d55a24` |
| P21 | `k_confirm` | `8ea6a68430e778b0d868b08bc569af20de80f5ebba8ae84e6e2eed51d623ab24` |
| P22 | `proof_J` | `2BM1xm7XIqzZOlJxMuNLkdq46lbPoqYHPIen8labx0I` |
| P23 | `proof_H` | `unPzYgKrJnC1hLGbYMp-CJVJcWqGZ6AZHNhwrrG_80U` |
| P24 | SAS（6 位） | `628114` |
| P25 | 负向：`invite_token` 末字节 ^0x01 时的 `proof_J`（H MUST 拒绝；该会话的 SAS 仍 = P24） | `Lf16QtSeDgPD04aQ7njWqP48vhMW38xCCdwfleRdx5c` |
| P26 | `slot_token = HMAC(invite_token, "POLA3-SLOT-TOKEN")` | `ZGCjFp8jmQpj50Yow1lIudve5IvNqzriswNEJ7TqTf0` |
| P27 | `SHA-256(slot_token)`（b64u，即 `slot_token_hash`） | `Oxv-j6BRBhXEcA9e60Z9LXYioFELX7Sx7RXn_nNUB2c` |

配对窗口自检（N2 / N3，`v3vec` 按 §7.1 / §7.3 建模）：`invite` commit 缺 / 错 slot token → 404 且不计配额；`lan` commit 带 slot token → 400；`lan` 第 4 次 → 429 后 `invite` 仍可 commit；`invite` 第 4 次 → 429；存在已验证 `invite` 会话时候选集只含 `invite`；前 2 次 SAS 不符窗口保持、第 3 次匹配成功并关窗；未验证会话不进候选集；第 3 次不符关窗、之后 commit 404；同时匹配 ≥ 2 个会话关窗且不放行；界 = 3 × 3 / 10⁶ = 9 × 10⁻⁶。

注：`proof_J/H` 的消息是 ASCII 标签直接拼接 32 字节原始 `TH`（不是 hex）；`TH` 的输入中 `name/platform/mode` 为 UTF-8 原始字节，各自 `LP()`；LAN 模式 IKM = `dh`（32 B，`S` 为空）。SAS = `u64be(HKDF-Expand(HKDF-Extract(TH, dh), "polaclip/v3/pair/sas6", 8)) mod 1000000`，左补零到 6 位。

### 14.7 互操作套件（实现阶段交付，不在本文范围）

1. 向量单测：四端 + relay 全部通过 §14.2–14.6（含 T1–T11）。
2. relay 行为测试：非 `e2ee` → 422；`meta_kind` 为 `otp` / `roster` → 400；未知顶层字段（如 `dedup_tag`）→ 400；`?token=` / Bearer → 401；kick 后旧凭据 403、旧 epoch → 409；被踢设备 SSE 收到 `revoked` 并断开；重启后注册表、撤销列表与邮箱仍有效、history 为空；`-rooms=token` 下缺 admin 签名 403；未有第二设备入组的房间 24 h 后回收；`-base-path` 部署下 R3 仍验证通过；`/api/devices/role`、`/api/owner/rotate`、`/api/registry` → 404，kick / leave owner → 409；无参数启动 = `private` + `-rooms=token`；`--profile public` 下 `/api/health` 的 `limits` 与 §10.5.1 一致、第 6 个建房请求 429 `rooms_per_ip_hour`、第 7 台设备 enroll 429 `max_devices_per_room`、超 L5 的图片 429 `max_image_bytes`（body = L7）、第 61 条 clip 429 `max_clips_per_min`、TTL 过期条目不可再取；admin 关房仅 loopback 可达。
3. 端到端：任两端经 relay 互发 text / image（含接近 `MAX_RAW_BYTES` 的图片）/ otp / 定向；LAN 直连 + relay 双路到达只入库一次；相同内容连发只入库一次（接收端去重）；超限图片触发预检提示；离线设备经历 kick 后上线先应用 rekey，旧 epoch history 被丢弃；时钟偏差 > 300 s 出现可见提示。
4. 配对：窗口关闭 404；每模式第 4 个 commit 429；放弃的 commit 计入配额；`lan` 配额耗尽后扫码仍可配对；LAN hub 上 `invite` 缺 slot token 404；SAS 输错 1–2 次窗口保持、第 3 次关窗；两个并发会话时输入其中一个的 SAS 只放行该会话；invite 模式错 token 的 `proof_J` 被拒；同一窗口第二次成功不可能；grant 中含 `owner_secret` / `role` 被拒。
5. 客户端档位 UX：`public` relay 下 6 MB 图片在发送前被拦截且无网络请求、提示含「请在同一 Wi-Fi 下发送或自建中继」；`429 quota` 不自动重发；默认 relay 常量为空时显示「需要填写中继地址」；relay 不可达时 LAN 同步继续并显示「跨网络暂不可用」。

### 14.8 PinSync 向量（单独的文件）

PinSync v2（§18）的向量不在本节的表格里，而在独立文件 **`spec/pin-sync-vectors.json`**（digest、LWW 合并、未来时钟护栏、孤儿归属、跨 scope 移动、去重、墓碑裁剪、批量删除闸、线上承载、`.pcvault`），由 `relay/internal/pinsync` 生成并校验，清单与一致性要求见 §18.14。`cmd/v3vec` 与 `spec/v3/vectors.json`（87 项）不受影响。四端 MUST 同时通过两份向量。

---

## 15. 迁移与上线（clean slate）

PolaClip 尚未开源、仓库无 remote，因此 **v3 一次性切换，不保留任何 v1/v2/rc1 兼容路径**：

1. **冻结 v2 扩展**：当前进行中的 v2.1-e2ee 工作（`Sources/PolaClip/RelayCrypto.swift`、`windows/src/RelayCrypto.cs`：`polaclip://e2ee?…&auth=…&key=…`、无 AAD、标准 base64、`room_auth` bearer、明文 `sha256(room_id + ":" + 明文)` 去重 hash）视为过渡原型，按本文改造或替换，不进入公开版本。
2. **顺序**：
   1. 向量文件 + Go 参考实现（`cmd/v3vec` → `spec/v3/vectors.json`；relay 侧的 HMAC 验证与注册表）；
   2. `polaclip-relay` v3（新 health `protocol:3`；`--profile private|public` 与 §10.5 配额；单 owner 注册表；部署时清空旧房间）；
   3. macOS（owner、LAN hub、直连 inbox、配对 UI）；
   4. Windows；
   5. Android；
   6. iOS。
   每端 MUST 先通过 §14 全部向量，再接入互操作套件。
3. **客户端升级行为**：检测到旧格式配置（v2 token 文件、`polaclip://pair`、`polaclip://e2ee`）→ 删除旧 token/key 文件，提示"PolaClip 已升级为端到端加密，请重新配对"。连接到 `health.protocol ≠ 3` 的 hub/relay → 拒绝并提示升级。
4. **删除**：hub 内嵌网页、`?token=`、`X-Token`、Bearer、明文 `text/image/otp` 分支、按名称 kick、自报 owner、`/api/pair/exchange`（v2 PIN 换 token）、`pinGraceAfterUse`、配对 PIN 及其 UI、内置默认 relay 域名。
5. **文档**：README / 落地页的"E2EE blind relay""断开即需重新配对""独立 Keychain"等表述只在对应实现与互操作测试通过后再写回。文档中的 relay 示例一律 `https://relay.example.com`。
6. **公开发布门槛**：四端 + relay 互操作套件全绿，且 Falbe 对实现做一次独立复审。

---

## 16. 与当前代码的落点对照

| 当前代码 | v3 处理 |
|---|---|
| relay `tokenFrom()`：Bearer / `X-Token` / `?token=` | 删除，改 §5 签名头 |
| relay `authRoom()`：首个 ≥16 字符 token 自动建房，只存 `SHA-256(token)` | 改为显式 `POST /r/{room}/api/room/init` + `-rooms=token\|open` + 持久化注册表（§10.1–10.2） |
| relay `parseClip()` 的 `text` / `image` / `otp` / 裸 body 分支；`reservedKeys` 剥离 | 删除明文分支 → 422；剥离改为严格 schema（未知字段 400） |
| relay `clip.hash = hashOf(...)` 明文 hash 去重；`duplicate:true` 响应 | 删除；内容去重移到接收端（§4.4） |
| relay `kick(rm, id, name)` 任何持 token 者可调、可按名称 | owner 双签名 + 仅 id + 原子 epoch 轮换 + rekey 邮箱（§6.4） |
| relay `handleEvents()` 从 query 取 `device` / `device_id` / `platform` / `lan_url` | 身份取自签名头；名称/平台只在邮箱名册；`lan_url` → 加密 `lan_hint` |
| relay `sanitizeLanURL` / `lanHostOK` | 规则移到客户端，在解密 `lan_hint` 后执行（§9.2） |
| relay 全部状态在内存、90 天回收 | 注册表 / 撤销列表 / 邮箱 `0600` 持久化；空房间 24 h 回收（§10.2） |
| macOS `RelayCrypto.swift:21`、Windows `RelayCrypto.cs:14`、两端设置页文案、测试断言中写死的生产 relay 域名 | 删除默认值，relay 默认空；示例改 `https://relay.example.com`（§9.1） |
| hub `isPublic` 中 `pairExchangePath` 常开；`handlePairExchange` 明文返回 `{hub, token}`；`pinLifetime=10min`、`pinGraceAfterUse=5min`；失败不换 PIN | §7 窗口制 + ECDH + commit 配额 + 6 位 SAS（无 PIN）；grant 加密 |
| hub `_ownerDeviceID` + `sub.isOwner` 由自报 `device_id` 判定 | 单 owner：由登记的 owner `device_id` + `owner_auth_lan` 验证 `X-Pola-Owner-Sig` 判定（§6.2） |
| hub `kickLocked` 只断流、`revokeAllAndRotateToken` 换全组 token | 每设备凭据撤销 + epoch 轮换 |
| hub `GET /` 内嵌网页 + `EventSource('api/events?token=…')` | 删除（D7） |
| hub `handlePostClip` 中 `mime` 来自请求并进入响应头 | 外层无 `mime`；`/raw` 固定 `application/json` |
| hub 未提交的 `directClipHandler`（直连 inbox） | 保留为 §9 直连 inbox，补 `grp` 签名、名册、重放检查与 `/api/lan/hello` |
| 各端内层 `{"kind":"image","data_base64":…}` | 改为 §4.3 二进制分帧 + §4.7 预检 |
| relay 无档位概念，`-rooms` 不存在 | `--profile private\|public`（默认 `private`）+ §10.5 配额、`/api/health` 的 `profile` / `limits`、admin 关房 |

### 16.1 默认 relay 地址常量（D8）

每个平台 MUST 恰好有**一个**默认 relay 常量，其余代码（设置页、配对、测试）只引用它；当前值一律为已确认的内置公共中继 `https://polaclip.evilsngx.ccwu.cc`（2026-11-25 用户确认）。

| 平台 | 常量位置（实现时新建 / 收敛到此处） | 当前值 |
|---|---|---|
| macOS | `Sources/PolaClip/RelayConfig.swift`：`static let defaultRelayURL` | `https://polaclip.evilsngx.ccwu.cc` |
| Windows | `windows/src/RelayConfig.cs`：`public const string DefaultRelayUrl` | `https://polaclip.evilsngx.ccwu.cc` |
| Android | `android/src/io/github/ctrixin/polaclip/RelayConfig.java`：`static final String DEFAULT_RELAY_URL` | `https://polaclip.evilsngx.ccwu.cc` |
| iOS | `ios/Shared/RelayConfig.swift`：`static let defaultRelayURL` | `https://polaclip.evilsngx.ccwu.cc` |

- 设置页可编辑；生效优先级为 grant / QR 中的 `relay` > 用户设置 > 常量（§11.1）。有效 relay 为空（常量、设置与 grant 均为空）时相关入口显示「需要填写中继地址」。
- 现有代码中写死的 relay 域名（§16 表）在实现时全部改为引用该常量。
- 填入公共域名是一次单独的、需用户确认的变更（只改这四个常量 + README）。

### 16.2 README 要求（公共 relay 章节，D8）

在提供公共 relay 之前，README（以及落地页）MUST 新增「公共中继」章节，且内容与实际部署一致：

1. **只见密文**：公共 relay 与自建 relay 运行同一份 `polaclip-relay`，只转发 §4 的 E2EE 信封，无法读取内容、设备名或局域网地址（§1.1 A1）；说明它能看到的元数据（§17.1 R4）。
2. **零 clip 持久化**：clip 只在内存，最多保留 `history_ttl_seconds`（公共档位 10 分钟），重启即清空；落盘的只有设备注册表 / 撤销列表 / 邮箱（不含可解密内容的密钥，§10.2）。
3. **无账号**：不需要注册、邮箱或手机号；组由配对产生，房间 24 h 内没有第二台设备入组即回收。
4. **确切限额**：列出 `public` 档位全部数值（文本 256 KiB、图片 5 MiB、每组 6 台设备、每分钟 60 条、每组每天 200 MiB、history 10 分钟、每 IP 每小时建 5 个组），并说明同一 Wi-Fi 下的 LAN 直连不受这些限额约束（上限 12 MiB）。
5. **一条命令自建**：给出可直接复制的单条命令（示例 `polaclip-relay -profile private -admin-token-file ./admin.token -state-file ./state.json`，或等价的 `docker run`），并说明 `private` 是默认档位、建房需管理口令；示例域名一律 `https://relay.example.com`。
6. 公共 relay 是尽力服务、可能限流或关闭（admin 关房，§10.5.3），重要场景建议自建。

---

## 17. 已知残余风险与已拍板的决策

### 17.1 残余风险（接受并文档化）

rc1 的 R1（PIN 非 PAKE，可离线穷举）已随 PIN 删除而消失（S2），编号不再复用。

- **R2 relay 持有对称验证器**：relay 注册表泄露 → 攻击者可冒充设备访问该 relay（只得密文、可 DoS），不影响 LAN hub 与内容机密性。替代方案是 P-256 ECDSA 设备签名（relay 只存公钥），留给 v3.1（D3）。
- **R3 组内发送者不可认证**：任何当前成员都能伪造 `sender_device_id` 发给别的成员（relay 会挡住冒用签名，LAN 直连只能做到组级）。若需要，v3.1 增加每设备 ECDSA 签名。kick 后被踢设备不再是"当前成员"，其伪造在已轮换的成员处无效（§6.4）。
- **R4 元数据**：relay 可见在线状态、时间、密文大小桶、`meta_kind`（`text`/`image`）、`ephemeral`、定向关系；看不到内容是否重复（S8）。PinSync（§18）的控制流量以同样的形态暴露时间、定向关系与分桶大小，可被推断为常驻条目同步，但不泄露任何明文（§1.3）。
- **R5 owner 设备丢失**：v3.0 每组只有一个 owner（N1），它丢失 / 损坏 / 被重置后组无法再管理（不能入组、kick、轮换），成员只能「离开并新建组」并重新配对，不提供恢复后门。若 owner 离线期间未收到经验证的退出信封，旧组密钥在 owner 执行移除并轮换之前仍有效（§6.6）。多 owner 见 §17.3。
- **R6 时钟**：设备时钟偏差 > 300 s 时实时推送会被拒；已由 §5.3 服务器校时缓解，残余情况（纯直连、无 hub 可校时）有用户可见提示，不静默（S9）。
- **R7 未取到 rekey 的离线设备**：kick 时离线、且尚未取邮箱的设备仍停留在旧 epoch。若 relay 恶意并与被踢设备串通（例如在 `ready` 中谎报旧 epoch、扣住邮箱），该设备仍可能接受被踢设备伪造的旧 epoch 信封，直到它从任一诚实路径（另一 relay 连接、owner LAN hub、LAN 直连收到新 epoch 信封触发取邮箱）得知新 epoch。诚实 relay 下 §4.6-2 的"先取邮箱"顺序完全消除该窗口。
- **R8 无前向保密**：同 §1.3（S10-a）。
- **R9 公共 relay 配额是尽力限制**：§10.5 的计数器只在内存、重启清零，按 IP / 房间计量，可被多 IP 或多房间绕过；它们用于控制滥用与成本，不是安全边界（安全性只来自 §3–§7 的密码学）。公共 relay 可见的元数据同 R4；运营者可随时关房（§10.5.3），客户端降级到 LAN（§11.1）。
- **R10 配对 slot token 可被嗅探**：`invite` 模式下 `slot_token` 经 LAN 明文 HTTP 或 relay 传输，嗅探者 / relay 可用它消耗剩余的 `invite` commit 配额（≤ 3，可用性），但没有 `invite_token` 无法通过 `proof_J`，不影响 §7.1 的 9 × 10⁻⁶ 界。
- **R11 PinSync 墓碑裁剪后的复活**：每个 scope 只保留 500 条墓碑（§18.6 N2），裁剪同时推进 `fc`/`fk` floor。floor 内的旧 live 记录会提升为 `(floor+1, PIN_SYSTEM_BY)`，收到 `rev <= floor` 的记录按 `stale_floor` 丢弃，因此裁剪后的离线旧版本不能复活。
- **R12 被踢设备上的机密常驻条目**：kick 之后 scope `k` 的本地擦除（§18.12）依赖被踢设备在线且运行诚实客户端；已经同步到该设备的机密条目应视为泄露（同 §1.3「不防已入组设备在被踢前已经看到的内容」）。
- **R13 PinSync 组内信任与时钟**：任何当前成员都能写入任意 `by` 的记录、删除或覆盖任意条目（R3 的推论）；批量删除闸（§18.9）与未来时钟护栏（§18.5）只限制误操作与时钟错误的破坏面，不是访问控制。`rev` 依赖各设备校正后的时钟，时钟偏快（≤ 10 分钟）的设备在并发编辑中占优。

### 17.2 已拍板的决策（Falbe 评审，2026-11-25）

| # | 决策 | 结论 |
|---|---|---|
| D1 | SAS 确认方式 | 主机端**输入**新设备上显示的 **6 位** SAS；**无 PIN**；主机与全部进行中会话比对（§7） |
| D2 | relay 是否持久化注册表 | 持久化注册表 + 撤销列表 + 邮箱（`0600` JSON，原子写）；clip 内容只在内存（§10.2） |
| D3 | 设备请求鉴权原语 | HMAC-SHA256；ECDSA 留给 v3.1（§5、R2） |
| D4 | kick 是否强制同时轮换 epoch | **强制**，服务端拒绝不带 rekey 的 kick（§6.4） |
| D5 | `meta_kind` 明文 | 保留但只允许 `text` / `image`，AAD 绑定；OTP 以 `ephemeral:true` 表达，内层 `kind:"otp"`（§4.1、§4.3） |
| D6 | `lan_url` | 加密为 `lan_hint`，校验移到客户端（§9.2） |
| D7 | hub 内嵌网页 | v3.0 删除（§5.4、§10.3） |
| D8 | 公共 relay（用户锁定，原 N4） | 提供默认公共 relay 的能力，但**默认档位为 `private`（`-rooms=token`，不削弱）**；只有显式 `--profile public` 才开放建房（每 IP ≤ 5 个/小时、24 h 未配对回收）并启用 §10.5.1 公共限额；`/api/health` 公布 `profile` / `limits`；`429 quota` + 可操作文案、不自动重试；loopback + admin 签名关房；客户端默认 relay 单一常量（现为 `""`）、grant / QR 优先、relay 不可达时 LAN 降级；README 公共 relay 章节（§4.7、§10.5、§11.1、§16.1–§16.2） |
| N1 | owner 数量 | **v3.0 单 owner**；删除 promote / demote、role / owner-rotate / registry 接口、`registry_key`、grant 与邮箱中的 `owner_secret` / `registry`；owner 丢失按 R5（§6.2） |
| N2 | LAN 模式 commit 配额可被同网设备耗尽 | `invite` 在 relay 与 LAN hub 上都要求 slot token；`lan` / `invite` 配额各 ≤ 3 / 窗口（§7.1） |
| N3 | SAS 输错一次即关窗 | 最多 3 次输入；候选集单一模式；界 ≤ 9 × 10⁻⁶（§7.1、§7.3） |

### 17.3 v3.1 路线图（不在 v3.0 范围）

1. **多 owner**：每台设备生成不可导出的 **P-256 身份密钥对**（Secure Enclave / CNG / AndroidKeyStore），grant 与邮箱改为"对设备公钥加密 + owner ECDSA 签名"，owner 不再持有成员的 `device_secret`；在此基础上才能安全地提升 / 降级 / 移除 owner（解决 N1 的对称密钥边界）。在此之前 v3.0 MUST 保持单 owner。
2. **ECDSA 设备请求签名**：relay 只存设备公钥，注册表泄露不再能冒充设备（R2，D3）。
3. **组内发送者认证**：clip 增加每设备签名，防当前成员伪造 `sender_device_id`（R3）。
4. **Web 端**：`fetch` 流 + WebCrypto 的独立规范（D7）。

---

## 18. PinSync v2：常驻条目（Pinboard）同步

> 一句话：**常驻条目与分组是一组带 `(rev, by, ch)` 版本的 LWW 记录；设备之间用 `digest → index → delta` 做反熵同步，消息装在普通 v3 信封里（`meta_kind:"text"` + `ephemeral:true` + `ttl_seconds:60`，内层 `kind:"pin"`），relay 零改动、零落盘；非机密条目（scope `c`）默认同步，机密条目（scope `k`）按设备 opt-in 且只定向发送。**

PinSync 是 v3.0 之上的增量：外层仍为 `v:3`、不改外层信封、不改 AAD、不改任何 relay / hub 路由（S11：扩展一律放加密内层）。本节的 MUST 只约束**启用了 PinSync** 的客户端；未实现或关闭 PinSync 的客户端只需满足 §18.2 的"静默丢弃"。

### 18.1 术语

| 术语 | 含义 |
|---|---|
| 记录（record） | 一条 `Group` 或 `Item`（§18.3），含墓碑 |
| live / 墓碑（tombstone） | `del:false` / `del:true` 的记录 |
| 版本 | 三元组 `(rev, by, ch)` |
| scope | `"c"`（common）或 `"k"`（secret keys），§18.4 |
| `now_ms` | 校正后时钟（§5.3）的 Unix **毫秒** |
| 本机 | 执行规则的设备；`self` = 本机 `device_id` |

### 18.2 线上承载（wire carriage）

**外层**：§4.1 信封，不新增、不修改任何字段，取值固定为：

| 字段 | PinSync 取值 |
|---|---|
| `meta_kind` | `"text"` |
| `ephemeral` | `true` |
| `ttl_seconds` | `60` |
| `target_device_id` | `""`（广播）或某个对端的 `device_id`（定向），按 §18.8 |
| 其余字段 | 与普通 clip 完全相同（`seq`、`instance_id`、`ts`、`nonce`、`key_epoch`…），AAD 仍是 §4.2 的 11 行 |

**内层**（§4.3 分帧）：

```
inner       = u32be(len(header_json)) ‖ header_json ‖ raw_bytes ‖ pad
header_json = {"v":3,"kind":"pin","len":<len(raw_bytes)>,"sha256":"<b64u(SHA-256(raw_bytes))>"}
raw_bytes   = 一条 PinSync 消息（§18.8），UTF-8 JSON 对象，长度 ≤ PIN_MAX_MSG_BYTES
```

- `mime` MUST 省略。
- **填充（MUST）**：`inner` 用 `0x00` 填充到 `PIN_TEXT_BUCKETS = {256, 1024, 4096, 16384, 65536, 262144}` 中不小于未填充长度的最小值。经 relay 发送时仍受 §4.7 封顶：`len(inner) + 16 ≤ max_text_bytes + 4116`；桶超过封顶值时填充到封顶值。未填充长度本身超过封顶值的消息不得发送（发送端按 `min(PIN_MAX_MSG_BYTES, effective_max(text))` 切分，§18.8.5）。
- 最大消息（180,000 字节）落在 262,144 桶：密文 262,160 字节 ≤ `public` 档位 `max_text_bytes + ENVELOPE_OVERHEAD` = 266,260（§14 L6）。

**内外一致性**（并入 §4.3 的表）：内层 `kind:"pin"` 要求外层 `meta_kind = "text"` **且** `ephemeral = true`，且 header 无 `mime`；否则丢弃。发送端 MUST 使用 `ttl_seconds = 60`；接收端不依据 `ttl_seconds` 做任何事。

**relay / LAN hub / 直连 inbox：零改动。** 对它们而言这是一条普通的 ephemeral 文本信封：按 §4.5-6 只实时转发，MUST NOT 进入 history、`GET /clip`、`/history/{id}/raw`、catch-up；计入 `max_clips_per_min` 与 `max_bytes_per_day`（§10.5.2）。服务端不知道、也无法知道它是 PinSync。`/api/health` 的 `features` 不新增条目。路由沿用 §9.4（LAN 直连 + relay 双发；定向消息 LAN 直连成功即可不走 relay）。

**接收端**：先执行 §4.6 的 1–7（schema、epoch、名册、抗重放、实时新鲜度 `|ts − now_corr| ≤ 300 s`、忽略自己发出的、内层长度 / `sha256` / 填充校验），然后：

- `kind:"pin"` 的内容 MUST NOT 写入系统剪贴板，MUST NOT 进入剪贴板历史、抽屉、通知，MUST NOT 参与 §4.4 的内容去重，MUST NOT 触发 §4.6-8 的定时清除。
- 按 §18.8 处理消息体；消息体不是合法 JSON 对象、`v ≠ 2`（含缺失版本）、`t` 未知、或 `len(raw_bytes) > PIN_MAX_MSG_BYTES` → 丢弃整条消息（只计数）。版本不符时 MUST 立即跳过，不得更新 `peer_k`，也不得进入 `index` / `delta` / `want` 流程。消息体与记录中的未知成员 MUST 忽略（不保留、不转发）。
- **兼容性**：未实现 PinSync、或用户关闭了 PinSync 的客户端，收到内层 `kind:"pin"` MUST 静默丢弃（只计数，不提示）——这与 §4.6-7 对未知内层 `kind` 的既有处理一致，因此新旧客户端可以同组共存，无需能力协商。

### 18.3 数据模型

记录在线上与 `.pcvault` 中都是 JSON 对象，**全部成员必须出现**（包括墓碑中的空值）；成员顺序不作要求。

**Group**（自定义分组）：

| 成员 | 类型 / 约束 | 说明 |
|---|---|---|
| `id` | 小写 UUID 文本，正则 `^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$` | 创建时 CSPRNG 生成（UUID v4），终身不变 |
| `rev` | 整数 1 … 2⁵³−1 | 版本时间戳（毫秒），见下 |
| `by` | 32 位小写 hex | 写入该版本的设备 `device_id` |
| `del` | bool | `true` = 墓碑 |
| `name` | UTF-8，1 … 64 字节 | 显示名 |
| `color` | `^#[0-9A-F]{6}$`（大写） | 显示颜色 |
| `ord` | 整数 0 … 2⁵³−1 | 排序键：升序，相同时按 `id` 字节序 |

**Item**（常驻条目）：

| 成员 | 类型 / 约束 | 说明 |
|---|---|---|
| `id` / `rev` / `by` / `del` | 同 Group | |
| `gid` | `"common"` \| `"secret"` \| 某个 Group 的 `id` | 所属分组（存储值；显示用 §18.6 N3 的有效分组） |
| `title` | UTF-8，0 … 256 字节 | 标题，可为空 |
| `text` | UTF-8，**1 … 65,536 字节（64 KiB）** | 条目正文。协议不做任何 Unicode 规范化、裁剪或换行转换，按字节比较 |
| `secret` | bool | `true` = 机密条目（scope `k`）。**同一 `id` 的 `secret` 终身不变**（§18.4） |
| `src` | UTF-8，0 … 128 字节 | 来源标签（来源应用 / 设备的显示名），协议不解释 |
| `cat` | 整数 0 … 2⁵³−1 | **created-at**：条目创建时间，Unix **毫秒**（与 `rev` 同单位）。由创建它的设备写入一次，之后的每个版本原样携带（编辑、移动、跨 scope 移动都不改）；`0` = 未知 |
| `ord` | 整数 0 … 2⁵³−1 | 分组内排序键：升序，相同时按 `id` 字节序 |

约束：`gid == "secret"` ⇒ `secret == true`（内置机密分组里的条目一定是机密条目；反之机密条目可以在任何分组）。

**内置分组**：`"common"`（常用）与 `"secret"`（密钥）是**隐式**的——恒存在、不可删除，**没有 Group 记录**，从不出现在线上、digest、index 或 `.pcvault` 中，也不计入分组上限；名称与颜色由各端本地决定。`id` 为 `"common"` / `"secret"` 的 Group 记录不合法（丢弃）。显示顺序：`common`、`secret`，然后是自定义分组按 `(ord, id)`。

**墓碑**：`del:true`，且除版本外的载荷 MUST 清空——Group：`name:""`、`color:""`、`ord:0`；Item：`gid:""`、`title:""`、`text:""`、`src:""`、`cat:0`、`ord:0`，**`secret` 保留原值**（它决定墓碑属于哪个 scope）。带载荷的墓碑不合法。

**`rev` 与 `by`（写入规则，MUST）**：本机每次创建 / 修改 / 删除一条记录，都写出完整的新版本：

```
rev = max(now_ms, old.rev + 1)      // 新建记录：rev = now_ms
by  = self
```

因此同一 `id` 的 `rev` 在任一设备上严格递增，且任何设备都不会对同一 `id` 产生两个 `(rev, by)` 相同而内容不同的版本。

- PinSync 中的时间一律是 Unix **毫秒**：`rev`、`cat`、`now_ms`、`.pcvault` 的 `exported_at`。（外层信封的 `ts` 仍是秒，§4.1。）
- `by` 只是 LWW 的决胜值：接收端只校验它是 32 位小写 hex，**不要求**它在当前名册中（被踢 / 已离开的设备写下的版本继续有效）。尚未加入任何同步组的设备没有 `device_id`，其本机写入使用一个本机生成并持久保存的随机 16 字节 hex 作为 `by`；入组后已有记录保持原 `by`，新的写入改用分配到的 `device_id`。各端本地库若使用其他形式的版本号 / 作者标记，MUST 在进入线上与 `.pcvault` 之前转换成本节的 `rev` / `by`。

**合法性**：不满足上表任一约束的记录不合法；接收端逐条丢弃不合法记录（同一消息中的其他记录照常处理）。

### 18.4 Scope 与跨 scope 移动

| scope | 包含 | 默认 |
|---|---|---|
| `c` | **全部 Group 记录** + `secret:false` 的 Item（含各自的墓碑） | 启用（加入同步组且未关闭 PinSync 即启用） |
| `k` | `secret:true` 的 Item（含墓碑）；不含任何 Group | **关闭**；每台设备单独 opt-in（设置页开关，开启前 SHOULD 要求本机身份验证） |

未启用 `k` 的设备 MUST：不发送任何 `secret:true` 记录；`digest` 中不带 `k`；不发送 `s:"k"` 的 `index`；收到的 `secret:true` 记录一律丢弃（`scope_disabled`）且不落盘。它本机已有的机密条目只留在本机（不同步）。

**Scope `k` 的发送约束（MUST）**：`secret:true` 记录和 `fk` 只能放在定向 `delta` 中，且发送时必须满足 `peer_k[target] == currentEpoch`、`target` 属于当前 epoch 的有效名册。内存状态 `peer_k` 保存 `(peerID, epoch)`，仅凭当前有效名册成员发来的当前 epoch、通过 §18.2 校验的消息更新。收到带 `sc.k` 的 `digest` 或有效的 `s:"k"` 的 `index` 时记录该 epoch。收到不带 `sc.k` 的 `digest` 时删除该成员的条目。任何 `key_epoch` 变化或 App 重启 MUST 清空 `peer_k`，任何名册更新 MUST 清除已移除成员的条目。组内成员共享 `content_key`，定向约束用于避免机密条目落到没有 opt-in 的诚实设备上。

**`secret` 不可变**：收到的记录若与本机同 `id` 记录的 `secret` 不同 → 丢弃该记录（`secret_changed`）。

**跨 scope 移动**（把条目标为机密 / 取消机密 / 移入内置 `secret` 分组——凡是改变 `secret` 的操作）MUST 换 `id`：

```
r         = max(now_ms, old.rev + 1)
tombstone = { id: old.id, rev: r, by: self, del: true, secret: old.secret, 其余清空 }   // 留在旧 scope
created   = old 的副本，改写 { id: <新 UUID>, rev: r, by: self, gid: <目标分组>, secret: <新值> }  // 进入新 scope
```

`title` / `text` / `src` / `cat` / `ord` 原样复制（`cat` 仍是最初的创建时间）。移入内置 `secret` 分组时 `gid:"secret"`、`secret:true`；取消机密时 `gid` 为用户选择的目标分组（原 `gid` 为 `"secret"` 时默认 `"common"`）。这样每个 scope 的记录集自洽：没有启用 `k` 的设备看到的是"条目被删除"，而不是一条 `secret` 翻转的记录。只改 `gid` 而不改 `secret` 的移动是普通修改，不换 `id`。

### 18.5 合并（LWW，normative）

副本状态为 `{"g":[<Group>…],"i":[<Item>…],"fc":<floor>,"fk":<floor>}`，两个数组按 ID 排序，零值 floor 可省略。先合并各 scope 的 floor，取本机与有效入站值的最大值。有效 floor 满足 `0 <= floor <= 2^53 - 1` 且 `floor <= now_ms + 600000`（参考实现 `ValidFloor`）。入站 `fc` / `fk` 超过未来时钟边界时忽略（`future_rev`），其余超出范围的值忽略（`invalid`）。本机未启用 `k` 时优先忽略非零入站 `fk`（`scope_disabled`）。

逐条检查入站记录，命中即丢弃：

1. 记录违反 §18.3 → `invalid`。
2. Item 为 `secret:true` 且本机未启用 `k` → `scope_disabled`。
3. `rev > now_ms + 600000` → `future_rev`。等于边界时接受。
4. Item 与已知同 ID 记录的 `secret` 不同 → `secret_changed`。
5. `rev <=` 对应 scope 的合并后 floor → `stale_floor`。Group 使用 `fc`。

删除 `rev <= floor` 的本机记录，除非该 ID 有通过上述检查的入站替换版本。比较同一 ID 的版本时，按 `(rev, by, ch)` 取最大值：`rev` 按数值比较，`by` 和 `ch` 按 ASCII 字节序比较。`ch` 是 §18.7 的 `content_hash`。三个值完全相等视为同一版本。

- Pass 1 应用全部通过校验的入站墓碑，以及对本机已有 live ID 的 LWW 更新。同步合并 **MUST NEVER 因上限移除本机已有 live Group 或 Item**。
- Pass 2 只让入站的新 live ID 或复活本机墓碑的 live ID 竞争剩余名额。候选按 `(rev DESC, by DESC, ch DESC, id DESC)` 排序，Group 在当前 live 数 `< 12` 时接纳，Item 在两个 scope 合计 live 数 `< 400` 时接纳。其余入站候选拒绝并报告 `limit_exceeded`，同类记录按 ID 升序报告。上限饱和时双方 digest **允许保持不同**。
- UI MUST 提示「已达上限，N 条未同步」。为避免 cap 下反熵忙循环，客户端按 peer 记录被拒绝的 `(id, rev, by, ch)`，并绑定该 peer 的 scope digest；digest 未变化时跳过对应 `want`。digest 变化或本机 live 数降到上限以下时清除这些记录。
- 丢弃只计入诊断。按记录报告时，`type` 为 `g` 或 `i`，`id` 是记录 ID。报告 floor 丢弃时，`type` 为 `f`，`id` 为 `c` 或 `k`。

### 18.6 归一化（normalization）

归一化在**每次本机修改之后**与**每个收到的 batch 结束时**（§18.8.4）执行，顺序固定为 N1 → N2。N3 是读取时的视图函数。

**N1 同组重复去重。** 在全部 live Item 中，`(secret, gid, text)` 三者都相同的条目互为重复（`gid` 取存储值，`text` 按 UTF-8 字节比较）。每组重复中 **`id` 字节序最小者保留**，其余每条 `L` 改写为墓碑：

```
{ id: L.id, rev: max(winner.rev, L.rev) + 1, by: PIN_SYSTEM_BY, del: true, secret: L.secret, 其余清空 }
PIN_SYSTEM_BY = "00000000000000000000000000000000"
```

- 保留者只按 `id` 决定，与 `rev` 无关。`PIN_SYSTEM_BY` 不属于任何设备，且在 `rev` 相等时输给任何真实设备的写入。
- 该墓碑是确定性的：看到同一对重复的所有设备算出**完全相同**的记录，因此不需要、也 MUST NOT 为它主动推送 `delta`；它和其他记录一样参与 digest / index / delta。
- 不同 `gid`、不同 `secret`、或 `text` 字节不同（包括仅大小写或空白不同）的条目不是重复。墓碑不参与。
- 本机创建条目前 SHOULD 先在 UI 上阻止同组重复；若仍产生重复，同样按 N1 处理。

**N2 墓碑裁剪。** 每个 scope 至多保留 `PIN_MAX_TOMBSTONES = 500` 条墓碑。scope `c` 包含 Group 和 `secret:false` 的 Item，scope `k` 包含 `secret:true` 的 Item。超出上限时，将该 scope 的 floor 推进到当前 floor 与按修订号降序排列后第 501 条墓碑的 `rev` 的较大值。移除全部 `rev <= floor` 的墓碑，因此边界处同 revision 的墓碑可以一并裁掉。该 scope 内仍存活且 `rev <= floor` 的记录保留载荷，并更新为 `rev = floor + 1`、`by = PIN_SYSTEM_BY`。裁剪依赖记录集合与已有 floor，MUST NOT 按本机时间或墓碑年龄裁剪。

**N3 孤儿归属（有效分组）。** live Item 的**有效分组** `effective_gid`：`gid` 为 `"common"` / `"secret"` 时即 `gid`；否则若本机存在该 `id` 的 **live** Group 记录则为 `gid`；否则为 `"common"`。

- 因此**分组墓碑把该组的条目归入"常用"**（不论条目是否机密），分组记录尚未到达的条目也先显示在"常用"。
- N3 **不改写任何记录**：条目的 `rev` / `by` / `gid` 保持不变，digest 不变，不产生任何同步流量。若分组之后被更新的编辑复活，条目回到该分组。
- 删除分组的设备只写分组墓碑，MUST NOT 为此改写组内条目。
- 本机之后编辑某个孤儿条目时，MUST 把当时的有效分组写入 `gid`。
- UI 一律按 `effective_gid` 展示与筛选。

**收敛性**：LWW 以完整版本三元组确定赢家，同记录集及同 floor 的副本产生相同的归一化结果。对通过同样校验的相同记录集合，LWW 和全局排序同时确定赢家与截断边界。交换两侧副本仍得到相同的保留记录与 digest（用户尚未确认的 §18.9 隔离除外）。

### 18.7 Digest

对一个 scope，取该 scope 的全部记录（live + 墓碑），每条生成一行：

```
<type> "\t" <id> "\t" <rev> "\t" <by> "\t" <del> "\t" <content_hash> "\n"
```

`content_hash` 是记录载荷的 `b64u(SHA-256(preimage))`。Group 的 preimage 为 `g\n<del>\n<ns(name)>\n<ns(color)>\n<ord>\n`，Item 的 preimage 为 `i\n<del>\n<secret>\n<ns(gid)>\n<ns(title)>\n<ns(text)>\n<ns(src)>\n<cat>\n<ord>\n`，其中 `ns(x)` 是 UTF-8 字节长度、冒号和字符串本身。`del` 与 `secret` 使用 `0`/`1`，整数使用十进制且无前导零，字符串直接使用 UTF-8 字节。长度前缀不带尾逗号，每段后的换行为 LF（0x0A）。

- `type`：Group 为 `g`，Item 为 `i`；`rev`：十进制、无前导零；`del`：`1` / `0`；分隔符是 TAB（0x09），**每行（含最后一行）以 `\n`（0x0A）结尾**。
- scope floor 大于 0 时加入一行 `f\t<floor>\n`，整数以十进制表示。所有行按字节序升序排序后直接拼接，floor 行排在记录行之前。
- `h = b64u(SHA-256(拼接结果))`（43 字符，无 padding）；`n` = 行数。
- 空 scope：`n = 0`，`h = b64u(SHA-256(""))` = `47DEQpj8HBSa-_TImW-5JCeuQeRkm5NMpJWZG3hSuFU`。
- scope `c` 的行 = 全部 Group + `secret:false` 的 Item；scope `k` 的行 = `secret:true` 的 Item（没有 `g` 行）。内置分组没有记录，不产生行。
- digest 覆盖完整的六列 `(type, id, rev, by, del, content_hash)`。记录版本按 `(rev, by, content_hash)` 比较，其中 `rev` 按数值、其余按 ASCII 字节序比较，content hash 用于相同 `(rev, by)` 的确定性决胜。

### 18.8 消息与同步流程

每条 PinSync 消息是一个 JSON 对象，公共成员：`"v": 2`（PinSync wire 版本）、`"t"`（消息类型）。接收端 MUST 先检查版本，`v != 2` 立即跳过，不更新 `peer_k`，也不进入 `index` / `delta` / `want` 流程。

#### 18.8.1 `digest`

```json
{"v":2,"t":"digest","sc":{"c":{"n":5,"h":"rMcHwx4dZPrIrjzn68g9cxZ1VvKzvqTkpSkn8ffNNA4"},"k":{"n":3,"h":"MkoIRMw_nY-X-xubfVpOFRYHTXZaue5XvXBhm4BGSSw"}}}
```

`sc` MUST 含 `c`；**当且仅当**发送方启用了 `k` 时含 `k`。`digest` 恒为广播（`target_device_id:""`）。

#### 18.8.2 `index`

```json
{"v":2,"t":"index","s":"c","g":[["<id>",<rev>,"<by>",0,"<ch>"],…],"i":[["<id>",<rev>,"<by>",1,"<ch>"],…],"f":0}
```

一个 scope 的全部记录的版本列表：每项是五元组 `[id, rev, by, del, content_hash]`，消息 MUST 携带其 scope 的 floor 字段 `f`，无 floor 时为 0。接收端 MUST 按 §18.5 的 `ValidFloor` 边界校验 `f`，无效时按 0 比较。`del` 为 `0` / `1`，SHOULD 按 `id` 排序。`s:"k"` 时 `g` MUST 为 `[]`。`index` 恒为定向，且**不切分**（上限内的单 scope index 恒小于 `PIN_MAX_MSG_BYTES`）。

#### 18.8.3 `delta`

```json
{"v":2,"t":"delta","g":[<Group>…],"i":[<Item>…],"want":{"g":["<id>"…],"i":["<id>"…]},"more":false,"fc":<floor>,"fk":<floor>}
```

| 成员 | 说明 |
|---|---|
| `g` / `i` | 推送的完整记录（§18.3），可为空数组 |
| `want` | 请求对方回发的记录 `id`；两个数组都 MUST 出现，可为空 |
| `more` | `true` = 同一 batch 还有后续消息；batch 的最后一条为 `false` |

`fc` / `fk` 是可选的非零 scope floor，省略表示 0。`fk` 只能发给已知启用 `k` 的对端，并遵循 scope `k` 的定向发送约束。接收端按 §18.5 合并 floor，并以 `stale_floor` 丢弃 `rev <= floor` 的入站记录。

#### 18.8.4 流程（normative）

**触发广播 `digest`：**

| # | 时机 |
|---|---|
| T1 | 连接建立：处理完 SSE `ready` 且已应用邮箱（§4.6-2）之后，随机延迟 0–5 s |
| T2 | 保持连接期间每 30 分钟一次（±5 分钟抖动） |
| T3 | 开启 / 关闭 PinSync 或 scope `k` 之后；应用 rekey（epoch 变化）之后 |
| T4 | §18.10 的 429 退避结束时 |
| T5 | 一个**定向** batch 改变了本机状态之后，防抖 5 s（让第三台设备得以拉取） |

**本机修改的主动推送**：本机修改后防抖 1 s（连续修改最多合并 5 s），把变更的记录作为 `delta` 发出——scope `c` 的记录广播；scope `k` 的记录对每个满足 §18.4 且在线的对端各发一条定向 `delta`（没有这样的对端则不发，等待对方的 digest）。N1 合成的墓碑不主动推送（§18.6）。

**响应：**

1. **收到 `P` 的 `digest`**：按 §18.4 更新 `peer_k[P]`。对双方都启用的每个 scope `s`（先 `c` 后 `k`）：`(n, h)` 与本机不同 → 随机延迟 0.5–3 s 后向 `P` 定向发送 `index(s)`；同一 `(P, s)` 30 s 内至多响应一次。相同则不回复。
2. **收到 `P` 的 `index(s)`**（`s:"k"` 而本机未启用 `k` → 丢弃）：按 §18.4 更新 `peer_k[P]`，按 `(rev, by, ch)` 逐 `id` 比较版本，以两侧有效 floor 的较大值过滤所推送和请求的记录，得到
   - `push` = 本机该 scope 中 index 没有、或本机版本严格更新的记录；
   - `want` = index 中本机没有、或 index 版本严格更新的 `id`（**排除** `rev > now_ms + 600,000` 的项，以及 §18.9 隔离区中同版本的墓碑）。发送前 MUST 按下述规则过滤重复请求。

   有 `push`、`want` 或本机 floor 高于对端的有效 floor 时，向 `P` 定向发送 `delta` batch（`push` 放 `g` / `i`，`want` 放第一条消息）。把本机对应 scope 的有效 floor 带入该 batch。只有经 `delta` 收到的 floor 才进入合并及 §18.9 闸门，`index.f` 用于比较版本及过滤记录。
3. **收到 `P` 的 `delta`**：按 batch 应用（见下）。若 `want` 非空，向 `P` 定向回发本机持有的这些记录（`secret:true` 和 `fk` 仅当满足 §18.4 的当前 epoch 与有效名册约束）；**应答 `want` 的 `delta` 自身的 `want` MUST 为空**，因此一轮同步至多 4 跳：`digest → index → delta(+want) → delta`。

**Index 内容哈希不匹配**：发送 `want` 时 MUST 按对端记录从其 `index` 请求的 `(type, id, rev, by, ch)`。若该对端随后用 `delta` 送达同一 `(type, id)`，实际 `ContentHash` 与所请求的 `ch` 不同，或该记录因 `invalid` 被丢弃，接收端 MUST 在有效期 10 分钟的 `mismatch` 表中记录 `(peer, type, id, ch)`。该项有效期间，只要对端仍宣告相同 `ch`，MUST NOT 再从该对端请求同一 `(type, id)`；`ch` 改变或 epoch 改变时清除。

**同一记录只向一个对端请求**：接收端 MUST 维护 `(type, id) -> (peerID, expiresAtMs)` 的 `inflight` `want` 表，每项有效期 30 秒。处理其他对端的 `index` 时，若该 ID 已有发给在线有效成员的未过期请求，MUST 跳过该 ID。对应记录到达或所选对端断线时 MUST 立即清除该项。

**batch**：来自同一 `(sender_device_id, instance_id)` 的连续 `delta` 消息，直到（含）第一条 `more:false`；最后一条消息之后 30 s 仍未结束的 batch 视为结束。实现 MAY 逐条消息合并，但结果 MUST 等同于把整个 batch 的记录作为一个集合依次执行：§18.5 合并（含 §18.9 闸门）→ §18.6 归一化。每批最多 `PIN_MAX_BATCH_MESSAGES = 64` 条消息。发送端达到 64 条时结束当前 batch，再开启下一批。

#### 18.8.5 切分

单条消息的 `raw_bytes` MUST ≤ `PIN_MAX_MSG_BYTES`（**180,000 字节**；经 relay 时为 `min(180000, effective_max(text))`，§4.7）。超出的 `delta` 按"先 Group 后 Item"贪心切成多条消息，每条都是完整 JSON、可独立合并，除最后一条外 `more:true`，`want` 只出现在第一条。单条记录独自编码后就超过上限的（极端转义膨胀），该记录不同步，UI 标注「过大，未同步」。

### 18.9 批量删除安全闸

每个设备 MUST 对收到的 batch 使用滚动 10 分钟窗口（`BulkGateWindowMs = 600000`），限制误操作、故障或恶意删除的传播。窗口保存已经接受的删除事件 `(AtMs, ID)`。处理 batch 前先裁掉早于 `now_ms - 600000` 或晚于 `now_ms + 600000` 的事件，边界相等保留。

```text
L_now = batch 应用前本机 live Item 的数量（两个 scope 合计）
D_batch = 初次合并后不再为 live 的本机 live Item 数量（归一化前）
recentCount = 窗口内不同 ID 的数量，排除本机当前已经恢复为 live 的 ID
L = L_now + recentCount
D = D_batch + recentCount
triggered = D_batch > 0 AND D > 5 AND 100 × D > 25 × L
```

- `D_batch` 包括显式墓碑、入站 floor 清除与 live cap 淘汰。Group 与未生效的墓碑不计入。由 floor 清除且没有显式胜出墓碑的 Item，合成 `{id, rev: floor, by: PIN_SYSTEM_BY, del:true, secret}`，其余载荷字段清空。
- **未触发**：合并并归一化，把这批删除的 ID 逐个以 `now_ms` 写入窗口。
- **触发**：隔离删除本机 live Item 的入站墓碑和上述合成墓碑。重新合并前排除这些 ID 的入站墓碑，任何覆盖本批已删除 live Item 的入站 floor 回退至相应本机 floor。重试时为本机 live Item 保留名额，按 §18.5 的排序填满剩余名额并暂缓会挤掉它们的入站 live Item。重新合并后归一化，窗口保留裁剪后的内容，不追加本批事件。
- 提示「“{设备名}”的同步将移除 {D_batch} 条常驻条目，是否在本机也移除？」［删除］［保留］。［删除］按 §18.5 以当时的本机状态合并暂缓的变更，再归一化。［保留］丢弃暂缓的 floor 与超额 live 记录，对每条仍会胜出的隔离墓碑 `T`，把本机条目原样重写为 `rev = max(now_ms, T.rev + 1)`、`by = self` 并主动推送。
- 用户决定前 MUST 持久保存隔离区及暂缓变更。同版本墓碑再次到达时不重复计数或提示。该 scope 的 digest 可能在此期间持续不一致。
- 本机用户发起的删除由本机 UI 确认，不经过该闸。

### 18.10 速率限制与 429 退避

- **发送上限**：每台设备每滚动 60 s 至多发送 **12** 条 PinSync 消息（三种类型合计；同一信封经 LAN 与 relay 双发计 1 条）。超出预算的 `digest` / `index` 直接丢弃（不排队）；`delta` 的后续切片 MAY 排队并在预算内匀速发出，断线或 epoch 变化时清空队列。
- **429 退避**：经 relay 发送 PinSync 消息得到任何 `429`（含 `quota` 的任一 `limit`）→ MUST NOT 重发该信封；MUST 暂停**经 relay** 的全部 PinSync 发送至少 `max(120, Retry-After)` 秒；LAN 直连路径不受影响。退避结束后发送一次 `digest`（T4）。
- PinSync 是后台流量：它的 `429` MUST NOT 触发 §11.1 的用户文案，也 MUST NOT 影响普通 clip 的发送；只在诊断区计数。其余错误码按 §11 处理（`409 stale_epoch` → 取邮箱后以新 epoch 发送一次 `digest`，不重发原消息）。
- relay 的 `max_clips_per_min` / `max_bytes_per_day` 把 PinSync 与普通 clip 合并计量（relay 无法区分），上述上限与退避即为此而设。

### 18.11 上限与常量

| 常量 | 值 | 语义 |
|---|---|---|
| `PIN_MAX_ITEMS` | 400 | 两个 scope 合计的 live Item 上限。同步合并保留本机 live 名额，仅按 §18.5 的确定性顺序接纳入站新 live，超额报告 `limit_exceeded` |
| `PIN_MAX_GROUPS` | 12 | live 自定义分组上限。同步合并保留本机 live 名额，仅按 §18.5 的确定性顺序接纳入站新 live，超额报告 `limit_exceeded` |
| `PIN_MAX_TOMBSTONES` | 500 | **每个 scope** 的墓碑数，N2 确定性裁剪 |
| `PIN_MAX_ITEM_TEXT_BYTES` | 65,536 | `text` 的 UTF-8 字节数（64 KiB） |
| `PIN_MAX_TITLE_BYTES` / `PIN_MAX_GROUP_NAME_BYTES` / `PIN_MAX_SRC_BYTES` | 256 / 64 / 128 | |
| `PIN_MAX_MSG_BYTES` | 180,000 | 单条 PinSync 消息的 `raw_bytes` |
| `PIN_MAX_BATCH_MESSAGES` | 64 | 单批次最多消息数 |
| `PIN_TEXT_BUCKETS` | 256, 1024, 4096, 16384, 65536, 262144 | 内层填充桶 |
| `PIN_FUTURE_SKEW_MS` | 600,000 | 未来时钟护栏 |
| `BulkGateWindowMs` | 600,000 | 批量删除闸的滚动窗口（毫秒） |
| `PIN_SYSTEM_BY` | 32 个 `0` | N1 合成墓碑、N2 live 提升及 §18.9 floor 删除隔离的 `by` |
| `PIN_RATE_MAX_PER_MIN` / `PIN_429_BACKOFF_SECONDS` | 12 / 120 | §18.10 |
| `PIN_GATE_MIN_DELETES` / `PIN_GATE_PERCENT` | 5 / 25 | §18.9 |
| `PIN_TTL_SECONDS` | 60 | 外层 `ttl_seconds` |

`PIN_MAX_ITEMS` / `PIN_MAX_GROUPS` 在 `merge`、`applyBatch`、`import` 中均强制执行。Pass 1 先应用墓碑与已有 live ID 的更新，Pass 2 按 ID 升序插入新 live 记录或 tombstone resurrection，超限记录产生 `limit_exceeded`，不得驱逐已有 live 记录。

### 18.12 被踢、离开与关闭时的本地处理

- **被踢**（SSE `revoked` `{"reason":"kicked"}` 或任何请求返回 403 `revoked`）：在 §6.4 的清除之外，若本机启用了 scope `k`，MUST **删除本机全部 `secret:true` 的记录**（live 与墓碑，含其搜索索引、缩略 / 标题缓存与本地加密库中的副本），并把 `k` 的 opt-in 重置为关闭；清空隔离区与 `peer_k`。scope `c` 的记录保留为本机的常驻条目（保留 `rev` / `by`，重新配对后按 LWW 合并）。未启用 `k` 的设备上只存在于本机的机密条目不受影响。
- 这是诚实客户端的尽力擦除，不是密码学保证（§17.1 R12）。owner 踢出设备时，UI SHOULD 提示「已同步到该设备的密钥条目应视为泄露，请尽快更换」。
- **自行离开**（`left`）与**管理员关房**（`closed`）：不删除任何常驻条目；离开时 `k` 的 opt-in 重置为关闭。
- **关闭 PinSync / 关闭 `k`**：停止相应 scope 的收发；本机记录原样保留；重新开启后发送 `digest`（T3），按 LWW 合并。
- **epoch 变化**：清空 `peer_k` 与 `delta` 队列，应用 rekey 后发送 `digest`（T3）。旧 epoch 的 PinSync 信封按 §4.6-2 丢弃。

### 18.13 `.pcvault` v1：加密导出 / 导入

用口令加密的常驻条目备份文件，与同步组无关（可在未配对的设备间搬运）。**四端只允许这一种 `.pcvault` 格式**；其他容器（二进制头、不同的成员名）不是 `.pcvault` v1，MUST NOT 以该扩展名写出。

**文件**：扩展名 `.pcvault`；内容是一个 UTF-8 JSON 对象（无 BOM），**恰好**以下 7 个成员：

```json
{"format":"pcvault","v":1,"kdf":"PBKDF2-SHA256","iterations":600000,"salt":"<b64u 16 B>","nonce":"<b64u 12 B>","payload":"<b64u>"}
```

**密钥与加密（normative）**：

```
P       = UTF-8( NFC(口令) )                    // Unicode NFC 规范化；不裁剪、不改大小写
key     = PBKDF2-HMAC-SHA256(P, salt(16 B 原始字节), c = iterations, dkLen = 32)     // RFC 8018；kdf 标识符 "PBKDF2-SHA256"
AAD     = ASCII "PCVAULT1"                      // 8 字节常量
payload = AES-256-GCM(key, nonce(12 B), plaintext, AAD) = C ‖ tag16
```

- `v = 1` 即固定了 PBKDF2-HMAC-SHA256 + AES-256-GCM + 上述 AAD（文件里没有单独的算法成员）。`salt` 与 `iterations` 通过密钥派生被认证：改动任何一个都会得到不同的密钥，解密失败。
- 写入端 MUST 使用 `iterations = 600000`，`salt`（16 B）与 `nonce`（12 B）每次导出由 CSPRNG 新生成；导出 UI MUST 要求至少 8 个 Unicode 字符的口令并要求二次输入确认；口令 MUST NOT 落盘或进入日志。
- **明文**（UTF-8 JSON）：

  ```json
  {"v":1,"exported_at":<Unix 毫秒>,"sc":["c","k"],"g":[<Group>…],"i":[<Item>…]}
  ```

  记录格式同 §18.3（保留 `id` / `rev` / `by` / `cat`）。**只导出 live 记录**：墓碑与内置分组不导出。`sc` 是本文件覆盖的 scope：恒含 `"c"`；用户在导出时选择包含机密条目（SHOULD 要求本机身份验证）时才含 `"k"`。`sc` 不含 `"k"` 的文件 MUST NOT 含 `secret:true` 的条目。
- **读取端（MUST，按序）**：文件 ≤ 64 MiB；是 JSON 对象且成员恰为上述 7 个（缺失 / 多余 → 拒绝）；`format == "pcvault"`、`v == 1`、`kdf == "PBKDF2-SHA256"`；`600000 ≤ iterations ≤ 2000000`（范围外的迭代次数**在派生密钥之前**就拒绝）；`salt` / `nonce` / `payload` 是合法 b64u（§2），解码后分别为 16 / 12 / ≥ 16 字节；然后派生密钥并解密。GCM 认证失败统一提示「口令错误或文件已损坏」（不区分两者）。明文中不合法的记录、`del:true` 的记录、`sc` 未覆盖的 scope 的记录逐条跳过并计数。
- **导入 = 用文件替换本机常驻库**（恢复备份的语义）。为了在已加入同步组的设备上也安全，替换 MUST 表达为**普通的本机写入**（§18.3 的 `rev` / `by` 规则），而不是原地覆盖。对文件 `sc` 覆盖的每个 scope：
  1. 文件中的每条记录 `R`：本机已有同 `id` 且 `(rev, by, ch)` 相同的记录 → 不动；本机同 `id` 记录的 `secret` 与 `R` 不同 → 跳过 `R` 并计数（`secret` 不可变）；否则写入 `R` 的载荷，`rev = max(now_ms, R.rev + 1, 本机记录.rev + 1)`、`by = self`（本机是墓碑时即恢复）。
  2. 本机该 scope 中 `id` 不在文件里的每条 live 记录 → 写为墓碑（`rev = max(now_ms, old.rev + 1)`、`by = self`）。
  3. 执行 §18.6 归一化；全部变更作为本机修改参与同步（§18.8.4）。

  文件没有覆盖的 scope 保持原样（不含 `"k"` 的文件不会删除本机的机密条目）。导入先应用删除及已有 live ID 的更新，再分别按 ID 升序加入新 live Group 和 Item。Item 上限计算时包含文件未覆盖 scope 的本机 live 记录。超限的新增或复活记录按 `limit_exceeded` 跳过并计数。导入前 UI MUST 显示将恢复与将删除的条数并要求确认；设备在同步组中时还要说明「删除会同步到其他设备」。导入不经过本机的 §18.9 闸门（那是用户确认过的本机操作），但其他设备收到这批删除时照常经过各自的闸门。未启用 `k` 的设备导入的机密条目只留在本机。

**跨平台原语**（补充 §13）：

| 原语 | Swift（macOS / iOS） | C# / .NET Framework 4.8 | Android API 26 | Go 1.22 |
|---|---|---|---|---|
| PBKDF2-HMAC-SHA256 | CommonCrypto `CCKeyDerivationPBKDF`（`kCCPBKDF2` + `kCCPRFHmacAlgSHA256`；CryptoKit 无 PBKDF2） | `new Rfc2898DeriveBytes(pwBytes, salt, 600000, HashAlgorithmName.SHA256)`（4.7.2+；先 NFC 再取 UTF-8 `byte[]`） | `SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256")` + `PBEKeySpec(char[], salt, 600000, 256)`（先 NFC；该实现按 UTF-8 编码 `char[]`，以向量 V3 验证） | 手写（`crypto/pbkdf2` 需 Go 1.24；参考实现见 `relay/internal/pinsync`） |
| NFC | `precomposedStringWithCanonicalMapping` | `string.Normalize(NormalizationForm.FormC)` | `java.text.Normalizer.normalize(s, Form.NFC)` | —（参考实现接收已规范化的字节） |
| AES-256-GCM + AAD | 同 §13 | 同 §13 | 同 §13 | 同 §13 |

### 18.14 测试向量（`spec/pin-sync-vectors.json`）

PinSync 的规范向量在 **`spec/pin-sync-vectors.json`**（schema `polaclip-pinsync-vectors/1`），由 Go 参考实现 `relay/internal/pinsync` 生成并校验（`go test ./internal/pinsync`；`-run TestVectors -update` 重新生成）。**四端 MUST 在单元测试中读取该文件并逐项比对**，不得各自抄写期望值。

| 文件成员 | 覆盖 | 逐字节一致的输出 |
|---|---|---|
| `digest`（D1–D7） | `c` / `k` 的空、非空、含墓碑、floor 及 UTF-8 内容哈希 | `lines`、`canonical`、`n`、`h` |
| `merge`（M1–M20） | `rev` 胜出；`rev` 相等时 `by` 胜出；同版本无操作；墓碑胜旧编辑；新编辑复活旧墓碑；Group LWW；未来时钟护栏（`+600000` 接受 / `+600001` 忽略）；`k` 关闭时丢弃；`secret` 不可变；逐条丢弃不合法记录；content hash 决胜；floor 阻止复活；全局 live 上限下的双向收敛；拒绝未来 `fc` / `fk` | `expect`、`drops` |
| `orphan`（O1） | 分组墓碑 → 条目有效分组为 `common`（记录不改写）；分组复活后归位 | `effective`、`digests` |
| `scope_move`（X1–X3） | `c → k`、`k → c` 换 `id` + 旧 `id` 墓碑；写入端时钟落后时 `rev = old.rev + 1` | 两条记录、移动前后两个 scope 的 digest |
| `dedup`（U1–U3） | 同组同文去重：较大 `id` 成墓碑、`rev = max + 1`、`by = PIN_SYSTEM_BY`；三重重复；不同 `gid` / 文本字节 / scope 不算重复 | `expect`、`synthesized` |
| `tombstone_gc`（T1–T4） | 每 scope 500 条；floor 同 revision 墓碑全部裁掉；较旧 live 记录提升 | 被裁 ID、裁剪前后 digest、floor、提升后的 live 记录 |
| `bulk_gate` | 22 行 `(L, D) → triggered` 真值表；B1 触发（墓碑隔离、其余照常合并）、B2 低于阈值、B3 只计实际胜出的删除、B4 隔离 floor 引起的删除 | `triggered`、`quarantined`、`expect` |
| `wire` | 三种消息体的参考编码、内层 header、桶大小；用 §14 K2 加密的两条完整信封（广播 / 定向） | `header_json`、`aad`、`ciphertext`、`inner_padded_len`（消息体成员顺序不作要求） |
| `pcvault` | **精确 600,000 次迭代**的完整文件（含非 ASCII 口令与 NFD 输入）；`iterations = 1` / `4096` 的 PBKDF2 原语向量（仅用于快速单测，文件读取端仍 MUST 拒绝 `iterations < 600000`）；N1–N10 负向（错口令、未做 NFC、密文翻转、迭代数被改、迭代数过低、`v = 2`、多余成员、带 padding 的 b64、其他成员名、迭代数过高） | `key_hex`、`aad`、`file`、解密出的 `plaintext` |

relay 侧的行为由 `relay/cmd/polaclip-relay/pinsync_test.go` 固定：PinSync 形态的信封实时送达在线对端，且**从不**出现在 `/api/history`、`GET /api/clip`、`/api/history/{id}/raw` 与 catch-up 中；超过 history 容量的 PinSync 突发不会挤掉真实历史。

### 18.15 残余风险（并入 §17.1 R11–R13）

- **元数据**：relay 可见 PinSync 流量的时间、定向关系与按桶取整的大小，看不到任何明文（§1.3）。
- **墓碑裁剪后的复活**：N2 推进的 floor 会阻止离线副本重新引入 floor 覆盖的旧版本（§17.1 R11）。
- **被踢设备与机密条目**：scope `k` 的擦除依赖被踢设备在线且诚实；已同步出去的机密无法收回。
- **组内信任**：任何当前成员都能以任意 `by` 写入记录（同 R3），并能让自己被标记为启用 `k`；PinSync 不提供成员间的访问控制，批量删除闸（§18.9）只防误操作级别的破坏。
- **时钟**：`rev` 取自各设备校正后的时钟；时钟快于他人（≤ 10 分钟）的设备在并发编辑中更容易胜出，超过 10 分钟的写入在追上之前被其他设备忽略。
