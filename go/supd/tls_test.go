package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"io"
	"math/big"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// The certificate is state, so the same process or a restart must find the one
// a browser already accepted rather than signing a new one on every start.
func TestDashboardCertificateIsReused(t *testing.T) {
	root := t.TempDir()

	first, created, err := dashboardCertificate(root)
	if err != nil {
		t.Fatalf("create certificate: %v", err)
	}
	if !created {
		t.Fatal("first call reported an existing certificate, want one written")
	}
	for _, name := range []string{"localhost", "127.0.0.1", "::1"} {
		if !certificateCovers(first.Leaf, name) {
			t.Errorf("certificate does not cover %s", name)
		}
	}

	keyInfo, err := os.Stat(filepath.Join(root, dashboardKeyFile))
	if err != nil {
		t.Fatalf("stat key: %v", err)
	}
	if perm := keyInfo.Mode().Perm(); perm != 0o600 {
		t.Errorf("key mode is %o, want 600", perm)
	}

	second, created, err := dashboardCertificate(root)
	if err != nil {
		t.Fatalf("reload certificate: %v", err)
	}
	if created {
		t.Error("second call wrote a certificate, want the stored one")
	}
	if second.Leaf.SerialNumber.Cmp(first.Leaf.SerialNumber) != 0 {
		t.Error("second call returned a different certificate")
	}
}

// A certificate signed before this machine had an address does not name it, so
// a browser opening that address would refuse the page on top of the warning.
// The next start signs a certificate for the addresses the machine has now.
func TestDashboardCertificateRenewsForNewAddresses(t *testing.T) {
	root := t.TempDir()
	writeCertificateCoveringOnly(t, root, "localhost")

	cert, created, err := dashboardCertificate(root)
	if err != nil {
		t.Fatalf("renew certificate: %v", err)
	}
	if !created {
		t.Fatal("a certificate that misses this machine's addresses was reused")
	}
	for _, name := range []string{"localhost", "127.0.0.1", "::1"} {
		if !certificateCovers(cert.Leaf, name) {
			t.Errorf("renewed certificate does not cover %s", name)
		}
	}
}

// A broken pair is not a reason to refuse to serve: the files are ours, so the
// next start signs over them.
func TestDashboardCertificateReplacesUnreadableFiles(t *testing.T) {
	root := t.TempDir()
	if err := os.WriteFile(filepath.Join(root, dashboardCertFile), []byte("not a certificate\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, dashboardKeyFile), []byte("not a key\n"), 0o600); err != nil {
		t.Fatal(err)
	}

	cert, created, err := dashboardCertificate(root)
	if err != nil {
		t.Fatalf("replace certificate: %v", err)
	}
	if !created {
		t.Fatal("unreadable files were reported as a usable certificate")
	}
	if !certificateCovers(cert.Leaf, "localhost") {
		t.Error("replacement certificate does not cover localhost")
	}
}

// The dashboard has no other scheme: the page answers over HTTPS, and the
// terminal's WebSocket follows it as wss.
func TestDashboardServesHTTPS(t *testing.T) {
	sb := newSandbox(t)
	sb.startDaemon(0)
	base := startDashboard(t, sb)

	if !strings.HasPrefix(base, "https://") {
		t.Fatalf("dashboard answered at %s, want an https base", base)
	}
	if _, err := os.Stat(filepath.Join(sb.root, dashboardCertFile)); err != nil {
		t.Fatalf("certificate file: %v", err)
	}
	if _, err := os.Stat(filepath.Join(sb.root, dashboardKeyFile)); err != nil {
		t.Fatalf("key file: %v", err)
	}

	resp, err := dashboardClient().Get(base + "/")
	if err != nil {
		t.Fatalf("GET %s: %v", base, err)
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatalf("read %s: %v", base, err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("GET %s answered %d", base, resp.StatusCode)
	}
	if !strings.Contains(string(body), "supd") {
		t.Error("page over TLS does not look like the dashboard")
	}
}

func certificateCovers(leaf *x509.Certificate, name string) bool {
	if leaf == nil {
		return false
	}
	if ip := net.ParseIP(name); ip != nil {
		for _, candidate := range leaf.IPAddresses {
			if candidate.Equal(ip) {
				return true
			}
		}
		return false
	}
	for _, candidate := range leaf.DNSNames {
		if strings.EqualFold(candidate, name) {
			return true
		}
	}
	return false
}

// writeCertificateCoveringOnly leaves a valid, unexpired pair in the root that
// names one host, the way a certificate written before an interface came up
// would look.
func writeCertificateCoveringOnly(t *testing.T, root, name string) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	template := &x509.Certificate{
		SerialNumber:          big.NewInt(1),
		Subject:               pkix.Name{CommonName: name},
		NotBefore:             time.Now().Add(-time.Hour),
		NotAfter:              time.Now().Add(24 * time.Hour),
		DNSNames:              []string{name},
		KeyUsage:              x509.KeyUsageDigitalSignature,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	keyDER, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	write := func(path string, block *pem.Block, mode os.FileMode) {
		t.Helper()
		if err := os.WriteFile(path, pem.EncodeToMemory(block), mode); err != nil {
			t.Fatal(err)
		}
	}
	write(filepath.Join(root, dashboardCertFile), &pem.Block{Type: "CERTIFICATE", Bytes: der}, 0o644)
	write(filepath.Join(root, dashboardKeyFile), &pem.Block{Type: "PRIVATE KEY", Bytes: keyDER}, 0o600)
}
