# 模块索引 Ed25519 签名

在线模块索引 `index.json`（官方仓库 `guoapp-modules/index` 及各镜像）
带 Ed25519 签名后，应用在解析前验签：清单被镜像/代理/仓库账号篡改时
直接拒绝该来源，不会把篡改后的模块清单（repo/tag/sha256）当可信来源安装。

## 索引格式

在原有顶层对象上增加 `signature` 字段，其余字段不变：

```json
{
  "format": 1,
  "modules": [ ... ],
  "signature": {
    "algorithm": "ed25519",
    "keyId": "guoapp-index-2026",
    "value": "<64 字节签名的标准 base64>"
  }
}
```

被签载荷 = `guoapp-module-index-v1\n` + 去掉 `signature` 字段后的
规范化 JSON：对象键按字典序、无空白、UTF-8、数字保留原文、
字符串按 Go `encoding/json` 且不转义 `<>&` 的规则编码。
签名与验签共用同一实现（`native/core/module_index_signature.go` 的
`ModuleIndexSigningPayload`），不要另写规范化逻辑。

## 应用侧兼容策略

- 带签名：必须用内置可信公钥（`moduleIndexPublicKeys`）验签通过。
  未知 `keyId`、算法不对、签名损坏、验签失败，一律拒绝该来源，
  不降级为未签名接受；镜像竞速会继续试其它镜像。
  例外：本机一把可信公钥都还没内置时按 `unverifiable` 接受并提示
  （签名框架先行阶段，见首次启用顺序）。
- 无签名：
  - 第三方/个人仓库（如 xg-modules）：接受，模块页显示
    「当前在线仓库索引未签名…」提示（`indexSignature: "unsigned"`）。
  - 官方仓库（默认地址或显式选中官方地址）：内置可信公钥就绪后
    强制要求签名，无签名拒绝；公钥未就绪前接受并同样提示，
    避免把官方索引锁死。
- 自建仓库/测试可用环境变量注入额外可信公钥：
  `GUOAPP_MODULE_INDEX_PUBKEYS="keyId=base64公钥,keyId2=base64公钥2"`。

## 首次启用（顺序不能反）

1. 生成密钥对（在发布者本机，仓库目录外）：

   ```sh
   cd native
   go run ./cmd/signindex keygen -key ~/guoapp-index-2026.key -key-id guoapp-index-2026
   ```

   私钥文件为 base64 私钥、权限 `0600`，工具拒绝覆盖已有文件。
   私钥离线备份（如密码管理器/硬件介质），**绝不进仓库、不进
   CI 明文变量、不发聊天**；泄露即按下面轮换流程处理。
2. 先给官方 `index.json` 签名并发布到索引仓库（镜像自动同步）：

   ```sh
   cd native
   go run ./cmd/signindex sign -key ~/guoapp-index-2026.key \
     -key-id guoapp-index-2026 -in index.json -out index.json
   go run ./cmd/signindex verify -pubkey <base64公钥> -in index.json
   ```

   旧版应用不认识 `signature` 字段、直接忽略；带验签框架但还没
   内置公钥的版本按 `unverifiable` 接受并提示。两个阶段都不会
   把官方索引锁死。
3. 再把工具打印的公钥一行填进
   `native/core/module_index_signature.go` 的 `moduleIndexPublicKeys`，
   随应用发布。此后官方仓库强制签名：索引若退回未签名，新版应用
   会拒绝，所以第 2 步的签名不能撤。
4. 之后每次更新索引（增删模块、改版本/sha256）都必须重新签名；
   改了内容不重签，应用会报「索引签名校验失败」并拒绝。

## 密钥轮换

1. 生成新密钥对（新 `keyId`，如 `guoapp-index-2027`）。
2. 应用内置公钥表同时保留新旧两把公钥，发布一版。
3. 用新私钥签索引；确认无误后，下一版应用移除旧公钥。
4. 私钥疑似泄露时跳过等待：立即用新钥签索引并发布移除旧公钥的
   应用版本；旧版应用在升级前仍信任旧钥，只能靠发版公告提示升级。
