. "$PSScriptRoot\_common.ps1"

Write-Step 'Patch' 'Apply VIDA patch'

if (-not (Test-Path $Script:VIDAHome)) {
    throw "VIDA directory ($($Script:VIDAHome)) not found. Install VIDA first."
}

$dataDir    = Join-Path $Script:ScriptRoot 'data\patch'
$patchLic   = Join-Path $dataDir 'license'
$patchJboss = Join-Path $dataDir 'jboss'

if (-not (Test-Path $patchLic)) {
    throw "Patch data not found at $dataDir. Re-download the installer."
}

# Check if already patched: license in place with valid date + .class files present
$vidaLic = Join-Path $Script:VIDAHome 'patch\license'
$classCheck = Join-Path $Script:VIDAHome 'jboss\standalone\deployments\VidaEar.ear\VidaWeb.war\WEB-INF\classes\com\ford\vcc\vida\web\action\LoginAction.class'

if ((Test-Path $vidaLic) -and (Test-Path $classCheck)) {
    $licContent = Get-Content $vidaLic -Raw
    if ($licContent -match 'subscriptionExpireDate="(\d{4})-') {
        $licYear = [int]$Matches[1]
        if ($licYear -ge [DateTime]::Now.Year) {
            Write-OK 'VIDA patch already applied (license valid, class files present)'
            return
        }
    }
}

Stop-VidaProcesses

# --------------- Copy patched .class files ---------------

Write-Info 'Copying patched class files...'
$classesSource = Join-Path $patchJboss 'standalone\deployments\VidaEar.ear\VidaWeb.war\WEB-INF\classes'
$classesDest   = Join-Path $Script:VIDAHome 'jboss\standalone\deployments\VidaEar.ear\VidaWeb.war\WEB-INF\classes'

if (-not (Test-Path $classesDest)) {
    throw "VIDA classes directory not found. Is VIDA installed correctly?"
}

$copied = 0
foreach ($src in (Get-ChildItem $classesSource -Recurse -File)) {
    $rel = $src.FullName.Substring($classesSource.Length)
    $dst = Join-Path $classesDest $rel
    $dstDir = Split-Path -Parent $dst
    if (-not (Test-Path $dstDir)) {
        New-Item -ItemType Directory -Path $dstDir -Force | Out-Null
    }
    Copy-Item $src.FullName $dst -Force
    $copied++
}
Write-OK "$copied class files patched"

# --------------- Copy & fix license ---------------

$vidaPatchDir = Join-Path $Script:VIDAHome 'patch'
if (-not (Test-Path $vidaPatchDir)) {
    New-Item -ItemType Directory -Path $vidaPatchDir -Force | Out-Null
}
Copy-Item $patchLic (Join-Path $vidaPatchDir 'license') -Force

$licFile = Join-Path $vidaPatchDir 'license'
$content = Get-Content $licFile -Raw
if ($content -match 'subscriptionExpireDate="(\d{4})-') {
    $targetYear = [DateTime]::Now.AddYears(10).Year
    $newDate = "$targetYear-12-31 23:59:59"
    $before = $content
    $content = $content -replace '(subscriptionExpireDate=")\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}', "`${1}$newDate"
    [IO.File]::WriteAllText($licFile, $content, [Text.UTF8Encoding]::new($false))
    if ($content -ne $before) {
        Write-OK "License date set to $newDate"
    } else {
        Write-Warn 'License date found but format unexpected - could not update'
    }
}

# --------------- Database patching ---------------

Write-Info 'Patching database...'

# VIDA schema GUIDs (fixed across all 2014D installations)
$computerInfoId = '88ca1480-4810-11d8-84f4-f09eeb920af1'
$asInstanceId   = 'aaca1480-4810-11d8-84f4-f09eeb920af1'
$asConfigId     = '7aca1480-4810-11d8-84f4-f09eeb920af1'
$customerOrgId  = 'cfc64de1-3940-11d9-9edb-b58aa062f31b'
$adminRuleId    = '7ad02f02-4810-11d8-84f4-f09eeb920af1'
$userRolesId    = '82a81696-4810-11d8-84f4-f09eeb920af1'
$userPermId     = 'e66a90fd-6d04-11d8-8460-f8348e59c957'
$defaultLangId  = '51b26a0b-5322-11d8-bcf7-9bbf9cb4057b'
$countriesId    = '7b79dcb8-4810-11d8-84f4-f09eeb920af1'
$deliveryId     = 'ab99780b-6210-11d8-a62e-b37218156f8c'
$distributionId = 'abeeeb17-6210-11d8-a62e-b37218156f8c'
$customerTypeId = '7af67bbb-4810-11d8-84f4-f09eeb920af1'
$mpCountriesId  = '7af67bbb-4810-11d8-84f4-f09eeb920af2'

$markets = [ordered]@{
    'INT' = '7c2e11c8-4810-11d8-84f4-f09eeb920af1'
    'AME' = '7c297de6-4810-11d8-84f4-f09eeb920af1'
    'NOR' = '7c2f9869-4810-11d8-84f4-f09eeb920af1'
    'EUR' = '7c2c8b27-4810-11d8-84f4-f09eeb920af1'
}

function New-DeterministicGuid([string]$Seed) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("vida-patch-$Seed"))
        $hash[6] = ($hash[6] -band 0x0F) -bor 0x40
        $hash[8] = ($hash[8] -band 0x3F) -bor 0x80
        [byte[]]$gb = $hash[0..15]
        return (New-Object Guid (,$gb)).ToString()
    } finally { $sha.Dispose() }
}

$connStr = "Server=$($Script:SqlLocalServer);User Id=$($Script:SqlUser);Password=$($Script:SqlPassword);Connection Timeout=30"
$conn = New-Object Data.SqlClient.SqlConnection $connStr
$conn.Open()

try {
    # Query installed languages from VIDA database
    $cmd = $conn.CreateCommand()
    $cmd.CommandText = "SELECT L.Id, L.LanguageCode FROM [AccessServer].[dbo].[Languages] L " +
        "INNER JOIN [AccessServer].[dbo].[InstalledLanguage] IL ON L.Id = IL.fkLanguage"
    $reader = $cmd.ExecuteReader()
    $installedLangs = @()
    while ($reader.Read()) {
        $installedLangs += @{
            Id   = $reader['Id'].ToString()
            Code = $reader['LanguageCode'].ToString()
        }
    }
    $reader.Close()

    if ($installedLangs.Count -eq 0) {
        Write-Warn 'No installed languages found, using default (en-US)'
        $installedLangs = @(@{ Id = $defaultLangId; Code = 'en-US' })
    }

    $langNames = ($installedLangs | ForEach-Object { $_.Code }) -join ', '
    Write-Info "Installed languages: $langNames"

    # Build short language codes (en-US → en, unless ambiguous like zh-CN/zh-TW)
    $prefixCounts = @{}
    foreach ($lang in $installedLangs) {
        $p = ($lang.Code -split '-')[0]
        if ($prefixCounts.ContainsKey($p)) { $prefixCounts[$p]++ }
        else { $prefixCounts[$p] = 1 }
    }
    foreach ($lang in $installedLangs) {
        $p = ($lang.Code -split '-')[0]
        if ($prefixCounts[$p] -gt 1) {
            $lang.Short = $lang.Code.ToLower()
        } else {
            $lang.Short = $p.ToLower()
        }
    }

    # Infrastructure upserts (parameterized)
    $cmd = $conn.CreateCommand()
    $cmd.CommandTimeout = 120
    $marketFactorId = New-DeterministicGuid 'marketfactor-countries'
    $lexCountriesId   = New-DeterministicGuid 'lexicon-countries'
    $lexMpCountriesId = New-DeterministicGuid 'lexicon-mpcountries'
    $lexCustTypeId    = New-DeterministicGuid 'lexicon-customertype'
    $lexIntId  = New-DeterministicGuid 'lexicon-pg-INT'
    $lexAmeId  = New-DeterministicGuid 'lexicon-pg-AME'
    $lexNorId  = New-DeterministicGuid 'lexicon-pg-NOR'
    $lexEurId  = New-DeterministicGuid 'lexicon-pg-EUR'
    $cmd.CommandText = "USE [AccessServer]`r`n" +
        # ---- LexiconIds (must exist before referencing tables) ----
        "IF NOT EXISTS (SELECT 1 FROM LexiconIds WHERE Id=@lexIntId) " +
        "INSERT LexiconIds (Id,ObjVersion,Changed,sourceEntity) VALUES (@lexIntId,0,GETDATE(),N'PartnerGroups')`r`n" +
        "IF NOT EXISTS (SELECT 1 FROM LexiconIds WHERE Id=@lexAmeId) " +
        "INSERT LexiconIds (Id,ObjVersion,Changed,sourceEntity) VALUES (@lexAmeId,0,GETDATE(),N'PartnerGroups')`r`n" +
        "IF NOT EXISTS (SELECT 1 FROM LexiconIds WHERE Id=@lexNorId) " +
        "INSERT LexiconIds (Id,ObjVersion,Changed,sourceEntity) VALUES (@lexNorId,0,GETDATE(),N'PartnerGroups')`r`n" +
        "IF NOT EXISTS (SELECT 1 FROM LexiconIds WHERE Id=@lexEurId) " +
        "INSERT LexiconIds (Id,ObjVersion,Changed,sourceEntity) VALUES (@lexEurId,0,GETDATE(),N'PartnerGroups')`r`n" +
        "IF NOT EXISTS (SELECT 1 FROM LexiconIds WHERE Id=@lexCustTypeId) " +
        "INSERT LexiconIds (Id,ObjVersion,Changed,sourceEntity) VALUES (@lexCustTypeId,0,GETDATE(),N'CustomerTypes')`r`n" +
        "IF NOT EXISTS (SELECT 1 FROM LexiconIds WHERE Id=@lexCountriesId) " +
        "INSERT LexiconIds (Id,ObjVersion,Changed,sourceEntity) VALUES (@lexCountriesId,0,GETDATE(),N'Countries')`r`n" +
        "IF NOT EXISTS (SELECT 1 FROM LexiconIds WHERE Id=@lexMpCountriesId) " +
        "INSERT LexiconIds (Id,ObjVersion,Changed,sourceEntity) VALUES (@lexMpCountriesId,0,GETDATE(),N'Countries')`r`n" +
        # ---- PartnerGroups ----
        "IF NOT EXISTS (SELECT 1 FROM PartnerGroups WHERE Id=@intMarketId) " +
        "INSERT PartnerGroups (Id,ObjVersion,Changed,partnerGroupCode,fkLexiconId) " +
        "VALUES (@intMarketId,0,GETDATE(),N'INT',@lexIntId)`r`n" +
        "IF NOT EXISTS (SELECT 1 FROM PartnerGroups WHERE Id=@ameMarketId) " +
        "INSERT PartnerGroups (Id,ObjVersion,Changed,partnerGroupCode,fkLexiconId) " +
        "VALUES (@ameMarketId,0,GETDATE(),N'AME',@lexAmeId)`r`n" +
        "IF NOT EXISTS (SELECT 1 FROM PartnerGroups WHERE Id=@norMarketId) " +
        "INSERT PartnerGroups (Id,ObjVersion,Changed,partnerGroupCode,fkLexiconId) " +
        "VALUES (@norMarketId,0,GETDATE(),N'NOR',@lexNorId)`r`n" +
        "IF NOT EXISTS (SELECT 1 FROM PartnerGroups WHERE Id=@eurMarketId) " +
        "INSERT PartnerGroups (Id,ObjVersion,Changed,partnerGroupCode,fkLexiconId) " +
        "VALUES (@eurMarketId,0,GETDATE(),N'EUR',@lexEurId)`r`n" +
        # ---- CustomerTypes ----
        "IF NOT EXISTS (SELECT 1 FROM CustomerTypes WHERE Id=@customerTypeId) " +
        "INSERT CustomerTypes (Id,ObjVersion,Changed,type,partnerpfx,fkLexiconId) " +
        "VALUES (@customerTypeId,0,GETDATE(),N'AUTH. DEALER',N'',@lexCustTypeId)`r`n" +
        # ---- Countries ----
        "IF NOT EXISTS (SELECT 1 FROM Countries WHERE Id=@countriesId) " +
        "INSERT Countries (Id,ObjVersion,Changed,countrycode,distrEmail,fkLexiconId) " +
        "VALUES (@countriesId,0,GETDATE(),N'INT',N'',@lexCountriesId)`r`n" +
        "IF NOT EXISTS (SELECT 1 FROM Countries WHERE Id=@mpCountriesId) " +
        "INSERT Countries (Id,ObjVersion,Changed,countrycode,distrEmail,fkLexiconId) " +
        "VALUES (@mpCountriesId,0,GETDATE(),N'INT',N'',@lexMpCountriesId)`r`n" +
        # ---- MenuPricing_MarketFactor ----
        "IF NOT EXISTS (SELECT 1 FROM MenuPricing_MarketFactor WHERE fkCountries=@countriesId) " +
        "INSERT MenuPricing_MarketFactor (Id,ObjVersion,Changed,fkCountries,Factor) " +
        "VALUES (@marketFactorId,0,GETDATE(),@countriesId,100)`r`n" +
        "IF NOT EXISTS (SELECT 1 FROM ComputerInfo WHERE Id=@computerInfoId) " +
        "INSERT ComputerInfo (Id,ComputerName,MacAddress,MotherBoardId) " +
        "VALUES (@computerInfoId,N'Volvo',N'00:0C:29:78:41:30,00:0C:29:78:41:30',N'None')`r`n" +
        "IF NOT EXISTS (SELECT 1 FROM ASInstance WHERE Id=@asInstanceId) " +
        "INSERT ASInstance (Id,fkComputerInfo,SyncId,PIEClientId,fkASConfig,fkCustomerOrg,Changed,ObjVersion) " +
        "VALUES (@asInstanceId,@computerInfoId,NULL,11,@asConfigId,NULL,GETDATE(),11)`r`n" +
        "IF NOT EXISTS (SELECT 1 FROM CustomerOrgs WHERE Id=@customerOrgId) " +
        "INSERT CustomerOrgs (Id,Created,ContactName,ContactEmail,PhoneNo,FaxNo," +
        "Address1,Address2,Address3,City,ZipCode,US_State,CompanyName," +
        "DMSUrl,DMSurlCAS,QW90Id,ParmaId,PartnerId,District,Customer,WSLSiteId," +
        "Suspended,IsDMSavailableOnCAS,UseProxyForDMSOnAIOC,NotAllowedToBuySubscriptions," +
        "FetchPriceFromMP,ShowIndependentOrderButton," +
        "fkPartnerGroup,fkLanguage,fkCountries,fkDeliveryType,fkDistributionType," +
        "fkCustomerType,fkOrgParent,Changed,ObjVersion,AutomaticPartDetailsEnabled,fkMpCountries) " +
        "VALUES (@customerOrgId,GETDATE(),N'admin',N'vida@volvowiw.com'," +
        "N'1-111-1111111',N'1-111-1111111'," +
        "N'VOLVO 111',N'VOLVO 111',N'VOLVO 111',N'VOLVO 111',N'',N'',N'VOLVO'," +
        "NULL,NULL,NULL,NULL,N'',N'',N'',N''," +
        "0,0,0,0,0,1," +
        "@intMarketId,@defaultLangId,@countriesId,@deliveryId,@distributionId," +
        "@customerTypeId,NULL,GETDATE(),6,NULL,@mpCountriesId)`r`n" +
        "DELETE FROM Users"
    $cmd.Parameters.AddWithValue('@computerInfoId', $computerInfoId) | Out-Null
    $cmd.Parameters.AddWithValue('@asInstanceId', $asInstanceId) | Out-Null
    $cmd.Parameters.AddWithValue('@asConfigId', $asConfigId) | Out-Null
    $cmd.Parameters.AddWithValue('@customerOrgId', $customerOrgId) | Out-Null
    $cmd.Parameters.AddWithValue('@intMarketId', $markets['INT']) | Out-Null
    $cmd.Parameters.AddWithValue('@defaultLangId', $defaultLangId) | Out-Null
    $cmd.Parameters.AddWithValue('@countriesId', $countriesId) | Out-Null
    $cmd.Parameters.AddWithValue('@deliveryId', $deliveryId) | Out-Null
    $cmd.Parameters.AddWithValue('@distributionId', $distributionId) | Out-Null
    $cmd.Parameters.AddWithValue('@customerTypeId', $customerTypeId) | Out-Null
    $cmd.Parameters.AddWithValue('@mpCountriesId', $mpCountriesId) | Out-Null
    $cmd.Parameters.AddWithValue('@ameMarketId', $markets['AME']) | Out-Null
    $cmd.Parameters.AddWithValue('@norMarketId', $markets['NOR']) | Out-Null
    $cmd.Parameters.AddWithValue('@eurMarketId', $markets['EUR']) | Out-Null
    $cmd.Parameters.AddWithValue('@marketFactorId', $marketFactorId) | Out-Null
    $cmd.Parameters.AddWithValue('@lexCountriesId', $lexCountriesId) | Out-Null
    $cmd.Parameters.AddWithValue('@lexMpCountriesId', $lexMpCountriesId) | Out-Null
    $cmd.Parameters.AddWithValue('@lexCustTypeId', $lexCustTypeId) | Out-Null
    $cmd.Parameters.AddWithValue('@lexIntId', $lexIntId) | Out-Null
    $cmd.Parameters.AddWithValue('@lexAmeId', $lexAmeId) | Out-Null
    $cmd.Parameters.AddWithValue('@lexNorId', $lexNorId) | Out-Null
    $cmd.Parameters.AddWithValue('@lexEurId', $lexEurId) | Out-Null
    $cmd.ExecuteNonQuery() | Out-Null

    # Create users with parameterized queries
    $adminLang = $installedLangs | Where-Object { $_.Code -eq 'en-US' } | Select-Object -First 1
    if (-not $adminLang) { $adminLang = $installedLangs[0] }

    $userCmd = $conn.CreateCommand()
    $userCmd.CommandText = "INSERT [AccessServer].[dbo].[Users] " +
        "(Id,UserId,LicenceKey,FirstName,LastName,Password," +
        "IsActive,IsSuspended,Email,Phone,MobilePhone," +
        "DMSUserId,DMSPassword,DMSDefaultPrefix,DMSURL,TIEUserId,TIEPassword," +
        "fkAdminRule,fkCustomerOrg,fkUserRoles,fkLanguage,fkPartnerGroup," +
        "Changed,ObjVersion,fkUserPermission,IsPriceWithVAT,DMSURLVOW) " +
        "VALUES (@Id,@UserId,NULL,NULL,@UserId,N'x'," +
        "1,0,N'vida@volvowiw.com',NULL,NULL," +
        "NULL,NULL,NULL,NULL,NULL,NULL," +
        "@adminRuleId,@customerOrgId,@userRolesId,@langId,@marketId," +
        "GETDATE(),11,@userPermId,1,NULL)"
    $pGuid     = $userCmd.Parameters.Add('@Id', [Data.SqlDbType]::NVarChar, 100)
    $pUserId   = $userCmd.Parameters.Add('@UserId', [Data.SqlDbType]::NVarChar, 100)
    $userCmd.Parameters.AddWithValue('@adminRuleId', $adminRuleId) | Out-Null
    $userCmd.Parameters.AddWithValue('@customerOrgId', $customerOrgId) | Out-Null
    $userCmd.Parameters.AddWithValue('@userRolesId', $userRolesId) | Out-Null
    $pLangId   = $userCmd.Parameters.Add('@langId', [Data.SqlDbType]::NVarChar, 100)
    $pMarketId = $userCmd.Parameters.Add('@marketId', [Data.SqlDbType]::NVarChar, 100)
    $userCmd.Parameters.AddWithValue('@userPermId', $userPermId) | Out-Null

    $pGuid.Value     = New-DeterministicGuid 'admin'
    $pUserId.Value   = 'admin'
    $pLangId.Value   = $adminLang.Id
    $pMarketId.Value = $markets['INT']
    $userCmd.ExecuteNonQuery() | Out-Null

    # Market x Language
    $userCount = 0
    foreach ($mktName in $markets.Keys) {
        foreach ($lang in $installedLangs) {
            $userId = "$($mktName.ToLower())-$($lang.Short)"
            $pGuid.Value     = New-DeterministicGuid $userId
            $pUserId.Value   = $userId
            $pLangId.Value   = $lang.Id
            $pMarketId.Value = $markets[$mktName]
            $userCmd.ExecuteNonQuery() | Out-Null
            $userCount++
        }
    }

    $total = 1 + $userCount
    Write-OK "$total users created (admin + $userCount market-language)"
    foreach ($lang in $installedLangs) {
        $ids = ($markets.Keys | ForEach-Object { "$($_.ToLower())-$($lang.Short)" }) -join ', '
        Write-Info "  $($lang.Code): $ids"
    }

    # Load license XML as blob into all users
    Write-Info 'Loading license into database...'
    $licBytes = [IO.File]::ReadAllBytes($licFile)
    $cmd = $conn.CreateCommand()
    $cmd.CommandText = 'UPDATE [AccessServer].[dbo].[Users] SET LicenceKey = @lic'
    $param = $cmd.Parameters.Add('@lic', [Data.SqlDbType]::VarBinary, -1)
    $param.Value = $licBytes
    $cmd.ExecuteNonQuery() | Out-Null
    Write-OK 'License loaded'
} catch {
    Write-Err "Database patching failed: $_"
    throw
} finally {
    $conn.Close()
}

# --------------- Disable telemetry ---------------

$wslLogin = Join-Path $Script:VIDAHome 'WslLogin.exe'
$clientLogger = Join-Path $Script:VIDAHome 'ClientLogger.exe'
if (Test-Path $wslLogin) {
    Rename-Item $wslLogin 'WslLogin.exe.disabled' -Force -ErrorAction SilentlyContinue
    Write-OK 'WslLogin.exe disabled'
}
if (Test-Path $clientLogger) {
    Rename-Item $clientLogger 'ClientLogger.exe.disabled' -Force -ErrorAction SilentlyContinue
    Write-OK 'ClientLogger.exe disabled'
}

Write-OK 'VIDA patch applied'
