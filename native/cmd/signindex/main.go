// signindex 给模块索引 index.json 生成 Ed25519 密钥对、签名与验签。
//
// 用法（在 native/ 目录下）：
//
//	go run ./cmd/signindex keygen -key <私钥文件> [-key-id guoapp-index-2026]
//	go run ./cmd/signindex sign -key <私钥文件> -key-id <id> -in index.json -out index.json
//	go run ./cmd/signindex verify -pubkey <base64公钥> -in index.json
//
// 私钥文件内容为 base64 的 64 字节 Ed25519 私钥（或 32 字节种子），
// 权限 0600。私钥只保存在发布者本机/密钥管理服务，绝不进仓库、
// 不进 CI 明文变量；流程见 docs/module-index-signing.md。
package main

import (
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"strings"

	"duanjuapp/native/core"
)

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	var err error
	switch os.Args[1] {
	case "keygen":
		err = keygen(os.Args[2:])
	case "sign":
		err = sign(os.Args[2:])
	case "verify":
		err = verify(os.Args[2:])
	default:
		usage()
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "signindex:", err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, "用法：signindex <keygen|sign|verify> [参数]，见 docs/module-index-signing.md")
	os.Exit(2)
}

func keygen(args []string) error {
	flags := flag.NewFlagSet("keygen", flag.ContinueOnError)
	keyPath := flags.String("key", "", "私钥输出文件（不存在才写，权限 0600）")
	keyID := flags.String("key-id", "guoapp-index-2026", "keyId，填进应用内置公钥表与索引 signature 字段")
	if err := flags.Parse(args); err != nil {
		return err
	}
	if *keyPath == "" {
		return fmt.Errorf("缺少 -key 私钥文件路径")
	}
	public, private, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return err
	}
	file, err := os.OpenFile(*keyPath, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return fmt.Errorf("写私钥文件失败（已存在则拒绝覆盖）: %w", err)
	}
	if _, err := file.WriteString(base64.StdEncoding.EncodeToString(private) + "\n"); err != nil {
		file.Close()
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	fmt.Printf("私钥已写到 %s（0600，请离线备份，勿进仓库）\n", *keyPath)
	fmt.Printf("把下面一行填进 native/core/module_index_signature.go 的 moduleIndexPublicKeys：\n")
	fmt.Printf("\t%q: %q,\n", *keyID, base64.StdEncoding.EncodeToString(public))
	return nil
}

func loadPrivateKey(path string) (ed25519.PrivateKey, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	decoded, err := base64.StdEncoding.DecodeString(strings.TrimSpace(string(raw)))
	if err != nil {
		return nil, fmt.Errorf("私钥文件不是 base64: %w", err)
	}
	switch len(decoded) {
	case ed25519.PrivateKeySize:
		return ed25519.PrivateKey(decoded), nil
	case ed25519.SeedSize:
		return ed25519.NewKeyFromSeed(decoded), nil
	default:
		return nil, fmt.Errorf("私钥长度 %d 不对，应为 %d（私钥）或 %d（种子）", len(decoded), ed25519.PrivateKeySize, ed25519.SeedSize)
	}
}

func sign(args []string) error {
	flags := flag.NewFlagSet("sign", flag.ContinueOnError)
	keyPath := flags.String("key", "", "私钥文件")
	keyID := flags.String("key-id", "", "keyId，必须与应用内置公钥表一致")
	inPath := flags.String("in", "", "待签 index.json")
	outPath := flags.String("out", "", "签名后输出路径（可与 -in 相同）")
	if err := flags.Parse(args); err != nil {
		return err
	}
	if *keyPath == "" || *keyID == "" || *inPath == "" || *outPath == "" {
		return fmt.Errorf("sign 需要 -key、-key-id、-in、-out 四个参数")
	}
	private, err := loadPrivateKey(*keyPath)
	if err != nil {
		return err
	}
	raw, err := os.ReadFile(*inPath)
	if err != nil {
		return err
	}
	payload, err := core.ModuleIndexSigningPayload(raw)
	if err != nil {
		return err
	}
	decoder := json.NewDecoder(bytes.NewReader(raw))
	decoder.UseNumber()
	var document map[string]any
	if err := decoder.Decode(&document); err != nil || document == nil {
		return fmt.Errorf("索引格式无效")
	}
	document["signature"] = map[string]any{
		"algorithm": "ed25519",
		"keyId":     *keyID,
		"value":     base64.StdEncoding.EncodeToString(ed25519.Sign(private, payload)),
	}
	encoded, err := json.MarshalIndent(document, "", "  ")
	if err != nil {
		return err
	}
	if err := os.WriteFile(*outPath, append(encoded, '\n'), 0o644); err != nil {
		return err
	}
	fmt.Printf("已签名 %s -> %s（keyId=%s）\n", *inPath, *outPath, *keyID)
	return nil
}

func verify(args []string) error {
	flags := flag.NewFlagSet("verify", flag.ContinueOnError)
	pubkey := flags.String("pubkey", "", "base64 公钥")
	inPath := flags.String("in", "", "index.json")
	if err := flags.Parse(args); err != nil {
		return err
	}
	if *pubkey == "" || *inPath == "" {
		return fmt.Errorf("verify 需要 -pubkey 与 -in")
	}
	public, err := base64.StdEncoding.DecodeString(strings.TrimSpace(*pubkey))
	if err != nil || len(public) != ed25519.PublicKeySize {
		return fmt.Errorf("公钥不是 32 字节原始公钥的 base64")
	}
	raw, err := os.ReadFile(*inPath)
	if err != nil {
		return err
	}
	var document struct {
		Signature *struct {
			Algorithm string `json:"algorithm"`
			KeyID     string `json:"keyId"`
			Value     string `json:"value"`
		} `json:"signature"`
	}
	if err := json.Unmarshal(raw, &document); err != nil {
		return fmt.Errorf("索引格式无效")
	}
	if document.Signature == nil {
		return fmt.Errorf("索引未签名")
	}
	if document.Signature.Algorithm != "ed25519" {
		return fmt.Errorf("签名算法 %q 不支持", document.Signature.Algorithm)
	}
	sig, err := base64.StdEncoding.DecodeString(document.Signature.Value)
	if err != nil || len(sig) != ed25519.SignatureSize {
		return fmt.Errorf("签名损坏")
	}
	payload, err := core.ModuleIndexSigningPayload(raw)
	if err != nil {
		return err
	}
	if !ed25519.Verify(ed25519.PublicKey(public), payload, sig) {
		return fmt.Errorf("签名校验失败（keyId=%s）", document.Signature.KeyID)
	}
	fmt.Printf("签名有效（keyId=%s）\n", document.Signature.KeyID)
	return nil
}
