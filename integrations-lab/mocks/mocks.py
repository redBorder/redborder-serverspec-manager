"""Mocks of the integrations lab.

- Syslog receiver: TCP and UDP on 5514 (published as 514).
- HTTP on 8084:
  /echo/...           answers with what it got (method, path, headers, body);
                      /echo/status/<code>, /echo/created (201), /echo/nocontent (204)
  /dsm/api/...        Deep Security Manager API (computers, firewall rules),
                      header api-secret-key = $DSM_API_KEY
  /_received/<kind>   what was received: syslog, echo, dsm (JSON list)
  /_reset             forget it
  /_received and /_reset need the header X-Mocks-Token = $MOCKS_TOKEN.
"""
import json, os, socket, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

DSM_KEY = os.environ.get('DSM_API_KEY', '')
TOKEN = os.environ.get('MOCKS_TOKEN', '')
LOCK = threading.Lock()
RECEIVED = {'syslog': [], 'echo': [], 'dsm': []}
MAX = 5000

def dsm_rules():
    return [{'ID': 10, 'name': 'Block attackers', 'action': 'deny', 'direction': 'incoming', 'sourceIPMultiple': ['1.1.1.1']},
            {'ID': 11, 'name': 'Allow web', 'action': 'allow', 'direction': 'incoming'}]
DSM = {'rules': dsm_rules()}

def record(kind, entry):
    entry['at'] = time.time()
    with LOCK:
        RECEIVED[kind].append(entry)
        del RECEIVED[kind][:-MAX]

def udp():
    s = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
    s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
    s.bind(('::', 5514))
    while True:
        data, addr = s.recvfrom(65535)
        record('syslog', {'proto': 'udp', 'from': addr[0], 'message': data.decode('utf-8', 'replace')})

def tcp_client(conn, addr):
    buf = b''
    conn.settimeout(300)
    try:
        while True:
            data = conn.recv(65535)
            if not data:
                break
            buf += data
            # Non-transparent framing (RFC 6587): one message per line
            while b'\n' in buf:
                line, buf = buf.split(b'\n', 1)
                record('syslog', {'proto': 'tcp', 'from': addr[0], 'framed': True, 'message': line.decode('utf-8', 'replace')})
    except OSError:
        pass
    if buf:
        record('syslog', {'proto': 'tcp', 'from': addr[0], 'framed': False, 'message': buf.decode('utf-8', 'replace')})
    conn.close()

def tcp():
    s = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
    s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(('::', 5514))
    s.listen(50)
    while True:
        conn, addr = s.accept()
        threading.Thread(target=tcp_client, args=(conn, addr), daemon=True).start()

class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def send_json(self, code, obj=None):
        body = b'' if obj is None else json.dumps(obj).encode()
        self.send_response(code)
        if obj is not None:
            self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def body(self):
        n = int(self.headers.get('Content-Length') or 0)
        return self.rfile.read(n).decode('utf-8', 'replace') if n else ''

    def handle_any(self):
        path = self.path.split('?', 1)[0]
        body = self.body()
        if path.startswith('/_'):
            if not TOKEN or self.headers.get('X-Mocks-Token') != TOKEN:
                return self.send_json(403, {'message': 'forbidden'})
            if path == '/_reset':
                with LOCK:
                    for v in RECEIVED.values():
                        v.clear()
                DSM['rules'] = dsm_rules()
                return self.send_json(200, {'ok': True})
            kind = path[len('/_received/'):] if path.startswith('/_received/') else ''
            if kind in RECEIVED:
                with LOCK:
                    return self.send_json(200, list(RECEIVED[kind]))
            return self.send_json(404, {'message': 'not found'})
        if path.startswith('/echo'):
            return self.echo(path, body)
        if path.startswith('/dsm/'):
            return self.dsm(path[len('/dsm'):], body)
        if path == '/health':
            return self.send_json(200, {'ok': True})
        self.send_json(404, {'message': 'not found'})

    def echo(self, path, body):
        entry = {'method': self.command, 'path': self.path, 'headers': dict(self.headers), 'body': body}
        record('echo', dict(entry))
        if path.startswith('/echo/status/'):
            code = int(path.rsplit('/', 1)[1])
            return self.send_json(code, {'message': 'boom %d' % code})
        if path == '/echo/nocontent':
            return self.send_json(204)
        self.send_json(201 if path == '/echo/created' else 200, entry)

    def dsm(self, path, body):
        ok = DSM_KEY and self.headers.get('api-secret-key') == DSM_KEY
        record('dsm', {'method': self.command, 'path': path, 'key_ok': bool(ok), 'version': self.headers.get('api-version'), 'body': body})
        if not ok:
            return self.send_json(401, {'message': 'Invalid API key'})
        if self.command == 'GET' and path == '/api/computers':
            return self.send_json(200, {'computers': [{'ID': 1, 'hostName': 'web01', 'lastIPUsed': '10.0.0.5'},
                                                      {'ID': 2, 'hostName': 'db01', 'lastIPUsed': '10.0.0.6'}]})
        if self.command == 'GET' and path == '/api/computers/1/firewall/rules':
            return self.send_json(200, {'firewallRules': DSM['rules']})
        if self.command == 'POST' and path.startswith('/api/computers/1/firewall/rules/'):
            rule_id = int(path.rsplit('/', 1)[1])
            data = json.loads(body or '{}')
            for rule in DSM['rules']:
                if rule['ID'] == rule_id:
                    rule.update({k: v for k, v in data.items() if k in ('sourceIPType', 'sourceIPMultiple')})
                    return self.send_json(200, rule)
        self.send_json(404, {'message': 'not found'})

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = handle_any

    def log_message(self, *args):
        pass

class Server(ThreadingHTTPServer):
    address_family = socket.AF_INET6
    def server_bind(self):
        self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        super().server_bind()

threading.Thread(target=udp, daemon=True).start()
threading.Thread(target=tcp, daemon=True).start()
Server(('::', 8084), Handler).serve_forever()
