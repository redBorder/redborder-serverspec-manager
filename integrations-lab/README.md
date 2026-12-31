# redBorder integrations lab

The services the webui integrations talk to, with test data, for the
`test/integrations` job of the Nightly: run on a host with Docker in the same
network as the managers under test.

| Service | Port | Integration |
|---|---|---|
| OpenLDAP (lab CA for LDAPS) | 389, 636 | LDAP login |
| GLPI 10 | 8080 | GLPI inventory |
| Znuny 6 (GenericTicketConnectorREST) | 8081 | OTRS |
| TAXII 2.1 (medallion) | 8082 | Incidents to STIX |
| Zabbix 7.0 | 8083 | Zabbix |
| Syslog receiver (TCP/UDP) | 514 | Incidents to syslog |
| HTTP echo `/echo`, Deep Security mock `/dsm` | 8084 | API call, Trend Micro |
| Keycloak 26 (SAML IdP, realm `redborder`) | 8085 | SSO login |

```
./setup.sh            # start / configure (idempotent)
./setup.sh --reset    # remove all the data and start again
GLPI_BULK=2000 ./setup.sh   # add 2000 computers to GLPI (performance test)
```

`LAB_HOST` is the address the managers use to reach the lab (default: the
address of the default route). The passwords and tokens are generated on the
first run in `state/secrets.env`; `state/lab.json` has the endpoints and
credentials for the tests (both readable only by root, never committed).

What the mocks received: `GET :8084/_received/{syslog,echo,dsm}`, and
`POST :8084/_reset` to forget it, with the header `X-Mocks-Token` of
`lab.json`.

Test data:
- LDAP: `alice` (rb-admins), `bob` (rb-analysts), `carol` (rb-admins-old
  only), groups as groupOfUniqueNames with memberOf.
- GLPI: computers pc-alpha (OS, comment), pc-beta (entity Norte), pc-nomac
  (no MAC), switch sw-core and phone phone-01, each with its MAC and IP.
- Znuny: agent `root@localhost`, customer user `rbcustomer`.
- Zabbix: 6 hosts in the groups "Sede Central" and "Sucursal Norte".
- Keycloak: SAML client `redborder-nightly` (the `sp_entity_id` of the
  manager) with the attribute names of `config/attribute-map.yml`
  (IDPEmail, urn:oid:...), company `CPD`; users `sso-admin` (ndr_admin),
  `sso-user` (ndr_user) and `sso-nogroup` (only the group staff: rejected by the webui). The webui
  also needs the domain of id `CPD` in `config/sso_user_sensor_map.yml`.
- Deep Security mock: computer 1 with a deny/incoming rule 10 and an allow
  rule 11.
