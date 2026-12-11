package service

import (
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"math/big"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/mhsanaei/3x-ui/v2/logger"
	"github.com/mhsanaei/3x-ui/v2/util/random"
)

// Hy2Config is persisted in the cert volume (hy2.json) so it survives
// container rebuilds. The same file is read by the Clash subscription
// exporter, keeping panel state and subscription in sync.
type Hy2Config struct {
	Name         string `json:"name"`
	Port         int    `json:"port"`
	Password     string `json:"password"`
	SNI          string `json:"sni"`
	ObfsPassword string `json:"obfsPassword,omitempty"`
	Enabled      *bool  `json:"enabled,omitempty"`
	CertFile     string `json:"certFile,omitempty"`
	KeyFile      string `json:"keyFile,omitempty"`
}

func (c *Hy2Config) IsEnabled() bool { return c.Enabled == nil || *c.Enabled }

type Hy2Status struct {
	Config       Hy2Config `json:"config"`
	Running      bool      `json:"running"`
	PID          int       `json:"pid,omitempty"`
	BinaryExists bool      `json:"binaryExists"`
	BinaryPath   string    `json:"binaryPath"`
	LastError    string    `json:"lastError,omitempty"`
	StartedAt    string    `json:"startedAt,omitempty"`
}

type hy2Manager struct {
	mu        sync.Mutex
	cmd       *exec.Cmd
	stopping  bool
	lastError string
	startedAt time.Time
}

var hy2Mgr = &hy2Manager{}

func hy2ParamsPath() string {
	if p := os.Getenv("XUI_HY2_PARAMS_FILE"); p != "" {
		return p
	}
	return "/root/cert/hy2.json"
}

func hy2BinaryPath() string {
	if p := os.Getenv("XUI_HY2_BINARY"); p != "" {
		return p
	}
	for _, p := range []string{"/app/hysteria", "/opt/hysteria-psd/hysteria"} {
		if st, err := os.Stat(p); err == nil && !st.IsDir() {
			return p
		}
	}
	return "/app/hysteria"
}

func defaultHy2Config() Hy2Config {
	enabled := true
	return Hy2Config{
		Name:     "PSD-HY2-8444",
		Port:     8444,
		Password: random.Seq(24),
		SNI:      "www.yahoo.com",
		Enabled:  &enabled,
	}
}

// LoadHy2Config reads the persisted config, creating a default one on
// first run when the hysteria binary is present (fresh install).
func LoadHy2Config() (Hy2Config, error) {
	path := hy2ParamsPath()
	data, err := os.ReadFile(path)
	if err != nil {
		if !os.IsNotExist(err) {
			return Hy2Config{}, err
		}
		cfg := defaultHy2Config()
		if err := SaveHy2Config(cfg); err != nil {
			return cfg, err
		}
		return cfg, nil
	}
	var cfg Hy2Config
	if err := json.Unmarshal(data, &cfg); err != nil {
		return Hy2Config{}, fmt.Errorf("hy2.json 解析失败: %w", err)
	}
	if cfg.Port == 0 {
		cfg.Port = 8444
	}
	if cfg.Name == "" {
		cfg.Name = fmt.Sprintf("PSD-HY2-%d", cfg.Port)
	}
	if cfg.SNI == "" {
		cfg.SNI = "www.yahoo.com"
	}
	return cfg, nil
}

func SaveHy2Config(cfg Hy2Config) error {
	if err := ValidateHy2Config(cfg); err != nil {
		return err
	}
	path := hy2ParamsPath()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	data, err := json.Marshal(cfg)
	if err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func ValidateHy2Config(cfg Hy2Config) error {
	if cfg.Port < 1 || cfg.Port > 65535 {
		return errors.New("HY2 端口必须在 1-65535 之间")
	}
	if strings.TrimSpace(cfg.Password) == "" {
		return errors.New("HY2 密码不能为空")
	}
	if strings.ContainsAny(cfg.Password, "\n\r\"'") || strings.ContainsAny(cfg.ObfsPassword, "\n\r\"'") {
		return errors.New("HY2 密码/混淆密码不能包含引号或换行")
	}
	if cfg.SNI == "" || strings.ContainsAny(cfg.SNI, " \n\r/") {
		return errors.New("HY2 SNI 格式不正确")
	}
	return nil
}

func hy2CertPaths(cfg Hy2Config) (string, string) {
	dir := filepath.Dir(hy2ParamsPath())
	cert := cfg.CertFile
	if cert == "" {
		cert = filepath.Join(dir, "hy2.crt")
	}
	key := cfg.KeyFile
	if key == "" {
		key = filepath.Join(dir, "hy2.key")
	}
	return cert, key
}

// EnsureHy2Cert generates a self-signed cert for the SNI when missing
// or when force is set (panel "重新生成证书").
func EnsureHy2Cert(cfg Hy2Config, force bool) error {
	certPath, keyPath := hy2CertPaths(cfg)
	if !force {
		if _, err := os.Stat(certPath); err == nil {
			if _, err := os.Stat(keyPath); err == nil {
				return nil
			}
		}
	}
	priv, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		return err
	}
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 128))
	if err != nil {
		return err
	}
	tmpl := x509.Certificate{
		SerialNumber: serial,
		Subject:      pkix.Name{CommonName: cfg.SNI},
		DNSNames:     []string{cfg.SNI},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(10 * 365 * 24 * time.Hour),
		KeyUsage:     x509.KeyUsageKeyEncipherment | x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, &tmpl, &tmpl, &priv.PublicKey, priv)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(certPath), 0o755); err != nil {
		return err
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "RSA PRIVATE KEY", Bytes: x509.MarshalPKCS1PrivateKey(priv)})
	if err := os.WriteFile(certPath, certPEM, 0o644); err != nil {
		return err
	}
	return os.WriteFile(keyPath, keyPEM, 0o600)
}

// RenderHy2ServerConfig builds the official hysteria server YAML.
// Outbound is pinned to the panel Mixed inbound on 127.0.0.1:11080 so
// HY2 traffic follows the VPNGate residential tunnel, same exit as
// the Reality inbound.
func RenderHy2ServerConfig(cfg Hy2Config) string {
	certPath, keyPath := hy2CertPaths(cfg)
	var b strings.Builder
	fmt.Fprintf(&b, "listen: :%d\n", cfg.Port)
	fmt.Fprintf(&b, "tls:\n  cert: %s\n  key: %s\n", certPath, keyPath)
	if cfg.ObfsPassword != "" {
		fmt.Fprintf(&b, "obfs:\n  type: salamander\n  salamander:\n    password: %q\n", cfg.ObfsPassword)
	}
	fmt.Fprintf(&b, "auth:\n  type: password\n  password: %q\n", cfg.Password)
	b.WriteString("masquerade:\n  type: proxy\n  proxy:\n    url: https://www.yahoo.com\n    rewriteHost: true\n")
	b.WriteString("outbounds:\n  - name: tunnel\n    type: socks5\n    socks5:\n      addr: 127.0.0.1:11080\n")
	b.WriteString("acl:\n  inline:\n    - tunnel(all)\n")
	return b.String()
}

func hy2ServerConfigPath() string {
	return filepath.Join(filepath.Dir(hy2ParamsPath()), "hy2-config.yaml")
}

func (m *hy2Manager) startLocked(cfg Hy2Config) error {
	bin := hy2BinaryPath()
	if _, err := os.Stat(bin); err != nil {
		m.lastError = "未找到 hysteria 二进制: " + bin
		return errors.New(m.lastError)
	}
	if err := EnsureHy2Cert(cfg, false); err != nil {
		m.lastError = err.Error()
		return err
	}
	cfgPath := hy2ServerConfigPath()
	if err := os.WriteFile(cfgPath, []byte(RenderHy2ServerConfig(cfg)), 0o600); err != nil {
		m.lastError = err.Error()
		return err
	}
	cmd := exec.Command(bin, "server", "-c", cfgPath)
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	if err := cmd.Start(); err != nil {
		m.lastError = err.Error()
		return err
	}
	m.cmd = cmd
	m.stopping = false
	m.lastError = ""
	m.startedAt = time.Now()
	logger.Infof("HY2 service started (pid %d, UDP %d)", cmd.Process.Pid, cfg.Port)
	go m.watch(cmd)
	return nil
}

func (m *hy2Manager) watch(cmd *exec.Cmd) {
	err := cmd.Wait()
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.cmd != cmd {
		return
	}
	m.cmd = nil
	if m.stopping {
		return
	}
	if err != nil {
		m.lastError = err.Error()
	}
	logger.Warningf("HY2 service exited (%v), restarting in 3s", err)
	go func() {
		time.Sleep(3 * time.Second)
		m.mu.Lock()
		defer m.mu.Unlock()
		if m.cmd != nil || m.stopping {
			return
		}
		cfg, err := LoadHy2Config()
		if err != nil || !cfg.IsEnabled() {
			return
		}
		_ = m.startLocked(cfg)
	}()
}

func (m *hy2Manager) stopLocked() {
	m.stopping = true
	if m.cmd != nil && m.cmd.Process != nil {
		_ = m.cmd.Process.Kill()
		m.cmd = nil
	}
}

// StartHy2Service is called on panel boot; failures only log, the
// panel must come up even when HY2 cannot.
func StartHy2Service() {
	cfg, err := LoadHy2Config()
	if err != nil {
		logger.Warning("HY2 config load failed:", err)
		return
	}
	if !cfg.IsEnabled() {
		logger.Info("HY2 service disabled in config, not starting")
		return
	}
	hy2Mgr.mu.Lock()
	defer hy2Mgr.mu.Unlock()
	if hy2Mgr.cmd != nil {
		return
	}
	if err := hy2Mgr.startLocked(cfg); err != nil {
		logger.Warning("HY2 service start failed:", err)
	}
}

func StopHy2Service() {
	hy2Mgr.mu.Lock()
	defer hy2Mgr.mu.Unlock()
	hy2Mgr.stopLocked()
}

// ApplyHy2Config validates, persists and restarts HY2 with new config.
func ApplyHy2Config(cfg Hy2Config) (Hy2Status, error) {
	if cfg.Name == "" {
		cfg.Name = fmt.Sprintf("PSD-HY2-%d", cfg.Port)
	}
	if err := SaveHy2Config(cfg); err != nil {
		return GetHy2Status(), err
	}
	hy2Mgr.mu.Lock()
	defer hy2Mgr.mu.Unlock()
	hy2Mgr.stopLocked()
	// Give the UDP socket a moment to release before rebinding.
	time.Sleep(300 * time.Millisecond)
	if cfg.IsEnabled() {
		if err := hy2Mgr.startLocked(cfg); err != nil {
			return hy2StatusLocked(cfg), err
		}
	}
	return hy2StatusLocked(cfg), nil
}

func RestartHy2Service() (Hy2Status, error) {
	cfg, err := LoadHy2Config()
	if err != nil {
		return GetHy2Status(), err
	}
	return ApplyHy2Config(cfg)
}

func hy2StatusLocked(cfg Hy2Config) Hy2Status {
	bin := hy2BinaryPath()
	_, statErr := os.Stat(bin)
	st := Hy2Status{
		Config:       cfg,
		BinaryExists: statErr == nil,
		BinaryPath:   bin,
		LastError:    hy2Mgr.lastError,
	}
	if hy2Mgr.cmd != nil && hy2Mgr.cmd.Process != nil {
		st.Running = true
		st.PID = hy2Mgr.cmd.Process.Pid
		st.StartedAt = hy2Mgr.startedAt.Format(time.RFC3339)
	}
	return st
}

func GetHy2Status() Hy2Status {
	cfg, err := LoadHy2Config()
	if err != nil {
		cfg = defaultHy2Config()
		hy2Mgr.mu.Lock()
		defer hy2Mgr.mu.Unlock()
		st := hy2StatusLocked(cfg)
		st.LastError = err.Error()
		return st
	}
	hy2Mgr.mu.Lock()
	defer hy2Mgr.mu.Unlock()
	return hy2StatusLocked(cfg)
}
