package service

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestValidateHy2Config(t *testing.T) {
	enabled := true
	good := Hy2Config{Name: "PSD-HY2-8444", Port: 8444, Password: "abc123", SNI: "www.yahoo.com", Enabled: &enabled}
	if err := ValidateHy2Config(good); err != nil {
		t.Fatalf("good config rejected: %v", err)
	}
	bad := good
	bad.Port = 70000
	if err := ValidateHy2Config(bad); err == nil {
		t.Fatal("bad port accepted")
	}
	bad = good
	bad.Password = ""
	if err := ValidateHy2Config(bad); err == nil {
		t.Fatal("empty password accepted")
	}
}

func TestRenderHy2ServerConfigObfs(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("XUI_HY2_PARAMS_FILE", filepath.Join(dir, "hy2.json"))
	cfg := Hy2Config{Port: 8444, Password: "pw", SNI: "www.yahoo.com", ObfsPassword: "obfs-pw"}
	out := RenderHy2ServerConfig(cfg)
	for _, want := range []string{"listen: :8444", "type: salamander", "127.0.0.1:11080", "tunnel(all)"} {
		if !strings.Contains(out, want) {
			t.Fatalf("rendered config missing %q:\n%s", want, out)
		}
	}
	cfg.ObfsPassword = ""
	if strings.Contains(RenderHy2ServerConfig(cfg), "salamander") {
		t.Fatal("obfs rendered without password")
	}
}

func TestHy2ConfigRoundTripAndCert(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("XUI_HY2_PARAMS_FILE", filepath.Join(dir, "hy2.json"))
	cfg, err := LoadHy2Config()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.Port != 8444 || cfg.Password == "" || !cfg.IsEnabled() {
		t.Fatalf("unexpected default config: %+v", cfg)
	}
	cfg.ObfsPassword = "obfs123"
	if err := SaveHy2Config(cfg); err != nil {
		t.Fatal(err)
	}
	again, err := LoadHy2Config()
	if err != nil || again.ObfsPassword != "obfs123" || again.Password != cfg.Password {
		t.Fatalf("round trip mismatch: %+v err=%v", again, err)
	}
	if err := EnsureHy2Cert(cfg, false); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"hy2.crt", "hy2.key"} {
		if _, err := os.Stat(filepath.Join(dir, name)); err != nil {
			t.Fatalf("cert file %s missing: %v", name, err)
		}
	}
}
