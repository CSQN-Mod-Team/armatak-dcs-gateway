// A one-way CoT stream to a TAK Server's TLS port, as ATAK itself connects: the
// pilot's client certificate from a .p12, and the server checked against the
// CA file that came with it. DCS Video Downlink only.
//
//   ok, err = tak_start(host, port, client_p12, client_password, ca_file, ca_password, server_name)
//             server_name "": the certificate's name is not checked, only its CA
//   queued  = tak_send(xml)
//   state, why = tak_state()   -- "off", "connecting", "open", "retrying"
//   tak_stop()
//
// A worker thread does all of it (SChannel, TLS 1.2): the DCS thread only
// touches a short queue. Nothing listens; whatever the server sends is read and
// thrown away. No address, certificate name or password goes into a message or
// a log from here.
#define WIN32_LEAN_AND_MEAN
#define SECURITY_WIN32
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <wincrypt.h>
#include <ncrypt.h>
#include <schannel.h>
#include <security.h>
#include <atomic>
#include <cstdio>
#include <cstring>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>
#include "../recon/lua51.h"
#ifdef _MSC_VER
#pragma comment(lib, "ws2_32.lib")
#pragma comment(lib, "secur32.lib")
#pragma comment(lib, "crypt32.lib")
#pragma comment(lib, "ncrypt.lib")
#endif
#ifndef PKCS12_ALWAYS_CNG_KSP
#define PKCS12_ALWAYS_CNG_KSP 0x00000200
#endif

void l16_logf(const char* fmt, ...);   // armatak_sadl.cpp (the gateway log)

namespace {

constexpr size_t kMaxQueue = 4;              // positions: only the newest matter
constexpr size_t kMaxIn = 128 * 1024;        // one TLS record is at most ~16 KB
constexpr DWORD kStepMs = 100;
constexpr ULONGLONG kConnectMs = 10000;

struct Settings { std::string host, cert, certPass, ca, caPass, name; int port = 8089; };

struct Session {
    Settings s;
    std::mutex mu;
    std::deque<std::string> out;
    std::string state = "connecting", why;
    std::atomic<bool> stop{false}, done{false};
    void set(const char* st, const std::string& w = std::string()) {
        std::lock_guard<std::mutex> lk(mu);
        state = st;
        why = w;
    }
};

std::mutex g_mx;
std::shared_ptr<Session> g_session;                  // the running one
std::vector<std::shared_ptr<Session>> g_stopping;    // told to stop, maybe not gone yet

std::string code(const char* what, long e) {
    char b[32];
    snprintf(b, sizeof b, " (0x%08lX)", static_cast<unsigned long>(e));
    return std::string(what) + b;
}

std::wstring widen(const std::string& s) {
    if (s.empty()) return std::wstring();
    int n = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, nullptr, 0);
    if (n <= 0) return std::wstring();
    std::wstring w(static_cast<size_t>(n), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, w.data(), n);
    w.resize(static_cast<size_t>(n - 1));
    return w;
}

bool readFile(const std::string& path, std::vector<BYTE>& out) {
    HANDLE h = CreateFileW(widen(path).c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr);
    if (h == INVALID_HANDLE_VALUE) return false;
    LARGE_INTEGER n{};
    bool ok = GetFileSizeEx(h, &n) && n.QuadPart > 0 && n.QuadPart < 1024 * 1024;
    if (ok) {
        out.resize(static_cast<size_t>(n.QuadPart));
        DWORD got = 0;
        ok = ReadFile(h, out.data(), static_cast<DWORD>(out.size()), &got, nullptr) && got == out.size();
    }
    CloseHandle(h);
    return ok;
}

// The client certificate and the CA, loaded once per stream. SChannel cannot use
// a key that only lives in memory, so Windows stores the imported key for this
// user; it is deleted again when the stream ends.
struct Certs {
    HCERTSTORE client = nullptr, ca = nullptr;
    PCCERT_CONTEXT cert = nullptr;

    ~Certs() {
        if (client) {
            PCCERT_CONTEXT c = nullptr;
            while ((c = CertEnumCertificatesInStore(client, c)) != nullptr) {
                HCRYPTPROV_OR_NCRYPT_KEY_HANDLE key = 0;
                DWORD spec = 0; BOOL mine = FALSE;
                if (CryptAcquireCertificatePrivateKey(c, CRYPT_ACQUIRE_ONLY_NCRYPT_KEY_FLAG | CRYPT_ACQUIRE_SILENT_FLAG,
                                                      nullptr, &key, &spec, &mine)) {
                    // NCryptDeleteKey frees the handle when it succeeds
                    if (NCryptDeleteKey(static_cast<NCRYPT_KEY_HANDLE>(key), NCRYPT_SILENT_FLAG) != ERROR_SUCCESS && mine)
                        NCryptFreeObject(key);
                }
            }
        }
        if (cert) CertFreeCertificateContext(cert);
        if (client) CertCloseStore(client, 0);
        if (ca) CertCloseStore(ca, 0);
    }

    static HCERTSTORE pfx(std::vector<BYTE>& file, const std::string& pass, DWORD flags) {
        CRYPT_DATA_BLOB blob{static_cast<DWORD>(file.size()), file.data()};
        std::wstring w = widen(pass);
        HCERTSTORE h = PFXImportCertStore(&blob, w.c_str(), flags);
        SecureZeroMemory(w.data(), w.size() * sizeof(wchar_t));
        return h;
    }

    // A .p12 truststore, or certificates as PEM or DER.
    static HCERTSTORE loadCa(std::vector<BYTE>& file, const std::string& pass) {
        HCERTSTORE out = CertOpenStore(CERT_STORE_PROV_MEMORY, 0, 0, 0, nullptr);
        if (!out) return nullptr;
        int added = 0;
        auto add = [&](const BYTE* p, DWORD n) {
            if (CertAddEncodedCertificateToStore(out, X509_ASN_ENCODING, p, n, CERT_STORE_ADD_ALWAYS, nullptr)) ++added;
        };
        CRYPT_DATA_BLOB blob{static_cast<DWORD>(file.size()), file.data()};
        if (PFXIsPFXBlob(&blob)) {
            HCERTSTORE in = pfx(file, pass, PKCS12_NO_PERSIST_KEY);
            if (in) {
                PCCERT_CONTEXT c = nullptr;
                while ((c = CertEnumCertificatesInStore(in, c)) != nullptr) add(c->pbCertEncoded, c->cbCertEncoded);
                CertCloseStore(in, 0);
            }
        } else {
            const std::string text(file.begin(), file.end());
            const char* const begin = "-----BEGIN CERTIFICATE-----";
            const char* const end = "-----END CERTIFICATE-----";
            for (size_t at = text.find(begin); at != std::string::npos; at = text.find(begin, at + 1)) {
                size_t to = text.find(end, at);
                if (to == std::string::npos) break;
                to += strlen(end);
                std::vector<BYTE> der(to - at);
                DWORD n = static_cast<DWORD>(der.size());
                if (CryptStringToBinaryA(text.data() + at, static_cast<DWORD>(to - at), CRYPT_STRING_BASE64HEADER,
                                         der.data(), &n, nullptr, nullptr))
                    add(der.data(), n);
            }
            if (!added) add(file.data(), static_cast<DWORD>(file.size()));
        }
        if (!added) { CertCloseStore(out, 0); return nullptr; }
        return out;
    }

    bool load(const Settings& s, std::string& why) {
        std::vector<BYTE> file;
        if (!readFile(s.cert, file)) { why = "cannot read the client certificate file"; return false; }
        client = pfx(file, s.certPass, PKCS12_ALWAYS_CNG_KSP);
        if (!client) { why = code("cannot open the client certificate: wrong password?", GetLastError()); return false; }
        PCCERT_CONTEXT c = nullptr;
        while ((c = CertEnumCertificatesInStore(client, c)) != nullptr) {
            DWORD n = 0;
            if (CertGetCertificateContextProperty(c, CERT_KEY_PROV_INFO_PROP_ID, nullptr, &n)) {
                cert = CertDuplicateCertificateContext(c);
                CertFreeCertificateContext(c);
                break;
            }
        }
        if (!cert) { why = "the client certificate file holds no private key"; return false; }
        if (!readFile(s.ca, file)) { why = "cannot read the server's CA file"; return false; }
        ca = loadCa(file, s.caPass);
        if (!ca) { why = "no certificate in the server's CA file: wrong password?"; return false; }
        return true;
    }
};

// Is the server's certificate signed by the CA (and, with a name, made for it)?
bool trusted(PCCERT_CONTEXT server, HCERTSTORE ca, const std::string& name, std::string& why) {
    CERT_CHAIN_ENGINE_CONFIG cfg{};
    cfg.cbSize = sizeof cfg;
    cfg.hExclusiveRoot = ca;
    cfg.dwExclusiveFlags = 0x00000001;   // CERT_CHAIN_EXCLUSIVE_ENABLE_CA_FLAG: an intermediate may be the anchor
    HCERTCHAINENGINE engine = nullptr;
    if (!CertCreateCertificateChainEngine(&cfg, &engine)) { why = code("cannot check the server", GetLastError()); return false; }
    CERT_CHAIN_PARA para{};
    para.cbSize = sizeof para;
    // a client certificate from the same CA must not pass for the server
    LPSTR usage[] = {const_cast<LPSTR>(szOID_PKIX_KP_SERVER_AUTH)};
    para.RequestedUsage.dwType = USAGE_MATCH_TYPE_AND;
    para.RequestedUsage.Usage.cUsageIdentifier = 1;
    para.RequestedUsage.Usage.rgpszUsageIdentifier = usage;
    PCCERT_CHAIN_CONTEXT chain = nullptr;
    bool ok = false;
    if (CertGetCertificateChain(engine, server, nullptr, server->hCertStore, &para, 0, nullptr, &chain)) {
        std::wstring w = widen(name);
        SSL_EXTRA_CERT_CHAIN_POLICY_PARA ssl{};
        ssl.cbSize = sizeof ssl;
        ssl.dwAuthType = AUTHTYPE_SERVER;
        ssl.pwszServerName = name.empty() ? nullptr : w.data();
        if (name.empty()) ssl.fdwChecks = 0x00001000;   // SECURITY_FLAG_IGNORE_CERT_CN_INVALID
        CERT_CHAIN_POLICY_PARA pp{};
        pp.cbSize = sizeof pp;
        pp.pvExtraPolicyPara = &ssl;
        CERT_CHAIN_POLICY_STATUS st{};
        st.cbSize = sizeof st;
        if (CertVerifyCertificateChainPolicy(CERT_CHAIN_POLICY_SSL, chain, &pp, &st) && st.dwError == 0) ok = true;
        else if (st.dwError == static_cast<DWORD>(CERT_E_CN_NO_MATCH))
            why = "the server's certificate is for another name (see server_name)";
        else if (st.dwError == static_cast<DWORD>(CERT_E_WRONG_USAGE))
            why = "the server's certificate is not one for a server";
        else why = code("the server's certificate is not signed by your CA file, or has expired", st.dwError);
        CertFreeCertificateChain(chain);
    } else why = code("cannot check the server", GetLastError());
    CertFreeCertificateChainEngine(engine);
    return ok;
}

// 1 readable, 0 not yet, -1 broken
int readable(SOCKET s, DWORD ms) {
    fd_set r; FD_ZERO(&r); FD_SET(s, &r);
    timeval tv{0, static_cast<long>(ms) * 1000};
    int n = select(0, &r, nullptr, nullptr, &tv);
    return n > 0 ? 1 : n == 0 ? 0 : -1;
}

SOCKET dial(const Session& ss) {
    addrinfo hints{}, *list = nullptr;
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    const std::string port = std::to_string(ss.s.port);
    if (getaddrinfo(ss.s.host.c_str(), port.c_str(), &hints, &list) != 0) return INVALID_SOCKET;
    SOCKET found = INVALID_SOCKET;
    for (addrinfo* a = list; a && found == INVALID_SOCKET && !ss.stop; a = a->ai_next) {
        SOCKET s = socket(a->ai_family, a->ai_socktype, a->ai_protocol);
        if (s == INVALID_SOCKET) continue;
        u_long nonBlocking = 1;
        ioctlsocket(s, FIONBIO, &nonBlocking);
        connect(s, a->ai_addr, static_cast<int>(a->ai_addrlen));
        const ULONGLONG end = GetTickCount64() + kConnectMs;
        while (!ss.stop && GetTickCount64() < end) {
            fd_set w, e; FD_ZERO(&w); FD_ZERO(&e); FD_SET(s, &w); FD_SET(s, &e);
            timeval tv{0, static_cast<long>(kStepMs) * 1000};
            int n = select(0, nullptr, &w, &e, &tv);
            if (n < 0 || (n > 0 && FD_ISSET(s, &e))) break;
            if (n > 0 && FD_ISSET(s, &w)) { found = s; break; }
        }
        if (found == INVALID_SOCKET) closesocket(s);
    }
    freeaddrinfo(list);
    if (found != INVALID_SOCKET) {
        u_long blocking = 0;
        ioctlsocket(found, FIONBIO, &blocking);
        DWORD ms = 5000;
        setsockopt(found, SOL_SOCKET, SO_SNDTIMEO, reinterpret_cast<const char*>(&ms), sizeof ms);
    }
    return found;
}

bool sendAll(SOCKET s, const char* p, size_t n) {
    while (n) {
        int k = send(s, p, static_cast<int>(n), 0);
        if (k <= 0) return false;
        p += k; n -= static_cast<size_t>(k);
    }
    return true;
}

bool receive(SOCKET s, std::vector<char>& in) {
    char buf[8192];
    int n = recv(s, buf, sizeof buf, 0);
    if (n <= 0 || in.size() + static_cast<size_t>(n) > kMaxIn) return false;
    in.insert(in.end(), buf, buf + n);
    return true;
}

struct Tls {
    SOCKET sock = INVALID_SOCKET;
    CredHandle cred{};
    CtxtHandle ctx{};
    bool haveCred = false, haveCtx = false;
    SecPkgContext_StreamSizes sizes{};
    std::vector<char> in;

    ~Tls() {
        if (haveCtx) DeleteSecurityContext(&ctx);
        if (haveCred) FreeCredentialsHandle(&cred);
        if (sock != INVALID_SOCKET) closesocket(sock);
    }

    bool handshake(const Session& ss, const Certs& certs, std::string& why) {
        SCHANNEL_CRED sc{};
        sc.dwVersion = SCHANNEL_CRED_VERSION;
        PCCERT_CONTEXT one = certs.cert;
        sc.cCreds = 1;
        sc.paCred = &one;
        sc.grbitEnabledProtocols = SP_PROT_TLS1_2_CLIENT;
        // our own check against the CA file, below
        sc.dwFlags = SCH_CRED_MANUAL_CRED_VALIDATION | SCH_CRED_NO_DEFAULT_CREDS;
        wchar_t package[] = L"Microsoft Unified Security Protocol Provider";
        SECURITY_STATUS r = AcquireCredentialsHandleW(nullptr, package, SECPKG_CRED_OUTBOUND, nullptr, &sc,
                                                      nullptr, nullptr, &cred, nullptr);
        if (r != SEC_E_OK) { why = code("cannot use the client certificate", r); return false; }
        haveCred = true;

        const DWORD flags = ISC_REQ_SEQUENCE_DETECT | ISC_REQ_REPLAY_DETECT | ISC_REQ_CONFIDENTIALITY |
                            ISC_REQ_EXTENDED_ERROR | ISC_REQ_ALLOCATE_MEMORY | ISC_REQ_STREAM |
                            ISC_REQ_USE_SUPPLIED_CREDS;
        std::wstring target = widen(ss.s.name.empty() ? ss.s.host : ss.s.name);
        const ULONGLONG end = GetTickCount64() + kConnectMs;
        bool needData = false;
        for (int credAsks = 0;;) {
            if (ss.stop || GetTickCount64() > end) { why = "no answer to the TLS handshake"; return false; }
            if (needData) {
                int k = readable(sock, kStepMs);
                if (k == 0) continue;
                if (k < 0 || !receive(sock, in)) { why = "the server closed the TLS handshake (is the certificate accepted?)"; return false; }
                needData = false;
            }
            SecBuffer ib[2] = {{static_cast<unsigned long>(in.size()), SECBUFFER_TOKEN, in.data()}, {0, SECBUFFER_EMPTY, nullptr}};
            SecBuffer ob[1] = {{0, SECBUFFER_TOKEN, nullptr}};
            SecBufferDesc id{SECBUFFER_VERSION, 2, ib}, od{SECBUFFER_VERSION, 1, ob};
            DWORD got = 0;
            r = InitializeSecurityContextW(&cred, haveCtx ? &ctx : nullptr, target.data(), flags, 0, 0,
                                           haveCtx ? &id : nullptr, 0, haveCtx ? nullptr : &ctx, &od, &got, nullptr);
            if (r == SEC_E_OK || r == SEC_I_CONTINUE_NEEDED) haveCtx = true;
            bool sent = true;
            if (ob[0].pvBuffer) {
                if (ob[0].cbBuffer) sent = sendAll(sock, static_cast<char*>(ob[0].pvBuffer), ob[0].cbBuffer);
                FreeContextBuffer(ob[0].pvBuffer);
            }
            if (r == SEC_E_INCOMPLETE_MESSAGE) { needData = true; continue; }
            if (r == SEC_I_INCOMPLETE_CREDENTIALS && ++credAsks < 3) continue;
            if (r != SEC_E_OK && r != SEC_I_CONTINUE_NEEDED) { why = code("TLS handshake failed", r); return false; }
            if (!sent) { why = "the connection broke during the TLS handshake"; return false; }
            // keep what the server sent beyond this step
            if (ib[1].BufferType == SECBUFFER_EXTRA && ib[1].cbBuffer <= in.size())
                in.erase(in.begin(), in.end() - ib[1].cbBuffer);
            else in.clear();
            if (r == SEC_E_OK) break;
            needData = in.empty();
        }

        PCCERT_CONTEXT server = nullptr;
        r = QueryContextAttributesW(&ctx, SECPKG_ATTR_REMOTE_CERT_CONTEXT, &server);
        if (r != SEC_E_OK || !server) { why = code("the server showed no certificate", r); return false; }
        const bool ok = trusted(server, certs.ca, ss.s.name, why);
        CertFreeCertificateContext(server);
        if (!ok) return false;                  // nothing of ours has been sent
        r = QueryContextAttributesW(&ctx, SECPKG_ATTR_STREAM_SIZES, &sizes);
        if (r != SEC_E_OK) { why = code("TLS failed", r); return false; }
        return true;
    }

    bool write(const std::string& data) {
        std::vector<char> rec(sizes.cbHeader + sizes.cbMaximumMessage + sizes.cbTrailer);
        for (size_t at = 0; at < data.size();) {
            const size_t n = (std::min)(data.size() - at, static_cast<size_t>(sizes.cbMaximumMessage));
            memcpy(rec.data() + sizes.cbHeader, data.data() + at, n);
            SecBuffer b[4] = {{sizes.cbHeader, SECBUFFER_STREAM_HEADER, rec.data()},
                              {static_cast<unsigned long>(n), SECBUFFER_DATA, rec.data() + sizes.cbHeader},
                              {sizes.cbTrailer, SECBUFFER_STREAM_TRAILER, rec.data() + sizes.cbHeader + n},
                              {0, SECBUFFER_EMPTY, nullptr}};
            SecBufferDesc d{SECBUFFER_VERSION, 4, b};
            if (EncryptMessage(&ctx, 0, &d, 0) != SEC_E_OK) return false;
            if (!sendAll(sock, rec.data(), b[0].cbBuffer + b[1].cbBuffer + b[2].cbBuffer)) return false;
            at += n;
        }
        return true;
    }

    // Decrypts and drops what has arrived. False: the stream is over.
    bool drain() {
        while (!in.empty()) {
            SecBuffer b[4] = {{static_cast<unsigned long>(in.size()), SECBUFFER_DATA, in.data()},
                              {0, SECBUFFER_EMPTY, nullptr}, {0, SECBUFFER_EMPTY, nullptr}, {0, SECBUFFER_EMPTY, nullptr}};
            SecBufferDesc d{SECBUFFER_VERSION, 4, b};
            const SECURITY_STATUS r = DecryptMessage(&ctx, &d, 0, nullptr);
            if (r == SEC_E_INCOMPLETE_MESSAGE) return true;
            if (r != SEC_E_OK) return false;    // closed, or asks to renegotiate: connect again
            size_t extra = 0;
            for (const auto& x : b) if (x.BufferType == SECBUFFER_EXTRA) extra = x.cbBuffer;
            if (extra > in.size()) return false;
            in.erase(in.begin(), in.end() - static_cast<ptrdiff_t>(extra));
        }
        return true;
    }
};

// One connection, until it breaks or the stream is stopped.
bool connection(Session& ss, const Certs& certs, std::string& why) {
    Tls t;
    t.sock = dial(ss);
    if (t.sock == INVALID_SOCKET) { why = "cannot reach the server"; return false; }
    if (!t.handshake(ss, certs, why)) return false;
    ss.set("open");
    why = "the server closed the connection";
    while (!ss.stop) {
        std::string msg;
        {
            std::lock_guard<std::mutex> lk(ss.mu);
            if (!ss.out.empty()) { msg.swap(ss.out.front()); ss.out.pop_front(); }
        }
        if (!msg.empty() && !t.write(msg)) return true;
        const int k = readable(t.sock, msg.empty() ? kStepMs : 0);
        if (k < 0 || (k > 0 && (!receive(t.sock, t.in) || !t.drain()))) return true;
    }
    return true;
}

void work(std::shared_ptr<Session> ss) {
    WSADATA wd;
    if (WSAStartup(MAKEWORD(2, 2), &wd) != 0) { ss->set("retrying", "no network"); ss->done = true; return; }
    try {
        Certs certs;
        std::string why;
        if (!certs.load(ss->s, why)) {
            ss->set("off", why);                 // a file or password: START STREAM tries again
        } else {
            ULONGLONG wait = 2000;
            while (!ss->stop) {
                ss->set("connecting");
                const ULONGLONG since = GetTickCount64();
                // a server that lets us in and at once drops us is not tried every two seconds
                if (connection(*ss, certs, why) && GetTickCount64() - since >= 30000) wait = 2000;
                if (ss->stop) break;
                ss->set("retrying", why);
                for (ULONGLONG end = GetTickCount64() + wait; !ss->stop && GetTickCount64() < end;) Sleep(kStepMs);
                wait = (std::min)(wait * 2, static_cast<ULONGLONG>(30000));
            }
        }
    } catch (...) {                              // never take DCS down with us
        ss->set("off", "internal error");
    }                                            // the stored key is deleted by then
    WSACleanup();
    ss->done = true;
}

void stopLocked() {
    if (!g_session) return;
    g_session->stop = true;
    g_stopping.push_back(g_session);
    g_session.reset();
}

int l_tak_start(lua_State* L) {
    Settings s;
    s.host = luaL_checklstring(L, 1, nullptr);
    s.port = static_cast<int>(luaL_checknumber(L, 2));
    s.cert = luaL_checklstring(L, 3, nullptr);
    s.certPass = luaL_checklstring(L, 4, nullptr);
    s.ca = luaL_checklstring(L, 5, nullptr);
    s.caPass = luaL_checklstring(L, 6, nullptr);
    s.name = luaL_checklstring(L, 7, nullptr);
    if (s.host.empty() || s.port < 1 || s.port > 65535) {
        lua_pushnil(L); lua_pushstring(L, "bad server address"); return 2;
    }
    std::lock_guard<std::mutex> lk(g_mx);
    stopLocked();
    for (size_t i = g_stopping.size(); i-- > 0;)
        if (g_stopping[i]->done) g_stopping.erase(g_stopping.begin() + static_cast<ptrdiff_t>(i));
    auto ss = std::make_shared<Session>();
    ss->s = s;
    try { std::thread(work, ss).detach(); }
    catch (...) { lua_pushnil(L); lua_pushstring(L, "cannot start"); return 2; }
    g_session = ss;
    lua_pushboolean(L, 1);
    return 1;
}

int l_tak_send(lua_State* L) {
    size_t n = 0;
    const char* p = luaL_checklstring(L, 1, &n);
    std::lock_guard<std::mutex> lk(g_mx);
    bool queued = false;
    if (g_session && n && n < 64 * 1024) {
        std::lock_guard<std::mutex> q(g_session->mu);
        if (g_session->out.size() >= kMaxQueue) g_session->out.pop_front();
        g_session->out.emplace_back(p, n);
        queued = true;
    }
    lua_pushboolean(L, queued);
    return 1;
}

int l_tak_state(lua_State* L) {
    std::string state = "off", why;
    {
        std::lock_guard<std::mutex> lk(g_mx);
        if (g_session) {
            std::lock_guard<std::mutex> q(g_session->mu);
            state = g_session->state;
            why = g_session->why;
        }
    }
    lua_pushstring(L, state.c_str());
    lua_pushstring(L, why.c_str());
    return 2;
}

int l_tak_stop(lua_State*) {
    std::lock_guard<std::mutex> lk(g_mx);
    stopLocked();
    return 0;
}

}  // namespace

// DCS is closing the Lua state: give the threads a moment to delete the stored key.
void tak_stop_all() {
    std::lock_guard<std::mutex> lk(g_mx);
    stopLocked();
    const ULONGLONG end = GetTickCount64() + 1500;
    for (auto& s : g_stopping)
        while (!s->done && GetTickCount64() < end) Sleep(10);
    g_stopping.clear();
}

void tak_open(lua_State* L) {
    static const luaL_Reg fns[] = {
        {"tak_start", l_tak_start}, {"tak_send", l_tak_send}, {"tak_state", l_tak_state}, {"tak_stop", l_tak_stop},
        {nullptr, nullptr}};
    luaL_register(L, "armatak_sadl", fns);
    lua_settop(L, -2);
}
