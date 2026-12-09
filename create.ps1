#################################################
# HelloID-Conn-Prov-Target-Cipemotion-Simulise-Create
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
    # Initial Assignments
    $outputContext.AccountReference = 'Currently not available'
    $tenantUrl = "$($actionContext.Configuration.BaseUrl)".TrimEnd('/') + "/helloid/tenants/$($actionContext.Configuration.TenantId)"
    $headers = @{
        Authorization = "Bearer $($actionContext.Configuration.Token)"
        Accept        = 'application/json'
    }

    # Validate correlation configuration
    if ($actionContext.CorrelationConfiguration.Enabled) {
        $correlationField = $actionContext.CorrelationConfiguration.AccountField
        $correlationValue = $actionContext.CorrelationConfiguration.PersonFieldValue

        if ([string]::IsNullOrEmpty($($correlationField))) {
            throw 'Correlation is enabled but not configured correctly'
        }
        if ([string]::IsNullOrEmpty($($correlationValue))) {
            throw 'Correlation is enabled but [accountFieldValue] is empty. Please make sure it is correctly mapped'
        }
        if ($correlationField -ne 'external_id') {
            throw "Correlation is enabled on account field [$correlationField], but Simulise can only look up accounts on [external_id]"
        }

        # Determine if a user needs to be [created] or [correlated]
        Write-Information "Verifying if a Cipemotion-Simulise account exists where $correlationField is: [$correlationValue]"
        $splatGetUserParams = @{
            Uri     = "$tenantUrl/users/external-id/$([System.Uri]::EscapeDataString("$correlationValue"))"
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
    }

    if ($null -eq $correlatedAccount) {
        $lifecycleProcess = 'CreateAccount'
    }
    else {
        $lifecycleProcess = 'CorrelateAccount'
    }

    # Process
    switch ($lifecycleProcess) {
        'CreateAccount' {
            $createBody = $actionContext.Data.PSObject.Copy()
            $createBody | Add-Member -NotePropertyName 'active' -NotePropertyValue $false -Force
            $splatCreateParams = @{
                Uri         = "$tenantUrl/users"
                Method      = 'POST'
                Headers     = $headers
                Body        = [System.Text.Encoding]::UTF8.GetBytes(($createBody | ConvertTo-Json -Depth 10))
                ContentType = 'application/json; charset=utf-8'
            }

            if (-not($actionContext.DryRun -eq $true)) {
                Write-Information 'Creating and correlating Cipemotion-Simulise account'
                $createdAccount = Invoke-CipemotionSimuliseRestMethod -SplatParams $splatCreateParams

                $outputContext.Data = $createdAccount | Select-Object -Property @($outputContext.Data.PSObject.Properties.Name)
                $outputContext.AccountReference = $createdAccount.id
            }
            else {
                Write-Information '[DryRun] Create and correlate Cipemotion-Simulise account, will be executed during enforcement'
            }
            $auditLogMessage = "Create account was successful. AccountReference is: [$($outputContext.AccountReference)]"
            break
        }

        'CorrelateAccount' {
            Write-Information 'Correlating Cipemotion-Simulise account'

            $outputContext.Data = $correlatedAccount | Select-Object -Property @($outputContext.Data.PSObject.Properties.Name)
            $outputContext.AccountReference = $correlatedAccount.id
            $outputContext.AccountCorrelated = $true
            $auditLogMessage = "Correlated account: [$($outputContext.AccountReference)] on field: [$($correlationField)] with value: [$($correlationValue)]"
            break
        }
    }

    $outputContext.Success = $true
    $outputContext.AuditLogs.Add([PSCustomObject]@{
            Action  = $lifecycleProcess
            Message = $auditLogMessage
            IsError = $false
        })
}
catch {
    $outputContext.Success = $false
    $ex = $PSItem
    if ($($ex.Exception.GetType().FullName -eq 'Microsoft.PowerShell.Commands.HttpResponseException') -or
        $($ex.Exception.GetType().FullName -eq 'System.Net.WebException')) {
        $errorObj = Resolve-CipemotionSimuliseError -ErrorObject $ex
        $auditLogMessage = "Could not create or correlate Cipemotion-Simulise account. Error: $($errorObj.FriendlyMessage)"
        Write-Warning "Error at Line '$($errorObj.ScriptLineNumber)': $($errorObj.Line). Error: $($errorObj.ErrorDetails)"
    }
    else {
        $auditLogMessage = "Could not create or correlate Cipemotion-Simulise account. Error: $($ex.Exception.Message)"
        Write-Warning "Error at Line '$($ex.InvocationInfo.ScriptLineNumber)': $($ex.InvocationInfo.Line). Error: $($ex.Exception.Message)"
    }
    $outputContext.AuditLogs.Add([PSCustomObject]@{
            Message = $auditLogMessage
            IsError = $true
        })
}
