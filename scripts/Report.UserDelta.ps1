Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

#= Accept only continuation links for this Graph collection
function Test-ReportUserDeltaUri {
    param([string]$Link)
    $uri = $null
    return [uri]::TryCreate($Link, [UriKind]::Absolute, [ref]$uri) -and
        $uri.Scheme -eq 'https' -and $uri.Host -eq 'graph.microsoft.com' -and $uri.IsDefaultPort -and
        -not $uri.UserInfo -and -not $uri.Fragment -and $uri.AbsolutePath.TrimEnd('/') -eq '/v1.0/users/delta'
}

#= Refresh the local user catalog and save the bookmark only after all pages succeed
function Get-ReportDeltaUsers {
    param([guid]$TenantId, [guid]$ClientId, [string]$CacheDirectory, [string]$CacheKey)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $cipher = $null
    if ($CacheKey) {
        try {
            $keyBytes = [Convert]::FromBase64String($CacheKey)
            if ($keyBytes.Length -ne 32) { throw 'Wrong key size.' }
            $cipher = [Security.Cryptography.AesGcm]::new($keyBytes, 16)
        } catch { throw 'USER_DELTA_CACHE_KEY must contain a Base64-encoded 32-byte key.' }
    }
    try { Get-ReportDeltaUserCatalog $TenantId $ClientId $CacheDirectory $cipher $timer }
    finally { if ($cipher) { $cipher.Dispose() } }
}

#= Read encrypted CI state or local state and process the Graph delta pages
function Get-ReportDeltaUserCatalog {
    param([guid]$TenantId, [guid]$ClientId, [string]$CacheDirectory, [Security.Cryptography.AesGcm]$Cipher, [Diagnostics.Stopwatch]$Timer)
    $fields = @('id','displayName','userPrincipalName','employeeId','mail')
    $initialUri = 'https://graph.microsoft.com/v1.0/users/delta?$select=' + ($fields -join ',')
    $extension = if ($Cipher) { 'bin' } else { 'json' }
    $cachePath = Join-Path $CacheDirectory "users-v1-$TenantId-$ClientId.$extension"
    $users = @{}; $bookmark = $null
    if (Test-Path -LiteralPath $cachePath -PathType Leaf) {
        try {
            $json = if ($Cipher) {
                $encrypted = [IO.File]::ReadAllBytes($cachePath)
                $nonce = [byte[]]::new(12)
                $tag = [byte[]]::new(16)
                $plaintext = [byte[]]::new($encrypted.Length - 28)
                $ciphertext = [byte[]]::new($plaintext.Length)
                [Buffer]::BlockCopy($encrypted, 0, $nonce, 0, 12)
                [Buffer]::BlockCopy($encrypted, 12, $tag, 0, 16)
                [Buffer]::BlockCopy($encrypted, 28, $ciphertext, 0, $ciphertext.Length)
                $Cipher.Decrypt($nonce, $ciphertext, $tag, $plaintext)
                [Text.Encoding]::UTF8.GetString($plaintext)
            } else { [IO.File]::ReadAllText($cachePath) }
            $cache = ConvertFrom-Json -InputObject $json -AsHashtable -NoEnumerate
            $savedUsers = Get-Val $cache 'users'
            $savedLink = Get-Str $cache 'deltaLink'
            if ((Get-Str $cache 'tenantId') -ne $TenantId.ToString() -or (Get-Str $cache 'clientId') -ne $ClientId.ToString() -or
                (Get-Str $cache 'query') -cne $initialUri -or $savedUsers -isnot [System.Collections.IDictionary] -or -not (Test-ReportUserDeltaUri $savedLink)) { throw 'Invalid user bookmark state.' }
            foreach ($id in $savedUsers.Keys) {
                $user = $savedUsers[$id]
                if ($user -isnot [System.Collections.IDictionary] -or (Get-Str $user 'id') -ne $id) { throw 'Invalid cached user record.' }
                $users[$id] = $user
            }
            $bookmark = $savedLink
        } catch {
            $users.Clear()
            Write-ReportLog 'Local user bookmark could not be loaded. Starting a fresh user scan.' Yellow
        }
    }

    $uri = if ($bookmark) { $bookmark } else { $initialUri }
    $visited = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $pages = 0; $nextBookmark = $null
    while ($uri) {
        if (-not (Test-ReportUserDeltaUri $uri) -or -not $visited.Add($uri)) { throw 'Graph returned an invalid or repeated users delta link.' }
        try { $page = Invoke-ReportGet $uri }
        catch {
            $status = [int](Get-Val (Get-Val $_.Exception 'Response') 'StatusCode')
            $detail = Get-Str (Get-Val $_ 'ErrorDetails') 'Message'
            if ($bookmark -and ($status -eq 410 -or $detail -match '\bsyncStateNotFound\b')) {
                Write-ReportLog 'Graph expired the user bookmark. Starting a fresh user scan.' Yellow
                $bookmark = $null; $users.Clear(); $visited.Clear(); $uri = $initialUri
                continue
            }
            throw "Graph users delta request failed (HTTP $status). The previous local cache was retained."
        }
        if ($page -isnot [System.Collections.IDictionary] -or $page['value'] -isnot [System.Collections.IList]) { throw 'Graph users delta page is missing its value collection.' }
        $pages++
        foreach ($record in $page['value']) {
            $id = Get-Str $record 'id'
            if ($record -isnot [System.Collections.IDictionary] -or -not $id) { throw 'Graph users delta returned a record without an object ID.' }
            if ($record.Contains('@removed')) { $users.Remove($id); continue }
            if (-not $users.ContainsKey($id)) { $users[$id] = @{ id = $id } }
            foreach ($field in $fields) {
                if ($record.Contains($field)) { $users[$id][$field] = $record[$field] }
            }
        }
        $uri = Get-Str $page '@odata.nextLink'
        $nextBookmark = Get-Str $page '@odata.deltaLink'
        if ($uri -and $nextBookmark) { throw 'Graph users delta returned both continuation and bookmark links.' }
    }
    if (-not (Test-ReportUserDeltaUri $nextBookmark)) { throw 'Graph users delta did not return a valid completed bookmark.' }

    [void][IO.Directory]::CreateDirectory($CacheDirectory)
    $temporaryPath = "$cachePath.$([guid]::NewGuid()).tmp"
    try {
        $json = @{ tenantId = $TenantId.ToString(); clientId = $ClientId.ToString(); query = $initialUri; deltaLink = $nextBookmark; users = $users } |
            ConvertTo-Json -Depth 10 -Compress -WarningAction Stop
        if ($Cipher) {
            $plaintext = [Text.Encoding]::UTF8.GetBytes($json)
            $nonce = [Security.Cryptography.RandomNumberGenerator]::GetBytes(12)
            $tag = [byte[]]::new(16)
            $encrypted = [byte[]]::new($plaintext.Length)
            $Cipher.Encrypt($nonce, $plaintext, $encrypted, $tag)
            $stream = [IO.File]::Create($temporaryPath)
            try {
                $stream.Write($nonce, 0, $nonce.Length)
                $stream.Write($tag, 0, $tag.Length)
                $stream.Write($encrypted, 0, $encrypted.Length)
            } finally { $stream.Dispose() }
        } else { [IO.File]::WriteAllText($temporaryPath, $json) }
        [IO.File]::Move($temporaryPath, $cachePath, $true)
    } finally {
        if ([IO.File]::Exists($temporaryPath)) { [IO.File]::Delete($temporaryPath) }
    }
    $mode = if ($bookmark) { 'incremental' } else { 'full' }
    Write-ReportLog ('User directory {0} delta scan: {1} Graph page(s), {2} cached users in {3:0.00}s.' -f $mode, $pages, $users.Count, $Timer.Elapsed.TotalSeconds) Green
    return @($users.Values)
}
