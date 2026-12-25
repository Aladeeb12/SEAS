[CmdletBinding()]
param(
    [string]$Repository = "Aladeeb12/SEAS",
    [string]$KeyAlias = "seas-release",
    [string]$KeystorePath = (Join-Path $env:USERPROFILE "SEAS-Signing\seas-release-key.jks")
)

$ErrorActionPreference = "Stop"

function ConvertFrom-SecurePrompt {
    param([string]$Prompt)
    $secure = Read-Host -Prompt $Prompt -AsSecureString
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)
    }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr)
        $secure.Dispose()
    }
}

function Set-GitHubSecretFromFile {
    param([string]$Name, [string]$FilePath, [string]$GhPath)
    $command = '"' + $GhPath + '" secret set ' + $Name + ' --repo ' + $Repository + ' < "' + $FilePath + '"'
    & $env:ComSpec /d /c $command
    if ($LASTEXITCODE -ne 0) {
        throw "Could not write GitHub Actions secret $Name. No key material was written to the repository."
    }
}

$gh = Get-Command gh -ErrorAction SilentlyContinue
$keytool = Get-Command keytool -ErrorAction SilentlyContinue
if (-not $gh) { throw "GitHub CLI (gh) is required. Install it and run: gh auth login" }
if (-not $keytool) { throw "Java keytool is required. Install JDK 17 or newer and add keytool to PATH." }

& $gh.Source auth status *> $null
if ($LASTEXITCODE -ne 0) { throw "GitHub CLI is not authenticated. Run: gh auth login" }

if (Test-Path -LiteralPath $KeystorePath) {
    throw "A keystore already exists at $KeystorePath. Refusing to overwrite or generate another signing identity."
}

$storePassword = ConvertFrom-SecurePrompt "Choose a strong keystore password (save it in your password manager)"
if ($storePassword.Length -lt 24) { throw "Use at least 24 characters for the keystore password." }
$confirmPassword = ConvertFrom-SecurePrompt "Confirm the keystore password"
if ($storePassword -cne $confirmPassword) { throw "The passwords do not match." }
$confirmPassword = $null

$directory = Split-Path -Parent $KeystorePath
New-Item -ItemType Directory -Path $directory -Force | Out-Null

# Restrict the signing directory to the current Windows user.
$currentUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$acl = Get-Acl -LiteralPath $directory
$acl.SetAccessRuleProtection($true, $false)
$rule = New-Object Security.AccessControl.FileSystemAccessRule(
    $currentUser,
    "FullControl",
    "ContainerInherit,ObjectInherit",
    "None",
    "Allow"
)
$acl.SetAccessRule($rule)
Set-Acl -LiteralPath $directory -AclObject $acl

$tempDirectory = Join-Path $env:TEMP ("seas-signing-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $tempDirectory -Force | Out-Null
$tempAcl = Get-Acl -LiteralPath $tempDirectory
$tempAcl.SetAccessRuleProtection($true, $false)
$tempAcl.SetAccessRule($rule)
Set-Acl -LiteralPath $tempDirectory -AclObject $tempAcl

try {
    $env:SEAS_RELEASE_STORE_PASSWORD = $storePassword

    # This is the one and only release signing identity. Do not regenerate it
    # for later releases; retain the JKS file in a separate encrypted backup.
    $generateArgs = @(
        "-genkeypair", "-v",
        "-keystore", $KeystorePath,
        "-storetype", "JKS",
        "-storepass:env", "SEAS_RELEASE_STORE_PASSWORD",
        "-keypass:env", "SEAS_RELEASE_STORE_PASSWORD",
        "-alias", $KeyAlias,
        "-keyalg", "RSA",
        "-keysize", "4096",
        "-validity", "10000",
        "-dname", "CN=SEAS OMR, OU=Release, O=SEAS, L=Sanaa, ST=Sanaa, C=YE"
    )
    & $keytool.Source @generateArgs
    if ($LASTEXITCODE -ne 0) { throw "keytool could not create the release keystore." }

    $listArgs = @(
        "-list", "-v",
        "-keystore", $KeystorePath,
        "-storetype", "JKS",
        "-storepass:env", "SEAS_RELEASE_STORE_PASSWORD",
        "-alias", $KeyAlias
    )
    $certificateOutput = & $keytool.Source @listArgs 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { throw "Could not read the newly created signing certificate." }

    $fingerprintMatch = [regex]::Match($certificateOutput, 'SHA256:\s*([A-Fa-f0-9:]{64,95})')
    if (-not $fingerprintMatch.Success) { throw "Could not read SHA-256 certificate fingerprint from keytool." }
    $fingerprint = ($fingerprintMatch.Groups[1].Value -replace ':','').ToUpperInvariant()

    $base64Path = Join-Path $tempDirectory "keystore-base64.txt"
    $storePasswordPath = Join-Path $tempDirectory "keystore-password.txt"
    $keyAliasPath = Join-Path $tempDirectory "key-alias.txt"
    $keyPasswordPath = Join-Path $tempDirectory "key-password.txt"
    $fingerprintPath = Join-Path $tempDirectory "certificate-sha256.txt"

    $base64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($KeystorePath))
    [IO.File]::WriteAllText($base64Path, $base64, [Text.Encoding]::ASCII)
    [IO.File]::WriteAllText($storePasswordPath, $storePassword, [Text.Encoding]::ASCII)
    [IO.File]::WriteAllText($keyAliasPath, $KeyAlias, [Text.Encoding]::ASCII)
    [IO.File]::WriteAllText($keyPasswordPath, $storePassword, [Text.Encoding]::ASCII)
    [IO.File]::WriteAllText($fingerprintPath, $fingerprint, [Text.Encoding]::ASCII)

    Set-GitHubSecretFromFile "ANDROID_KEYSTORE_BASE64" $base64Path $gh.Source
    Set-GitHubSecretFromFile "ANDROID_KEYSTORE_PASSWORD" $storePasswordPath $gh.Source
    Set-GitHubSecretFromFile "ANDROID_KEY_ALIAS" $keyAliasPath $gh.Source
    Set-GitHubSecretFromFile "ANDROID_KEY_PASSWORD" $keyPasswordPath $gh.Source
    Set-GitHubSecretFromFile "ANDROID_SIGNING_CERT_SHA256" $fingerprintPath $gh.Source

    Write-Host ""
    Write-Host "SUCCESS: Created one stable SEAS Release signing key and uploaded all five GitHub Actions secrets."
    Write-Host "Repository: $Repository"
    Write-Host "Alias: $KeyAlias"
    Write-Host "Certificate SHA-256: $fingerprint"
    Write-Host "Local keystore backup: $KeystorePath"
    Write-Warning "Back up the .jks file and its password to two secure, separate locations. Losing the private key permanently prevents future Android updates."
    Write-Warning "The key was not added to Git, the repository, or an Actions artifact."
}
finally {
    Remove-Item -LiteralPath $tempDirectory -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item Env:\SEAS_RELEASE_STORE_PASSWORD -ErrorAction SilentlyContinue
    $storePassword = $null
    [GC]::Collect()
}
