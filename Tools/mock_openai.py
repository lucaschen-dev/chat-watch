#!/usr/bin/env python3
"""A local stand-in for OpenAI's sign-in and Responses endpoints.

It follows the "Sign in with ChatGPT" open-source client flow closely enough
to exercise both apps end to end in the simulators without a real account:

    python3 Tools/mock_openai.py --auto-approve

Then launch the Debug builds of both apps with the argument
    -mockPort 8787

It is strict on purpose: a request the real service would reject is rejected
here too, so client mistakes show up early. Needs the `openssl` command.

Questions containing 「用量上限」 or 「中断」 trigger a usage-limit failure or a
cut-off stream, for checking how the watch shows those.
"""

import argparse
import base64
import hashlib
import json
import os
import re
import secrets
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlencode, urlparse

REQUIRED_SCOPES = {"openid", "profile", "email", "offline_access", "resource.invoke", "chatgpt.tokens.use.direct"}
GRANTED_SCOPE = "chatgpt.tokens.use.direct email offline_access openid profile resource.invoke"
FORBIDDEN_FIELDS = [
    "background", "conversation", "max_output_tokens", "max_tool_calls", "metadata", "moderation", "multi_agent",
    "prompt", "prompt_cache_retention", "safety_identifier", "temperature", "top_logprobs", "top_p", "truncation",
    "user", "previous_response_id",
]
MODELS = [
    {"slug": "gpt-6.1-sol", "display_name": "GPT-6.1 Sol", "visibility": "list"},
    {"slug": "gpt-6.1-luna", "display_name": "GPT-6.1 Luna", "visibility": "list"},
    {"slug": "gpt-6.1-mini", "display_name": "GPT-6.1 mini", "visibility": "list"},
    {"slug": "gpt-internal-eval", "display_name": "Internal", "visibility": "hide"},
]


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


class Signer:
    def __init__(self):
        self.dir = tempfile.mkdtemp(prefix="mock-openai-")
        self.key = os.path.join(self.dir, "key.pem")
        subprocess.run(["openssl", "genrsa", "-out", self.key, "2048"], check=True, capture_output=True)
        out = subprocess.run(["openssl", "rsa", "-in", self.key, "-noout", "-modulus"], check=True, capture_output=True)
        modulus = out.stdout.decode().strip().split("=", 1)[1]
        self.kid = "mock-key-1"
        self.jwk = {"kty": "RSA", "kid": self.kid, "use": "sig", "alg": "RS256",
                    "n": b64url(bytes.fromhex(modulus)), "e": "AQAB"}

    def jwt(self, claims: dict) -> str:
        header = b64url(json.dumps({"alg": "RS256", "kid": self.kid, "typ": "JWT"}).encode())
        payload = b64url(json.dumps(claims).encode())
        signing_input = f"{header}.{payload}".encode()
        signature = subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", self.key], input=signing_input, check=True, capture_output=True
        ).stdout
        return f"{header}.{payload}.{b64url(signature)}"


class State:
    def __init__(self, args):
        self.args = args
        self.lock = threading.Lock()
        self.signer = Signer()
        self.clients = {}    # client_id -> {"host": ..., "subject": ...}
        self.codes = {}      # code -> authorization details
        self.sessions = {}   # refresh_token -> session
        self.access = {}     # access_token -> {"expires": ..., "session": ...}
        self.spent_refresh = set()
        self.counter = 0

    def next_id(self, prefix):
        self.counter += 1
        return f"{prefix}_{self.counter}_{secrets.token_urlsafe(8)}"


def log(message):
    print(time.strftime("%H:%M:%S"), message, flush=True)


class Handler(BaseHTTPRequestHandler):
    server_version = "MockOpenAI/1"
    protocol_version = "HTTP/1.1"
    state: State = None

    def log_message(self, *_):
        pass

    # -- helpers -----------------------------------------------------------

    def send_json(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("x-request-id", "req_" + secrets.token_hex(6))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)

    def send_html(self, status, html):
        data = html.encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)

    def redirect(self, location):
        self.send_response(302)
        self.send_header("Location", location)
        self.send_header("Content-Length", "0")
        self.send_header("Connection", "close")
        self.end_headers()

    def read_body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(length) if length else b""

    def bearer_session(self):
        """Returns the session for a valid, unexpired access token, else answers 401."""
        header = self.headers.get("Authorization", "")
        token = header[7:] if header.startswith("Bearer ") else ""
        with self.state.lock:
            entry = self.state.access.get(token)
        if not entry or entry["expires"] <= time.time():
            log(f"  -> 401 ({'expired' if entry else 'unknown'} access token)")
            self.send_json(401, {"detail": "The signed identity was not accepted."})
            return None
        return entry["session"]

    # -- routing -----------------------------------------------------------

    def do_GET(self):
        url = urlparse(self.path)
        log(f"GET  {url.path}")
        if url.path == "/api/accounts/authorize":
            return self.authorize(parse_qs(url.query, keep_blank_values=True))
        if url.path == "/api/accounts/authorize/decision":
            return self.decision(parse_qs(url.query))
        if url.path == "/.well-known/jwks.json":
            return self.send_json(200, {"keys": [self.state.signer.jwk]})
        if url.path == "/.well-known/openid-configuration":
            base = self.state.args.issuer
            return self.send_json(200, {
                "issuer": base,
                "authorization_endpoint": base + "/api/accounts/authorize",
                "token_endpoint": base + "/api/accounts/oauth/token",
                "revocation_endpoint": base + "/api/accounts/oauth/revoke",
                "jwks_uri": base + "/.well-known/jwks.json",
            })
        if url.path == "/v1/models":
            if self.bearer_session() is None:
                return
            return self.send_json(200, {"models": MODELS})
        self.send_json(404, {"detail": "Not found"})

    def do_POST(self):
        url = urlparse(self.path)
        log(f"POST {url.path}")
        body = self.read_body()
        if url.path == "/api/accounts/oauth/token":
            return self.token({k: v[0] for k, v in parse_qs(body.decode(), keep_blank_values=True).items()})
        if url.path == "/api/accounts/oauth/revoke":
            return self.revoke({k: v[0] for k, v in parse_qs(body.decode()).items()})
        if url.path == "/v1/responses":
            return self.create_response(body)
        self.send_json(404, {"error": {"code": "subscription_sharing_route_not_supported", "message": "Unsupported route"}})

    # -- authorization -----------------------------------------------------

    def authorize(self, query):
        get = lambda key: (query.get(key) or [""])[0]
        problems = []
        client_id = get("client_id")
        new_registration = client_id == "dynamic_agent_client"
        with self.state.lock:
            known = client_id in self.state.clients
        if not new_registration and not known:
            problems.append(f"unknown client_id {client_id!r}")
        if new_registration and not get("agent_name_hint"):
            problems.append("agent_name_hint is required for a new registration")
        if not new_registration and get("agent_name_hint"):
            problems.append("agent_name_hint must be omitted when re-authorizing")
        host = get("ext_agent_host_id")
        if not re.match(r"^(urn:uuid:[0-9a-f-]{36}|urn:ietf:params:oauth:jwk-thumbprint:.+|did:key:.+)$", host):
            problems.append(f"ext_agent_host_id has an unsupported format: {host!r}")
        if get("response_type") != "code":
            problems.append("response_type must be code")
        redirect_uri = get("redirect_uri")
        if not re.match(r"^http://127\.0\.0\.1:\d+/auth/callback$", redirect_uri):
            problems.append(f"redirect_uri must be http://127.0.0.1:<port>/auth/callback, got {redirect_uri!r}")
        missing = REQUIRED_SCOPES - set(get("scope").split())
        if missing:
            problems.append(f"scope is missing {sorted(missing)}")
        if get("resource") != "https://api.openai.com/v1":
            problems.append("resource must be https://api.openai.com/v1")
        if get("code_challenge_method") != "S256" or len(get("code_challenge")) < 43:
            problems.append("an S256 code_challenge is required")
        for key in ("state", "nonce"):
            if len(get(key)) < 16:
                problems.append(f"{key} is missing or too short")
        if problems:
            log("  -> 400 " + "; ".join(problems))
            items = "".join(f"<li>{p}</li>" for p in problems)
            return self.send_html(400, f"<h2>Invalid authorization request</h2><ul>{items}</ul>")

        ticket = secrets.token_urlsafe(16)
        with self.state.lock:
            self.state.codes["ticket:" + ticket] = {
                "client_id": client_id, "new": new_registration, "host": host, "redirect_uri": redirect_uri,
                "challenge": get("code_challenge"), "nonce": get("nonce"), "state": get("state"),
                "name": get("agent_name_hint"), "prompt": get("prompt"), "hinted": bool(get("id_token_hint")),
            }
        kind = "new registration" if new_registration else f"re-authorization of {client_id}"
        log(f"  -> ok ({kind}, host {host[:22]}…, hint={'yes' if get('id_token_hint') else 'no'})")
        if self.state.args.auto_approve:
            return self.conclude(ticket, allow=True)

        name = get("agent_name_hint") or client_id
        self.send_html(200, f"""<!doctype html><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<body style="font: 17px -apple-system; max-width: 30em; margin: 3em auto; padding: 0 1.2em">
<h2>Mock OpenAI sign-in</h2>
<p><b>{name}</b> wants to sign you in as <b>{self.state.args.email}</b> and use your ChatGPT plan.</p>
<p><a id="allow" href="/api/accounts/authorize/decision?ticket={ticket}&allow=1"
   style="display:block;text-align:center;padding:14px;border-radius:14px;background:#111;color:#fff;text-decoration:none">Allow</a></p>
<p><a id="deny" href="/api/accounts/authorize/decision?ticket={ticket}&allow=0"
   style="display:block;text-align:center;padding:14px;border-radius:14px;background:#eee;color:#111;text-decoration:none">Deny</a></p>
</body>""")

    def decision(self, query):
        ticket = (query.get("ticket") or [""])[0]
        self.conclude(ticket, allow=(query.get("allow") or ["0"])[0] == "1")

    def conclude(self, ticket, allow):
        with self.state.lock:
            request = self.state.codes.pop("ticket:" + ticket, None)
            if not request:
                return self.send_html(400, "<h2>This sign-in page has expired</h2>")
            params = {"state": request["state"]}
            if not allow:
                params["error"] = "access_denied"
            else:
                client_id = request["client_id"]
                if request["new"]:
                    client_id = self.state.next_id("oaiapp_mock")
                    self.state.clients[client_id] = {"host": request["host"], "subject": "user-mock-1"}
                    params["client_id"] = client_id
                code = secrets.token_urlsafe(24)
                self.state.codes[code] = dict(request, issued_client_id=client_id, created=time.time())
                params["code"] = code
                params["scope"] = GRANTED_SCOPE
        log(f"  -> redirect to callback ({'approved' if allow else 'denied'})")
        self.redirect(request["redirect_uri"] + "?" + urlencode(params))

    # -- tokens ------------------------------------------------------------

    def issue(self, session, nonce=None):
        args = self.state.args
        now = int(time.time())
        access = "mock-access-" + secrets.token_urlsafe(18)
        refresh = "mock-refresh-" + secrets.token_urlsafe(18)
        claims = {"iss": args.issuer, "aud": session["client_id"], "sub": session["subject"],
                  "email": args.email, "name": "Mock User", "iat": now, "exp": now + 3600}
        if nonce:
            claims["nonce"] = nonce
        with self.state.lock:
            old = session.get("refresh")
            if old:
                self.state.sessions.pop(old, None)
                self.state.spent_refresh.add(old)
            session["refresh"] = refresh
            self.state.sessions[refresh] = session
            self.state.access[access] = {"expires": now + args.access_ttl, "session": session}
        return {
            "access_token": access, "refresh_token": refresh, "id_token": self.state.signer.jwt(claims),
            "token_type": "Bearer", "expires_in": args.access_ttl, "scope": GRANTED_SCOPE,
            "earliest_refresh_at": now,
        }

    def token(self, form):
        grant = form.get("grant_type")
        if form.get("client_secret"):
            return self.send_json(400, {"error": "invalid_request", "error_description": "public clients send no secret"})
        if form.get("resource") != "https://api.openai.com/v1":
            return self.send_json(400, {"error": "invalid_target", "error_description": "resource is required"})

        if grant == "authorization_code":
            with self.state.lock:
                request = self.state.codes.pop(form.get("code", ""), None)
            if not request:
                log("  -> invalid_grant (unknown or reused code)")
                return self.send_json(400, {"error": "invalid_grant", "error_description": "unknown or used code"})
            challenge = b64url(hashlib.sha256(form.get("code_verifier", "").encode()).digest())
            reason = None
            if form.get("client_id") != request["issued_client_id"]:
                reason = "client_id does not match the issued client"
            elif form.get("redirect_uri") != request["redirect_uri"]:
                reason = "redirect_uri does not match the authorization request"
            elif challenge != request["challenge"]:
                reason = "PKCE verifier does not match the challenge"
            if reason:
                log("  -> invalid_grant (" + reason + ")")
                return self.send_json(400, {"error": "invalid_grant", "error_description": reason})
            session = {"client_id": request["issued_client_id"], "subject": "user-mock-1", "host": request["host"]}
            log(f"  -> tokens issued to {session['client_id']} (code exchange, PKCE ok)")
            return self.send_json(200, self.issue(session, nonce=request["nonce"]))

        if grant == "refresh_token":
            token = form.get("refresh_token", "")
            with self.state.lock:
                session = self.state.sessions.get(token)
                reused = token in self.state.spent_refresh
            if reused:
                log("  -> refresh_token_reused")
                return self.send_json(400, {"error": "refresh_token_reused"})
            if not session or session["client_id"] != form.get("client_id"):
                log("  -> invalid_grant (refresh)")
                return self.send_json(400, {"error": "invalid_grant"})
            log(f"  -> tokens rotated for {session['client_id']}")
            return self.send_json(200, self.issue(session))

        self.send_json(400, {"error": "unsupported_grant_type"})

    def revoke(self, form):
        token = form.get("token", "")
        with self.state.lock:
            session = self.state.sessions.pop(token, None)
            if session:
                self.state.spent_refresh.add(token)
                for key in [k for k, v in self.state.access.items() if v["session"] is session]:
                    del self.state.access[key]
        log(f"  -> revoked ({'session ended' if session else 'already invalid'})")
        self.send_response(200)
        self.send_header("Content-Length", "0")
        self.send_header("Connection", "close")
        self.end_headers()

    # -- responses ---------------------------------------------------------

    def create_response(self, raw):
        session = self.bearer_session()
        if session is None:
            return
        try:
            body = json.loads(raw)
        except ValueError:
            return self.send_json(400, {"error": {"code": "invalid_json", "message": "Body is not JSON"}})

        def unsupported(param, message):
            log(f"  -> 400 unsupported ({param})")
            self.send_json(400, {"error": {
                "code": "subscription_sharing_unsupported_capability", "param": param, "message": message}})

        if body.get("store") is not False:
            return unsupported("store", "store must be false")
        if body.get("stream") is not True:
            return unsupported("stream", "stream must be true")
        if not isinstance(body.get("input"), list) or not body["input"]:
            return unsupported("input", "input must be a non-empty array")
        for field in FORBIDDEN_FIELDS:
            if field in body:
                return unsupported(field, f"{field} is not supported")
        for item in body["input"]:
            if item.get("role") == "system":
                return unsupported("input", "system messages are rejected; use instructions")
        model = body.get("model")
        if model not in [m["slug"] for m in MODELS]:
            return unsupported("model", f"model {model!r} is not available")

        turns = [i for i in body["input"] if i.get("role") == "user"]
        question = turns[-1].get("content", "") if turns else ""
        if not isinstance(question, str):
            question = json.dumps(question, ensure_ascii=False)
        name = next(m["display_name"] for m in MODELS if m["slug"] == model)
        answer = (
            f"这是来自 **{name}** 的模拟回答。你问的是：「{question}」。"
            f"这是本次对话的第 {len(turns)} 轮，我能看到之前的 {len(body['input']) - 1} 条消息。"
            "真实环境里，这里会是 ChatGPT 的回答，并且一边生成一边显示在手表上。"
        )
        log(f"  -> streaming with {model}, {len(body['input'])} input items")

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("x-request-id", "req_" + secrets.token_hex(6))
        self.send_header("Connection", "close")
        self.end_headers()

        def emit(event):
            self.wfile.write(f"event: {event['type']}\ndata: {json.dumps(event, ensure_ascii=False)}\n\n".encode())
            self.wfile.flush()

        try:
            emit({"type": "response.created", "response": {"id": "resp_mock", "status": "in_progress"}})
            time.sleep(self.state.args.think)
            pieces = re.findall(r".{1,4}", answer, flags=re.S)
            for index, piece in enumerate(pieces):
                if "中断" in question and index == len(pieces) // 2:
                    log("  -> stream cut off on purpose")
                    return
                if "用量上限" in question and index == 6:
                    emit({"type": "response.failed", "response": {"status": "failed", "error": {
                        "code": "subscription_sharing_usage_limit_exceeded", "message": "Usage limit reached"}}})
                    log("  -> response.failed (usage limit) on purpose")
                    return
                emit({"type": "response.output_text.delta", "delta": piece})
                time.sleep(self.state.args.delay)
            emit({"type": "response.output_text.done", "text": answer})
            emit({"type": "response.completed", "response": {"id": "resp_mock", "status": "completed"}})
            log("  -> response.completed")
        except (BrokenPipeError, ConnectionResetError):
            log("  -> client went away mid-stream")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int, default=8787)
    parser.add_argument("--issuer", help="defaults to http://127.0.0.1:<port>")
    parser.add_argument("--email", default="tester@example.com")
    parser.add_argument("--access-ttl", type=int, default=3600, help="access-token lifetime in seconds")
    parser.add_argument("--auto-approve", action="store_true", help="skip the consent page")
    parser.add_argument("--think", type=float, default=0.8, help="pause before the first token")
    parser.add_argument("--delay", type=float, default=0.05, help="pause between tokens")
    args = parser.parse_args()
    args.issuer = args.issuer or f"http://127.0.0.1:{args.port}"

    Handler.state = State(args)
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    server.daemon_threads = True
    log(f"mock OpenAI listening on {args.issuer} (access tokens live {args.access_ttl}s)")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
