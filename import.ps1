#################################################
# HelloID-Conn-Prov-Target-Cipemotion-Simulise-Import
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
            # Simulise returns { message } and, for a validation error, { message, errors: { <field>: [ <text> ] } }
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
        # Windows PowerShell 5.1
        $headerValue = $responseHeaders['Retry-After']
    }
    elseif ($null -ne $responseHeaders.RetryAfter.Delta) {
        # PowerShell 7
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
    Write-Information 'Starting Cipemotion-Simulise account entitlement import'
    $tenantUrl = "$($actionContext.Configuration.BaseUrl)".TrimEnd('/') + "/helloid/tenants/$($actionContext.Configuration.TenantId)"
    $headers = @{
        Authorization = "Bearer $($actionContext.Configuration.Token)"
        Accept        = 'application/json'
    }

    $pageSize = 100
    $pageNumber = 1
    do {
        $splatImportAccountParams = @{
            Uri     = "$tenantUrl/users?page=$($pageNumber)&per_page=$($pageSize)"
            Method  = 'GET'
            Headers = $headers
        }
        $response = Invoke-CipemotionSimuliseRestMethod -SplatParams $splatImportAccountParams

        foreach ($importedAccount in $response.data) {
            # Making sure only fieldMapping fields are imported
            $data = @{}
            foreach ($field in $actionContext.ImportFields) {
                $data[$field] = $importedAccount.$field
            }

            # Make sure the displayName has a value
            $displayName = "$($importedAccount.first_name) $($importedAccount.last_name)".Trim()
            if ([string]::IsNullOrEmpty($displayName)) {
                $displayName = "$($importedAccount.id)"
            }

            # UserName is the email address, or the external_id when the email address is empty
            $userName = "$($importedAccount.email)"
            if ([string]::IsNullOrWhiteSpace($userName)) {
                $userName = "$($importedAccount.external_id)"
            }

            # Return the result
            Write-Output @{
                AccountReference = $importedAccount.id
                DisplayName      = $displayName.Substring(0, [math]::Min($displayName.Length, 100))
                UserName         = $userName.Substring(0, [math]::Min($userName.Length, 100))
                Enabled          = $importedAccount.active
                Data             = $data
            }
        }

        # A preview is limited to 90 seconds, so it only reads the first page
        if ($actionContext.DryRun -eq $true) {
            break
        }
        $pageNumber++
    } while ($null -ne $response.links.next)
    Write-Information 'Cipemotion-Simulise account entitlement import completed'
}
catch {
    $ex = $PSItem
    if ($($ex.Exception.GetType().FullName -eq 'Microsoft.PowerShell.Commands.HttpResponseException') -or
        $($ex.Exception.GetType().FullName -eq 'System.Net.WebException')) {
        $errorObj = Resolve-CipemotionSimuliseError -ErrorObject $ex
        Write-Warning "Error at Line '$($errorObj.ScriptLineNumber)': $($errorObj.Line). Error: $($errorObj.ErrorDetails)"
        Write-Error "Could not import Cipemotion-Simulise account entitlements. Error: $($errorObj.FriendlyMessage)"
    }
    else {
        Write-Warning "Error at Line '$($ex.InvocationInfo.ScriptLineNumber)': $($ex.InvocationInfo.Line). Error: $($ex.Exception.Message)"
        Write-Error "Could not import Cipemotion-Simulise account entitlements. Error: $($ex.Exception.Message)"
    }
}
