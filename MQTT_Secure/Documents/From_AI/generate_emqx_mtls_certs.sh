#!/bin/sh

# ================================================================
# EMQX Cloud - Self-signed certificates for MQTT mutual TLS (mTLS)
# Based on EMQX Cloud TLS/SSL documentation:
# https://docs.emqx.com/en/cloud/latest/deployments/tls_ssl.html
# Requires OpenSSL available in PATH.
# ================================================================

set -u

printf '\n'
printf '%s\n' '================================================================'
printf '%s\n' '      EMQX CLOUD - MQTT mTLS CERTIFICATE GENERATOR'
printf '%s\n' '================================================================'
printf '\n'

if ! command -v openssl >/dev/null 2>&1; then
    echo 'ERROR: OpenSSL was not found in PATH.'
    echo 'Install OpenSSL, then reopen your terminal.'
    echo 'Example check: openssl version'
    exit 1
fi

openssl version || exit 1
printf '\n'

OUTDIR='emqx_mtls_certs'
if ! mkdir -p "$OUTDIR"; then
    echo "ERROR: Could not create output directory: $OUTDIR"
    exit 1
fi
cd "$OUTDIR" || exit 1

printf '%s\n' 'Enter the exact EMQX Cloud deployment connection hostname.'
printf '%s' 'Example: abc123.ala.asia-southeast1.emqxsl.com'
printf '\n'
printf '%s' 'Broker hostname (DNS name): '
IFS= read -r BROKER_DNS
if [ -z "$BROKER_DNS" ]; then
    echo 'ERROR: Broker hostname is required.'
    cd ..
    exit 1
fi

COUNTRY='IN'
STATE='Gujarat'
LOCALITY='Ahmedabad'
ORG='Embedded Desk'
SERVER_CN='EMQX MQTT Server'
CLIENT_CN='MQTT Device Client'

printf '\n'
printf 'Generating certificates for broker: %s\n' "$BROKER_DNS"
printf 'Output directory: %s\n' "$(pwd)"
printf '\n'

fail() {
    echo
    echo 'ERROR: Certificate generation or verification failed.'
    echo 'Check the OpenSSL error above. Partial files may exist.'
    cd ..
    exit 1
}

# ----------------------------------------------------------------
# 1. Generate the self-signed Server CA certificate and private key
# ----------------------------------------------------------------
echo '[1/8] Generating Server CA...'
openssl req -new -newkey rsa:2048 -x509 -sha256 -days 3650 -nodes \
    -subj "/C=$COUNTRY/ST=$STATE/L=$LOCALITY/O=$ORG/CN=EMQX Server CA" \
    -keyout server-ca.key -out server-ca.crt || fail

# ----------------------------------------------------------------
# 2. Generate server private key
# ----------------------------------------------------------------
echo '[2/8] Generating server private key...'
openssl genrsa -out server.key 2048 || fail

# ----------------------------------------------------------------
# 3. Create OpenSSL config with SAN matching the EMQX hostname
# ----------------------------------------------------------------
echo '[3/8] Creating server certificate configuration...'
cat > server-openssl.cnf <<EOF_SERVER
[req]
prompt = no
distinguished_name = req_distinguished_name
req_extensions = req_ext

[req_distinguished_name]
C = $COUNTRY
ST = $STATE
L = $LOCALITY
O = $ORG
CN = $SERVER_CN

[req_ext]
subjectAltName = @alt_names

[server_cert]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
subjectAltName = @alt_names

[alt_names]
DNS.1 = $BROKER_DNS
EOF_SERVER
if [ $? -ne 0 ]; then fail; fi

# ----------------------------------------------------------------
# 4. Generate and sign server CSR/certificate
# ----------------------------------------------------------------
echo '[4/8] Creating and signing server certificate...'
openssl req -new -key server.key -config server-openssl.cnf -out server.csr || fail
openssl x509 -req -days 365 -sha256 -in server.csr \
    -CA server-ca.crt -CAkey server-ca.key -CAcreateserial \
    -out server.crt -extensions server_cert -extfile server-openssl.cnf || fail

# ----------------------------------------------------------------
# 5. Generate the self-signed Client CA certificate and private key
# ----------------------------------------------------------------
echo '[5/8] Generating Client CA...'
openssl req -new -newkey rsa:2048 -x509 -sha256 -days 3650 -nodes \
    -subj "/C=$COUNTRY/ST=$STATE/L=$LOCALITY/O=$ORG/CN=EMQX Client CA" \
    -keyout client-ca.key -out client-ca.crt || fail

# ----------------------------------------------------------------
# 6. Generate client private key and CSR
# ----------------------------------------------------------------
echo '[6/8] Generating client key and certificate request...'
openssl genrsa -out client.key 2048 || fail
openssl req -new -key client.key \
    -subj "/C=$COUNTRY/ST=$STATE/L=$LOCALITY/O=$ORG/CN=$CLIENT_CN" \
    -out client.csr || fail

# ----------------------------------------------------------------
# 7. Sign client certificate with Client CA; mark for clientAuth
# ----------------------------------------------------------------
echo '[7/8] Signing client certificate...'
cat > client-openssl.cnf <<'EOF_CLIENT'
[client_cert]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = clientAuth
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
EOF_CLIENT
if [ $? -ne 0 ]; then fail; fi

openssl x509 -req -days 365 -sha256 -in client.csr \
    -CA client-ca.crt -CAkey client-ca.key -CAcreateserial \
    -out client.crt -extensions client_cert -extfile client-openssl.cnf || fail

# ----------------------------------------------------------------
# 8. Verify certificates and matching private keys
# ----------------------------------------------------------------
echo '[8/8] Verifying generated certificates...'
openssl verify -CAfile server-ca.crt server.crt || fail
openssl verify -CAfile client-ca.crt client.crt || fail

SERVER_CERT_PUB=$(openssl x509 -in server.crt -pubkey -noout 2>/dev/null |
    openssl pkey -pubin -outform DER 2>/dev/null |
    openssl dgst -sha256 2>/dev/null) || fail
SERVER_KEY_PUB=$(openssl pkey -in server.key -pubout -outform DER 2>/dev/null |
    openssl dgst -sha256 2>/dev/null) || fail
CLIENT_CERT_PUB=$(openssl x509 -in client.crt -pubkey -noout 2>/dev/null |
    openssl pkey -pubin -outform DER 2>/dev/null |
    openssl dgst -sha256 2>/dev/null) || fail
CLIENT_KEY_PUB=$(openssl pkey -in client.key -pubout -outform DER 2>/dev/null |
    openssl dgst -sha256 2>/dev/null) || fail

if [ "$SERVER_CERT_PUB" != "$SERVER_KEY_PUB" ]; then
    echo 'ERROR: Server certificate and private key do not match.'
    fail
fi
if [ "$CLIENT_CERT_PUB" != "$CLIENT_KEY_PUB" ]; then
    echo 'ERROR: Client certificate and private key do not match.'
    fail
fi

printf '\n'
printf '%s\n' '================================================================'
printf '%s\n' 'SUCCESS: EMQX mTLS certificates generated and verified.'
printf '%s\n' '================================================================'
printf '\n'
printf '%s\n' 'EMQX Cloud TLS/SSL configuration:'
printf '%s\n' '  TLS/SSL Type:             Two-way'
printf '%s\n' '  Certificate and Chain:    server.crt'
printf '%s\n' '  Certificate Private Key:  server.key'
printf '%s\n' '  Client CA Certificate:    client-ca.crt'
printf '\n'
printf '%s\n' 'MQTT client configuration (MQTTX / device):'
printf '%s\n' '  CA / Server verification: server-ca.crt'
printf '%s\n' '  Client certificate:       client.crt'
printf '%s\n' '  Client private key:       client.key'
printf '  Broker hostname:          %s\n' "$BROKER_DNS"
printf '\n'
printf '%s\n' 'IMPORTANT:'
printf '%s\n' '- Use the exact broker hostname entered above; it is in server.crt SAN.'
printf '%s\n' '- Keep all .key files private. Never upload CA private keys to EMQX Cloud.'
printf '%s\n' '- Keep server-ca.key and client-ca.key offline and secure.'
printf '%s\n' '- This script creates a self-signed test PKI; protect CA keys for production.'
printf '%s\n' '- EMQX Cloud must support/accept your custom server certificate for this deployment.'
printf '%s\n' '- MQTT username/password authentication may still be required separately.'
printf '\n'
printf 'Certificate details are saved in: %s\n' "$(pwd)"
printf '\n'
cd ..
exit 0
