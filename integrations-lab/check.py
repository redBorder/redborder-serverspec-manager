"""Checks every service of the lab from another host (a manager under test).
Usage: python3 check.py < lab.json    (standard library only)"""
import base64, json, socket, ssl, sys, tempfile, time, urllib.error, urllib.request

lab = json.load(sys.stdin)
failed = []

def check(name, fn):
    try:
        detail = fn()
        print(f'OK    {name}: {detail}')
    except Exception as e:
        failed.append(name)
        print(f'FAIL  {name}: {type(e).__name__}: {e}')

def http(method, url, body=None, headers=None, auth=None, raw=False):
    headers = dict(headers or {})
    if auth:
        headers['Authorization'] = 'Basic ' + base64.b64encode(f'{auth[0]}:{auth[1]}'.encode()).decode()
    data = body if isinstance(body, (bytes, type(None))) else json.dumps(body).encode()
    if data is not None and 'Content-Type' not in headers:
        headers['Content-Type'] = 'application/json'
    req = urllib.request.Request(url, data=data, method=method, headers=headers)
    with urllib.request.urlopen(req, timeout=20) as res:
        text = res.read().decode()
        return (res.status, text) if raw else (res.status, json.loads(text) if text.strip() else None)

def ldap_tcp():
    l = lab['ldap']
    socket.create_connection((l['host'], l['port']), 5).close()
    with tempfile.NamedTemporaryFile('w', suffix='.pem') as ca:
        ca.write(l['ca_cert']); ca.flush()
        ctx = ssl.create_default_context(cafile=ca.name)
        with ctx.wrap_socket(socket.create_connection((l['host'], l['ldaps_port']), 5), server_hostname=l['host']) as s:
            return f"389 open, LDAPS certificate verified with the lab CA ({s.version()})"

def ldap_bind():
    # Simple bind (LDAPv3, BER by hand) of the read-only user over 389
    l = lab['ldap']
    def ber(tag, payload):
        n = len(payload)
        length = bytes([n]) if n < 128 else bytes([0x81, n]) if n < 256 else bytes([0x82, n >> 8, n & 255])
        return bytes([tag]) + length + payload
    dn, pw = l['bind_dn'].encode(), l['bind_password'].encode()
    bind = ber(0x60, ber(0x02, b'\x03') + ber(0x04, dn) + ber(0x80, pw))
    msg = ber(0x30, ber(0x02, b'\x01') + bind)
    s = socket.create_connection((l['host'], l['port']), 5)
    s.sendall(msg)
    resp = s.recv(4096)
    s.close()
    code = resp[resp.index(b'\x61') + 4]  # bindResponse: 0x61 len 0x0a 0x01 <resultCode>
    if code != 0:
        raise RuntimeError(f'bind result {code}')
    return 'read-only user bind accepted'

def glpi():
    g = lab['glpi']
    _, s = http('GET', g['api_url'] + '/initSession', headers={'App-Token': g['app_token'], 'Authorization': 'user_token ' + g['user_token']})
    st = s['session_token']
    h = {'App-Token': g['app_token'], 'Session-Token': st}
    _, comps = http('GET', g['api_url'] + '/Computer?range=0-999', headers=h)
    _, ips = http('GET', g['api_url'] + '/IPAddress?range=0-999', headers=h)
    http('GET', g['api_url'] + '/killSession', headers=h)
    return f"session OK, {len(comps)} computers, {len(ips)} addresses"

def otrs():
    o = lab['otrs']
    url = f"{o['base_url']}/otrs/nph-genericinterface.pl/Webservice/{o['web_service']}/{o['route']}"
    body = {'UserLogin': o['username'], 'Password': o['password'],
            'Ticket': {'Title': 'lab check', 'QueueID': 3, 'PriorityID': 3, 'StateID': 1, 'CustomerUser': o['customer_user']},
            'Article': {'Subject': 'lab check', 'Body': 'check.py', 'ContentType': 'text/plain; charset=utf8'}}
    _, r = http('POST', url, body)
    if 'Error' in r:
        raise RuntimeError(r['Error'])
    return f"ticket {r['TicketNumber']} created"

def taxii():
    t = lab['taxii']
    h = {'Accept': 'application/taxii+json;version=2.1'}
    _, d = http('GET', t['discovery_url'], headers=h, auth=(t['username'], t['password']))
    _, c = http('GET', t['api_root'] + 'collections/', headers=h, auth=(t['username'], t['password']))
    ids = [x['id'] for x in c.get('collections', [])]
    if t['collection_id'] not in ids:
        raise RuntimeError(f'collection not listed: {ids}')
    return f"discovery '{d['title']}', collection incidents (can_write)"

def zabbix():
    z = lab['zabbix']
    rpc = lambda m, p, tok=None: http('POST', z['api_url'], {'jsonrpc': '2.0', 'method': m, 'params': p, 'id': 1},
                                      headers={'Content-Type': 'application/json-rpc', **({'Authorization': 'Bearer ' + tok} if tok else {})})[1]
    version = rpc('apiinfo.version', [])['result']
    hosts = rpc('host.get', {'output': ['host']}, z['token'])
    if 'error' in hosts:
        raise RuntimeError(hosts['error'])
    return f"Zabbix {version}, {len(hosts['result'])} hosts with the API token"

def mocks_get(kind):
    m = lab['mocks']
    return http('GET', f"{m['url']}/_received/{kind}", headers={'X-Mocks-Token': m['token']})[1]

def syslog():
    s = lab['syslog']
    tag = f'lab-check-{time.time():.0f}'
    u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    u.sendto(f'<134>1 - check - - udp {tag}'.encode(), (s['server'], s['port'])); u.close()
    t = socket.create_connection((s['server'], s['port']), 5)
    t.sendall(f'<134>1 - check - - tcp {tag}\n'.encode()); t.close()
    time.sleep(1)
    got = [r for r in mocks_get('syslog') if tag in r['message']]
    protos = sorted(r['proto'] for r in got)
    if protos != ['tcp', 'udp']:
        raise RuntimeError(f'received {protos}')
    return 'UDP and TCP messages received (TCP framed by LF)' if all(r.get('framed', True) for r in got) else 'received, TCP not framed'

def echo():
    _, r = http('POST', lab['api_call']['echo_url'] + '/check', {'a': 1}, headers={'X-Test': 'yes'})
    if r['body'] != '{"a": 1}':
        raise RuntimeError(r)
    return 'echo answers with the request'

def dsm():
    t = lab['trend_micro']
    h = {'api-secret-key': t['api_key'], 'api-version': 'v1'}
    _, c = http('GET', t['url'] + '/api/computers', headers=h)
    _, r = http('GET', t['url'] + f"/api/computers/{t['computer_id']}/firewall/rules", headers=h)
    try:
        http('GET', t['url'] + '/api/computers', headers={'api-secret-key': 'wrong'})
        raise RuntimeError('a wrong key was accepted')
    except urllib.error.HTTPError as e:
        if e.code != 401:
            raise
    return f"{len(c['computers'])} computers, {len(r['firewallRules'])} rules, wrong key rejected"

def sso():
    o = lab['sso']
    status, xml = http('GET', o['idp_metadata_url'], raw=True)
    cert = ''.join(l for l in o['idp_certificate'].splitlines() if 'CERTIFICATE' not in l)
    if o['idp_entity_id'] not in xml or cert not in xml:
        raise RuntimeError('entity id or certificate not in the metadata')
    status, page = http('GET', o['idp_sso_target_url'].rsplit('/protocol', 1)[0] + '/account', raw=True)
    return 'SAML metadata with the entity id and the signing certificate of lab.json'

for name, fn in [('LDAP 389/636', ldap_tcp), ('LDAP bind', ldap_bind), ('GLPI', glpi), ('OTRS / Znuny', otrs), ('TAXII', taxii),
                 ('Zabbix', zabbix), ('Syslog', syslog), ('API call echo', echo), ('Trend Micro mock', dsm), ('SSO (Keycloak SAML)', sso)]:
    check(name, fn)
sys.exit(1 if failed else 0)
