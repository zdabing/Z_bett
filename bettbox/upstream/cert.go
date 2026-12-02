// SPDX-License-Identifier: GPL-3.0
// Z_bett OpenWrt extension: self-signed TLS certificate generator and inspector
// for the decoupled Homebound (bettbox-home) listener.
package bettbox

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"flag"
	"fmt"
	"io"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const (
	defaultCertHost = "home.bettbox.local"
	defaultCertDays = 3650
	maxCertDays     = 7300
)

type CertInfo struct {
	OK          bool     `json:"ok"`
	Error       string   `json:"error,omitempty"`
	Fingerprint string   `json:"fingerprint"`
	Subject     string   `json:"subject"`
	Issuer      string   `json:"issuer"`
	DNSNames    []string `json:"dns_names"`
	IPAddresses []string `json:"ip_addresses"`
	NotBefore   string   `json:"not_before"`
	NotAfter    string   `json:"not_after"`
	SelfSigned  bool     `json:"self_signed"`
	CertPath    string   `json:"cert_path"`
	KeyPath     string   `json:"key_path"`
}

func writeFileAtomic(path string, data []byte) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".cert-*.tmp")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	cleanup := true
	defer func() {
		if cleanup {
			_ = os.Remove(tmpName)
		}
	}()
	if err := tmp.Chmod(0o600); err != nil {
		_ = tmp.Close()
		return err
	}
	if _, err := tmp.Write(data); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	if err := os.Rename(tmpName, path); err != nil {
		return err
	}
	cleanup = false
	return nil
}

// GenerateSelfSignedCert creates an ECDSA P-256 self-signed server certificate
// and matching PKCS#8 private key, writing both atomically with 0600 mode.
func GenerateSelfSignedCert(certPath, keyPath, host string, days int) (*CertInfo, error) {
	certPath = strings.TrimSpace(certPath)
	keyPath = strings.TrimSpace(keyPath)
	if certPath == "" || keyPath == "" {
		return nil, errors.New("cert and key paths are required")
	}
	host = strings.TrimSpace(host)
	if host == "" {
		host = defaultCertHost
	}
	if days <= 0 {
		days = defaultCertDays
	} else if days > maxCertDays {
		days = maxCertDays
	}

	priv, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, fmt.Errorf("generate ecdsa key: %w", err)
	}

	serialLimit := new(big.Int).Lsh(big.NewInt(1), 128)
	serial, err := rand.Int(rand.Reader, serialLimit)
	if err != nil || serial.Sign() <= 0 {
		serial = big.NewInt(1)
	}

	now := time.Now().UTC()
	tmpl := x509.Certificate{
		SerialNumber:          serial,
		Subject:               pkix.Name{CommonName: host},
		NotBefore:             now.Add(-24 * time.Hour),
		NotAfter:              now.Add(time.Duration(days) * 24 * time.Hour),
		KeyUsage:              x509.KeyUsageDigitalSignature,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
	}
	if ip := net.ParseIP(host); ip != nil {
		tmpl.IPAddresses = []net.IP{ip}
	} else {
		tmpl.DNSNames = []string{host}
	}

	der, err := x509.CreateCertificate(rand.Reader, &tmpl, &tmpl, &priv.PublicKey, priv)
	if err != nil {
		return nil, fmt.Errorf("create certificate: %w", err)
	}
	keyDER, err := x509.MarshalPKCS8PrivateKey(priv)
	if err != nil {
		return nil, fmt.Errorf("marshal private key: %w", err)
	}

	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: keyDER})
	if err := writeFileAtomic(certPath, certPEM); err != nil {
		return nil, fmt.Errorf("write certificate: %w", err)
	}
	if err := writeFileAtomic(keyPath, keyPEM); err != nil {
		return nil, fmt.Errorf("write private key: %w", err)
	}
	return InspectCert(certPath, keyPath)
}

// InspectCert parses a PEM certificate (and optionally verifies the private key
// pair) and returns metadata including SHA-256 DER fingerprint.
func InspectCert(certPath, keyPath string) (*CertInfo, error) {
	certPath = strings.TrimSpace(certPath)
	keyPath = strings.TrimSpace(keyPath)
	if certPath == "" {
		return nil, errors.New("certificate path is required")
	}

	certPEM, err := os.ReadFile(certPath)
	if err != nil {
		return nil, fmt.Errorf("read certificate: %w", err)
	}

	var leaf *x509.Certificate
	rest := certPEM
	for len(rest) > 0 {
		var block *pem.Block
		block, rest = pem.Decode(rest)
		if block == nil {
			break
		}
		if block.Type == "CERTIFICATE" {
			leaf, err = x509.ParseCertificate(block.Bytes)
			if err != nil {
				return nil, fmt.Errorf("parse certificate: %w", err)
			}
			break
		}
	}
	if leaf == nil {
		return nil, errors.New("no PEM CERTIFICATE block found")
	}

	if keyPath != "" {
		keyPEM, err := os.ReadFile(keyPath)
		if err != nil {
			return nil, fmt.Errorf("read private key: %w", err)
		}
		if _, err := tls.X509KeyPair(certPEM, keyPEM); err != nil {
			return nil, fmt.Errorf("certificate and private key mismatch: %w", err)
		}
	}

	sum := sha256.Sum256(leaf.Raw)
	ips := make([]string, 0, len(leaf.IPAddresses))
	for _, ip := range leaf.IPAddresses {
		ips = append(ips, ip.String())
	}
	dnsNames := make([]string, len(leaf.DNSNames))
	copy(dnsNames, leaf.DNSNames)

	return &CertInfo{
		OK:          true,
		Fingerprint: hex.EncodeToString(sum[:]),
		Subject:     leaf.Subject.String(),
		Issuer:      leaf.Issuer.String(),
		DNSNames:    dnsNames,
		IPAddresses: ips,
		NotBefore:   leaf.NotBefore.UTC().Format(time.RFC3339),
		NotAfter:    leaf.NotAfter.UTC().Format(time.RFC3339),
		SelfSigned:  leaf.CheckSignatureFrom(leaf) == nil,
		CertPath:    certPath,
		KeyPath:     keyPath,
	}, nil
}

func emitCertError(err error) int {
	_ = json.NewEncoder(os.Stdout).Encode(&CertInfo{
		OK:    false,
		Error: err.Error(),
	})
	return 1
}

// CertCLI handles `mihomo bettbox-cert <generate|inspect> ...`.
func CertCLI(args []string) int {
	if len(args) == 0 {
		return emitCertError(errors.New("usage: mihomo bettbox-cert <generate|inspect> [flags]"))
	}
	sub := args[0]
	fs := flag.NewFlagSet("bettbox-cert "+sub, flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	var certPath, keyPath, host string
	var days int
	fs.StringVar(&certPath, "cert", "", "certificate PEM path")
	fs.StringVar(&keyPath, "key", "", "private key PEM path")
	fs.StringVar(&host, "host", defaultCertHost, "SAN hostname or IP")
	fs.IntVar(&days, "days", defaultCertDays, "validity days")
	if err := fs.Parse(args[1:]); err != nil {
		return emitCertError(err)
	}

	var info *CertInfo
	var err error
	switch sub {
	case "generate":
		info, err = GenerateSelfSignedCert(certPath, keyPath, host, days)
	case "inspect":
		info, err = InspectCert(certPath, keyPath)
	default:
		return emitCertError(fmt.Errorf("unknown bettbox-cert subcommand: %s", sub))
	}
	if err != nil {
		return emitCertError(err)
	}
	_ = json.NewEncoder(os.Stdout).Encode(info)
	return 0
}
