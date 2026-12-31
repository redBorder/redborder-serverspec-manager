"""Test devices of GLPI: computers, a switch and a phone, two entities.
Usage: seed.py <app token> <user token> <api url>. Does nothing when they are there."""
import json, sys, urllib.error, urllib.request

APP, USER, BASE = sys.argv[1], sys.argv[2], sys.argv[3].rstrip('/') + '/'

def call(method, path, body=None, session=None):
    headers = {'App-Token': APP, 'Content-Type': 'application/json'}
    if session:
        headers['Session-Token'] = session
    else:
        headers['Authorization'] = 'user_token ' + USER
    req = urllib.request.Request(BASE + path, method=method, headers=headers,
                                 data=json.dumps(body).encode() if body is not None else None)
    try:
        with urllib.request.urlopen(req) as res:
            return json.load(res)
    except urllib.error.HTTPError as e:
        raise SystemExit(f'GLPI {method} {path}: {e.code} {e.read()[:300]!r}')

session = call('GET', 'initSession')['session_token']
try:
    call('POST', 'changeActiveEntities', {'entities_id': 0, 'is_recursive': True}, session)
    found = call('GET', 'Computer?searchText[name]=%5Epc-alpha%24&range=0-0', None, session)
    if isinstance(found, list) and found:
        print('GLPI: test devices already there')
        raise SystemExit(0)
    entity = call('POST', 'Entity', {'input': {'name': 'Norte', 'entities_id': 0}}, session)['id']
    oses = {n: call('POST', 'OperatingSystem', {'input': {'name': n}}, session)['id'] for n in ['Rocky Linux 9', 'Windows 11']}

    def item(itemtype, name, entity_id, mac, ip, os_name=None, comment=''):
        item_id = call('POST', itemtype, {'input': {'name': name, 'entities_id': entity_id, 'comment': comment}}, session)['id']
        if mac:
            call('POST', 'NetworkPort', {'input': {
                'itemtype': itemtype, 'items_id': item_id, 'entities_id': entity_id, 'instantiation_type': 'NetworkPortEthernet',
                'name': 'eth0', 'mac': mac, 'logical_number': 1, 'NetworkName_name': name,
                'NetworkName__ipaddresses': {'-1': ip}, '_create_children': 1}}, session)
        if os_name:
            call('POST', 'Item_OperatingSystem', {'input': {'itemtype': itemtype, 'items_id': item_id, 'operatingsystems_id': oses[os_name]}}, session)
        print('GLPI:', itemtype, item_id, name, mac, ip, os_name or '')

    item('Computer', 'pc-alpha', 0, 'aa:bb:cc:00:00:01', '192.168.50.10', 'Rocky Linux 9', 'Main server')
    item('Computer', 'pc-beta', entity, 'aa:bb:cc:00:00:02', '192.168.50.11', 'Windows 11')
    item('Computer', 'pc-nomac', 0, None, None)
    item('NetworkEquipment', 'sw-core', 0, 'aa:bb:cc:00:00:03', '192.168.50.1')
    item('Phone', 'phone-01', 0, 'aa:bb:cc:00:00:04', '192.168.50.20')
    print('GLPI: entity Norte', entity)
finally:
    call('GET', 'killSession', None, session)
