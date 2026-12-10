package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"fmt"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// The dashboard serves HTTPS with a certificate it signs itself (#715), so a
// page opened from another machine is encrypted on the wire. The certificate
// names this machine — localhost, its hostname
// and every address it now has — which is what keeps a browser from refusing
// the page for the wrong name on top of the self-signed warning.
//
// It is a self-signed certificate, not an identity: a browser asks once, and
// installing .supd-tls.crt as a user certificate on the phone is what makes it
// trusted without the prompt. A name from a real chain still belongs to a
// proxy in front (docs/threat-model.md).

const (
	dashboardCertFile = ".supd-tls.crt"
	dashboardKeyFile  = ".supd-tls.key"
	dashboardCertLife = 365 * 24 * time.Hour
	dashboardRenew    = 30 * 24 * time.Hour
)

// dashboardCertificate returns the certificate the dashboard serves with. The
// two PEM files in the root are the state: a certificate a browser already
// accepted survives a restart, and it is replaced only when it is missing,
// unreadable, close to expiry, or no longer names an address this machine has.
// created reports that the caller should say the file was written.
func dashboardCertificate(root string) (cert tls.Certificate, created bool, err error) {
	certPath := filepath.Join(root, dashboardCertFile)
	keyPath := filepath.Join(root, dashboardKeyFile)
	if pair, ok := loadDashboardCertificate(certPath, keyPath); ok {
		return pair, false, nil
	}
	pair, err := writeDashboardCertificate(certPath, keyPath)
	if err != nil {
		return tls.Certificate{}, false, err
	}
	return pair, true, nil
}

// loadDashboardCertificate reads the pair back only if it is still good for
// this machine as it is now; anything else is a reason to sign a new one
// rather than to serve a certificate a browser will refuse.
func loadDashboardCertificate(certPath, keyPath string) (tls.Certificate, bool) {
	certPEM, err := os.ReadFile(certPath)
	if err != nil {
		return tls.Certificate{}, false
	}
	keyPEM, err := os.ReadFile(keyPath)
	if err != nil {
		return tls.Certificate{}, false
	}
	pair, err := tls.X509KeyPair(certPEM, keyPEM)
	if err != nil {
		return tls.Certificate{}, false
	}
	leaf, err := x509.ParseCertificate(pair.Certificate[0])
	if err != nil {
		return tls.Certificate{}, false
	}
	if time.Now().Add(dashboardRenew).After(leaf.NotAfter) {
		return tls.Certificate{}, false
	}
	if len(missingCertificateNames(leaf)) > 0 {
		return tls.Certificate{}, false
	}
	pair.Leaf = leaf
	return pair, true
}

// missingCertificateNames lists the names the certificate does not carry but
// this machine now answers to: localhost, the hostname and every address the
// interfaces hold, which is what a phone gains or loses as the tether, Wi-Fi
// or mobile data comes and goes.
func missingCertificateNames(leaf *x509.Certificate) []string {
	haveDNS := make(map[string]bool, len(leaf.DNSNames))
	for _, name := range leaf.DNSNames {
		haveDNS[strings.ToLower(name)] = true
	}
	haveIP := make(map[string]bool, len(leaf.IPAddresses))
	for _, ip := range leaf.IPAddresses {
		haveIP[ip.String()] = true
	}
	var missing []string
	for _, name := range dashboardNames() {
		if ip := net.ParseIP(name); ip != nil {
			if !haveIP[ip.String()] {
				missing = append(missing, name)
			}
			continue
		}
		if !haveDNS[strings.ToLower(name)] {
			missing = append(missing, name)
		}
	}
	return missing
}

// dashboardNames is what the certificate has to cover. Loopback and the
// hostname are always wanted; an interface address is wanted while it is up,
// link-local addresses are left out because a browser is not opened on one.
func dashboardNames() []string {
	names := []string{"localhost", "127.0.0.1", "::1"}
	if host, err := os.Hostname(); err == nil && host != "" {
		names = append(names, host)
	}
	addrs, err := net.InterfaceAddrs()
	if err != nil {
		return names
	}
	for _, addr := range addrs {
		ipnet, ok := addr.(*net.IPNet)
		if !ok || ipnet.IP.IsUnspecified() || ipnet.IP.IsLinkLocalUnicast() {
			continue
		}
		names = append(names, ipnet.IP.String())
	}
	return names
}

// writeDashboardCertificate signs a new certificate for this machine and
// stores it with its key. The key is written 0600: it is the only secret a
// self-signed dashboard has, and anyone who reads it can answer as this page.
func writeDashboardCertificate(certPath, keyPath string) (tls.Certificate, error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return tls.Certificate{}, fmt.Errorf("generate key: %w", err)
	}
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 128))
	if err != nil {
		return tls.Certificate{}, fmt.Errorf("serial: %w", err)
	}
	template := &x509.Certificate{
		SerialNumber:          serial,
		Subject:               pkix.Name{CommonName: "supd dashboard", Organization: []string{"supd"}},
		NotBefore:             time.Now().Add(-5 * time.Minute),
		NotAfter:              time.Now().Add(dashboardCertLife),
		KeyUsage:              x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment | x509.KeyUsageCertSign,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
		// A user certificate store installs a CA, not a leaf, so the one file
		// is signed as both: trusted by the browser after an import, and
		// still a valid server certificate for one host.
		IsCA: true,
	}
	for _, name := range dashboardNames() {
		if ip := net.ParseIP(name); ip != nil {
			template.IPAddresses = append(template.IPAddresses, ip)
			continue
		}
		template.DNSNames = append(template.DNSNames, name)
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		return tls.Certificate{}, fmt.Errorf("sign certificate: %w", err)
	}
	keyDER, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return tls.Certificate{}, fmt.Errorf("encode key: %w", err)
	}

	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: keyDER})
	if err := writeFileAtomic(certPath, certPEM, 0o644); err != nil {
		return tls.Certificate{}, fmt.Errorf("write %s: %w", certPath, err)
	}
	if err := writeFileAtomic(keyPath, keyPEM, 0o600); err != nil {
		return tls.Certificate{}, fmt.Errorf("write %s: %w", keyPath, err)
	}

	pair, err := tls.X509KeyPair(certPEM, keyPEM)
	if err != nil {
		return tls.Certificate{}, err
	}
	leaf, err := x509.ParseCertificate(der)
	if err != nil {
		return tls.Certificate{}, err
	}
	pair.Leaf = leaf
	return pair, nil
}

func writeFileAtomic(path string, data []byte, mode os.FileMode) error {
	dir := filepath.Dir(path)
	tmp, err := os.CreateTemp(dir, filepath.Base(path)+".tmp-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if err := tmp.Chmod(mode); err != nil {
		tmp.Close()
		return err
	}
	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), path)
}
