@echo off
setlocal EnableExtensions

REM ================================================================
REM EMQX Cloud - Self-signed certificates for MQTT mutual TLS (mTLS)
REM Based on EMQX Cloud TLS/SSL documentation:
REM https://docs.emqx.com/en/cloud/latest/deployments/tls_ssl.html
REM Requires OpenSSL available in PATH.
REM ================================================================

 title EMQX Cloud mTLS Certificate Generator
 echo.
 echo ================================================================
 echo       EMQX CLOUD - MQTT mTLS CERTIFICATE GENERATOR
 echo ================================================================
 echo.

where openssl >nul 2>&1
if errorlevel 1 (
    echo ERROR: OpenSSL was not found in PATH.
    echo Install OpenSSL for Windows, then reopen Command Prompt.
    echo Example check: openssl version
    pause
    exit /b 1
)

openssl version
 echo.

set "OUTDIR=emqx_mtls_certs"
if not exist "%OUTDIR%" mkdir "%OUTDIR%"
cd /d "%OUTDIR%" || exit /b 1

set "BROKER_DNS="
echo Enter the exact EMQX Cloud deployment connection hostname.
echo Example: abc123.ala.asia-southeast1.emqxsl.com
set /p "BROKER_DNS=Broker hostname (DNS name): "
if not defined BROKER_DNS (
    echo ERROR: Broker hostname is required.
    cd ..
    pause
    exit /b 1
)

set "COUNTRY=IN"
set "STATE=Gujarat"
set "LOCALITY=Ahmedabad"
set "ORG=Embedded Desk"
set "SERVER_CN=EMQX MQTT Server"
set "CLIENT_CN=MQTT Device Client"

 echo.
 echo Generating certificates for broker: %BROKER_DNS%
 echo Output directory: %CD%
 echo.

REM ----------------------------------------------------------------
REM 1. Generate the self-signed Server CA certificate and private key
REM ----------------------------------------------------------------
echo [1/8] Generating Server CA...
openssl req -new -newkey rsa:2048 -x509 -sha256 -days 3650 -nodes ^
  -subj "/C=%COUNTRY%/ST=%STATE%/L=%LOCALITY%/O=%ORG%/CN=EMQX Server CA" ^
  -keyout server-ca.key -out server-ca.crt
if errorlevel 1 goto :failed

REM ----------------------------------------------------------------
REM 2. Generate server private key
REM ----------------------------------------------------------------
echo [2/8] Generating server private key...
openssl genrsa -out server.key 2048
if errorlevel 1 goto :failed

REM ----------------------------------------------------------------
REM 3. Create OpenSSL config with SAN matching the EMQX hostname
REM ----------------------------------------------------------------
echo [3/8] Creating server certificate configuration...
(
  echo [req]
  echo prompt = no
  echo distinguished_name = req_distinguished_name
  echo req_extensions = req_ext
  echo.
  echo [req_distinguished_name]
  echo C = %COUNTRY%
  echo ST = %STATE%
  echo L = %LOCALITY%
  echo O = %ORG%
  echo CN = %SERVER_CN%
  echo.
  echo [req_ext]
  echo subjectAltName = @alt_names
  echo.
  echo [server_cert]
  echo basicConstraints = critical,CA:FALSE
  echo keyUsage = critical,digitalSignature,keyEncipherment
  echo extendedKeyUsage = serverAuth
  echo subjectKeyIdentifier = hash
  echo authorityKeyIdentifier = keyid,issuer
  echo subjectAltName = @alt_names
  echo.
  echo [alt_names]
  echo DNS.1 = %BROKER_DNS%
) > server-openssl.cnf

REM ----------------------------------------------------------------
REM 4. Generate and sign server CSR/certificate
REM ----------------------------------------------------------------
echo [4/8] Creating and signing server certificate...
openssl req -new -key server.key -config server-openssl.cnf -out server.csr
if errorlevel 1 goto :failed
openssl x509 -req -days 365 -sha256 -in server.csr ^
  -CA server-ca.crt -CAkey server-ca.key -CAcreateserial ^
  -out server.crt -extensions server_cert -extfile server-openssl.cnf
if errorlevel 1 goto :failed

REM ----------------------------------------------------------------
REM 5. Generate the self-signed Client CA certificate and private key
REM ----------------------------------------------------------------
echo [5/8] Generating Client CA...
openssl req -new -newkey rsa:2048 -x509 -sha256 -days 3650 -nodes ^
  -subj "/C=%COUNTRY%/ST=%STATE%/L=%LOCALITY%/O=%ORG%/CN=EMQX Client CA" ^
  -keyout client-ca.key -out client-ca.crt
if errorlevel 1 goto :failed

REM ----------------------------------------------------------------
REM 6. Generate client private key and CSR
REM ----------------------------------------------------------------
echo [6/8] Generating client key and certificate request...
openssl genrsa -out client.key 2048
if errorlevel 1 goto :failed
openssl req -new -key client.key ^
  -subj "/C=%COUNTRY%/ST=%STATE%/L=%LOCALITY%/O=%ORG%/CN=%CLIENT_CN%" ^
  -out client.csr
if errorlevel 1 goto :failed

REM ----------------------------------------------------------------
REM 7. Sign client certificate with Client CA; mark for clientAuth
REM ----------------------------------------------------------------
echo [7/8] Signing client certificate...
(
  echo [client_cert]
  echo basicConstraints = critical,CA:FALSE
  echo keyUsage = critical,digitalSignature,keyEncipherment
  echo extendedKeyUsage = clientAuth
  echo subjectKeyIdentifier = hash
  echo authorityKeyIdentifier = keyid,issuer
) > client-openssl.cnf

openssl x509 -req -days 365 -sha256 -in client.csr ^
  -CA client-ca.crt -CAkey client-ca.key -CAcreateserial ^
  -out client.crt -extensions client_cert -extfile client-openssl.cnf
if errorlevel 1 goto :failed

REM ----------------------------------------------------------------
REM 8. Verify certificates and matching private keys
REM ----------------------------------------------------------------
echo [8/8] Verifying generated certificates...
openssl verify -CAfile server-ca.crt server.crt
if errorlevel 1 goto :failed
openssl verify -CAfile client-ca.crt client.crt
if errorlevel 1 goto :failed

for /f "tokens=2 delims== " %%H in ('openssl x509 -in server.crt -pubkey -noout 2^>nul ^| openssl pkey -pubin -outform DER 2^>nul ^| openssl dgst -sha256') do set "SERVER_CERT_PUB=%%H"
for /f "tokens=2 delims== " %%H in ('openssl pkey -in server.key -pubout -outform DER 2^>nul ^| openssl dgst -sha256') do set "SERVER_KEY_PUB=%%H"
for /f "tokens=2 delims== " %%H in ('openssl x509 -in client.crt -pubkey -noout 2^>nul ^| openssl pkey -pubin -outform DER 2^>nul ^| openssl dgst -sha256') do set "CLIENT_CERT_PUB=%%H"
for /f "tokens=2 delims== " %%H in ('openssl pkey -in client.key -pubout -outform DER 2^>nul ^| openssl dgst -sha256') do set "CLIENT_KEY_PUB=%%H"

if not "%SERVER_CERT_PUB%"=="%SERVER_KEY_PUB%" (
    echo ERROR: Server certificate and private key do not match.
    goto :failed
)
if not "%CLIENT_CERT_PUB%"=="%CLIENT_KEY_PUB%" (
    echo ERROR: Client certificate and private key do not match.
    goto :failed
)

echo.
echo ================================================================
echo SUCCESS: EMQX mTLS certificates generated and verified.
echo ================================================================
echo.
echo EMQX Cloud TLS/SSL configuration:
echo   TLS/SSL Type:             Two-way
 echo  Certificate and Chain:   server.crt
 echo  Certificate Private Key:  server.key
 echo  Client CA Certificate:    client-ca.crt
 echo.
echo MQTT client configuration (MQTTX / device):
echo   CA / Server verification: server-ca.crt
 echo  Client certificate:       client.crt
 echo  Client private key:       client.key
 echo  Broker hostname:          %BROKER_DNS%
echo.
echo IMPORTANT:
echo - Use the exact broker hostname entered above; it is in server.crt SAN.
echo - Keep all .key files private. Never upload CA private keys to EMQX Cloud.
echo - Keep server-ca.key and client-ca.key offline and secure.
echo - This script creates a self-signed test PKI; protect CA keys for production.
echo - EMQX Cloud must support/accept your custom server certificate for this deployment.
echo - MQTT username/password authentication may still be required separately.
echo.
echo Certificate details are saved in: %CD%
echo.
cd ..
pause
exit /b 0

:failed
echo.
echo ERROR: Certificate generation or verification failed.
echo Check the OpenSSL error above. Partial files may exist in %CD%.
cd ..
pause
exit /b 1
