// Test server for the shared_connection host scenario: serves pages with
// several large autoplaying videos over HTTP/2 (TLS, this process) and HTTP/3
// (Chromium's quic_server, started as a child with a generated response
// cache). Both use a generated self-signed certificate whose SPKI hash is
// written to <dir>/spki.txt for --ignore-certificate-errors-spki-list.
package main

import (
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"flag"
	"fmt"
	"log"
	"math/big"
	"net"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

var (
	dir      = flag.String("dir", "", "working directory for certificate, cache and log")
	video    = flag.String("video", "", "WebM file served as every video")
	h2Port   = flag.Int("h2port", 0, "HTTPS (HTTP/2) port on 127.0.0.1")
	h3Port   = flag.Int("h3port", 0, "HTTP/3 port (0: no HTTP/3)")
	quicBin  = flag.String("quic", "", "path to Chromium's quic_server")
	tabs     = flag.Int("tabs", 4, "number of tab pages")
	perTab   = flag.Int("videos", 4, "videos per tab page")
	docCount = flag.Int("docs", 20, "number of document pages")
	statPort = flag.Int("statsport", 0, "plain HTTP port on 127.0.0.1 for /stats")
	certOnly = flag.Bool("certonly", false, "write the certificate and spki.txt to -dir and exit")
)

type stream struct {
	path      string
	start     time.Time
	lastWrite time.Time
	bytes     int64
	done      bool
}

var (
	mu      sync.Mutex
	streams []*stream
	logFile *os.File
	body    []byte
)

func logf(format string, args ...any) {
	mu.Lock()
	defer mu.Unlock()
	fmt.Fprintf(logFile, "%s %s\n", time.Now().Format("15:04:05.000"), fmt.Sprintf(format, args...))
}

func tabPage(n int, prefix string, videoDir string) string {
	var b strings.Builder
	fmt.Fprintf(&b, "<!doctype html><title>flow tab %d</title><body style='margin:0'>", n)
	for i := 1; i <= *perTab; i++ {
		fmt.Fprintf(&b, "<video autoplay muted loop playsinline width=240 src='%s/%s/%d-%d.webm'></video>", prefix, videoDir, n, i)
	}
	b.WriteString("<script>window.flowState = () => JSON.stringify([...document.querySelectorAll('video')]" +
		".map(v => ({p: v.paused, r: v.readyState, t: Math.round(v.currentTime * 10) / 10," +
		" b: v.buffered.length ? Math.round(v.buffered.end(v.buffered.length - 1)) : 0})));</script>")
	return b.String()
}

// Like the owner's site: one video in the viewport plays, the others sit below
// it and are played briefly by the page, then paused by its script while they
// are out of the viewport.
func pausedTabPage(n int) string {
	var b strings.Builder
	fmt.Fprintf(&b, "<!doctype html><title>flow tab %d</title><body style='margin:0'>", n)
	for i := 1; i <= *perTab; i++ {
		if i == 2 {
			b.WriteString("<div style='height:4000px'></div>")
		}
		fmt.Fprintf(&b, "<video muted loop playsinline preload=auto width=240 src='/v/%d-%d.webm'></video>", n, i)
	}
	b.WriteString("<script>const io = new IntersectionObserver(es => es.forEach(e => " +
		"e.isIntersecting ? e.target.play().catch(() => {}) : e.target.pause()));" +
		"document.querySelectorAll('video').forEach((v, i) => { if (i) " +
		"{ v.play().then(() => setTimeout(() => { v.pause(); io.observe(v); }, 300)).catch(() => io.observe(v)); }" +
		" else io.observe(v); });" +
		"window.flowState = () => JSON.stringify([...document.querySelectorAll('video')]" +
		".map(v => ({p: v.paused, r: v.readyState, t: Math.round(v.currentTime * 10) / 10})));</script>")
	return b.String()
}

// No media: the page starts large downloads and reads only their first chunk.
func fetchTabPage(n int) string {
	var b strings.Builder
	fmt.Fprintf(&b, "<!doctype html><title>flow tab %d</title><p>fetch tab %d<script>window.readers = [];"+
		"window.firstChunks = 0;", n, n)
	fmt.Fprintf(&b, "for (let i = 1; i <= %d; i++) fetch('/v/%d-' + i + '.webm').then(r => "+
		"{ const rd = r.body.getReader(); window.readers.push(rd); return rd.read(); })"+
		".then(() => window.firstChunks++);", *perTab, n)
	b.WriteString("</script>")
	return b.String()
}

func docPage(n int) string {
	return fmt.Sprintf("<!doctype html><title>flow doc %d</title><p>document %d", n, n)
}

func generateCertificate() (tls.Certificate, error) {
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		return tls.Certificate{}, err
	}
	template := &x509.Certificate{
		SerialNumber: big.NewInt(time.Now().UnixNano()),
		Subject:      pkix.Name{CommonName: "flow.test"},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(7 * 24 * time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		DNSNames:     []string{"flow.test", "flow3.test"},
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		return tls.Certificate{}, err
	}
	pkcs8, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return tls.Certificate{}, err
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	if err := os.WriteFile(filepath.Join(*dir, "cert.pem"), certPEM, 0o644); err != nil {
		return tls.Certificate{}, err
	}
	if err := os.WriteFile(filepath.Join(*dir, "key.pkcs8"), pkcs8, 0o600); err != nil {
		return tls.Certificate{}, err
	}
	parsed, _ := x509.ParseCertificate(der)
	sum := sha256.Sum256(parsed.RawSubjectPublicKeyInfo)
	if err := os.WriteFile(filepath.Join(*dir, "spki.txt"),
		[]byte(base64.StdEncoding.EncodeToString(sum[:])), 0o644); err != nil {
		return tls.Certificate{}, err
	}
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}, nil
}

func loadOrGenerateCertificate() (tls.Certificate, error) {
	certPath, keyPath := filepath.Join(*dir, "cert.pem"), filepath.Join(*dir, "key.pkcs8")
	certPEM, certErr := os.ReadFile(certPath)
	keyDER, keyErr := os.ReadFile(keyPath)
	if certErr != nil || keyErr != nil {
		return generateCertificate()
	}
	block, _ := pem.Decode(certPEM)
	key, err := x509.ParsePKCS8PrivateKey(keyDER)
	if block == nil || err != nil {
		return generateCertificate()
	}
	return tls.Certificate{Certificate: [][]byte{block.Bytes}, PrivateKey: key}, nil
}

func writeQuicCache() error {
	cache := filepath.Join(*dir, "qcache")
	os.RemoveAll(cache)
	if err := os.MkdirAll(filepath.Join(cache, "v"), 0o755); err != nil {
		return err
	}
	origin := fmt.Sprintf("https://flow3.test:%d", *h3Port)
	write := func(name, path, contentType string, content []byte) error {
		header := fmt.Sprintf("HTTP/1.1 200 OK\r\nContent-Type: %s\r\nCache-Control: no-store\r\n"+
			"Content-Length: %d\r\nX-Original-Url: %s%s\r\n\r\n", contentType, len(content), origin, path)
		return os.WriteFile(filepath.Join(cache, name), append([]byte(header), content...), 0o644)
	}
	for n := 1; n <= *tabs; n++ {
		if err := write(fmt.Sprintf("tab%d.html", n), fmt.Sprintf("/tab%d.html", n),
			"text/html", []byte(tabPage(n, "", "v"))); err != nil {
			return err
		}
		if err := write(fmt.Sprintf("ptab%d.html", n), fmt.Sprintf("/ptab%d.html", n),
			"text/html", []byte(pausedTabPage(n))); err != nil {
			return err
		}
		if err := write(fmt.Sprintf("ftab%d.html", n), fmt.Sprintf("/ftab%d.html", n),
			"text/html", []byte(fetchTabPage(n))); err != nil {
			return err
		}
		for i := 1; i <= *perTab; i++ {
			name := fmt.Sprintf("v/%d-%d.webm", n, i)
			if err := write(name, "/"+name, "video/webm", body); err != nil {
				return err
			}
		}
	}
	for n := 1; n <= *docCount; n++ {
		if err := write(fmt.Sprintf("doc%d.html", n), fmt.Sprintf("/doc%d.html", n),
			"text/html", []byte(docPage(n))); err != nil {
			return err
		}
	}
	return nil
}

func parseRange(header string, size int64) (int64, int64, bool) {
	if !strings.HasPrefix(header, "bytes=") {
		return 0, size, false
	}
	parts := strings.SplitN(strings.TrimPrefix(header, "bytes="), "-", 2)
	if len(parts) != 2 {
		return 0, size, false
	}
	start, err := strconv.ParseInt(parts[0], 10, 64)
	if err != nil || start >= size {
		return 0, size, false
	}
	end := size
	if parts[1] != "" {
		if last, err := strconv.ParseInt(parts[1], 10, 64); err == nil && last+1 < size {
			end = last + 1
		}
	}
	return start, end, true
}

func serveVideo(w http.ResponseWriter, r *http.Request, slow bool) {
	size := int64(len(body))
	start, end, partial := parseRange(r.Header.Get("Range"), size)
	h := w.Header()
	h.Set("Content-Type", "video/webm")
	h.Set("Cache-Control", "no-store")
	h.Set("Accept-Ranges", "bytes")
	h.Set("Content-Length", strconv.FormatInt(end-start, 10))
	if partial {
		h.Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end-1, size))
		w.WriteHeader(http.StatusPartialContent)
	} else {
		w.WriteHeader(http.StatusOK)
	}
	s := &stream{path: r.URL.Path, start: time.Now(), lastWrite: time.Now()}
	mu.Lock()
	streams = append(streams, s)
	mu.Unlock()
	logf("%s video start %s range=%q", r.Proto, r.URL.Path, r.Header.Get("Range"))
	flusher, _ := w.(http.Flusher)
	for off := start; off < end; {
		n := min(int64(64<<10), end-off)
		if _, err := w.Write(body[off : off+n]); err != nil {
			break
		}
		if flusher != nil {
			flusher.Flush()
		}
		off += n
		if slow {
			time.Sleep(100 * time.Millisecond)
		}
		mu.Lock()
		s.bytes += n
		s.lastWrite = time.Now()
		mu.Unlock()
	}
	mu.Lock()
	s.done = true
	sent := s.bytes
	mu.Unlock()
	logf("%s video end %s sent=%d", r.Proto, r.URL.Path, sent)
}

func serveStats(w http.ResponseWriter, r *http.Request) {
	mu.Lock()
	active, blocked := 0, 0
	var total int64
	for _, s := range streams {
		total += s.bytes
		if !s.done {
			active++
			if time.Since(s.lastWrite) > time.Second {
				blocked++
			}
		}
	}
	mu.Unlock()
	w.Header().Set("Cache-Control", "no-store")
	json.NewEncoder(w).Encode(map[string]any{"active": active, "blocked": blocked, "bytes": total})
}

func handler(w http.ResponseWriter, r *http.Request) {
	path := r.URL.Path
	switch {
	case strings.HasPrefix(path, "/v/"):
		serveVideo(w, r, false)
		return
	case strings.HasPrefix(path, "/s/"):
		serveVideo(w, r, true)
		return
	case path == "/stats":
		serveStats(w, r)
		return
	case path == "/hang.html":
		logf("%s hang start", r.Proto)
		<-r.Context().Done()
		logf("%s hang end", r.Proto)
		return
	}
	var page string
	var n int
	if _, err := fmt.Sscanf(path, "/tab%d.html", &n); err == nil {
		page = tabPage(n, "", "v")
	} else if _, err := fmt.Sscanf(path, "/ptab%d.html", &n); err == nil {
		page = pausedTabPage(n)
	} else if _, err := fmt.Sscanf(path, "/ftab%d.html", &n); err == nil {
		page = fetchTabPage(n)
	} else if _, err := fmt.Sscanf(path, "/slowtab%d.html", &n); err == nil {
		page = tabPage(n, "", "s")
	} else if _, err := fmt.Sscanf(path, "/doc%d.html", &n); err == nil {
		page = docPage(n)
	} else {
		http.NotFound(w, r)
		return
	}
	logf("%s page %s", r.Proto, path)
	w.Header().Set("Content-Type", "text/html")
	w.Header().Set("Cache-Control", "no-store")
	w.Write([]byte(page))
}

func main() {
	flag.Parse()
	if *certOnly && *dir != "" {
		os.MkdirAll(*dir, 0o755)
		if _, err := generateCertificate(); err != nil {
			log.Fatal(err)
		}
		return
	}
	if *dir == "" || *video == "" || *h2Port == 0 {
		log.Fatal("usage: flow_server -dir D -video V -h2port P [-h3port Q -quic BIN]")
	}
	os.MkdirAll(*dir, 0o755)
	var err error
	if body, err = os.ReadFile(*video); err != nil {
		log.Fatal(err)
	}
	if logFile, err = os.Create(filepath.Join(*dir, "server.log")); err != nil {
		log.Fatal(err)
	}
	cert, err := loadOrGenerateCertificate()
	if err != nil {
		log.Fatal(err)
	}
	var quic *exec.Cmd
	if *h3Port != 0 && *quicBin != "" {
		if err := writeQuicCache(); err != nil {
			log.Fatal(err)
		}
		quic = exec.Command(*quicBin, fmt.Sprintf("--port=%d", *h3Port),
			"--quic_response_cache_dir="+filepath.Join(*dir, "qcache"),
			"--certificate_file="+filepath.Join(*dir, "cert.pem"),
			"--key_file="+filepath.Join(*dir, "key.pkcs8"))
		quicLog, _ := os.Create(filepath.Join(*dir, "quic_server.log"))
		quic.Stdout, quic.Stderr = quicLog, quicLog
		if err := quic.Start(); err != nil {
			log.Fatal(err)
		}
	}
	stop := func() {
		if quic != nil && quic.Process != nil {
			quic.Process.Kill()
		}
		os.Exit(0)
	}
	signals := make(chan os.Signal, 1)
	signal.Notify(signals, syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)
	go func() { <-signals; stop() }()
	parent := os.Getppid()
	go func() {
		for range time.Tick(time.Second) {
			if os.Getppid() != parent {
				stop()
			}
		}
	}()
	ln, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", *h2Port))
	if err != nil {
		log.Fatal(err)
	}
	if *statPort != 0 {
		statsLn, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", *statPort))
		if err != nil {
			log.Fatal(err)
		}
		go http.Serve(statsLn, http.HandlerFunc(serveStats))
	}
	os.WriteFile(filepath.Join(*dir, "ready"), []byte("1"), 0o644)
	server := &http.Server{
		Handler:   http.HandlerFunc(handler),
		TLSConfig: &tls.Config{Certificates: []tls.Certificate{cert}, NextProtos: []string{"h2"}},
	}
	log.Fatal(server.ServeTLS(ln, "", ""))
}
