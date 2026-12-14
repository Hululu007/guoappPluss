package core

import (
	"bytes"
	"crypto/ed25519"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"sort"
	"strings"
)

// 模块索引（index.json）Ed25519 签名验签。
//
// 索引文件形态：在原有 {format, modules} 顶层对象上增加 signature 字段：
//
//	"signature": {
//	  "algorithm": "ed25519",
//	  "keyId": "guoapp-index-2026",
//	  "value": "<64 字节签名的标准 base64>"
//	}
//
// 被签载荷 = "guoapp-module-index-v1\n" + 去掉 signature 字段后的
// 规范化 JSON（对象键按字典序、无空白、UTF-8、数字保留原文、
// 字符串按 Go encoding/json 且不转义 <>& 的规则编码）。
// 密钥生成、签名与发布顺序见 docs/module-index-signing.md；
// 私钥只保存在发布者手里，绝不进仓库。
//
// 兼容策略：
//   - 带签名：必须用内置可信公钥验签通过，未知 keyId、算法不对、
//     签名损坏或验签失败一律拒绝该来源（不降级为未签名接受）。
//     例外：本机一把可信公钥都还没内置时（签名框架先行、公钥未填），
//     带签名索引按 unverifiable 接受并提示，让发布者可以先签索引、
//     再发带公钥的应用，不出现官方索引被拒的窗口。
//   - 无签名：第三方/个人仓库接受但标记 unsigned 并给用户可见提示；
//     官方仓库在内置了可信公钥之后强制要求签名（无签名拒绝），
//     在此之前同样接受并提示，避免公钥未就绪时把官方索引锁死。
type moduleIndexSignatureStatus string

const (
	moduleIndexUnsigned     moduleIndexSignatureStatus = "unsigned"
	moduleIndexVerified     moduleIndexSignatureStatus = "verified"
	moduleIndexUnverifiable moduleIndexSignatureStatus = "unverifiable"
)

// moduleIndexPublicKeys 内置可信公钥：keyId -> 32 字节原始公钥的标准 base64。
//
// TODO(发布签名索引前)：按 docs/module-index-signing.md 生成密钥对，
// 把公钥填到这里并先随应用发布一版，确认用户升级后再给官方
// index.json 加签名；顺序反了会导致旧版应用拒绝官方索引。
var moduleIndexPublicKeys = map[string]string{
	// "guoapp-index-2026": "<base64 公钥>",
}

// moduleIndexPublicKeysEnv 允许自建仓库/测试注入额外可信公钥，
// 格式 "keyId=base64公钥,keyId2=base64公钥2"。能改环境变量的人
// 本就能控制进程，不构成新的信任边界；官方公钥仍以内置表为准。
const moduleIndexPublicKeysEnv = "GUOAPP_MODULE_INDEX_PUBKEYS"

const moduleIndexOfficialURL = "https://raw.githubusercontent.com/guoapp-modules/index/main/index.json"

const moduleIndexSignatureDomain = "guoapp-module-index-v1\n"

func trustedModuleIndexKeys() map[string]ed25519.PublicKey {
	keys := map[string]ed25519.PublicKey{}
	add := func(keyID, encoded string) {
		raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(encoded))
		if err == nil && len(raw) == ed25519.PublicKeySize && strings.TrimSpace(keyID) != "" {
			keys[strings.TrimSpace(keyID)] = ed25519.PublicKey(raw)
		}
	}
	for keyID, encoded := range moduleIndexPublicKeys {
		add(keyID, encoded)
	}
	for _, pair := range strings.Split(os.Getenv(moduleIndexPublicKeysEnv), ",") {
		if keyID, encoded, ok := strings.Cut(pair, "="); ok {
			add(keyID, encoded)
		}
	}
	return keys
}

// moduleIndexRequiresSignature 官方仓库（默认地址或显式选中官方地址）
// 在已有可信公钥时强制签名；第三方仓库不强制，只做未签名提示。
func moduleIndexRequiresSignature(selected string) bool {
	selected = strings.TrimSpace(selected)
	if selected != "" && selected != moduleIndexOfficialURL {
		return false
	}
	return len(trustedModuleIndexKeys()) > 0
}

// verifyModuleIndexSignature 校验 raw 的 signature 字段。
// 返回状态：verified / unsigned；带签名但验不过时返回错误。
// requireSignature 为真时无签名也返回错误。
func verifyModuleIndexSignature(raw []byte, requireSignature bool) (moduleIndexSignatureStatus, error) {
	raw = trimJSONBOM(raw)
	if strings.HasPrefix(strings.TrimSpace(string(raw)), "[") {
		// 顶层数组形态无处放签名，按未签名处理（强制签名
		// 的官方源仍拒绝），不降级已签名来源的校验。
		if requireSignature {
			return "", errors.New("官方模块索引未签名，已拒绝；请等待发布者签名或更新应用")
		}
		return moduleIndexUnsigned, nil
	}
	decoder := json.NewDecoder(bytes.NewReader(raw))
	decoder.UseNumber()
	var document map[string]any
	if err := decoder.Decode(&document); err != nil || document == nil {
		return "", errors.New("索引格式无效")
	}
	signatureRaw, present := document["signature"]
	if !present || signatureRaw == nil {
		if requireSignature {
			return "", errors.New("官方模块索引未签名，已拒绝；请等待发布者签名或更新应用")
		}
		return moduleIndexUnsigned, nil
	}
	signature, ok := signatureRaw.(map[string]any)
	if !ok {
		return "", errors.New("索引签名格式无效，已拒绝该来源")
	}
	// 字段别名/大小写宽松，验签本身不变：算法缺省按唯一
	// 支持的 ed25519 处理，写了别的算法仍拒绝。
	algorithm, _ := signature["algorithm"].(string)
	if algorithm == "" {
		algorithm, _ = signature["alg"].(string)
	}
	keyID, _ := signature["keyId"].(string)
	if keyID == "" {
		keyID, _ = signature["keyID"].(string)
	}
	if keyID == "" {
		keyID, _ = signature["kid"].(string)
	}
	value, _ := signature["value"].(string)
	if value == "" {
		value, _ = signature["sig"].(string)
	}
	if value == "" {
		value, _ = signature["signature"].(string)
	}
	if (algorithm != "" && !strings.EqualFold(algorithm, "ed25519")) ||
		strings.TrimSpace(keyID) == "" || strings.TrimSpace(value) == "" {
		return "", errors.New("索引签名格式无效，已拒绝该来源")
	}
	trustedKeys := trustedModuleIndexKeys()
	if len(trustedKeys) == 0 && !requireSignature {
		return moduleIndexUnverifiable, nil
	}
	key, trusted := trustedKeys[keyID]
	if !trusted {
		return "", fmt.Errorf("索引签名密钥不受信任（keyId=%s），已拒绝该来源；请更新应用", keyID)
	}
	sig, err := decodeModuleIndexSignature(value)
	if err != nil || len(sig) != ed25519.SignatureSize {
		return "", errors.New("索引签名损坏，已拒绝该来源")
	}
	payload, err := moduleIndexSigningPayload(document)
	if err != nil {
		return "", errors.New("索引格式无效")
	}
	if !ed25519.Verify(key, payload, sig) {
		return "", errors.New("索引签名校验失败，已拒绝该来源")
	}
	return moduleIndexVerified, nil
}

// ModuleIndexSigningPayload 返回 index.json 的待签载荷（去掉 signature
// 字段后的规范化 JSON 加域分隔前缀），供 native/cmd/signindex 签名时
// 与验签共用同一实现，避免两边规范化规则漂移。
func ModuleIndexSigningPayload(raw []byte) ([]byte, error) {
	decoder := json.NewDecoder(bytes.NewReader(trimJSONBOM(raw)))
	decoder.UseNumber()
	var document map[string]any
	if err := decoder.Decode(&document); err != nil || document == nil {
		return nil, errors.New("索引格式无效")
	}
	return moduleIndexSigningPayload(document)
}

func moduleIndexSigningPayload(document map[string]any) ([]byte, error) {
	withoutSignature := make(map[string]any, len(document))
	for key, value := range document {
		if key != "signature" {
			withoutSignature[key] = value
		}
	}
	canonical, err := canonicalModuleIndexJSON(withoutSignature)
	if err != nil {
		return nil, err
	}
	return append([]byte(moduleIndexSignatureDomain), canonical...), nil
}

func decodeModuleIndexSignature(value string) ([]byte, error) {
	value = strings.TrimSpace(value)
	// 标准/无填充/URL-safe base64 都认，解出字节后仍须
	// 通过 Ed25519 验签，编码写法不构成信任差异。
	for _, encoding := range []*base64.Encoding{
		base64.StdEncoding, base64.RawStdEncoding,
		base64.URLEncoding, base64.RawURLEncoding,
	} {
		if raw, err := encoding.DecodeString(value); err == nil {
			return raw, nil
		}
	}
	return nil, errors.New("签名不是有效的 base64")
}

// canonicalModuleIndexJSON 规范化 JSON：键字典序、无空白、数字保留原文。
// 签名方必须产出逐字节一致的载荷，规则见 docs/module-index-signing.md。
func canonicalModuleIndexJSON(value any) ([]byte, error) {
	var buffer bytes.Buffer
	if err := writeCanonicalModuleIndexJSON(&buffer, value); err != nil {
		return nil, err
	}
	return buffer.Bytes(), nil
}

func writeCanonicalModuleIndexJSON(buffer *bytes.Buffer, value any) error {
	switch typed := value.(type) {
	case nil:
		buffer.WriteString("null")
	case bool:
		if typed {
			buffer.WriteString("true")
		} else {
			buffer.WriteString("false")
		}
	case json.Number:
		buffer.WriteString(typed.String())
	case string:
		var encoded bytes.Buffer
		encoder := json.NewEncoder(&encoded)
		encoder.SetEscapeHTML(false)
		if err := encoder.Encode(typed); err != nil {
			return err
		}
		buffer.Write(bytes.TrimRight(encoded.Bytes(), "\n"))
	case []any:
		buffer.WriteByte('[')
		for index, item := range typed {
			if index > 0 {
				buffer.WriteByte(',')
			}
			if err := writeCanonicalModuleIndexJSON(buffer, item); err != nil {
				return err
			}
		}
		buffer.WriteByte(']')
	case map[string]any:
		keys := make([]string, 0, len(typed))
		for key := range typed {
			keys = append(keys, key)
		}
		sort.Strings(keys)
		buffer.WriteByte('{')
		for index, key := range keys {
			if index > 0 {
				buffer.WriteByte(',')
			}
			if err := writeCanonicalModuleIndexJSON(buffer, key); err != nil {
				return err
			}
			buffer.WriteByte(':')
			if err := writeCanonicalModuleIndexJSON(buffer, typed[key]); err != nil {
				return err
			}
		}
		buffer.WriteByte('}')
	default:
		return fmt.Errorf("不支持的 JSON 值 %T", value)
	}
	return nil
}
