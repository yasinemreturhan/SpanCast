# Installs the Virtual Display Driver for SpanCast's "2. Ekran Yap" mode.
# Runs once, elevated (SpanCast starts it with "Run as administrator").
param([Parameter(Mandatory = $true)][string]$Dir, [string]$Log = "$env:TEMP\spancast_vdd_install.log")

$ErrorActionPreference = 'Stop'
Start-Transcript -Path $Log -Force | Out-Null
try {
    # Driver settings folder (the driver reads C:\VirtualDisplayDriver\vdd_settings.xml).
    New-Item -ItemType Directory -Force -Path 'C:\VirtualDisplayDriver' | Out-Null
    if (-not (Test-Path 'C:\VirtualDisplayDriver\vdd_settings.xml')) {
        Copy-Item (Join-Path $Dir 'vdd_settings.xml') 'C:\VirtualDisplayDriver\vdd_settings.xml'
    }

    # Trust the driver's (SignPath) publisher so Windows installs it without an extra prompt.
    $certs = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2Collection
    $certs.Import([System.IO.File]::ReadAllBytes((Join-Path $Dir 'MttVDD.cat')))
    $store = New-Object System.Security.Cryptography.X509Certificates.X509Store('TrustedPublisher', 'LocalMachine')
    $store.Open('ReadWrite')
    foreach ($c in $certs) { $store.Add($c) }
    $store.Close()

    $nefcon = Join-Path $Dir 'nefconc.exe'
    & $nefcon --create-device-node --hardware-id 'Root\MttVDD' --class-name Display `
        --class-guid '{4D36E968-E325-11CE-BFC1-08002BE10318}' --no-duplicates
    & $nefcon --install-driver --inf-path (Join-Path $Dir 'MttVDD.inf')
    $code = $LASTEXITCODE
    Write-Output "nefcon install exit code: $code"
    if ($code -ne 0 -and $code -ne 3010) { exit $code }
    exit 0
}
catch {
    Write-Output "ERROR: $_"
    exit 1
}
finally {
    Stop-Transcript | Out-Null
}
