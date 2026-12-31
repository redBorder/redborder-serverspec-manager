#!/bin/bash
# Starts and configures the integrations lab. Idempotent: run it again at any
# time. --reset removes the data of every service first.
#   LAB_HOST  address the redBorder managers use to reach this host
#             (default: the address of the default route)
#   GLPI_BULK number of extra GLPI computers for the performance test (0)
set -euo pipefail
cd "$(dirname "$0")"
LAB_HOST=${LAB_HOST:-$(ip -4 route get 1.1.1.1 | awk '{for (i = 1; i < NF; i++) if ($i == "src") print $(i + 1)}')}
GLPI_BULK=${GLPI_BULK:-0}
STATE=state
umask 077
mkdir -p $STATE/certs $STATE/taxii
log() { echo "$(date +%T) $*"; }
gen() { python3 -I -c 'import secrets, sys; print(secrets.token_urlsafe(int(sys.argv[1])))' "${1:-18}"; }

if [ "${1:-}" = "--reset" ]; then
  log "removing every service and its data"
  docker compose --env-file $STATE/secrets.env down -v --remove-orphans 2>/dev/null || true
  rm -rf $STATE/taxii/db.json
fi

# --- secrets ------------------------------------------------------------
if [ ! -s $STATE/secrets.env ]; then
  log "generating secrets"
  {
    for v in LDAP_ADMIN_PASSWORD LDAP_READONLY_PASSWORD LDAP_ALICE_PASSWORD LDAP_BOB_PASSWORD LDAP_CAROL_PASSWORD \
             GLPI_DB_ROOT_PASSWORD GLPI_DB_PASSWORD GLPI_ADMIN_PASSWORD \
             ZNUNY_DB_ROOT_PASSWORD ZNUNY_DB_PASSWORD ZNUNY_ROOT_PASSWORD \
             TAXII_PASSWORD ZABBIX_DB_PASSWORD ZABBIX_ADMIN_PASSWORD MOCKS_TOKEN; do
      echo "$v=$(gen 18)"
    done
    echo "GLPI_APP_TOKEN=$(python3 -I -c 'import secrets; print(secrets.token_hex(20))')"
    echo "GLPI_USER_TOKEN=$(python3 -I -c 'import secrets; print(secrets.token_hex(20))')"
    # The format the webui validates: UUID:43 chars=
    echo "DSM_API_KEY=$(python3 -I -c 'import uuid, secrets, base64; print(str(uuid.uuid4()).upper() + ":" + base64.b64encode(secrets.token_bytes(32)).decode()[:43] + "=")')"
  } > $STATE/secrets.env
fi
for v in KEYCLOAK_ADMIN_PASSWORD SSO_ADMIN_PASSWORD SSO_USER_PASSWORD SSO_NOGROUP_PASSWORD; do
  grep -q "^$v=" $STATE/secrets.env || echo "$v=$(gen 18)" >> $STATE/secrets.env
done
set -a; . $STATE/secrets.env; set +a
export LAB_HOST

# --- LDAPS certificates (lab CA) ----------------------------------------
SAN=$(openssl x509 -in $STATE/certs/ldap.crt -noout -ext subjectAltName 2>/dev/null || true)
if [ ! -s $STATE/certs/ldap.crt ] || ! grep -q "IP Address:$LAB_HOST" <<< "$SAN"; then
  log "generating the lab CA and the LDAP certificate for $LAB_HOST"
  ( cd $STATE/certs
    openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.crt -days 3650 -subj "/CN=redBorder Integrations Lab CA" \
      -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
    openssl req -newkey rsa:2048 -nodes -keyout ldap.key -out ldap.csr -subj "/CN=ldap.lab" 2>/dev/null
    printf "subjectAltName=IP:%s,DNS:ldap.lab,DNS:%s\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\n" "$LAB_HOST" "$(hostname -f)" > ext.cnf
    openssl x509 -req -in ldap.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out ldap.crt -days 3650 -extfile ext.cnf 2>/dev/null
    rm -f ldap.csr ext.cnf
    # read by the slapd user of the container
    chmod 644 ca.crt ldap.crt ldap.key )
  chmod 755 $STATE $STATE/certs
  docker compose --env-file $STATE/secrets.env rm -sf ldap >/dev/null 2>&1 || true
  docker volume rm -f integrations-lab_ldap-config integrations-lab_ldap-data >/dev/null 2>&1 || true
fi

# --- TAXII server configuration ------------------------------------------
python3 -I - "$TAXII_PASSWORD" "$LAB_HOST" <<'EOF'
import json, os, sys
pw, host = sys.argv[1:3]
root = f"http://{host}:8082/rb/"
cfg = {"backend": {"module": "medallion.backends.memory_backend", "module_class": "MemoryBackend", "filename": "/data/db.json"}, "users": {"rb": pw}, "taxii": {"max_page_size": 100}}
db = {"/discovery": {"title": "integrations lab", "default": root, "api_roots": [root]},
      "rb": {"information": {"title": "rb", "versions": ["application/taxii+json;version=2.1"], "max_content_length": 9765625},
             "status": [],
             "collections": [{"id": "91a7b528-80eb-42ed-a74d-c6fbd5a26116", "title": "incidents", "can_read": True,
                              "can_write": True, "media_types": ["application/stix+json;version=2.1"],
                              "objects": [], "manifest": []}]}}
os.umask(0o022)
open("state/taxii/config.json", "w").write(json.dumps(cfg, indent=1))
if not os.path.exists("state/taxii/db.json"):
    open("state/taxii/db.json", "w").write(json.dumps(db, indent=1))
EOF
chmod 755 $STATE/taxii; chmod 644 $STATE/taxii/*.json

# --- start ----------------------------------------------------------------
log "building and starting the services"
docker compose --env-file $STATE/secrets.env build -q
docker compose --env-file $STATE/secrets.env up -d --remove-orphans 2>&1 | grep -vE "^ *(Container|Network|Volume) .* (Running|Started|Created|Healthy|Waiting)$" || true
dc() { docker compose --env-file $STATE/secrets.env "$@"; }
wait_for() { # description, command
  local i
  for i in $(seq 90); do eval "$2" >/dev/null 2>&1 && return 0; sleep 10; done
  echo "timeout waiting for $1" >&2; return 1
}

# --- LDAP: users and groups ---------------------------------------------
wait_for ldap 'dc exec -T ldap ldapsearch -x -H ldap://localhost -b dc=example,dc=org -D cn=admin,dc=example,dc=org -w "$LDAP_ADMIN_PASSWORD" -s base'
# (output in a variable: grep -q in a pipe fails the pipe with pipefail)
ALICE=$(dc exec -T ldap ldapsearch -x -H ldap://localhost -D cn=admin,dc=example,dc=org -w "$LDAP_ADMIN_PASSWORD" -b dc=example,dc=org "(uid=alice)" uid -LLL)
if ! grep -q "^uid: alice" <<< "$ALICE"; then
  log "LDAP: loading users and groups"
  sed -e "s|@ALICE@|$LDAP_ALICE_PASSWORD|; s|@BOB@|$LDAP_BOB_PASSWORD|; s|@CAROL@|$LDAP_CAROL_PASSWORD|" ldap/seed.ldif.in |
    dc exec -T ldap sh -c 'cat > /tmp/s.ldif; ldapadd -x -H ldap://localhost -D cn=admin,dc=example,dc=org -w "$LDAP_ADMIN_PASSWORD" -f /tmp/s.ldif >/dev/null; r=$?; rm -f /tmp/s.ldif; exit $r'
fi

# --- GLPI: API, tokens, admin password, test devices -----------------------
# 200 while the API is disabled, 400 (no session) once enabled
wait_for glpi 'case "$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8080/apirest.php)" in 200|400) true;; *) false;; esac'
log "GLPI: API and tokens"
for k in enable_api enable_api_login_external_token; do dc exec -T glpi php bin/console glpi:config:set $k 1 >/dev/null; done
dc exec -T glpi php bin/console glpi:config:set url_base_api "http://$LAB_HOST:8080/apirest.php" >/dev/null
printf '%s %s %s' "$GLPI_APP_TOKEN" "$GLPI_USER_TOKEN" "$GLPI_ADMIN_PASSWORD" | dc exec -T glpi php -r '
  chdir("/var/www/glpi"); require "inc/based_config.php"; require "vendor/autoload.php";
  [$app, $user, $pw] = explode(" ", trim(file_get_contents("php://stdin")));
  $k = new GLPIKey(); $db = new mysqli(getenv("GLPI_DB_HOST"), getenv("GLPI_DB_USER"), getenv("GLPI_DB_PASSWORD"), getenv("GLPI_DB_NAME"));
  $a = $k->encrypt($app); $u = $k->encrypt($user); $h = password_hash($pw, PASSWORD_DEFAULT);
  $s = $db->prepare("UPDATE glpi_apiclients SET app_token = ?, ipv4_range_start = NULL, ipv4_range_end = NULL, ipv6 = NULL WHERE id = 1"); $s->bind_param("s", $a); $s->execute();
  $s = $db->prepare("UPDATE glpi_users SET api_token = ?, password = ? WHERE name = \"glpi\""); $s->bind_param("ss", $u, $h); $s->execute();
  // the other default accounts (tech, normal, post-only) are not used
  $db->query("UPDATE glpi_users SET is_active = 0 WHERE name IN (\"tech\", \"normal\", \"post-only\")");'
python3 -I glpi/seed.py "$GLPI_APP_TOKEN" "$GLPI_USER_TOKEN" http://127.0.0.1:8080/apirest.php
if [ "$GLPI_BULK" -gt 0 ]; then
  log "GLPI: $GLPI_BULK extra computers"
  sed "s/@COUNT@/$GLPI_BULK/" glpi/bulk.sql.in | dc exec -T glpi-db sh -c 'mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" glpi'
fi

# --- Znuny: agent password, REST web service, customer --------------------
wait_for znuny '[ "$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8081/otrs/index.pl)" = 200 ]'
log "Znuny: web service and customer user"
ZC="dc exec -T -u otrs znuny /opt/otrs/bin/otrs.Console.pl"
$ZC Admin::User::SetPassword root@localhost "$ZNUNY_ROOT_PASSWORD" >/dev/null
WEBSERVICES=$($ZC Admin::WebService::List 2>/dev/null || true)
grep -q GenericTicketConnectorREST <<< "$WEBSERVICES" ||
  $ZC Admin::WebService::Add --name GenericTicketConnectorREST --source-path /opt/otrs/scripts/test/sample/Webservice/GenericTicketConnectorREST.yml >/dev/null
for s in CheckMXRecord CheckEmailAddresses; do $ZC Admin::Config::Update --setting-name $s --value 0 >/dev/null; done
$ZC Maint::Config::Rebuild >/dev/null
$ZC Admin::CustomerCompany::Add --customer-id rbcorp --name "Rb Corp" >/dev/null 2>&1 || true
$ZC Admin::CustomerUser::Add --user-name rbcustomer --first-name Rb --last-name Customer --email-address rbcustomer@example.org \
  --customer-id rbcorp --password "$(gen 12)" >/dev/null 2>&1 || true

# --- TAXII --------------------------------------------------------------
wait_for taxii '[ "$(curl -s -o /dev/null -w "%{http_code}" -u "rb:$TAXII_PASSWORD" -H "Accept: application/taxii+json;version=2.1" http://127.0.0.1:8082/taxii2/)" = 200 ]'

# --- Zabbix: admin password, API token, hosts -----------------------------
wait_for zabbix 'curl -s -H "Content-Type: application/json-rpc" -d "{\"jsonrpc\":\"2.0\",\"method\":\"apiinfo.version\",\"params\":[],\"id\":1}" http://127.0.0.1:8083/api_jsonrpc.php | grep -c "\"result\"" | grep -qv "^0$"'
log "Zabbix: API token and hosts"
python3 -I zabbix/seed.py http://127.0.0.1:8083/api_jsonrpc.php "$ZABBIX_ADMIN_PASSWORD" $STATE/zabbix_token

# --- Keycloak: SAML IdP for the SSO login ---------------------------------
wait_for keycloak 'curl -sf http://127.0.0.1:8085/realms/master'
log "Keycloak: realm, SAML client and users"
dc exec -T -e SSO_ADMIN_PASSWORD -e SSO_USER_PASSWORD -e SSO_NOGROUP_PASSWORD keycloak bash < keycloak/configure.sh
# The signing certificate of the realm, from its SAML metadata
curl -sf http://127.0.0.1:8085/realms/redborder/protocol/saml/descriptor | python3 -I -c '
import re, sys, textwrap
cert = re.search(r"<(?:ds:)?X509Certificate>([^<]+)<", sys.stdin.read()).group(1).strip()
print("-----BEGIN CERTIFICATE-----\n" + "\n".join(textwrap.wrap(cert, 64)) + "\n-----END CERTIFICATE-----")' > $STATE/keycloak_idp_cert.pem

# --- mocks ----------------------------------------------------------------
wait_for mocks 'curl -sf http://127.0.0.1:8084/health'

# --- what the tests need ------------------------------------------------
python3 -I - "$LAB_HOST" <<'EOF'
import json, os, sys
host = sys.argv[1]
e = os.environ
lab = {
  "host": host,
  "ldap": {"host": host, "port": 389, "ldaps_port": 636, "base": "dc=example,dc=org",
           "bind_dn": "cn=readonly,dc=example,dc=org", "bind_password": e["LDAP_READONLY_PASSWORD"],
           "ca_cert": open("state/certs/ca.crt").read(),
           "users": {"alice": {"password": e["LDAP_ALICE_PASSWORD"], "groups": ["rb-admins"]},
                     "bob": {"password": e["LDAP_BOB_PASSWORD"], "groups": ["rb-analysts"]},
                     "carol": {"password": e["LDAP_CAROL_PASSWORD"], "groups": ["rb-admins-old"]}},
           "groups": {"rb-admins": "cn=rb-admins,ou=groups,dc=example,dc=org",
                      "rb-analysts": "cn=rb-analysts,ou=groups,dc=example,dc=org",
                      "rb-admins-old": "cn=rb-admins-old,ou=groups,dc=example,dc=org"}},
  "glpi": {"api_url": f"http://{host}:8080/apirest.php", "app_token": e["GLPI_APP_TOKEN"], "user_token": e["GLPI_USER_TOKEN"],
           "web_user": "glpi", "web_password": e["GLPI_ADMIN_PASSWORD"]},
  "otrs": {"base_url": f"http://{host}:8081", "web_service": "GenericTicketConnectorREST", "route": "Ticket",
           "username": "root@localhost", "password": e["ZNUNY_ROOT_PASSWORD"], "customer_user": "rbcustomer"},
  "taxii": {"discovery_url": f"http://{host}:8082/taxii2/", "api_root": f"http://{host}:8082/rb/",
            "collection_id": "91a7b528-80eb-42ed-a74d-c6fbd5a26116", "username": "rb", "password": e["TAXII_PASSWORD"]},
  "zabbix": {"url": f"http://{host}:8083", "api_url": f"http://{host}:8083/api_jsonrpc.php",
             "token": open("state/zabbix_token").read().strip(), "admin_password": e["ZABBIX_ADMIN_PASSWORD"]},
  "syslog": {"server": host, "port": 514},
  "api_call": {"echo_url": f"http://{host}:8084/echo"},
  "trend_micro": {"url": f"http://{host}:8084/dsm", "api_key": e["DSM_API_KEY"], "computer_id": 1, "deny_rule_id": 10, "allow_rule_id": 11},
  "mocks": {"url": f"http://{host}:8084", "token": e["MOCKS_TOKEN"]},
  "sso": {"idp_entity_id": f"http://{host}:8085/realms/redborder",
          "idp_sso_target_url": f"http://{host}:8085/realms/redborder/protocol/saml",
          "idp_slo_target_url": f"http://{host}:8085/realms/redborder/protocol/saml",
          "idp_metadata_url": f"http://{host}:8085/realms/redborder/protocol/saml/descriptor",
          "idp_certificate": open("state/keycloak_idp_cert.pem").read(),
          "sp_entity_id": "redborder-nightly", "name_id_format": "urn:oasis:names:tc:SAML:1.1:nameid-format:emailAddress",
          "company": "CPD",
          "users": {"sso-admin": {"password": e["SSO_ADMIN_PASSWORD"], "email": "sso-admin@example.org", "groups": ["ndr_admin"]},
                    "sso-user": {"password": e["SSO_USER_PASSWORD"], "email": "sso-user@example.org", "groups": ["ndr_user"]},
                    "sso-nogroup": {"password": e["SSO_NOGROUP_PASSWORD"], "email": "sso-nogroup@example.org", "groups": ["staff"]}},
          "keycloak_admin_url": f"http://{host}:8085/admin/", "keycloak_admin_password": e["KEYCLOAK_ADMIN_PASSWORD"]},
}
os.umask(0o077)
open("state/lab.json", "w").write(json.dumps(lab, indent=2))
EOF
log "ready: $(pwd)/$STATE/lab.json"
dc ps --format '{{.Service}}\t{{.Status}}'
