<#
.SYNOPSIS
    Copies the automation to fe01 and runs it there (Ansible + Terraform).

.DESCRIPTION
    Ansible does not run on Windows, so fe01 is the control node. This script:
      1. copies ansible/, terraform/ and scripts/ to ~/molnlab on fe01,
      2. copies the lab SSH key so Ansible on fe01 can reach the nodes,
      3. runs scripts/deploy.sh on fe01 and streams its output here.

    Generated passwords stay on fe01 in ~/.molnlab/secrets.env.

.PARAMETER Step
    all (default), ansible or terraform.

.EXAMPLE
    .\Invoke-MolnDeploy.ps1
.EXAMPLE
    .\Invoke-MolnDeploy.ps1 -Step terraform
#>
[CmdletBinding()]
param(
    [ValidateSet('all', 'ansible', 'terraform')]
    [string]$Step = 'all'
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'MolnLab.Config.ps1')

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$frontend = $Vms | Where-Object Role -eq 'frontend' | Select-Object -First 1
$target = "$($Lab.AdminUser)@$($Lab.MgmtPrefix).$($frontend.HostId)"
$key = $Lab.SshKeyPath
$knownHosts = Join-Path (Split-Path $key -Parent) 'known_hosts'
$sshOpts = @('-i', $key, '-o', 'StrictHostKeyChecking=accept-new', '-o', "UserKnownHostsFile=$knownHosts")

if (-not (Test-Path $key)) { throw "SSH key not found: $key. Run New-MolnLab.ps1 first." }

function Invoke-Native {
    param([string]$File, [string[]]$Arguments)
    & $File @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$File exited with code $LASTEXITCODE" }
}

Write-Host "==> Copying the automation to $target" -ForegroundColor Cyan
# Terraform state lives in ~/.molnlab on fe01, so the code folders can be replaced safely.
Invoke-Native ssh ($sshOpts + @($target, 'rm -rf ~/molnlab && mkdir -p ~/molnlab ~/.ssh && chmod 700 ~/.ssh'))
Invoke-Native scp ($sshOpts + @('-q', '-r',
        (Join-Path $repoRoot 'ansible'),
        (Join-Path $repoRoot 'terraform'),
        (Join-Path $repoRoot 'scripts'),
        "${target}:molnlab/"))
Invoke-Native scp ($sshOpts + @('-q', $key, "${target}:.ssh/molnlab_ed25519"))
Invoke-Native ssh ($sshOpts + @($target, 'chmod 600 ~/.ssh/molnlab_ed25519'))

Write-Host "==> Running deploy.sh ($Step) on fe01" -ForegroundColor Cyan
Invoke-Native ssh ($sshOpts + @('-t', $target, "bash ~/molnlab/scripts/deploy.sh $Step"))
