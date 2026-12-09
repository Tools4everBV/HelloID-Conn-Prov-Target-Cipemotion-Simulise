#################################################
# HelloID-Conn-Prov-Target-Cipemotion-Simulise-Disable
# PowerShell V2
#################################################

# Enable TLS1.2
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12

#region functions
function Resolve-CipemotionSimuliseError {
    [CmdletBinding()]
    param (
        [object]
        $ErrorObject
    )
    process {
        $httpErrorObj = [PSCustomObject]@{
            ScriptLineNumber = $ErrorObject.InvocationInfo.ScriptLineNumber
            Line             = $ErrorObject.InvocationInfo.Line
            ErrorDetails     = $ErrorObject.Exception.Message
            FriendlyMessage  = $ErrorObject.Exception.Message
        }
        if (-not [string]::IsNullOrEmpty($ErrorObject.ErrorDetails.Message)) {
            $httpErrorObj.ErrorDetails = $ErrorObject.ErrorDetails.Message
        }
        elseif ($ErrorObject.Exception.GetType().FullName -eq 'System.Net.WebException') {
            if ($null -ne $ErrorObject.Exception.Response) {
                $streamReaderResponse = [System.IO.StreamReader]::new($ErrorObject.Exception.Response.GetResponseStream()).ReadToEnd()
                if (-not [string]::IsNullOrEmpty($streamReaderResponse)) {
                    $httpErrorObj.ErrorDetails = $streamReaderResponse
                }
            }
        }
        try {
            $errorDetailsObject = ($httpErrorObj.ErrorDetails | ConvertFrom-Json)
            $friendlyMessage = $errorDetailsObject.message
            if ($null -ne $errorDetailsObject.errors) {
                $fieldErrors = @(foreach ($field in $errorDetailsObject.errors.PSObject.Properties) {
                        "$($field.Name): $($field.Value -join ' ')"
                    })
                if ($fieldErrors.Count -gt 0) {
                    $friendlyMessage = "$friendlyMessage ($($fieldErrors -join '; '))"
                }
            }
            if ([string]::IsNullOrEmpty($friendlyMessage)) {
                $friendlyMessage = $httpErrorObj.ErrorDetails
            }
            $httpErrorObj.FriendlyMessage = $friendlyMessage
        }
        catch {
            $httpErrorObj.FriendlyMessage = $httpErrorObj.ErrorDetails
            Write-Warning $_.Exception.Message
        }
        Write-Output $httpErrorObj
    }
}

function Get-CipemotionSimuliseRetryAfter {
    [CmdletBinding()]
    param (
        [object]
        $ErrorObject
    )
    [int]$retryAfterSeconds = 5
    $responseHeaders = $ErrorObject.Exception.Response.Headers
    $headerValue = $null
    if (($null -ne $responseHeaders) -and ($responseHeaders.GetType().FullName -eq 'System.Net.WebHeaderCollection')) {
        $headerValue = $responseHeaders['Retry-After']
    }
    elseif ($null -ne $responseHeaders.RetryAfter.Delta) {
        $headerValue = $responseHeaders.RetryAfter.Delta.TotalSeconds
    }
    $parsedSeconds = 0.0
    if ([double]::TryParse("$headerValue", [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsedSeconds) -and $parsedSeconds -gt 0) {
        $retryAfterSeconds = [int][math]::Ceiling($parsedSeconds)
    }
    Write-Output $retryAfterSeconds
}

function Invoke-CipemotionSimuliseRestMethod {
    [CmdletBinding()]
    param (
        [hashtable]
        $SplatParams
    )
    # On 429 (rate limit) wait for Retry-After and retry, at most 3 times, and only while
    # the script stays within HelloID's 30-second limit per action
    $maxRetries = 3
    $timeLimitSeconds = 25
    if ($null -eq $script:cipemotionSimuliseStartTime) {
        $script:cipemotionSimuliseStartTime = Get-Date
    }
    $retryCount = 0
    while ($true) {
        try {
            return Invoke-RestMethod @SplatParams
        }
        catch {
            if (($null -eq $_.Exception.Response) -or ([int]$_.Exception.Response.StatusCode -ne 429) -or ($retryCount -ge $maxRetries)) {
                throw $_
            }
            $waitSeconds = Get-CipemotionSimuliseRetryAfter -ErrorObject $_
            $elapsedSeconds = ((Get-Date) - $script:cipemotionSimuliseStartTime).TotalSeconds
            if (($elapsedSeconds + $waitSeconds) -gt $timeLimitSeconds) {
                throw $_
            }
            $retryCount++
            Write-Warning "Simulise rate limit reached (429). Retry $retryCount of $maxRetries in $waitSeconds second(s)"
            Start-Sleep -Seconds $waitSeconds
        }
    }
}
#endregion

try {
    # Verify if [accountReference] has a value
    if ([string]::IsNullOrEmpty($($actionContext.References.Account))) {
        throw 'The account reference could not be found'
    }
    $tenantUrl = "$($actionContext.Configuration.BaseUrl)".TrimEnd('/') + "/helloid/tenants/$($actionContext.Configuration.TenantId)"
    $headers = @{
        Authorization = "Bearer $($actionContext.Configuration.Token)"
        Accept        = 'application/json'
    }

    Write-Information 'Verifying if a Cipemotion-Simulise account exists'
    $splatGetUserParams = @{
        Uri     = "$tenantUrl/users/$($actionContext.References.Account)"
        Method  = 'GET'
        Headers = $headers
    }
    try {
        $correlatedAccount = Invoke-CipemotionSimuliseRestMethod -SplatParams $splatGetUserParams
    }
    catch {
        if (-not($_.Exception.Response.StatusCode -eq 404)) {
            throw $_
        }
    }

    if ($null -eq $correlatedAccount) {
        $lifecycleProcess = 'NotFound'
    }
    elseif ($correlatedAccount.active -eq $false) {
        $lifecycleProcess = 'NoChanges'
    }
    else {
        $lifecycleProcess = 'DisableAccount'
    }

    # Process
    switch ($lifecycleProcess) {
        'DisableAccount' {
            $splatDisableParams = @{
                Uri         = "$tenantUrl/users/$($actionContext.References.Account)"
                Method      = 'PATCH'
                Headers     = $headers
                Body        = [System.Text.Encoding]::UTF8.GetBytes((@{ active = $false } | ConvertTo-Json))
                ContentType = 'application/json; charset=utf-8'
            }

            if (-not($actionContext.DryRun -eq $true)) {
                Write-Information "Disabling Cipemotion-Simulise account with accountReference: [$($actionContext.References.Account)]"
                $null = Invoke-CipemotionSimuliseRestMethod -SplatParams $splatDisableParams
            }
            else {
                Write-Information "[DryRun] Disable Cipemotion-Simulise account with accountReference: [$($actionContext.References.Account)], will be executed during enforcement"
            }

            $outputContext.Success = $true
            $outputContext.AuditLogs.Add([PSCustomObject]@{
                    Message = "Disable account was successful. Action initiated by: [$($actionContext.Origin)]"
                    IsError = $false
                })
            break
        }

        'NoChanges' {
            Write-Information "Cipemotion-Simulise account: [$($actionContext.References.Account)] is already disabled"
            $outputContext.Success = $true
            $outputContext.AuditLogs.Add([PSCustomObject]@{
                    Message = "Skipped disabling Cipemotion-Simulise account with AccountReference: [$($actionContext.References.Account)]. Reason: Account is already disabled. Action initiated by: [$($actionContext.Origin)]"
                    IsError = $false
                })
            break
        }

        'NotFound' {
            Write-Information "Cipemotion-Simulise account: [$($actionContext.References.Account)] could not be found, indicating that it may have been deleted"
            $outputContext.Success = $true
            $outputContext.AuditLogs.Add([PSCustomObject]@{
                    Message = "Cipemotion-Simulise account: [$($actionContext.References.Account)] could not be found, indicating that it may have been deleted. Action initiated by: [$($actionContext.Origin)]"
                    IsError = $false
                })
            break
        }
    }
}
catch {
    $outputContext.Success = $false
    $ex = $PSItem
    if ($($ex.Exception.GetType().FullName -eq 'Microsoft.PowerShell.Commands.HttpResponseException') -or
        $($ex.Exception.GetType().FullName -eq 'System.Net.WebException')) {
        $errorObj = Resolve-CipemotionSimuliseError -ErrorObject $ex
        $auditLogMessage = "Could not disable Cipemotion-Simulise account: [$($actionContext.References.Account)]. Error: $($errorObj.FriendlyMessage)"
        Write-Warning "Error at Line '$($errorObj.ScriptLineNumber)': $($errorObj.Line). Error: $($errorObj.ErrorDetails)"
    }
    else {
        $auditLogMessage = "Could not disable Cipemotion-Simulise account: [$($actionContext.References.Account)]. Error: $($ex.Exception.Message)"
        Write-Warning "Error at Line '$($ex.InvocationInfo.ScriptLineNumber)': $($ex.InvocationInfo.Line). Error: $($ex.Exception.Message)"
    }
    $outputContext.AuditLogs.Add([PSCustomObject]@{
            Message = $auditLogMessage
            IsError = $true
        })
}
