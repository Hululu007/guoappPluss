package core

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"strings"
	"testing"
)

func signedModuleIndex(t *testing.T, private ed25519.PrivateKey, keyID string) []byte {
	t.Helper()
	hash := strings.Repeat("a", 64)
	unsigned, err := json.Marshal(map[string]any{
		"format": moduleIndexFormat,
		"modules": []moduleIndexEntry{
			{ID: "alpha", Name: "Alpha<测试>", Version: "1.0.0", API: 1, Repo: "guoapp-modules/alpha", Tag: "v1.0.0", SHA256: map[string]string{moduleManifest: hash, moduleEntry: hash}},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	payload, err := ModuleIndexSigningPayload(unsigned)
	if err != nil {
		t.Fatal(err)
	}
	var document map[string]any
	if err := json.Unmarshal(unsigned, &document); err != nil {
		t.Fatal(err)
	}
	document["signature"] = map[string]any{
		"algorithm": "ed25519",
		"keyId":     keyID,
		"value":     base64.StdEncoding.EncodeToString(ed25519.Sign(private, payload)),
	}
	signed, err := json.Marshal(document)
	if err != nil {
		t.Fatal(err)
	}
	return signed
}

func withModuleIndexKeys(t *testing.T, keys map[string]string) {
	t.Helper()
	previous := moduleIndexPublicKeys
	moduleIndexPublicKeys = keys
	t.Cleanup(func() { moduleIndexPublicKeys = previous })
}

func TestModuleIndexSignatureVerifiedAndTamperRejected(t *testing.T) {
	public, private, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	withModuleIndexKeys(t, map[string]string{"test-2026": base64.StdEncoding.EncodeToString(public)})
	signed := signedModuleIndex(t, private, "test-2026")

	entries, status, err := parseModuleIndexSigned(signed, true)
	if err != nil || status != moduleIndexVerified || len(entries) != 1 || entries[0].ID != "alpha" {
		t.Fatalf("signed = %+v, %s, %v", entries, status, err)
	}
	// 篡改模块清单后签名必须失效，且不降级为未签名接受。
	tampered := strings.Replace(string(signed), "guoapp-modules/alpha", "evil/alpha", 1)
	if _, _, err := parseModuleIndexSigned([]byte(tampered), false); err == nil || !strings.Contains(err.Error(), "签名校验失败") {
		t.Fatalf("tampered error = %v", err)
	}
	// 未知 keyId 拒绝。
	unknown := signedModuleIndex(t, private, "unknown-2099")
	if _, _, err := parseModuleIndexSigned(unknown, false); err == nil || !strings.Contains(err.Error(), "不受信任") {
		t.Fatalf("unknown key error = %v", err)
	}
	// 签名字段损坏拒绝，不当作未签名。
	var document map[string]any
	if err := json.Unmarshal(signed, &document); err != nil {
		t.Fatal(err)
	}
	document["signature"] = "oops"
	broken, _ := json.Marshal(document)
	if _, _, err := parseModuleIndexSigned(broken, false); err == nil || !strings.Contains(err.Error(), "签名格式无效") {
		t.Fatalf("broken signature error = %v", err)
	}
}

func TestModuleIndexSignedWithoutTrustedKeyIsUnverifiable(t *testing.T) {
	_, private, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	withModuleIndexKeys(t, map[string]string{})
	signed := signedModuleIndex(t, private, "future-2026")
	entries, status, err := parseModuleIndexSigned(signed, false)
	if err != nil || status != moduleIndexUnverifiable || len(entries) != 1 {
		t.Fatalf("unverifiable = %+v, %s, %v", entries, status, err)
	}
}

func TestModuleIndexUnsignedCompatibilityPolicy(t *testing.T) {
	hash := strings.Repeat("b", 64)
	unsigned, err := json.Marshal(map[string]any{
		"format":  moduleIndexFormat,
		"modules": []moduleIndexEntry{{ID: "alpha", Name: "Alpha", Version: "1.0.0", API: 1, Repo: "o/r", Tag: "v1.0.0", SHA256: map[string]string{moduleManifest: hash, moduleEntry: hash}}},
	})
	if err != nil {
		t.Fatal(err)
	}
	// 无签名 + 不强制（第三方仓库）：接受并标记 unsigned。
	entries, status, err := parseModuleIndexSigned(unsigned, false)
	if err != nil || status != moduleIndexUnsigned || len(entries) != 1 {
		t.Fatalf("unsigned = %+v, %s, %v", entries, status, err)
	}
	// 无签名 + 强制（官方仓库且已内置公钥）：拒绝。
	if _, _, err := parseModuleIndexSigned(unsigned, true); err == nil || !strings.Contains(err.Error(), "未签名") {
		t.Fatalf("required unsigned error = %v", err)
	}
	// 公钥未就绪时官方仓库不强制；填入公钥后官方强制、第三方不强制。
	withModuleIndexKeys(t, map[string]string{})
	if moduleIndexRequiresSignature("") || moduleIndexRequiresSignature(moduleIndexOfficialURL) {
		t.Fatal("official must not require signature before a trusted key is built in")
	}
	public, _, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	withModuleIndexKeys(t, map[string]string{"test-2026": base64.StdEncoding.EncodeToString(public)})
	if !moduleIndexRequiresSignature("") || !moduleIndexRequiresSignature(moduleIndexOfficialURL) {
		t.Fatal("official must require signature once a trusted key is built in")
	}
	if moduleIndexRequiresSignature("https://raw.githubusercontent.com/1021419217/xg-modules/main/index.json") {
		t.Fatal("third-party index must stay unsigned-tolerant")
	}
}

func TestModuleIndexSigningPayloadCanonical(t *testing.T) {
	// 键序、空白、数字写法之外的差异不应改变载荷；signature 字段不进载荷。
	a, err := ModuleIndexSigningPayload([]byte(`{"modules":[],"format":1,"signature":{"algorithm":"ed25519","keyId":"x","value":"y"}}`))
	if err != nil {
		t.Fatal(err)
	}
	b, err := ModuleIndexSigningPayload([]byte("{ \"format\" : 1, \"modules\" : [ ] }"))
	if err != nil {
		t.Fatal(err)
	}
	if string(a) != string(b) || string(a) != moduleIndexSignatureDomain+`{"format":1,"modules":[]}` {
		t.Fatalf("payload a=%q b=%q", a, b)
	}
}
