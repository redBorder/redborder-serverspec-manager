"""Zabbix: a password for Admin, an API token and test hosts in two groups.
Usage: seed.py <api url> <new Admin password> <token file>. Recreates the hosts."""
import json, os, sys, urllib.request

U, ADMIN_PW, TOKEN_FILE = sys.argv[1:4]

def call(method, params, token=None, fail=True):
    h = {'Content-Type': 'application/json-rpc'}
    if token:
        h['Authorization'] = 'Bearer ' + token
    r = json.load(urllib.request.urlopen(urllib.request.Request(U, json.dumps({'jsonrpc': '2.0', 'method': method, 'params': params, 'id': 1}).encode(), h)))
    if 'error' in r:
        if fail:
            raise SystemExit(f"{method}: {r['error']}")
        return None
    return r['result']

import time

# The default password is changed on the first run. The server may still be
# creating the database: retry for a while.
for attempt in range(60):
    try:
        sess = call('user.login', {'username': 'Admin', 'password': ADMIN_PW}, fail=False) or \
               call('user.login', {'username': 'Admin', 'password': 'zabbix'}, fail=False)
        if sess:
            break
    except OSError:
        pass
    time.sleep(10)
else:
    raise SystemExit('Zabbix: cannot log in as Admin')
if not call('user.login', {'username': 'Admin', 'password': ADMIN_PW}, fail=False):
    uid = call('user.get', {'filter': {'username': 'Admin'}, 'output': ['userid']}, sess)[0]['userid']
    call('user.update', {'userid': uid, 'current_passwd': 'zabbix', 'passwd': ADMIN_PW}, sess)
    sess = call('user.login', {'username': 'Admin', 'password': ADMIN_PW})
uid = call('user.get', {'filter': {'username': 'Admin'}, 'output': ['userid']}, sess)[0]['userid']
old = call('token.get', {'filter': {'name': 'redborder'}, 'output': ['tokenid']}, sess)
if old:
    call('token.delete', [t['tokenid'] for t in old], sess)
tid = call('token.create', {'name': 'redborder', 'userid': uid}, sess)['tokenids'][0]
tok = call('token.generate', [tid], sess)[0]['token']
os.umask(0o077)
open(TOKEN_FILE, 'w').write(tok)
groups = {}
for g in ['Sede Central', 'Sucursal Norte']:
    ex = call('hostgroup.get', {'filter': {'name': g}}, tok)
    groups[g] = ex[0]['groupid'] if ex else call('hostgroup.create', {'name': g}, tok)['groupids'][0]
def tpl(name):
    r = call('template.get', {'filter': {'host': name}, 'output': ['templateid']}, tok)
    return [{'templateid': r[0]['templateid']}] if r else []
hosts = [
  ('core-router-01', 'Sede Central', '10.10.0.1', 'Cisco IOS by SNMP', [{'tag': 'device_type', 'value': 'router'}], {'os': 'Cisco IOS XE 17.9', 'macaddress_a': '00:1A:2B:3C:4D:01', 'vendor': 'Cisco'}),
  ('sw-floor1-02', 'Sede Central', '10.10.0.12', 'Network Generic Device by SNMP', [{'tag': 'device_type', 'value': 'switch'}], {'macaddress_a': '00:1A:2B:3C:4D:12'}),
  ('fw-edge', 'Sede Central', '10.10.0.254', 'Network Generic Device by SNMP', [{'tag': 'device_type', 'value': 'firewall'}], {'os': 'FortiOS 7.4', 'vendor': 'Fortinet'}),
  ('srv-db-15', 'Sede Central', '10.10.1.15', 'Linux by Zabbix agent', [], {'os': 'Rocky Linux 9.5', 'macaddress_a': '52:54:00:AA:BB:15'}),
  ('printer-hall', 'Sucursal Norte', '10.20.0.40', 'Generic by SNMP', [{'tag': 'device_type', 'value': 'printer'}], {}),
  ('ws-ana', 'Sucursal Norte', '10.20.1.33', 'Windows by Zabbix agent', [], {'os': 'Windows 11 Pro'}),
]
for name, g, ip, t, tags, inv in hosts:
    ex = call('host.get', {'filter': {'host': name}, 'output': ['hostid']}, tok)
    if ex: call('host.delete', [ex[0]['hostid']], tok)
    itype = 1 if 'agent' in t else 2
    iface = {'type': itype, 'main': 1, 'useip': 1, 'ip': ip, 'dns': '', 'port': '10050' if itype == 1 else '161'}
    if itype == 2: iface['details'] = {'version': 2, 'community': 'public'}
    call('host.create', {'host': name, 'groups': [{'groupid': groups[g]}], 'interfaces': [iface], 'templates': tpl(t), 'tags': tags,
                         'inventory_mode': 0, 'inventory': inv}, tok)
    print('host', name, g, ip, 'template' if tpl(t) else 'NO TEMPLATE', t)
print('Zabbix: token stored')
