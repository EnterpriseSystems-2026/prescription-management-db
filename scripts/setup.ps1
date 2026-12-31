#requires -Version 7.4
[CmdletBinding()]
param(
    [ValidateSet('counter','reporting')][string]$ProfileName = 'counter',
    [string]$MySqlBin = "$env:LOCALAPPDATA\Programs\EnterpriseSystems-2026\mysql84\bin",
    [switch]$VerifyOnly
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$server = Join-Path $MySqlBin 'mysqld.exe'
$client = Join-Path $MySqlBin 'mysql.exe'
if ((& $server --no-defaults --version) -notmatch 'Ver 8\.4\.') { throw 'Requires MySQL 8.4' }
$api = (Resolve-Path "$PSScriptRoot/../../prescription-management-api").Path
$cases = (Resolve-Path "$PSScriptRoot/../../prescription-management-docs/05-development-readiness/data/fictional-cases.json").Path
Push-Location $api
try {
    dotnet tool restore
    dotnet restore --locked-mode
    dotnet build -c Release --no-restore -warnaserror
} finally { Pop-Location }

function New-FixtureSecret { [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(24)) }
$previous = $env:PMS_TEST_PASSWORD
if (!$previous) { $env:PMS_TEST_PASSWORD = Read-Host 'Disposable password (16+ characters)' -MaskInput }
$run = [guid]::NewGuid().ToString('N').Substring(0,16)
$db = "pmsdbci$run"
$migrator = "${db}m"
$runtime = "${db}r"
$reader = "${runtime}_audit"
$adminPass = New-FixtureSecret
$migratePass = New-FixtureSecret
$runPass = New-FixtureSecret
$auditPass = New-FixtureSecret
$process = $null
$work = Join-Path ([IO.Path]::GetTempPath()) $db
$data = "$work/data".Replace('\','/')
$ca = "$data/ca.pem"
$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
$listener.Start()
$port = $listener.LocalEndpoint.Port
$listener.Stop()

function Write-FixtureClient($file,$user,$secret) {
    @"
[client]
host=127.0.0.1
protocol=tcp
port=$port
user=$user
password=$secret
ssl-mode=VERIFY_CA
ssl-ca="$ca"
"@ | Set-Content "$work/$file.cnf" -Encoding ascii
}
function Invoke-FixtureSql($statement, $account='admin') {
    $statement | & $client "--defaults-file=$work/$account.cnf" --no-login-paths -BN
}

New-Item -ItemType Directory -Path $work | Out-Null
try {
    if ($env:PMS_TEST_PASSWORD.Length -lt 16) { throw 'Password too short' }
    # No service registration or default configuration. The random password is set before connections open.
    & $server --no-defaults "--datadir=$data" --initialize-insecure
    "ALTER USER 'root'@'localhost' IDENTIFIED BY '$adminPass';" | Set-Content "$work/init.sql" -Encoding ascii
    $arguments = @('--no-defaults', '--no-monitor', "--datadir=`"$data`"", "--init-file=`"$work/init.sql`"",
        '--bind-address=127.0.0.1', "--port=$port", '--mysqlx=OFF','--tls-version=TLSv1.3',
        '--require-secure-transport=ON','--secure-file-priv=NULL','--log-bin-trust-function-creators=1')
    $process = Start-Process -FilePath $server -ArgumentList $arguments -PassThru -WindowStyle Hidden
    Write-FixtureClient admin root $adminPass
    Write-FixtureClient migrate $migrator $migratePass
    Write-FixtureClient runtime $runtime $runPass
    Write-FixtureClient audit $reader $auditPass
    $uuid = (Select-String -LiteralPath "$data/auto.cnf" -Pattern '^server-uuid=([0-9a-f-]{36})$').Matches.Groups[1].Value
    if (!$uuid) { throw 'Missing disposable server identity' }
    for ($i=0; $i -lt 60; $i++) {
        if ($process.HasExited) { throw 'Disposable MySQL stopped during startup' }
        try { if ((Invoke-FixtureSql 'SELECT @@server_uuid' 2>$null) -eq $uuid) { break } } catch {}
        Start-Sleep -Seconds 1
    }
    if ($i -eq 60) { throw 'Disposable TLS server identity check failed' }
    Invoke-FixtureSql @"
CREATE DATABASE $db CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
CREATE USER '$migrator'@'127.0.0.1' IDENTIFIED BY '$migratePass' REQUIRE SSL;
GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, INDEX, REFERENCES, TRIGGER ON $db.* TO '$migrator'@'127.0.0.1';
CREATE USER '$runtime'@'127.0.0.1' IDENTIFIED BY '$runPass' REQUIRE SSL;
CREATE USER '$reader'@'127.0.0.1' IDENTIFIED BY '$auditPass' REQUIRE SSL;
"@
    Push-Location $api
    try {
        $conn = "Server=127.0.0.1;Port=$port;Database=$db;User ID=$migrator;Password=$migratePass;SslMode=VerifyCA;SslCa=$ca;tls-version=TLSv1.3;"
        dotnet tool run dotnet-ef database update -p src/PrescriptionManagement.Infrastructure -s src/PrescriptionManagement.Api --configuration Release --no-build --connection $conn | Out-Null
    } finally { Pop-Location }
    $grants = (Get-Content "$PSScriptRoot/grants.sql.in" -Raw).Replace('${DB}',$db).Replace('${RUN_USER}',$runtime).Replace('${AUD_USER}',$reader)
    Invoke-FixtureSql $grants
    foreach ($pass in 1,2) {
        $sql = node "$PSScriptRoot/seed.mjs" $ProfileName $cases
        Invoke-FixtureSql ("USE $db;`n" + ($sql -join "`n")) migrate
        $tables = Invoke-FixtureSql "SELECT GROUP_CONCAT(CONCAT('$db.',table_name) ORDER BY table_name) FROM information_schema.tables WHERE table_schema='$db'"
        if ($tables.Split(',').Count -ne 21) { throw 'Unexpected table count' }
        $checksums = (Invoke-FixtureSql "CHECKSUM TABLE $tables") -join ','
        if ($pass -eq 1) { $first = $checksums }
        elseif ($first -ne $checksums -or $checksums -match 'NULL') { throw 'Seed checksum mismatch' }
    }
    $receipts = Invoke-FixtureSql "SELECT COUNT(*) FROM $db.completions" runtime
    $events = Invoke-FixtureSql "SELECT COUNT(event_id) FROM $db.audit_events" audit
    $expected = if ($ProfileName -eq 'counter') { 0 } else { 3 }
    if ($receipts -ne "$expected" -or $events -ne "$expected") { throw 'Unexpected receipt or audit counts' }
    Write-Host "$ProfileName verified twice on disposable MySQL 8.4, 21 tables, $receipts receipts."
    if (!$VerifyOnly) {
        Write-Host "Database $db on 127.0.0.1 port $port. Client files in $work (runtime.cnf and audit.cnf)."
        Read-Host 'Press Enter to destroy the disposable instance' | Out-Null
    }
} finally {
    $env:PMS_TEST_PASSWORD = $previous
    if ($process -and !$process.HasExited) {
        try {
            if ($uuid -and (Invoke-FixtureSql 'SELECT @@server_uuid') -eq $uuid) {
                Invoke-FixtureSql 'SHUTDOWN'
            }
        } catch {
            Write-Warning "Graceful shutdown failed. Stopping the disposable process."
        } finally {
            if (!$process.WaitForExit(10000)) { $process.Kill($true); $process.WaitForExit() }
        }
    }
    $expectedPath = [IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetTempPath()) $db))
    if ((Resolve-Path -LiteralPath $work).Path -ne $expectedPath -or $db -notmatch '^pmsdbci[a-f0-9]{16}$') {
        throw 'Unexpected cleanup path'
    }
    Remove-Item -LiteralPath $work -Recurse -Force
    if (Test-Path -LiteralPath $work) { throw 'Disposable data remains' }
    Write-Host 'Disposable process and data directory removed.'
}
