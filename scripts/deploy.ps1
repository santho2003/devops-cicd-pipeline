
$ErrorActionPreference = "Stop"

# Persistent deployment history
$StateFile = "C:\ProgramData\devops-cicd\last-successful-image.txt"

# Read the last successfully deployed image
if (-not (Test-Path $StateFile)) {
    throw "Deployment state file not found: $StateFile"
}

$PreviousTag = (Get-Content $StateFile -Raw).Trim()
$NewTag = $env:IMAGE_TAG

# Validate inputs
if ([string]::IsNullOrWhiteSpace($NewTag)) {
    throw "IMAGE_TAG is not set."
}

if ($PreviousTag -notmatch '^[a-fA-F0-9]{40}$') {
    throw "Saved previous image tag is invalid: $PreviousTag"
}

if ($NewTag -notmatch '^[a-fA-F0-9]{40}$') {
    throw "New image tag is invalid: $NewTag"
}

Write-Host "Previous successful version: $PreviousTag"
Write-Host "New version: $NewTag"

# Verify both the application health and the deployed image tag
function Test-Deployment {
    param(
        [string]$ExpectedTag
    )

    $ExpectedImage = "ghcr.io/santho2003/devops-cicd-pipeline:$ExpectedTag"

    for ($i = 1; $i -le 20; $i++) {
        try {
            $ActualImage = docker inspect --format '{{.Config.Image}}' devops-flask-app 2>$null

            if ($LASTEXITCODE -ne 0 -or $ActualImage.Trim() -ne $ExpectedImage) {
                Write-Host "Waiting for expected image... Attempt $i"
            }
            else {
                $Response = Invoke-RestMethod `
                    -Uri "http://localhost:5000/health" `
                    -TimeoutSec 3

                if ($Response.status -eq "healthy") {
                    return $true
                }
            }
        }
        catch {
            Write-Host "Waiting for application... Attempt $i"
        }

        Start-Sleep -Seconds 2
    }

    return $false
}

try {
    # Deploy the new image
    $env:IMAGE_TAG = $NewTag

    Write-Host "Pulling new image..."
    docker compose pull

    if ($LASTEXITCODE -ne 0) {
        throw "Failed to pull new image."
    }

    Write-Host "Deploying new version..."
    docker compose up -d --force-recreate

    if ($LASTEXITCODE -ne 0) {
        throw "Deployment command failed."
    }

    Write-Host "Verifying new deployment..."

    if (-not (Test-Deployment -ExpectedTag $NewTag)) {
        throw "New deployment failed verification."
    }

    # Update history ONLY after successful deployment
    Set-Content -Path $StateFile -Value $NewTag -Encoding ASCII

    Write-Host "Deployment successful!"
    Write-Host "Saved new successful image tag: $NewTag"
}
catch {
    $DeploymentError = $_.Exception.Message

    Write-Host "Deployment failed: $DeploymentError"
    Write-Host "Starting automatic rollback..."

    # Restore the previously successful image
    $env:IMAGE_TAG = $PreviousTag

    docker compose pull

    if ($LASTEXITCODE -ne 0) {
        throw "Rollback image pull failed. Manual recovery required."
    }

    docker compose up -d --force-recreate

    if ($LASTEXITCODE -ne 0) {
        throw "Rollback deployment failed. Manual recovery required."
    }

    Write-Host "Verifying rollback..."

    if (-not (Test-Deployment -ExpectedTag $PreviousTag)) {
        throw "Rollback health or image verification failed. Manual recovery required."
    }

    Write-Host "Rollback successful!"
    Write-Host "Previous version restored: $PreviousTag"
    Write-Host "Deployment state remains unchanged."

    throw "New deployment failed. Previous version restored."
}
finally {
    Remove-Item Env:IMAGE_TAG -ErrorAction SilentlyContinue
}
