// WebSocket client to the gateway hub (WAN transport), on WinHTTP.
// Included once by armatak_sadl.cpp; uses its logf() and Lua declarations.
//
// Two connections at most: 0 is the pilot's link, 1 a DCS server's (a server
// that is also flown on has both). ws_open starts a worker thread that connects,
// checks the hub's certificate pin, upgrades to a WebSocket and then reads
// messages into a queue; a second thread sends what ws_send queued. The DCS
// thread only touches the queues, so a slow or dead network never stalls a
// frame. ws_close cancels by closing the WinHTTP handles and detaches the
// threads (they own a shared_ptr to their state), so it never blocks either.
//
// Pin: base64url (no padding) of the SHA-256 of the server certificate's DER.
// With a pin, CA/name/date errors are ignored and the pin decides (the hub's
// certificate is usually self-signed). With an empty pin on wss://, normal CA
// validation applies (e.g. a hub with a Let's Encrypt certificate). The check
// runs after the TLS handshake and the upgrade response, before the client
// sends anything of its own: the upgrade request carries no secrets.
#pragma once
#include <winhttp.h>
#include <bcrypt.h>
#include <wincrypt.h>
#include <condition_variable>
#pragma comment(lib, "winhttp.lib")
#pragma comment(lib, "bcrypt.lib")
#pragma comment(lib, "crypt32.lib")

namespace hubws {

static constexpr size_t kMaxIn = 512;            // queued inbound messages
static constexpr size_t kMaxOut = 512;           // queued outbound messages
static constexpr size_t kMaxMsg = 256 * 1024;    // one message

struct Conn {
    std::mutex mu;
    std::condition_variable cv;
    std::deque<std::string> in, out;
    std::string state = "connecting";   // connecting | open | closed | failed
    std::string err;
    bool stop = false;
    HINTERNET session = nullptr, connect = nullptr, request = nullptr, ws = nullptr;

    void set(const char* st, const std::string& e = std::string()) {
        std::lock_guard<std::mutex> lk(mu);
        if (state == "closed" || state == "failed") return;   // first end wins
        state = st;
        if (!e.empty()) err = e;
    }
    bool stopping() { std::lock_guard<std::mutex> lk(mu); return stop; }
    // Close every handle (cancels a blocked WinHTTP call in another thread).
    void closeHandles() {
        HINTERNET h[4];
        {
            std::lock_guard<std::mutex> lk(mu);
            h[0] = ws; h[1] = request; h[2] = connect; h[3] = session;
            ws = request = connect = session = nullptr;
        }
        for (HINTERNET x : h) if (x) WinHttpCloseHandle(x);
    }
};

static constexpr int kConns = 2;
static std::shared_ptr<Conn> g_conns[kConns];
static std::mutex g_connMx;

static std::string winErr(const char* what, DWORD e = GetLastError()) {
    char b[160];
    snprintf(b, sizeof b, "%s failed (%lu)", what, (unsigned long)e);
    return b;
}

static std::wstring widen(const std::string& s) {
    if (s.empty()) return std::wstring();
    int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), nullptr, 0);
    std::wstring w(n, L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), &w[0], n);
    return w;
}

// ws[s]://host[:port][/path] -> parts. Returns false on a bad URL.
static bool parseUrl(const std::string& url, bool& secure, std::string& host, INTERNET_PORT& port, std::string& path) {
    std::string rest;
    if (url.rfind("wss://", 0) == 0) { secure = true; rest = url.substr(6); }
    else if (url.rfind("ws://", 0) == 0) { secure = false; rest = url.substr(5); }
    else return false;
    size_t slash = rest.find('/');
    std::string hp = rest.substr(0, slash);
    path = slash == std::string::npos ? "/" : rest.substr(slash);
    port = secure ? 443 : 80;
    if (!hp.empty() && hp[0] == '[') {                      // [ipv6]:port
        size_t rb = hp.find(']');
        if (rb == std::string::npos) return false;
        host = hp.substr(1, rb - 1);
        if (rb + 1 < hp.size() && hp[rb + 1] == ':') port = (INTERNET_PORT)atoi(hp.c_str() + rb + 2);
    } else {
        size_t colon = hp.rfind(':');
        host = hp.substr(0, colon);
        if (colon != std::string::npos) port = (INTERNET_PORT)atoi(hp.c_str() + colon + 1);
    }
    return !host.empty() && port != 0;
}

static std::string b64url(const unsigned char* p, size_t n) {
    static const char* a = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    std::string o;
    for (size_t i = 0; i < n; i += 3) {
        unsigned v = p[i] << 16 | (i + 1 < n ? p[i + 1] << 8 : 0) | (i + 2 < n ? p[i + 2] : 0);
        o += a[(v >> 18) & 63];
        o += a[(v >> 12) & 63];
        if (i + 1 < n) o += a[(v >> 6) & 63];
        if (i + 2 < n) o += a[v & 63];
    }
    return o;
}

static bool sha256(const unsigned char* p, ULONG n, unsigned char out[32]) {
    BCRYPT_ALG_HANDLE alg = nullptr;
    BCRYPT_HASH_HANDLE h = nullptr;
    bool ok = BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, nullptr, 0) == 0
           && BCryptCreateHash(alg, &h, nullptr, 0, nullptr, 0, 0) == 0
           && BCryptHashData(h, (PUCHAR)p, n, 0) == 0
           && BCryptFinishHash(h, out, 32, 0) == 0;
    if (h) BCryptDestroyHash(h);
    if (alg) BCryptCloseAlgorithmProvider(alg, 0);
    return ok;
}

// The pin of the server certificate on `request`, or "" (err set).
static std::string serverPin(HINTERNET request, std::string& err) {
    PCCERT_CONTEXT cert = nullptr;
    DWORD sz = sizeof cert;
    if (!WinHttpQueryOption(request, WINHTTP_OPTION_SERVER_CERT_CONTEXT, &cert, &sz) || !cert) {
        err = winErr("query server certificate");
        return std::string();
    }
    unsigned char d[32];
    bool ok = sha256(cert->pbCertEncoded, cert->cbCertEncoded, d);
    CertFreeCertificateContext(cert);
    if (!ok) { err = "sha256 failed"; return std::string(); }
    return b64url(d, 32);
}

static void sender(std::shared_ptr<Conn> c) {
    for (;;) {
        std::string msg;
        HINTERNET ws;
        {
            std::unique_lock<std::mutex> lk(c->mu);
            c->cv.wait(lk, [&] { return c->stop || !c->out.empty(); });
            if (c->stop) return;
            msg.swap(c->out.front());
            c->out.pop_front();
            ws = c->ws;
        }
        if (!ws) return;
        DWORD e = WinHttpWebSocketSend(ws, WINHTTP_WEB_SOCKET_UTF8_MESSAGE_BUFFER_TYPE,
                                       (PVOID)msg.data(), (DWORD)msg.size());
        if (e != NO_ERROR) {
            if (!c->stopping()) { c->set("failed", winErr("WebSocket send", e)); logf("hub: %s", c->err.c_str()); }
            c->closeHandles();
            return;
        }
    }
}

static void worker(std::shared_ptr<Conn> c, std::string url, std::string pin) {
    bool secure = false;
    std::string host, path;
    INTERNET_PORT port = 0;
    auto fail = [&](const std::string& e) {
        if (!c->stopping()) { c->set("failed", e); logf("hub: %s", e.c_str()); }
        c->closeHandles();
        std::lock_guard<std::mutex> lk(c->mu);
        c->stop = true;
        c->cv.notify_all();
    };
    if (!parseUrl(url, secure, host, port, path)) { fail("bad hub url"); return; }

    HINTERNET s = WinHttpOpen(L"armatak-sadl", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                              WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    if (!s) s = WinHttpOpen(L"armatak-sadl", WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
                            WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    if (!s) { fail(winErr("WinHttpOpen")); return; }
    { std::lock_guard<std::mutex> lk(c->mu); if (c->stop) { WinHttpCloseHandle(s); return; } c->session = s; }
    // Receive timeout above the 15 s ping cadence, in case it also applies to
    // WebSocket receives; the Lua side drops a link silent for 45 s anyway.
    WinHttpSetTimeouts(s, 10000, 10000, 15000, 60000);

    HINTERNET cn = WinHttpConnect(s, widen(host).c_str(), port, 0);
    if (!cn) { fail(winErr("WinHttpConnect")); return; }
    { std::lock_guard<std::mutex> lk(c->mu); c->connect = cn; }

    HINTERNET rq = WinHttpOpenRequest(cn, L"GET", widen(path).c_str(), nullptr, WINHTTP_NO_REFERER,
                                      WINHTTP_DEFAULT_ACCEPT_TYPES, secure ? WINHTTP_FLAG_SECURE : 0);
    if (!rq) { fail(winErr("WinHttpOpenRequest")); return; }
    { std::lock_guard<std::mutex> lk(c->mu); c->request = rq; }
    if (secure && !pin.empty()) {
        DWORD f = SECURITY_FLAG_IGNORE_UNKNOWN_CA | SECURITY_FLAG_IGNORE_CERT_DATE_INVALID
                | SECURITY_FLAG_IGNORE_CERT_CN_INVALID | SECURITY_FLAG_IGNORE_CERT_WRONG_USAGE;
        WinHttpSetOption(rq, WINHTTP_OPTION_SECURITY_FLAGS, &f, sizeof f);
    }
    if (!WinHttpSetOption(rq, WINHTTP_OPTION_UPGRADE_TO_WEB_SOCKET, nullptr, 0)) { fail(winErr("upgrade option")); return; }
    if (!WinHttpSendRequest(rq, WINHTTP_NO_ADDITIONAL_HEADERS, 0, WINHTTP_NO_REQUEST_DATA, 0, 0, 0)) {
        fail(winErr("WinHttpSendRequest")); return;
    }
    if (!WinHttpReceiveResponse(rq, nullptr)) { fail(winErr("WinHttpReceiveResponse")); return; }
    if (secure && !pin.empty()) {
        std::string e;
        std::string got = serverPin(rq, e);
        if (got.empty()) { fail(e); return; }
        if (got != pin) { fail("hub certificate does not match the pin (got " + got + ")"); return; }
    }
    DWORD code = 0, csz = sizeof code;
    WinHttpQueryHeaders(rq, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, WINHTTP_HEADER_NAME_BY_INDEX,
                        &code, &csz, WINHTTP_NO_HEADER_INDEX);
    if (code != 101) { char b[64]; snprintf(b, sizeof b, "hub answered HTTP %lu, not a WebSocket", (unsigned long)code); fail(b); return; }
    HINTERNET ws = WinHttpWebSocketCompleteUpgrade(rq, 0);
    if (!ws) { fail(winErr("WinHttpWebSocketCompleteUpgrade")); return; }
    {
        std::lock_guard<std::mutex> lk(c->mu);
        if (c->stop) { WinHttpCloseHandle(ws); return; }
        c->ws = ws;
        c->request = nullptr;
    }
    WinHttpCloseHandle(rq);
    c->set("open");
    logf("hub: connected to %s", url.c_str());
    std::thread(sender, c).detach();

    std::vector<char> buf(65536);
    std::string msg;
    for (;;) {
        DWORD n = 0;
        WINHTTP_WEB_SOCKET_BUFFER_TYPE type;
        DWORD e = WinHttpWebSocketReceive(ws, buf.data(), (DWORD)buf.size(), &n, &type);
        if (e != NO_ERROR) { fail(c->stopping() ? std::string() : winErr("WebSocket receive", e)); return; }
        if (type == WINHTTP_WEB_SOCKET_CLOSE_BUFFER_TYPE) {
            c->set("closed", "hub closed the connection");
            logf("hub: closed by the hub");
            c->closeHandles();
            std::lock_guard<std::mutex> lk(c->mu);
            c->stop = true;
            c->cv.notify_all();
            return;
        }
        msg.append(buf.data(), n);
        if (msg.size() > kMaxMsg) { fail("hub message too large"); return; }
        if (type == WINHTTP_WEB_SOCKET_UTF8_MESSAGE_BUFFER_TYPE || type == WINHTTP_WEB_SOCKET_BINARY_MESSAGE_BUFFER_TYPE) {
            std::lock_guard<std::mutex> lk(c->mu);
            if (c->in.size() < kMaxIn) c->in.push_back(std::move(msg));
            msg.clear();
        }
    }
}

static void closeConn(const std::shared_ptr<Conn>& c) {
    if (!c) return;
    {
        std::lock_guard<std::mutex> lk(c->mu);
        c->stop = true;
        if (c->state != "failed") c->state = "closed";
        c->cv.notify_all();
    }
    c->closeHandles();
}

}  // namespace hubws

// Optional last argument of every ws_* function: which connection (default 0).
static std::shared_ptr<hubws::Conn>& connArg(lua_State* L, int arg) {
    int i = (int)luaL_optnumber(L, arg, 0);
    return hubws::g_conns[i > 0 && i < hubws::kConns ? i : 0];
}

// ws_open(url [, pin [, conn]]) -> true | nil, err   (closes that connection first)
static int l_ws_open(lua_State* L) {
    std::string url = luaL_checklstring(L, 1, nullptr);
    std::string pin = luaL_optlstring(L, 2, "", nullptr);
    bool secure; std::string host, path; INTERNET_PORT port;
    if (!hubws::parseUrl(url, secure, host, port, path)) { lua_pushnil(L); lua_pushstring(L, "bad hub url"); return 2; }
    auto c = std::make_shared<hubws::Conn>();
    auto& slot = connArg(L, 3);
    {
        std::lock_guard<std::mutex> lk(hubws::g_connMx);
        hubws::closeConn(slot);
        slot = c;
    }
    std::thread(hubws::worker, c, url, pin).detach();
    logf("hub: connecting to %s%s", url.c_str(), pin.empty() ? " (no pin)" : " (pinned)");
    lua_pushboolean(L, 1);
    return 1;
}

// ws_send(text [, conn]) -> true | nil, err
static int l_ws_send(lua_State* L) {
    size_t n = 0;
    const char* d = luaL_checklstring(L, 1, &n);
    std::shared_ptr<hubws::Conn> c;
    auto& slot = connArg(L, 2);
    { std::lock_guard<std::mutex> lk(hubws::g_connMx); c = slot; }
    if (!c) { lua_pushnil(L); lua_pushstring(L, "not connected"); return 2; }
    std::lock_guard<std::mutex> lk(c->mu);
    if (c->state != "open") { lua_pushnil(L); lua_pushstring(L, c->state.c_str()); return 2; }
    if (c->out.size() >= hubws::kMaxOut) { lua_pushnil(L); lua_pushstring(L, "send queue full"); return 2; }
    c->out.emplace_back(d, n);
    c->cv.notify_all();
    lua_pushboolean(L, 1);
    return 1;
}

// ws_poll([conn]) -> { text, ... }, state, err
static int l_ws_poll(lua_State* L) {
    std::shared_ptr<hubws::Conn> c;
    auto& slot = connArg(L, 1);
    { std::lock_guard<std::mutex> lk(hubws::g_connMx); c = slot; }
    std::deque<std::string> q;
    std::string st = "closed", err;
    if (c) {
        std::lock_guard<std::mutex> lk(c->mu);
        q.swap(c->in);
        st = c->state;
        err = c->err;
    }
    lua_createtable(L, (int)q.size(), 0);
    int i = 1;
    for (auto& m : q) { lua_pushlstring(L, m.data(), m.size()); lua_rawseti(L, -2, i++); }
    lua_pushstring(L, st.c_str());
    if (err.empty()) lua_pushnil(L); else lua_pushstring(L, err.c_str());
    return 3;
}

static void wsCloseSlot(std::shared_ptr<hubws::Conn>& slot) {
    std::shared_ptr<hubws::Conn> c;
    { std::lock_guard<std::mutex> lk(hubws::g_connMx); c.swap(slot); }
    if (c) { hubws::closeConn(c); logf("hub: connection closed"); }
}

// ws_close([conn])
static int l_ws_close(lua_State* L) { wsCloseSlot(connArg(L, 1)); return 0; }

static void wsCloseAll() { for (auto& slot : hubws::g_conns) wsCloseSlot(slot); }
