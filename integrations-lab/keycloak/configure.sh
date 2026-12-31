# Run inside the keycloak container (bash < configure.sh). Idempotent.
# Env: KC_BOOTSTRAP_ADMIN_PASSWORD, SSO_ADMIN_PASSWORD, SSO_USER_PASSWORD, SSO_NOGROUP_PASSWORD
set -euo pipefail
K=/opt/keycloak/bin/kcadm.sh
R=redborder
$K config credentials --server http://localhost:8085 --realm master --user admin --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null 2>&1

$K get realms/$R >/dev/null 2>&1 || $K create realms -s realm=$R -s enabled=true >/dev/null
$K update realms/$R -s sslRequired=none -s loginWithEmailAllowed=true >/dev/null

# The company of the users is a custom attribute
PROFILE=$($K get users/profile -r $R)
if ! grep -q unmanagedAttributePolicy <<< "$PROFILE"; then
  sed '0,/{/s//{ "unmanagedAttributePolicy": "ENABLED",/' <<< "$PROFILE" > /tmp/profile.json
  $K update users/profile -r $R -f /tmp/profile.json >/dev/null
  rm -f /tmp/profile.json
fi

# SAML client: the service provider of the manager (sp_entity_id
# redborder-nightly), any assertion consumer URL, AuthnRequests not signed
# (the webui signs with SHA1)
CID=$($K get clients -r $R -q clientId=redborder-nightly --fields id --format csv --noquotes)
if [ -z "$CID" ]; then
  CID=$($K create clients -r $R -i -s clientId=redborder-nightly -s protocol=saml -s enabled=true \
    -s 'redirectUris=["*"]' -s frontchannelLogout=true \
    -s 'attributes."saml.client.signature"=false' -s 'attributes."saml.server.signature"=true' \
    -s 'attributes."saml.assertion.signature"=false' -s 'attributes."saml.authnstatement"=true' \
    -s 'attributes."saml_force_name_id_format"=true' -s 'attributes."saml_name_id_format"=email' \
    -s 'attributes."saml_signature_algorithm"=RSA_SHA256')
  mapper() { # name, mapper type, attribute name, name format, config key, config value
    $K create clients/$CID/protocol-mappers/models -r $R -s name="$1" -s protocol=saml -s protocolMapper="$2" \
      -s "config.\"attribute.name\"=$3" -s "config.\"attribute.nameformat\"=$4" -s "config.\"$5\"=$6" >/dev/null
  }
  # The attribute names of the IdP of the SSO customer (config/attribute-map.yml)
  mapper email   saml-user-property-mapper  IDPEmail                           Basic           user.attribute email
  mapper login   saml-user-property-mapper  urn:oid:2.5.4.3                    "URI Reference" user.attribute username
  mapper name    saml-user-property-mapper  urn:oid:2.16.840.1.113730.3.1.241  "URI Reference" user.attribute firstName
  mapper company saml-user-attribute-mapper urn:oid:1.2.840.113556.1.2.146     "URI Reference" user.attribute company
  $K create clients/$CID/protocol-mappers/models -r $R -s name=memberOf -s protocol=saml -s protocolMapper=saml-group-membership-mapper \
    -s 'config."attribute.name"=urn:oid:1.2.840.113556.1.2.102' -s 'config."attribute.nameformat"=URI Reference' \
    -s 'config."single"=false' -s 'config."full.path"=false' >/dev/null
fi

group_id() {
  local id
  id=$($K get groups -r $R -q search="$1" -q exact=true --fields id --format csv --noquotes | head -1)
  [ -n "$id" ] || id=$($K create groups -r $R -i -s name="$1")
  echo "$id"
}
user() { # username, first name, last name, password, group (or -)
  local uid
  uid=$($K get users -r $R -q username="$1" -q exact=true --fields id --format csv --noquotes | head -1)
  if [ -z "$uid" ]; then
    uid=$($K create users -r $R -i -s username="$1" -s enabled=true -s email="$1@example.org" -s emailVerified=true \
      -s firstName="$2" -s lastName="$3" -s 'attributes.company=["CPD"]')
  fi
  $K set-password -r $R --userid "$uid" --new-password "$4" >/dev/null
  if [ "$5" != - ]; then
    local gid
    gid=$(group_id "$5")
    $K update users/$uid/groups/$gid -r $R -s realm=$R -s userId="$uid" -s groupId="$gid" -n >/dev/null
  fi
}
group_id ndr_admin >/dev/null
group_id ndr_user >/dev/null
group_id staff >/dev/null
user sso-admin   "SSO Admin"   Admin   "$SSO_ADMIN_PASSWORD"   ndr_admin
user sso-user    "SSO User"    User    "$SSO_USER_PASSWORD"    ndr_user
user sso-nogroup "SSO Nogroup" Nogroup "$SSO_NOGROUP_PASSWORD" staff
echo "Keycloak: realm $R, client redborder-nightly, users sso-admin sso-user sso-nogroup"
